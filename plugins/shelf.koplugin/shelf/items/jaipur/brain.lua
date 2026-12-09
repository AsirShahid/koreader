--[[--
The Jaipur computer player. Port of CrossPlay's JaipurBrain: one ply, a hand-tuned evaluation, no search.

It takes an observation (Core.observe), never the game, so it cannot see the other hand.

Skills: "merchant" plays the board in front of it; "maharaja" also races the round's end when ahead and counts
what its move leaves in the market for you.

Moves are enumerated in exactly the C++ order, and the jitter uses the same xorshift stream, so given the same
random state this picks the same move as the C++.
]]

local Core = require("shelf/items/jaipur/core")

local Brain = {}

local GOODS, SLOTS, CAMEL = Core.GOODS, Core.SLOTS, Core.CAMEL
local HAND_LIMIT = Core.HAND_LIMIT
local PILE_DEPTH, GOODS_TOKENS = Core.PILE_DEPTH, Core.GOODS_TOKENS
local sellsInPairs = Core.sellsInPairs
local MEAN = Core.MEAN_BONUS

local function handSizeOf(obs)
    local n = 0
    for g = 1, GOODS do n = n + obs.hand[g] end
    return n
end

local function marketCamelsOf(obs)
    local n = 0
    for i = 1, SLOTS do if obs.market[i] == CAMEL then n = n + 1 end end
    return n
end

-- Every way to give `need` goods out of the hand, skipping types being taken.
local function giveCombinations(obs, taken, firstGood, need, move, visit)
    if need == 0 then
        visit(move)
        return
    end
    if firstGood > GOODS then return end
    local g = firstGood
    local most = taken[g] > 0 and 0 or math.min(obs.hand[g], need)
    for n = 0, most do
        move.give[g] = n
        giveCombinations(obs, taken, g + 1, need - n, move, visit)
    end
    move.give[g] = 0
end

--- Calls visit(move) for every legal move. The move table is reused between calls: copy it to keep it.
local function forEachLegalMove(obs, visit)
    local held = handSizeOf(obs)

    -- A: take one good, only with room.
    if held < HAND_LIMIT then
        for i = 1, SLOTS do
            if obs.market[i] <= GOODS then visit({ kind = "take", slot = i }) end
        end
    end

    -- B: take every camel.
    if marketCamelsOf(obs) > 0 then visit({ kind = "camels" }) end

    -- C: sell. Diamonds, gold and silver need two.
    for g = 1, GOODS do
        local lowest = sellsInPairs(g) and 2 or 1
        for n = lowest, obs.hand[g] do visit({ kind = "sell", good = g, count = n }) end
    end

    -- D: exchange: every market subset of two or more goods against every way of paying for it.
    local move = { kind = "exchange", mask = 0, give = { 0, 0, 0, 0, 0, 0 }, camels = 0 }
    for mask = 0, 31 do
        local want = 0
        local taken = { 0, 0, 0, 0, 0, 0 }
        local usable = true
        for i = 1, SLOTS do
            if Core.maskHas(mask, i) then
                local card = obs.market[i]
                if card > GOODS then usable = false; break end
                taken[card] = taken[card] + 1
                want = want + 1
            end
        end
        if usable and want >= 2 then
            local camels = 0
            while camels <= want and camels <= obs.herd[obs.seat] do
                local need = want - camels
                if held + want - need <= HAND_LIMIT then
                    move.mask = mask
                    move.camels = camels
                    giveCombinations(obs, taken, 1, need, move, visit)
                end
                camels = camels + 1
            end
        end
    end
end

local function copyMove(m)
    local give
    if m.give then give = { m.give[1], m.give[2], m.give[3], m.give[4], m.give[5], m.give[6] } end
    return { kind = m.kind, slot = m.slot, good = m.good, count = m.count, mask = m.mask, give = give, camels = m.camels }
end

--- Every legal move from an observation (also what the screen allows), as a list of fresh tables.
function Brain.legalMoves(obs)
    local out = {}
    forEachLegalMove(obs, function(m) out[#out + 1] = copyMove(m) end)
    return out
end

-- What the cards in hand fetch if sold right now.
local function handValue(obs)
    local total = 0
    for g = 1, GOODS do
        local depth = obs.goodsDepth[g]
        for _i = 1, obs.hand[g] do
            if depth >= PILE_DEPTH[g] then break end
            total = total + GOODS_TOKENS[g][depth + 1]
            depth = depth + 1
        end
    end
    return total
end

--- What a position is worth to obs.seat, in rupees-ish units (scaled by 16).
function Brain.evaluate(obs)
    local me = obs.seat
    local them = 3 - me
    local score = (obs.yourGoodsRupees + obs.yourBonusRupees) * 16
    score = score - obs.theirGoodsRupees * 16
    score = score - obs.theirBonusCount * math.floor((MEAN[1] + MEAN[2] + MEAN[3]) / 3) * 16
    score = score + handValue(obs) * 11
    for g = 1, GOODS do
        local n = obs.hand[g]
        if n >= 5 then
            score = score + MEAN[3] * 14
        elseif n == 4 then
            score = score + MEAN[2] * 12
        elseif n == 3 then
            score = score + MEAN[1] * 10
        elseif n == 2 and not sellsInPairs(g) then
            score = score + 6
        end
    end
    local lead = obs.herd[me] - obs.herd[them]
    if lead > 0 then
        score = score + Core.CAMEL_TOKEN * 16
    elseif lead == 0 then
        score = score + Core.CAMEL_TOKEN * 6
    elseif lead >= -2 then
        score = score + Core.CAMEL_TOKEN * 3
    end
    score = score + math.min(obs.herd[me], 5) * 4
    score = score + (HAND_LIMIT - handSizeOf(obs)) * 3
    return score
end

--- Picks the move this opponent would play. `rng` is a table { s = uint32 state } that is advanced.
-- Always legal for the game the observation came from.
function Brain.chooseMove(obs, skill, rng)
    local bestMove, bestScore
    local maharaja = skill == "maharaja"
    local nextRandom = Core.nextRandom
    forEachLegalMove(obs, function(move)
        local nextObs = Core.after(obs, move)
        local score = Brain.evaluate(nextObs)
        if maharaja then
            local ahead = (nextObs.yourGoodsRupees + nextObs.yourBonusRupees) - nextObs.theirGoodsRupees
            if nextObs.emptyPiles > obs.emptyPiles then score = score + (ahead > 0 and 40 or -40) end
            local gift = 0
            for i = 1, SLOTS do
                local card = nextObs.market[i]
                if card <= GOODS then
                    local d = nextObs.goodsDepth[card]
                    gift = gift + GOODS_TOKENS[card][d < PILE_DEPTH[card] and d + 1 or PILE_DEPTH[card]]
                end
            end
            score = score - gift * 2
        end
        rng.s = nextRandom(rng.s)
        score = score + rng.s % 7
        if bestMove == nil or score > bestScore then
            bestMove = copyMove(move)
            bestScore = score
        end
    end)
    if bestMove == nil then return Core.takeCamels() end
    return bestMove
end

return Brain
