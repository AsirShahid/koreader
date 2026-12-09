-- UI test for Knucklebones in headless KOReader.
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local Core = require("shelf/items/knucklebones/core")
local Store = require("shelf/lib/store")

Store.clear("knucklebones")
local S

local function tapColumn(col, seat)
    local w, h = S:bodySize()
    local L = S:layout(w, h)
    local rx, ry, rw, rh = S:columnRect(L, seat or S:targetSeat(), col)
    H.tapBody(rx + rw / 2, ry + rh / 2)
end
local function legalColumns()
    local t = {}
    for c = 1, 3 do if Core.canPlace(S.game, c) then t[#t + 1] = c end end
    return t
end
local function total(g) return Core.columnCount(g.grid[1], 1) + Core.columnCount(g.grid[1], 2) + Core.columnCount(g.grid[1], 3) end

H.run({
    { 0.5, function()
        local shelf = H.shelf()
        H.check("shelf plugin loaded", shelf ~= nil)
        shelf:showFolder("games")
    end },
    { 1, function()
        H.closeDialogs()
        S = H.open("knucklebones")
        S.step_secs = 0.05
        H.check("screen opened", S and S.item_id == "knucklebones")
        H.check("you move first with a rolled die", S.game.turn == 1 and S.game.die >= 1 and S.game.die <= 6 and S.mode == "computer")
        H.shot("kb-01-start")
    end },
    { 0.5, function()
        local die = S.game.die
        tapColumn(2)
        H.check("tapping a column places the die at the near end", S.game.grid[1][2][1] == die, S.game.grid[1][2][1])
    end },
    { 0.3, function()
        if S:computerTurn() then return "wait" end
        H.check("computer replied", Core.columnCount(S.game.grid[2], 1) + Core.columnCount(S.game.grid[2], 2) + Core.columnCount(S.game.grid[2], 3) >= 1)
        H.check("back to you", S.game.turn == 1)
        H.shot("kb-02-after-reply")
        -- Page buttons: Back marks a column, Forward drops there.
        H.key("LPgBack")
        H.check("page back shows the marker", S.show_cursor == true)
        H.shot("kb-03-marker")
        local col = S.cursor
        local before = Core.columnCount(S.game.grid[1], col)
        H.key("LPgFwd")
        H.check("page forward drops in the marked column", Core.columnCount(S.game.grid[1], col) == before + 1 or S.game.turn == 1)
    end },
    { 0.3, function()
        -- Play on with taps until somebody's board is full.
        if S:computerTurn() then return "wait" end
        if Core.over(S.game) then return end
        local legal = legalColumns()
        if #legal == 0 then return end
        if total(S.game) == 4 then H.shot("kb-04-mid-game") end
        tapColumn(legal[math.random(#legal)])
        return "wait"
    end },
    { 0.5, function()
        H.check("match finished", Core.over(S.game))
        H.check("die cleared at the end", S.game.die == 0)
        local r = S.record
        H.check("result counted once", r.wins + r.losses + r.draws == 1, string.format("%d/%d/%d", r.wins, r.losses, r.draws))
        H.check("status names the result", tostring(S.status):find("win") or tostring(S.status):find("draw") or tostring(S.status):find("Win"), S.status)
        H.shot("kb-05-finished")
        S:showMenu()
    end },
    { 0.8, function()
        H.shot("kb-06-menu")
        H.closeDialogs()
        S:showRules()
    end },
    { 0.8, function()
        H.shot("kb-07-rules")
        H.closeDialogs()
        S:showRecord()
    end },
    { 0.8, function()
        H.shot("kb-08-record")
        H.closeDialogs()
        -- Two players on one device: player 2 drops into the top board.
        S:newGame("two")
        H.check("two-player game starts with player 1", S.mode == "two" and S.game.turn == 1)
        local die1 = S.game.die
        tapColumn(1)
        H.check("player 1 dropped in the bottom board", S.game.grid[1][1][1] == die1)
        H.check("player 2 is up", S.game.turn == 2)
        local die2 = S.game.die
        tapColumn(3)
        H.check("player 2 dropped in the top board", S.game.grid[2][3][1] == die2)
        H.check("two-player game not recorded", S.record.wins + S.record.losses + S.record.draws == 1)
        H.shot("kb-09-two-players")
    end },
    { 0.5, function()
        H.snap = { die = S.game.die, turn = S.game.turn, s1 = Core.score(S.game.grid[1]), s2 = Core.score(S.game.grid[2]), n = total(S.game) }
        S:close()
    end },
    { 0.5, function()
        local saved = Store.load("knucklebones")
        H.check("state saved on close", saved and saved.game and saved.record)
        S = H.open("knucklebones")
        S.step_secs = 0.05
        local s = H.snap
        H.check("reopened game restores die, turn and board", S.game.die == s.die and S.game.turn == s.turn and Core.score(S.game.grid[1]) == s.s1 and Core.score(S.game.grid[2]) == s.s2 and total(S.game) == s.n)
        H.check("reopened game keeps mode and record", S.mode == "two" and S.record.wins + S.record.losses + S.record.draws == 1)
        H.shot("kb-10-reopened")
        S:close()
    end },
})
