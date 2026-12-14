-- Pure-logic tests for Train Tracks, mirroring CrossPlay's host tests (test_traintracks.cpp, test_generator.cpp,
-- test_game.cpp). Run with KOReader's LuaJIT (no KOReader modules needed):
--   tools/crossplay/shelf/run_core_test.sh tools/crossplay/shelf/tests/traintracks_core_test.lua
-- The Lua port is held to the C++ by pinned numbers (the RNG's first output, the rating distribution of a fixed
-- sample, and the hashes of one puzzle per level), so a faithful port reproduces every seed's puzzle exactly.
local Core = require("shelf/items/traintracks/core")
local Solver = require("shelf/items/traintracks/solver")
local Generator = require("shelf/items/traintracks/generator")
local Game = require("shelf/items/traintracks/game")
local Save = require("shelf/items/traintracks/save")
local T = require("testlib")
local bit = require("bit")
local band = bit.band

local TRACK, EMPTY, CROSS = Core.TRACK, Core.EMPTY, Core.CROSS
local PIN_UNKNOWN, PIECES = Core.PIN_UNKNOWN, Core.PIECES
local N, E, S, W = Core.NORTH, Core.EAST, Core.SOUTH, Core.WEST
local BIT, DROW, DCOL = Core.BIT, Core.DROW, Core.DCOL
local cellIndex, rowOf, colOf, inside = Core.cellIndex, Core.rowOf, Core.colOf, Core.inside
local CELLS, MAX = Core.MAX_CELLS, Core.MAX_SIZE

-- Each section counts its own checks; only failures print, then one PASS/FAIL line per section.
local checks, failures = 0, 0
local function CHECK(cond, what)
    checks = checks + 1
    if not cond then
        failures = failures + 1
        if failures <= 40 then print("  FAIL check " .. checks .. ": " .. tostring(what or debug.traceback("", 2):gsub("\n", " "))) end
    end
end
local function section(name, fn)
    checks, failures = 0, 0
    local t0 = os.clock()
    local ok, err = pcall(fn)
    if not ok then
        failures = failures + 1
        print("  ERROR " .. tostring(err))
    end
    T.ok(failures == 0, string.format("%s (%d checks, %.1fs)", name, checks, os.clock() - t0))
end

local solver, checker, scratch = Solver.new(), Solver.new(), Solver.new()
local work = Generator.newWork()

local function path(list)  -- { {row, col}, ... } -> 0-based array of cell indexes
    local p = {}
    for k, rc in ipairs(list) do p[k - 1] = cellIndex(rc[1], rc[2]) end
    return p, #list
end

local function build(size, list, startSide, endSide)
    local p = Core.newPuzzle()
    local arr, len = path(list)
    return Core.buildFromPath(p, size, arr, len, startSide, endSide), p
end

-- --- scaffolding shared with the C++ tests (same RNG calls in the same order) --------------------------------

local function sideOutOf(size, r, c, rng)
    local sides = {}
    if r == 0 then sides[#sides + 1] = N end
    if c == size - 1 then sides[#sides + 1] = E end
    if r == size - 1 then sides[#sides + 1] = S end
    if c == 0 then sides[#sides + 1] = W end
    if #sides == 0 then return -1 end
    return sides[rng:below(#sides) + 1]
end

local function onEdge(size, cell)
    local r, c = rowOf(cell), colOf(cell)
    return r == 0 or c == 0 or r == size - 1 or c == size - 1
end

-- A random self-avoiding walk from an edge square, cut at its last edge square.
local function randomPuzzle(size, rng, minLength)
    for _attempt = 0, 199 do
        local path_, used = {}, {}
        local r, c
        repeat
            r = rng:below(size)
            c = rng:below(size)
        until onEdge(size, cellIndex(r, c))
        local length = 0
        path_[length] = cellIndex(r, c)
        length = length + 1
        used[cellIndex(r, c)] = true
        while true do
            local options = {}
            for d = 0, 3 do
                local r2, c2 = r + DROW[d], c + DCOL[d]
                if not (r2 < 0 or c2 < 0 or r2 >= size or c2 >= size or used[cellIndex(r2, c2)]) then options[#options + 1] = d end
            end
            if #options == 0 or rng:below(size * size) == 0 then break end
            local d = options[rng:below(#options) + 1]
            r = r + DROW[d]
            c = c + DCOL[d]
            used[cellIndex(r, c)] = true
            path_[length] = cellIndex(r, c)
            length = length + 1
        end
        while length > 1 and not onEdge(size, path_[length - 1]) do length = length - 1 end
        if length >= minLength then
            local startSide = sideOutOf(size, rowOf(path_[0]), colOf(path_[0]), rng)
            local endSide = sideOutOf(size, rowOf(path_[length - 1]), colOf(path_[length - 1]), rng)
            local p = Core.newPuzzle()
            if Core.buildFromPath(p, size, path_, length, startSide, endSide) then return p end
        end
    end
    return nil
end

local function giveRandom(p, rng, percent)
    for i = 0, CELLS - 1 do
        p.given[i] = (p.solution[i] ~= 0 and rng:below(100) < percent) and p.solution[i] or 0
    end
end

local function boardFromSolution(p)
    local b = Core.newBoard(p)
    for i = 0, CELLS - 1 do
        if p.solution[i] ~= 0 then b.cell[i] = TRACK end
    end
    return b
end

-- --- the brute force (shares nothing with the solver) -------------------------------------------------------

-- Every distinct set of track squares reachable by a simple path from the start gate to the end gate that
-- meets the clues and keeps every given's shape. Sets are keyed by a bitmask of the grid.
local function bruteSets(p)
    local sets, count = {}, 0
    local used, path_ = {}, {}
    local function accept(length)
        local rows, cols, set = {}, {}, 0
        for i = 0, p.size - 1 do rows[i] = 0; cols[i] = 0 end
        for i = 0, length - 1 do
            local r, c = rowOf(path_[i]), colOf(path_[i])
            rows[r] = rows[r] + 1
            cols[c] = cols[c] + 1
            set = set + 2 ^ (r * p.size + c)
        end
        for k = 0, p.size - 1 do
            if rows[k] ~= p.rowClue[k] or cols[k] ~= p.colClue[k] then return end
        end
        for cell = 0, CELLS - 1 do
            if p.given[cell] ~= 0 then
                local at = -1
                for i = 0, length - 1 do
                    if path_[i] == cell then at = i end
                end
                if at < 0 then return end
                local mask = 0
                if at == 0 then mask = bit.bor(mask, BIT[p.start.side]) end
                if at == length - 1 then mask = bit.bor(mask, BIT[p.finish.side]) end
                for _j, j in ipairs({ at - 1, at + 1 }) do
                    if j >= 0 and j < length then
                        for d = 0, 3 do
                            if rowOf(path_[j]) - rowOf(cell) == DROW[d] and colOf(path_[j]) - colOf(cell) == DCOL[d] then
                                mask = bit.bor(mask, BIT[d])
                            end
                        end
                    end
                end
                if mask ~= p.given[cell] then return end
            end
        end
        if not sets[set] then
            sets[set] = true
            count = count + 1
        end
    end
    local function walk(length)
        local cell = path_[length - 1]
        if cell == cellIndex(p.finish.row, p.finish.col) then
            accept(length)
            return
        end
        for d = 0, 3 do
            local r, c = rowOf(cell) + DROW[d], colOf(cell) + DCOL[d]
            if inside(p, r, c) and not used[cellIndex(r, c)] then
                used[cellIndex(r, c)] = true
                path_[length] = cellIndex(r, c)
                walk(length + 1)
                used[cellIndex(r, c)] = false
            end
        end
    end
    local start = cellIndex(p.start.row, p.start.col)
    used[start] = true
    path_[0] = start
    walk(1)
    return count, sets
end

-- Routes from the start gate to the end gate through exactly the answer's squares, keeping every given's shape,
-- counted by a plain depth-first walk. Stops at `limit`.
local function bruteRoutes(p, limit)
    local total = Core.totalTrack(p)
    local used, found = {}, 0
    local function walk(i, from, depth)
        if found >= limit then return end
        used[i] = true
        for d = 0, 3 do
            if d ~= from then
                local skip = false
                if p.given[i] ~= 0 and (band(p.given[i], BIT[d]) == 0 or band(p.given[i], BIT[from]) == 0) then skip = true end
                if not skip then
                    local r, c = rowOf(i) + DROW[d], colOf(i) + DCOL[d]
                    if not inside(p, r, c) then
                        if rowOf(i) == p.finish.row and colOf(i) == p.finish.col and d == p.finish.side and depth == total then
                            found = found + 1
                        end
                    else
                        local j = cellIndex(r, c)
                        if p.solution[j] ~= 0 and not used[j]
                            and not (p.given[j] ~= 0 and band(p.given[j], BIT[Core.opposite(d)]) == 0) then
                            walk(j, Core.opposite(d), depth + 1)
                        end
                    end
                end
            end
        end
        used[i] = false
    end
    walk(cellIndex(p.start.row, p.start.col), p.start.side, 1)
    return found
end

-- ============================================================================================================
-- The rules (test_traintracks.cpp)
-- ============================================================================================================

section("RNG: pinned first output and range", function()
    local a, b = Core.newRng(12345), Core.newRng(12345)
    for _i = 1, 1000 do CHECK(a:next() == b:next()) end
    local c = Core.newRng(1)
    for _i = 1, 10000 do
        local x = c:below(7)
        CHECK(x >= 0 and x < 7 and x == math.floor(x))
    end
    CHECK(Core.newRng(0):next() == 0x92CA2F0E, "splitmix32 of seed 0 is 0x92CA2F0E")
end)

section("buildFromPath: clues, shapes, gates, bad input", function()
    --   . S . .
    --   . # # .
    --   . . # .
    --   . . E .
    local ok, p = build(4, { { 0, 1 }, { 1, 1 }, { 1, 2 }, { 2, 2 }, { 3, 2 } }, N, S)
    CHECK(ok)
    CHECK(p.rowClue[0] == 1 and p.rowClue[1] == 2 and p.rowClue[2] == 1 and p.rowClue[3] == 1)
    CHECK(p.colClue[0] == 0 and p.colClue[1] == 2 and p.colClue[2] == 3 and p.colClue[3] == 0)
    CHECK(p.solution[cellIndex(0, 1)] == bit.bor(BIT[N], BIT[S]))
    CHECK(p.solution[cellIndex(1, 1)] == bit.bor(BIT[N], BIT[E]))
    CHECK(p.solution[cellIndex(1, 2)] == bit.bor(BIT[W], BIT[S]))
    CHECK(p.solution[cellIndex(3, 2)] == bit.bor(BIT[N], BIT[S]))
    CHECK(Core.totalTrack(p) == 5)
    -- A gate side pointing into the grid is not a gate.
    CHECK(not build(4, { { 0, 1 }, { 1, 1 }, { 1, 2 }, { 2, 2 }, { 3, 2 } }, S, S))
    -- Not adjacent.
    CHECK(not build(4, { { 0, 0 }, { 0, 2 } }, N, N))
end)

section("rules: legal pieces are six, two connections each", function()
    -- The six legal track pieces: two straights and four corners; every one joins exactly two sides.
    local seen = {}
    for k = 0, 5 do
        CHECK(Core.popcount4(PIECES[k]) == 2)
        CHECK(Core.pieceIndex(PIECES[k]) == k)
        seen[PIECES[k]] = true
    end
    local n = 0
    for _m in pairs(seen) do n = n + 1 end
    CHECK(n == 6, "six distinct pieces")
    CHECK(PIECES[0] == bit.bor(BIT[E], BIT[W]) and PIECES[1] == bit.bor(BIT[N], BIT[S]))
    for _i, m in ipairs({ 0, 1, 7, 15, 3 + 8 + 4 }) do CHECK(Core.pieceIndex(m) == -1, "not a piece: " .. m) end
    CHECK(Core.pieceIndex(PIN_UNKNOWN) == -1)
    -- Every solution square of a generated puzzle is one of the six.
    local made = Generator.generate(Generator.MEDIUM, 3, 2000, work)
    for i = 0, CELLS - 1 do
        local m = made.puzzle.solution[i]
        if m ~= 0 then CHECK(Core.pieceIndex(m) >= 0) end
    end
end)

section("tap cycle, hold, and locked givens", function()
    local ok, p = build(3, { { 0, 0 }, { 0, 1 }, { 0, 2 } }, W, E)
    CHECK(ok)
    p.given[cellIndex(0, 1)] = p.solution[cellIndex(0, 1)]
    CHECK(Core.validPuzzle(p))
    local b = Core.newBoard(p)
    CHECK(b.cell[cellIndex(0, 1)] == TRACK)
    CHECK(b.cell[cellIndex(1, 1)] == EMPTY)
    local i = cellIndex(1, 1)
    -- First tap: track, still automatic.
    CHECK(Core.tapCell(b, p, 1, 1) and b.cell[i] == TRACK and b.pin[i] == 0)
    -- The next tap leaves it undecided, each further tap is the next piece in order, and after the last it is
    -- undecided again: a tap never clears a square.
    CHECK(Core.tapCell(b, p, 1, 1) and b.cell[i] == TRACK and b.pin[i] == PIN_UNKNOWN)
    local taps = 0
    while taps < 10 do
        CHECK(Core.tapCell(b, p, 1, 1))
        taps = taps + 1
        CHECK(b.cell[i] == TRACK)
        if b.pin[i] == PIN_UNKNOWN then break end
        CHECK(b.pin[i] == PIECES[taps - 1])
    end
    CHECK(b.cell[i] == TRACK and b.pin[i] == PIN_UNKNOWN)
    CHECK(taps == 7)
    -- A hold clears track or a cross, and crosses an empty square.
    CHECK(Core.holdCell(b, p, 1, 1) and b.cell[i] == EMPTY and b.pin[i] == 0)
    CHECK(Core.holdCell(b, p, 1, 1) and b.cell[i] == CROSS)
    CHECK(Core.holdCell(b, p, 1, 1) and b.cell[i] == EMPTY)
    CHECK(Core.tapCell(b, p, 1, 1) and Core.tapCell(b, p, 1, 1) and b.pin[i] ~= 0)
    CHECK(Core.holdCell(b, p, 1, 1) and b.cell[i] == EMPTY and b.pin[i] == 0)
    -- A tap on a cross lays track over it, its piece undecided.
    CHECK(Core.holdCell(b, p, 1, 1) and b.cell[i] == CROSS)
    CHECK(Core.tapCell(b, p, 1, 1) and b.cell[i] == TRACK and b.pin[i] == PIN_UNKNOWN)
    CHECK(not Core.tapCell(b, p, 0, 1) and b.cell[cellIndex(0, 1)] == TRACK)   -- given: locked
    CHECK(not Core.holdCell(b, p, 0, 1) and b.cell[cellIndex(0, 1)] == TRACK)
    CHECK(not Core.tapCell(b, p, 3, 0))   -- outside a 3x3
    CHECK(not Core.tapCell(b, p, -1, 0))
    CHECK(not Core.holdCell(b, p, 3, 0))
end)

section("undo and redo, with the 64-move ring", function()
    local rng = Core.newRng(7)
    local p = randomPuzzle(8, rng, 6)
    CHECK(p ~= nil)
    local b = Core.newBoard(p)
    CHECK(not Core.canUndo(b) and not Core.canRedo(b) and Core.undo(b) < 0 and Core.redo(b) < 0)
    Core.holdCell(b, p, 2, 3)   -- a cross
    Core.tapCell(b, p, 2, 3)    -- track laid over it
    Core.tapCell(b, p, 5, 5)
    CHECK(b.cell[cellIndex(2, 3)] == TRACK and b.cell[cellIndex(5, 5)] == TRACK)
    CHECK(Core.undo(b) == cellIndex(5, 5) and b.cell[cellIndex(5, 5)] == EMPTY)
    CHECK(Core.undo(b) == cellIndex(2, 3) and b.cell[cellIndex(2, 3)] == CROSS)
    CHECK(Core.canRedo(b))
    CHECK(Core.redo(b) == cellIndex(2, 3) and b.cell[cellIndex(2, 3)] == TRACK)
    -- A new move drops the redo branch.
    CHECK(Core.tapCell(b, p, 0, 7))
    CHECK(not Core.canRedo(b) and Core.redo(b) < 0)
    CHECK(b.cell[cellIndex(5, 5)] == EMPTY)
    -- ...and the dropped move is gone from the history, not hidden in it.
    CHECK(Core.undo(b) == cellIndex(0, 7))
    CHECK(Core.undo(b) == cellIndex(2, 3) and b.cell[cellIndex(2, 3)] == CROSS)
    CHECK(Core.undo(b) == cellIndex(2, 3) and b.cell[cellIndex(2, 3)] == EMPTY)
    CHECK(Core.undo(b) < 0)

    -- The ring keeps the newest 64 moves. 100 moves on squares that are never givens: undoing all the way must
    -- stop after 64 and leave the board as it stood after move 36.
    local open = Core.newPuzzle()
    local ok = Core.buildFromPath(open, 10, path({ { 0, 0 }, { 0, 1 } }), 2, W, N)
    CHECK(ok)
    b = Core.newBoard(open)
    local snapshot
    for m = 0, 99 do
        local r, c = 2 + (m * 7) % 8, (m * 3) % 10
        CHECK(Core.tapCell(b, open, r, c))
        if m == 35 then snapshot = Core.copyBoard(b) end
    end
    local undone = 0
    while Core.undo(b) >= 0 do undone = undone + 1 end
    CHECK(undone == Core.HISTORY_DEPTH)
    for i = 0, CELLS - 1 do CHECK(b.cell[i] == snapshot.cell[i] and b.pin[i] == snapshot.pin[i]) end
    local redone = 0
    while Core.redo(b) >= 0 do redone = redone + 1 end
    CHECK(redone == Core.HISTORY_DEPTH)
end)

section("row and column counts, clue states", function()
    CHECK(Core.clueState(1, 2) == Core.UNDER)
    CHECK(Core.clueState(2, 2) == Core.MET)
    CHECK(Core.clueState(3, 2) == Core.OVER)
    local rng = Core.newRng(11)
    local p = randomPuzzle(6, rng, 8)
    local b = boardFromSolution(p)
    CHECK(Core.allCluesMet(b, p))
    for k = 0, p.size - 1 do
        CHECK(Core.rowCount(b, p, k) == p.rowClue[k] and Core.colCount(b, p, k) == p.colClue[k])
    end
    -- One extra track square makes its row and column over; the line sums stay the clue sums.
    local extra
    for i = 0, CELLS - 1 do
        if inside(p, rowOf(i), colOf(i)) and p.solution[i] == 0 and not extra then extra = i end
    end
    b.cell[extra] = TRACK
    CHECK(not Core.allCluesMet(b, p))
    CHECK(Core.clueState(Core.rowCount(b, p, rowOf(extra)), p.rowClue[rowOf(extra)]) == Core.OVER)
end)

-- The board's promises about drawn shapes, on any marks at all.
local function checkShapes(b, p, noPins)
    local mask = Core.inferShapes(b, p)
    local parent = {}
    for i = 0, CELLS - 1 do parent[i] = i end
    local function find(i)
        while parent[i] ~= i do i = parent[i] end
        return i
    end
    local loop = false
    for r = 0, p.size - 1 do
        for c = 0, p.size - 1 do
            local i = cellIndex(r, c)
            if b.cell[i] ~= TRACK then
                CHECK(mask[i] == 0)
            else
                local automatic = p.given[i] == 0 and b.pin[i] == 0
                local usable = 0
                for e = 0, 3 do
                    local r3, c3 = r + DROW[e], c + DCOL[e]
                    if not inside(p, r3, c3) then
                        if Core.gateSide(p, r, c) == e then usable = usable + 1 end
                    else
                        local k = cellIndex(r3, c3)
                        if b.cell[k] == EMPTY then
                            usable = usable + 1
                        elseif b.cell[k] == TRACK and band(mask[i], BIT[e]) ~= 0 and band(mask[k], BIT[Core.opposite(e)]) ~= 0 then
                            usable = usable + 1
                        end
                    end
                end
                -- Always a whole piece.
                CHECK(Core.popcount4(mask[i]) == 2)
                if automatic then
                    local function real(e)
                        local r3, c3 = r + DROW[e], c + DCOL[e]
                        if not inside(p, r3, c3) then return Core.gateSide(p, r, c) == e end
                        local k = cellIndex(r3, c3)
                        return b.cell[k] == TRACK and band(mask[i], BIT[e]) ~= 0 and band(mask[k], BIT[Core.opposite(e)]) ~= 0
                    end
                    local function emptyRoom(e)
                        local r3, c3 = r + DROW[e], c + DCOL[e]
                        if not inside(p, r3, c3) or b.cell[cellIndex(r3, c3)] ~= EMPTY then return false, false end
                        return true, Core.rowCount(b, p, r3) < p.rowClue[r3] and Core.colCount(b, p, c3) < p.colClue[c3]
                    end
                    local reals, other = 0, -1
                    for e = 0, 3 do
                        if band(mask[i], BIT[e]) ~= 0 then
                            if real(e) then reals = reals + 1 else other = e end
                        end
                    end
                    if reals == 1 and other >= 0 then
                        local isEmpty, room = emptyRoom(other)
                        if isEmpty and not room then
                            for e = 0, 3 do
                                if band(mask[i], BIT[e]) == 0 then
                                    local _isE, alt = emptyRoom(e)
                                    CHECK(not alt, "an open end prefers a square with room")
                                end
                            end
                        end
                    end
                end
                for d = 0, 3 do
                    if band(mask[i], BIT[d]) ~= 0 then
                        local r2, c2 = r + DROW[d], c + DCOL[d]
                        if not inside(p, r2, c2) then
                            if automatic and Core.gateSide(p, r, c) ~= d then CHECK(usable < 2) end
                        else
                            local j = cellIndex(r2, c2)
                            if automatic then
                                if b.cell[j] == TRACK and band(mask[j], BIT[Core.opposite(d)]) ~= 0 then
                                    if d == E or d == S then
                                        local ri, rj = find(i), find(j)
                                        if ri == rj then loop = true end
                                        parent[ri] = rj
                                    end
                                elseif b.cell[j] ~= EMPTY then
                                    CHECK(usable < 2)
                                end
                            end
                        end
                    end
                end
            end
        end
    end
    if noPins then CHECK(not loop, "automatic shapes never close a loop") end
end

section("inferShapes: pieces, joins, loops, chosen pieces, 1500 random boards", function()
    -- A straight run, a corner, and the gates: drawn exactly as the solution.
    local ok, p = build(3, { { 0, 0 }, { 0, 1 }, { 0, 2 }, { 1, 2 }, { 2, 2 } }, W, S)
    CHECK(ok)
    local mask = Core.inferShapes(boardFromSolution(p), p)
    for i = 0, CELLS - 1 do CHECK(mask[i] == p.solution[i]) end

    -- A U through a 2x2 block, gates on top: the join that would close the block into a loop is never made.
    local ok2, q = build(4, { { 0, 0 }, { 1, 0 }, { 1, 1 }, { 0, 1 } }, W, N)
    CHECK(ok2)
    mask = Core.inferShapes(boardFromSolution(q), q)
    for i = 0, CELLS - 1 do CHECK(mask[i] == q.solution[i]) end

    -- Four marks in a 2x2 with no gate near: three joins, never the fourth.
    local ok3, big = build(8, { { 0, 0 }, { 0, 1 } }, W, N)
    CHECK(ok3)
    local square = Core.newBoard(big)
    for _i, i in ipairs({ cellIndex(4, 4), cellIndex(4, 5), cellIndex(5, 4), cellIndex(5, 5) }) do square.cell[i] = TRACK end
    checkShapes(square, big, true)

    -- A lone mark is a piece: a horizontal straight in open board, a vertical one against the left edge.
    local lone = Core.newBoard(big)
    lone.cell[cellIndex(4, 4)] = TRACK
    lone.cell[cellIndex(6, 0)] = TRACK
    mask = Core.inferShapes(lone, big)
    CHECK(mask[cellIndex(4, 4)] == bit.bor(BIT[E], BIT[W]))
    CHECK(mask[cellIndex(6, 0)] == bit.bor(BIT[N], BIT[S]))
    -- A mark with one track neighbour joins it and runs straight on.
    lone.cell[cellIndex(4, 5)] = TRACK
    mask = Core.inferShapes(lone, big)
    CHECK(mask[cellIndex(4, 4)] == bit.bor(BIT[E], BIT[W]))
    CHECK(mask[cellIndex(4, 5)] == bit.bor(BIT[E], BIT[W]))
    -- ...and bends when the straight on is crossed out.
    lone.cell[cellIndex(4, 6)] = CROSS
    mask = Core.inferShapes(lone, big)
    CHECK(band(mask[cellIndex(4, 5)], BIT[W]) ~= 0)
    CHECK(band(mask[cellIndex(4, 5)], BIT[E]) == 0)

    -- A given's shape: a mark beside it that it does not point at never joins it; one it does point at always does.
    local r = Core.copyPuzzle(big)
    r.given[cellIndex(2, 2)] = bit.bor(BIT[N], BIT[S])
    local beside = Core.newBoard(r)
    beside.cell[cellIndex(2, 1)] = TRACK
    beside.cell[cellIndex(3, 2)] = TRACK
    mask = Core.inferShapes(beside, r)
    CHECK(band(mask[cellIndex(2, 1)], BIT[E]) == 0)
    CHECK(band(mask[cellIndex(3, 2)], BIT[N]) ~= 0)

    -- A chosen piece holds, and pulls in the neighbour it points at.
    local chosen = Core.newBoard(big)
    chosen.cell[cellIndex(3, 3)] = TRACK
    chosen.pin[cellIndex(3, 3)] = bit.bor(BIT[N], BIT[E])
    chosen.cell[cellIndex(3, 4)] = TRACK
    chosen.cell[cellIndex(4, 3)] = TRACK
    mask = Core.inferShapes(chosen, big)
    CHECK(mask[cellIndex(3, 3)] == bit.bor(BIT[N], BIT[E]))
    CHECK(band(mask[cellIndex(3, 4)], BIT[W]) ~= 0)
    CHECK(band(mask[cellIndex(4, 3)], BIT[N]) == 0)   -- it does not point there

    -- Every promise, on boards of random marks.
    local rng = Core.newRng(4242)
    for t = 0, 1499 do
        local size = 4 + rng:below(7)
        local rp = randomPuzzle(size, rng, size)
        CHECK(rp ~= nil)
        local rb = Core.newBoard(rp)
        local pins = t % 2 == 1
        for k = 0, size * size - 1 do
            local i = cellIndex(math.floor(k / size), k % size)
            if rp.given[i] == 0 then
                local roll = rng:below(10)
                rb.cell[i] = roll < 5 and TRACK or (roll < 7 and CROSS or EMPTY)
            end
        end
        if pins then
            for k = 0, size * size - 1 do
                local i = cellIndex(math.floor(k / size), k % size)
                if rb.cell[i] == TRACK and rp.given[i] == 0 and rng:below(3) == 0 then rb.pin[i] = PIECES[rng:below(6)] end
            end
        end
        checkShapes(rb, rp, not pins)
    end
end)

section("tapping steps through all six pieces in order", function()
    local rng = Core.newRng(77)
    for _t = 1, 200 do
        local size = 4 + rng:below(5)
        local p = randomPuzzle(size, rng, size)
        local b = Core.newBoard(p)
        for k = 0, size * size - 1 do
            local i = cellIndex(math.floor(k / size), k % size)
            if p.given[i] == 0 then
                local roll = rng:below(10)
                b.cell[i] = roll < 4 and TRACK or (roll < 6 and CROSS or EMPTY)
            end
        end
        local target = rng:below(size * size)
        local r, c = math.floor(target / size), target % size
        local i = cellIndex(r, c)
        if p.given[i] == 0 then
            b.cell[i] = EMPTY
            CHECK(Core.tapCell(b, p, r, c) and b.pin[i] == 0)
            CHECK(Core.tapCell(b, p, r, c) and b.pin[i] == PIN_UNKNOWN)
            for k = 0, 5 do CHECK(Core.tapCell(b, p, r, c) and b.cell[i] == TRACK and b.pin[i] == PIECES[k]) end
            CHECK(Core.tapCell(b, p, r, c) and b.cell[i] == TRACK and b.pin[i] == PIN_UNKNOWN)
        end
    end
end)

section("win: solutions and near misses, crosses are notes", function()
    local rng = Core.newRng(2026)
    for trial = 0, 149 do
        local size = 4 + trial % 7
        local p = randomPuzzle(size, rng, size)
        giveRandom(p, rng, 20)
        local b = boardFromSolution(p)
        CHECK(Solver.isWin(p, b, solver))
        -- Remove one non-given track square: a clue goes short.
        for i = 0, CELLS - 1 do
            if p.solution[i] ~= 0 and p.given[i] == 0 then
                b.cell[i] = CROSS
                CHECK(not Solver.isWin(p, b, solver))
                b.cell[i] = TRACK
                break
            end
        end
        -- Crosses are notes only: crossing every non-track square still wins.
        for r = 0, size - 1 do
            for c = 0, size - 1 do
                if p.solution[cellIndex(r, c)] == 0 then b.cell[cellIndex(r, c)] = CROSS end
            end
        end
        CHECK(Solver.isWin(p, b, solver))
    end
end)

section("win: a given's shape is a rule", function()
    local ok, p = build(3, { { 0, 0 }, { 1, 0 }, { 1, 1 }, { 1, 2 }, { 0, 2 } }, N, N)
    CHECK(ok)
    local b = boardFromSolution(p)
    CHECK(Solver.isWin(p, b, solver))
    p.given[cellIndex(1, 1)] = bit.bor(BIT[N], BIT[S])   -- a vertical straight where the track runs across
    CHECK(not Core.validPuzzle(p) or not Solver.isWin(p, b, solver))
    p.given[cellIndex(1, 1)] = bit.bor(BIT[W], BIT[N])
    CHECK(Core.validPuzzle(p))
    CHECK(not Solver.isWin(p, b, solver))
end)

section("win: connectivity from station to station, against every subset of a 4x4", function()
    local rng = Core.newRng(99)
    local checked, ambiguous = 0, 0
    local rowmask, colmask = {}, {}
    for k = 0, 3 do
        rowmask[k], colmask[k] = 0, 0
        for j = 0, 3 do
            rowmask[k] = rowmask[k] + 2 ^ (k * 4 + j)
            colmask[k] = colmask[k] + 2 ^ (j * 4 + k)
        end
    end
    for trial = 0, 1999 do
        if checked >= 12 and ambiguous >= 3 then break end
        local p = randomPuzzle(4, rng, 4)
        if trial % 2 == 1 then giveRandom(p, rng, 25) end
        local count, sets = bruteSets(p)
        CHECK(count >= 1)
        if not (checked >= 12 and count < 2) then
            checked = checked + 1
            if count > 1 then ambiguous = ambiguous + 1 end
            local wins = 0
            for subset = 0, 65535 do
                local skip = false
                for cell = 0, CELLS - 1 do
                    if p.given[cell] ~= 0 and band(subset, 2 ^ (rowOf(cell) * 4 + colOf(cell))) == 0 then skip = true end
                end
                if not skip then
                    -- clue filter on the bitmask first, then the real check on a board
                    local meets = true
                    for k = 0, 3 do
                        local rc, cc = band(subset, rowmask[k]), band(subset, colmask[k])
                        local rn, cn = 0, 0
                        for j = 0, 3 do
                            if band(rc, 2 ^ (k * 4 + j)) ~= 0 then rn = rn + 1 end
                            if band(cc, 2 ^ (j * 4 + k)) ~= 0 then cn = cn + 1 end
                        end
                        if rn ~= p.rowClue[k] or cn ~= p.colClue[k] then meets = false break end
                    end
                    if meets then
                        local b = Core.newBoard(p)
                        for k = 0, 15 do
                            local cell = cellIndex(math.floor(k / 4), k % 4)
                            b.cell[cell] = band(subset, 2 ^ k) ~= 0 and TRACK or EMPTY
                        end
                        local win = Solver.isWin(p, b, solver)
                        CHECK(win == (sets[subset] == true), "win equals brute force for subset " .. subset)
                        if win then wins = wins + 1 end
                    end
                end
            end
            CHECK(wins == count)
        end
    end
    CHECK(ambiguous > 0, "the sample held puzzles with more than one answer")
end)

section("solver: countSolutions matches brute force (4x4 and 5x5, with and without givens)", function()
    local rng = Core.newRng(31337)
    local unique, multiple = 0, 0
    for trial = 0, 199 do
        local size = trial < 100 and 4 or 5
        local p = randomPuzzle(size, rng, size)
        giveRandom(p, rng, trial % 3 == 0 and 0 or 15)
        local expected = bruteSets(p)
        CHECK(expected >= 1)
        CHECK(solver:load(p))
        local got = solver:countSolutions(100000)
        CHECK(got == expected, string.format("trial %d size %d: solver %d brute %d", trial, size, got, expected))
        if expected == 1 then unique = unique + 1 else multiple = multiple + 1 end
    end
    CHECK(unique > 0 and multiple > 0)
end)

section("solver: deductions are sound and tiers monotonic", function()
    local rng = Core.newRng(424242)
    local byTier, unsolved = { [0] = 0, 0, 0, 0 }, 0
    for trial = 0, 299 do
        local size = 4 + trial % 9
        local p = randomPuzzle(size, rng, size + math.floor(size / 2))
        giveRandom(p, rng, trial % 4 == 0 and 0 or 5 + trial % 30)
        local solvedAt = {}
        for tier = 1, 3 do
            CHECK(solver:load(p))
            local solved, used = solver:deduce(tier)
            solvedAt[tier] = solved
            CHECK(used <= tier)
            for r = 0, size - 1 do
                for c = 0, size - 1 do
                    local s = solver:square(r, c)
                    if s ~= Solver.UNKNOWN then
                        -- A sound deduction holds for every solution, so it holds for the generated one.
                        CHECK((s == Solver.YES) == (p.solution[cellIndex(r, c)] ~= 0))
                    end
                end
            end
        end
        CHECK(not solvedAt[1] or solvedAt[2])
        CHECK(not solvedAt[2] or solvedAt[3])
        CHECK(solver:load(p))
        local solved, tier = solver:deduce(3)
        if solved then
            byTier[tier] = byTier[tier] + 1
            CHECK(solver:load(p))
            CHECK(solver:countSolutions(2) == 1)   -- solved by deduction means the track set is unique
        else
            unsolved = unsolved + 1
        end
    end
    print(string.format("  deduce: tier0 %d, tier1 %d, tier2 %d, tier3 %d, unsolved %d", byTier[0], byTier[1], byTier[2], byTier[3], unsolved))
    CHECK(byTier[1] > 0 and byTier[2] > 0 and byTier[3] > 0)
end)

section("solver: rating distribution is pinned to the C++ (226 / 14 / 120 / 40)", function()
    -- The rating is part of what a seed means: the generator keeps or rejects a puzzle by it. These are the C++
    -- host test's pinned numbers on the same fixed sample, so every rule is as strong as upstream's.
    local rng = Core.newRng(8086)
    local byTier, unsolved = { [0] = 0, 0, 0, 0 }, 0
    for trial = 0, 399 do
        local size = 5 + trial % 6
        local p = randomPuzzle(size, rng, size + math.floor(size / 2))
        giveRandom(p, rng, trial % 3 == 0 and 0 or 8)
        CHECK(solver:load(p))
        local solved, tier = solver:deduce(3)
        if solved then byTier[tier] = byTier[tier] + 1 else unsolved = unsolved + 1 end
    end
    print(string.format("  pinned: tier1 %d, tier2 %d, tier3 %d, unsolved %d", byTier[1], byTier[2], byTier[3], unsolved))
    CHECK(byTier[0] == 0 and byTier[1] == 226 and byTier[2] == 14 and byTier[3] == 120 and unsolved == 40)
end)

section("solver: a fully given puzzle is tier 1 with one answer; contradictions fail", function()
    local rng = Core.newRng(5)
    for trial = 0, 59 do
        local size = 3 + trial % 10
        local p = randomPuzzle(size, rng, size)
        giveRandom(p, rng, 100)
        CHECK(solver:load(p))
        local solved, tier = solver:deduce(1)
        CHECK(solved and tier <= 1)
        CHECK(solver:load(p))
        CHECK(solver:countSolutions(2) == 1)
    end
    -- Clues that no path can meet.
    local ok, p = build(3, { { 0, 0 }, { 0, 1 }, { 0, 2 } }, W, E)
    CHECK(ok)
    p.rowClue[0] = 2
    p.rowClue[1] = 1
    CHECK(solver:load(p))
    CHECK(solver:countSolutions(10) == 0)
    CHECK(not (solver:deduce(3)))
end)

-- ============================================================================================================
-- The generator (test_generator.cpp)
-- ============================================================================================================

local function solutionIsOnePath(p)
    local track = 0
    for i = 0, CELLS - 1 do if p.solution[i] ~= 0 then track = track + 1 end end
    local r, c, came = p.start.row, p.start.col, p.start.side
    if band(p.solution[cellIndex(r, c)], BIT[came]) == 0 then return false end
    for steps = 1, track do
        local m = p.solution[cellIndex(r, c)]
        if Core.popcount4(m) ~= 2 or band(m, BIT[came]) == 0 then return false end
        local out = Core.dirOfBit(band(m, 15 - BIT[came]))
        local r2, c2 = r + DROW[out], c + DCOL[out]
        if not inside(p, r2, c2) then
            return r == p.finish.row and c == p.finish.col and out == p.finish.side and steps == track
        end
        if band(p.solution[cellIndex(r2, c2)], BIT[Core.opposite(out)]) == 0 then return false end
        r, c, came = r2, c2, Core.opposite(out)
    end
    return false
end

local function biggestHole(p)
    local best = 0
    for k = 1, p.size do
        for r = 0, p.size - k do
            for c = 0, p.size - k do
                local empty = true
                for a = r, r + k - 1 do
                    for b = c, c + k - 1 do
                        if p.solution[cellIndex(a, b)] ~= 0 then empty = false end
                    end
                end
                if empty and k > best then best = k end
            end
        end
    end
    return best
end

-- Everything a level promises of a generated puzzle. `g` is a generateAttempt result.
local function checkPuzzle(level, g)
    local s = Generator.spec(level)
    local p = g.puzzle
    CHECK(p.size == s.size)
    CHECK(Core.validPuzzle(p))
    CHECK(solutionIsOnePath(p), "the solution is one path from station to station")
    CHECK(not (p.start.row == p.finish.row and p.start.col == p.finish.col))
    -- Clues are the solution's counts; path length is in range.
    local track = 0
    for k = 0, p.size - 1 do
        local row, col = 0, 0
        for j = 0, p.size - 1 do
            if p.solution[cellIndex(k, j)] ~= 0 then row = row + 1 end
            if p.solution[cellIndex(j, k)] ~= 0 then col = col + 1 end
        end
        CHECK(row == p.rowClue[k] and col == p.colClue[k])
        track = track + row
    end
    local cells = s.size * s.size
    CHECK(track * 100 >= cells * s.minTrackPct and track * 100 <= cells * s.maxTrackPct)
    -- Givens are solution squares with the solution's shape, within the limits.
    local givens = 0
    for i = 0, CELLS - 1 do
        if p.given[i] ~= 0 then
            givens = givens + 1
            CHECK(p.given[i] == p.solution[i])
        end
    end
    CHECK(givens == g.givens)
    CHECK(givens <= s.maxGivens)
    if s.givenPct > 0 then CHECK(givens <= math.floor(track * s.givenPct / 100)) end
    -- At most one line without track.
    local emptyLines = 0
    for k = 0, p.size - 1 do
        if p.rowClue[k] == 0 then emptyLines = emptyLines + 1 end
        if p.colClue[k] == 0 then emptyLines = emptyLines + 1 end
    end
    CHECK(emptyLines <= 1)
    -- Rated exactly at the level: solved within its tier, and not below it.
    CHECK(checker:load(p))
    local solved, tier = checker:deduce(3)
    CHECK(solved and tier == s.tier)
    if s.tier > 1 then
        CHECK(checker:load(p))
        CHECK(not (checker:deduce(s.tier - 1)), "not solvable by an easier tier")
    end
    -- Exactly one solution (the solver's exhaustive count), and one route through those squares.
    CHECK(checker:load(p))
    CHECK(checker:countSolutions(2) == 1, "exactly one solution")
    CHECK(bruteRoutes(p, 2) == 1, "one route through the answer's squares")
    -- The generated answer wins.
    CHECK(Solver.isWin(p, boardFromSolution(p), checker))
end

local function sameBytes(a, b)
    if a.size ~= b.size then return false end
    for i = 0, MAX - 1 do
        if a.rowClue[i] ~= b.rowClue[i] or a.colClue[i] ~= b.colClue[i] then return false end
    end
    for _k, g in ipairs({ "start", "finish" }) do
        for _j, f in ipairs({ "row", "col", "side" }) do
            if a[g][f] ~= b[g][f] then return false end
        end
    end
    for i = 0, CELLS - 1 do
        if a.given[i] ~= b.given[i] or a.solution[i] ~= b.solution[i] then return false end
    end
    return true
end

section("generator: pinned puzzles match the C++ (seed 42 per level)", function()
    local pinned = { [0] = 0xFDEBC243, 0x7761C1C3, 0xAA70B754 }
    for lv = 0, 2 do
        local g = Generator.generate(lv, 42, 2000, work)
        CHECK(g ~= nil)
        CHECK(Game.puzzleHash(g.puzzle) == pinned[lv], string.format("level %d hash %08X", lv, Game.puzzleHash(g.puzzle)))
    end
end)

section("generator: sizes and difficulties offered", function()
    local sizes = { [0] = 6, 8, 10 }
    local tiers = { [0] = 1, 2, 3 }
    CHECK(Generator.LEVEL_COUNT == 3)
    for lv = 0, 2 do
        local s = Generator.spec(lv)
        CHECK(s.size == sizes[lv] and s.tier == tiers[lv])
        CHECK(s.minTrackPct == 40 and s.maxTrackPct == 60)
    end
    CHECK(Generator.spec(0).givenPct == 25 and Generator.spec(0).maxGivens == 9)
    CHECK(Generator.spec(1).givenPct == 10 and Generator.spec(1).maxGivens == 5)
    CHECK(Generator.spec(2).givenPct == 0 and Generator.spec(2).maxGivens == 2)
end)

section("generator: fallback bank is valid (every entry regenerates, one solution)", function()
    CHECK(Generator.FALLBACK_PER_LEVEL == 6)
    for lv = 0, 2 do
        CHECK(#Generator.FALLBACK[lv] == 6)
        local list = Generator.fallbackEntries(lv)
        CHECK(#list >= 6)
        for index = 0, #list - 1 do
            local g = Generator.loadFallback(lv, index, work)
            CHECK(g ~= nil, "fallback " .. lv .. "/" .. index .. " regenerates")
            if g then
                CHECK(g.seed >= 0xF0000000)
                checkPuzzle(lv, g)
            end
        end
    end
    CHECK(#Generator.fallbackEntries(2) == 6 + 24, "Hard carries 24 extra bundled puzzles")
end)

section("generator: same seed, same puzzle; the winning attempt rebuilds alone", function()
    for lv = 0, 2 do
        for seed = 1, 6 do
            local a = Generator.generate(lv, seed, 2000, work)
            local b = Generator.generate(lv, seed, 2000, work)
            CHECK(a.attempt == b.attempt)
            CHECK(sameBytes(a.puzzle, b.puzzle))
            local again = Generator.generateAttempt(lv, seed, a.attempt, work)
            CHECK(again ~= nil and sameBytes(again.puzzle, a.puzzle))
        end
    end
end)

local sweepStats = {}
for lv, count in pairs({ [0] = 150, 100, 25 }) do
    section(string.format("generator: %d %s puzzles, each with exactly one solution", count, Generator.NAMES[lv]), function()
        local holes, low, attempts, givens = 0, 0, 0, 0
        for i = 0, count - 1 do
            local seed = 0x5EED0000 + i
            local g = Generator.generate(lv, seed, 2000, work)
            CHECK(g ~= nil)
            if g then
                CHECK(g.seed == seed)
                attempts = attempts + g.attempt + 1
                givens = givens + g.givens
                holes = holes + biggestHole(g.puzzle)
                for k = 0, g.puzzle.size - 1 do
                    if g.puzzle.rowClue[k] <= 1 then low = low + 1 end
                    if g.puzzle.colClue[k] <= 1 then low = low + 1 end
                end
                checkPuzzle(lv, g)
            end
        end
        local avgHole, avgLow = holes / count, low / count
        print(string.format("  level %d: attempts avg %.1f, givens avg %.1f, biggest empty square avg %.2f, clues <= 1 avg %.2f",
            lv, attempts / count, givens / count, avgHole, avgLow))
        CHECK(avgHole <= ({ [0] = 2.6, 2.8, 3.3 })[lv] + 0.25, "path shape: biggest hole")
        CHECK(avgLow <= 1.6 + 0.2, "path shape: clues of 0 or 1")
    end)
end

section("generator: CPU per generated puzzle stays under 0.3 s (budgeted deal, os.clock)", function()
    for lv = 0, 2 do
        local n = ({ [0] = 80, 80, 60 })[lv]
        local sum, worst, fallbacks = 0, 0, 0
        for i = 0, n - 1 do
            local t0 = os.clock()
            local deal = Generator.newDeal(lv, 0x61000000 + i, work, 0.15)
            repeat Generator.stepDeal(deal) until deal.done
            local dt = os.clock() - t0
            CHECK(deal.puzzle ~= nil and Core.validPuzzle(deal.puzzle.puzzle), "a deal always yields a valid puzzle")
            sum = sum + dt
            if dt > worst then worst = dt end
            if deal.fallback then fallbacks = fallbacks + 1 end
        end
        print(string.format("  TIME %-6s %d deals: avg %.3fs, worst %.3fs, fallbacks %d", Generator.NAMES[lv], n, sum / n, worst, fallbacks))
        CHECK(sum / n < 0.3, "average under 0.3 s")
        CHECK(worst < 0.3, "worst deal under 0.3 s")
    end
    -- An unbudgeted generate() of Hard is the slow path the budget exists for: report it, do not limit it.
    local sum, worst = 0, 0
    for i = 0, 29 do
        local t0 = os.clock()
        Generator.generate(2, 0x62000000 + i, 2000, work)
        local dt = os.clock() - t0
        sum = sum + dt
        if dt > worst then worst = dt end
    end
    print(string.format("  TIME Hard unbudgeted 30 puzzles: avg %.3fs, worst %.3fs", sum / 30, worst))
    -- A deadline in the past abandons an attempt at once, and a budget of zero goes straight to a bundled puzzle.
    local made, why = Generator.generateAttempt(2, 1, 0, work, nil, os.clock() - 1)
    CHECK(made == nil and why == "timeout")
    local deal = Generator.newDeal(2, 5, work, 0)
    Generator.stepDeal(deal)
    CHECK(deal.done and deal.fallback and deal.puzzle ~= nil)
end)

-- ============================================================================================================
-- The game: CHECK, HINT, win, flow, save (test_game.cpp)
-- ============================================================================================================

local function newGame(level, seed)
    local made = Generator.generate(level, seed, 2000, work)
    assert(made, "generate failed")
    return Game.new(made)
end

local LEVELS3 = { 0, 1, 2 }

section("CHECK flags wrong marks and shapes, never an empty square", function()
    for _l, level in ipairs(LEVELS3) do
        for seed = 1, (level == 2 and 8 or 20) do
            local g = newGame(level, seed)
            local rng = Core.newRng(seed * 31)
            local n = g.puzzle.size
            for r = 0, n - 1 do
                for c = 0, n - 1 do
                    local i = cellIndex(r, c)
                    if g.puzzle.given[i] == 0 then
                        g.board.cell[i] = rng:below(3)
                        if g.board.cell[i] == TRACK and rng:below(3) == 0 then g.board.pin[i] = PIECES[rng:below(6)] end
                    end
                end
            end
            local shapes = Core.inferShapes(g.board, g.puzzle)
            local expected, flaggedRight = 0, true
            local count, wrong = Game.checkBoard(g.puzzle, g.board)
            for r = 0, n - 1 do
                for c = 0, n - 1 do
                    local i = cellIndex(r, c)
                    local state = g.board.cell[i]
                    local bad = (state == TRACK and g.puzzle.solution[i] == 0) or (state == CROSS and g.puzzle.solution[i] ~= 0)
                    if state == TRACK and g.puzzle.solution[i] ~= 0 and g.puzzle.given[i] == 0 and shapes[i] ~= g.puzzle.solution[i] then bad = true end
                    if bad then expected = expected + 1 end
                    if (wrong[i] ~= 0) ~= bad then flaggedRight = false end
                    if state == EMPTY then CHECK(wrong[i] == 0) end
                end
            end
            CHECK(count == expected)
            CHECK(flaggedRight)
        end
    end
end)

section("CHECK: the answer is never wrong; a turned piece is, and HINT puts it right first", function()
    local g = newGame(1, 9)
    for i = 0, CELLS - 1 do
        if inside(g.puzzle, rowOf(i), colOf(i)) and g.puzzle.given[i] == 0 then
            g.board.cell[i] = g.puzzle.solution[i] ~= 0 and TRACK or CROSS
            g.board.pin[i] = g.puzzle.solution[i]
        end
    end
    CHECK(Game.checkBoard(g.puzzle, g.board) == 0)
    local target
    for i = 0, CELLS - 1 do
        if not target and g.board.pin[i] ~= 0 and g.puzzle.given[i] == 0 then target = i end
    end
    CHECK(target ~= nil)
    local other = 0
    for k = 0, 5 do
        if PIECES[k] ~= g.puzzle.solution[target] and other == 0 then other = PIECES[k] end
    end
    g.board.pin[target] = other
    local count, wrong = Game.checkBoard(g.puzzle, g.board)
    CHECK(count >= 1 and wrong[target] == 1)
    local h = Game.findHint(g.puzzle, g.board, scratch)
    CHECK(h.kind == "fixed" and h.cell == target and h.state == TRACK and h.pin == g.puzzle.solution[target])
    CHECK(Game.applyHint(g, h))
    CHECK(Game.checkBoard(g.puzzle, g.board) == 0)
end)

section("CHECK judges a guessed piece: wrong where the answer bends", function()
    local ok, p = build(6, { { 2, 0 }, { 2, 1 }, { 1, 1 }, { 1, 2 }, { 1, 3 }, { 1, 4 }, { 1, 5 } }, W, E)
    CHECK(ok)
    local b = Core.newBoard(p)
    local bend = cellIndex(1, 1)
    b.cell[bend] = TRACK
    local shapes = Core.inferShapes(b, p)
    CHECK(shapes[bend] ~= p.solution[bend])
    local count, wrong = Game.checkBoard(p, b)
    CHECK(count == 1 and wrong[bend] == 1)
    b.cell[bend] = EMPTY
    local run = cellIndex(1, 3)
    b.cell[run] = TRACK
    shapes = Core.inferShapes(b, p)
    count = Game.checkBoard(p, b)
    CHECK(count == (shapes[run] == p.solution[run] and 0 or 1))
end)

section("HINT: always correct, always track, finishes every puzzle", function()
    for _l, level in ipairs(LEVELS3) do
        for seed = 100, 100 + (level == 2 and 4 or 14) do
            local g = newGame(level, seed)
            local n = g.puzzle.size
            local taken, won = 0, false
            while taken <= 2 * n * n and not won do
                local h = Game.findHint(g.puzzle, g.board, scratch)
                CHECK(h.cell >= 0)
                if h.cell < 0 then break end
                CHECK(g.puzzle.given[h.cell] == 0)
                CHECK(h.state == TRACK, "never a cross")
                CHECK(g.puzzle.solution[h.cell] ~= 0)
                if h.kind == "fixed" then
                    CHECK(h.state == TRACK and h.pin == g.puzzle.solution[h.cell])
                else
                    CHECK(h.tier >= 1 and h.tier <= Generator.spec(level).tier)
                end
                CHECK(Game.applyHint(g, h))
                if h.state == TRACK then CHECK(g.board.pin[h.cell] == g.puzzle.solution[h.cell]) end
                won = Solver.isWin(g.puzzle, g.board, checker)
                taken = taken + 1
            end
            CHECK(won)
        end
    end
end)

section("HINT only lays track; a cross on the route is fixed first; undo takes a hint back", function()
    for _l, level in ipairs(LEVELS3) do
        for seed = 200, 205 do
            local g = newGame(level, seed)
            local p = g.puzzle
            local off, on
            for i = 0, CELLS - 1 do
                if inside(p, rowOf(i), colOf(i)) and p.given[i] == 0 then
                    if p.solution[i] == 0 and not off then off = i end
                    if p.solution[i] ~= 0 and not on then on = i end
                end
            end
            CHECK(off and on)
            -- Wrong track alone: left where it is; the hint is track elsewhere.
            Core.setCell(g.board, p, rowOf(off), colOf(off), TRACK)
            local h = Game.findHint(p, g.board, scratch)
            CHECK(h.cell ~= off and h.state == TRACK and p.solution[h.cell] ~= 0)
            -- A cross on the route as well: that comes first, and becomes track.
            Core.setCell(g.board, p, rowOf(on), colOf(on), CROSS)
            h = Game.findHint(p, g.board, scratch)
            CHECK(h.kind == "fixed" and h.cell == on and h.state == TRACK)
            CHECK(Game.applyHint(g, h))
            CHECK(g.board.cell[on] == TRACK and g.board.pin[on] == p.solution[on])
            CHECK(Core.undo(g.board) == on)   -- an ordinary move
            CHECK(g.board.cell[on] == CROSS)
        end
    end
end)

section("HINT finishes around wrong track; the last move is the player's", function()
    local games = 0
    for _l, level in ipairs(LEVELS3) do
        for seed = 1100, 1100 + (level == 2 and 3 or 11) do
            local g = newGame(level, seed)
            local p = g.puzzle
            local rng = Core.newRng(seed)
            local n = p.size
            for _k = 1, n * 2 do
                local r, c = rng:below(n), rng:below(n)
                if rng:below(3) == 0 then Core.holdCell(g.board, p, r, c) else Core.tapCell(g.board, p, r, c) end
                Core.settle(g.board, p)
            end
            local done = Game.isSolved(p, g.board, checker)
            local taken = 0
            while taken < 2 * n * n and not done do
                local h = Game.findHint(p, g.board, scratch)
                CHECK(h.cell >= 0 and h.state == TRACK and p.solution[h.cell] ~= 0)
                if h.cell < 0 then break end
                if Game.hintSolves(g, h, checker) then
                    done = true   -- the last move is the player's
                    break
                end
                CHECK(Game.applyHint(g, h))
                Core.settle(g.board, p)
                CHECK(g.board.cell[h.cell] == TRACK)
                CHECK(g.board.pin[h.cell] == p.solution[h.cell])
                done = Game.isSolved(p, g.board, checker)
                taken = taken + 1
            end
            CHECK(done)
            games = games + 1
        end
    end
    CHECK(games == 12 + 12 + 4)
    -- A hint that would finish the puzzle is found but refused, and asking leaves the board and history alone.
    local g = newGame(1, 21)
    for i = 0, CELLS - 1 do
        if inside(g.puzzle, rowOf(i), colOf(i)) and g.puzzle.given[i] == 0 then
            Core.setCell(g.board, g.puzzle, rowOf(i), colOf(i), g.puzzle.solution[i] ~= 0 and TRACK or CROSS, g.puzzle.solution[i])
        end
    end
    CHECK(Core.undo(g.board) >= 0)   -- take back one move, so one is left
    local before = Core.copyBoard(g.board)
    local h = Game.findHint(g.puzzle, g.board, scratch)
    CHECK(h.cell >= 0)
    CHECK(Game.hintSolves(g, h, scratch))
    for i = 0, CELLS - 1 do CHECK(before.cell[i] == g.board.cell[i] and before.pin[i] == g.board.pin[i]) end
    CHECK(#before.history.moves == #g.board.history.moves and before.history.cursor == g.board.history.cursor)
    CHECK(Core.canRedo(g.board))
    CHECK(Core.undo(g.board) >= 0)   -- two moves from the end the hint is allowed
    local early = Game.findHint(g.puzzle, g.board, scratch)
    CHECK(not Game.hintSolves(g, early, scratch))
end)

section("HINT uses what the player knows (tier 1 on a board one square from done)", function()
    local g = newGame(2, 7)
    local n = g.puzzle.size
    local last
    for r = 0, n - 1 do
        for c = 0, n - 1 do
            local i = cellIndex(r, c)
            if g.puzzle.given[i] == 0 then
                g.board.cell[i] = g.puzzle.solution[i] ~= 0 and TRACK or CROSS
                g.board.pin[i] = g.puzzle.solution[i]
                if g.puzzle.solution[i] ~= 0 then last = i end
            end
        end
    end
    CHECK(last ~= nil)
    g.board.cell[last] = EMPTY
    g.board.pin[last] = 0
    local h = Game.findHint(g.puzzle, g.board, scratch)
    CHECK(h.cell == last and h.state == TRACK and h.tier == 1)
end)

section("an undecided piece is track but holds the win back; stray track does not", function()
    local tried = 0
    for seed = 500, 520 do
        local g = newGame(1, seed)
        local p = g.puzzle
        local target
        for i = 0, CELLS - 1 do
            if not target and inside(p, rowOf(i), colOf(i)) and p.solution[i] ~= 0 and p.given[i] == 0 then target = i end
        end
        if target then
            tried = tried + 1
            local r, c = rowOf(target), colOf(target)
            -- Lay the route except the target, which is automatic track.
            for i = 0, CELLS - 1 do
                if p.solution[i] ~= 0 and p.given[i] == 0 and i ~= target then Core.setCell(g.board, p, rowOf(i), colOf(i), TRACK) end
            end
            CHECK(Core.tapCell(g.board, p, r, c))
            local taps = 0
            while g.board.pin[target] ~= PIN_UNKNOWN and taps < 8 do
                CHECK(Core.tapCell(g.board, p, r, c))
                taps = taps + 1
            end
            CHECK(g.board.cell[target] == TRACK and g.board.pin[target] == PIN_UNKNOWN)
            CHECK(taps == 1, "the tap after the automatic piece")
            CHECK(Core.rowCount(g.board, p, r) == p.rowClue[r] and Core.colCount(g.board, p, c) == p.colClue[c])
            -- All squares right, but not solved until the piece is set.
            CHECK(Solver.isWin(p, g.board, checker))
            CHECK(not Game.isSolved(p, g.board, checker))
            local count, wrong = Game.checkBoard(p, g.board)
            CHECK(count == 1 and wrong[target] == 1)
            local h = Game.findHint(p, g.board, scratch)
            CHECK(h.kind == "fixed" and h.cell == target and h.pin == p.solution[target])
            CHECK(Game.hintSolves(g, h, scratch))
            local set = Core.copyBoard(g.board)
            CHECK(Core.setCell(set, p, r, c, TRACK, p.solution[target]))
            CHECK(Game.isSolved(p, set, checker))
            for k = 0, 5 do
                local other = Core.copyBoard(g.board)
                Core.setCell(other, p, r, c, TRACK, PIECES[k])
                CHECK(Game.isSolved(p, other, checker), "any piece will do for the win")
            end
            -- An undecided piece off the route is stray track and does not hold the win back.
            local stray = Core.copyBoard(g.board)
            for i = 0, CELLS - 1 do
                if p.solution[i] ~= 0 and p.given[i] == 0 then Core.setCell(stray, p, rowOf(i), colOf(i), TRACK, p.solution[i]) end
            end
            local off
            for i = 0, CELLS - 1 do
                if not off and inside(p, rowOf(i), colOf(i)) and p.solution[i] == 0 then off = i end
            end
            CHECK(off and Core.setCell(stray, p, rowOf(off), colOf(off), TRACK, PIN_UNKNOWN))
            CHECK(Game.isSolved(p, stray, checker))
            -- The next tap chooses a piece; undo brings the undecided piece back.
            CHECK(Core.tapCell(g.board, p, r, c) and g.board.pin[target] ~= PIN_UNKNOWN and g.board.pin[target] ~= 0)
            CHECK(Core.undo(g.board) == target and g.board.pin[target] == PIN_UNKNOWN)
        end
    end
    CHECK(tried > 15)
end)

section("stray track does not block the win; a line one square short is not a solve", function()
    for _l, level in ipairs(LEVELS3) do
        for seed = 700, 700 + (level == 2 and 4 or 14) do
            local g = newGame(level, seed)
            local p = g.puzzle
            local stray, lastFree
            for i = 0, CELLS - 1 do
                if inside(p, rowOf(i), colOf(i)) then
                    if p.solution[i] == 0 and not stray then stray = i end
                    if p.solution[i] ~= 0 and p.given[i] == 0 then lastFree = i end
                end
            end
            CHECK(stray and lastFree)
            local shortOne = Game.copy(g)
            for i = 0, CELLS - 1 do
                if p.solution[i] ~= 0 and p.given[i] == 0 then
                    Core.setCell(g.board, p, rowOf(i), colOf(i), TRACK, p.solution[i])
                    if i ~= lastFree then Core.setCell(shortOne.board, p, rowOf(i), colOf(i), TRACK, p.solution[i]) end
                end
            end
            Core.setCell(g.board, p, rowOf(stray), colOf(stray), TRACK)
            Core.setCell(shortOne.board, p, rowOf(stray), colOf(stray), TRACK)
            CHECK(not Solver.isWin(p, g.board, checker), "the clues alone are over")
            CHECK(Game.isSolved(p, g.board, checker))
            CHECK(not Game.isSolved(p, shortOne.board, checker))
            Game.tidySolved(g.board, p)
            for i = 0, CELLS - 1 do
                if inside(p, rowOf(i), colOf(i)) then
                    CHECK((g.board.cell[i] == TRACK) == (p.solution[i] ~= 0))
                    CHECK(g.board.shape[i] == p.solution[i])
                end
            end
        end
    end
end)

section("a line laid from the station is never rerouted by track beside it", function()
    local probes = 0
    local function routeOrder(p)
        local out, row, col, from = {}, p.start.row, p.start.col, p.start.side
        while inside(p, row, col) and #out < CELLS do
            local i = cellIndex(row, col)
            out[#out + 1] = i
            local to = -1
            for d = 0, 3 do
                if band(p.solution[i], BIT[d]) ~= 0 and d ~= from then to = d end
            end
            if to < 0 or (row == p.finish.row and col == p.finish.col and to == p.finish.side) then break end
            row, col, from = row + DROW[to], col + DCOL[to], Core.opposite(to)
        end
        return out
    end
    local function joined(shapes, i, d)
        local j = cellIndex(rowOf(i) + DROW[d], colOf(i) + DCOL[d])
        return band(shapes[i], BIT[d]) ~= 0 and band(shapes[j], BIT[Core.opposite(d)]) ~= 0
    end
    for _l, level in ipairs(LEVELS3) do
        for seed = 500, 500 + (level == 2 and 5 or 17) do
            local g = newGame(level, seed)
            local p = g.puzzle
            local route = routeOrder(p)
            local laid = {}
            for k = 1, math.floor(#route / 2) do
                Core.setCell(g.board, p, rowOf(route[k]), colOf(route[k]), TRACK)
                Core.settle(g.board, p)
                laid[route[k]] = true
            end
            local before = Core.inferShapes(g.board, p)
            for e = 0, CELLS - 1 do
                if inside(p, rowOf(e), colOf(e)) and g.board.cell[e] == EMPTY then
                    local beside = false
                    for d = 0, 3 do
                        local r2, c2 = rowOf(e) + DROW[d], colOf(e) + DCOL[d]
                        if inside(p, r2, c2) and laid[cellIndex(r2, c2)] then beside = true end
                    end
                    if beside then
                        CHECK(Core.setCell(g.board, p, rowOf(e), colOf(e), TRACK))
                        local after = Core.inferShapes(g.board, p)
                        for i = 0, CELLS - 1 do
                            if laid[i] then
                                for _k, d in ipairs({ E, S }) do
                                    if inside(p, rowOf(i) + DROW[d], colOf(i) + DCOL[d]) and joined(before, i, d) then
                                        CHECK(joined(after, i, d), "a drawn join stays")
                                    end
                                end
                            end
                        end
                        probes = probes + 1
                        CHECK(Core.undo(g.board) == e)
                    end
                end
            end
        end
    end
    CHECK(probes > 100)
end)

section("a cycle survives settling and interruptions", function()
    local cycles = 0
    for seed = 800, 806 do
        local g = newGame(0, seed)
        local p = g.puzzle
        for i = 0, CELLS - 1 do
            if inside(p, rowOf(i), colOf(i)) and p.given[i] == 0 then
                local before = Core.copyBoard(g.board)
                local r, c = rowOf(i), colOf(i)
                if g.board.cell[i] ~= TRACK then
                    Core.tapCell(g.board, p, r, c)
                    Core.settle(g.board, p)
                end
                if g.board.pin[i] ~= 0 then
                    g.board = before
                else
                    CHECK(Core.tapCell(g.board, p, r, c))
                    Core.settle(g.board, p)
                    CHECK(g.board.pin[i] == PIN_UNKNOWN)
                    for k = 0, 5 do
                        CHECK(Core.tapCell(g.board, p, r, c))
                        Core.settle(g.board, p)
                        CHECK(g.board.cell[i] == TRACK and g.board.pin[i] == PIECES[k])
                    end
                    CHECK(Core.tapCell(g.board, p, r, c))
                    CHECK(g.board.cell[i] == TRACK and g.board.pin[i] == PIN_UNKNOWN)
                    cycles = cycles + 1
                    g.board = before
                end
            end
        end
    end
    CHECK(cycles > 150)
    -- Interrupted: a neighbour, another square, an undo, or a piece set from outside (as HINT does).
    for seed = 100, 106 do
        local base = newGame(0, seed)
        local p = base.puzzle
        for i = 0, CELLS - 1 do
            local r, c = rowOf(i), colOf(i)
            if inside(p, r, c) and p.given[i] == 0 and (i % 5 == 0) then
                local g = Game.copy(base)
                local neighbour, other
                for d = 0, 3 do
                    local r2, c2 = r + DROW[d], c + DCOL[d]
                    if not neighbour and inside(p, r2, c2) and p.given[cellIndex(r2, c2)] == 0 then neighbour = cellIndex(r2, c2) end
                end
                for j = CELLS - 1, 0, -1 do
                    if not other and inside(p, rowOf(j), colOf(j)) and p.given[j] == 0 and j ~= i and j ~= neighbour then other = j end
                end
                if neighbour and other then
                    CHECK(Core.tapCell(g.board, p, r, c))
                    CHECK(Core.tapCell(g.board, p, r, c))
                    Core.settle(g.board, p)
                    CHECK(g.board.pin[i] == PIN_UNKNOWN)
                    for k = 0, 5 do
                        if k % 3 == 0 then
                            Core.tapCell(g.board, p, rowOf(neighbour), colOf(neighbour))
                        elseif k % 3 == 1 then
                            Core.tapCell(g.board, p, rowOf(other), colOf(other))
                            Core.tapCell(g.board, p, rowOf(other), colOf(other))
                        else
                            Core.tapCell(g.board, p, r, c)
                            Core.undo(g.board)
                        end
                        Core.settle(g.board, p)
                        CHECK(Core.tapCell(g.board, p, r, c))
                        Core.settle(g.board, p)
                        CHECK(g.board.cell[i] == TRACK and g.board.pin[i] == PIECES[k])
                    end
                    CHECK(Core.tapCell(g.board, p, r, c))
                    CHECK(g.board.pin[i] == PIN_UNKNOWN)
                    for k = 0, 5 do
                        Core.setCell(g.board, p, r, c, TRACK, PIECES[k])
                        Core.settle(g.board, p)
                        CHECK(Core.tapCell(g.board, p, r, c))
                        CHECK(g.board.pin[i] == (k < 5 and PIECES[k + 1] or PIN_UNKNOWN))
                    end
                end
            end
        end
    end
end)

section("flow: front door, Back walks toward it and leaves from it", function()
    CHECK(Game.frontDoor(true) == Game.MENU)
    CHECK(Game.frontDoor(false) == Game.NEWGAME)
    CHECK(Game.leavesApp(Game.MENU, true))
    CHECK(not Game.leavesApp(Game.NEWGAME, true))
    CHECK(Game.leavesApp(Game.NEWGAME, false))
    CHECK(not Game.leavesApp(Game.BOARD, false))
    CHECK(not Game.leavesApp(Game.HOWTO, false))
    CHECK(Game.back(Game.NEWGAME, true) == Game.MENU)
    CHECK(Game.back(Game.BOARD, true) == Game.MENU)
    CHECK(Game.back(Game.BOARD, false) == Game.NEWGAME)
    CHECK(Game.back(Game.HOWTO, true) == Game.NEWGAME)
    CHECK(Game.back(Game.HOWTO, false) == Game.NEWGAME)
    for _u, unfinished in ipairs({ true, false }) do
        for _s, start in ipairs({ Game.MENU, Game.HOWTO, Game.NEWGAME, Game.BOARD }) do
            local at, steps = start, 0
            while not Game.leavesApp(at, unfinished) and steps < 4 do
                at = Game.back(at, unfinished)
                steps = steps + 1
            end
            CHECK(Game.leavesApp(at, unfinished))
        end
    end
end)

section("ordinals and assisted", function()
    CHECK(("1" .. Game.ordinalSuffix(1)) == "1st")
    CHECK(Game.ordinalSuffix(2) == "nd" and Game.ordinalSuffix(3) == "rd" and Game.ordinalSuffix(4) == "th")
    for _i, n in ipairs({ 11, 12, 13, 111, 112, 113 }) do CHECK(Game.ordinalSuffix(n) == "th") end
    CHECK(Game.ordinalSuffix(21) == "st" and Game.ordinalSuffix(22) == "nd" and Game.ordinalSuffix(103) == "rd" and Game.ordinalSuffix(0) == "th")
    local g = newGame(0, 1)
    CHECK(not Game.assisted(g))
    g.hints = 1
    CHECK(Game.assisted(g))
    g.hints, g.checks = 0, 1
    CHECK(Game.assisted(g))
end)

local function sameBoard(a, b)
    for i = 0, CELLS - 1 do
        if a.cell[i] ~= b.cell[i] then return false end
    end
    if #a.history.moves ~= #b.history.moves or a.history.cursor ~= b.history.cursor then return false end
    for k, x in ipairs(a.history.moves) do
        local y = b.history.moves[k]
        if x.cell ~= y.cell or x.from ~= y.from or x.to ~= y.to then return false end
    end
    return true
end

section("save: played, written, read back (history, redo, flags, pieces)", function()
    for _l, level in ipairs(LEVELS3) do
        for seed = 300, 303 do
            local s = { menuLevel = 2, hasGame = true, onBoard = seed % 2 == 1, game = newGame(level, seed) }
            s.game.elapsed = 3723 + seed
            s.game.hints = seed % 7
            s.game.checks = seed % 3 == 0 and 65535 or seed % 5
            local rng = Core.newRng(seed)
            local n = s.game.puzzle.size
            for _k = 1, 90 do
                Core.tapCell(s.game.board, s.game.puzzle, rng:below(n), rng:below(n))
                Core.settle(s.game.board, s.game.puzzle)
            end
            Core.undo(s.game.board)
            Core.undo(s.game.board)
            Core.settle(s.game.board, s.game.puzzle)
            local _count, wrong = Game.checkBoard(s.game.puzzle, s.game.board)
            s.game.marked = wrong
            local text = Save.write(s)
            local back = Save.read(text, work)
            CHECK(back ~= nil, "save reads back")
            if back then
                CHECK(back.menuLevel == s.menuLevel and back.hasGame and back.onBoard == s.onBoard)
                CHECK(back.game.level == level and back.game.seed == s.game.seed and back.game.attempt == s.game.attempt)
                CHECK(back.game.elapsed == s.game.elapsed and back.game.hints == s.game.hints and back.game.checks == s.game.checks)
                CHECK(sameBytes(back.game.puzzle, s.game.puzzle))
                CHECK(sameBoard(back.game.board, s.game.board))
                for i = 0, CELLS - 1 do CHECK(back.game.marked[i] == s.game.marked[i]) end
                local before = Core.inferShapes(s.game.board, s.game.puzzle)
                local after = Core.inferShapes(back.game.board, back.game.puzzle)
                for i = 0, CELLS - 1 do CHECK(before[i] == after[i], "the board draws exactly as it did") end
                for i = 0, CELLS - 1 do CHECK(back.game.board.shape[i] == s.game.board.shape[i]) end
                CHECK(Core.redo(back.game.board) >= 0, "redo still works after a reload")
            end
        end
    end
end)

section("save: every kind of bad save is discarded, the difficulty survives", function()
    local s = { menuLevel = 1, hasGame = true, game = newGame(0, 400) }
    local text = Save.write(s)
    local function reject(bad, keepsLevel)
        local out, level = Save.read(bad, work)
        CHECK(out == nil, "rejected")
        CHECK(level == (keepsLevel and 1 or nil), "difficulty kept: " .. tostring(keepsLevel))
    end
    reject("", false)
    reject("garbage", false)
    reject("9" .. text:sub(2), false)                   -- another version
    reject(text:sub(1, 40), true)                       -- truncated mid-board
    reject(text:sub(1, #text - 30), true)
    local function field(index, value)
        local at = 1
        for _f = 1, index - 1 do at = text:find(" ", at, true) + 1 end
        local stop = text:find("[ \n]", at)
        return text:sub(1, at - 1) .. value .. text:sub(stop)
    end
    -- The hash of a puzzle the generator no longer builds (field 8).
    local hash = tostring(Game.puzzleHash(s.game.puzzle))
    reject(field(8, hash:sub(1, -2) .. ((tonumber(hash:sub(-1)) + 1) % 10)), true)
    -- A header field wider than what it is read into: seed (6) and the clock (12) are 32 bits.
    reject(field(6, "4294967303"), true)
    reject(field(12, "4294967301"), true)
    -- SOLVED over a board that is not (field 9).
    reject(field(9, "1"), true)
    -- A negative number in the header.
    reject(text:sub(1, 4) .. "-" .. text:sub(5), false)
    -- A piece that is not one of the six, and a piece on a crossed square.
    local cells = text:find("\n", 1, true) + 1
    local function setAt(str, at, chars) return str:sub(1, at - 1) .. chars .. str:sub(at + #chars) end
    reject(setAt(text, cells, "1E"), true)   -- three connections
    reject(setAt(text, cells, "2F"), true)   -- undecided, but on a cross
    reject(setAt(text, cells, "2A"), true)   -- east-west, but on a cross
    -- The same in the history: a move whose piece is not a piece.
    local history = text:find("\n", cells, true) + 1
    reject(setAt(text, history + 5, "E"), true)
    -- A square state that is not one.
    reject(setAt(text, cells, "7"), true)
    -- No game: the difficulty alone, and that is a good save.
    local bare = Save.read(Save.write({ menuLevel = 2, hasGame = false }), work)
    CHECK(bare and not bare.hasGame and not bare.onBoard and bare.menuLevel == 2)
end)

section("save: flags only on real squares, a bad history is dropped, a given cannot be unlocked", function()
    local s = { menuLevel = 0, hasGame = true, game = newGame(0, 410) }
    local p = s.game.puzzle
    local n = p.size
    local last
    for i = 0, CELLS - 1 do
        if not last and inside(p, rowOf(i), colOf(i)) and p.given[i] == 0 and p.solution[i] == 0 then last = i end
    end
    CHECK(last ~= nil)
    CHECK(Core.tapCell(s.game.board, p, rowOf(last), colOf(last)))   -- stray track
    Core.settle(s.game.board, p)
    local count, wrong = Game.checkBoard(p, s.game.board)
    CHECK(count > 0 and wrong[last] == 1)
    s.game.marked = wrong
    local text = Save.write(s)
    local squares = text:find("\n", 1, true) + 1
    local history = text:find("\n", squares, true) + 1
    local flags = text:find("\n", history, true) + 1
    local at = 3 * (rowOf(last) * n + colOf(last))
    local function setAt(str, pos, chars) return str:sub(1, pos - 1) .. chars .. str:sub(pos + #chars) end
    do
        local back = Save.read(text, work)
        CHECK(back and back.game.marked[last] == 1 and #back.game.board.history.moves == 1)
    end
    -- Version 5: no flags line. The game opens, unflagged.
    do
        local old = "5" .. text:sub(2, flags - 1)
        local back = Save.read(old, work)
        CHECK(back and back.hasGame and sameBoard(back.game.board, s.game.board))
        if back then for i = 0, CELLS - 1 do CHECK(back.game.marked[i] == 0) end end
    end
    -- A square the history does not lead to: the game opens, without its history.
    do
        local back = Save.read(setAt(text, squares + at, "000"), work)
        CHECK(back and back.game.board.cell[last] == EMPTY and #back.game.board.history.moves == 0)
        if back then CHECK(Core.undo(back.game.board) < 0) end
    end
    -- A shape that is not a piece.
    CHECK(Save.read(setAt(text, squares + at + 2, "7"), work) == nil)
    -- A flag past the last square, and a flag on a given.
    do
        local digits = math.floor((n * n + 3) / 4)
        if (n * n) % 4 ~= 0 then CHECK(Save.read(setAt(text, flags + digits - 1, "F"), work) == nil) end
        local given
        for k = 0, n * n - 1 do
            if not given and p.given[cellIndex(math.floor(k / n), k % n)] ~= 0 then given = k end
        end
        CHECK(given ~= nil)
        local digit = tonumber(text:sub(flags + math.floor(given / 4), flags + math.floor(given / 4)), 16)
        local bad = setAt(text, flags + math.floor(given / 4), string.format("%X", bit.bor(digit, 8 / 2 ^ (given % 4))))
        CHECK(Save.read(bad, work) == nil)
    end
    -- A clock far past 32 bits.
    do
        local at2 = 1
        for _f = 1, 11 do at2 = text:find(" ", at2, true) + 1 end
        local stop = text:find(" ", at2, true)
        CHECK(Save.read(text:sub(1, at2 - 1) .. "99999999999" .. text:sub(stop), work) == nil)
    end
    -- A given is track whatever the file says, and history that names a given is thrown away.
    local t = { menuLevel = 0, hasGame = true, game = newGame(0, 500) }
    local given
    for i = 0, CELLS - 1 do if not given and t.game.puzzle.given[i] ~= 0 then given = i end end
    CHECK(given ~= nil)
    t.game.board.cell[given] = EMPTY
    t.game.board.history.moves = { { cell = given, from = TRACK, to = EMPTY, fromPin = 0, toPin = 0 } }
    t.game.board.history.cursor = 1
    local back = Save.read(Save.write(t), work)
    CHECK(back and back.game.board.cell[given] == TRACK and #back.game.board.history.moves == 0)
    if back then CHECK(Core.undo(back.game.board) == -1) end
end)

section("save: a solved game reads back solved, and the solve clears CHECK's flags", function()
    local g = newGame(0, 12)
    local p = g.puzzle
    for i = 0, CELLS - 1 do
        if p.solution[i] ~= 0 and p.given[i] == 0 then Core.setCell(g.board, p, rowOf(i), colOf(i), TRACK, p.solution[i]) end
    end
    Core.settle(g.board, p)
    CHECK(Game.isSolved(p, g.board, checker))
    Game.tidySolved(g.board, p)
    g.solved = true
    local back = Save.read(Save.write({ menuLevel = 0, hasGame = true, onBoard = false, game = g }), work)
    CHECK(back and back.game.solved and not back.onBoard)
    if back then
        CHECK(Game.isSolved(back.game.puzzle, back.game.board, checker))
        for i = 0, CELLS - 1 do CHECK(back.game.marked[i] == 0) end
    end
end)

T.done()
