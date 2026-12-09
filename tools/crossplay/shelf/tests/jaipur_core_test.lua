-- Pure-logic tests for Jaipur. Run with KOReader's LuaJIT (no KOReader modules needed):
--   tools/crossplay/shelf/run_core_test.sh tools/crossplay/shelf/tests/jaipur_core_test.lua
--
-- Covers: the rules, scoring and round end, the computer player, and a move-for-move comparison against
-- vectors generated from the C++ (tools/crossplay/shelf/gen/jaipur/make_vectors.sh).
local Core = require("shelf/items/jaipur/core")
local Brain = require("shelf/items/jaipur/brain")
local V = require("jaipur_vectors")
local T = require("testlib")

local D, G, S, CL, SP, LE = Core.DIAMOND, Core.GOLD, Core.SILVER, Core.CLOTH, Core.SPICE, Core.LEATHER
local CAMEL, EMPTY = Core.CAMEL, Core.EMPTY

-- Counts failures in a loop and reports once, with the first detail.
local Check = {}
Check.__index = Check
local function check(name) return setmetatable({ name = name, n = 0, bad = 0, first = nil }, Check) end
function Check:ok(cond, detail)
    self.n = self.n + 1
    if not cond then
        self.bad = self.bad + 1
        self.first = self.first or detail or "?"
    end
end
function Check:done()
    T.ok(self.bad == 0, string.format("%s (%d checks)%s", self.name, self.n, self.bad == 0 and "" or ("  FIRST FAILURE: " .. tostring(self.first))))
end

local function emptyGame(starter)
    local g = Core.new()
    Core.newGame(g, 1, starter or 1)
    return g
end

-- A blank table to set positions up by hand: nothing in hands, all pile tokens untouched.
local function blank()
    local g = emptyGame(1)
    for s = 1, 2 do for gd = 1, 6 do g.hand[s][gd] = 0 end g.herd[s] = 0 end
    for gd = 1, 6 do g.sold[gd] = 0 end
    g.market = { CAMEL, CAMEL, CAMEL, CL, SP }
    g.deckTaken = 12
    return g
end

-- 1. Material and the deal --------------------------------------------------------------------------------

do
    local total = 0
    for gd = 1, 6 do total = total + Core.GOOD_SUPPLY[gd] end
    T.eq(total + Core.CAMEL_SUPPLY, 55, "55 cards in the game")
    local sums = {}
    for gd = 1, 6 do
        local t = 0
        for _i, v in ipairs(Core.GOODS_TOKENS[gd]) do t = t + v end
        sums[gd] = t
        T.eq(#Core.GOODS_TOKENS[gd], Core.PILE_DEPTH[gd], "pile depth matches token list for good " .. gd)
    end
    T.eq(sums, { 29, 27, 25, 17, 17, 15 }, "goods token totals")
    local nTok = 0
    for gd = 1, 6 do nTok = nTok + #Core.GOODS_TOKENS[gd] end
    T.eq(nTok, 38, "38 goods tokens")
    local nb = 0
    for b = 1, 3 do nb = nb + #Core.BONUS_TOKENS[b]; T.eq(#Core.BONUS_TOKENS[b], Core.BONUS_DEPTH[b], "bonus stack depth " .. b) end
    T.eq(nb, 18, "18 bonus tokens")
end

do
    local c = check("decks, bonus stacks and opening deals match the C++ for six seeds")
    for _i, d in ipairs(V.decks) do
        local g = Core.new()
        Core.newGame(g, d.seed, 1)
        for i = 1, 52 do
            local want = d.deck[i] + 1
            c:ok(Core.cardAt(d.seed, i) == want, "seed " .. d.seed .. " card " .. i)
        end
        for b = 1, 3 do
            for i = 1, #d.bonus[b] do c:ok(Core.bonusValueAt(d.seed, b, i) == d.bonus[b][i], "bonus " .. b .. "/" .. i) end
        end
        for i = 1, 5 do c:ok(g.market[i] == d.market[i] + 1, "market " .. i) end
        for gd = 1, 6 do
            c:ok(g.hand[1][gd] == d.hand0[gd], "hand0 " .. gd)
            c:ok(g.hand[2][gd] == d.hand1[gd], "hand1 " .. gd)
        end
        c:ok(g.herd[1] == d.herd[1] and g.herd[2] == d.herd[2], "herds")
        c:ok(g.deckTaken == d.deckTaken, "deck taken")
        c:ok(Core.deckRemaining(g) == 40, "deck holds 40 after the deal")
    end
    c:done()
end

do
    local g = Core.new()
    local c = check("200 deals: 5 cards each, 3 camels open the market, 55 cards accounted for")
    for seed = 1, 200 do
        Core.newGame(g, seed * 7919, 1)
        c:ok(Core.handSize(g, 1) + g.herd[1] == 5 and Core.handSize(g, 2) + g.herd[2] == 5, "5 cards dealt each, seed " .. seed)
        c:ok(g.market[1] == CAMEL and g.market[2] == CAMEL and g.market[3] == CAMEL, "3 camels open the market")
        local cards = Core.handSize(g, 1) + Core.handSize(g, 2) + g.herd[1] + g.herd[2] + 5 + Core.deckRemaining(g)
        c:ok(cards == 55 and Core.deckRemaining(g) == 40, "55 cards, 40 in the deck, seed " .. seed)
        c:ok(Core.valid(g), "valid deal")
    end
    c:done()
end

-- 2. Taking -------------------------------------------------------------------------------------------------

do
    local g = blank()
    T.eq(Core.isLegal(g, Core.takeOne(1)), false, "cannot take a camel as a single good")
    T.eq(Core.isLegal(g, Core.takeOne(4)), true, "can take a goods card")
    local before = g.deckTaken
    T.eq(Core.apply(g, Core.takeOne(4)), true, "take one is applied")
    T.eq(g.hand[1][CL], 1, "the card is in the hand")
    T.eq(g.deckTaken, before + 1, "one card drawn to refill the slot")
    T.eq(g.market[4], Core.cardAt(g.seed, before + 1), "the slot is refilled from the deck")
    T.eq(g.turn, 2, "the turn passes")
    T.eq(g.last.kind, "take", "the last move is recorded")
    T.eq(Core.describeLast(g, { "You", "The computer" }), "You took a cloth", "narration of a take")

    -- Hand limit.
    g = blank()
    g.hand[1] = { 2, 2, 1, 1, 1, 0 }
    T.eq(Core.handSize(g, 1), 7, "hand of seven")
    T.eq(Core.isLegal(g, Core.takeOne(4)), false, "cannot take with a full hand")
    T.eq(Core.isLegal(g, Core.takeCamels()), true, "camels are fine with a full hand")
    T.ok(Core.whyNot(g, Core.takeOne(4)):find("full"), "full hand explained")
    T.eq(Core.isLegal(g, Core.sell(D, 2)), true, "selling is fine with a full hand")
end

-- 3. Camels -------------------------------------------------------------------------------------------------

do
    local g = blank()
    g.herd[1] = 1
    T.eq(Core.apply(g, Core.takeCamels()), true, "take all the camels")
    T.eq(g.herd[1], 4, "all three market camels join the herd")
    T.eq(Core.marketCamels(g) <= 3, true, "market refilled from the deck")
    T.eq(g.last.count, 3, "narrates 3 camels")
    T.eq(Core.describeLast(g, { "You", "Zed" }), "You took 3 camels", "camel narration")
    g = blank()
    g.market = { CL, SP, LE, D, G }
    T.eq(Core.isLegal(g, Core.takeCamels()), false, "no camels, no camel take")
end

-- 4. Exchanges ----------------------------------------------------------------------------------------------

do
    local g = blank()
    g.market = { CL, SP, LE, D, CAMEL }
    g.hand[1] = { 0, 0, 0, 0, 0, 3 }       -- three leather
    g.herd[1] = 2
    local m = Core.exchange(3, { 0, 0, 0, 0, 0, 0 }, 1)   -- take cloth+spice for one camel: unequal
    T.eq(Core.isLegal(g, m), false, "unequal exchange refused")
    m = Core.exchange(3, { 0, 0, 0, 0, 0, 2 }, 0)          -- cloth+spice for two leather
    T.eq(Core.isLegal(g, m), true, "2 for 2 exchange is legal")
    T.eq(Core.apply(g, m), true, "exchange applied")
    T.eq(g.hand[1][CL], 1, "cloth taken"); T.eq(g.hand[1][SP], 1, "spice taken"); T.eq(g.hand[1][LE], 1, "two leather given")
    T.eq(g.market[1], LE, "market slot refilled with a given card"); T.eq(g.market[2], LE, "second slot too")
    T.eq(g.deckTaken, 12, "no card drawn from the deck on an exchange")

    g = blank()
    g.market = { CL, SP, LE, D, CAMEL }
    g.hand[1] = { 0, 0, 0, 0, 0, 3 }
    g.herd[1] = 2
    T.eq(Core.isLegal(g, Core.exchange(1, { 0, 0, 0, 0, 0, 0 }, 1)), false, "one for one is never legal")
    T.eq(Core.isLegal(g, Core.exchange(3, { 0, 0, 0, 0, 0, 0 }, 2)), true, "two camels for two goods is legal")
    T.eq(Core.isLegal(g, Core.exchange(17, { 0, 0, 0, 0, 0, 0 }, 2)), false, "cannot take a market camel in an exchange (slot 5)")
    T.eq(Core.isLegal(g, Core.exchange(3, { 0, 0, 0, 0, 0, 1 }, 1)), true, "mixing a card and a camel to pay is legal")
    T.eq(Core.isLegal(g, Core.exchange(3, { 0, 0, 0, 0, 0, 0 }, 3)), false, "cannot give more camels than the herd holds")
    T.eq(Core.isLegal(g, Core.exchange(5 + 2, { 0, 0, 0, 0, 0, 0 }, 3)), false, "slots 1,2,3 with 3 camels but herd is 2")
    -- Same good both sides.
    g.market = { LE, SP, CL, D, CAMEL }
    T.eq(Core.isLegal(g, Core.exchange(3, { 0, 0, 0, 0, 0, 2 }, 0)), false, "cannot give the good you take (leather)")
    -- Hand limit after an exchange: camels given grow the hand.
    g = blank()
    g.market = { CL, SP, G, D, CAMEL }
    g.hand[1] = { 0, 0, 3, 0, 0, 4 }
    g.herd[1] = 3
    T.eq(Core.handSize(g, 1), 7, "7 cards in hand")
    T.eq(Core.isLegal(g, Core.exchange(3, { 0, 0, 2, 0, 0, 0 }, 0)), true, "7 cards: 2 for 2 keeps the hand at 7")
    T.eq(Core.isLegal(g, Core.exchange(3, nil, 2)), false, "two camels given for two goods would make 9 cards")
    g.hand[1] = { 0, 0, 3, 0, 0, 2 }
    T.eq(Core.isLegal(g, Core.exchange(3, nil, 2)), true, "5 cards + 2 taken for camels = 7 is fine")
    g.hand[1] = { 0, 0, 3, 0, 0, 3 }
    T.eq(Core.isLegal(g, Core.exchange(3, nil, 2)), false, "6 cards + 2 taken for camels = 8 is refused")
end

-- 5. Selling ------------------------------------------------------------------------------------------------

do
    local g = blank()
    g.hand[1] = { 3, 0, 1, 4, 0, 0 }
    T.eq(Core.isLegal(g, Core.sell(D, 1)), false, "diamond sells in pairs (1 refused)")
    T.eq(Core.isLegal(g, Core.sell(S, 1)), false, "silver sells in pairs even with one in hand")
    T.eq(Core.isLegal(g, Core.sell(G, 2)), false, "cannot sell what you do not hold")
    T.eq(Core.isLegal(g, Core.sell(CL, 1)), true, "cloth sells singly")
    T.eq(Core.isLegal(g, Core.sell(D, 2)), true, "two diamonds sell")
    T.eq(Core.isLegal(g, Core.sell(D, 4)), false, "cannot sell more than held")
    T.eq(Core.saleValue(g, D, 3), 19, "three diamonds: 7+7+5")
    T.eq(Core.saleValue(g, CL, 4), 13, "four cloth: 5+3+3+2")
    T.eq(Core.apply(g, Core.sell(D, 3)), true, "sell 3 diamonds")
    T.eq(Core.goodsRupees(g, 1), 19, "19 rupees of goods tokens")
    T.eq(Core.bonusTokenCount(g, 1), 1, "a 3-card sale takes a bonus token")
    T.eq(#g.bonusOwner[1], 1, "from the 3-card stack")
    T.eq(g.last.value, 19, "sale value recorded"); T.eq(g.last.bonus, true, "bonus recorded")
    T.eq(Core.describeLast(g, { "You", "Zed" }), "You sold 3 diamond for 19 + bonus", "sale narration")
    T.eq(g.sold[D], 3, "sold cards counted")
    -- 4 and 5+ stacks.
    g = blank(); g.hand[1] = { 0, 0, 0, 4, 0, 0 }
    Core.apply(g, Core.sell(CL, 4)); T.eq(#g.bonusOwner[2], 1, "4 cards use the second stack")
    g = blank(); g.hand[1] = { 0, 0, 0, 0, 0, 6 }
    Core.apply(g, Core.sell(LE, 6)); T.eq(#g.bonusOwner[3], 1, "6 cards use the 5+ stack")
    T.eq(Core.goodsRupees(g, 1), 4 + 3 + 2 + 1 + 1 + 1, "six leather: 4+3+2+1+1+1")
    g = blank(); g.hand[1] = { 0, 0, 0, 2, 0, 0 }
    Core.apply(g, Core.sell(CL, 2)); T.eq(Core.bonusTokenCount(g, 1), 0, "2 cards earn no bonus")
end

do
    -- A short pile pays what is left and still earns the bonus; the round ends on the third empty pile.
    local g = blank()
    g.market = { CL, SP, LE, D, CL }
    g.goodsOwner[D] = { 2, 2, 2, 2 }            -- one diamond token left (5)
    g.goodsOwner[G] = { 2, 2, 2, 2, 2 }         -- gold empty
    g.goodsOwner[S] = { 2, 2, 2, 2 }            -- silver one left
    g.hand[1] = { 3, 0, 0, 0, 0, 0 }
    T.eq(Core.saleValue(g, D, 3), 5, "short pile: only the last token pays")
    T.eq(Core.apply(g, Core.sell(D, 3)), true, "sell into a short pile")
    T.eq(Core.goodsRupees(g, 1), 5, "paid what was left")
    T.eq(Core.bonusTokenCount(g, 1), 1, "bonus still earned")
    T.eq(Core.emptyPiles(g), 2, "diamond and gold are empty")
    T.eq(g.phase, Core.PLAYING, "two empty piles do not end the round")
    g.hand[2] = { 0, 0, 2, 0, 0, 0 }
    T.eq(Core.apply(g, Core.sell(S, 2)), true, "second player sells the last silver")
    T.eq(Core.emptyPiles(g), 3, "three piles empty")
    T.ok(g.phase ~= Core.PLAYING, "three empty piles end the round at once")
    T.eq(g.turn, 2, "the turn does not flip when the round ends")
    T.eq(#g.goodsOwner[S], 5, "silver pile is now empty"); T.eq(g.goodsOwner[S][5], 2, "the last silver token went to the seller; the second card paid nothing")
end

do
    -- A sale that empties the third pile still collects its bonus token.
    local g = blank()
    g.goodsOwner[D] = { 2, 2, 2, 2, 2 }
    g.goodsOwner[G] = { 2, 2, 2, 2, 2 }
    g.goodsOwner[S] = { 2, 2, 2 }
    g.hand[1] = { 0, 0, 3, 0, 0, 0 }
    Core.apply(g, Core.sell(S, 3))
    T.ok(g.phase ~= Core.PLAYING, "round over")
    T.eq(Core.bonusTokenCount(g, 1), 1, "the final sale still takes its bonus token")
end

-- 6. Deck runs out ---------------------------------------------------------------------------------------------

do
    local g = blank()
    g.market = { CL, SP, LE, D, G }
    g.deckTaken = 52
    g.hand[1] = { 0, 0, 0, 0, 0, 0 }
    T.eq(Core.apply(g, Core.takeOne(1)), true, "take with an empty deck")
    T.eq(g.market[1], EMPTY, "the slot is left empty")
    T.ok(g.phase ~= Core.PLAYING, "a failed refill ends the round")
    g = blank()
    g.market = { CAMEL, CAMEL, LE, CAMEL, G }
    g.deckTaken = 51
    Core.apply(g, Core.takeCamels())
    T.eq(g.herd[1], 3, "all camels taken even though the deck is short")
    T.ok(g.phase ~= Core.PLAYING, "the first failed camel refill ends the round")
    -- An exchange never draws, so it cannot end the round by the deck.
    g = blank()
    g.market = { CL, SP, LE, D, G }
    g.deckTaken = 52
    g.hand[1] = { 0, 0, 0, 0, 0, 0 }; g.herd[1] = 2
    T.eq(Core.apply(g, Core.exchange(3, nil, 2)), true, "exchange with an empty deck")
    T.eq(g.phase, Core.PLAYING, "an exchange never ends the round by the deck")
end

-- 7. Scoring, seals, rounds ----------------------------------------------------------------------------------

do
    local g = blank()
    g.herd = { 3, 2 }
    T.eq(Core.camelTokenSeat(g), 1, "more camels takes the token"); T.eq(Core.score(g, 1), 5, "camel token is 5")
    g.herd = { 2, 2 }
    T.eq(Core.camelTokenSeat(g), 0, "equal camels: nobody")
    T.eq(Core.score(g, 1), 0, "no token on a tie")
    g.herd = { 0, 1 }
    T.eq(Core.camelTokenSeat(g), 2, "other seat ahead")

    -- Tie-breaks: rupees, then bonus tokens, then goods tokens, then camels.
    g = blank(); g.goodsOwner[D] = { 1, 2 }                        -- 7 each, one token each
    T.eq(Core.roundWinner(g), 0, "a complete tie is a draw (no seal)")
    g.herd = { 1, 0 }
    T.eq(Core.roundWinner(g), 1, "the camel token is 5 rupees and decides a tie")
    g = blank(); g.goodsOwner[CL] = { 1, 1 }; g.goodsOwner[LE] = { 2 }   -- 5+3 against 4
    T.eq(Core.roundWinner(g), 1, "more rupees wins")
    g = blank(); g.goodsOwner[D] = { 1 }; g.goodsOwner[LE] = { 2, 2 }     -- 7 against 4+3, but two tokens
    T.eq(Core.score(g, 1), 7, "seat 1 has 7"); T.eq(Core.score(g, 2), 7, "seat 2 has 7")
    T.eq(Core.roundWinner(g), 2, "equal rupees: more goods tokens takes the seal")
    -- Equal rupees and tokens, unequal camels (reachable only by an odd position, but the house rule is camels).
    g = blank(); g.goodsOwner[D] = { 2 }; g.goodsOwner[LE] = { 0, 0, 1 }; g.herd = { 1, 0 }   -- 7 vs 5+2
    T.eq(Core.score(g, 1), 7, "7 with the camel token"); T.eq(Core.score(g, 2), 7, "7 from a diamond")
    T.eq(Core.roundWinner(g), 1, "everything else equal: the larger herd takes the seal (house rule)")
end

do
    -- Bonus tokens are compared before goods tokens.
    local seed = 1
    while Core.bonusValueAt(seed, 1, 1) ~= 3 do seed = seed + 1 end
    local g = blank()
    g.seed = seed
    g.bonusOwner[1] = { 1 }
    g.goodsOwner[LE] = { 0, 0, 0, 2, 2, 2 }
    T.eq(Core.bonusTokenCount(g, 1), 1, "seat 1 holds one bonus token")
    T.eq(Core.roundWinner(g), 1, "equal rupees: more bonus tokens wins before goods tokens do")
end

do
    -- Camel count is the last tie-break (house rule): needs equal rupees, bonus and tokens but unequal camels,
    -- yet unequal camels hand out the 5-rupee token, so rupees always decide first. Check it cannot be reached.
    local g = blank()
    g.herd = { 3, 1 }
    T.eq(Core.roundWinner(g), 1, "camel token decides when nothing else is scored")
end

do
    -- Seals, loser starts, match end.
    local g = blank()
    g.hand[1] = { 0, 0, 0, 0, 0, 0 }
    g.goodsOwner[D] = { 1, 1 }; g.goodsOwner[G] = { 1, 1, 1, 1, 1 }; g.goodsOwner[S] = { 1, 1, 1 }
    g.hand[1] = { 0, 0, 2, 0, 0, 0 }
    g.hand[2] = { 0, 0, 0, 0, 0, 0 }
    -- seat 1 sells the last two silver tokens: three piles... diamond has 3 left, so not over. Empty diamond too.
    g.goodsOwner[D] = { 1, 1, 1, 1, 1 }
    Core.apply(g, Core.sell(S, 2))
    T.eq(g.phase, Core.ROUND_OVER, "round over, match alive")
    T.eq(g.seals[1], 1, "winner banks the seal when the round ends")
    T.eq(g.seals[2], 0, "loser has none")
    local round = g.round
    Core.startNextRound(g, 555)
    T.eq(g.round, round + 1, "round advances")
    T.eq(g.turn, 2, "the loser starts the next round")
    T.eq(g.phase, Core.PLAYING, "playing again")
    T.eq(g.seals[1], 1, "seals survive the deal")
    T.eq(Core.valid(g), true, "a fresh deal in round 2 is valid")
    T.eq(g.last, nil, "a fresh deal has no last move")

    -- Draw keeps the starter and awards nothing.
    g = blank()
    g.phase = Core.ROUND_OVER
    g.roundStarter = 2
    g.goodsOwner[D] = { 1, 2 }
    g.seals = { 0, 0 }
    Core.startNextRound(g, 12)
    T.eq(g.turn, 2, "a drawn round keeps the same starter"); T.eq(g.seals[1] + g.seals[2], 0, "no seal for a draw")

    -- Second seal ends the match.
    g = blank()
    g.seals = { 1, 0 }
    g.goodsOwner[D] = { 1, 1, 1, 1, 1 }; g.goodsOwner[G] = { 1, 1, 1, 1, 1 }; g.goodsOwner[S] = { 1, 1, 1 }
    g.hand[1] = { 0, 0, 2, 0, 0, 0 }
    Core.apply(g, Core.sell(S, 2))
    T.eq(g.phase, Core.GAME_OVER, "two seals end the match at once")
    T.eq(Core.matchWinner(g), 1, "seat 1 wins")
    T.eq(Core.apply(g, Core.takeCamels()), false, "no moves after the game")
    local before = g.round
    Core.startNextRound(g, 5)
    T.eq(g.round, before, "no next round after the game is over")
end

-- 8. Saved games ----------------------------------------------------------------------------------------------

do
    local g = emptyGame(1)
    local copy = Core.copy(g)
    T.eq(Core.valid(copy), true, "a copy is valid")
    copy.hand[1][1] = copy.hand[1][1] + 1
    T.eq(Core.valid(copy), false, "a card from nowhere is rejected")
    T.eq(Core.valid(nil), false, "nil is not a game")
    T.eq(Core.valid({}), false, "an empty table is not a game")
end

-- 9. Match against the C++ vectors ---------------------------------------------------------------------------

do
    local c = check("whole matches replay move for move against the C++ (moves, state, legal count, evaluation)")
    local plies = 0
    for mi, m in ipairs(V.matches) do
        local g = Core.new()
        Core.newGame(g, m.seed, 1)
        local rng = { s = m.rng }
        local matchNo = mi - 1
        for pi, row in ipairs(m.plies) do
            local where = string.format("match %d ply %d", mi, pi)
            if row[1] == 9 then
                c:ok(g.phase == Core.ROUND_OVER, where .. " expected a round over before the deal")
                Core.startNextRound(g, m.seed + 7919 * g.round)
            else
                plies = plies + 1
                local seat = g.turn
                local skill = ((seat - 1 + matchNo) % 2 == 0) and "maharaja" or "merchant"
                local obs = Core.observe(g, seat)
                c:ok(#Brain.legalMoves(obs) == row[48], where .. " legal count " .. #Brain.legalMoves(obs) .. " vs " .. tostring(row[48]))
                c:ok(Brain.evaluate(obs) == row[49], where .. " evaluation " .. Brain.evaluate(obs) .. " vs " .. tostring(row[49]))
                local mv = Brain.chooseMove(obs, skill, rng)
                local kinds = { [0] = "take", "camels", "exchange", "sell" }
                c:ok(mv.kind == kinds[row[1]], where .. " kind " .. mv.kind .. " vs " .. tostring(kinds[row[1]]))
                if mv.kind == "take" then c:ok(mv.slot == row[2] + 1, where .. " slot") end
                if mv.kind == "sell" then c:ok(mv.good == row[3] + 1 and mv.count == row[4], where .. " sale") end
                if mv.kind == "exchange" then
                    c:ok(mv.mask == row[5] and mv.camels == row[12], where .. " exchange mask/camels")
                    for gd = 1, 6 do c:ok(mv.give[gd] == row[5 + gd], where .. " give " .. gd) end
                end
                c:ok(Core.apply(g, mv), where .. " move applied")
            end
            local i = 13
            for s = 1, 5 do c:ok(g.market[s] == row[i + s - 1] + 1, where .. " market " .. s) end
            i = 18
            for gd = 1, 6 do c:ok(g.hand[1][gd] == row[i + gd - 1], where .. " hand1 " .. gd) end
            for gd = 1, 6 do c:ok(g.hand[2][gd] == row[24 + gd - 1], where .. " hand2 " .. gd) end
            c:ok(g.herd[1] == row[30] and g.herd[2] == row[31], where .. " herds")
            c:ok(g.deckTaken == row[32], where .. " deck taken")
            for gd = 1, 6 do c:ok(#g.goodsOwner[gd] == row[32 + gd], where .. " depth " .. gd) end
            for b = 1, 3 do c:ok(#g.bonusOwner[b] == row[38 + b], where .. " bonus depth " .. b) end
            c:ok(Core.score(g, 1) == row[42] and Core.score(g, 2) == row[43], where .. " scores " .. Core.score(g, 1) .. "/" .. Core.score(g, 2) .. " vs " .. row[42] .. "/" .. row[43])
            c:ok(g.phase == row[44], where .. " phase")
            c:ok(g.turn == row[45] + 1, where .. " turn")
            c:ok(g.seals[1] == row[46] and g.seals[2] == row[47], where .. " seals")
        end
        c:ok(Core.matchWinner(g) > 0, "match " .. mi .. " reached a winner")
    end
    c:done()
    print("  (replayed " .. plies .. " computer moves from 6 C++ matches)")
end

-- 10. Soak: random legal play with the host test's invariants -------------------------------------------------

local rngState = 987654321
local function rnd()
    rngState = Core.nextRandom(rngState)
    return rngState
end

local function bruteForceLegal(g)
    local out = {}
    local seat = g.turn
    for i = 1, 5 do if Core.isLegal(g, Core.takeOne(i)) then out[#out + 1] = Core.takeOne(i) end end
    if Core.isLegal(g, Core.takeCamels()) then out[#out + 1] = Core.takeCamels() end
    for gd = 1, 6 do
        for n = 1, 7 do
            if Core.isLegal(g, Core.sell(gd, n)) then out[#out + 1] = Core.sell(gd, n) end
        end
    end
    for mask = 0, 31 do
        for camels = 0, 5 do
            local limits, space = {}, 1
            for gd = 1, 6 do limits[gd] = g.hand[seat][gd] + 1; space = space * limits[gd] end
            for code = 0, space - 1 do
                local rest = code
                local give = {}
                for gd = 1, 6 do give[gd] = rest % limits[gd]; rest = math.floor(rest / limits[gd]) end
                local m = Core.exchange(mask, give, camels)
                if Core.isLegal(g, m) then out[#out + 1] = m end
            end
        end
    end
    return out
end

local function sameMove(a, b)
    if a.kind ~= b.kind then return false end
    if a.kind == "take" then return a.slot == b.slot end
    if a.kind == "camels" then return true end
    if a.kind == "sell" then return a.good == b.good and a.count == b.count end
    if a.mask ~= b.mask or a.camels ~= b.camels then return false end
    for gd = 1, 6 do if a.give[gd] ~= b.give[gd] then return false end end
    return true
end

local function invariants(g, c, where)
    local cards = Core.handSize(g, 1) + Core.handSize(g, 2) + g.herd[1] + g.herd[2] + Core.deckRemaining(g)
    for i = 1, 5 do if g.market[i] ~= EMPTY then cards = cards + 1 end end
    for gd = 1, 6 do cards = cards + g.sold[gd] end
    c:ok(cards == 55, where .. " cards " .. cards)
    for gd = 1, 6 do
        local n = g.hand[1][gd] + g.hand[2][gd] + g.sold[gd]
        for i = 1, 5 do if g.market[i] == gd then n = n + 1 end end
        for i = g.deckTaken + 1, 52 do if Core.cardAt(g.seed, i) == gd then n = n + 1 end end
        c:ok(n == Core.GOOD_SUPPLY[gd], where .. " good " .. gd .. " count " .. n)
        c:ok(#g.goodsOwner[gd] <= Core.PILE_DEPTH[gd], where .. " pile depth")
    end
    c:ok(Core.handSize(g, 1) <= 7 and Core.handSize(g, 2) <= 7, where .. " hand limit")
    local depth, bdepth = 0, 0
    for gd = 1, 6 do depth = depth + #g.goodsOwner[gd] end
    for b = 1, 3 do bdepth = bdepth + #g.bonusOwner[b] end
    c:ok(Core.goodsTokenCount(g, 1) + Core.goodsTokenCount(g, 2) == depth, where .. " goods tokens partition")
    c:ok(Core.bonusTokenCount(g, 1) + Core.bonusTokenCount(g, 2) == bdepth, where .. " bonus tokens partition")
    for v = 1, 2 do for s = 1, 2 do
        local hidden = v == s and 0 or Core.bonusRupees(g, s)
        c:ok(Core.visibleScore(g, v, s) == Core.score(g, s) - hidden, where .. " visible score")
    end end
    for s = 1, 2 do
        local obs = Core.observe(g, s)
        for gd = 1, 6 do c:ok(obs.unseen[gd] >= g.hand[3 - s][gd], where .. " unseen covers the other hand") end
    end
end

do
    local c = check("random soak: whole matches keep every invariant after every move")
    local rounds, byPiles, byDeck, moves, draws = 0, 0, 0, 0, 0
    for match = 1, 60 do
        local g = Core.new()
        Core.newGame(g, rnd(), (rnd() % 2) + 1)
        local guard = 0
        while Core.matchWinner(g) == 0 and guard < 4000 do
            guard = guard + 1
            if g.phase == Core.ROUND_OVER then
                local winner = Core.roundWinner(g)
                if winner == 0 then draws = draws + 1 end
                local expected = winner > 0 and (3 - winner) or g.roundStarter
                local seals1, seals2, round = g.seals[1], g.seals[2], g.round
                Core.startNextRound(g, rnd())
                c:ok(g.seals[1] == seals1 and g.seals[2] == seals2, "startNextRound moved a seal")
                c:ok(g.phase == Core.PLAYING and g.turn == expected and g.round == round + 1, "next round starter/phase")
                c:ok(g.last == nil, "fresh deal has no last move")
                invariants(g, c, "after deal")
            else
                local options = Brain.legalMoves(Core.observe(g, g.turn))
                c:ok(#options > 0, "a legal move always exists")
                local pick = options[(rnd() % #options) + 1]
                local seat, s1, s2 = g.turn, g.seals[1], g.seals[2]
                c:ok(Core.apply(g, pick), "legal move applied")
                moves = moves + 1
                invariants(g, c, "after move")
                c:ok(g.last and g.last.mover == seat and g.last.kind == pick.kind, "last move recorded")
                if g.phase == Core.PLAYING then
                    c:ok(g.turn == 3 - seat, "turn alternates")
                    c:ok(g.seals[1] == s1 and g.seals[2] == s2, "no seal mid-round")
                else
                    rounds = rounds + 1
                    local winner = Core.roundWinner(g)
                    c:ok(g.seals[1] == s1 + (winner == 1 and 1 or 0) and g.seals[2] == s2 + (winner == 2 and 1 or 0), "seal banked at round end")
                    c:ok((Core.matchWinner(g) > 0) == (g.phase == Core.GAME_OVER), "phase matches the match winner")
                    local byP, byD = Core.emptyPiles(g) >= 3, Core.deckRemaining(g) == 0
                    c:ok(byP or byD, "round ended for a legal reason")
                    if byP then byPiles = byPiles + 1 else byDeck = byDeck + 1 end
                end
            end
        end
        c:ok(Core.matchWinner(g) > 0, "match finished")
        c:ok(g.seals[Core.matchWinner(g)] == 2, "winner holds exactly 2 seals")
    end
    c:done()
    print(string.format("  (%d matches, %d rounds, %d moves; rounds ended by piles %d, by deck %d, draws %d)", 60, rounds, moves, byPiles, byDeck, draws))
end

-- 11. The computer: its moves are exactly the legal ones, and its projections match the rules ----------------------

do
    local c = check("computer enumeration equals brute force and after() predicts the rules")
    local positions = 0
    for match = 1, 4 do
        local g = Core.new()
        Core.newGame(g, rnd(), (rnd() % 2) + 1)
        for _step = 1, 200 do
            if g.phase ~= Core.PLAYING then break end
            local seat = g.turn
            local obs = Core.observe(g, seat)
            local mine = Brain.legalMoves(obs)
            local theirs = bruteForceLegal(g)
            c:ok(#mine == #theirs, "move count " .. #mine .. " vs brute force " .. #theirs)
            for _i, m in ipairs(mine) do c:ok(Core.isLegal(g, m), "the computer offered an illegal move") end
            for _i, m in ipairs(theirs) do
                local found = false
                for _j, o in ipairs(mine) do if sameMove(m, o) then found = true break end end
                c:ok(found, "the computer cannot see a legal move")
            end
            positions = positions + 1
            for _i, m in ipairs(mine) do
                local copy = Core.copy(g)
                Core.apply(copy, m)
                local p = Core.after(obs, m)
                for gd = 1, 6 do
                    c:ok(p.hand[gd] == copy.hand[seat][gd], "predicted hand")
                    c:ok(p.goodsDepth[gd] == #copy.goodsOwner[gd], "predicted depth")
                end
                c:ok(p.herd[seat] == copy.herd[seat], "predicted herd")
                c:ok(p.yourGoodsRupees == Core.goodsRupees(copy, seat), "predicted rupees")
            end
            local rng = { s = rnd() }
            Core.apply(g, Brain.chooseMove(obs, "maharaja", rng))
        end
    end
    c:done()
    print("  (" .. positions .. " positions)")
end

do
    -- An immediate big sale beats nothing: a hand of 5 cloth with nothing else to do should sell.
    local g = blank()
    g.market = { CL, SP, LE, CL, SP }
    g.hand[1] = { 0, 0, 0, 5, 0, 0 }
    g.hand[2] = { 0, 0, 0, 0, 0, 0 }
    local rng = { s = 12345 }
    local mv = Brain.chooseMove(Core.observe(g, 1), "maharaja", rng)
    T.eq(mv.kind, "sell", "the computer cashes in a run of five cloth")
    T.ok(mv.good == CL and mv.count == 5, "it sells all five (bonus)")
    mv = Brain.chooseMove(Core.observe(g, 1), "merchant", { s = 777 })
    T.eq(mv.kind, "sell", "merchant also sells a run of five")

    -- It never offers or plays an illegal move with a full hand.
    g = blank()
    g.hand[1] = { 2, 2, 1, 1, 1, 0 }
    local all = Brain.legalMoves(Core.observe(g, 1))
    local bad = 0
    for _i, m in ipairs(all) do if m.kind == "take" then bad = bad + 1 end end
    T.eq(bad, 0, "no single-card takes are offered with a full hand")
end

-- 12. Strength bands (reduced version of the host test) ------------------------------------------------------

do
    local function greedy(obs)
        local best, bestCount = -1, 0
        for gd = 1, 6 do if obs.hand[gd] > bestCount then bestCount = obs.hand[gd]; best = gd end end
        if best > 0 and bestCount >= (Core.sellsInPairs(best) and 2 or 3) then return Core.sell(best, bestCount) end
        local bestSlot, bestValue, held = -1, -1, 0
        for gd = 1, 6 do held = held + obs.hand[gd] end
        for i = 1, 5 do
            local card = obs.market[i]
            if card <= 6 and held < 7 then
                local depth = obs.goodsDepth[card]
                local v = depth < Core.PILE_DEPTH[card] and Core.GOODS_TOKENS[card][depth + 1] or 0
                if v > bestValue then bestValue = v; bestSlot = i end
            end
        end
        if bestSlot > 0 then return Core.takeOne(bestSlot) end
        for i = 1, 5 do if obs.market[i] == CAMEL then return Core.takeCamels() end end
        for gd = 1, 6 do
            local lowest = Core.sellsInPairs(gd) and 2 or 1
            if obs.hand[gd] >= lowest then return Core.sell(gd, lowest) end
        end
        return Core.takeCamels()
    end
    local function playMatches(n, pickFor)
        local wins = 0
        for match = 1, n do
            local brainSeat = (match % 2) + 1
            local g = Core.new()
            Core.newGame(g, rnd(), (rnd() % 2) + 1)
            local guard = 0
            while Core.matchWinner(g) == 0 and guard < 4000 do
                guard = guard + 1
                if g.phase == Core.ROUND_OVER then
                    Core.startNextRound(g, rnd())
                else
                    local mv = pickFor(g, brainSeat)
                    if not Core.apply(g, mv) then error("a chosen move was rejected") end
                end
            end
            if Core.matchWinner(g) == brainSeat then wins = wins + 1 end
        end
        return wins
    end
    for _i, skill in ipairs({ "merchant", "maharaja" }) do
        local n = 60
        local rng = { s = 99991 }
        local wins = playMatches(n, function(g, brainSeat)
            local obs = Core.observe(g, g.turn)
            if g.turn == brainSeat then return Brain.chooseMove(obs, skill, rng) end
            return greedy(obs)
        end)
        T.ok(wins * 100 / n >= 80, string.format("%s beats the greedy baseline %d%% of %d matches (needs 80)", skill, wins * 100 / n, n))
    end
    local n = 100
    local rng = { s = 31337 }
    local wins = playMatches(n, function(g, maharajaSeat)
        local obs = Core.observe(g, g.turn)
        return Brain.chooseMove(obs, g.turn == maharajaSeat and "maharaja" or "merchant", rng)
    end)
    print(string.format("  (maharaja beats merchant %d%% of %d matches; the C++ test asks for 53%% over 600)", wins * 100 / n, n))
    T.ok(wins * 100 / n >= 45, "maharaja is not worse than merchant head to head (" .. wins .. " of " .. n .. ")")
end

-- 13. Timing: each computer move must stay well under 0.3 s CPU ----------------------------------------------------

do
    local worst, total, count = 0, 0, 0
    local worstBy = {}
    for match = 1, 12 do
        local g = Core.new()
        Core.newGame(g, rnd(), 1)
        local rng = { s = rnd() }
        local guard = 0
        while Core.matchWinner(g) == 0 and guard < 600 do
            guard = guard + 1
            if g.phase == Core.ROUND_OVER then
                Core.startNextRound(g, rnd())
            else
                local skill = g.turn == 1 and "merchant" or "maharaja"
                local t0 = os.clock()
                local obs = Core.observe(g, g.turn)
                local mv = Brain.chooseMove(obs, skill, rng)
                local dt = os.clock() - t0
                total = total + dt
                count = count + 1
                if dt > worst then worst = dt end
                worstBy[skill] = math.max(worstBy[skill] or 0, dt)
                Core.apply(g, mv)
            end
        end
    end
    print(string.format("TIME computer move: worst %.3fs, mean %.4fs over %d moves (merchant worst %.3fs, maharaja worst %.3fs)", worst, total / count, count, worstBy.merchant or 0, worstBy.maharaja or 0))
    T.ok(worst < 0.3, string.format("worst computer move %.3fs is under 0.3s CPU", worst))
end

T.done()
