--[[--
The Sea Salt & Paper opponent. Port of CrossPlay's SeaSaltBrain.

It reads an Observation (Core.observe), never the Game: the opponent's unrevealed hand and the deck are
the same fog, so it cannot cheat. No search: one marginal-value function and a handful of comparisons.
Values are in quarter-points.

Skills: BEACHCOMBER never bets (stops when clearly worth banking); NAVIGATOR estimates your hidden hand,
races the deck, and calls LAST CHANCE when the margin says it will hold.

    local Brain = require("shelf/items/seasalt/brain")
    local d = Brain.decide(Core.observe(game, seat), Brain.NAVIGATOR)
    -- d.act is one of Brain.ACT.*, d.a an index or card id, d.kind a duo kind for LAY_DUO
]]

local Core = require("shelf/items/seasalt/core")

local Brain = {}

local K, V = Core.K, Core.V
local STEP, PHASE = Core.STEP, Core.PHASE
local NO_CARD = Core.NO_CARD
local CARD_KIND = Core.CARD_KIND
local SHELL, OCTOPUS, PENGUIN, SAILOR = Core.SHELL_SCORE, Core.OCTOPUS_SCORE, Core.PENGUIN_SCORE, Core.SAILOR_SCORE

Brain.BEACHCOMBER = 0
Brain.NAVIGATOR = 1
Brain.SKILL_NAME = { [0] = "Beachcomber", [1] = "Navigator" }

Brain.ACT = {
    TAKE_DECK = 0, TAKE_PILE = 1, KEEP = 2, DISCARD_TO = 3, LAY_DUO = 4, END_TURN = 5, STOP = 6,
    LAST_CHANCE = 7, DIG_PILE = 8, DIG_CARD = 9,
}
local ACT = Brain.ACT

local QUARTER = 4
-- The mermaid chase: quarter-points added on top of the colour maths (the fourth is the whole game).
local MERMAID_CHASE = { [0] = 2, 6, 14, 400 }

local function countUnseen(obs, kind)
    local n = Core.KIND_SUPPLY[kind]
    for c = 0, 57 do
        if CARD_KIND[c] == kind and obs.view[c] ~= V.UNKNOWN then n = n - 1 end
    end
    return n
end

local function step(t, held) return (t[held + 1] or t[held] or 0) - (t[held] or 0) end

--- What one more card of this kind would add to my score, in quarter-points.
function Brain.marginalValue(obs, card)
    local kind = CARD_KIND[card]
    local quarters = 0

    if kind == K.CRAB or kind == K.BOAT or kind == K.FISH then
        local held = obs:countMine(kind)
        -- An odd count completes a pair: a point plus the effect's card advantage. An even count starts one.
        quarters = quarters + ((held % 2 == 1) and 6 or 3)
        if kind == K.BOAT and obs:countMine(K.LIGHTHOUSE) > 0 then quarters = quarters + QUARTER end
        if kind == K.FISH and obs:countMine(K.SHOAL) > 0 then quarters = quarters + QUARTER end
    elseif kind == K.SWIMMER then
        quarters = quarters + (obs:countMine(K.SHARK) > obs:countMine(K.SWIMMER) and 6 or 3)
    elseif kind == K.SHARK then
        quarters = quarters + (obs:countMine(K.SWIMMER) > obs:countMine(K.SHARK) and 6 or 3)
    elseif kind == K.SHELL then
        local held = obs:countMine(K.SHELL)
        quarters = quarters + step(SHELL, held) * QUARTER
        if held == 0 then quarters = quarters + 2 end  -- the first shell opens the ladder
    elseif kind == K.OCTOPUS then
        local held = obs:countMine(K.OCTOPUS)
        quarters = quarters + step(OCTOPUS, held) * QUARTER
        if held == 0 then quarters = quarters + 2 end
    elseif kind == K.PENGUIN then
        local held = obs:countMine(K.PENGUIN)
        quarters = quarters + step(PENGUIN, held) * QUARTER
        if obs:countMine(K.COLONY) > 0 then quarters = quarters + 2 * QUARTER end
    elseif kind == K.SAILOR then
        local held = obs:countMine(K.SAILOR)
        quarters = quarters + step(SAILOR, held) * QUARTER
        if obs:countMine(K.CAPTAIN) > 0 then quarters = quarters + 3 * QUARTER end
    elseif kind == K.MERMAID then
        local best = 0
        for i = 0, 10 do
            local n = obs:countMineColour(i)
            if n > best then best = n end
        end
        quarters = quarters + best * QUARTER + (MERMAID_CHASE[obs:countMine(K.MERMAID)] or 400)
    elseif kind == K.LIGHTHOUSE then
        quarters = quarters + obs:countMine(K.BOAT) * QUARTER + 2
    elseif kind == K.SHOAL then
        quarters = quarters + obs:countMine(K.FISH) * QUARTER + 2
    elseif kind == K.COLONY then
        quarters = quarters + 2 * obs:countMine(K.PENGUIN) * QUARTER + 2
    elseif kind == K.CAPTAIN then
        quarters = quarters + 3 * obs:countMine(K.SAILOR) * QUARTER + 2
    end

    -- The colour tiebreak: a card feeding my biggest group nudges the bonus and the mermaids.
    local inColour = obs:countMineColour(Core.CARD_COLOUR[card])
    if inColour >= 2 then quarters = quarters + 1 end
    if inColour >= 2 and obs:countMine(K.MERMAID) > 0 then quarters = quarters + 1 end
    return quarters
end
local marginalValue = Brain.marginalValue

-- The average marginal value of one fog card, in quarters.
local function averageUnseenValue(obs)
    local total, cards = 0, 0
    for k = 0, 13 do
        local n = countUnseen(obs, k)
        if n > 0 then
            total = total + n * marginalValue(obs, Core.firstCardOf(k))
            cards = cards + n
        end
    end
    return cards > 0 and math.floor(total / cards) or 0
end

-- Value of the top card of a pile (highest sequence number), or -1 when empty; also returns the card.
local function myPileValue(obs, pile)
    local bestAt, bestSeq = NO_CARD, 0
    for c = 0, 57 do
        if obs.view[c] == pile and obs.seq[c] >= bestSeq then bestSeq = obs.seq[c]; bestAt = c end
    end
    local best = -1
    if bestAt ~= NO_CARD then best = marginalValue(obs, bestAt) end
    return best, bestAt
end

local function act(a, arg, kind) return { act = a, a = arg or 0, kind = kind or K.CRAB } end

local DRAFTED_WORTH = { [0] = 0, 0, 1, 2, 4, 5, 7, 9, 11, 13, 15, 16, 18 }

--- The Navigator's estimate of the opponent's card points: their table (public) plus fog cards at what a
--- drafted hand of that size is worth.
function Brain.estimateTheirPoints(obs)
    local points = math.floor(obs:countView(V.THEIR_TABLE, K.CRAB) / 2) + math.floor(obs:countView(V.THEIR_TABLE, K.BOAT) / 2)
        + math.floor(obs:countView(V.THEIR_TABLE, K.FISH) / 2)
    local sw, sh = obs:countView(V.THEIR_TABLE, K.SWIMMER), obs:countView(V.THEIR_TABLE, K.SHARK)
    points = points + (sw < sh and sw or sh)

    if obs.theirRevealed == 1 then
        -- Revealed is not fog: count their hand for real.
        points = points + SHELL[obs:countView(V.THEIR_HAND, K.SHELL)]
        points = points + OCTOPUS[obs:countView(V.THEIR_HAND, K.OCTOPUS)]
        points = points + PENGUIN[obs:countView(V.THEIR_HAND, K.PENGUIN)]
        points = points + SAILOR[obs:countView(V.THEIR_HAND, K.SAILOR)]
        points = points + math.floor(obs:countView(V.THEIR_HAND, K.CRAB) / 2)
        points = points + math.floor(obs:countView(V.THEIR_HAND, K.FISH) / 2)
        points = points + math.floor(obs:countView(V.THEIR_HAND, K.BOAT) / 2)
        return points
    end

    local h = obs.theirHandSize
    if h < 13 then points = points + DRAFTED_WORTH[h] else points = points + 18 + math.floor(17 * (h - 12) / 10) end
    return points
end
local estimateTheirPoints = Brain.estimateTheirPoints

--- The decision this opponent makes in the state the observation describes. Always one the core accepts.
function Brain.decide(obs, skill)
    local st = obs.step
    if st == STEP.TAKE then
        local valueA = myPileValue(obs, V.PILE_A)
        local valueB = myPileValue(obs, V.PILE_B)
        local pileBest = valueA > valueB and valueA or valueB
        local pile = valueA > valueB and 0 or 1
        if obs.deckRemaining == 0 then
            if pileBest < 0 then return act(ACT.END_TURN) end  -- nothing to take
            return act(ACT.TAKE_PILE, pile)
        end
        -- Drawing two and keeping the better beats the average draw; five quarters of margin approximates that.
        if pileBest >= averageUnseenValue(obs) + 5 then return act(ACT.TAKE_PILE, pile) end
        return act(ACT.TAKE_DECK)

    elseif st == STEP.CHOOSE_KEEP then
        local v0 = obs.drawn[1] ~= NO_CARD and marginalValue(obs, obs.drawn[1]) or -1
        local v1 = obs.drawn[2] ~= NO_CARD and marginalValue(obs, obs.drawn[2]) or -1
        return act(ACT.KEEP, v1 > v0 and 1 or 0)

    elseif st == STEP.CHOOSE_PILE then
        -- Put the discard where it covers the top the opponent would most want (proxy: general value).
        local coverA = myPileValue(obs, V.PILE_A)
        local coverB = myPileValue(obs, V.PILE_B)
        return act(ACT.DISCARD_TO, coverA >= coverB and 0 or 1)

    elseif st == STEP.CRAB_PILE then
        -- The dig takes any card in the pile, so compare the piles by their best card.
        local bestA, bestB = -1, -1
        for c = 0, 57 do
            if obs.view[c] == V.PILE_A then
                local v = marginalValue(obs, c)
                if v > bestA then bestA = v end
            elseif obs.view[c] == V.PILE_B then
                local v = marginalValue(obs, c)
                if v > bestB then bestB = v end
            end
        end
        return act(ACT.DIG_PILE, bestA >= bestB and 0 or 1)

    elseif st == STEP.CRAB_PICK then
        -- Only the pile the dig chose is legal.
        local pile = obs.crabPile == 0 and V.PILE_A or V.PILE_B
        local bestCard, best = NO_CARD, -1
        for c = 0, 57 do
            if obs.view[c] == pile then
                local value = marginalValue(obs, c)
                if value > best then best = value; bestCard = c end
            end
        end
        return act(ACT.DIG_CARD, bestCard)

    elseif st == STEP.PLAY then
        -- Lay every pair whose effect can fire: each is card advantage and none moves the score. Boats first.
        if obs:countView(V.MY_HAND, K.BOAT) >= 2 then return act(ACT.LAY_DUO, 0, K.BOAT) end
        if obs:countView(V.MY_HAND, K.FISH) >= 2 and obs.deckRemaining > 0 then return act(ACT.LAY_DUO, 0, K.FISH) end
        local pilesHaveCards = myPileValue(obs, V.PILE_A) >= 0 or myPileValue(obs, V.PILE_B) >= 0
        if obs:countView(V.MY_HAND, K.CRAB) >= 2 and pilesHaveCards then return act(ACT.LAY_DUO, 0, K.CRAB) end
        -- The steal, only when it will actually take something.
        if obs:countView(V.MY_HAND, K.SWIMMER) >= 1 and obs:countView(V.MY_HAND, K.SHARK) >= 1
            and obs.theirHandSize > 0 and obs.theirRevealed == 0 then
            return act(ACT.LAY_DUO, 0, K.SWIMMER)
        end

        -- The round-ending decision, only while the phase allows it.
        if obs.phase == PHASE.PLAYING then
            local mine = obs:myPoints()
            if mine >= Core.MIN_TO_END_ROUND then
                if skill == Brain.BEACHCOMBER then
                    -- Stops when clearly worth banking; never bets.
                    if mine >= 10 or obs.deckRemaining <= 6 then return act(ACT.STOP) end
                else
                    local theirs = estimateTheirPoints(obs)
                    -- The deck running out wipes everybody, so a lead near the end is a lead to bank now.
                    if obs.deckRemaining <= 4 and mine > theirs then return act(ACT.STOP) end
                    -- Bet only with margin: the bet wins ties, but their final turn grows their hand.
                    if mine >= theirs + 3 then return act(ACT.LAST_CHANCE) end
                    if mine >= theirs and mine >= 10 then return act(ACT.STOP) end
                end
            end
        end
        return act(ACT.END_TURN)
    end
    return act(ACT.END_TURN)
end

--- Applies a decision to a game through the matching Core call. Returns ok, info (see Game:playDuo).
--- For LAY_DUO, picks the first two cards of the kind (or swimmer + shark) in the mover's hand.
function Brain.apply(game, d)
    local seat = game.turn
    if d.act == ACT.TAKE_DECK then return game:takeFromDeck()
    elseif d.act == ACT.TAKE_PILE then return game:takeFromPile(d.a)
    elseif d.act == ACT.KEEP then return game:keepDrawn(d.a)
    elseif d.act == ACT.DISCARD_TO then return game:discardTo(d.a)
    elseif d.act == ACT.LAY_DUO then
        local ka = d.kind
        local kb = d.kind == K.SWIMMER and K.SHARK or d.kind
        local a, b = NO_CARD, NO_CARD
        for c = 0, 57 do
            if game.place[c] == Core.handOf(seat) then
                local k = CARD_KIND[c]
                if k == ka and a == NO_CARD then
                    a = c
                elseif k == kb and b == NO_CARD and c ~= a then
                    b = c
                end
            end
        end
        if a == NO_CARD or b == NO_CARD then return false end
        return game:playDuo(a, b)
    elseif d.act == ACT.END_TURN then return game:endTurn()
    elseif d.act == ACT.STOP then return game:endRound(false)
    elseif d.act == ACT.LAST_CHANCE then return game:endRound(true)
    elseif d.act == ACT.DIG_PILE then return game:chooseCrabPile(d.a)
    elseif d.act == ACT.DIG_CARD then return game:takeCrabCard(d.a)
    end
    return false
end

return Brain
