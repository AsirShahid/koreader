--[[--
Hearts computer players. Pure Lua. Port of CrossPlay src/apps_local/hearts/HeartsBrain.{h,cpp}, rule for rule
(same scores, same random-number draws, so a table of computer players plays the same game as the C++).

A player takes an OBSERVATION, never the game: it holds the player's own cards, the table, the cards already
played and who has shown void, and nothing about anybody else's hand.

Two skills, like the C++:
  ROOKIE  follows suit low and dumps its highest card when void. Never tracks voids, never hunts the queen.
  SHARP   counts what has gone, reads a void seat as one that will dump the queen, eats a point trick to stop
          somebody shooting the moon, and will shoot the moon itself.

No search: a handful of rules over a value function, so a move costs well under a millisecond.
]]

local Core = require("shelf/items/hearts/core")
local Deck = require("shelf/items/solitaire/deck")

local Brain = { ROOKIE = "rookie", SHARP = "sharp" }

local NO_CARD = Core.NO_CARD
local suitOf, rankOf = Deck.suitOf, Deck.rankOf
local SPADES, HEARTS, CLUBS = Deck.SPADES, Deck.HEARTS, Deck.CLUBS
local trickRank, penaltyOf, isQueenOfSpades = Core.trickRank, Core.penaltyOf, Core.isQueenOfSpades
local QUEEN_CARD = Deck.make(SPADES, Deck.QUEEN)
local QUEEN_RANK = trickRank(QUEEN_CARD)

local function rand(rng, n)
    rng.s = Deck.nextRandom(rng.s)
    return rng.s % n
end

local function copyList(list)
    local out = {}
    for i, v in ipairs(list) do out[i] = v end
    return out
end

local function cardIndex(card) return Deck.index(card) end

-- Observation ----------------------------------------------------------------------

--- What `seat` is entitled to know. The only function that reads the game: it copies seat's own hand and the
-- public record (cards played, voids shown, scores, the table).
function Brain.observe(g, seat)
    local obs = {
        me = seat,
        hand = copyList(g.hands[seat]),
        trick = { played = copyList(g.trick.played), leader = g.trick.leader, count = g.trick.count },
        phase = g.phase,
        hearts_broken = g.hearts_broken,
        trick_number = g.trick_number,
        pass_direction = Core.passDirection(g),
        gone = {},
        shows_void = {},
        total = copyList(g.total),
        taken = copyList(g.taken),
    }
    -- What has gone is copied from the rules' record. A card still face up on the table is VISIBLE, not gone.
    for i = 0, 51 do obs.gone[i] = g.played[i] and true or false end
    for s = 1, 4 do
        if g.trick.played[s] ~= NO_CARD then obs.gone[cardIndex(g.trick.played[s])] = false end
        obs.shows_void[s] = copyList(g.void_shown[s])
    end
    return obs
end

local function wasPlayed(obs, suit, rank) return obs.gone[suit * 13 + rank] end

--- Has the queen of spades fallen? (In `gone`, or lying face up in the current trick.)
function Brain.queenGone(obs)
    if wasPlayed(obs, SPADES, Deck.QUEEN) then return true end
    for s = 1, 4 do
        if obs.trick.played[s] ~= NO_CARD and isQueenOfSpades(obs.trick.played[s]) then return true end
    end
    return false
end

local function firstTrick(obs) return obs.trick_number == 0 end

-- Helpers ------------------------------------------------------------------------------

-- Cards of `suit` somebody else still holds, from this seat's point of view.
local function outstanding(obs, suit)
    local held = 0
    for r = 0, 12 do
        if not wasPlayed(obs, suit, r) then held = held + 1 end
    end
    for i = 1, #obs.hand do
        if suitOf(obs.hand[i]) == suit then held = held - 1 end
    end
    return held < 0 and 0 or held
end

local function currentHigh(trick)
    if trick.count == 0 then return -1 end
    local led = Core.ledSuit(trick)
    local best = -1
    for s = 1, 4 do
        local card = trick.played[s]
        if card ~= NO_CARD and suitOf(card) == led then
            local r = trickRank(card)
            if r > best then best = r end
        end
    end
    return best
end

local function holdsQueen(obs) return Core.handHas(obs.hand, QUEEN_CARD) end

local function anyoneVoidIn(obs, suit)
    for s = 1, 4 do
        if s ~= obs.me and obs.shows_void[s][suit + 1] then return true end
    end
    return false
end

local function queenLoose(obs) return not Brain.queenGone(obs) and not holdsQueen(obs) end

local function lastToPlay(obs) return obs.trick.count == 3 end

-- trickRank r (0..12) back to the deck's numbering: 12 is the ace (0).
local function deckRankOf(r) return r == 12 and Deck.ACE or r + 1 end

-- Passing ------------------------------------------------------------------------------

--- How much this seat wants rid of `card` before a hand starts (bigger = pass it).
function Brain.passUrgency(obs, card)
    local suit = suitOf(card)
    local rank = trickRank(card)
    local length = Core.handCountSuit(obs.hand, suit)
    local want
    if isQueenOfSpades(card) then
        -- Keep her only behind a real wall: four or more spades below her.
        want = length >= 5 and 20 or 120
    elseif suit == SPADES and rank > QUEEN_RANK then
        want = length >= 5 and 25 or (90 + rank)
    elseif suit == HEARTS then
        want = rank >= 9 and (55 + rank * 2) or (rank * 2)
        if length <= 2 then want = want + 10 end
    else
        want = rank * 3
        if length <= 3 then want = want + (4 - length) * 12 end
        if suit == CLUBS and rank <= 2 then want = want - 25 end
    end
    return want
end

--- The three cards to pass: a list of three cards (NO_CARD entries if the hand is too short).
function Brain.decidePass(obs, skill, rng)
    local score = {}
    for i = 1, #obs.hand do
        local card = obs.hand[i]
        score[i] = (skill == Brain.SHARP) and Brain.passUrgency(obs, card) or (trickRank(card) * 4)
        score[i] = score[i] + rand(rng, 5)
    end
    local out = { NO_CARD, NO_CARD, NO_CARD }
    if #obs.hand < Core.PASS_COUNT then return out end
    local used = {}
    for pick = 1, Core.PASS_COUNT do
        local best
        for i = 1, #obs.hand do
            if not used[i] and (not best or score[i] > score[best]) then best = i end
        end
        if not best then return out end
        used[best] = true
        out[pick] = obs.hand[best]
    end
    return out
end

-- Moon ---------------------------------------------------------------------------------

--- True when this seat holds every point taken so far (at least 8) and still holds the cards to finish.
function Brain.shootingTheMoon(obs)
    local me = obs.me
    if obs.taken[me] <= 0 then return false end
    for s = 1, 4 do
        if s ~= me and obs.taken[s] > 0 then return false end
    end
    if obs.taken[me] < 8 then return false end
    -- Count my cards that nothing outstanding can beat.
    local commanding = 0
    for i = 1, #obs.hand do
        local card = obs.hand[i]
        local suit = suitOf(card)
        local rank = trickRank(card)
        local beatable = false
        for r = rank + 1, 12 do
            local dr = deckRankOf(r)
            if not wasPlayed(obs, suit, dr) and not Core.handHas(obs.hand, Deck.make(suit, dr)) then
                beatable = true
                break
            end
        end
        if not beatable then commanding = commanding + 1 end
    end
    return commanding * 2 >= #obs.hand
end

--- The seat about to shoot the moon (every point taken is theirs and enough of them), or nil.
function Brain.moonThreat(obs)
    local holder, held = nil, 0
    for s = 1, 4 do
        if obs.taken[s] > 0 then
            if holder then return nil end      -- points are split: nobody is shooting
            holder, held = s, obs.taken[s]
        end
    end
    if not holder or holder == obs.me then return nil end
    if held >= 10 or (held >= 6 and obs.trick_number >= 4) then return holder end
    return nil
end

-- Choosing a card -----------------------------------------------------------------------

local function chooseLead(obs, skill, legal, rng)
    local sharp = skill == Brain.SHARP
    local shooting = sharp and Brain.shootingTheMoon(obs)
    local best_at, best_score = 1, -1000000
    for i = 1, #legal do
        local card = legal[i]
        local suit = suitOf(card)
        local rank = trickRank(card)
        local score = 0
        if shooting then
            -- Lead the cards nothing can beat, so the points keep coming to me.
            score = score + rank * 10
            score = score + rand(rng, 7)
            if score > best_score then best_score, best_at = score, i end
        else
            -- Leading low is the whole art: a low card wins nothing and gives nothing.
            score = score + (12 - rank) * 6
            if sharp then
                -- Hunt the queen while she is out and I hold small spades; never lead above her.
                if suit == SPADES and queenLoose(obs) then
                    if rank < QUEEN_RANK then score = score + 30 else score = score - 70 end
                end
                -- Leading a suit somebody is void in hands them a free discard.
                if anyoneVoidIn(obs, suit) then score = score - 45 end
                -- Emptying a short suit early buys discards later.
                local length = Core.handCountSuit(obs.hand, suit)
                if length <= 2 and suit ~= HEARTS then score = score + 18 end
                -- A card nobody can beat is a trick I am about to win for nothing.
                local unbeatable = true
                for r = rank + 1, 12 do
                    if not wasPlayed(obs, suit, deckRankOf(r)) then unbeatable = false break end
                end
                if unbeatable and outstanding(obs, suit) > 0 then score = score - 35 end
                if suit == HEARTS then score = score - 25 end
            end
            score = score + rand(rng, 7)
            if score > best_score then best_score, best_at = score, i end
        end
    end
    return legal[best_at]
end

local function chooseFollow(obs, skill, legal, rng)
    local led = Core.ledSuit(obs.trick)
    local high = currentHigh(obs.trick)
    local on_table = Core.trickPoints(obs.trick)
    local sharp = skill == Brain.SHARP
    local threat = sharp and Brain.moonThreat(obs) or nil
    local shooting = sharp and Brain.shootingTheMoon(obs)
    local last = lastToPlay(obs)
    local best_at, best_score = 1, -1000000

    if not sharp then
        -- Follow with the lowest card, dump the highest when void.
        for i = 1, #legal do
            local card = legal[i]
            local following = suitOf(card) == led
            local rank = trickRank(card)
            local score = following and (400 - rank * 6) or (100 + rank * 6 + penaltyOf(card) * 9)
            score = score + rand(rng, 11)
            if score > best_score then best_score, best_at = score, i end
        end
        return legal[best_at]
    end

    for i = 1, #legal do
        local card = legal[i]
        local suit = suitOf(card)
        local rank = trickRank(card)
        local following = suit == led
        local would_lead = following and rank > high
        local score = 0
        if shooting then
            -- Everything inverts: win this trick, and make it worth something.
            if following then
                score = score + (would_lead and (800 + rank * 6) or rank)
            else
                score = score + 50 + (12 - rank) * 4      -- void: throw rubbish, keep the winners
            end
            score = score + rand(rng, 7)
            if score > best_score then best_score, best_at = score, i end
        else
            if following then
                if not would_lead then
                    -- Ducking: the HIGHEST card that still loses sheds a dangerous card for free.
                    score = score + 600 + rank * 4
                else
                    score = score + 200 - rank * 5 - on_table * 12
                    if last and on_table == 0 then score = score + 260 end
                    if queenLoose(obs) and led == SPADES and rank > QUEEN_RANK then score = score - 180 end
                end
                -- Stop a moon by taking a point trick on purpose.
                if threat and on_table > 0 and would_lead then score = score + 420 end
            else
                -- Void in the led suit: a discard, so throw the most dangerous thing I own.
                score = score + 100
                if isQueenOfSpades(card) then
                    score = score + 500
                elseif suit == SPADES and queenLoose(obs) and rank > QUEEN_RANK then
                    score = score + 220        -- shed the ace and king before she arrives
                elseif suit == HEARTS then
                    score = score + 60 + rank * 8
                else
                    score = score + rank * 6
                end
                -- Do not feed a shooter.
                if threat and penaltyOf(card) > 0 then score = score - 300 end
            end
            score = score + rand(rng, 7)
            if score > best_score then best_score, best_at = score, i end
        end
    end
    return legal[best_at]
end

--- The card to play. Always one the rules accept (NO_CARD only if the hand has no legal card).
function Brain.decidePlay(obs, skill, rng)
    local legal = {}
    for i = 1, #obs.hand do
        local card = obs.hand[i]
        if Core.isLegalCard(obs.hand, obs.trick, obs.hearts_broken, firstTrick(obs), card) then legal[#legal + 1] = card end
    end
    if #legal == 0 then return NO_CARD end
    if #legal == 1 then return legal[1] end
    if obs.trick.count == 0 then return chooseLead(obs, skill, legal, rng) end
    return chooseFollow(obs, skill, legal, rng)
end

return Brain
