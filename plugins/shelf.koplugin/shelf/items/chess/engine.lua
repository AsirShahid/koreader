--[[--
Chess computer player. Pure Lua. Port of CrossPlay src/apps_local/chess/ChessEngine.cpp:
alpha-beta (negamax) over material plus piece-square tables, captures first (most valuable victim,
least valuable attacker), bounded by a node budget rather than a clock so results are repeatable.

Levels as in the C++: easy = depth 1, normal = depth 3, hard = depth 4, with a node cap (the C++ used 60000; here 45000 so a move stays under about 0.3 s CPU on this machine).
Engine.search is the faithful search. Engine.choose is what the game calls: the same search, but it
iterates depth 1, 2, 3... and keeps the last completed depth, so a budget that runs out in the middle
of the deepest pass never costs a move (the C++ then plays a half-searched move).
]]

local bit = require("bit")
local band, rshift = bit.band, bit.rshift
local Core = require("shelf/items/chess/core")

local Engine = {
    MATE = 30000,
    MAX_DEPTH = 4,
    LEVELS = { "easy", "normal", "hard" },
    DEPTH = { easy = 1, normal = 3, hard = 4 },
    NODE_BUDGET = 45000, -- the C++ uses 60000; a little less keeps the slowest move near 0.3 s CPU here
}
Engine.MATE_THRESHOLD = Engine.MATE - 1000

local MATE = Engine.MATE
local legalMoves, make, unmake, inCheck = Core.legalMoves, Core.make, Core.unmake, Core.inCheck

-- Centipawns. Tables are written from White's side with rank 1 first (index == square), as in the C++.
local PIECE_VALUE = { [0] = 0, 100, 320, 330, 500, 900, 20000 }

local TABLES = {
    { -- pawn
        0, 0, 0, 0, 0, 0, 0, 0,
        5, 10, 10, -20, -20, 10, 10, 5,
        5, -5, -10, 0, 0, -10, -5, 5,
        0, 0, 0, 20, 20, 0, 0, 0,
        5, 5, 10, 25, 25, 10, 5, 5,
        10, 10, 20, 30, 30, 20, 10, 10,
        50, 50, 50, 50, 50, 50, 50, 50,
        0, 0, 0, 0, 0, 0, 0, 0,
    },
    { -- knight
        -50, -40, -30, -30, -30, -30, -40, -50,
        -40, -20, 0, 5, 5, 0, -20, -40,
        -30, 5, 10, 15, 15, 10, 5, -30,
        -30, 0, 15, 20, 20, 15, 0, -30,
        -30, 5, 15, 20, 20, 15, 5, -30,
        -30, 0, 10, 15, 15, 10, 0, -30,
        -40, -20, 0, 0, 0, 0, -20, -40,
        -50, -40, -30, -30, -30, -30, -40, -50,
    },
    { -- bishop
        -20, -10, -10, -10, -10, -10, -10, -20,
        -10, 5, 0, 0, 0, 0, 5, -10,
        -10, 10, 10, 10, 10, 10, 10, -10,
        -10, 0, 10, 10, 10, 10, 0, -10,
        -10, 5, 5, 10, 10, 5, 5, -10,
        -10, 0, 5, 10, 10, 5, 0, -10,
        -10, 0, 0, 0, 0, 0, 0, -10,
        -20, -10, -10, -10, -10, -10, -10, -20,
    },
    { -- rook
        0, 0, 0, 5, 5, 0, 0, 0,
        -5, 0, 0, 0, 0, 0, 0, -5,
        -5, 0, 0, 0, 0, 0, 0, -5,
        -5, 0, 0, 0, 0, 0, 0, -5,
        -5, 0, 0, 0, 0, 0, 0, -5,
        -5, 0, 0, 0, 0, 0, 0, -5,
        5, 10, 10, 10, 10, 10, 10, 5,
        0, 0, 0, 0, 0, 0, 0, 0,
    },
    { -- queen
        -20, -10, -10, -5, -5, -10, -10, -20,
        -10, 0, 5, 0, 0, 0, 0, -10,
        -10, 5, 5, 5, 5, 5, 0, -10,
        0, 0, 5, 5, 5, 5, 0, -5,
        -5, 0, 5, 5, 5, 5, 0, -5,
        -10, 0, 5, 5, 5, 5, 0, -10,
        -10, 0, 0, 0, 0, 0, 0, -10,
        -20, -10, -10, -5, -5, -10, -10, -20,
    },
    { -- king (midgame)
        20, 30, 10, 0, 0, 10, 30, 20,
        20, 20, 0, 0, 0, 0, 20, 20,
        -10, -20, -20, -20, -20, -20, -20, -10,
        -20, -30, -30, -40, -40, -30, -30, -20,
        -30, -40, -40, -50, -50, -40, -40, -30,
        -30, -40, -40, -50, -50, -40, -40, -30,
        -30, -40, -40, -50, -50, -40, -40, -30,
        -30, -40, -40, -50, -50, -40, -40, -30,
    },
}

-- VAL[piece][sq]: signed centipawns from White's point of view (black pieces read the mirrored square).
local VAL = {}
for t = 1, 6 do
    VAL[t], VAL[t + 8] = {}, {}
    for sq = 1, 64 do
        local mirror = (7 - Core.RANK[sq]) * 8 + Core.FILE[sq] + 1
        VAL[t][sq] = PIECE_VALUE[t] + TABLES[t][sq]
        VAL[t + 8][sq] = -(PIECE_VALUE[t] + TABLES[t][mirror])
    end
end

--- Static evaluation in centipawns, positive when the side to move is better.
local function evaluate(p)
    local s = p.sq
    local score = 0
    for sq = 1, 64 do
        local piece = s[sq]
        if piece ~= 0 then score = score + VAL[piece][sq] end
    end
    if p.white then return score end
    return -score
end
Engine.evaluate = evaluate

local function moveScore(s, m)
    local score = 0
    local fl = rshift(m, 17)
    if band(fl, 1) ~= 0 then
        local victim = band(fl, 4) ~= 0 and 1 or band(s[band(rshift(m, 7), 127)], 7)
        local attacker = band(s[band(m, 127)], 7)
        score = 10000 + PIECE_VALUE[victim] * 10 - PIECE_VALUE[attacker]
    end
    if band(fl, 16) ~= 0 then score = score + 9000 + PIECE_VALUE[band(rshift(m, 14), 7)] end
    return score
end

-- Search state (module-level locals: much faster than a context table in LuaJIT).
local lists, scores = {}, {}
for ply = 0, Engine.MAX_DEPTH + 1 do lists[ply] = {}; scores[ply] = {} end
local nodes, budget, exhausted = 0, 0, false

local function pickBest(list, sc, index, n)
    local bestIndex, bestScore = index, sc[index]
    for i = index + 1, n do
        local v = sc[i]
        if v > bestScore then bestScore = v; bestIndex = i end
    end
    if bestIndex ~= index then
        list[index], list[bestIndex] = list[bestIndex], list[index]
        sc[index], sc[bestIndex] = sc[bestIndex], sc[index]
    end
end

local function negamax(p, depth, alpha, beta, ply)
    if budget ~= 0 and nodes >= budget then
        exhausted = true
        return evaluate(p)
    end
    nodes = nodes + 1
    if depth <= 0 then return evaluate(p) end
    local list, sc = lists[ply], scores[ply]
    local n = legalMoves(p, list)
    if n == 0 then
        return inCheck(p) and (-MATE + ply) or 0
    end
    local s = p.sq
    for i = 1, n do sc[i] = moveScore(s, list[i]) end
    local best = -MATE * 2
    for i = 1, n do
        pickBest(list, sc, i, n)
        local m = list[i]
        local cap, oc, oe, oh = make(p, m)
        local score = -negamax(p, depth - 1, -beta, -alpha, ply + 1)
        unmake(p, m, cap, oc, oe, oh)
        if score > best then best = score end
        if best > alpha then alpha = best end
        if alpha >= beta then break end
        if exhausted then break end
    end
    return best
end

--- Faithful search (ChessEngine.cpp). Returns { move, score, nodes, exhausted } or nil when there is no legal move.
-- `p` is searched in place and restored. budget 0 means no cap.
function Engine.search(p, depth, node_budget)
    if depth < 1 then depth = 1 end
    if depth > Engine.MAX_DEPTH then depth = Engine.MAX_DEPTH end
    local root, sc = lists[0], scores[0]
    local n = legalMoves(p, root)
    if n == 0 then return nil end
    nodes, budget, exhausted = 0, node_budget or 0, false
    local s = p.sq
    for i = 1, n do sc[i] = moveScore(s, root[i]) end
    local alpha, beta = -MATE * 2, MATE * 2
    local result = { move = nil, score = 0 }
    for i = 1, n do
        pickBest(root, sc, i, n)
        local m = root[i]
        local cap, oc, oe, oh = make(p, m)
        local score = -negamax(p, depth - 1, -beta, -alpha, 1)
        unmake(p, m, cap, oc, oe, oh)
        if not result.move or score > result.score then
            result.move, result.score = m, score
            if score > alpha then alpha = score end
        end
        if exhausted then break end
    end
    result.nodes, result.exhausted = nodes, exhausted
    return result
end

--- Plays by level on a copy of the position. Iterative deepening under the level's node budget:
-- the answer comes from the deepest search that finished. Returns { move, score, nodes, depth } or nil.
function Engine.choose(position, level, node_budget)
    local target = Engine.DEPTH[level] or Engine.DEPTH.normal
    local cap = node_budget or Engine.NODE_BUDGET
    local p = Core.copyPosition(position)
    local best
    local used = 0
    for depth = 1, target do
        local remaining = cap - used
        if depth > 1 and remaining <= 0 then break end
        local r = Engine.search(p, depth, depth == 1 and 0 or remaining)
        if not r then return nil end
        used = used + r.nodes
        if depth == 1 or not r.exhausted then
            best = r
            best.depth = depth
        else
            break
        end
    end
    best.nodes = used
    return best
end

return Engine
