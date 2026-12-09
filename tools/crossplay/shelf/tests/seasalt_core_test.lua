-- Pure-logic tests for Sea Salt & Paper: rules, scoring, observation wall, computer player, and a
-- replay of whole matches recorded from the CrossPlay C++ (gen/seasalt/ref_vectors.lua).
--   tools/crossplay/shelf/run_core_test.sh tools/crossplay/shelf/tests/seasalt_core_test.lua
local Core = require("shelf/items/seasalt/core")
local Brain = require("shelf/items/seasalt/brain")
local T = require("testlib")

local K, P, STEP, PHASE, V = Core.K, Core.P, Core.STEP, Core.PHASE, Core.V
local NO_CARD, NO_SEAT = Core.NO_CARD, Core.NO_SEAT
local ACT = Brain.ACT

-- The C++ reference vectors live next to the generator, relative to this file.
local here = debug.getinfo(1, "S").source:match("^@(.*)/[^/]*$") or "."
local ref = dofile(here .. "/../gen/seasalt/ref_vectors.lua")

-- deterministic test randomness (xorshift, as the C++ host tests)
local rs = 20260810
local function rnd()
    rs = Core.nextRandom(rs)
    return rs
end

local function giveTo(g, seat, kind, n)
    local placed = 0
    for c = 0, 57 do
        if placed < n and Core.kindOf(c) == kind then
            g.place[c] = Core.handOf(seat)
            g.seq[c] = 0
            placed = placed + 1
        end
    end
    return placed == n
end

local function emptyTable()
    local g = Core.new()
    g:deal(12345, 0)
    for c = 0, 57 do g.place[c] = P.DECK; g.seq[c] = 0 end
    return g
end

-- Conservation: every card exists once, in one place; piles have order; limbo is exactly named.
local function conserved(g)
    local per = {}
    for p = 0, 7 do per[p] = 0 end
    for c = 0, 57 do
        local p = g.place[c]
        if p == nil or p < 0 or p > 7 then return false, "bad place " .. tostring(c) end
        per[p] = per[p] + 1
        local inPile = p == P.PILEA or p == P.PILEB
        if inPile ~= (g.seq[c] ~= 0) then return false, "seq/pile mismatch card " .. c end
    end
    local limbo = 0
    for c = 0, 57 do
        if g.place[c] == P.DRAWN then
            limbo = limbo + 1
            if not (c == g.drawn[1] or c == g.drawn[2] or c == g.pendingDiscard) then return false, "unnamed limbo " .. c end
        end
    end
    local named = (g.drawn[1] ~= NO_CARD and 1 or 0) + (g.drawn[2] ~= NO_CARD and 1 or 0) + (g.pendingDiscard ~= NO_CARD and 1 or 0)
    if limbo ~= named then return false, "limbo count" end
    for pile = 0, 1 do
        local top = g:pileTop(pile)
        if g:pileSize(pile) == 0 then
            if top ~= NO_CARD then return false, "empty pile top" end
        else
            for c = 0, 57 do
                if g.place[c] == Core.pileAt(pile) and c ~= top and g.seq[c] >= g.seq[top] then return false, "pile order" end
            end
        end
    end
    for s = 0, 1 do
        for c = 0, 57 do
            if g.place[c] == Core.tableOf(s) and not Core.isDuo(Core.kindOf(c)) then return false, "non-duo on table" end
        end
        local tb = Core.tableOf(s)
        if g:countIn(tb, K.CRAB) % 2 ~= 0 or g:countIn(tb, K.BOAT) % 2 ~= 0 or g:countIn(tb, K.FISH) % 2 ~= 0
            or g:countIn(tb, K.SWIMMER) ~= g:countIn(tb, K.SHARK) then
            return false, "table holds a split pair"
        end
    end
    local inDeck = 0
    for c = 0, 57 do if g.place[c] == P.DECK then inDeck = inDeck + 1 end end
    if inDeck ~= 58 - g.deckNext then return false, "deck cursor" end
    for i = g.deckNext, 57 do
        if g.place[g.order[i]] ~= P.DECK then return false, "dealt card still in order" end
    end
    return true
end

-- ---------------------------------------------------------------- data
do
    local perKind, perColour = {}, {}
    for k = 0, 13 do perKind[k] = 0 end
    for i = 0, 10 do perColour[i] = 0 end
    for c = 0, 57 do
        perKind[Core.kindOf(c)] = perKind[Core.kindOf(c)] + 1
        perColour[Core.colourOf(c)] = perColour[Core.colourOf(c)] + 1
    end
    local ok = true
    for k = 0, 13 do ok = ok and perKind[k] == Core.KIND_SUPPLY[k] end
    T.ok(ok, "card faces match the supply (9 crab, 8 boat, 7 fish, 5 swimmer, 5 shark, 6 shell, 5 turtle, 3 gull, 2 sailor, 4 mermaid, 4 multipliers)")
    local sum = 0
    for k = 0, 13 do sum = sum + perKind[k] end
    T.eq(sum, 58, "58 cards")
    ok = true
    for i = 0, 10 do ok = ok and perColour[i] == Core.COLOUR_SUPPLY[i] end
    T.ok(ok, "colour counts match the distribution card (9,9,8,8,6,4,4,4,3,2,1)")
    T.eq(Core.KIND_NAME[6] .. "/" .. Core.KIND_NAME[7] .. "/" .. Core.KIND_NAME[12], "Turtle/Gull/Nest", "device names for octopus, penguin, colony")
    T.eq(#ref.shuffles, 8, "reference shuffles loaded")
    T.eq(#ref.matches, 48, "reference matches loaded")
end

-- ---------------------------------------------------------------- the C++ shuffle, card for card
do
    local all = true
    for _i, s in ipairs(ref.shuffles) do
        local order = Core.shuffled(s.seed)
        for i = 0, 57 do
            if order[i] ~= s.order[i + 1] then all = false end
        end
    end
    T.ok(all, "shuffle order equals the C++ for 8 seeds (xorshift32 port is exact)")
    for seed = 1, 100 do
        local g = Core.new()
        g:deal(seed * 2654435 + 1, 0)
        local seen, ok = {}, true
        for i = 0, 57 do
            local c = g:cardAt(i)
            if seen[c] then ok = false end
            seen[c] = true
        end
        if not ok or not conserved(g) or g:pileSize(0) ~= 1 or g:pileSize(1) ~= 1 or g:handSize(0) ~= 0
            or g:deckRemaining() ~= 56 then
            all = false
        end
    end
    T.ok(all, "every deal is a permutation, turns up exactly two piles and deals no hands")
end

-- ---------------------------------------------------------------- scoring against the C++
do
    local bad = 0
    for _i, h in ipairs(ref.hands) do
        local g = Core.new()
        for c = 0, 57 do
            g.place[c] = tonumber(h.places:sub(c + 1, c + 1))
            g.seq[c] = 0
        end
        if g:cardPoints(0) ~= h.pts[1] or g:cardPoints(1) ~= h.pts[2] or g:colourBonus(0) ~= h.bonus[1]
            or g:colourBonus(1) ~= h.bonus[2] then
            bad = bad + 1
        end
    end
    T.eq(bad, 0, "card points and colour bonus equal the C++ on 300 random hands")
end

-- ---------------------------------------------------------------- scoring rules
do
    local tables = {
        { K.SHELL, { [0] = 0, 0, 2, 4, 6, 8, 10 }, 6 },
        { K.OCTOPUS, { [0] = 0, 0, 3, 6, 9, 12 }, 5 },
        { K.PENGUIN, { [0] = 0, 1, 3, 5 }, 3 },
        { K.SAILOR, { [0] = 0, 0, 5 }, 2 },
    }
    local ok = true
    for _i, t in ipairs(tables) do
        for n = 0, t[3] do
            local g = emptyTable()
            giveTo(g, 0, t[1], n)
            if g:cardPoints(0) ~= t[2][n] then ok = false end
        end
    end
    T.ok(ok, "collector tables: shell 0-2-4-6-8-10, turtle 0-3-6-9-12, gull 1-3-5, sailors 0-5")

    ok = true
    for _i, d in ipairs({ { K.CRAB, 9 }, { K.BOAT, 8 }, { K.FISH, 7 } }) do
        for n = 0, d[2] do
            local g = emptyTable()
            giveTo(g, 0, d[1], n)
            if g:cardPoints(0) ~= math.floor(n / 2) then ok = false end
        end
    end
    T.ok(ok, "crab, boat and fish: 1 point per pair, an odd one scores nothing")
    ok = true
    for sw = 0, 5 do
        for sh = 0, 5 do
            local g = emptyTable()
            giveTo(g, 0, K.SWIMMER, sw)
            giveTo(g, 0, K.SHARK, sh)
            if g:cardPoints(0) ~= math.min(sw, sh) then ok = false end
        end
    end
    T.ok(ok, "swimmer+shark: 1 point per combination (the smaller count)")

    local g = emptyTable()
    giveTo(g, 0, K.LIGHTHOUSE, 1)
    T.eq(g:cardPoints(0), 0, "lighthouse alone is worth 0")
    giveTo(g, 0, K.BOAT, 3)
    T.eq(g:cardPoints(0), 3 + 1, "lighthouse: 1 per boat, plus the boat pair")
    g = emptyTable(); giveTo(g, 0, K.SHOAL, 1); giveTo(g, 0, K.FISH, 5)
    T.eq(g:cardPoints(0), 5 + 2, "shoal: 1 per fish, plus two fish pairs")
    g = emptyTable(); giveTo(g, 0, K.COLONY, 1); giveTo(g, 0, K.PENGUIN, 3)
    T.eq(g:cardPoints(0), 6 + 5, "nest: 2 per gull, plus the gull collection")
    g = emptyTable(); giveTo(g, 0, K.CAPTAIN, 1); giveTo(g, 0, K.SAILOR, 2)
    T.eq(g:cardPoints(0), 6 + 5, "captain: 3 per sailor, plus the sailor pair")

    -- duos count in hand or on the table alike
    g = emptyTable()
    giveTo(g, 0, K.BOAT, 4)
    local before = g:cardPoints(0)
    for c = 0, 57 do if g.place[c] == P.HAND0 then g.place[c] = P.TABLE0 end end
    T.eq(g:cardPoints(0), before, "laying duos down does not change the score")

    -- mermaids: each takes a different colour; n mermaids = the n largest colour groups
    local trials_ok = true
    for _t = 1, 400 do
        local gg = emptyTable()
        for c = 0, 57 do
            if rnd() % 3 == 0 then gg.place[c] = P.HAND0 end
        end
        local mer = gg:countHeld(0, K.MERMAID)
        if mer > 0 then
            local per = {}
            for i = 0, 10 do per[i] = gg:countHeldColour(0, i) end
            local expected = 0
            for _i = 1, mer do
                local best, at = 0, -1
                for i = 0, 10 do if per[i] > best then best = per[i]; at = i end end
                if at < 0 then break end
                expected = expected + best
                per[at] = 0
            end
            local without = gg:copy()
            for c = 0, 57 do if Core.kindOf(c) == K.MERMAID then without.place[c] = P.DECK end end
            if gg:cardPoints(0) - without:cardPoints(0) ~= expected then trials_ok = false end
        end
        local rows, sum = gg:parts(0), 0
        for _i, row in ipairs(rows) do sum = sum + row.points end
        if sum ~= gg:cardPoints(0) then trials_ok = false end
    end
    T.ok(trials_ok, "mermaids take distinct colours (n largest groups) and the breakdown adds up to the card points")

    local bonus_ok = true
    for _t = 1, 300 do
        local gg = emptyTable()
        for c = 0, 57 do if rnd() % 4 == 0 then gg.place[c] = P.HAND1 end end
        local best = 0
        for i = 0, 10 do best = math.max(best, gg:countHeldColour(1, i)) end
        if gg:colourBonus(1) ~= best then bonus_ok = false end
    end
    T.ok(bonus_ok, "colour bonus is the size of the largest colour group")
end

-- ---------------------------------------------------------------- ending a round
do
    local function setup(a, b)
        local g = emptyTable()
        for _i, spec in ipairs(a) do giveTo(g, 0, spec[1], spec[2]) end
        for _i, spec in ipairs(b) do giveTo(g, 1, spec[1], spec[2]) end
        g.turn = 0
        g.step = STEP.PLAY
        return g
    end

    local g = setup({ { K.SHELL, 4 }, { K.CRAB, 2 } }, { { K.OCTOPUS, 3 } })
    T.eq(g:cardPoints(0), 7, "7 points: just enough to end a round")
    T.ok(g:mayEndRound(0), "may end at exactly 7")
    T.ok(g:endRound(false), "STOP accepted")
    T.eq(g.phase, PHASE.ROUND_OVER, "STOP ends the round")
    T.eq(g:roundScore(0) .. "/" .. g:roundScore(1), "7/6", "STOP: everybody scores their cards, no colour bonus")
    T.eq(g.score[1] .. "/" .. g.score[2], "7/6", "STOP banks the scores")

    g = setup({ { K.SHELL, 4 } }, {})
    T.eq(g:cardPoints(0), 6, "6 points")
    T.ok(not g:mayEndRound(0) and not g:endRound(false) and not g:endRound(true), "cannot end the round below 7")
    T.eq(g.phase, PHASE.PLAYING, "round still on")

    g = setup({ { K.SHELL, 5 } }, { { K.OCTOPUS, 2 } })
    local cards, bonus, oppBonus = g:cardPoints(0), g:colourBonus(0), g:colourBonus(1)
    T.ok(g:endRound(true), "LAST CHANCE accepted")
    T.eq(g.phase, PHASE.LAST_CHANCE, "phase is last chance")
    T.eq(g.turn, 1, "the opponent owes one more turn")
    g.step = STEP.PLAY
    T.ok(g:endTurn(), "opponent ends their final turn")
    T.ok(g:betWon(), "bet won")
    T.eq(g:roundScore(0), cards + bonus, "bet won: ender scores cards plus bonus")
    T.eq(g:roundScore(1), oppBonus, "bet won: opponent scores only their bonus")

    g = setup({ { K.SHELL, 4 }, { K.CRAB, 2 } }, { { K.OCTOPUS, 5 } })
    bonus = g:colourBonus(0)
    local oppCards = g:cardPoints(1)
    g:endRound(true)
    g.step = STEP.PLAY
    g:endTurn()
    T.ok(not g:betWon(), "bet lost")
    T.eq(g:roundScore(0), bonus, "bet lost: ender scores only the bonus")
    T.eq(g:roundScore(1), oppCards, "bet lost: opponent scores their cards, no bonus")

    g = setup({ { K.SHELL, 5 } }, { { K.PENGUIN, 3 }, { K.FISH, 6 } })
    T.eq(g:cardPoints(0), g:cardPoints(1), "a tie")
    g:endRound(true)
    g.step = STEP.PLAY
    g:endTurn()
    T.ok(g:betWon(), "a tie goes to the ender")

    -- revealed hands cannot be stolen from
    g = setup({ { K.SWIMMER, 1 }, { K.SHARK, 1 } }, { { K.OCTOPUS, 4 } })
    g.revealed[2] = 1
    local theirHand, mine = g:handSize(1), g:handSize(0)
    T.ok(g:playDuo(Core.firstCardOf(K.SWIMMER), Core.firstCardOf(K.SHARK)), "play swimmer and shark")
    T.eq(g:handSize(1), theirHand, "a revealed hand cannot be stolen from")
    T.eq(g:handSize(0), mine - 2, "the pair left the hand")

    -- the steal takes a card from the other hand
    g = setup({ { K.SWIMMER, 1 }, { K.SHARK, 1 } }, { { K.OCTOPUS, 4 } })
    local ok, info = g:playDuo(Core.firstCardOf(K.SWIMMER), Core.firstCardOf(K.SHARK))
    T.ok(ok and info.stolen ~= nil and g.place[info.stolen] == P.HAND0, "swimmer+shark steals a card into my hand")
    T.eq(g:handSize(1), 3, "the victim lost one card")

    -- four mermaids win on arrival
    g = emptyTable()
    giveTo(g, 0, K.MERMAID, 3)
    g.turn, g.step = 0, STEP.TAKE
    local fourth = Core.firstCardOf(K.MERMAID) + 3
    g.place[fourth] = P.PILEA
    g.seq[fourth] = g.seqNext
    g.seqNext = g.seqNext + 1
    T.ok(g:takeFromPile(0), "take the fourth mermaid")
    T.eq(g.phase, PHASE.GAME_OVER, "four mermaids end the game at once")
    T.eq(g:matchWinner(), 0, "holder of four mermaids wins")
end

-- ---------------------------------------------------------------- the turn, step by step
do
    local g = Core.new()
    g:newGame(777, 0)
    T.eq(g.step, STEP.TAKE, "a turn starts at Take")
    T.ok(not g:keepDrawn(0) and not g:discardTo(0) and not g:endTurn() and not g:endRound(false), "only Take actions at Take")
    local d0, d1 = g.order[2], g.order[3]
    T.ok(g:takeFromDeck(), "draw two")
    T.eq(g.step, STEP.CHOOSE_KEEP, "keep one of two")
    T.ok(g.place[d0] == P.DRAWN and g.place[d1] == P.DRAWN and conserved(g), "the two are in limbo and the books balance")
    T.ok(not g:takeFromDeck() and not g:takeFromPile(0), "no second take mid-draw")
    T.ok(g:keepDrawn(1), "keep the second")
    T.eq(g.place[d1], P.HAND0, "the kept card is in hand")
    T.eq(g.step, STEP.CHOOSE_PILE, "both piles have cards: choose where the other goes")
    T.ok(g:discardTo(1), "discard to pile B")
    T.eq(g:pileTop(1), d0, "the rejected card tops pile B")
    T.eq(g.step, STEP.PLAY, "now the play step")
    T.ok(g:endTurn(), "end turn")
    T.eq(g.turn, 1, "the other player moves")

    -- empty pile takes the discard without asking
    g = Core.new(); g:newGame(777, 0)
    local top = g:pileTop(0)
    g:takeFromPile(0)
    T.eq(g.step, STEP.PLAY, "taking a pile top goes straight to Play")
    g:endTurn()
    T.ok(g:takeFromDeck(), "opponent draws two")
    g:keepDrawn(0)
    T.eq(g.step, STEP.PLAY, "an empty pile takes the discard automatically")
    T.eq(g:pileSize(0), 1, "the empty pile got the card")
    T.ok(g.place[top] == P.HAND0, "the taken card moved to hand")

    -- boat extra turn, fish draw, crab dig
    g = emptyTable(); g:deal(4242, 0)
    for c = 0, 57 do g.place[c] = P.DECK; g.seq[c] = 0 end
    g.deckNext = 0
    giveTo(g, 0, K.BOAT, 2)
    g.turn, g.step = 0, STEP.PLAY
    g:playDuo(Core.firstCardOf(K.BOAT), Core.firstCardOf(K.BOAT) + 1)
    T.eq(g.extraTurns, 1, "boat pair grants an extra turn")
    g:endTurn()
    T.ok(g.turn == 0 and g.step == STEP.TAKE and g.extraTurns == 0, "the same player takes another turn")

    g = Core.new(); g:newGame(31, 0)
    local deckBefore = g:deckRemaining()
    for _i, c in ipairs({ Core.firstCardOf(K.FISH), Core.firstCardOf(K.FISH) + 1 }) do
        g.place[c] = P.HAND0
    end
    g.step = STEP.PLAY
    local ok2, info2 = g:playDuo(Core.firstCardOf(K.FISH), Core.firstCardOf(K.FISH) + 1)
    T.ok(ok2 and info2.drew ~= nil and g.place[info2.drew] == P.HAND0, "fish pair draws the top card into hand")
    T.eq(g:deckRemaining(), deckBefore - 1, "the deck shrank by one")

    g = Core.new(); g:newGame(31, 0)
    for _i, c in ipairs({ Core.firstCardOf(K.CRAB), Core.firstCardOf(K.CRAB) + 1 }) do
        if g.place[c] ~= P.DECK then g.place[c] = P.DECK end
        g.place[c] = P.HAND0
    end
    g.step = STEP.PLAY
    T.ok(g:playDuo(Core.firstCardOf(K.CRAB), Core.firstCardOf(K.CRAB) + 1), "crab pair played")
    T.eq(g.step, STEP.CRAB_PILE, "crabs ask which pile to dig")
    local pile = g:pileSize(0) > 0 and 0 or 1
    T.ok(g:chooseCrabPile(pile), "choose a pile")
    T.eq(g.step, STEP.CRAB_PICK, "pick a card out of it")
    local inPile = g:pileCards(pile)
    T.ok(not g:takeCrabCard(g:pileCards(1 - pile)[1] or 0) or g:pileSize(1 - pile) == 0, "cannot take from the other pile")
    T.ok(g:takeCrabCard(inPile[1]), "take the card")
    T.eq(g.step, STEP.PLAY, "back to Play")

    -- an unmatched pair is refused
    g = emptyTable(); g.turn, g.step = 0, STEP.PLAY
    giveTo(g, 0, K.CRAB, 1); giveTo(g, 0, K.BOAT, 1)
    T.ok(not g:playDuo(Core.firstCardOf(K.CRAB), Core.firstCardOf(K.BOAT)), "crab and boat do not pair")
    T.ok(not g:playDuo(Core.firstCardOf(K.CRAB), Core.firstCardOf(K.CRAB)), "a card does not pair with itself")
end

-- ---------------------------------------------------------------- deck out
do
    -- deck runs out at the end of a turn: round over, nobody scores
    local g = Core.new(); g:newGame(99, 0)
    g.deckNext = 58
    for c = 0, 57 do if g.place[c] == P.DECK then g.place[c] = P.HAND1 end end
    g.turn, g.step = 0, STEP.PLAY
    local before = { g.score[1], g.score[2] }
    T.ok(g:endTurn(), "end the turn with the deck empty")
    T.eq(g.phase, PHASE.ROUND_OVER, "deck empty at end of turn ends the round")
    T.eq(g.ender, NO_SEAT, "nobody ended it")
    T.eq(g:roundScore(0) + g:roundScore(1), 0, "nobody scores")
    T.eq(g.score[1] .. g.score[2], before[1] .. before[2], "banked scores unchanged")
    g:nextRound(5)
    T.eq(g.turn, 1, "the other player starts the next round after a deck-out")
    T.eq(g.round, 2, "round counter advances")

    -- one card left: straight to hand
    g = Core.new(); g:newGame(99, 0)
    g.deckNext = 57
    T.ok(g:takeFromDeck(), "draw the last card")
    T.eq(g.step, STEP.PLAY, "a single last card goes straight to hand")

    -- nothing to take: turn passes
    g = Core.new(); g:newGame(99, 0)
    g.deckNext = 58
    for p = 0, 1 do
        for c = 0, 57 do if g.place[c] == Core.pileAt(p) then g.place[c] = P.HAND1; g.seq[c] = 0 end end
    end
    T.ok(not g:canTake(), "nothing to take")
    T.ok(g:endTurn(), "a turn with nothing to take can be ended")

    -- game over at 40, tie goes to whoever played last
    g = emptyTable()
    giveTo(g, 0, K.SHELL, 5)
    g.turn, g.step, g.roundStarter = 0, STEP.PLAY, 0
    g.score = { 35, 40 }
    g:endRound(false)
    T.eq(g.phase, PHASE.GAME_OVER, "reaching 40 ends the game")
    T.eq(g.score[1], 43, "banked 8 on top of 35")
    T.eq(g:matchWinner(), 0, "43 beats 40")
    g = emptyTable()
    giveTo(g, 0, K.SHELL, 5)
    g.turn, g.step, g.roundStarter = 0, STEP.PLAY, 0
    g.score = { 32, 40 }
    g:endRound(false)
    T.eq(g.score[1] .. "/" .. g.score[2], "40/40", "tie on 40")
    T.eq(g:matchWinner(), 1, "a tie goes to whoever went last in the final round")
end

-- ---------------------------------------------------------------- the observation wall
local function wallHolds(g, seat)
    local obs = Core.observe(g, seat)
    local revealed = g.revealed[(1 - seat) + 1] == 1
    local fog = 0
    for c = 0, 57 do
        local v = obs.view[c]
        if g.place[c] == Core.handOf(1 - seat) and not revealed and v ~= V.UNKNOWN then return false, "hand leaked" end
        if g.place[c] == P.DECK and v ~= V.UNKNOWN then return false, "deck leaked" end
        if v == V.UNKNOWN then fog = fog + 1 end
        if g.place[c] == P.DRAWN and g.turn ~= seat and v ~= V.UNKNOWN then return false, "their draw leaked" end
    end
    local expected = g:deckRemaining() + (revealed and 0 or g:handSize(1 - seat))
    if g.turn ~= seat then
        for c = 0, 57 do if g.place[c] == P.DRAWN then expected = expected + 1 end end
    end
    if fog ~= expected then return false, "fog size " .. fog .. " vs " .. expected end
    if obs:myPoints() ~= g:cardPoints(seat) then return false, "points differ" end
    return true
end

-- ---------------------------------------------------------------- the computer player vs the C++
do
    local mismatches, decisions, matchesDone = 0, 0, 0
    local firstBad
    local maxCpu, totalCpu = 0, 0
    for mi, m in ipairs(ref.matches) do
        local g = Core.new()
        g:newGame(m.seed, m.starter)
        local list = {}
        for a, b, c in m.decisions:gmatch("(%d+),(%d+),(%d+);") do list[#list + 1] = { tonumber(a), tonumber(b), tonumber(c) } end
        local at, dealAt = 1, 1
        local guard = 0
        while g.phase ~= PHASE.GAME_OVER and guard < 8000 do
            guard = guard + 1
            if g.phase == PHASE.ROUND_OVER then
                local nd = m.deals[dealAt]
                dealAt = dealAt + 1
                if not nd then mismatches = mismatches + 1; break end
                local expectStarter = g.ender ~= NO_SEAT and (1 - g.ender) or (1 - g.roundStarter)
                if expectStarter ~= nd[2] then mismatches = mismatches + 1; firstBad = firstBad or ("starter, match " .. mi) end
                g:nextRound(nd[1])
            else
                local skill = g.turn == 0 and m.skills[1] or m.skills[2]
                local t0 = os.clock()
                local d = Brain.decide(Core.observe(g, g.turn), skill)
                local dt = os.clock() - t0
                totalCpu = totalCpu + dt
                if dt > maxCpu then maxCpu = dt end
                local want = list[at]
                at = at + 1
                decisions = decisions + 1
                if not want or d.act ~= want[1] or d.a ~= want[2] or d.kind ~= want[3] then
                    mismatches = mismatches + 1
                    firstBad = firstBad or string.format("match %d decision %d: got %d,%d,%d want %s", mi, at - 1, d.act, d.a, d.kind,
                        want and table.concat(want, ",") or "none")
                    break
                end
                if not Brain.apply(g, d) then mismatches = mismatches + 1; firstBad = firstBad or "refused"; break end
            end
        end
        if g.score[1] ~= m.final[1] or g.score[2] ~= m.final[2] or g:matchWinner() ~= m.winner
            or g:mermaidsHeld(0) ~= m.mermaids[1] or g:mermaidsHeld(1) ~= m.mermaids[2] or at ~= #list + 1 then
            mismatches = mismatches + 1
            firstBad = firstBad or ("match " .. mi .. " ended " .. g.score[1] .. "-" .. g.score[2] .. " want " .. m.final[1] .. "-" .. m.final[2])
        else
            matchesDone = matchesDone + 1
        end
    end
    T.eq(mismatches, 0, "computer players make exactly the C++'s decisions in 48 recorded matches (" .. decisions .. " decisions)" .. (firstBad and (" first: " .. firstBad) or ""))
    T.eq(matchesDone, 48, "all 48 matches end with the same scores, winner and mermaid counts as the C++")
    print(string.format("TIME decide: max %.4fs, mean %.5fs over %d decisions", maxCpu, totalCpu / math.max(1, decisions), decisions))
    T.ok(maxCpu < 0.3, "each computer decision is under 0.3 s of CPU")
end

-- ---------------------------------------------------------------- soak: random legal play keeps the books
do
    local function randomAction(g)
        local seat = g.turn
        local st = g.step
        if st == STEP.TAKE then
            local deck = g:deckRemaining() > 0
            local piles = {}
            for p = 0, 1 do if g:pileTop(p) ~= NO_CARD then piles[#piles + 1] = p end end
            if not deck and #piles == 0 then return g:endTurn() end
            if deck and (#piles == 0 or rnd() % 2 == 1) then return g:takeFromDeck() end
            return g:takeFromPile(piles[rnd() % #piles + 1])
        elseif st == STEP.CHOOSE_KEEP then return g:keepDrawn(rnd() % 2)
        elseif st == STEP.CHOOSE_PILE then return g:discardTo(rnd() % 2)
        elseif st == STEP.CRAB_PILE then
            local piles = {}
            for p = 0, 1 do if g:pileSize(p) > 0 then piles[#piles + 1] = p end end
            return g:chooseCrabPile(piles[rnd() % #piles + 1])
        elseif st == STEP.CRAB_PICK then
            local cards = g:pileCards(g.crabPile)
            return g:takeCrabCard(cards[rnd() % #cards + 1])
        else
            if rnd() % 3 ~= 0 then
                for _i, k in ipairs({ K.CRAB, K.BOAT, K.FISH }) do
                    if g:playablePairs(seat, k) > 0 then
                        local a, b
                        for c = 0, 57 do
                            if g.place[c] == Core.handOf(seat) and Core.kindOf(c) == k then
                                if not a then a = c elseif not b then b = c end
                            end
                        end
                        return g:playDuo(a, b)
                    end
                end
                if g:playablePairs(seat, K.SWIMMER) > 0 then
                    local sw, sh
                    for c = 0, 57 do
                        if g.place[c] == Core.handOf(seat) then
                            if Core.kindOf(c) == K.SWIMMER and not sw then sw = c end
                            if Core.kindOf(c) == K.SHARK and not sh then sh = c end
                        end
                    end
                    return g:playDuo(sw, sh)
                end
            end
            if g.phase == PHASE.PLAYING and g:mayEndRound(seat) and rnd() % 12 == 0 then return g:endRound(rnd() % 2 == 0) end
            return g:endTurn()
        end
    end

    local bad, reason = 0, nil
    local deckOuts, stops, bets, mermaidWins, matches = 0, 0, 0, 0, 0
    for _m = 1, 150 do
        local g = Core.new()
        g:newGame(rnd() % 4294967295 + 1, rnd() % 2)
        local guard = 0
        while g.phase ~= PHASE.GAME_OVER and guard < 4000 do
            guard = guard + 1
            if g.phase == PHASE.ROUND_OVER then
                if g.ender == NO_SEAT then deckOuts = deckOuts + 1 end
                g:nextRound(rnd() % 4294967295 + 1)
            else
                local turnWas, stepWas = g.turn, g.step
                if not randomAction(g) then bad = bad + 1; reason = "action refused at step " .. stepWas; break end
                local ok, why = conserved(g)
                if not ok then bad = bad + 1; reason = why; break end
                if g.turn ~= turnWas and stepWas ~= STEP.PLAY then bad = bad + 1; reason = "turn moved mid-step"; break end
                for s = 0, 1 do
                    local okw, whyw = wallHolds(g, s)
                    if not okw then bad = bad + 1; reason = whyw; break end
                end
                if reason then break end
            end
        end
        matches = matches + 1
        if guard >= 4000 then bad = bad + 1; reason = "stuck" end
        if g:mermaidsHeld(0) == 4 or g:mermaidsHeld(1) == 4 then mermaidWins = mermaidWins + 1
        elseif not (g.score[1] >= 40 or g.score[2] >= 40) or g:matchWinner() < 0 then bad = bad + 1; reason = "game over without a winner" end
        if g.betWasLastChance == 1 then bets = bets + 1 elseif g.ender ~= NO_SEAT then stops = stops + 1 end
    end
    T.eq(bad, 0, "random legal play keeps every card accounted for, never moves a turn mid-step and the wall holds" .. (reason and (" (" .. reason .. ")") or ""))
    T.ok(deckOuts > 0 and stops > 0 and bets > 0, string.format("soak reached deck-outs, stops and bets (%d matches, %d deck-outs, %d stops, %d bets, %d mermaid wins)", matches, deckOuts, stops, bets, mermaidWins))
end

-- ---------------------------------------------------------------- the computer finishes games, strength ordering
do
    local function playMatch(skill0, skill1, seed)
        local g = Core.new()
        g:newGame(seed, seed % 2)
        local guard = 0
        local maxCpu = 0
        while g.phase ~= PHASE.GAME_OVER and guard < 6000 do
            guard = guard + 1
            if g.phase == PHASE.ROUND_OVER then
                seed = Core.nextRandom(seed) % 4294967295 + 1
                g:nextRound(seed)
            else
                local t0 = os.clock()
                local d = Brain.decide(Core.observe(g, g.turn), g.turn == 0 and skill0 or skill1)
                maxCpu = math.max(maxCpu, os.clock() - t0)
                if not Brain.apply(g, d) then return nil, "refused " .. d.act end
            end
        end
        return g:matchWinner(), g, maxCpu
    end
    local nav, comb = 0, 0
    local worst = 0
    local total = 60
    for i = 1, total do
        local w, g, cpu = playMatch(Brain.NAVIGATOR, Brain.BEACHCOMBER, 1000 + i)
        if w == 0 then nav = nav + 1 end
        if cpu then worst = math.max(worst, cpu) end
        if w == nil then T.ok(false, "self-play finished: " .. tostring(g)) end
    end
    for i = 1, 20 do
        local w = playMatch(Brain.BEACHCOMBER, Brain.NAVIGATOR, 5000 + i)
        if w == 1 then nav = nav + 1 end
        total = total + 1
    end
    T.ok(nav * 100 >= total * 50, string.format("Navigator is not weaker than Beachcomber (%d of %d)", nav, total))
    T.ok(true, "self-play games finish with legal moves only (worst decision " .. string.format("%.4fs", worst) .. ")")
end

-- ---------------------------------------------------------------- the round detail behind the result screen
do
    local function ender(a, b, lastChance)
        local g = emptyTable()
        for _i, spec in ipairs(a) do giveTo(g, 0, spec[1], spec[2]) end
        for _i, spec in ipairs(b) do giveTo(g, 1, spec[1], spec[2]) end
        g.turn, g.step = 0, STEP.PLAY
        g:endRound(lastChance)
        if lastChance then g.step = STEP.PLAY; g:endTurn() end
        return g
    end
    local g = ender({ { K.SHELL, 4 }, { K.CRAB, 2 } }, { { K.OCTOPUS, 3 } }, false)
    local d0, d1 = g:roundDetail(0), g:roundDetail(1)
    T.ok(d0.paidCards and not d0.paidBonus and d1.paidCards and not d1.paidBonus, "STOP pays cards to both and no bonus")
    T.ok(d0.banked == g:roundScore(0) and d1.banked == g:roundScore(1), "STOP detail equals roundScore")
    g = ender({ { K.SHELL, 5 } }, { { K.OCTOPUS, 2 } }, true)
    d0, d1 = g:roundDetail(0), g:roundDetail(1)
    T.ok(d0.paidCards and d0.paidBonus and not d1.paidCards and d1.paidBonus, "bet won: ender cards and bonus, opponent bonus only")
    T.ok(d0.banked == g:roundScore(0) and d1.banked == g:roundScore(1), "won-bet detail equals roundScore")
    g = ender({ { K.SHELL, 4 }, { K.CRAB, 2 } }, { { K.OCTOPUS, 5 } }, true)
    d0, d1 = g:roundDetail(0), g:roundDetail(1)
    T.ok(not d0.paidCards and d0.paidBonus and d1.paidCards and not d1.paidBonus, "bet lost: ender bonus only, opponent cards only")
    T.ok(d0.banked == g:roundScore(0) and d1.banked == g:roundScore(1), "lost-bet detail equals roundScore")
    g = emptyTable()
    d0 = g:roundDetail(0)
    T.ok(not d0.paidCards and not d0.paidBonus and d0.banked == 0, "no ender (deck out): nothing is paid")
    -- random positions: detail always matches roundScore
    local ok = true
    for _t = 1, 200 do
        local gg = emptyTable()
        for c = 0, 57 do
            local r = rnd() % 5
            if r == 0 then gg.place[c] = P.HAND0 elseif r == 1 then gg.place[c] = P.HAND1 end
        end
        gg.ender = rnd() % 2
        gg.betWasLastChance = rnd() % 2
        for s = 0, 1 do if gg:roundDetail(s).banked ~= gg:roundScore(s) then ok = false end end
    end
    T.ok(ok, "roundDetail banks exactly what roundScore says in 200 random positions")
end

-- ---------------------------------------------------------------- save and resume
do
    local g = Core.new()
    g:newGame(2468, 1)
    for _i = 1, 40 do
        local d = Brain.decide(Core.observe(g, g.turn), Brain.NAVIGATOR)
        if g.phase == PHASE.PLAYING or g.phase == PHASE.LAST_CHANCE then Brain.apply(g, d) end
    end
    g:takeFromDeck()
    local saved = Core.serialize(g)
    local r = Core.restore(saved)
    T.ok(r ~= nil, "a saved game restores")
    local same = r and r.seed == g.seed and r.turn == g.turn and r.step == g.step and r.deckNext == g.deckNext
        and r.drawn[1] == g.drawn[1] and r.drawn[2] == g.drawn[2] and r.phase == g.phase and r.round == g.round
    for c = 0, 57 do same = same and r.place[c] == g.place[c] and r.seq[c] == g.seq[c] and r.order[c] == g.order[c] end
    T.ok(same, "restored game equals the saved one, card for card (mid-draw)")
    T.ok(r and r:keepDrawn(0) == g:keepDrawn(0) and r.step == g.step, "and plays on identically")
    -- a card past the deal cursor that is not in the deck would be dealt twice: refused
    local dup = Core.serialize(g)
    dup.place[g.order[57] + 1] = P.HAND0
    T.ok(Core.restore(dup) == nil, "a save whose undealt card sits in a hand is refused")
    local broken = Core.serialize(g)
    broken.place[1] = 99
    T.ok(Core.restore(broken) == nil, "an impossible save is refused")
    T.ok(Core.restore({}) == nil and Core.restore(nil) == nil, "garbage is refused")
end

T.done()
