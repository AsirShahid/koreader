--[[--
Jaipur rules. Port of CrossPlay's JaipurCore (src/apps_local/jaipur/JaipurCore.cpp), same rules, same shuffle.

Pure Lua, no KOReader requires. Indices are 1-based here (the C++ is 0-based):

    goods   1 diamond, 2 gold, 3 silver, 4 cloth, 5 spice, 6 leather
    cards   7 camel (market only), 8 empty market slot (deck ran out), 9 unknown (AI look-ahead only)
    seats   1 and 2
    slots   market slots 1..5

A game is one plain table (saved as is):

    seed, deckTaken, market[5], hand[seat][good], herd[seat], sold[good],
    goodsOwner[good] = { seat, seat, ... }   -- who took each token of the pile, top first
    bonusOwner[stack] = { seat, ... }        -- same for the three bonus stacks (3, 4, 5+ cards sold)
    last = { kind, mover, card, count, value, bonus } or nil
    seals[seat], turn, roundStarter, phase, round

Everything else (scores, depths, legal moves) is derived. Moves:

    { kind = "take",     slot = n }
    { kind = "camels" }
    { kind = "exchange", mask = bitmask of market slots (bit slot-1), give = { per good }, camels = n }
    { kind = "sell",     good = g, count = n }
]]

local bit = require("bit")

local Core = {}

Core.DIAMOND, Core.GOLD, Core.SILVER, Core.CLOTH, Core.SPICE, Core.LEATHER = 1, 2, 3, 4, 5, 6
Core.CAMEL, Core.EMPTY, Core.UNKNOWN = 7, 8, 9
Core.GOODS = 6
Core.SLOTS = 5
Core.HAND_LIMIT = 7
Core.DECK_CARDS = 52
Core.OPENING_CAMELS = 3
Core.GOOD_SUPPLY = { 6, 6, 6, 8, 8, 10 }
Core.CAMEL_SUPPLY = 11
Core.PILE_DEPTH = { 5, 5, 5, 7, 7, 9 }
Core.GOODS_TOKENS = {
    { 7, 7, 5, 5, 5 },
    { 6, 6, 5, 5, 5 },
    { 5, 5, 5, 5, 5 },
    { 5, 3, 3, 2, 2, 1, 1 },
    { 5, 3, 3, 2, 2, 1, 1 },
    { 4, 3, 2, 1, 1, 1, 1, 1, 1 },
}
Core.BONUS_STACKS = 3
Core.BONUS_DEPTH = { 7, 6, 5 }
Core.BONUS_TOKENS = {
    { 1, 1, 2, 2, 2, 3, 3 },
    { 4, 4, 5, 5, 6, 6 },
    { 8, 8, 9, 10, 10 },
}
Core.CAMEL_TOKEN = 5
Core.SEALS_TO_WIN = 2
Core.PLAYING, Core.ROUND_OVER, Core.GAME_OVER = 0, 1, 2
Core.GOOD_NAMES = { "diamond", "gold", "silver", "cloth", "spice", "leather" }

--- Diamonds, gold and silver never sell alone.
function Core.sellsInPairs(good) return good <= 3 end

-- Deterministic streams (xorshift32), identical to the C++ so a seed gives the same deal -------------

local MOD = 4294967296

local function nextRandom(s)
    s = bit.bxor(s, bit.lshift(s, 13))
    s = bit.bxor(s, bit.rshift(s, 17))
    s = bit.bxor(s, bit.lshift(s, 5))
    return s % MOD
end
Core.nextRandom = nextRandom

local function streamFor(seed, stream)
    local s = bit.bxor(seed, (0x9E3779B9 * (stream + 1)) % MOD) % MOD
    if s == 0 then s = 0x1234567 end
    return s
end

-- Shuffles list[1..count] with the C++ loop (indices i = count-1 down to 1, 0-based).
local function shuffle(list, count, state)
    for i = count - 1, 1, -1 do
        state = nextRandom(state)
        local j = state % (i + 1)
        list[i + 1], list[j + 1] = list[j + 1], list[i + 1]
    end
    return state
end

local cache = { seed = nil, deck = nil, bonus = nil }

local function build(seed)
    if cache.seed == seed then return cache.deck, cache.bonus end
    local deck, n = {}, 0
    for g = 1, Core.GOODS do
        for _i = 1, Core.GOOD_SUPPLY[g] do n = n + 1; deck[n] = g end
    end
    for _i = 1, Core.CAMEL_SUPPLY - Core.OPENING_CAMELS do n = n + 1; deck[n] = Core.CAMEL end
    shuffle(deck, Core.DECK_CARDS, streamFor(seed, 0))
    local bonus = {}
    for b = 1, Core.BONUS_STACKS do
        local tokens = {}
        for i = 1, Core.BONUS_DEPTH[b] do tokens[i] = Core.BONUS_TOKENS[b][i] end
        shuffle(tokens, Core.BONUS_DEPTH[b], streamFor(seed, b))
        bonus[b] = tokens
    end
    cache.seed, cache.deck, cache.bonus = seed, deck, bonus
    return deck, bonus
end

--- The index-th card (1..52) of this seed's shuffled deck.
function Core.cardAt(seed, index)
    if index < 1 or index > Core.DECK_CARDS then return Core.EMPTY end
    return (build(seed))[index]
end

--- The index-th token (1-based) of bonus stack `stack` for this seed.
function Core.bonusValueAt(seed, stack, index)
    if stack < 1 or stack > Core.BONUS_STACKS or index < 1 or index > Core.BONUS_DEPTH[stack] then return 0 end
    local _deck, bonus = build(seed)
    return bonus[stack][index]
end

-- Moves ----------------------------------------------------------------------------------------------

function Core.takeOne(slot) return { kind = "take", slot = slot } end
function Core.takeCamels() return { kind = "camels" } end
function Core.sell(good, count) return { kind = "sell", good = good, count = count } end
function Core.exchange(mask, give, camels)
    local g = {}
    for i = 1, Core.GOODS do g[i] = give and give[i] or 0 end
    return { kind = "exchange", mask = mask, give = g, camels = camels or 0 }
end

function Core.maskHas(mask, slot) return bit.band(mask, bit.lshift(1, slot - 1)) ~= 0 end
function Core.maskCount(mask)
    local n = 0
    for s = 1, Core.SLOTS do if Core.maskHas(mask, s) then n = n + 1 end end
    return n
end

-- Set-up -----------------------------------------------------------------------------------------------

function Core.new()
    local g = {
        seed = 0, deckTaken = 0, market = {}, hand = { {}, {} }, herd = { 0, 0 }, sold = {},
        goodsOwner = {}, bonusOwner = {}, last = nil, seals = { 0, 0 }, turn = 1, roundStarter = 1,
        phase = Core.PLAYING, round = 1,
    }
    for s = 1, 2 do for gd = 1, Core.GOODS do g.hand[s][gd] = 0 end end
    for gd = 1, Core.GOODS do g.sold[gd] = 0; g.goodsOwner[gd] = {} end
    for b = 1, Core.BONUS_STACKS do g.bonusOwner[b] = {} end
    for i = 1, Core.SLOTS do g.market[i] = Core.EMPTY end
    return g
end

--- Deals a fresh round: 3 camels to the market, 5 cards each (camels go to the herd), 2 more to the market.
function Core.deal(g, seed, starter)
    g.seed = seed
    g.last = nil
    local deck = build(seed)
    for s = 1, 2 do
        g.herd[s] = 0
        for gd = 1, Core.GOODS do g.hand[s][gd] = 0 end
    end
    for gd = 1, Core.GOODS do g.sold[gd] = 0; g.goodsOwner[gd] = {} end
    for b = 1, Core.BONUS_STACKS do g.bonusOwner[b] = {} end
    local at = 0
    for s = 1, 2 do
        for _i = 1, 5 do
            at = at + 1
            local card = deck[at]
            if card == Core.CAMEL then g.herd[s] = g.herd[s] + 1 else g.hand[s][card] = g.hand[s][card] + 1 end
        end
    end
    g.market[1], g.market[2], g.market[3] = Core.CAMEL, Core.CAMEL, Core.CAMEL
    at = at + 1; g.market[4] = deck[at]
    at = at + 1; g.market[5] = deck[at]
    g.deckTaken = at
    g.turn = starter
    g.roundStarter = starter
    g.phase = Core.PLAYING
end

function Core.newGame(g, seed, starter)
    g.seals[1], g.seals[2] = 0, 0
    g.round = 1
    Core.deal(g, seed, starter or 1)
end

-- Derived ----------------------------------------------------------------------------------------------

function Core.handSize(g, seat)
    local n = 0
    for gd = 1, Core.GOODS do n = n + g.hand[seat][gd] end
    return n
end

function Core.deckRemaining(g) return Core.DECK_CARDS - g.deckTaken end

function Core.marketCamels(g)
    local n = 0
    for i = 1, Core.SLOTS do if g.market[i] == Core.CAMEL then n = n + 1 end end
    return n
end

function Core.emptyPiles(g)
    local n = 0
    for gd = 1, Core.GOODS do if #g.goodsOwner[gd] >= Core.PILE_DEPTH[gd] then n = n + 1 end end
    return n
end

function Core.goodsDepth(g, good) return #g.goodsOwner[good] end

--- Goods tokens only. With `good`, just that pile's share.
function Core.goodsRupees(g, seat, good)
    local total = 0
    for gd = (good or 1), (good or Core.GOODS) do
        local owner = g.goodsOwner[gd]
        for i = 1, #owner do
            if owner[i] == seat then total = total + Core.GOODS_TOKENS[gd][i] end
        end
    end
    return total
end

function Core.goodsTokenCount(g, seat)
    local n = 0
    for gd = 1, Core.GOODS do
        for _i, o in ipairs(g.goodsOwner[gd]) do if o == seat then n = n + 1 end end
    end
    return n
end

function Core.bonusTokenCount(g, seat)
    local n = 0
    for b = 1, Core.BONUS_STACKS do
        for _i, o in ipairs(g.bonusOwner[b]) do if o == seat then n = n + 1 end end
    end
    return n
end

function Core.bonusRupees(g, seat)
    local total = 0
    for b = 1, Core.BONUS_STACKS do
        local owner = g.bonusOwner[b]
        for i = 1, #owner do
            if owner[i] == seat then total = total + Core.bonusValueAt(g.seed, b, i) end
        end
    end
    return total
end

--- 5 rupees to strictly more camels; 0 when equal (nobody takes it).
function Core.camelTokenSeat(g)
    if g.herd[1] > g.herd[2] then return 1 end
    if g.herd[2] > g.herd[1] then return 2 end
    return 0
end

function Core.score(g, seat)
    local total = Core.goodsRupees(g, seat) + Core.bonusRupees(g, seat)
    if Core.camelTokenSeat(g) == seat then total = total + Core.CAMEL_TOKEN end
    return total
end

--- What `viewer` may honestly total for `seat` mid-round: bonus tokens are face down, so only your own count.
function Core.visibleScore(g, viewer, seat)
    local total = Core.goodsRupees(g, seat)
    if Core.camelTokenSeat(g) == seat then total = total + Core.CAMEL_TOKEN end
    if viewer == seat then total = total + Core.bonusRupees(g, seat) end
    return total
end

--- Who takes the seal: rupees, then bonus tokens, then goods tokens, then camels. 0 when all four tie.
function Core.roundWinner(g)
    local a, b = Core.score(g, 1), Core.score(g, 2)
    if a ~= b then return a > b and 1 or 2 end
    a, b = Core.bonusTokenCount(g, 1), Core.bonusTokenCount(g, 2)
    if a ~= b then return a > b and 1 or 2 end
    a, b = Core.goodsTokenCount(g, 1), Core.goodsTokenCount(g, 2)
    if a ~= b then return a > b and 1 or 2 end
    if g.herd[1] ~= g.herd[2] then return g.herd[1] > g.herd[2] and 1 or 2 end
    return 0
end

--- 0 until somebody holds two seals.
function Core.matchWinner(g)
    for s = 1, 2 do if g.seals[s] >= Core.SEALS_TO_WIN then return s end end
    return 0
end

--- The token a pile would pay at 0-based depth `fromDepth`, or 0 if it has run out.
function Core.nextTokenValue(good, fromDepth)
    if fromDepth < 0 or fromDepth >= Core.PILE_DEPTH[good] then return 0 end
    return Core.GOODS_TOKENS[good][fromDepth + 1]
end

--- What selling `count` of `good` is worth in goods tokens right now.
function Core.saleValue(g, good, count)
    local depth = #g.goodsOwner[good]
    local total = 0
    for i = 1, count do
        local d = depth + i
        if d > Core.PILE_DEPTH[good] then break end
        total = total + Core.GOODS_TOKENS[good][d]
    end
    return total
end

-- Legality ---------------------------------------------------------------------------------------------

--- Why a move is not legal, as a short plain sentence, or nil when it is legal.
function Core.whyNot(g, move)
    if g.phase ~= Core.PLAYING then return "The round is over." end
    local seat = g.turn
    if move.kind == "take" then
        local card = g.market[move.slot or 0]
        if card == nil or card == Core.CAMEL or card == Core.EMPTY then return "Pick a goods card, not a camel." end
        if Core.handSize(g, seat) >= Core.HAND_LIMIT then return "Your hand is full (7 cards). Sell some first." end
        return nil
    elseif move.kind == "camels" then
        if Core.marketCamels(g) <= 0 then return "There are no camels in the market." end
        return nil
    elseif move.kind == "exchange" then
        local taken, takenCount = {}, 0
        for gd = 1, Core.GOODS do taken[gd] = 0 end
        for i = 1, Core.SLOTS do
            if Core.maskHas(move.mask, i) then
                local card = g.market[i]
                if card == Core.CAMEL or card == Core.EMPTY then return "Camels can never be taken in an exchange." end
                taken[card] = taken[card] + 1
                takenCount = takenCount + 1
            end
        end
        if takenCount < 2 then return "An exchange is at least 2 cards for 2." end
        local given = move.camels
        if move.camels > g.herd[seat] then return "You do not have that many camels." end
        for gd = 1, Core.GOODS do
            local n = move.give[gd]
            if n > g.hand[seat][gd] then return "You do not have those cards." end
            if n > 0 and taken[gd] > 0 then return "You cannot give a good you are taking." end
            given = given + n
        end
        if given ~= takenCount then
            return string.format("Give %d card%s to take %d.", takenCount, takenCount == 1 and "" or "s", takenCount)
        end
        local after = Core.handSize(g, seat) + takenCount
        for gd = 1, Core.GOODS do after = after - move.give[gd] end
        if after > Core.HAND_LIMIT then return "That would leave more than 7 cards in your hand." end
        return nil
    elseif move.kind == "sell" then
        local gd = move.good
        if gd == nil or gd < 1 or gd > Core.GOODS then return "Pick a good to sell." end
        if (move.count or 0) < 1 then return "Pick cards to sell." end
        if move.count > g.hand[seat][gd] then return "You do not have that many." end
        if Core.sellsInPairs(gd) and move.count < 2 then return "Diamonds, gold and silver sell 2 or more at a time." end
        return nil
    end
    return "Not a move."
end

function Core.isLegal(g, move) return Core.whyNot(g, move) == nil end

-- Applying ---------------------------------------------------------------------------------------------

--- Applies a legal move, tests for the end of the round, then flips the turn. Returns false if illegal.
function Core.apply(g, move)
    if not Core.isLegal(g, move) then return false end
    local seat = g.turn
    local refillFailed = false
    local bonusBefore = Core.bonusTokenCount(g, seat)
    local last = { kind = move.kind, mover = seat, card = 0, count = 0, value = 0, bonus = false }
    g.last = last

    if move.kind == "take" then
        last.card = g.market[move.slot]
        last.count = 1
    elseif move.kind == "camels" then
        last.count = Core.marketCamels(g)
    elseif move.kind == "exchange" then
        last.count = Core.maskCount(move.mask)
    else
        last.card = move.good
        last.count = move.count
        last.value = Core.saleValue(g, move.good, move.count)
    end

    if move.kind == "take" then
        local card = g.market[move.slot]
        g.hand[seat][card] = g.hand[seat][card] + 1
        if g.deckTaken < Core.DECK_CARDS then
            g.deckTaken = g.deckTaken + 1
            g.market[move.slot] = Core.cardAt(g.seed, g.deckTaken)
        else
            g.market[move.slot] = Core.EMPTY
            refillFailed = true
        end
    elseif move.kind == "camels" then
        for i = 1, Core.SLOTS do
            if g.market[i] == Core.CAMEL then
                g.herd[seat] = g.herd[seat] + 1
                if g.deckTaken < Core.DECK_CARDS then
                    g.deckTaken = g.deckTaken + 1
                    g.market[i] = Core.cardAt(g.seed, g.deckTaken)
                else
                    g.market[i] = Core.EMPTY
                    refillFailed = true
                end
            end
        end
    elseif move.kind == "exchange" then
        local slots = {}
        for i = 1, Core.SLOTS do
            if Core.maskHas(move.mask, i) then
                local card = g.market[i]
                g.hand[seat][card] = g.hand[seat][card] + 1
                slots[#slots + 1] = i
            end
        end
        local at = 0
        for gd = 1, Core.GOODS do
            for _i = 1, move.give[gd] do at = at + 1; g.market[slots[at]] = gd end
            g.hand[seat][gd] = g.hand[seat][gd] - move.give[gd]
        end
        for _i = 1, move.camels do at = at + 1; g.market[slots[at]] = Core.CAMEL end
        g.herd[seat] = g.herd[seat] - move.camels
    else
        local gd = move.good
        g.hand[seat][gd] = g.hand[seat][gd] - move.count
        g.sold[gd] = g.sold[gd] + move.count
        local owner = g.goodsOwner[gd]
        for _i = 1, move.count do
            if #owner >= Core.PILE_DEPTH[gd] then break end
            owner[#owner + 1] = seat
        end
        if move.count >= 3 then
            local stack = math.min(move.count, 5) - 2
            local bo = g.bonusOwner[stack]
            if #bo < Core.BONUS_DEPTH[stack] then bo[#bo + 1] = seat end
        end
    end

    if Core.bonusTokenCount(g, seat) > bonusBefore then last.bonus = true end

    if refillFailed or Core.emptyPiles(g) >= 3 then
        local winner = Core.roundWinner(g)
        if winner > 0 then g.seals[winner] = g.seals[winner] + 1 end
        g.phase = Core.matchWinner(g) > 0 and Core.GAME_OVER or Core.ROUND_OVER
        return true
    end
    g.turn = 3 - seat
    return true
end

--- Deals the next round, loser first. Only valid in ROUND_OVER.
function Core.startNextRound(g, seed)
    if g.phase ~= Core.ROUND_OVER then return end
    local winner = Core.roundWinner(g)
    local starter = winner > 0 and (3 - winner) or g.roundStarter
    g.round = g.round + 1
    Core.deal(g, seed, starter)
end

-- Narration --------------------------------------------------------------------------------------------

--- The last move in words. `names[seat]` is who to call each seat ("You", "The computer", "Player 2").
function Core.describeLast(g, names)
    local l = g.last
    if not l then return "" end
    local who = names[l.mover] or "Someone"
    local text
    if l.kind == "take" then
        text = string.format("%s took a %s", who, l.card == Core.CAMEL and "camel" or Core.GOOD_NAMES[l.card])
    elseif l.kind == "camels" then
        text = string.format("%s took %d camel%s", who, l.count, l.count == 1 and "" or "s")
    elseif l.kind == "exchange" then
        text = string.format("%s exchanged %d cards", who, l.count)
    else
        text = string.format("%s sold %d %s for %d", who, l.count, Core.GOOD_NAMES[l.card], l.value)
    end
    if l.bonus then text = text .. " + bonus" end
    return text
end

-- What a player is allowed to know ---------------------------------------------------------------------

--- Builds what the player in `seat` can see. The opponent's hand is only a number.
function Core.observe(g, seat)
    local o = {
        seat = seat, market = {}, hand = {}, herd = { g.herd[1], g.herd[2] }, goodsDepth = {}, bonusDepth = {},
        unseen = {}, seals = { g.seals[1], g.seals[2] },
    }
    local them = 3 - seat
    for i = 1, Core.SLOTS do o.market[i] = g.market[i] end
    for gd = 1, Core.GOODS do
        o.hand[gd] = g.hand[seat][gd]
        o.goodsDepth[gd] = #g.goodsOwner[gd]
    end
    for b = 1, Core.BONUS_STACKS do o.bonusDepth[b] = #g.bonusOwner[b] end
    o.opponentHandSize = Core.handSize(g, them)
    o.deckRemaining = Core.deckRemaining(g)
    for gd = 1, Core.GOODS do
        local seen = o.hand[gd] + g.sold[gd]
        for i = 1, Core.SLOTS do if g.market[i] == gd then seen = seen + 1 end end
        local left = Core.GOOD_SUPPLY[gd] - seen
        o.unseen[gd] = left > 0 and left or 0
    end
    local camelsLeft = Core.CAMEL_SUPPLY - (g.herd[1] + g.herd[2] + Core.marketCamels(g))
    o.unseenCamels = camelsLeft > 0 and camelsLeft or 0
    o.yourGoodsRupees = Core.goodsRupees(g, seat)
    o.yourBonusRupees = Core.bonusRupees(g, seat)
    o.theirGoodsRupees = Core.goodsRupees(g, them)
    o.yourBonusCount = Core.bonusTokenCount(g, seat)
    o.theirBonusCount = Core.bonusTokenCount(g, them)
    o.emptyPiles = Core.emptyPiles(g)
    return o
end

local function copyList(t)
    local c = {}
    for i = 1, #t do c[i] = t[i] end
    return c
end

-- Mean of what is left in a bonus stack's whole set, integer (the C++ divides ints).
local function meanBonusOfStack(stack)
    local total = 0
    for i = 1, Core.BONUS_DEPTH[stack] do total = total + Core.BONUS_TOKENS[stack][i] end
    return math.floor(total / Core.BONUS_DEPTH[stack])
end
Core.MEAN_BONUS = { meanBonusOfStack(1), meanBonusOfStack(2), meanBonusOfStack(3) }

--- The observation you would hold after playing `move` yourself. Refilled slots come back as UNKNOWN.
function Core.after(obs, move)
    local out = {}
    for k, v in pairs(obs) do out[k] = v end
    out.market, out.hand, out.herd = copyList(obs.market), copyList(obs.hand), copyList(obs.herd)
    out.goodsDepth, out.bonusDepth = copyList(obs.goodsDepth), copyList(obs.bonusDepth)
    local seat = obs.seat
    if move.kind == "take" then
        local card = obs.market[move.slot]
        if card <= Core.GOODS then out.hand[card] = out.hand[card] + 1 end
        out.market[move.slot] = Core.UNKNOWN
        if out.deckRemaining > 0 then out.deckRemaining = out.deckRemaining - 1 end
    elseif move.kind == "camels" then
        for i = 1, Core.SLOTS do
            if obs.market[i] == Core.CAMEL then
                out.herd[seat] = out.herd[seat] + 1
                out.market[i] = Core.UNKNOWN
                if out.deckRemaining > 0 then out.deckRemaining = out.deckRemaining - 1 end
            end
        end
    elseif move.kind == "exchange" then
        local slots = {}
        for i = 1, Core.SLOTS do
            if Core.maskHas(move.mask, i) then
                local card = obs.market[i]
                if card <= Core.GOODS then out.hand[card] = out.hand[card] + 1 end
                slots[#slots + 1] = i
            end
        end
        local at = 0
        for gd = 1, Core.GOODS do
            for _i = 1, move.give[gd] do at = at + 1; out.market[slots[at]] = gd end
            out.hand[gd] = out.hand[gd] - move.give[gd]
        end
        for _i = 1, move.camels do at = at + 1; out.market[slots[at]] = Core.CAMEL end
        out.herd[seat] = out.herd[seat] - move.camels
    elseif move.kind == "sell" then
        local gd = move.good
        out.hand[gd] = out.hand[gd] - move.count
        local paid = 0
        for _i = 1, move.count do
            if out.goodsDepth[gd] >= Core.PILE_DEPTH[gd] then break end
            paid = paid + Core.GOODS_TOKENS[gd][out.goodsDepth[gd] + 1]
            out.goodsDepth[gd] = out.goodsDepth[gd] + 1
        end
        out.yourGoodsRupees = out.yourGoodsRupees + paid
        if move.count >= 3 then
            local stack = math.min(move.count, 5) - 2
            if out.bonusDepth[stack] < Core.BONUS_DEPTH[stack] then
                out.bonusDepth[stack] = out.bonusDepth[stack] + 1
                out.yourBonusCount = out.yourBonusCount + 1
                out.yourBonusRupees = out.yourBonusRupees + Core.MEAN_BONUS[stack]
            end
        end
    end
    local empty = 0
    for gd = 1, Core.GOODS do if out.goodsDepth[gd] >= Core.PILE_DEPTH[gd] then empty = empty + 1 end end
    out.emptyPiles = empty
    return out
end

-- Save and restore -------------------------------------------------------------------------------------

local function copyDeep(t)
    if type(t) ~= "table" then return t end
    local c = {}
    for k, v in pairs(t) do c[k] = copyDeep(v) end
    return c
end
Core.copy = copyDeep

--- Checks a saved game obeys the rules (every card is somewhere, hand limit, token piles). Returns true or false.
function Core.valid(g)
    if type(g) ~= "table" then return false end
    local ok = pcall(function()
        assert(type(g.seed) == "number" and type(g.deckTaken) == "number")
        assert(g.deckTaken >= 0 and g.deckTaken <= Core.DECK_CARDS)
        assert(g.turn == 1 or g.turn == 2)
        assert(g.phase >= 0 and g.phase <= 2)
        local cards = Core.handSize(g, 1) + Core.handSize(g, 2) + g.herd[1] + g.herd[2] + Core.deckRemaining(g)
        for i = 1, Core.SLOTS do
            assert(type(g.market[i]) == "number" and g.market[i] >= 1 and g.market[i] <= Core.EMPTY)
            if g.market[i] ~= Core.EMPTY then cards = cards + 1 end
        end
        for gd = 1, Core.GOODS do
            cards = cards + g.sold[gd]
            assert(#g.goodsOwner[gd] <= Core.PILE_DEPTH[gd])
        end
        for b = 1, Core.BONUS_STACKS do assert(#g.bonusOwner[b] <= Core.BONUS_DEPTH[b]) end
        assert(cards == 55)
        assert(Core.handSize(g, 1) <= Core.HAND_LIMIT and Core.handSize(g, 2) <= Core.HAND_LIMIT)
        assert(type(g.seals[1]) == "number" and type(g.seals[2]) == "number")
        assert(type(g.round) == "number")
    end)
    return ok
end

return Core
