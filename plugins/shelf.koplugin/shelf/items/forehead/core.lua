--[[--
Forehead rules, with nothing else in them (pure Lua, no KOReader modules). Port of ForeheadCore.

One player holds the device against their forehead, screen out, and cannot see it. Everybody else
can, and shouts clues. The guesser taps GOT IT when they get it and PASS to give up on one, and
keeps going until the clock runs out. The score is how many they got.

There is no clock in here on purpose: time is the screen's business. Categories and entries are
0-based here, as in the C++ (the data tables are 1-based Lua lists).
]]

local bit = require("bit")
local Data = require("shelf/items/forehead/data")

local Core = {}

Core.ROUND_LENGTHS = { 30, 60, 90, 120 }
Core.DEFAULT_ROUND_SECONDS = 60
Core.MAX_CARDS = 128
Core.BAR_SEGMENTS = 8
Core.RECENT_COUNT = 16
Core.CATEGORY_COUNT = Data.category_count
Core.ENTRY_COUNT = Data.entry_count
Core.MAX_ENTRY_LEN = Data.max_entry_len
Core.GOT, Core.MISSED, Core.UNANSWERED = "got", "missed", "unanswered"

function Core.category(category) return Data.categories[category + 1] end
function Core.entry(index) return Data.entries[index + 1] end

local UINT32_MAX = 4294967295

-- xorshift32, seedable ---------------------------------------------------------------------

local Rng = {}
Rng.__index = Rng
Core.Rng = Rng

local function u32(x)
    if x < 0 then return x + 4294967296 end
    return x
end

function Rng.new(seed)
    seed = u32(bit.tobit(math.floor(seed or 1)))
    if seed == 0 then seed = 0x9E3779B9 end
    return setmetatable({ state = bit.tobit(seed) }, Rng)
end

function Rng:next()
    local x = self.state
    x = bit.bxor(x, bit.lshift(x, 13))
    x = bit.bxor(x, bit.rshift(x, 17))
    x = bit.bxor(x, bit.lshift(x, 5))
    self.state = x
    return u32(x)
end

--- Unbiased below `bound` by rejection of exactly 2^32 mod bound values from the top.
function Rng:below(bound)
    if bound <= 1 then return 0 end
    local excess = (UINT32_MAX % bound + 1) % bound
    local value = self:next()
    if excess ~= 0 then
        local limit = 4294967296 - excess
        while value >= limit do value = self:next() end
    end
    return value % bound
end

local counter = 0
function Core.seed()
    counter = counter + 1
    local mix = os.time() * 2654435761 + math.floor(os.clock() * 1000003) + counter * 40503
    return u32(bit.tobit(mix % 4294967296))
end

-- The card deck: one flag per entry across every category, marking what was already dealt -------

local Deck = {}
Deck.__index = Deck
Core.Deck = Deck

function Deck.new() return setmetatable({ seen_set = {} }, Deck) end
function Deck:reset() self.seen_set = {} end

local function slice(category)
    if category < 0 or category >= Core.CATEGORY_COUNT then return nil end
    local info = Data.categories[category + 1]
    return info.first, info.first + info.count
end

function Deck:seen(entry)
    if entry < 0 or entry >= Core.ENTRY_COUNT then return true end
    return self.seen_set[entry] == true
end

function Deck:markSeen(entry)
    if entry < 0 or entry >= Core.ENTRY_COUNT then return end
    self.seen_set[entry] = true
end

function Deck:remainingIn(category)
    local first, stop = slice(category)
    if not first then return 0 end
    local n = 0
    for entry = first, stop - 1 do
        if not self.seen_set[entry] then n = n + 1 end
    end
    return n
end

--- Whether ANY card anywhere has been dealt (the record only advances when a round finishes).
function Deck:anySeen()
    return next(self.seen_set) ~= nil
end

--- An unseen entry from `category`, marked as seen, or -1 when the category is spent. It does not
-- lap on its own: Round does, because only Round knows which cards are on the results screen.
function Deck:draw(category, rng)
    local first, stop = slice(category)
    if not first then return -1 end
    local remaining = self:remainingIn(category)
    if remaining == 0 then return -1 end
    local wanted = rng:below(remaining)
    for entry = first, stop - 1 do
        if not self.seen_set[entry] then
            if wanted == 0 then
                self.seen_set[entry] = true
                return entry
            end
            wanted = wanted - 1
        end
    end
    return -1
end

--- Clears the category's marks EXCEPT the entries in `keep` (the round's own dealt cards).
function Deck:lapExcept(category, keep)
    local first, stop = slice(category)
    if not first then return end
    for entry = first, stop - 1 do self.seen_set[entry] = nil end
    for _i, entry in ipairs(keep or {}) do
        if entry >= first and entry < stop then self.seen_set[entry] = true end
    end
end

function Deck:mask()
    local bytes = {}
    for b = 0, math.ceil(Core.ENTRY_COUNT / 8) - 1 do
        local v = 0
        for k = 0, 7 do
            if self.seen_set[b * 8 + k] then v = v + 2 ^ k end
        end
        bytes[#bytes + 1] = string.format("%02x", v)
    end
    return table.concat(bytes)
end

--- Loads a hex mask. Bits past the last entry are cleared so a longer old list cannot leave a
-- category permanently short of a lap.
function Deck:setMask(hex)
    self.seen_set = {}
    if type(hex) ~= "string" then return end
    for b = 0, math.floor(#hex / 2) - 1 do
        local v = tonumber(hex:sub(b * 2 + 1, b * 2 + 2), 16) or 0
        for k = 0, 7 do
            local entry = b * 8 + k
            if entry < Core.ENTRY_COUNT and bit.band(v, bit.lshift(1, k)) ~= 0 then
                self.seen_set[entry] = true
            end
        end
    end
end

-- One round in progress, and afterwards the thing the results screen reads ------------------------

local Round = {}
Round.__index = Round
Core.Round = Round

function Round.new()
    return setmetatable({ entries = {}, marks = {}, count = 0, got_count = 0, current = -1,
        category_ = 0, length = Core.DEFAULT_ROUND_SECONDS, is_live = false }, Round)
end

function Round:begin(category, length_seconds, deck, rng)
    self.entries, self.marks = {}, {}
    self.count, self.got_count, self.current = 0, 0, -1
    self.category_ = (category < 0 or category >= Core.CATEGORY_COUNT) and 0 or category
    self.length = length_seconds > 0 and length_seconds or Core.DEFAULT_ROUND_SECONDS
    self.is_live = true
    self:dealNext(deck, rng)
end

function Round:live() return self.is_live end
function Round:category() return self.category_ end
function Round:lengthSeconds() return self.length end

function Round:cardEntry() return self.current end

--- The card in hand; "" when the round is over, never nil.
function Round:cardText()
    if self.current < 0 or self.current >= Core.ENTRY_COUNT then return "" end
    return Core.entry(self.current)
end

function Round:dealNext(deck, rng)
    if self.count >= Core.MAX_CARDS then
        self.current = -1
        self.is_live = false
        return
    end
    self.current = deck:draw(self.category_, rng)
    if self.current >= 0 then return end
    -- The category ran out mid-round. Lap it but keep this round's own cards marked.
    deck:lapExcept(self.category_, self.entries)
    self.current = deck:draw(self.category_, rng)
    if self.current < 0 then self.is_live = false end
end

function Round:answer(mark, deck, rng)
    if not self.is_live or self.current < 0 then return end
    self.entries[self.count + 1] = self.current
    self.marks[self.count + 1] = mark
    self.count = self.count + 1
    if mark == Core.GOT then self.got_count = self.got_count + 1 end
    self:dealNext(deck, rng)
end

function Round:got(deck, rng) self:answer(Core.GOT, deck, rng) end
function Round:missed(deck, rng) self:answer(Core.MISSED, deck, rng) end

--- The clock ran out: the card in hand is recorded Unanswered and the round stops. Idempotent.
function Round:expire()
    if not self.is_live then return end
    self.is_live = false
    if self.current < 0 or self.count >= Core.MAX_CARDS then return end
    self.entries[self.count + 1] = self.current
    self.marks[self.count + 1] = Core.UNANSWERED
    self.count = self.count + 1
    self.current = -1
end

function Round:score() return self.got_count end
function Round:cards() return self.count end

--- Results list, 0-based index like the C++.
function Round:entryAt(index)
    if index < 0 or index >= self.count then return -1 end
    return self.entries[index + 1]
end

function Round:textAt(index)
    local entry = self:entryAt(index)
    if entry < 0 or entry >= Core.ENTRY_COUNT then return "" end
    return Core.entry(entry)
end

function Round:markAt(index)
    if index < 0 or index >= self.count then return Core.UNANSWERED end
    return self.marks[index + 1]
end

-- What this device has done -------------------------------------------------------------------

local Record = {}
Record.__index = Record
Core.Record = Record

function Record.new()
    return setmetatable({ rounds = 0, words = 0, best = 0, recent = {}, best_in = {}, played = {} }, Record)
end

function Record.from(t)
    local r = Record.new()
    if type(t) ~= "table" then return r end
    r.rounds = tonumber(t.rounds) or 0
    r.words = tonumber(t.words) or 0
    r.best = tonumber(t.best) or 0
    if type(t.recent) == "table" then
        for i = 1, math.min(Core.RECENT_COUNT, #t.recent) do r.recent[i] = t.recent[i] end
    end
    for k, v in pairs(type(t.best_in) == "table" and t.best_in or {}) do
        if type(k) == "number" and k >= 0 and k < Core.CATEGORY_COUNT then r.best_in[k] = v end
    end
    for k, v in pairs(type(t.played) == "table" and t.played or {}) do
        if type(k) == "number" and k >= 0 and k < Core.CATEGORY_COUNT and v then r.played[k] = true end
    end
    return r
end

function Record:data()
    local best_in, played, recent = {}, {}, {}
    for k, v in pairs(self.best_in) do best_in[k] = v end
    for k, v in pairs(self.played) do played[k] = v end
    for i, v in ipairs(self.recent) do recent[i] = v end
    return { rounds = self.rounds, words = self.words, best = self.best, recent = recent, best_in = best_in, played = played }
end

function Record:push(category, score)
    local clamped = math.max(0, math.min(255, score))
    self.rounds = math.min(65535, self.rounds + 1)
    self.words = math.min(65535, self.words + clamped)
    if clamped > self.best then self.best = clamped end
    self.recent[#self.recent + 1] = clamped
    while #self.recent > Core.RECENT_COUNT do table.remove(self.recent, 1) end
    if category >= 0 and category < Core.CATEGORY_COUNT then
        if clamped > (self.best_in[category] or 0) then self.best_in[category] = clamped end
        self.played[category] = true
    end
end

function Record:everPlayed(category)
    return self.played[category] == true
end

function Record:bestIn(category) return self.best_in[category] or 0 end

--- Right-aligned: index 0 is the oldest of the sixteen cells, 15 the round just played. -1 = empty.
function Record:recentAt(index)
    local offset = Core.RECENT_COUNT - #self.recent
    if index < offset or index >= Core.RECENT_COUNT then return -1 end
    return self.recent[index - offset + 1]
end

function Record:recentPeak()
    local peak = 1
    for _i, v in ipairs(self.recent) do if v > peak then peak = v end end
    return peak
end

-- The clock, expressed as a repaint schedule rather than a time --------------------------------

--- Eight segments across the round, rounding UP so the bar is full the instant the round starts.
function Core.barSegments(seconds_left, length_seconds)
    if length_seconds <= 0 then return 0 end
    local left = math.max(0, math.min(length_seconds, seconds_left))
    return math.floor((left * Core.BAR_SEGMENTS + length_seconds - 1) / length_seconds)
end

-- What a tap on RESET EVERYTHING means: "ignore" | "arm" | "confirm".
function Core.resetTap(anything_to_clear, armed, shown)
    if not anything_to_clear then return "ignore" end
    if not armed then return "arm" end
    return shown and "confirm" or "ignore"
end

--- Page `step` (+1/-1) from `page` out of `pages`, wrapping both ways (1-based pages).
function Core.pageAfter(page, step, pages)
    if pages <= 0 then return 1 end
    return ((page - 1 + step) % pages) + 1
end

return Core
