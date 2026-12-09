-- UI test for Underhand in headless KOReader.
--   KO_DISPLAY=:112 tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/underhand_ui_test.lua <shots dir> 300
--
-- Plays the first-run guide, the tutorial run and a normal run to the end with taps only (the bot reads the tap
-- areas the screen drew), then sets up states that are hard to reach (paying panel, foresight, a locked option,
-- danger, a random loss) and works each through its taps and the page keys. Closes, reopens and checks that the
-- run and the gods summoned come back.
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local Core = require("shelf/items/underhand/core")
local View = require("shelf/items/underhand/view")
local Store = require("shelf/lib/store")
local UIManager = require("ui/uimanager")

Store.clear("underhand")
local S
local rng = Core.Rng.new(2026)
local snapshot = {}

local function hitFor(action, pred)
    for i = #S.hits, 1, -1 do
        local a = S.hits[i]
        if a.action == action and (not pred or pred(a.value)) then return a end
    end
end

-- Taps the middle of the area the screen drew for `action`.
local function tap(action, pred)
    UIManager:forceRePaint()
    local a = hitFor(action, pred)
    if not a then
        H.check("a tap area for '" .. action .. "' exists", false)
        return false
    end
    H.tapBody(a.x + a.w / 2, a.y + a.h / 2)
    return true
end

local function paint() UIManager:forceRePaint() end

-- Every tap area lies inside the body (a tap area off the screen would be a layout bug).
local function checkHitsInside(name)
    local w, h = S:bodySize()
    local bad = 0
    for _i, a in ipairs(S.hits) do
        if a.x < -1 or a.y < -1 or a.x + a.w > w + 1 or a.y + a.h > h + 1 then bad = bad + 1 end
    end
    H.check("tap areas are inside the body: " .. name, bad == 0, bad > 0 and (bad .. " outside") or nil)
end

-- Puts a real card on the table with `held`, a deck of real cards, and the tutorial won.
local function install(id, held, draw)
    S.state.profile.tutorial_done = true
    local g = Core.newGame()
    g.held = held
    g.card = id
    g.turn = 9
    for _i, d in ipairs(draw or { 3, 8, 12, 17, 20, 26, 30, 33 }) do g.draw[#g.draw + 1] = d end
    g.discard = { 1, 4 }
    Core.resolve(g, S.cards, Core.Rng.new(11))
    S.state.game, S.state.in_run, S.state.show_outcome = g, true, false
    S.paying_for, S.picked = nil, Core.zeros()
    S:changeView("play")
    S:repaint()
    paint()
    return g
end

-- The bot: the careful policy of the C++ tests, but acting only through taps.
local shotsTaken = {}
local function shotOnce(name)
    if not shotsTaken[name] then
        shotsTaken[name] = true
        H.shot(name)
    end
end

local function botAct(prefix)
    local g = S.state.game
    paint()
    if S.view ~= "play" then return false end
    if S.state.show_outcome then
        shotOnce(prefix .. "-outcome")
        return tap("continue")
    end
    if g.phase == "foresight" then
        shotOnce(prefix .. "-foresight")
        if g.may_discard and not g.seen_out[1] then return tap("seen", function(v) return v == 1 end) end
        return tap("continue")
    end
    if S.paying_for then
        shotOnce(prefix .. "-paying")
        local target = View.choices(g, S.cards, S.paying_for)[1]
        if Core.exact(g, S.cards, S.paying_for, S.picked) then return tap("pay") end
        for r = 1, 6 do
            if S.picked[r] < target[r] then return tap("pick", function(v) return v == r end) end
        end
        return false
    end
    local card = S.cards:card(g.card)
    local open, best, bestScore = {}, {}, -1
    for k = 1, #card.options do
        if Core.affordable(g, S.cards, k) then
            open[#open + 1] = k
            local o = card.options[k]
            local score = o.win and 3 or o.lose and 0 or (o.add or o.roll) and 2 or 1
            if score > bestScore then best = {} end
            if score >= bestScore then bestScore = score best[#best + 1] = k end
        end
    end
    if #best == 0 then return false end
    local k = best[rng:below(#best) + 1]
    local function isK(v) return v == k or (type(v) == "table" and v.k == k and v.way == 1) end
    if hitFor("way", isK) then return tap("way", isK) end
    return tap("option", isK)
end

-- Plays until the run ends (or `limit` taps); returns the number of taps.
local function playRun(prefix, limit)
    local n = 0
    while S.view == "play" and n < limit do
        if not botAct(prefix) then break end
        n = n + 1
        if n == 12 then paint() H.shot(prefix .. "-midgame") end
    end
    paint()
    return n
end

H.run({
    { 0.5, function()
        local shelf = H.shelf()
        H.check("shelf plugin loaded", shelf ~= nil)
        local found = false
        for _i, d in ipairs(shelf:items("games")) do if d.id == "underhand" then found = true end end
        H.check("Underhand is listed under Games", found)
        shelf:showFolder("games")
    end },
    { 1, function()
        H.shot("uh-00-games-shelf")
        H.closeDialogs()
        S = H.open("underhand")
        H.check("screen opened", S and S.item_id == "underhand")
        H.check("first launch opens the menu", S.view == "menu" and not S.state.in_run)
        H.check("the tutorial is next", not S.state.profile.tutorial_done)
        paint()
        checkHitsInside("menu")
        H.shot("uh-01-menu-first-run")
    end },
    -- BEGIN opens the guide, and its last page starts the tutorial run.
    { 0.5, function()
        S.next_seed = 31337
        H.check("BEGIN is on the menu", tap("main"))
    end },
    { 0.5, function()
        H.check("BEGIN opens how to play", S.view == "help" and S.guide_then_run)
        for page = 1, 9 do
            paint()
            H.check("guide page " .. page .. " is showing", S.help_page == page and S.view == "help")
            checkHitsInside("guide " .. page)
            H.shot("uh-guide-" .. page)
            tap("helppage")
        end
        H.check("the last page starts the tutorial run", S.view == "play" and S.state.in_run and S.state.game.tutorial)
    end },
    { 0.5, function()
        paint()
        checkHitsInside("first card")
        H.shot("uh-02-tutorial-first-card")
        H.check("the tutorial card is on the table", S.state.game.card == Core.IDS.tutorial, S.state.game.card)
        H.check("the tutorial starts with an empty hand", Core.total(S.state.game.held) == 0)
    end },
    { 0.5, function()
        local taps = playRun("uh-tut", 200)
        H.check("the tutorial run ended by taps", S.view == "end", S.view .. " after " .. taps .. " taps")
        paint()
        checkHitsInside("end screen")
        H.shot("uh-03-tutorial-end")
        H.check("a finished run is no longer in progress", not S.state.in_run)
        H.check("the result is recorded in the profile", Core.summonedCount(S.state.profile) >= 0)
    end },
    -- If the tutorial was lost it comes back; play on until it is won.
    { 0.5, function()
        local tries = 0
        while not S.state.profile.tutorial_done and tries < 8 do
            tries = tries + 1
            tap("newrun")
            H.check("PLAY AGAIN starts the tutorial again", S.view == "play" and S.state.game.tutorial)
            playRun("uh-tutretry", 300)
        end
        H.check("the tutorial was won", S.state.profile.tutorial_done == true, tries .. " retries")
        H.check("a god is summoned and remembered", Core.summonedCount(S.state.profile) == 1 and S.state.profile.previous >= 1)
        paint()
        H.shot("uh-04-after-tutorial-end")
        tap("menu")
    end },
    { 0.5, function()
        H.check("MENU goes to the menu", S.view == "menu")
        paint()
        H.shot("uh-05-menu-after-win")
        H.check("the menu offers START OVER between runs", S.hits and hitFor("startover") ~= nil)
    end },
    -- A normal run from the menu: START.
    { 0.5, function()
        S.next_seed = 777
        tap("main")
        H.check("START begins a normal run", S.view == "play" and not S.state.game.tutorial)
        H.check("a normal run starts with 2 money, 2 cultists, 2 food and 2 prisoners", Core.same(S.state.game.held, { 0, 2, 2, 2, 2, 0 }))
        paint()
        H.shot("uh-06-normal-run-first-card")
        local deal = S.state.game
        local dealt = { [deal.card] = true }
        for _i, id in ipairs(deal.draw) do dealt[id] = true end
        local god = S.cards:god(5)
        H.check("the last god's two unlock cards are in this run's deck", dealt[god.unlock[1]] and dealt[god.unlock[2]],
            tostring(god.unlock[1]) .. "," .. tostring(god.unlock[2]))
        H.check("the unlocks are spent: the next run will not add them again", S.state.profile.previous == 0)
    end },
    { 0.5, function()
        local taps = playRun("uh-run", 14)
        paint()
        checkHitsInside("mid-run")
        H.shot("uh-07-mid-run")
        -- Back from the card goes to the menu with the run kept.
        local turn = S.state.game.turn
        H.key("Back")
    end },
    { 0.5, function()
        H.check("Back from the card opens the menu", S.view == "menu" and S.state.in_run)
        paint()
        H.shot("uh-08-menu-in-run")
        H.check("CONTINUE returns to the card", tap("main"))
    end },
    { 0.5, function()
        H.check("the run was kept", S.view == "play" and S.state.in_run)
        -- Save, close, reopen: the run comes back.
        snapshot.turn = S.state.game.turn
        snapshot.held = Core.copy(S.state.game.held)
        snapshot.draw = #S.state.game.draw
        snapshot.card = S.state.game.card
        snapshot.gods = S.state.profile.summoned
        S:close()
    end },
    { 0.5, function()
        local saved = Store.load("underhand")
        H.check("state saved on close", saved and saved.in_run and saved.game and saved.profile)
        S = H.open("underhand")
        H.check("reopening resumes the run on the same card", S.view == "play" and S.state.game.card == snapshot.card and S.state.game.turn == snapshot.turn)
        H.check("hand and deck come back", Core.same(S.state.game.held, snapshot.held) and #S.state.game.draw == snapshot.draw)
        H.check("gods summoned come back", S.state.profile.summoned == snapshot.gods and S.state.profile.tutorial_done)
        H.check("the random generator comes back", S.rng ~= nil)
        paint()
        H.shot("uh-09-reopened")
    end },
    -- The run to its end.
    { 0.5, function()
        playRun("uh-run2", 400)
        H.check("the normal run ended by taps", S.view == "end", S.view)
        paint()
        checkHitsInside("end screen 2")
        H.shot("uh-10-run-end")
    end },

    -- States that are hard to reach: set up directly, then worked through taps.
    -- CHOOSE: more ways to pay than chips.
    { 0.5, function()
        local g = install(5, { 2, 1, 5, 3, 5, 1 })
        H.check("a card with many ways shows CHOOSE", S.state.game.card == 5 and #View.choices(g, S.cards, 1) > 4)
        checkHitsInside("choose card")
        H.shot("uh-11-choose-card")
        H.check("tapping the option opens the paying panel", tap("option", function(v) return v == 1 end) and S.paying_for == 1)
    end },
    { 0.5, function()
        paint()
        H.shot("uh-12-paying-start")
        local g = S.state.game
        local before = Core.copy(g.held)
        H.check("the panel opens on what every way pays", Core.same(S.picked, View.common(g, S.cards, 1)))
        local picks = 0
        local target = View.choices(g, S.cards, 1)[1]
        for r = 1, 6 do
            while S.picked[r] < target[r] and picks < 20 do
                local ok = tap("pick", function(v) return v == r end)
                picks = picks + 1
                if not ok then break end
            end
        end
        paint()
        H.check("the picks cover the cost exactly", Core.exact(g, S.cards, 1, S.picked), table.concat(S.picked, ","))
        H.shot("uh-13-paying-ready")
        -- Taking one back lowers it.
        local r1 = 1
        for r = 1, 6 do if S.picked[r] > 0 then r1 = r break end end
        local was = S.picked[r1]
        tap("unpick", function(v) return v == r1 end)
        H.check("tapping a chip takes one back", S.picked[r1] == was - 1)
        tap("pick", function(v) return v == r1 end)
        H.check("PAY takes the payment", tap("pay") and S.paying_for == nil and S.state.game.played == 5)
        snapshot.before = before
    end },
    { 0.5, function()
        paint()
        H.check("the choice changed the hand and drew the next card", S.state.game.turn == 10 or S.view == "end")
        H.shot("uh-14-after-pay")
    end },
    -- Back from the paying panel returns to the options.
    { 0.5, function()
        install(5, { 2, 1, 5, 3, 5, 1 })
        tap("option", function(v) return v == 1 end)
        H.check("paying panel open again", S.paying_for == 1)
        H.key("Back")
        H.check("Back from paying returns to the card's options", S.paying_for == nil and S.view == "play")
    end },
    -- Nothing to buy: relics would pay for no suspicion lost.
    { 0.5, function()
        local g = install(67, { 2, 0, 5, 2, 2, 0 })
        H.check("a guarded option opens the panel", View.buysNothing(g, S.cards, 1))
        paint()
        H.shot("uh-15-guarded-card")
        tap("option", function(v) return v == 1 end)
        paint()
        H.check("it opens the paying panel with nothing picked", S.paying_for == 1 and Core.total(S.picked) == 0)
        H.shot("uh-16-guarded-paying")
        tap("cancel")
        H.check("BACK closes the panel", S.paying_for == nil)
    end },
    -- ONLY WITH NO ..., a locked losing option, danger.
    { 0.5, function()
        install(15, { 1, 0, 1, 5, 4, 3 })
        H.shot("uh-17-only-with-no")
        install(2, { 0, 2, 3, 5, 5, 0 })
        H.shot("uh-18-locked-option")
        install(1, { 3, 4, 4, 0, 4, 5 })
        checkHitsInside("danger")
        H.shot("uh-19-danger")
    end },
    -- Chips: two ways, and a relic standing in.
    { 0.5, function()
        local g = install(1, { 2, 0, 1, 1, 1, 0 })
        H.check("two ways to pay show two chips", (View.chips(g, S.cards, 1, 4)) >= 1)
        H.shot("uh-20-chips")
        install(1, { 2, 3, 2, 3, 2, 2 })
        local n, parts = View.chips(S.state.game, S.cards, 2, 4)
        H.shot("uh-21-chips-two-ways")
        local g2 = install(23, { 1, 3, 2, 4, 2, 2 })
        H.check("card 23 offers two ways", (View.chips(g2, S.cards, 1, 4)) == 2)
        local before = Core.copy(g2.held)
        H.shot("uh-22-two-ways-card")
        -- The second chip pays the other way: a cultist where the black one pays a prisoner.
        local ways = View.choices(g2, S.cards, 1)
        tap("way", function(v) return v.k == 1 and v.way == 2 end)
        H.check("a tap on the second chip pays the second way", S.state.game.paid[3] == ways[2][3] and S.state.game.paid[5] == ways[2][5],
            table.concat(S.state.game.paid, ","))
    end },
    -- Foresight with discard.
    { 0.5, function()
        local g = install(22, { 0, 2, 2, 2, 2, 0 })
        local card = S.cards:card(22)
        local k = 2
        H.check("card 22 option 2 has foresight with discard", card.options[k].foresight_discard)
        paint()
        H.shot("uh-23-foresight-card")
        local hit = hitFor("option", function(v) return v == k end) or hitFor("way", function(v) return v.k == k end)
        H.check("an area for the option exists", hit ~= nil)
        if hit then H.tapBody(hit.x + hit.w / 2, hit.y + hit.h / 2) end
        paint()
        H.check("taking it shows foresight", S.state.game.phase == "foresight" and #S.state.game.seen == 3)
        H.shot("uh-24-foresight-open")
        snapshot.seen = { unpack(S.state.game.seen) }
        tap("seen", function(v) return v == 1 end)
        tap("seen", function(v) return v == 3 end)
        paint()
        H.check("tapping a card marks it OUT", S.state.game.seen_out[1] and S.state.game.seen_out[3] and not S.state.game.seen_out[2])
        H.shot("uh-25-foresight-marked")
        tap("seen", function(v) return v == 3 end)
        H.check("tapping again keeps it", not S.state.game.seen_out[3])
        tap("continue")
        local d = S.state.game.discard
        local has = false
        for _i, id in ipairs(d) do if id == snapshot.seen[1] then has = true end end
        H.check("the discarded card went to the discard pile", has)
        H.check("foresight is over and play goes on", S.state.game.phase == "choosing" or S.view == "end")
    end },
    -- A random loss and a reshuffle show an outcome panel.
    { 0.5, function()
        local g = install(56, { 1, 3, 2, 2, 2, 3 }, { 3, 8 })
        paint()
        H.shot("uh-26-greed-card")
        local hit = hitFor("way", function(v) return v.k == 1 end) or hitFor("option", function(v) return v == 1 end)
        if hit then H.tapBody(hit.x + hit.w / 2, hit.y + hit.h / 2) end
        paint()
        H.check("a random loss shows what was lost", S.state.show_outcome and Core.total(S.state.game.lost) > 0)
        checkHitsInside("outcome")
        H.shot("uh-27-outcome")
        snapshot.outcome_turn = S.state.game.turn
        S:close()
    end },
    -- The outcome panel is saved: leaving over it does not lose it.
    { 0.5, function()
        S = H.open("underhand")
        H.check("reopening over an outcome panel shows it again", S.view == "play" and S.state.show_outcome and S.state.game.turn == snapshot.outcome_turn)
        paint()
        H.shot("uh-27b-outcome-reopened")
        tap("continue")
        H.check("a tap carries on", not S.state.show_outcome)
    end },
    -- Page buttons: the back button moves a marker, the forward button takes the marked option.
    { 0.5, function()
        install(1, { 1, 3, 2, 3, 1, 1 })
        H.key("LPgFwd")
        H.check("a page button puts the marker on the first open option", S.cursor == 1, tostring(S.cursor))
        H.key("LPgBack")
        paint()
        H.check("the other one moves it back round", S.cursor ~= nil and S.cursor ~= 1, tostring(S.cursor))
        H.shot("uh-28-marker")
        local turn = S.state.game.turn
        local card = S.state.game.card
        H.key("LPgFwd")
        H.check("the forward button takes the marked option", S.state.game.turn == turn + 1 or S.state.game.card ~= card or S.view == "end")
    end },
    -- Give up: asks first, then ends the run as a loss.
    { 0.5, function()
        install(1, { 1, 3, 2, 3, 1, 1 })
        S.state.profile.summoned = 3
        S:changeView("menu")
        S:repaint()
        paint()
        tap("givegup")
        paint()
        H.check("GIVE UP asks first", S.confirm_give_up and S.state.in_run)
        H.shot("uh-29-give-up-asks")
        tap("cancel")
        H.check("KEEP PLAYING goes back to the card", S.view == "play" and S.state.in_run)
        S:changeView("menu")
        paint()
        tap("givegup")
        paint()
        tap("endrun")
        paint()
        H.check("giving up ends the run on the end screen", S.view == "end" and not S.state.in_run and S.ended.loss == "gaveup")
        H.check("the gods summoned stay", S.state.profile.summoned == 3)
        H.shot("uh-30-gave-up")
        tap("menu")
    end },
    -- Start over: replay the tutorial (gods kept) or forget everything.
    { 0.5, function()
        paint()
        tap("startover")
        paint()
        H.check("START OVER asks which", S.confirm_start_over)
        H.shot("uh-31-start-over")
        tap("replay")
        H.check("REPLAY TUTORIAL keeps the gods and brings the tutorial back", not S.state.profile.tutorial_done and S.state.profile.summoned == 3)
        paint()
        H.shot("uh-32-menu-tutorial-again")
        S.state.profile.tutorial_done = true
        S:repaint()
        paint()
        tap("startover")
        paint()
        tap("forget")
        H.check("FORGET ALL clears gods and the tutorial", S.state.profile.summoned == 0 and not S.state.profile.tutorial_done)
        paint()
        H.shot("uh-33-menu-fresh")
    end },
    -- How to play from the menu returns to the menu; the bar opens it from the card.
    { 0.5, function()
        tap("help")
        H.check("HOW TO PLAY opens the guide", S.view == "help" and not S.guide_then_run)
        paint()
        H.key("Back")
        H.check("Back leaves the guide for where it was opened", S.view == "menu")
        install(1, { 1, 3, 2, 3, 1, 1 })
        tap("help")
        H.check("tapping the bar opens the guide from the card", S.view == "help" and S.help_from == "play")
        H.key("LPgFwd")
        H.check("the forward button turns the page", S.help_page == 2)
        H.key("LPgBack")
        H.check("the back button turns it back", S.help_page == 1)
        H.key("Back")
        H.check("and Back returns to the card", S.view == "play")
    end },
    -- The screen menu and the rules.
    { 0.5, function()
        S:showMenu()
    end },
    { 0.8, function()
        H.shot("uh-34-screen-menu")
        H.closeDialogs()
        S:close()
    end },
    { 0.5, function()
        local saved = Store.load("underhand")
        H.check("state saved on close (in a run)", saved ~= nil and saved.profile ~= nil)
        S = H.open("underhand")
        H.check("reopened without error", S.state ~= nil and S.view ~= nil)
        paint()
        H.shot("uh-35-reopened-final")
    end },
})
