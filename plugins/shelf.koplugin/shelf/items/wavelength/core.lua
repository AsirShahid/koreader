--[[--
Wavelength rules, with nothing else in them (pure Lua, no KOReader modules). Port of
WavelengthCore and the save-resume logic of WavelengthSave.

A strip runs between two opposing words, slot 1 at the bottom and slot 20 at the top. One player
sees a hidden target slot and says a single clue that, to them, sits exactly there. Everyone else
argues, moves a marker and locks it in. Closer is worth more, the whole table shares one score,
and the clue-giver passes left.

Pairs are 0-based indices into the data table (Data.pairs is a 1-based Lua list).
]]

local bit = require("bit")
local Data = require("shelf/items/wavelength/data")

local Core = {}

Core.SLOTS = 20
Core.BAND_RADIUS = 2
Core.POINTS_EXACT, Core.POINTS_OFF_BY_ONE, Core.POINTS_OFF_BY_TWO, Core.POINTS_END_CALL = 5, 3, 1, 1
Core.PRACTICE_ROUNDS = 1
Core.MAX_PAIRS = 640
Core.BUCKET_COUNT = 5            -- exact, 1, 2, 3-5, wider
Core.GOOD_TABLE_TENTHS = 25
Core.PAIRS = Data.pairs
Core.PAIR_COUNT = Data.count
Core.TOP, Core.BOTTOM = "top", "bottom"        -- Call: which end of the strip the table called
Core.COOP, Core.TEAMS = "coop", "teams"        -- Mode
Core.CLOCK_FLOOR = 1700000000

local UINT32_MAX = 4294967295

-- xorshift32 -----------------------------------------------------------------------------------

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

function Rng:below(bound)
    if bound <= 0 then return 0 end
    local limit = UINT32_MAX - (UINT32_MAX % bound) - 1
    local v = self:next()
    while v > limit do v = self:next() end
    return v % bound
end

local counter = 0
function Core.seed()
    counter = counter + 1
    local mix = os.time() * 2654435761 + math.floor(os.clock() * 1000003) + counter * 40503
    return u32(bit.tobit(mix % 4294967296))
end

--- A target may land anywhere, including slot 1 and slot 20, so no slot is dominated.
function Core.drawTarget(rng) return rng:below(Core.SLOTS) + 1 end

-- Scoring --------------------------------------------------------------------------------------

local function inRange(slot) return slot >= 1 and slot <= Core.SLOTS end

function Core.scoreForGuess(guess, target)
    if not inRange(guess) or not inRange(target) then return 0 end
    local d = math.abs(guess - target)
    if d == 0 then return Core.POINTS_EXACT end
    if d == 1 then return Core.POINTS_OFF_BY_ONE end
    if d == 2 then return Core.POINTS_OFF_BY_TWO end
    return 0
end

--- Was the end-call right? An exact lock has no side and pays nothing.
function Core.endCallCorrect(guess, target, call)
    if not inRange(guess) or not inRange(target) then return false end
    if target == guess then return false end
    if target > guess then return call == Core.TOP end
    return call == Core.BOTTOM
end

--- The whole round. `call` is read only in Teams mode; co-op scores on distance alone.
function Core.scoreRound(guess, target, call, mode)
    local bonus = (mode == Core.TEAMS and Core.endCallCorrect(guess, target, call)) and Core.POINTS_END_CALL or 0
    return Core.scoreForGuess(guess, target) + bonus
end

function Core.bucketFor(guess, target)
    if not inRange(guess) or not inRange(target) then return Core.BUCKET_COUNT end
    local d = math.abs(guess - target)
    if d == 0 then return 1 end
    if d == 1 then return 2 end
    if d == 2 then return 3 end
    if d <= 5 then return 4 end
    return 5
end

--- Distance in words for the reveal: "EXACT", "ONE OFF" ... "NINETEEN OFF".
Core.DISTANCE_WORDS = { "EXACT", "ONE OFF", "TWO OFF", "THREE OFF", "FOUR OFF", "FIVE OFF", "SIX OFF", "SEVEN OFF",
    "EIGHT OFF", "NINE OFF", "TEN OFF", "ELEVEN OFF", "TWELVE OFF", "THIRTEEN OFF", "FOURTEEN OFF", "FIFTEEN OFF",
    "SIXTEEN OFF", "SEVENTEEN OFF", "EIGHTEEN OFF", "NINETEEN OFF" }

-- The deck: indices into the pair table; only the pair actually chosen is marked seen ------------

local Deck = {}
Deck.__index = Deck
Core.Deck = Deck

function Deck.new(pair_count)
    pair_count = math.max(0, math.min(Core.MAX_PAIRS, pair_count or Core.PAIR_COUNT))
    return setmetatable({ pair_count = pair_count, seen = {} }, Deck)
end

function Deck:markSeen(index)
    if index < 0 or index >= self.pair_count then return end
    self.seen[index] = true
end

function Deck:isSeen(index)
    if index < 0 or index >= self.pair_count then return true end
    return self.seen[index] == true
end

function Deck:unseenCount()
    local n = 0
    for i = 0, self.pair_count - 1 do
        if not self.seen[i] then n = n + 1 end
    end
    return n
end

function Deck:forgetSeen() self.seen = {} end

function Deck:nthUnseen(n)
    local k = 0
    for i = 0, self.pair_count - 1 do
        if not self.seen[i] then
            if k == n then return i end
            k = k + 1
        end
    end
    return -1
end

--- Deals the two spectra the clue-giver chooses between: returns count (0, 1 or 2), a, b
-- (-1 for an empty slot). Dealing does not consume: only the chosen pair is marked seen.
function Deck:dealChoice(rng)
    local available = self:unseenCount()
    if available <= 0 then return 0, -1, -1 end
    local first = self:nthUnseen(rng:below(available))
    if available == 1 then return 1, first, -1 end
    local wanted = rng:below(available - 1)
    local k, second = 0, -1
    for i = 0, self.pair_count - 1 do
        if not self.seen[i] and i ~= first then
            if k == wanted then second = i break end
            k = k + 1
        end
    end
    return 2, first, second
end

--- Seen pairs as a list of 0-based indices, and back (for the save file).
function Deck:seenList()
    local list = {}
    for i = 0, self.pair_count - 1 do
        if self.seen[i] then list[#list + 1] = i end
    end
    return list
end

function Deck:setSeenList(list)
    self.seen = {}
    for _i, index in ipairs(type(list) == "table" and list or {}) do self:markSeen(index) end
end

-- The running session. Rounds are 1-based and round 1 is practice ------------------------------

local Session = {}
Session.__index = Session
Core.Session = Session

function Session.new() return setmetatable({ round = 1, total = 0, scored_rounds = 0 }, Session) end

function Session.from(t)
    local s = Session.new()
    if type(t) == "table" then
        s.round = math.max(1, tonumber(t.round) or 1)
        s.total = tonumber(t.total) or 0
        s.scored_rounds = tonumber(t.scored_rounds) or 0
    end
    return s
end

function Session:data() return { round = self.round, total = self.total, scored_rounds = self.scored_rounds } end

function Session:isPractice() return self.round <= Core.PRACTICE_ROUNDS end

--- Records a finished round and moves on. Returns the points added (zero on the practice round).
function Session:record(guess, target, call, mode)
    local practice = self:isPractice()
    local points = practice and 0 or Core.scoreRound(guess, target, call, mode)
    if not practice then
        self.total = self.total + points
        self.scored_rounds = self.scored_rounds + 1
    end
    self.round = self.round + 1
    return points
end

--- Points per scored round in tenths (rounded to nearest), zero before any round has scored.
function Session:averageTenths()
    if self.scored_rounds <= 0 then return 0 end
    return math.floor((self.total * 10 + math.floor(self.scored_rounds / 2)) / self.scored_rounds)
end

-- The record that survives between sessions ----------------------------------------------------

local Record = {}
Record.__index = Record
Core.Record = Record

function Record.new()
    return setmetatable({ rounds = 0, points = 0, buckets = { 0, 0, 0, 0, 0 }, best_round_tenths = 0 }, Record)
end

function Record.from(t)
    local r = Record.new()
    if type(t) == "table" then
        r.rounds = tonumber(t.rounds) or 0
        r.points = tonumber(t.points) or 0
        r.best_round_tenths = tonumber(t.best_round_tenths) or 0
        for i = 1, Core.BUCKET_COUNT do r.buckets[i] = type(t.buckets) == "table" and tonumber(t.buckets[i]) or 0 end
    end
    return r
end

function Record:data()
    return { rounds = self.rounds, points = self.points, buckets = { unpack(self.buckets) }, best_round_tenths = self.best_round_tenths }
end

function Record:add(guess, target, call, mode)
    self.rounds = math.min(65535, self.rounds + 1)
    local gained = Core.scoreRound(guess, target, call, mode)
    if self.points + gained <= 65535 then self.points = self.points + gained end
    local b = Core.bucketFor(guess, target)
    if self.buckets[b] < 65535 then self.buckets[b] = self.buckets[b] + 1 end
end

function Record:averageTenths()
    if self.rounds == 0 then return 0 end
    return math.floor((self.points * 10 + math.floor(self.rounds / 2)) / self.rounds)
end

function Record:peak()
    local top = 0
    for _i, b in ipairs(self.buckets) do if b > top then top = b end end
    return top
end

-- Resuming a saved session ---------------------------------------------------------------------

--- Is there an evening in this save at all? (A session started, a round in flight, a score, or
-- more than round 1.)
local function carryable(saved)
    local session = saved.session or {}
    return saved.session_started or (saved.screen and saved.screen ~= "menu") or (session.round or 1) > 1 or (session.total or 0) > 0
end

--- "nothing" | "carry" | "ask". A save from this run of the app resumes silently; one written by
-- an earlier run (or one that cannot say) is offered to the table instead of being taken or lost.
function Core.resumeFor(saved, boot_id)
    if not carryable(saved) then return "nothing" end
    if saved.boot_id == nil or saved.boot_id == 0 then return "ask" end
    return saved.boot_id == boot_id and "carry" or "ask"
end

--- How long ago the save was written in minutes, or -1 when the clock cannot say.
function Core.minutesSince(saved_at, now)
    saved_at, now = saved_at or 0, now or 0
    if saved_at < Core.CLOCK_FLOOR or now < Core.CLOCK_FLOOR then return -1 end
    if now < saved_at then return -1 end
    return math.floor((now - saved_at) / 60)
end

return Core
