-- UI test for Hearts in headless KOReader.
--   KO_DISPLAY=:105 tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/hearts_ui_test.lua <shots dir> 300
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local Core = require("shelf/items/hearts/core")
local Store = require("shelf/lib/store")

Store.clear("hearts")
local S_
local SOUTH = Core.SOUTH

local function handCenter(i)
    local w, h = S_:bodySize()
    local L = S_:layout(w, h)
    local r = S_:handRects(L, w, #S_.game.hands[SOUTH])[i]
    return r.x + r.w / 2, r.y + r.h / 2
end

local function tapCard(i)
    local x, y = handCenter(i)
    H.tapBody(x, y)
end

local function button(key)
    local w, h = S_:bodySize()
    local r = S_:menuRects(w, h)[key]
    H.tapBody(r.x + r.w / 2, r.y + r.h / 2)
end

local function firstLegalIndex(g)
    for i, c in ipairs(g.hands[SOUTH]) do
        if Core.isLegalPlay(g, SOUTH, c) then return i end
    end
end

local function firstIllegalIndex(g)
    for i, c in ipairs(g.hands[SOUTH]) do
        if g.turn == SOUTH and not Core.isLegalPlay(g, SOUTH, c) then return i end
    end
end

--- Drives the table synchronously: bots through advance(), the human by tapping the first legal card.
-- Stops at a hand or game end, or when `stop(g)` says so. Returns the number of human taps.
local function drive(stop, max_steps)
    local taps = 0
    for _step = 1, max_steps or 3000 do
        local g = S_.game
        if stop and stop(g) then return taps end
        if g.phase == Core.HAND_OVER or g.phase == Core.GAME_OVER then return taps end
        if g.phase == Core.PASSING then
            for i = 1, 3 do tapCard(i) end
            S_:confirmPass()
            S_:advance()
        elseif g.phase == Core.PLAYING and g.turn == SOUTH then
            tapCard(firstLegalIndex(g))
            taps = taps + 1
        else
            S_:advance()
        end
    end
    return taps
end

local saved_hand, saved_trick_number

H.run({
    { 0.5, function()
        local shelf = H.shelf()
        local found
        for _i, it in ipairs(shelf:items("games")) do if it.id == "hearts" then found = it end end
        H.check("Hearts is listed under Games", found ~= nil)
        shelf:showFolder("games")
    end },
    { 1, function()
        H.closeDialogs()
        S_ = H.open("hearts")
        H.check("screen opened", S_ and S_.item_id == "hearts" and not S_.setup_error, S_ and S_.setup_error)
        H.check("starts on the menu with no game", S_.view == "menu" and not S_.has_game)
        S_.pace = 0.04
        H.shot("hearts-01-menu-fresh")
        button("howto")
        H.check("How to play opens the rules pages", S_.view == "howto" and S_.howto_page == 1)
    end },
    { 0.6, function()
        H.shot("hearts-02-howto-1")
        button("next"); button("next")
        H.check("Next turns the page", S_.howto_page == 3)
        S_:refreshBody()
    end },
    { 0.6, function()
        H.shot("hearts-03-howto-3")
        button("next")
        button("next")
        H.check("Got it returns to the menu", S_.view == "menu")
        local before = S_.skill
        button("skill")
        H.check("opponent level toggles", S_.skill ~= before)
        button("skill")
        H.check("and toggles back to Sharp", S_.skill == before and before == "sharp")
        S_.next_seed = 7
        button("new")
        H.check("Deal starts a game on the board", S_.view == "board" and S_.game and S_.has_game)
        H.check("first hand is a pass-left hand", Core.passDirection(S_.game) == Core.LEFT and S_.game.phase == Core.PASSING)
        H.check("south holds thirteen cards", #S_.game.hands[SOUTH] == 13)
    end },
    { 0.8, function()
        H.shot("hearts-04-pass-start")
        tapCard(1); tapCard(5); tapCard(9)
        H.check("three cards picked for the pass", S_:pickedCount() == 3)
        tapCard(5)
        H.check("tapping a picked card puts it back", S_:pickedCount() == 2)
        tapCard(12)
        tapCard(13)
        H.check("a fourth pick replaces the first", S_:pickedCount() == 3 and not S_.picked[1])
        S_:refreshBody()
    end },
    { 0.8, function()
        H.shot("hearts-05-pass-picked")
        local picked = {}
        for i = 1, 13 do if S_.picked[i] then picked[#picked + 1] = S_.game.hands[SOUTH][i] end end
        S_.sent = picked
        H.press("Pass")
    end },
    { 0.6, function()
        if S_.game.phase == Core.PASSING then return "wait" end
        H.check("after the pass the hand is thirteen cards and playing", S_.game.phase == Core.PLAYING and #S_.game.hands[SOUTH] == 13)
        local gone = true
        for _i, c in ipairs(S_.sent) do gone = gone and not Core.handHas(S_.game.hands[SOUTH], c) end
        H.check("the three passed cards left south's hand", gone)
        H.check("south received three cards from east (pass left)", S_.game.received_count[SOUTH] == 3)
        H.shot("hearts-06-first-trick")
    end },
    { 0.5, function()
        -- Wait for the human's turn, then probe an illegal tap.
        if not (S_.game.phase == Core.PLAYING and S_.game.turn == SOUTH) then return "wait" end
        local bad = firstIllegalIndex(S_.game)
        H.check("an illegal card exists to probe", bad ~= nil)
        local n = #S_.game.hands[SOUTH]
        tapCard(bad)
        H.check("tapping an illegal card does not play it", #S_.game.hands[SOUTH] == n and S_.note ~= nil, S_.note)
        S_:refreshBody()
    end },
    { 0.7, function()
        H.shot("hearts-07-refusal")
        local n = #S_.game.hands[SOUTH]
        tapCard(firstLegalIndex(S_.game))
        H.check("tapping a legal card plays it", #S_.game.hands[SOUTH] == n - 1)
    end },
    { 0.6, function()
        -- Let the real timers play a few tricks (bots on a beat, trick held then swept).
        local g = S_.game
        if g.trick_number < 3 then
            if g.phase == Core.PLAYING and g.turn == SOUTH then tapCard(firstLegalIndex(g)) end
            return "wait"
        end
        H.check("timers played tricks one beat at a time", g.trick_number >= 3)
        H.shot("hearts-08-mid-hand")
    end },
    { 0.5, function()
        -- Close mid-hand and reopen: the game comes back exactly.
        local g = S_.game
        if g.phase ~= Core.PLAYING or g.turn ~= SOUTH then return "wait" end
        saved_hand = table.concat(g.hands[SOUTH], ",")
        saved_trick_number = g.trick_number
        S_:close()
    end },
    { 0.6, function()
        local saved = Store.load("hearts")
        H.check("game saved on close", saved and saved.game and saved.game.hands ~= nil)
        S_ = H.open("hearts")
        S_.pace = 0.04
        H.check("reopens on the menu offering the game in play", S_.view == "menu" and S_.has_game)
        H.shot("hearts-09-reopened-menu")
        button("resume")
        H.check("Pick it up returns to the board", S_.view == "board")
        H.check("south's hand came back exactly", table.concat(S_.game.hands[SOUTH], ",") == saved_hand)
        H.check("trick number came back", S_.game.trick_number == saved_trick_number)
        H.check("consistent after restore", Core.isConsistent(S_.game))
    end },
    { 0.5, function()
        -- Play the hand out: stop at a finished trick to see it on the table.
        S_.pace = 100                       -- freeze the table's own timers while we look
        if S_.timer then S_:cancel(S_.timer); S_.timer = nil end
        drive(function(g) return g.phase == Core.TRICK_TAKEN and g.trick_number >= 5 end)
        H.check("reached a trick lying on the table", S_.game.phase == Core.TRICK_TAKEN)
        S_:refreshBody()
    end },
    { 0.7, function()
        H.shot("hearts-10-trick-taken")
        S_.pace = 0.04
        drive()
        H.check("the hand finished", S_.game.phase == Core.HAND_OVER or S_.game.phase == Core.GAME_OVER, S_.game.phase)
        local sum = 0
        for s = 1, 4 do sum = sum + S_.game.last_hand.taken[s] end
        H.check("26 points went out", sum == 26, sum)
        H.check("hand recorded on the score sheet", #S_.history == 1)
        S_:syncFooter()
        S_:refresh("full")
    end },
    { 0.8, function()
        H.shot("hearts-11-hand-over")
        H.check("footer offers Next hand", S_.footer_key == "next")
        H.press("Next hand")
        H.check("Next hand deals a pass-right hand", S_.game.hand_number == 1 and Core.passDirection(S_.game) == Core.RIGHT and S_.game.phase == Core.PASSING)
    end },
    { 0.8, function()
        H.shot("hearts-12-pass-right")
        -- Hands 2 and 3 (across, hold), then on until somebody reaches 100.
        local guard = 0
        repeat
            drive()
            guard = guard + 1
            if S_.game.phase == Core.HAND_OVER then S_:nextHand() end
        until S_.game.phase == Core.GAME_OVER or guard > 40
        H.check("the game ran to its end", S_.game.phase == Core.GAME_OVER, S_.game.phase)
        local over = false
        for s = 1, 4 do if S_.game.total[s] >= 100 then over = true end end
        H.check("somebody reached 100", over)
        H.check("hold hand needed no pass (hand 4 was reached)", S_.game.hand_number >= 3)
        H.check("result recorded once with a place", #S_.results == 1 and S_.results[1] >= 1 and S_.results[1] <= 4, #S_.results)
        H.check("finished game is no longer a game in play", not S_.has_game)
        S_:syncFooter()
        S_:refresh("full")
    end },
    { 0.8, function()
        H.shot("hearts-13-game-over")
        H.check("footer offers Play again", S_.footer_key == "again")
        -- The moon: craft a finished hand where west took everything.
        local g = Core.newGame(5)
        g.total = { 20, 30, 40, 50 }
        g.taken = { 0, 26, 0, 0 }
        Core.scoreHand(g)
        S_.game = g
        S_.history = { { 5, 10, 7, 4 }, { 0, 26, 0, 0 }, { 26, 0, 26, 26 } }
        S_.view = "board"
        S_.has_game = true
        S_:syncFooter(true)
        S_:refresh("full")
        H.check("a moon hand is detected", g.last_hand.moon and g.last_hand.shooter == Core.WEST and g.total[Core.SOUTH] == 46)
    end },
    { 0.8, function()
        H.shot("hearts-14-moon")
        S_:setView("sheet")
    end },
    { 0.8, function()
        H.shot("hearts-15-score-sheet")
        H.check("score sheet has a back button", S_.footer_key == "sheet")
        H.press("Back to the table")
        S_.has_game = false
        S_.game = nil
        S_:setView("menu")
        S_:showMenu()
    end },
    { 0.8, function()
        H.shot("hearts-16-screen-menu")
        H.closeDialogs()
        S_:showRules()
    end },
    { 0.8, function()
        H.shot("hearts-17-rules")
        H.closeDialogs()
        H.check("record shows in the menu", S_:stats().played == 1)
        S_:refresh("full")
    end },
    { 0.6, function()
        H.shot("hearts-18-menu-with-record")
        S_:close()
    end },
    { 0.5, function()
        local saved = Store.load("hearts")
        H.check("record saved and finished game not kept", saved and saved.results and #saved.results == 1 and saved.game == nil)
    end },
})
