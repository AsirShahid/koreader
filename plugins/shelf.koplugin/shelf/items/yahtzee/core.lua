--[[--
Yahtzee rules. Port of CrossPlay's YahtzeeCore.h. Pure Lua, no KOReader requires.

Five dice, three rolls a turn, thirteen boxes, thirteen turns each. Hasbro's rules including the
upper bonus (63 earns 35), the Yahtzee bonus (100) and the three Joker rules.

Boxes are numbered 1..13 in card order. A card is { box = { [1..13] = score or -1 }, bonuses = n }
where -1 (Core.UNSCORED) means empty: zero is a real score.

The random source is injectable: Core.roll(game, rand) takes an optional rand(n) returning 1..n.
Without it the game's own xorshift32 state (game.rng) is used, as in the C++, so a seed replays a game.
]]

local bit = require("bit")

local Core = {}

Core.DICE = 5
Core.FACES = 6
Core.ROLLS = 3
Core.UNSCORED = -1

Core.ONES, Core.TWOS, Core.THREES, Core.FOURS, Core.FIVES, Core.SIXES = 1, 2, 3, 4, 5, 6
Core.THREE_KIND, Core.FOUR_KIND, Core.FULL_HOUSE = 7, 8, 9
Core.SMALL_STRAIGHT, Core.LARGE_STRAIGHT, Core.YAHTZEE, Core.CHANCE = 10, 11, 12, 13
Core.CATEGORIES = 13
Core.UPPER_END = 6          -- boxes 1..6 are the upper section

Core.UPPER_BONUS_THRESHOLD = 63
Core.UPPER_BONUS = 35
Core.FULL_HOUSE_SCORE = 25
Core.SMALL_STRAIGHT_SCORE = 30
Core.LARGE_STRAIGHT_SCORE = 40
Core.YAHTZEE_SCORE = 50
Core.YAHTZEE_BONUS = 100

Core.NAMES = {
    "Ones", "Twos", "Threes", "Fours", "Fives", "Sixes",
    "Three of a kind", "Four of a kind", "Full house", "Small straight", "Large straight", "Yahtzee", "Chance",
}

local UNSCORED = Core.UNSCORED
local N = Core.CATEGORIES

-- xorshift32, as the C++. Returns the new state (an unsigned 32-bit number held in a double).
local function u32(v) return v % 4294967296 end
function Core.nextRandom(state)
    if state == 0 then state = 0x9E3779B9 end
    local s = bit.tobit(state)
    s = bit.bxor(s, bit.lshift(s, 13))
    s = bit.bxor(s, bit.rshift(s, 17))
    s = bit.bxor(s, bit.lshift(s, 5))
    return u32(s)
end

function Core.newCard()
    local card = { box = {}, bonuses = 0 }
    for i = 1, N do card.box[i] = UNSCORED end
    return card
end

--- A new game. `seed` feeds the built-in random source.
function Core.new(seed)
    local g = {
        card = { Core.newCard(), Core.newCard() },
        die = { 1, 1, 1, 1, 1 },
        held = { false, false, false, false, false },
        rolls_used = 0,
        turn = 1,            -- 1 or 2: whose card is in play
        rng = seed or 1,
    }
    if g.rng == 0 then g.rng = 1 end
    return g
end

function Core.scored(card, cat) return card.box[cat] ~= UNSCORED end

function Core.cardFull(card)
    for i = 1, N do if card.box[i] == UNSCORED then return false end end
    return true
end

function Core.over(game) return Core.cardFull(game.card[1]) and Core.cardFull(game.card[2]) end

function Core.boxesLeft(card)
    local n = 0
    for i = 1, N do if card.box[i] == UNSCORED then n = n + 1 end end
    return n
end

-- How many of each face (index 1..6) and the pip total.
local function counts(die)
    local c = { 0, 0, 0, 0, 0, 0 }
    local sum = 0
    for i = 1, 5 do
        local v = die[i]
        if v >= 1 and v <= 6 then c[v] = c[v] + 1 end
        sum = sum + v
    end
    return c, sum
end
Core.counts = counts

function Core.isYahtzee(die)
    local v = die[1]
    return die[2] == v and die[3] == v and die[4] == v and die[5] == v
end

local function longestRun(c)
    local best, run = 0, 0
    for f = 1, 6 do
        if c[f] > 0 then run = run + 1 else run = 0 end
        if run > best then best = run end
    end
    return best
end

--- What `die` would score in `cat`, ignoring whether the box is free and the Joker rules.
function Core.rawScore(die, cat)
    local c, sum = counts(die)
    if cat <= 6 then return c[cat] * cat end
    if cat == Core.THREE_KIND then
        for f = 1, 6 do if c[f] >= 3 then return sum end end
        return 0
    elseif cat == Core.FOUR_KIND then
        for f = 1, 6 do if c[f] >= 4 then return sum end end
        return 0
    elseif cat == Core.FULL_HOUSE then
        -- Five of a kind IS a full house: three of them and two of them.
        local three, two = false, false
        for f = 1, 6 do
            if c[f] >= 3 and not three then
                three = true
                if c[f] == 5 then two = true end
            elseif c[f] >= 2 then
                two = true
            end
        end
        return (three and two) and Core.FULL_HOUSE_SCORE or 0
    elseif cat == Core.SMALL_STRAIGHT then
        return longestRun(c) >= 4 and Core.SMALL_STRAIGHT_SCORE or 0
    elseif cat == Core.LARGE_STRAIGHT then
        return longestRun(c) >= 5 and Core.LARGE_STRAIGHT_SCORE or 0
    elseif cat == Core.YAHTZEE then
        return Core.isYahtzee(die) and Core.YAHTZEE_SCORE or 0
    elseif cat == Core.CHANCE then
        return sum
    end
    return 0
end

--- The most a box can hold.
function Core.maxScore(cat)
    if cat <= 6 then return cat * 5 end
    if cat == Core.THREE_KIND or cat == Core.FOUR_KIND or cat == Core.CHANCE then return 30 end
    if cat == Core.FULL_HOUSE then return 25 end
    if cat == Core.SMALL_STRAIGHT then return 30 end
    if cat == Core.LARGE_STRAIGHT then return 40 end
    if cat == Core.YAHTZEE then return 50 end
    return 0
end

-- Joker rules --------------------------------------------------------------
-- Roll a Yahtzee when the Yahtzee box is already filled and:
--  1. if it holds 50 you score a 100 bonus, whatever box you then take (a zero there earns nothing);
--  2. you must use the matching upper box if it is free;
--  3. otherwise you must use a LOWER box while any is free, where the straights and full house pay in
--     full. Only when every lower box is full may you put a zero in an upper one.

function Core.yahtzeeBonusDue(card, die)
    if not Core.isYahtzee(die) then return false end
    if card.box[Core.YAHTZEE] == UNSCORED then return false end
    return card.box[Core.YAHTZEE] ~= 0
end

function Core.jokerLive(card, die)
    return Core.isYahtzee(die) and card.box[Core.YAHTZEE] ~= UNSCORED
end

function Core.anyLowerBoxFree(card)
    for i = Core.UPPER_END + 1, N do
        if card.box[i] == UNSCORED then return true end
    end
    return false
end

--- Rule 3 is in force: Joker live and the matching upper box already used.
function Core.jokerApplies(card, die)
    if not Core.jokerLive(card, die) then return false end
    return card.box[die[1]] ~= UNSCORED
end

function Core.canScore(card, die, cat)
    if cat < 1 or cat > N then return false end
    if card.box[cat] ~= UNSCORED then return false end
    if not Core.jokerLive(card, die) then return true end
    local matching = die[1]
    if card.box[matching] == UNSCORED then return cat == matching end
    if Core.anyLowerBoxFree(card) then return cat > Core.UPPER_END end
    return true
end

--- What taking `cat` with these dice would put in the box.
function Core.scoreFor(card, die, cat)
    if Core.jokerApplies(card, die) then
        if cat == Core.FULL_HOUSE then return Core.FULL_HOUSE_SCORE end
        if cat == Core.SMALL_STRAIGHT then return Core.SMALL_STRAIGHT_SCORE end
        if cat == Core.LARGE_STRAIGHT then return Core.LARGE_STRAIGHT_SCORE end
    end
    return Core.rawScore(die, cat)
end

function Core.upperTotal(card)
    local t = 0
    for i = 1, Core.UPPER_END do
        if card.box[i] ~= UNSCORED then t = t + card.box[i] end
    end
    return t
end

function Core.bonusEarned(card)
    return Core.upperTotal(card) >= Core.UPPER_BONUS_THRESHOLD and Core.UPPER_BONUS or 0
end

function Core.total(card)
    local sum = Core.bonusEarned(card) + card.bonuses * Core.YAHTZEE_BONUS
    for i = 1, N do
        if card.box[i] ~= UNSCORED then sum = sum + card.box[i] end
    end
    return sum
end

function Core.upperShortfall(card)
    local have = Core.upperTotal(card)
    return have >= Core.UPPER_BONUS_THRESHOLD and 0 or Core.UPPER_BONUS_THRESHOLD - have
end

--- Whether 63 can still be reached with every open upper box at its best.
function Core.upperBonusStillPossible(card)
    local best = Core.upperTotal(card)
    for i = 1, Core.UPPER_END do
        if card.box[i] == UNSCORED then best = best + i * 5 end
    end
    return best >= Core.UPPER_BONUS_THRESHOLD
end

-- Turn state ----------------------------------------------------------------

--- "fresh" (nothing rolled), "rolling" (rolled, rolls left) or "spent" (three rolls used).
function Core.stage(game)
    if game.rolls_used == 0 then return "fresh" end
    return game.rolls_used < Core.ROLLS and "rolling" or "spent"
end

function Core.canRoll(game) return not Core.over(game) and game.rolls_used < Core.ROLLS end
function Core.canHold(game) return game.rolls_used > 0 and game.rolls_used < Core.ROLLS and not Core.over(game) end

--- Rolls every die that is not held. `rand(n)` (optional) returns 1..n. False when no roll is left.
function Core.roll(game, rand)
    if not Core.canRoll(game) then return false end
    local first = game.rolls_used == 0
    for i = 1, 5 do
        if first or not game.held[i] then
            if rand then
                game.die[i] = rand(6)
            else
                game.rng = Core.nextRandom(game.rng)
                game.die[i] = game.rng % 6 + 1
            end
        end
    end
    if first then for i = 1, 5 do game.held[i] = false end end
    game.rolls_used = game.rolls_used + 1
    return true
end

function Core.toggleHold(game, index)
    if not Core.canHold(game) or index < 1 or index > 5 then return false end
    game.held[index] = not game.held[index]
    return true
end

--- Which boxes a tap can take now, as a set { [cat] = true }, for the card of `seat`.
function Core.takeable(game, seat)
    local set = {}
    if Core.over(game) or game.rolls_used == 0 or game.turn ~= seat then return set end
    local card = game.card[seat]
    for i = 1, N do
        if Core.canScore(card, game.die, i) then set[i] = true end
    end
    return set
end

--- A Joker is forcing the hand: a bonus is due and the matching upper box is free.
function Core.jokerForcing(game, seat)
    if Core.over(game) or game.rolls_used == 0 or game.turn ~= seat then return false end
    local card = game.card[seat]
    if not Core.yahtzeeBonusDue(card, game.die) then return false end
    return card.box[game.die[1]] == UNSCORED
end

--- Takes a box with the current dice and passes the turn. False (and no change) if not allowed.
function Core.take(game, cat)
    if Core.over(game) or game.rolls_used == 0 then return false end
    local card = game.card[game.turn]
    if not Core.canScore(card, game.die, cat) then return false end
    if Core.yahtzeeBonusDue(card, game.die) then card.bonuses = card.bonuses + 1 end
    card.box[cat] = Core.scoreFor(card, game.die, cat)
    for i = 1, 5 do game.held[i] = false end
    game.rolls_used = 0
    game.turn = 3 - game.turn
    return true
end

--- Held dice as a list of booleans from a bitmask (bit i-1 = die i), as the C++ brain returns it.
function Core.maskToHeld(mask)
    local h = {}
    for i = 1, 5 do h[i] = bit.band(mask, bit.lshift(1, i - 1)) ~= 0 end
    return h
end

--- Whether a state could have come from real play (used to validate a saved game).
function Core.plausible(game)
    if type(game) ~= "table" or type(game.card) ~= "table" then return false end
    if game.turn ~= 1 and game.turn ~= 2 then return false end
    if type(game.rolls_used) ~= "number" or game.rolls_used < 0 or game.rolls_used > Core.ROLLS then return false end
    if type(game.die) ~= "table" or type(game.held) ~= "table" then return false end
    for i = 1, 5 do
        local d = game.die[i]
        if type(d) ~= "number" or d < 1 or d > 6 or d ~= math.floor(d) then return false end
        if type(game.held[i]) ~= "boolean" then return false end
        if game.rolls_used == 0 and game.held[i] then return false end
    end
    for p = 1, 2 do
        local card = game.card[p]
        if type(card) ~= "table" or type(card.box) ~= "table" or type(card.bonuses) ~= "number" then return false end
        for i = 1, N do
            local v = card.box[i]
            if type(v) ~= "number" then return false end
            if v ~= UNSCORED then
                if v < 0 or v > Core.maxScore(i) then return false end
                if i <= 6 then
                    if v % i ~= 0 then return false end
                elseif i == Core.FULL_HOUSE or i == Core.SMALL_STRAIGHT or i == Core.LARGE_STRAIGHT or i == Core.YAHTZEE then
                    if v ~= 0 and v ~= Core.maxScore(i) then return false end
                else
                    if v ~= 0 and v < 5 then return false end
                end
            end
        end
        if card.bonuses < 0 or card.bonuses > N - 1 then return false end
        if card.bonuses > 0 and (card.box[Core.YAHTZEE] == UNSCORED or card.box[Core.YAHTZEE] == 0) then return false end
    end
    local f1 = N - Core.boxesLeft(game.card[1])
    local f2 = N - Core.boxesLeft(game.card[2])
    if f1 ~= f2 and f1 ~= f2 + 1 then return false end
    if not Core.over(game) and game.turn ~= ((f1 == f2) and 1 or 2) then return false end
    if Core.over(game) and game.rolls_used ~= 0 then return false end
    return true
end

return Core
