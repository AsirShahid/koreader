--[[--
D&Diagrams (Dungeons and Diagrams) rules. Port of CrossPlay's DungeonCore. Pure Lua, no KOReader requires.

Rows and columns are 1-based. The five rules the player solves for:
  1. The number beside a row or column is how many walls it holds.
  2. Every dead end holds a monster, and every monster is in a dead end.
  3. Every chest sits in a 3x3 room of floor with exactly one way in.
  4. Corridors are one cell wide: no 2x2 of floor outside a treasure room.
  5. All floor is connected.

A board is a plain table: { index, size, marks[r][c], undo }. marks: UNKNOWN, WALL or FLOOR (FLOOR is a note
to yourself and is never required). One tap cycles a cell Unknown, Wall, Floor, Unknown. A cell holding a
monster or a chest is floor by definition and ignores taps.

Every puzzle has exactly one solution (CrossPlay proved that when it built the bank), so a finished board is
compared with the stored solution. Core.rulesOk is the longhand rule check over the same board; the tests
use it to prove the stored solutions satisfy every rule and that no other arrangement of the same counts does.

puzzles[1] is the tutorial (the adventurer's guide): it is not a level. The campaign is puzzles 2..65,
eight tiers of eight.
]]

local data = require("shelf/items/dungeon/data")

local Core = {
    UNKNOWN = 0, WALL = 1, FLOOR = 2,
    puzzles = data,
    count = #data,
    TUTORIAL = 1,
    FIRST = 2,                         -- first campaign puzzle
    campaign_count = #data - 1,
    UNDO_LIMIT = 100,
}

-- Per-puzzle lookup grids (monster, chest, solution wall), built once on first use.
local info_cache = {}
function Core.info(index)
    local info = info_cache[index]
    if info then return info end
    local p = Core.puzzles[index]
    info = { monster = {}, chest = {}, wall = {}, rows = p.size }
    for r = 1, p.size do
        info.monster[r], info.chest[r], info.wall[r] = {}, {}, {}
    end
    for _i, rc in ipairs(p.monsters) do info.monster[rc[1]][rc[2]] = true end
    for _i, rc in ipairs(p.chests) do info.chest[rc[1]][rc[2]] = true end
    for _i, rc in ipairs(p.walls) do info.wall[rc[1]][rc[2]] = true end
    info_cache[index] = info
    return info
end

--- True for a puzzle the player may open (the campaign, not the tutorial).
function Core.isPlayable(index)
    return type(index) == "number" and index >= Core.FIRST and index <= Core.count and index == math.floor(index)
end

function Core.tier(index) return Core.puzzles[index].tier end

local function blankMarks(n)
    local marks = {}
    for r = 1, n do
        marks[r] = {}
        for c = 1, n do marks[r][c] = Core.UNKNOWN end
    end
    return marks
end

--- A new empty board for puzzle `index` (any puzzle, so the tutorial can be shown).
function Core.new(index)
    if type(index) ~= "number" or index < 1 or index > Core.count then index = Core.FIRST end
    local p = Core.puzzles[index]
    return { index = index, size = p.size, marks = blankMarks(p.size), undo = {} }
end

function Core.puzzle(b) return Core.puzzles[b.index] end

local function inside(b, r, c) return r >= 1 and r <= b.size and c >= 1 and c <= b.size end

function Core.mark(b, r, c)
    if not inside(b, r, c) then return Core.UNKNOWN end
    return b.marks[r][c]
end

function Core.isMonster(b, r, c) return inside(b, r, c) and Core.info(b.index).monster[r][c] == true end
function Core.isChest(b, r, c) return inside(b, r, c) and Core.info(b.index).chest[r][c] == true end

--- Cells as a string of digits, row by row (for undo and for saving).
function Core.encode(b)
    local parts = {}
    for r = 1, b.size do parts[r] = table.concat(b.marks[r]) end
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
            b.marks[r][c] = tonumber(s:sub((r - 1) * n + c, (r - 1) * n + c)) or 0
        end
    end
end

--- One tap, one path: Unknown, Wall, Floor, Unknown. Monsters and chests refuse. Returns true if it changed.
function Core.tap(b, r, c)
    if not inside(b, r, c) then return false end
    if Core.isMonster(b, r, c) or Core.isChest(b, r, c) then return false end
    pushUndo(b)
    local m = b.marks[r][c]
    if m == Core.WALL then b.marks[r][c] = Core.FLOOR
    elseif m == Core.FLOOR then b.marks[r][c] = Core.UNKNOWN
    else b.marks[r][c] = Core.WALL end
    return true
end

--- Takes back the last tap. Returns true if something was undone.
function Core.undo(b)
    local s = table.remove(b.undo)
    if not s then return false end
    setFromString(b, s)
    return true
end

--- Clears every mark (and the undo history). The puzzle stays loaded.
function Core.reset(b)
    b.marks = blankMarks(b.size)
    b.undo = {}
end

function Core.rowWalls(b, r)
    if r < 1 or r > b.size then return 0 end
    local n = 0
    for c = 1, b.size do if b.marks[r][c] == Core.WALL then n = n + 1 end end
    return n
end

function Core.colWalls(b, c)
    if c < 1 or c > b.size then return 0 end
    local n = 0
    for r = 1, b.size do if b.marks[r][c] == Core.WALL then n = n + 1 end end
    return n
end

--- Placed exactly as many walls as the clue asks for. Not "correct": a row can be satisfied and wrong.
function Core.rowSatisfied(b, r) return Core.rowWalls(b, r) == Core.puzzles[b.index].row_clues[r] end
function Core.colSatisfied(b, c) return Core.colWalls(b, c) == Core.puzzles[b.index].col_clues[c] end

--- The walls are exactly the stored solution.
function Core.solved(b)
    local wall = Core.info(b.index).wall
    for r = 1, b.size do
        for c = 1, b.size do
            if (b.marks[r][c] == Core.WALL) ~= (wall[r][c] == true) then return false end
        end
    end
    return true
end

--- Anything at all marked.
function Core.touched(b)
    for r = 1, b.size do
        for c = 1, b.size do
            if b.marks[r][c] ~= Core.UNKNOWN then return true end
        end
    end
    return false
end

function Core.wallCount(b)
    local n = 0
    for r = 1, b.size do n = n + Core.rowWalls(b, r) end
    return n
end

-- Longhand rule check -----------------------------------------------------------------------------------------

local DIRS = { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }

--[[--
Checks a wall layout against the rules. `walls[r][c]` is true for a wall. Returns
{ clues, dead_ends, connected, rooms } as booleans (rooms covers rules 3 and 4: chest rooms and one-wide
corridors). `puzzle` is an entry of Core.puzzles; its stored monsters and chests are used.
]]
function Core.check(puzzle, walls)
    local n = puzzle.size
    local monster, chest = {}, {}
    for r = 1, n do monster[r], chest[r] = {}, {} end
    for _i, rc in ipairs(puzzle.monsters) do monster[rc[1]][rc[2]] = true end
    for _i, rc in ipairs(puzzle.chests) do chest[rc[1]][rc[2]] = true end
    local function wall(r, c) return walls[r] and walls[r][c] == true end
    local function open(r, c) return r >= 1 and r <= n and c >= 1 and c <= n and not wall(r, c) end

    -- 1. counts
    local clues = true
    for r = 1, n do
        local count = 0
        for c = 1, n do if wall(r, c) then count = count + 1 end end
        if count ~= puzzle.row_clues[r] then clues = false end
    end
    for c = 1, n do
        local count = 0
        for r = 1, n do if wall(r, c) then count = count + 1 end end
        if count ~= puzzle.col_clues[c] then clues = false end
    end

    -- 2. dead ends and monsters
    local dead_ends = true
    for r = 1, n do
        for c = 1, n do
            if wall(r, c) then
                if monster[r][c] or chest[r][c] then dead_ends = false end
            else
                local deg = 0
                for _i, d in ipairs(DIRS) do
                    if open(r + d[1], c + d[2]) then deg = deg + 1 end
                end
                if (deg == 1) ~= (monster[r][c] == true) then dead_ends = false end
            end
        end
    end

    -- 5. connected
    local connected = true
    local total, start = 0, nil
    for r = 1, n do
        for c = 1, n do
            if open(r, c) then
                total = total + 1
                start = start or { r, c }
            end
        end
    end
    if total == 0 then
        connected = false
    else
        local seen, stack, reached = { [start[1] * 100 + start[2]] = true }, { start }, 1
        while #stack > 0 do
            local cur = table.remove(stack)
            for _i, d in ipairs(DIRS) do
                local r, c = cur[1] + d[1], cur[2] + d[2]
                if open(r, c) and not seen[r * 100 + c] then
                    seen[r * 100 + c] = true
                    reached = reached + 1
                    stack[#stack + 1] = { r, c }
                end
            end
        end
        connected = reached == total
    end

    -- 3 and 4. every chest in a 3x3 room with one door; no 2x2 floor outside rooms
    local rooms = true
    local claimed = {}
    for cr = 1, n do
        for cc = 1, n do
            if chest[cr][cc] then
                local placed = false
                for tr = cr - 2, cr do
                    for tc = cc - 2, cc do
                        if not placed and tr >= 1 and tc >= 1 and tr + 2 <= n and tc + 2 <= n then
                            local all_floor, chests_inside = true, 0
                            for i = 0, 2 do
                                for j = 0, 2 do
                                    local r, c = tr + i, tc + j
                                    if wall(r, c) or monster[r][c] then all_floor = false end
                                    if chest[r][c] then chests_inside = chests_inside + 1 end
                                end
                            end
                            if all_floor and chests_inside == 1 then
                                local doors = 0
                                for i = 0, 2 do
                                    for j = 0, 2 do
                                        for _k, d in ipairs(DIRS) do
                                            local r, c = tr + i + d[1], tc + j + d[2]
                                            local in_room = r >= tr and r <= tr + 2 and c >= tc and c <= tc + 2
                                            if not in_room and open(r, c) then doors = doors + 1 end
                                        end
                                    end
                                end
                                if doors == 1 then
                                    for i = 0, 2 do
                                        for j = 0, 2 do
                                            local key = (tr + i) * 100 + tc + j
                                            if claimed[key] then rooms = false end
                                            claimed[key] = true
                                        end
                                    end
                                    placed = true
                                end
                            end
                        end
                    end
                end
                if not placed then rooms = false end
            end
        end
    end
    for r = 1, n - 1 do
        for c = 1, n - 1 do
            if open(r, c) and open(r, c + 1) and open(r + 1, c) and open(r + 1, c + 1) then
                if not (claimed[r * 100 + c] and claimed[r * 100 + c + 1] and claimed[(r + 1) * 100 + c]
                    and claimed[(r + 1) * 100 + c + 1]) then
                    rooms = false
                end
            end
        end
    end
    return { clues = clues, dead_ends = dead_ends, connected = connected, rooms = rooms }
end

--- Wall layout of a board (unknown and floor marks count as floor).
function Core.wallsOf(b)
    local walls = {}
    for r = 1, b.size do
        walls[r] = {}
        for c = 1, b.size do walls[r][c] = b.marks[r][c] == Core.WALL end
    end
    return walls
end

--- Do the board's walls satisfy all five rules?
function Core.rulesOk(b)
    local res = Core.check(Core.puzzles[b.index], Core.wallsOf(b))
    return res.clues and res.dead_ends and res.connected and res.rooms, res
end

--- The tutorial board as guide page `page` shows it (see guide.lua). Marks on monsters and chests are dropped.
function Core.guideBoard(page)
    local guide = require("shelf/items/dungeon/guide")
    local b = Core.new(Core.TUTORIAL)
    local rows = guide[page] and guide[page].rows
    if not rows then return b end
    for r = 1, b.size do
        for c = 1, b.size do
            local ch = rows[r]:sub(c, c)
            if ch == "#" then b.marks[r][c] = Core.WALL elseif ch == "o" then b.marks[r][c] = Core.FLOOR end
            if Core.isMonster(b, r, c) or Core.isChest(b, r, c) then b.marks[r][c] = Core.UNKNOWN end
        end
    end
    return b
end

-- Saving ----------------------------------------------------------------------------------------------------------

function Core.snapshot(b)
    local undo = {}
    for i = math.max(1, #b.undo - 39), #b.undo do undo[#undo + 1] = b.undo[i] end
    return { index = b.index, marks = Core.encode(b), undo = undo }
end

--[[--
Rebuilds a board from a snapshot, treated as input rather than truth: marks on a monster or a chest are
dropped, unknown values become Unknown. Returns nil for a snapshot naming a puzzle that is not playable.
]]
function Core.restore(snap)
    if type(snap) ~= "table" or not Core.isPlayable(snap.index) then return nil end
    local b = Core.new(snap.index)
    local n = b.size
    local s = type(snap.marks) == "string" and snap.marks or ""
    for r = 1, n do
        for c = 1, n do
            local v = tonumber(s:sub((r - 1) * n + c, (r - 1) * n + c)) or 0
            if v ~= Core.WALL and v ~= Core.FLOOR then v = Core.UNKNOWN end
            if Core.isMonster(b, r, c) or Core.isChest(b, r, c) then v = Core.UNKNOWN end
            b.marks[r][c] = v
        end
    end
    if type(snap.undo) == "table" then
        for _i, u in ipairs(snap.undo) do
            if type(u) == "string" and #u == n * n then b.undo[#b.undo + 1] = u end
        end
    end
    return b
end

-- Progress: a set of solved puzzle indices, campaign only (the tutorial is never counted). ---------------------

function Core.solvedCount(solved)
    local n = 0
    for index in pairs(solved) do
        if Core.isPlayable(index) then n = n + 1 end
    end
    return n
end

--- The first unsolved campaign dungeon, or the last when every one is solved.
function Core.nextUnsolved(solved)
    for i = Core.FIRST, Core.count do
        if not solved[i] then return i end
    end
    return Core.count
end

-- The bestiary --------------------------------------------------------------------------------------------------

Core.MONSTER_KINDS = 8

--- Which of the eight monster pictures a dungeon uses: FNV-1a of its name, as in the C++ version.
function Core.monsterKind(index)
    local bit = require("bit")
    local p = Core.puzzles[index] or Core.puzzles[1]
    local hash = 2166136261
    for i = 1, #p.name do
        hash = bit.bxor(hash, p.name:byte(i)) % 4294967296
        -- hash * 16777619 mod 2^32, with 16777619 = 2^24 + 403 (kept exact in a double)
        hash = (bit.lshift(hash, 24) % 4294967296 + hash * 403) % 4294967296
    end
    return hash % Core.MONSTER_KINDS + 1
end

return Core
