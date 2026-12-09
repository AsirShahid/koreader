--[[--
Checkers (English draughts) rules. Pure Lua: no KOReader modules.
Port of CrossPlay src/apps_local/checkers/CheckersCore.h, same rules and the same move order.

Squares are numbered 1..64 as rank * 8 + file + 1 (file 0..7 left to right, rank 0..7 top to bottom).
Dark squares are the playable ones: (file + rank) is odd. Dark men start on ranks 0..2 (top),
light men on ranks 5..7 (bottom); light moves first and steps UP the board (rank - 1).

A cell is 0 (empty) or the sum of PIECE (1), DARK (2) and KING (4).

Captures are compulsory and a multi-jump is one move: moves() returns jumps ONLY when any jump
exists, so an illegal quiet move cannot be expressed. A man that reaches the far row is crowned and
the jump ends there. Eighty plies (forty moves each) with no capture and no man moved is a draw.
]]

local Core = {
    SIZE = 8,
    CELLS = 64,
    MEN = 12,
    IDLE_LIMIT = 80,
    EMPTY = 0,
    PIECE = 1,
    DARK = 2,
    KING = 4,
    -- seats
    LIGHT = 0,
    DARK_SEAT = 1,
    -- outcomes
    RUNNING = "running",
    LIGHT_WINS = "light",
    DARK_WINS = "dark",
    DRAW = "draw",
}

local PIECE, DARK, KING = Core.PIECE, Core.DARK, Core.KING

function Core.fileOf(sq) return (sq - 1) % 8 end
function Core.rankOf(sq) return math.floor((sq - 1) / 8) end
function Core.square(file, rank) return rank * 8 + file + 1 end
function Core.inside(file, rank) return file >= 0 and file < 8 and rank >= 0 and rank < 8 end
function Core.playable(file, rank) return (file + rank) % 2 == 1 end

local function occupied(cell, sq) return cell[sq] ~= 0 end
local function isDark(cell, sq) return cell[sq] % 4 >= 2 end
local function isKing(cell, sq) return cell[sq] >= KING end
local function ownerOf(cell, sq) return isDark(cell, sq) and 1 or 0 end

Core.occupied = function(g, sq) return occupied(g.cell, sq) end
Core.isDark = function(g, sq) return isDark(g.cell, sq) end
Core.isKing = function(g, sq) return isKing(g.cell, sq) end
Core.ownerOf = function(g, sq) return ownerOf(g.cell, sq) end

function Core.other(seat) return seat == Core.LIGHT and Core.DARK_SEAT or Core.LIGHT end

--- A fresh game in the opening position, light to move.
function Core.new()
    local g = { cell = {}, turn = Core.LIGHT, idle = 0 }
    for sq = 1, 64 do g.cell[sq] = 0 end
    for rank = 0, 7 do
        for file = 0, 7 do
            if Core.playable(file, rank) then
                if rank < 3 then g.cell[Core.square(file, rank)] = PIECE + DARK end
                if rank > 4 then g.cell[Core.square(file, rank)] = PIECE end
            end
        end
    end
    return g
end

function Core.copy(g)
    local cell = {}
    local src = g.cell
    for sq = 1, 64 do cell[sq] = src[sq] end
    return { cell = cell, turn = g.turn, idle = g.idle }
end

-- Forward is up the board (-1) for light and down (+1) for dark; kings also go the other way.
local function stepDirections(king, owner)
    local forward = owner == 0 and -1 or 1
    if king then return forward, -forward end
    return forward, nil
end

-- Collects every jump sequence from `sq`, depth first, in the C++ order (forward first, left then
-- right). `cell` is a scratch board: captured men are lifted and the mover is moved, never promoted.
local function collectJumps(cell, sq, owner, king, from, taken, path, out)
    local file, rank = (sq - 1) % 8, math.floor((sq - 1) / 8)
    local d1, d2 = stepDirections(king, owner)
    local found = false
    for di = 1, 2 do
        local dr = di == 1 and d1 or d2
        if dr then
            for df = -1, 1, 2 do
                local lf, lr = file + df * 2, rank + dr * 2
                if lf >= 0 and lf < 8 and lr >= 0 and lr < 8 then
                    local over = (rank + dr) * 8 + (file + df) + 1
                    local land = lr * 8 + lf + 1
                    if cell[over] ~= 0 and ownerOf(cell, over) ~= owner and cell[land] == 0 then
                        found = true
                        local piece = cell[sq]
                        local overPiece = cell[over]
                        cell[land] = piece
                        cell[sq] = 0
                        cell[over] = 0
                        taken[#taken + 1] = over
                        path[#path + 1] = land
                        local before = #out
                        collectJumps(cell, land, owner, king, from, taken, path, out)
                        if #out == before then
                            local t, p = {}, {}
                            for i = 1, #taken do t[i] = taken[i] end
                            for i = 1, #path do p[i] = path[i] end
                            out[#out + 1] = { from = from, to = land, taken = t, path = p }
                        end
                        taken[#taken] = nil
                        path[#path] = nil
                        cell[over] = overPiece
                        cell[sq] = piece
                        cell[land] = 0
                    end
                end
            end
        end
    end
    return found
end

--- Every legal move for the side to play. Jumps only when any jump exists.
-- A move is { from, to, taken = {squares}, path = {landing squares}}; quiet moves have taken = {}.
function Core.moves(g)
    local cell, turn = g.cell, g.turn
    local out = {}
    local scratch
    for sq = 1, 64 do
        if cell[sq] ~= 0 and ownerOf(cell, sq) == turn then
            scratch = scratch or Core.copy(g).cell
            collectJumps(scratch, sq, turn, isKing(cell, sq), sq, {}, {}, out)
        end
    end
    if #out > 0 then
        -- Two chains can end on the same square. Only the first is reachable by from/to (as in
        -- CrossPlay's play() and moveBetween()), so the later ones are dropped here.
        local seen, unique = {}, {}
        for i = 1, #out do
            local key = out[i].from * 100 + out[i].to
            if not seen[key] then
                seen[key] = true
                unique[#unique + 1] = out[i]
            end
        end
        return unique
    end
    for sq = 1, 64 do
        if cell[sq] ~= 0 and ownerOf(cell, sq) == turn then
            local file, rank = (sq - 1) % 8, math.floor((sq - 1) / 8)
            local d1, d2 = stepDirections(isKing(cell, sq), turn)
            for di = 1, 2 do
                local dr = di == 1 and d1 or d2
                if dr then
                    for df = -1, 1, 2 do
                        local tf, tr = file + df, rank + dr
                        if tf >= 0 and tf < 8 and tr >= 0 and tr < 8 then
                            local to = tr * 8 + tf + 1
                            if cell[to] == 0 then
                                out[#out + 1] = { from = sq, to = to, taken = {}, path = { to } }
                            end
                        end
                    end
                end
            end
        end
    end
    return out
end

--- Applies a move the rules have offered (no checking: use play() for untrusted input).
function Core.apply(g, chosen)
    local cell = g.cell
    local wasKing = isKing(cell, chosen.from)
    -- Lifted before the square is cleared: a four-capture cycle can end where it started.
    local moving = cell[chosen.from]
    cell[chosen.from] = 0
    for i = 1, #chosen.taken do cell[chosen.taken[i]] = 0 end
    cell[chosen.to] = moving
    local toRank = math.floor((chosen.to - 1) / 8)
    local light = not isDark(cell, chosen.to)
    if (light and toRank == 0) or (not light and toRank == 7) then
        cell[chosen.to] = cell[chosen.to] % 4 + KING
    end
    if #chosen.taken > 0 or not wasKing then
        g.idle = 0
    elseif g.idle < 255 then
        g.idle = g.idle + 1
    end
    g.turn = Core.other(g.turn)
    g.last = chosen
end

--- Applies a move (only if the rules offer a move with the same from and to). Returns true, move.
function Core.play(g, move)
    local legal = Core.moves(g)
    local chosen
    for i = 1, #legal do
        if legal[i].from == move.from and legal[i].to == move.to then chosen = legal[i] break end
    end
    if not chosen then return false end
    Core.apply(g, chosen)
    return true, chosen
end

function Core.pieceCount(g, owner)
    local n = 0
    for sq = 1, 64 do
        if g.cell[sq] ~= 0 and ownerOf(g.cell, sq) == owner then n = n + 1 end
    end
    return n
end

--- "running", "light" (light wins), "dark" (dark wins) or "draw".
function Core.outcome(g)
    if g.idle >= Core.IDLE_LIMIT then return Core.DRAW end
    if #Core.moves(g) == 0 then
        return g.turn == Core.LIGHT and Core.DARK_WINS or Core.LIGHT_WINS
    end
    return Core.RUNNING
end

function Core.over(g) return Core.outcome(g) ~= Core.RUNNING end

--- Whether `sq` holds a piece the side to move could pick up (it has a legal move).
function Core.canPick(g, sq)
    local list = Core.moves(g)
    for i = 1, #list do if list[i].from == sq then return true end end
    return false
end

--- The legal move from `from` to `to`, or nil.
function Core.moveBetween(g, from, to)
    local list = Core.moves(g)
    for i = 1, #list do
        if list[i].from == from and list[i].to == to then return list[i] end
    end
    return nil
end

--- Where a piece may land: list of moves starting at `from`.
function Core.destinations(g, from)
    local out = {}
    local list = Core.moves(g)
    for i = 1, #list do if list[i].from == from then out[#out + 1] = list[i] end end
    return out
end

function Core.captureAvailable(g)
    local list = Core.moves(g)
    return #list > 0 and #list[1].taken > 0
end

--- Set of squares holding a piece with a legal move: { [sq] = true }.
function Core.movableSquares(g)
    local set = {}
    local list = Core.moves(g)
    for i = 1, #list do set[list[i].from] = true end
    return set
end

--- Replays a list of { from, to } moves from the start. Stops at the first illegal one.
-- Returns the game and the list of moves that were actually applied.
function Core.replay(history)
    local g = Core.new()
    local used = {}
    for _i, m in ipairs(history or {}) do
        if not Core.play(g, { from = m.from, to = m.to }) then break end
        used[#used + 1] = { from = m.from, to = m.to }
    end
    return g, used
end

return Core
