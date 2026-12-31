-- UI test for Connect Four in headless KOReader.
--   tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/connectfour_ui_test.lua <shots dir>
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local Core = require("shelf/items/connectfour/core")
local Store = require("shelf/lib/store")

Store.clear("connectfour")
local S
local function colX(c)
    local w, h = S:bodySize()
    local L = S:layout(w, h)
    return L.bx + (c - 0.5) * L.cell, L.by + L.bh / 2
end

H.run({
    { 0.5, function()
        local shelf = H.shelf()
        H.check("shelf plugin loaded", shelf ~= nil)
        local games = shelf:items("games")
        H.check("Connect Four is listed under Games", #games >= 1 and games[1].id ~= nil)
        shelf:showFolder("games")
    end },
    { 1, function()
        H.shot("cf-00-games-shelf")
        H.closeDialogs()
        S = H.open("connectfour")
        H.check("screen opened", S and S.item_id == "connectfour")
        H.check("you move first against the computer", S.game.turn == S.human and S.mode == "computer")
        H.shot("cf-01-start")
    end },
    { 0.5, function()
        local x, y = colX(4)
        H.tapBody(x, y)
        H.check("tap dropped a disc in column 4", S.game.cell[4][1] == Core.LIGHT)
    end },
    { 0.5, function()
        if S:computerTurn() then return "wait" end
        H.check("computer replied", #S.game.moves == 2, #S.game.moves)
        H.shot("cf-02-after-reply")
        -- Page keys move the cursor; Drop drops there.
        H.key("LPgFwd"); H.key("LPgFwd")
        H.check("page keys move the cursor", S.cursor == 6 or S.cursor == ((S.game.last_c + 1) % 7) + 1, S.cursor)
        local col = S.cursor
        H.press("Drop")
        H.check("Drop button drops at the cursor", S.game.moves[3] == col, tostring(S.game.moves[3]) .. " vs " .. col)
    end },
    { 0.5, function()
        if S:computerTurn() then return "wait" end
        local n = #S.game.moves
        H.press("Undo")
        H.check("Undo takes back your move and the reply", #S.game.moves == n - 2, #S.game.moves)
    end },
    { 0.5, function()
        -- Two players: play a quick vertical win for outlined.
        S:newGame{ mode = "two" }
        for _, c in ipairs({ 1, 2, 1, 2, 1, 2, 1 }) do
            local x, y = colX(c)
            H.tapBody(x, y)
        end
        H.check("two-player game ends with outlined winning", S.game.outcome == Core.LIGHT_WINS, S.game.outcome)
        H.check("status announces the winner", tostring(S.status):find(require("shelf/lib/draw").colour() and "Yellow wins" or "Outlined wins", 1, true) ~= nil, S.status)
        H.shot("cf-03-two-player-win")
    end },
    { 0.5, function()
        -- Play a full game against the computer with random legal moves, to a finish.
        S:newGame{ mode = "computer", human = Core.LIGHT }
        S.level = "easy"
    end },
    { 0.3, function()
        if S:computerTurn() then return "wait" end
        if Core.over(S.game) then return end
        local open = {}
        for c = 1, 7 do if Core.canDrop(S.game, c) then open[#open + 1] = c end end
        local x, y = colX(open[math.random(#open)])
        H.tapBody(x, y)
        return "wait"
    end },
    { 0.5, function()
        H.check("game against the computer finished", Core.over(S.game), S.game.outcome)
        local s = S.stats
        H.check("result counted once in the record", s.wins + s.losses + s.draws == 1, string.format("%d/%d/%d", s.wins, s.losses, s.draws))
        H.shot("cf-04-finished")
        S:showMenu()
    end },
    { 0.8, function()
        H.shot("cf-05-menu")
        H.closeDialogs()
        S:showRules()
    end },
    { 0.8, function()
        H.shot("cf-06-rules")
        H.closeDialogs()
        S:close()
    end },
    { 0.5, function()
        local saved = Store.load("connectfour")
        H.check("state saved on close", saved and saved.moves and #saved.moves > 0 and saved.stats ~= nil)
        S = H.open("connectfour")
        H.check("reopened game restores the board", #S.game.moves == #saved.moves)
        H.shot("cf-07-reopened")
    end },
})
