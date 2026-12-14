--[[--
Train Tracks model. Port of CrossPlay's TrainTracksCore.h. Pure Lua: no KOReader requires.

The grid is N x N (N <= 12). The track runs from the start gate to the end gate, both on the outer edge,
through every track square exactly once. Each row and column clue counts the track squares in that line.

The player marks squares, not pieces: a square is empty, track or crossed (a note meaning "no track here").
Shapes are inferred for drawing. Given squares are locked track whose shape is shown, so a given also fixes
its two connections; the solver treats them that way too.

Conventions (kept from the C++ so every seed builds the same puzzle):
  * rows, columns and cell indexes are 0-based; cell = row * 12 + col whatever the puzzle's size
  * every per-cell array is a table indexed 0..143 (use Core.zeros())
  * directions: 0 north, 1 east, 2 south, 3 west; a connection mask has bit d set for direction d
  * the second gate is called `finish` (`end` is a Lua keyword)
]]

local bit = require("bit")
local band, bor, bxor, rshift = bit.band, bit.bor, bit.bxor, bit.rshift

local Core = {}

Core.MAX_SIZE = 12
Core.MIN_SIZE = 3
Core.MAX_CELLS = 144
Core.NORTH, Core.EAST, Core.SOUTH, Core.WEST = 0, 1, 2, 3
Core.DROW = { [0] = -1, 0, 1, 0 }
Core.DCOL = { [0] = 0, 1, 0, -1 }
Core.HISTORY_DEPTH = 64

-- Square states.
Core.EMPTY, Core.TRACK, Core.CROSS = 0, 1, 2
-- A pin for track whose piece is left undecided (drawn as a question mark): all four connections.
Core.PIN_UNKNOWN = 15
-- Clue states.
Core.UNDER, Core.MET, Core.OVER = 0, 1, 2

local MAX, CELLS = Core.MAX_SIZE, Core.MAX_CELLS
local TRACK, EMPTY, CROSS = Core.TRACK, Core.EMPTY, Core.CROSS
local DROW, DCOL = Core.DROW, Core.DCOL
local BIT = { [0] = 1, 2, 4, 8 }
local POP = { [0] = 0, 1, 1, 2, 1, 2, 2, 3, 1, 2, 2, 3, 2, 3, 3, 4 }
local PIN_UNKNOWN = Core.PIN_UNKNOWN

Core.BIT = BIT

function Core.dirBit(d) return BIT[d] end
function Core.opposite(d) return (d + 2) % 4 end
function Core.popcount4(mask) return POP[mask] end
function Core.cellIndex(row, col) return row * MAX + col end
function Core.rowOf(cell) return (cell - cell % MAX) / MAX end
function Core.colOf(cell) return cell % MAX end

local cellIndex, rowOf, colOf, popcount4 = Core.cellIndex, Core.rowOf, Core.colOf, Core.popcount4
local function opposite(d) return (d + 2) % 4 end

--- A fresh per-cell array of zeros (0..143).
function Core.zeros()
    local t = {}
    for i = 0, CELLS - 1 do t[i] = 0 end
    return t
end

--- Bit position of a one-bit mask (direction index), or nil.
function Core.dirOfBit(mask)
    for d = 0, 3 do if mask == BIT[d] then return d end end
    return nil
end

-- A small deterministic RNG (splitmix32). The seed fully defines a puzzle, so this must never change
-- behaviour: 32-bit unsigned arithmetic on Lua numbers, exact because every intermediate stays below 2^53.
local TWO32 = 4294967296

local function u32(x) return x % TWO32 end

--- (a * b) mod 2^32 for a, b in [0, 2^32).
local function mul32(a, b)
    local ah, al = rshift(a, 16), band(a, 0xFFFF)
    return (al * b + ((ah * b) % 65536) * 65536) % TWO32
end
Core.mul32 = mul32

local Rng = {}
Rng.__index = Rng
Core.Rng = Rng

function Core.newRng(seed) return setmetatable({ state = u32(seed) }, Rng) end

function Rng:next()
    local s = (self.state + 0x9E3779B9) % TWO32
    self.state = s
    local z = mul32(u32(bxor(s, rshift(s, 16))), 0x85EBCA6B)
    z = mul32(u32(bxor(z, rshift(z, 13))), 0xC2B2AE35)
    return u32(bxor(z, rshift(z, 16)))
end

--- Uniform in [0, n). n must be > 0.
function Rng:below(n)
    return math.floor(self:next() * n / TWO32)
end

-- ---------------------------------------------------------------------------
-- Puzzle

function Core.newPuzzle()
    local clue_r, clue_c = {}, {}
    for i = 0, MAX - 1 do clue_r[i] = 0; clue_c[i] = 0 end
    return {
        size = 0, rowClue = clue_r, colClue = clue_c,
        start = { row = 0, col = 0, side = 0 }, finish = { row = 0, col = 0, side = 0 },
        given = Core.zeros(), solution = Core.zeros(),
    }
end

function Core.copyPuzzle(p)
    local q = Core.newPuzzle()
    q.size = p.size
    for i = 0, MAX - 1 do q.rowClue[i] = p.rowClue[i]; q.colClue[i] = p.colClue[i] end
    q.start = { row = p.start.row, col = p.start.col, side = p.start.side }
    q.finish = { row = p.finish.row, col = p.finish.col, side = p.finish.side }
    for i = 0, CELLS - 1 do q.given[i] = p.given[i]; q.solution[i] = p.solution[i] end
    return q
end

function Core.inside(p, row, col)
    return row >= 0 and col >= 0 and row < p.size and col < p.size
end
local inside = Core.inside

--- The gate side of a square, or -1 when the square has no gate.
function Core.gateSide(p, row, col)
    if p.start.row == row and p.start.col == col then return p.start.side end
    if p.finish.row == row and p.finish.col == col then return p.finish.side end
    return -1
end
local gateSide = Core.gateSide

function Core.gateOnEdge(p, g)
    if not inside(p, g.row, g.col) or g.side > 3 or g.side < 0 then return false end
    return not inside(p, g.row + DROW[g.side], g.col + DCOL[g.side])
end

function Core.totalTrack(p)
    local total = 0
    for i = 0, p.size - 1 do total = total + p.rowClue[i] end
    return total
end

--- Structural sanity only: sizes, gates and clue sums.
function Core.validPuzzle(p)
    if p.size < Core.MIN_SIZE or p.size > MAX then return false end
    if not Core.gateOnEdge(p, p.start) or not Core.gateOnEdge(p, p.finish) then return false end
    if p.start.row == p.finish.row and p.start.col == p.finish.col then return false end
    local rows, cols = 0, 0
    for i = 0, p.size - 1 do
        if p.rowClue[i] > p.size or p.colClue[i] > p.size then return false end
        rows = rows + p.rowClue[i]
        cols = cols + p.colClue[i]
    end
    if rows ~= cols or rows < 2 then return false end
    for r = 0, MAX - 1 do
        for c = 0, MAX - 1 do
            local g = p.given[cellIndex(r, c)]
            if g ~= 0 then
                if not inside(p, r, c) or popcount4(band(g, 15)) ~= 2 or g > 15 then return false end
                local side = gateSide(p, r, c)
                for d = 0, 3 do
                    if band(g, BIT[d]) ~= 0 and not inside(p, r + DROW[d], c + DCOL[d]) and d ~= side then return false end
                end
                if side >= 0 and band(g, BIT[side]) == 0 then return false end
            end
        end
    end
    return true
end

--- Fills clues, gates and the solution masks from an ordered path of squares (`path[0..length-1]`).
-- `p` is reset first. startSide / endSide must point out of the grid from the first and last squares.
-- Givens are cleared. Returns true when the result is a valid puzzle.
function Core.buildFromPath(p, size, path, length, startSide, endSide)
    if size < Core.MIN_SIZE or size > MAX or length < 2 then return false end
    if not BIT[startSide] or not BIT[endSide] then return false end
    local fresh = Core.newPuzzle()
    for k, v in pairs(fresh) do p[k] = v end
    p.size = size
    p.start = { row = rowOf(path[0]), col = colOf(path[0]), side = startSide }
    p.finish = { row = rowOf(path[length - 1]), col = colOf(path[length - 1]), side = endSide }
    for i = 0, length - 1 do
        local r, c = rowOf(path[i]), colOf(path[i])
        if r >= size or c >= size or p.solution[path[i]] ~= 0 then return false end
        local mask = 0
        if i == 0 then mask = bor(mask, BIT[startSide]) end
        if i == length - 1 then mask = bor(mask, BIT[endSide]) end
        for _j, j in ipairs({ i - 1, i + 1 }) do
            if j >= 0 and j < length then
                local dr, dc = rowOf(path[j]) - r, colOf(path[j]) - c
                local dir = -1
                for d = 0, 3 do
                    if DROW[d] == dr and DCOL[d] == dc then dir = d end
                end
                if dir < 0 then return false end
                mask = bor(mask, BIT[dir])
            end
        end
        p.solution[path[i]] = mask
        p.rowClue[r] = p.rowClue[r] + 1
        p.colClue[c] = p.colClue[c] + 1
    end
    return Core.validPuzzle(p)
end

-- ---------------------------------------------------------------------------
-- The player's board

--- A fresh board for puzzle p: givens are track, nothing else is marked.
function Core.newBoard(p)
    local b = { cell = Core.zeros(), pin = Core.zeros(), shape = Core.zeros(), history = { moves = {}, cursor = 0 } }
    for i = 0, CELLS - 1 do b.cell[i] = p.given[i] ~= 0 and TRACK or EMPTY end
    return b
end

function Core.resetBoard(b, p)
    local fresh = Core.newBoard(p)
    for k, v in pairs(fresh) do b[k] = v end
end

function Core.copyBoard(b)
    local q = { cell = {}, pin = {}, shape = {}, history = { moves = {}, cursor = b.history.cursor } }
    for i = 0, CELLS - 1 do q.cell[i] = b.cell[i]; q.pin[i] = b.pin[i]; q.shape[i] = b.shape[i] end
    for k, m in ipairs(b.history.moves) do
        q.history.moves[k] = { cell = m.cell, from = m.from, to = m.to, fromPin = m.fromPin, toPin = m.toPin }
    end
    return q
end

local function pushMove(h, m)
    -- a new move drops whatever could have been redone
    for k = #h.moves, h.cursor + 1, -1 do h.moves[k] = nil end
    if #h.moves == Core.HISTORY_DEPTH then table.remove(h.moves, 1) end
    h.moves[#h.moves + 1] = m
    h.cursor = #h.moves
end

function Core.canUndo(b) return b.history.cursor > 0 end
function Core.canRedo(b) return b.history.cursor < #b.history.moves end

--- Sets a square, and for track the piece chosen for it (0: automatic), and records it. Givens and squares
-- outside the grid are refused; setting what is already there is not a move.
function Core.setCell(b, p, row, col, state, pin)
    pin = pin or 0
    if not inside(p, row, col) or state > CROSS or state < 0 then return false end
    if state ~= TRACK then pin = 0 end
    local i = cellIndex(row, col)
    if p.given[i] ~= 0 or (b.cell[i] == state and b.pin[i] == pin) then return false end
    pushMove(b.history, { cell = i, from = b.cell[i], to = state, fromPin = b.pin[i], toPin = pin })
    b.cell[i] = state
    b.pin[i] = pin
    return true
end

--- Undo and redo return the square they changed, or -1 when there is nothing.
function Core.undo(b)
    local h = b.history
    if h.cursor == 0 then return -1 end
    local m = h.moves[h.cursor]
    h.cursor = h.cursor - 1
    b.cell[m.cell] = m.from
    b.pin[m.cell] = m.fromPin
    return m.cell
end

function Core.redo(b)
    local h = b.history
    if h.cursor >= #h.moves then return -1 end
    h.cursor = h.cursor + 1
    local m = h.moves[h.cursor]
    b.cell[m.cell] = m.to
    b.pin[m.cell] = m.toPin
    return m.cell
end

-- ---------------------------------------------------------------------------
-- Clues as drawn

function Core.rowCount(b, p, row)
    local n = 0
    for c = 0, p.size - 1 do
        if b.cell[row * MAX + c] == TRACK then n = n + 1 end
    end
    return n
end

function Core.colCount(b, p, col)
    local n = 0
    for r = 0, p.size - 1 do
        if b.cell[r * MAX + col] == TRACK then n = n + 1 end
    end
    return n
end

function Core.clueState(count, clue)
    if count < clue then return Core.UNDER end
    if count == clue then return Core.MET end
    return Core.OVER
end

function Core.allCluesMet(b, p)
    for i = 0, p.size - 1 do
        if Core.rowCount(b, p, i) ~= p.rowClue[i] or Core.colCount(b, p, i) ~= p.colClue[i] then return false end
    end
    return true
end
local rowCount, colCount = Core.rowCount, Core.colCount

-- ---------------------------------------------------------------------------
-- Shapes for drawing, and what a tap and a hold do.
--
-- Every track square draws one whole piece, two connections. A given's piece is its own, and so is a piece
-- the player chose (Board.pin), whatever it points at: CHECK is what says a piece is wrong. The rest are
-- automatic and follow these rules, earlier rules first, never closing a loop:
--   1. a gate square connects through its gate;
--   2. a join drawn last time (Board.shape) between two squares that are both still automatic track stays;
--   3. an end drawn last time toward a square that has since become track joins it;
--   4. a fixed piece pointing at an automatic neighbour with room pulls it in;
--   5. automatic neighbours join where a square has no other way to reach two connections, then by the most
--      constrained square first;
--   6. a square still short of two points its open ends at empty squares (or its gate), first into a row or
--      column that still has room for track, then running straight on. Boxed in, it takes the piece that
--      leaves the board least, and never one that closes a loop with a piece already pointing at it.

-- The six pieces, in the order an isolated square tries them and a tap steps through them: across, up and
-- down, then the corners clockwise from north-east. Index 0..5.
Core.PIECES = {
    [0] = bor(BIT[1], BIT[3]), bor(BIT[0], BIT[2]), bor(BIT[0], BIT[1]),
    bor(BIT[1], BIT[2]), bor(BIT[2], BIT[3]), bor(BIT[3], BIT[0]),
}
local PIECES = Core.PIECES

--- A piece's place in PIECES (0..5), the order a tap steps through, or -1 for anything that is not a piece.
function Core.pieceIndex(piece)
    for k = 0, 5 do
        if PIECES[k] == piece then return k end
    end
    return -1
end

local function isTrack(b, p, row, col)
    return inside(p, row, col) and b.cell[row * MAX + col] == TRACK
end
Core.isTrack = isTrack

--- The piece a track square is fixed to, or 0 if it is automatic (an undecided piece counts as automatic).
function Core.fixedPiece(b, p, i)
    if b.cell[i] ~= TRACK then return 0 end
    if p.given[i] ~= 0 then return p.given[i] end
    return b.pin[i] == PIN_UNKNOWN and 0 or b.pin[i]
end
local fixedPiece = Core.fixedPiece

-- Whether square i may connect in direction d at all, whatever is there now.
local function mayConnect(b, p, i, d)
    local r, c = rowOf(i), colOf(i)
    local r2, c2 = r + DROW[d], c + DCOL[d]
    if not inside(p, r2, c2) then return gateSide(p, r, c) == d end
    local j = cellIndex(r2, c2)
    if b.cell[j] == CROSS then return false end
    local other = fixedPiece(b, p, j)
    return other == 0 or band(other, BIT[opposite(d)]) ~= 0
end

--- The piece drawn on every square, as a connection mask table (0..143). Always two connections per track
-- square; 0 elsewhere.
function Core.inferShapes(b, p)
    local n = p.size
    local automatic, mask, parent = {}, {}, {}
    for i = 0, CELLS - 1 do mask[i] = 0; parent[i] = i; automatic[i] = false end
    local function find(i)
        while parent[i] ~= i do
            parent[i] = parent[parent[i]]
            i = parent[i]
        end
        return i
    end
    local function join(a, c)
        local ra, rb = find(a), find(c)
        if ra == rb then return false end
        parent[ra] = rb
        return true
    end
    local cellv = b.cell
    for r = 0, n - 1 do
        for c = 0, n - 1 do
            local i = r * MAX + c
            if cellv[i] == TRACK then
                mask[i] = fixedPiece(b, p, i)
                automatic[i] = mask[i] == 0
                local side = gateSide(p, r, c)
                if automatic[i] and side >= 0 then mask[i] = BIT[side] end -- 1
            end
        end
    end
    -- Fixed pieces that point at each other are already one chain.
    for r = 0, n - 1 do
        for c = 0, n - 1 do
            local i = r * MAX + c
            if cellv[i] == TRACK and not automatic[i] then
                for _k, d in ipairs({ 1, 2 }) do
                    if band(mask[i], BIT[d]) ~= 0 and isTrack(b, p, r + DROW[d], c + DCOL[d]) then
                        local j = cellIndex(r + DROW[d], c + DCOL[d])
                        if not automatic[j] and band(mask[j], BIT[opposite(d)]) ~= 0 then join(i, j) end
                    end
                end
            end
        end
    end
    local function link(i, d)
        local j = cellIndex(rowOf(i) + DROW[d], colOf(i) + DCOL[d])
        if not join(i, j) then return false end
        mask[i] = bor(mask[i], BIT[d])
        mask[j] = bor(mask[j], BIT[opposite(d)])
        return true
    end
    -- 2 and 3: what was drawn last time. Both sides' ends first, then one side's.
    local shape = b.shape
    local function room(i) return automatic[i] and POP[mask[i]] < 2 end
    for r = 0, n - 1 do
        for c = 0, n - 1 do
            local i = r * MAX + c
            for d = 0, 3 do
                if room(i) and band(shape[i], BIT[d]) ~= 0 and isTrack(b, p, r + DROW[d], c + DCOL[d]) then
                    local j = cellIndex(r + DROW[d], c + DCOL[d])
                    local kept
                    if automatic[j] then
                        kept = room(j) and band(shape[j], BIT[opposite(d)]) ~= 0
                    else
                        kept = band(mask[j], BIT[opposite(d)]) ~= 0
                    end
                    if kept then link(i, d) end
                end
            end
        end
    end
    for r = 0, n - 1 do
        for c = 0, n - 1 do
            local i = r * MAX + c
            for d = 0, 3 do
                if room(i) and band(shape[i], BIT[d]) ~= 0 and isTrack(b, p, r + DROW[d], c + DCOL[d]) then
                    local j = cellIndex(r + DROW[d], c + DCOL[d])
                    if room(j) then link(i, d) end
                end
            end
        end
    end
    -- 4: a fixed piece pulls in the automatic neighbour it points at, if that neighbour still has room.
    for r = 0, n - 1 do
        for c = 0, n - 1 do
            local i = r * MAX + c
            if cellv[i] == TRACK and not automatic[i] then
                for d = 0, 3 do
                    if band(mask[i], BIT[d]) ~= 0 and isTrack(b, p, r + DROW[d], c + DCOL[d]) then
                        local j = cellIndex(r + DROW[d], c + DCOL[d])
                        if automatic[j] and POP[mask[j]] < 2 then
                            if join(i, j) then mask[j] = bor(mask[j], BIT[opposite(d)]) end
                        end
                    end
                end
            end
        end
    end
    -- 5: automatic neighbours. openJoins gives the count and the directions still possible from i.
    local function openJoins(i)
        if not automatic[i] or POP[mask[i]] >= 2 then return 0, 0 end
        local dirs, count = 0, 0
        for d = 0, 3 do
            if band(mask[i], BIT[d]) == 0 then
                local r2, c2 = rowOf(i) + DROW[d], colOf(i) + DCOL[d]
                if isTrack(b, p, r2, c2) then
                    local j = cellIndex(r2, c2)
                    if automatic[j] and POP[mask[j]] < 2 and find(i) ~= find(j) then
                        dirs = bor(dirs, BIT[d])
                        count = count + 1
                    end
                end
            end
        end
        return count, dirs
    end
    local progress = true
    while progress do
        progress = false
        -- Forced: a square with no more open joins than it needs takes them all.
        for i = 0, CELLS - 1 do
            if automatic[i] then
                local open, dirs = openJoins(i)
                local need = 2 - POP[mask[i]]
                if open ~= 0 and open <= need then
                    for d = 0, 3 do
                        if band(dirs, BIT[d]) ~= 0 and POP[mask[i]] < 2 then
                            if link(i, d) then progress = true end
                        end
                    end
                end
            end
        end
        if not progress then
            -- Otherwise one join, at the most constrained square, toward its most constrained neighbour.
            local best, bestOpen = -1, 5
            for i = 0, CELLS - 1 do
                if automatic[i] then
                    local open = openJoins(i)
                    if open > 0 and open < bestOpen then
                        best = i
                        bestOpen = open
                    end
                end
            end
            if best < 0 then break end
            local _open, dirs = openJoins(best)
            local pick, pickOpen = -1, 5
            for d = 0, 3 do
                if band(dirs, BIT[d]) ~= 0 then
                    local j = cellIndex(rowOf(best) + DROW[d], colOf(best) + DCOL[d])
                    local open = openJoins(j)
                    if open < pickOpen then
                        pick = d
                        pickOpen = open
                    end
                end
            end
            if pick >= 0 then progress = link(best, pick) end
        end
    end
    -- 6: open ends. An end toward an empty square whose row and column both still have room for track (or
    -- toward the gate) scores 3, toward any other empty square 2, toward anything else on the board 1, off
    -- the board 0; the best whole piece that keeps the square's joins wins, and with one end set, running
    -- straight on beats turning. An end that meets a piece already pointing back is a join: worth most,
    -- unless it would close a loop, which is worth least.
    local function endScore(i, d)
        local r2, c2 = rowOf(i) + DROW[d], colOf(i) + DCOL[d]
        if not inside(p, r2, c2) then return gateSide(p, rowOf(i), colOf(i)) == d and 3 or 0 end
        local j = cellIndex(r2, c2)
        if cellv[j] == TRACK and band(mask[j], BIT[opposite(d)]) ~= 0 then
            return find(i) == find(j) and 0 or 4
        end
        if not mayConnect(b, p, i, d) then return 1 end
        if cellv[j] ~= EMPTY then return 1 end
        local has_room = rowCount(b, p, r2) < p.rowClue[r2] and colCount(b, p, c2) < p.colClue[c2]
        return has_room and 3 or 2
    end
    for i = 0, CELLS - 1 do
        if automatic[i] and POP[mask[i]] < 2 then
            local chosen, best = 0, -1
            for k = 0, 5 do
                local piece = PIECES[k]
                if band(piece, mask[i]) == mask[i] then
                    local score = 0
                    for d = 0, 3 do
                        if band(piece, BIT[d]) ~= 0 and band(mask[i], BIT[d]) == 0 then score = score + endScore(i, d) end
                    end
                    local straight = k == 0 or k == 1
                    local rank = 2 * score + ((POP[mask[i]] == 1 and straight) and 1 or 0)
                    if rank > best then
                        best = rank
                        chosen = piece
                    end
                end
            end
            for d = 0, 3 do
                if band(chosen, BIT[d]) ~= 0 and band(mask[i], BIT[d]) == 0
                    and isTrack(b, p, rowOf(i) + DROW[d], colOf(i) + DCOL[d]) then
                    local j = cellIndex(rowOf(i) + DROW[d], colOf(i) + DCOL[d])
                    if band(mask[j], BIT[opposite(d)]) ~= 0 then join(i, j) end
                end
            end
            mask[i] = chosen
        end
    end
    return mask
end

--- Records what the board draws now, so the next inference keeps its joins. Called after every change the
-- player sees.
function Core.settle(b, p)
    local nxt = Core.inferShapes(b, p)
    for i = 0, CELLS - 1 do b.shape[i] = nxt[i] end
end

--- A tap. An empty square becomes track with an automatic piece; the next tap leaves its piece undecided, and
-- each tap after that steps through the six pieces in PIECES order, always the same whatever is around the
-- square. After the last piece the square is undecided again. A tap never clears a square: that is the
-- hold's job. A tap on a cross lays track over it, its piece undecided. Givens are refused.
function Core.tapCell(b, p, row, col)
    if not inside(p, row, col) then return false end
    local i = cellIndex(row, col)
    if p.given[i] ~= 0 then return false end
    if b.cell[i] == EMPTY then return Core.setCell(b, p, row, col, TRACK, 0) end
    if b.cell[i] == CROSS then return Core.setCell(b, p, row, col, TRACK, PIN_UNKNOWN) end
    local chosen = b.pin[i]
    if chosen == 0 then return Core.setCell(b, p, row, col, TRACK, PIN_UNKNOWN) end
    local nxt = chosen == PIN_UNKNOWN and 0 or Core.pieceIndex(chosen) + 1
    return Core.setCell(b, p, row, col, TRACK, (nxt >= 0 and nxt < 6) and PIECES[nxt] or PIN_UNKNOWN)
end

--- A hold takes a square back a step: track or a cross to empty, and an empty square to a cross.
function Core.holdCell(b, p, row, col)
    if not inside(p, row, col) then return false end
    local i = cellIndex(row, col)
    return Core.setCell(b, p, row, col, b.cell[i] == EMPTY and CROSS or EMPTY, 0)
end

return Core
