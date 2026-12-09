-- Pure-logic tests for Wordle: scoring, dates, archive formats, game, saves, record, keyboard.
--   tools/crossplay/shelf/run_core_test.sh tools/crossplay/shelf/tests/wordle_core_test.lua
-- Vectors are ported from host-tests/wordle/test_wordle.cpp.
local Core = require("shelf/items/wordle/core")
local Layout = require("shelf/items/wordle/layout")
local T = require("testlib")

local function marks(guess, answer)
    local s = ""
    for _i, m in ipairs(Core.score(guess, answer)) do
        s = s .. (m == Core.CORRECT and "C" or m == Core.PRESENT and "P" or ".")
    end
    return s
end

-- Scoring -------------------------------------------------------------------------------------------------
T.eq(marks("CIGAR", "CIGAR"), "CCCCC", "an exact guess is all correct")
T.eq(marks("CRANE", "PLANT"), "..CC.", "crane vs plant")
T.eq(marks("TULIP", "PLANT"), "P.P.P", "tulip vs plant")
T.eq(marks("GEESE", "THOSE"), "...CC", "repeated guess letter against one copy: exact match takes it")
T.eq(marks("KEBAB", "ABBEY"), ".PCPP", "two copies in the answer, one matched exactly")
T.eq(marks("ERASE", "SPEED"), "P..PP", "two copies in the answer, none exact: two presents, not three")
T.eq(marks("EERIE", "SPEED"), "PP...", "eerie vs speed")
T.eq(marks("QUICK", "PLANT"), ".....", "nothing in common")

-- Keys only climb ------------------------------------------------------------------------------------------------
do
    local key = Core.EMPTY
    key = Core.mergeKey(key, Core.ABSENT); T.eq(key, Core.ABSENT, "key goes absent")
    key = Core.mergeKey(key, Core.PRESENT); T.eq(key, Core.PRESENT, "key goes present")
    key = Core.mergeKey(key, Core.CORRECT); T.eq(key, Core.CORRECT, "key goes correct")
    key = Core.mergeKey(key, Core.PRESENT); key = Core.mergeKey(key, Core.ABSENT)
    T.eq(key, Core.CORRECT, "a key never climbs down")
end

-- Dates ----------------------------------------------------------------------------------------------------------------
T.eq(Core.dayIndex(2021, 6, 19), 0, "launch day is 0")
T.eq(Core.dayIndex(2021, 6, 20), 1, "day after launch")
T.eq(Core.dayIndex(2026, 9, 27), 1926, "NYT's days_since_launch for 2026-09-27")
T.eq(Core.dayIndex(2026, 9, 28), 1927, "NYT's days_since_launch for 2026-09-28")
T.eq(Core.dayIndex(2026, 12, 8), 1998, "NYT's days_since_launch for 2026-12-08 (fetched live)")
T.eq(Core.dayIndex(2021, 6, 18), -1, "before launch is negative")
T.eq(Core.dayIndex(2024, 3, 1) - Core.dayIndex(2024, 2, 28), 2, "leap year")
T.eq(Core.dayIndex(2025, 3, 1) - Core.dayIndex(2025, 2, 28), 1, "ordinary year")
do
    local ok = true
    for i = -10, 4999 do
        local y, m, d = Core.dateOfDay(i)
        if Core.dayIndex(y, m, d) ~= i then ok = false end
    end
    T.ok(ok, "dateOfDay and dayIndex round trip for 5000 days")
    local y, m, d = Core.dateOfDay(0)
    T.ok(y == 2021 and m == 6 and d == 19, "day 0 is 2021-06-19")
    T.eq(Core.daysInMonth(2024, 2), 29, "February 2024")
    T.eq(Core.daysInMonth(2026, 12), 31, "December")
    T.eq(Core.weekday(0), 6, "day 0 was a Saturday")
    T.eq(Core.weekday(Core.dayIndex(2026, 12, 9)), 3, "2026-12-09 is a Wednesday")
    T.eq(Core.todayIndex(os.time({ year = 2026, month = 12, day = 9, hour = 12 })), 1999, "today as a day index")
    T.eq(Core.todayIndex(os.time({ year = 2019, month = 1, day = 1, hour = 12 })), nil, "an unset clock gives no today")
end

-- Archive lines -----------------------------------------------------------------------------------------------------------
do
    local day, w = Core.parseAnswerLine("2021-06-19 CIGAR")
    T.ok(day == 0 and w == "CIGAR", "plain line")
    day, w = Core.parseAnswerLine("2021-06-20 rebut\r\n")
    T.ok(day == 1 and w == "REBUT", "CRLF and lower case")
    T.eq(Core.parseAnswerLine("2021-06-19 CIGARS"), nil, "six letters refused")
    T.eq(Core.parseAnswerLine("2021-06-19 CIG4R"), nil, "digit refused")
    T.eq(Core.parseAnswerLine("2021-6-19 CIGAR"), nil, "short date refused")
    T.eq(Core.parseAnswerLine("2021-13-19 CIGAR"), nil, "bad month refused")
    T.eq(Core.parseAnswerLine(""), nil, "empty refused")
end

-- NYT daily JSON -------------------------------------------------------------------------------------------------------------
do
    local body = '{"id":1848,"solution":"sloop","print_date":"2026-09-27","days_since_launch":1926,"editor":"Tracy Bennett"}'
    local day, w = Core.parseDailyJson(body)
    T.ok(day == 1926 and w == "SLOOP", "NYT json parsed")
    T.eq(Core.parseDailyJson('{"status":"ERROR"}'), nil, "error body refused")
    T.eq(Core.parseDailyJson('{"solution":"sloops","print_date":"2026-09-27"}'), nil, "six-letter solution refused")
    T.eq(Core.parseDailyJson(""), nil, "empty body refused")
    T.eq(Core.parseDailyJson(nil), nil, "nil body refused")
    day, w = Core.parseDailyJson('{"id":1521,"solution":"smoky","print_date":"2026-12-08","days_since_launch":1998,"editor":"Tracy Bennett"}')
    T.ok(day == 1998 and w == "SMOKY", "the live NYT answer parsed")
end

-- Answers file -------------------------------------------------------------------------------------------------------------------
do
    local file = ""
    T.eq(Core.lastKnownDay(file), -1, "empty file knows no day")
    file = Core.putAnswer(file, 0, "CIGAR")
    file = Core.putAnswer(file, 3, "HUMPH")
    T.eq(file, "CIGAR..........HUMPH", "gaps are dots")
    T.eq(Core.answerFor(file, 0), "CIGAR", "day 0")
    T.eq(Core.answerFor(file, 1), nil, "a gap is not an answer")
    T.eq(Core.answerFor(file, 4), nil, "past the end")
    T.eq(Core.answerFor(file, -1), nil, "negative day")
    T.eq(Core.lastKnownDay(file), 3, "last known day")
    file = Core.putAnswer(file, 1, "REBUT")
    T.eq(file, "CIGARREBUT.....HUMPH", "fills a gap")
    file = Core.putAnswer(file, -1, "XXXXX")
    T.eq(#file, 20, "negative day is ignored")
    local f2, n = Core.addAnswerLines("", "2021-06-19 CIGAR\n2021-06-20 REBUT\nnot a line\n2021-06-21 SISSY\r\n")
    T.eq(n, 3, "three good lines")
    T.eq(f2, "CIGARREBUTSISSY", "lines land on their days")
end

do
    T.eq(#Core.missingDays("CIGARREBUT....."), 0, "no gaps in a short complete file")
    local gaps = Core.missingDays("CIGAR.....HUMPH.....SLOOP")
    T.ok(#gaps == 2 and gaps[1] == 1 and gaps[2] == 3, "missing days are listed")
    T.eq(#Core.missingDays(""), 0, "empty file has no gaps")
end

-- Word list -------------------------------------------------------------------------------------------------------------------------
do
    local list, count = Core.buildWordList("slood\nabbey\ncigar\nabbey\nplant\nsloop\nbad\n\r\nkebab\n")
    T.eq(count, 6, "six unique five-letter words")
    T.eq(list, "ABBEYCIGARKEBABPLANTSLOODSLOOP", "sorted, upper case, no duplicates")
    T.ok(Core.isWord(list, count, "ABBEY"), "first word found")
    T.ok(Core.isWord(list, count, "SLOOP"), "last word found")
    T.ok(Core.isWord(list, count, "KEBAB"), "middle word found")
    T.ok(not Core.isWord(list, count, "AAAAA"), "before all")
    T.ok(not Core.isWord(list, count, "ZZZZZ"), "after all")
    T.ok(not Core.isWord(list, count, "PLANS"), "between words")
    T.ok(not Core.isWord(list, 0, "ABBEY"), "empty list")
end

-- The game ------------------------------------------------------------------------------------------------------------------------------
local function anyWord(word) return word ~= "XXXXX" end
local function typeWord(g, word) for i = 1, #word do g:type(word:sub(i, i)) end end
do
    local g = Core.newGame(1927, "PLANT")
    T.ok(not g:over() and g:guesses() == 0, "a new game is open")
    typeWord(g, "CRANES")
    T.ok(g:typed() == 5 and g.typing == "CRANE", "typing stops at five")
    T.ok(g:erase() and g:typed() == 4, "erase takes one back")
    T.eq(g:submit(anyWord), "short", "four letters is short")
    T.ok(g:type("E"), "typing again")
    local refused = Core.newGame(0, "PLANT")
    typeWord(refused, "XXXXX")
    T.eq(refused:submit(anyWord), "notaword", "a word the list refuses")
    T.ok(refused:guesses() == 0 and refused:typed() == 5, "stays in the row, nothing scored")
    T.eq(g:submit(anyWord), "scored", "a good guess is scored")
    T.ok(g:guesses() == 1 and g:typed() == 0, "one guess in, row cleared")
    T.ok(g:key("A") == Core.CORRECT and g:key("C") == Core.ABSENT and g:key("Z") == Core.EMPTY, "key states after crane")
    typeWord(g, "TULIP")
    g:submit(anyWord)
    T.eq(g:key("T"), Core.PRESENT, "T is present after tulip")
    typeWord(g, "PLANT")
    T.eq(g:submit(anyWord), "won", "the answer wins")
    T.ok(g:over() and g.status == "won" and g:guesses() == 3, "won in three")
    T.ok(not g:type("A") and not g:erase(), "no typing after the end")
    T.eq(g:submit(anyWord), "over", "no submitting after the end")
    T.eq(g:key("T"), Core.CORRECT, "T climbed to correct")

    local lost = Core.newGame(5, "PLANT")
    for _i = 1, 5 do
        typeWord(lost, "CRANE")
        T.eq(lost:submit(anyWord), "scored", "a miss is scored")
    end
    typeWord(lost, "CRANE")
    T.eq(lost:submit(anyWord), "lost", "six misses lose")
    T.ok(lost.status == "lost" and lost.answer == "PLANT", "lost keeps the answer")
    T.ok(not lost:type("A"), "no typing when lost")
    T.eq(g:type("a"), false, "lower case is not a letter key")
end

-- Saving -----------------------------------------------------------------------------------------------------------------------------------
do
    local g = Core.newGame(12, "PLANT")
    typeWord(g, "CRANE") g:submit(anyWord)
    typeWord(g, "TULIP") g:submit(anyWord)
    typeWord(g, "PL")
    T.eq(g:save(), "PLANT CRANE TULIP", "the row being typed is not saved")
    local back = Core.loadGame(12, g:save())
    T.ok(back ~= nil, "save loads")
    T.ok(back.day == 12 and back:guesses() == 2 and back:typed() == 0, "loaded fields")
    T.ok(back.marks[2][1] == Core.PRESENT and back:key("A") == Core.CORRECT, "marks and keys recomputed")
    local won = Core.loadGame(3, "PLANT CRANE PLANT")
    T.ok(won ~= nil and won.status == "won", "a finished game loads finished")
    T.eq(Core.loadGame(1, ""), nil, "empty refused")
    T.eq(Core.loadGame(1, "PLAN"), nil, "short refused")
    T.eq(Core.loadGame(1, "PLANT CRAN"), nil, "partial guess refused")
    T.eq(Core.loadGame(1, "PLANT CRANE,TULIP"), nil, "bad separator refused")
    T.eq(Core.loadGame(1, "PLANT CR4NE"), nil, "digit refused")
    T.eq(Core.loadGame(1, "PLANT PLANT CRANE"), nil, "guesses after the end refused")
    T.eq(Core.loadGame(1, nil), nil, "nil refused")
end

-- The record ---------------------------------------------------------------------------------------------------------------------------------
do
    local res = {}
    T.eq(Core.resultOf(res, 5), 0, "unplayed is 0")
    local D = Core.ON_THE_DAY
    Core.putResult(res, 10, D + 3); Core.putResult(res, 11, D + 4); Core.putResult(res, 12, D + 4)
    Core.putResult(res, 13, 2)
    Core.putResult(res, 14, D + Core.LOST)
    Core.putResult(res, 15, D + 1); Core.putResult(res, 16, D + 6)
    Core.putResult(res, 17, D + Core.STARTED)
    T.eq(Core.resultOf(res, 13), 2, "archive result stored")
    local s = Core.statsFor(res, 17)
    T.eq(s.played, 6, "archive win and open game are not counted")
    T.eq(s.won, 5, "five won on the day")
    T.ok(s.wins[1] == 1 and s.wins[3] == 1 and s.wins[4] == 2 and s.wins[6] == 1 and s.wins[2] == 0, "guess distribution")
    T.eq(s.streak, 2, "streak 15, 16; open today does not break it")
    local won = {} for k, v in pairs(res) do won[k] = v end
    Core.putResult(won, 17, D + 5)
    T.eq(Core.statsFor(won, 17).streak, 3, "winning today extends it")
    local lostToday = {} for k, v in pairs(res) do lostToday[k] = v end
    Core.putResult(lostToday, 17, D + Core.LOST)
    T.eq(Core.statsFor(lostToday, 17).streak, 0, "losing today ends it")
    T.eq(Core.statsFor(res, 18).streak, 0, "a missed day ends it")
    T.ok(Core.statsFor({}, 100).streak == 0 and Core.statsFor({}, 100).played == 0, "no results is safe")
    T.ok(Core.isFinished(D + 4) and Core.isFinished(Core.LOST) and not Core.isFinished(Core.STARTED) and not Core.isFinished(0), "isFinished")
end

-- Keyboard geometry -------------------------------------------------------------------------------------------------------------------------------
do
    for _i, dims in ipairs({ { 1072, 110 }, { 800, 90 }, { 600, 70 } }) do
        local k = Layout.keyboard(dims[1], 500, dims[2], 6, 15)
        local ok, count = true, 0
        for row = 1, 3 do
            local letters = Core.KEY_ROWS[row]
            for i = 1, #letters do
                local r = Layout.keyRect(k, row, i)
                if Layout.keyAt(k, r.x + r.w / 2, r.y + r.h / 2) ~= letters:sub(i, i) then ok = false end
                if Layout.keyAt(k, r.x + 1, r.y + 1) ~= letters:sub(i, i) then ok = false end
                if Layout.keyAt(k, r.x + r.w - 1, r.y + r.h - 1) ~= letters:sub(i, i) then ok = false end
                count = count + 1
            end
        end
        T.eq(count, 26, "26 letter keys (w " .. dims[1] .. ")")
        T.ok(ok, "tapping the middle and corners of every letter returns its letter (w " .. dims[1] .. ")")
        local e, d = Layout.enterRect(k), Layout.deleteRect(k)
        T.eq(Layout.keyAt(k, e.x + e.w / 2, e.y + e.h / 2), "ENTER", "enter key")
        T.eq(Layout.keyAt(k, d.x + d.w / 2, d.y + d.h / 2), "DEL", "delete key")
        T.eq(Layout.keyAt(k, 1, 1), nil, "outside the keys")
        T.eq(Layout.keyAt(k, k.rowLeft[1] - 3, k.top + 5), nil, "left of the first key")
        local last = Layout.keyRect(k, 1, 10)
        T.ok(last.x + last.w <= dims[1], "the keyboard fits the width")
        T.ok(d.x + d.w <= dims[1] and e.x >= 0, "enter and delete fit the width")
        -- no two keys overlap
        local overlap = false
        local rects = { e, d }
        for row = 1, 3 do for i = 1, #Core.KEY_ROWS[row] do rects[#rects + 1] = Layout.keyRect(k, row, i) end end
        for a = 1, #rects do for b = a + 1, #rects do
            local p, q = rects[a], rects[b]
            if p.x < q.x + q.w and q.x < p.x + p.w and p.y < q.y + q.h and q.y < p.y + p.h then overlap = true end
        end end
        T.ok(not overlap, "no two keys overlap (w " .. dims[1] .. ")")
    end
end

-- The real archive (optional: only when downloaded by the porting run) -------------------------------------------------------------------------------
do
    local dir = os.getenv("WORDLE_DATA") or "/home/ubuntu/scratch/2026-12-09-verta-games/netdata"
    local function read(name)
        local fh = io.open(dir .. "/" .. name, "rb")
        if not fh then return nil end
        local t = fh:read("*a")
        fh:close()
        return t
    end
    local era1, recent, valid = read("solutions-era1.txt"), read("solutions.txt"), read("valid.txt")
    if era1 and recent and valid then
        local file, n1 = Core.addAnswerLines("", era1)
        local n2
        file, n2 = Core.addAnswerLines(file, recent)
        local last = Core.lastKnownDay(file)
        print(string.format("REAL wordle: %d + %d answer lines, last day %d, file %d bytes", n1, n2, last, #file))
        T.eq(n1, 1689, "era1 file has 1689 answers")
        T.ok(n2 >= 300, "recent file has at least 300 answers")
        T.ok(last >= 1998, "answers reach 2026-12-08 or later")
        local gaps = Core.missingDays(file)
        print("REAL wordle: gaps in the mirror: " .. table.concat(gaps, ","))
        T.ok(#gaps <= 3, "at most a few days are missing from the mirror (they are filled from NYT)")
        T.eq(Core.answerFor(file, 0), "CIGAR", "day 0 is CIGAR")
        T.eq(Core.answerFor(file, 1926), "SLOOP", "day 1926 is SLOOP (NYT's own)")
        T.eq(Core.answerFor(file, 1998), "SMOKY", "day 1998 is SMOKY (NYT's own)")
        local list, count = Core.buildWordList(valid)
        T.eq(count, 14855, "valid.txt has 14,855 words")
        local allListed = true
        for day = 0, last do
            local a = Core.answerFor(file, day)
            if a and not Core.isWord(list, count, a) then allListed = false print("not listed:", day, Core.answerFor(file, day)) end
        end
        T.ok(allListed, "every answer is an accepted guess")
        T.ok(not Core.isWord(list, count, "ZZZZZ") and Core.isWord(list, count, "ABOUT"), "list lookups")
    else
        print("SKIP real wordle data checks (no files in " .. dir .. ")")
    end
end

T.done()
