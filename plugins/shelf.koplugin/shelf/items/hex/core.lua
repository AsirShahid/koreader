--[[--
Hex rules. Port of CrossPlay's HexCore: pure Lua, no KOReader requires.

The board is the standard 11 x 11 rhombus of hexagons (the C++ offers no other size and no swap rule).
Black joins the top edge to the bottom edge, White joins the left edge to the right edge, and a full
board always holds exactly one winning connection, so there are no draws.

Cells are numbered 1..121 (row-major, `cellAt(row, col)` takes 0-based row and column, `rowOf` and
`colOf` give them back). The six neighbours of (r, c) are (r, c+1) (r+1, c) (r+1, c-1) (r, c-1) (r-1, c)
(r-1, c+1), in cycle order: each shares an edge with the next, which is what the bridge table relies on.

Win detection is union-find over the 121 cells plus four virtual border nodes, kept inside the game so
it is incremental. `game.moves` lists the cells played, which is all a save needs (`replay` rebuilds).
]]

local Core = {}

Core.SIZE = 11
Core.CELLS = 121
Core.EMPTY, Core.BLACK, Core.WHITE = 0, 1, 2
Core.TOP, Core.BOTTOM, Core.LEFT, Core.RIGHT = 122, 123, 124, 125
Core.NODES = 125

local SIZE, CELLS = Core.SIZE, Core.CELLS
local TOP, BOTTOM, LEFT, RIGHT = Core.TOP, Core.BOTTOM, Core.LEFT, Core.RIGHT

local NEIGHBOUR_ROW = { 0, 1, 1, 0, -1, -1 }
local NEIGHBOUR_COL = { 1, 0, -1, -1, 0, 1 }

function Core.other(colour) return colour == Core.BLACK and Core.WHITE or Core.BLACK end
function Core.cellAt(row, col) return row * SIZE + col + 1 end
function Core.rowOf(cell) return math.floor((cell - 1) / SIZE) end
function Core.colOf(cell) return (cell - 1) % SIZE end
function Core.onBoard(row, col) return row >= 0 and row < SIZE and col >= 0 and col < SIZE end
function Core.validCell(cell) return type(cell) == "number" and cell >= 1 and cell <= CELLS and cell == math.floor(cell) end

-- NEIGHBOURS[cell][dir] (dir 1..6) is a cell or false off the board.
local NEIGHBOURS = {}
for cell = 1, CELLS do
    local row, col = Core.rowOf(cell), Core.colOf(cell)
    local list = {}
    for dir = 1, 6 do
        local r, c = row + NEIGHBOUR_ROW[dir], col + NEIGHBOUR_COL[dir]
        list[dir] = Core.onBoard(r, c) and Core.cellAt(r, c) or false
    end
    NEIGHBOURS[cell] = list
end
Core.NEIGHBOURS = NEIGHBOURS

function Core.neighbour(cell, dir) return NEIGHBOURS[cell][dir] or nil end

--- Cells next to `cell` that are on the board, as a list.
function Core.neighbours(cell)
    local out = {}
    for dir = 1, 6 do
        local n = NEIGHBOURS[cell][dir]
        if n then out[#out + 1] = n end
    end
    return out
end

-- Bridge table. A cell is a carrier of a bridge when two of its neighbours two apart in the cycle are the
-- bridge's ends; the neighbour between them is the other carrier. BRIDGES[cell][dir] = { end1, end2, partner }
-- or false when the pattern runs off the board.
local BRIDGES = {}
for cell = 1, CELLS do
    local list = {}
    for dir = 1, 6 do
        local first = NEIGHBOURS[cell][dir]
        local between = NEIGHBOURS[cell][dir % 6 + 1]
        local second = NEIGHBOURS[cell][(dir + 1) % 6 + 1]
        list[dir] = (first and between and second) and { first, second, between } or false
    end
    BRIDGES[cell] = list
end
Core.BRIDGES = BRIDGES

--- An empty game with Black to move.
function Core.new()
    local g = { cells = {}, parent = {}, toMove = Core.BLACK, winner = 0, lastMove = nil, moveNumber = 0, moves = {} }
    for i = 1, CELLS do g.cells[i] = 0 end
    for i = 1, Core.NODES do g.parent[i] = i end
    return g
end

--- Copy of a game (the search and the rules probe work on copies).
function Core.copy(g)
    local c = { cells = {}, parent = {}, toMove = g.toMove, winner = g.winner, lastMove = g.lastMove,
                moveNumber = g.moveNumber, moves = {} }
    for i = 1, CELLS do c.cells[i] = g.cells[i] end
    for i = 1, Core.NODES do c.parent[i] = g.parent[i] end
    for i = 1, #g.moves do c.moves[i] = g.moves[i] end
    return c
end

--- Root of a node (no compression, so a position can be asked without changing it).
function Core.find(g, node)
    local parent = g.parent
    for _i = 1, Core.NODES do
        local up = parent[node]
        if up == node then return node end
        node = up
    end
    return node
end

function Core.connected(g, a, b) return Core.find(g, a) == Core.find(g, b) end

local function join(g, a, b)
    local ra, rb = Core.find(g, a), Core.find(g, b)
    if ra == rb then return end
    -- The smaller index wins, so the four border nodes (the largest) never become roots.
    if ra < rb then g.parent[rb] = ra else g.parent[ra] = rb end
end

local function borderNode(cell, colour, second)
    local row, col = Core.rowOf(cell), Core.colOf(cell)
    if colour == Core.BLACK then
        if not second and row == 0 then return TOP end
        if second and row == SIZE - 1 then return BOTTOM end
    else
        if not second and col == 0 then return LEFT end
        if second and col == SIZE - 1 then return RIGHT end
    end
    return nil
end

function Core.over(g) return g.winner ~= 0 end
function Core.winner(g) return g.winner ~= 0 and g.winner or nil end

function Core.legal(g, cell)
    return Core.validCell(cell) and g.winner == 0 and g.cells[cell] == 0
end

--- Places a stone for `g.toMove`. False (and nothing changed) when the cell is not legal.
function Core.play(g, cell)
    if not Core.legal(g, cell) then return false end
    local colour = g.toMove
    g.cells[cell] = colour
    local list = NEIGHBOURS[cell]
    for dir = 1, 6 do
        local n = list[dir]
        if n and g.cells[n] == colour then join(g, cell, n) end
    end
    local first, second = borderNode(cell, colour, false), borderNode(cell, colour, true)
    if first then join(g, cell, first) end
    if second then join(g, cell, second) end
    g.lastMove = cell
    g.moveNumber = g.moveNumber + 1
    g.moves[#g.moves + 1] = cell
    local won
    if colour == Core.BLACK then won = Core.connected(g, TOP, BOTTOM) else won = Core.connected(g, LEFT, RIGHT) end
    if won then
        g.winner = colour
        return true      -- the turn stays put once the game is over
    end
    g.toMove = Core.other(colour)
    return true
end

--- Game after playing `moves` (a list of cells) from the start. Stops at the first illegal move.
function Core.replay(moves)
    local g = Core.new()
    for _i, cell in ipairs(moves or {}) do
        if not Core.play(g, cell) then break end
    end
    return g
end

function Core.full(g)
    for i = 1, CELLS do if g.cells[i] == 0 then return false end end
    return true
end

--- Would `colour` win at once by playing `cell`? Works on a copy.
function Core.winsImmediately(g, cell, colour)
    if not Core.validCell(cell) or g.cells[cell] ~= 0 then return false end
    local probe = Core.copy(g)
    probe.winner = 0
    probe.toMove = colour
    if not Core.play(probe, cell) then return false end
    return probe.winner == colour
end

--- The winner's shortest chain between their two edges, as { [cell] = true } plus an ordered list
-- (from the first edge to the far one); nil while nobody has won. Breadth-first, so it is a
-- shortest connection rather than the whole group.
function Core.winningChain(g)
    local colour = g.winner
    if colour == 0 then return nil end
    local previous, queue, head, tail = {}, {}, 1, 0
    for i = 0, SIZE - 1 do
        local cell = colour == Core.BLACK and Core.cellAt(0, i) or Core.cellAt(i, 0)
        if g.cells[cell] == colour then
            previous[cell] = cell
            tail = tail + 1
            queue[tail] = cell
        end
    end
    local reached
    while head <= tail do
        local cell = queue[head]
        head = head + 1
        local far = colour == Core.BLACK and Core.rowOf(cell) == SIZE - 1 or colour == Core.WHITE and Core.colOf(cell) == SIZE - 1
        if far then reached = cell break end
        for dir = 1, 6 do
            local n = NEIGHBOURS[cell][dir]
            if n and g.cells[n] == colour and not previous[n] then
                previous[n] = cell
                tail = tail + 1
                queue[tail] = n
            end
        end
    end
    if not reached then return nil end
    local list, set = {}, {}
    local cell = reached
    while true do
        table.insert(list, 1, cell)
        set[cell] = true
        if previous[cell] == cell then break end
        cell = previous[cell]
    end
    return set, list
end

--- Flood fill from the board alone: does `colour` own a connection between its edges? (Used to check
-- the union-find, and by the search's playouts in its own copy.)
function Core.floodConnects(cells, colour)
    local seen, stack, top = {}, {}, 0
    for i = 0, SIZE - 1 do
        local cell = colour == Core.BLACK and Core.cellAt(0, i) or Core.cellAt(i, 0)
        if cells[cell] == colour then seen[cell] = true; top = top + 1; stack[top] = cell end
    end
    while top > 0 do
        local cell = stack[top]
        top = top - 1
        if colour == Core.BLACK and Core.rowOf(cell) == SIZE - 1 or colour == Core.WHITE and Core.colOf(cell) == SIZE - 1 then
            return true
        end
        for dir = 1, 6 do
            local n = NEIGHBOURS[cell][dir]
            if n and cells[n] == colour and not seen[n] then seen[n] = true; top = top + 1; stack[top] = n end
        end
    end
    return false
end

return Core
