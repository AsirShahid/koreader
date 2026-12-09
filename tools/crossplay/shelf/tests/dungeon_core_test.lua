-- Pure-logic tests for D&Diagrams. Run with KOReader's LuaJIT:
--   tools/crossplay/shelf/run_core_test.sh tools/crossplay/shelf/tests/dungeon_core_test.lua
-- Ports CrossPlay's host-tests/dungeon (bank validity under the five rules, tap cycle, satisfied counts,
-- restore, guide, progress, tutorial is not a level).
local Core = require("shelf/items/dungeon/core")
local Guide = require("shelf/items/dungeon/guide")
local Art = require("shelf/items/dungeon/art")
local T = require("testlib")

local function chk(cond, name)
    if cond then
        T.passed = T.passed + 1
    else
        T.failed = T.failed + 1
        print("FAIL " .. name)
    end
end
local function section(name) print("--- " .. name) end

local function playSolution(b)
    local info = Core.info(b.index)
    for r = 1, b.size do
        for c = 1, b.size do
            if info.wall[r][c] and b.marks[r][c] ~= Core.WALL then
                -- a cell is Unknown -> Wall on one tap; cycle until it is a wall
                while b.marks[r][c] ~= Core.WALL do Core.tap(b, r, c) end
            end
        end
    end
end

-- Bank ----------------------------------------------------------------------------------------------------------
section("bank")
T.eq(Core.count, 65, "65 puzzles: the tutorial and 64 dungeons")
T.eq(Core.campaign_count, 64, "campaign is 64 dungeons")
T.eq(Core.puzzles[1].tier, 0, "puzzle 1 is the tutorial (tier 0)")
T.eq(Core.puzzles[1].size, 6, "the tutorial is 6x6")
T.eq(Core.puzzles[1].name, "ADVENTURER'S GUIDE", "tutorial name")
T.eq(Core.puzzles[2].name, "BRIGHTLEAF IRON MINE", "first dungeon name")
T.eq(Core.puzzles[65].name, "THE TRUE MAZE OF THE MINOTAUR", "last dungeon name")
local longest = 0
local tiers = {}
for i, p in ipairs(Core.puzzles) do
    longest = math.max(longest, #p.name)
    if i >= Core.FIRST then
        chk(p.tier >= 1 and p.tier <= 8, p.name .. " tier 1..8")
        tiers[p.tier] = (tiers[p.tier] or 0) + 1
        chk(p.tier == math.floor((i - Core.FIRST) / 8) + 1, p.name .. " sits in its tier of eight")
    end
    chk(p.size == 6 or p.size == 8, p.name .. " size 6 or 8")
    chk(p.name ~= "" and not p.name:find("[^\32-\126]"), "name is printable")
    chk(#p.row_clues == p.size and #p.col_clues == p.size, p.name .. " clue counts match size")
end
T.eq(longest, 33, "longest name is 33 characters (kMaxNameLen)")
for t = 1, 8 do T.eq(tiers[t], 8, "tier " .. t .. " has eight dungeons") end

for i, p in ipairs(Core.puzzles) do
    local n = p.size
    local info = Core.info(i)
    -- everything sits inside the grid; monsters and chests are not walls; counts line up
    for _k, rc in ipairs(p.walls) do chk(rc[1] >= 1 and rc[1] <= n and rc[2] >= 1 and rc[2] <= n, p.name .. " wall inside the grid") end
    for _k, rc in ipairs(p.monsters) do
        chk(rc[1] >= 1 and rc[1] <= n and rc[2] >= 1 and rc[2] <= n, p.name .. " monster inside the grid")
        chk(not info.wall[rc[1]][rc[2]], p.name .. " monster is not in a wall")
    end
    for _k, rc in ipairs(p.chests) do
        chk(rc[1] >= 1 and rc[1] <= n and rc[2] >= 1 and rc[2] <= n, p.name .. " chest inside the grid")
        chk(not info.wall[rc[1]][rc[2]], p.name .. " chest is not in a wall")
    end
    chk(#p.chests + #p.monsters >= 1, p.name .. " has a chest or a monster")
    -- the stored solution satisfies the clues and all five rules
    local b = Core.new(i)
    playSolution(b)
    local ok, res = Core.rulesOk(b)
    chk(res.clues, p.name .. ": row and column clues match the stored solution")
    chk(res.dead_ends, p.name .. ": dead ends and monsters correspond")
    chk(res.connected, p.name .. ": all floor is connected")
    chk(res.rooms, p.name .. ": treasure rooms are legal and corridors are one wide")
    chk(ok and Core.solved(b), p.name .. ": solution is solved and passes the rules")
end

-- Uniqueness: any other layout with the same clues must break a rule. Moving two walls to the other diagonal
-- of their rectangle keeps every row and column count, so the rule checker alone has to reject it.
section("no near-miss passes the rules")
local near = 0
for i, p in ipairs(Core.puzzles) do
    local n = p.size
    local info = Core.info(i)
    local function free(r, c) return not info.monster[r][c] and not info.chest[r][c] end
    for r1 = 1, n do
        for c1 = 1, n do
            if info.wall[r1][c1] then
                for r2 = r1 + 1, n do
                    for c2 = 1, n do
                        if c2 ~= c1 and info.wall[r2][c2] and not info.wall[r1][c2] and not info.wall[r2][c1]
                            and free(r1, c2) and free(r2, c1) then
                            local walls = Core.wallsOf(Core.new(i))
                            for _k, rc in ipairs(p.walls) do walls[rc[1]][rc[2]] = true end
                            walls[r1][c1], walls[r2][c2], walls[r1][c2], walls[r2][c1] = false, false, true, true
                            local res = Core.check(p, walls)
                            near = near + 1
                            chk(not (res.clues and res.dead_ends and res.connected and res.rooms),
                                p.name .. ": swapping walls " .. r1 .. "," .. c1 .. " and " .. r2 .. "," .. c2 .. " must break a rule")
                        end
                    end
                end
            end
        end
    end
end
T.ok(near > 500, "checked " .. near .. " near-miss layouts")

section("rule checker catches each rule")
do
    local p = Core.puzzles[2]
    local b = Core.new(2)
    playSolution(b)
    -- remove one wall: counts break
    local w = Core.wallsOf(b)
    local rc = p.walls[1]
    w[rc[1]][rc[2]] = false
    T.ok(not Core.check(p, w).clues, "a missing wall breaks the clue counts")
    -- a wall on a monster
    w = Core.wallsOf(b)
    local m = p.monsters[1]
    w[m[1]][m[2]] = true
    T.ok(not Core.check(p, w).dead_ends, "a wall on a monster breaks the dead-end rule")
    -- an empty board: floor everywhere, 2x2 floor blocks, no walls
    w = Core.wallsOf(Core.new(2))
    local res = Core.check(p, w)
    T.ok(not res.rooms and not res.clues and not res.dead_ends, "an empty board breaks counts, dead ends and corridor rules")
    T.ok(res.connected, "an empty board is connected")
    -- all walls: nothing connected
    w = Core.wallsOf(Core.new(2))
    for r = 1, 8 do for c = 1, 8 do w[r][c] = true end end
    T.ok(not Core.check(p, w).connected, "no floor at all is not a dungeon")
    -- split the floor: wall off a column in the solved board where possible
    local split = Core.wallsOf(b)
    for r = 1, 8 do split[r][4] = true end
    T.ok(not Core.check(p, split).connected or not Core.check(p, split).clues, "a wall across the map breaks the rules")
end

-- Tap cycle -----------------------------------------------------------------------------------------------------
section("tap cycle")
local b = Core.new(2)
local fr, fc
for r = 1, b.size do
    for c = 1, b.size do
        if not fr and not Core.isMonster(b, r, c) and not Core.isChest(b, r, c) then fr, fc = r, c end
    end
end
T.eq(Core.mark(b, fr, fc), Core.UNKNOWN, "starts unknown")
Core.tap(b, fr, fc)
T.eq(Core.mark(b, fr, fc), Core.WALL, "first tap is a wall")
Core.tap(b, fr, fc)
T.eq(Core.mark(b, fr, fc), Core.FLOOR, "second tap is floor")
Core.tap(b, fr, fc)
T.eq(Core.mark(b, fr, fc), Core.UNKNOWN, "third tap clears")
T.ok(not Core.touched(b), "cleared board is untouched")
T.ok(not Core.tap(b, 0, 1) and not Core.tap(b, 1, 0) and not Core.tap(b, 9, 1) and not Core.tap(b, 1, 9), "out of range taps do nothing")
T.ok(not Core.touched(b), "still untouched")

section("monsters and chests refuse taps")
for i = 1, Core.count do
    local bb = Core.new(i)
    for r = 1, bb.size do
        for c = 1, bb.size do
            if Core.isMonster(bb, r, c) or Core.isChest(bb, r, c) then
                chk(not Core.tap(bb, r, c), "fixed cell refuses a tap")
                chk(Core.mark(bb, r, c) == Core.UNKNOWN, "fixed cell stays unknown")
            end
        end
    end
    chk(not Core.touched(bb), "fixed cells never make the board touched")
end

-- Play every puzzle ---------------------------------------------------------------------------------------------
section("play every puzzle")
for i = 1, Core.count do
    local p = Core.puzzles[i]
    local bb = Core.new(i)
    chk(not Core.solved(bb), p.name .. " is not solved when empty")
    playSolution(bb)
    chk(Core.solved(bb), p.name .. " is solved by its solution")
    for r = 1, bb.size do
        chk(Core.rowSatisfied(bb, r) and Core.rowWalls(bb, r) == p.row_clues[r], p.name .. " row " .. r .. " satisfied")
    end
    for c = 1, bb.size do
        chk(Core.colSatisfied(bb, c) and Core.colWalls(bb, c) == p.col_clues[c], p.name .. " col " .. c .. " satisfied")
    end
    -- take one wall away: no longer solved
    local rc = p.walls[#p.walls]
    Core.tap(bb, rc[1], rc[2])       -- wall -> floor note
    chk(not Core.solved(bb), p.name .. " breaks when a wall becomes a floor note")
    chk(not Core.rowSatisfied(bb, rc[1]), p.name .. " the row clue is no longer met")
    Core.tap(bb, rc[1], rc[2])       -- floor -> unknown
    Core.tap(bb, rc[1], rc[2])       -- unknown -> wall
    chk(Core.solved(bb), p.name .. " solved again")
    -- floor notes everywhere else do not matter
    for r = 1, bb.size do
        for c = 1, bb.size do
            if bb.marks[r][c] == Core.UNKNOWN and not Core.isMonster(bb, r, c) and not Core.isChest(bb, r, c) then
                Core.tap(bb, r, c)
                Core.tap(bb, r, c)
            end
        end
    end
    chk(Core.solved(bb), p.name .. " floor notes do not matter")
    Core.reset(bb)
    chk(not Core.solved(bb) and not Core.touched(bb), p.name .. " reset clears")
end

section("satisfied means exactly")
for i = 1, Core.count do
    local p = Core.puzzles[i]
    local bb = Core.new(i)
    for r = 1, bb.size do
        Core.reset(bb)
        local placed = 0
        for c = 1, bb.size do
            if not Core.isMonster(bb, r, c) and not Core.isChest(bb, r, c) then
                Core.tap(bb, r, c)
                placed = placed + 1
                chk(Core.rowWalls(bb, r) == placed, "row count follows the walls placed")
                chk(Core.rowSatisfied(bb, r) == (placed == p.row_clues[r]), "row satisfied only at exactly the clue")
            end
        end
    end
    for c = 1, bb.size do
        Core.reset(bb)
        local placed = 0
        for r = 1, bb.size do
            if not Core.isMonster(bb, r, c) and not Core.isChest(bb, r, c) then
                Core.tap(bb, r, c)
                placed = placed + 1
                chk(Core.colSatisfied(bb, c) == (placed == p.col_clues[c]), "col satisfied only at exactly the clue")
            end
        end
    end
end

-- Undo ----------------------------------------------------------------------------------------------------------
section("undo")
b = Core.new(3)
T.ok(not Core.undo(b), "nothing to undo on a new board")
local free_cells = {}
for r = 1, b.size do for c = 1, b.size do
    if not Core.isMonster(b, r, c) and not Core.isChest(b, r, c) then free_cells[#free_cells + 1] = { r, c } end
end end
Core.tap(b, free_cells[1][1], free_cells[1][2])
Core.tap(b, free_cells[1][1], free_cells[1][2])
Core.tap(b, free_cells[2][1], free_cells[2][2])
T.eq(#b.undo, 3, "three taps recorded")
Core.undo(b)
T.eq(Core.mark(b, free_cells[2][1], free_cells[2][2]), Core.UNKNOWN, "undo takes back the last tap")
T.eq(Core.mark(b, free_cells[1][1], free_cells[1][2]), Core.FLOOR, "the earlier taps stay")
Core.undo(b)
T.eq(Core.mark(b, free_cells[1][1], free_cells[1][2]), Core.WALL, "undo steps back through the cycle")
Core.undo(b)
T.ok(not Core.touched(b), "undo back to the start")
b = Core.new(3)
for _i = 1, Core.UNDO_LIMIT + 30 do Core.tap(b, free_cells[1][1], free_cells[1][2]) end
T.ok(#b.undo <= Core.UNDO_LIMIT, "undo history is capped")
-- A refused tap records nothing.
b = Core.new(3)
for r = 1, b.size do for c = 1, b.size do if Core.isMonster(b, r, c) then Core.tap(b, r, c) end end end
T.eq(#b.undo, 0, "refused taps are not recorded")

-- Snapshot and restore ------------------------------------------------------------------------------------------
section("snapshot and restore")
for i = Core.FIRST, Core.count do
    local bb = Core.new(i)
    local seen = 0
    for r = 1, bb.size do
        for c = 1, bb.size do
            if not Core.isMonster(bb, r, c) and not Core.isChest(bb, r, c) then
                seen = seen + 1
                if seen % 3 == 0 then Core.tap(bb, r, c)
                elseif seen % 5 == 0 then Core.tap(bb, r, c); Core.tap(bb, r, c) end
            end
        end
    end
    local copy = Core.restore(Core.snapshot(bb))
    chk(copy and copy.index == bb.index, "restore keeps the index")
    chk(Core.encode(copy) == Core.encode(bb), "restore keeps every mark")
    chk(#copy.undo == math.min(#bb.undo, 40), "restore keeps recent undo history")
end
for i = Core.FIRST, Core.count do
    local everything = string.rep("1", 64)
    local bb = Core.restore({ index = i, marks = everything })
    for r = 1, bb.size do
        for c = 1, bb.size do
            if Core.isMonster(bb, r, c) or Core.isChest(bb, r, c) then
                chk(bb.marks[r][c] == Core.UNKNOWN, "restore strips marks off monsters and chests")
            end
        end
    end
end
T.eq(Core.restore({ index = 1, marks = "" }), nil, "the tutorial cannot be restored as a level")
T.eq(Core.restore({ index = 0 }), nil, "index 0 refused")
T.eq(Core.restore({ index = 66 }), nil, "index past the bank refused")
T.eq(Core.restore("junk"), nil, "junk refused")
T.ok(Core.restore({ index = 65, marks = 5 }) ~= nil, "odd mark field tolerated")
local odd = Core.restore({ index = 2, marks = "9x7" .. string.rep("0", 61) })
T.eq(odd.marks[1][1], Core.UNKNOWN, "unknown value becomes unknown")

-- Guide ---------------------------------------------------------------------------------------------------------
section("guide")
local tut = Core.puzzles[1]
local guideBoard = Core.guideBoard
T.eq(#Guide, 8, "eight guide pages")
local info = Core.info(1)
local previous
for page = 1, #Guide do
    chk(type(Guide[page].title) == "string" and type(Guide[page].body) == "string", "guide page " .. page .. " has text")
    chk(not Guide[page].body:find("\xE2\x80\x94") and not Guide[page].title:find("\xE2\x80\x94"), "no em dashes on page " .. page)
    chk(#Guide[page].rows == 6, "page " .. page .. " has six rows")
    local gb = guideBoard(page)
    for r = 1, 6 do
        chk(#Guide[page].rows[r] == 6, "page " .. page .. " row " .. r .. " is six wide")
        for c = 1, 6 do
            if gb.marks[r][c] == Core.WALL then
                chk(info.wall[r][c] == true, "guide page " .. page .. " wall at " .. r .. "," .. c .. " is a wall of the answer")
            end
            if previous and previous.marks[r][c] == Core.WALL then
                chk(gb.marks[r][c] == Core.WALL, "guide never takes a wall away (page " .. page .. ")")
            end
        end
    end
    previous = gb
end
T.ok(Core.solved(guideBoard(#Guide)), "the last guide page is the solution")
T.ok(not Core.touched(guideBoard(1)), "the guide opens on an empty board")

-- Progress and tutorial -----------------------------------------------------------------------------------------
section("progress")
local solved = {}
T.eq(Core.solvedCount(solved), 0, "nothing solved")
T.eq(Core.nextUnsolved(solved), 2, "first campaign dungeon is next")
for i = Core.FIRST, Core.count do
    solved[i] = true
    T.eq(Core.solvedCount(solved), i - 1, "solved count after " .. i)
end
T.eq(Core.solvedCount(solved), 64, "all 64 solved")
T.eq(Core.nextUnsolved(solved), 65, "all done points at the last dungeon")
solved[10] = nil
T.eq(Core.nextUnsolved(solved), 10, "the one gap is next")
T.eq(Core.solvedCount({ [1] = true, [0] = true, [66] = true }), 0, "tutorial and out-of-range are never counted")
T.eq(Core.nextUnsolved({ [1] = true }), 2, "a stray tutorial bit never skips dungeon 1")

section("tutorial is not a level")
T.ok(not Core.isPlayable(1), "tutorial is not playable")
T.ok(Core.isPlayable(2) and Core.isPlayable(65), "campaign ends are playable")
T.ok(not Core.isPlayable(66) and not Core.isPlayable(0) and not Core.isPlayable(-1), "out of range is not playable")
T.ok(not Core.isPlayable(2.5), "fractions are not playable")

-- Art and bestiary ---------------------------------------------------------------------------------------------
section("art")
T.eq(#Art.monsters, 8, "eight monster pictures")
T.eq(#Art.chest, 36, "chest is 36 rows")
for k, rows in ipairs(Art.monsters) do
    T.eq(#rows, 36, "monster " .. k .. " is 36 rows")
    local ink = 0
    for _i, row in ipairs(rows) do
        chk(#row == 36, "monster row width")
        for _j in row:gmatch("#") do ink = ink + 1 end
    end
    T.ok(ink > 100, "monster " .. k .. " has ink (" .. ink .. ")")
end
-- FNV-1a kinds, checked against a reference implementation (Python) over the whole bank.
local want = "6,1,4,3,6,2,4,5,3,8,1,2,2,8,6,6,6,1,6,5,1,3,3,4,5,8,7,8,4,1,6,2,1,6,7,4,2,2,8,3,2,5,6,5,4,8,6,5,4,5,8,5,2,8,7,1,8,7,5,1,8,6,3,5,5"
local got = {}
for i = 1, Core.count do got[i] = Core.monsterKind(i) end
T.eq(table.concat(got, ","), want, "monster kind per dungeon matches the FNV-1a reference")
local used = {}
for i = Core.FIRST, Core.count do used[Core.monsterKind(i)] = (used[Core.monsterKind(i)] or 0) + 1 end
local least = 99
for k = 1, 8 do least = math.min(least, used[k] or 0) end
T.ok(least >= 4, "every creature gets at least four dungeons")

T.done()
