--[[--
The words and marks a screen shows for an Underhand game: a port of CrossPlay's UnderhandView.cpp.
Pure Lua, no KOReader modules. Same numbering as core.lua (resources 1..6, options and gods from 1).

A "token" is { kind = "count" | "either" | "random" | "symbol", resource = 1..6, amount = n } and a list of
tokens is a plain array. Ways to pay are count arrays (6 numbers) as in the engine.
]]

local Core = require("shelf/items/underhand/core")

local View = {}

local RELIC, MONEY, CULTIST, FOOD, PRISONER, SUSPICION = 1, 2, 3, 4, 5, 6
local RESOURCES = 6
local HALF, ONLY_IF_NONE = Core.HALF, Core.ONLY_IF_NONE
local zeros, copy, total = Core.zeros, Core.copy, Core.total

View.MOST_PAYMENTS = 64

local SINGULAR = { "RELIC", "MONEY", "CULTIST", "FOOD", "PRISONER", "SUSPICION" }
local PLURAL = { "RELICS", "MONEY", "CULTISTS", "FOOD", "PRISONERS", "SUSPICION" }

--- "MONEY", "CULTIST" for one and "CULTISTS" for more.
function View.resourceName(resource, count)
    return (count == 1 and SINGULAR or PLURAL)[resource] or ""
end

--- "open" (can be paid), "short" (cannot be paid from what is held) or "locked" (ends the run while another
--- option is open).
function View.optionState(game, cards, k)
    if game.locked[k] then return "locked" end
    return Core.affordable(game, cards, k) and "open" or "short"
end

local function token(kind, resource, amount)
    return { kind = kind, resource = resource, amount = amount }
end
View.token = token

--- What option k asks for, as marks: the card's own cost.
function View.giveTokens(game, cards, k)
    local out = {}
    local card = cards:card(game.card)
    if not card or k < 1 or k > #card.options or game.locked[k] then return out end
    local o = card.options[k]
    local cost = game.cost[k]
    for r = 1, RESOURCES do
        if cost[r] > 0 and cost[r] ~= ONLY_IF_NONE and not (o.swap and (r == CULTIST or r == PRISONER)) then
            out[#out + 1] = token("count", r, cost[r])
        end
    end
    if o.swap then
        local n = 0
        for _i, r in ipairs({ CULTIST, PRISONER }) do
            if cost[r] > 0 and cost[r] ~= ONLY_IF_NONE then n = n + cost[r] end
        end
        if n > 0 then out[#out + 1] = token("either", CULTIST, n) end
    end
    if (o.random_cost or 0) > 0 then out[#out + 1] = token("random", 1, o.random_cost) end
    return out
end

--- What option k gives.
function View.getTokens(game, k)
    local out = {}
    if k < 1 or k > Core.MAX_OPTIONS then return out end
    for r = 1, RESOURCES do
        if game.gain[k][r] > 0 then out[#out + 1] = token("count", r, game.gain[k][r]) end
    end
    return out
end

--- A plain count per resource, for what was paid, gained or lost.
function View.tokensOf(counts)
    local out = {}
    for r = 1, RESOURCES do
        if counts[r] > 0 then out[#out + 1] = token("count", r, counts[r]) end
    end
    return out
end

-- Ways to pay -------------------------------------------------------------------------------

--- Every exact payment for option k that what is held can make, best first: relics paying for suspicion last
--- (they keep the suspicion), then fewest relics, then prisoners before cultists. The first is
--- Core.suggest's. Returns the list (at most MOST_PAYMENTS long) and how many there are in all.
function View.payments(game, cards, k)
    if not Core.affordable(game, cards, k) then return {}, 0 end
    local o = cards:card(game.card).options[k]
    local need, held = game.cost[k], game.held
    local swap = o.swap or false
    local shared = need[CULTIST] + need[PRISONER]
    local most = View.MOST_PAYMENTS
    local all, found = {}, 0
    for money = math.min(held[MONEY], need[MONEY]), 0, -1 do
        for food = math.min(held[FOOD], need[FOOD]), 0, -1 do
            for suspicion = math.min(held[SUSPICION], need[SUSPICION]), 0, -1 do
                local mostPrisoners = math.min(held[PRISONER], swap and shared or need[PRISONER])
                for prisoners = mostPrisoners, 0, -1 do
                    local mostCultists = math.min(held[CULTIST], swap and (shared - prisoners) or need[CULTIST])
                    for cultists = mostCultists, 0, -1 do
                        local people = swap and (shared - prisoners - cultists)
                            or ((need[CULTIST] - cultists) + (need[PRISONER] - prisoners))
                        local relics = need[RELIC] + (need[MONEY] - money) + (need[FOOD] - food)
                            + (need[SUSPICION] - suspicion) + people
                        if relics <= held[RELIC] then
                            if found < most then
                                all[found + 1] = { relics, money, cultists, food, prisoners, suspicion }
                            end
                            found = found + 1
                        end
                    end
                end
            end
        end
    end
    -- A relic paying for suspicion keeps the suspicion and loses the relic, so those ways go last; then
    -- fewest relics first, keeping the walk's order otherwise (a stable insertion sort, as in the C++).
    local function later(a, b)
        local aSuspicion = need[SUSPICION] - a[SUSPICION]
        local bSuspicion = need[SUSPICION] - b[SUSPICION]
        if aSuspicion ~= bSuspicion then return aSuspicion > bSuspicion end
        return a[RELIC] > b[RELIC]
    end
    for i = 2, #all do
        local j = i
        while j > 1 and later(all[j - 1], all[j]) do
            all[j], all[j - 1] = all[j - 1], all[j]
            j = j - 1
        end
    end
    return all, found
end

-- Keeps the ways in `all` worth offering:
--   - every one spends the suspicion it can, since keeping suspicion is never better;
--   - every one uses the fewest relics any payment needs, since a relic spent where the named resource is
--     held saves nothing (Greed counts both);
--   - except that when all of those would leave no food, the ways that keep one food with the fewest relics
--     in its place are offered as well: food is the one resource whose running out is punished. Not where
--     nothing is rolled after (the tutorial, a punishment card, a choice that wins or loses the run) and not
--     when the choice gives food back.
local function keepChoices(game, cards, k, all)
    local need, held = game.cost[k], game.held
    local option = cards:card(game.card).options[k]
    local asked = need[SUSPICION] > 0 and need[SUSPICION] or 0
    local spendable = math.min(asked, held[SUSPICION])
    local kept = #all
    local fewest = -1
    for i = 1, kept do
        if all[i][SUSPICION] >= spendable then
            if fewest < 0 or all[i][RELIC] < fewest then fewest = all[i][RELIC] end
        end
    end
    if fewest < 0 then return {} end
    -- An empty hand invites Desperate Measures wherever anything is rolled at all, which is neither in the
    -- tutorial nor after a punishment card.
    local rolled = Core.punishmentOdds(game, zeros()).desperate > 0 and not option.win and not option.lose
    local function keepsOne(way) return held[FOOD] - way[FOOD] + game.gain[k][FOOD] == 1 end
    local foodRelics = -1
    if rolled and need[FOOD] > 0 then
        local leavesFood = false
        for i = 1, kept do
            if not leavesFood and all[i][SUSPICION] >= spendable and all[i][RELIC] == fewest then
                leavesFood = held[FOOD] - all[i][FOOD] + game.gain[k][FOOD] >= 1
            end
        end
        for i = 1, kept do
            if not leavesFood and all[i][SUSPICION] >= spendable and all[i][RELIC] > fewest and keepsOne(all[i]) then
                if foodRelics < 0 or all[i][RELIC] < foodRelics then foodRelics = all[i][RELIC] end
            end
        end
    end
    local out = {}
    for i = 1, kept do
        if all[i][SUSPICION] >= spendable and all[i][RELIC] == fewest then out[#out + 1] = all[i] end
    end
    if foodRelics >= 0 then
        local added = 0
        for i = 1, kept do
            if all[i][SUSPICION] >= spendable and all[i][RELIC] == foodRelics and keepsOne(all[i]) then
                added = added + 1
                if added <= 8 then out[#out + 1] = all[i] end
            end
        end
    end
    return out
end

--- The ways worth offering a player, in payments() order, so the first is Core.suggest's.
function View.choices(game, cards, k)
    local all = View.payments(game, cards, k)
    return keepChoices(game, cards, k, all)
end

--- What every one of choices() pays, resource by resource: the paying panel opens with it already picked,
--- so only the real choice takes taps.
function View.common(game, cards, k)
    local all = View.choices(game, cards, k)
    if #all == 0 then return zeros() end
    local least = copy(all[1])
    for i = 2, #all do
        for r = 1, RESOURCES do
            if all[i][r] < least[r] then least[r] = all[i][r] end
        end
    end
    return least
end

--- The chips option k shows after its cost, one per way in choices() order, each what that way pays that the
--- others do not, and the relics in it wherever relics stand in for what the cost names, so none is ever
--- spent unseen. One way gets a chip, showing the whole payment, exactly when that payment is not literally
--- the card's cost. Returns how many ways there are and the chips (nil when more than `max`: counted, none
--- written); 0 when the cost says it all.
function View.chips(game, cards, k, max)
    local all = View.choices(game, cards, k)
    local n = #all
    if n <= 0 then return 0 end
    local cost = game.cost[k]
    local asked = (cost[RELIC] > 0 and cost[RELIC] ~= ONLY_IF_NONE) and cost[RELIC] or 0
    local standIn = false
    for i = 1, n do standIn = standIn or all[i][RELIC] > asked end
    -- A cultist-or-prisoner cost does not say which goes.
    local either = (cards:card(game.card).options[k].swap or false) and cost[CULTIST] + cost[PRISONER] > 0
    if n == 1 and not standIn and not either then return 0 end
    if n > max then return n end
    if n == 1 then
        local out = View.tokensOf(all[1])
        if #out == 1 and out[1].amount == 1 then out[1].kind = "symbol" end
        return 1, { out }
    end
    local differs = {}
    for r = 1, RESOURCES do
        differs[r] = false
        for i = 2, n do differs[r] = differs[r] or all[i][r] ~= all[1][r] end
    end
    differs[RELIC] = differs[RELIC] or standIn
    local chips = {}
    local single = true
    for i = 1, n do
        local part = zeros()
        for r = 1, RESOURCES do part[r] = differs[r] and all[i][r] or 0 end
        chips[i] = View.tokensOf(part)
        single = single and #chips[i] == 1 and chips[i][1].amount == 1
    end
    -- Where every way is one of something, the count only repeats the cost.
    if single then
        for i = 1, n do chips[i][1].kind = "symbol" end
    end
    return n, chips
end

--- Whether choices() for option k includes a relic paid to keep the last food.
function View.savesLastFood(game, cards, k)
    local all = View.choices(game, cards, k)
    for i = 2, #all do
        if all[i][RELIC] > all[1][RELIC] then return true end
    end
    return false
end

--- Whether option k asks for suspicion that is not held and does nothing else, and paying it would not lower
--- Greed's chance either: relics would pay and change nothing. Never taken with one tap.
function View.buysNothing(game, cards, k)
    local card = cards:card(game.card)
    if not card or k < 1 or k > #card.options then return false end
    local asked = game.cost[k][SUSPICION]
    if asked <= 0 or game.held[SUSPICION] > 0 then return false end
    -- Greed counts relics too, and is rolled on the hand after paying: where the payment lowers its chance,
    -- the relics buy that.
    local before = Core.punishmentOdds(game).greed
    if before > 0 then
        local pay = Core.suggest(game, cards, k)
        if not pay then return false end
        local after = copy(game.held)
        for r = 1, RESOURCES do after[r] = after[r] - pay[r] end
        if Core.punishmentOdds(game, after).greed < before then return false end
    end
    for r = 1, RESOURCES do
        if game.gain[k][r] > 0 then return false end
    end
    local o = card.options[k]
    return not o.add and not o.roll and not o.foresight and not o.win and not o.lose
end

--- Whether one more of `resource` can go toward option k's payment on top of `offer`: it is held beyond what
--- the offer already takes, and the offer would still fit inside one of the ways choices() offers.
function View.canAdd(game, cards, k, offer, resource)
    local card = cards:card(game.card)
    if not card or k < 1 or k > #card.options or resource < 1 or resource > RESOURCES then return false end
    if offer[resource] >= game.held[resource] then return false end
    local more = copy(offer)
    more[resource] = more[resource] + 1
    for _i, way in ipairs(View.choices(game, cards, k)) do
        local fits = true
        for r = 1, RESOURCES do
            if more[r] > way[r] then fits = false break end
        end
        if fits then return true end
    end
    return false
end

--- Why option k cannot be taken, when the screen does not already show it: { words = "ONLY WITH NO", tokens = {...} }
--- (a cost of none is not drawn), or "ONLY WHEN NOTHING ELSE IS OPEN" (a choice that ends the run). Empty otherwise.
function View.whyNot(game, cards, k)
    local why = { words = "", tokens = {} }
    local card = cards:card(game.card)
    if not card or k < 1 or k > #card.options then return why end
    if game.locked[k] then
        why.words = "ONLY WHEN NOTHING ELSE IS OPEN"
        return why
    end
    if Core.affordable(game, cards, k) then return why end
    for r = 1, RESOURCES do
        if game.cost[k][r] == ONLY_IF_NONE then
            why.words = "ONLY WITH NO"
            why.tokens[1] = token("symbol", r, 0)
            return why
        end
    end
    return why
end

-- Words for what a choice added ------------------------------------------------------------

local function titleOf(cards, id)
    local c = cards:card(id)
    return c and c.title or "?"
end

-- Alike titles counted together: the six "Reading the Necronomicon" cards are six ids with one name.
local function addTitle(adds, title, copies)
    for i = 1, #adds do
        if adds[i].title == title then
            adds[i].copies = adds[i].copies + copies
            return
        end
    end
    if #adds >= 6 then return end
    adds[#adds + 1] = { title = title, copies = copies }
end

--- What option k of the card on the table adds, its random cards as they were rolled when the card was drawn.
function View.optionAdds(game, cards, k)
    local adds = {}
    local card = cards:card(game.card)
    if not card or k < 1 or k > #card.options then return adds end
    local o = card.options[k]
    for _i, a in ipairs(o.add or {}) do addTitle(adds, titleOf(cards, a.card), a.copies) end
    if o.roll then
        for j = 1, o.roll.count do addTitle(adds, titleOf(cards, game.rolled[k][j]), 1) end
    end
    return adds
end

--- What the last choice added.
function View.lastAdds(game, cards)
    local adds = {}
    for _i, a in ipairs(game.added) do addTitle(adds, titleOf(cards, a.card), a.copies) end
    return adds
end

--- What the last choice did to the deck, as one sentence: '3 x "Reading the Necronomicon" join the deck at the
--- next shuffle.', 'The deck was reshuffled and now holds "Harvest".', '"Tips and Tricks" goes on top of the
--- deck.' Empty when it did nothing to the deck.
function View.deckSentence(game, cards)
    local adds = View.lastAdds(game, cards)
    if #adds == 0 and not game.reshuffled then return "" end
    local out = {}
    if game.reshuffled then
        out[#out + 1] = #adds > 0 and "The deck was reshuffled and now holds " or "The deck was reshuffled"
    end
    local copies = 0
    for a = 1, #adds do
        copies = copies + adds[a].copies
        local joiner = a == 1 and "" or (a == #adds and " and " or ", ")
        if adds[a].copies > 1 then
            out[#out + 1] = string.format('%s%d x "%s"', joiner, adds[a].copies, adds[a].title)
        else
            out[#out + 1] = string.format('%s"%s"', joiner, adds[a].title)
        end
    end
    local single = copies == 1
    if game.reshuffled then
        out[#out + 1] = "."
    elseif game.tutorial then
        out[#out + 1] = single and " goes on top of the deck." or " go on top of the deck."
    else
        out[#out + 1] = single and " joins the deck at the next shuffle." or " join the deck at the next shuffle."
    end
    return table.concat(out)
end

--- What else an option does, in a few words: 'Adds "Aeromancy"', 'Adds 3 x "Reading the Necronomicon"',
--- "See the next 3 cards", "Summons Rhybaax", "Ends the run". Empty when it only trades resources.
function View.effectLine(game, cards, k)
    local card = cards:card(game.card)
    if not card or k < 1 or k > #card.options then return "" end
    local o = card.options[k]
    if o.win and cards:god(o.win) then return "Summons " .. cards:god(o.win).name end
    if o.lose then return "Ends the run" end
    local sentences = {}
    local adds = View.optionAdds(game, cards, k)
    if #adds > 0 then
        local list = {}
        for i = 1, #adds do
            local joiner = i == 1 and "Adds " or (i == #adds and " and " or ", ")
            if adds[i].copies == 1 then
                list[#list + 1] = string.format('%s"%s"', joiner, adds[i].title)
            else
                list[#list + 1] = string.format('%s%d x "%s"', joiner, adds[i].copies, adds[i].title)
            end
        end
        sentences[#sentences + 1] = table.concat(list)
    end
    if o.foresight then
        sentences[#sentences + 1] = o.foresight_discard and "See the next 3, discard any" or "See the next 3 cards"
    end
    return table.concat(sentences, ". ")
end

--- The chance, in percent, of each punishment striking before the next draw if the hand stays as it is. Each
--- is rolled only when the ones before it missed (Greed, then a raid, then hunger), so a certain Greed leaves
--- the other two at nothing. Rounded to the nearest percent.
function View.chances(game)
    local roll = Core.punishmentOdds(game)
    return {
        greed = roll.greed,
        police = math.floor(((100 - roll.greed) * roll.police + 50) / 100),
        desperate = math.floor(((100 - roll.greed) * (100 - roll.police) * roll.desperate + 5000) / 10000),
    }
end

-- Tutorial words -----------------------------------------------------------------------------

-- Five tutorial lines describe the phone's controls (drag from your hand, the middle of the option box, the
-- 'Insert' keyword, "this symbol"); these say the same for a tap and this layout. Matched on the card id AND
-- the original words, so a changed card file shows its own text.
local REWORDED = {
    { card = 91, option = 0, original = "Rewards and effects are shown at the bottom of the option box",
        shown = "What an option gives is shown at its right, and what else it does below" },
    { card = 92, option = 0, original = "Drag these resources from your hand",
        shown = "Tap an option to pay for it from what you hold" },
    { card = 92, option = 1, original = "The middle of the option box shows these requirements",
        shown = "What an option takes is shown at its left" },
    { card = 93, option = 1, original = "This is denoted by the 'Insert' keyword",
        shown = "The option says which card it adds" },
    { card = 99, option = 1, original = "This symbol means a mix of prisoners and cultists can be used",
        shown = "Here prisoners and cultists pay in any mix" },
}

local function reworded(card, option, original)
    for _i, r in ipairs(REWORDED) do
        if r.card == card.id and r.option == option and r.original == original then return r.shown end
    end
    return original
end

function View.flavorText(cards, card)
    return reworded(card, 0, card.flavor)
end

function View.optionText(cards, card, k)
    local o = card.options[k]
    if not o then return "" end
    return reworded(card, k, o.text)
end

-- How to play ----------------------------------------------------------------------------------

--- Nine lessons, a page each, each drawn from a real card and hand whose screen shows the lesson's point.
--- `option` is the option the page shows, nil for the whole card. held = relic, money, cultist, food, prisoner,
--- suspicion.
View.GUIDE = {
    { lesson = "turn", title = "A TURN", caption = "EACH TURN, ONE CARD. TAP ONE OF ITS CHOICES.",
        card = 1, held = { 1, 3, 2, 3, 1, 1 } },
    { lesson = "symbols", title = "WHAT YOU HOLD", caption = "", card = 1, held = { 1, 3, 2, 3, 1, 1 } },
    { lesson = "choice", title = "A CHOICE", caption = "PAY WHAT IS ON THE LEFT. GET WHAT IS ON THE RIGHT.",
        card = 1, option = 1, held = { 0, 3, 1, 2, 1, 1 } },
    { lesson = "twoways", title = "TWO WAYS TO PAY",
        caption = "EITHER WILL DO. A TAP PAYS THE BLACK ONE, OR TAP THE OTHER.",
        card = 23, option = 1, held = { 1, 3, 2, 4, 2, 2 } },
    { lesson = "relic", title = "RELICS",
        caption = "A RELIC PAYS FOR ANYTHING YOU LACK. THE BLACK CHIP SHOWS WHAT A TAP TAKES.",
        card = 24, option = 1, held = { 1, 1, 1, 4, 1, 1 } },
    { lesson = "grey", title = "NOT ENOUGH", caption = "A GREY CHOICE COSTS MORE THAN YOU HOLD.",
        card = 37, option = 1, held = { 0, 2, 1, 2, 1, 1 } },
    { lesson = "danger", title = "DANGER", caption = "BLACK MEANS DANGER: 16 OR MORE HELD, 5 SUSPICION, OR NO FOOD.",
        card = 1, held = { 3, 4, 4, 0, 4, 5 } },
    { lesson = "chain", title = "CHAINS",
        caption = "SOME CHOICES ADD CARDS TO THE DECK. FOLLOW A CHAIN TO A GOD.",
        card = 79, option = 1, held = { 0, 4, 2, 2, 1, 1 } },
    { lesson = "win", title = "WINNING",
        caption = "SUMMON A GOD TO WIN THE RUN. GODS YOU SUMMON STAY, AND BRING NEW CARDS.",
        card = 90, option = 1, held = { 2, 1, 1, 2, 1, 1 } },
}

--- The game a lesson is drawn from: its card on the table, its hand held.
function View.lessonGame(lesson, cards)
    local game = Core.newGame()
    game.held = copy(lesson.held)
    game.card = lesson.card
    for _i = 1, 10 do Core.push(game, game.draw, lesson.card) end
    Core.resolve(game, cards, Core.Rng.new(7))
    return game
end

return View
