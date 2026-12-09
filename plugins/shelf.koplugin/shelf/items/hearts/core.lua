--[[--
Hearts rules. Pure Lua: no KOReader modules, so tests run under plain LuaJIT.
Port of CrossPlay src/apps_local/hearts/HeartsCore.{h,cpp}. Same deal, rules and scoring.

Four seats, clockwise, the human always South:   South(1) -> West(2) -> North(3) -> East(4) -> South.
Cards are the integers from the solitaire deck module (ace-LOW numbering; every "which card is higher"
question goes through Core.trickRank, where the ace is the highest). Cards are never face-up flagged here.

Every heart costs one point and the queen of spades thirteen, so 26 leave the table every hand. Lowest
score wins and the game ends the moment anybody reaches 100. Take all 26 (shoot the moon) and you score
nothing while everybody else scores 26.

Random numbers come from g.rng.s (an unsigned xorshift32 state), shared by the deal and the computer
players, as in the C++.
]]

local Deck = require("shelf/items/solitaire/deck")

local Core = {
    SEATS = 4,
    HAND_SIZE = 13,
    TRICKS = 13,
    PASS_COUNT = 3,
    TARGET_SCORE = 100,
    MOON_POINTS = 26,
    SOUTH = 1, WEST = 2, NORTH = 3, EAST = 4,
    -- pass directions (hand number % 4)
    LEFT = 0, RIGHT = 1, ACROSS = 2, HOLD = 3,
    -- phases
    PASSING = "passing", PLAYING = "playing", TRICK_TAKEN = "trick_taken", HAND_OVER = "hand_over", GAME_OVER = "game_over",
    NO_CARD = Deck.NO_CARD,
    SEAT_NAMES = { "You", "West", "North", "East" },
}

local NO_CARD = Core.NO_CARD
local suitOf, rankOf = Deck.suitOf, Deck.rankOf
local CLUBS, SPADES, HEARTS = Deck.CLUBS, Deck.SPADES, Deck.HEARTS

function Core.nextSeat(seat) return seat % 4 + 1 end
function Core.prevSeat(seat) return (seat + 2) % 4 + 1 end
function Core.acrossSeat(seat) return (seat + 1) % 4 + 1 end

function Core.passForHand(hand_number) return hand_number % 4 end

--- Who `seat` hands its three cards to (HOLD: nobody, returns the seat itself).
function Core.passTarget(seat, pass)
    if pass == Core.LEFT then return Core.nextSeat(seat) end
    if pass == Core.RIGHT then return Core.prevSeat(seat) end
    if pass == Core.ACROSS then return Core.acrossSeat(seat) end
    return seat
end

--- Trick order: two is lowest (0), ace highest (12). The deck itself numbers the ace 0.
function Core.trickRank(card)
    local rank = rankOf(card)
    return rank == Deck.ACE and 12 or (rank - 1)
end
local trickRank = Core.trickRank

function Core.isQueenOfSpades(card) return suitOf(card) == SPADES and rankOf(card) == Deck.QUEEN end
function Core.isHeart(card) return suitOf(card) == HEARTS end
--- What a card costs whoever takes the trick it is in.
function Core.penaltyOf(card)
    if Core.isQueenOfSpades(card) then return 13 end
    return Core.isHeart(card) and 1 or 0
end
function Core.twoOfClubs() return Deck.make(CLUBS, Deck.TWO) end

-- Hands: sorted arrays (suit, then trick rank) --------------------------------------

local function sortKey(card) return suitOf(card) * 16 + trickRank(card) end

function Core.handAdd(hand, card)
    if #hand >= Core.HAND_SIZE then return end
    local key = sortKey(card)
    local at = #hand + 1
    while at > 1 and sortKey(hand[at - 1]) > key do
        hand[at] = hand[at - 1]
        at = at - 1
    end
    hand[at] = card
end

function Core.handIndex(hand, card)
    for i = 1, #hand do if hand[i] == card then return i end end
    return nil
end

function Core.handRemove(hand, card)
    local at = Core.handIndex(hand, card)
    if not at then return false end
    table.remove(hand, at)
    return true
end

function Core.handHas(hand, card) return Core.handIndex(hand, card) ~= nil end

function Core.handHasSuit(hand, suit)
    for i = 1, #hand do if suitOf(hand[i]) == suit then return true end end
    return false
end

function Core.handCountSuit(hand, suit)
    local n = 0
    for i = 1, #hand do if suitOf(hand[i]) == suit then n = n + 1 end end
    return n
end

function Core.handOnlyHearts(hand)
    if #hand == 0 then return false end
    for i = 1, #hand do if suitOf(hand[i]) ~= HEARTS then return false end end
    return true
end

-- Tricks ------------------------------------------------------------------------------

function Core.newTrick(leader)
    return { played = { NO_CARD, NO_CARD, NO_CARD, NO_CARD }, leader = leader or Core.SOUTH, count = 0 }
end

function Core.trickEmpty(trick) return trick.count == 0 end
function Core.trickComplete(trick) return trick.count == 4 end
function Core.ledSuit(trick) return suitOf(trick.played[trick.leader]) end

function Core.trickPoints(trick)
    local total = 0
    for s = 1, 4 do
        if trick.played[s] ~= NO_CARD then total = total + Core.penaltyOf(trick.played[s]) end
    end
    return total
end

function Core.trickWinner(trick)
    local led = Core.ledSuit(trick)
    local best, best_rank = trick.leader, -1
    for s = 1, 4 do
        local card = trick.played[s]
        if card ~= NO_CARD and suitOf(card) == led then
            local r = trickRank(card)
            if r > best_rank then best_rank, best = r, s end
        end
    end
    return best
end

-- Games ---------------------------------------------------------------------------------

local function blankVoids()
    local v = {}
    for s = 1, 4 do v[s] = { false, false, false, false } end
    return v
end

--- Deals a fresh hand into g (keeps scores and hand_number). Advances g.rng.
function Core.deal(g)
    local deck = {}
    for suit = 0, 3 do
        for rank = 0, 12 do deck[#deck + 1] = Deck.make(suit, rank) end
    end
    local state = g.rng.s
    for i = 52, 2, -1 do        -- C++: i = 51 .. 1, j = rand % (i + 1)
        state = Deck.nextRandom(state)
        local j = state % i
        deck[i], deck[j + 1] = deck[j + 1], deck[i]
    end
    g.rng.s = state
    g.hands, g.passing, g.passing_count, g.received, g.received_count = {}, {}, {}, {}, {}
    g.taken, g.tricks_won = {}, {}
    for s = 1, 4 do
        g.hands[s], g.passing[s], g.received[s] = {}, {}, {}
        g.passing_count[s], g.received_count[s] = 0, 0
        g.taken[s], g.tricks_won[s] = 0, 0
    end
    g.void_shown = blankVoids()
    g.played = {}
    for i = 0, 51 do g.played[i] = false end
    for i = 1, 52 do Core.handAdd(g.hands[(i - 1) % 4 + 1], deck[i]) end
    g.trick = Core.newTrick(Core.SOUTH)
    g.hearts_broken = false
    g.trick_number = 0
    -- Who leads is only known after the pass (the holder of the two of clubs), so turn is set in commitPass.
    g.phase = Core.PASSING
    g.turn = Core.SOUTH
end

--- A whole new game: scores to zero, hand number to zero, then deal. seed: unsigned 32-bit state.
function Core.newGame(seed)
    local g = {
        rng = { s = (seed == nil or seed == 0) and 0x9E3779B9 or seed },
        total = { 0, 0, 0, 0 },
        hand_number = 0,
        last_hand = { taken = { 0, 0, 0, 0 }, scored = { 0, 0, 0, 0 }, total = { 0, 0, 0, 0 }, moon = false, shooter = Core.SOUTH },
    }
    Core.deal(g)
    return g
end

function Core.passDirection(g) return Core.passForHand(g.hand_number) end
function Core.firstTrick(g) return g.trick_number == 0 end

--[[--
Legality over the public facts alone (so the computer players can ask it from an observation):
  * the two of clubs leads the very first trick, and nothing else may;
  * follow the led suit if you hold it;
  * on the first trick no penalty card (heart or queen of spades) unless your hand is nothing but penalty cards;
  * do not lead a heart until hearts are broken, unless hearts are all you hold.
]]
function Core.isLegalCard(hand, trick, hearts_broken, first_trick, card)
    if not Core.handHas(hand, card) then return false end
    local leading = trick.count == 0
    if first_trick and leading then
        return card == Core.twoOfClubs()
    end
    if not leading then
        local led = Core.ledSuit(trick)
        if Core.handHasSuit(hand, led) then
            if suitOf(card) ~= led then return false end
        elseif first_trick and Core.penaltyOf(card) > 0 then
            -- Void on the first trick: still no blood, unless blood is all that is left.
            local only_penalty = true
            for i = 1, #hand do
                if Core.penaltyOf(hand[i]) == 0 then only_penalty = false break end
            end
            if not only_penalty then return false end
        end
        return true
    end
    if suitOf(card) == HEARTS and not hearts_broken and not Core.handOnlyHearts(hand) then return false end
    return true
end

function Core.isLegalPlay(g, seat, card)
    if g.phase ~= Core.PLAYING then return false end
    if seat ~= g.turn then return false end
    return Core.isLegalCard(g.hands[seat], g.trick, g.hearts_broken, Core.firstTrick(g), card)
end

--- Every legal card in seat's hand (a list of cards, in hand order).
function Core.legalPlays(g, seat)
    local out = {}
    for _i, card in ipairs(g.hands[seat]) do
        if Core.isLegalPlay(g, seat, card) then out[#out + 1] = card end
    end
    return out
end

--- Plays `card` from g.turn. False (and no change) when illegal. Completing a trick moves to TRICK_TAKEN
-- without sweeping, so the table can show four cards.
function Core.playCard(g, card)
    local seat = g.turn
    if not Core.isLegalPlay(g, seat, card) then return false end
    -- Failing to follow shows the whole table that this seat is out of that suit.
    if g.trick.count > 0 then
        local led = Core.ledSuit(g.trick)
        if suitOf(card) ~= led then g.void_shown[seat][led + 1] = true end
    end
    Core.handRemove(g.hands[seat], card)
    g.played[Deck.index(card)] = true
    g.trick.played[seat] = card
    g.trick.count = g.trick.count + 1
    if suitOf(card) == HEARTS then g.hearts_broken = true end
    if g.trick.count == 4 then
        g.phase = Core.TRICK_TAKEN
        return true
    end
    g.turn = Core.nextSeat(seat)
    return true
end

--- Takes the completed trick, awards it, and starts the next trick or scores the hand.
function Core.sweepTrick(g)
    if g.phase ~= Core.TRICK_TAKEN then return end
    local winner = Core.trickWinner(g.trick)
    g.taken[winner] = g.taken[winner] + Core.trickPoints(g.trick)
    g.tricks_won[winner] = g.tricks_won[winner] + 1
    g.trick = Core.newTrick(winner)
    g.trick_number = g.trick_number + 1
    if g.trick_number >= Core.TRICKS then
        Core.scoreHand(g)
        return
    end
    g.turn = winner
    g.phase = Core.PLAYING
end

--- Scores the finished hand into the totals, applying the moon.
function Core.scoreHand(g)
    local result = { taken = {}, scored = {}, total = {}, moon = false, shooter = Core.SOUTH }
    local shooter
    for s = 1, 4 do
        result.taken[s] = g.taken[s]
        if g.taken[s] == Core.MOON_POINTS then shooter = s end
    end
    for s = 1, 4 do
        if shooter then
            result.scored[s] = (s == shooter) and 0 or Core.MOON_POINTS
        else
            result.scored[s] = g.taken[s]
        end
    end
    if shooter then result.moon, result.shooter = true, shooter end
    for s = 1, 4 do
        g.total[s] = g.total[s] + result.scored[s]
        result.total[s] = g.total[s]
    end
    g.last_hand = result
    local over = false
    for s = 1, 4 do if g.total[s] >= Core.TARGET_SCORE then over = true end end
    g.phase = over and Core.GAME_OVER or Core.HAND_OVER
end

--- Chooses seat's three cards to pass (a list of three distinct held cards). False if invalid.
function Core.setPass(g, seat, cards)
    if g.phase ~= Core.PASSING then return false end
    if #cards ~= Core.PASS_COUNT then return false end
    local hand = g.hands[seat]
    for i = 1, #cards do
        if not Core.handHas(hand, cards[i]) then return false end
        for j = 1, i - 1 do
            if cards[i] == cards[j] then return false end
        end
    end
    g.passing[seat] = { cards[1], cards[2], cards[3] }
    g.passing_count[seat] = Core.PASS_COUNT
    return true
end

function Core.passReady(g)
    if Core.passDirection(g) == Core.HOLD then return true end
    for s = 1, 4 do
        if g.passing_count[s] ~= Core.PASS_COUNT then return false end
    end
    return true
end

local function holderOfTwoOfClubs(g)
    for s = 1, 4 do
        if Core.handHas(g.hands[s], Core.twoOfClubs()) then return s end
    end
    return Core.SOUTH
end

--- Moves every seat's three cards to their target and starts the hand (HOLD: just starts it).
function Core.commitPass(g)
    if g.phase ~= Core.PASSING or not Core.passReady(g) then return end
    local direction = Core.passDirection(g)
    if direction ~= Core.HOLD then
        -- Lift every seat's cards out FIRST, then deal them in (seat by seat a hand could end up with 14).
        local lifted = {}
        for s = 1, 4 do
            lifted[s] = {}
            for i = 1, Core.PASS_COUNT do
                lifted[s][i] = g.passing[s][i]
                Core.handRemove(g.hands[s], lifted[s][i])
            end
        end
        for s = 1, 4 do
            local t = Core.passTarget(s, direction)
            g.received[t] = {}
            for i = 1, Core.PASS_COUNT do
                Core.handAdd(g.hands[t], lifted[s][i])
                g.received[t][i] = lifted[s][i]
            end
            g.received_count[t] = Core.PASS_COUNT
        end
    end
    for s = 1, 4 do g.passing_count[s] = 0 end
    local opener = holderOfTwoOfClubs(g)
    g.trick = Core.newTrick(opener)
    g.turn = opener
    g.phase = Core.PLAYING
end

--- Deals the next hand of the same game (only valid in HAND_OVER).
function Core.nextHand(g)
    if g.phase ~= Core.HAND_OVER then return end
    g.hand_number = g.hand_number + 1
    Core.deal(g)
end

--- Seat with the lowest total (ties go to the lower seat, the human) and whether the lead is shared.
function Core.leader(g)
    local best = 1
    for s = 2, 4 do
        if g.total[s] < g.total[best] then best = s end
    end
    return best
end

function Core.isTied(g)
    local best = g.total[Core.leader(g)]
    local n = 0
    for s = 1, 4 do if g.total[s] == best then n = n + 1 end end
    return n > 1
end

--- Place (1 = best): one plus the seats strictly lower. A tie for lowest is a shared first.
function Core.placeOf(g, seat)
    local place = 1
    for s = 1, 4 do
        if g.total[s] < g.total[seat] then place = place + 1 end
    end
    return place
end

--- Is this game internally possible? (Used to refuse a torn or edited save.)
function Core.isConsistent(g)
    if type(g) ~= "table" then return false end
    local phases = { passing = true, playing = true, trick_taken = true, hand_over = true, game_over = true }
    if not phases[g.phase] then return false end
    local function seatOk(s) return type(s) == "number" and s >= 1 and s <= 4 and s == math.floor(s) end
    if not seatOk(g.turn) or type(g.trick) ~= "table" or not seatOk(g.trick.leader) then return false end
    if type(g.trick.count) ~= "number" or g.trick.count < 0 or g.trick.count > 4 then return false end
    if type(g.trick_number) ~= "number" or g.trick_number < 0 or g.trick_number > Core.TRICKS then return false end
    if type(g.hand_number) ~= "number" or g.hand_number < 0 then return false end
    local seen = {}
    local on_table = 0
    for s = 1, 4 do
        local hand = g.hands and g.hands[s]
        if type(hand) ~= "table" or #hand > Core.HAND_SIZE then return false end
        local p = g.passing_count and g.passing_count[s]
        local r = g.received_count and g.received_count[s]
        if type(p) ~= "number" or p < 0 or p > 3 or type(r) ~= "number" or r < 0 or r > 3 then return false end
        local t, tk, tw = g.total and g.total[s], g.taken and g.taken[s], g.tricks_won and g.tricks_won[s]
        if type(t) ~= "number" or t < 0 or type(tk) ~= "number" or tk < 0 or tk > Core.MOON_POINTS then return false end
        if type(tw) ~= "number" or tw < 0 or tw > Core.TRICKS then return false end
        if g.trick.played[s] ~= NO_CARD then on_table = on_table + 1 end
        for _i, card in ipairs(hand) do
            if type(card) ~= "number" or card < 0 or card > 63 or rankOf(card) >= 13 then return false end
            local idx = Deck.index(card)
            seen[idx] = (seen[idx] or 0) + 1
        end
        if g.trick.played[s] ~= NO_CARD then
            local c = g.trick.played[s]
            if type(c) ~= "number" or c > 63 or rankOf(c) >= 13 or not g.played[Deck.index(c)] then return false end
        end
    end
    if on_table ~= g.trick.count then return false end
    -- The deck adds up: each of the 52 is in a hand or has been played, never both, never neither.
    for i = 0, 51 do
        if g.played[i] then seen[i] = (seen[i] or 0) + 1 end
        if seen[i] ~= 1 then return false end
    end
    return true
end

--- Plain-data copy for Store.
function Core.save(g)
    local function copyList(list)
        local out = {}
        for i, v in ipairs(list) do out[i] = v end
        return out
    end
    local data = {
        rng = g.rng.s, total = copyList(g.total), taken = copyList(g.taken), tricks_won = copyList(g.tricks_won),
        turn = g.turn, phase = g.phase, hearts_broken = g.hearts_broken, trick_number = g.trick_number,
        hand_number = g.hand_number, passing_count = copyList(g.passing_count), received_count = copyList(g.received_count),
        hands = {}, passing = {}, received = {}, void_shown = {}, played = {},
        trick = { played = copyList(g.trick.played), leader = g.trick.leader, count = g.trick.count },
        last_hand = {
            taken = copyList(g.last_hand.taken), scored = copyList(g.last_hand.scored), total = copyList(g.last_hand.total),
            moon = g.last_hand.moon, shooter = g.last_hand.shooter,
        },
    }
    for s = 1, 4 do
        data.hands[s] = copyList(g.hands[s])
        data.passing[s] = copyList(g.passing[s])
        data.received[s] = copyList(g.received[s])
        data.void_shown[s] = copyList(g.void_shown[s])
    end
    for i = 0, 51 do data.played[i + 1] = g.played[i] and true or false end
    return data
end

--- Rebuilds a game from Core.save data; nil when it is not a possible position.
function Core.restore(data)
    if type(data) ~= "table" then return nil end
    local ok, g = pcall(function()
        local function copyList(list, n)
            local out = {}
            for i = 1, n do out[i] = list[i] end
            return out
        end
        local g = {
            rng = { s = tonumber(data.rng) or 0x9E3779B9 }, total = copyList(data.total, 4), taken = copyList(data.taken, 4),
            tricks_won = copyList(data.tricks_won, 4), turn = data.turn, phase = data.phase,
            hearts_broken = data.hearts_broken and true or false, trick_number = data.trick_number,
            hand_number = data.hand_number, passing_count = copyList(data.passing_count, 4),
            received_count = copyList(data.received_count, 4), hands = {}, passing = {}, received = {}, void_shown = {}, played = {},
            trick = { played = copyList(data.trick.played, 4), leader = data.trick.leader, count = data.trick.count },
            last_hand = {
                taken = copyList(data.last_hand.taken, 4), scored = copyList(data.last_hand.scored, 4),
                total = copyList(data.last_hand.total, 4), moon = data.last_hand.moon and true or false,
                shooter = data.last_hand.shooter or Core.SOUTH,
            },
        }
        for s = 1, 4 do
            g.hands[s] = copyList(data.hands[s], #data.hands[s])
            g.passing[s] = copyList(data.passing[s], #data.passing[s])
            g.received[s] = copyList(data.received[s], #data.received[s])
            g.void_shown[s] = copyList(data.void_shown[s], 4)
        end
        for i = 0, 51 do g.played[i] = data.played[i + 1] and true or false end
        return g
    end)
    if not ok or not Core.isConsistent(g) then return nil end
    return g
end

return Core
