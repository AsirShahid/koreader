-- UI test for Forehead in headless KOReader.
--   KO_DISPLAY=:113 tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/forehead_ui_test.lua <shots dir> 300
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local Core = require("shelf/items/forehead/core")
local Data = require("shelf/items/forehead/data")
local Kit = require("shelf/items/forehead/kit")
local Store = require("shelf/lib/store")

Store.clear("forehead")
local S
local fake = 5000

local function repaint() require("ui/uimanager"):forceRePaint() end

local function tapTag(tag)
    local x, y = Kit.find(S, tag)
    if not x then
        H.check("target '" .. tag .. "' exists on " .. tostring(S.view), false)
        return false
    end
    H.tapBody(x, y)
    repaint()
    return true
end

H.run({
    { 0.5, function()
        local found = false
        for _i, g in ipairs(H.shelf():items("games")) do if g.id == "forehead" then found = true end end
        H.check("Forehead is listed under Games", found)
        S = H.open("forehead")
        S.now = function() return fake end
        H.check("opens on the menu", S.view == "menu")
        H.check("fresh record is empty", S.record.rounds == 0 and S.category == 0 and S.round_seconds == 60)
    end },
    { 0.6, function()
        H.shot("fh-01-menu-start")
        tapTag("category")
        H.check("CATEGORY row opens the picker", S.view == "picker" and S.picker_page == 1)
    end },
    { 0.6, function()
        H.shot("fh-02-picker-page1")
        tapTag("pip2")
        H.check("page pip turns to page 2", S.picker_page == 2)
        H.key("LPgBack")
        repaint()
        H.check("back page button returns to page 1", S.picker_page == 1)
        H.key("LPgFwd")
        repaint()
        H.check("forward page button goes to page 2", S.picker_page == 2)
    end },
    { 0.6, function()
        H.shot("fh-03-picker-page2")
        tapTag("cat10")
        H.check("tapping a category selects it and returns to the menu", S.view == "menu" and S.category == 10, tostring(S.category))
    end },
    { 0.6, function()
        H.shot("fh-04-menu-places")
        tapTag("settings")
        H.check("SETTINGS opens", S.view == "settings")
        tapTag("length")
        H.check("tap cycles the round to 90", S.round_seconds == 90, S.round_seconds)
        tapTag("length"); tapTag("length")
        H.check("cycling wraps 120 then 30", S.round_seconds == 30, S.round_seconds)
        H.shot("fh-05-settings")
        tapTag("reset")
        H.check("first tap on reset only arms it", S.confirming_reset == true and S.record.rounds == 0 and S.category == 10)
        H.shot("fh-06-settings-armed")
        tapTag("reset")
        H.check("second tap wipes everything", S.category == 0 and S.round_seconds == 60 and not S.deck:anySeen())
        H.check("reset leaves nothing to clear", S:anythingToClear() == false and Kit.find(S, "reset") == nil)
        H.shot("fh-07-settings-clear")
        S:onShelfClose()
        repaint()
        H.check("back leaves settings for the menu", S.view == "menu")
        tapTag("howto")
        H.check("HOW TO PLAY opens", S.view == "howto")
    end },
    { 0.6, function()
        H.shot("fh-08-howto-1")
        H.tapBody(500, 500)
        H.check("tap turns the how-to page", S.howto_page == 2)
        H.shot("fh-09-howto-2")
        H.tapBody(500, 500)
        H.shot("fh-10-howto-3")
        H.check("third page reached", S.howto_page == 3)
        H.tapBody(500, 500)
        H.check("finishing returns to the menu", S.view == "menu")
        -- Pick a short category with a long entry for the word test later.
        S.category = 14   -- STORYBOOK
        repaint()
        tapTag("play")
        H.check("the play card opens the ready card", S.view == "ready")
    end },
    { 0.6, function()
        H.shot("fh-11-ready")
        tapTag("start")
        H.check("tapping the ready card starts the round", S.view == "play" and S.round:live())
        H.check("a card is on screen", S.round:cardText() ~= "")
        local info = Core.category(14)
        local e = S.round:cardEntry()
        H.check("card comes from the chosen category", e >= info.first and e < info.first + info.count)
    end },
    { 0.8, function()
        H.shot("fh-12-play-first-card")
        local before = S.round:cardText()
        tapTag("got")
        H.check("bottom half is GOT IT", S.round:score() == 1 and S.round:cards() == 1 and S.round:markAt(0) == Core.GOT)
        H.check("a new card was dealt", S.round:cardText() ~= before)
        tapTag("pass")
        H.check("top half is PASS", S.round:score() == 1 and S.round:cards() == 2 and S.round:markAt(1) == Core.MISSED)
        H.key("LPgFwd")
        H.check("forward page button is GOT IT", S.round:score() == 2 and S.round:cards() == 3)
        H.key("LPgBack")
        H.check("back page button is PASS", S.round:score() == 2 and S.round:cards() == 4 and S.round:markAt(3) == Core.MISSED)
        -- A long title on the card, to check the font ladder.
        for i, e in ipairs(Data.entries) do
            if e == "LITTLE RED RIDING HOOD" then S.round.current = i - 1 end
        end
        S:refreshBody()
        repaint()
        H.shot("fh-13-play-long-title")
        local lay = S:layOutCard("LITTLE RED RIDING HOOD", S.bw - 2 * 40, S.bh - 2 * 300)
        H.check("a 22 letter title wraps onto at most 3 lines", #lay.lines >= 1 and #lay.lines <= 3, #lay.lines)
        local short = S:layOutCard("BAT", S.bw - 2 * 40, S.bh - 2 * 300)
        H.check("a short word gets a much bigger size than a long one", short.size > lay.size, short.size .. " vs " .. lay.size)
    end },
    { 0.4, function()
        -- Half the round gone: the bar loses segments, the clock region repaints.
        fake = fake + 31
        H.check("31 seconds in leaves 29", S:secondsLeft() == 29, S:secondsLeft())
    end },
    { 1.6, function()
        H.check("a tick moved the bar", S.last_tick == Core.barSegments(29, 60), S.last_tick)
        H.check("clock region is registered", S.clock_box ~= nil and S.clock_box.h > 0)
        H.shot("fh-14-play-half-time")
        fake = fake + 40
    end },
    { 1.8, function()
        H.check("the clock running out ends the round", S.view == "result", S.view)
        H.check("the round counted in the record", S.record.rounds == 1 and S.record.words == 2 and S.record.best == 2, S.record.words)
        H.check("the card in hand was recorded unanswered", S.round:markAt(S.round:cards() - 1) == Core.UNANSWERED)
        H.shot("fh-15-result")
        tapTag("again")
        H.check("a tap right after the buzzer is ignored", S.view == "result")
        fake = fake + 2
        tapTag("again")
        H.check("later the same button works", S.view == "ready")
    end },
    { 0.6, function()
        -- A long round: 26 cards, so the results need two pages.
        tapTag("start")
        for i = 1, 25 do
            if i % 4 == 0 then S:answer(false) else S:answer(true) end
        end
        fake = fake + 100
    end },
    { 1.8, function()
        H.check("long round ended on the clock", S.view == "result", S.view)
        H.check("26 cards recorded", S.round:cards() == 26, S.round:cards())
        H.check("results need two pages", S:resultPages() == 2)
        H.shot("fh-16-result-long-p1")
        fake = fake + 2
        H.key("LPgFwd")
        repaint()
        H.check("forward page button shows results page 2", S.result_page == 2)
        H.shot("fh-17-result-long-p2")
        tapTag("pip1")
        H.check("pip returns to page 1", S.result_page == 1)
        tapTag("done")
        H.check("DONE returns to the menu", S.view == "menu")
        H.shot("fh-18-menu-with-record")
        S:showMenu()
    end },
    { 0.8, function()
        H.shot("fh-19-menu-dialog")
        H.closeDialogs()
        S:showRules()
    end },
    { 0.8, function()
        H.shot("fh-20-rules")
        H.closeDialogs()
        local best, rounds = S.record:bestIn(14), S.record.rounds
        H.check("record has 2 rounds and a best for STORYBOOK", rounds == 2 and best >= 2, rounds .. "/" .. best)
        S.round_seconds = 90
        S:close()
    end },
    { 0.6, function()
        local saved = Store.load("forehead")
        H.check("state saved on close", saved ~= nil and saved.record.rounds == 2 and saved.round_seconds == 90)
        S = H.open("forehead")
        S.now = function() return fake end
        H.check("reopened: round length restored", S.round_seconds == 90)
        H.check("reopened: category restored", S.category == 14)
        H.check("reopened: record restored", S.record.rounds == 2 and S.record:everPlayed(14))
        H.check("reopened: words dealt are remembered", S.deck:remainingIn(14) < Core.category(14).count, S.deck:remainingIn(14))
        H.shot("fh-21-reopened")
    end },
})
