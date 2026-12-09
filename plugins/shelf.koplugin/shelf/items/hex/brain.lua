--[[--
The Hex computer player. Port of CrossPlay's HexBrain: Monte Carlo tree search with RAVE (no
exploration term), bridge-aware playouts, tree reuse between moves and an early stop. Pure Lua.

A full board has exactly one winner, so a playout fills every empty cell and reads the winner off one
flood fill. The three levels run the same search and differ in budget and final choice:

    easy    100 simulations, softmax (z = 1) among root moves with at least a tenth of the best visits
    normal  200 simulations, most visited move
    hard    up to 10,000 simulations, most visited move, under a CPU-time budget

The C++ gives HARD a two second clock on a 240 MHz chip. Here the clock is CPU time (`os.clock`) and
HARD gets `HARD_BUDGET_MS`, chosen so a move stays near 0.3 s on a fast machine (about 1.5 s on the
Verta). The nodes live in parallel arrays, reused between moves, so a search makes no garbage.
]]

local Core = require("shelf/items/hex/core")
local bit = require("bit")
local bxor, lshift, rshift, band = bit.bxor, bit.lshift, bit.rshift, bit.band

local Brain = {}

Brain.HARD_BUDGET_MS = 280
Brain.POOL_NODES = 40000
Brain.LEVELS = { "easy", "normal", "hard" }

local CELLS = Core.CELLS
local NEIGHBOURS, BRIDGES = Core.NEIGHBOURS, Core.BRIDGES
local SIZE = Core.SIZE

function Brain.settingsFor(level)
    local s = { simulations = 10000, budgetMs = Brain.HARD_BUDGET_MS, expandVisits = 10, raveFactor = 500,
                bridge = true, reuseTree = true, earlyStop = true, softmaxZ = 0, ratio = 0.1 }
    if level == "easy" then
        s.simulations, s.budgetMs, s.softmaxZ = 100, 0, 1
    elseif level == "normal" then
        s.simulations, s.budgetMs = 200, 0
    end
    return s
end

-- Playout ------------------------------------------------------------------

local order, stamp, stack = {}, {}, {}
local stampN = 0
local savedStack = { {}, {} }
local savedCount = { 0, 0 }
for i = 1, CELLS do stamp[i] = 0 end

-- Does Black own a top-to-bottom connection on this (full) board?
local function blackConnects(board)
    stampN = stampN + 1
    local top = 0
    for col = 1, SIZE do
        if board[col] == 1 then top = top + 1; stack[top] = col; stamp[col] = stampN end
    end
    local lastRow = CELLS - SIZE
    while top > 0 do
        local cell = stack[top]
        top = top - 1
        if cell > lastRow then return true end
        local nb = NEIGHBOURS[cell]
        for dir = 1, 6 do
            local n = nb[dir]
            if n and board[n] == 1 and stamp[n] ~= stampN then
                stamp[n] = stampN
                top = top + 1
                stack[top] = n
            end
        end
    end
    return false
end

-- Fills every empty cell; returns the colour that owns the finished board and the new RNG state.
-- With `bridge`, a stone played into one carrier of an opponent's bridge is answered in the other.
local function playout(board, toMove, seed, bridge)
    local count = 0
    for cell = 1, CELLS do
        if board[cell] == 0 then count = count + 1; order[count] = cell end
    end
    for i = count, 2, -1 do
        seed = bxor(seed, lshift(seed, 13))
        seed = bxor(seed, rshift(seed, 17))
        seed = bxor(seed, lshift(seed, 5))
        local j = band(seed, 0x7fffffff) % i + 1
        order[i], order[j] = order[j], order[i]
    end
    if not bridge then
        local colour = toMove
        for i = 1, count do
            board[order[i]] = colour
            colour = 3 - colour
        end
    else
        savedCount[1], savedCount[2] = 0, 0
        local head = 1
        local colour = toMove
        for _i = 1, count do
            local cell
            local list, n = savedStack[colour], savedCount[colour]
            while n > 0 do
                local candidate = list[n]
                n = n - 1
                if board[candidate] == 0 then cell = candidate break end
            end
            savedCount[colour] = n
            if not cell then
                while head <= count and board[order[head]] ~= 0 do head = head + 1 end
                if head > count then break end
                cell = order[head]
                head = head + 1
            end
            board[cell] = colour
            local them = 3 - colour
            local patterns = BRIDGES[cell]
            for dir = 1, 6 do
                local p = patterns[dir]
                if p and board[p[1]] == them and board[p[2]] == them and board[p[3]] == 0 then
                    local k = savedCount[them] + 1
                    savedCount[them] = k
                    savedStack[them][k] = p[3]
                end
            end
            colour = them
        end
    end
    return blackConnects(board) and 1 or 2, seed
end

--- One playout from `board` (modified; filled completely), for the tests.
function Brain.playoutForTest(board, toMove, seed, bridge)
    return playout(board, toMove, seed, bridge)
end

-- Search ---------------------------------------------------------------------

local Search = {}
Search.__index = Search

--- A search with its own node pool (kept between moves so the subtree can be reused).
function Brain.new(capacity)
    local s = setmetatable({}, Search)
    s.capacity = capacity or Brain.POOL_NODES
    s.V, s.W, s.RV, s.RW, s.FC, s.MV, s.CC = {}, {}, {}, {}, {}, {}, {}
    s.used = 0
    s.root = 0
    s.haveRoot = false
    s.rootCells = {}
    s.rootToMove = 1
    s.seed = 0x9E3779B9
    s.stats = { simulations = 0, ms = 0, nodes = 0, reused = 0, stoppedEarly = false }
    return s
end

function Search:reset()
    self.used = 0
    self.haveRoot = false
end

local function centreMost(g)
    local best, bestDistance
    local mid = math.floor(SIZE / 2)
    for cell = 1, CELLS do
        if g.cells[cell] == 0 then
            local dr, dc = Core.rowOf(cell) - mid, Core.colOf(cell) - mid
            local d = dr * dr + dc * dc
            if not best or d < bestDistance then best, bestDistance = cell, d end
        end
    end
    return best
end

local function initNode(self, k, move)
    self.V[k], self.W[k], self.RV[k], self.RW[k], self.FC[k], self.MV[k], self.CC[k] = 0, 0, 0, 0, 0, move, 0
end

function Search:expand(node, board)
    local empties = 0
    for cell = 1, CELLS do if board[cell] == 0 then empties = empties + 1 end end
    if empties == 0 or self.used + empties > self.capacity then return end
    local first = self.used + 1
    self.used = self.used + empties
    local k = first
    for cell = 1, CELLS do
        if board[cell] == 0 then
            initNode(self, k, cell)
            k = k + 1
        end
    end
    self.FC[node] = first
    self.CC[node] = empties
end

-- RAVE-guided child choice with no exploration term. A child with neither statistic is tried first.
-- Each child's value is kept as a fraction and compared by cross-multiplying.
local function selectChild(self, parent, raveFactor)
    local V, W, RV, RW = self.V, self.W, self.RV, self.RW
    local first = self.FC[parent]
    local best = first
    local bestNum, bestDen = -1, 1
    for k = first, first + self.CC[parent] - 1 do
        local num, den = 1, 1
        local visits = V[k]
        local rv = RV[k]
        if rv > 0 then
            num = raveFactor * RW[k] + W[k] * rv
            den = rv * (raveFactor + visits)
        elseif visits > 0 then
            num = W[k]
            den = raveFactor + visits
        end
        if num * bestDen > bestNum * den then
            bestNum, bestDen, best = num, den, k
        end
    end
    return best
end

function Brain.selectForTest(search, parent, raveFactor) return selectChild(search, parent, raveFactor) end

-- Carries the subtree for the position two plies on (our last move and the reply) to the front of the pool.
function Search:reroot(g)
    if g.toMove ~= self.rootToMove then return false end
    local ours, theirs
    local rootCells = self.rootCells
    for cell = 1, CELLS do
        local now = g.cells[cell]
        if now ~= rootCells[cell] then
            if rootCells[cell] ~= 0 then return false end
            if now == self.rootToMove then
                if ours then return false end
                ours = cell
            else
                if theirs then return false end
                theirs = cell
            end
        end
    end
    if not ours or not theirs then return false end
    local FC, CC, MV = self.FC, self.CC, self.MV
    local root = self.root
    if FC[root] == 0 then return false end
    local mid
    for k = FC[root], FC[root] + CC[root] - 1 do if MV[k] == ours then mid = k end end
    if not mid or FC[mid] == 0 then return false end
    local nxt
    for k = FC[mid], FC[mid] + CC[mid] - 1 do if MV[k] == theirs then nxt = k end end
    if not nxt then return false end
    -- Breadth-first copy of the subtree into fresh arrays (old nodes stay valid until the swap).
    local V, W, RV, RW = self.V, self.W, self.RV, self.RW
    local nV, nW, nRV, nRW, nFC, nMV, nCC = {}, {}, {}, {}, {}, {}, {}
    nV[1], nW[1], nRV[1], nRW[1], nFC[1], nMV[1], nCC[1] = V[nxt], W[nxt], RV[nxt], RW[nxt], FC[nxt], MV[nxt], CC[nxt]
    local oldFirst = { FC[nxt] }
    local count = 1
    local q = 1
    while q <= count do
        local f = oldFirst[q]
        if f ~= 0 then
            local n = nCC[q]
            nFC[q] = count + 1
            for k = f, f + n - 1 do
                count = count + 1
                nV[count], nW[count], nRV[count], nRW[count] = V[k], W[k], RV[k], RW[k]
                nMV[count], nCC[count] = MV[k], CC[k]
                oldFirst[count] = FC[k]
                nFC[count] = 0
            end
        end
        q = q + 1
    end
    self.V, self.W, self.RV, self.RW, self.FC, self.MV, self.CC = nV, nW, nRV, nRW, nFC, nMV, nCC
    self.used = count
    self.root = 1
    self.stats.reused = count
    return true
end

--- The move for `g.toMove` (always legal; nil only when there is none). `clock` is an optional function
-- returning milliseconds. A win on the board is taken and a win for them blocked before any search.
function Search:choose(g, settings, clock)
    local stats = { simulations = 0, ms = 0, nodes = 0, reused = 0, stoppedEarly = false }
    self.stats = stats
    if Core.over(g) then return nil end
    local me = g.toMove
    local them = 3 - me
    for cell = 1, CELLS do
        if g.cells[cell] == 0 and Core.winsImmediately(g, cell, me) then self:reset() return cell end
    end
    for cell = 1, CELLS do
        if g.cells[cell] == 0 and Core.winsImmediately(g, cell, them) then self:reset() return cell end
    end
    if self.capacity < CELLS + 1 then return centreMost(g) end
    if not (settings.reuseTree and self.haveRoot and self:reroot(g)) then
        self.used = 1
        self.root = 1
        initNode(self, 1, 0)
    end
    local rootCells = self.rootCells
    for cell = 1, CELLS do rootCells[cell] = g.cells[cell] end
    self.rootToMove = me
    self.haveRoot = true
    if self.FC[self.root] == 0 then self:expand(self.root, rootCells) end
    if self.FC[self.root] == 0 then return centreMost(g) end

    local target = settings.simulations
    local began = clock and clock() or 0
    local board, path = {}, {}
    local seed = self.seed
    local sims = 0
    local expandVisits, raveFactor, bridge = settings.expandVisits, settings.raveFactor, settings.bridge
    while sims < target do
        if sims > 0 and sims % 32 == 0 then
            local remaining = target - sims
            if clock and settings.budgetMs > 0 then
                local elapsed = clock() - began
                if elapsed >= settings.budgetMs then break end
                if elapsed > 0 then
                    local byTime = math.floor(sims * (settings.budgetMs - elapsed) / elapsed)
                    if byTime < remaining then remaining = byTime end
                end
            end
            if settings.earlyStop then
                local first, second = 0, 0
                local root = self.root
                for k = self.FC[root], self.FC[root] + self.CC[root] - 1 do
                    local v = self.V[k]
                    if v > first then second = first; first = v
                    elseif v > second then second = v end
                end
                if first - second > remaining then stats.stoppedEarly = true break end
            end
        end
        for cell = 1, CELLS do board[cell] = rootCells[cell] end
        local colour = me
        local depth = 1
        local node = self.root
        path[1] = node
        while true do
            if self.FC[node] == 0 then
                if self.V[node] < expandVisits then break end
                self:expand(node, board)
                if self.FC[node] == 0 then break end
            end
            local child = selectChild(self, node, raveFactor)
            board[self.MV[child]] = colour
            colour = 3 - colour
            node = child
            depth = depth + 1
            path[depth] = node
        end
        local won
        won, seed = playout(board, colour, seed, bridge)
        local V, W, RV, RW, FC, CC, MV = self.V, self.W, self.RV, self.RW, self.FC, self.CC, self.MV
        for i = 1, depth do
            local k = path[i]
            V[k] = V[k] + 1
            if i > 1 then
                local mover = (i % 2 == 0) and me or them
                if won == mover then W[k] = W[k] + 1 end
            end
            local f = FC[k]
            if f ~= 0 then
                local toPlay = (i % 2 == 1) and me or them
                local toPlayWon = won == toPlay
                for c = f, f + CC[k] - 1 do
                    if board[MV[c]] == toPlay then
                        RV[c] = RV[c] + 1
                        if toPlayWon then RW[c] = RW[c] + 1 end
                    end
                end
            end
        end
        sims = sims + 1
    end
    self.seed = seed
    stats.simulations = sims
    stats.ms = clock and (clock() - began) or 0
    stats.nodes = self.used

    local V, FC, CC, MV = self.V, self.FC, self.CC, self.MV
    local root = self.root
    local first, count = FC[root], CC[root]
    local best = first
    for k = first, first + count - 1 do
        if V[k] > V[best] then best = k end
    end
    if V[best] == 0 then return centreMost(g) end
    if settings.softmaxZ > 0 then
        local floor = settings.ratio * V[best]
        local total = 0
        for k = first, first + count - 1 do
            if V[k] >= floor and V[k] > 0 then total = total + V[k] ^ settings.softmaxZ end
        end
        seed = bxor(seed, lshift(seed, 13)); seed = bxor(seed, rshift(seed, 17)); seed = bxor(seed, lshift(seed, 5))
        self.seed = seed
        local pick = total * (band(seed, 0xFFFFFF) / 16777216)
        for k = first, first + count - 1 do
            if V[k] >= floor and V[k] > 0 then
                pick = pick - V[k] ^ settings.softmaxZ
                if pick <= 0 then best = k break end
            end
        end
    end
    return MV[best]
end

--- Convenience: a move for the level, timed by CPU time.
function Search:chooseForLevel(g, level, clock)
    return self:choose(g, Brain.settingsFor(level), clock or function() return os.clock() * 1000 end)
end

--- Seeds the generator (never zero).
function Search:setSeed(seed)
    seed = band(seed, 0x7fffffff)
    if seed == 0 then seed = 0x9E3779B9 end
    self.seed = seed
end

return Brain
