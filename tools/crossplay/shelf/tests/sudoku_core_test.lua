-- Pure-logic tests for Sudoku (rules, solver, generator, game). Reference vectors come from the C++
-- generator via tools/crossplay/shelf/gen/sudoku/make_vectors.sh.
--   tools/crossplay/shelf/run_core_test.sh tools/crossplay/shelf/tests/sudoku_core_test.lua
local Core = require("shelf/items/sudoku/core")
local Game = require("shelf/items/sudoku/game")
local Vectors = require("sudoku_vectors")
local T = require("testlib")

local function toList(s)
    local t = {}
    for i = 1, 81 do t[i] = tonumber(s:sub(i, i)) end
    return t
end
local function toString(t)
    local s = {}
    for i = 1, 81 do s[i] = tostring(t[i]) end
    return table.concat(s)
end

-- Independent brute-force solution counter: first empty cell, try every digit that fits. No techniques.
local function bruteFits(value, cell, digit)
    for other = 1, 81 do
        if Core.arePeers(cell, other) and value[other] == digit then return false end
    end
    return true
end
local function countSolutions(value, limit)
    local cell
    for i = 1, 81 do if value[i] == 0 then cell = i break end end
    if not cell then return 1 end
    local found = 0
    for digit = 1, 9 do
        if bruteFits(value, cell, digit) then
            value[cell] = digit
            found = found + countSolutions(value, limit - found)
            value[cell] = 0
            if found >= limit then break end
        end
    end
    return found
end
local function solutionCount(given, limit)
    local copy = {}
    for i = 1, 81 do copy[i] = given[i] end
    return countSolutions(copy, limit)
end
local function isCompleteAndLegal(v)
    for unit = 1, 27 do
        local seen = {}
        for slot = 1, 9 do
            local d = v[Core.UNIT[unit][slot]]
            if d < 1 or d > 9 or seen[d] then return false end
            seen[d] = true
        end
    end
    return true
end

-- Unit indexing: every cell sits in exactly three units, each unit holds nine distinct cells.
local seen = {}
for cell = 1, 81 do seen[cell] = 0 end
for unit = 1, 27 do
    local inUnit = {}
    for slot = 1, 9 do
        local cell = Core.UNIT[unit][slot]
        T.ok(not inUnit[cell], "unit " .. unit .. " has distinct cells")
        inUnit[cell] = true
        seen[cell] = seen[cell] + 1
    end
end
local threes = true
for cell = 1, 81 do if seen[cell] ~= 3 then threes = false end end
T.ok(threes, "every cell is in exactly three units")
for cell = 1, 81 do T.eq(#Core.PEERS[cell], 20, "cell " .. cell .. " has 20 peers") end

-- Level and ceiling maps agree.
for level = 0, 3 do
    T.eq(Core.levelOf(Core.ceilingFor(level)), level, "levelOf(ceilingFor(" .. level .. "))")
end
for t = 0, 10 do
    T.ok(Core.ceilingFor(Core.levelOf(t)) >= t, "ceiling of the level of technique " .. t .. " is not below it")
end
T.eq(Core.levelOf(Core.NAKED_SINGLE), Core.EASY, "naked single is easy")
T.eq(Core.levelOf(Core.LOCKED), Core.MEDIUM, "locked candidates are medium")
T.eq(Core.levelOf(Core.HIDDEN_PAIR), Core.HARD, "hidden pair is hard")
T.eq(Core.levelOf(Core.SWORDFISH), Core.EXPERT, "swordfish is expert")
T.eq(Core.TECHNIQUE_COUNT, 11, "eleven techniques")
T.eq(#Core.TECHNIQUE_NAMES + 1, 11, "eleven technique names")
for t = 0, 10 do T.ok(#Core.TECHNIQUE_NAMES[t] <= 11, "technique name fits the C++ budget: " .. Core.TECHNIQUE_NAMES[t]) end

-- fillComplete always produces a legal grid.
local rng = { state = 0xABCDEF }
for _n = 1, 25 do
    local full = Core.fillComplete(rng)
    T.ok(full ~= nil and isCompleteAndLegal(full), "fillComplete gives a legal full grid")
end

-- A complete grid solves immediately; a broken one is reported broken.
do
    local full = Core.fillComplete({ state = 99 })
    local g = Core.newGrid()
    T.ok(Core.load(g, full), "a complete grid loads")
    local r = Core.solve(g, Core.ceilingFor(Core.EXPERT))
    T.ok(r.solved and not r.broken and r.steps == 0, "a complete grid is solved in zero steps")
    local clash = {}
    for i = 1, 81 do clash[i] = 0 end
    clash[1], clash[2] = 5, 5
    T.ok(not Core.load(Core.newGrid(), clash), "two 5s in a row do not load")
end

-- The Lua generator reproduces the C++ generator exactly.
local per_level = { [0] = 0, 0, 0, 0 }
for i, v in ipairs(Vectors) do
    local r = { state = v.rng }
    local p = Core.generate(v.level, r, 400)
    local tag = "C++ vector " .. i .. " (level " .. v.level .. ")"
    T.ok(p ~= nil, tag .. ": generated")
    if p then
        T.eq(toString(p.given), v.given, tag .. ": same clues as the C++ generator")
        T.eq(toString(p.solution), v.solution, tag .. ": same solution")
        T.eq(p.hardest, v.hardest, tag .. ": same grade")
        T.eq(p.clues, v.clues, tag .. ": same clue count")
        T.eq(p.seed, v.seed, tag .. ": same seed")
        T.eq(r.state, v.rng_after, tag .. ": same rng state afterwards")
        T.eq(p.level, v.level, tag .. ": graded as asked")
        T.eq(solutionCount(p.given, 2), 1, tag .. ": exactly one solution (independent counter)")
        T.ok(isCompleteAndLegal(p.solution), tag .. ": the recorded solution is a legal grid")
        -- Ladder property: solvable at its own ceiling, NOT one band below.
        local g = Core.newGrid()
        Core.load(g, p.given)
        local atCeiling = Core.solve(g, Core.ceilingFor(v.level))
        T.ok(atCeiling.solved and not atCeiling.broken, tag .. ": solvable at its own ceiling")
        if v.level > 0 then
            local weaker = Core.newGrid()
            Core.load(weaker, p.given)
            T.ok(not Core.solve(weaker, Core.ceilingFor(v.level - 1)).solved, tag .. ": NOT solvable one band below")
        end
        per_level[v.level] = per_level[v.level] + 1
    end
end
for level = 0, 3 do T.ok(per_level[level] >= 3, "at least three C++ reference puzzles at level " .. level) end

-- Fresh puzzles at every level: unique, symmetric, sanely clued, labelled right, hints finish them.
local gen_time = { [0] = 0, 0, 0, 0 }
local gen_count = { [0] = 0, 0, 0, 0 }
local hardest_seen = {}
local hinted = 0
for level = 0, 3 do
    local r = { state = 0x0D15EA5E + level * 7919 }
    for trial = 1, 5 do
        local t0 = os.clock()
        local p
        for _try = 1, 40 do
            p = Core.generate(level, r, 24)
            if p then break end
        end
        gen_time[level] = gen_time[level] + (os.clock() - t0)
        gen_count[level] = gen_count[level] + 1
        local tag = "level " .. level .. " puzzle " .. trial
        T.ok(p ~= nil, tag .. ": generated")
        if p then
            T.eq(p.level, level, tag .. ": graded level is the requested level")
            T.ok(p.hardest <= Core.ceilingFor(level), tag .. ": hardest technique within the band")
            if level > 0 then T.ok(p.hardest > Core.ceilingFor(level - 1), tag .. ": hardest technique above the band below") end
            hardest_seen[p.hardest] = (hardest_seen[p.hardest] or 0) + 1
            T.eq(solutionCount(p.given, 2), 1, tag .. ": exactly one solution")
            local symmetric, counted = true, 0
            for cell = 1, 81 do
                if (p.given[cell] ~= 0) ~= (p.given[82 - cell] ~= 0) then symmetric = false end
                if p.given[cell] ~= 0 then counted = counted + 1 end
                if p.given[cell] ~= 0 and p.given[cell] ~= p.solution[cell] then symmetric = false end
            end
            T.ok(symmetric, tag .. ": clue pattern symmetric and clues agree with the solution")
            T.ok(p.clues >= 17 and p.clues <= 60 and p.clues == counted, tag .. ": clue count sane (" .. p.clues .. ")")
            -- Play it out entirely by hint.
            local board = {}
            for cell = 1, 81 do board[cell] = p.given[cell] end
            local placed, good = 0, true
            for _step = 1, 82 do
                local h = Core.nextHint(board, Core.ceilingFor(level))
                if not h then break end
                if board[h.cell] ~= 0 or h.digit ~= p.solution[h.cell] or h.technique > Core.ceilingFor(level) then good = false end
                board[h.cell] = h.digit
                placed = placed + 1
                hinted = hinted + 1
            end
            T.ok(good and placed > 0 and toString(board) == toString(p.solution), tag .. ": hints alone finish the puzzle truthfully")
            -- Re-deriving from the clues alone gives the same answer and grade.
            local back = Core.puzzleFromClues(p.given)
            T.ok(back and toString(back.solution) == toString(p.solution) and back.level == level and back.hardest == p.hardest,
                tag .. ": clues alone re-derive the answer and the grade")
        end
    end
end
T.ok(hinted > 200, "the hint path was exercised properly (" .. hinted .. " hints)")
for level = 0, 3 do
    print(string.format("TIME generate %-6s %.3fs CPU per puzzle (5 puzzles)", Core.LEVEL_NAMES[level], gen_time[level] / gen_count[level]))
end

-- A hint on a finished board is honestly empty.
do
    local p = Core.generate(Core.EASY, { state = 0x99 }, 50)
    T.ok(p ~= nil and Core.nextHint(p.solution, Core.XWING) == nil, "a solved board offers no hint")
end

-- Each rung is genuinely needed by some generated puzzle: grade distribution over many carves.
do
    local r = { state = 0x5EED }
    local dist = {}
    for _n = 1, 120 do
        local full = Core.fillComplete(r)
        local p = full and Core.carve(full, r)
        if p then dist[p.hardest] = (dist[p.hardest] or 0) + 1 end
    end
    local parts = {}
    for t = 0, 10 do if dist[t] then parts[#parts + 1] = Core.TECHNIQUE_NAMES[t] .. "=" .. dist[t] end end
    print("grade distribution over 120 carves: " .. table.concat(parts, ", "))
    T.ok(dist[Core.NAKED_SINGLE] or dist[Core.HIDDEN_SINGLE], "singles-only puzzles occur")
    T.ok((dist[Core.LOCKED] or 0) + (dist[Core.NAKED_PAIR] or 0) + (dist[Core.HIDDEN_PAIR] or 0) > 0, "medium and hard puzzles occur")
end

-- Game: tapping is never dead, in any state.
local puzzle = Core.generate(Core.MEDIUM, { state = 0x11223344 }, 400)
T.ok(puzzle ~= nil, "a puzzle for the game tests")
local game = Game.new(puzzle)
T.ok(game.armed >= 1 and game.armed <= 9, "armed digit starts valid")
local first_empty, first_given
for cell = 1, 81 do
    if puzzle.given[cell] == 0 and not first_empty then first_empty = cell end
    if puzzle.given[cell] ~= 0 and not first_given then first_given = cell end
end
local before = toString(game.entry)
-- A clue picks its digit up.
game.armed = puzzle.given[first_given] % 9 + 1
Game.tapCell(game, first_given)
T.eq(game.armed, puzzle.given[first_given], "tapping a clue arms its digit")
T.eq(toString(game.entry), before, "tapping a clue changes nothing on the board")
-- Empty cell takes the armed digit; the same again clears; another overwrites.
game.armed = 4
Game.tapCell(game, first_empty)
T.eq(game.entry[first_empty], 4, "empty cell takes the armed digit")
Game.tapCell(game, first_empty)
T.eq(game.entry[first_empty], 0, "tapping the armed digit again clears it")
Game.tapCell(game, first_empty)
game.armed = 7
Game.tapCell(game, first_empty)
T.eq(game.entry[first_empty], 7, "a different armed digit overwrites")
-- Hold pencils and rubs out.
Game.holdCell(game, first_empty)
T.eq(game.entry[first_empty], 0, "holding a digit-bearing cell clears the digit")
T.eq(game.note[first_empty], 0x40, "and pencils the armed digit (7 = bit 6)")
Game.holdCell(game, first_empty)
T.eq(game.note[first_empty], 0, "holding again rubs the mark out")
-- Undo walks back exactly.
local snap = Game.serialize(game)
local snap_entry, snap_note = snap.entry, snap.note
game = Game.new(puzzle)
local moves = 0
local cells = {}
for cell = 1, 81 do if puzzle.given[cell] == 0 then cells[#cells + 1] = cell end end
local rr = { state = 5 }
local states = { Game.serialize(game).entry .. Game.serialize(game).note }
for _n = 1, 20 do
    local cell = cells[Core.nextRandom(rr) % #cells + 1]
    game.armed = Core.nextRandom(rr) % 9 + 1
    if Core.nextRandom(rr) % 3 == 0 then Game.holdCell(game, cell) else Game.tapCell(game, cell) end
    moves = moves + 1
    local s = Game.serialize(game)
    states[#states + 1] = s.entry .. s.note
end
for k = moves, 1, -1 do
    T.ok(Game.undoOnce(game), "undo step " .. k)
    local s = Game.serialize(game)
    T.eq(s.entry .. s.note, states[k], "undo restores every digit and mark exactly (step " .. k .. ")")
end
T.ok(not Game.undoOnce(game) and not Game.canUndo(game), "undo is empty after walking all the way back")
-- Undo depth is capped at 24.
for _n = 1, 40 do Game.holdCell(game, cells[1]) end
T.eq(#game.undo, 24, "undo keeps the last 24 changes")

-- Visible notes hide what a peer has taken; stored marks are untouched.
game = Game.new(puzzle)
local cell = first_empty
local peer
for _i, p in ipairs(Core.PEERS[cell]) do if Game.valueAt(game, p) == 0 then peer = p break end end
game.armed = 5; Game.holdCell(game, cell)
T.ok(require("bit").band(Game.visibleNotes(game, cell), 0x10) ~= 0 or require("bit").band(Game.takenAround(game, cell), 0x10) ~= 0,
    "a pencilled 5 is visible unless a peer holds a 5")
game.note[cell] = 0x1FF
local taken = Game.takenAround(game, cell)
T.eq(require("bit").band(Game.visibleNotes(game, cell), taken), 0, "visible notes never include a taken digit")
T.eq(game.note[cell], 0x1FF, "the stored marks stay exactly as pencilled")
local digit = (taken == 0) and 5 or nil
game.note[cell] = 0
-- Placing a digit in a peer hides it from the cell's visible marks without touching the stored note.
game.note[cell] = 0x1FF
game.armed = 3
local free_peer
for _i, p in ipairs(Core.PEERS[cell]) do if Game.valueAt(game, p) == 0 then free_peer = p break end end
Game.tapCell(game, free_peer)
T.eq(require("bit").band(Game.visibleNotes(game, cell), 0x4), 0, "a 3 placed in a peer hides the 3 mark")
T.ok(game.note[cell] == 0x1FF, "stored mark unchanged by the peer's placement")
Game.undoOnce(game)
T.ok(require("bit").band(Game.visibleNotes(game, cell), 0x4) ~= 0 or require("bit").band(taken, 0x4) ~= 0, "undoing the placement brings the mark back")

-- Clashes are found; solving is recognised.
game = Game.new(puzzle)
T.ok(not Game.isSolved(game), "a fresh puzzle is not solved")
local clash_cell
for c = 1, 81 do
    if puzzle.given[c] == 0 then
        for _i, p in ipairs(Core.PEERS[c]) do
            if puzzle.given[p] ~= 0 then clash_cell = { c, puzzle.given[p], p } break end
        end
        if clash_cell then break end
    end
end
game.armed = clash_cell[2]
Game.tapCell(game, clash_cell[1])
T.ok(Game.isClashing(game, clash_cell[1]) and Game.isClashing(game, clash_cell[3]), "a digit clashing with a clue marks both cells")
Game.tapCell(game, clash_cell[1])
T.ok(not Game.isClashing(game, clash_cell[1]), "clearing it clears the clash")
for c = 1, 81 do
    if puzzle.given[c] == 0 then
        game.armed = puzzle.solution[c]
        Game.tapCell(game, c)
    end
end
T.ok(Game.isSolved(game) and game.solved, "filling every cell correctly is recognised as solved")
T.eq(Game.emptyCount(game), 0, "nothing empty")
Game.undoOnce(game)
T.ok(not game.solved, "undo takes solved back")
for digit = 1, 9 do T.ok(Game.placedCount(game, digit) <= 9, "placed count of " .. digit) end

-- A wrong digit that clashes with nothing is not marked, but HINT finds it first.
game = Game.new(puzzle)
local target
for c = 1, 81 do
    if puzzle.given[c] == 0 then
        for d = 1, 9 do
            if d ~= puzzle.solution[c] then
                local ok = true
                for _i, p in ipairs(Core.PEERS[c]) do if Game.valueAt(game, p) == d then ok = false end end
                if ok then target = { c, d } break end
            end
        end
        if target then break end
    end
end
game.armed = target[2]
Game.tapCell(game, target[1])
T.ok(not Game.isClashing(game, target[1]), "a wrong digit that clashes with nothing looks fine")
local kind, hc = Game.takeHint(game)
T.ok(kind == "wrong" and hc == target[1], "HINT names the wrong digit first")
T.eq(game.hints_used, 1, "a hint is counted")
Game.tapCell(game, target[1])
kind = Game.takeHint(game)
T.eq(kind, "found", "after clearing it, HINT finds a placement")
T.ok(game.hint_cell >= 1 and game.hint_digit == puzzle.solution[game.hint_cell], "the hint names the true digit internally")
local hc2 = game.hint_cell
game.armed = puzzle.solution[hc2]
Game.tapCell(game, hc2)
T.eq(game.hint_cell, 0, "a spent hint is cleared once its cell is filled")

-- Records: only unhinted solves set a best time.
local rec = Game.newRecord()
T.ok(Game.recordSolve(rec, 1, 300000, 0), "first unhinted solve is a best")
T.ok(not Game.recordSolve(rec, 1, 400000, 0), "a slower solve is not")
T.ok(Game.recordSolve(rec, 1, 200000, 0), "a faster solve is")
T.ok(not Game.recordSolve(rec, 1, 100000, 2), "a hinted solve never sets a best")
T.eq(rec.best_ms[1], 200000, "best stays at the fastest unhinted time")
T.eq(rec.solved[1], 4, "four solves counted at level 1")
T.eq(rec.hints_taken, 2, "hints taken tallied")
T.eq(Game.totalSolved(rec), 4, "total solved")
local rec2 = Game.newRecord()
Game.recordSolve(rec2, 3, 99000, 1)
T.eq(rec2.best_ms[3], 0, "a hinted first solve leaves no best")

-- Save and restore round trip: answer and level are re-derived.
game = Game.new(puzzle)
local rr2 = { state = 77 }
for _n = 1, 12 do
    local c = cells[Core.nextRandom(rr2) % #cells + 1]
    game.armed = Core.nextRandom(rr2) % 9 + 1
    if _n % 3 == 0 then Game.holdCell(game, c) else Game.tapCell(game, c) end
end
game.elapsed_ms = 123456
game.hints_used = 2
local saved = Game.serialize(game)
local restored = Game.deserialize(saved)
T.ok(restored ~= nil, "a saved game restores")
if restored then
    T.eq(toString(restored.entry), toString(game.entry), "digits restored")
    T.eq(toString(restored.puzzle.given), toString(puzzle.given), "clues restored")
    T.eq(toString(restored.puzzle.solution), toString(puzzle.solution), "answer re-derived")
    T.eq(restored.puzzle.level, puzzle.level, "level re-derived")
    T.eq(restored.armed, game.armed, "armed digit restored")
    T.eq(restored.elapsed_ms, 123456, "elapsed time restored")
    T.eq(restored.hints_used, 2, "hints restored")
    T.eq(#restored.undo, #game.undo, "undo restored")
    local all_notes = true
    for c = 1, 81 do if restored.note[c] ~= game.note[c] then all_notes = false end end
    T.ok(all_notes, "pencil marks restored")
end
local corrupt = Game.serialize(game)
corrupt.given = corrupt.given:sub(1, 80) .. "x"
T.ok(Game.deserialize(corrupt) == nil, "a corrupt save is rejected")
corrupt = Game.serialize(game)
corrupt.given = string.rep("5", 81)
T.ok(Game.deserialize(corrupt) == nil, "an unsolvable save is rejected")
T.ok(Game.deserialize(nil) == nil and Game.deserialize({}) == nil, "empty saves are rejected")

T.done()
