--[[--
Yahtzee computer player. Port of CrossPlay's YahtzeeBrain.h.

Exact one-step expectation: for each of the 32 ways to keep dice it enumerates every outcome of
re-rolling the rest (as multisets with multinomial weights) and takes the expectation. It decides
from the card and the dice only, so it cannot see the dice it is about to roll.
]]

local Core = require("shelf/items/yahtzee/core")

local Brain = {}

-- What each box is worth later (opportunity cost of spending it), per the C++.
local BOX_WORTH = { 2, 4, 6, 8, 10, 12, 22, 13, 22, 29, 24, 17, 22 }
local UPPER_END = Core.UPPER_END
local N = Core.CATEGORIES
local UNSCORED = Core.UNSCORED

--- What taking `cat` with `die` is worth to `card`, all in (x10 integer units, as the C++).
function Brain.takeValue(card, die, cat)
    local score = Core.scoreFor(card, die, cat)
    local value = score * 10
    if cat <= UPPER_END then
        local best = Core.upperTotal(card)
        for i = 1, UPPER_END do
            if card.box[i] == UNSCORED and i ~= cat then best = best + i * 5 end
        end
        best = best + score
        if best >= Core.UPPER_BONUS_THRESHOLD then
            value = value + math.floor(score * 10 * 5 / 9)
        end
    end
    return value - BOX_WORTH[cat] * 10
end

--- Best box to take now, or nil when none is legal. Ties go to the lower index (card order).
function Brain.chooseBox(card, die)
    local best, best_value
    for i = 1, N do
        if Core.canScore(card, die, i) then
            local v = Brain.takeValue(card, die, i)
            if not best or v > best_value then best, best_value = i, v end
        end
    end
    return best
end

local function handValue(card, die)
    local best = Brain.chooseBox(card, die)
    if not best then return 0 end
    return Brain.takeValue(card, die, best)
end

-- Number of orderings of a sorted multiset of `count` faces.
local FACT = { [0] = 1, 1, 2, 6, 24, 120 }
local function orderings(faces, count)
    local result = FACT[count]
    local run = 1
    for i = 2, count + 1 do
        if i <= count and faces[i] == faces[i - 1] then
            run = run + 1
        else
            result = result / FACT[run]
            run = 1
        end
    end
    return result
end

local function popcount(m)
    local n = 0
    while m > 0 do n = n + (m % 2); m = math.floor(m / 2) end
    return n
end

--- Which dice to keep: returns a list of 5 booleans (true = keep). Exact expectation over one re-roll.
-- Ties go to keeping fewer dice, then the lower mask.
function Brain.chooseHold(card, die)
    local best_mask, best_value, seen = 0, 0, false
    local hand = { 0, 0, 0, 0, 0 }
    local rolled = { 0, 0, 0, 0, 0 }
    for mask = 0, 31 do
        local kept = 0
        for i = 1, 5 do
            if math.floor(mask / 2 ^ (i - 1)) % 2 == 1 then
                kept = kept + 1
                hand[kept] = die[i]
            end
        end
        local free = 5 - kept
        local total, weight = 0, 0
        local function visit(index, lowest)
            if index > free then
                for i = 1, free do hand[kept + i] = rolled[i] end
                local ways = orderings(rolled, free)
                total = total + handValue(card, hand) * ways
                weight = weight + ways
                return
            end
            for f = lowest, 6 do
                rolled[index] = f
                visit(index + 1, f)
            end
        end
        visit(1, 1)
        if weight > 0 then
            local value = math.floor(total * 7776 / weight)
            if not seen or value > best_value or (value == best_value and popcount(mask) < popcount(best_mask)) then
                seen, best_value, best_mask = true, value, mask
            end
        end
    end
    return Core.maskToHeld(best_mask), best_mask
end

return Brain
