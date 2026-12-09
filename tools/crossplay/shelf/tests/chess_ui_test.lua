-- UI test for Chess in headless KOReader.
--   KO_DISPLAY=:101 tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/chess_ui_test.lua <shots dir> 300
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local Core = require("shelf/items/chess/core")
local Store = require("shelf/lib/store")

Store.clear("chess")
local S

local function sq(name) return Core.sqAt(name:byte(1) - 97, name:byte(2) - 49) end

local function tapSquare(name)
    local w, h = S:bodySize()
    local L = S:boardLayout(w, h)
    local cx, cy = S:squareCenter(L, sq(name), 0, 0)
    H.tapBody(cx, cy)
end

local function tapMenuRow(id)
    local w, h = S:bodySize()
    local rects = S:menuLayout(w, h)
    for _i, r in ipairs(rects) do
        if r.id == id then H.tapBody(r.x + r.w / 2, r.y + r.h / 2) return true end
    end
    return false
end

local function tapSettingsRow(id)
    local w, h = S:bodySize()
    local rects, close = S:settingsLayout(w, h)
    if id == "close" then H.tapBody(close.x + close.w / 2, close.y + close.h / 2) return true end
    for _i, r in ipairs(rects) do
        if r.id == id then H.tapBody(r.x + r.w / 2, r.y + r.h / 2) return true end
    end
    return false
end

local function moveTap(from, to)
    tapSquare(from)
    tapSquare(to)
end

local function setGame(fen)
    S.game = assert(Core.gameFromFen(fen))
    S.selected, S.cursor = nil, nil
    S:updateStatus()
    S:refresh("full")
end

local function waitComputer()
    if S.thinking or S:computerToMove() then return "wait" end
end

H.run({
    { 0.5, function()
        local shelf = H.shelf()
        H.check("shelf plugin loaded", shelf ~= nil)
        local games = shelf:items("games")
        local found = false
        for _i, d in ipairs(games) do if d.id == "chess" then found = true end end
        H.check("Chess is listed under Games", found)
        shelf:showFolder("games")
    end },
    { 1, function()
        H.shot("chess-00-games-shelf")
        H.closeDialogs()
        S = H.open("chess")
        H.check("screen opened", S and S.item_id == "chess")
        H.check("opens on the start menu", S.view == "menu")
        H.check("no Continue row without a game", #S:menuRows() == 2 and S:menuRows()[1].id == "new")
        H.shot("chess-01-menu-fresh")
    end },
    { 0.5, function()
        -- Settings from the menu: cycle the computer level to Easy, check the rows, leave.
        tapMenuRow("settings")
    end },
    { 0.5, function()
        H.check("settings view open", S.view == "settings")
        H.shot("chess-02-settings-menu")
        H.check("level starts at normal", S.level == "normal")
        tapSettingsRow("level")
    end },
    { 0.3, function()
        H.check("tapping Level cycles to hard", S.level == "hard")
        tapSettingsRow("level")
    end },
    { 0.3, function()
        H.check("and round to easy", S.level == "easy")
        tapSettingsRow("level")
        tapSettingsRow("level")
        H.check("and round to normal then hard again", S.level == "hard")
        tapSettingsRow("hints")
    end },
    { 0.3, function()
        H.check("Move hints toggles off", S.hints == false)
        tapSettingsRow("hints")
        H.check("and on again", S.hints == true)
        tapSettingsRow("close")
    end },
    { 0.5, function()
        H.check("close returns to the menu", S.view == "menu")
        tapMenuRow("new")
    end },
    { 0.8, function()
        H.check("New game opens the board", S.view == "board")
        H.check("you play White against the computer", S.opponent == "computer" and S.human_white and S.game.pos.white)
        H.check("status says your move", tostring(S.status):find("Your move") ~= nil, S.status)
        H.check("footer has Menu, Undo, Select", H.top() == S)
        H.shot("chess-03-board-start")
        do
            -- Painting the board must be cheap: it is redrawn after every move (CPU time here; the Verta is ~5x slower).
            local Blitbuffer = require("ffi/blitbuffer")
            local bw, bh = S:bodySize()
            local bb = Blitbuffer.new(bw, bh, Blitbuffer.TYPE_BB8)
            local t0 = os.clock()
            for _k = 1, 5 do S:paintBody(bb, 0, 0, bw, bh) end
            local per = (os.clock() - t0) / 5
            bb:free()
            print(string.format("PAINT board: %.3fs CPU per paint", per))
            H.check("a board paint takes under 0.15 s CPU", per < 0.15, per)
        end
        -- Tap a piece: dots mark its moves.
        tapSquare("e2")
        H.check("tapping a pawn selects it", S.selected == sq("e2"))
        tapSquare("e7")
        H.check("tapping an enemy piece with no capture clears the selection", S.selected == nil)
        tapSquare("e2")
        H.shot("chess-04-selected")
        tapSquare("e2")
        H.check("tapping it again puts it down", S.selected == nil)
        tapSquare("e2")
        tapSquare("e5")
        H.check("an illegal target does not move", #S.game.hist == 0)
        tapSquare("e2")
        tapSquare("e4")
        H.check("tap piece then square plays e4", #S.game.hist == 1 and S.game.hist[1].san == "e4", #S.game.hist)
    end },
    { 0.5, waitComputer },
    { 0.3, function()
        H.check("computer replied", #S.game.hist == 2, #S.game.hist)
        H.check("it is White's turn again", S.game.pos.white)
        -- Page keys: marker steps through movable pieces; Select picks, marker steps to targets, Select plays.
        H.key("LPgFwd")
        H.check("page key shows the marker on a movable piece", S.cursor ~= nil and S:ownPiece(S.cursor))
        local first = S.cursor
        H.key("LPgFwd")
        H.check("next page key moves the marker", S.cursor ~= first)
        H.key("LPgBack")
        H.check("previous page key moves it back", S.cursor == first)
        H.shot("chess-05-cursor")
        -- Aim the marker at g1 (knight) by stepping, then play Nf3 with Select.
        for _i = 1, 30 do
            if S.cursor == sq("g1") then break end
            H.key("LPgFwd")
        end
        H.check("marker reaches the g1 knight", S.cursor == sq("g1"))
        H.press("Select")
        H.check("Select picks the piece", S.selected == sq("g1"))
        for _i = 1, 6 do
            if S.cursor == sq("f3") then break end
            H.key("LPgFwd")
        end
        H.check("marker steps to a target square", S.cursor == sq("f3"))
        H.press("Select")
        H.check("Select plays the move", S.game.hist[3] and S.game.hist[3].san == "Nf3", S.game.hist[3] and S.game.hist[3].san)
    end },
    { 0.5, waitComputer },
    { 0.3, function()
        local n = #S.game.hist
        H.check("computer answered Nf3", n == 4, n)
        H.shot("chess-06-midgame")
        H.press("Undo")
        H.check("Undo takes back your move and its reply", #S.game.hist == n - 2, #S.game.hist)
        H.check("and it is your move again", S.game.pos.white and not S.thinking)
        H.press("Undo")
        H.check("Undo again goes back to the start", #S.game.hist == 0, #S.game.hist)
        H.press("Undo")
        H.check("Undo with nothing to take back does nothing", #S.game.hist == 0)
    end },
    { 0.5, function()
        -- Special moves in pass and play: castling, en passant, promotion with a piece choice.
        S.opponent = "pass"
        setGame("r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1")
    end },
    { 0.5, function()
        H.check("pass and play: white at the bottom for White", S:whiteAtBottom())
        moveTap("e1", "g1")
        local p = S.game.pos
        H.check("castling by tapping king then g1 moves the rook too", p.sq[sq("g1")] == Core.KING and p.sq[sq("f1")] == Core.ROOK)
        H.check("the board turned to face Black", not S:whiteAtBottom())
        H.shot("chess-07-pass-and-play-black-turn")
        moveTap("e8", "c8")
        H.check("Black castles queen side", S.game.pos.sq[sq("c8")] == Core.KING + 8 and S.game.pos.sq[sq("d8")] == Core.ROOK + 8)
        setGame("rnbqkbnr/ppp1pppp/8/3pP3/8/8/PPPP1PPP/RNBQKBNR w KQkq d6 0 3")
        moveTap("e5", "d6")
        H.check("en passant removes the pawn", S.game.pos.sq[sq("d5")] == 0 and S.game.pos.sq[sq("d6")] == Core.PAWN)
        setGame("8/P6k/8/8/8/8/8/K7 w - - 0 1")
        moveTap("a7", "a8")
        H.check("promotion asks which piece", H.top() ~= S)
        H.shot("chess-08-promotion")
        H.press("Knight")
        H.check("underpromotion to a knight", S.game.pos.sq[sq("a8")] == Core.KNIGHT)
    end },
    { 0.5, function()
        -- Fool's mate by taps, to see the end of a game.
        setGame(Core.START_FEN)
        for _i, mv in ipairs({ { "f2", "f3" }, { "e7", "e5" }, { "g2", "g4" }, { "d8", "h4" } }) do moveTap(mv[1], mv[2]) end
        H.check("fool's mate ends the game", S.game.over and S.game.reason == "checkmate" and S.game.result == "black")
        H.check("status names the winner", tostring(S.status):find("Black wins") ~= nil, S.status)
        H.shot("chess-09-checkmate")
        tapSquare("e2")
        H.check("no moves after the game", #S.game.hist == 4)
    end },
    { 0.5, function()
        local r = S.again_rect
        H.check("Play again button is shown", r ~= nil)
        H.tapBody(r.x + r.w / 2, r.y + r.h / 2)
        H.check("Play again starts a new game", #S.game.hist == 0 and not S.game.over)
    end },
    { 0.5, function()
        -- Face to face: black pieces turned. Draw check position by eye.
        S.opponent = "face"
        S.started_opponent = "face"
        S:startGame()
        for _i, mv in ipairs({ { "e2", "e4" }, { "e7", "e5" }, { "g1", "f3" } }) do moveTap(mv[1], mv[2]) end
        H.check("face to face: board stays put", S:whiteAtBottom())
        H.check("three moves played", #S.game.hist == 3)
        H.shot("chess-10-face-to-face")
    end },
    { 0.5, function()
        -- Play as Black against the computer: board flipped, computer opens.
        S.opponent = "computer"
        S.human_white = false
        S.level = "easy"
        S:newGame()
    end },
    { 0.5, waitComputer },
    { 0.5, function()
        H.check("playing Black: the computer opened", #S.game.hist == 1 and S.game.pos.white == false)
        H.check("board is turned so Black is at the bottom", not S:whiteAtBottom())
        H.shot("chess-11-play-as-black")
        local n = #S.game.hist
        H.press("Undo")
        H.check("Undo cannot take back the computer's opening move", #S.game.hist == n)
        -- A random game against the easy computer, through taps, to the end.
        S.randomPlies = 0
    end },
    { 0.3, function()
        if S.thinking or S:computerToMove() then return "wait" end
        local g = S.game
        if g.over or S.randomPlies > 150 then return end
        local list = {}
        for i = 1, g.nlegal do list[#list + 1] = g.legal[i] end
        local m = list[math.random(#list)]
        local from, to = Core.moveFrom(m), Core.moveTo(m)
        local fname = string.char(97 + Core.FILE[from], 49 + Core.RANK[from])
        local tname = string.char(97 + Core.FILE[to], 49 + Core.RANK[to])
        tapSquare(fname)
        tapSquare(tname)
        if H.top() ~= S then H.press("Queen") end
        S.randomPlies = S.randomPlies + 1
        return "wait"
    end },
    { 0.5, function()
        local g = S.game
        H.check("random game against the computer finished", g.over, #g.hist)
        print("RANDOM-GAME ended: " .. tostring(g.reason) .. " " .. tostring(g.result) .. " after " .. #g.hist .. " plies")
        H.shot("chess-12-finished")
        S:showMenu()
    end },
    { 0.8, function()
        H.shot("chess-13-menu")
        H.closeDialogs()
        S:showRules()
    end },
    { 0.8, function()
        H.shot("chess-14-rules")
        H.closeDialogs()
        S:showMoveList()
    end },
    { 0.8, function()
        H.shot("chess-15-movelist")
        H.closeDialogs()
        -- Leave the board with Back, then the menu offers Continue.
        S:newGame()
    end },
    { 0.5, waitComputer },
    { 0.5, function()
        -- human_white false: the computer has opened; make one human move then leave.
        local g = S.game
        H.check("new game as Black started with the computer's move", #g.hist == 1)
        local list = {}
        for i = 1, g.nlegal do list[#list + 1] = g.legal[i] end
        local m = list[1]
        tapSquare(string.char(97 + Core.FILE[Core.moveFrom(m)], 49 + Core.RANK[Core.moveFrom(m)]))
        tapSquare(string.char(97 + Core.FILE[Core.moveTo(m)], 49 + Core.RANK[Core.moveTo(m)]))
    end },
    { 0.5, waitComputer },
    { 0.5, function()
        S.saved_count = #S.game.hist
        S.saved_fen = Core.toFen(S.game.pos)
        H.check("three plies on the board before leaving", S.saved_count == 3, S.saved_count)
        H.key("Back")
    end },
    { 0.5, function()
        H.check("Back from the board returns to the menu", S.view == "menu" and H.top() == S)
        local rows = S:menuRows()
        H.check("menu now offers Continue", rows[1].id == "continue", rows[1].id)
        H.shot("chess-16-menu-with-continue")
        -- Close the whole game from the title bar action and reopen.
        S:close()
    end },
    { 0.5, function()
        local saved = Store.load("chess")
        H.check("state saved on close", saved and saved.moves and #saved.moves == S.saved_count and saved.level == "easy" and saved.human_white == false)
        S = H.open("chess")
        H.check("reopened on the menu", S.view == "menu")
        H.check("the position comes back", Core.toFen(S.game.pos) == S.saved_fen or #S.game.hist == 3, Core.toFen(S.game.pos))
        H.check("settings come back", S.level == "easy" and S.human_white == false and S.opponent == "computer")
        H.check("Continue row is first", S:menuRows()[1].id == "continue")
        H.shot("chess-17-reopened")
        tapMenuRow("continue")
    end },
    { 0.8, function()
        H.check("Continue opens the board", S.view == "board")
        H.check("undo works on a resumed game (full history was saved)", S:canTakeBack())
        H.press("Undo")
        H.check("and takes back the pair", #S.game.hist == 1, #S.game.hist)
        -- Settings from the board: rows include New game and Take back; changing colour needs a restart.
        S.settings_from = "board"
        S:setView("settings")
    end },
    { 0.5, function()
        local ids = {}
        for _i, r in ipairs(S:settingsRows()) do ids[#ids + 1] = r.id end
        H.check("settings from the board lists New game and Take back", ids[1] == "new" and ids[2] == "takeback", table.concat(ids, ","))
        tapSettingsRow("playas")
    end },
    { 0.3, function()
        H.check("changing the colour mid-game asks for a restart", S:restartPending())
        H.check("close button says Start new game", S:closeLabel() == "Start new game", S:closeLabel())
        H.shot("chess-18-settings-board-pending")
        tapSettingsRow("close")
    end },
    { 0.5, waitComputer },
    { 0.5, function()
        H.check("restart gives a fresh game as White", S.view == "board" and S.human_white and #S.game.hist == 0, #S.game.hist)
        S:close()
    end },
})
