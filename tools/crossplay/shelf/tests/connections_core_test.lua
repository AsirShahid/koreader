-- Pure-logic tests for Connections: rules, import, cache, results. Run with:
--   tools/crossplay/shelf/run_core_test.sh tools/crossplay/shelf/tests/connections_core_test.lua
-- Vectors are ported from host-tests/connections (test_connections.cpp, test_pack.cpp).
local Core = require("shelf/items/connections/core")
local T = require("testlib")

local function samplePuzzle()
    local names = { "WET WEATHER", "NBA TEAMS", "KEYBOARD KEYS", "PALINDROMES" }
    local words = {
        { "HAIL", "RAIN", "SLEET", "SNOW" },
        { "BUCKS", "HEAT", "JAZZ", "NETS" },
        { "OPTION", "RETURN", "SHIFT", "TAB" },
        { "KAYAK", "LEVEL", "MOM", "RACECAR" },
    }
    local p = { id = 1, date = 20230612, groups = {} }
    for g = 1, 4 do p.groups[g] = { level = g - 1, name = names[g], members = words[g] } end
    return p
end

local function selectGroup(game, group)
    game:deselectAll()
    for i = 1, game.tiles do
        if game:tileGroup(i) == group then game:toggleTile(i) end
    end
end

local function selectMixed(game, group, count)
    game:deselectAll()
    local taken = 0
    for i = 1, game.tiles do
        if taken >= count then break end
        if game:tileGroup(i) == group then game:toggleTile(i) taken = taken + 1 end
    end
    for i = 1, game.tiles do
        if game.selected >= 4 then break end
        if game:tileGroup(i) ~= group and not game:isSelected(i) then game:toggleTile(i) end
    end
end

local function selectWrongVariant(game, variant)
    game:deselectAll()
    local groups, seen = {}, {}
    for i = 1, game.tiles do
        local g = game:tileGroup(i)
        if not seen[g] then seen[g] = true groups[#groups + 1] = g end
    end
    if #groups < 2 then return end
    local a, b = groups[1], groups[2]
    local takenA, skipA = 0, variant % 2
    for i = 1, game.tiles do
        if takenA >= 2 then break end
        if game:tileGroup(i) == a then
            if skipA > 0 then skipA = skipA - 1 else game:toggleTile(i) takenA = takenA + 1 end
        end
    end
    local takenB, skipB = 0, math.floor(variant / 2) % 2
    for i = 1, game.tiles do
        if takenB >= 2 then break end
        if game:tileGroup(i) == b then
            if skipB > 0 then skipB = skipB - 1 else game:toggleTile(i) takenB = takenB + 1 end
        end
    end
end

local function boardWords(game)
    local t = {}
    for i = 1, game.tiles do t[i] = game:tileWord(i) end
    return t
end

local function selectedWords(game)
    local t = {}
    for i = 1, game.tiles do if game:isSelected(i) then t[#t + 1] = game:tileWord(i) end end
    return t
end

local function selectWords(game, words)
    game:deselectAll()
    for _i, w in ipairs(words) do
        for i = 1, game.tiles do
            if game:tileWord(i) == w then game:toggleTile(i) break end
        end
    end
end

local function joined(t) return table.concat(t, ",") end

-- Fresh board ------------------------------------------------------------------------------------
local game = Core.newGame(samplePuzzle(), 12345)
T.eq(game.tiles, 16, "fresh board has sixteen tiles")
T.eq(game.selected, 0, "nothing selected")
T.eq(game:mistakesLeft(), 4, "four mistakes left")
T.eq(game.result, "playing", "playing")
T.ok(not game:canSubmit(), "cannot submit an empty selection")
local seenWords, n = {}, 0
for _i, w in ipairs(boardWords(game)) do if not seenWords[w] then seenWords[w] = true n = n + 1 end end
T.eq(n, 16, "all sixteen words appear once")
T.ok(seenWords["RACECAR"], "RACECAR is on the board")
T.eq(game:tileWord(0), "", "out of range word is empty")
T.eq(game:tileWord(99), "", "out of range word is empty (high)")
T.eq(game:tileGroup(99), -1, "out of range group")
T.ok(not game:isSelected(99), "out of range selection")

-- Selection --------------------------------------------------------------------------------------
game = Core.newGame(samplePuzzle(), 7)
game:toggleTile(1)
T.eq(game.selected, 1, "one selected")
game:toggleTile(1)
T.eq(game.selected, 0, "toggle off")
for i = 1, 4 do game:toggleTile(i) end
T.eq(game.selected, 4, "four selected")
T.ok(game:canSubmit(), "can submit four")
game:toggleTile(5)
T.eq(game.selected, 4, "a fifth tap does nothing")
T.ok(not game:isSelected(5), "fifth tile not selected")
game:deselectAll()
T.eq(game:submit(), "invalid", "submit with nothing selected is invalid")

-- Classification ---------------------------------------------------------------------------------
game = Core.newGame(samplePuzzle(), 99)
selectMixed(game, 2, 3)
T.eq(game:submit(), "one_away", "three of four is one away")
T.eq(game.mistakes, 1, "one away costs a mistake")
T.eq(game.tiles, 16, "board unchanged by a miss")
selectMixed(game, 2, 2)
T.eq(game:submit(), "wrong", "two and two is wrong")
T.eq(game.mistakes, 2, "two mistakes")
selectGroup(game, 3)
T.eq(game:submit(), "solved", "a correct guess solves")
T.eq(game.solved, 1, "one solved")
T.eq(game.tiles, 12, "twelve tiles left")
T.eq(game.selected, 0, "selection cleared after solving")
T.eq(game:solvedGroup(1).name, "KEYBOARD KEYS", "solved group name")
for _i, w in ipairs(boardWords(game)) do T.ok(w ~= "OPTION" and w ~= "SHIFT", "solved words left the board") end

-- Repeated guesses -------------------------------------------------------------------------------
game = Core.newGame(samplePuzzle(), 99)
selectMixed(game, 2, 2)
T.eq(game:submit(), "wrong", "first try is wrong")
T.eq(game.mistakes, 1, "one mistake")
selectMixed(game, 2, 2)
T.ok(game:selectionAlreadyGuessed(), "same four is already guessed")
T.eq(game:submit(), "already", "repeat is rejected")
T.eq(game.mistakes, 1, "repeat costs nothing")
T.eq(game.selected, 4, "selection survives a repeat")
selectMixed(game, 3, 3)
T.ok(not game:selectionAlreadyGuessed(), "a different four is not a repeat")
T.eq(game:submit(), "one_away", "different four is judged")
T.eq(game.mistakes, 2, "two mistakes")
selectMixed(game, 2, 2)
local repeatWords = selectedWords(game)
T.eq(#repeatWords, 4, "four words picked for the repeat")
local before = joined(boardWords(game))
game:shuffle(4242)
T.ok(joined(boardWords(game)) ~= before, "shuffle changes the order")
selectWords(game, repeatWords)
T.ok(game:selectionAlreadyGuessed(), "history is keyed on words, not slots")
T.eq(game:submit(), "already", "shuffled repeat is still a repeat")
T.eq(game.mistakes, 2, "still two mistakes")
selectGroup(game, 1)
T.ok(not game:selectionAlreadyGuessed(), "the right group is not a repeat")
T.eq(game:submit(), "solved", "solving after repeats")
game:reset(99)
selectMixed(game, 2, 2)
T.ok(not game:selectionAlreadyGuessed(), "a new game forgets the history")
game:deselectAll()
game:toggleTile(1)
T.ok(not game:selectionAlreadyGuessed(), "fewer than four is never already guessed")

-- History survives a resume ------------------------------------------------------------------------
do
    local original = Core.newGame(samplePuzzle(), 7)
    selectMixed(original, 2, 2) original:submit()
    selectMixed(original, 3, 3) original:submit()
    local resumed = Core.newGame(samplePuzzle(), 1)
    T.ok(resumed:restore(original:save()), "restore accepts a save")
    selectMixed(resumed, 2, 2)
    T.ok(resumed:selectionAlreadyGuessed(), "resumed game knows what was tried")
    T.eq(resumed:submit(), "already", "resumed repeat is free")
    T.eq(resumed.mistakes, original.mistakes, "mistakes carried over")
end

-- Every solve order (24) --------------------------------------------------------------------------------
do
    local count, allOk = 0, true
    for a = 1, 4 do for b = 1, 4 do for c = 1, 4 do for d = 1, 4 do
        if a ~= b and a ~= c and a ~= d and b ~= c and b ~= d and c ~= d then
            count = count + 1
            local g = Core.newGame(samplePuzzle(), count)
            local order = { a, b, c, d }
            for step = 1, 4 do
                selectGroup(g, order[step])
                if g:submit() ~= "solved" then allOk = false end
                if g.tiles ~= 16 - 4 * step then allOk = false end
            end
            if g.result ~= "won" or g.mistakes ~= 0 then allOk = false end
            for step = 1, 4 do
                if g:solvedGroup(step).name ~= samplePuzzle().groups[order[step]].name then allOk = false end
            end
        end
    end end end end
    T.eq(count, 24, "twenty-four solve orders")
    T.ok(allOk, "every solve order wins cleanly with groups read back in order")
end

-- Losing -------------------------------------------------------------------------------------------------
game = Core.newGame(samplePuzzle(), 3)
local distinct = true
for i = 0, 3 do
    selectWrongVariant(game, i)
    if game.selected ~= 4 or game:submit() == "already" then distinct = false end
end
T.ok(distinct, "four distinct wrong guesses")
T.eq(game.mistakes, 4, "four mistakes")
T.eq(game.result, "lost", "four mistakes lose")
T.eq(game:revealedCount(), 4, "a loss reveals every group")
local names, nn = {}, 0
for i = 1, 4 do local nm = game:solvedGroup(i).name if not names[nm] then names[nm] = true nn = nn + 1 end end
T.eq(nn, 4, "each group revealed once")
T.ok(names["PALINDROMES"], "palindromes revealed")
selectGroup(game, 1)
T.eq(game.selected, 0, "finished game ignores taps")
T.eq(game:submit(), "invalid", "finished game ignores submit")

game = Core.newGame(samplePuzzle(), 21)
selectGroup(game, 4)
T.eq(game:submit(), "solved", "solve one before losing")
for i = 0, 3 do selectWrongVariant(game, i) game:submit() end
T.eq(game.result, "lost", "lost after a partial solve")
T.eq(game:solvedGroup(1).name, "PALINDROMES", "the found group stays first")
names, nn = {}, 0
for i = 1, 4 do local nm = game:solvedGroup(i).name if not names[nm] then names[nm] = true nn = nn + 1 end end
T.eq(nn, 4, "four distinct groups shown after a partial solve")

-- Shuffle ------------------------------------------------------------------------------------------------
do
    local a, b = Core.newGame(samplePuzzle(), 42), Core.newGame(samplePuzzle(), 42)
    T.eq(joined(boardWords(a)), joined(boardWords(b)), "same seed, same board")
    local c = Core.newGame(samplePuzzle(), 43)
    T.ok(joined(boardWords(c)) ~= joined(boardWords(a)), "different seed, different board")
    selectGroup(a, 2)
    T.eq(a:submit(), "solved", "solve before shuffling")
    a:shuffle(777)
    T.eq(a.tiles, 12, "shuffle keeps solved groups off the board")
    for _i, w in ipairs(boardWords(a)) do T.ok(w ~= "BUCKS" and w ~= "JAZZ", "no solved word returns") end
    a:toggleTile(1)
    a:shuffle(778)
    T.eq(a.selected, 0, "shuffle clears the selection")
    local zero, one = Core.newGame(samplePuzzle(), 0), Core.newGame(samplePuzzle(), 1)
    T.ok(joined(boardWords(zero)) ~= joined(boardWords(one)), "seed 0 differs from seed 1")
    T.ok(Core.seedFor(samplePuzzle()) >= 0 and Core.seedFor(samplePuzzle()) < 4294967296, "seed is a uint32")
    T.eq(Core.nextShuffleSeed(1), (1 * 1103515245 + 12345) % 4294967296, "shuffle seed advance (small)")
    T.eq(Core.nextShuffleSeed(4000000000), 433076281, "shuffle seed advance wraps like uint32")
end

-- Save and restore ------------------------------------------------------------------------------------------
for solves = 0, 4 do
    local original = Core.newGame(samplePuzzle(), 555 + solves)
    for g = 1, solves do selectGroup(original, g) original:submit() end
    if solves < 4 then selectWrongVariant(original, solves) original:submit() end
    local resumed = Core.newGame(samplePuzzle(), 1)
    T.ok(resumed:restore(original:save()), "restore accepts its own save (" .. solves .. " solved)")
    T.eq(joined(boardWords(resumed)), joined(boardWords(original)), "restore reproduces the board (" .. solves .. ")")
    T.eq(resumed.solved, original.solved, "restore keeps solved count")
    T.eq(resumed.mistakes, original.mistakes, "restore keeps mistakes")
    T.eq(resumed.result, original.result, "restore keeps the result")
    for i = 1, resumed.solved do T.eq(resumed:solvedGroup(i).name, original:solvedGroup(i).name, "restore keeps solve order") end
end
do
    local g = Core.newGame(samplePuzzle(), 1)
    T.ok(not g:restore({ seed = 1, solved = { 1, 2, 3, 4, 1 }, mistakes = 0 }), "five solved is refused")
    T.ok(not g:restore({ seed = 1, solved = { 9 }, mistakes = 0 }), "unknown group refused")
    T.ok(not g:restore({ seed = 1, solved = { 1, 1 }, mistakes = 0 }), "repeated group refused")
    T.ok(not g:restore({ seed = 1, solved = {}, mistakes = 9 }), "too many mistakes refused")
    T.ok(not g:restore(nil), "nil save refused")
    local lost = Core.newGame(samplePuzzle(), 1)
    T.ok(lost:restore({ seed = 5, solved = {}, mistakes = 4 }), "a lost save restores")
    T.eq(lost.result, "lost", "restored loss is a loss")
end

-- Playable validation ----------------------------------------------------------------------------------------------
T.ok(Core.isPlayable(samplePuzzle()), "sample is playable")
local p = samplePuzzle(); p.groups[3].members = { "OPTION", "", "SHIFT", "TAB" }
T.ok(not Core.isPlayable(p), "empty word is unplayable")
p = samplePuzzle(); p.groups[1].name = ""
T.ok(not Core.isPlayable(p), "unnamed group is unplayable")
p = samplePuzzle(); p.groups[4].members = { "HAIL", "LEVEL", "MOM", "RACECAR" }
T.ok(not Core.isPlayable(p), "duplicate word is unplayable")
p = samplePuzzle(); p.groups[1].name = ("X"):rep(71); p.groups[1].members = { ("W"):rep(28), "RAIN", "SLEET", "SNOW" }
T.ok(Core.isPlayable(p), "longest real name and word fit")

-- Text folding and import ----------------------------------------------------------------------------------------------
T.eq(Core.foldText("SILENT \u{201C}G\u{201D}"), 'SILENT "G"', "curly double quotes fold")
T.eq(Core.foldText("B\u{2019}S"), "B'S", "curly apostrophe folds")
T.eq(Core.foldText("CAF\u{00C9} ORDERS"), "CAFE ORDERS", "accented capital folds to its letter")
T.eq(Core.foldText("98.6\u{00B0}"), "98.6 DEG", "degree sign becomes DEG")
T.eq(Core.foldText("A\u{2014}B"), "A-B", "dash folds")
T.eq(Core.foldText("A\u{FE0F}B"), "AB", "variation selector is dropped")
T.eq(Core.foldText("\u{1F911}"), nil, "emoji cannot be folded")
T.eq(Core.foldText("PLAIN"), "PLAIN", "plain text is untouched")

local function archive(id, date, groupname, words, level)
    local answers = {}
    for g = 1, 4 do answers[g] = { level = level or (g - 1), group = groupname[g], members = { unpack(words[g]) } } end
    return { id = id, date = date, answers = answers }
end
local W = {
    { "HAIL", "RAIN", "SLEET", "SNOW" }, { "BUCKS", "HEAT", "JAZZ", "NETS" },
    { "OPTION", "RETURN", "SHIFT", "TAB" }, { "KAYAK", "LEVEL", "MOM", "RACECAR" },
}
local N = { "A", "B", "C", "D" }
do
    local list = {
        archive(1, "2023-06-12", { "WET WEATHER", "NBA TEAMS", "KEYBOARD KEYS", "PALINDROMES" }, W),
        archive(2, "2023-06-13", { "SILENT \u{201C}G\u{201D}", "CAF\u{00C9} ORDERS", "B\u{2019}S", "98.6\u{00B0}" },
            { { "GNAT", "GNOME", "REIGN", "SIGN" }, { "LATTE", "MOCHA", "CHAI", "DECAF" }, { "BEE", "BE", "BEA", "BEAU" }, { "WARM", "HOT", "MILD", "COOL" } }, -1),
    }
    local puzzles, stats = Core.importArchive(list)
    T.eq(#puzzles, 2, "two puzzles imported")
    T.eq(stats.accepted, 2, "two accepted")
    T.eq(stats.skippedMalformed, 0, "none malformed")
    T.eq(puzzles[1].date, 20230612, "date parsed")
    T.eq(puzzles[1].groups[1].name, "WET WEATHER", "group name kept")
    T.eq(puzzles[1].groups[4].members[4], "RACECAR", "member kept")
    T.eq(puzzles[1].groups[3].level, 2, "level kept")
    T.eq(puzzles[2].groups[1].name, 'SILENT "G"', "quotes folded on import")
    T.eq(puzzles[2].groups[2].name, "CAFE ORDERS", "accent folded on import")
    T.eq(puzzles[2].groups[3].name, "B'S", "apostrophe folded on import")
    T.eq(puzzles[2].groups[4].name, "98.6 DEG", "degree folded on import")
    T.eq(puzzles[2].groups[1].level, -1, "-1 level stays unknown")
    T.eq(puzzles[1].groups[4].level, 3, "level 3 kept")

    -- Cache round trip
    local text = Core.encodeCache(puzzles)
    local back, err = Core.decodeCache(text)
    T.ok(back ~= nil, "cache decodes (" .. tostring(err) .. ")")
    T.eq(#back, 2, "cache holds both puzzles")
    T.eq(back[2].groups[1].name, 'SILENT "G"', "cache keeps text")
    T.eq(back[2].groups[1].level, -1, "cache keeps unknown level")
    T.eq(back[1].groups[2].members[3], "JAZZ", "cache keeps members")
    T.eq(select(1, Core.decodeCache("junk")), nil, "bad cache refused")
    T.eq(select(1, Core.decodeCache(text:sub(1, #text - 20))), nil, "truncated cache refused")
    T.eq(select(1, Core.decodeCache(nil)), nil, "missing cache refused")

    -- Index
    local idx = Core.index(back)
    T.eq(idx:count(), 2, "index count")
    T.eq(idx:indexOfDate(20230613), 2, "exact date")
    T.eq(idx:indexOfDate(20230614), nil, "missing date")
    T.eq(idx:indexOnOrBefore(20230614), 2, "on or before a later date")
    T.eq(idx:indexOnOrBefore(20991231), 2, "on or before far future")
    T.eq(idx:indexOnOrBefore(20230612), 1, "on or before the first")
    T.eq(idx:indexOnOrBefore(20230611), nil, "nothing before the first")
end
do
    local function one(mut)
        local e = archive(9, "2024-04-01", { "FOOD", "B", "C", "D" }, W)
        mut(e)
        return Core.importArchive({ e })
    end
    local puzzles, stats = Core.importArchive({ archive(9, "2024-04-01", { "FOOD", "B", "C", "D" },
        { { "\u{1F953}", "RAIN", "SLEET", "SNOW" }, W[2], W[3], W[4] }) })
    T.eq(#puzzles, 0, "emoji puzzle is skipped")
    T.eq(stats.skippedUnrenderable, 1, "counted as unrenderable")
    local _p, s3 = one(function(e) e.answers[4] = nil end)
    T.eq(s3.skippedMalformed, 1, "three groups is malformed")
    local _p2, s4 = one(function(e) e.date = nil end)
    T.eq(s4.skippedMalformed, 1, "undated is malformed")
    local blanks = archive(660, "2025-04-01", { "CURRENCY SYMBOLS", "AND/TOGETHER WITH", "EMOTICON MOUTHS", '"RIGHT"' },
        { { "", "", "", "" }, { "", "", "", "" }, { "", "", "", "" }, { "", "", "", "" } })
    local _p3, sb = Core.importArchive({ blanks })
    T.eq(sb.skippedMalformed, 1, "blank members are malformed")
    T.eq(sb.skippedUnrenderable, 0, "blank members are not unrenderable")
    local _p4, sw = one(function(e) e.answers[1].members[1] = ("X"):rep(33) end)
    T.eq(sw.skippedUnrenderable, 1, "a word over 32 characters drops the puzzle")
    local _p5, sd = one(function(e) e.answers[2].members[1] = "HAIL" end)
    T.eq(sd.skippedMalformed, 1, "a repeated word is malformed")
    local out = Core.importArchive({ archive(5, "2023-06-20", N, W), archive(4, "2023-06-19", N, W), archive(4, "2023-06-19", N, W) })
    T.eq(#out, 2, "sorted by date and de-duplicated")
    T.eq(out[1].date, 20230619, "oldest first")
    T.eq(#(Core.importArchive(nil)), 0, "nil archive imports nothing")
end

-- Results and calendar -------------------------------------------------------------------------------------------------
T.eq(Core.resultIndex(Core.RESULTS_EPOCH), 0, "epoch is index 0")
T.eq(Core.resultIndex(20230613), 1, "next day is 1")
T.eq(Core.resultIndex(20230701), 19, "19 days in")
T.eq(Core.resultIndex(20240612), 366, "2024 is a leap year")
T.eq(Core.resultIndex(20250612), 731, "two years in")
T.eq(Core.daysBetween(20240228, 20240301), 2, "leap february")
T.eq(Core.daysBetween(20230228, 20230301), 1, "ordinary february")
T.eq(Core.daysBetween(20231231, 20240101), 1, "new year")
T.eq(Core.resultIndex(20230611), -1, "before the epoch")
T.eq(Core.resultIndex(20230230), -1, "not a date")
T.eq(Core.resultIndex(20231301), -1, "no thirteenth month")
T.eq(Core.resultIndex(0), -1, "zero is not a date")
T.ok(Core.resultIndex(20260803) > Core.resultIndex(20260802), "indices ascend")
T.eq(Core.dayOfWeek(20230612), 1, "first puzzle was a Monday")
T.eq(Core.dayOfWeek(20260803), 1, "2026-08-03 is a Monday")
T.eq(Core.dayOfWeek(20260802), 0, "2026-08-02 is a Sunday")
T.eq(Core.dayOfWeek(20240229), 4, "leap day was a Thursday")
T.eq(Core.dayOfWeek(20000101), 6, "2000-01-01 was a Saturday")
T.eq(Core.dayOfWeek(19691231), -1, "before 1970 is refused")
T.eq(Core.dayOfWeek(20231301), -1, "bad month refused")
T.eq(Core.daysInMonth(2026, 8), 31, "August")
T.eq(Core.daysInMonth(2026, 2), 28, "February")
T.eq(Core.daysInMonth(2024, 2), 29, "leap February")
T.eq(Core.daysInMonth(2000, 2), 29, "2000 is a leap year")
T.eq(Core.daysInMonth(1900, 2), 0, "out of range year")
T.eq(Core.daysInMonth(2026, 13), 0, "month 13")
do
    local ok = true
    for d = 1, 31 do if Core.dayOfWeek(20260800 + d) ~= (d + 5) % 7 then ok = false end end
    T.ok(ok, "weekday advances by one a day")
end
T.eq(Core.today(os.time({ year = 2026, month = 12, day = 9, hour = 12 })), 20261209, "today as YYYYMMDD")
T.eq(Core.today(os.time({ year = 2020, month = 1, day = 1, hour = 12 })), 99999999, "an unset clock means the newest puzzle")

T.ok(not Core.decodeRecord(0).played, "zero decodes as never played")
do
    local ok = true
    for mistakes = 0, 4 do for lost = 0, 1 do for hardest = 0, 1 do
        local out = Core.decodeRecord(Core.encodeRecord({ played = true, mistakes = mistakes, lost = lost == 1, hardestFirst = hardest == 1 }))
        if not (out.played and out.mistakes == mistakes and out.lost == (lost == 1) and out.hardestFirst == (hardest == 1)) then ok = false end
    end end end
    T.ok(ok, "records round trip")
    T.eq(Core.encodeRecord({ played = true, mistakes = 0 }), 8, "a clean solve encodes as 0x08")
    T.eq(Core.encodeRecord({ played = true, mistakes = 4, lost = true }), 28, "a loss encodes as 0x1C")
end

do
    local results = {}
    local function put(index, mistakes, lost) results[index] = Core.encodeRecord({ played = true, mistakes = mistakes, lost = lost }) end
    put(2, 0, false)
    put(9, 4, true)
    for i = 10, 19 do put(i, i % 3, false) end
    local s = Core.summarise(results, 20)
    T.eq(s.played, 12, "twelve played")
    T.eq(s.perfect, 4, "four perfect (2, 12, 15, 18)")
    T.eq(s.streak, 10, "streak 19..10 stops at the loss, unplayed today does not break it")
    T.ok(not s.newestPlayed, "newest unplayed")
    T.eq(s.recent[16], Core.DAY_UNPLAYED, "recent ends on the newest")
    T.eq(s.recent[5], Core.DAY_LOST, "day 9 lost")
    T.eq(s.recent[6], Core.DAY_WON, "day 10 won with a mistake")
    T.eq(s.recent[8], Core.DAY_PERFECT, "day 12 perfect")
    put(20, 1, false)
    s = Core.summarise(results, 20)
    T.eq(s.streak, 11, "playing the newest extends the streak")
    T.ok(s.newestPlayed, "newest played")
    T.eq(s.newestMistakes, 1, "newest mistakes")
    T.eq(s.recent[16], Core.DAY_WON, "newest shown as won")
    put(20, 4, true)
    T.eq(Core.summarise(results, 20).streak, 0, "a lost newest day ends the streak")
    s = Core.summarise(results, 2)
    T.eq(s.recent[16], Core.DAY_PERFECT, "near the start, the newest cell is the perfect day")
    T.eq(s.recent[1], Core.DAY_UNPLAYED, "cells before the epoch are unplayed")
    T.eq(s.streak, 1, "streak of one")
    T.eq(Core.summarise({}, 20).played, 0, "no results is safe")
    T.eq(Core.summarise({}, nil).streak, 0, "no newest puzzle is safe")
end

-- The real archive (optional: only when it was downloaded by the porting run) --------------------------------------------------
do
    local path = os.getenv("CONNECTIONS_JSON") or "/home/ubuntu/scratch/2026-12-09-verta-games/netdata/connections.json"
    local fh = io.open(path, "rb")
    local okr, rapidjson
    if fh then
        package.cpath = "./common/?.so;" .. package.cpath
        okr, rapidjson = pcall(require, "rapidjson")
    end
    if fh and okr then
        local body = fh:read("*a")
        fh:close()
        local decoded = rapidjson.decode(body)
        local puzzles, stats = Core.importArchive(decoded)
        print(string.format("REAL archive: %d in file, %d accepted, %d emoji, %d malformed", #decoded, stats.accepted, stats.skippedUnrenderable, stats.skippedMalformed))
        T.ok(#decoded >= 1143, "real archive has at least 1143 puzzles")
        T.ok(stats.accepted >= 1135, "nearly all real puzzles import")
        T.ok(stats.skippedUnrenderable <= 4, "only a handful of emoji puzzles are dropped")
        T.ok(stats.skippedMalformed <= 4, "only a handful of malformed puzzles are dropped")
        T.eq(puzzles[1].date, 20230612, "first real puzzle is 2023-06-12")
        T.eq(puzzles[1].groups[1].name, "WET WEATHER", "first real puzzle group")
        local allPlayable, longest = true, 0
        for _i, pz in ipairs(puzzles) do
            if not Core.isPlayable(pz) then allPlayable = false end
            for g = 1, 4 do for m = 1, 4 do longest = math.max(longest, #pz.groups[g].members[m]) end end
        end
        T.ok(allPlayable, "every imported real puzzle is playable")
        T.ok(longest <= 32, "no real word is over 32 characters")
        local text = Core.encodeCache(puzzles)
        local back = Core.decodeCache(text)
        T.ok(back ~= nil and #back == #puzzles, "the whole archive round trips through the cache")
        -- Solve every real puzzle, in order, through the game: all must be winnable.
        local won = 0
        for i, pz in ipairs(puzzles) do
            local g = Core.newGame(pz, Core.seedFor(pz))
            for grp = 1, 4 do selectGroup(g, grp) g:submit() end
            if g.result == "won" and g.mistakes == 0 then won = won + 1 end
        end
        T.eq(won, #puzzles, "every real puzzle can be solved")
        T.eq(#text > 100000 and true or false, true, "cache text is a plausible size (" .. #text .. " bytes)")
    else
        print("SKIP real archive checks (no " .. path .. " or no rapidjson)")
    end
end

T.done()
