--[[--
Battleship rules and gunner. Pure Lua: no KOReader modules.
Port of CrossPlay src/apps_local/battleship/BattleshipCore.{h,cpp}.

Ten by ten, cells numbered 0..99 as row * 10 + col (row 0 at the top). Columns are letters and rows
are numbers in names ("C4": third column, fourth row). Milton Bradley's fleet, ship indexes 1..5:
carrier (5), battleship (4), cruiser (3), submarine (3), destroyer (2).

A ship is where its bow is and which way it lies: { bow = cell, horizontal = true|false }.
A side is { fleet = { ships = {5 ships} }, shots = { [cell] = true }, placed = bool }: its fleet and
every cell the other player has fired at it. Whether a shot hit is answered by the fleet, never stored.
A game is { side = { [0] = side, [1] = side }, turn = 0|1, last_shot = cell or nil }.
A hit does not buy another shot. Everything that can be derived (winner, sunk) is derived.
]]

local bit = require("bit")

local Core = {
    SIZE = 10,
    CELLS = 100,
    SHIP_COUNT = 5,
    FLEET_CELLS = 17,
    LENGTH = { 5, 4, 3, 3, 2 },
    NAMES = { "Carrier", "Battleship", "Cruiser", "Submarine", "Destroyer" },
}

local SIZE, CELLS, SHIPS, LENGTH = Core.SIZE, Core.CELLS, Core.SHIP_COUNT, Core.LENGTH

function Core.cellOf(row, col) return row * SIZE + col end
function Core.rowOf(cell) return math.floor(cell / SIZE) end
function Core.colOf(cell) return cell % SIZE end
function Core.shipName(i) return Core.NAMES[i] or "" end

--- "C4" for a cell, or "" when out of range.
function Core.cellName(cell)
    if cell == nil or cell < 0 or cell >= CELLS then return "" end
    return string.char(65 + Core.colOf(cell)) .. tostring(Core.rowOf(cell) + 1)
end

-- Random numbers: the same 32-bit xorshift as CrossPlay, so a seed gives the same fleets and shots.
-- A generator is a table { state = uint32 }; every function that needs one takes it.
function Core.newRng(seed)
    seed = (seed or 1) % 4294967296
    if seed == 0 then seed = 0x9E3779B9 end
    return { state = bit.tobit(seed) }
end

--- Next value, 0..2^32-1.
function Core.nextRandom(rng)
    local s = rng.state
    if s == 0 then s = bit.tobit(0x9E3779B9) end
    s = bit.bxor(s, bit.lshift(s, 13))
    s = bit.bxor(s, bit.rshift(s, 17))
    s = bit.bxor(s, bit.lshift(s, 5))
    rng.state = s
    return s % 4294967296
end

-- One fleet -----------------------------------------------------------------

--- The index-th (0-based) cell of a ship, counting from the bow. No bounds check.
function Core.shipCell(ship, index)
    return ship.horizontal and (ship.bow + index) or (ship.bow + index * SIZE)
end

local function collide(a, lengthA, b, lengthB)
    for i = 0, lengthA - 1 do
        local ca = Core.shipCell(a, i)
        for j = 0, lengthB - 1 do
            if ca == Core.shipCell(b, j) then return true end
        end
    end
    return false
end

local function fitsBoard(ship, length)
    if ship.bow < 0 or ship.bow >= CELLS then return false end
    if ship.horizontal then return Core.colOf(ship.bow) + length <= SIZE end
    return Core.rowOf(ship.bow) + length <= SIZE
end

--- In bounds and clear of every other ship. `index` is the slot being placed (it is skipped).
function Core.canPlace(fleet, index, candidate)
    if index < 1 or index > SHIPS then return false end
    local length = LENGTH[index]
    if not fitsBoard(candidate, length) then return false end
    for i = 1, SHIPS do
        if i ~= index and fleet.ships[i] and collide(candidate, length, fleet.ships[i], LENGTH[i]) then return false end
    end
    return true
end

--- Which ship occupies a cell (1..5), or nil. This is the fleet answering.
function Core.shipAt(fleet, cell)
    if cell < 0 or cell >= CELLS then return nil end
    for i = 1, SHIPS do
        local ship = fleet.ships[i]
        if ship then
            for j = 0, LENGTH[i] - 1 do
                if Core.shipCell(ship, j) == cell then return i end
            end
        end
    end
    return nil
end

function Core.newFleet()
    local fleet = { ships = {} }
    for i = 1, SHIPS do fleet.ships[i] = { bow = 0, horizontal = true } end
    return fleet
end

function Core.copyFleet(fleet)
    local out = { ships = {} }
    for i = 1, SHIPS do out.ships[i] = { bow = fleet.ships[i].bow, horizontal = fleet.ships[i].horizontal } end
    return out
end

local function clearOfFirst(fleet, count, candidate, length)
    for i = 1, count do
        if collide(candidate, length, fleet.ships[i], LENGTH[i]) then return false end
    end
    return true
end

--- A legal random layout (rejection sampling, as in CrossPlay). Fills `fleet` in place.
function Core.randomFleet(fleet, rng)
    for i = 1, SHIPS do
        local length = LENGTH[i]
        for _attempt = 1, 512 do
            local candidate = { horizontal = Core.nextRandom(rng) % 2 == 1 }
            local span = SIZE - length + 1
            local row = Core.nextRandom(rng) % (candidate.horizontal and SIZE or span)
            local col = Core.nextRandom(rng) % (candidate.horizontal and span or SIZE)
            candidate.bow = Core.cellOf(row, col)
            if clearOfFirst(fleet, i - 1, candidate, length) then
                fleet.ships[i] = candidate
                break
            end
        end
    end
    return fleet
end

-- One side -------------------------------------------------------------------

function Core.newSide() return { fleet = Core.newFleet(), shots = {}, placed = false } end

function Core.shotAt(side, cell) return side.shots[cell] == true end

function Core.markShot(side, cell)
    if cell >= 0 and cell < CELLS then side.shots[cell] = true end
end

function Core.sunk(side, index)
    if index < 1 or index > SHIPS then return false end
    for i = 0, LENGTH[index] - 1 do
        if not side.shots[Core.shipCell(side.fleet.ships[index], i)] then return false end
    end
    return true
end

function Core.sunkCount(side)
    local n = 0
    for i = 1, SHIPS do if Core.sunk(side, i) then n = n + 1 end end
    return n
end

function Core.defeated(side) return side.placed and Core.sunkCount(side) == SHIPS end

function Core.shotsTaken(side)
    local n = 0
    for cell = 0, CELLS - 1 do if side.shots[cell] then n = n + 1 end end
    return n
end

function Core.hitsTaken(side)
    local n = 0
    for cell = 0, CELLS - 1 do
        if side.shots[cell] and Core.shipAt(side.fleet, cell) then n = n + 1 end
    end
    return n
end

-- The game ----------------------------------------------------------------------

function Core.new()
    return { side = { [0] = Core.newSide(), [1] = Core.newSide() }, turn = 0, last_shot = nil }
end

function Core.bothPlaced(g) return g.side[0].placed and g.side[1].placed end
function Core.over(g) return Core.defeated(g.side[0]) or Core.defeated(g.side[1]) end

--- 0 or 1, or nil while the game is running.
function Core.winner(g)
    if Core.defeated(g.side[0]) then return 1 end
    if Core.defeated(g.side[1]) then return 0 end
    return nil
end

--- Hands a fleet in and passes the turn. Refused unless it is that side's turn and it has not placed.
function Core.place(g, side, fleet)
    if side ~= 0 and side ~= 1 then return false end
    if g.turn ~= side then return false end
    if g.side[side].placed then return false end
    for i = 1, SHIPS do
        if not Core.canPlace(fleet, i, fleet.ships[i]) then return false end
    end
    g.side[side].fleet = Core.copyFleet(fleet)
    g.side[side].placed = true
    g.turn = 1 - side
    g.last_shot = nil
    return true
end

--- The side to move fires at `cell` on the other side; the turn passes (a hit buys no extra shot).
-- Refused (false) for a bad cell, a repeat, unplaced fleets or a finished game.
function Core.fire(g, cell)
    if cell < 0 or cell >= CELLS then return false end
    if not Core.bothPlaced(g) then return false end
    if Core.over(g) then return false end
    local shooter = g.turn
    local target = g.side[1 - shooter]
    if target.shots[cell] then return false end
    target.shots[cell] = true
    g.last_shot = cell
    g.turn = 1 - shooter
    return true
end

--- True when the shot that produced this state hit. The turn has passed, so the side that was shot
-- at is the one whose turn it now is.
function Core.lastShotHit(g)
    if g.last_shot == nil then return false end
    return Core.shipAt(g.side[g.turn].fleet, g.last_shot) ~= nil
end

--- The ship that last shot sank (1..5), or nil.
function Core.lastShotSank(g)
    if not Core.lastShotHit(g) then return nil end
    local target = g.side[g.turn]
    local ship = Core.shipAt(target.fleet, g.last_shot)
    return Core.sunk(target, ship) and ship or nil
end

-- The gunner ----------------------------------------------------------------------

local function unresolvedHit(side, cell)
    if not side.shots[cell] then return false end
    local ship = Core.shipAt(side.fleet, cell)
    if not ship then return false end
    return not Core.sunk(side, ship)
end

-- A step that stays on the board and does not wrap a row.
local function step(cell, dRow, dCol)
    local row, col = Core.rowOf(cell) + dRow, Core.colOf(cell) + dCol
    if row < 0 or row >= SIZE or col < 0 or col >= SIZE then return nil end
    return Core.cellOf(row, col)
end

-- Walks across a run of unresolved hits and returns the first cell past the end, if it is on the
-- board and unshot: where the rest of a wounded ship has to be.
local function endOfRun(side, cell, dRow, dCol)
    local at = cell
    for _guard = 1, SIZE do
        local nxt = step(at, dRow, dCol)
        if not nxt then return nil end
        if not side.shots[nxt] then return nxt end
        if not unresolvedHit(side, nxt) then return nil end
        at = nxt
    end
    return nil
end

local DIR_ROW = { -1, 1, 0, 0 }
local DIR_COL = { 0, 0, -1, 1 }

local function smallestAfloat(side)
    local shortest = SIZE
    for i = 1, SHIPS do
        if not Core.sunk(side, i) and LENGTH[i] < shortest then shortest = LENGTH[i] end
    end
    return shortest < 1 and 1 or shortest
end

--- The computer's next shot at `target` (a side), as a cell, or nil. Hunt and target, as CrossPlay:
-- finish a wounded ship along its line, else probe a lone hit's neighbours, else hunt on a lattice as
-- coarse as the shortest ship still afloat. A hit on an already-sunk ship counts as finished business.
-- The gunner is stateless: everything it knows is on the board.
function Core.chooseShot(target, rng)
    local candidates, count = {}, 0
    for cell = 0, CELLS - 1 do
        if unresolvedHit(target, cell) then
            for axis = 0, 1 do
                local dRow = axis == 0 and 0 or 1
                local dCol = axis == 0 and 1 or 0
                local neighbour = step(cell, dRow, dCol)
                if neighbour and unresolvedHit(target, neighbour) then
                    local e = endOfRun(target, cell, -dRow, -dCol)
                    if e then count = count + 1; candidates[count] = e end
                    e = endOfRun(target, neighbour, dRow, dCol)
                    if e then count = count + 1; candidates[count] = e end
                end
            end
        end
    end
    if count == 0 then
        for cell = 0, CELLS - 1 do
            if unresolvedHit(target, cell) then
                for dir = 1, 4 do
                    local neighbour = step(cell, DIR_ROW[dir], DIR_COL[dir])
                    if neighbour and not target.shots[neighbour] then
                        count = count + 1
                        candidates[count] = neighbour
                    end
                end
            end
        end
    end
    if count == 0 then
        local stride = smallestAfloat(target)
        for cell = 0, CELLS - 1 do
            if not target.shots[cell] and (Core.rowOf(cell) + Core.colOf(cell)) % stride == 0 then
                count = count + 1
                candidates[count] = cell
            end
        end
    end
    if count == 0 then
        for cell = 0, CELLS - 1 do
            if not target.shots[cell] then count = count + 1; candidates[count] = cell end
        end
    end
    if count == 0 then return nil end
    return candidates[Core.nextRandom(rng) % count + 1]
end

return Core
