-- Pure-logic tests for Underhand. Run with KOReader's LuaJIT (no KOReader modules needed):
--   tools/crossplay/shelf/run_core_test.sh tools/crossplay/shelf/tests/underhand_core_test.lua
--
-- Ported from CrossPlay's host-tests/underhand/test_underhand.cpp (small hand-built card files with every random
-- number scripted, then the real cards), plus two checks that need the C++ itself:
--   * data.lua is compared card by card with what the C++ card reader made of the same file, and
--   * the Lua engine plays 16 runs (a bot, one seed) and every line it logs is compared with the C++ engine's
--     own trace of the same runs (tools/crossplay/shelf/gen/underhand/golden.txt, made by make_golden.sh).
-- Option and god numbers start at 1; resources are 1..6: relic, money, cultist, food, prisoner, suspicion.

local Core = require("shelf/items/underhand/core")
local View = require("shelf/items/underhand/view")
local data = require("shelf/items/underhand/data")
local T = require("testlib")

local RELIC, MONEY, CULTIST, FOOD, PRISONER, SUSPICION = 1, 2, 3, 4, 5, 6
local HALF, NONE = Core.HALF, Core.ONLY_IF_NONE
local IDS = Core.IDS

local ROOT = os.getenv("CROSSPLAY_ROOT")
local GOLDEN
do
    local candidates = { (ROOT or "") .. "/tools/crossplay/shelf/gen/underhand/golden.txt" }
    -- run_core_test.sh puts tools/.../tests on the path: find golden.txt next to it.
    for dir in package.path:gmatch("([^;]+)/%?%.lua") do
        candidates[#candidates + 1] = dir .. "/../gen/underhand/golden.txt"
    end
    for _i, p in ipairs(candidates) do
        local f = io.open(p, "r")
        if f then GOLDEN = f:read("*a") f:close() break end
    end
end

-- Scripted randomness ------------------------------------------------------------------------

local Script = {}
Script.__index = Script
local function script(values) return setmetatable({ values = values or {}, asked = {}, nextv = 1 }, Script) end
function Script:below(n)
    self.asked[#self.asked + 1] = n
    local v = self.values[self.nextv]
    if v == nil then
        T.ok(false, "script ran out: below(" .. n .. ") was call " .. #self.asked)
        return 0
    end
    self.nextv = self.nextv + 1
    T.ok(v >= 0 and v < n, "script value " .. v .. " is inside below(" .. n .. ")")
    return v
end
function Script:used() return self.nextv == #self.values + 1 end

-- Fixtures: cards in the shape of data.lua -------------------------------------------------------

local function Z() return { 0, 0, 0, 0, 0, 0 } end
local function C(a, b, c, d, e, f) return { a, b, c, d, e, f } end

local function opt(t)
    local o = { text = "Go", cost = Z(), gain = Z() }
    for k, v in pairs(t or {}) do o[k] = v end
    return o
end

-- spec fields: weight, initial, recurring, options (list of opt tables), title
local function card(id, spec)
    spec = spec or {}
    return {
        id = id, title = spec.title or ("Card " .. id), flavor = "flavor", weight = spec.weight or 10,
        initial = spec.initial or false, recurring = spec.recurring or false,
        options = spec.options or { opt() },
    }
end

local GOD_NAMES = { "Alpha", "Beta", "Gamma", "Delta", "Epsilon", "Zeta", "Eta" }

-- Every card the rules name, plus the gods' unlocks, each with one free option; god g unlocks 200+2(g-1), 201+2(g-1).
local function world(extra)
    local have = {}
    for _i, c in ipairs(extra) do have[c.id] = true end
    local list = {}
    for _i, c in ipairs(extra) do list[#list + 1] = c end
    for _i, id in ipairs({ 2, 27, 29, 56, 57, 71, 79, 85, 106 }) do
        if not have[id] then list[#list + 1] = card(id) end
    end
    for id = 200, 213 do
        if not have[id] then list[#list + 1] = card(id) end
    end
    local gods = {}
    for g = 1, 7 do gods[g] = { name = GOD_NAMES[g], unlock = { 200 + 2 * (g - 1), 201 + 2 * (g - 1) } } end
    return Core.Cards.new({ gods = gods, cards = list })
end

-- A game with `id` on the table and nothing else, costs resolved.
local function table_(cards, id, held, draw)
    local g = Core.newGame()
    g.held = held
    for _i, d in ipairs(draw or {}) do g.draw[#g.draw + 1] = d end
    g.card = id
    Core.resolve(g, cards, script())
    return g
end

-- Takes option k, paid the way suggest() proposes.
local function take(g, cards, k, random)
    local offer = Core.suggest(g, cards, k) or Z()
    return Core.choose(g, cards, k, offer, random)
end

local function marks(tokens)
    local out = {}
    local letters = "RMCFPS"
    for i, t in ipairs(tokens) do
        local s = ""
        if t.kind ~= "symbol" then s = tostring(t.amount) end
        s = s .. (t.kind == "either" and "C/P" or letters:sub(t.resource, t.resource))
        out[i] = s
    end
    return table.concat(out, " ")
end

local function said(why)
    local s = why.words
    if #why.tokens > 0 then s = s .. " " .. marks(why.tokens) end
    return s
end

local function copyList(l) local o = {} for i, v in ipairs(l) do o[i] = v end return o end

local real = Core.Cards.new(data)

-- The real data ------------------------------------------------------------------------------

do
    T.eq(real:count(), 118, "118 cards, as in the C++")
    T.eq(real:optionCount(), 278, "278 options, as in the C++")
    T.eq(real:godCount(), 7, "7 gods")
    T.ok(real:rulesFit(), "the data holds every card the rules name")
    local names = {}
    for g, god in ipairs(real.gods) do names[g] = god.name end
    T.eq(table.concat(names, "|"), "Uhl'uht'c|Wiindigoo|Rhybaax|Yacare|God of Beginnings|Kekujira|Jhai'lungr", "god names and order")

    -- Every reference resolves.
    local bad = {}
    local ids = {}
    local wins = {}
    for _i, c in ipairs(real.list) do
        if ids[c.id] then bad[#bad + 1] = "duplicate id " .. c.id end
        ids[c.id] = true
        if c.title == "" or c.weight < 1 or #c.options < 1 or #c.options > 3 then bad[#bad + 1] = "card " .. c.id end
        for k, o in ipairs(c.options) do
            if o.text == "" then bad[#bad + 1] = c.id .. "." .. k .. " blank" end
            for _j, a in ipairs(o.add or {}) do
                if not real:card(a.card) then bad[#bad + 1] = c.id .. "." .. k .. " adds missing " .. a.card end
            end
            if o.roll then
                for id = o.roll.low, o.roll.high do
                    if not real:card(id) then bad[#bad + 1] = c.id .. "." .. k .. " rolls missing " .. id end
                end
                if not o.roll.repeats and o.roll.high - o.roll.low + 1 < o.roll.count then
                    bad[#bad + 1] = c.id .. "." .. k .. " roll range too small"
                end
            end
            if o.win then
                wins[o.win] = true
                if not real:god(o.win) then bad[#bad + 1] = c.id .. "." .. k .. " summons missing god" end
            end
            for r = 1, 6 do
                if o.gain[r] == NONE then bad[#bad + 1] = c.id .. "." .. k .. " gains 840" end
            end
        end
    end
    T.eq(#bad, 0, "every card, option and reference in the data resolves" .. (#bad > 0 and (": " .. bad[1]) or ""))
    for g, god in ipairs(real.gods) do
        for _i, id in ipairs(god.unlock) do T.ok(real:card(id) ~= nil, god.name .. " unlocks a card that exists (" .. id .. ")") end
        T.ok(wins[g], god.name .. " can be summoned by some option")
    end
    local named = { IDS.tutorial, IDS.rumors, IDS.greed, IDS.police, IDS.desperate }
    for _i, tier in ipairs(IDS.tiers) do named[#named + 1] = tier.card end
    for _i, id in ipairs(named) do T.ok(real:card(id) ~= nil, "the card the engine names exists: " .. id) end
    local flavorLess = 0
    for _i, c in ipairs(real.list) do if c.flavor == "" then flavorLess = flavorLess + 1 end end
    print("INFO cards without flavour text: " .. flavorLess)

    -- A few cards straight from the file.
    local c1 = real:card(1)
    T.eq(c1.title, "Traveling Salesperson", "card 1 title")
    T.ok(c1.initial and c1.recurring and c1.weight == 10 and #c1.options == 3, "card 1 flags")
    T.eq(c1.options[1].cost, { 0, 2, 0, 0, 0, 0 }, "card 1 option 1 costs 2 money")
    T.eq(c1.options[1].gain, { 0, 0, 0, 1, 0, 0 }, "card 1 option 1 gives 1 food")
    T.eq(real:card(2).options[1].cost, { 0, 0, 2, 0, 0, HALF }, "Police Raid: 2 cultists and half your suspicion")
    T.eq(real:card(56).title, "Greed", "Greed is card 56")
    T.eq(real:card(14).options[1].roll.count, 3, "Necronomicon rolls three cards")
    T.ok(real:card(14).options[1].roll.low == 15 and real:card(14).options[1].roll.high == 20, "Necronomicon rolls 15 to 20")

    -- Every card is reachable from what the engine deals (a walk along the shuffle-ins, every god summoned).
    local roots = {}
    for _i, id in ipairs(named) do roots[id] = true end
    for _i, c in ipairs(real.list) do if c.initial then roots[c.id] = true end end
    for _i, god in ipairs(real.gods) do for _j, id in ipairs(god.unlock) do roots[id] = true end end
    local reached, todo = {}, {}
    for id in pairs(roots) do todo[#todo + 1] = id end
    while #todo > 0 do
        local id = table.remove(todo)
        if not reached[id] then
            reached[id] = true
            for _i, o in ipairs(real:card(id).options) do
                for _j, a in ipairs(o.add or {}) do todo[#todo + 1] = a.card end
                if o.roll then for r = o.roll.low, o.roll.high do todo[#todo + 1] = r end end
            end
        end
    end
    local n = 0
    for _id in pairs(reached) do n = n + 1 end
    T.eq(n, 118, "every card can reach the deck")
end

-- data.lua against the C++ reader's own dump and the Lua engine against the C++ engine -------------------

local function b2i(b) return b and 1 or 0 end
local function countsText(tag, c)
    return " " .. tag .. "," .. table.concat(c, ",")
end

local function dataLines(cards)
    local out = {}
    for g, god in ipairs(cards.gods) do
        out[#out + 1] = string.format("DATA god %d %s %d %d", g, god.name, god.unlock[1], god.unlock[2])
    end
    for _i, c in ipairs(cards.list) do
        out[#out + 1] = string.format("DATA card %d w=%d init=%d rec=%d opts=%d |%s|%s|", c.id, c.weight, b2i(c.initial),
            b2i(c.recurring), #c.options, c.title, c.flavor)
        for k, o in ipairs(c.options) do
            local line = string.format("DATA opt %d.%d |%s|%s|", c.id, k, o.text, o.outcome or "")
                .. countsText("cost", o.cost) .. countsText("gain", o.gain)
                .. string.format(" rc=%d swap=%d fs=%d fsd=%d lose=%d win=%d", o.random_cost or 0, b2i(o.swap),
                    b2i(o.foresight), b2i(o.foresight_discard), b2i(o.lose), o.win or 0)
            for _j, a in ipairs(o.add or {}) do line = line .. string.format(" add=%d x%d", a.card, a.copies) end
            if o.roll then
                line = line .. string.format(" roll=%d:%d-%d:%d", o.roll.count, o.roll.low, o.roll.high, b2i(o.roll.repeats))
            end
            out[#out + 1] = line
        end
    end
    return out
end

local PHASE = { choosing = 0, foresight = 1, won = 2, lost = 3 }
local LOSS = { none = 0, choice = 1, stuck = 2, nocards = 3, gaveup = 4 }
local STATE = { open = 0, short = 1, locked = 2 }

local function pileText(tag, pile)
    local t = { tag }
    for i = 1, #pile do t[#t + 1] = tostring(pile[i]) end
    return table.concat(t, " ")
end

-- The same bot as trace.cpp: odd runs play carefully, even runs pick any open option; one seed for the game
-- and one for the bot.
local function traceLines(cards)
    local out = {}
    local function say(s) out[#out + 1] = s end
    do
        local r = Core.Rng.new(12345)
        local t = { "RNG" }
        for _i, n in ipairs({ 2, 6, 100, 7, 1000, 3, 60, 255, 2, 2 }) do t[#t + 1] = tostring(r:below(n)) end
        say(table.concat(t, " "))
    end
    local rng = Core.Rng.new(20260909)
    local pick = Core.Rng.new(777)
    local profile = Core.newProfile()
    for run = 1, 16 do
        local g = Core.start(cards, profile, rng)
        say(string.format("RUN %d tutorial=%d gods=%d", run, b2i(g.tutorial), Core.summonedCount(profile)))
        say(pileText("DRAW", g.draw))
        local t = 0
        while t < 120 and (g.phase == "choosing" or g.phase == "foresight") do
            if g.phase == "foresight" then
                for i = 1, #g.seen do
                    if pick:below(2) ~= 0 then Core.toggleDiscard(g, i) end
                end
                local mask = 0
                for i = 1, #g.seen do if g.seen_out[i] then mask = mask + 2 ^ (i - 1) end end
                say(string.format("F seen=%d,%d,%d mask=%d may=%d", g.seen[1] or 0, g.seen[2] or 0, g.seen[3] or 0, mask, b2i(g.may_discard)))
                Core.endForesight(g, cards, rng)
            else
                local cd = cards:card(g.card)
                local o = Core.punishmentOdds(g)
                local ch = View.chances(g)
                local lockedMask = 0
                for k = 1, 3 do if g.locked[k] then lockedMask = lockedMask + 2 ^ (k - 1) end end
                local s = string.format("S %d %d card=%d", run, g.turn, g.card) .. countsText("held", g.held)
                    .. string.format(" draw=%d disc=%d odds=%d,%d,%d chance=%d,%d,%d locked=%d", #g.draw, #g.discard,
                        o.greed, o.police, o.desperate, ch.greed, ch.police, ch.desperate, lockedMask)
                for k = 1, #cd.options do
                    local rl = g.rolled[k]
                    s = s .. countsText("cost", g.cost[k]) .. countsText("gain", g.gain[k])
                        .. string.format(" rolled=%d,%d,%d,%d", rl[1] or 0, rl[2] or 0, rl[3] or 0, rl[4] or 0)
                end
                say(s)
                local open = {}
                for k = 1, #cd.options do
                    local ways = View.choices(g, cards, k)
                    local _all, pays = View.payments(g, cards, k)
                    local chipCount = View.chips(g, cards, k, 4)
                    local common = View.common(g, cards, k)
                    local wn = View.whyNot(g, cards, k)
                    local line = string.format("O %d state=%d ways=%d pays=%d chips=%d buys=%d saves=%d why=|%s| effect=|%s|",
                        k, STATE[View.optionState(g, cards, k)], #ways, pays, chipCount, b2i(View.buysNothing(g, cards, k)),
                        b2i(View.savesLastFood(g, cards, k)), wn.words, View.effectLine(g, cards, k))
                        .. countsText("common", common)
                    for w = 1, math.min(#ways, View.MOST_PAYMENTS) do line = line .. countsText("way", ways[w]) end
                    say(line)
                    if Core.affordable(g, cards, k) then open[#open + 1] = k end
                end
                say(pileText("DRAW", g.draw))
                say(pileText("DISC", g.discard))
                if #open == 0 then break end
                local k
                if run % 2 == 1 then
                    local best, bestScore = {}, -1
                    for _j, kk in ipairs(open) do
                        local op = cd.options[kk]
                        local score = op.win and 3 or op.lose and 0 or (op.add or op.roll) and 2 or 1
                        if score > bestScore then best = {} end
                        if score >= bestScore then
                            bestScore = score
                            best[#best + 1] = kk
                        end
                    end
                    k = best[pick:below(#best) + 1]
                else
                    k = open[pick:below(#open) + 1]
                end
                local ways = View.choices(g, cards, k)
                local way = pick:below(#ways)
                local offer = ways[way + 1]
                say(string.format("C %d way=%d", k, way + 1) .. countsText("pay", offer))
                if not Core.choose(g, cards, k, offer, rng) then
                    say("REFUSED")
                    return out
                end
                local added = {}
                for _j, a in ipairs(g.added) do added[#added + 1] = a.card .. ":" .. a.copies .. "," end
                say(string.format("R phase=%d loss=%d god=%d played=%d opt=%d", PHASE[g.phase], LOSS[g.loss], g.god, g.played, g.played_option)
                    .. countsText("paid", g.paid) .. countsText("lost", g.lost) .. countsText("gained", g.gained)
                    .. string.format(" reshuffled=%d adds=", b2i(g.reshuffled)) .. table.concat(added)
                    .. " sentence=|" .. View.deckSentence(g, cards) .. "|")
            end
            t = t + 1
        end
        say(string.format("END %d phase=%d loss=%d god=%d turn=%d", run, PHASE[g.phase], LOSS[g.loss], g.god, g.turn))
        Core.finish(profile, g)
        say(string.format("PROFILE summoned=%d previous=%d tutorialDone=%d", profile.summoned, profile.previous, b2i(profile.tutorial_done)))
    end
    return out
end

if GOLDEN then
    local golden = {}
    for line in GOLDEN:gmatch("[^\n]*\n") do golden[#golden + 1] = line:sub(1, -2) end
    local goldData, goldTrace = {}, {}
    for _i, l in ipairs(golden) do
        if l:sub(1, 5) == "DATA " then goldData[#goldData + 1] = l else goldTrace[#goldTrace + 1] = l end
    end
    local function compare(name, got, want)
        local first
        if #got ~= #want then first = "line count " .. #got .. " vs " .. #want end
        for i = 1, math.min(#got, #want) do
            if got[i] ~= want[i] then
                first = "line " .. i .. ":\n  lua: " .. got[i] .. "\n  c++: " .. want[i]
                break
            end
        end
        T.ok(first == nil, string.format("%s matches the C++ (%d lines)%s", name, #want, first and ("\n  " .. first) or ""))
    end
    compare("data.lua", dataLines(real), goldData)
    compare("engine trace of 16 runs", traceLines(real), goldTrace)
else
    T.ok(false, "golden.txt found (tools/crossplay/shelf/gen/underhand/golden.txt)")
end

-- Rng ---------------------------------------------------------------------------------------

do
    local a, b = Core.Rng.new(42), Core.Rng.new(42)
    local bins = { 0, 0, 0, 0, 0, 0 }
    local same = true
    for _i = 1, 60000 do
        local x = a:below(6)
        if x ~= b:below(6) then same = false end
        bins[x + 1] = bins[x + 1] + 1
    end
    T.ok(same, "the same seed gives the same numbers")
    local fair = true
    for _i, n in ipairs(bins) do fair = fair and n > 9500 and n < 10500 end
    T.ok(fair, "below(6) is uniform (" .. table.concat(bins, ",") .. ")")
    T.ok(a:below(1) == 0 and a:below(0) == 0, "below(1) and below(0) are 0")
    local c = Core.Rng.fromState(a:state())
    T.ok(c:below(1000) == a:below(1000) and c:state() == a:state(), "state round-trips through its hex text")
    T.eq(Core.Rng.fromState("garbage"):state(), Core.Rng.new(1):state(), "a damaged state falls back to seed 1")
end

-- Reshuffle --------------------------------------------------------------------------------------

do
    local cards = world({ card(1, { weight = 10 }), card(2, { weight = 50 }), card(3, { weight = 10 }), card(4, { weight = 10 }) })
    -- Pool [1 2 3]. The shuffle swaps nothing; the weighted picks land on 2 (15 falls past 1's 10 into 2's 50),
    -- then 1, then 3, each placed under the last, so 2 is drawn first.
    local g = Core.newGame()
    g.discard = { 1, 2, 3 }
    local s = script({ 0, 0, 15, 5, 0 })
    Core.reshuffle(g, cards, s)
    T.eq(s.asked, { 3, 2, 70, 20, 10 }, "reshuffle asks for its numbers in the original's order")
    T.eq(g.draw, { 3, 1, 2 }, "reshuffle draws the weighted pick first")
    T.ok(#g.discard == 0 and g.reshuffled, "the discard pile is emptied and the flag set")

    -- What is left in the draw pile goes in ahead of the discard pile.
    local h = Core.newGame()
    h.draw = { 4 }
    h.discard = { 1 }
    local t = script({ 1, 10, 3 })  -- swap to [1 4]; 10 is not past 1's weight, so 4
    Core.reshuffle(h, cards, t)
    T.eq(h.draw, { 1, 4 }, "the draw pile joins the pool first")
    T.ok(t:used(), "and every scripted number was used")

    -- One weight-50 card against one weight-10: drawn first 50/60 of the time.
    local rng = Core.Rng.new(7)
    local first, runs = 0, 50000
    for _i = 1, runs do
        local k = Core.newGame()
        k.discard = { 1, 2 }
        Core.reshuffle(k, cards, rng)
        if k.draw[#k.draw] == 2 then first = first + 1 end
    end
    local share = first / runs
    T.ok(share > 0.82 and share < 0.845, "a weight-50 card beats a weight-10 card 5 times in 6 (" .. share .. ")")
end

-- Punishments ------------------------------------------------------------------------------------

do
    local g = Core.newGame()
    g.card = 1
    local o = Core.punishmentOdds(g)
    T.ok(o.greed == 0 and o.police == 0 and o.desperate == 20, "an empty hand risks only Desperate Measures")
    g.held = C(0, 5, 5, 1, 0, 5)
    o = Core.punishmentOdds(g)
    T.ok(o.greed == 35 and o.police == 35 and o.desperate == 0, "16 held and 5 suspicion: 35% each")
    g.held = C(0, 5, 5, 1, 0, 4)
    o = Core.punishmentOdds(g)
    T.ok(o.greed == 0 and o.police == 0, "15 held and 4 suspicion: neither")
    g.held = C(0, 9, 9, 1, 0, 9)
    o = Core.punishmentOdds(g)
    T.ok(o.greed == 100 and o.police == 95, "28 held and 9 suspicion")
    g.held[SUSPICION] = 10
    T.eq(Core.punishmentOdds(g).police, 100, "10 suspicion: a certain raid")
    g.tutorial = true
    o = Core.punishmentOdds(g)
    T.ok(o.greed == 0 and o.police == 0 and o.desperate == 0, "nothing is rolled in the tutorial")
    g.tutorial = false
    for _i, id in ipairs({ IDS.greed, IDS.police, IDS.desperate }) do
        g.card = id
        o = Core.punishmentOdds(g)
        T.ok(o.greed == 0 and o.police == 0 and o.desperate == 0, "nothing is rolled right after punishment card " .. id)
    end
    g.card = 1
    g.held = C(0, 5, 5, 0, 1, 5)
    o = View.chances(g)
    T.ok(o.greed == 35 and o.police == 23 and o.desperate == 8, "the warning chains the rolls: 35, 23, 8")
    g.held = C(0, 9, 9, 0, 9, 9)
    o = View.chances(g)
    T.ok(o.greed == 100 and o.police == 0 and o.desperate == 0, "a certain Greed hides the other two")

    local cards = world({ card(1) })
    local function run(held, values, id, tutorial)
        local game = Core.newGame()
        game.held = held
        game.card = id or 1
        game.tutorial = tutorial or false
        local s = script(values)
        Core.punish(game, s)
        T.ok(s:used(), "punish used exactly its numbers")
        return game.draw[#game.draw] or 0, s.asked
    end
    T.eq(select(2, run(C(0, 14, 0, 1, 0, 0), {})), {}, "15 held, some food: nothing is even rolled")
    T.eq((run(C(0, 15, 0, 1, 0, 0), { 34 })), IDS.greed, "16 held: Greed at 35%, a roll of 34 strikes")
    T.eq((run(C(0, 15, 0, 1, 0, 0), { 35 })), 0, "a roll of 35 does not")
    T.eq((run(C(0, 20, 0, 1, 0, 0), { 99 })), IDS.greed, "21 held: certain")
    T.eq((run(C(0, 0, 0, 1, 0, 5), { 34 })), IDS.police, "5 suspicion: a raid at 35%")
    T.eq((run(C(0, 0, 0, 1, 0, 5), { 35 })), 0, "a roll of 35 misses the raid")
    T.eq((run(C(0, 0, 0, 1, 0, 10), { 99 })), IDS.police, "10 suspicion: certain")
    T.eq((run(C(0, 1, 0, 0, 0, 0), { 19 })), IDS.desperate, "no food: Desperate Measures at 20%")
    T.eq((run(C(0, 1, 0, 0, 0, 0), { 20 })), 0, "a roll of 20 misses")
    T.eq(select(2, run(C(0, 11, 0, 0, 0, 5), { 0 })), { 100 }, "Greed is checked first and stops the rest")
    T.eq(select(2, run(C(0, 11, 0, 0, 0, 5), { 99, 99, 0 })), { 100, 100, 100 }, "a missed Greed falls through to the raid and the famine")

    local after = Core.newGame()
    after.held = C(0, 30, 0, 0, 0, 10)
    after.card = IDS.greed
    after.draw = { 1 }
    local quiet = script()
    Core.nextCard(after, cards, quiet)
    T.ok(#quiet.asked == 0 and after.card == 1, "nothing is rolled straight after a punishment")
    local tut = Core.newGame()
    tut.held = C(0, 30, 0, 0, 0, 10)
    tut.card = 1
    tut.tutorial = true
    tut.draw = { 1 }
    Core.nextCard(tut, cards, quiet)
    T.ok(#quiet.asked == 0, "nor in the tutorial")
end

-- Drawn cards resolve halves and rolls -----------------------------------------------------------------

do
    local c = card(1, { options = { opt({ cost = C(0, 0, NONE, 0, 0, HALF), gain = C(0, 0, 0, HALF, 0, 0),
        roll = { count = 2, low = 5, high = 6, repeats = false } }) } })
    local cards = world({ c, card(5), card(6) })
    local g = Core.newGame()
    g.held = C(0, 0, 0, 3, 0, 5)
    g.card = 1
    local s = script({ 0, 0, 1 })  -- the second roll repeats the first and is rolled again
    Core.resolve(g, cards, s)
    T.ok(s:used(), "resolve rolled until the cards differ")
    T.eq(g.cost[1], C(0, 0, 0, 0, 0, 3), "half of 5 rounds up; none held so 'only with none' costs 0")
    T.eq(g.gain[1], C(0, 0, 0, 2, 0, 0), "half of 3 rounds up")
    T.ok(g.rolled[1][1] == 5 and g.rolled[1][2] == 6, "two different cards rolled")
    local h = Core.newGame()
    h.held = C(0, 0, 2, 0, 0, 0)
    h.card = 1
    Core.resolve(h, cards, script({ 0, 1 }))
    T.eq(h.cost[1][CULTIST], NONE, "holding a cultist, 'only with none' stays 840")
    T.ok(not Core.affordable(h, cards, 1), "and the option cannot be taken")
end

-- Payment ------------------------------------------------------------------------------------

do
    local cards = world({
        card(1, { options = { opt({ cost = C(0, 2, 0, 1, 0, 0) }) } }),
        card(2, { options = { opt({ cost = C(1, 1, 0, 0, 0, 0) }) } }),
        card(3, { options = { opt({ cost = C(0, 0, 2, 0, 0, 0), swap = true }) } }),
        card(4, { options = { opt({ random_cost = 5 }) } }),
    })
    local function sug(id, held) return Core.suggest(table_(cards, id, held), cards, 1) end
    T.eq(sug(1, C(0, 2, 0, 1, 0, 0)), C(0, 2, 0, 1, 0, 0), "paid as the cost says")
    T.eq(sug(1, C(1, 1, 0, 1, 0, 0)), C(1, 1, 0, 1, 0, 0), "one money short: a relic covers it")
    T.ok(not Core.affordable(table_(cards, 1, C(0, 1, 0, 1, 0, 0)), cards, 1), "two short is not affordable")
    T.eq(sug(2, C(2, 0, 0, 0, 0, 0)), C(2, 0, 0, 0, 0, 0), "a relic cost and a money shortfall need two relics")
    T.ok(not Core.affordable(table_(cards, 2, C(1, 0, 0, 0, 0, 0)), cards, 1), "one relic is not enough there")

    local rich = table_(cards, 1, C(1, 2, 0, 1, 0, 0))
    T.ok(Core.exact(rich, cards, 1, C(0, 2, 0, 1, 0, 0)), "the plain payment is exact")
    T.ok(Core.exact(rich, cards, 1, C(1, 1, 0, 1, 0, 0)), "a relic may pay for money that is held")
    T.ok(Core.exact(rich, cards, 1, C(1, 2, 0, 0, 0, 0)), "or for the food")
    T.ok(not Core.exact(rich, cards, 1, C(1, 2, 0, 1, 0, 0)), "paying too much is not exact")
    T.ok(not Core.exact(rich, cards, 1, C(0, 2, 0, 0, 0, 0)), "paying too little is not")
    T.ok(not Core.exact(rich, cards, 1, C(0, 3, 0, 0, 0, 0)), "paying money in place of food is not")
    T.ok(not Core.exact(rich, cards, 1, C(0, 2, 0, 1, 0, -1)), "a negative offer is not")

    local both = table_(cards, 3, C(0, 0, 3, 0, 1, 0))
    T.eq(Core.suggest(both, cards, 1), C(0, 0, 1, 0, 1, 0), "cultists and prisoners pay for each other, prisoners first")
    T.ok(Core.exact(both, cards, 1, C(0, 0, 2, 0, 0, 0)), "two cultists pay")
    T.ok(Core.exact(both, cards, 1, C(0, 0, 1, 0, 1, 0)), "so do one of each")
    T.ok(not Core.exact(both, cards, 1, C(0, 0, 2, 0, 1, 0)), "three do not")
    T.ok(not Core.exact(table_(cards, 1, C(0, 2, 1, 1, 1, 0)), cards, 1, C(0, 2, 0, 0, 1, 0)), "no swap on a plain card")

    T.ok(not Core.affordable(table_(cards, 4, C(0, 4, 0, 0, 0, 0)), cards, 1), "a random cost of 5 needs 5 held")
    local greedy = table_(cards, 4, C(0, 4, 0, 0, 0, 1))
    T.ok(Core.affordable(greedy, cards, 1) and Core.exact(greedy, cards, 1, Z()), "with 5 held it is paid with nothing up front")

    T.eq(Core.satisfiability(C(0, 2, 0, 0, 0, 0), false, C(0, 2, 0, 0, 0, 0)), 0, "satisfiability: exact")
    T.eq(Core.satisfiability(C(0, 2, 0, 0, 0, 0), false, C(1, 2, 0, 0, 0, 0)), -1, "satisfiability: overpaid")
    T.eq(Core.satisfiability(C(0, 2, 0, 0, 0, 0), false, C(0, 1, 0, 0, 0, 0)), 1, "satisfiability: short")
end

-- Losing options are locked while another can be paid -----------------------------------------------

do
    local fight = card(1, { options = { opt({ cost = C(0, 1, 0, 0, 0, 0) }), opt({ lose = true }) } })
    local doom = card(2, { options = { opt({ lose = true }), opt({ lose = true }) } })
    local cards = world({ fight, doom })
    local can = table_(cards, 1, C(0, 1, 0, 0, 0, 0))
    T.ok(Core.affordable(can, cards, 1) and not Core.affordable(can, cards, 2), "the losing option is closed while another is open")
    T.ok(can.locked[2] and not can.locked[1], "and it is locked")
    T.eq(can.cost[2], C(NONE, NONE, NONE, NONE, NONE, NONE), "locked costs 840 of everything")
    T.eq(said(View.whyNot(can, cards, 2)), "ONLY WHEN NOTHING ELSE IS OPEN", "the screen says why")
    local cannot = table_(cards, 1, Z())
    T.ok(not Core.affordable(cannot, cards, 1) and Core.affordable(cannot, cards, 2), "with nothing to pay, the losing option opens")
    T.ok(not cannot.locked[2], "unlocked")
    local both = table_(cards, 2, C(0, 0, 0, 1, 0, 0))
    T.ok(both.locked[1] and not both.locked[2] and not Core.affordable(both, cards, 1) and Core.affordable(both, cards, 2),
        "in order, each against the others as they stand: the first is locked by the second")
end

-- Choosing ---------------------------------------------------------------------------------------

do
    local trade = card(1, { recurring = true, options = { opt({ cost = C(0, 2, 0, 0, 0, 0), gain = C(0, 0, 0, 1, 0, 0),
        add = { { card = 3, copies = 2 } } }) } })
    local roller = card(10, { options = { opt({ roll = { count = 1, low = 4, high = 5, repeats = false } }) } })
    local greed = card(6, { options = { opt({ random_cost = 1 }) } })
    local win = card(7, { options = { opt({ win = 3 }) } })
    local lose = card(8, { options = { opt({ lose = true }) } })
    local priced = card(9, { options = { opt({ cost = C(0, 9, 0, 0, 0, 0) }) } })
    local cards = world({ trade, roller, card(2), card(3), card(4), card(5), greed, win, lose, priced })
    local none = script()

    local g = Core.newGame()
    g.held = C(0, 2, 0, 1, 0, 0)
    g.card = 1
    g.draw = { 2 }
    Core.resolve(g, cards, none)
    T.ok(take(g, cards, 1, none), "the trade is taken")
    T.eq(g.paid, C(0, 2, 0, 0, 0, 0), "it paid 2 money")
    T.eq(g.gained, C(0, 0, 0, 1, 0, 0), "and gained 1 food")
    T.eq(g.held, C(0, 0, 0, 2, 0, 0), "so the hand is 2 food")
    T.eq(g.discard, { 3, 3, 1 }, "shuffled-in cards and then the recurring card wait in the discard pile")
    T.ok(#g.added == 1 and g.added[1].card == 3 and g.added[1].copies == 2, "what was added is recorded")
    T.ok(g.card == 2 and #g.draw == 0 and g.phase == "choosing", "the next card comes off the deck")

    local rolled = Core.newGame()
    rolled.held = C(0, 0, 0, 1, 0, 0)
    rolled.card = 10
    rolled.draw = { 2 }
    Core.resolve(rolled, cards, script({ 1 }))
    T.eq(rolled.rolled[1][1], 5, "the roll picks card 5")
    T.ok(take(rolled, cards, 1, none), "taken")
    T.eq(rolled.discard, { 5 }, "a rolled card goes to the discard pile; the card played does not recur")
    T.ok(rolled.played == 10 and rolled.played_option == 1, "the choice is recorded")
    T.ok(#rolled.added == 1 and rolled.added[1].card == 5 and rolled.added[1].copies == 1, "with its added card")

    local h = table_(cards, 2, C(0, 0, 0, 1, 0, 0), { 3 })
    T.ok(take(h, cards, 1, none), "a plain card")
    T.ok(#h.discard == 0 and h.card == 3, "a card that does not recur leaves the game")

    local tut = Core.newGame()
    tut.tutorial = true
    tut.held = C(0, 2, 0, 1, 0, 0)
    tut.card = 1
    Core.resolve(tut, cards, none)
    T.ok(take(tut, cards, 1, none), "tutorial trade")
    T.ok(tut.card == 3 and #tut.draw == 1 and tut.draw[1] == 3, "in the tutorial shuffled-in cards go straight onto the deck")

    local r = table_(cards, 6, C(0, 1, 0, 1, 0, 0), { 3 })
    local loss = script({ 0, 1 })  -- relic is rolled first and none is held, so it rolls again and takes money
    T.ok(take(r, cards, 1, loss), "a random loss")
    T.ok(loss:used(), "rolled until a held kind came up")
    T.ok(Core.same(r.lost, C(0, 1, 0, 0, 0, 0)) and Core.same(r.held, C(0, 0, 0, 1, 0, 0)), "it took the money")

    local w = table_(cards, 7, C(0, 0, 0, 1, 0, 0), { 3 })
    T.ok(take(w, cards, 1, none) and w.phase == "won" and w.god == 3, "winning summons the option's god")
    local l = table_(cards, 8, C(0, 0, 0, 1, 0, 0), { 3 })
    T.ok(take(l, cards, 1, none) and l.phase == "lost" and l.loss == "choice", "losing ends the run")

    local poor = table_(cards, 9, C(0, 1, 0, 1, 0, 0), { 3 })
    local before = { held = copyList(poor.held), card = poor.card, draw = #poor.draw }
    T.ok(not take(poor, cards, 1, none), "an option that cannot be paid is refused")
    T.ok(Core.same(poor.held, before.held) and poor.card == before.card and #poor.draw == before.draw and poor.phase == "choosing",
        "and changes nothing")

    local stuck = table_(cards, 2, C(0, 1, 0, 1, 0, 0), { 9 })
    T.ok(take(stuck, cards, 1, none) and stuck.phase == "lost" and stuck.loss == "stuck", "drawing a card nothing can pay for ends the run")
    local empty = table_(cards, 2, C(0, 0, 0, 1, 0, 0))
    T.ok(take(empty, cards, 1, none) and empty.phase == "lost" and empty.loss == "nocards", "so does running out of cards")
end

-- Foresight ----------------------------------------------------------------------------------------

do
    local see = card(1, { options = { opt({ foresight = true, foresight_discard = true }) } })
    local seeAgain = card(7, { recurring = true, options = { opt({ foresight = true, foresight_discard = true }) } })
    local seeAndAdd = card(8, { options = { opt({ foresight = true, foresight_discard = true, add = { { card = 9, copies = 1 } } }) } })
    local cards = world({ see, seeAgain, seeAndAdd, card(3), card(4), card(5), card(6), card(9) })
    local none = script()

    local g = table_(cards, 1, C(0, 0, 0, 1, 0, 0), { 6, 5, 4, 3 })
    T.ok(take(g, cards, 1, none), "foresight option taken")
    T.ok(g.phase == "foresight" and g.may_discard, "foresight with discard")
    T.eq(g.seen, { 3, 4, 5 }, "the next three cards, top first")
    Core.toggleDiscard(g, 1)
    Core.toggleDiscard(g, 3)
    Core.endForesight(g, cards, none)
    T.eq(g.discard, { 3, 5 }, "marked cards go to the discard pile")
    T.ok(g.card == 4 and #g.draw == 1 and g.draw[1] == 6, "the card between them is drawn next")

    local h = table_(cards, 1, C(0, 0, 0, 1, 0, 0), { 3 })
    h.discard = { 4, 5 }
    local s = script({ 0, 0, 0, 0, 0 })
    T.ok(take(h, cards, 1, s), "foresight with fewer than three left")
    T.ok(s:used(), "reshuffled first")
    T.eq(h.seen, { 3, 4, 5 }, "then shows the new top three")
    T.ok(h.reshuffled, "and says so")

    local rr = table_(cards, 7, C(0, 0, 0, 1, 0, 0), { 6, 5, 4, 3 })
    T.ok(take(rr, cards, 1, none), "recurring foresight card")
    Core.toggleDiscard(rr, 1)
    Core.endForesight(rr, cards, none)
    T.eq(rr.discard, { 3, 7 }, "the played card that recurs goes to the discard pile after the discards")

    local t = table_(cards, 8, C(0, 0, 0, 1, 0, 0), { 6, 5, 4, 3 })
    t.tutorial = true
    T.ok(take(t, cards, 1, none), "tutorial foresight with a shuffle-in")
    T.eq(t.seen, { 3, 4, 5 }, "seen before the shuffle-in lands on top")
    Core.toggleDiscard(t, 3)
    Core.endForesight(t, cards, none)
    T.eq(t.discard, { 5 }, "the card marked is the card discarded")
    T.ok(t.card == 9, "the shuffled-in card is drawn")
    T.eq(t.draw, { 6, 4, 3 }, "and the rest of the deck is intact")

    -- Only with discard can cards be marked, and only during foresight.
    local plain = card(11, { options = { opt({ foresight = true }) } })
    local cards2 = world({ plain, card(3), card(4), card(5) })
    local p = table_(cards2, 11, C(0, 0, 0, 1, 0, 0), { 5, 4, 3 })
    take(p, cards2, 1, none)
    Core.toggleDiscard(p, 1)
    T.ok(not p.seen_out[1], "a foresight without discard cannot mark cards")
    local q = table_(cards2, 3, C(0, 0, 0, 1, 0, 0), { 5, 4 })
    Core.toggleDiscard(q, 1)
    T.ok(not q.seen_out[1], "nothing can be marked outside foresight")
end

-- The deal -----------------------------------------------------------------------------------------

do
    local cards = world({ card(1, { initial = true }), card(2, { initial = true }), card(3, { initial = true }) })
    local p = Core.newProfile()
    p.tutorial_done = true
    p.summoned = 7       -- three gods: the first tier of quest openers
    p.previous = 2       -- Beta, who unlocks 202 and 203
    -- Coin flips for the initial cards in id order: 1 in, 2 out, 3 in. Then the deck is [1 3 85 106 202 203]:
    -- nothing is swapped and each weighted pick takes the first card, so 1 ends on top. Rumors goes at the top.
    local s = script({ 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 })
    local g = Core.start(cards, p, s)
    T.ok(s:used(), "start used exactly its numbers")
    T.eq(s.asked, { 2, 2, 2, 6, 5, 4, 3, 2, 60, 50, 40, 30, 20, 10, 5 }, "start asks in the original's order")
    T.eq(g.held, C(0, 2, 2, 2, 2, 0), "the starting hand is 2 money, 2 cultists, 2 food, 2 prisoners")
    T.eq(g.card, IDS.rumors, "Rumors of Darkness is on top")
    T.eq(g.draw, { 203, 202, 106, 85, 3, 1 }, "the rest of the deck")
    T.ok(not g.reshuffled and not g.tutorial and g.phase == "choosing", "a normal run")
    T.eq(p.previous, 0, "the unlocks are dealt into this run only")

    local deep = script({ 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 3 })
    local d = Core.start(cards, p, deep)
    T.ok(deep:used(), "second run used its numbers")
    T.eq(deep.asked, { 2, 2, 2, 4, 3, 2, 40, 30, 20, 10, 5 }, "no unlocks the next run")
    T.ok(d.card == 1 and #d.draw == 4 and d.draw[1] == 106 and d.draw[2] == IDS.rumors and d.draw[3] == 85 and d.draw[4] == 3,
        "Rumors goes three from the top")

    local five = Core.newProfile()
    five.tutorial_done = true
    five.summoned = 31
    local f = Core.start(cards, five, Core.Rng.new(3))
    local dealt = { [f.card] = true }
    for _i, id in ipairs(f.draw) do dealt[id] = true end
    T.ok(dealt[57] and dealt[79] and dealt[85] and dealt[106], "five gods bring in the second tier of quest openers")

    local fresh = Core.newProfile()
    local t = Core.start(cards, fresh, Core.Rng.new(3))
    T.ok(t.tutorial and t.card == IDS.tutorial, "a fresh profile gets the tutorial card on top")
    T.eq(t.held, Z(), "with an empty hand")

    -- Rumors into a deck of fewer than five goes to the bottom.
    local tiny = world({})
    local q = Core.newProfile()
    q.tutorial_done = true
    local sg = Core.start(tiny, q, script({ 0, 0, 0, 0, 0, 0, 0 }))
    T.ok(sg ~= nil, "a tiny deck still starts")
end

-- Profile, resets, giving up ---------------------------------------------------------------------

do
    local won = Core.newGame()
    won.phase, won.god, won.tutorial = "won", 4, true
    local p = Core.newProfile()
    Core.finish(p, won)
    T.ok(p.summoned == 8 and p.previous == 4 and p.tutorial_done, "a win summons the god, remembers it and ends the tutorial")
    local lost = Core.newGame()
    lost.phase, lost.loss, lost.tutorial = "lost", "choice", true
    local q = Core.newProfile()
    q.previous = 3
    Core.finish(q, lost)
    T.ok(q.summoned == 0 and q.previous == 0 and not q.tutorial_done, "a loss records nothing and spends the unlock")
    won.tutorial = false
    local r = Core.newProfile()
    Core.finish(r, won)
    T.ok(not r.tutorial_done, "winning a normal run does not finish the tutorial")
    T.ok(Core.isSummoned(p, 4) and not Core.isSummoned(p, 3), "isSummoned reads the bits")

    local cards = world({ card(1), card(3) })
    local g = table_(cards, 1, C(1, 2, 3, 4, 5, 6), { 3 })
    local profile = Core.newProfile()
    profile.summoned = 5
    Core.giveUp(g)
    T.ok(g.phase == "lost" and g.loss == "gaveup" and Core.valid(g, cards), "giving up ends the run as a loss")
    Core.finish(profile, g)
    T.ok(profile.summoned == 5 and profile.previous == 0, "and keeps the gods")
    local done = Core.newGame()
    done.phase, done.loss = "lost", "choice"
    Core.giveUp(done)
    T.eq(done.loss, "choice", "only a run in progress can be given up")

    local pr = Core.newProfile()
    pr.summoned, pr.previous, pr.tutorial_done = 11, 3, true
    Core.replayTutorial(pr)
    T.ok(not pr.tutorial_done and pr.summoned == 11 and pr.previous == 3, "replaying the tutorial keeps the gods")
    Core.startOver(pr)
    T.ok(not pr.tutorial_done and pr.summoned == 0 and pr.previous == 0 and Core.summonedCount(pr) == 0, "starting over forgets everything")
    local c2 = world({ card(1), card(3), card(71) })
    T.ok(Core.start(c2, pr, Core.Rng.new(7)).tutorial, "the next run is the tutorial")
end

-- Saved data is checked before it is trusted -------------------------------------------------------

do
    local cards = world({ card(1), card(3) })
    local g = table_(cards, 1, C(0, 1, 0, 1, 0, 0), { 3 })
    T.ok(Core.valid(g, cards), "a fresh game is valid")
    local function broken(change)
        local copy = Core.newGame()
        for k, v in pairs(g) do copy[k] = v end
        copy.held = copyList(g.held)
        copy.draw = copyList(g.draw)
        copy.discard = copyList(g.discard)
        change(copy)
        return not Core.valid(copy, cards)
    end
    T.ok(broken(function(x) x.card = 99 end), "an unknown card on the table is refused")
    T.ok(broken(function(x) x.draw[1] = 99 end), "an unknown card in the draw pile is refused")
    T.ok(broken(function(x) for _i = 1, 201 do x.discard[#x.discard + 1] = 1 end end), "a pile over capacity is refused")
    T.ok(broken(function(x) x.phase = "sideways" end), "an unknown phase is refused")
    T.ok(broken(function(x) x.phase, x.god = "won", 9 end), "an unknown god is refused")
    T.ok(broken(function(x) x.held[FOOD] = -1 end), "a negative count is refused")
    T.ok(broken(function(x) x.held = "lots" end), "a held that is not counts is refused")
    T.ok(broken(function(x) x.added = { { card = 77, copies = 1 } } end), "an added card that does not exist is refused")
    T.ok(not Core.valid(nil, cards) and not Core.valid("x", cards), "a game that is not a table is refused")
    -- A full pile drops the card and says so.
    local full = Core.newGame()
    local pile = {}
    for _i = 1, Core.CAPACITY do T.ok(Core.push(full, pile, 1), "push fits") break end
    for _i = 1, Core.CAPACITY - 1 do Core.push(full, pile, 1) end
    T.ok(#pile == Core.CAPACITY and not full.overflowed, "a pile holds 200")
    T.ok(not Core.push(full, pile, 1) and full.overflowed and #pile == Core.CAPACITY, "the 201st is dropped and flagged")
end

-- Ways to pay -------------------------------------------------------------------------------------

do
    local cards = world({
        card(10, { options = { opt({ cost = C(0, 1, 0, 1, 0, 0) }) } }),
        card(11, { options = { opt({ cost = C(0, 0, 1, 1, 0, 0), swap = true }) } }),
        card(12, { options = { opt({ cost = C(0, 1, 0, 1, 0, 0), win = 3 }) } }),
        card(13, { options = { opt({ cost = C(0, 1, 0, 1, 0, 0), lose = true }) } }),
        card(14, { options = { opt({ cost = C(0, 1, 0, 1, 0, 0), gain = C(0, 0, 0, 1, 0, 0) }) } }),
        card(15, { options = { opt({ cost = C(0, 2, 0, 2, 0, 0) }) } }),
        card(16, { options = { opt({ cost = C(0, 0, 3, 0, 0, 0), swap = true }) } }),
        card(1, { options = { opt({ cost = C(0, 0, 2, 0, 0, 0), swap = true }) } }),
        card(3, { options = { opt({ cost = C(0, 0, NONE, 0, 0, 0) }) } }),
        card(4, { options = { opt({ cost = C(0, 1, 0, 0, 0, 1) }) } }),
        card(5, { options = { opt({ cost = C(0, 0, 0, 0, 0, 3) }), opt({ cost = C(0, 0, 0, 0, 0, 1), gain = C(1, 0, 0, 0, 0, 0) }) } }),
    })
    local function ch(id, held, k) return View.choices(table_(cards, id, held), cards, k or 1) end
    local empty = Z()

    -- The last food: a relic may pay for it, and the panel opens on the money.
    local hungry = table_(cards, 10, C(1, 1, 0, 1, 0, 0))
    local ways = View.choices(hungry, cards, 1)
    T.ok(#ways == 2 and Core.same(ways[1], C(0, 1, 0, 1, 0, 0)) and Core.same(ways[2], C(1, 1, 0, 0, 0, 0)), "the last food: food or a relic")
    T.ok(View.savesLastFood(hungry, cards, 1), "a relic saves the last food")
    T.eq(View.common(hungry, cards, 1), C(0, 1, 0, 0, 0, 0), "the paying panel opens on the money")
    ways = ch(10, C(1, 1, 0, 2, 0, 0))
    T.ok(#ways == 1 and Core.same(ways[1], C(0, 1, 0, 1, 0, 0)), "not the last food: nothing to choose")
    T.ok(not View.savesLastFood(table_(cards, 10, C(1, 1, 0, 2, 0, 0)), cards, 1), "and a relic saves nothing")
    T.eq(#ch(10, C(0, 1, 0, 1, 0, 0)), 1, "no relic to spare: one way")
    ways = ch(10, C(2, 0, 0, 1, 0, 0))
    T.ok(#ways == 2 and Core.same(ways[1], C(1, 0, 0, 1, 0, 0)) and Core.same(ways[2], C(2, 0, 0, 0, 0, 0)), "short of money with the last food: one relic or two")
    ways = ch(15, C(2, 2, 0, 2, 0, 0))
    T.ok(#ways == 2 and Core.same(ways[1], C(0, 2, 0, 2, 0, 0)) and Core.same(ways[2], C(1, 2, 0, 1, 0, 0)), "two asked and two held: the way keeping one food too")
    T.eq(View.common(table_(cards, 15, C(2, 2, 0, 2, 0, 0)), cards, 1), C(0, 2, 0, 1, 0, 0), "common of those")

    local both = table_(cards, 11, C(1, 0, 1, 1, 1, 0))
    ways = View.choices(both, cards, 1)
    T.eq(#ways, 4, "a cultist or a prisoner, with and without a relic: four ways")
    T.ok(ways[3][RELIC] == 1 and ways[4][RELIC] == 1 and ways[3][FOOD] == 0 and ways[4][FOOD] == 0, "the relic ways keep the food")
    T.ok(ways[3][CULTIST] + ways[4][CULTIST] == 1 and ways[3][PRISONER] + ways[4][PRISONER] == 1, "one pays with a cultist, one with a prisoner")
    T.ok(View.canAdd(both, cards, 1, C(0, 0, 0, 0, 1, 0), RELIC) and View.canAdd(both, cards, 1, C(0, 0, 1, 0, 0, 0), RELIC), "a relic may be added beside either")
    T.eq(View.common(both, cards, 1), empty, "nothing is common to all four")

    for _i, id in ipairs({ 12, 13, 14 }) do
        ways = ch(id, C(1, 1, 0, 1, 0, 0))
        T.ok(#ways == 1 and Core.same(ways[1], C(0, 1, 0, 1, 0, 0)), "nothing rolled after, or food given back: one way (card " .. id .. ")")
    end
    local learning = table_(cards, 10, C(1, 1, 0, 1, 0, 0))
    learning.tutorial = true
    T.ok(#View.choices(learning, cards, 1) == 1 and not View.savesLastFood(learning, cards, 1), "no last-food way in the tutorial")

    T.ok(View.canAdd(hungry, cards, 1, empty, MONEY) and View.canAdd(hungry, cards, 1, empty, FOOD), "from the bar: money and food can be added")
    T.ok(View.canAdd(hungry, cards, 1, empty, RELIC) and not View.canAdd(hungry, cards, 1, empty, CULTIST), "a relic can, a cultist cannot")
    T.ok(not View.canAdd(hungry, cards, 1, C(0, 1, 0, 1, 0, 0), RELIC), "already paid in full")
    T.ok(not View.canAdd(hungry, cards, 1, C(1, 0, 0, 0, 0, 0), RELIC), "the only relic is taken")
    T.ok(View.canAdd(hungry, cards, 1, C(1, 0, 0, 0, 0, 0), MONEY), "money still fits beside the relic")
    T.ok(Core.exact(hungry, cards, 1, C(1, 1, 0, 0, 0, 0)) and not Core.exact(hungry, cards, 1, C(1, 0, 0, 0, 0, 0)), "exact is what PAY lights on")
    T.ok(Core.punishmentOdds(hungry, C(1, 0, 0, 0, 0, 0)).desperate > 0 and Core.punishmentOdds(hungry).desperate == 0, "the hand a payment leaves is what the panel warns about")
    T.eq(Core.punishmentOdds(learning, C(1, 0, 0, 0, 0, 0)).desperate, 0, "not in the tutorial")

    -- Chips: no relic is spent unseen.
    local function chips(id, held, max)
        local n, list = View.chips(table_(cards, id, held), cards, 1, max or 4)
        return n, list
    end
    T.eq((chips(10, C(0, 1, 0, 2, 0, 0))), 0, "paid as the cost says: no chip")
    local n, list = chips(10, C(1, 0, 0, 2, 0, 0))
    T.ok(n == 1 and marks(list[1]) == "1R 1F", "short of money, a relic stands in: the whole payment shows")
    n, list = chips(10, C(1, 1, 0, 1, 0, 0))
    T.ok(n == 2 and marks(list[1]) == "F" and marks(list[2]) == "R", "the last food: the food or a relic, each a symbol alone")
    n, list = chips(11, C(0, 0, 1, 2, 1, 0))
    T.ok(n == 2 and marks(list[1]) == "P" and marks(list[2]) == "C", "a cultist or a prisoner, prisoners first")
    n, list = chips(11, C(0, 0, 0, 2, 1, 0))
    T.ok(n == 1 and marks(list[1]) == "1F 1P", "one way to pay a cultist-or-prisoner cost: the chip says which goes")
    n, list = chips(16, C(0, 0, 0, 0, 3, 0))
    T.ok(n == 1 and marks(list[1]) == "3P", "three prisoners")
    n, list = chips(11, C(1, 0, 1, 0, 1, 0))
    T.ok(n == 2 and marks(list[1]) == "1R 1P" and marks(list[2]) == "1R 1C", "every way needs a relic for the food: the relic is on each chip")
    n, list = chips(16, C(0, 0, 2, 0, 2, 0))
    T.ok(n == 2 and marks(list[1]) == "1C 2P" and marks(list[2]) == "2C 1P", "splits of three show counts")
    n, list = chips(16, C(0, 0, 3, 0, 3, 0), 3)
    T.ok(n == 4 and list == nil, "more ways than chips: counted, none written")

    -- payments() order and what is offered.
    local g = table_(cards, 1, C(0, 0, 3, 1, 1, 0))
    local all = View.payments(g, cards, 1)
    T.ok(#all == 2 and Core.same(all[1], C(0, 0, 1, 0, 1, 0)) and Core.same(all[2], C(0, 0, 2, 0, 0, 0)), "two cultists or prisoners from 3 and 1: the prisoner first")
    local r = table_(cards, 1, C(1, 0, 3, 1, 1, 0))
    all = View.payments(r, cards, 1)
    T.ok(#all == 4 and all[1][RELIC] == 0 and all[2][RELIC] == 0 and all[3][RELIC] == 1 and all[4][RELIC] == 1, "a relic adds ways after the ways without it")
    T.eq(Core.suggest(r, cards, 1), all[1], "suggest is the first")
    for i = 1, #all do T.ok(Core.exact(r, cards, 1, all[i]), "every way is exact") end
    T.eq(select(2, View.payments(table_(cards, 10, C(0, 1, 0, 1, 0, 0)), cards, 1)), 1, "one way when nothing can stand in")
    local poor = table_(cards, 10, C(0, 0, 0, 1, 0, 0))
    T.eq(select(2, View.payments(poor, cards, 1)), 0, "none when it cannot be paid")
    T.ok(View.optionState(poor, cards, 1) ~= "open" and said(View.whyNot(poor, cards, 1)) == "", "short shows by itself: no words")
    T.eq(said(View.whyNot(table_(cards, 3, C(0, 0, 2, 1, 0, 0)), cards, 1)), "ONLY WITH NO C", "a cost of none says so")
    T.eq(said(View.whyNot(g, cards, 1)), "", "an open option says nothing")
    local calm = table_(cards, 4, C(2, 1, 0, 1, 0, 1))
    all = View.payments(calm, cards, 1)
    T.ok(#all == 4 and Core.same(all[1], C(0, 1, 0, 0, 0, 1)) and Core.same(all[2], C(1, 0, 0, 0, 0, 1))
        and Core.same(all[3], C(1, 1, 0, 0, 0, 0)) and Core.same(all[4], C(2, 0, 0, 0, 0, 0)), "relics paying for suspicion come last")

    -- What is offered: never a way that leaves held suspicion unspent.
    local t = table_(cards, 5, C(2, 0, 0, 1, 0, 3))
    T.eq(select(2, View.payments(t, cards, 1)), 3, "tamper: three payments")
    ways = View.choices(t, cards, 1)
    T.ok(#ways == 1 and Core.same(ways[1], C(0, 0, 0, 0, 0, 3)), "holding all 3 suspicion: pay it")
    T.ok(not View.buysNothing(t, cards, 1), "that buys something")
    t = table_(cards, 5, C(2, 0, 0, 1, 0, 2))
    ways = View.choices(t, cards, 1)
    T.ok(#ways == 1 and Core.same(ways[1], C(1, 0, 0, 0, 0, 2)), "holding 2 of 3: a relic makes up the third")
    t = table_(cards, 5, C(3, 0, 0, 1, 0, 0))
    ways = View.choices(t, cards, 1)
    T.ok(#ways == 1 and Core.same(ways[1], C(3, 0, 0, 0, 0, 0)), "holding none: three relics")
    T.ok(View.buysNothing(t, cards, 1), "and they buy nothing")
    ways = View.choices(t, cards, 2)
    T.ok(#ways == 1 and not View.buysNothing(t, cards, 2), "unless the option gives something besides")
    t = table_(cards, 5, C(3, 5, 5, 3, 0, 0))
    T.ok(Core.punishmentOdds(t).greed == 35 and not View.buysNothing(t, cards, 1), "or paying lowers Greed's chance")
    t = table_(cards, 5, C(3, 9, 9, 3, 0, 0))
    T.ok(Core.punishmentOdds(t).greed == 100 and View.buysNothing(t, cards, 1), "but where Greed stays certain, relics buy nothing")
    T.ok(View.optionState(table_(cards, 5, C(0, 1, 0, 1, 0, 0)), cards, 1) ~= "open" and said(View.whyNot(table_(cards, 5, C(0, 1, 0, 1, 0, 0)), cards, 1)) == "", "without relics it is closed")
    ways = View.choices(table_(cards, 2, C(1, 1, 0, 2, 0, 0)), cards, 1)
    T.ok(#ways == 1, "card 2 is a punishment: nothing is rolled after")

    -- The first choice is always suggest()'s.
    for _i, held in ipairs({ C(2, 0, 0, 1, 0, 3), C(2, 0, 0, 1, 0, 2), C(3, 0, 0, 1, 0, 0) }) do
        local tt = table_(cards, 5, held)
        T.eq(View.choices(tt, cards, 1)[1], Core.suggest(tt, cards, 1), "the first choice is suggest()'s")
    end

    -- Every pick the bar allows can still be finished, and PAY lights exactly on the ways offered.
    local function walk(game, k)
        local waysList = View.choices(game, cards, k)
        local seen, todo = {}, { Z(), View.common(game, cards, k) }
        local bad = 0
        while #todo > 0 do
            local at = table.remove(todo)
            local key = table.concat(at, ",")
            if not seen[key] then
                seen[key] = true
                local isWay, fits = false, false
                for _i, w in ipairs(waysList) do
                    isWay = isWay or Core.same(w, at)
                    local inside = true
                    for r = 1, 6 do inside = inside and at[r] <= w[r] end
                    fits = fits or inside
                end
                if not fits or Core.exact(game, cards, k, at) ~= isWay then bad = bad + 1 end
                for r = 1, 6 do
                    if View.canAdd(game, cards, k, at, r) then
                        local more = copyList(at)
                        more[r] = more[r] + 1
                        todo[#todo + 1] = more
                    end
                end
            end
        end
        return bad
    end
    T.eq(walk(table_(cards, 1, C(1, 0, 3, 1, 1, 0)), 1), 0, "no dead ends picking cultists and prisoners")
    T.eq(walk(table_(cards, 11, C(1, 0, 1, 1, 1, 0)), 1), 0, "no dead ends picking for the last food")
    T.eq(walk(table_(cards, 16, C(0, 0, 3, 0, 3, 0)), 1), 0, "no dead ends picking three of either")
    T.eq(walk(table_(cards, 15, C(2, 2, 0, 2, 0, 0)), 1), 0, "no dead ends picking food and money")
end

-- The screen's words (the real cards) -----------------------------------------------------------------

do
    local g = Core.newGame()
    g.card = 14
    g.rolled[1] = { 15, 17, 19 }
    T.eq(View.effectLine(g, real, 1), 'Adds 3 x "Reading the Necronomicon"', "the Necronomicon rolls three of six cards with one title")
    local adds = View.optionAdds(g, real, 1)
    T.ok(#adds == 1 and adds[1].copies == 3, "counted together by title")
    g.card = 4
    T.eq(View.effectLine(g, real, 3), 'Adds "Wrath of the Gods"', "Gods Demand Sacrifice names its card")

    local d = Core.newGame()
    d.added = { { card = 15, copies = 1 }, { card = 16, copies = 1 }, { card = 5, copies = 2 } }
    T.eq(View.deckSentence(d, real), '2 x "Reading the Necronomicon" and 2 x "Wrath of the Gods" join the deck at the next shuffle.', "the deck sentence")
    d.reshuffled = true
    T.eq(View.deckSentence(d, real), 'The deck was reshuffled and now holds 2 x "Reading the Necronomicon" and 2 x "Wrath of the Gods".', "after a reshuffle")
    d.added = {}
    T.eq(View.deckSentence(d, real), "The deck was reshuffled.", "a reshuffle alone")
    d.reshuffled = false
    T.eq(View.deckSentence(d, real), "", "nothing to say")
    d.tutorial = true
    d.added = { { card = 92, copies = 1 } }
    T.eq(View.deckSentence(d, real), '"Other Options Require Resources" goes on top of the deck.', "in the tutorial")
    d.tutorial = false
    d.added = { { card = 92, copies = 1 }, { card = 93, copies = 1 }, { card = 94, copies = 1 } }
    T.eq(View.deckSentence(d, real), '"Other Options Require Resources", "Adding Cards to the Deck" and "God Event Chains" join the deck at the next shuffle.', "three cards")

    T.eq(View.flavorText(real, real:card(92)), "Tap an option to pay for it from what you hold", "tutorial flavour reworded for taps")
    T.eq(View.optionText(real, real:card(92), 1), "What an option takes is shown at its left", "tutorial option reworded")
    T.eq(View.optionText(real, real:card(93), 1), "The option says which card it adds", "card 93")
    T.eq(View.optionText(real, real:card(99), 1), "Here prisoners and cultists pay in any mix", "card 99")
    T.eq(View.flavorText(real, real:card(91)), "What an option gives is shown at its right, and what else it does below", "card 91")
    T.eq(View.flavorText(real, real:card(1)), "She probably doesn't know who she's selling to", "other cards keep their own words")
    T.eq(View.optionText(real, real:card(91), 1), "This option gives you one of each resource", "other option text too")
    local fixture = world({ card(92) })
    T.eq(View.flavorText(fixture, fixture:card(92)), "flavor", "matched on the words as well as the id")
    T.eq(View.optionText(fixture, fixture:card(92), 1), "Go", "same for option text")

    -- No option of the real cards has more ways to pay than the screens list, even from a fuller hand than a run reaches.
    local most = 0
    local rng = Core.Rng.new(1)
    for _i, c in ipairs(real.list) do
        local h = Core.newGame()
        h.card = c.id
        h.held = C(9, 25, 25, 25, 25, 25)
        Core.resolve(h, real, rng)
        for k = 1, #c.options do
            local _all, found = View.payments(h, real, k)
            if found > most then most = found end
        end
    end
    print("INFO most ways to pay any option: " .. most .. " of " .. View.MOST_PAYMENTS)
    T.ok(most <= View.MOST_PAYMENTS, "no option has more ways than the list holds")
end

-- Every lesson of the guide shows its point -----------------------------------------------------------

do
    T.eq(#View.GUIDE, 9, "nine lessons")
    for _i, l in ipairs(View.GUIDE) do
        local g = View.lessonGame(l, real)
        local cd = real:card(g.card)
        T.ok(cd ~= nil and g.phase == "choosing", l.lesson .. ": a real card on the table")
        local k = l.option
        if l.lesson == "turn" or l.lesson == "symbols" then
            T.ok(#cd.options >= 2, l.lesson .. ": at least two options")
            for o = 1, #cd.options do T.eq((View.chips(g, real, o, 4)), 0, l.lesson .. ": no chips before they are taught") end
        elseif l.lesson == "choice" then
            T.eq(View.optionState(g, real, k), "open", "choice: open")
            T.eq((View.chips(g, real, k, 4)), 0, "choice: no chip")
            T.ok(#View.giveTokens(g, real, k) > 0 and #View.getTokens(g, k) > 0, "choice: pays and gains")
        elseif l.lesson == "twoways" then
            T.eq((View.chips(g, real, k, 4)), 2, "two ways: two chips")
        elseif l.lesson == "relic" then
            local n, chips = View.chips(g, real, k, 4)
            local relic = false
            for _j, t in ipairs(chips or {}) do relic = relic or t.resource == RELIC end
            local inChip = false
            for _j, t in ipairs(chips and chips[1] or {}) do inChip = inChip or t.resource == RELIC end
            T.ok(n == 1 and inChip, "relic: one chip with a relic in it")
        elseif l.lesson == "grey" then
            T.eq(View.optionState(g, real, k), "short", "grey: closed")
        elseif l.lesson == "danger" then
            local o = Core.punishmentOdds(g)
            T.ok(o.greed > 0 and o.police > 0 and o.desperate > 0, "danger: all three odds show")
        elseif l.lesson == "chain" then
            T.eq(View.effectLine(g, real, k):sub(1, 4), "Adds", "chain: adds a card")
            T.eq(View.optionState(g, real, k), "open", "chain: open")
        elseif l.lesson == "win" then
            T.ok(cd.options[k].win ~= nil and View.optionState(g, real, k) == "open", "win: summons, and open")
        end
    end
end

-- Bots play the real cards ------------------------------------------------------------------------

-- For every card, how many shuffle-ins away it is from a card that can summon a god.
local FAR = 1000
local function distanceToWin()
    local d = {}
    for _i, c in ipairs(real.list) do
        d[c.id] = FAR
        for _j, o in ipairs(c.options) do if o.win then d[c.id] = 0 end end
    end
    local changed = true
    while changed do
        changed = false
        for _i, c in ipairs(real.list) do
            for _j, o in ipairs(c.options) do
                local function consider(id)
                    if d[id] + 1 < d[c.id] then d[c.id] = d[id] + 1 changed = true end
                end
                for _k, a in ipairs(o.add or {}) do consider(a.card) end
                if o.roll then for id = o.roll.low, o.roll.high do consider(id) end end
            end
        end
    end
    return d
end

-- Players who keep playing, checking the invariants at every step. They take a winning option when there is
-- one, avoid options that end the run, and otherwise prefer options that shuffle in cards closer to a summoning.
-- With `explore`, the hand is dealt afresh before every choice and half the choices ignore the quest.
local function campaign(explore, players, runsEach)
    local distance = distanceToWin()
    local turnCap = 5000
    local s = { runs = 0, won = 0, wins = {}, losses = { 0, 0, 0, 0 }, seen = {}, maxPile = 0, capped = 0, turns = 0, problems = {} }
    local function problem(text)
        if #s.problems < 5 then s.problems[#s.problems + 1] = text end
    end
    for pl = 0, players - 1 do
        local rng = Core.Rng.new((explore and 50000 or 1000) + pl)
        local profile = Core.newProfile()
        local run = 0
        while run < runsEach and profile.summoned ~= 127 do
            run = run + 1
            local g = Core.start(real, profile, rng)
            s.runs = s.runs + 1
            local t = 0
            while t < turnCap and (g.phase == "choosing" or g.phase == "foresight") do
                for r = 1, 6 do if g.held[r] < 0 then problem("negative count") end end
                local inPlay = #g.draw + #g.discard
                if inPlay > s.maxPile then s.maxPile = inPlay end
                if inPlay >= Core.CAPACITY - 8 then problem("a pile is nearly full") end
                if not real:card(g.card) then problem("unknown card on the table") end
                s.seen[g.card] = true
                if g.phase == "foresight" then
                    for i = 1, #g.seen do
                        if rng:below(2) ~= 0 then Core.toggleDiscard(g, i) end
                    end
                    Core.endForesight(g, real, rng)
                else
                    if explore then
                        for r = 1, 6 do g.held[r] = rng:below(r == RELIC and 2 or 5) end
                        Core.resolve(g, real, rng)
                    end
                    local cd = real:card(g.card)
                    -- What the screen offers and the tap reads: some way exactly when the option can be paid, the
                    -- first suggest()'s, each exact, none leaving held suspicion unspent.
                    for k = 1, #cd.options do
                        local ways = View.choices(g, real, k)
                        if (#ways > 0) ~= Core.affordable(g, real, k) then problem("ways vs affordable at card " .. g.card) end
                        if #ways > 0 then
                            if not Core.same(Core.suggest(g, real, k), ways[1]) then problem("first way is not suggest at card " .. g.card) end
                            local asked = g.cost[k][SUSPICION] > 0 and g.cost[k][SUSPICION] or 0
                            local spendable = math.min(asked, g.held[SUSPICION])
                            local askedRelics = (g.cost[k][RELIC] > 0 and g.cost[k][RELIC] ~= NONE) and g.cost[k][RELIC] or 0
                            local chipCount, chips = View.chips(g, real, k, 64)
                            for i, w in ipairs(ways) do
                                if not Core.exact(g, real, k, w) then problem("inexact way at card " .. g.card) end
                                if w[SUSPICION] ~= spendable then problem("suspicion left unspent at card " .. g.card) end
                                local food = g.held[FOOD] - w[FOOD] + g.gain[k][FOOD]
                                if not (w[RELIC] == ways[1][RELIC] or (w[RELIC] > ways[1][RELIC] and food == 1)) then
                                    problem("more relics than needed at card " .. g.card)
                                end
                                -- No relic is spent unseen: wherever a way pays relics beyond the cost's own, its chip shows them.
                                if w[RELIC] > askedRelics then
                                    local shown = false
                                    for _j, tk in ipairs(chips and chips[i] or {}) do shown = shown or tk.resource == RELIC end
                                    if chipCount ~= #ways or not shown then problem("a relic is spent unseen at card " .. g.card) end
                                end
                            end
                            -- One way shows a chip exactly when it is not literally the cost.
                            if #ways == 1 then
                                local literal = not ((cd.options[k].swap or false) and g.cost[k][CULTIST] + g.cost[k][PRISONER] > 0)
                                for r = 1, 6 do
                                    local a = (g.cost[k][r] > 0 and g.cost[k][r] ~= NONE) and g.cost[k][r] or 0
                                    literal = literal and ways[1][r] == a
                                end
                                if (chipCount == 1) == literal then problem("chip vs literal cost at card " .. g.card) end
                            end
                        end
                    end
                    local best, bestScore = {}, -1
                    local wander = explore and rng:below(2) ~= 0
                    for k = 1, #cd.options do
                        if Core.affordable(g, real, k) then
                            local o = cd.options[k]
                            local nearest = FAR
                            for _j, a in ipairs(o.add or {}) do nearest = math.min(nearest, distance[a.card]) end
                            if o.roll then for id = o.roll.low, o.roll.high do nearest = math.min(nearest, distance[id]) end end
                            local score = o.win and 2 * FAR or o.lose and 0 or nearest < FAR and (2 * FAR - 1 - nearest) or 1
                            if wander and score > 0 and not o.win then score = 1 end
                            if score > bestScore then best = {} end
                            if score >= bestScore then
                                bestScore = score
                                best[#best + 1] = k
                            end
                        end
                    end
                    if #best == 0 then break end
                    local playing = g.card
                    local k = best[rng:below(#best) + 1]
                    if not take(g, real, k, rng) then problem("a suggested payment was refused at card " .. playing) end
                    if g.overflowed then problem("a pile overflowed") end
                end
                t = t + 1
            end
            s.turns = s.turns + t
            if t >= turnCap then s.capped = s.capped + 1 end
            if g.phase == "won" then
                s.won = s.won + 1
                s.wins[g.god] = (s.wins[g.god] or 0) + 1
            elseif g.phase == "lost" then
                local index = ({ choice = 1, stuck = 2, nocards = 3, gaveup = 4 })[g.loss]
                s.losses[index] = s.losses[index] + 1
            end
            Core.finish(profile, g)
        end
    end
    return s
end

do
    local t0 = os.clock()
    local careful = campaign(false, 60, 40)
    print(string.format("INFO careful bots: %d runs, %d won (%.1f%%), avg %.1f turns, %d capped, lost by choice %d / stuck %d / no cards %d, most cards in play %d (%.1fs CPU)",
        careful.runs, careful.won, 100 * careful.won / careful.runs, careful.turns / careful.runs, careful.capped,
        careful.losses[1], careful.losses[2], careful.losses[3], careful.maxPile, os.clock() - t0))
    T.eq(#careful.problems, 0, "careful bots: every invariant holds" .. (careful.problems[1] and (" (" .. careful.problems[1] .. ")") or ""))
    T.ok(careful.won > 0, "careful bots win some runs")
    T.ok(careful.losses[2] == 0 and careful.losses[3] == 0, "and are never stuck or out of cards")

    t0 = os.clock()
    local wide = campaign(true, 250, 60)
    local gods = {}
    for g = 1, 7 do gods[g] = tostring(wide.wins[g] or 0) end
    local seenCount = 0
    for _id in pairs(wide.seen) do seenCount = seenCount + 1 end
    print(string.format("INFO explorers: %d runs; wins by god %s; cards drawn %d of 118 (%.1fs CPU)", wide.runs, table.concat(gods, "/"), seenCount, os.clock() - t0))
    T.eq(#wide.problems, 0, "explorers: every invariant holds" .. (wide.problems[1] and (" (" .. wide.problems[1] .. ")") or ""))
    for g = 1, 7 do T.ok((wide.wins[g] or 0) > 0, "explorers summon " .. real:god(g).name) end
    local missing = {}
    for _i, c in ipairs(real.list) do if not wide.seen[c.id] then missing[#missing + 1] = c.id end end
    -- A few cards come only from a random roll at the end of a long chain (the C++ needs 198,000 runs to draw every
    -- one); the rest of them must turn up here, and the rolls are checked on their own below.
    T.ok(seenCount >= 114, "explorers draw nearly every card (never drawn: " .. table.concat(missing, ",") .. ")")

    -- Every card an option can roll comes up when it is rolled.
    local rolls = Core.Rng.new(99)
    local unrolled = {}
    for _i, c in ipairs(real.list) do
        for k, o in ipairs(c.options) do
            if o.roll then
                local hit = {}
                for _j = 1, 600 do
                    local g = Core.newGame()
                    g.card = c.id
                    Core.resolve(g, real, rolls)
                    local ids = {}
                    for j = 1, o.roll.count do
                        hit[g.rolled[k][j]] = true
                        if g.rolled[k][j] < o.roll.low or g.rolled[k][j] > o.roll.high then unrolled[#unrolled + 1] = "out of range at " .. c.id end
                        if not o.roll.repeats then
                            if ids[g.rolled[k][j]] then unrolled[#unrolled + 1] = "repeat at " .. c.id end
                            ids[g.rolled[k][j]] = true
                        end
                    end
                end
                for id = o.roll.low, o.roll.high do
                    if not hit[id] then unrolled[#unrolled + 1] = c.id .. "." .. k .. " never rolls " .. id end
                end
            end
        end
    end
    T.eq(#unrolled, 0, "every rolled card comes up, within range, without repeats where not allowed" .. (unrolled[1] and (" (" .. unrolled[1] .. ")") or ""))
end

T.done()
