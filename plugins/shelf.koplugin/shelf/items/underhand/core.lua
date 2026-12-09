--[[--
Underhand's rules: a port of CrossPlay's UnderhandEngine.cpp and UnderhandCards.cpp. Pure Lua (LuaJIT's
`ffi` and `bit` only), so it runs under plain LuaJIT.

Conventions of this port (the C++ numbers things from 0):
  * resources are arrays 1..6 in the engine's order: RELIC, MONEY, CULTIST, FOOD, PRISONER, SUSPICION
  * options (k) and gods are numbered from 1
  * piles are Lua arrays; the top of the draw pile is its LAST element
  * a game is plain data (numbers, strings, booleans, tables), so it can be saved as it is
  * random numbers go through `random:below(n)` (0 .. n-1), asked for in the order the original asks
    for them; tests pass a scripted object with the same method

The rules, as in the C++ and the original game:
  deal, reshuffle by weight, exact payment with relics as wildcards, locked losing options, foresight,
  punishments (Greed, Police Raid, Desperate Measures), wins that summon a god, losses, the tutorial run.
]]

local bit = require("bit")
local ffi = require("ffi")

local Core = {}

Core.RELIC, Core.MONEY, Core.CULTIST, Core.FOOD, Core.PRISONER, Core.SUSPICION = 1, 2, 3, 4, 5, 6
local RELIC, MONEY, CULTIST, FOOD, PRISONER, SUSPICION = 1, 2, 3, 4, 5, 6
Core.RESOURCES = 6
local RESOURCES = 6
Core.HALF = 420          -- a cost or gain of half of what you hold, rounded up
Core.ONLY_IF_NONE = 840  -- payable only while you hold none
local HALF, ONLY_IF_NONE = Core.HALF, Core.ONLY_IF_NONE
Core.MAX_OPTIONS = 3
Core.CAPACITY = 200      -- cards in one pile; the real deck never holds more than about 40
local CAPACITY = Core.CAPACITY
local FORESIGHT_CARDS = 3

-- Card ids the engine names in code rather than in the data.
Core.IDS = {
    tutorial = 71,      -- on top of the first deck until a tutorial run is won
    rumors = 29,        -- dealt into the top five cards of every run
    rumors_depth = 5,
    greed = 56,         -- punishment: too many resources
    police = 2,         -- punishment: too much suspicion
    desperate = 27,     -- punishment: no food
    always_dealt = { 27, 29, 57, 79, 85, 106 },
    -- Quest openers that become initial once enough gods have been summoned.
    tiers = { { card = 85, gods = 3 }, { card = 106, gods = 3 }, { card = 79, gods = 5 }, { card = 57, gods = 5 } },
}
local IDS = Core.IDS

-- Random numbers -------------------------------------------------------------------------------

--- xorshift64*, the same generator as the C++ `Rng`, so a seed plays out the same way.
local Rng = {}
Rng.__index = Rng
Core.Rng = Rng
local MULTIPLIER = 0x2545F4914F6CDD1DULL
local TWO32 = 4294967296
local TWO32ULL = 4294967296ULL

function Rng.new(seed)
    local s = ffi.new("uint64_t", seed or 1)
    if s == 0 then s = ffi.new("uint64_t", 1) end
    return setmetatable({ s = s }, Rng)
end

--- Uniform integer in [0, n); 0 when n <= 1.
function Rng:below(n)
    if n <= 1 then return 0 end
    local limit = TWO32 - (TWO32 % n)
    local r
    local s = self.s
    repeat
        s = bit.bxor(s, bit.rshift(s, 12))
        s = bit.bxor(s, bit.lshift(s, 25))
        s = bit.bxor(s, bit.rshift(s, 27))
        r = tonumber(bit.rshift(ffi.cast("uint64_t", s) * MULTIPLIER, 32))
    until r < limit
    self.s = ffi.cast("uint64_t", s)
    return r % n
end

--- The state as 16 hex digits (a Lua number cannot hold 64 bits), and back.
function Rng:state()
    local s = self.s
    return string.format("%08x%08x", tonumber(s / TWO32ULL), tonumber(s % TWO32ULL))
end

function Rng.fromState(text)
    local hi, lo = tostring(text or ""):match("^(%x%x%x%x%x%x%x%x)(%x%x%x%x%x%x%x%x)$")
    if not hi then return Rng.new(1) end
    local s = ffi.new("uint64_t", tonumber(hi, 16)) * TWO32ULL + ffi.new("uint64_t", tonumber(lo, 16))
    if s == 0 then s = ffi.new("uint64_t", 1) end
    return setmetatable({ s = s }, Rng)
end

-- Counts (6 resources) -------------------------------------------------------------------------

local function zeros() return { 0, 0, 0, 0, 0, 0 } end
local function copy(c) return { c[1], c[2], c[3], c[4], c[5], c[6] } end
local function total(c) return c[1] + c[2] + c[3] + c[4] + c[5] + c[6] end
local function same(a, b)
    for r = 1, RESOURCES do if a[r] ~= b[r] then return false end end
    return true
end
Core.zeros, Core.copy, Core.total, Core.same = zeros, copy, total, same

-- Cards --------------------------------------------------------------------------------------

local Cards = {}
Cards.__index = Cards
Core.Cards = Cards

--- Wraps the generated data (data.lua): { gods = {...}, cards = {...} }.
function Cards.new(data)
    local self = setmetatable({ list = data.cards, gods = data.gods, by_id = {} }, Cards)
    for _i, c in ipairs(data.cards) do self.by_id[c.id] = c end
    return self
end

function Cards:card(id) return self.by_id[id] end
function Cards:count() return #self.list end
function Cards:godCount() return #self.gods end
function Cards:god(i) return self.gods[i] end
function Cards:optionCount()
    local n = 0
    for _i, c in ipairs(self.list) do n = n + #c.options end
    return n
end

--- Checks the card data holds every card the rules name. Returns true, or false and why.
function Cards:rulesFit()
    for _i, id in ipairs({ IDS.tutorial, IDS.rumors, IDS.greed, IDS.police, IDS.desperate }) do
        if not self.by_id[id] then return false, "a card the rules name is missing" end
    end
    for _i, tier in ipairs(IDS.tiers) do
        if not self.by_id[tier.card] then return false, "a quest opener is missing" end
    end
    if #self.gods > 8 then return false, "more gods than the profile has bits" end
    return true
end

-- Piles --------------------------------------------------------------------------------------

--- Inserts at 0-based position `at` (clamped), as the C++ Pile does. False (and `overflowed` set) when full.
local function insert(game, pile, at, id)
    if #pile >= CAPACITY then
        game.overflowed = true
        return false
    end
    if at < 0 then at = 0 end
    if at > #pile then at = #pile end
    table.insert(pile, at + 1, id)
    return true
end

local function push(game, pile, id) return insert(game, pile, #pile, id) end

Core.insert, Core.push = insert, push

-- Profile ------------------------------------------------------------------------------------

--- What outlives a run: which gods have been summoned (a bit per god, god g is bit g-1), the last of them
--- (0 for none) and whether the tutorial has been won.
function Core.newProfile()
    return { summoned = 0, previous = 0, tutorial_done = false }
end

function Core.summonedCount(profile)
    local n = 0
    local bits = profile.summoned
    while bits ~= 0 do
        bits = bit.band(bits, bits - 1)
        n = n + 1
    end
    return n
end

function Core.isSummoned(profile, god)
    return bit.band(profile.summoned, bit.lshift(1, god - 1)) ~= 0
end

-- Game ---------------------------------------------------------------------------------------

function Core.newGame()
    return {
        held = zeros(),
        draw = {}, discard = {},
        card = 0,                              -- the card on the table
        cost = { zeros(), zeros(), zeros() },  -- resolved when the card was drawn
        gain = { zeros(), zeros(), zeros() },
        rolled = { {}, {}, {} },               -- cards an option rolls at random
        locked = { false, false, false },      -- losing options locked while another can be paid
        phase = "choosing",                    -- "choosing" | "foresight" | "won" | "lost"
        loss = "none",                         -- "none" | "choice" | "stuck" | "nocards" | "gaveup"
        god = 0,                               -- summoned, when won
        tutorial = false,
        seen = {}, seen_out = {},              -- foresight: the next cards, top first, and which to discard
        may_discard = false,
        played = 0, played_option = 0,         -- the card and option of the last choice
        paid = zeros(), lost = zeros(), gained = zeros(),
        added = {},                            -- { { card =, copies = }, ... } the last choice shuffled in
        reshuffled = false,
        overflowed = false,
        turn = 0,
    }
end

local STARTING_HAND = { 0, 2, 2, 2, 2, 0 }

local function isPunishment(id)
    return id == IDS.greed or id == IDS.police or id == IDS.desperate
end

--- The three rolls' chances in percent for this hand: 35 at the threshold and 15 more per point past it.
local function oddsFor(held)
    local function curve(n, threshold)
        if n < threshold then return 0 end
        local percent = 35 + 15 * (n - threshold)
        return percent < 100 and percent or 100
    end
    return {
        greed = curve(total(held), 16),
        police = curve(held[SUSPICION], 5),
        desperate = held[FOOD] == 0 and 20 or 0,
    }
end

--- The chance, in percent, of each punishment being rolled before the next draw if the hand stood as it is
--- (or as `hand`). All 0 in the tutorial and on a punishment card, after which nothing is rolled.
function Core.punishmentOdds(game, hand)
    if game.tutorial or isPunishment(game.card) then return { greed = 0, police = 0, desperate = 0 } end
    return oddsFor(hand or game.held)
end

local function alwaysDealt(id)
    for _i, a in ipairs(IDS.always_dealt) do
        if a == id then return true end
    end
    return false
end

--- OptionModel::satisfiability: 0 when `offer` pays `cost` exactly, below 0 when it pays too much, 1 when short.
function Core.satisfiability(cost, swap, offer)
    local need = copy(cost)
    offer = copy(offer)
    if swap then
        need[CULTIST] = need[CULTIST] + need[PRISONER]
        need[PRISONER] = 0
        offer[CULTIST] = offer[CULTIST] + offer[PRISONER]
        offer[PRISONER] = 0
    end
    for r = MONEY, RESOURCES do need[r] = need[r] - offer[r] end
    -- Relics pay a relic cost first, then any shortfall, in resource order.
    local relics = offer[RELIC]
    for r = 1, RESOURCES do
        if relics <= 0 then break end
        if need[r] > 0 then
            local use = math.min(need[r], relics)
            need[r] = need[r] - use
            relics = relics - use
        end
    end
    need[RELIC] = need[RELIC] - relics
    local sum = 0
    for r = 1, RESOURCES do
        if need[r] > 0 then return 1 end
        sum = sum + need[r]
    end
    return sum
end

local function optionOnTable(game, cards, k) return cards:card(game.card).options[k] end

local function onTable(game, cards, k)
    local card = cards:card(game.card)
    return card ~= nil and k >= 1 and k <= #card.options
end

-- OptionModel::isSatisfiable: what is held could pay option k.
local function satisfiable(game, cards, k)
    local o = optionOnTable(game, cards, k)
    return Core.satisfiability(game.cost[k], o.swap or false, game.held) < 1 and total(game.held) >= (o.random_cost or 0)
end

--- Whether option k of the card on the table can be paid from what is held.
function Core.affordable(game, cards, k)
    return game.phase == "choosing" and onTable(game, cards, k) and satisfiable(game, cards, k)
end

--- Whether `offer` pays option k exactly, as the original requires: relics stand in for anything and, where
--- the option allows, cultists and prisoners for each other.
function Core.exact(game, cards, k, offer)
    if not Core.affordable(game, cards, k) then return false end
    for r = 1, RESOURCES do
        if offer[r] < 0 or offer[r] > game.held[r] then return false end
    end
    return Core.satisfiability(game.cost[k], optionOnTable(game, cards, k).swap or false, offer) == 0
end

--- A payment for option k, keeping relics and cultists where it can: the named resources first, prisoners
--- before cultists, relics for what is short. Returns the counts, or nil when it cannot be paid.
function Core.suggest(game, cards, k)
    if not Core.affordable(game, cards, k) then return nil end
    local need, held = game.cost[k], game.held
    local p = zeros()
    local shortfall = 0
    local function take(r, want)
        local t = math.min(held[r], want)
        p[r] = p[r] + t
        return want - t
    end
    if optionOnTable(game, cards, k).swap then
        shortfall = shortfall + take(CULTIST, take(PRISONER, need[CULTIST] + need[PRISONER]))
    else
        shortfall = shortfall + take(CULTIST, need[CULTIST])
        shortfall = shortfall + take(PRISONER, need[PRISONER])
    end
    shortfall = shortfall + take(MONEY, need[MONEY])
    shortfall = shortfall + take(FOOD, need[FOOD])
    shortfall = shortfall + take(SUSPICION, need[SUSPICION])
    p[RELIC] = need[RELIC] + shortfall
    return p
end

-- DeckModel::reshuffle. The remaining draw pile joins the discard pile, which is shuffled, and the new draw
-- pile is built by picking cards one at a time with chance proportional to weight. Each pick goes to the
-- bottom, so the first card picked is the first drawn.
function Core.reshuffle(game, cards, random)
    local pool, draw = game.discard, game.draw
    local moved = math.min(#draw, CAPACITY - #pool)
    if moved < #draw then game.overflowed = true end
    local merged = {}
    for i = 1, moved do merged[i] = draw[i] end
    for i = 1, #pool do merged[moved + i] = pool[i] end
    pool = merged
    game.discard = pool
    game.draw = {}
    draw = game.draw

    local n = #pool
    for i = 0, n - 2 do
        local j = i + random:below(n - i)
        pool[i + 1], pool[j + 1] = pool[j + 1], pool[i + 1]
    end

    local weight = 0
    for i = 1, #pool do weight = weight + cards:card(pool[i]).weight end
    while #pool > 0 do
        local r = random:below(weight)
        local sum = 0
        for i = 1, #pool do
            local w = cards:card(pool[i]).weight
            sum = sum + w
            if sum > r then
                weight = weight - w
                table.insert(draw, 1, table.remove(pool, i))
                break
            end
        end
    end
    game.reshuffled = true
end

-- DeckController::resolvePunishments: at most one, placed on top of the deck.
function Core.punish(game, random)
    local odds = oddsFor(game.held)
    if odds.greed > 0 and random:below(100) < odds.greed then
        push(game, game.draw, IDS.greed)
    elseif odds.police > 0 and random:below(100) < odds.police then
        push(game, game.draw, IDS.police)
    elseif odds.desperate > 0 and random:below(100) < odds.desperate then
        push(game, game.draw, IDS.desperate)
    end
end

-- DeckController::createOptionModelFromOption for each option on the card, then the lock on losing options.
function Core.resolve(game, cards, random)
    local card = cards:card(game.card)
    for k = 1, Core.MAX_OPTIONS do
        game.cost[k] = zeros()
        game.gain[k] = zeros()
        game.rolled[k] = {}
        local o = card.options[k]
        if o then
            for r = 1, RESOURCES do
                local held = game.held[r]
                local cost = o.cost[r]
                if cost == ONLY_IF_NONE then
                    cost = held ~= 0 and ONLY_IF_NONE or 0
                elseif cost == HALF then
                    cost = math.floor((held + 1) / 2)
                end
                game.cost[k][r] = cost
                game.gain[k][r] = o.gain[r] == HALF and math.floor((held + 1) / 2) or o.gain[r]
            end
            if o.roll then
                local span = o.roll.high - o.roll.low + 1
                for j = 1, o.roll.count do
                    local id = o.roll.low + random:below(span)
                    if not o.roll.repeats then
                        local again = 1
                        while again <= j - 1 do
                            if game.rolled[k][again] == id then
                                id = o.roll.low + random:below(span)
                                again = 0
                            end
                            again = again + 1
                        end
                    end
                    game.rolled[k][j] = id
                end
            end
        end
    end

    -- DeckController::nextEventCard: an option that ends the run is locked while another option can be paid.
    -- Checked in order, each against the others as they stand by then.
    local n = #card.options
    local open = {}
    for k = 1, n do open[k] = satisfiable(game, cards, k) end
    game.locked = { false, false, false }
    for k = 1, n do
        if card.options[k].lose then
            local other = false
            for j = 1, n do other = other or (j ~= k and open[j]) end
            if other then
                game.cost[k] = { ONLY_IF_NONE, ONLY_IF_NONE, ONLY_IF_NONE, ONLY_IF_NONE, ONLY_IF_NONE, ONLY_IF_NONE }
                open[k] = false
                game.locked[k] = true
            end
        end
    end
end

local function drawTop(game, cards, random)
    if #game.draw == 0 then Core.reshuffle(game, cards, random) end
    if #game.draw > 0 then return table.remove(game.draw) end
    return 0
end

local function anyAffordable(game, cards)
    for k = 1, #cards:card(game.card).options do
        if Core.affordable(game, cards, k) then return true end
    end
    return false
end

-- DeckController::nextEventCard.
function Core.nextCard(game, cards, random)
    if game.card ~= 0 and not game.tutorial and not isPunishment(game.card) then Core.punish(game, random) end
    game.card = drawTop(game, cards, random)
    game.phase = "choosing"
    if game.card == 0 then
        game.phase = "lost"
        game.loss = "nocards"
        return
    end
    Core.resolve(game, cards, random)
    game.turn = game.turn + 1
    if not anyAffordable(game, cards) then
        game.phase = "lost"
        game.loss = "stuck"
    end
end

-- After a choice: foresight discards, then the played card, then the next. In the tutorial the choice's
-- shuffle-ins went on top after the peek, so the cards seen sit under them; the card marked is the card
-- discarded.
local function advance(game, cards, random)
    local above = 0
    if game.tutorial and #game.seen > 0 then
        for _i, a in ipairs(game.added) do above = above + a.copies end
    end
    local removed = 0
    for i = 0, #game.seen - 1 do
        if game.seen_out[i + 1] then
            local at = #game.draw - 1 - above - (i - removed)  -- 0-based
            if at >= 0 then
                push(game, game.discard, table.remove(game.draw, at + 1))
            end
            removed = removed + 1
        end
    end
    game.seen, game.seen_out = {}, {}
    if cards:card(game.card).recurring then push(game, game.discard, game.card) end
    Core.nextCard(game, cards, random)
end

--- A new run: the starting hand, the deck dealt, the first card drawn. The last god's unlock cards are dealt
--- into this run only, so `profile.previous` is spent. Returns the game.
function Core.start(cards, profile, random)
    local game = Core.newGame()
    game.tutorial = not profile.tutorial_done
    game.held = game.tutorial and zeros() or copy(STARTING_HAND)

    -- DeckController::compileDeck, with StartupController::init's tiers.
    local gods = Core.summonedCount(profile)
    local coin, sure = {}, {}
    for id = 1, 255 do
        local c = cards:card(id)
        if c then
            local dealt = c.initial
            for _i, tier in ipairs(IDS.tiers) do
                if tier.card == id and gods >= tier.gods then dealt = true end
            end
            if dealt then
                if alwaysDealt(c.id) then sure[#sure + 1] = c.id else coin[#coin + 1] = c.id end
            end
        end
    end
    if profile.previous >= 1 and profile.previous <= cards:godCount() then
        for _i, id in ipairs(cards:god(profile.previous).unlock) do sure[#sure + 1] = id end
    end
    profile.previous = 0

    -- DeckModel::init.
    for i = 1, #coin do
        if random:below(2) == 0 then push(game, game.draw, coin[i]) end
    end
    for i = 1, #sure do push(game, game.draw, sure[i]) end
    Core.reshuffle(game, cards, random)
    game.reshuffled = false

    insert(game, game.draw, #game.draw - random:below(IDS.rumors_depth), IDS.rumors)
    if game.tutorial then push(game, game.draw, IDS.tutorial) end
    Core.nextCard(game, cards, random)
    return game
end

--- Takes option k, paid with `offer`, which must be held and exact. Afterwards the run has ended, is showing
--- foresight, or has the next card on the table. False (and nothing changed) when the payment is refused.
function Core.choose(game, cards, k, offer, random)
    if not Core.exact(game, cards, k, offer) then return false end
    local o = optionOnTable(game, cards, k)

    -- ResourceController::fulfillOption: the payment, then any random loss, a type at a time until one is held.
    for r = 1, RESOURCES do game.held[r] = game.held[r] - offer[r] end
    game.played = game.card
    game.played_option = k
    game.paid = copy(offer)
    game.lost = zeros()
    game.added = {}
    game.reshuffled = false
    local n = 0
    while n < (o.random_cost or 0) and total(game.held) > 0 do
        local r
        repeat
            r = random:below(RESOURCES) + 1
        until game.held[r] >= 1
        game.held[r] = game.held[r] - 1
        game.lost[r] = game.lost[r] + 1
        n = n + 1
    end
    for r = 1, RESOURCES do game.held[r] = game.held[r] + game.gain[k][r] end
    game.gained = copy(game.gain[k])

    if o.win then
        game.phase = "won"
        game.god = o.win
        return true
    end
    if o.lose then
        game.phase = "lost"
        game.loss = "choice"
        return true
    end

    -- DeckController::fulfillOption. With fewer than three cards left the original reshuffles and shows
    -- nothing; this shows the reshuffled top.
    if o.foresight then
        if #game.draw < FORESIGHT_CARDS then Core.reshuffle(game, cards, random) end
        local count = math.min(FORESIGHT_CARDS, #game.draw)
        game.seen, game.seen_out = {}, {}
        for i = 1, count do
            game.seen[i] = game.draw[#game.draw - (i - 1)]
            game.seen_out[i] = false
        end
        game.may_discard = o.foresight_discard or false
    end

    -- Shuffled-in cards wait in the discard pile for the next reshuffle, except in the tutorial, which deals
    -- them straight onto the deck.
    local into = game.tutorial and game.draw or game.discard
    for _i, a in ipairs(o.add or {}) do
        for _c = 1, a.copies do push(game, into, a.card) end
        game.added[#game.added + 1] = { card = a.card, copies = a.copies }
    end
    if o.roll then
        for j = 1, o.roll.count do
            push(game, into, game.rolled[k][j])
            game.added[#game.added + 1] = { card = game.rolled[k][j], copies = 1 }
        end
    end

    if o.foresight then
        game.phase = "foresight"
        return true
    end
    advance(game, cards, random)
    return true
end

--- During foresight: mark or unmark the i-th seen card (from 1) for discard.
function Core.toggleDiscard(game, i)
    if game.phase ~= "foresight" or not game.may_discard or i < 1 or i > #game.seen then return end
    game.seen_out[i] = not game.seen_out[i]
end

--- Leaves foresight and draws the next card.
function Core.endForesight(game, cards, random)
    if game.phase ~= "foresight" then return end
    game.phase = "choosing"
    advance(game, cards, random)
end

--- Ends the run in progress as the player's own choice (the original's Forfeit): a loss like any other.
function Core.giveUp(game)
    if game.phase ~= "choosing" and game.phase ~= "foresight" then return end
    game.phase = "lost"
    game.loss = "gaveup"
end

--- Records a finished run in the profile.
function Core.finish(profile, game)
    profile.previous = 0
    if game.phase ~= "won" or game.god < 1 then return end
    profile.summoned = bit.bor(profile.summoned, bit.lshift(1, game.god - 1))
    profile.previous = game.god
    if game.tutorial then profile.tutorial_done = true end
end

--- The original's two settings. Replaying the tutorial keeps the gods summoned; starting over forgets
--- everything, the tutorial with it (Reset Tutorial and Reset Game).
function Core.replayTutorial(profile) profile.tutorial_done = false end

function Core.startOver(profile)
    profile.summoned, profile.previous, profile.tutorial_done = 0, 0, false
end

-- Saved data ---------------------------------------------------------------------------------

local function isCounts(c)
    if type(c) ~= "table" then return false end
    for r = 1, RESOURCES do
        if type(c[r]) ~= "number" or c[r] ~= math.floor(c[r]) then return false end
    end
    return true
end

local function isPile(cards, pile)
    if type(pile) ~= "table" or #pile > CAPACITY then return false end
    for i = 1, #pile do
        if not cards:card(pile[i]) then return false end
    end
    return true
end

--- Whether a game read back from storage is one these cards can continue.
function Core.valid(game, cards)
    if type(game) ~= "table" then return false end
    if not isCounts(game.held) then return false end
    for r = 1, RESOURCES do
        if game.held[r] < 0 then return false end
    end
    if not isPile(cards, game.draw) or not isPile(cards, game.discard) then return false end
    for _i, field in ipairs({ "paid", "lost", "gained" }) do
        if not isCounts(game[field]) then return false end
    end
    if type(game.cost) ~= "table" or type(game.gain) ~= "table" or type(game.rolled) ~= "table"
        or type(game.locked) ~= "table" then return false end
    for k = 1, Core.MAX_OPTIONS do
        if not isCounts(game.cost[k]) or not isCounts(game.gain[k]) or type(game.rolled[k]) ~= "table" then return false end
        for _j, id in ipairs(game.rolled[k]) do
            if not cards:card(id) then return false end
        end
    end
    if type(game.tutorial) ~= "boolean" or type(game.turn) ~= "number" then return false end
    local phase = game.phase
    if phase == "choosing" or phase == "foresight" then
        if not cards:card(game.card) then return false end
    elseif phase == "won" then
        if type(game.god) ~= "number" or game.god < 1 or game.god > cards:godCount() then return false end
    elseif phase == "lost" then
        local l = game.loss
        if l ~= "choice" and l ~= "stuck" and l ~= "nocards" and l ~= "gaveup" then return false end
    else
        return false
    end
    if type(game.seen) ~= "table" or #game.seen > FORESIGHT_CARDS or type(game.seen_out) ~= "table" then return false end
    for i = 1, #game.seen do
        if not cards:card(game.seen[i]) then return false end
    end
    -- What the last choice did, which the screen reads back.
    if type(game.played) ~= "number" or (game.played ~= 0 and not cards:card(game.played)) then return false end
    if type(game.played_option) ~= "number" or game.played_option < 0 or game.played_option > Core.MAX_OPTIONS then return false end
    if game.played ~= 0 and game.played_option ~= 0 and not cards:card(game.played).options[game.played_option] then return false end
    if type(game.added) ~= "table" or #game.added > 6 then return false end
    for _i, a in ipairs(game.added) do
        if type(a) ~= "table" or not cards:card(a.card) or type(a.copies) ~= "number" then return false end
    end
    return true
end

return Core
