-- UI test for Insider in headless KOReader.
--   KO_DISPLAY=:113 tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/insider_ui_test.lua <shots dir> 300
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local Core = require("shelf/items/insider/core")
local Kit = require("shelf/items/insider/kit")
local Store = require("shelf/lib/store")

Store.clear("insider")
local S
local fake = 1000000

local function tapTag(tag)
    local x, y = Kit.find(S, tag)
    if not x then
        H.check("target '" .. tag .. "' exists on " .. tostring(S.view), false)
        return false
    end
    H.tapBody(x, y)
    require("ui/uimanager"):forceRePaint()   -- targets are registered while painting
    return true
end

H.run({
    { 0.5, function()
        local shelf = H.shelf()
        local games = shelf:items("games")
        local found = false
        for _i, g in ipairs(games) do if g.id == "insider" then found = true end end
        H.check("Insider is listed under Games", found)
        S = H.open("insider")
        H.check("screen opened", S and S.item_id == "insider")
        H.check("starts on the menu with 5 players", S.view == "menu" and S.players == 5)
        S.clock = function() return fake end
    end },
    { 0.6, function()
        H.shot("in-01-menu-start")
        tapTag("more"); tapTag("more"); tapTag("more")
        H.check("player count tops out at 8", S.players == 8, S.players)
        H.check("the + button is disabled at 8", Kit.find(S, "more") == nil)
        for _i = 1, 4 do tapTag("less") end
        H.check("player count bottoms out at 4", S.players == 4, S.players)
        H.check("the - button is disabled at 4", Kit.find(S, "less") == nil)
        tapTag("more")
        H.check("steppers land on 5", S.players == 5, S.players)
        tapTag("deal")
        H.check("DEAL goes to the pass screen", S.view == "pass" and S.seat == 0)
        H.check("a round was dealt for 5 players", S.round:players() == 5)
        H.check("a word was dealt and marked", S.deck:remaining() == Core.WORD_COUNT - 1)
    end },
    { 0.6, function()
        H.shot("in-02-pass-hidden")
        H.check("role is hidden before the tap", S.revealed == false)
        tapTag("reveal")
        H.check("tap reveals the role", S.revealed == true)
        local shot = {}
        local roles = {}
        local seat0 = S.seat
        while S.view == "pass" do
            local role = S.round:roleOf(S.seat)
            roles[#roles + 1] = role
            if not shot[role] then
                shot[role] = true
                H.shot("in-03-card-" .. role)
            end
            tapTag("pass")
            if S.view == "pass" then
                H.check("passing hides the card for the next player", S.revealed == false)
                tapTag("reveal")
            end
        end
        local masters, insiders = 0, 0
        for _i, r in ipairs(roles) do
            if r == Core.MASTER then masters = masters + 1 elseif r == Core.INSIDER then insiders = insiders + 1 end
        end
        H.check("all 5 players saw a card", #roles == 5, #roles)
        H.check("one Master and at most one Insider were dealt", masters == 1 and insiders <= 1)
        H.check("after the last player the clock starts", S.view == "questions", S.view)
    end },
    { 0.8, function()
        H.shot("in-06-questions-start")
        H.check("clock shows 5:00 at the start", S:secondsLeft() == 300)
        H.check("clock region registered for fast repaints", S.clock_box ~= nil and S.clock_box.w > 0)
        fake = fake + 125
        H.check("two minutes in leaves 175 s", S:secondsLeft() == 175, S:secondsLeft())
    end },
    { 1.6, function()
        -- A tick has run by now and repainted the clock region.
        H.check("clock tick moved on the schedule", S.last_tick == Core.clockTick(175), S.last_tick)
        H.shot("in-07-questions-midway")
        tapTag("found")
        H.check("We said the word opens the vote", S.view == "vote")
        H.check("confirm is disabled before a choice", S.chosen == nil)
        H.check("confirm has no tap target before a choice", Kit.find(S, "confirm") == nil)
    end },
    { 0.6, function()
        H.shot("in-08-vote-empty")
        local master = S.round:masterSeat()
        local ins = S.round:insiderSeat()
        S.__insider = ins
        H.check("the Master cannot be chosen", not Kit.find(S, "seat" .. master))
        local pick = ins ~= Core.NO_INSIDER and ins or "nobody"
        if pick == "nobody" then tapTag("nobody") else tapTag("seat" .. pick) end
        H.check("a seat is chosen", S.chosen == (ins ~= Core.NO_INSIDER and ins or Core.NO_INSIDER), tostring(S.chosen))
    end },
    { 0.6, function()
        H.shot("in-09-vote-chosen")
        tapTag("confirm")
        H.check("naming the right answer wins", S.view == "reveal" and S.outcome == Core.WON, tostring(S.outcome))
        H.check("record counts the round", S.record.rounds == 1 and S.record.won == 1)
    end },
    { 0.8, function()
        H.shot("in-10-reveal-won")
        tapTag("again")
        H.check("DEAL AGAIN deals a new round", S.view == "pass" and S.seat == 0 and S.deck:remaining() == Core.WORD_COUNT - 2)
        -- Quick pass-around with the page buttons.
        for _i = 1, 5 do H.key("LPgFwd"); H.key("LPgFwd") end
        H.check("page buttons walk the pass-around to the clock", S.view == "questions", S.view)
        fake = fake + 301
    end },
    { 1.8, function()
        H.check("running out of time ends the round", S.view == "reveal" and S.outcome == Core.OUT_OF_TIME, S.view .. "/" .. tostring(S.outcome))
        H.check("record counts the time-out", S.record.out_of_time == 1 and S.record.rounds == 2)
        H.shot("in-11-reveal-time-up")
        tapTag("again")
        for _i = 1, 5 do H.key("LPgFwd"); H.key("LPgFwd") end
        H.check("third round reaches the clock", S.view == "questions")
        H.key("LPgFwd")
        require("ui/uimanager"):forceRePaint()
        H.check("page button opens the vote", S.view == "vote")
        -- Deliberately wrong: accuse the wrong seat (or say nobody when someone was there).
        local ins = S.round:insiderSeat()
        if ins == Core.NO_INSIDER then
            local wrong = S.round:masterSeat() == 0 and 1 or 0
            tapTag("seat" .. wrong)
        else
            tapTag("nobody")
        end
        tapTag("confirm")
        H.check("a wrong vote loses", S.view == "reveal" and S.outcome == Core.LOST, tostring(S.outcome))
        H.check("record: 3 rounds, 1 won, 1 lost, 1 out of time", S.record.rounds == 3 and S.record.won == 1 and S.record.lost == 1 and S.record.out_of_time == 1)
        H.shot("in-12-reveal-lost")
        tapTag("menu")
    end },
    { 0.8, function()
        H.check("back on the menu", S.view == "menu")
        H.shot("in-13-menu-with-record")
        tapTag("how")
        H.check("HOW TO PLAY opens the tutorial", S.view == "rules" and S.tutorial_page == 1)
    end },
    { 0.6, function()
        H.shot("in-14-tutorial-1")
        H.tapBody(500, 500)
        H.tapBody(500, 500)
        H.check("taps turn the tutorial pages", S.tutorial_page == 3, S.tutorial_page)
        H.shot("in-15-tutorial-3")
        H.tapBody(500, 500)
        H.tapBody(500, 500)
        H.check("tutorial reached the last page", S.tutorial_page == 5, S.tutorial_page)
    end },
    { 0.6, function()
        H.shot("in-16-tutorial-5")
        H.tapBody(500, 500)
        H.check("finishing the tutorial returns to the menu", S.view == "menu")
        S:showMenu()
    end },
    { 0.8, function()
        H.shot("in-17-menu-dialog")
        H.closeDialogs()
        S:showRules()
    end },
    { 0.8, function()
        H.shot("in-18-rules-text")
        H.closeDialogs()
        S.players = 7
        S:close()
    end },
    { 0.6, function()
        local saved = Store.load("insider")
        H.check("state saved on close", saved ~= nil and saved.players == 7 and saved.record.rounds == 3)
        S = H.open("insider")
        S.clock = function() return fake end
        H.check("reopened: player count restored", S.players == 7, S.players)
        H.check("reopened: record restored", S.record.rounds == 3 and S.record.won == 1 and S.record.out_of_time == 1)
        H.check("reopened: word deck restored (3 words used)", S.deck:remaining() == Core.WORD_COUNT - 3, S.deck:remaining())
        H.shot("in-19-reopened")
    end },
})
