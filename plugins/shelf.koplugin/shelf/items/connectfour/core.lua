--[[--
Connect Four rules. Pure Lua: no KOReader modules, so tests run under plain LuaJIT.
Port of CrossPlay src/apps_local/connectfour/ConnectFourCore.h.

Seven columns, six rows. cell[c][r], c = 1..7, r = 1..6 with row 1 at the BOTTOM (gravity).
Sides: LIGHT = 1 (drawn outlined, always opens), DARK = 2 (drawn solid).
]]

local Core = {
    COLUMNS = 7,
    ROWS = 6,
    LINE = 4,
    EMPTY = 0,
    LIGHT = 1,
    DARK = 2,
    -- outcomes
    RUNNING = "running",
    LIGHT_WINS = "light",
    DARK_WINS = "dark",
    DRAW = "draw",
}

local DIRECTIONS = { { 1, 0 }, { 0, 1 }, { 1, 1 }, { 1, -1 } }

function Core.other(side) return side == Core.LIGHT and Core.DARK or Core.LIGHT end

function Core.new()
    local g = { cell = {}, turn = Core.LIGHT, outcome = Core.RUNNING, last_c = nil, last_r = nil, moves = {} }
    for c = 1, Core.COLUMNS do
        g.cell[c] = {}
        for r = 1, Core.ROWS do g.cell[c][r] = Core.EMPTY end
    end
    return g
end

function Core.copy(g)
    local n = { cell = {}, turn = g.turn, outcome = g.outcome, last_c = g.last_c, last_r = g.last_r, moves = {} }
    for c = 1, Core.COLUMNS do
        local src, dst = g.cell[c], {}
        for r = 1, Core.ROWS do dst[r] = src[r] end
        n.cell[c] = dst
    end
    for i, m in ipairs(g.moves) do n.moves[i] = m end
    return n
end

function Core.inside(c, r) return c >= 1 and c <= Core.COLUMNS and r >= 1 and r <= Core.ROWS end

function Core.over(g) return g.outcome ~= Core.RUNNING end

--- Row a disc dropped in column c lands on, or nil when the column is full.
function Core.landingRow(g, c)
    if c < 1 or c > Core.COLUMNS then return nil end
    local col = g.cell[c]
    for r = 1, Core.ROWS do
        if col[r] == Core.EMPTY then return r end
    end
    return nil
end

function Core.canDrop(g, c)
    return not Core.over(g) and Core.landingRow(g, c) ~= nil
end

--- The four cells of a line of `side` starting at (c, r) in direction d, or nil.
local function lineFrom(g, c, r, d, side)
    local cells = {}
    for step = 0, Core.LINE - 1 do
        local cc, rr = c + d[1] * step, r + d[2] * step
        if not Core.inside(cc, rr) or g.cell[cc][rr] ~= side then return nil end
        cells[step + 1] = { cc, rr }
    end
    return cells
end

--- Four in a line for `side`: returns the list of {c, r} cells, or nil.
function Core.winningLine(g, side)
    for c = 1, Core.COLUMNS do
        for r = 1, Core.ROWS do
            if g.cell[c][r] == side then
                for _, d in ipairs(DIRECTIONS) do
                    local line = lineFrom(g, c, r, d, side)
                    if line then return line end
                end
            end
        end
    end
    return nil
end

--- Whether the disc just placed at (c, r) completes a line (cheaper than a full scan).
local function completesLine(g, c, r, side)
    for _, d in ipairs(DIRECTIONS) do
        local count = 1
        for sign = -1, 1, 2 do
            local cc, rr = c + d[1] * sign, r + d[2] * sign
            while Core.inside(cc, rr) and g.cell[cc][rr] == side do
                count = count + 1
                cc, rr = cc + d[1] * sign, rr + d[2] * sign
            end
        end
        if count >= Core.LINE then return true end
    end
    return false
end

function Core.boardFull(g)
    for c = 1, Core.COLUMNS do
        if g.cell[c][Core.ROWS] == Core.EMPTY then return false end
    end
    return true
end

--- Drops a disc for the side to move. Returns the row it landed on, or nil (full column / game over).
function Core.drop(g, c)
    if not Core.canDrop(g, c) then return nil end
    local r = Core.landingRow(g, c)
    local side = g.turn
    g.cell[c][r] = side
    g.last_c, g.last_r = c, r
    g.moves[#g.moves + 1] = c
    if completesLine(g, c, r, side) then
        g.outcome = side == Core.LIGHT and Core.LIGHT_WINS or Core.DARK_WINS
    elseif Core.boardFull(g) then
        g.outcome = Core.DRAW
    end
    g.turn = Core.other(side)
    return r
end

--- Replays a move list from the start (used for undo and to restore a save).
function Core.replay(moves)
    local g = Core.new()
    for _, c in ipairs(moves or {}) do Core.drop(g, c) end
    return g
end

function Core.winner(g)
    if g.outcome == Core.LIGHT_WINS then return Core.LIGHT end
    if g.outcome == Core.DARK_WINS then return Core.DARK end
    return nil
end

return Core
