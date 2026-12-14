--[[--
Train Tracks solver. Port of CrossPlay's TrainTracksSolver.h. Pure Lua.

The unknowns are every square (track or not) and every edge between two adjacent squares (connected or not).
Edges on the grid boundary are constants: connected at a gate, not connected anywhere else. Deductions are
tiered, so the same code rates puzzles and drives hints:

  Tier 1  Line counts (a full line closes, a line with just enough room fills); a non-track square has no
          connections; a connected edge makes both squares track; a track square takes exactly two
          connections (forced corners and straights).
  Tier 2  Dead ends (a square with fewer than two possible connections is not track) and chain ends (an edge
          that would close a loop, or join the start to the end while track is still missing, is cut).
  Tier 3  One-step lookahead: assume a value, propagate tiers 1-2, and keep the opposite on contradiction.

countSolutions is a bounded exhaustive search that counts distinct sets of track squares, which is what the
player marks and what must be unique. countRoutes counts the paths themselves.

Undo is a trail: every assignment records the old value, and backtracking unwinds to a mark. The search keeps
its own decision stack rather than recursing (apart from the one-level call for the edge search at a leaf).

Variables (0-based): squares 0..143, then horizontal edges 144..287 (edge from cell i to i+1, stored at
144+i), then vertical edges 288..431 (cell i to i+12, stored at 288+i). Two constant slots follow.
]]

local Core = require("shelf/items/traintracks/core")
local bit = require("bit")
local band = bit.band

local MAX, CELLS = Core.MAX_SIZE, Core.MAX_CELLS
local DROW, DCOL = Core.DROW, Core.DCOL
local BIT = Core.BIT
local TRACK, EMPTY = Core.TRACK, Core.EMPTY
local NORTH, EAST, SOUTH, WEST = Core.NORTH, Core.EAST, Core.SOUTH, Core.WEST
local rowOf, colOf, cellIndex = Core.rowOf, Core.colOf, Core.cellIndex

local UNKNOWN, YES, NO = 0, 1, 2
local VARS = 3 * CELLS
local FIXED_NO, FIXED_YES = VARS, VARS + 1
local WORK = CELLS + 2 * MAX

local Solver = { UNKNOWN = UNKNOWN, YES = YES, NO = NO }
Solver.__index = Solver

function Solver.new()
    local self = setmetatable({}, Solver)
    self.v = {}
    for i = 0, VARS + 1 do self.v[i] = NO end
    self.edgeAt = {}                      -- edgeAt[cell * 4 + dir]
    self.passYes, self.passOpen = {}, {}
    self.trailVar, self.trailOld, self.trailLen = {}, {}, 0
    self.cs = { var = {}, mark = {}, tried = {} }   -- decision stack for the square search
    self.es = { var = {}, mark = {}, tried = {} }   -- and for the edge search
    self.queue, self.queued = {}, {}
    for i = 0, WORK - 1 do self.queue[i] = 0; self.queued[i] = false end
    self.qHead, self.qCount = 0, 0
    self.progress = false
    self.lookCursor = 0
    self.n, self.total = 0, 0
    return self
end

function Solver:enqueue(item)
    if self.queued[item] then return end
    self.queued[item] = true
    self.queue[(self.qHead + self.qCount) % WORK] = item
    self.qCount = self.qCount + 1
end

function Solver:clearQueue()
    local queue, queued = self.queue, self.queued
    while self.qCount > 0 do
        queued[queue[self.qHead]] = false
        self.qHead = (self.qHead + 1) % WORK
        self.qCount = self.qCount - 1
    end
end

-- The variable for the edge leaving (row, col) in dir, or -1 on the boundary.
function Solver:edgeVar(row, col, dir)
    local e = self.edgeAt[(row * MAX + col) * 4 + dir]
    if e >= VARS then return -1 end
    return e
end

function Solver:computeEdgeVar(row, col, dir)
    local n = self.n
    local r2, c2 = row + DROW[dir], col + DCOL[dir]
    if r2 < 0 or c2 < 0 or r2 >= n or c2 >= n then return -1 end
    if dir == EAST then return CELLS + cellIndex(row, col) end
    if dir == WEST then return CELLS + cellIndex(row, c2) end
    if dir == SOUTH then return 2 * CELLS + cellIndex(row, col) end
    return 2 * CELLS + cellIndex(r2, col)
end

--- The value of the edge leaving (row, col) in dir.
function Solver:edge(row, col, dir)
    return self.v[self.edgeAt[(row * MAX + col) * 4 + dir]]
end

--- Square state after load / deduce: UNKNOWN, YES or NO.
function Solver:square(row, col) return self.v[row * MAX + col] end

--- Loads clues, gates and givens. False if the givens contradict each other or the gates.
function Solver:load(puzzle)
    self.p = puzzle
    local n = puzzle.size
    self.n = n
    self.total = Core.totalTrack(puzzle)
    self.trailLen = 0
    self.lookCursor = 0
    local v = self.v
    for i = 0, VARS - 1 do v[i] = NO end
    v[FIXED_NO] = NO
    v[FIXED_YES] = YES
    -- Where each square's four edges live in v. It depends only on the grid size and the gates, which a
    -- generator loads over and over, so it is rebuilt only when they change.
    local st, fi = puzzle.start, puzzle.finish
    local key = n * 1000000 + st.row * 100000 + st.col * 10000 + st.side * 1000 + fi.row * 100 + fi.col * 10 + fi.side
    if self.edgeKey ~= key then
        self.edgeKey = key
        for i = 0, CELLS - 1 do
            local r, c = rowOf(i), colOf(i)
            local live = r < n and c < n
            local gate = live and Core.gateSide(puzzle, r, c) or -1
            for d = 0, 3 do
                local e = live and self:computeEdgeVar(r, c, d) or -1
                self.edgeAt[i * 4 + d] = e >= 0 and e or (gate == d and FIXED_YES or FIXED_NO)
            end
        end
    end
    for r = 0, n - 1 do
        for c = 0, n - 1 do
            v[cellIndex(r, c)] = UNKNOWN
            if c + 1 < n then v[CELLS + cellIndex(r, c)] = UNKNOWN end
            if r + 1 < n then v[2 * CELLS + cellIndex(r, c)] = UNKNOWN end
        end
    end
    for r = 0, n - 1 do
        for c = 0, n - 1 do
            local g = puzzle.given[cellIndex(r, c)]
            if g ~= 0 then
                if not self:set(cellIndex(r, c), YES) then return false end
                for d = 0, 3 do
                    local e = self:edgeVar(r, c, d)
                    if e >= 0 and not self:set(e, band(g, BIT[d]) ~= 0 and YES or NO) then return false end
                end
            end
        end
    end
    self.trailLen = 0
    self:clearQueue()
    for item = 0, WORK - 1 do
        local live
        if item < CELLS then
            live = rowOf(item) < n and colOf(item) < n
        else
            live = (item - CELLS) % MAX < n
        end
        if live then self:enqueue(item) end
    end
    return true
end

--- Fixes every square to the puzzle's own answer, for counting the routes through exactly those squares.
function Solver:applySolution()
    local p = self.p
    for r = 0, self.n - 1 do
        for c = 0, self.n - 1 do
            local i = cellIndex(r, c)
            if not self:set(i, p.solution[i] ~= 0 and YES or NO) then return false end
        end
    end
    return true
end

--- Fixes every square to the player's marks: track is track, anything else (empty or crossed) is not.
function Solver:applyBoard(board)
    for r = 0, self.n - 1 do
        for c = 0, self.n - 1 do
            local i = cellIndex(r, c)
            if not self:set(i, board.cell[i] == TRACK and YES or NO) then return false end
        end
    end
    return true
end

--- Fixes the squares the player has decided and got right: track on a route square, a cross off it.
function Solver:applyRightMarks(board)
    local p = self.p
    for r = 0, self.n - 1 do
        for c = 0, self.n - 1 do
            local i = cellIndex(r, c)
            local track = board.cell[i] == TRACK
            if board.cell[i] ~= EMPTY and track == (p.solution[i] ~= 0) then
                if not self:set(i, track and YES or NO) then return false end
            end
        end
    end
    return true
end

function Solver:unwind(to)
    local v, tv, to_ = self.v, self.trailVar, self.trailOld
    while self.trailLen > to do
        self.trailLen = self.trailLen - 1
        v[tv[self.trailLen]] = to_[self.trailLen]
    end
    self:clearQueue()
end

function Solver:set(var, value)
    local v = self.v
    local cur = v[var]
    if cur == value then return true end
    if cur ~= UNKNOWN then return false end
    self.trailVar[self.trailLen] = var
    self.trailOld[self.trailLen] = cur
    self.trailLen = self.trailLen + 1
    v[var] = value
    self.progress = true
    if var < CELLS then
        self:enqueue(var)
        self:enqueue(CELLS + rowOf(var))
        self:enqueue(CELLS + MAX + colOf(var))
        return true
    end
    local a = var < 2 * CELLS and var - CELLS or var - 2 * CELLS
    self:enqueue(a)
    self:enqueue(var < 2 * CELLS and a + 1 or a + MAX)
    if value == YES then return self:chainStillLegal(var) end
    return true
end

-- Follows connected edges from `cell`, not going back through `cameFrom` (-1 for none), until the chain ends.
-- Arriving at `stop` is a loop. Returns: endCell, length (squares from the start, inclusive), gate (the chain
-- leaves the grid through a gate here), loop (the walk came back to stop), branch (a square with three
-- connections; propagation rejects it).
function Solver:walk(cell, cameFrom, stop)
    local v, edgeAt = self.v, self.edgeAt
    local length = 1
    for _step = 0, CELLS do
        local base = cell * 4
        local count, nxt = 0, -1
        for d = 0, 3 do
            if d ~= cameFrom and v[edgeAt[base + d]] == YES then
                count = count + 1
                nxt = d
            end
        end
        if count == 0 then return cell, length, false, false, false end
        if count > 1 then return cell, length, false, false, true end
        if edgeAt[base + nxt] >= VARS then return cell, length, true, false, false end
        local r, c = rowOf(cell), colOf(cell)
        cell = cellIndex(r + DROW[nxt], c + DCOL[nxt])
        if cell == stop then return cell, length, false, true, false end
        cameFrom = (nxt + 2) % 4
        length = length + 1
    end
    return cell, length, false, true, false
end

-- After connecting an edge: no loop, and the start and end may only be joined by a chain that holds every
-- track square.
function Solver:chainStillLegal(var)
    local a, dir
    if var < 2 * CELLS then
        a = var - CELLS
        dir = EAST
    else
        a = var - 2 * CELLS
        dir = SOUTH
    end
    local b = cellIndex(rowOf(a) + DROW[dir], colOf(a) + DCOL[dir])
    -- A loop through the new edge comes back to `a`; the walk the other way would only find the same loop,
    -- so it is used for its length alone.
    local _cb, lenB, gateB, loopB = self:walk(b, (dir + 2) % 4, a)
    if loopB then return false end
    local _ca, lenA, gateA = self:walk(a, dir, -1)
    if gateA and gateB and lenA + lenB ~= self.total then return false end
    return true
end

-- Edge value -> 1 if yes / 1 if unknown (tables are faster than comparisons in the hot loops).
local IS_YES = { [0] = 0, 1, 0 }
local IS_UNK = { [0] = 1, 0, 0 }

local function tally(self, r, c)
    local v, edgeAt = self.v, self.edgeAt
    local base = (r * MAX + c) * 4
    local e0, e1, e2, e3 = v[edgeAt[base]], v[edgeAt[base + 1]], v[edgeAt[base + 2]], v[edgeAt[base + 3]]
    return IS_YES[e0] + IS_YES[e1] + IS_YES[e2] + IS_YES[e3], IS_UNK[e0] + IS_UNK[e1] + IS_UNK[e2] + IS_UNK[e3]
end

function Solver:setUnknownEdges(r, c, value)
    for d = 0, 3 do
        local e = self:edgeVar(r, c, d)
        if e >= 0 and self.v[e] == UNKNOWN and not self:set(e, value) then return false end
    end
    return true
end

function Solver:lineRule(isRow, index)
    local v, p = self.v, self.p
    local yes, unknown = 0, 0
    for k = 0, self.n - 1 do
        local s = v[isRow and (index * MAX + k) or (k * MAX + index)]
        if s == YES then yes = yes + 1 elseif s == UNKNOWN then unknown = unknown + 1 end
    end
    local clue = isRow and p.rowClue[index] or p.colClue[index]
    if yes > clue or yes + unknown < clue then return false end
    if unknown == 0 then return true end
    local fill
    if yes == clue then
        fill = NO
    elseif yes + unknown == clue then
        fill = YES
    else
        return true
    end
    for k = 0, self.n - 1 do
        local i = isRow and (index * MAX + k) or (k * MAX + index)
        if v[i] == UNKNOWN and not self:set(i, fill) then return false end
    end
    return true
end

function Solver:squareRule(r, c)
    local i = r * MAX + c
    local v = self.v
    local yes, unknown = tally(self, r, c)
    if v[i] == NO then
        if yes > 0 then return false end
        return self:setUnknownEdges(r, c, NO)
    end
    if yes > 0 and not self:set(i, YES) then return false end
    if v[i] ~= YES then return true end
    if yes > 2 or yes + unknown < 2 then return false end
    if unknown == 0 then return true end
    if yes == 2 then return self:setUnknownEdges(r, c, NO) end
    if yes + unknown == 2 then return self:setUnknownEdges(r, c, YES) end
    return true
end

-- Runs tier 1 to a fixpoint by draining the worklist. Leaves `progress` true if anything changed.
function Solver:propagateTier1()
    self.progress = false
    local queue, queued = self.queue, self.queued
    while self.qCount > 0 do
        local item = queue[self.qHead]
        self.qHead = (self.qHead + 1) % WORK
        self.qCount = self.qCount - 1
        queued[item] = false
        local ok
        if item < CELLS then
            ok = self:squareRule(rowOf(item), colOf(item))
        else
            ok = self:lineRule(item < CELLS + MAX, (item - CELLS) % MAX)
        end
        if not ok then
            self:clearQueue()
            return false
        end
    end
    return true
end

function Solver:tier2Pass()
    local n, v = self.n, self.v
    local passYes, passOpen = self.passYes, self.passOpen
    -- Each square's edges, counted once. This pass only ever sets things to "no", so no square's count of yes
    -- edges changes during the pass.
    local edgeAt0 = self.edgeAt
    for r = 0, n - 1 do
        for c = 0, n - 1 do
            local i = r * MAX + c
            local base = i * 4
            local e0, e1, e2, e3 = v[edgeAt0[base]], v[edgeAt0[base + 1]], v[edgeAt0[base + 2]], v[edgeAt0[base + 3]]
            local yes = IS_YES[e0] + IS_YES[e1] + IS_YES[e2] + IS_YES[e3]
            passYes[i] = yes
            passOpen[i] = yes + IS_UNK[e0] + IS_UNK[e1] + IS_UNK[e2] + IS_UNK[e3]
        end
    end
    for r = 0, n - 1 do
        for c = 0, n - 1 do
            local i = r * MAX + c
            if v[i] == UNKNOWN and passOpen[i] < 2 then
                if not self:set(i, NO) then return false end
            end
        end
    end
    -- Chain ends facing each other across an open edge.
    local edgeAt, total = self.edgeAt, self.total
    for r = 0, n - 1 do
        for c = 0, n - 1 do
            local a = r * MAX + c
            if v[a] ~= NO and passYes[a] == 1 then
                for dir = EAST, SOUTH do
                    local e = edgeAt[a * 4 + dir]
                    if e < VARS and v[e] == UNKNOWN then
                        local b = dir == EAST and a + 1 or a + MAX
                        if v[b] ~= NO and passYes[b] == 1 then
                            local endA, lenA, gateA, _loopA, branchA = self:walk(a, -1, -1)
                            if not branchA then
                                if endA == b then
                                    if not self:set(e, NO) then return false end
                                else
                                    local _endB, lenB, gateB = self:walk(b, -1, -1)
                                    if gateA and gateB and lenA + lenB ~= total and not self:set(e, NO) then return false end
                                end
                            end
                        end
                    end
                end
            end
        end
    end
    return true
end

function Solver:propagate()
    while true do
        if not self:propagateTier1() then return false end
        self.progress = false
        if not self:tier2Pass() then
            self:clearQueue()
            return false
        end
        if not self.progress then return true end
    end
end

function Solver:allSquaresKnown()
    local v = self.v
    for r = 0, self.n - 1 do
        for c = 0, self.n - 1 do
            if v[r * MAX + c] == UNKNOWN then return false end
        end
    end
    return true
end

-- One tier-3 deduction: 1 made, 0 none available, -1 contradiction. Probing resumes where the last deduction
-- was found rather than at 0.
function Solver:lookaheadStep()
    local v = self.v
    for _k = 0, VARS - 1 do
        local var = self.lookCursor
        self.lookCursor = (self.lookCursor + 1) % VARS
        if v[var] == UNKNOWN then
            for g = 1, 2 do
                local guess = g == 1 and YES or NO
                local m = self.trailLen
                local ok = self:set(var, guess) and self:propagate()
                self:unwind(m)
                if not ok then
                    return self:set(var, guess == YES and NO or YES) and 1 or -1
                end
            end
        end
    end
    return 0
end

--- Deduces as far as tiers up to maxTier allow, always reaching for the lowest tier that makes progress.
-- Leaves the deductions in place. Returns solved (every square decided), tier (hardest tier used, 0 if
-- nothing was needed).
function Solver:deduce(maxTier)
    local solved, tier = false, 0
    while true do
        self.progress = false
        if not self:propagateTier1() then return solved, tier end
        if self.progress and tier < 1 then tier = 1 end
        if self:allSquaresKnown() then return true, tier end
        if maxTier >= 2 then
            self.progress = false
            if not self:tier2Pass() then return solved, tier end
            if self.progress then
                if tier < 2 then tier = 2 end
                goto continue
            end
        end
        if maxTier >= 3 then
            local step = self:lookaheadStep()
            if step < 0 then return solved, tier end
            if step > 0 then
                tier = 3
                goto continue
            end
        end
        do return solved, tier end
        ::continue::
    end
end

-- Next variable to branch on: a square (or, when squaresOnly is false, an edge) next to a track square still
-- missing a connection; else the first unknown. -1 when none is left.
function Solver:pickVar(squaresOnly)
    local v, n = self.v, self.n
    local fallback = -1
    for r = 0, n - 1 do
        for c = 0, n - 1 do
            local i = r * MAX + c
            if v[i] == UNKNOWN then
                if fallback < 0 then fallback = i end
            elseif v[i] == YES and tally(self, r, c) < 2 then
                for d = 0, 3 do
                    local e = self:edgeVar(r, c, d)
                    if e >= 0 and v[e] == UNKNOWN then
                        local j = cellIndex(r + DROW[d], c + DCOL[d])
                        if v[j] == UNKNOWN then return j end
                        if not squaresOnly then return e end
                    end
                end
            end
        end
    end
    if fallback >= 0 or squaresOnly then return fallback end
    for var = CELLS, VARS - 1 do
        if v[var] == UNKNOWN then return var end
    end
    return -1
end

-- Every square and edge decided: is it one path from gate to gate through every track square?
function Solver:completePath()
    local p = self.p
    local endCell, length, gate, _loop, branch = self:walk(cellIndex(p.start.row, p.start.col), p.start.side, -1)
    return gate and not branch and endCell == cellIndex(p.finish.row, p.finish.col) and length == self.total
end

-- Depth-first search. With squaresOnly, branches on squares and accepts a leaf if some edge assignment
-- completes it; otherwise branches on edges too and accepts a complete path. Returns the leaves accepted, up
-- to limit.
function Solver:search(squaresOnly, limit)
    local stack = squaresOnly and self.cs or self.es
    local svar, smark, stried = stack.var, stack.mark, stack.tried
    local depth, found = 0, 0
    local ok = self:propagate()
    while true do
        if ok then
            local var = self:pickVar(squaresOnly)
            if var < 0 then
                local accept
                if squaresOnly then
                    local m = self.trailLen
                    accept = self:search(false, 1) > 0
                    self:unwind(m)
                else
                    accept = self:completePath()
                end
                if accept then
                    found = found + 1
                    if found >= limit then return found end
                end
                ok = false
            else
                depth = depth + 1
                svar[depth] = var
                smark[depth] = self.trailLen
                stried[depth] = false
                ok = self:set(var, YES) and self:propagate()
            end
        else
            while depth > 0 and stried[depth] do depth = depth - 1 end
            if depth == 0 then return found end
            self:unwind(smark[depth])
            stried[depth] = true
            ok = self:set(svar[depth], NO) and self:propagate()
        end
    end
end

--- Distinct track-square sets consistent with the loaded state, up to limit. Leaves the state as it found it.
function Solver:countSolutions(limit)
    local base = self.trailLen
    self.progress = false
    -- Every tier is sound, so deducing first changes no count. It only leaves the search far less to branch on.
    self:deduce(3)
    local found = self:search(true, limit)
    self:unwind(base)
    return found
end

--- Distinct routes (sets of joins) from gate to gate through the squares as they stand, up to limit.
-- Leaves the state as it found it.
function Solver:countRoutes(limit)
    local base = self.trailLen
    self.progress = false
    local found = self:search(false, limit)
    self:unwind(base)
    return found
end

--- The rule-based win: every clue met, and some single path from the start gate to the end gate runs through
-- exactly the marked squares, keeping every given's shape. `scratch` is a Solver to reuse.
function Solver.isWin(puzzle, board, scratch)
    if not Core.allCluesMet(board, puzzle) then return false end
    scratch = scratch or Solver.new()
    if not scratch:load(puzzle) or not scratch:applyBoard(board) then return false end
    return scratch:countSolutions(1) == 1
end

return Solver
