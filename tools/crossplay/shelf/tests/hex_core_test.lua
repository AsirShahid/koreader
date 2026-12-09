-- Pure-logic tests for Hex (rules, winning chain, computer player, save round trip). Ported from the
-- CrossPlay host tests (host-tests/hex/test_hex.cpp). Run with:
--   tools/crossplay/shelf/run_core_test.sh tools/crossplay/shelf/tests/hex_core_test.lua
local Core = require("shelf/items/hex/core")
local Brain = require("shelf/items/hex/brain")
local T = require("testlib")

local rng = 20260913
local function rand(n)
    rng = bit.bxor(rng, bit.lshift(rng, 13)); rng = bit.bxor(rng, bit.rshift(rng, 17)); rng = bit.bxor(rng, bit.lshift(rng, 5))
    return bit.band(rng, 0x7fffffff) % n + 1
end
local cellAt, B, W = Core.cellAt, Core.BLACK, Core.WHITE

-- Empty board -----------------------------------------------------------------------------------------------
local g = Core.new()
T.eq(g.toMove, B, "Black moves first")
T.ok(not Core.over(g) and not Core.full(g), "empty board is running")
T.eq(g.moveNumber, 0, "no moves yet")
T.eq(g.lastMove, nil, "no last move")
local all_empty, all_legal = true, true
for cell = 1, Core.CELLS do
    if g.cells[cell] ~= 0 then all_empty = false end
    if not Core.legal(g, cell) then all_legal = false end
end
T.ok(all_empty and all_legal, "121 cells, all empty and legal")
T.eq(Core.CELLS, 121, "the board is 11 x 11")
T.ok(not Core.legal(g, 0) and not Core.legal(g, 122) and not Core.play(g, 122), "cells off the board are not moves")

-- A stone stays and the turn passes -----------------------------------------------------------------------
Core.play(g, cellAt(5, 5))
T.eq(g.cells[cellAt(5, 5)], B, "stone placed")
T.eq(g.toMove, W, "turn passes")
T.eq(g.lastMove, cellAt(5, 5), "last move recorded")
T.eq(g.moveNumber, 1, "move number counts")
T.ok(not Core.play(g, cellAt(5, 5)) and g.toMove == W and g.moveNumber == 1, "playing an occupied cell changes nothing")
T.eq(Core.rowOf(cellAt(3, 4)), 3, "rowOf inverts cellAt")
T.eq(Core.colOf(cellAt(3, 4)), 4, "colOf inverts cellAt")

-- Neighbourhood: symmetric, six wide inside, never fewer than two -------------------------------------------
local nb_ok, interior_ok, min_ok = true, true, true
local obtuse, acute = 0, 0
for cell = 1, Core.CELLS do
    local found = 0
    for dir = 1, 6 do
        local n = Core.neighbour(cell, dir)
        if n then
            found = found + 1
            if Core.neighbour(n, (dir + 2) % 6 + 1) ~= cell then nb_ok = false end
        end
    end
    local r, c = Core.rowOf(cell), Core.colOf(cell)
    if r > 0 and r < 10 and c > 0 and c < 10 and found ~= 6 then interior_ok = false end
    if found < 2 then min_ok = false end
    if found == 2 then acute = acute + 1 elseif found == 3 and ((r == 0 and c == 10) or (r == 10 and c == 0)) then obtuse = obtuse + 1 end
end
T.ok(nb_ok, "every neighbour has this cell as its opposite neighbour")
T.ok(interior_ok, "interior cells have six neighbours")
T.ok(min_ok, "no cell has fewer than two neighbours")
T.eq(acute, 2, "two acute corners have two neighbours")
T.eq(obtuse, 2, "two obtuse corners have three neighbours")

-- A column of Black joins top to bottom ------------------------------------------------------------------
g = Core.new()
local col_ok = true
for row = 0, 10 do
    if not Core.play(g, cellAt(row, 5)) then col_ok = false end
    if row < 10 then
        if Core.over(g) then col_ok = false end
        if not Core.play(g, cellAt(row, 9)) then col_ok = false end
        if Core.over(g) then col_ok = false end
    end
end
T.ok(col_ok, "column play ran without early win")
T.ok(Core.over(g), "Black's column ends the game")
T.eq(g.winner, B, "Black wins")
T.eq(g.toMove, B, "the turn stays put when the game is over")
local before = Core.copy(g)
T.ok(not Core.play(g, cellAt(0, 0)) and g.moveNumber == before.moveNumber, "the board is frozen after a win")

-- A row of White joins left to right ---------------------------------------------------------------------
g = Core.new()
local row_ok = true
for col = 0, 10 do
    Core.play(g, cellAt(0, col))
    if Core.over(g) then row_ok = false end
    Core.play(g, cellAt(5, col))
    if col < 10 and Core.over(g) then row_ok = false end
end
T.ok(row_ok, "no early win during White's row")
T.eq(g.winner, W, "White wins with a row")

-- A winning path need not be straight: a zigzag down the slanted edge works too
g = Core.new()
local zig = {}
for row = 0, 10 do zig[#zig + 1] = cellAt(row, 10 - row) end   -- the long diagonal, each cell touching the next
for _i, cell in ipairs(zig) do
    g.toMove = B
    Core.play(g, cell)
end
T.eq(g.winner, B, "the anti-diagonal (r, 10 - r) is a connected chain for Black")

-- The union-find and an independent flood fill agree on random games -----------------------------------
local agree, over_ok, filled = true, true, 0
for _t = 1, 100 do
    local game = Core.new()
    while not Core.over(game) do
        local empty = {}
        for cell = 1, Core.CELLS do if game.cells[cell] == 0 then empty[#empty + 1] = cell end end
        if #empty == 0 then break end
        Core.play(game, empty[rand(#empty)])
    end
    if not Core.over(game) then over_ok = false end
    if Core.full(game) then filled = filled + 1 end
    if not Core.floodConnects(game.cells, game.winner) then agree = false end
    if Core.floodConnects(game.cells, 3 - game.winner) then agree = false end
end
T.ok(over_ok, "random games always end with a winner (no draws)")
T.ok(agree, "union-find and flood fill agree on the winner of 100 random games")
print("  " .. filled .. " of 100 random games ran the board out of cells")

-- Hex theorem: a full board has exactly one winner ----------------------------------------------------------
local theorem = true
for _t = 1, 500 do
    local cells = {}
    for i = 1, Core.CELLS do cells[i] = rand(2) end
    if Core.floodConnects(cells, B) == Core.floodConnects(cells, W) then theorem = false end
end
T.ok(theorem, "a full board has exactly one winner (500 random colourings)")

-- Winning chain ----------------------------------------------------------------------------------------------
local chain_ok = true
for _t = 1, 40 do
    local game = Core.new()
    while not Core.over(game) do
        local empty = {}
        for cell = 1, Core.CELLS do if game.cells[cell] == 0 then empty[#empty + 1] = cell end end
        Core.play(game, empty[rand(#empty)])
    end
    local set, list = Core.winningChain(game)
    local first, second, marked = false, false, 0
    for cell in pairs(set) do
        marked = marked + 1
        if game.cells[cell] ~= game.winner then chain_ok = false end
        local touching = 0
        for _j, n in ipairs(Core.neighbours(cell)) do if set[n] then touching = touching + 1 end end
        if touching < 1 then chain_ok = false end
        local r, c = Core.rowOf(cell), Core.colOf(cell)
        if game.winner == B then
            if r == 0 then first = true end
            if r == 10 then second = true end
        else
            if c == 0 then first = true end
            if c == 10 then second = true end
        end
    end
    if not (first and second) or marked < 11 or marked >= 121 or #list ~= marked then chain_ok = false end
    -- the list is a walk: consecutive cells touch
    for i = 2, #list do
        local touch = false
        for _j, n in ipairs(Core.neighbours(list[i])) do if n == list[i - 1] then touch = true end end
        if not touch then chain_ok = false end
    end
end
T.ok(chain_ok, "winning chain is a path of the winner's stones between the winner's two edges")
T.eq(Core.winningChain(Core.new()), nil, "no chain while the game is running")

-- Immediate wins -------------------------------------------------------------------------------------------
g = Core.new()
for row = 0, 10 do
    if row ~= 4 then g.toMove = B; Core.play(g, cellAt(row, 5)) end
end
g.toMove = B
T.ok(not Core.over(g), "column with a hole is not a win")
local winners = 0
for cell = 1, Core.CELLS do
    if g.cells[cell] == 0 and Core.winsImmediately(g, cell, B) then winners = winners + 1 end
end
T.eq(winners, 1, "exactly one cell wins at once")
T.ok(Core.winsImmediately(g, cellAt(4, 5), B), "the hole wins for Black")
T.ok(not Core.over(g) and g.cells[cellAt(4, 5)] == 0, "asking does not change the board")
local hole_position = Core.copy(g)

-- Bridge table is the real pattern -------------------------------------------------------------------------
local bridge_ok, count = true, 0
for cell = 1, Core.CELLS do
    for dir = 1, 6 do
        local b = Core.BRIDGES[cell][dir]
        if b then
            count = count + 1
            local e1, e2, partner = b[1], b[2], b[3]
            local adjacent = false
            for _j, n in ipairs(Core.neighbours(e1)) do if n == e2 then adjacent = true end end
            local common, sawCell, sawPartner = 0, false, false
            local n2 = {}
            for _j, n in ipairs(Core.neighbours(e2)) do n2[n] = true end
            for _j, n in ipairs(Core.neighbours(e1)) do
                if n2[n] then
                    common = common + 1
                    if n == cell then sawCell = true end
                    if n == partner then sawPartner = true end
                end
            end
            if adjacent or common ~= 2 or not sawCell or not sawPartner or e1 == e2 or partner == cell then bridge_ok = false end
        end
    end
end
T.ok(bridge_ok and count > 400, "every bridge: ends two apart, exactly two common neighbours (" .. count .. " patterns)")

-- Replay rebuilds the game from the moves -----------------------------------------------------------------
local game = Core.new()
for _i = 1, 30 do
    local empty = {}
    for cell = 1, Core.CELLS do if game.cells[cell] == 0 then empty[#empty + 1] = cell end end
    Core.play(game, empty[rand(#empty)])
end
local again = Core.replay(game.moves)
local same = again.toMove == game.toMove and again.winner == game.winner and again.lastMove == game.lastMove and again.moveNumber == game.moveNumber
for i = 1, Core.CELLS do if again.cells[i] ~= game.cells[i] then same = false end end
for i = 1, Core.NODES do if Core.find(again, i) ~= Core.find(game, i) then same = false end end
T.ok(same, "replay of the move list gives the same position")
T.eq(#Core.replay({ 60, 60 }).moves, 1, "replay stops at the first illegal move")

-- Brain ----------------------------------------------------------------------------------------------------------
local function quick(n)
    local s = Brain.settingsFor("normal")
    s.simulations = n
    return s
end

-- Levels are three different players
local easy, normal, hard = Brain.settingsFor("easy"), Brain.settingsFor("normal"), Brain.settingsFor("hard")
T.eq(easy.simulations, 100, "easy: 100 simulations")
T.eq(normal.simulations, 200, "normal: 200 simulations")
T.eq(hard.simulations, 10000, "hard: up to 10000 simulations")
T.ok(easy.softmaxZ == 1 and normal.softmaxZ == 0 and hard.softmaxZ == 0, "only easy chooses loosely (softmax z = 1)")
T.ok(easy.budgetMs == 0 and normal.budgetMs == 0 and hard.budgetMs > 0, "only hard has a clock")
T.ok(easy.bridge and normal.bridge and hard.bridge and easy.reuseTree and hard.earlyStop, "bridge playouts, tree reuse and early stop at every level")

-- Takes the win and blocks the loss at every level
for _i, level in ipairs({ "easy", "normal", "hard" }) do
    local brain = Brain.new()
    brain:setSeed(31337)
    local taking = Core.copy(hole_position)
    taking.toMove = B
    T.eq(brain:choose(taking, Brain.settingsFor(level)), cellAt(4, 5), level .. " takes the win")
    T.eq(brain.stats.simulations, 0, level .. " wins without searching")
    local blocking = Core.copy(hole_position)
    blocking.toMove = W
    T.eq(brain:choose(blocking, Brain.settingsFor(level)), cellAt(4, 5), level .. " blocks the loss")
end

-- Same seed, same move
local pos = Core.new()
Core.play(pos, cellAt(5, 5)); Core.play(pos, cellAt(4, 6))
local same_seed = true
for _i, level in ipairs({ "easy", "normal" }) do
    local a, b = Brain.new(), Brain.new()
    a:setSeed(777); b:setSeed(777)
    local ma, mb = a:choose(pos, Brain.settingsFor(level)), b:choose(pos, Brain.settingsFor(level))
    if ma ~= mb or not Core.legal(pos, ma) or a.seed ~= b.seed then same_seed = false end
end
T.ok(same_seed, "same position, level and seed give the same move")

-- A budget of nothing still answers with a legal cell (the centre)
do
    local brain = Brain.new()
    local empty_game = Core.new()
    T.eq(brain:choose(empty_game, quick(0)), cellAt(5, 5), "no simulations: the centre cell")
    T.eq(Brain.new(50):choose(empty_game, quick(1000)), cellAt(5, 5), "no usable pool: the centre cell")
end

-- The pool is respected
do
    local brain = Brain.new(400)
    local m = brain:choose(pos, quick(3000))
    T.ok(Core.legal(pos, m) and brain.stats.nodes <= 400, "a tiny pool is never overrun")
end

-- The clock stops the search
do
    local s = Brain.settingsFor("hard")
    s.earlyStop = false
    s.simulations = 4000
    local brain = Brain.new()
    local fake, readings = 0, 0
    local function clock() readings = readings + 1; fake = fake + s.budgetMs / 2 + 1; return fake end
    local m = brain:choose(pos, s, clock)
    T.ok(Core.legal(pos, m) and readings > 1 and brain.stats.simulations < 4000, "the clock ends the search early and the move is legal")
    local unhurried = Brain.new()
    unhurried:choose(pos, s, nil)
    T.eq(unhurried.stats.simulations, 4000, "with no clock the full count runs")
end

-- The early stop never changes the move
do
    local stopped, same_move = 0, true
    for trial = 0, 5 do
        local game2 = Core.new()
        local walk = 100 + trial
        for _i = 1, 6 + trial do
            walk = (walk * 1103515245 + 12345) % 2147483648
            Core.play(game2, math.floor(walk / 65536) % 121 + 1)
        end
        if not Core.over(game2) then
            local withStop, without = quick(3000), quick(3000)
            without.earlyStop = false
            local a, b = Brain.new(), Brain.new()
            a:setSeed(7 + trial); b:setSeed(7 + trial)
            local ma, mb = a:choose(game2, withStop), b:choose(game2, without)
            if ma ~= mb then same_move = false end
            if a.stats.stoppedEarly then stopped = stopped + 1 end
        end
    end
    T.ok(same_move, "the early stop picks the move the full search would have")
    T.ok(stopped > 0, "the early stop can fire (" .. stopped .. " of 6 positions)")
end

-- Playouts fill the board and name the one winner
do
    local seed = 999
    local ok = true
    for _i, bridge in ipairs({ false, true }) do
        for _t = 1, 100 do
            local board = {}
            for i = 1, Core.CELLS do board[i] = 0 end
            for i = 1, rand(20) - 1 do board[rand(121)] = (i % 2 == 1) and 2 or 1 end
            local won
            won, seed = Brain.playoutForTest(board, B, seed, bridge)
            for i = 1, Core.CELLS do if board[i] == 0 then ok = false end end
            if not Core.floodConnects(board, won) or Core.floodConnects(board, 3 - won) then ok = false end
        end
    end
    T.ok(ok, "400 playouts: board full, one winner, flood fill agrees")
end

-- Selection is the RAVE blend (checked against the plain formula)
do
    local rf = hard.raveFactor
    local ok = true
    for trial = 1, 2000 do
        local brain = Brain.new()
        local n = rand(121)
        brain.FC[1], brain.CC[1] = 2, n
        local scale = (trial % 3 == 0) and 12 or (trial % 3 == 1) and 400 or 20000
        for i = 1, n do
            local k = 1 + i
            brain.V[k], brain.W[k], brain.RV[k], brain.RW[k], brain.FC[k], brain.MV[k], brain.CC[k] = 0, 0, 0, 0, 0, i, 0
            local kind = rand(4) - 1
            if kind ~= 0 then
                brain.RV[k] = rand(scale); brain.RW[k] = rand(brain.RV[k] + 1) - 1
                if kind ~= 1 then brain.V[k] = rand(scale); brain.W[k] = rand(brain.V[k] + 1) - 1 end
            end
        end
        local function plain(k)
            local v, rv = brain.V[k], brain.RV[k]
            if v == 0 and rv == 0 then return 1 end
            local alpha = rf / (rf + v)
            local value = 0
            if rv > 0 then value = value + alpha * brain.RW[k] / rv end
            if v > 0 then value = value + (1 - alpha) * brain.W[k] / v end
            return value
        end
        local top = -1
        for k = 2, 1 + n do top = math.max(top, plain(k)) end
        local picked = Brain.selectForTest(brain, 1, rf)
        if picked < 2 or picked > 1 + n or plain(picked) < top * (1 - 1e-6) then ok = false end
    end
    T.ok(ok, "child selection matches the RAVE blend over 2000 random nodes")
end

-- Whole games: every move legal, tree reuse in play ------------------------------------------------------------
do
    local legal_ok, finished = true, 0
    for trial = 1, 4 do
        local blackBrain, whiteBrain = Brain.new(), Brain.new()
        blackBrain:setSeed(100 + trial); whiteBrain:setSeed(900 + trial)
        local s = quick(40)
        s.softmaxZ = trial % 2 == 0 and 0 or 1
        local game2 = Core.new()
        while not Core.over(game2) do
            local brain = game2.toMove == B and blackBrain or whiteBrain
            local m = brain:choose(game2, s)
            if not m or not Core.play(game2, m) then legal_ok = false break end
        end
        if Core.over(game2) then finished = finished + 1 end
    end
    T.ok(legal_ok and finished == 4, "4 self-play games finish with only legal moves")

    local moves, carried = 0, 0
    for g_i = 1, 2 do
        local bb, wb = Brain.new(), Brain.new()
        bb:setSeed(100 + g_i * 7919); wb:setSeed(55 + g_i)
        local s = quick(2000)
        local game2 = Core.new()
        while not Core.over(game2) do
            local brain = game2.toMove == B and bb or wb
            Core.play(game2, brain:choose(game2, s))
            moves = moves + 1
            if brain.stats.reused > 1 then carried = carried + 1 end
        end
    end
    T.ok(carried * 2 > moves, "the tree is carried over the reply on most moves (" .. carried .. " of " .. moves .. ")")
end

-- Rerooting keeps exactly the subtree of the position that arose
do
    local brain = Brain.new()
    brain:setSeed(5)
    local s = quick(1500)
    s.earlyStop = false
    local start = Core.new()
    local ours = brain:choose(start, s)
    local root = brain.root
    local mid
    for k = brain.FC[root], brain.FC[root] + brain.CC[root] - 1 do if brain.MV[k] == ours then mid = k end end
    local theirs, nxt, bestV = nil, nil, -1
    for k = brain.FC[mid], brain.FC[mid] + brain.CC[mid] - 1 do
        if brain.V[k] > bestV then bestV, nxt, theirs = brain.V[k], k, brain.MV[k] end
    end
    local want_visits, want_children = brain.V[nxt], brain.CC[nxt]
    local after = Core.new()
    Core.play(after, ours); Core.play(after, theirs)
    local s0 = quick(0)
    brain:choose(after, s0)
    T.ok(brain.stats.reused > 1 and brain.V[brain.root] == want_visits and brain.CC[brain.root] == want_children,
        "reroot keeps the subtree for our move and their reply (" .. brain.stats.reused .. " nodes)")
    -- every child of the new root points inside the pool and carries its own move
    local inside = true
    for k = brain.FC[brain.root], brain.FC[brain.root] + brain.CC[brain.root] - 1 do
        if k > brain.used or after.cells[brain.MV[k]] ~= 0 then inside = false end
    end
    T.ok(inside, "rerooted children are valid empty cells inside the pool")
end

-- Levels beat each other in order (colours alternate)
do
    local function playOne(blackSettings, whiteSettings, seed)
        local bb, wb = Brain.new(), Brain.new()
        bb:setSeed(seed); wb:setSeed(seed + 1)
        local game2 = Core.new()
        while not Core.over(game2) do
            local blackToMove = game2.toMove == B
            local m = (blackToMove and bb or wb):choose(game2, blackToMove and blackSettings or whiteSettings)
            if not m or not Core.play(game2, m) then break end
        end
        return game2.winner
    end
    local hard2 = Brain.settingsFor("hard")
    hard2.simulations, hard2.budgetMs = 1500, 0
    local pairings = { { "hard beats normal", hard2, normal }, { "normal beats easy", normal, easy } }
    for _i, p in ipairs(pairings) do
        local wins = 0
        for i = 0, 7 do
            local strongBlack = i % 2 == 0
            local won = playOne(strongBlack and p[2] or p[3], strongBlack and p[3] or p[2], 1000 + i * 7919)
            if won == (strongBlack and B or W) then wins = wins + 1 end
        end
        T.ok(wins > 5, p[1] .. " (" .. wins .. " of 8)")
    end
end

-- Timing per level (CPU time, from an early position and a mid-game one)
do
    local mid = Core.new()
    local seq = { cellAt(5, 5), cellAt(4, 6), cellAt(6, 4), cellAt(3, 7), cellAt(7, 3), cellAt(5, 6), cellAt(5, 4), cellAt(4, 5) }
    for _i, c in ipairs(seq) do Core.play(mid, c) end
    local worst = 0
    for _i, level in ipairs({ "easy", "normal", "hard" }) do
        for _j, position in ipairs({ Core.new(), mid, pos }) do
            local brain = Brain.new()
            local t0 = os.clock()
            local m = brain:chooseForLevel(position, level)
            local dt = os.clock() - t0
            if dt > worst then worst = dt end
            print(string.format("TIME %-6s %.3fs  %5d sims  -> cell %d", level, dt, brain.stats.simulations, m))
            T.ok(Core.legal(position, m), level .. " move is legal")
        end
    end
    T.ok(worst < 0.4, string.format("every level answers within about 0.3 s of CPU (worst %.3f s)", worst))
end

T.done()
