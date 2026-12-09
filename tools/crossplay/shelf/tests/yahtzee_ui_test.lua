-- UI test for Yahtzee in headless KOReader.
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local Core = require("shelf/items/yahtzee/core")
local Store = require("shelf/lib/store")

Store.clear("yahtzee")
local S

local function body() return S:bodySize() end
local function tapCapsule()
    local w, h = body()
    local L = S:layout(w, h)
    H.tapBody(L.cap_x + L.cap_w / 2, L.cap_y + L.cap_h / 2)
end
local function tapDie(i)
    local w, h = body()
    local L = S:layout(w, h)
    local dx, dy, s = S:dieRect(L, i)
    H.tapBody(dx + s / 2, dy + s / 2)
end
local function tapRow(cat)
    local w, h = body()
    local L = S:layout(w, h)
    local slot = cat <= 6 and cat or cat + 1
    H.tapBody(L.pad + 40, S:rowY(L, slot) + L.row_h / 2)
end
local function firstTakeable(seat)
    local t = Core.takeable(S.game, seat)
    for i = 1, 13 do if t[i] then return i end end
end

-- One whole human turn through taps: roll, keep the commonest face, roll, pick a box with two taps.
local function humanTurn(hold_first)
    tapCapsule()
    if hold_first then
        local c = Core.counts(S.game.die)
        local common = 1
        for f = 2, 6 do if c[f] > c[common] then common = f end end
        for i = 1, 5 do
            if S.game.die[i] == common then tapDie(i) end
        end
        tapCapsule()
    end
    local cat = firstTakeable(1)
    local seat_before = S.game.turn
    tapRow(cat)
    local picked = S.selected == cat
    tapRow(cat)
    return cat, picked
end

H.run({
    { 0.5, function()
        local shelf = H.shelf()
        H.check("shelf plugin loaded", shelf ~= nil)
        shelf:showFolder("games")
    end },
    { 1, function()
        H.closeDialogs()
        S = H.open("yahtzee")
        S.step_secs = 0.05
        H.check("screen opened", S and S.item_id == "yahtzee")
        H.check("fresh game: you to move, nothing rolled", S.game.turn == 1 and S.game.rolls_used == 0 and S.mode == "computer")
        H.shot("yz-01-start")
    end },
    { 0.5, function()
        tapCapsule()
        H.check("tapping the bar rolls", S.game.rolls_used == 1)
        for i = 1, 5 do H.check("die " .. i .. " is 1..6", S.game.die[i] >= 1 and S.game.die[i] <= 6) end
        H.shot("yz-02-first-roll")
    end },
    { 0.5, function()
        tapDie(1); tapDie(3)
        H.check("tapping dice holds them", S.game.held[1] and S.game.held[3] and not S.game.held[2])
        local d1, d3 = S.game.die[1], S.game.die[3]
        tapCapsule()
        H.check("second roll keeps held dice", S.game.rolls_used == 2 and S.game.die[1] == d1 and S.game.die[3] == d3)
        H.shot("yz-03-held-dice")
    end },
    { 0.5, function()
        local cat = firstTakeable(1)
        tapRow(cat)
        H.check("first tap on a box only picks it", S.selected == cat and S.game.card[1].box[cat] == Core.UNSCORED)
        H.shot("yz-04-box-picked")
        local expected = Core.scoreFor(S.game.card[1], S.game.die, cat)
        tapRow(cat)
        H.check("second tap writes the score", S.game.card[1].box[cat] == expected, S.game.card[1].box[cat])
        H.check("turn passed to the computer", S.game.turn == 2 or Core.over(S.game))
    end },
    { 0.3, function()
        if S:computerTurn() then return "wait" end
        H.check("computer filled one box", Core.boxesLeft(S.game.card[2]) == 12, Core.boxesLeft(S.game.card[2]))
        H.check("back to you with a fresh turn", S.game.turn == 1 and S.game.rolls_used == 0)
    end },
    { 0.3, function()
        -- Page buttons: Back moves the frame, Forward acts.
        H.key("LPgFwd")
        H.check("page forward rolls", S.game.rolls_used == 1)
        H.key("LPgBack")
        H.check("page back moves a cursor", S.cursor ~= nil)
        H.shot("yz-05-cursor")
        S.cursor = nil
        humanTurn(false)
    end },
    { 0.4, function()
        -- Play the rest of the game through taps; the computer answers by itself.
        if S:computerTurn() then return "wait" end
        if Core.over(S.game) then return end
        local n = Core.boxesLeft(S.game.card[1])
        if n == 7 then H.shot("yz-06-mid-game") end
        humanTurn(n % 2 == 0)
        return "wait"
    end },
    { 0.5, function()
        H.check("game finished", Core.over(S.game))
        H.check("26 boxes written", Core.boxesLeft(S.game.card[1]) == 0 and Core.boxesLeft(S.game.card[2]) == 0)
        H.check("finished game is plausible", Core.plausible(S.game))
        local r = S.record
        H.check("result counted once in the record", r.played == 1 and r.best == Core.total(S.game.card[1]), r.played)
        H.check("result screen is showing", S.view == "result")
        H.check("status names the winner", tostring(S.status):find("win") ~= nil or tostring(S.status):find("tie") ~= nil, S.status)
        H.shot("yz-07-result")
        local w, h = body()
        local R = S:resultLayout(w, h)
        H.tapBody(R.card.x + 20, R.card.y + 20)
        H.check("SHOW SCORECARD shows the full card", S.view == "card")
    end },
    { 0.5, function()
        H.shot("yz-08-final-card")
        S:showMenu()
    end },
    { 0.8, function()
        H.shot("yz-09-menu")
        H.closeDialogs()
        S:showRules()
    end },
    { 0.8, function()
        H.shot("yz-10-rules")
        H.closeDialogs()
        S:showRecord()
    end },
    { 0.8, function()
        H.shot("yz-11-record")
        H.closeDialogs()
        -- Two players on one device.
        S:newGame("two")
        H.check("two-player game starts", S.mode == "two" and S.game.turn == 1)
        tapCapsule()
        local cat = firstTakeable(1)
        tapRow(cat); tapRow(cat)
        H.check("player 1 scored and player 2 is up", S.game.turn == 2 and S.game.card[1].box[cat] ~= Core.UNSCORED)
        tapCapsule(); tapDie(2); tapCapsule()
        H.shot("yz-12-two-players")
        local cat2 = firstTakeable(2)
        tapRow(cat2); tapRow(cat2)
        H.check("player 2 scored by tapping", S.game.turn == 1 and S.game.card[2].box[cat2] ~= Core.UNSCORED)
        tapCapsule()
        H.check("player 1 is mid-turn", S.game.rolls_used == 1)
        H.check("two-player result is not counted in the record", S.record.played == 1)
    end },
    { 0.5, function()
        S.snapshot = { dice = table.concat(S.game.die, ","), rolls = S.game.rolls_used, t1 = Core.total(S.game.card[1]), t2 = Core.total(S.game.card[2]), turn = S.game.turn }
        local snap = S.snapshot
        H.snap = snap
        S:close()
    end },
    { 0.5, function()
        local saved = Store.load("yahtzee")
        H.check("state saved on close", saved and saved.game and saved.record and saved.record.played == 1)
        S = H.open("yahtzee")
        S.step_secs = 0.05
        local snap = H.snap
        H.check("reopened game restores the dice and the roll count", table.concat(S.game.die, ",") == snap.dice and S.game.rolls_used == snap.rolls)
        H.check("reopened game restores the scores and the turn", Core.total(S.game.card[1]) == snap.t1 and Core.total(S.game.card[2]) == snap.t2 and S.game.turn == snap.turn)
        H.check("reopened game keeps the mode and the record", S.mode == "two" and S.record.played == 1)
        H.shot("yz-13-reopened")
        S:close()
    end },
})
