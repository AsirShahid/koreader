-- Pure-logic tests for Knucklebones (vectors ported from host-tests/knucklebones/test_knucklebones.cpp).
--   tools/crossplay/shelf/run_core_test.sh tools/crossplay/shelf/tests/knucklebones_core_test.lua
local Core = require("shelf/items/knucklebones/core")
local Brain = Core.Brain
local T = require("testlib")

local function noHoles(grid)
    for c = 1, 3 do
        local seen_empty = false
        for r = 1, 3 do
            if grid[c][r] == 0 then seen_empty = true elseif seen_empty then return false end
        end
    end
    return true
end
local function lcg(seed)
    local s = seed
    return function(n)
        s = (s * 1664525 + 1013904223) % 4294967296
        return math.floor(s / 65536) % n + 1
    end
end

-- Column scoring: v * n * n per distinct value.
local g = Core.fromCells({ { 4, 4, 4 }, { 3, 3, 5 }, { 6, 0, 0 } })
T.eq(Core.columnScore(g.grid[1], 1), 36, "three fours score 36, not 12")
T.eq(Core.columnScore(g.grid[1], 2), 17, "pair of threes plus a five is 17")
T.eq(Core.columnScore(g.grid[1], 3), 6, "a lone six is 6")
T.eq(Core.score(g.grid[1]), 59, "grid total 59")
T.eq(Core.score(g.grid[2]), 0, "empty grid scores 0")

-- Matching dice score together wherever they sit.
g = Core.fromCells({ { 3, 5, 3 }, { 4, 2, 4 }, { 6, 6, 1 } })
T.eq(Core.columnScore(g.grid[1], 1), 17, "split pair 3,5,3 is 17")
T.eq(Core.columnScore(g.grid[1], 2), 18, "split pair 4,2,4 is 18")
T.eq(Core.columnScore(g.grid[1], 3), 25, "pair of sixes plus a one is 25")

-- Placing destroys only the matching value in the matching column.
g = Core.fromCells(nil, { { 5, 2, 5 }, { 5, 0, 0 }, { 0, 0, 0 } }, 1, 5)
T.eq(Core.place(g, 1, function() return 3 end), 2, "placing a 5 destroys two fives")
T.eq(g.grid[2][1][1], 2, "the two survives and falls to the near end")
T.eq(g.grid[2][1][2], 0, "no hole left (row 2)")
T.eq(g.grid[2][1][3], 0, "no hole left (row 3)")
T.eq(g.grid[2][2][1], 5, "the five in the next column is untouched")
T.ok(noHoles(g.grid[2]), "no holes")
T.eq(g.grid[1][1][1], 5, "the placed die sits at the near end")
T.eq(g.turn, 2, "turn passes")
T.eq(g.die, 3, "the next die is the injected roll")

-- Stacking from the near end.
g = Core.fromCells(nil, nil, 1, 1)
T.ok(Core.place(g, 3, function() return 2 end), "first placement")
g.turn = 1; g.die = 2
T.ok(Core.place(g, 3, function() return 4 end), "second placement")
T.eq(g.grid[1][3][1], 1, "first die at row 1")
T.eq(g.grid[1][3][2], 2, "second die at row 2")
T.eq(g.grid[1][3][3], 0, "row 3 empty")
T.eq(Core.columnCount(g.grid[1], 3), 2, "column count 2")

-- A full column refuses and changes nothing.
g = Core.fromCells({ { 1, 2, 3 }, { 0, 0, 0 }, { 0, 0, 0 } }, nil, 1, 4)
T.ok(not Core.canPlace(g, 1), "full column refuses")
T.eq(Core.place(g, 1), nil, "place refuses")
T.eq(Core.place(g, 0), nil, "column 0 refused")
T.eq(Core.place(g, 4), nil, "column 4 refused")
T.eq(g.turn, 1, "turn unchanged after refusals")
T.eq(g.die, 4, "die unchanged after refusals")

-- The game ends the moment either grid fills; no roll after.
g = Core.fromCells({ { 1, 2, 3 }, { 1, 2, 3 }, { 1, 2, 0 } }, nil, 1, 6)
T.ok(not Core.over(g), "not over yet")
T.ok(Core.place(g, 3), "the final placement")
T.ok(Core.over(g), "over when a grid fills")
T.eq(g.die, 0, "no die after the end")
T.ok(not Core.canPlace(g, 1), "no placement after the end")

-- Filling your own grid can still lose (the other seat is not given a last turn).
g = Core.fromCells({ { 1, 2, 3 }, { 1, 2, 3 }, { 1, 2, 0 } }, { { 6, 6, 6 }, { 5, 5, 5 }, { 0, 0, 0 } }, 1, 6)
Core.place(g, 3)
T.ok(Core.over(g) and Core.winner(g) == 2, "ending the game can lose it")

-- Winner is the higher total.
local big = { { 6, 6, 6 }, { 0, 0, 0 }, { 0, 0, 0 } }
local small = { { 1, 0, 0 }, { 0, 0, 0 }, { 0, 0, 0 } }
T.eq(Core.winner(Core.fromCells(big, small)), 1, "seat 1 wins")
T.eq(Core.winner(Core.fromCells(small, big)), 2, "seat 2 wins")
T.eq(Core.winner(Core.fromCells(small, small)), 0, "draw")

-- Same seed, same game.
local a, b = Core.new(42), Core.new(42)
T.eq(a.die, b.die, "same seed deals the same die")
for _n = 1, 6 do
    if Core.over(a) then break end
    local col
    for c = 1, 3 do if Core.canPlace(a, c) then col = c break end end
    Core.place(a, col); Core.place(b, col)
    T.eq(a.die, b.die, "dice stay in step")
end
T.eq(Core.nextRandom(1), 270369, "xorshift32 first output matches the C++")

-- Die is six sided and roughly uniform.
local seen = { 0, 0, 0, 0, 0, 0 }
local state = 12345
for _n = 1, 60000 do
    state = Core.nextRandom(state)
    seen[state % 6 + 1] = seen[state % 6 + 1] + 1
end
for f = 1, 6 do T.ok(seen[f] > 5000 and seen[f] < 20000, "face " .. f .. " comes up about a sixth of the time") end

-- Random matches hold every invariant.
local rand = lcg(7)
for match = 1, 200 do
    g = Core.new(match * 977)
    local moves, ok = 0, true
    while not Core.over(g) do
        local legal = {}
        for c = 1, 3 do if Core.canPlace(g, c) then legal[#legal + 1] = c end end
        if #legal == 0 or g.die < 1 or g.die > 6 then ok = false break end
        local seat, col = g.turn, legal[rand(#legal)]
        local before = Core.columnCount(g.grid[seat], col)
        Core.place(g, col)
        if Core.columnCount(g.grid[seat], col) ~= before + 1 then ok = false break end
        if not (noHoles(g.grid[1]) and noHoles(g.grid[2])) then ok = false break end
        if not Core.plausible(g) then ok = false break end
        moves = moves + 1
        if moves > 60 then ok = false break end
    end
    if not ok or g.die ~= 0 then T.ok(false, "random match " .. match) break end
end
T.ok(true, "200 random matches keep every invariant")

-- Compaction keeps the order of survivors.
g = Core.fromCells(nil, { { 3, 2, 3 }, { 0, 0, 0 }, { 0, 0, 0 } }, 1, 3)
Core.place(g, 1)
T.eq({ g.grid[2][1][1], g.grid[2][1][2], g.grid[2][1][3] }, { 2, 0, 0 }, "survivor falls")
g = Core.fromCells(nil, { { 1, 2, 3 }, { 0, 0, 0 }, { 0, 0, 0 } }, 1, 1)
Core.place(g, 1)
T.eq({ g.grid[2][1][1], g.grid[2][1][2], g.grid[2][1][3] }, { 2, 3, 0 }, "order preserved after compaction")

-- A placement needs a die.
local blank = Core.fromCells()
T.ok(not Core.canPlace(blank, 1) and Core.place(blank, 1) == nil, "no die, no placement")

-- plausible() rejects bad saved states.
g = Core.new(5)
T.ok(Core.plausible(g), "new game plausible")
local bad = Core.new(5); bad.turn = 3
T.ok(not Core.plausible(bad), "turn 3 rejected")
bad = Core.new(5); bad.die = 9
T.ok(not Core.plausible(bad), "die 9 rejected")
bad = Core.new(5); bad.grid[1][1][2] = 4
T.ok(not Core.plausible(bad), "floating die rejected")

-- Computer: legal, pure, deterministic, blinded to the dice to come.
g = Core.fromCells({ { 3, 3, 0 }, { 0, 0, 0 }, { 0, 0, 0 } }, nil, 1, 3)
T.eq(Brain.chooseColumn(g), 1, "takes the obvious stack (3 joins two 3s)")
g = Core.fromCells(nil, { { 0, 0, 0 }, { 0, 0, 0 }, { 5, 5, 5 } }, 1, 5)
T.eq(Brain.chooseColumn(g), 3, "takes the obvious wreck (three 5s are 75 points)")
g = Core.new(11111)
local g2 = Core.copy(g); g2.rng = 99999
T.eq(Brain.chooseColumn(g), Brain.chooseColumn(g2), "cannot see the dice coming")
g = Core.new(9)
local snapshot = table.concat(g.grid[1][1]) .. g.die .. g.rng
Brain.chooseColumn(g)
T.eq(table.concat(g.grid[1][1]) .. g.die .. g.rng, snapshot, "brain does not mutate the game")

local firstColumn = { 0, 0, 0 }
local seed = 8080
for _n = 1, 300 do
    seed = (seed * 1664525 + 1013904223) % 4294967296
    local col = Brain.chooseColumn(Core.new(seed))
    T.ok(col and col >= 1 and col <= 3, "opening column is legal")
    firstColumn[col] = firstColumn[col] + 1
end
for c = 1, 3 do T.ok(firstColumn[c] < 300, "opening does not always go to column " .. c) end

-- Self play: always legal, finishes.
local worst = 0
for match = 1, 100 do
    g = Core.new(match * 31 + 5)
    local guard = 0
    local legal = true
    while not Core.over(g) do
        local t0 = os.clock()
        local col = Brain.chooseColumn(g)
        worst = math.max(worst, os.clock() - t0)
        if not col or not Core.canPlace(g, col) then legal = false break end
        Core.place(g, col)
        guard = guard + 1
        if guard > 60 then legal = false break end
    end
    if not legal then T.ok(false, "brain self-play " .. match .. " is legal") break end
end
T.ok(true, "100 brain self-play matches are legal and finish")
print(string.format("TIME brain worst move %.5fs CPU", worst))
T.ok(worst < 0.05, "a computer move takes well under 0.3 s")

-- Cross-check against the C++ brain (compiled and run for the same seeds): column sequences and scores.
do
    local want = {
        { "2 2 1 3 3 3 2 2 3 2 1 3 3 1 2 3 2 1 1 1 3 1 2 3 3 2", 37, 63 },
        { "1 3 2 2 3 2 2 3 2 2 2 3 2 2 3 3 2 2 3 3 1 1 3 3 3 3 1 1 3", 34, 80 },
        { "1 3 3 1 3 3 3 2 1 3 2 1 3 2 1 2 1 3 1 3 2 3 2 1 3 1 2 2 2 2 3 3", 25, 59 },
    }
    local picks = { 1, 2, 5 }
    local sd = 1
    for m = 0, 4 do
        sd = (sd * 1664525 + 1013904223) % 4294967296
        for wi, pick in ipairs(picks) do
            if pick == m + 1 then
                local gg = Core.new(sd)
                local seq = {}
                while not Core.over(gg) and #seq < 60 do
                    local c = Brain.chooseColumn(gg)
                    seq[#seq + 1] = c
                    Core.place(gg, c)
                end
                T.eq(table.concat(seq, " "), want[wi][1], "C++ match " .. m .. ": same columns as the C++ brain")
                T.eq(Core.score(gg.grid[1]), want[wi][2], "C++ match " .. m .. ": seat 1 score")
                T.eq(Core.score(gg.grid[2]), want[wi][3], "C++ match " .. m .. ": seat 2 score")
            end
        end
    end
end

-- Strength: beats random play by more than 2 to 1.
local brain_wins, random_wins = 0, 0
seed = 777
for _n = 1, 400 do
    seed = (seed * 1664525 + 1013904223) % 4294967296
    g = Core.new(seed)
    local coin = lcg(seed)
    local guard = 0
    while not Core.over(g) do
        local col
        if g.turn == 1 then
            col = Brain.chooseColumn(g)
        else
            local legal = {}
            for c = 1, 3 do if Core.canPlace(g, c) then legal[#legal + 1] = c end end
            col = legal[coin(#legal)]
        end
        Core.place(g, col)
        guard = guard + 1
        if guard > 200 then break end
    end
    local mine, theirs = Core.score(g.grid[1]), Core.score(g.grid[2])
    if mine > theirs then brain_wins = brain_wins + 1 elseif theirs > mine then random_wins = random_wins + 1 end
end
print(string.format("brain vs random: %d - %d of 400", brain_wins, random_wins))
T.ok(brain_wins > random_wins * 2, "the computer beats random play by more than 2 to 1")

T.done()
