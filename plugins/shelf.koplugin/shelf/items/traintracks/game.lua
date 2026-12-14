--[[--
Train Tracks, one game in progress: the puzzle, the player's board, and what the help buttons do to them.
Port of CrossPlay's TrainTracksGame.h and TrainTracksFlow.h. Pure Lua.

A game is a plain table:
    g.level      0 easy, 1 medium, 2 hard
    g.seed, g.attempt   rebuild the puzzle (nothing else about it is saved)
    g.puzzle, g.board
    g.elapsed    seconds spent on the board
    g.hints, g.checks   how much help the run took
    g.solved
    g.marked[0..143]    CHECK's flags, kept until the next CHECK or the solve
]]

local bit = require("bit")
local Core = require("shelf/items/traintracks/core")
local Solver = require("shelf/items/traintracks/solver")

local band = bit.band
local MAX, CELLS = Core.MAX_SIZE, Core.MAX_CELLS
local DROW, DCOL = Core.DROW, Core.DCOL
local BIT = Core.BIT
local TRACK, EMPTY, CROSS = Core.TRACK, Core.EMPTY, Core.CROSS
local PIN_UNKNOWN = Core.PIN_UNKNOWN
local rowOf, colOf, cellIndex, inside = Core.rowOf, Core.colOf, Core.cellIndex, Core.inside
local opposite = Core.opposite

local Game = {}

--- A new game on a generated puzzle (the table generateAttempt returns).
function Game.new(made)
    return {
        level = made.level, seed = made.seed, attempt = made.attempt,
        puzzle = made.puzzle, board = Core.newBoard(made.puzzle),
        elapsed = 0, hints = 0, checks = 0, solved = false, marked = Core.zeros(),
    }
end

function Game.copy(g)
    local q = {}
    for k, v in pairs(g) do q[k] = v end
    q.puzzle = Core.copyPuzzle(g.puzzle)
    q.board = Core.copyBoard(g.board)
    q.marked = {}
    for i = 0, CELLS - 1 do q.marked[i] = g.marked[i] end
    return q
end

function Game.assisted(g) return g.hints ~= 0 or g.checks ~= 0 end

--- FNV-1a over the whole puzzle (the bytes of the C++ struct: size, clues, gates, givens, solution). A save
-- carries it so a puzzle that no longer regenerates the same is discarded rather than misread.
function Game.puzzleHash(p)
    local h = 2166136261
    local function feed(x)
        h = Core.mul32(bit.bxor(h, x) % 4294967296, 16777619)
    end
    feed(p.size)
    for i = 0, MAX - 1 do feed(p.rowClue[i]) end
    for i = 0, MAX - 1 do feed(p.colClue[i]) end
    feed(p.start.row); feed(p.start.col); feed(p.start.side)
    feed(p.finish.row); feed(p.finish.col); feed(p.finish.side)
    for i = 0, CELLS - 1 do feed(p.given[i]) end
    for i = 0, CELLS - 1 do feed(p.solution[i]) end
    return h
end

--- A marked square that contradicts the answer: track where there is none, or a cross where there is track.
-- An empty square is never wrong.
function Game.isWrong(p, b, i)
    if b.cell[i] == TRACK then return p.solution[i] == 0 end
    if b.cell[i] == CROSS then return p.solution[i] ~= 0 end
    return false
end

--- A track square on the route drawn in a shape the answer does not have, given the shapes the board draws.
-- The route is unique, so each of its squares has one right piece. An undecided piece is never right.
function Game.isWrongShape(p, b, shapes, i)
    if b.cell[i] ~= TRACK or p.solution[i] == 0 or p.given[i] ~= 0 then return false end
    return b.pin[i] == PIN_UNKNOWN or shapes[i] ~= p.solution[i]
end

--- CHECK. Returns (count, wrong) where wrong[0..143] flags squares marked wrong and route squares drawn in a
-- shape the answer does not have.
function Game.checkBoard(p, b)
    local shapes = Core.inferShapes(b, p)
    local wrong, count = {}, 0
    for i = 0, CELLS - 1 do
        local bad = inside(p, rowOf(i), colOf(i)) and (Game.isWrong(p, b, i) or Game.isWrongShape(p, b, shapes, i))
        wrong[i] = bad and 1 or 0
        if bad then count = count + 1 end
    end
    return count, wrong
end

-- HINT: one square, always correct, and always track: a hint lays track or turns track already laid to the
-- answer's piece. It never lays a cross and never takes track away.
--
-- A cross on the route comes first, becoming track, then a route square drawn in the wrong piece, set to the
-- answer's. Otherwise the solver reasons forward from the player's marks that are right, leaving out any that
-- are wrong so nothing is deduced from them, and stops at the lowest tier that decides a square the player
-- has left empty is track.
-- Returns { cell, state, pin, kind = "none"|"fixed"|"track", tier }.
function Game.findHint(p, b, solver)
    local hint = { cell = -1, state = EMPTY, pin = 0, kind = "none", tier = 0 }
    local n = p.size
    for r = 0, n - 1 do
        for c = 0, n - 1 do
            local i = cellIndex(r, c)
            if b.cell[i] == CROSS and p.solution[i] ~= 0 then
                hint.cell, hint.state, hint.kind = i, TRACK, "fixed"
                return hint
            end
        end
    end
    -- Then a wrong shape, put right by setting the answer's piece.
    local shapes = Core.inferShapes(b, p)
    for i = 0, CELLS - 1 do
        if inside(p, rowOf(i), colOf(i)) and Game.isWrongShape(p, b, shapes, i) then
            hint.cell, hint.state, hint.pin, hint.kind = i, TRACK, p.solution[i], "fixed"
            return hint
        end
    end
    solver = solver or Solver.new()
    if solver:load(p) and solver:applyRightMarks(b) then
        for tier = 1, 3 do
            solver:deduce(tier)
            for r = 0, n - 1 do
                for c = 0, n - 1 do
                    local i = cellIndex(r, c)
                    if b.cell[i] == EMPTY and solver:square(r, c) == Solver.YES then
                        hint.cell, hint.state, hint.kind, hint.tier = i, TRACK, "track", tier
                        return hint
                    end
                end
            end
        end
    end
    -- Every generated puzzle solves by tier 3, so this is only reached by a board the deduction cannot extend.
    for r = 0, n - 1 do
        for c = 0, n - 1 do
            local i = cellIndex(r, c)
            if b.cell[i] == EMPTY and p.solution[i] ~= 0 then
                hint.cell, hint.state, hint.kind = i, TRACK, "track"
                return hint
            end
        end
    end
    return hint
end

--- Applies a hint as an ordinary move, so it can be undone like any other. Track a hint lays is the answer's
-- piece, set.
function Game.applyHint(game, hint)
    if hint.cell < 0 then return false end
    local pin = hint.state == TRACK and game.puzzle.solution[hint.cell] or 0
    return Core.setCell(game.board, game.puzzle, rowOf(hint.cell), colOf(hint.cell), hint.state, pin)
end

--- Whether the line drawn from the start gate, followed piece by piece, leaves through the end gate having
-- run through every square of the route. Track laid elsewhere does not stop it counting.
function Game.lineSolves(p, b)
    local shapes = Core.inferShapes(b, p)
    local row, col, from = p.start.row, p.start.col, p.start.side
    for steps = 1, CELLS do
        local i = cellIndex(row, col)
        local piece = shapes[i]
        if b.cell[i] ~= TRACK or p.solution[i] == 0 or band(piece, BIT[from]) == 0 or Core.popcount4(piece) ~= 2 then
            return false
        end
        local to = Core.dirOfBit(band(piece, 15 - BIT[from]))
        if not to then return false end
        if row == p.finish.row and col == p.finish.col and to == p.finish.side then
            return steps == Core.totalTrack(p)
        end
        row = row + DROW[to]
        col = col + DCOL[to]
        if not inside(p, row, col) then return false end
        from = opposite(to)
    end
    return false
end

--- Whether a square of the route still has its piece undecided. Finishing is laying the route, pieces and all,
-- so a question mark on it holds the win back; one off the route is stray track and holds nothing back.
function Game.routeUndecided(p, b)
    for i = 0, CELLS - 1 do
        if p.solution[i] ~= 0 and b.cell[i] == TRACK and b.pin[i] == PIN_UNKNOWN then return true end
    end
    return false
end

--- Solved: no route square left undecided, and either the marks alone satisfy every rule (isWin) or the drawn
-- line is the route whatever else is on the board.
function Game.isSolved(p, b, scratch)
    if Game.routeUndecided(p, b) then return false end
    return Game.lineSolves(p, b) or Solver.isWin(p, b, scratch)
end

--- A solved board drawn as the answer: track off the route is taken away, and every route square shows its own
-- piece. Outside the history, since a solved game takes no more moves.
function Game.tidySolved(b, p)
    for i = 0, CELLS - 1 do
        if b.cell[i] == TRACK and p.solution[i] == 0 then b.cell[i] = EMPTY end
        b.pin[i] = 0
        b.shape[i] = p.solution[i]
    end
end

--- Whether a hint would finish the puzzle. The last move is the player's: a hint that solves it is refused.
-- Tried on a copy of the board.
function Game.hintSolves(game, hint, scratch)
    if hint.cell < 0 then return false end
    local probe = Core.copyBoard(game.board)
    local pin = hint.state == TRACK and game.puzzle.solution[hint.cell] or 0
    if not Core.setCell(probe, game.puzzle, rowOf(hint.cell), colOf(hint.cell), hint.state, pin) then return false end
    Core.settle(probe, game.puzzle)
    return Game.isSolved(game.puzzle, probe, scratch)
end

--- "ST", "ND", "RD" or "TH" for a count: 1st, 2nd, 3rd, 4th, 11th, 12th, 13th, 21st.
function Game.ordinalSuffix(n)
    local m100, m10 = n % 100, n % 10
    if m100 >= 11 and m100 <= 13 then return "th" end
    if m10 == 1 then return "st" end
    if m10 == 2 then return "nd" end
    if m10 == 3 then return "rd" end
    return "th"
end

-- Navigation (TrainTracksFlow.h): four screens and no game machine.
Game.MENU, Game.HOWTO, Game.NEWGAME, Game.BOARD = "menu", "howto", "new", "board"

--- The screen the app opens on, and the one Back reaches last.
function Game.frontDoor(unfinished) return unfinished and Game.MENU or Game.NEWGAME end

--- Where Back goes.
function Game.back(screen, unfinished)
    if screen == Game.HOWTO then return Game.NEWGAME end
    return Game.frontDoor(unfinished)
end

--- Back from the front door leaves the app, whichever screen that is.
function Game.leavesApp(screen, unfinished) return screen == Game.frontDoor(unfinished) end

return Game
