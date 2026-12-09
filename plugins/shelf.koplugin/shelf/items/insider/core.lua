--[[--
Insider rules, with nothing else in them (pure Lua, no KOReader modules). Port of InsiderCore.

One player is the Master and knows the secret word. One of the others is the Insider and knows
it too. Before the roles are dealt one is thrown away, so with n at the table there is a 1 in n
chance that nobody is the Insider, and the table can vote for exactly that.
]]

local bit = require("bit")
local Data = require("shelf/items/insider/data")

local Core = {}

Core.MIN_PLAYERS = 4
Core.MAX_PLAYERS = 8
Core.QUESTION_SECONDS = 300
Core.URGENT_SECONDS = 60
Core.COARSE_STEP = 15
Core.FINE_STEP = 5
Core.NO_INSIDER = -1          -- the vote meaning "there is no Insider at this table"
Core.WORDS = Data.words
Core.WORD_COUNT = Data.count

Core.CITIZEN, Core.INSIDER, Core.MASTER = "citizen", "insider", "master"
Core.UNPLAYED, Core.WON, Core.LOST, Core.OUT_OF_TIME = 0, 1, 2, 3

local UINT32_MAX = 4294967295

-- xorshift32, seedable so a test can replay an exact deal ------------------------------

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

--- Unbiased below `bound` by rejection (the modulo shortcut would favour low seats).
function Rng:below(bound)
    if bound <= 0 then return 0 end
    local limit = UINT32_MAX - (UINT32_MAX % bound) - (bound - 1)
    local v = self:next()
    while v > limit do v = self:next() end
    return v % bound
end

local seed_counter = 0
--- Fresh entropy for a deal: wall clock, CPU clock and a counter, mixed.
function Core.seed()
    seed_counter = seed_counter + 1
    local mix = os.time() * 2654435761 + math.floor(os.clock() * 1000003) + seed_counter * 40503
    return u32(bit.tobit(mix % 4294967296))
end

-- The deck: deals without repeating until it has been all the way through ----------------

local Deck = {}
Deck.__index = Deck
Core.Deck = Deck

function Deck.new()
    return setmetatable({ seen_set = {} }, Deck)
end

function Deck:reset() self.seen_set = {} end

function Deck:seen(index)
    if index < 0 or index >= Core.WORD_COUNT then return true end
    return self.seen_set[index] == true
end

function Deck:markSeen(index)
    if index < 0 or index >= Core.WORD_COUNT then return end
    self.seen_set[index] = true
end

function Deck:remaining()
    local n = 0
    for i = 0, Core.WORD_COUNT - 1 do
        if not self.seen_set[i] then n = n + 1 end
    end
    return n
end

--- Draws an unseen word index (0-based) and marks it. Wraps silently when the deck is spent.
function Deck:draw(rng)
    local left = self:remaining()
    if left == 0 then
        self:reset()
        left = Core.WORD_COUNT
    end
    local nth = rng:below(left)
    for i = 0, Core.WORD_COUNT - 1 do
        if not self.seen_set[i] then
            if nth == 0 then
                self.seen_set[i] = true
                return i
            end
            nth = nth - 1
        end
    end
    return 0
end

--- The seen mask as a hex string (bit i of byte i//8), for the save file.
function Deck:mask()
    local bytes = {}
    local nbytes = math.ceil(Core.WORD_COUNT / 8)
    for b = 0, nbytes - 1 do
        local v = 0
        for k = 0, 7 do
            if self.seen_set[b * 8 + k] then v = v + 2 ^ k end
        end
        bytes[#bytes + 1] = string.format("%02x", v)
    end
    return table.concat(bytes)
end

--- Loads a hex mask. Bits past the last word are ignored so a longer old list cannot leave the
-- deck permanently short of a lap.
function Deck:setMask(hex)
    self.seen_set = {}
    if type(hex) ~= "string" then return end
    for b = 0, math.floor(#hex / 2) - 1 do
        local v = tonumber(hex:sub(b * 2 + 1, b * 2 + 2), 16) or 0
        for k = 0, 7 do
            local index = b * 8 + k
            if index < Core.WORD_COUNT and bit.band(v, bit.lshift(1, k)) ~= 0 then
                self.seen_set[index] = true
            end
        end
    end
end

-- One dealt round ---------------------------------------------------------------------

local Round = {}
Round.__index = Round
Core.Round = Round

function Round.new() return setmetatable({ n = 0, word_index = 0, roles = {} }, Round) end

--- Deals `players` seats (seat numbers are 0-based): one Master, and the rest drawn from a bag of
-- (n-1) Citizens and one Insider with a single role thrown away first.
function Round:deal(players, word_index, rng)
    players = math.max(Core.MIN_PLAYERS, math.min(Core.MAX_PLAYERS, players))
    self.n = players
    self.word_index = word_index
    local bag = {}
    for i = 1, players - 1 do bag[i] = Core.CITIZEN end
    bag[players] = Core.INSIDER
    local discard = rng:below(players) + 1
    table.remove(bag, discard)            -- thrown away, unseen: the whole variant
    bag[players] = Core.MASTER            -- the Master takes the freed slot
    for i = players, 2, -1 do             -- Fisher-Yates over the seats
        local j = rng:below(i) + 1
        bag[i], bag[j] = bag[j], bag[i]
    end
    self.roles = bag
    return self
end

function Round:dealt() return self.n >= Core.MIN_PLAYERS end
function Round:players() return self.n end

function Round:roleOf(seat)
    if seat < 0 or seat >= self.n then return Core.CITIZEN end
    return self.roles[seat + 1]
end

function Round:masterSeat()
    for i = 1, self.n do
        if self.roles[i] == Core.MASTER then return i - 1 end
    end
    return 0
end

function Round:insiderSeat()
    for i = 1, self.n do
        if self.roles[i] == Core.INSIDER then return i - 1 end
    end
    return Core.NO_INSIDER
end

function Round:hasInsider() return self:insiderSeat() ~= Core.NO_INSIDER end

function Round:secretWord()
    return Core.WORDS[self.word_index + 1] or Core.WORDS[1]
end

--- `accused` is a seat, or NO_INSIDER for "there is no Insider among us".
function Round:judge(accused)
    if accused == Core.NO_INSIDER then
        return self:hasInsider() and Core.LOST or Core.WON
    end
    return accused == self:insiderSeat() and Core.WON or Core.LOST
end

-- The record: what this table has done ---------------------------------------------------

local Record = {}
Record.__index = Record
Core.Record = Record

function Record.new()
    return setmetatable({ rounds = 0, won = 0, lost = 0, out_of_time = 0, recent = {} }, Record)
end

--- Rebuilds a Record from saved plain data.
function Record.from(t)
    local r = Record.new()
    if type(t) == "table" then
        r.rounds = tonumber(t.rounds) or 0
        r.won = tonumber(t.won) or 0
        r.lost = tonumber(t.lost) or 0
        r.out_of_time = tonumber(t.out_of_time) or 0
        if type(t.recent) == "table" then
            for i = 1, math.min(16, #t.recent) do r.recent[i] = t.recent[i] end
        end
    end
    return r
end

function Record:push(outcome)
    self.rounds = math.min(65535, self.rounds + 1)
    if outcome == Core.WON then self.won = math.min(65535, self.won + 1)
    elseif outcome == Core.LOST then self.lost = math.min(65535, self.lost + 1)
    elseif outcome == Core.OUT_OF_TIME then self.out_of_time = math.min(65535, self.out_of_time + 1) end
    self.recent[#self.recent + 1] = outcome
    while #self.recent > 16 do table.remove(self.recent, 1) end
end

--- Index 0 is the oldest of the sixteen, 15 the round just played.
function Record:at(index)
    if index < 0 or index >= 16 then return Core.UNPLAYED end
    local offset = 16 - #self.recent
    local v = self.recent[index - offset + 1]
    if index < offset or not v then return Core.UNPLAYED end
    return v
end

function Record:data()
    local recent = {}
    for i, v in ipairs(self.recent) do recent[i] = v end
    return { rounds = self.rounds, won = self.won, lost = self.lost, out_of_time = self.out_of_time, recent = recent }
end

-- The clock's repaint schedule ------------------------------------------------------------

--- How many times the clock face has changed since the round began: fifteen-second steps until
-- the last minute and five-second steps inside it (28 repaints in all).
function Core.clockTick(seconds_left)
    local Q, U, C, F = Core.QUESTION_SECONDS, Core.URGENT_SECONDS, Core.COARSE_STEP, Core.FINE_STEP
    if seconds_left >= Q then return 0 end
    if seconds_left <= 0 then return math.floor((Q - U) / C) + math.floor(U / F) end
    if seconds_left > U then return math.floor((Q - seconds_left) / C) end
    return math.floor((Q - U) / C) + math.floor((U - seconds_left) / F)
end

function Core.formatClock(seconds_left)
    local s = math.max(0, seconds_left)
    return string.format("%d:%02d", math.floor(s / 60), s % 60)
end

return Core
