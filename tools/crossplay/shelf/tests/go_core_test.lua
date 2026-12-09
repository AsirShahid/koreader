-- Pure-logic tests for Go: rules, scoring, the michi engine, the pass rule, dead stones, data.
--   tools/crossplay/shelf/run_core_test.sh tools/crossplay/shelf/tests/go_core_test.lua
-- Positions are ported from CrossPlay's host-tests/go/test_go.cpp (diagrams: '.' empty, 'X' black, 'O' white).
local T = require("testlib")
local Core = require("shelf/items/go/core")
local Michi = require("shelf/items/go/michi")
local Brain = require("shelf/items/go/brain")
local Pat = require("shelf/items/go/data_patterns")

local B, Wh = Core.BLACK, Core.WHITE
local floor = math.floor

local function at(row, col, size) return Core.pointAt(size or 9, row, col) end

-- Builds a 9x9 (or other size) game from a diagram.
local function setUp(rows, toMove, size)
    size = size or #rows
    local g = Core.new(size)
    for r = 1, size do
        assert(#rows[r] == size, "diagram row " .. r .. " has the wrong length")
        for c = 1, size do
            local ch = rows[r]:sub(c, c)
            g.cell[at(r - 1, c - 1, size)] = ch == "X" and B or (ch == "O" and Wh or 0)
        end
    end
    g.toMove = toMove or B
    -- keep the incremental position hash honest after editing the cells by hand
    local replayed = Core.new(size)
    g.ha, g.hb = replayed.ha, replayed.hb
    return g
end

local function libertiesOf(g, p) local _s, l = Core.group(g, p); return l end
local function sizeOf(g, p) local s = Core.group(g, p); return #s end

-- xorshift for repeatable "random" play
local rngState = 20260912
local function nextRandom(n)
    rngState = (rngState * 1103515245 + 12345) % 2147483648
    return floor(rngState / 65536) % n + 1
end

-- 1. The board ---------------------------------------------------------------------------------
do
    T.eq(#Core.neighbours(9, at(0, 0)), 2, "corner has two neighbours")
    T.eq(#Core.neighbours(9, at(0, 8)), 2, "top right corner has two")
    T.eq(#Core.neighbours(9, at(8, 0)), 2, "bottom left corner has two")
    T.eq(#Core.neighbours(9, at(8, 8)), 2, "bottom right corner has two")
    T.eq(#Core.neighbours(9, at(0, 4)), 3, "edge has three")
    T.eq(#Core.neighbours(9, at(4, 0)), 3, "left edge has three")
    T.eq(#Core.neighbours(9, at(4, 4)), 4, "centre has four")
    local wrapped = false
    for _s, size in ipairs({ 9, 13, 19 }) do
        for p = 1, size * size do
            for _i, q in ipairs(Core.neighbours(size, p)) do
                local dr = Core.row(size, q) - Core.row(size, p)
                local dc = Core.col(size, q) - Core.col(size, p)
                local ok = (dr == 0 and (dc == 1 or dc == -1)) or (dc == 0 and (dr == 1 or dr == -1))
                if not ok then wrapped = true end
            end
        end
    end
    T.ok(not wrapped, "neighbours never wrap round an edge (9, 13, 19)")
end

-- 2. Liberties are points, counted once --------------------------------------------------------------
do
    local g = setUp({
        ".........", "..XXX....", "..X.X....", "..XXX....", ".........", ".........", ".........", ".........", ".........",
    })
    T.eq(sizeOf(g, at(1, 2)), 8, "ring of eight stones is one group")
    T.eq(libertiesOf(g, at(1, 2)), 13, "ring has 13 liberties, each counted once")
    local d = setUp({
        ".........", "...X.....", "..X.X....", "...X.....", ".........", ".........", ".........", ".........", ".........",
    })
    T.eq(sizeOf(d, at(1, 3)), 1, "diagonal stones do not connect")
    T.eq(libertiesOf(d, at(1, 3)), 4, "a lone stone in the middle has four liberties")
end

-- 3. Captures ------------------------------------------------------------------------------------------
do
    local g = setUp({ ".X.......", "XOX......", ".........", ".........", ".........", ".........", ".........", ".........", "........." }, B)
    T.eq(libertiesOf(g, at(1, 1)), 1, "white stone in atari")
    T.ok(Core.play(g, at(2, 1)), "capturing move is legal")
    T.eq(g.cell[at(1, 1)], 0, "captured stone is lifted")
    T.eq(g.captured[B], 1, "black captured one")
    T.eq(g.captured[Wh], 0, "white captured none")

    local big = setUp({ "XX.......", "OOX......", "OO.......", "XX.......", ".........", ".........", ".........", ".........", "........." }, B)
    T.eq(libertiesOf(big, at(1, 0)), 1, "four stone group has one liberty")
    T.ok(Core.play(big, at(2, 2)), "capture the whole group")
    local gone = true
    for r = 1, 2 do for c = 0, 1 do if big.cell[at(r, c)] ~= 0 then gone = false end end end
    T.ok(gone, "the whole group goes at once")
    T.eq(big.captured[B], 4, "four stones captured")
end

-- 4. Suicide ---------------------------------------------------------------------------------------------
do
    local g = setUp({ ".X.......", "X.X......", ".X.......", ".........", ".........", ".........", ".........", ".........", "........." }, Wh)
    T.ok(not Core.legal(g, at(1, 1), Wh), "filling your own last liberty is suicide")
    T.ok(not Core.play(g, at(1, 1)), "suicide is refused")
    T.eq(g.cell[at(1, 1)], 0, "refused suicide leaves the board alone")
    local c = setUp({ ".XO......", "X.XO.....", ".XO......", ".........", ".........", ".........", ".........", ".........", "........." }, Wh)
    T.eq(libertiesOf(c, at(1, 2)), 1, "black stone beside the point is in atari")
    T.ok(Core.legal(c, at(1, 1), Wh), "a move that captures first is not suicide")
    T.ok(Core.play(c, at(1, 1)), "capturing 'suicide' is played")
    T.eq(c.cell[at(1, 2)], 0, "the captured stone is gone")
    T.eq(c.cell[at(1, 1)], Wh, "the capturing stone stands")
end

-- 5. Ko ---------------------------------------------------------------------------------------------------
do
    local g = setUp({ ".........", "..XO.....", ".XO.O....", "..XO.....", ".........", ".........", ".........", ".........", "........." }, B)
    T.ok(Core.play(g, at(2, 3)), "black takes the ko")
    T.eq(g.cell[at(2, 2)], 0, "white stone captured")
    T.eq(g.captured[B], 1, "one capture")
    T.eq(sizeOf(g, at(2, 3)), 1, "taking stone is alone")
    T.eq(libertiesOf(g, at(2, 3)), 1, "with one liberty")
    T.eq(g.ko, at(2, 2), "ko point is the captured point")
    T.ok(not Core.legal(g, at(2, 2), Wh), "immediate recapture is illegal")
    T.ok(Core.play(g, at(7, 7)), "white plays elsewhere")
    T.eq(g.ko, 0, "ko cleared")
    T.ok(Core.play(g, at(8, 8)), "black plays elsewhere")
    T.ok(Core.legal(g, at(2, 2), Wh), "ko is open again")

    local two = setUp({ "XOO......", "XXX......", ".........", ".........", ".........", ".........", ".........", ".........", "........." }, B)
    T.ok(Core.play(two, at(0, 3)), "capture two stones")
    T.eq(two.captured[B], 2, "two captured")
    T.eq(two.ko, 0, "ko does not arm on a two stone capture")
    local one = setUp({ "XO.......", "XX.......", ".........", ".........", ".........", ".........", ".........", ".........", "........." }, B)
    T.ok(Core.play(one, at(0, 2)), "capture one stone")
    T.eq(sizeOf(one, at(0, 2)), 1, "capturing stone is single")
    T.eq(libertiesOf(one, at(0, 2)), 3, "with three liberties")
    T.eq(one.ko, 0, "ko does not arm when the taker has room")
    T.eq(Core.libertiesAfter(one, at(0, 1), Wh), 0, "the vacated point is suicide, not ko")
    T.ok(Core.legal(one, at(1, 2), Wh), "other white moves stay legal")
end

-- 6. Superko -----------------------------------------------------------------------------------------------
do
    local g = Core.new(9)
    local function key(game)
        local parts = {}
        for p = 1, game.points do parts[p] = game.cell[p] end
        return table.concat(parts) .. game.toMove
    end
    local seen, repeatsFound = { [key(g)] = true }, false
    for _m = 1, 60 do
        local cands = {}
        for p = 1, g.points do if Core.legal(g, p, g.toMove) then cands[#cands + 1] = p end end
        if #cands == 0 then break end
        T.ok(Core.play(g, cands[nextRandom(#cands)]), "random legal move plays") 
        local k = key(g)
        if seen[k] then repeatsFound = true end
        seen[k] = true
    end
    T.ok(not repeatsFound, "no legal move recreates a position already seen")
end

-- 7. libertiesAfter agrees with playing --------------------------------------------------------------------
do
    local g = Core.new(9)
    local agree, checked = true, 0
    for _m = 1, 70 do
        for p = 1, g.points do
            local predicted = Core.libertiesAfter(g, p, g.toMove)
            if g.cell[p] ~= 0 then
                if predicted ~= -1 then agree = false end
            else
                if predicted == 0 and Core.legal(g, p, g.toMove) then agree = false end
                if Core.legal(g, p, g.toMove) then
                    local copy = Core.replay(g.start, g.moves)
                    Core.play(copy, p)
                    checked = checked + 1
                    if libertiesOf(copy, p) ~= predicted then agree = false end
                end
            end
        end
        local cands = {}
        for p = 1, g.points do
            if Core.legal(g, p, g.toMove) and not Core.isEye(g, p, g.toMove) then cands[#cands + 1] = p end
        end
        if #cands == 0 then break end
        Core.play(g, cands[nextRandom(#cands)])
        if checked > 400 then break end
    end
    T.ok(agree and checked > 100, "libertiesAfter agrees with playing the move (" .. checked .. " moves checked)")
end

-- 8. Eyes ------------------------------------------------------------------------------------------------------
do
    local function eyeAt(rows, r, c, colour) return Core.isEye(setUp(rows), at(r, c), colour) end
    local blank = { ".........", ".........", ".........", ".........", ".........", ".........", ".........", ".........", "........." }
    local function with(overrides)
        local rows = {}
        for i = 1, 9 do rows[i] = blank[i] end
        for i, line in pairs(overrides) do rows[i] = line end
        return rows
    end
    local trueEye = with({ [2] = "...XXX...", [3] = "...X.X...", [4] = "...XXX..." })
    T.ok(eyeAt(trueEye, 2, 4, B), "true eye in the middle")
    T.ok(not eyeAt(trueEye, 2, 4, Wh), "not an eye for the other colour")
    T.ok(eyeAt(with({ [2] = "...OXX...", [3] = "...X.X...", [4] = "...XXX..." }), 2, 4, B), "one hostile diagonal still an eye in the middle")
    T.ok(not eyeAt(with({ [2] = "...OXO...", [3] = "...X.X...", [4] = "...XXX..." }), 2, 4, B), "two hostile diagonals make it false")
    T.ok(eyeAt(with({ [1] = "..X.X....", [2] = "..XXX...." }), 0, 3, B), "edge eye with friendly diagonals")
    T.ok(not eyeAt(with({ [1] = "..X.X....", [2] = "..XOX...." }), 0, 3, B), "one hostile diagonal breaks an edge eye")
end

-- 9. Passing and the end ---------------------------------------------------------------------------------------
do
    local g = Core.new(9)
    T.eq(g.stage, "playing", "a new game is being played")
    T.ok(Core.play(g, Core.PASS), "pass")
    T.eq(g.passes, 1, "one pass counted")
    T.eq(g.stage, "playing", "one pass does not end it")
    T.eq(g.toMove, Wh, "turn passes")
    T.ok(Core.play(g, at(4, 4)), "white plays")
    T.eq(g.passes, 0, "a stone resets the pass count")
    Core.play(g, Core.PASS)
    Core.play(g, Core.PASS)
    T.eq(g.stage, "scoring", "two passes end the playing phase")
    T.ok(not Core.play(g, at(0, 0)), "no stone goes down while scoring")
    local full = Core.new(9)
    for p = 1, full.points do full.cell[p] = B end
    T.ok(Core.legal(full, Core.PASS, Wh), "a pass is legal even on a full board")
end

-- 10. Scoring --------------------------------------------------------------------------------------------------
do
    local wall = {}
    for i = 1, 9 do wall[i] = "....XO..." end
    local g = setUp(wall)
    g.stage = "over"
    local owner = Core.territory(g)
    local ok = true
    for r = 0, 8 do
        for c = 0, 4 do if owner[at(r, c)] ~= B then ok = false end end
        for c = 5, 8 do if owner[at(r, c)] ~= Wh then ok = false end end
    end
    T.ok(ok, "wall splits the board between the colours")
    local b, w = Core.score(g)
    T.eq(b, 45 * 2, "black has 45 points")
    T.eq(w, 36 * 2 + Core.DEFAULT_KOMI_HALVES, "white has 36 plus komi")
    T.eq(Core.winner(g), B, "black wins the wall board")
    T.eq(Core.marginHalves(g), 45 * 2 - (36 * 2 + 15), "margin in half points")

    local far = setUp({ "X........", ".........", ".........", ".........", ".........", ".........", ".........", ".........", "........O" })
    far.stage = "over"
    local fo = Core.territory(far)
    local neutral = 0
    for p = 1, far.points do if fo[p] == 0 then neutral = neutral + 1 end end
    T.eq(neutral, 79, "a point both colours reach counts for nobody")
    local fb, fw = Core.score(far)
    T.eq(fb, 2, "one stone each, black")
    T.eq(fw, 2 + 15, "one stone each plus komi")
    T.eq(Core.winner(far), Wh, "komi wins it for white")

    local dead = setUp({ "OX.......", "XX.......", ".........", ".........", ".........", ".........", ".........", ".........", "........." })
    dead.stage = "over"
    local ab, aw = Core.score(dead)
    T.eq(ab, 80 * 2, "alive white stone: black 80")
    T.eq(aw, 2 + 15, "alive white stone: white 1 plus komi")
    dead.dead[at(0, 0)] = true
    local db, dw = Core.score(dead)
    T.eq(db, 81 * 2, "dead stone is two points to its captor")
    T.eq(dw, 15, "dead stone leaves white only komi")
    dead.dead[at(0, 0)] = nil
    local rb, rw = Core.score(dead)
    T.ok(rb == ab and rw == aw, "marking a group dead and back restores the count exactly")

    local empty = Core.new(9)
    empty.stage = "over"
    local eb, ew = Core.score(empty)
    T.ok(eb == 0 and ew == 15, "empty board: only komi")
    local ties = false
    for black = 0, 81 do if black * 2 == (81 - black) * 2 + 15 then ties = true end end
    T.ok(not ties and Core.settlesEveryGame(15) and Core.settlesEveryGame(1), "komi 7.5 and 0.5 can never tie")
    T.eq(Core.halvesText(15), "7.5", "halves text, half")
    T.eq(Core.halvesText(90), "45", "halves text, whole")
end

-- 11. Whole games ---------------------------------------------------------------------------------------------------
do
    local finished, invariant = 0, true
    for trial = 1, 25 do
        local g = Core.new(9)
        local plies = 0
        while g.stage == "playing" and plies < Core.moveLimit(9) + 4 do
            local cands = {}
            for p = 1, g.points do
                if g.cell[p] == 0 and not Core.isEye(g, p, g.toMove) and Core.legal(g, p, g.toMove) then cands[#cands + 1] = p end
            end
            local mover = g.toMove
            if #cands == 0 then
                Core.play(g, Core.PASS)
            else
                local chosen = cands[nextRandom(#cands)]
                if not Core.play(g, chosen) or g.cell[chosen] ~= mover then invariant = false end
            end
            if g.toMove ~= 3 - mover then invariant = false end
            plies = plies + 1
        end
        if g.stage == "scoring" then finished = finished + 1 end
        for p = 1, g.points do
            if g.cell[p] ~= 0 and libertiesOf(g, p) == 0 then invariant = false end
        end
        g.stage = "over"
        local owner = Core.territory(g)
        local black, white, neutral = 0, 0, 0
        for p = 1, g.points do
            if owner[p] == B then black = black + 1 elseif owner[p] == Wh then white = white + 1 else neutral = neutral + 1 end
        end
        local sb, sw = Core.score(g)
        if black + white + neutral ~= g.points or sb ~= black * 2 or sw ~= white * 2 + 15 then invariant = false end
    end
    T.eq(finished, 25, "random games all reach the scoring stage")
    T.ok(invariant, "random games keep every invariant (turns, no libertyless stone, areas add up)")

    local g = Core.new(9)
    local plies = 0
    while g.stage == "playing" and plies < Core.moveLimit(9) + 50 do
        local played
        for p = 1, g.points do
            if Core.legal(g, p, g.toMove) and Core.play(g, p) then played = p break end
        end
        if not played then Core.play(g, Core.PASS) end
        plies = plies + 1
    end
    T.ok(g.stage ~= "playing" and g.moveNumber <= Core.moveLimit(9), "no game can run forever (move limit " .. Core.moveLimit(9) .. ")")
    T.eq(Core.moveLimit(9), 405, "move limit on nine is 405")
    T.eq(Core.moveLimit(13), 845, "move limit on thirteen is 845")
    T.eq(Core.moveLimit(19), 1805, "move limit on nineteen is 1805")
end

-- 12. Handicap, sizes, replay -----------------------------------------------------------------------------------------
do
    for stones = 2, Core.MAX_HANDICAP do
        local g = Core.new(9, stones, 1)
        local placed = 0
        for p = 1, g.points do
            if g.cell[p] == B then placed = placed + 1 end
            if g.cell[p] == Wh then placed = -100 end
        end
        T.eq(placed, stones, "handicap " .. stones .. " puts that many black stones down")
        T.eq(g.toMove, Wh, "white moves first after a handicap")
        T.eq(g.moveNumber, 0, "handicap stones are not moves")
        T.eq(g.lastMove, nil, "no last move after a handicap")
        T.eq(g.komiHalves, 1, "handicap komi is half a point")
        local where = Core.handicapPoints(9, stones)
        T.eq(Core.row(9, where[1]) + Core.row(9, where[2]), 8, "first two handicap stones are opposite (rows)")
        T.eq(Core.col(9, where[1]) + Core.col(9, where[2]), 8, "first two handicap stones are opposite (cols)")
    end
    local even = Core.new(9, 1)
    T.ok(even.handicap == 0 and even.toMove == B, "one stone is not a handicap")
    T.eq(Core.komiForHandicap(0), 15, "even game komi 7.5")
    T.eq(Core.komiForHandicap(3), 1, "handicap komi 0.5")
    local spotted = Core.new(9, 4, 1); spotted.stage = "over"
    local level = Core.new(9, 0, 15); level.stage = "over"
    local sb, sw = Core.score(spotted)
    local lb, lw = Core.score(level)
    T.ok(sb - sw > lb - lw, "four stones and a small komi leave black ahead")

    local nine = Core.new(19, 4)
    local star = { [at(3, 3, 19)] = true, [at(3, 15, 19)] = true, [at(15, 3, 19)] = true, [at(15, 15, 19)] = true }
    local on = 0
    for p = 1, 361 do if nine.cell[p] == B and star[p] then on = on + 1 end end
    T.eq(on, 4, "19x19 handicap goes on the 4-4 points")
    local small = Core.new(9, 4)
    T.ok(small.cell[at(2, 2)] == B and small.cell[at(6, 6)] == B, "9x9 handicap goes on the 3-3 points")
    T.eq(Core.nextBoardSize(9), 13, "board setting steps 9 to 13")
    T.eq(Core.nextBoardSize(13), 19, "board setting steps 13 to 19")
    T.eq(Core.nextBoardSize(19), 9, "board setting steps 19 to 9")
    T.eq(Core.new(13).points, 169, "13x13 has 169 points")
    T.eq(Core.new(19).points, 361, "19x19 has 361 points")

    -- A saved game comes back exactly: replay the move list.
    local g = Core.new(13, 0)
    for _m = 1, 60 do
        local cands = {}
        for p = 1, g.points do
            if g.cell[p] == 0 and not Core.isEye(g, p, g.toMove) and Core.legal(g, p, g.toMove) then cands[#cands + 1] = p end
        end
        if #cands == 0 then Core.play(g, Core.PASS) else Core.play(g, cands[nextRandom(#cands)]) end
        if g.stage ~= "playing" then break end
    end
    local copy = Core.replay(g.start, g.moves)
    local same = copy.toMove == g.toMove and copy.ko == g.ko and copy.passes == g.passes and copy.moveNumber == g.moveNumber
        and copy.captured[1] == g.captured[1] and copy.captured[2] == g.captured[2] and copy.stage == g.stage
        and #copy.recent == #g.recent
    for p = 1, g.points do if copy.cell[p] ~= g.cell[p] then same = false end end
    T.ok(same, "replaying the move list rebuilds the game exactly")
end

-- 12b. "Play on" is part of the move list, so a saved game replays through it
do
    local g = Core.new(9)
    Core.play(g, at(4, 4)); Core.play(g, at(2, 2)); Core.play(g, Core.PASS); Core.play(g, Core.PASS)
    T.eq(g.stage, "scoring", "two passes: scoring")
    g.dead[at(2, 2)] = true
    Core.resume(g)
    T.eq(g.stage, "playing", "Play on puts the game back in play")
    T.eq(g.passes, 0, "Play on clears the passes")
    T.ok(next(g.dead) == nil, "Play on drops the dead-stone marks")
    T.ok(Core.play(g, at(6, 6)), "a stone can go down again")
    local copy = Core.replay(g.start, g.moves)
    T.eq(copy.stage, "playing", "replaying through Play on keeps the game going")
    T.eq(copy.cell[at(6, 6)], g.cell[at(6, 6)], "and rebuilds the same board")
    T.eq(copy.moveNumber, g.moveNumber, "and the same move number")
end

-- 13. The board past the first byte (361 points) -------------------------------------------------------------------------
do
    -- A ko low on the 19x19 board: its points are numbered past 256.
    local rows = {}
    for r = 1, 19 do rows[r] = string.rep(".", 19) end
    rows[16] = "..................." -- row index 15
    local g = setUp({
        string.rep(".", 19), string.rep(".", 19), string.rep(".", 19), string.rep(".", 19), string.rep(".", 19),
        string.rep(".", 19), string.rep(".", 19), string.rep(".", 19), string.rep(".", 19), string.rep(".", 19),
        string.rep(".", 19), string.rep(".", 19), string.rep(".", 19), string.rep(".", 19), string.rep(".", 19),
        "..XO...............", ".XO.O..............", "..XO...............", string.rep(".", 19),
    }, B, 19)
    -- (rows 16..18 hold the ko shape; the last row is empty)
    local mouth = at(16, 3, 19)
    T.ok(mouth > 256, "the ko mouth is point number " .. mouth .. ", past 256")
    T.ok(Core.play(g, mouth), "black takes the ko past point 256")
    T.eq(g.ko, at(16, 2, 19), "the ko point is remembered past 256")
    T.ok(not Core.legal(g, at(16, 2, 19), Wh), "recapture refused past 256")
    T.ok(Core.legal(g, at(0, 0, 19), Wh), "and an empty point at the top is still playable")
end

-- 14. Flow helpers -------------------------------------------------------------------------------------------------------------
do
    local g = setUp({ "XX.OOOOOO", "XX.OOOOOO", "XX.OOOOOO", "XX.OOOOOO", "XXXOOOOOO", "XXXOOOOOO", "XXXOOOOOO", "XXXOOOOOO", "XXXOOOOOO" }, B)
    T.eq(Core.freePoints(g, B), 4, "four points down the middle belong to nobody (black)")
    T.eq(Core.freePoints(g, Wh), 4, "four points down the middle belong to nobody (white)")
    Core.play(g, at(0, 2))
    T.eq(Core.freePoints(g, Wh), 3, "filling one leaves one fewer")
    local closed = setUp({ "XXXXXXXXX", "X.......X", "XXXXXXXXX", "OOOOOOOOO", "O.......O", "OOOOOOOOO", "XXXXXXXXX", "OOOOOOOOO", "OOOOOOOOO" }, B)
    T.eq(Core.freePoints(closed, B), 0, "a point inside somebody's territory is not free")
    local wedge = setUp({ ".XO......", "OO.......", ".........", ".........", ".........", ".........", ".........", ".........", "........." }, B)
    T.ok(Core.territory(wedge)[at(0, 0)] == 0, "wedged point touches both colours")
    T.ok(not Core.legal(wedge, at(0, 0), B), "black there is suicide")
    T.ok(Core.legal(wedge, at(0, 0), Wh), "white there captures")
    T.eq(Core.freePoints(wedge, B), Core.freePoints(wedge, Wh) - 1, "free points depend on who is to play")

    T.eq(Core.cautionFor(setUp({ ".........", "...XXX...", "...X.X...", "...XXX...", ".........", ".........", ".........", ".........", "........." }), at(2, 4), B), "eye",
        "filling your own eye is cautioned")
    T.eq(Core.cautionFor(setUp({ ".O.......", ".........", ".........", ".........", ".........", ".........", ".........", ".........", "........." }, B), at(0, 0), B), "atari",
        "a stone put in atari is cautioned")
    T.eq(Core.cautionFor(Core.new(9), at(4, 4), B), nil, "a plain move has no caution")

    T.ok(Core.explainsPlayedOn(true, 43, false, false, nil), "the explanation speaks when nothing else needs the line")
    T.ok(not Core.explainsPlayedOn(false, 43, false, false, nil), "silent without a pass to explain")
    T.ok(not Core.explainsPlayedOn(true, 0, false, false, nil), "silent when nothing is left")
    T.ok(not Core.explainsPlayedOn(true, 43, true, false, nil), "yields to the disagreement line")
    T.ok(not Core.explainsPlayedOn(true, 43, false, true, nil), "yields to thinking")
    T.ok(not Core.explainsPlayedOn(true, 43, false, false, "eye"), "yields to a caution")
    T.ok(not Core.acceptEndsTheGame(true, false), "against the machine, accepting a different marking does not end the game")
    T.ok(Core.acceptEndsTheGame(true, true), "against the machine, an agreed marking ends it")
    T.ok(Core.acceptEndsTheGame(false, false), "two people settle it between themselves")
end

-- 15. Pattern data ------------------------------------------------------------------------------------------------------------
do
    T.eq(#Pat.bits, 961, "the pattern table is 961 bytes, like GoPatterns.h")
    T.eq(#Pat.offset, 9, "nine position classes")
    local bits = 0
    for _i, b in ipairs(Pat.bits) do
        while b > 0 do bits = bits + b % 2; b = floor(b / 2) end
    end
    T.eq(bits, 3410, "3410 set pattern configurations")
    -- hane, enclosing: X O X over three empties, centre point (all neighbours on the board)
    T.ok(Michi.patternMatches(1, 2, 1, 0, 0, 0, 0, 0), "enclosing hane matches")
    T.ok(Michi.patternMatches(2, 1, 2, 0, 0, 0, 0, 0), "enclosing hane matches with the colours swapped")
    T.ok(not Michi.patternMatches(0, 0, 0, 0, 0, 0, 0, 0), "an empty neighbourhood is not a pattern")
    T.ok(not Michi.patternMatches(1, 1, 1, 1, 1, 1, 1, 1), "a solid block is not a pattern")
    -- symmetric under swapping the colours, for every configuration
    local PAT = {}
    local symmetric = true
    local swap = { [0] = 0, 1, 2 }
    -- walk interior configurations (3^8) and check colour symmetry through the public lookup
    for idx = 0, 6560 do
        local v, rest = {}, idx
        for i = 1, 8 do v[i] = rest % 3; rest = floor(rest / 3) end
        local a = Michi.patternMatches(v[1], v[2], v[3], v[4], v[5], v[6], v[7], v[8])
        local b = Michi.patternMatches(swap[v[1] % 3] == 0 and 0 or 3 - v[1], v[2] == 0 and 0 or 3 - v[2], v[3] == 0 and 0 or 3 - v[3],
            v[4] == 0 and 0 or 3 - v[4], v[5] == 0 and 0 or 3 - v[5], v[6] == 0 and 0 or 3 - v[6], v[7] == 0 and 0 or 3 - v[7], v[8] == 0 and 0 or 3 - v[8])
        if a ~= b then symmetric = false break end
    end
    T.ok(symmetric, "the pattern table is symmetric under colour swap")
end

-- 16. The engine ---------------------------------------------------------------------------------------------------------------
do
    -- Playouts end, in a sensible place
    local E = Michi.engine(9)
    local g = Core.new(9)
    E.setup(g.cell, B, 15, 0, nil, 0)
    Michi.seed(5)
    local total = 0
    for _i = 1, 30 do total = total + E.playout() end
    T.ok(total / 30 > -40 and total / 30 < 40, "random playouts from an empty board score near level (" .. string.format("%.1f", total / 30) .. ")")
    local wallish = setUp({ "XXXXXXXXX", "XXXXXXXXX", "XXXXXXXXX", "XXXXXXXXX", "XXXXXXXXX", "XXXXXXXXX", ".........", ".........", "OOOOOOOOO" }, B)
    E.setup(wallish.cell, B, 15, 0, nil, 0)
    local ws = 0
    for _i = 1, 10 do ws = ws + E.playout() end
    T.ok(ws / 10 > 0, "playouts from a won position favour the winner (" .. string.format("%.1f", ws / 10) .. ")")

    -- Takes an obvious capture: the white stone has one liberty, black to move
    local capture = setUp({ ".........", "..X......", ".XOX.....", ".........", ".........", ".........", ".........", ".........", "........." }, B)
    T.eq(libertiesOf(capture, at(2, 2)), 1, "fixture: the white stone is in atari")
    local inTop = 0
    for seed = 1, 3 do
        Michi.seed(seed * 11)
        local _best, ranked = Michi.search(capture, { sims = 250 })
        for i = 1, 3 do if ranked[i] == at(3, 2) then inTop = inTop + 1 break end end
    end
    T.eq(inTop, 3, "the capture is among the search's top three moves (3 seeds)")
end

-- 17. The computer only plays legal moves, finishes games, and the levels differ -------------------------------
do
    local illegal, finishedByPass = 0, 0
    for trial = 1, 2 do
        local size = trial == 1 and 9 or 13
        local g = Core.new(size)
        local state = { seed = 4242 + trial * 97 }
        local plies = 0
        while g.stage == "playing" and plies < Core.moveLimit(size) + 4 do
            local move = Brain.chooseMove(g, "easy", state)
            if move ~= Core.PASS and not Core.legal(g, move, g.toMove) then illegal = illegal + 1 end
            if not Core.play(g, move) then illegal = illegal + 1 break end
            plies = plies + 1
        end
        if g.stage == "scoring" and g.moveNumber < Core.moveLimit(size) then finishedByPass = finishedByPass + 1 end
    end
    T.eq(illegal, 0, "the computer never offers an illegal move (two full games, easy)")
    T.eq(finishedByPass, 2, "both games finish by passing, not by the move limit")

    -- Same seed replays, different seed differs
    local function opening(seed)
        local g = Core.new(9)
        local state = { seed = seed }
        local moves = {}
        for i = 1, 6 do
            local m = Brain.chooseMove(g, "medium", state)
            moves[i] = m
            Core.play(g, m)
        end
        return table.concat(moves, ",")
    end
    local a, again, b = opening(0x9E3779B9), opening(0x9E3779B9), opening((0x9E3779B9 + 1234 * 2654435761) % 4294967296)
    T.eq(a, again, "the same seed plays the same opening")
    T.ok(a ~= b, "a different seed plays a different opening")

    T.ok(Brain.SIMS[9].easy < Brain.SIMS[9].medium and Brain.SIMS[9].medium < Brain.SIMS[9].hard, "levels are ordered by simulations (9x9)")
    for _s, size in ipairs({ 13, 19 }) do
        local s = Brain.SIMS[size]
        T.ok(s.easy < s.medium and s.medium < s.hard, "levels are ordered by simulations (" .. size .. ")")
    end
    T.ok(Brain.SIMS[9].hard <= 1500 and Brain.SIMS[9].medium <= 500 and Brain.SIMS[9].easy <= 60,
        "never more than CrossPlay's 60 / 500 / 1500 simulations")
end

-- 18. Beats a random mover at every level -----------------------------------------------------------------------------------
do
    for li, level in ipairs(Brain.LEVELS) do
        local wins = 0
        for trial = 1, 2 do
            local g = Core.new(9)
            local state = { seed = 31337 + trial * 131 }
            local mySeat = trial == 1 and B or Wh
            local plies = 0
            while g.stage == "playing" and plies < Core.moveLimit(9) + 4 do
                local move
                if g.toMove == mySeat then
                    move = Brain.chooseMove(g, level, state)
                else
                    local cands = {}
                    for p = 1, g.points do
                        if g.cell[p] == 0 and not Core.isEye(g, p, g.toMove) and Core.legal(g, p, g.toMove) then cands[#cands + 1] = p end
                    end
                    move = #cands > 0 and cands[nextRandom(#cands)] or Core.PASS
                end
                Core.play(g, move)
                plies = plies + 1
            end
            g.stage = "over"
            if Core.winner(g) == mySeat then wins = wins + 1 end
        end
        T.eq(wins, 2, "level " .. level .. " beats a random mover in both seats")
    end
end

-- 19. When to pass ------------------------------------------------------------------------------------------------------------
do
    local settled = setUp({ "XXXXXXXXX", "XXXXXXXXX", "XXXXXXXXX", "XXXXXXXXX", "XXXXXXXXX", "XXXXXXXXX", ".........", ".........", "OOOOOOOOO" }, B)
    T.ok(Core.passingWins(settled, B), "passing wins for black on the settled board")
    T.ok(not Core.passingWins(settled, Wh), "passing loses for white")
    settled.passes = 1
    local state = { seed = 6060 }
    T.eq(Brain.chooseMove(settled, "easy", state), Core.PASS, "black passes after white passed when the result is settled")
    settled.toMove = Wh
    settled.passes = 1
    local allPass = true
    for _t = 1, 3 do if Brain.chooseMove(settled, "hard", state) ~= Core.PASS then allPass = false end end
    T.ok(allPass, "white passes too: playing on decides nothing")

    local tight = setUp({ "XXXX.OOOO", "XXXX.OOOO", "XXXX.OOOO", "XXXX.OOOO", "XXXXXOOOO", "XXXX.OOOO", "XXXX.OOOO", "XXXX.OOOO", "XXXX.OOOO" }, B)
    tight.passes = 1
    T.ok(Brain.chooseMove(tight, "medium", state) ~= Core.PASS, "black does not stop while points can change the result")
    tight.toMove = Wh
    T.ok(Brain.chooseMove(tight, "medium", state) ~= Core.PASS, "white does not stop either")

    local opening = Core.new(9)
    Core.play(opening, at(4, 4))
    T.ok(Core.passingWins(opening, B), "one stone surrounds the whole board under area scoring")
    T.ok(Brain.chooseMove(opening, "easy", state) ~= Core.PASS, "nobody passes at move two")
    opening.toMove = B
    T.ok(Brain.chooseMove(opening, "easy", state) ~= Core.PASS, "black does not pass either")
end

-- 20. The engine is told about the ko ----------------------------------------------------------------------------------------------
do
    local g = setUp({ ".........", "..XO.....", ".XO.O....", "..XO.....", ".........", ".........", ".........", ".........", "........." }, B)
    Core.play(g, at(2, 3))
    T.eq(g.toMove, Wh, "white to move after the ko capture")
    local state = { seed = 5150 }
    local always = true
    for _l, level in ipairs(Brain.LEVELS) do
        local move = Brain.chooseMove(g, level, state)
        if move == Core.PASS or move == at(2, 2) or not Core.legal(g, move, Wh) then always = false end
        local ctx = Brain.lastContext(9)
        T.eq(ctx.ko, at(2, 2), "the engine was told the ko (" .. level .. ")")
        T.eq(ctx.lastMove, at(2, 3), "the engine was told the last move (" .. level .. ")")
        T.eq(ctx.moveNumber, g.moveNumber, "the engine was told the move number (" .. level .. ")")
    end
    T.ok(always, "never the ko, never a pass, always legal")
end

-- 21. Dead stones ---------------------------------------------------------------------------------------------------------------------
do
    local fixtures = {
        { "O.XXXXXXX", "XXXXXXXXX", "XXXXXXXXX", "XXXXXXXXX", "XXXX.XXXX", "XXXXXXXXX", "XXXXXXXXX", "XXXXXXXXX", "XXXXXXXX." },
        { "OO.XXXXXX", "XXXXXXXXX", "XXXXXXXXX", "XXXXXXXXX", "XXXX.XXXX", "XXXXXXXXX", "XXXXXXXXX", "XXXXXXXXX", "XXXXXXXX." },
        { "OOO.XXXXX", "XXXXXXXXX", "XXXXXXXXX", "XXXXXXXXX", "XXXX.XXXX", "XXXXXXXXX", "XXXXXXXXX", "XXXXXXXXX", "XXXXXXXX." },
    }
    for shape, rows in ipairs(fixtures) do
        local g = setUp(rows)
        g.stage = "scoring"
        local dead = Brain.estimateDead(g, 424242 + shape * 7919)
        local marked, onlyWhite = 0, true
        for p in pairs(dead) do
            marked = marked + 1
            if g.cell[p] ~= Wh then onlyWhite = false end
        end
        T.eq(marked, shape, "the guess marks the whole dead white group (" .. shape .. " stones)")
        T.ok(onlyWhite, "only white stones are marked dead (" .. shape .. ")")
        g.dead = dead
        g.stage = "over"
        local b, w = Core.score(g)
        T.eq(b, 81 * 2, "after the guess black holds the whole board (" .. shape .. ")")
        T.eq(w, 15, "after the guess white has only komi (" .. shape .. ")")
    end
    -- The opinion is the same every time it is asked
    local g = setUp({ "O.X.XXXX.", "XXOO.O.X.", ".XXO.X.OX", "X.XO.OOXO", "XXXXXOO.O", ".OO.OXOXO", "O.XXOX..O", "XX.OXOOOX", ".X....XX." }, B)
    g.stage = "scoring"
    local first = Brain.opinionOnDead(g)
    local same = true
    for _t = 1, 3 do if not Core.sameDead(first, Brain.opinionOnDead(g)) then same = false end end
    T.ok(same, "the machine's opinion on a messy board is the same every time")
    local mine = {}
    for p in pairs(first) do mine[p] = true end
    mine[at(0, 1)] = true
    T.ok(not Core.sameDead(first, mine), "marking anything else is a disagreement")
    T.ok(not Core.acceptEndsTheGame(true, Core.sameDead(first, mine)), "and a disagreement does not end the game")
    -- Live groups are not called dead: two eyes far apart
    local live = setUp({ "XXXXXXXXX", "X.XXXX.XX", "XXXXXXXXX", "OOOOOOOOO", "O.OOOO.OO", "OOOOOOOOO", ".........", ".........", "........." }, B)
    live.stage = "scoring"
    local none = Brain.estimateDead(live, 99)
    local count = 0
    for _p in pairs(none) do count = count + 1 end
    T.eq(count, 0, "two living groups are left alone")
end

-- 22. Computer move time (CPU) -----------------------------------------------------------------------------------------------------
do
    local worst = 0
    local report = {}
    for _s, size in ipairs({ 9, 13, 19 }) do
        local g = Core.new(size)
        local seed = 77
        -- a mid-game position from the engine's own play on easy
        local state = { seed = 5 }
        for _m = 1, 24 do
            local mv = Brain.chooseMove(g, "easy", state)
            Core.play(g, mv)
            if g.stage ~= "playing" then break end
        end
        for _l, level in ipairs(Brain.LEVELS) do
            local t = os.clock()
            local st = { seed = seed }
            Brain.chooseMove(g, level, st)
            local cpu = os.clock() - t
            worst = math.max(worst, cpu)
            report[#report + 1] = string.format("%dx%d %s %d sims %.2fs", size, size, level, st.last.sims, cpu)
        end
    end
    print("  computer move CPU: " .. table.concat(report, "; "))
    T.ok(worst < 0.8, string.format("every computer move stays well under a second of CPU (worst %.2fs)", worst))
end

T.done()
