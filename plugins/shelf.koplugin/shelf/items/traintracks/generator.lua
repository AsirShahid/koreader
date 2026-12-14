--[[--
Train Tracks generator. Port of CrossPlay's TrainTracksGenerator.h and TrainTracksFallback.h. Pure Lua.

A seed and a level fully define a puzzle. Generation runs in attempts; each attempt draws from its own RNG
stream (seed, attempt), so the attempt that succeeded can be regenerated directly. A save stores
(seed, attempt) and rebuilds in one attempt's time.

One attempt:
  1. Gates on two edge squares, far enough apart.
  2. A random path between them, grown from a shortest path by sideways bumps until its length falls in the
     level's range (layPath).
  3. Clues from the path.
  4. Easy and Medium: every track square given, then givens removed in random order, each removal kept only if
     the solver still solves the puzzle with tiers up to the level's. Hard: build up from none, giving one
     track square the solver could not decide, at most twice, then strip what can go.
  5. The rating must equal the level's tier exactly, and exactly one route must run through the answer's
     squares (so CHECK and HINT can judge each square's piece).

Attempts are capped by count, never by time, so a seed means the same puzzle on every device. The caller adds
its own budget and falls back to the bundled puzzles (Generator.loadFallback) if it runs out.
]]

local bit = require("bit")
local Core = require("shelf/items/traintracks/core")
local Solver = require("shelf/items/traintracks/solver")

local MAX, CELLS = Core.MAX_SIZE, Core.MAX_CELLS
local DROW, DCOL = Core.DROW, Core.DCOL
local NORTH, EAST, SOUTH, WEST = Core.NORTH, Core.EAST, Core.SOUTH, Core.WEST
local rowOf, colOf, cellIndex = Core.rowOf, Core.colOf, Core.cellIndex

local Generator = {}

Generator.EASY, Generator.MEDIUM, Generator.HARD = 0, 1, 2
Generator.LEVEL_COUNT = 3

-- size, tier (the rating a puzzle must have, exactly), min/max path length as a share of the grid, stop removing
-- givens at this share of track squares, never ship more than maxGivens.
Generator.LEVELS = {
    [0] = { size = 6, tier = 1, minTrackPct = 40, maxTrackPct = 60, givenPct = 25, maxGivens = 9 },
    { size = 8, tier = 2, minTrackPct = 40, maxTrackPct = 60, givenPct = 10, maxGivens = 5 },
    { size = 10, tier = 3, minTrackPct = 40, maxTrackPct = 60, givenPct = 0, maxGivens = 2 },
}

Generator.NAMES = { [0] = "Easy", "Medium", "Hard" }

function Generator.spec(level) return Generator.LEVELS[level] end

--- Scratch space for one attempt (a solver and the path builder's arrays). Held by the caller.
function Generator.newWork()
    return { solver = Solver.new(), used = {}, path = {}, order = {} }
end

local function attemptSeed(seed, attempt)
    local mix = Core.newRng(bit.bxor(seed, (Core.mul32(attempt, 0x9E3779B9) + 0x7F4A7C15) % 4294967296) % 4294967296)
    mix:next()
    return mix:next()
end
Generator.attemptSeed = attemptSeed

-- A random edge square and an outward side for it. Walks the perimeter: 4 * (size - 1) squares.
local function randomGate(size, rng)
    local perimeter = 4 * (size - 1)
    local k = rng:below(perimeter)
    local side = math.floor(k / (size - 1))
    local offset = k % (size - 1)
    if side == 0 then return { row = 0, col = offset, side = NORTH } end
    if side == 1 then return { row = offset, col = size - 1, side = EAST } end
    if side == 2 then return { row = size - 1, col = size - 1 - offset, side = SOUTH } end
    return { row = size - 1 - offset, col = 0, side = WEST }
end

local function distance(a, b)
    return math.abs(a.row - b.row) + math.abs(a.col - b.col)
end

-- Grows a path from `start` to `finish` with a length in [minLen, maxLen]. It starts from a random shortest
-- path, then repeatedly pushes a random segment sideways: a step a->b becomes a->c->d->b, where c and d are the
-- two free squares beside it. Returns the length (the path is in work.path[0..length-1]), or 0.
local function layPath(size, start, finish, minLen, maxLen, maxTries, rng, work)
    local used, path = work.used, work.path
    for i = 0, CELLS - 1 do used[i] = false end
    -- Track squares per row and per column, to steer growth into empty lines.
    local rowUse, colUse = {}, {}
    for i = 0, MAX - 1 do rowUse[i] = 0; colUse[i] = 0 end
    local function take(cell)
        used[cell] = true
        local r, c = rowOf(cell), colOf(cell)
        rowUse[r] = rowUse[r] + 1
        colUse[c] = colUse[c] + 1
    end

    local r, c = start.row, start.col
    local length = 0
    path[length] = cellIndex(r, c)
    length = length + 1
    take(cellIndex(r, c))
    local stepR = finish.row > r and 1 or -1
    local stepC = finish.col > c and 1 or -1
    local vertical = finish.row > r and finish.row - r or r - finish.row
    local horizontal = finish.col > c and finish.col - c or c - finish.col
    while vertical + horizontal > 0 do
        if rng:below(vertical + horizontal) < vertical then
            r = r + stepR
            vertical = vertical - 1
        else
            c = c + stepC
            horizontal = horizontal - 1
        end
        path[length] = cellIndex(r, c)
        length = length + 1
        take(cellIndex(r, c))
    end

    -- Bumps add two squares, so the length keeps the shortest path's parity.
    local target = minLen + rng:below(maxLen - minLen + 1)
    if (target - length) % 2 ~= 0 then target = target + (target < maxLen and 1 or -1) end
    if target < length or target < minLen then return 0 end

    -- How open the 5x5 window around a square is: free squares as a percentage of the window's squares that
    -- are on the grid.
    local function freeAround(r0, c0)
        local free, onGrid = 0, 0
        for rr = r0 - 2, r0 + 2 do
            for cc = c0 - 2, c0 + 2 do
                if rr >= 0 and cc >= 0 and rr < size and cc < size then
                    onGrid = onGrid + 1
                    if not used[rr * MAX + cc] then free = free + 1 end
                end
            end
        end
        return math.floor(free * 100 / onGrid)
    end
    local CANDIDATES = 40
    local EMPTY_LINE_BONUS = 40
    local tries = 0
    while tries < maxTries and length < target do
        local bestScore, bestAt, bestN1, bestN2 = -1, 0, 0, 0
        local k = 0
        while k < CANDIDATES and tries < maxTries do
            local i = rng:below(length - 1)
            local a, b = path[i], path[i + 1]
            local dir = 0
            while rowOf(a) + DROW[dir] ~= rowOf(b) or colOf(a) + DCOL[dir] ~= colOf(b) do dir = dir + 1 end
            local side = (dir + (rng:below(2) ~= 0 and 1 or 3)) % 4
            local r1, c1 = rowOf(a) + DROW[side], colOf(a) + DCOL[side]
            local r2, c2 = rowOf(b) + DROW[side], colOf(b) + DCOL[side]
            if not (r1 < 0 or c1 < 0 or r1 >= size or c1 >= size or r2 < 0 or c2 < 0 or r2 >= size or c2 >= size) then
                local n1, n2 = cellIndex(r1, c1), cellIndex(r2, c2)
                if not (used[n1] or used[n2]) then
                    local score = freeAround(r1, c1) + freeAround(r2, c2)
                    if rowUse[r1] == 0 then score = score + EMPTY_LINE_BONUS end
                    if colUse[c1] == 0 then score = score + EMPTY_LINE_BONUS end
                    if r2 ~= r1 and rowUse[r2] == 0 then score = score + EMPTY_LINE_BONUS end
                    if c2 ~= c1 and colUse[c2] == 0 then score = score + EMPTY_LINE_BONUS end
                    if score > bestScore then
                        bestScore, bestAt, bestN1, bestN2 = score, i, n1, n2
                    end
                end
            end
            k = k + 1
            tries = tries + 1
        end
        if bestScore >= 0 then
            for kk = length - 1, bestAt + 1, -1 do path[kk + 2] = path[kk] end
            path[bestAt + 1] = bestN1
            path[bestAt + 2] = bestN2
            take(bestN1)
            take(bestN2)
            length = length + 2
        end
    end
    -- A line with no track is a free gift of a whole row of crosses; allow one.
    local emptyLines = 0
    for kk = 0, size - 1 do
        if rowUse[kk] == 0 then emptyLines = emptyLines + 1 end
        if colUse[kk] == 0 then emptyLines = emptyLines + 1 end
    end
    if emptyLines > 1 then return 0 end
    return length >= minLen and length or 0
end

local TIMEOUT = {}

local function attemptBody(level, seed, attempt, work, stats, deadline)
    local solver = work.solver
    local s = Generator.LEVELS[level]
    local size = s.size
    local cells = size * size
    local rng = Core.newRng(attemptSeed(seed, attempt))
    local minLen = math.floor((cells * s.minTrackPct + 99) / 100)
    local maxLen = math.floor(cells * s.maxTrackPct / 100)

    local start, finish
    local tries = 0
    while true do
        if tries > 64 then return nil end
        start = randomGate(size, rng)
        finish = randomGate(size, rng)
        if distance(start, finish) >= size then break end
        tries = tries + 1
    end

    local length = layPath(size, start, finish, minLen, maxLen, 20 * cells, rng, work)
    if length == 0 then
        if stats then stats.pathFailures = (stats.pathFailures or 0) + 1 end
        return nil
    end
    local path = work.path
    local p = Core.newPuzzle()
    if not Core.buildFromPath(p, size, path, length, start.side, finish.side) then return nil end

    local function rate(maxTier)
        if deadline and os.clock() > deadline then error(TIMEOUT, 0) end
        if stats then stats.solverCalls = (stats.solverCalls or 0) + 1 end
        if not solver:load(p) then return false, 0 end
        return solver:deduce(maxTier)
    end
    local givens = 0
    local order = work.order
    local solved, tier = false, 0
    local target = math.floor(length * s.givenPct / 100)

    if s.givenPct == 0 then
        -- Few givens: build up from none instead of stripping down from all. Each given goes on a track square
        -- the solver could not decide, so it is one the puzzle actually needs.
        while true do
            solved, tier = rate(s.tier)
            if solved then break end
            if givens == s.maxGivens then
                if stats then stats.pruneFailures = (stats.pruneFailures or 0) + 1 end
                return nil
            end
            local open = 0
            for i = 0, length - 1 do
                if solver:square(rowOf(path[i]), colOf(path[i])) == Solver.UNKNOWN then
                    order[open] = path[i]
                    open = open + 1
                end
            end
            if open == 0 then return nil end
            local cell = order[rng:below(open)]
            p.given[cell] = p.solution[cell]
            givens = givens + 1
        end
    end

    -- Strip: try removing each given in random order, keeping the removal only if the puzzle still solves
    -- within the level's tiers.
    if s.givenPct > 0 then
        for i = 0, length - 1 do p.given[path[i]] = p.solution[path[i]] end
        givens = length
        solved, tier = rate(s.tier)
    end
    local stripCount = 0
    for i = 0, CELLS - 1 do
        if p.given[i] ~= 0 then
            order[stripCount] = i
            stripCount = stripCount + 1
        end
    end
    for i = stripCount - 1, 1, -1 do
        local j = rng:below(i + 1)
        order[i], order[j] = order[j], order[i]
    end
    for k = 0, stripCount - 1 do
        if givens <= target and givens <= s.maxGivens and tier == s.tier then break end
        local cell = order[k]
        local keep = p.given[cell]
        p.given[cell] = 0
        local trial_solved, trial_tier = rate(s.tier)
        if trial_solved then
            givens = givens - 1
            solved, tier = trial_solved, trial_tier
        else
            p.given[cell] = keep
        end
    end
    if givens > s.maxGivens or (s.givenPct > 0 and givens > target) then
        if stats then stats.pruneFailures = (stats.pruneFailures or 0) + 1 end
        return nil
    end
    -- The rating is the hardest tier a full deduction needs. At tier 3 that is the rating the last solve above
    -- already made of this exact puzzle (a rejected strip restores what it removed).
    if s.tier ~= 3 then solved, tier = rate(3) end
    if not solved or tier ~= s.tier then
        if stats then stats.rateFailures = (stats.rateFailures or 0) + 1 end
        return nil
    end
    -- One route, not just one set of squares, searched with every square fixed so only the joins are open.
    if not solver:load(p) or not solver:applySolution() or solver:countRoutes(2) ~= 1 then
        if stats then stats.routeFailures = (stats.routeFailures or 0) + 1 end
        return nil
    end
    return { puzzle = p, seed = seed, attempt = attempt, givens = givens, solved = solved, tier = tier, level = level }
end

--- One attempt. Returns a table { puzzle, seed, attempt, givens, solved, tier, level } when it produced a
-- puzzle that meets the level, else nil. `work` is scratch from Generator.newWork(); `stats` (optional) counts
-- failures. `deadline` (optional, an os.clock() value) abandons the attempt between solver calls once it has
-- passed; the second result is then "timeout". An abandoned attempt is just a failed one: a (seed, attempt)
-- that did succeed regenerates the same puzzle with no deadline.
function Generator.generateAttempt(level, seed, attempt, work, stats, deadline)
    if not deadline then return attemptBody(level, seed, attempt, work, stats, nil) end
    local ok, made = pcall(attemptBody, level, seed, attempt, work, stats, deadline)
    if ok then return made end
    if made == TIMEOUT then return nil, "timeout" end
    error(made, 0)
end

--- A budgeted deal, run one attempt at a time (so a screen stays responsive between them). Attempts go on
-- until one succeeds, 400 have failed, or `budget` seconds of CPU (os.clock) are spent; then a bundled puzzle
-- is used instead, so a deal never fails and never runs away.
--     local deal = Generator.newDeal(level, seed, work, 0.2)
--     repeat local made = Generator.stepDeal(deal) until deal.done
Generator.MAX_ATTEMPTS = 400
function Generator.newDeal(level, seed, work, budget)
    return { level = level, seed = seed, work = work or Generator.newWork(), budget = budget or 0.2, spent = 0,
        attempt = 0, done = false, fallback = false, puzzle = nil }
end

--- Runs one attempt (or the fallback once the budget is gone). Returns the made puzzle when the deal is done,
-- else nil. `deal.done` says whether to stop; `deal.fallback` whether a bundled puzzle was used.
function Generator.stepDeal(deal)
    if deal.done then return deal.puzzle end
    local t0 = os.clock()
    local made
    if deal.spent >= deal.budget or deal.attempt >= Generator.MAX_ATTEMPTS then
        made = Generator.loadFallback(deal.level, deal.seed, deal.work)
        deal.done, deal.fallback = true, true
    else
        local why
        made, why = Generator.generateAttempt(deal.level, deal.seed, deal.attempt, deal.work, nil, t0 + deal.budget - deal.spent)
        deal.attempt = deal.attempt + 1
        if made then deal.done = true end
        if why == "timeout" then deal.spent = deal.budget end
    end
    deal.spent = deal.spent + (os.clock() - t0)
    deal.puzzle = made
    return made
end

--- Tries attempts 0..maxAttempts-1 in order. Deterministic for a seed.
function Generator.generate(level, seed, maxAttempts, work, stats)
    work = work or Generator.newWork()
    for a = 0, maxAttempts - 1 do
        local made = Generator.generateAttempt(level, seed, a, work, stats)
        if made then return made end
    end
    return nil
end

-- Puzzles to fall back on when generation runs out of time. Each entry is a (seed, attempt) pair whose attempt
-- is known to succeed, so regenerating it costs exactly one attempt.
Generator.FALLBACK_PER_LEVEL = 6
Generator.FALLBACK = {
    [0] = {
        { 0xF0000000, 0 }, { 0xF0000001, 0 }, { 0xF0000002, 0 }, { 0xF0000003, 0 }, { 0xF0000004, 0 }, { 0xF0000005, 0 },
    },
    {
        { 0xF0000064, 2 }, { 0xF0000065, 0 }, { 0xF0000066, 0 }, { 0xF0000067, 3 }, { 0xF0000068, 1 }, { 0xF0000069, 0 },
    },
    {
        { 0xF00000C8, 2 }, { 0xF00000C9, 0 }, { 0xF00000CA, 0 }, { 0xF00000CB, 1 }, { 0xF00000CC, 2 }, { 0xF00000CD, 5 },
    },
}

-- More bundled Hard entries (data.lua): this generator is slower than the C++ one, so a Hard deal falls back
-- more often than upstream's and six puzzles alone would repeat too much.
local extra = require("shelf/items/traintracks/data").extra

--- Bundled puzzles for a level: upstream's six first, then the extras.
function Generator.fallbackEntries(level)
    local list = {}
    for _i, e in ipairs(Generator.FALLBACK[level]) do list[#list + 1] = e end
    for _i, e in ipairs(extra[level] or {}) do list[#list + 1] = e end
    return list
end

--- The bundled puzzle `index` (any integer; wraps around the level's bank) for the level. Costs one attempt.
function Generator.loadFallback(level, index, work)
    local list = Generator.fallbackEntries(level)
    local e = list[index % #list + 1]
    return Generator.generateAttempt(level, e[1], e[2], work or Generator.newWork())
end

return Generator
