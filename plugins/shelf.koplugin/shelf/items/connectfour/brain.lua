--[[--
Connect Four computer player: negamax with alpha-beta, centre-first move order.
Port of CrossPlay src/apps_local/connectfour/ConnectFourBrain.h (window scoring and tie-breaks kept).
Pure Lua. Undoes moves in place instead of copying boards, which matters at depth 7 in LuaJIT.
]]

local Core = require("shelf/items/connectfour/core")

local Brain = {
    WIN = 1000000,
    -- Plies searched per level. CrossPlay plays at 7 on an ESP32-S3.
    DEPTH = { easy = 2, normal = 4, hard = 7 },
}

local COLS, ROWS, LINE = Core.COLUMNS, Core.ROWS, Core.LINE
local LINES_THROUGH = { 3, 4, 5, 7, 5, 4, 3 }
local SEARCH_ORDER = { 4, 3, 5, 2, 6, 1, 7 }
local DIRS = { { 1, 0 }, { 0, 1 }, { 1, 1 }, { 1, -1 } }

-- Every 4-cell window on the board, precomputed once.
local WINDOWS = {}
for c = 1, COLS do
    for r = 1, ROWS do
        for _, d in ipairs(DIRS) do
            local ec, er = c + d[1] * (LINE - 1), r + d[2] * (LINE - 1)
            if ec >= 1 and ec <= COLS and er >= 1 and er <= ROWS then
                local w = {}
                for s = 0, LINE - 1 do w[#w + 1] = { c + d[1] * s, r + d[2] * s } end
                WINDOWS[#WINDOWS + 1] = w
            end
        end
    end
end

local function windowScore(mine, theirs, empty)
    if mine > 0 and theirs > 0 then return 0 end
    if mine == 3 and empty == 1 then return 60 end
    if mine == 2 and empty == 2 then return 6 end
    if theirs == 3 and empty == 1 then return -60 end
    if theirs == 2 and empty == 2 then return -6 end
    return 0
end

function Brain.evaluate(cell, side)
    local enemy = Core.other(side)
    local score = 0
    for c = 1, COLS do
        local col = cell[c]
        for r = 1, ROWS do
            local v = col[r]
            if v == side then score = score + LINES_THROUGH[c]
            elseif v == enemy then score = score - LINES_THROUGH[c] end
        end
    end
    for i = 1, #WINDOWS do
        local w = WINDOWS[i]
        local mine, theirs, empty = 0, 0, 0
        for s = 1, LINE do
            local v = cell[w[s][1]][w[s][2]]
            if v == side then mine = mine + 1 elseif v == enemy then theirs = theirs + 1 else empty = empty + 1 end
        end
        score = score + windowScore(mine, theirs, empty)
    end
    return score
end

local function completes(cell, c, r, side)
    for _, d in ipairs(DIRS) do
        local count = 1
        for sign = -1, 1, 2 do
            local cc, rr = c + d[1] * sign, r + d[2] * sign
            while cc >= 1 and cc <= COLS and rr >= 1 and rr <= ROWS and cell[cc][rr] == side do
                count = count + 1
                cc, rr = cc + d[1] * sign, rr + d[2] * sign
            end
        end
        if count >= LINE then return true end
    end
    return false
end

local function landing(cell, c)
    local col = cell[c]
    for r = 1, ROWS do if col[r] == 0 then return r end end
    return nil
end

local function negamax(cell, side, depth, alpha, beta, filled)
    if filled == COLS * ROWS then return 0 end
    if depth == 0 then return Brain.evaluate(cell, side) end
    local enemy = Core.other(side)
    local best = -Brain.WIN * 2
    for i = 1, COLS do
        local c = SEARCH_ORDER[i]
        local r = landing(cell, c)
        if r then
            cell[c][r] = side
            local score
            if completes(cell, c, r, side) then
                score = Brain.WIN + depth
            else
                score = -negamax(cell, enemy, depth - 1, -beta, -alpha, filled + 1)
            end
            cell[c][r] = 0
            if score > best then best = score end
            if best > alpha then alpha = best end
            if alpha >= beta then break end
        end
    end
    return best
end

--- Best column for the side to move, or nil when the game is over.
-- level: "easy" | "normal" | "hard". Easy also plays a random legal move a third of the time.
function Brain.chooseColumn(g, level, random)
    if Core.over(g) then return nil end
    random = random or math.random
    local depth = Brain.DEPTH[level or "hard"] or Brain.DEPTH.hard
    local side = g.turn
    local cell = Core.copy(g).cell
    local filled = 0
    for c = 1, COLS do for r = 1, ROWS do if cell[c][r] ~= 0 then filled = filled + 1 end end end

    if level == "easy" and random() < 0.34 then
        local open = {}
        for c = 1, COLS do if landing(cell, c) then open[#open + 1] = c end end
        return open[random(#open)]
    end

    local best_c, best_score
    for i = 1, COLS do
        local c = SEARCH_ORDER[i]
        local r = landing(cell, c)
        if r then
            cell[c][r] = side
            local score
            if completes(cell, c, r, side) then
                score = Brain.WIN + depth
            else
                score = -negamax(cell, Core.other(side), depth - 1, -Brain.WIN * 2, Brain.WIN * 2, filled + 1)
            end
            cell[c][r] = 0
            local better = best_c == nil or score > best_score
                or (score == best_score and LINES_THROUGH[c] > LINES_THROUGH[best_c])
                or (score == best_score and LINES_THROUGH[c] == LINES_THROUGH[best_c] and c < best_c)
            if better then best_c, best_score = c, score end
        end
    end
    return best_c
end

return Brain
