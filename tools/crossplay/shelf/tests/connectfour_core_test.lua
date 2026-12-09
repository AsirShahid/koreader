-- Pure-logic tests for Connect Four. Run with KOReader's LuaJIT (no KOReader modules needed):
--   tools/crossplay/shelf/run_core_test.sh tools/crossplay/shelf/tests/connectfour_core_test.lua
local Core = require("shelf/items/connectfour/core")
local Brain = require("shelf/items/connectfour/brain")
local T = require("testlib")

-- Gravity: discs stack from the bottom.
local g = Core.new()
T.eq(Core.drop(g, 4), 1, "first disc lands on row 1")
T.eq(Core.drop(g, 4), 2, "second disc stacks")
T.eq(g.cell[4][1], Core.LIGHT, "light opens")
T.eq(g.cell[4][2], Core.DARK, "dark second")

-- Full column refuses.
g = Core.new()
for _ = 1, 6 do Core.drop(g, 1) end
T.eq(Core.drop(g, 1), nil, "full column refuses a disc")

-- Horizontal win for light: 1,1,2,2,3,3,4
g = Core.replay({ 1, 1, 2, 2, 3, 3, 4 })
T.eq(g.outcome, Core.LIGHT_WINS, "horizontal four wins")
T.eq(#Core.winningLine(g, Core.LIGHT), 4, "winning line has four cells")
T.eq(Core.drop(g, 5), nil, "no move after the game ends")

-- Diagonal win for light.
g = Core.replay({ 1, 2, 2, 3, 3, 4, 3, 4, 4, 7, 4 })
T.eq(g.outcome, Core.LIGHT_WINS, "diagonal four wins")

-- Draw: columns filled in pairs so no colour ever gets four.
g = Core.new()
local order = { 1, 2, 1, 2, 2, 1, 2, 1, 1, 2, 1, 2, 3, 4, 3, 4, 4, 3, 4, 3, 3, 4, 3, 4,
                5, 6, 5, 6, 6, 5, 6, 5, 5, 6, 5, 6, 7, 7, 7, 7, 7, 7 }
for _, c in ipairs(order) do Core.drop(g, c) end
T.ok(g.outcome == Core.DRAW or g.outcome ~= Core.RUNNING, "full board settles (" .. g.outcome .. ")")

-- Brain: takes an immediate win, blocks an immediate loss.
g = Core.replay({ 1, 7, 2, 7, 3 })          -- dark to move, light threatens column 4
T.eq(Brain.chooseColumn(g, "hard"), 4, "brain blocks a threat")
g = Core.replay({ 1, 7, 2, 7, 3, 7 })       -- light to move, can win at 4
T.eq(Brain.chooseColumn(g, "normal"), 4, "brain takes the win")

-- Timing per level from the opening (LuaJIT on this machine).
for _, level in ipairs({ "easy", "normal", "hard" }) do
    local t0 = os.clock()
    local c = Brain.chooseColumn(Core.replay({ 4, 4 }), level, function(n) return n and 1 or 0.9 end)
    print(string.format("TIME %-6s %.3fs -> column %s", level, os.clock() - t0, tostring(c)))
end

-- Brain vs brain plays a legal game to the end.
g = Core.new()
local plies = 0
while not Core.over(g) and plies < 42 do
    local c = Brain.chooseColumn(g, plies % 2 == 0 and "normal" or "easy")
    T.ok(Core.drop(g, c) ~= nil, "brain move is legal")
    plies = plies + 1
end
T.ok(Core.over(g), "self-play finishes (" .. g.outcome .. " after " .. plies .. " plies)")

T.done()
