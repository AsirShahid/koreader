--[[--
Checkers computer player. Pure Lua.

Levels:
  normal: CrossPlay's own opponent, ported exactly. Two ply with a material count (man 10, king 18):
          play every legal move, let the opponent reply with their best, keep the move whose worst
          case is best. Deterministic; ties go to the earlier move.
  easy:   normal's two-ply search, but one move in three is a random legal move.
          (Added for the Verta port: CrossPlay has a single level.)
  hard:   iterative deepening alpha-beta with a time and node budget, mandatory captures searched to
          the end, and a material plus position evaluation. (Added for the Verta port.)
]]

local Core = require("shelf/items/checkers/core")

local Brain = {
    MAN = 10,
    KING = 18,
    -- Search budget for "hard": CPU seconds (os.clock) and nodes, whichever comes first.
    HARD_SECONDS = 0.22,
    HARD_NODES = 60000,
    HARD_MAX_DEPTH = 14,
    last_depth = 0,
    last_nodes = 0,
}

local ownerOf = Core.ownerOf

--- Material from `seat`'s point of view: man 10, king 18 (CrossPlay's evaluation).
function Brain.material(g, seat)
    local cell = g.cell
    local score = 0
    for sq = 1, 64 do
        local v = cell[sq]
        if v ~= 0 then
            local value = v >= Core.KING and Brain.KING or Brain.MAN
            score = score + ((v % 4 >= 2 and 1 or 0) == seat and value or -value)
        end
    end
    return score
end

--- The opponent's best reply to a position, as a score for `seat` (CrossPlay's worstReply).
function Brain.worstReply(g, seat)
    local list = Core.moves(g)
    if #list == 0 then return g.turn == seat and -1000 or 1000 end
    local worst = 2000
    for i = 1, #list do
        local trial = Core.copy(g)
        Core.apply(trial, list[i])
        local score = Brain.material(trial, seat)
        if score < worst then worst = score end
    end
    return worst
end

local function chooseNormal(g, list)
    local seat = g.turn
    local best_score, best = -3000, nil
    for i = 1, #list do
        local trial = Core.copy(g)
        Core.apply(trial, list[i])
        local score = Brain.worstReply(trial, seat)
        if score > best_score then best_score, best = score, i end
    end
    return best and list[best]
end

local function chooseEasy(g, list, random)
    if #list == 1 then return list[1] end
    -- Normal's two-ply search, but one move in three is a random legal move.
    if random() < 0.34 then return list[random(#list)] end
    return chooseNormal(g, list)
end

-- Hard ------------------------------------------------------------------

local WIN = 100000

-- Position terms per square for a man of `seat`: advancement towards the crown row plus a small
-- bonus for the middle files. Kings get only the centre bonus.
local function evaluate(g, seat)
    local cell = g.cell
    local score = 0
    for sq = 1, 64 do
        local v = cell[sq]
        if v ~= 0 then
            local file, rank = (sq - 1) % 8, math.floor((sq - 1) / 8)
            local dark = v % 4 >= 2
            local mine = (dark and 1 or 0) == seat
            local value
            local centre = (file >= 2 and file <= 5) and 2 or 0
            if v >= Core.KING then
                value = 175 + centre + ((rank >= 2 and rank <= 5) and 3 or 0)
            else
                local advance = dark and rank or (7 - rank)
                value = 100 + advance * 4 + centre
                if advance == 0 then value = value + 6 end -- home row men guard against crowns
            end
            score = score + (mine and value or -value)
        end
    end
    return score
end

function Brain.evaluate(g, seat) return evaluate(g, seat) end

local clock = os.clock

local function search(g, depth, alpha, beta, ply, state)
    state.nodes = state.nodes + 1
    if state.nodes % 128 == 0 then
        if state.nodes >= state.max_nodes or clock() >= state.deadline then state.aborted = true end
    end
    if state.aborted then return 0 end
    if g.idle >= Core.IDLE_LIMIT then return 0 end
    local list = Core.moves(g)
    if #list == 0 then return -WIN + ply end
    -- Out of depth: only a forced capture is searched on (the position is not quiet).
    if depth <= 0 and (#list[1].taken == 0 or ply > state.max_depth + 6) then
        return evaluate(g, g.turn)
    end
    local best = -WIN * 2
    for i = 1, #list do
        local child = Core.copy(g)
        Core.apply(child, list[i])
        local score = -search(child, depth - 1, -beta, -alpha, ply + 1, state)
        if state.aborted then return 0 end
        if score > best then best = score end
        if best > alpha then alpha = best end
        if alpha >= beta then break end
    end
    return best
end

local function chooseHard(g, list, opts)
    local state = {
        nodes = 0,
        max_nodes = opts.nodes or Brain.HARD_NODES,
        deadline = clock() + (opts.seconds or Brain.HARD_SECONDS),
        aborted = false,
        max_depth = 1,
    }
    local order = {}
    for i = 1, #list do order[i] = list[i] end
    local best = order[1]
    local max_depth = opts.depth or Brain.HARD_MAX_DEPTH
    local reached = 0
    for depth = 1, max_depth do
        state.max_depth = depth
        local round_best, round_score = nil, -WIN * 2
        local alpha = -WIN * 2
        for i = 1, #order do
            local child = Core.copy(g)
            Core.apply(child, order[i])
            local score = -search(child, depth - 1, -WIN * 2, -alpha, 1, state)
            if state.aborted then break end
            if score > round_score then round_score, round_best = score, order[i] end
            if score > alpha then alpha = score end
        end
        if state.aborted then break end
        best = round_best
        reached = depth
        -- Best move first next round.
        for i = 1, #order do
            if order[i] == best then
                table.remove(order, i)
                table.insert(order, 1, best)
                break
            end
        end
        if round_score >= WIN - 100 or round_score <= -WIN + 100 then break end
        if #order == 1 then break end
    end
    Brain.last_depth, Brain.last_nodes = reached, state.nodes
    return best
end

--- The move the computer plays for the side to move, or nil when it has none.
-- level: "easy" | "normal" | "hard". opts: { random = fn, seconds = n, nodes = n, depth = n }.
function Brain.choose(g, level, opts)
    opts = opts or {}
    local list = Core.moves(g)
    if #list == 0 then return nil end
    if #list == 1 then return list[1] end
    level = level or "normal"
    if level == "easy" then return chooseEasy(g, list, opts.random or math.random) end
    if level == "hard" then return chooseHard(g, list, opts) end
    return chooseNormal(g, list)
end

return Brain
