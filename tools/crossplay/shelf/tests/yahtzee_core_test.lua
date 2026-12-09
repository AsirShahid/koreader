-- Pure-logic tests for Yahtzee (vectors ported from host-tests/yahtzee/test_yahtzee.cpp).
--   tools/crossplay/shelf/run_core_test.sh tools/crossplay/shelf/tests/yahtzee_core_test.lua
local Core = require("shelf/items/yahtzee/core")
local Brain = require("shelf/items/yahtzee/brain")
local T = require("testlib")

local function setDice(g, a, b, c, d, e) g.die = { a, b, c, d, e } end
local function fresh(seed) return Core.new(seed or 1) end
local function lcg(seed)
    local s = seed
    return function(n)
        s = (s * 1103515245 + 12345) % 2147483648
        return math.floor(s / 65536) % n + 1
    end
end

-- Printed numbers.
T.eq(Core.UPPER_BONUS_THRESHOLD, 63, "bonus threshold 63")
T.eq(Core.UPPER_BONUS, 35, "bonus 35")
T.eq(Core.FULL_HOUSE_SCORE, 25, "full house 25")
T.eq(Core.SMALL_STRAIGHT_SCORE, 30, "small straight 30")
T.eq(Core.LARGE_STRAIGHT_SCORE, 40, "large straight 40")
T.eq(Core.YAHTZEE_SCORE, 50, "yahtzee 50")
T.eq(Core.YAHTZEE_BONUS, 100, "yahtzee bonus 100")
T.eq(Core.CATEGORIES, 13, "thirteen boxes")
T.eq(#Core.NAMES, 13, "thirteen names")

-- Fresh card.
local card = Core.newCard()
for i = 1, 13 do T.eq(card.box[i], Core.UNSCORED, "box " .. i .. " empty") end
T.eq(Core.total(card), 0, "fresh total 0")
T.eq(Core.boxesLeft(card), 13, "13 boxes left")
T.eq(Core.upperShortfall(card), 63, "shortfall 63")
T.ok(Core.upperBonusStillPossible(card), "bonus possible at start")

-- Scoring of every category.
local d = { 3, 3, 3, 5, 1 }
T.eq(Core.rawScore(d, Core.THREES), 9, "threes 9")
T.eq(Core.rawScore(d, Core.ONES), 1, "ones 1")
T.eq(Core.rawScore(d, Core.TWOS), 0, "twos 0")
T.eq(Core.rawScore(d, Core.THREE_KIND), 15, "3oak 15")
T.eq(Core.rawScore(d, Core.FOUR_KIND), 0, "4oak 0")
T.eq(Core.rawScore(d, Core.FULL_HOUSE), 0, "no full house")
T.eq(Core.rawScore(d, Core.CHANCE), 15, "chance 15")
d = { 4, 4, 4, 2, 2 }
T.eq(Core.rawScore(d, Core.FULL_HOUSE), 25, "full house")
T.eq(Core.rawScore(d, Core.THREE_KIND), 16, "3oak in a full house")
T.eq(Core.rawScore({ 4, 4, 2, 2, 5 }, Core.FULL_HOUSE), 0, "two pair is not a full house")
T.eq(Core.rawScore({ 4, 4, 4, 2, 5 }, Core.FULL_HOUSE), 0, "three alone is not a full house")
d = { 6, 6, 6, 6, 6 }
T.eq(Core.rawScore(d, Core.FULL_HOUSE), 25, "five of a kind is a full house")
T.eq(Core.rawScore(d, Core.YAHTZEE), 50, "yahtzee 50")
T.eq(Core.rawScore(d, Core.FOUR_KIND), 30, "4oak with five sixes")
T.eq(Core.rawScore(d, Core.LARGE_STRAIGHT), 0, "no large straight in a yahtzee")
d = { 1, 2, 3, 4, 6 }
T.eq(Core.rawScore(d, Core.SMALL_STRAIGHT), 30, "small straight")
T.eq(Core.rawScore(d, Core.LARGE_STRAIGHT), 0, "not large")
d = { 2, 3, 4, 5, 6 }
T.eq(Core.rawScore(d, Core.LARGE_STRAIGHT), 40, "large straight")
T.eq(Core.rawScore(d, Core.SMALL_STRAIGHT), 30, "large contains small")
T.eq(Core.rawScore({ 3, 3, 4, 5, 6 }, Core.SMALL_STRAIGHT), 30, "small with a duplicate")
T.eq(Core.rawScore({ 3, 3, 4, 5, 6 }, Core.LARGE_STRAIGHT), 0, "no large with a duplicate")
T.eq(Core.rawScore({ 1, 2, 3, 5, 6 }, Core.SMALL_STRAIGHT), 0, "1-2-3 5-6 is no straight")

-- Totals with literals.
card = Core.newCard()
for i = 1, 6 do card.box[i] = i * 3 end
T.eq(Core.upperTotal(card), 63, "upper 63")
T.eq(Core.total(card), 98, "63 + 35")
T.eq(Core.upperShortfall(card), 0, "no shortfall at 63")
card.box[1] = 2
T.eq(Core.upperTotal(card), 62, "upper 62")
T.eq(Core.bonusEarned(card), 0, "62 earns nothing (cliff)")
T.eq(Core.upperShortfall(card), 1, "shortfall 1")
card = Core.newCard()
card.box[Core.LARGE_STRAIGHT] = 40
T.eq(Core.total(card), 40, "total of one large straight")

-- The bonus can become unreachable.
card = Core.newCard()
card.box[Core.SIXES] = 0
card.box[Core.FIVES] = 0
T.ok(not Core.upperBonusStillPossible(card), "bonus out of reach after zeroing 6s and 5s")
card = Core.newCard()
card.box[Core.ONES] = 0
T.ok(Core.upperBonusStillPossible(card), "zeroing ones keeps the bonus alive")

-- Joker rules.
local g = fresh(1)
g.card[1].box[Core.YAHTZEE] = 50
setDice(g, 3, 3, 3, 3, 3)
g.rolls_used = 1
T.ok(Core.yahtzeeBonusDue(g.card[1], g.die), "second yahtzee earns the bonus even with the upper box free")
T.ok(not Core.jokerApplies(g.card[1], g.die), "matching upper free: rule 3 not in force")
T.ok(Core.canScore(g.card[1], g.die, Core.THREES), "threes allowed")
T.ok(not Core.canScore(g.card[1], g.die, Core.CHANCE), "chance refused while threes is free")
T.ok(not Core.canScore(g.card[1], g.die, Core.FULL_HOUSE), "full house refused while threes is free")
T.ok(Core.jokerForcing(g, 1), "joker forcing reported")
T.ok(Core.take(g, Core.THREES), "take threes")
T.eq(g.card[1].box[Core.THREES], 15, "threes 15")
T.eq(g.card[1].bonuses, 1, "bonus counted")
T.eq(Core.total(g.card[1]), 50 + 15 + 100, "total 165")

g = fresh(1)
g.card[1].box[Core.YAHTZEE] = 50
g.card[1].box[Core.THREES] = 9
setDice(g, 3, 3, 3, 3, 3)
g.rolls_used = 1
T.ok(Core.jokerApplies(g.card[1], g.die), "joker applies when threes is gone")
T.ok(Core.canScore(g.card[1], g.die, Core.LARGE_STRAIGHT), "lower box allowed")
T.eq(Core.scoreFor(g.card[1], g.die, Core.LARGE_STRAIGHT), 40, "joker pays large straight in full")
T.eq(Core.scoreFor(g.card[1], g.die, Core.SMALL_STRAIGHT), 30, "joker pays small straight in full")
T.eq(Core.scoreFor(g.card[1], g.die, Core.FULL_HOUSE), 25, "joker pays full house in full")
T.eq(Core.scoreFor(g.card[1], g.die, Core.CHANCE), 15, "chance scores the dice")
T.eq(Core.scoreFor(g.card[1], g.die, Core.FOUR_KIND), 15, "4oak scores the dice")
T.ok(Core.take(g, Core.LARGE_STRAIGHT), "take large straight")
T.eq(g.card[1].box[Core.LARGE_STRAIGHT], 40, "large straight 40")
T.eq(g.card[1].bonuses, 1, "bonus counted")
T.ok(not Core.jokerForcing(g, 1) and true, "no forcing flag on the other seat's turn")

-- A crossed-out Yahtzee still triggers the Joker, but earns no bonus.
g = fresh(1)
g.card[1].box[Core.YAHTZEE] = 0
g.card[1].box[Core.THREES] = 9
setDice(g, 3, 3, 3, 3, 3)
g.rolls_used = 1
T.ok(not Core.yahtzeeBonusDue(g.card[1], g.die), "no bonus behind a zero")
T.ok(Core.jokerLive(g.card[1], g.die) and Core.jokerApplies(g.card[1], g.die), "joker live behind a zero")
T.eq(Core.scoreFor(g.card[1], g.die, Core.LARGE_STRAIGHT), 40, "joker pays 40 behind a zero")
T.ok(Core.take(g, Core.LARGE_STRAIGHT), "take")
T.eq(g.card[1].bonuses, 0, "no bonus counted")
local forced = fresh(2)
forced.card[1].box[Core.YAHTZEE] = 0
setDice(forced, 5, 5, 5, 5, 5)
forced.rolls_used = 1
T.ok(Core.canScore(forced.card[1], forced.die, Core.FIVES), "fives allowed")
T.ok(not Core.canScore(forced.card[1], forced.die, Core.CHANCE), "chance refused")

-- Rule 3 is a lower-section restriction.
g = fresh(7)
g.card[1].box[Core.YAHTZEE] = 50
g.card[1].box[Core.THREES] = 9
setDice(g, 3, 3, 3, 3, 3)
g.rolls_used = 1
for i = 7, 13 do
    if Core.scored(g.card[1], i) then else T.ok(Core.canScore(g.card[1], g.die, i), "lower box " .. i .. " offered") end
end
for i = 1, 6 do
    if not Core.scored(g.card[1], i) then
        T.ok(not Core.canScore(g.card[1], g.die, i), "upper box " .. i .. " refused")
        T.ok(not Core.take(g, i), "take refuses upper box " .. i)
    end
end
for i = 7, 13 do if g.card[1].box[i] == Core.UNSCORED then g.card[1].box[i] = 0 end end
T.ok(not Core.anyLowerBoxFree(g.card[1]), "lower section full")
T.ok(Core.canScore(g.card[1], g.die, Core.ONES), "upper zero allowed when lower is full")
T.eq(Core.scoreFor(g.card[1], g.die, Core.ONES), 0, "scores zero")

-- The first Yahtzee is not a bonus.
g = fresh(1)
setDice(g, 5, 5, 5, 5, 5)
g.rolls_used = 1
T.ok(not Core.yahtzeeBonusDue(g.card[1], g.die), "first yahtzee no bonus")
T.ok(Core.take(g, Core.YAHTZEE), "take yahtzee")
T.eq(g.card[1].box[Core.YAHTZEE], 50, "50")
T.eq(g.card[1].bonuses, 0, "no bonus")
T.eq(Core.total(g.card[1]), 50, "total 50")

-- Rolling and holding, with an injected random source.
g = fresh(12345)
T.ok(Core.canRoll(g), "can roll")
local seq = { 6, 5, 4, 3, 2, 1, 1, 1, 2, 2, 3, 3 }
local idx = 0
local function scripted(n) idx = idx + 1; return seq[idx] end
T.ok(Core.roll(g, scripted), "roll 1")
T.eq(g.die, { 6, 5, 4, 3, 2 }, "scripted dice 1")
T.eq(g.rolls_used, 1, "one roll used")
Core.toggleHold(g, 1); Core.toggleHold(g, 3)
T.eq(g.held, { true, false, true, false, false }, "dice 1 and 3 held")
T.ok(Core.roll(g, scripted), "roll 2")
T.eq(g.die, { 6, 1, 4, 1, 1 }, "held dice survive, free dice change")
T.ok(Core.roll(g, scripted), "roll 3")
T.ok(not Core.canRoll(g), "no fourth roll")
local snapshot = table.concat(g.die, ",") .. g.rolls_used
T.ok(not Core.roll(g, scripted), "fourth roll refused")
T.eq(table.concat(g.die, ",") .. g.rolls_used, snapshot, "refused roll changes nothing")
T.ok(not Core.canHold(g), "no hold after the third roll")
T.ok(not Core.toggleHold(g, 2), "hold refused after the third roll")

-- Built-in xorshift is deterministic from the seed and agrees with the C++ sequence for seed 1.
local a, b = fresh(777), fresh(777)
Core.roll(a); Core.roll(b)
T.eq(a.die, b.die, "same seed, same dice")
T.eq(Core.nextRandom(1), 270369, "xorshift32 from 1 (C++ first output)")
T.eq(Core.nextRandom(270369), 67634689, "xorshift32 second output")
T.eq(Core.nextRandom(0), Core.nextRandom(0x9E3779B9), "zero seed is replaced")

-- Holding is only between rolls; first roll ignores stale holds.
g = fresh(4242)
T.ok(not Core.canHold(g) and not Core.toggleHold(g, 1), "nothing to hold before the first roll")
Core.roll(g)
T.ok(Core.canHold(g), "can hold after roll 1")
T.ok(Core.toggleHold(g, 3) and g.held[3], "hold 3")
T.ok(Core.toggleHold(g, 3) and not g.held[3], "release 3")
T.ok(not Core.toggleHold(g, 0) and not Core.toggleHold(g, 6), "bad index refused")
g.held = { true, true, true, true, true }
Core.roll(g)
local frozen = table.concat(g.die, ",")
T.ok(Core.take(g, Core.CHANCE), "take chance")
T.eq(g.held, { false, false, false, false, false }, "holds cleared")
T.eq(g.rolls_used, 0, "rolls reset")
T.eq(g.turn, 2, "turn passed")
g.held = { true, true, true, true, true }
Core.roll(g, lcg(5))
T.ok(not g.held[1], "first roll of a turn clears holds")

-- A box is taken once; zero is a real score.
g = fresh(999)
T.ok(not Core.take(g, Core.CHANCE), "nothing rolled, nothing taken")
Core.roll(g)
T.ok(Core.take(g, Core.CHANCE), "take chance")
T.ok(Core.scored(g.card[1], Core.CHANCE) and not Core.scored(g.card[2], Core.CHANCE), "only player 1 has chance")
Core.roll(g)
T.ok(Core.canScore(g.card[2], g.die, Core.CHANCE), "player 2 can take chance")
T.ok(Core.take(g, Core.CHANCE), "player 2 takes chance")
T.eq(g.turn, 1, "back to player 1")
Core.roll(g)
T.ok(not Core.canScore(g.card[1], g.die, Core.CHANCE), "chance used up")
g = fresh(31337)
setDice(g, 1, 1, 2, 2, 3)
g.rolls_used = 1
T.ok(Core.take(g, Core.YAHTZEE), "cross out yahtzee")
T.eq(g.card[1].box[Core.YAHTZEE], 0, "zero recorded")
T.ok(Core.scored(g.card[1], Core.YAHTZEE), "zero counts as filled")
T.eq(Core.boxesLeft(g.card[1]), 12, "12 left")

-- A whole game is exactly 26 turns.
g = fresh(0xFEED)
local turns = 0
while not Core.over(g) do
    T.ok(Core.roll(g), "roll")
    local taken
    for i = 1, 13 do if Core.canScore(g.card[g.turn], g.die, i) then taken = i break end end
    T.ok(taken ~= nil and Core.take(g, taken), "a legal box exists and is taken")
    turns = turns + 1
    if turns > 26 then break end
end
T.eq(turns, 26, "26 turns")
T.ok(Core.cardFull(g.card[1]) and Core.cardFull(g.card[2]), "both cards full")
T.ok(not Core.canRoll(g) and not Core.roll(g) and not Core.take(g, Core.CHANCE), "finished game accepts nothing")
T.eq(next(Core.takeable(g, g.turn)), nil, "nothing takeable when over")

-- Random games stay plausible; takeable agrees with canScore.
local rand = lcg(99)
for trial = 1, 150 do
    g = fresh(0x2000 + trial)
    T.ok(Core.plausible(g), "new game plausible")
    local ok = true
    while not Core.over(g) do
        for _r = 1, rand(3) do
            if not Core.roll(g, rand) then break end
            if Core.canHold(g) then for i = 1, 5 do g.held[i] = rand(2) == 1 end end
        end
        local set = Core.takeable(g, g.turn)
        local legal = {}
        for i = 1, 13 do
            local can = Core.canScore(g.card[g.turn], g.die, i)
            if can ~= (set[i] == true) then ok = false end
            if can then legal[#legal + 1] = i end
        end
        if #legal == 0 or not Core.take(g, legal[rand(#legal)]) then ok = false break end
        if not Core.plausible(g) then ok = false break end
    end
    if not ok then T.ok(false, "random game " .. trial .. " consistent") break end
    for p = 1, 2 do
        local c, sum = g.card[p], Core.bonusEarned(g.card[p]) + g.card[p].bonuses * 100
        for i = 1, 13 do sum = sum + c.box[i] end
        if Core.total(c) ~= sum or sum < 0 then ok = false end
    end
    if not ok then T.ok(false, "random game " .. trial .. " totals") break end
end
T.ok(true, "150 random games stay plausible with consistent totals")

-- plausible() rejects what play cannot produce.
local good = fresh(5)
T.ok(Core.plausible(good), "good game")
local bad = fresh(5); bad.die[3] = 7
T.ok(not Core.plausible(bad), "die 7")
bad = fresh(5); bad.card[1].box[Core.ONES] = 50
T.ok(not Core.plausible(bad), "50 in ones")
for _i, e in ipairs({ { 10, 17 }, { 12, 25 }, { 9, 13 }, { 11, 7 }, { 2, 3 }, { 6, 7 }, { 7, 2 }, { 13, 3 } }) do
    bad = fresh(5); bad.turn = 2; bad.card[1].box[e[1]] = e[2]
    T.ok(not Core.plausible(bad), "bad shape box " .. e[1] .. "=" .. e[2])
end
for _i, e in ipairs({ { 10, 30 }, { 10, 0 }, { 12, 50 }, { 2, 4 }, { 6, 12 }, { 7, 18 } }) do
    local ok = fresh(5); ok.turn = 2; ok.card[1].box[e[1]] = e[2]
    T.ok(Core.plausible(ok), "good shape box " .. e[1] .. "=" .. e[2])
end
bad = fresh(5); bad.card[1].box[12] = 50; bad.card[2].box[12] = 50; bad.card[1].bonuses = 13
T.ok(not Core.plausible(bad), "13 bonuses")
bad.card[1].bonuses = 12
T.ok(Core.plausible(bad), "12 bonuses")
bad = fresh(5); bad.held[1] = true
T.ok(not Core.plausible(bad), "held before the first roll")
bad = fresh(5); bad.card[1].bonuses = 2
T.ok(not Core.plausible(bad), "bonus with no yahtzee")
bad = fresh(5); bad.card[1].box[12] = 0; bad.card[2].box[12] = 0; bad.card[1].bonuses = 1
T.ok(not Core.plausible(bad), "bonus behind a zero")
bad = fresh(5); bad.card[1].box[1] = 3; bad.card[1].box[2] = 4
T.ok(not Core.plausible(bad), "one card two boxes ahead")
bad = fresh(5); bad.card[1].box[1] = 3; bad.turn = 1
T.ok(not Core.plausible(bad), "wrong player to move")
bad = fresh(5); bad.rolls_used = 4
T.ok(not Core.plausible(bad), "rolls past the limit")

-- Stage and takeable by seat.
g = fresh(8)
T.eq(Core.stage(g), "fresh", "fresh")
Core.roll(g)
T.eq(Core.stage(g), "rolling", "rolling")
Core.roll(g); Core.roll(g)
T.eq(Core.stage(g), "spent", "spent")
g = fresh(4711)
Core.roll(g)
T.ok(next(Core.takeable(g, 1)) ~= nil, "seat 1 can take")
T.eq(next(Core.takeable(g, 2)), nil, "seat 2 cannot take on seat 1's turn")
g = fresh(99)
g.card[1].box[Core.CHANCE] = 20
g.card[2].box[Core.ONES] = 3
g.rolls_used = 1
setDice(g, 1, 2, 3, 4, 5)
local mine = Core.takeable(g, 1)
T.ok(not mine[Core.CHANCE] and mine[Core.ONES], "takeable is about the seat's own card")
g = fresh(3)
g.card[1].box[Core.YAHTZEE] = 50
setDice(g, 4, 4, 4, 4, 4)
g.rolls_used = 2
T.ok(Core.jokerForcing(g, 1), "joker forcing with fours free")
local t = Core.takeable(g, 1)
T.ok(t[Core.FOURS] and next(t, Core.FOURS) == nil and next(t) == Core.FOURS, "exactly one box offered under a joker")
g.card[1].box[Core.FOURS] = 16
T.ok(not Core.jokerForcing(g, 1) and Core.yahtzeeBonusDue(g.card[1], g.die), "bonus due but nothing forced once fours is gone")
T.ok(not Core.jokerForcing(g, 2), "never for the other seat")

-- Brain: obvious holds.
card = Core.newCard()
local function held_mask(hold) local m = 0 for i = 1, 5 do if hold[i] then m = m + 2 ^ (i - 1) end end return m end
local hold = Brain.chooseHold(card, { 5, 5, 5, 5, 2 })
T.eq(held_mask(hold) % 16, 15, "keeps four fives")
T.ok(not hold[5], "re-rolls the odd die")
T.eq(held_mask((Brain.chooseHold(card, { 1, 2, 3, 4, 5 }))), 31, "keeps a made large straight")
hold = Brain.chooseHold(card, { 6, 6, 6, 2, 3 })
T.ok(hold[1] and hold[2] and hold[3] and not hold[4] and not hold[5], "keeps three sixes")
T.eq(held_mask((Brain.chooseHold(card, { 4, 4, 4, 4, 4 }))), 31, "keeps a yahtzee")
T.eq(Brain.chooseBox(card, { 4, 4, 4, 4, 4 }), Core.YAHTZEE, "takes the yahtzee box")

-- Brain: legal and deterministic; plays whole games.
local t0 = os.clock()
local calls = 0
local function brainTurn(game, rnd)
    Core.roll(game, rnd)
    while Core.canHold(game) do
        local h = Brain.chooseHold(game.card[game.turn], game.die)
        calls = calls + 1
        game.held = h
        Core.roll(game, rnd)
    end
    local box = Brain.chooseBox(game.card[game.turn], game.die)
    return box
end
for trial = 1, 6 do
    g = fresh(0x3000 + trial)
    local legal = true
    while not Core.over(g) do
        local box = brainTurn(g)
        if not box or not Core.canScore(g.card[g.turn], g.die, box) or not Core.take(g, box) then legal = false break end
    end
    T.ok(legal and Core.over(g) and Core.plausible(g), "brain self-play game " .. trial .. " is legal")
end
local h1 = Brain.chooseHold(Core.newCard(), { 1, 3, 3, 4, 6 })
local h2 = Brain.chooseHold(Core.newCard(), { 1, 3, 3, 4, 6 })
T.eq(h1, h2, "brain is deterministic")
print(string.format("TIME brain: %d chooseHold calls, %.3fs CPU total, %.1f ms per call", calls, os.clock() - t0,
    (os.clock() - t0) / math.max(calls, 1) * 1000))
local worst = 0
for trial = 1, 20 do
    local r = lcg(trial)
    local dd = { r(6), r(6), r(6), r(6), r(6) }
    local c0 = os.clock()
    Brain.chooseHold(Core.newCard(), dd)
    worst = math.max(worst, os.clock() - c0)
end
print(string.format("TIME brain worst chooseHold on a fresh card: %.3fs", worst))
T.ok(worst < 0.3, "chooseHold under 0.3 s CPU on this machine")

-- Cross-check with the C++ (compiled and run for the same seeds): whole brain-vs-brain games, both totals.
do
    local want = { { 285, 229 }, { 217, 219 }, { 143, 254 }, { 220, 216 }, { 193, 199 }, { 201, 244 } }
    for trial, w in ipairs(want) do
        g = fresh(0x3000 + trial)
        while not Core.over(g) do
            local box = brainTurn(g)
            Core.take(g, box)
        end
        T.eq({ Core.total(g.card[1]), Core.total(g.card[2]) }, w, "C++ game " .. trial .. ": same totals as the C++ brain and rng")
    end
end

-- Brain vs a naive mover (keeps its commonest face, takes the highest score now).
local brain_wins, naive_wins, ties, games = 0, 0, 0, 24
for trial = 1, games do
    g = fresh(0x5000 + trial * 7)
    local seat = trial % 2 + 1
    while not Core.over(g) do
        Core.roll(g)
        local mineTurn = g.turn == seat
        while Core.canHold(g) do
            if mineTurn then
                g.held = Brain.chooseHold(g.card[g.turn], g.die)
            else
                local c = Core.counts(g.die)
                local common = 1
                for f = 2, 6 do if c[f] > c[common] then common = f end end
                for i = 1, 5 do g.held[i] = g.die[i] == common end
            end
            Core.roll(g)
        end
        local box
        if mineTurn then
            box = Brain.chooseBox(g.card[g.turn], g.die)
        else
            local best = -1
            for i = 1, 13 do
                if Core.canScore(g.card[g.turn], g.die, i) then
                    local s = Core.scoreFor(g.card[g.turn], g.die, i)
                    if s > best then best, box = s, i end
                end
            end
        end
        Core.take(g, box)
    end
    local b, n = Core.total(g.card[seat]), Core.total(g.card[3 - seat])
    if b > n then brain_wins = brain_wins + 1 elseif n > b then naive_wins = naive_wins + 1 else ties = ties + 1 end
end
print(string.format("brain vs naive: %d - %d (%d ties) of %d", brain_wins, naive_wins, ties, games))
T.ok(brain_wins >= games * 2 / 3, "brain wins at least two thirds against the naive mover")
T.ok(brain_wins > naive_wins * 2, "brain wins more than twice as often")

-- Solo strength: average at least 180.
local sum, n = 0, 20
for trial = 1, n do
    g = fresh(0x6000 + trial * 13)
    while not Core.over(g) do
        local box = brainTurn(g)
        Core.take(g, box)
    end
    sum = sum + Core.total(g.card[1]) + Core.total(g.card[2])
end
local avg = sum / (2 * n)
print(string.format("brain average over %d games: %.1f", n, avg))
T.ok(avg > 180, "brain averages above 180")

T.done()
