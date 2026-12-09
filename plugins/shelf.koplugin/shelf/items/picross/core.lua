--[[--
Picross (nonogram) rules. Port of CrossPlay's PicrossCore. Pure Lua: no KOReader requires.

Rows and columns are 1-based. A board is a plain table:

    b.index      puzzle number (1..Core.count)
    b.size       grid size (5, 8, 9 or 10)
    b.cells[r][c] one of Core.BLANK, FILLED, CROSSED, MISTAKE
    b.mistakes   wrong fills so far
    b.rules      "punish" (a wrong fill locks in as a mistake) or "free" (a wrong fill is a plain cross)
    b.undo       stack of earlier states, newest last (see Core.undo)

The player's two actions: fill (a commit, a wrong fill is a mistake) and mark (a free note that a cell is
empty). A filled cell is therefore always a correct one, so a line is finished exactly when every solid
cell in it is filled, and the puzzle is won when every solid cell is filled. Every puzzle in the bank has
exactly one solution, so no solver is needed at play time.
]]

local bit = require("bit")
local data = require("shelf/items/picross/data")

local Core = {
    BLANK = 0, FILLED = 1, CROSSED = 2, MISTAKE = 3,
    puzzles = data.puzzles,
    count = #data.puzzles,
    max_size = data.max_size,
    UNDO_LIMIT = 60,
}

--- Run lengths of the set bits of `bits`, bit 0 first, over `size` cells. A line with no set bits gives {}.
function Core.lineRuns(bits, size)
    local out, run = {}, 0
    for i = 0, size - 1 do
        if bit.band(bits, bit.lshift(1, i)) ~= 0 then
            run = run + 1
        elseif run > 0 then
            out[#out + 1] = run
            run = 0
        end
    end
    if run > 0 then out[#out + 1] = run end
    return out
end

--- Sizes present in the bank in order, with each size's first index and length (the bank is size-sorted).
function Core.groups()
    local groups = {}
    for i, p in ipairs(Core.puzzles) do
        local g = groups[#groups]
        if not g or g.size ~= p.size then
            g = { size = p.size, first = i, len = 0 }
            groups[#groups + 1] = g
        end
        g.len = g.len + 1
    end
    return groups
end

function Core.isPlayable(index)
    return type(index) == "number" and index >= 1 and index <= Core.count and index == math.floor(index)
end

local function blankCells(n)
    local cells = {}
    for r = 1, n do
        cells[r] = {}
        for c = 1, n do cells[r][c] = Core.BLANK end
    end
    return cells
end

--- A new board for puzzle `index` (out of range gives puzzle 1).
function Core.new(index, rules)
    if not Core.isPlayable(index) then index = 1 end
    local p = Core.puzzles[index]
    return { index = index, size = p.size, cells = blankCells(p.size), mistakes = 0, rules = rules or "punish", undo = {} }
end

function Core.puzzle(b) return Core.puzzles[b.index] end

local function inside(b, r, c)
    return r >= 1 and r <= b.size and c >= 1 and c <= b.size
end

--- Is (r, c) filled in the finished picture?
function Core.solid(b, r, c)
    if not inside(b, r, c) then return false end
    return bit.band(Core.puzzles[b.index].rows[r], bit.lshift(1, c - 1)) ~= 0
end

function Core.cell(b, r, c)
    if not inside(b, r, c) then return Core.BLANK end
    return b.cells[r][c]
end

--- Clues derived from the picture: rowClues(b, r) and colClues(b, c) give a list of run lengths ({} for an empty line).
function Core.rowClues(b, r)
    if r < 1 or r > b.size then return {} end
    return Core.lineRuns(Core.puzzles[b.index].rows[r], b.size)
end

function Core.colClues(b, c)
    if c < 1 or c > b.size then return {} end
    local bits = 0
    for r = 1, b.size do
        if Core.solid(b, r, c) then bits = bit.bor(bits, bit.lshift(1, r - 1)) end
    end
    return Core.lineRuns(bits, b.size)
end

local function count(b, line, index, fn)
    local n = 0
    for i = 1, b.size do
        local r, c
        if line == "row" then r, c = index, i else r, c = i, index end
        if fn(b, r, c) then n = n + 1 end
    end
    return n
end

local function isFilled(b, r, c) return b.cells[r][c] == Core.FILLED end

--- A line is satisfied when every solid cell in it is filled (a filled cell is always correct, so this is honest).
function Core.rowSatisfied(b, r)
    if r < 1 or r > b.size then return false end
    return count(b, "row", r, isFilled) == count(b, "row", r, Core.solid)
end

function Core.colSatisfied(b, c)
    if c < 1 or c > b.size then return false end
    return count(b, "col", c, isFilled) == count(b, "col", c, Core.solid)
end

-- Cross every blank cell of every satisfied line. Only ever writes CROSSED, so it cannot make a mistake.
local function autoMark(b)
    local n = b.size
    for r = 1, n do
        if Core.rowSatisfied(b, r) then
            for c = 1, n do
                if b.cells[r][c] == Core.BLANK then b.cells[r][c] = Core.CROSSED end
            end
        end
    end
    for c = 1, n do
        if Core.colSatisfied(b, c) then
            for r = 1, n do
                if b.cells[r][c] == Core.BLANK then b.cells[r][c] = Core.CROSSED end
            end
        end
    end
end

--- Cells as a string of digits, row by row (for undo and for saving).
function Core.encode(b)
    local parts = {}
    for r = 1, b.size do parts[r] = table.concat(b.cells[r]) end
    return table.concat(parts)
end

local function pushUndo(b)
    b.undo[#b.undo + 1] = Core.encode(b)
    if #b.undo > Core.UNDO_LIMIT then table.remove(b.undo, 1) end
end

local function setFromString(b, s)
    local n = b.size
    for r = 1, n do
        for c = 1, n do
            b.cells[r][c] = tonumber(s:sub((r - 1) * n + c, (r - 1) * n + c)) or 0
        end
    end
end

--[[--
Fill: Blank or Crossed becomes Filled when the cell is solid; a wrong fill is a Mistake (locked and counted),
or under rules "free" a plain Crossed. A Filled cell toggles back to Blank. A Mistake refuses.
A fill that lands also crosses the rest of every finished line. Returns true if the board changed.
]]
function Core.fill(b, r, c)
    if not inside(b, r, c) then return false end
    local cur = b.cells[r][c]
    if cur == Core.MISTAKE then return false end
    pushUndo(b)
    if cur == Core.FILLED then
        b.cells[r][c] = Core.BLANK
        return true
    end
    if Core.solid(b, r, c) then
        b.cells[r][c] = Core.FILLED
        autoMark(b)
        return true
    end
    if b.rules == "free" then
        b.cells[r][c] = Core.CROSSED
        return true
    end
    b.cells[r][c] = Core.MISTAKE
    b.mistakes = b.mistakes + 1
    return true
end

--- Mark: toggles Blank and Crossed. Never a mistake. Refuses Filled and Mistake cells.
function Core.mark(b, r, c)
    if not inside(b, r, c) then return false end
    local cur = b.cells[r][c]
    if cur == Core.FILLED or cur == Core.MISTAKE then return false end
    pushUndo(b)
    b.cells[r][c] = cur == Core.CROSSED and Core.BLANK or Core.CROSSED
    return true
end

--- Takes back the last fill or mark. A mistake that was already counted stays counted (undo is not a way
--- to hide a wrong fill), so the count never goes down. Returns true if something was undone.
function Core.undo(b)
    local s = table.remove(b.undo)
    if not s then return false end
    setFromString(b, s)
    return true
end

--- Every solid cell is filled.
function Core.solved(b)
    for r = 1, b.size do
        for c = 1, b.size do
            if Core.solid(b, r, c) and b.cells[r][c] ~= Core.FILLED then return false end
        end
    end
    return true
end

--- Anything marked or any mistake made: worth resuming rather than starting fresh.
function Core.touched(b)
    if b.mistakes > 0 then return true end
    for r = 1, b.size do
        for c = 1, b.size do
            if b.cells[r][c] ~= Core.BLANK then return true end
        end
    end
    return false
end

--- Clears every mark, the mistake count and the undo history. The puzzle stays loaded.
function Core.reset(b)
    b.cells = blankCells(b.size)
    b.mistakes = 0
    b.undo = {}
end

--- Saved form of a board: plain data.
function Core.snapshot(b)
    local undo = {}
    local first = math.max(1, #b.undo - 29)       -- keep the last 30 steps on disk
    for i = first, #b.undo do undo[#undo + 1] = b.undo[i] end
    return { index = b.index, cells = Core.encode(b), mistakes = b.mistakes, undo = undo }
end

--[[--
Rebuilds a board from a snapshot. The save is treated as input, not truth: a Filled cell must sit on a
solid cell and a Mistake on an empty one, anything else becomes Blank; the mistake count is never below
the number of Mistake cells. Returns nil for a snapshot that names no puzzle.
]]
function Core.restore(snap, rules)
    if type(snap) ~= "table" or not Core.isPlayable(snap.index) then return nil end
    local b = Core.new(snap.index, rules)
    local n = b.size
    local s = type(snap.cells) == "string" and snap.cells or ""
    local locked = 0
    for r = 1, n do
        for c = 1, n do
            local v = tonumber(s:sub((r - 1) * n + c, (r - 1) * n + c)) or 0
            if v == Core.FILLED and not Core.solid(b, r, c) then v = Core.BLANK end
            if v == Core.MISTAKE and Core.solid(b, r, c) then v = Core.BLANK end
            if v < 0 or v > Core.MISTAKE or v ~= math.floor(v) then v = Core.BLANK end
            if v == Core.MISTAKE then locked = locked + 1 end
            b.cells[r][c] = v
        end
    end
    local m = tonumber(snap.mistakes) or 0
    b.mistakes = math.max(m, locked)
    if type(snap.undo) == "table" then
        for _i, u in ipairs(snap.undo) do
            if type(u) == "string" and #u == n * n then b.undo[#b.undo + 1] = u end
        end
    end
    return b
end

-- Progress: a set of solved puzzle indices {[index] = true}. ------------------------------------------------

function Core.solvedCount(solved)
    local n = 0
    for index in pairs(solved) do
        if Core.isPlayable(index) then n = n + 1 end
    end
    return n
end

--- The first unsolved puzzle, or the last when every one is solved.
function Core.nextUnsolved(solved)
    for i = 1, Core.count do
        if not solved[i] then return i end
    end
    return Core.count
end

--- The first unsolved puzzle of `size`, or nil when that size is finished.
function Core.nextUnsolvedAtSize(solved, size)
    for i = 1, Core.count do
        if Core.puzzles[i].size == size and not solved[i] then return i end
    end
    return nil
end

return Core
