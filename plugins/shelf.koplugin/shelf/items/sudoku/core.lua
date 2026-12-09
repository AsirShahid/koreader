--[[--
Sudoku rules, technique solver, difficulty grader and generator. Faithful port of CrossPlay's
SudokuCore.h/.cpp. Pure Lua (uses the LuaJIT `bit` library), no KOReader requires.

A puzzle is exactly as hard as its label says, by construction:
  * a puzzle a technique solver drives to completion is unique (every step was forced);
  * difficulty is the hardest technique the puzzle REQUIRES: the dig runs with a bounded solver so a
    puzzle never needs more than the band's ceiling, and `carve` grades what it made; `generate`
    discards anything that does not grade as asked.

Cells are numbered 1..81 (row-major), digits 1..9, units 1..27 (rows 1-9, columns 10-18, boxes 19-27).
A candidate Mask is an integer with bit (digit - 1) set.
]]

local bit = require("bit")
local band, bor, bnot, lshift = bit.band, bit.bor, bit.bnot, bit.lshift

local Core = {}

Core.SIZE = 9
Core.CELLS = 81
Core.UNITS = 27
Core.ALL = 0x1FF

-- Techniques, in difficulty order (the order IS the difficulty scale).
Core.NONE, Core.NAKED_SINGLE, Core.HIDDEN_SINGLE, Core.LOCKED, Core.NAKED_PAIR, Core.HIDDEN_PAIR,
    Core.NAKED_TRIPLE, Core.HIDDEN_TRIPLE, Core.XWING, Core.XYWING, Core.SWORDFISH = 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10
Core.TECHNIQUE_COUNT = 11

-- Levels.
Core.EASY, Core.MEDIUM, Core.HARD, Core.EXPERT = 0, 1, 2, 3
Core.LEVEL_COUNT = 4
Core.LEVEL_NAMES = { [0] = "Easy", "Medium", "Hard", "Expert" }

-- Short plain-English names for the rule a hint used (the C++ keeps these under 11 letters).
Core.TECHNIQUE_NAMES = {
    [0] = "Nothing", "Only digit", "Only cell", "Locked", "Cell pair", "Digit pair",
    "Cell trio", "Digit trio", "Rectangle", "Y chain", "Swordfish",
}

local CEILING = { [0] = Core.HIDDEN_SINGLE, Core.LOCKED, Core.HIDDEN_PAIR, Core.SWORDFISH }
function Core.ceilingFor(level) return CEILING[level] end

local LEVEL_OF = {
    [0] = 0, 0, 0, 1, 2, 2, 3, 3, 3, 3, 3,
}
function Core.levelOf(technique) return LEVEL_OF[technique] end

-- Tables --------------------------------------------------------------------

local ROW, COL, BOX = {}, {}, {}
local function cellAt(r, c) return r * 9 + c + 1 end      -- r, c are 0-based here; result 1-based
for cell = 1, 81 do
    local r, c = math.floor((cell - 1) / 9), (cell - 1) % 9
    ROW[cell], COL[cell], BOX[cell] = r, c, math.floor(r / 3) * 3 + math.floor(c / 3)
end
Core.ROW, Core.COL, Core.BOX = ROW, COL, BOX
Core.cellAt = cellAt

local function arePeers(a, b)
    if a == b then return false end
    return ROW[a] == ROW[b] or COL[a] == COL[b] or BOX[a] == BOX[b]
end
Core.arePeers = arePeers

local PEERS = {}
for cell = 1, 81 do
    local list = {}
    for other = 1, 81 do
        if arePeers(cell, other) then list[#list + 1] = other end
    end
    PEERS[cell] = list
end
Core.PEERS = PEERS
local PEER_COUNT = 20

-- Unit u (1..27): rows 1-9, columns 10-18, boxes 19-27; slot 1..9.
local UNIT = {}
for unit = 1, 27 do
    local cells = {}
    for slot = 1, 9 do
        if unit <= 9 then
            cells[slot] = cellAt(unit - 1, slot - 1)
        elseif unit <= 18 then
            cells[slot] = cellAt(slot - 1, unit - 10)
        else
            local box = unit - 19
            cells[slot] = cellAt(math.floor(box / 3) * 3 + math.floor((slot - 1) / 3), (box % 3) * 3 + (slot - 1) % 3)
        end
    end
    UNIT[unit] = cells
end
Core.UNIT = UNIT
local function boxUnit(box) return 19 + box end        -- box 0..8

local POP, LOW = {}, {}
for m = 0, 511 do
    local n, low = 0, 0
    for d = 1, 9 do
        if band(m, lshift(1, d - 1)) ~= 0 then
            n = n + 1
            if low == 0 then low = d end
        end
    end
    POP[m], LOW[m] = n, low
end
local function bitFor(d) return lshift(1, d - 1) end
Core.bitFor, Core.popcount = bitFor, function(m) return POP[m] end

-- xorshift32 -------------------------------------------------------------------

local function u32(v) return v % 4294967296 end

--- rng is a table { state = n }. Returns the next unsigned 32-bit value.
function Core.nextRandom(rng)
    local state = rng.state
    if state == 0 then state = 0x9E3779B9 end
    local s = bit.tobit(state)
    s = bit.bxor(s, lshift(s, 13))
    s = bit.bxor(s, bit.rshift(s, 17))
    s = bit.bxor(s, lshift(s, 5))
    state = u32(s)
    rng.state = state
    return state
end
local nextRandom = Core.nextRandom

-- Grid -------------------------------------------------------------------------

function Core.newGrid()
    local g = { value = {}, cand = {} }
    for i = 1, 81 do g.value[i] = 0; g.cand[i] = 0x1FF end
    return g
end

function Core.clear(g)
    for i = 1, 81 do g.value[i] = 0; g.cand[i] = 0x1FF end
end

--- Places `digit` in `cell` and strikes it from every peer. False when that contradicts the position.
function Core.assign(g, cell, digit)
    if cell < 1 or cell > 81 or digit < 1 or digit > 9 then return false end
    local value, cand = g.value, g.cand
    if value[cell] == 0 and band(cand[cell], bitFor(digit)) == 0 then return false end
    value[cell] = digit
    cand[cell] = 0
    local b = bnot(bitFor(digit))
    local ok = true
    local peers = PEERS[cell]
    for i = 1, PEER_COUNT do
        local p = peers[i]
        if value[p] == digit then
            ok = false
        elseif value[p] == 0 then
            local c = band(cand[p], b)
            cand[p] = c
            if c == 0 then ok = false end
        end
    end
    return ok
end
local assign = Core.assign

--- Loads a clue array (0 = empty) into `g`. False when the clues already contradict each other.
function Core.load(g, given)
    Core.clear(g)
    local ok = true
    for cell = 1, 81 do
        if given[cell] ~= 0 then
            if not assign(g, cell, given[cell]) then ok = false end
        end
    end
    return ok
end

function Core.isComplete(g)
    local value = g.value
    for i = 1, 81 do if value[i] == 0 then return false end end
    return true
end

-- Which slots of `unit` could still hold `digit`.
local function positionsOf(g, unit, digit)
    local pos = 0
    local cells = UNIT[unit]
    local bitd = bitFor(digit)
    for slot = 1, 9 do
        local cell = cells[slot]
        if g.value[cell] == 0 and band(g.cand[cell], bitd) ~= 0 then pos = bor(pos, lshift(1, slot - 1)) end
    end
    return pos
end

local function digitPlacedIn(g, unit, digit)
    local cells = UNIT[unit]
    for slot = 1, 9 do
        if g.value[cells[slot]] == digit then return true end
    end
    return false
end

local function eliminate(g, cell, bits, state)
    if g.value[cell] ~= 0 then return false end
    local before = g.cand[cell]
    local after = band(before, bnot(bits))
    if after == before then return false end
    g.cand[cell] = after
    if after == 0 then state.broken = true end
    return true
end

local function nextCombination(index, k, n)
    local i = k
    while i >= 1 and index[i] == n - k + i do i = i - 1 end
    if i < 1 then return false end
    index[i] = index[i] + 1
    for j = i + 1, k do index[j] = index[j - 1] + 1 end
    return true
end

local function findNakedSingle(g)
    for cell = 1, 81 do
        if g.value[cell] == 0 and POP[g.cand[cell]] == 1 then
            return cell, LOW[g.cand[cell]]
        end
    end
    return nil
end

local function findHiddenSingle(g)
    for unit = 1, 27 do
        for digit = 1, 9 do
            if not digitPlacedIn(g, unit, digit) then
                local pos = positionsOf(g, unit, digit)
                if POP[pos] == 1 then
                    local only = UNIT[unit][LOW[pos]]
                    if POP[g.cand[only]] ~= 1 then
                        return only, digit, unit
                    end
                end
            end
        end
    end
    return nil
end

local function applyNakedSingle(g, state)
    local progress = false
    while true do
        local cell, digit = findNakedSingle(g)
        if not cell then break end
        if not assign(g, cell, digit) then
            state.broken = true
            return true
        end
        progress = true
    end
    return progress
end

local function applyHiddenSingle(g, state)
    local cell, digit = findHiddenSingle(g)
    if not cell then return false end
    if not assign(g, cell, digit) then state.broken = true end
    return true
end

-- Pointing and claiming.
local function applyLocked(g, state)
    for box = 0, 8 do
        local unit = boxUnit(box)
        for digit = 1, 9 do
            if not digitPlacedIn(g, unit, digit) then
                local pos = positionsOf(g, unit, digit)
                if POP[pos] >= 2 then
                    local row, col = -1, -1
                    local sameRow, sameCol = true, true
                    for slot = 1, 9 do
                        if band(pos, lshift(1, slot - 1)) ~= 0 then
                            local cell = UNIT[unit][slot]
                            if row < 0 then row = ROW[cell] elseif ROW[cell] ~= row then sameRow = false end
                            if col < 0 then col = COL[cell] else if COL[cell] ~= col then sameCol = false end end
                        end
                    end
                    local progress = false
                    if sameRow then
                        for c = 0, 8 do
                            local cell = cellAt(row, c)
                            if BOX[cell] ~= box then
                                if eliminate(g, cell, bitFor(digit), state) then progress = true end
                            end
                        end
                    end
                    if sameCol then
                        for r = 0, 8 do
                            local cell = cellAt(r, col)
                            if BOX[cell] ~= box then
                                if eliminate(g, cell, bitFor(digit), state) then progress = true end
                            end
                        end
                    end
                    if progress then return true end
                end
            end
        end
    end
    for line = 1, 18 do
        local isRow = line <= 9
        for digit = 1, 9 do
            if not digitPlacedIn(g, line, digit) then
                local pos = positionsOf(g, line, digit)
                if POP[pos] >= 2 then
                    local box = -1
                    local sameBox = true
                    for slot = 1, 9 do
                        if band(pos, lshift(1, slot - 1)) ~= 0 then
                            local cell = UNIT[line][slot]
                            if box < 0 then box = BOX[cell] elseif BOX[cell] ~= box then sameBox = false end
                        end
                    end
                    if sameBox and box >= 0 then
                        local progress = false
                        for slot = 1, 9 do
                            local cell = UNIT[boxUnit(box)][slot]
                            local onLine
                            if isRow then onLine = ROW[cell] == line - 1 else onLine = COL[cell] == line - 10 end
                            if not onLine then
                                if eliminate(g, cell, bitFor(digit), state) then progress = true end
                            end
                        end
                        if progress then return true end
                    end
                end
            end
        end
    end
    return false
end

-- `size` cells in one unit whose candidates span exactly `size` digits.
local function applyNakedSubset(g, size, state)
    local open = {}
    local index = { 1, 2, 3 }
    for unit = 1, 27 do
        local openCount = 0
        for slot = 1, 9 do
            local cell = UNIT[unit][slot]
            if g.value[cell] == 0 then openCount = openCount + 1; open[openCount] = cell end
        end
        if openCount > size then
            for i = 1, size do index[i] = i end
            repeat
                local spanned = 0
                local usable = true
                for i = 1, size do
                    local cc = g.cand[open[index[i]]]
                    local count = POP[cc]
                    if count < 2 or count > size then usable = false; break end
                    spanned = bor(spanned, cc)
                end
                if usable and POP[spanned] == size then
                    local progress = false
                    for other = 1, openCount do
                        local inSubset = false
                        for i = 1, size do if index[i] == other then inSubset = true end end
                        if not inSubset then
                            if eliminate(g, open[other], spanned, state) then progress = true end
                        end
                    end
                    if progress then return true end
                end
            until not nextCombination(index, size, openCount)
        end
    end
    return false
end

-- `size` digits in one unit confined to exactly `size` cells.
local function applyHiddenSubset(g, size, state)
    local digits, where = {}, {}
    local index = { 1, 2, 3 }
    for unit = 1, 27 do
        local digitCount = 0
        for digit = 1, 9 do
            if not digitPlacedIn(g, unit, digit) then
                local pos = positionsOf(g, unit, digit)
                local count = POP[pos]
                if count >= 2 and count <= size then
                    digitCount = digitCount + 1
                    digits[digitCount] = digit
                    where[digitCount] = pos
                end
            end
        end
        if digitCount >= size then
            for i = 1, size do index[i] = i end
            repeat
                local covered, wanted = 0, 0
                for i = 1, size do
                    covered = bor(covered, where[index[i]])
                    wanted = bor(wanted, bitFor(digits[index[i]]))
                end
                if POP[covered] == size then
                    local progress = false
                    for slot = 1, 9 do
                        if band(covered, lshift(1, slot - 1)) ~= 0 then
                            if eliminate(g, UNIT[unit][slot], band(0x1FF, bnot(wanted)), state) then progress = true end
                        end
                    end
                    if progress then return true end
                end
            until not nextCombination(index, size, digitCount)
        end
    end
    return false
end

-- Fish: size 2 is the X-Wing, size 3 the Swordfish.
local function applyFish(g, size, state)
    local line, cross = {}, {}
    local index = { 1, 2, 3 }
    for orientation = 0, 1 do
        local byRow = orientation == 0
        for digit = 1, 9 do
            local found = 0
            for i = 1, 9 do
                local unit = byRow and i or (9 + i)
                if not digitPlacedIn(g, unit, digit) then
                    local pos = positionsOf(g, unit, digit)
                    local count = POP[pos]
                    if count >= 2 and count <= size then
                        found = found + 1
                        line[found] = i
                        cross[found] = pos
                    end
                end
            end
            if found >= size then
                for i = 1, size do index[i] = i end
                repeat
                    local covered = 0
                    for i = 1, size do covered = bor(covered, cross[index[i]]) end
                    if POP[covered] == size then
                        local progress = false
                        for slot = 1, 9 do
                            if band(covered, lshift(1, slot - 1)) ~= 0 then
                                for i = 1, 9 do
                                    local inFish = false
                                    for k = 1, size do if line[index[k]] == i then inFish = true end end
                                    if not inFish then
                                        local cell
                                        if byRow then cell = cellAt(i - 1, slot - 1) else cell = cellAt(slot - 1, i - 1) end
                                        if eliminate(g, cell, bitFor(digit), state) then progress = true end
                                    end
                                end
                            end
                        end
                        if progress then return true end
                    end
                until not nextCombination(index, size, found)
            end
        end
    end
    return false
end

-- A pivot {a, b} and two peers {a, c} and {b, c}: c cannot survive in any cell seeing both pincers.
local function applyXYWing(g, state)
    for pivot = 1, 81 do
        if g.value[pivot] == 0 and POP[g.cand[pivot]] == 2 then
            local a = LOW[g.cand[pivot]]
            local b = LOW[band(g.cand[pivot], bnot(bitFor(a)))]
            local peers = PEERS[pivot]
            for i = 1, PEER_COUNT do
                local first = peers[i]
                if g.value[first] == 0 and POP[g.cand[first]] == 2 then
                    local hasA = band(g.cand[first], bitFor(a)) ~= 0
                    local hasB = band(g.cand[first], bitFor(b)) ~= 0
                    if hasA ~= hasB then
                        local shared = hasA and a or b
                        local other = hasA and b or a
                        local third = LOW[band(g.cand[first], bnot(bitFor(shared)))]
                        if third ~= other and third ~= 0 then
                            local wanted = bor(bitFor(other), bitFor(third))
                            for j = 1, PEER_COUNT do
                                local second = peers[j]
                                if second ~= first and g.value[second] == 0 and g.cand[second] == wanted then
                                    local progress = false
                                    for cell = 1, 81 do
                                        if cell ~= pivot and cell ~= first and cell ~= second
                                            and arePeers(cell, first) and arePeers(cell, second) then
                                            if eliminate(g, cell, bitFor(third), state) then progress = true end
                                        end
                                    end
                                    if progress then return true end
                                end
                            end
                        end
                    end
                end
            end
        end
    end
    return false
end

local function apply(g, technique, state)
    if technique == 1 then return applyNakedSingle(g, state)
    elseif technique == 2 then return applyHiddenSingle(g, state)
    elseif technique == 3 then return applyLocked(g, state)
    elseif technique == 4 then return applyNakedSubset(g, 2, state)
    elseif technique == 5 then return applyHiddenSubset(g, 2, state)
    elseif technique == 6 then return applyNakedSubset(g, 3, state)
    elseif technique == 7 then return applyHiddenSubset(g, 3, state)
    elseif technique == 8 then return applyFish(g, 2, state)
    elseif technique == 9 then return applyXYWing(g, state)
    elseif technique == 10 then return applyFish(g, 3, state)
    end
    return false
end

local STEP_BUDGET = 4096

--- Drives the position as far as techniques up to `ceiling` go, always applying the cheapest one that
-- fires. Returns { solved, broken, hardest, steps }.
function Core.solve(g, ceiling)
    local report = { solved = false, broken = false, hardest = 0, steps = 0 }
    while report.steps < STEP_BUDGET do
        if Core.isComplete(g) then
            report.solved = true
            return report
        end
        local progress = false
        for rung = 1, ceiling do
            local state = { broken = false }
            if apply(g, rung, state) then
                report.steps = report.steps + 1
                if rung > report.hardest then report.hardest = rung end
                if state.broken then
                    report.broken = true
                    return report
                end
                progress = true
                break
            end
        end
        if not progress then return report end
    end
    return report
end

-- Generator --------------------------------------------------------------------

local FILL_BUDGET = 200000

local function fits(value, cell, digit)
    local peers = PEERS[cell]
    for i = 1, PEER_COUNT do
        if value[peers[i]] == digit then return false end
    end
    return true
end

--- Fills an empty grid at random (the base solution every puzzle is carved from). Returns a table of
-- 81 digits, or nil if the backtracking budget ran out.
function Core.fillComplete(rng)
    local order, nxt, value = {}, {}, {}
    for cell = 1, 81 do
        local o = { 1, 2, 3, 4, 5, 6, 7, 8, 9 }
        for i = 8, 1, -1 do
            local j = nextRandom(rng) % (i + 1)
            o[i + 1], o[j + 1] = o[j + 1], o[i + 1]
        end
        order[cell] = o
        nxt[cell] = 0
        value[cell] = 0
    end
    local cell = 1
    local guard = 0
    while cell <= 81 do
        guard = guard + 1
        if guard > FILL_BUDGET then return nil end
        local placed = false
        while nxt[cell] < 9 do
            nxt[cell] = nxt[cell] + 1
            local digit = order[cell][nxt[cell]]
            if fits(value, cell, digit) then
                value[cell] = digit
                placed = true
                break
            end
        end
        if placed then
            cell = cell + 1
        else
            nxt[cell] = 0
            value[cell] = 0
            if cell == 1 then return nil end
            cell = cell - 1
            value[cell] = 0
        end
    end
    return value
end

local probe = Core.newGrid()
local function solvableWith(given, ceiling)
    if not Core.load(probe, given) then return false end
    local report = Core.solve(probe, ceiling)
    return report.solved and not report.broken
end

--- Carves one puzzle out of a full grid and grades it (the level is an OUTPUT). Clues come out in
-- 180-degree pairs; a pair goes only if the bounded solver still finishes, so the dig is maximal.
-- Returns a puzzle { given, solution, level, hardest, clues, seed } or nil.
function Core.carve(solution, rng)
    local given, sol = {}, {}
    for cell = 1, 81 do given[cell] = solution[cell]; sol[cell] = solution[cell] end
    local leader, n = {}, 0
    for cell = 1, 41 do n = n + 1; leader[n] = cell end
    for i = n - 1, 1, -1 do
        local j = nextRandom(rng) % (i + 1)
        leader[i + 1], leader[j + 1] = leader[j + 1], leader[i + 1]
    end
    local ceiling = Core.ceilingFor(Core.EXPERT)
    for i = 1, n do
        local a = leader[i]
        local b = 82 - a
        local keptA, keptB = given[a], given[b]
        given[a] = 0
        given[b] = 0
        if not solvableWith(given, ceiling) then
            given[a] = keptA
            given[b] = keptB
        end
    end
    local g = Core.newGrid()
    if not Core.load(g, given) then return nil end
    local report = Core.solve(g, ceiling)
    if not report.solved or report.broken then return nil end
    local clues = 0
    for cell = 1, 81 do if given[cell] ~= 0 then clues = clues + 1 end end
    return {
        given = given, solution = sol, hardest = report.hardest, level = Core.levelOf(report.hardest),
        clues = clues, seed = 0,
    }
end

--- fillComplete + carve, discarding puzzles that do not grade as `level`. `attempts` is a hard bound.
-- rng is { state = n } and is advanced. Returns a puzzle or nil.
function Core.generate(level, rng, attempts)
    attempts = attempts or 24
    for _attempt = 1, attempts do
        local seed = rng.state
        local solution = Core.fillComplete(rng)
        if solution then
            local puzzle = Core.carve(solution, rng)
            if puzzle and puzzle.level == level then
                puzzle.seed = seed
                return puzzle
            end
        end
    end
    return nil
end

--- Re-derives everything about a puzzle from its clues alone (the answer is not saved, it is re-derived).
-- Returns a puzzle table, or nil when the clues are contradictory or need more than Expert technique.
function Core.puzzleFromClues(given)
    local g = Core.newGrid()
    local copy = {}
    for cell = 1, 81 do copy[cell] = given[cell] end
    if not Core.load(g, copy) then return nil end
    local report = Core.solve(g, Core.ceilingFor(Core.EXPERT))
    if not report.solved or report.broken then return nil end
    local sol, clues = {}, 0
    for cell = 1, 81 do
        sol[cell] = g.value[cell]
        if copy[cell] ~= 0 then clues = clues + 1 end
    end
    return { given = copy, solution = sol, hardest = report.hardest, level = Core.levelOf(report.hardest), clues = clues, seed = 0 }
end

--- The next thing a solver would place, from `given` (clues plus the player's digits). The hint names a
-- cell and a digit, never an elimination. Returns { cell, digit, technique, unit } or nil.
function Core.nextHint(given, ceiling)
    local g = Core.newGrid()
    local copy = {}
    for cell = 1, 81 do copy[cell] = given[cell] end
    if not Core.load(g, copy) then return nil end
    local hardest = 0
    for _guard = 1, STEP_BUDGET do
        if Core.isComplete(g) then return nil end
        local cell, digit, unit = findNakedSingle(g)
        local via = 0
        if cell then
            via = Core.NAKED_SINGLE
        else
            cell, digit, unit = findHiddenSingle(g)
            if cell then via = Core.HIDDEN_SINGLE end
        end
        if via ~= 0 then
            return { cell = cell, digit = digit, technique = hardest > via and hardest or via, unit = unit }
        end
        local progress = false
        for rung = Core.LOCKED, ceiling do
            local state = { broken = false }
            if apply(g, rung, state) then
                if state.broken then return nil end
                if rung > hardest then hardest = rung end
                progress = true
                break
            end
        end
        if not progress then return nil end
    end
    return nil
end

return Core
