-- Pure-logic tests for Checkers. Ports the vectors of CrossPlay host-tests/checkers/test_checkers.cpp.
--   tools/crossplay/shelf/run_core_test.sh tools/crossplay/shelf/tests/checkers_core_test.lua
local Core = require("shelf/items/checkers/core")
local Brain = require("shelf/items/checkers/brain")
local T = require("testlib")

local function sq(file, rank) return Core.square(file, rank) end

local function blank(turn)
    local g = Core.new()
    for i = 1, 64 do g.cell[i] = 0 end
    g.turn = turn or Core.LIGHT
    g.idle = 0
    return g
end

local function put(g, file, rank, dark, king)
    g.cell[sq(file, rank)] = Core.PIECE + (dark and Core.DARK or 0) + (king and Core.KING or 0)
end

-- xorshift32 exactly as in the C++ host tests (full unsigned 32-bit values).
local rng = 20260808
local function nextRandom()
    rng = bit.bxor(rng, bit.lshift(rng, 13))
    rng = bit.bxor(rng, bit.rshift(rng, 17))
    rng = bit.bxor(rng, bit.lshift(rng, 5))
    return rng % 4294967296
end
local function rand(n) return nextRandom() % n + 1 end

local golden = dofile(debug.getinfo(1, "S").source:match("@(.*/)") .. "../gen/checkers/golden.lua")

-- Golden vectors from the real C++ (tools/crossplay/shelf/gen/checkers) -----------------
do
    local function perft(g, depth)
        if depth == 0 then return 1 end
        local total = 0
        for _i, m in ipairs(Core.moves(g)) do
            local n = Core.copy(g)
            Core.apply(n, m)
            total = total + perft(n, depth - 1)
        end
        return total
    end
    for d = 1, 6 do
        T.eq(perft(Core.new(), d), golden.perft[d], "perft depth " .. d .. " matches CrossPlay (7, 49, 302, 1469, 7361, 36768)")
    end
    for _i, game in ipairs(golden.random) do
        rng = game.seed
        local g = Core.new()
        local ok, first_bad = true, nil
        for ply, rec in ipairs(game.plies) do
            local list = Core.moves(g)
            local m = list[nextRandom() % #list + 1]
            if #list ~= rec[1] or m.from ~= rec[2] or m.to ~= rec[3] then
                ok = false
                first_bad = first_bad or ply
                break
            end
            Core.apply(g, m)
        end
        T.ok(ok, "random game seed " .. game.seed .. " replays move for move (" .. #game.plies .. " plies" .. (first_bad and (", differs at ply " .. first_bad) or "") .. ")")
        T.eq(Core.outcome(g), game.outcome, "random game seed " .. game.seed .. " ends " .. game.outcome)
        T.eq(g.idle, game.idle, "random game seed " .. game.seed .. " idle counter")
    end
    local g = Core.new()
    local same, at = true, nil
    for ply, rec in ipairs(golden.selfplay.moves) do
        local m = Brain.choose(g, "normal")
        if m.from ~= rec[1] or m.to ~= rec[2] then same = false at = ply break end
        Core.apply(g, m)
    end
    T.ok(same, "normal brain plays the same game as CrossPlay's brain (" .. #golden.selfplay.moves .. " plies" .. (at and (", differs at ply " .. at) or "") .. ")")
    T.eq(Core.outcome(g), golden.selfplay.outcome, "and it ends " .. golden.selfplay.outcome)
end

-- Opening position ------------------------------------------------------
do
    local g = Core.new()
    T.eq(Core.pieceCount(g, Core.LIGHT), 12, "light has twelve men")
    T.eq(Core.pieceCount(g, Core.DARK_SEAT), 12, "dark has twelve men")
    T.eq(g.turn, Core.LIGHT, "light moves first")
    local bad = 0
    for rank = 0, 7 do
        for file = 0, 7 do
            local c = g.cell[sq(file, rank)]
            if not Core.playable(file, rank) and c ~= 0 then bad = bad + 1 end
            if (rank == 3 or rank == 4) and c ~= 0 then bad = bad + 1 end
        end
    end
    T.eq(bad, 0, "only dark squares used, middle rows empty")
    local list = Core.moves(g)
    T.eq(#list, 7, "seven opening moves")
    local quiet = true
    for _i, m in ipairs(list) do if #m.taken ~= 0 then quiet = false end end
    T.ok(quiet, "opening moves are all quiet")
end

-- Mandatory capture -----------------------------------------------------
do
    local g = blank()
    put(g, 2, 5, false)
    put(g, 3, 4, true)
    put(g, 6, 5, false)
    local list = Core.moves(g)
    T.ok(#list > 0, "a capture exists")
    local all_jumps, all_from = true, true
    for _i, m in ipairs(list) do
        if #m.taken == 0 then all_jumps = false end
        if m.from ~= sq(2, 5) then all_from = false end
    end
    T.ok(all_jumps, "only jumps are offered")
    T.ok(all_from, "only the piece that can jump moves")
    local before = Core.copy(g)
    T.ok(not Core.play(g, { from = sq(6, 5), to = sq(5, 4) }), "the quiet move cannot be played")
    local same = true
    for i = 1, 64 do if g.cell[i] ~= before.cell[i] then same = false end end
    T.ok(same and g.turn == before.turn, "a refused move changes nothing")
    T.ok(Core.captureAvailable(g), "captureAvailable is true")
end

-- Multi-jump is one move ------------------------------------------------
do
    local g = blank()
    put(g, 1, 6, false)
    put(g, 2, 5, true)
    put(g, 4, 3, true)
    local list = Core.moves(g)
    T.eq(#list, 1, "one multi-jump move")
    T.eq(#list[1].taken, 2, "it takes two men")
    T.eq(list[1].from, sq(1, 6), "from the start square")
    T.eq(list[1].to, sq(5, 2), "to the final square")
    T.eq(#list[1].path, 2, "path has both landing squares")
    T.ok(Core.play(g, list[1]), "multi-jump plays")
    T.eq(Core.pieceCount(g, Core.DARK_SEAT), 0, "both dark men gone")
    T.eq(Core.pieceCount(g, Core.LIGHT), 1, "the light man remains")
    T.ok(g.cell[sq(5, 2)] ~= 0, "light man stands on the final square")
end

-- Promotion --------------------------------------------------------------
do
    local g = blank()
    put(g, 1, 1, false)
    local list = Core.moves(g)
    T.eq(#list, 2, "a man on rank 1 has two steps")
    for _i, m in ipairs(list) do
        if Core.rankOf(m.to) == 0 then
            T.ok(Core.play(g, m), "man steps to the far row")
            T.ok(Core.isKing(g, m.to), "and is crowned")
            break
        end
    end
end
do
    local g = blank()
    put(g, 2, 2, false)
    put(g, 3, 1, true)
    put(g, 3, 3, true)
    local list = Core.moves(g)
    T.eq(#list, 1, "one jump, promotion ends the chain")
    T.eq(#list[1].taken, 1, "takes one man")
    T.eq(list[1].to, sq(4, 0), "lands on the far row")
    Core.play(g, list[1])
    T.ok(Core.isKing(g, sq(4, 0)), "crowned on landing")
    T.eq(Core.pieceCount(g, Core.DARK_SEAT), 1, "the man behind it was not taken")
end

-- Men and kings -----------------------------------------------------------
do
    local g = blank()
    put(g, 3, 4, false)
    local list = Core.moves(g)
    T.eq(#list, 2, "a man has two moves")
    local fwd = true
    for _i, m in ipairs(list) do if Core.rankOf(m.to) ~= 3 then fwd = false end end
    T.ok(fwd, "a man only moves forward")
    g = blank()
    put(g, 3, 4, false, true)
    list = Core.moves(g)
    T.eq(#list, 4, "a king has four moves")
    local up, down = 0, 0
    for _i, m in ipairs(list) do
        if Core.rankOf(m.to) == 3 then up = up + 1 end
        if Core.rankOf(m.to) == 5 then down = down + 1 end
    end
    T.eq(up, 2, "two forward")
    T.eq(down, 2, "two backward")
end

-- Loss by capture or by being blocked -------------------------------------
do
    local g = blank()
    put(g, 0, 0, true)
    T.ok(Core.over(g), "no pieces: over")
    T.eq(Core.outcome(g), Core.DARK_WINS, "light with nothing loses")
    g = blank()
    put(g, 0, 7, false)
    put(g, 1, 6, true)
    put(g, 2, 5, true)
    T.eq(Core.pieceCount(g, Core.LIGHT), 1, "light has one man")
    T.eq(Core.outcome(g), Core.DARK_WINS, "blocked light loses")
end

-- Random play invariants ----------------------------------------------------
do
    local longest, bad_cap, bad_count, bad_square = 0, 0, 0, 0
    for _match = 1, 300 do
        local g = Core.new()
        local plies = 0
        while not Core.over(g) do
            local list = Core.moves(g)
            local jumps = 0
            for _i, m in ipairs(list) do if #m.taken > 0 then jumps = jumps + 1 end end
            if not (jumps == 0 or jumps == #list) then bad_cap = bad_cap + 1 end
            local mover = g.turn
            local enemy = Core.other(mover)
            local before = Core.pieceCount(g, enemy)
            local m = list[rand(#list)]
            Core.play(g, m)
            if Core.pieceCount(g, enemy) ~= before - #m.taken then bad_count = bad_count + 1 end
            for r = 0, 7 do for f = 0, 7 do
                if not Core.playable(f, r) and g.cell[sq(f, r)] ~= 0 then bad_square = bad_square + 1 end
            end end
            plies = plies + 1
            if plies > 4000 then break end
        end
        if plies > longest then longest = plies end
        T.ok(Core.over(g), "random game ends (" .. plies .. " plies)") -- also bounds the length
    end
    T.eq(bad_cap, 0, "jumps are all or nothing in 300 random games")
    T.eq(bad_count, 0, "captured counts match")
    T.eq(bad_square, 0, "nothing ever sits on a light square")
    print("longest random game: " .. longest .. " plies")
end

-- Selection helpers ---------------------------------------------------------
do
    local g = blank()
    put(g, 2, 5, false)
    put(g, 3, 4, true)
    put(g, 6, 5, false)
    T.ok(Core.canPick(g, sq(2, 5)), "the piece with a jump can be picked")
    T.ok(not Core.canPick(g, sq(6, 5)), "a piece with no legal move cannot (capture is compulsory)")
    T.ok(not Core.canPick(g, sq(3, 4)), "not the enemy piece")
    T.ok(not Core.canPick(g, sq(0, 0)), "not an empty square")
    local movable = Core.movableSquares(g)
    T.ok(movable[sq(2, 5)] and not movable[sq(6, 5)], "movable set collapses to the capturing piece")
end
do
    local g = Core.new()
    local list = Core.moves(g)
    local mismatch = 0
    for s = 1, 64 do
        local d = Core.destinations(g, s)
        local expected = 0
        for _i, m in ipairs(list) do if m.from == s then expected = expected + 1 end end
        if #d ~= expected then mismatch = mismatch + 1 end
        for _i, m in ipairs(d) do
            local mv = Core.moveBetween(g, s, m.to)
            if not mv or mv.from ~= s or mv.to ~= m.to then mismatch = mismatch + 1 end
        end
    end
    T.eq(mismatch, 0, "destinations match the move list")
    T.ok(Core.moveBetween(g, sq(0, 5), sq(4, 1)) == nil, "a move the rules never offered cannot be built")
end
do
    local g = Core.new()
    local bad = 0
    for _ply = 1, 400 do
        if Core.over(g) then break end
        local mask = Core.movableSquares(g)
        for s = 1, 64 do
            if (mask[s] or false) ~= Core.canPick(g, s) then bad = bad + 1 end
        end
        local list = Core.moves(g)
        local must = Core.captureAvailable(g)
        for _i, m in ipairs(list) do if ((#m.taken > 0)) ~= must then bad = bad + 1 end end
        Core.play(g, list[rand(#list)])
    end
    T.eq(bad, 0, "movable set and must-take agree with canPick over 400 plies")
end

-- Draw rule -------------------------------------------------------------------
do
    local g = blank()
    put(g, 0, 0, false, true)
    put(g, 7, 7, true, true)
    local plies = 0
    while Core.outcome(g) == Core.RUNNING do
        local list = Core.moves(g)
        if #list == 0 then break end
        Core.play(g, list[1])
        plies = plies + 1
        if plies > 200 then break end
    end
    T.eq(Core.outcome(g), Core.DRAW, "two kings shuffling is a draw")
    T.eq(plies, Core.IDLE_LIMIT, "after exactly eighty plies")
    T.eq(Core.IDLE_LIMIT, 80, "forty moves each")

    local busy = blank()
    put(busy, 2, 3, false, true)
    put(busy, 3, 4, true)
    busy.idle = Core.IDLE_LIMIT - 2
    local list = Core.moves(busy)
    T.ok(#list > 0 and #list[1].taken > 0, "a capture is offered")
    Core.play(busy, list[1])
    T.eq(busy.idle, 0, "a capture resets the clock")

    local man = blank()
    put(man, 0, 0, false, true)
    put(man, 2, 5, false)
    put(man, 7, 7, true, true)
    man.idle = 70
    local moved
    for _i, m in ipairs(Core.moves(man)) do
        if not Core.isKing(man, m.from) then moved = m break end
    end
    Core.play(man, moved)
    T.eq(man.idle, 0, "a man moving resets the clock")
end

-- Long chains -------------------------------------------------------------------
do
    local g = blank()
    put(g, 1, 0, false, true)
    for _i, p in ipairs({ { 2, 1 }, { 4, 1 }, { 6, 1 }, { 2, 3 }, { 4, 3 }, { 6, 3 }, { 2, 5 }, { 4, 5 }, { 6, 5 } }) do
        put(g, p[1], p[2], true)
    end
    local list = Core.moves(g)
    T.ok(#list > 0, "the long-chain position has moves")
    local longest = 0
    for _i, m in ipairs(list) do if #m.taken > longest then longest = #m.taken end end
    T.eq(longest, 9, "a chain can take nine, not three")
    local complete = true
    for _i, m in ipairs(list) do
        local after = Core.copy(g)
        Core.play(after, m)
        after.turn = Core.LIGHT
        for _j, f in ipairs(Core.moves(after)) do
            if f.from == m.to and #f.taken > 0 then complete = false end
        end
    end
    T.ok(complete, "every offered move is a finished jump")
end
do
    local g = blank()
    put(g, 2, 3, false, true)
    put(g, 3, 2, true)
    put(g, 3, 4, true)
    put(g, 5, 2, true)
    put(g, 5, 4, true)
    local saw_cycle = false
    for _i, m in ipairs(Core.moves(g)) do
        if m.to == m.from then
            saw_cycle = true
            local after = Core.copy(g)
            Core.play(after, m)
            T.ok(after.cell[sq(2, 3)] ~= 0, "a move that ends where it started keeps its piece")
            T.eq(Core.pieceCount(after, Core.LIGHT), 1, "one light piece")
            T.eq(Core.pieceCount(after, Core.DARK_SEAT), 0, "all four taken")
        end
    end
    T.ok(saw_cycle, "the four-capture cycle is offered")
end

-- Computer player ----------------------------------------------------------------
local function legal(g, m)
    for _i, x in ipairs(Core.moves(g)) do
        if x.from == m.from and x.to == m.to then return true end
    end
    return false
end

do
    local g = Core.new()
    local before = Core.copy(g)
    local first = Brain.choose(g, "normal")
    local same = true
    for i = 1, 64 do if g.cell[i] ~= before.cell[i] then same = false end end
    T.ok(same, "choosing a move does not touch the real board")
    local det = true
    for _i = 1, 5 do
        local again = Brain.choose(g, "normal")
        if again.from ~= first.from or again.to ~= first.to then det = false end
    end
    T.ok(det, "normal is deterministic")
    T.ok(Brain.choose(blank(), "normal") == nil, "no move on an empty board")
end

for _i, level in ipairs({ "easy", "normal", "hard" }) do
    local illegal, plies = 0, 0
    for _match = 1, (level == "hard") and 3 or 20 do
        local g = Core.new()
        local n = 0
        while not Core.over(g) and n < 500 do
            local m = Brain.choose(g, level, { seconds = 0.03, random = rand and function(k) if k then return rand(k) end return (nextRandom() % 1000) / 1000 end })
            if not m or not legal(g, m) then illegal = illegal + 1 break end
            Core.play(g, m)
            n = n + 1
        end
        plies = plies + n
    end
    T.eq(illegal, 0, level .. " only plays legal moves (" .. plies .. " plies)")
end

-- Normal maximises its worst case.
do
    local bad = 0
    for _trial = 1, 60 do
        local g = Core.new()
        local depth = nextRandom() % 14 + 2
        for _ply = 1, depth do
            if Core.over(g) then break end
            local list = Core.moves(g)
            Core.play(g, list[rand(#list)])
        end
        if not Core.over(g) then
            local chosen = Brain.choose(g, "normal")
            local seat = g.turn
            local played = Core.copy(g)
            Core.play(played, chosen)
            local chosen_score = Brain.worstReply(played, seat)
            for _i, m in ipairs(Core.moves(g)) do
                local t = Core.copy(g)
                Core.apply(t, m)
                if Brain.worstReply(t, seat) > chosen_score then bad = bad + 1 end
            end
        end
    end
    T.eq(bad, 0, "normal picks a move whose worst reply is the best available")
end

-- Strength: levels against a random mover (alternating seats).
local function versus(level, games, seconds)
    local wins, losses = 0, 0
    for match = 1, games do
        local g = Core.new()
        local seat = (match % 2 == 0) and Core.LIGHT or Core.DARK_SEAT
        local n = 0
        while Core.outcome(g) == Core.RUNNING and n < 400 do
            local m
            if g.turn == seat then
                m = Brain.choose(g, level, { seconds = seconds })
            else
                local list = Core.moves(g)
                m = list[rand(#list)]
            end
            Core.play(g, m)
            n = n + 1
        end
        local r = Core.outcome(g)
        local won = (seat == Core.LIGHT and r == Core.LIGHT_WINS) or (seat == Core.DARK_SEAT and r == Core.DARK_WINS)
        local lost = (seat == Core.LIGHT and r == Core.DARK_WINS) or (seat == Core.DARK_SEAT and r == Core.LIGHT_WINS)
        if won then wins = wins + 1 end
        if lost then losses = losses + 1 end
    end
    return wins, losses
end
do
    local w, l = versus("normal", 60)
    print(string.format("normal vs random: %d - %d of 60", w, l))
    T.ok(w > l * 4, "normal beats a random mover convincingly")
    w, l = versus("hard", 8, 0.05)
    print(string.format("hard vs random: %d - %d of 8", w, l))
    T.ok(w >= 7 and l == 0, "hard beats a random mover")
    w, l = versus("easy", 30)
    print(string.format("easy vs random: %d - %d of 30", w, l))
    T.ok(w > l * 2, "easy still beats a random mover")
end

-- Hard beats normal head to head (both seats).
do
    local hw, nw = 0, 0
    for match = 1, 4 do
        local g = Core.new()
        local hard_seat = (match % 2 == 0) and Core.LIGHT or Core.DARK_SEAT
        local n = 0
        while Core.outcome(g) == Core.RUNNING and n < 300 do
            local level = g.turn == hard_seat and "hard" or "normal"
            Core.play(g, Brain.choose(g, level, { seconds = 0.06 }))
            n = n + 1
        end
        local r = Core.outcome(g)
        if (hard_seat == Core.LIGHT and r == Core.LIGHT_WINS) or (hard_seat == Core.DARK_SEAT and r == Core.DARK_WINS) then hw = hw + 1 end
        if (hard_seat == Core.LIGHT and r == Core.DARK_WINS) or (hard_seat == Core.DARK_SEAT and r == Core.LIGHT_WINS) then nw = nw + 1 end
    end
    print(string.format("hard vs normal: %d - %d of 4", hw, nw))
    T.ok(hw >= nw, "hard does not lose to normal")
end

-- Timing: CPU seconds per move at each level, worst over a whole game.
for _i, level in ipairs({ "easy", "normal", "hard" }) do
    local g = Core.new()
    local worst, total, n = 0, 0, 0
    while not Core.over(g) and n < 60 do
        local t0 = os.clock()
        local m = Brain.choose(g, level)
        local dt = os.clock() - t0
        if dt > worst then worst = dt end
        total = total + dt
        n = n + 1
        Core.play(g, m)
    end
    print(string.format("TIME %-6s worst %.3fs, mean %.3fs over %d moves%s", level, worst, total / n, n,
        level == "hard" and string.format(" (last search: depth %d, %d nodes)", Brain.last_depth, Brain.last_nodes) or ""))
    T.ok(worst < 0.3, level .. " moves in under 0.3 s CPU (worst " .. string.format("%.3f", worst) .. ")")
end

-- Replay and undo support ----------------------------------------------------
do
    local g = Core.new()
    local history = {}
    for _i = 1, 30 do
        if Core.over(g) then break end
        local list = Core.moves(g)
        local m = list[rand(#list)]
        Core.play(g, m)
        history[#history + 1] = { from = m.from, to = m.to }
    end
    local r, used = Core.replay(history)
    T.eq(#used, #history, "replay applies every move")
    local same = r.turn == g.turn and r.idle == g.idle
    for i = 1, 64 do if r.cell[i] ~= g.cell[i] then same = false end end
    T.ok(same, "replay rebuilds the same position")
end

T.done()
