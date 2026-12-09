--[[--
Trivia pack reader and round logic. Pure Lua (no KOReader requires).
Port of CrossPlay's TriviaCore and the manifest part of TriviaReport; the pack format is
documented in the CrossPlay repo (docs/apps/trivia-pack-format.md).

    pack.dat   "XTRIVIA\0", u16 version, u8 flags, u8 reserved, u32 count, u32 index[count + 1], records
    record     u8 difficulty (low 7 bits level 1..5, bit 7 = US centric), u16 year, u8 alt_count,
               u8 wrong_count, then (2 + alt_count + wrong_count) fields of u16 length + UTF-8 text:
               clue, answer, alternates, distractors

Question indices are 0-based, like the C++ (the state file has one byte per index).

A "source" is any object with read(offset, length) -> string or nil (never a short string), size(),
and for the state file also write(offset, bytes) and flush().
]]

local bit = require("bit")

local Core = {}

Core.MAX_RECORD_BYTES = 448
Core.MAX_ALTERNATES = 4
Core.MAX_DISTRACTORS = 6
Core.OPTIONS = 4           -- one right, three wrong
Core.DIFFICULTIES = 5
Core.FORMAT_VERSION = 1
Core.MAGIC = "XTRIVIA\0"
Core.US_CENTRIC = 0x80
Core.SEEN = 0x01
Core.FLAGGED = 0x02

local TWO32 = 4294967296

-- Byte sources ---------------------------------------------------------------------------------------

--- A read-only (or read/write) source over a Lua string, for tests.
function Core.memorySource(bytes)
    local src = { bytes = bytes, writes = 0 }
    function src:read(offset, length)
        if length == 0 then return "" end
        if offset < 0 or offset + length > #self.bytes then return nil end -- never a short read
        return self.bytes:sub(offset + 1, offset + length)
    end
    function src:write(offset, data)
        if offset < 0 or offset + #data > #self.bytes then return false end
        self.bytes = self.bytes:sub(1, offset) .. data .. self.bytes:sub(offset + #data + 1)
        self.writes = self.writes + 1
        return true
    end
    function src:flush() return true end
    function src:size() return #self.bytes end
    return src
end

--- A source over a file kept open for the life of the screen. `writable` opens it read/write.
-- Returns nil, message when the file cannot be opened.
function Core.fileSource(path, writable)
    local fh, err = io.open(path, writable and "r+b" or "rb")
    if not fh then return nil, err end
    local size = fh:seek("end")
    local src = { fh = fh, len = size }
    function src:read(offset, length)
        if length == 0 then return "" end
        if offset < 0 or offset + length > self.len then return nil end
        self.fh:seek("set", offset)
        local data = self.fh:read(length)
        if not data or #data ~= length then return nil end
        return data
    end
    function src:write(offset, data)
        if offset < 0 or offset + #data > self.len then return false end
        self.fh:seek("set", offset)
        return self.fh:write(data) ~= nil
    end
    function src:flush() self.fh:flush() return true end
    function src:size() return self.len end
    function src:close() if self.fh then self.fh:close() self.fh = nil end end
    return src
end

local function u16(s, at) local a, b = s:byte(at, at + 1) return a + b * 256 end
local function u32(s, at)
    local a, b, c, d = s:byte(at, at + 3)
    return a + b * 256 + c * 65536 + d * 16777216
end

-- The pack ----------------------------------------------------------------------------------------------

local Pack = {}
Pack.__index = Pack
Core.Pack = Pack

--- Opens a pack. Returns the pack, or nil and a reason ("not a pack", "torn pack", ...).
function Core.openPack(source)
    local header = source:read(0, 16)
    if not header then return nil, "too short" end
    if header:sub(1, 8) ~= Core.MAGIC then return nil, "not a trivia pack" end
    if u16(header, 9) ~= Core.FORMAT_VERSION then return nil, "unsupported version" end
    local count = u32(header, 13)
    if count == 0 then return nil, "empty pack" end
    local index_bytes = (count + 1) * 4
    if source:size() < 16 + index_bytes then return nil, "truncated index" end
    -- The sentinel is the total size of the record blob: a pack cut off mid-download is refused whole.
    local sentinel = source:read(16 + count * 4, 4)
    if not sentinel then return nil, "truncated index" end
    local blob = u32(sentinel, 1)
    if 16 + index_bytes + blob > source:size() then return nil, "torn pack" end
    return setmetatable({ source = source, n = count, base = 16 + index_bytes, blob = blob }, Pack)
end

function Pack:count() return self.n end

--- Reads question `index` (0-based). nil for a torn or oversized record: never half a question.
function Pack:read(index)
    if index < 0 or index >= self.n then return nil end
    local pair = self.source:read(16 + index * 4, 8)
    if not pair then return nil end
    local first, last = u32(pair, 1), u32(pair, 5)
    if last <= first then return nil end
    local length = last - first
    if length > Core.MAX_RECORD_BYTES or length < 5 then return nil end -- reject, never truncate
    local rec = self.source:read(self.base + first, length)
    if not rec then return nil end
    local flags = rec:byte(1)
    local q = {
        difficulty = flags % 128,
        us = flags >= 128,
        year = u16(rec, 2),
        alts = {},
        wrong = {},
    }
    local alt_count, wrong_count = rec:byte(4), rec:byte(5)
    if alt_count > Core.MAX_ALTERNATES or wrong_count > Core.MAX_DISTRACTORS then return nil end
    local fields = 2 + alt_count + wrong_count
    local at = 6
    local list = {}
    for i = 1, fields do
        if at + 1 > length then return nil end
        local len = u16(rec, at)
        at = at + 2
        if at + len - 1 > length then return nil end
        list[i] = rec:sub(at, at + len - 1)
        at = at + len
    end
    q.clue, q.answer = list[1], list[2]
    for i = 1, alt_count do q.alts[i] = list[2 + i] end
    for i = 1, wrong_count do q.wrong[i] = list[2 + alt_count + i] end
    return q
end

--- Quizmaster-only questions carry no distractors, so only some of the pack can be played as multiple choice.
function Core.playableAsChoice(q) return #q.wrong >= Core.OPTIONS - 1 end

-- Pack state: one byte per question -------------------------------------------------------------------------

local State = {}
State.__index = State
Core.State = State

--- Opens the state file over a source of exactly `count` bytes, or returns nil when its length
-- disagrees with the pack (a replaced pack: the caller starts a fresh file).
function Core.openState(source, count)
    if count == 0 or source:size() ~= count then return nil end
    local s = setmetatable({ source = source, n = count, bytes = {}, seen = 0, flagged = 0 }, State)
    -- One pass answers both counts; reading is then from memory, writing goes through to the file.
    local at = 0
    while at < count do
        local want = math.min(4096, count - at)
        local chunk = source:read(at, want)
        if not chunk then return nil end
        for i = 1, want do
            local b = chunk:byte(i)
            s.bytes[at + i] = b
            if b % 2 == 1 then s.seen = s.seen + 1 end
            if math.floor(b / 2) % 2 == 1 then s.flagged = s.flagged + 1 end
        end
        at = at + want
    end
    return s
end

function State:count() return self.n end
function State:flags(index)
    if index < 0 or index >= self.n then return 0 end
    return self.bytes[index + 1]
end
function State:isSeen(index) return self:flags(index) % 2 == 1 end
function State:isFlagged(index) return math.floor(self:flags(index) / 2) % 2 == 1 end
function State:seenCount() return self.seen end
function State:flaggedCount() return self.flagged end

function State:setFlag(index, bit_value)
    if index < 0 or index >= self.n then return false end
    local old = self.bytes[index + 1]
    local new = bit.bor(old, bit_value)
    if new == old then return true end -- already set: no write
    if not self.source:write(index, string.char(new)) then return false end
    self.source:flush()
    self.bytes[index + 1] = new
    if bit_value == Core.SEEN and old % 2 == 0 then self.seen = self.seen + 1 end
    if bit_value == Core.FLAGGED and math.floor(old / 2) % 2 == 0 then self.flagged = self.flagged + 1 end
    return true
end

--- The undo HIDE needs: clears the bit and keeps the counts right.
function State:clearFlag(index, bit_value)
    if index < 0 or index >= self.n then return false end
    local old = self.bytes[index + 1]
    local new = bit.band(old, bit.bnot(bit_value) % 256)
    if new == old then return true end
    if not self.source:write(index, string.char(new)) then return false end
    self.source:flush()
    self.bytes[index + 1] = new
    if bit_value == Core.SEEN and old % 2 == 1 and self.seen > 0 then self.seen = self.seen - 1 end
    if bit_value == Core.FLAGGED and math.floor(old / 2) % 2 == 1 and self.flagged > 0 then self.flagged = self.flagged - 1 end
    return true
end

-- Random numbers -----------------------------------------------------------------------------------------------

local Rng = {}
Rng.__index = Rng
Core.Rng = Rng

--- xorshift32: deterministic and identical to the C++ on every platform, so a test can assert a sequence.
function Core.newRng(seed)
    seed = (seed or 1) % TWO32
    return setmetatable({ state = seed == 0 and 1 or seed }, Rng)
end

function Rng:next()
    local x = self.state
    x = bit.bxor(x, bit.lshift(x, 13))
    x = bit.bxor(x, bit.rshift(x, 17))
    x = bit.bxor(x, bit.lshift(x, 5))
    self.state = x % TWO32
    return self.state
end

function Rng:below(bound)
    if bound == 0 then return 0 end
    return self:next() % bound
end

function Rng:seed(s)
    s = s % TWO32
    self.state = s == 0 and 1 or s
end

-- Choosing the next question -----------------------------------------------------------------------------------------

--- Picks the next question index, preferring ones not yet served. Starts at a fresh random place on
-- every call (walking forward from the last pick served adjacent records: the pack is ordered by game
-- and category) and scans forward from there past flagged, seen, unreadable and filtered records.
-- @param opts { choice = bool (only questions with distractors), difficulty = 0 for any, us = bool (allow US centric) }
-- @return index (0-based) or nil
function Core.chooseQuestion(pack, state, rng, opts)
    local count = pack:count()
    if count == 0 then return nil end
    local start = rng:below(count)
    for pass = 0, 1 do
        for step = 0, count - 1 do
            local i = (start + step) % count
            local flags = state:flags(i)
            local flagged = math.floor(flags / 2) % 2 == 1
            if not flagged and not (pass == 0 and flags % 2 == 1) then
                local q = pack:read(i)
                if q
                    and (opts.us or not q.us)
                    and (not opts.choice or Core.playableAsChoice(q))
                    and ((opts.difficulty or 0) == 0 or q.difficulty == opts.difficulty) then
                    return i, q
                end
            end
        end
    end
    return nil
end

--- The four options for solo mode: the answer plus three of the stored distractors, shuffled.
-- Six may be stored and three are drawn, so replaying a question does not give the same four options.
-- @return { option = { a, b, c, d }, correct = 1..4 } or nil when the question has too few distractors
function Core.buildChoices(q, rng)
    if not Core.playableAsChoice(q) then return nil end
    local pool, n = {}, #q.wrong
    for i = 1, n do pool[i] = i end
    for i = 1, Core.OPTIONS - 1 do
        local j = i + rng:below(n - i + 1)
        pool[i], pool[j] = pool[j], pool[i]
    end
    local option = { q.answer }
    for i = 1, Core.OPTIONS - 1 do option[i + 1] = q.wrong[pool[i]] end
    -- The stored order has the answer first; shuffle all four so it does not settle into a slot.
    for i = Core.OPTIONS, 2, -1 do
        local j = rng:below(i) + 1
        option[i], option[j] = option[j], option[i]
    end
    local correct
    for i = 1, Core.OPTIONS do
        if option[i]:lower() == q.answer:lower() then correct = i end
    end
    return { option = option, correct = correct }
end

--- Case-insensitive (ASCII) match against the answer and the alternates: for the quizmaster, who
-- needs to know that "the Netherlands" and "Netherlands" are both right.
function Core.answerMatches(q, given)
    if type(given) ~= "string" then return false end
    local g = given:lower()
    if q.answer:lower() == g then return true end
    for _i, a in ipairs(q.alts) do
        if a:lower() == g then return true end
    end
    return false
end

-- A round's tally ---------------------------------------------------------------------------------------------------------

--- Deliberately not persisted: a bar game's score belongs to the evening.
function Core.newScore() return { asked = 0, right = 0 } end
function Core.record(score, correct)
    score.asked = score.asked + 1
    if correct then score.right = score.right + 1 end
end

-- Room on the device for a pack download ---------------------------------------------------------------------------------------

-- A deliberate over-estimate (the pack is about 6.6 MB and grows), never pinned to the current size.
Core.PACK_FREE_FLOOR_BYTES = 12 * 1024 * 1024

--- "ok", "unknown" (the device could not answer) or "toosmall". Unknown is not the same as full.
function Core.roomFor(query_ok, free_bytes, floor_bytes)
    if not query_ok then return "unknown" end
    return free_bytes < floor_bytes and "toosmall" or "ok"
end

-- Reports (kept on the device) ---------------------------------------------------------------------------------------------------

--- Why a question was hidden. `value` is the wire value of the C++ queue; solo_only rows only appear
-- in solo, us_only only when US questions are off.
Core.REASONS = {
    { label = "Wrong answer", value = 1, name = "wrong" },
    { label = "Makes no sense", value = 2, name = "nonsense" },
    { label = "The options give it away", value = 3, name = "giveaway", solo_only = true },
    { label = "More than one fits", value = 4, name = "ambiguous" },
    { label = "Out of date", value = 5, name = "outdated" },
    { label = "Broken text", value = 6, name = "broken" },
    { label = "Only locals know", value = 7, name = "regional" },
    { label = "This is a US question", value = 8, name = "us", us_only = true },
    { label = "Too hard", value = 9, name = "hard" },
    { label = "Too easy", value = 10, name = "easy" },
}

function Core.reasonRows(solo, us_hidden)
    local rows = {}
    for _i, r in ipairs(Core.REASONS) do
        if not (r.solo_only and not solo) and not (r.us_only and not us_hidden) then rows[#rows + 1] = r end
    end
    return rows
end

-- The published manifest and what this device holds ----------------------------------------------------------------------------------

local function validId(id)
    return type(id) == "string" and #id > 0 and #id <= 32 and not id:find("[^%w%._%-]")
end

--- A deliberately small reader for the ~100 byte flat JSON (id, count, bytes); a missing field makes the
-- manifest invalid rather than half-read.
function Core.parseManifest(json)
    local man = { valid = false }
    if type(json) ~= "string" or json == "" then return man end
    local id = json:match('"id"%s*:%s*"([^"]*)"')
    local count = json:match('"count"%s*:%s*(%d+)')
    local bytes = json:match('"bytes"%s*:%s*(%d+)')
    if not id or not count or not bytes or not validId(id) then return man end
    count, bytes = tonumber(count), tonumber(bytes)
    if count == 0 or bytes == 0 then return man end
    man.id, man.count, man.bytes, man.valid = id, count, bytes, true
    return man
end

--- What this card holds is only believed while its count and size still match the pack on disk.
function Core.metaValid(meta, actual_count, actual_bytes)
    return type(meta) == "table" and validId(meta.id) and meta.count == actual_count and meta.bytes == actual_bytes
end

--- "current", "newer", "unknown" (we hold a pack but not which build) or "nomanifest".
function Core.compare(held, published)
    if not published or not published.valid then return "nomanifest" end
    if not held then return "unknown" end
    return held.id == published.id and "current" or "newer"
end

return Core
