--[[--
Connections rules, puzzle import and record keeping. Pure Lua (no KOReader requires).
Port of CrossPlay's ConnectionsCore, ConnectionsImport, ConnectionsPack (as a text cache),
ConnectionsResults and ConnectionsText.

The game: sixteen words, four hidden groups of four. Pick four, submit. Four wrong guesses and it
is over. "One away" tells you when three of your four belong together.

Groups are numbered 1..4 here (the C++ uses 0..3). A puzzle is
    { id = 1, date = 20230612, groups = { { level = 0..3 or -1, name = "...", members = { w1, w2, w3, w4 } }, ... x4 } }
]]

local Core = {}

Core.GROUPS = 4
Core.MEMBERS = 4
Core.TILES = 16
Core.MAX_MISTAKES = 4
Core.MAX_WORD_LEN = 32
Core.MAX_GROUP_LEN = 80
Core.LEVEL_UNKNOWN = -1

-- 2023-06-12, the first published puzzle: the origin of every result index.
Core.RESULTS_EPOCH = 20230612

-- Unsigned 32-bit helpers ---------------------------------------------------------------------

local TWO32 = 4294967296

-- a * b mod 2^32 without losing precision in a double.
local function mul32(a, b)
    local alo = a % 65536
    local ahi = (a - alo) / 65536
    local lo = alo * b
    local hi = ((ahi * b) % 65536) * 65536
    return (lo + hi) % TWO32
end

local function nextRandom(state)
    return (mul32(state, 1664525) + 1013904223) % TWO32
end

-- Same seed rule as the C++: the same puzzle always deals the same board.
function Core.seedFor(puzzle)
    local bit = require("bit")
    local mixed = bit.bxor(0x9E3779B9, mul32(puzzle.id or 0, 2654435761))
    return mixed % TWO32
end

-- The seed a SHUFFLE press moves to.
function Core.nextShuffleSeed(seed)
    return (mul32(seed, 1103515245) + 12345) % TWO32
end

-- Text folding (ConnectionsText.h) ------------------------------------------------------------

local LATIN1 = {
    "A", "A", "A", "A", "A", "A", "A", "C", "E", "E", "E", "E", "I", "I", "I", "I",
    "D", "N", "O", "O", "O", "O", "O", "x", "O", "U", "U", "U", "U", "Y", "P", "s",
    "a", "a", "a", "a", "a", "a", "a", "c", "e", "e", "e", "e", "i", "i", "i", "i",
    "d", "n", "o", "o", "o", "o", "o", "/", "o", "u", "u", "u", "u", "y", "p", "y",
}

--- The ASCII form of a codepoint: a string, "" for a codepoint to drop, or nil when it has none.
function Core.foldCodepoint(cp)
    if cp >= 0x20 and cp < 0x7F then return string.char(cp) end
    if cp == 0x2018 or cp == 0x2019 or cp == 0x02BC then return "'" end
    if cp == 0x201C or cp == 0x201D then return '"' end
    if cp == 0x2013 or cp == 0x2014 or cp == 0x2212 then return "-" end
    if cp == 0x2022 or cp == 0x25CF then return "*" end
    if cp == 0x00A0 then return " " end
    if cp == 0x2026 then return "..." end
    if cp == 0x00B0 then return " DEG" end
    if cp == 0x00DF then return "ss" end
    if cp == 0x00C6 then return "AE" end
    if cp == 0x00E6 then return "ae" end
    if cp >= 0x00C0 and cp <= 0x00FF then return LATIN1[cp - 0x00C0 + 1] end
    if cp == 0xFE0F or cp == 0x200D or cp == 0xFEFF then return "" end
    return nil
end

--- Folds a UTF-8 string to ASCII. Returns the text, or nil when something cannot be drawn (emoji).
function Core.foldText(s)
    if not s:find("[\128-\255]") then
        -- Fast path: plain ASCII, only control characters need care.
        if s:find("[%c]") then
            local out = {}
            for i = 1, #s do
                local f = Core.foldCodepoint(s:byte(i))
                if f then out[#out + 1] = f else return nil end
            end
            return table.concat(out)
        end
        return s
    end
    local out = {}
    local i, n = 1, #s
    while i <= n do
        local c = s:byte(i)
        local cp, len
        if c < 0x80 then cp, len = c, 1
        elseif c >= 0xF0 then cp, len = (c % 8) * 262144, 4
        elseif c >= 0xE0 then cp, len = (c % 16) * 4096, 3
        elseif c >= 0xC0 then cp, len = (c % 32) * 64, 2
        else return nil end
        if len >= 2 then
            local b2 = s:byte(i + 1) or 0
            if len == 2 then cp = cp + (b2 % 64)
            elseif len == 3 then cp = cp + (b2 % 64) * 64 + ((s:byte(i + 2) or 0) % 64)
            else cp = cp + (b2 % 64) * 4096 + ((s:byte(i + 2) or 0) % 64) * 64 + ((s:byte(i + 3) or 0) % 64) end
        end
        local f = Core.foldCodepoint(cp)
        if not f then return nil end
        out[#out + 1] = f
        i = i + len
    end
    return table.concat(out)
end

-- Playable check and import ---------------------------------------------------------------------

--- Every group has four members, no word is empty and no word repeats.
function Core.isPlayable(puzzle)
    if type(puzzle) ~= "table" or type(puzzle.groups) ~= "table" or #puzzle.groups ~= Core.GROUPS then return false end
    local seen = {}
    for g = 1, Core.GROUPS do
        local group = puzzle.groups[g]
        if type(group.name) ~= "string" or group.name == "" then return false end
        if type(group.members) ~= "table" or #group.members ~= Core.MEMBERS then return false end
        for m = 1, Core.MEMBERS do
            local w = group.members[m]
            if type(w) ~= "string" or w == "" or seen[w] then return false end
            seen[w] = true
        end
    end
    return true
end

local function parseDate(s)
    if type(s) ~= "string" then return 0 end
    local y, m, d = s:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
    if not y then return 0 end
    return tonumber(y) * 10000 + tonumber(m) * 100 + tonumber(d)
end

--- Turns the decoded archive (an array of puzzle objects) into playable puzzles.
-- Mirrors the C++ importer: curly quotes and accents are folded to ASCII, a puzzle holding anything
-- that cannot be folded (emoji) or a word over 32 characters is skipped.
-- @return puzzles (in source order), stats { accepted, skippedUnrenderable, skippedMalformed }
function Core.importArchive(list)
    local puzzles = {}
    local stats = { accepted = 0, skippedUnrenderable = 0, skippedMalformed = 0 }
    if type(list) ~= "table" then return puzzles, stats end
    for _i, raw in ipairs(list) do
        local unrenderable, malformed = false, false
        local puzzle = { id = 0, date = 0, groups = {} }
        if type(raw) ~= "table" or type(raw.answers) ~= "table" then
            malformed = true
        else
            local id = tonumber(raw.id) or 0
            puzzle.id = id < 0 and 0 or (id > 65535 and 65535 or math.floor(id))
            puzzle.date = parseDate(raw.date)
            for gi, answer in ipairs(raw.answers) do
                if gi > Core.GROUPS then malformed = true break end
                local group = { level = Core.LEVEL_UNKNOWN, name = "", members = {} }
                if type(answer) ~= "table" then malformed = true break end
                local level = tonumber(answer.level)
                if level and level >= 0 and level <= 3 then group.level = math.floor(level) end
                local name = Core.foldText(tostring(answer.group or ""))
                if not name then unrenderable = true else
                    if #name > Core.MAX_GROUP_LEN then name = name:sub(1, Core.MAX_GROUP_LEN) end
                    group.name = name
                end
                if type(answer.members) ~= "table" then malformed = true break end
                for mi, word in ipairs(answer.members) do
                    if mi > Core.MEMBERS then break end
                    local folded = Core.foldText(tostring(word))
                    if not folded then
                        unrenderable = true
                    elseif #folded > Core.MAX_WORD_LEN then
                        unrenderable = true -- a truncated tile would be a different word
                    else
                        group.members[mi] = folded
                    end
                end
                puzzle.groups[gi] = group
            end
        end
        if unrenderable then
            stats.skippedUnrenderable = stats.skippedUnrenderable + 1
        elseif malformed or puzzle.date == 0 or not Core.isPlayable(puzzle) then
            stats.skippedMalformed = stats.skippedMalformed + 1
        else
            stats.accepted = stats.accepted + 1
            puzzles[#puzzles + 1] = puzzle
        end
    end
    -- The archive is published oldest first, but make sure: sorted by date, no repeated dates.
    table.sort(puzzles, function(a, b) return a.date < b.date end)
    local unique = {}
    for _i, p in ipairs(puzzles) do
        if #unique == 0 or unique[#unique].date ~= p.date then unique[#unique + 1] = p end
    end
    stats.accepted = #unique
    return unique, stats
end

-- Text cache -------------------------------------------------------------------------------------
-- Line 1 is "CXT1". Then one puzzle per line, tab separated:
-- id, date, then for each group: level, name, member1..member4.

Core.CACHE_MAGIC = "CXT1"

local function clean(s) return (s:gsub("[\t\r\n]", " ")) end

function Core.encodeCache(puzzles)
    local lines = { Core.CACHE_MAGIC }
    for _i, p in ipairs(puzzles) do
        local f = { tostring(p.id), tostring(p.date) }
        for g = 1, Core.GROUPS do
            local group = p.groups[g]
            f[#f + 1] = tostring(group.level)
            f[#f + 1] = clean(group.name)
            for m = 1, Core.MEMBERS do f[#f + 1] = clean(group.members[m]) end
        end
        lines[#lines + 1] = table.concat(f, "\t")
    end
    return table.concat(lines, "\n") .. "\n"
end

--- Reads the text cache back. Returns the puzzle list, or nil and a reason.
function Core.decodeCache(text)
    if type(text) ~= "string" then return nil, "no data" end
    local puzzles = {}
    local first = true
    for line in text:gmatch("[^\n]+") do
        if first then
            if line ~= Core.CACHE_MAGIC then return nil, "unknown cache format" end
            first = false
        else
            local f = {}
            for field in (line .. "\t"):gmatch("([^\t]*)\t") do f[#f + 1] = field end
            if #f ~= 2 + Core.GROUPS * 6 then return nil, "damaged cache" end
            local p = { id = tonumber(f[1]), date = tonumber(f[2]), groups = {} }
            local at = 3
            for g = 1, Core.GROUPS do
                local group = { level = tonumber(f[at]) or -1, name = f[at + 1], members = {} }
                for m = 1, Core.MEMBERS do group.members[m] = f[at + 1 + m] end
                p.groups[g] = group
                at = at + 6
            end
            if not (p.id and p.date and Core.isPlayable(p)) then return nil, "damaged cache" end
            puzzles[#puzzles + 1] = p
        end
    end
    if first or #puzzles == 0 then return nil, "empty cache" end
    return puzzles
end

-- Calendar and result arithmetic (ConnectionsResults.cpp) --------------------------------------

local function isLeap(y) return (y % 4 == 0 and y % 100 ~= 0) or y % 400 == 0 end

local DAYS = { 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 }

local function validDate(y, m, d)
    if y < 1970 or y > 3000 or m < 1 or m > 12 or d < 1 then return false end
    local limit = (m == 2 and isLeap(y)) and 29 or DAYS[m]
    return d <= limit
end

-- Howard Hinnant's days_from_civil.
local function civilDays(y, m, d)
    if m <= 2 then y = y - 1 end
    local era = math.floor((y >= 0 and y or y - 399) / 400)
    local yoe = y - era * 400
    local mp = m + (m > 2 and -3 or 9)
    local doy = math.floor((153 * mp + 2) / 5) + d - 1
    local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
    return era * 146097 + doe - 719468
end
Core.civilDays = civilDays

local function split(date)
    return math.floor(date / 10000), math.floor(date / 100) % 100, date % 100
end
Core.splitDate = split

function Core.daysInMonth(year, month)
    if month < 1 or month > 12 or year < 1970 or year > 3000 then return 0 end
    if month == 2 and isLeap(year) then return 29 end
    return DAYS[month]
end

--- Days between two YYYYMMDD dates, or -1 if either is not a real date or `to` is earlier.
function Core.daysBetween(from, to)
    local fy, fm, fd = split(from)
    local ty, tm, td = split(to)
    if not validDate(fy, fm, fd) or not validDate(ty, tm, td) then return -1 end
    local diff = civilDays(ty, tm, td) - civilDays(fy, fm, fd)
    if diff < 0 then return -1 end
    return diff
end

--- 0 = Sunday .. 6 = Saturday, or -1 for a malformed date.
function Core.dayOfWeek(date)
    local y, m, d = split(date)
    if not validDate(y, m, d) then return -1 end
    return (civilDays(y, m, d) % 7 + 4) % 7
end

function Core.resultIndex(date) return Core.daysBetween(Core.RESULTS_EPOCH, date) end

--- Today as YYYYMMDD from the device clock; 99999999 (so "the newest puzzle") for an unset clock.
function Core.today(now)
    now = now or os.time()
    local t = os.date("*t", now)
    if t.year < 2025 then return 99999999 end
    return t.year * 10000 + t.month * 100 + t.day
end

--- One byte per puzzle: low 3 bits mistakes, 0x08 played, 0x10 lost, 0x20 hardest group first.
function Core.encodeRecord(rec)
    if not rec.played then return 0 end
    local byte = math.min(rec.mistakes or 0, 4)
    byte = byte + 0x08
    if rec.lost then byte = byte + 0x10 end
    if rec.hardestFirst then byte = byte + 0x20 end
    return byte
end

function Core.decodeRecord(byte)
    byte = byte or 0
    local rec = { played = false, lost = false, mistakes = 0, hardestFirst = false }
    if byte % 16 < 8 then return rec end
    rec.played = true
    rec.mistakes = math.min(byte % 8, 4)
    rec.lost = math.floor(byte / 16) % 2 == 1
    rec.hardestFirst = math.floor(byte / 32) % 2 == 1
    return rec
end

Core.DAY_UNPLAYED, Core.DAY_WON, Core.DAY_PERFECT, Core.DAY_LOST = 0, 1, 2, 3

--- Everything the menu says about your record. `results` maps result index -> record byte.
-- The streak counts back from the newest puzzle held, and skips that day when it is still unplayed.
function Core.summarise(results, newestIndex)
    local summary = { played = 0, perfect = 0, streak = 0, recent = {}, newestPlayed = false, newestMistakes = 0 }
    for i = 1, 16 do summary.recent[i] = Core.DAY_UNPLAYED end
    local function at(index)
        if not index or index < 0 then return Core.decodeRecord(0) end
        return Core.decodeRecord(results[index])
    end
    for _index, byte in pairs(results) do
        local rec = Core.decodeRecord(byte)
        if rec.played then
            summary.played = summary.played + 1
            if not rec.lost and rec.mistakes == 0 then summary.perfect = summary.perfect + 1 end
        end
    end
    local newest = at(newestIndex)
    summary.newestPlayed = newest.played
    summary.newestMistakes = newest.mistakes
    if newestIndex and newestIndex >= 0 then
        local from = newestIndex
        if not newest.played then from = from - 1 end
        for i = from, 0, -1 do
            local rec = at(i)
            if not rec.played or rec.lost then break end
            summary.streak = summary.streak + 1
        end
        for i = 0, 15 do
            local rec = at(newestIndex - 15 + i)
            if rec.played then
                summary.recent[i + 1] = rec.lost and Core.DAY_LOST or (rec.mistakes == 0 and Core.DAY_PERFECT or Core.DAY_WON)
            end
        end
    end
    return summary
end

-- The archive index ----------------------------------------------------------------------------------

--- An index over a sorted puzzle list: exact date and "newest on or before".
function Core.index(puzzles)
    local idx = { puzzles = puzzles, byDate = {} }
    for i, p in ipairs(puzzles) do idx.byDate[p.date] = i end
    function idx:count() return #self.puzzles end
    function idx:indexOfDate(date) return self.byDate[date] end
    function idx:indexOnOrBefore(date)
        local lo, hi, best = 1, #self.puzzles, nil
        while lo <= hi do
            local mid = math.floor((lo + hi) / 2)
            if self.puzzles[mid].date <= date then best = mid lo = mid + 1 else hi = mid - 1 end
        end
        return best
    end
    function idx:firstDate() return self.puzzles[1] and self.puzzles[1].date or 0 end
    function idx:lastDate() return self.puzzles[#self.puzzles] and self.puzzles[#self.puzzles].date or 0 end
    return idx
end

-- The game ----------------------------------------------------------------------------------------------

local Game = {}
Game.__index = Game
Core.Game = Game

--- A fresh game. `seed` fixes the tile order, so leaving and coming back shows the same board.
function Core.newGame(puzzle, seed)
    local g = setmetatable({}, Game)
    g.puzzle = puzzle
    g:reset(seed)
    return g
end

function Game:reset(seed)
    self.tiles = Core.TILES
    self.selected = 0
    self.solved = 0
    self.mistakes = 0
    self.result = "playing"
    self.chosen = {}
    self.solvedOrder = {}
    self.guessed = {}
    self.order = {}
    for i = 1, Core.TILES do self.order[i] = i - 1 end
    self:shuffle(seed or 0)
end

function Game:groupOf(slot) return math.floor(self.order[slot] / Core.MEMBERS) + 1 end

function Game:tileWord(index)
    if index < 1 or index > self.tiles then return "" end
    local packed = self.order[index]
    return self.puzzle.groups[math.floor(packed / Core.MEMBERS) + 1].members[packed % Core.MEMBERS + 1]
end

function Game:tileGroup(index)
    if index < 1 or index > self.tiles then return -1 end
    return self:groupOf(index)
end

function Game:isSelected(index) return self.chosen[index] == true end
function Game:selectedCount() return self.selected end
function Game:canSubmit() return self.selected == Core.MEMBERS and self.result == "playing" end
function Game:mistakesLeft() return Core.MAX_MISTAKES - self.mistakes end

function Game:toggleTile(index)
    if index < 1 or index > self.tiles or self.result ~= "playing" then return end
    if self.chosen[index] then
        self.chosen[index] = nil
        self.selected = self.selected - 1
        return
    end
    if self.selected >= Core.MEMBERS then return end -- a fifth tap is a no-op
    self.chosen[index] = true
    self.selected = self.selected + 1
end

function Game:deselectAll()
    self.chosen = {}
    self.selected = 0
end

function Game:removeSolvedGroup(group)
    local kept = {}
    for i = 1, self.tiles do
        if self:groupOf(i) ~= group then kept[#kept + 1] = self.order[i] end
    end
    for i = 1, #kept do self.order[i] = kept[i] end
    for i = #kept + 1, Core.TILES do self.order[i] = nil end
    self.tiles = #kept
    self:deselectAll()
end

-- A mask over the puzzle's packed (group, member) positions, not board slots, so a shuffle cannot
-- turn a repeated guess into a new one.
function Game:selectionMask()
    local mask = 0
    for i = 1, self.tiles do
        if self.chosen[i] then mask = mask + 2 ^ self.order[i] end
    end
    return mask
end

function Game:selectionAlreadyGuessed()
    if self.selected ~= Core.MEMBERS then return false end
    local mask = self:selectionMask()
    for _i, m in ipairs(self.guessed) do
        if m == mask then return true end
    end
    return false
end

--- Judges the selection. Returns "invalid", "already", "solved", "one_away" or "wrong".
function Game:submit()
    if not self:canSubmit() then return "invalid" end
    if self:selectionAlreadyGuessed() then return "already" end
    if #self.guessed < 8 then self.guessed[#self.guessed + 1] = self:selectionMask() end
    local per = { 0, 0, 0, 0 }
    for i = 1, self.tiles do
        if self.chosen[i] then
            local g = self:groupOf(i)
            per[g] = per[g] + 1
        end
    end
    local best, bestGroup = 0, 1
    for g = 1, Core.GROUPS do
        if per[g] > best then best, bestGroup = per[g], g end
    end
    if best == Core.MEMBERS then
        self.solved = self.solved + 1
        self.solvedOrder[self.solved] = bestGroup
        self:removeSolvedGroup(bestGroup)
        if self.solved == Core.GROUPS then self.result = "won" end
        return "solved"
    end
    self.mistakes = self.mistakes + 1
    if self.mistakes >= Core.MAX_MISTAKES then self.result = "lost" end
    return best == Core.MEMBERS - 1 and "one_away" or "wrong"
end

--- Reorders the unsolved tiles (Fisher-Yates, same LCG as the C++). Clears the selection.
function Game:shuffle(seed)
    self.seed = seed
    local state = seed
    for i = self.tiles, 2, -1 do
        state = nextRandom(state)
        local j = (state % i) + 1
        self.order[i], self.order[j] = self.order[j], self.order[i]
    end
    self:deselectAll()
end

function Game:revealedCount()
    return self.result == "lost" and Core.GROUPS or self.solved
end

--- The index-th revealed group: found ones in the order found, then (after a loss) the rest.
function Game:solvedGroup(index)
    local p = self.puzzle
    if self.result == "lost" then
        if index <= self.solved then return p.groups[self.solvedOrder[index]] end
        local seen = self.solved
        for g = 1, Core.GROUPS do
            local found = false
            for s = 1, self.solved do
                if self.solvedOrder[s] == g then found = true end
            end
            if not found then
                seen = seen + 1
                if seen == index then return p.groups[g] end
            end
        end
        return p.groups[1]
    end
    local clamped = index < 1 and 1 or (index > self.solved and math.max(self.solved, 1) or index)
    return p.groups[self.solvedOrder[clamped] or 1]
end

--- Plain data to resume exactly: tile order, solved groups, mistakes and the guess history.
function Game:save()
    local solvedOrder, guessed = {}, {}
    for i = 1, self.solved do solvedOrder[i] = self.solvedOrder[i] end
    for i, m in ipairs(self.guessed) do guessed[i] = m end
    return { seed = self.seed, solved = solvedOrder, mistakes = self.mistakes, guessed = guessed }
end

--- Restores a save. Returns false (and leaves a fresh board) when it does not fit the puzzle.
function Game:restore(state)
    if type(state) ~= "table" or type(state.solved) ~= "table" then return false end
    local count = #state.solved
    local mistakes = tonumber(state.mistakes) or 0
    if count > Core.GROUPS or mistakes < 0 or mistakes > Core.MAX_MISTAKES then return false end
    local used = {}
    for i = 1, count do
        local g = state.solved[i]
        if type(g) ~= "number" or g < 1 or g > Core.GROUPS or used[g] then return false end
        used[g] = true
    end
    self:reset(tonumber(state.seed) or 0)
    for i = 1, count do
        self.solvedOrder[i] = state.solved[i]
        self.solved = i
        self:removeSolvedGroup(state.solved[i])
    end
    self.mistakes = mistakes
    self.guessed = {}
    for i, m in ipairs(state.guessed or {}) do
        if i <= 8 and type(m) == "number" then self.guessed[i] = m end
    end
    if self.solved == Core.GROUPS then self.result = "won"
    elseif self.mistakes >= Core.MAX_MISTAKES then self.result = "lost" end
    return true
end

return Core
