--[[--
Knucklebones rules. Port of CrossPlay's KnucklebonesCore.h and KnucklebonesBrain.h. Pure Lua.

Two players, a 3x3 grid each, one die. On your turn you roll, then drop the die into one of your
three columns. Placing a value destroys every copy of that value in the opponent's matching column.
A column scores each distinct value as v * n * n (n = copies of v in the column). The match ends the
moment either grid fills; the higher total wins.

Layout: game.grid[seat][column][row], seats 1 and 2, columns and rows 1..3. Row 1 is the near end:
a column always holds its dice from row 1 upward with no gaps. 0 means empty. game.turn is the seat
on the move, game.die the value it has rolled and must place (0 after the game ends).

The die source is injectable: Core.new(seed, rand) and Core.place(game, col, rand) take an optional
rand(n) returning 1..n; otherwise the game's xorshift32 state (game.rng) is used, as in the C++.
]]

local bit = require("bit")

local Core = {}

Core.COLUMNS = 3
Core.ROWS = 3
Core.FACES = 6
Core.EMPTY = 0

local function u32(v) return v % 4294967296 end

function Core.nextRandom(state)
    if state == 0 then state = 0x9E3779B9 end
    local s = bit.tobit(state)
    s = bit.bxor(s, bit.lshift(s, 13))
    s = bit.bxor(s, bit.rshift(s, 17))
    s = bit.bxor(s, bit.lshift(s, 5))
    return u32(s)
end

local function rollDie(game, rand)
    if rand then return rand(6) end
    game.rng = Core.nextRandom(game.rng)
    return game.rng % 6 + 1
end

local function emptyGrid()
    local g = {}
    for c = 1, 3 do g[c] = { 0, 0, 0 } end
    return g
end

function Core.new(seed, rand)
    local game = { grid = { emptyGrid(), emptyGrid() }, turn = 1, die = 0, rng = seed or 1 }
    game.die = rollDie(game, rand)
    return game
end

function Core.copy(game)
    local c = { grid = { emptyGrid(), emptyGrid() }, turn = game.turn, die = game.die, rng = game.rng }
    for s = 1, 2 do
        for col = 1, 3 do
            for r = 1, 3 do c.grid[s][col][r] = game.grid[s][col][r] end
        end
    end
    return c
end

--- Builds a game from literals: cells[seat][column] = { r1, r2, r3 } (0 = empty).
function Core.fromCells(a, b, turn, die)
    local game = { grid = { emptyGrid(), emptyGrid() }, turn = turn or 1, die = die or 0, rng = 1 }
    for col = 1, 3 do
        for r = 1, 3 do
            game.grid[1][col][r] = a and a[col] and a[col][r] or 0
            game.grid[2][col][r] = b and b[col] and b[col][r] or 0
        end
    end
    return game
end

function Core.columnCount(grid, col)
    local n = 0
    for r = 1, 3 do if grid[col][r] ~= 0 then n = n + 1 end end
    return n
end

function Core.columnHasRoom(grid, col) return Core.columnCount(grid, col) < 3 end

function Core.full(grid)
    for c = 1, 3 do if Core.columnHasRoom(grid, c) then return false end end
    return true
end

--- One column's worth: each distinct value scores v * n * n, wherever the matching dice sit.
function Core.columnScore(grid, col)
    local seen = { 0, 0, 0, 0, 0, 0 }
    for r = 1, 3 do
        local v = grid[col][r]
        if v ~= 0 then seen[v] = seen[v] + 1 end
    end
    local total = 0
    for f = 1, 6 do total = total + f * seen[f] * seen[f] end
    return total
end

function Core.score(grid)
    local t = 0
    for c = 1, 3 do t = t + Core.columnScore(grid, c) end
    return t
end

--- Packs a column down to row 1, keeping order (destruction removes dice from the middle).
function Core.compact(grid, col)
    local packed, n = { 0, 0, 0 }, 0
    for r = 1, 3 do
        if grid[col][r] ~= 0 then n = n + 1; packed[n] = grid[col][r] end
    end
    for r = 1, 3 do grid[col][r] = packed[r] end
end

function Core.over(game) return Core.full(game.grid[1]) or Core.full(game.grid[2]) end

function Core.canPlace(game, col)
    if Core.over(game) or col < 1 or col > 3 then return false end
    if game.die < 1 or game.die > 6 then return false end
    return Core.columnHasRoom(game.grid[game.turn], col)
end

--- Places the rolled die in `col`, destroys the opponent's matching dice there, rolls for the other
-- seat. Returns the number of opponent dice destroyed (0 or more), or nil when the move is illegal.
function Core.place(game, col, rand)
    if not Core.canPlace(game, col) then return nil end
    local seat = game.turn
    local other = 3 - seat
    local v = game.die
    local mine = game.grid[seat]
    mine[col][Core.columnCount(mine, col) + 1] = v
    local destroyed = 0
    for r = 1, 3 do
        if game.grid[other][col][r] == v then
            game.grid[other][col][r] = 0
            destroyed = destroyed + 1
        end
    end
    Core.compact(game.grid[other], col)
    game.last = { seat = seat, col = col, value = v, destroyed = destroyed }
    if Core.over(game) then
        game.die = 0
        return destroyed
    end
    game.turn = other
    game.die = rollDie(game, rand)
    return destroyed
end

--- Winning seat (1 or 2), or 0 for a draw.
function Core.winner(game)
    local a, b = Core.score(game.grid[1]), Core.score(game.grid[2])
    if a == b then return 0 end
    return a > b and 1 or 2
end

--- Whether a state could have come from real play (used to validate a saved game).
function Core.plausible(game)
    if type(game) ~= "table" or type(game.grid) ~= "table" then return false end
    if game.turn ~= 1 and game.turn ~= 2 then return false end
    if type(game.die) ~= "number" or game.die < 0 or game.die > 6 then return false end
    for s = 1, 2 do
        if type(game.grid[s]) ~= "table" then return false end
        for c = 1, 3 do
            if type(game.grid[s][c]) ~= "table" then return false end
            local seen_empty = false
            for r = 1, 3 do
                local v = game.grid[s][c][r]
                if type(v) ~= "number" or v < 0 or v > 6 or v ~= math.floor(v) then return false end
                if v == 0 then seen_empty = true elseif seen_empty then return false end
            end
        end
    end
    if not Core.over(game) and game.die == 0 then return false end
    return true
end

-- Computer player ----------------------------------------------------------

local Brain = {}
Core.Brain = Brain

local function mul32(a, b)
    local lo = a % 65536
    local hi = math.floor(a / 65536)
    return (lo * b + ((hi * b) % 65536) * 65536) % 4294967296
end

--- FNV-1a style hash of the visible position (both grids, turn, die), deliberately not of rng.
function Brain.positionHash(game)
    local h = 2166136261
    for s = 1, 2 do
        for c = 1, 3 do
            for r = 1, 3 do
                h = mul32(u32(bit.bxor(bit.tobit(h), game.grid[s][c][r])), 16777619)
            end
        end
    end
    h = mul32(u32(bit.bxor(bit.tobit(h), game.turn - 1)), 16777619)
    h = mul32(u32(bit.bxor(bit.tobit(h), game.die)), 16777619)
    return h
end

--- The computer's column (1..3), or nil when it cannot move. One ply, greedy on my score minus theirs.
-- Ties go to the column with most room, then to a rotation derived from the visible position.
function Brain.chooseColumn(game)
    local seat = game.turn
    local best, best_value, best_room = nil, 0, -1
    local offset = Brain.positionHash(game) % 3
    for step = 0, 2 do
        local col = (offset + step) % 3 + 1
        if Core.canPlace(game, col) then
            local trial = Core.copy(game)
            trial.rng = 0                       -- blinded: cannot see the dice to come
            local rand = function() return 1 end
            if Core.place(trial, col, rand) then
                local value = Core.score(trial.grid[seat]) - Core.score(trial.grid[3 - seat])
                local room = 3 - Core.columnCount(game.grid[seat], col)
                if not best or value > best_value or (value == best_value and room > best_room) then
                    best, best_value, best_room = col, value, room
                end
            end
        end
    end
    return best
end

return Core
