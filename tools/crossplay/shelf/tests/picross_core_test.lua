-- Pure-logic tests for Picross. Run with KOReader's LuaJIT (no KOReader modules needed):
--   tools/crossplay/shelf/run_core_test.sh tools/crossplay/shelf/tests/picross_core_test.lua
-- Ports CrossPlay's host-tests/picross (bank validity, rules, progress, restore, auto-mark).
local bit = require("bit")
local Core = require("shelf/items/picross/core")
local T = require("testlib")

-- Quiet check: counts into the shared totals and prints only failures (the bank checks run thousands).
local function chk(cond, name)
    if cond then
        T.passed = T.passed + 1
    else
        T.failed = T.failed + 1
        print("FAIL " .. name)
    end
end
local function section(name) print("--- " .. name) end

local function clueKey(runs) return table.concat(runs, ",") end

-- Brute-force oracle (independent of Core): every pattern of n cells, bit i = cell i+1. ----------------------
local patternCache = {}
local function allPatterns(n)
    if patternCache[n] then return patternCache[n] end
    local list = {}
    for pat = 0, 2 ^ n - 1 do
        list[#list + 1] = { pat = pat, key = clueKey(Core.lineRuns(pat, n)) }
    end
    patternCache[n] = list
    return list
end

local function patternsFor(clue, n)
    local key, out = clueKey(clue), {}
    for _i, p in ipairs(allPatterns(n)) do
        if p.key == key then out[#out + 1] = p.pat end
    end
    return out
end

-- Tighten `known` (cells: -1 unknown, 0, 1) with every pattern matching the clue and the known cells.
local function solveLine(clue, n, known)
    local pats = patternsFor(clue, n)
    local one, zero, any = 2 ^ n - 1, 2 ^ n - 1, false
    for _i, pat in ipairs(pats) do
        local ok = true
        for i = 1, n do
            local b = bit.band(bit.rshift(pat, i - 1), 1)
            if known[i] ~= -1 and known[i] ~= b then ok = false break end
        end
        if ok then
            any = true
            one = bit.band(one, pat)
            zero = bit.band(zero, bit.bnot(pat))
        end
    end
    if not any then return false end
    for i = 1, n do
        local m = bit.lshift(1, i - 1)
        if bit.band(one, m) ~= 0 then known[i] = 1 end
        if bit.band(zero, m) ~= 0 then known[i] = 0 end
    end
    return true
end

local function lineSolve(rows, cols, n)
    local grid = {}
    for r = 1, n do
        grid[r] = {}
        for c = 1, n do grid[r][c] = -1 end
    end
    local changed = true
    while changed do
        changed = false
        for r = 1, n do
            local before = table.concat(grid[r], ",")
            if not solveLine(rows[r], n, grid[r]) then return grid, true end
            if table.concat(grid[r], ",") ~= before then changed = true end
        end
        for c = 1, n do
            local col = {}
            for r = 1, n do col[r] = grid[r][c] end
            local before = table.concat(col, ",")
            if not solveLine(cols[c], n, col) then return grid, true end
            if table.concat(col, ",") ~= before then
                for r = 1, n do grid[r][c] = col[r] end
                changed = true
            end
        end
    end
    return grid, false
end

-- Exhaustive count (up to limit): rows from matching patterns, columns pruned by valid prefixes.
local function countSolutions(rows, cols, n, limit)
    local rowOpts, valid = {}, {}
    for r = 1, n do rowOpts[r] = patternsFor(rows[r], n) end
    for c = 1, n do
        valid[c] = {}
        for len = 1, n do valid[c][len] = {} end
        for _i, pat in ipairs(patternsFor(cols[c], n)) do
            for len = 1, n do
                valid[c][len][bit.band(pat, bit.lshift(1, len) - 1)] = true
            end
        end
    end
    local chosen, count = {}, 0
    local function prefixOk(r)
        for c = 1, n do
            local prefix = 0
            for i = 1, r do
                if bit.band(chosen[i], bit.lshift(1, c - 1)) ~= 0 then prefix = bit.bor(prefix, bit.lshift(1, i - 1)) end
            end
            if not valid[c][r][prefix] then return false end
        end
        return true
    end
    local function dfs(r)
        if count >= limit then return end
        if r > n then count = count + 1 return end
        for _i, opt in ipairs(rowOpts[r]) do
            chosen[r] = opt
            if prefixOk(r) then dfs(r + 1) end
            chosen[r] = nil
            if count >= limit then return end
        end
    end
    dfs(1)
    return count
end

local function cluesOf(puzzle)
    local n = puzzle.size
    local rows, cols = {}, {}
    for r = 1, n do rows[r] = Core.lineRuns(puzzle.rows[r], n) end
    for c = 1, n do
        local bits = 0
        for r = 1, n do
            if bit.band(puzzle.rows[r], bit.lshift(1, c - 1)) ~= 0 then bits = bit.bor(bits, bit.lshift(1, r - 1)) end
        end
        cols[c] = Core.lineRuns(bits, n)
    end
    return rows, cols
end

-- Oracle sanity: it must reject an ambiguous puzzle (a 2x2 with one cell per row and column has two answers).
section("oracle sanity")
do
    local amb = { size = 2, rows = { 1, 2 } }
    local rows, cols = cluesOf(amb)
    T.eq(countSolutions(rows, cols, 2, 5), 2, "oracle counts two solutions for the ambiguous 2x2")
    local grid = lineSolve(rows, cols, 2)
    T.eq(grid[1][1], -1, "line solver cannot decide the ambiguous 2x2")
    local one = { size = 3, rows = { 7, 1, 1 } }
    rows, cols = cluesOf(one)
    T.eq(countSolutions(rows, cols, 3, 5), 1, "oracle counts one solution for an L shape")
end

-- Bank ------------------------------------------------------------------------------------------------------
section("bank")
T.eq(Core.count, 199, "199 puzzles, as in the C++ bank")
local by_size = {}
for _i, p in ipairs(Core.puzzles) do by_size[p.size] = (by_size[p.size] or 0) + 1 end
T.eq(by_size[5], 33, "33 puzzles at 5x5")
T.eq(by_size[8], 28, "28 puzzles at 8x8")
T.eq(by_size[9], 29, "29 puzzles at 9x9")
T.eq(by_size[10], 109, "109 puzzles at 10x10")
T.eq(Core.max_size, 10, "widest board is 10")

local names, longest = {}, 0
for i, p in ipairs(Core.puzzles) do
    chk(type(p.name) == "string" and #p.name > 0, "puzzle " .. i .. " has a name")
    chk(not names[p.name], "name is unique: " .. p.name)
    names[p.name] = true
    longest = math.max(longest, #p.name)
    chk(not p.name:find("[^\32-\126]"), "name is printable ASCII: " .. p.name)
end
T.eq(longest, 16, "longest name is 16 characters (kMaxNameLen)")

local groups = Core.groups()
T.eq(#groups, 4, "four size groups")
local covered, prev = 0, 0
for _i, g in ipairs(groups) do
    chk(g.size > prev, "sizes ascend")
    prev = g.size
    covered = covered + g.len
end
T.eq(covered, Core.count, "the size groups account for every puzzle (bank is size-sorted)")

local t0 = os.clock()
for i, p in ipairs(Core.puzzles) do
    local n = p.size
    chk(n > 0 and n <= Core.max_size and #p.rows == n, "puzzle " .. i .. " size and row count")
    -- fills its grid: no empty first or last row or column
    local mask = 2 ^ n - 1
    chk(bit.band(p.rows[1], mask) ~= 0 and bit.band(p.rows[n], mask) ~= 0, p.name .. ": first and last row have ink")
    local firstCol, lastCol = false, false
    for r = 1, n do
        if bit.band(p.rows[r], 1) ~= 0 then firstCol = true end
        if bit.band(p.rows[r], bit.lshift(1, n - 1)) ~= 0 then lastCol = true end
        chk(bit.band(p.rows[r], bit.bnot(mask)) == 0, p.name .. ": no ink outside the grid")
    end
    chk(firstCol and lastCol, p.name .. ": first and last column have ink")

    local rows, cols = cluesOf(p)
    -- Core derives the same clues as the oracle.
    local b = Core.new(i)
    for r = 1, n do chk(clueKey(Core.rowClues(b, r)) == clueKey(rows[r]), p.name .. " row clue " .. r) end
    for c = 1, n do chk(clueKey(Core.colClues(b, c)) == clueKey(cols[c]), p.name .. " col clue " .. c) end
    -- Line-solvable and unique.
    local grid, contradiction = lineSolve(rows, cols, n)
    chk(not contradiction, p.name .. ": no contradiction")
    local determined, matches = true, true
    for r = 1, n do
        for c = 1, n do
            if grid[r][c] == -1 then determined = false end
            local want = bit.band(p.rows[r], bit.lshift(1, c - 1)) ~= 0 and 1 or 0
            if grid[r][c] ~= want then matches = false end
        end
    end
    chk(determined, p.name .. ": line-solvable")
    chk(matches, p.name .. ": line-solves to the stored picture")
    chk(countSolutions(rows, cols, n, 2) == 1, p.name .. ": exactly one solution")
end
print(string.format("TIME bank validation (all %d puzzles) %.2fs CPU", Core.count, os.clock() - t0))

-- Clue derivation ------------------------------------------------------------------------------------------
section("clues")
T.eq(Core.lineRuns(0x15, 5), { 1, 1, 1 }, "10101 gives 1 1 1")
T.eq(Core.lineRuns(0x07, 5), { 3 }, "00111 gives 3")
T.eq(Core.lineRuns(0, 5), {}, "empty line has no runs")
T.eq(Core.lineRuns(0x3FF, 10), { 10 }, "full 10 line gives 10")
T.eq(Core.lineRuns(0x1B, 5), { 2, 2 }, "11011 gives 2 2")

-- Helpers for the rules tests.
local function firstCells(b)
    local sr, sc, er, ec
    for r = 1, b.size do
        for c = 1, b.size do
            if Core.solid(b, r, c) then
                if not sr then sr, sc = r, c end
            elseif not er then
                er, ec = r, c
            end
        end
    end
    return sr, sc, er, ec
end

local function fillAllSolid(b)
    for r = 1, b.size do
        for c = 1, b.size do
            if Core.solid(b, r, c) and b.cells[r][c] ~= Core.FILLED then Core.fill(b, r, c) end
        end
    end
end

-- Mistake and win -----------------------------------------------------------------------------------------
section("mistake and win")
local b = Core.new(1)           -- "Bat"
T.eq(b.size, 5, "first puzzle is 5x5")
local sr, sc, er, ec = firstCells(b)
T.ok(sr and er, "bat has solid and empty cells")
T.ok(Core.fill(b, sr, sc), "fill a solid cell")
T.eq(b.cells[sr][sc], Core.FILLED, "solid cell becomes filled")
T.eq(b.mistakes, 0, "no mistake yet")
T.ok(Core.fill(b, sr, sc), "filling again toggles off")
T.eq(b.cells[sr][sc], Core.BLANK, "toggled back to blank")
T.ok(Core.fill(b, er, ec), "fill an empty cell")
T.eq(b.cells[er][ec], Core.MISTAKE, "wrong fill is a locked mistake")
T.eq(b.mistakes, 1, "mistake counted")
T.ok(not Core.fill(b, er, ec), "a mistake refuses a second fill")
T.ok(not Core.mark(b, er, ec), "a mistake refuses a mark")
T.eq(b.mistakes, 1, "mistake not double counted")
local blankR, blankC
for r = 1, b.size do
    for c = 1, b.size do
        if not blankR and b.cells[r][c] == Core.BLANK and not Core.solid(b, r, c) then blankR, blankC = r, c end
    end
end
T.ok(blankR ~= nil, "a blank empty cell is left")
T.ok(Core.mark(b, blankR, blankC), "mark a blank cell")
T.eq(b.cells[blankR][blankC], Core.CROSSED, "marked as crossed")
T.eq(b.mistakes, 1, "a mark is never a mistake")
T.ok(Core.mark(b, blankR, blankC), "mark again toggles")
T.eq(b.cells[blankR][blankC], Core.BLANK, "unmarked")
T.ok(not Core.fill(b, 0, 1) and not Core.fill(b, 1, 6) and not Core.mark(b, 6, 1), "out of range does nothing")
T.ok(not Core.solved(b), "not solved yet")
fillAllSolid(b)
T.ok(Core.solved(b), "filling every solid cell wins")
T.eq(b.mistakes, 1, "the win keeps its mistake count")
-- Filling a crossed solid cell commits it.
b = Core.new(1)
sr, sc = firstCells(b)
Core.mark(b, sr, sc)
T.eq(b.cells[sr][sc], Core.CROSSED, "crossed a solid cell by hand")
T.ok(Core.fill(b, sr, sc) and b.cells[sr][sc] == Core.FILLED, "filling a crossed solid cell fills it")

-- Free-erase rule -----------------------------------------------------------------------------------------
section("free-erase rules")
b = Core.new(1, "free")
sr, sc, er, ec = firstCells(b)
T.ok(Core.fill(b, er, ec), "wrong fill under free rules")
T.eq(b.cells[er][ec], Core.CROSSED, "becomes a plain cross")
T.eq(b.mistakes, 0, "and costs nothing")
T.ok(Core.mark(b, er, ec) and b.cells[er][ec] == Core.BLANK, "the cross can be erased")

-- Satisfied lines are honest ------------------------------------------------------------------------------
section("satisfied lines")
b = Core.new(1)
for r = 1, 5 do
    if #Core.rowClues(b, r) == 0 then T.ok(Core.rowSatisfied(b, r), "an empty row is satisfied from the start")
    else T.ok(not Core.rowSatisfied(b, r), "row " .. r .. " not satisfied at the start") end
end
for c = 1, 5 do
    if Core.solid(b, 1, c) then Core.fill(b, 1, c) end
end
T.ok(Core.rowSatisfied(b, 1), "row 1 satisfied once its solid cells are filled")
-- A wrong fill never satisfies a line by counting.
b = Core.new(1)
sr, sc, er, ec = firstCells(b)
Core.fill(b, er, ec)
local wrongRowSat = Core.rowSatisfied(b, er)
local solidInRow = 0
for c = 1, b.size do if Core.solid(b, er, c) then solidInRow = solidInRow + 1 end end
T.ok(solidInRow == 0 or not wrongRowSat, "a mistake does not count toward a line")

-- Auto-mark ----------------------------------------------------------------------------------------------
section("auto-mark")
b = Core.new(1)             -- Bat: row 1 is 0x011 = columns 1 and 5
Core.fill(b, 1, 1)
for c = 2, 4 do T.eq(b.cells[1][c], Core.BLANK, "row 1 col " .. c .. " untouched while the row is unfinished") end
Core.fill(b, 1, 5)
T.ok(Core.rowSatisfied(b, 1), "row 1 finished")
for c = 2, 4 do T.eq(b.cells[1][c], Core.CROSSED, "finished row 1 crosses its blank cell " .. c) end
T.eq(b.cells[1][1], Core.FILLED, "filled stays filled")
T.eq(b.mistakes, 0, "auto-mark made no mistake")
-- An auto mark is an ordinary mark: it can be erased.
T.ok(Core.mark(b, 1, 3) and b.cells[1][3] == Core.BLANK, "auto-placed marks erase like any mark")
-- Rows with no ink are crossed as soon as any fill lands.
local zb
for i, p in ipairs(Core.puzzles) do
    local gap = false
    for r = 1, p.size do if p.rows[r] == 0 then gap = true end end
    if gap then zb = i break end
end
if zb then
    b = Core.new(zb)
    local zr
    for r = 1, b.size do if Core.rowClues(b, r)[1] == nil then zr = r break end end
    local fr, fc = firstCells(b)
    Core.fill(b, fr, fc)
    local allCrossed = true
    for c = 1, b.size do if b.cells[zr][c] ~= Core.CROSSED then allCrossed = false end end
    T.ok(allCrossed, "an empty row is crossed by the first fill that lands")
else
    print("(no puzzle with an empty line in the bank)")
end
-- A wrong fill triggers no auto-mark.
b = Core.new(1)
sr, sc, er, ec = firstCells(b)
Core.fill(b, er, ec)
local crossed = 0
for r = 1, b.size do for c = 1, b.size do if b.cells[r][c] == Core.CROSSED then crossed = crossed + 1 end end end
T.eq(crossed, 0, "a mistake crosses nothing")
-- Winning crosses everything left, and both axes agree.
for i = 1, Core.count do
    local bb = Core.new(i)
    fillAllSolid(bb)
    chk(Core.solved(bb), Core.puzzles[i].name .. " solves by filling every solid cell")
    for r = 1, bb.size do chk(Core.rowSatisfied(bb, r), "row satisfied at the end") end
    for c = 1, bb.size do chk(Core.colSatisfied(bb, c), "col satisfied at the end") end
    chk(bb.mistakes == 0, "no mistakes when playing the solution")
    for r = 1, bb.size do
        for c = 1, bb.size do
            local want = Core.solid(bb, r, c) and Core.FILLED or Core.CROSSED
            chk(bb.cells[r][c] == want, "solved board is filled or crossed everywhere")
        end
    end
end

-- Undo ----------------------------------------------------------------------------------------------------
section("undo")
b = Core.new(1)
sr, sc, er, ec = firstCells(b)
T.ok(not Core.undo(b), "nothing to undo on a fresh board")
Core.fill(b, sr, sc)
Core.mark(b, er, ec)
T.eq(#b.undo, 2, "two steps recorded")
T.ok(Core.undo(b), "undo the mark")
T.eq(b.cells[er][ec], Core.BLANK, "mark taken back")
T.eq(b.cells[sr][sc], Core.FILLED, "the earlier fill stays")
T.ok(Core.undo(b), "undo the fill")
T.eq(b.cells[sr][sc], Core.BLANK, "fill taken back")
-- Undoing a fill that auto-marked takes the auto marks back too.
b = Core.new(1)
Core.fill(b, 1, 1)
Core.fill(b, 1, 5)
T.eq(b.cells[1][3], Core.CROSSED, "auto cross is there")
Core.undo(b)
T.eq(b.cells[1][3], Core.BLANK, "undo removes the auto cross")
T.eq(b.cells[1][5], Core.BLANK, "and the fill")
-- Undo never gives a counted mistake back.
b = Core.new(1)
sr, sc, er, ec = firstCells(b)
Core.fill(b, er, ec)
T.eq(b.mistakes, 1, "one mistake")
Core.undo(b)
T.eq(b.cells[er][ec], Core.BLANK, "the mistaken cell is clear again")
T.eq(b.mistakes, 1, "but the mistake stays counted")
-- History is capped.
b = Core.new(1)
for _i = 1, Core.UNDO_LIMIT + 20 do Core.mark(b, 5, 5) end
T.ok(#b.undo <= Core.UNDO_LIMIT, "undo history is capped")
-- A refused action records nothing.
b = Core.new(1)
sr, sc, er, ec = firstCells(b)
Core.fill(b, er, ec)
local steps = #b.undo
Core.fill(b, er, ec)
Core.mark(b, er, ec)
T.eq(#b.undo, steps, "refused actions are not recorded")

-- Reset ---------------------------------------------------------------------------------------------------
section("reset")
b = Core.new(1)
sr, sc, er, ec = firstCells(b)
Core.fill(b, er, ec)
Core.fill(b, sr, sc)
T.ok(Core.touched(b), "touched after moves")
Core.reset(b)
T.ok(not Core.touched(b), "reset clears everything")
T.eq(b.mistakes, 0, "reset clears mistakes")
T.eq(#b.undo, 0, "reset clears undo")
T.eq(b.index, 1, "the puzzle stays loaded")
T.ok(not Core.touched(Core.new(7)), "a new board is untouched")

-- Snapshot and restore ------------------------------------------------------------------------------------
section("snapshot and restore")
b = Core.new(3)
sr, sc, er, ec = firstCells(b)
Core.fill(b, sr, sc)
Core.fill(b, er, ec)
Core.mark(b, 5, 5)
local snap = Core.snapshot(b)
local back = Core.restore(snap)
T.eq(back.index, 3, "index restored")
T.eq(Core.encode(back), Core.encode(b), "cells restored")
T.eq(back.mistakes, 1, "mistakes restored")
T.eq(#back.undo, #b.undo, "undo history restored")
T.ok(Core.undo(back), "restored board can undo")
-- Corrupt saves are cleaned, not trusted.
local n = 5
local bad = {}
for _i = 1, n * n do bad[#bad + 1] = "1" end        -- everything "filled"
local fixed = Core.restore({ index = 1, cells = table.concat(bad), mistakes = 0 })
for r = 1, n do
    for c = 1, n do
        if Core.solid(fixed, r, c) then T.eq(fixed.cells[r][c], Core.FILLED, "a filled cell on a solid cell is kept")
        else chk(fixed.cells[r][c] == Core.BLANK, "a filled cell on an empty cell is dropped") end
    end
end
bad = {}
for _i = 1, n * n do bad[#bad + 1] = "3" end         -- everything "mistake"
fixed = Core.restore({ index = 1, cells = table.concat(bad), mistakes = 0 })
local locked = 0
for r = 1, n do for c = 1, n do
    if fixed.cells[r][c] == Core.MISTAKE then locked = locked + 1; chk(not Core.solid(fixed, r, c), "mistake only on empty cells") end
end end
T.ok(fixed.mistakes >= locked and locked > 0, "mistake count is never below the mistakes on the board")
fixed = Core.restore({ index = 1, cells = "9x" .. string.rep("0", 23), mistakes = 0 })
T.eq(fixed.cells[1][1], Core.BLANK, "an unknown cell value becomes blank")
T.eq(Core.restore({ index = 0 }), nil, "snapshot naming no puzzle is refused")
T.eq(Core.restore({ index = 200 }), nil, "snapshot past the bank is refused")
T.eq(Core.restore("junk"), nil, "junk is refused")
T.ok(Core.restore({ index = 199 }) ~= nil, "last puzzle restores")
T.ok(Core.restore({ index = 1, cells = "", mistakes = "x" }) ~= nil, "short or odd fields are tolerated")

-- Progress ------------------------------------------------------------------------------------------------
section("progress")
local solved = {}
T.eq(Core.solvedCount(solved), 0, "nothing solved")
T.eq(Core.nextUnsolved(solved), 1, "first puzzle is next")
solved[1], solved[4] = true, true
T.eq(Core.solvedCount(solved), 2, "two solved")
T.eq(Core.nextUnsolved(solved), 2, "next skips solved ones")
for i = 1, Core.count do solved[i] = true end
T.eq(Core.solvedCount(solved), 199, "all solved")
T.eq(Core.nextUnsolved(solved), 199, "all done points at the last")
solved[100] = nil
T.eq(Core.nextUnsolved(solved), 100, "the one gap is next")
T.eq(Core.solvedCount({ [0] = true, [500] = true }), 0, "out-of-range indices are not counted")

-- NEXT stays in the size you are playing.
section("next stays in size")
solved = {}
local sizes = {}
for _i, g in ipairs(groups) do sizes[#sizes + 1] = g end
for _i, g in ipairs(sizes) do T.eq(Core.nextUnsolvedAtSize(solved, g.size), g.first, "first unsolved at " .. g.size) end
T.eq(Core.nextUnsolved(solved), 1, "plain next is the first of the smallest size")
local top = sizes[#sizes]
solved[top.first] = true
T.eq(Core.nextUnsolvedAtSize(solved, top.size), top.first + 1, "next 10x10 after finishing one")
T.eq(Core.nextUnsolved(solved), 1, "plain next is still a 5x5")
for i = top.first, top.first + top.len - 1 do solved[i] = true end
T.eq(Core.nextUnsolvedAtSize(solved, top.size), nil, "a finished size has no next")
T.eq(Core.nextUnsolvedAtSize(solved, 7), nil, "no puzzles of an absent size")

T.done()
