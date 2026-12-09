--[[--
Wordle rules, answer archive formats and record keeping. Pure Lua (no KOReader requires).
Port of CrossPlay's WordleCore. The same word as the New York Times Wordle each day: day 0 is
2021-06-19. Answers and the accepted-guess list are downloaded once (see screen.lua) and then kept.

Marks: Core.EMPTY < TYPED < ABSENT < PRESENT < CORRECT (a key only ever climbs this ladder).
]]

local Core = {}

Core.LETTERS = 5
Core.ROWS = 6
Core.EMPTY, Core.TYPED, Core.ABSENT, Core.PRESENT, Core.CORRECT = 0, 1, 2, 3, 4

-- Result bytes, one per day: 0 never opened, 1..6 solved in that many, 7 lost, 8 opened and left.
-- 128 is added when the result was reached on the puzzle's own date (what the record counts).
Core.LOST = 7
Core.STARTED = 8
Core.ON_THE_DAY = 128

Core.KEY_ROWS = { "QWERTYUIOP", "ASDFGHJKL", "ZXCVBNM" }

-- Scoring --------------------------------------------------------------------------------------------

--- Marks for one guess, repeated letters handled like the original: exact matches first, then each
-- remaining copy of a letter in the answer marks at most one more copy in the guess.
-- @return array of five marks (Core.ABSENT / PRESENT / CORRECT)
function Core.score(guess, answer)
    local out, spare = {}, {}
    for i = 1, Core.LETTERS do
        local g, a = guess:sub(i, i), answer:sub(i, i)
        if g == a then
            out[i] = Core.CORRECT
        else
            out[i] = Core.ABSENT
            spare[a] = (spare[a] or 0) + 1
        end
    end
    for i = 1, Core.LETTERS do
        if out[i] ~= Core.CORRECT then
            local g = guess:sub(i, i)
            if (spare[g] or 0) > 0 then
                out[i] = Core.PRESENT
                spare[g] = spare[g] - 1
            end
        end
    end
    return out
end

function Core.mergeKey(key, mark)
    if mark > key then return mark end
    return key
end

-- Dates --------------------------------------------------------------------------------------------------

-- Howard Hinnant's days_from_civil: days since 1970-01-01.
local function daysFromCivil(y, m, d)
    if m <= 2 then y = y - 1 end
    local era = math.floor((y >= 0 and y or y - 399) / 400)
    local yoe = y - era * 400
    local doy = math.floor((153 * (m + (m > 2 and -3 or 9)) + 2) / 5) + d - 1
    local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
    return era * 146097 + doe - 719468
end

local LAUNCH = daysFromCivil(2021, 6, 19)

--- Day 0 is 2021-06-19. A date before it comes back negative.
function Core.dayIndex(year, month, day)
    return daysFromCivil(year, month, day) - LAUNCH
end

function Core.dateOfDay(index)
    local z = index + LAUNCH + 719468
    local era = math.floor((z >= 0 and z or z - 146096) / 146097)
    local doe = z - era * 146097
    local yoe = math.floor((doe - math.floor(doe / 1460) + math.floor(doe / 36524) - math.floor(doe / 146096)) / 365)
    local doy = doe - (365 * yoe + math.floor(yoe / 4) - math.floor(yoe / 100))
    local mp = math.floor((5 * doy + 2) / 153)
    local day = doy - math.floor((153 * mp + 2) / 5) + 1
    local month = mp < 10 and mp + 3 or mp - 9
    local year = yoe + era * 400 + (month <= 2 and 1 or 0)
    return year, month, day
end

function Core.daysInMonth(year, month)
    local nextY, nextM = year, month + 1
    if nextM > 12 then nextM, nextY = 1, year + 1 end
    return daysFromCivil(nextY, nextM, 1) - daysFromCivil(year, month, 1)
end

--- 0 = Sunday .. 6 = Saturday (day 0, 2021-06-19, was a Saturday).
function Core.weekday(index)
    return ((index % 7) + 6) % 7
end

--- The device's local date as a day index; an unset clock (before 2025) gives nil.
function Core.todayIndex(now)
    local t = os.date("*t", now or os.time())
    if t.year < 2025 then return nil end
    return Core.dayIndex(t.year, t.month, t.day)
end

-- Archive lines and files --------------------------------------------------------------------------------

local function upperWord(s)
    if #s ~= Core.LETTERS or s:find("[^A-Za-z]") then return nil end
    return s:upper()
end

local function isoDate(s)
    local y, m, d = s:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
    if not y then return nil end
    y, m, d = tonumber(y), tonumber(m), tonumber(d)
    if m < 1 or m > 12 or d < 1 or d > 31 then return nil end
    return Core.dayIndex(y, m, d)
end

--- One line of the answer archive, "YYYY-MM-DD WORD" (CR and trailing spaces allowed).
-- @return day index, WORD or nil
function Core.parseAnswerLine(line)
    line = line:gsub("[\r\n ]+$", "")
    if #line ~= 16 or line:sub(11, 11) ~= " " then return nil end
    local day = isoDate(line:sub(1, 10))
    local word = upperWord(line:sub(12))
    if not day or not word then return nil end
    return day, word
end

--- NYT's per-day JSON: reads "print_date" and "solution" and nothing else.
function Core.parseDailyJson(body)
    if type(body) ~= "string" then return nil end
    local date = body:match('"print_date"%s*:%s*"([^"]*)"')
    local solution = body:match('"solution"%s*:%s*"([^"]*)"')
    if not date or not solution or #date ~= 10 or #solution ~= Core.LETTERS then return nil end
    local day, word = isoDate(date), upperWord(solution)
    if not day or not word then return nil end
    return day, word
end

--- The answers file is five bytes per day from day 0, "." for a day not known.
function Core.putAnswer(file, day, word)
    if day < 0 then return file end
    local at = day * Core.LETTERS
    if #file < at + Core.LETTERS then file = file .. ("."):rep(at + Core.LETTERS - #file) end
    return file:sub(1, at) .. word .. file:sub(at + Core.LETTERS + 1)
end

function Core.answerFor(file, day)
    if day < 0 then return nil end
    local at = day * Core.LETTERS
    if #file < at + Core.LETTERS then return nil end
    return upperWord(file:sub(at + 1, at + Core.LETTERS))
end

--- The last day the file knows, or -1.
function Core.lastKnownDay(file)
    for day = math.floor(#file / Core.LETTERS) - 1, 0, -1 do
        if Core.answerFor(file, day) then return day end
    end
    return -1
end

--- Days from 0 to the last known day that have no answer (the mirror sometimes skips one).
function Core.missingDays(file)
    local missing = {}
    for day = 0, Core.lastKnownDay(file) do
        if not Core.answerFor(file, day) then missing[#missing + 1] = day end
    end
    return missing
end

--- Adds every answer line in `text` to the answers file. Returns the file and how many lines were good.
function Core.addAnswerLines(file, text)
    local n = 0
    for line in text:gmatch("[^\n]+") do
        local day, word = Core.parseAnswerLine(line)
        if day then
            file = Core.putAnswer(file, day, word)
            n = n + 1
        end
    end
    return file, n
end

--- The accepted guesses from valid.txt as one sorted string of five-letter upper-case words.
function Core.buildWordList(text)
    local words, seen = {}, {}
    for line in text:gmatch("[^\n]+") do
        local w = upperWord((line:gsub("[\r ]+$", "")))
        if w and not seen[w] then
            seen[w] = true
            words[#words + 1] = w
        end
    end
    table.sort(words)
    return table.concat(words), #words
end

--- Binary search over the sorted word string.
function Core.isWord(list, count, word)
    local lo, hi = 0, count
    while lo < hi do
        local mid = lo + math.floor((hi - lo) / 2)
        local at = mid * Core.LETTERS
        local w = list:sub(at + 1, at + Core.LETTERS)
        if w == word then return true end
        if w < word then lo = mid + 1 else hi = mid end
    end
    return false
end

-- The game -------------------------------------------------------------------------------------------------------

local Game = {}
Game.__index = Game
Core.Game = Game

function Core.newGame(day, answer)
    local g = setmetatable({}, Game)
    g:start(day, answer)
    return g
end

function Game:start(day, answer)
    self.day = day
    self.answer = answer
    self.rows = {}        -- submitted words
    self.marks = {}       -- marks per submitted word
    self.keys = {}        -- letter -> best mark
    self.typing = ""
    self.status = "playing"
end

function Game:over() return self.status ~= "playing" end
function Game:guesses() return #self.rows end
function Game:key(letter) return self.keys[letter] or Core.EMPTY end
function Game:typed() return #self.typing end

function Game:type(letter)
    if self:over() or #self.typing >= Core.LETTERS or not letter:match("^[A-Z]$") then return false end
    self.typing = self.typing .. letter
    return true
end

function Game:erase()
    if self:over() or #self.typing == 0 then return false end
    self.typing = self.typing:sub(1, -2)
    return true
end

function Game:apply(guess)
    local marks = Core.score(guess, self.answer)
    self.rows[#self.rows + 1] = guess
    self.marks[#self.marks + 1] = marks
    for i = 1, Core.LETTERS do
        local c = guess:sub(i, i)
        self.keys[c] = Core.mergeKey(self.keys[c] or Core.EMPTY, marks[i])
    end
    if guess == self.answer then
        self.status = "won"
    elseif #self.rows == Core.ROWS then
        self.status = "lost"
    end
end

--- `isWord(word)` answers for a whole five-letter word. The row is kept as typed on "short" and
-- "notaword" so the player can correct it.
-- @return "over", "short", "notaword", "scored", "won" or "lost"
function Game:submit(isWord)
    if self:over() then return "over" end
    if #self.typing < Core.LETTERS then return "short" end
    if not isWord(self.typing) then return "notaword" end
    self:apply(self.typing)
    self.typing = ""
    if self.status == "won" then return "won" end
    if self.status == "lost" then return "lost" end
    return "scored"
end

--- "ANSWER GUESS GUESS": marks and keys are recomputed on load, so a save cannot disagree with the rules.
function Game:save()
    local out = { self.answer }
    for _i, r in ipairs(self.rows) do out[#out + 1] = r end
    return table.concat(out, " ")
end

--- Loads a saved game. Returns the game or nil for anything malformed (never half-loaded).
function Core.loadGame(day, text)
    if type(text) ~= "string" or #text < Core.LETTERS then return nil end
    local answer = upperWord(text:sub(1, Core.LETTERS))
    if not answer then return nil end
    local g = Core.newGame(day, answer)
    local at = Core.LETTERS + 1
    while at <= #text and not g:over() do
        if text:sub(at, at) ~= " " or at + Core.LETTERS > #text then return nil end
        local guess = upperWord(text:sub(at + 1, at + Core.LETTERS))
        if not guess then return nil end
        g:apply(guess)
        at = at + 1 + Core.LETTERS
    end
    if at ~= #text + 1 then return nil end
    return g
end

-- Results and the record ---------------------------------------------------------------------------------------------

function Core.resultOf(results, day) return results[day] or 0 end
function Core.putResult(results, day, value) if day >= 0 then results[day] = value end end
function Core.resultValue(byte) return (byte or 0) % 128 end
function Core.onTheDay(byte) return (byte or 0) >= 128 end

function Core.isFinished(byte)
    local v = Core.resultValue(byte)
    return (v >= 1 and v <= Core.ROWS) or v == Core.LOST
end

--- Played, won, current streak and the guess distribution. Only results reached on the day count;
-- the streak runs back from `today`, or from yesterday while today is still unfinished.
function Core.statsFor(results, today)
    local stats = { played = 0, won = 0, streak = 0, wins = { 0, 0, 0, 0, 0, 0 } }
    for _day, r in pairs(results) do
        if Core.onTheDay(r) then
            local v = Core.resultValue(r)
            if v >= 1 and v <= Core.ROWS then
                stats.played = stats.played + 1
                stats.won = stats.won + 1
                stats.wins[v] = stats.wins[v] + 1
            elseif v == Core.LOST then
                stats.played = stats.played + 1
            end
        end
    end
    local function wonOnTheDay(day)
        local r = results[day] or 0
        local v = Core.resultValue(r)
        return Core.onTheDay(r) and v >= 1 and v <= Core.ROWS
    end
    local day = today
    if not wonOnTheDay(day) then
        if Core.resultValue(results[day]) == Core.LOST then return stats end -- lost today: the streak is over
        day = day - 1                                                          -- today still open
    end
    while day >= 0 and wonOnTheDay(day) do
        stats.streak = stats.streak + 1
        day = day - 1
    end
    return stats
end

return Core
