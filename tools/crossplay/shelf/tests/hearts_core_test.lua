-- Pure-logic tests for Hearts: rules, scoring, save, and the computer players.
-- Ports host-tests/hearts/test_hearts.cpp and test_brain.cpp, and replays whole C++ games (hearts_vectors.lua)
-- to prove every computer-player decision matches the C++.
--   tools/crossplay/shelf/run_core_test.sh tools/crossplay/shelf/tests/hearts_core_test.lua
local Brain = require("shelf/items/hearts/brain")
local Core = require("shelf/items/hearts/core")
local Deck = require("shelf/items/solitaire/deck")
local T = require("testlib")
local Vectors = require("hearts_vectors")

local S, W, N, E = Core.SOUTH, Core.WEST, Core.NORTH, Core.EAST
local C, D, SP, H = Deck.CLUBS, Deck.DIAMONDS, Deck.SPADES, Deck.HEARTS
local ACE, TWO, QUEEN, KING = Deck.ACE, Deck.TWO, Deck.QUEEN, Deck.KING
local NO_CARD = Core.NO_CARD
local function card(suit, rank) return Deck.make(suit, rank) end

-- Trick order ------------------------------------------------------------------------------
do
    local ok = true
    for suit = 0, 3 do
        ok = ok and Core.trickRank(card(suit, ACE)) > Core.trickRank(card(suit, KING))
            and Core.trickRank(card(suit, KING)) > Core.trickRank(card(suit, TWO))
            and Core.trickRank(card(suit, TWO)) == 0 and Core.trickRank(card(suit, ACE)) == 12
            and Deck.rankOf(card(suit, ACE)) < Deck.rankOf(card(suit, KING))      -- the trap itself, stated
    end
    T.ok(ok, "the ace beats the king in all four suits (ranks 0..12, two lowest)")
    local seen, distinct = {}, true
    for r = 0, 12 do
        local tr = Core.trickRank(card(H, r))
        distinct = distinct and tr >= 0 and tr <= 12 and not seen[tr]
        seen[tr] = true
    end
    T.ok(distinct, "every rank maps to a distinct trick rank")
end

-- Penalties -------------------------------------------------------------------------------
do
    T.eq(Core.penaltyOf(card(SP, QUEEN)), 13, "queen of spades costs 13")
    T.eq(Core.penaltyOf(card(H, QUEEN)), 1, "queen of hearts costs 1")
    T.eq(Core.penaltyOf(card(H, ACE)), 1, "ace of hearts costs 1")
    T.eq(Core.penaltyOf(card(SP, KING)), 0, "king of spades is free")
    T.eq(Core.penaltyOf(card(C, TWO)), 0, "two of clubs is free")
    local total = 0
    for suit = 0, 3 do for rank = 0, 12 do total = total + Core.penaltyOf(card(suit, rank)) end end
    T.eq(total, Core.MOON_POINTS, "a hand is worth exactly 26")
    T.eq(Core.TARGET_SCORE, 100, "the game runs to 100")
end

-- Pass rotation -----------------------------------------------------------------------------
do
    T.eq(Core.passForHand(0), Core.LEFT, "hand 0 passes left")
    T.eq(Core.passForHand(1), Core.RIGHT, "hand 1 passes right")
    T.eq(Core.passForHand(2), Core.ACROSS, "hand 2 passes across")
    T.eq(Core.passForHand(3), Core.HOLD, "hand 3 holds")
    T.eq(Core.passForHand(4), Core.LEFT, "hand 4 passes left again")
    T.eq(Core.passTarget(S, Core.LEFT), W, "South passes left to West")
    T.eq(Core.passTarget(S, Core.RIGHT), E, "South passes right to East")
    T.eq(Core.passTarget(S, Core.ACROSS), N, "South passes across to North")
    local ok = true
    for s = 1, 4 do
        ok = ok and Core.passTarget(Core.passTarget(s, Core.LEFT), Core.RIGHT) == s
            and Core.passTarget(Core.passTarget(s, Core.ACROSS), Core.ACROSS) == s
    end
    T.ok(ok, "right undoes left and across undoes itself from every seat")
end

-- Hand sorting --------------------------------------------------------------------------------
do
    local hand = {}
    Core.handAdd(hand, card(H, ACE)); Core.handAdd(hand, card(C, KING))
    Core.handAdd(hand, card(H, TWO)); Core.handAdd(hand, card(C, TWO))
    T.eq(#hand, 4, "four cards")
    T.ok(Deck.suitOf(hand[1]) == C and Deck.suitOf(hand[2]) == C, "clubs first")
    T.eq(Core.trickRank(hand[1]), 0, "two of clubs first")
    T.eq(Core.trickRank(hand[2]), 11, "king of clubs second")
    T.ok(Deck.suitOf(hand[3]) == H and Core.trickRank(hand[4]) == 12, "ace sorts last in its suit")
    T.ok(Core.handRemove(hand, card(C, TWO)), "remove a card")
    T.ok(not Core.handRemove(hand, card(C, TWO)), "cannot remove it twice")
    T.ok(Core.handHasSuit(hand, H) and not Core.handHasSuit(hand, SP), "suit queries")
    T.eq(Core.handCountSuit(hand, H), 2, "two hearts")
    T.ok(not Core.handOnlyHearts(hand), "not only hearts")
    Core.handRemove(hand, card(C, KING))
    T.ok(Core.handOnlyHearts(hand), "only hearts now")
end

-- Hand-built positions --------------------------------------------------------------------------
local function blank(trick_number, broken, leader)
    local g = Core.newGame(5)
    for s = 1, 4 do g.hands[s] = {} end
    g.phase = Core.PLAYING
    g.trick_number = trick_number
    g.hearts_broken = broken or false
    g.trick = Core.newTrick(leader or S)
    g.turn = leader or S
    for i = 0, 51 do g.played[i] = false end
    return g
end
local function give(g, seat, suit, rank) Core.handAdd(g.hands[seat], card(suit, rank)) end

do
    local g = Core.newGame(7)
    local ok = true
    for s = 1, 4 do ok = ok and Core.setPass(g, s, { g.hands[s][1], g.hands[s][2], g.hands[s][3] }) end
    T.ok(ok, "every seat can choose a pass")
    T.ok(Core.passReady(g), "pass ready")
    Core.commitPass(g)
    T.eq(g.phase, Core.PLAYING, "playing after the pass")
    local all13 = true
    for s = 1, 4 do all13 = all13 and #g.hands[s] == 13 end
    T.ok(all13, "every hand is thirteen cards again")
    T.ok(Core.handHas(g.hands[g.turn], Core.twoOfClubs()), "the opener holds the two of clubs")
    local legal = Core.legalPlays(g, g.turn)
    T.eq(#legal, 1, "the two of clubs is the only legal opening")
    T.eq(legal[1], Core.twoOfClubs(), "and it is the two of clubs")
    T.ok(not Core.playCard(g, card(H, ACE)), "nothing else may open")
    T.ok(Core.playCard(g, Core.twoOfClubs()), "the two of clubs opens")
end

do  -- follow suit
    local g = blank(3, true)
    give(g, S, C, KING); give(g, W, C, 4); give(g, W, H, ACE)
    T.ok(Core.playCard(g, card(C, KING)), "south leads the king of clubs")
    T.eq(g.turn, W, "west to play")
    T.ok(not Core.isLegalPlay(g, W, card(H, ACE)), "west holds a club, so the heart is refused")
    T.ok(Core.isLegalPlay(g, W, card(C, 4)), "the club is legal")
    T.eq(#Core.legalPlays(g, W), 1, "one legal card")
    Core.handRemove(g.hands[W], card(C, 4))
    T.ok(Core.isLegalPlay(g, W, card(H, ACE)), "void: any card goes")
end

do  -- no blood on the first trick
    local g = blank(0, false)
    give(g, S, C, TWO)
    give(g, W, H, 4); give(g, W, SP, QUEEN); give(g, W, D, 6)
    T.ok(Core.playCard(g, Core.twoOfClubs()), "two of clubs played")
    T.ok(not Core.isLegalPlay(g, W, card(H, 4)), "no heart on trick one")
    T.ok(not Core.isLegalPlay(g, W, card(SP, QUEEN)), "no queen of spades on trick one")
    T.ok(Core.isLegalPlay(g, W, card(D, 6)), "a safe card is fine")
    Core.handRemove(g.hands[W], card(D, 6))
    T.ok(Core.isLegalPlay(g, W, card(H, 4)) and Core.isLegalPlay(g, W, card(SP, QUEEN)), "blood is forced when nothing else is left")
    T.eq(#Core.legalPlays(g, W), 2, "two legal cards")
end

do  -- hearts not led until broken
    local g = blank(4, false)
    give(g, S, H, 3); give(g, S, C, 7)
    T.ok(not Core.isLegalPlay(g, S, card(H, 3)), "cannot lead a heart before they are broken")
    T.ok(Core.isLegalPlay(g, S, card(C, 7)), "can lead a club")
    Core.handRemove(g.hands[S], card(C, 7))
    T.ok(Core.isLegalPlay(g, S, card(H, 3)), "all hearts: may lead one")
    give(g, S, C, 7)
    g.hearts_broken = true
    T.ok(Core.isLegalPlay(g, S, card(H, 3)), "once broken a heart leads freely")
end

do  -- hearts break on a discard
    local g = blank(2, false)
    give(g, S, C, 7); give(g, W, H, 1)
    T.ok(Core.playCard(g, card(C, 7)) and not g.hearts_broken, "a club does not break hearts")
    T.ok(Core.playCard(g, card(H, 1)) and g.hearts_broken, "a heart discard breaks them")
end

do  -- winner and points
    local t = Core.newTrick(W)
    t.played[W] = card(D, 4); t.played[N] = card(D, ACE); t.played[E] = card(D, KING); t.played[S] = card(SP, ACE); t.count = 4
    T.ok(Core.trickComplete(t), "four cards down")
    T.eq(Core.ledSuit(t), D, "diamonds led")
    T.eq(Core.trickWinner(t), N, "the ace of diamonds takes it; the off-suit spade cannot")
    T.eq(Core.trickPoints(t), 0, "no points")
    t.played[S] = card(SP, QUEEN)
    T.eq(Core.trickPoints(t), 13, "queen of spades is 13")
    t.played[W] = card(H, 3)
    T.eq(Core.ledSuit(t), H, "hearts led now")
    T.eq(Core.trickWinner(t), W, "west wins its own heart lead")
    T.eq(Core.trickPoints(t), 14, "14 points")
end

do  -- moon scoring
    local g = Core.newGame(1)
    g.total = { 10, 10, 10, 10 }
    g.taken = { 0, 26, 0, 0 }
    Core.scoreHand(g)
    T.ok(g.last_hand.moon and g.last_hand.shooter == W, "west shot the moon")
    T.eq(g.total[W], 10, "the shooter scores nothing")
    T.ok(g.total[S] == 36 and g.total[N] == 36 and g.total[E] == 36, "everybody else scores 26")
    T.eq(g.phase, Core.HAND_OVER, "36 is nowhere near 100, so only the hand ends")
    T.eq(Core.leader(g), W, "the shooter now leads")
end

do  -- ordinary scoring and game end
    local g = Core.newGame(1)
    g.taken = { 5, 8, 13, 0 }
    Core.scoreHand(g)
    T.ok(not g.last_hand.moon, "no moon")
    T.eq(g.total[N], 13, "north took 13")
    T.eq(g.phase, Core.HAND_OVER, "hand over")
    T.eq(Core.leader(g), E, "east leads on 0")
    T.ok(not Core.isTied(g), "not tied")
    g.total[N] = 95
    g.taken = { 0, 0, 13, 13 }
    Core.scoreHand(g)
    T.eq(g.total[N], 108, "north reaches 108")
    T.eq(g.phase, Core.GAME_OVER, "the game ends at 100")
    local g2 = Core.newGame(3)
    g2.total = { 40, 40, 60, 80 }
    T.ok(Core.isTied(g2) and Core.leader(g2) == S, "a tie for lowest is detected; ties go to the lower seat")
    T.eq(Core.placeOf(g2, S), 1, "a shared first is first")
    T.eq(Core.placeOf(g2, N), 3, "place counts seats strictly lower")
end

do  -- pass moves three each way
    local g = Core.newGame(42)
    T.eq(Core.passDirection(g), Core.LEFT, "first hand passes left")
    local south_sent
    for s = 1, 4 do
        local three = { g.hands[s][1], g.hands[s][2], g.hands[s][3] }
        if s == S then south_sent = three end
        Core.setPass(g, s, three)
    end
    Core.commitPass(g)
    local dealt = 0
    for s = 1, 4 do dealt = dealt + #g.hands[s] end
    T.eq(dealt, 52, "52 cards after the pass")
    local ok = true
    for _i, c in ipairs(south_sent) do
        ok = ok and Core.handHas(g.hands[W], c) and not Core.handHas(g.hands[S], c)
    end
    T.ok(ok, "south's three cards went to west")
    local seen, once = {}, true
    for s = 1, 4 do for _i, c in ipairs(g.hands[s]) do
        local idx = Deck.index(c)
        seen[idx] = (seen[idx] or 0) + 1
    end end
    for i = 0, 51 do once = once and seen[i] == 1 end
    T.ok(once, "nothing duplicated or lost")
    T.eq(g.received_count[W], 3, "west received three cards")
end

do  -- hold hand
    local g = Core.newGame(5)
    g.hand_number = 3
    T.eq(Core.passDirection(g), Core.HOLD, "hand 3 holds")
    T.ok(Core.passReady(g), "nothing to choose")
    local before = {}
    for s = 1, 4 do before[s] = table.concat(g.hands[s], ",") end
    Core.commitPass(g)
    T.eq(g.phase, Core.PLAYING, "playing")
    local same = true
    for s = 1, 4 do same = same and table.concat(g.hands[s], ",") == before[s] end
    T.ok(same, "no cards moved")
end

do  -- setPass rejects rubbish
    local g = Core.newGame(11)
    local h = g.hands[S]
    T.ok(not Core.setPass(g, S, { h[1], h[2] }), "two cards refused")
    T.ok(not Core.setPass(g, S, { h[1], h[2], NO_CARD }), "a card not held is refused")
    T.ok(not Core.setPass(g, S, { h[1], h[1], h[2] }), "the same card twice is refused")
    T.ok(Core.setPass(g, S, { h[1], h[2], h[3] }), "three distinct held cards are accepted")
end

-- Consistency and save -------------------------------------------------------------------------------
do
    local g = Core.newGame(31337)
    T.ok(Core.isConsistent(g), "fresh game is consistent")
    for s = 1, 4 do Core.setPass(g, s, { g.hands[s][1], g.hands[s][2], g.hands[s][3] }) end
    Core.commitPass(g)
    T.ok(Core.isConsistent(g), "after the pass")
    for _i = 1, 3 do
        local legal = Core.legalPlays(g, g.turn)
        Core.playCard(g, legal[1])
        T.ok(Core.isConsistent(g), "a live trick is consistent")
    end
    T.eq(g.trick.count, 3, "three cards down")
    -- Save mid-trick and restore.
    local data = Core.save(g)
    local r = Core.restore(data)
    T.ok(r ~= nil, "mid-trick save restores")
    T.ok(r.turn == g.turn and r.phase == g.phase and r.trick.count == 3 and r.hearts_broken == g.hearts_broken, "turn, phase and trick kept")
    local same = true
    for s = 1, 4 do same = same and table.concat(r.hands[s], ",") == table.concat(g.hands[s], ",") end
    T.ok(same, "hands kept")
    T.ok(r.rng.s == g.rng.s, "random state kept")
    local guard = 0
    while g.phase ~= Core.HAND_OVER and g.phase ~= Core.GAME_OVER and guard < 200 do
        guard = guard + 1
        if g.phase == Core.TRICK_TAKEN then Core.sweepTrick(g) else Core.playCard(g, Core.legalPlays(g, g.turn)[1]) end
        if not Core.isConsistent(g) then break end
    end
    T.ok(guard < 200 and Core.isConsistent(g), "consistent through a whole hand")
    T.ok(Core.restore(Core.save(g)) ~= nil, "a finished hand also saves and restores")

    local function bad(f)
        local fresh = Core.newGame(31337)
        f(fresh)
        return not Core.isConsistent(fresh)
    end
    T.ok(bad(function(x) x.phase = "bogus" end), "unknown phase rejected")
    T.ok(bad(function(x) x.turn = 5 end), "seat 5 rejected")
    T.ok(bad(function(x) x.hands[2][14] = 1; x.hands[2][15] = 2 end), "a hand of 15 rejected")
    T.ok(bad(function(x) x.trick_number = 40 end), "trick number 40 rejected")
    T.ok(bad(function(x) x.taken[3] = 99 end), "99 points taken rejected")
    T.ok(bad(function(x) x.total[1] = -5 end), "negative total rejected")
    T.ok(bad(function(x) x.hands[2][1] = x.hands[1][1] end), "a duplicated card rejected")
    T.ok(bad(function(x) x.hands[1][12] = nil; x.hands[1][13] = nil end), "a card in no hand rejected")
    T.ok(bad(function(x) x.trick.count = 2 end), "trick count that disagrees with the table rejected")
    T.ok(Core.restore("rubbish") == nil and Core.restore({}) == nil, "garbage does not restore")
end

-- Soak: random legal play through whole games ------------------------------------------------------------
do
    local rng = { s = 0xC0FFEE }
    local function rnd(n) rng.s = Deck.nextRandom(rng.s); return rng.s % n end
    local moons, hands_played, bad = 0, 0, nil
    for game_no = 1, 120 do
        local g = Core.newGame(rng.s)
        rng.s = Deck.nextRandom(rng.s)
        local guard = 0
        while g.phase ~= Core.GAME_OVER and guard < 6000 do
            guard = guard + 1
            if g.phase == Core.PASSING then
                for s = 1, 4 do
                    local picks, used = {}, {}
                    while #picks < 3 do
                        local at = rnd(#g.hands[s]) + 1
                        if not used[at] then used[at] = true; picks[#picks + 1] = g.hands[s][at] end
                    end
                    if Core.passDirection(g) ~= Core.HOLD and not Core.setPass(g, s, picks) then bad = bad or "setPass failed" end
                end
                Core.commitPass(g)
                if g.phase ~= Core.PLAYING or not Core.handHas(g.hands[g.turn], Core.twoOfClubs()) then bad = bad or "opener" end
                hands_played = hands_played + 1
            elseif g.phase == Core.PLAYING then
                local legal = Core.legalPlays(g, g.turn)
                if #legal == 0 then bad = bad or "no legal card (deadlock)" break end
                local c = legal[rnd(#legal) + 1]
                local mover, before = g.turn, #g.hands[g.turn]
                if not Core.playCard(g, c) or #g.hands[mover] ~= before - 1 or g.trick.played[mover] ~= c then bad = bad or "play bookkeeping" end
            elseif g.phase == Core.TRICK_TAKEN then
                local winner, pts = Core.trickWinner(g.trick), Core.trickPoints(g.trick)
                local before = g.taken[winner]
                Core.sweepTrick(g)
                if g.phase == Core.PLAYING and (g.taken[winner] ~= before + pts or g.turn ~= winner) then bad = bad or "sweep bookkeeping" end
            elseif g.phase == Core.HAND_OVER then
                local sum, tricks = 0, 0
                for s = 1, 4 do sum = sum + g.last_hand.taken[s]; tricks = tricks + g.tricks_won[s] end
                if sum ~= 26 or tricks ~= 13 then bad = bad or "a hand must account for 26 points and 13 tricks" end
                if g.last_hand.moon then moons = moons + 1 end
                Core.nextHand(g)
            end
            if bad then break end
            if not Core.isConsistent(g) then bad = "inconsistent mid-game" break end
        end
        if bad or g.phase ~= Core.GAME_OVER then bad = bad or "game did not finish" break end
    end
    T.ok(bad == nil, "soak: 120 random games ran to the end with every invariant" .. (bad and (": " .. bad) or ""))
    T.ok(hands_played > 600, "soak played " .. hands_played .. " hands, " .. moons .. " moons by random play")
end

-- Brain ---------------------------------------------------------------------------------------------------
do  -- the observation carries nobody else's hand
    local g = Core.newGame(99)
    local obs = Brain.observe(g, S)
    T.eq(#obs.hand, 13, "own hand, whole")
    local gone = 0
    for i = 0, 51 do if obs.gone[i] then gone = gone + 1 end end
    T.eq(gone, 0, "nothing has gone before a card is played")
    local keys = {}
    for k in pairs(obs) do keys[k] = true end
    T.ok(not keys.hands and not keys.passing, "the observation has no field for other hands")
end

do
    local g = Core.newGame(4)
    for s = 1, 4 do Core.setPass(g, s, { g.hands[s][1], g.hands[s][2], g.hands[s][3] }) end
    Core.commitPass(g)
    for _i = 1, 4 do Core.playCard(g, Core.legalPlays(g, g.turn)[1]) end
    T.eq(g.phase, Core.TRICK_TAKEN, "a trick was played")
    local obs = Brain.observe(g, S)
    local on_table_gone = false
    for s = 1, 4 do on_table_gone = on_table_gone or obs.gone[Deck.index(g.trick.played[s])] end
    T.ok(not on_table_gone, "cards on the table are visible, not gone")
    Core.sweepTrick(g)
    obs = Brain.observe(g, S)
    local gone = 0
    for i = 0, 51 do if obs.gone[i] then gone = gone + 1 end end
    T.eq(gone, 4, "after the sweep exactly those four have gone")
end

do  -- void is only recorded when shown
    local g = blank(5, true)
    give(g, S, C, KING); give(g, W, H, 5)
    Core.playCard(g, card(C, KING)); Core.playCard(g, card(H, 5))
    T.ok(g.void_shown[W][C + 1], "west failed to follow clubs: void shown")
    T.ok(not g.void_shown[W][D + 1] and not g.void_shown[W][SP + 1], "nothing inferred about other suits")
    T.ok(not g.void_shown[S][C + 1], "south followed")
end

local function setUpFollow(led, led_rank)
    local g = blank(5, true)
    g.trick.played[S] = card(led, led_rank)
    g.trick.count = 1
    g.turn = W
    return g
end

do  -- ducks with the highest loser
    local g = setUpFollow(C, KING)
    give(g, W, C, 2); give(g, W, C, 9); give(g, W, C, QUEEN); give(g, W, H, ACE)
    local obs = Brain.observe(g, W)
    local rng = { s = 1 }
    local ok = true
    for _i = 1, 40 do ok = ok and Brain.decidePlay(obs, Brain.SHARP, rng) == card(C, QUEEN) end
    T.ok(ok, "sharp ducks with the queen of clubs (highest card that still loses to the king)")
end

do  -- sheds the queen of spades when void
    local g = setUpFollow(D, KING)
    give(g, W, SP, QUEEN); give(g, W, C, 3); give(g, W, C, 4)
    local obs = Brain.observe(g, W)
    local rng = { s = 3 }
    local ok = true
    for _i = 1, 40 do ok = ok and Brain.decidePlay(obs, Brain.SHARP, rng) == card(SP, QUEEN) end
    T.ok(ok, "void in the led suit: the queen of spades goes")
end

do  -- sheds high spades while the queen is out
    local g = setUpFollow(D, KING)
    give(g, W, SP, ACE); give(g, W, H, 5)
    local obs = Brain.observe(g, W)
    T.ok(not Brain.queenGone(obs), "queen still out")
    local rng = { s = 5 }
    local ok = true
    for _i = 1, 40 do ok = ok and Brain.decidePlay(obs, Brain.SHARP, rng) == card(SP, ACE) end
    T.ok(ok, "the ace of spades is shed before the queen arrives")
    local after = setUpFollow(D, KING)
    give(after, W, SP, ACE); give(after, W, H, 5)
    after.played[Deck.index(card(SP, QUEEN))] = true
    local gone = Brain.observe(after, W)
    T.ok(Brain.queenGone(gone), "queen gone")
    local rng2 = { s = 5 }
    ok = true
    for _i = 1, 40 do ok = ok and Brain.decidePlay(gone, Brain.SHARP, rng2) == card(H, 5) end
    T.ok(ok, "once she has fallen the heart is the card to shed")
end

do  -- queen on the table counts as fallen
    local g = setUpFollow(SP, QUEEN)
    give(g, W, SP, 3)
    local obs = Brain.observe(g, W)
    T.ok(not obs.gone[Deck.index(card(SP, QUEEN))] and Brain.queenGone(obs), "queen on the table has fallen")
end

do  -- moon threat
    local obs = { me = S, taken = { 0, 0, 0, 0 }, trick_number = 0 }
    T.eq(Brain.moonThreat(obs), nil, "nothing taken: no threat")
    obs.taken = { 0, 12, 3, 0 }
    T.eq(Brain.moonThreat(obs), nil, "split points: nobody is shooting")
    obs.taken = { 0, 12, 0, 0 }
    T.eq(Brain.moonThreat(obs), W, "one seat holding twelve")
    obs.taken = { 0, 1, 0, 0 }
    T.eq(Brain.moonThreat(obs), nil, "a single early heart is noise")
    obs.taken = { 20, 0, 0, 0 }
    T.eq(Brain.moonThreat(obs), nil, "my own points are not a threat to me")
end

do  -- pass urgency ranks the queen on top when short
    local obs = { me = S, hand = {} }
    for _i, c in ipairs({ card(SP, QUEEN), card(SP, 3), card(C, 2), card(D, 4) }) do Core.handAdd(obs.hand, c) end
    local q = Brain.passUrgency(obs, card(SP, QUEEN))
    T.ok(q > Brain.passUrgency(obs, card(SP, 3)) and q > Brain.passUrgency(obs, card(C, 2)) and q > Brain.passUrgency(obs, card(D, 4)),
        "short in spades: the queen is passed first")
    local guarded = { me = S, hand = {} }
    for _i, r in ipairs({ 2, 3, 5, 7 }) do Core.handAdd(guarded.hand, card(SP, r)) end
    Core.handAdd(guarded.hand, card(SP, QUEEN)); Core.handAdd(guarded.hand, card(H, ACE))
    T.ok(Brain.passUrgency(guarded, card(SP, QUEEN)) < q, "a long spade holding can protect her")
end

-- Whole games by the computer players, replayed against the C++ ------------------------------------------------
local max_play, plays_timed, max_pass = 0, 0, 0

local function playGame(skills, seed, assert_legal)
    local g = Core.newGame(seed)
    local hash, hands, moons, plays, guard = 0, 0, 0, 0, 0
    local bad
    while g.phase ~= Core.GAME_OVER and guard < 8000 do
        guard = guard + 1
        if g.phase == Core.PASSING then
            if Core.passDirection(g) ~= Core.HOLD then
                for s = 1, 4 do
                    local obs = Brain.observe(g, s)
                    local t0 = os.clock()
                    local three = Brain.decidePass(obs, skills[s], g.rng)
                    max_pass = math.max(max_pass, os.clock() - t0)
                    if not Core.setPass(g, s, three) and assert_legal then bad = bad or "illegal pass" end
                    for i = 1, 3 do hash = (hash * 31 + three[i] + (s - 1) * 64) % 2147483647 end
                end
            end
            Core.commitPass(g)
            hands = hands + 1
        elseif g.phase == Core.PLAYING then
            local obs = Brain.observe(g, g.turn)
            local t0 = os.clock()
            local c = Brain.decidePlay(obs, skills[g.turn], g.rng)
            local dt = os.clock() - t0
            max_play = math.max(max_play, dt)
            plays_timed = plays_timed + 1
            hash = (hash * 31 + c + (g.turn - 1) * 64) % 2147483647
            plays = plays + 1
            if assert_legal and (c == NO_CARD or not Core.isLegalPlay(g, g.turn, c)) then bad = bad or "illegal play" end
            if not Core.playCard(g, c) then bad = bad or "play refused" break end
        elseif g.phase == Core.TRICK_TAKEN then
            Core.sweepTrick(g)
        elseif g.phase == Core.HAND_OVER then
            if g.last_hand.moon then moons = moons + 1 end
            Core.nextHand(g)
        else
            break
        end
        if bad then break end
    end
    return g, { hash = hash, hands = hands, moons = moons, plays = plays, bad = bad, finished = g.phase == Core.GAME_OVER }
end

do
    for i, v in ipairs(Vectors.deals) do
        local g = Core.newGame(v.seed)
        local ok = true
        for s = 1, 4 do
            local want = v.hands[s]
            ok = ok and #g.hands[s] == #want
            for k = 1, #want do ok = ok and g.hands[s][k] == want[k] end
        end
        T.ok(ok and g.rng.s == v.rng_after, "deal for seed " .. v.seed .. " matches the C++ deal (and random state)")
    end
    local mismatches, total = 0, 0
    for _i, v in ipairs(Vectors.games) do
        local g, r = playGame(v.skills, v.seed, true)
        total = total + 1
        local same = r.finished and r.hash == v.hash and r.hands == v.hands and r.moons == v.moons and r.plays == v.plays
            and g.total[1] == v.totals[1] and g.total[2] == v.totals[2] and g.total[3] == v.totals[3] and g.total[4] == v.totals[4]
            and g.rng.s == v.rng_after and r.bad == nil
        if not same then mismatches = mismatches + 1 end
        T.ok(same, string.format("C++ game seed %d (%s/%s/%s/%s): totals %d,%d,%d,%d, %d hands, %d plays match decision for decision",
            v.seed, v.skills[1], v.skills[2], v.skills[3], v.skills[4], v.totals[1], v.totals[2], v.totals[3], v.totals[4], v.hands, v.plays))
    end
end

-- Strength: a Sharp against three Rookies, seat rotated, fresh seed per game --------------------------------------
do
    local games, sharp_wins, decided, sharp_score, rookie_score = 200, 0, 0, 0, 0
    local seed = 0x5EED
    local moons_total = 0
    for gno = 0, games - 1 do
        local sharp_seat = gno % 4 + 1
        local skills = {}
        for s = 1, 4 do skills[s] = s == sharp_seat and Brain.SHARP or Brain.ROOKIE end
        seed = Deck.nextRandom(seed)
        local g, r = playGame(skills, seed, false)
        moons_total = moons_total + r.moons
        sharp_score = sharp_score + g.total[sharp_seat]
        for s = 1, 4 do if s ~= sharp_seat then rookie_score = rookie_score + g.total[s] end end
        local best = 1
        for s = 2, 4 do if g.total[s] < g.total[best] then best = s end end
        local tied = 0
        for s = 1, 4 do if g.total[s] == g.total[best] then tied = tied + 1 end end
        if tied == 1 then
            decided = decided + 1
            if best == sharp_seat then sharp_wins = sharp_wins + 1 end
        end
    end
    local rate = 100 * sharp_wins / decided
    local sharp_avg, rookie_avg = sharp_score / games, rookie_score / (games * 3)
    print(string.format("STRENGTH Sharp wins %.1f%% of %d decided games (chance is 25%%); final score Sharp %.1f vs Rookie %.1f",
        rate, decided, sharp_avg, rookie_avg))
    T.ok(rate > 30, string.format("Sharp beats three Rookies (%.1f%% of %d decided games, chance 25%%)", rate, decided))
    T.ok(sharp_avg < rookie_avg, string.format("Sharp scores lower than Rookie (%.1f vs %.1f)", sharp_avg, rookie_avg))
end

print(string.format("TIME computer play: slowest single decision %.4f s CPU over %d plays; slowest pass %.4f s", max_play, plays_timed, max_pass))
T.ok(max_play < 0.05 and max_pass < 0.05, "every computer decision is far under 0.3 s CPU")

T.done()
