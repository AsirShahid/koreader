-- UI test for Checkers in headless KOReader.
--   KO_DISPLAY=:104 tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/checkers_ui_test.lua <shots dir> 300
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local Core = require("shelf/items/checkers/core")
local Store = require("shelf/lib/store")

Store.clear("checkers")
local S

-- Body-local centre of a square (what a finger would touch).
local function centre(sq)
    local w, h = S:bodySize()
    local L = S:layout(w, h)
    local x, y = S:squareXY(L, sq)
    return x + L.cell / 2, y + L.cell / 2
end

local function tapSquare(sq)
    local x, y = centre(sq)
    H.tapBody(x, y)
end

local function position(pieces, turn)
    local g = Core.new()
    for i = 1, 64 do g.cell[i] = 0 end
    for _i, p in ipairs(pieces) do
        g.cell[Core.square(p[1], p[2])] = Core.PIECE + (p[3] and Core.DARK or 0) + (p[4] and Core.KING or 0)
    end
    g.turn = turn or Core.LIGHT
    S.game, S.history = g, {}
    S.counted = false
    S:afterMove()
    S:refreshBody()
end

H.run({
    { 0.5, function()
        local shelf = H.shelf()
        H.check("shelf plugin loaded", shelf ~= nil)
        local found = false
        for _i, d in ipairs(shelf:items("games")) do if d.id == "checkers" then found = true end end
        H.check("Checkers is listed under Games", found)
        shelf:showFolder("games")
    end },
    { 1, function()
        H.shot("ck-00-games-shelf")
        H.closeDialogs()
        S = H.open("checkers")
        H.check("screen opened", S and S.item_id == "checkers")
        H.check("you are light and move first", S.game.turn == Core.LIGHT and S.human == Core.LIGHT and S.mode == "computer")
        H.check("opening board has 12 men each", Core.pieceCount(S.game, 0) == 12 and Core.pieceCount(S.game, 1) == 12)
        H.shot("ck-01-start")
    end },
    { 0.5, function()
        -- Tap a piece, see its landing squares, tap one.
        local moves = Core.moves(S.game)
        local m = moves[1]
        tapSquare(m.from)
        H.check("tapping a piece picks it up", S.picked == m.from, tostring(S.picked))
        H.check("its landing squares are shown", #S.dests >= 1)
        H.shot("ck-02-picked")
        -- A piece with no legal move does not lift.
        local blocked = Core.square(0, 7)  -- back-row man, cannot move at the start
        tapSquare(blocked)
        H.check("a blocked piece cannot be picked", S.picked == nil or S.picked ~= blocked)
        tapSquare(m.from)
        tapSquare(m.to)
        H.check("second tap plays the move", #S.history == 1, #S.history)
    end },
    { 0.5, function()
        if S:computerTurn() then return "wait" end
        H.check("computer replied", #S.history == 2, #S.history)
        H.check("it is your turn again", S.game.turn == Core.LIGHT)
        H.shot("ck-03-after-reply")
        -- Page keys step through the moves, Play plays the one shown.
        H.key("LPgFwd")
        H.check("page key shows a move", S.kb == 1, tostring(S.kb))
        H.key("LPgFwd")
        H.check("page key steps to the next move", S.kb == 2 or #Core.moves(S.game) == 1, tostring(S.kb))
        H.shot("ck-04-key-cursor")
        local shown = S.kb_moves[S.kb]
        H.press("Play")
        H.check("Play plays the shown move", #S.history == 3 and S.history[3].from == shown.from and S.history[3].to == shown.to,
            #S.history)
    end },
    { 0.5, function()
        if S:computerTurn() then return "wait" end
        local n = #S.history
        H.press("Undo")
        H.check("Undo takes back your move and the reply", #S.history == n - 2, #S.history)
        H.check("and it is your move", S.game.turn == Core.LIGHT)
    end },
    { 0.5, function()
        -- Forced capture: only the capturing piece can be picked.
        position({ { 2, 5 }, { 3, 4, true }, { 6, 5 }, { 7, 0, true } })
        H.check("capture is compulsory (must take)", Core.captureAvailable(S.game))
        H.check("capsule says you must take", S:capsuleText() == "YOU MUST TAKE", S:capsuleText())
        tapSquare(Core.square(6, 5))
        H.check("a piece that cannot take cannot be picked", S.picked == nil)
        H.shot("ck-05-must-take")
        tapSquare(Core.square(2, 5))
        H.check("the capturing piece can be picked", S.picked == Core.square(2, 5))
    end },
    { 0.5, function()
        -- Multi-jump: tap the piece, then only the last square of the chain.
        position({ { 1, 6 }, { 2, 5, true }, { 4, 3, true }, { 6, 1, true }, { 7, 6 } })
        tapSquare(Core.square(1, 6))
        H.check("chain has one destination, three captures", #S.dests == 1 and S.dests[1].to == Core.square(7, 0) and #S.dests[1].taken == 3, #S.dests)
        H.shot("ck-06-chain-picked")
        local last = S.dests[1]
        tapSquare(last.to)
        H.check("the whole chain is one move", Core.pieceCount(S.game, Core.DARK_SEAT) == 3 - #last.taken, #last.taken)
        H.check("the jumped men are gone", S.game.cell[Core.square(2, 5)] == 0 and S.game.cell[Core.square(4, 3)] == 0)
    end },
    { 0.5, function()
        if S:computerTurn() then return "wait" end
        H.shot("ck-07-after-chain")
        -- Crowning: a man one step from the far row, with a king ring after it moves.
        position({ { 1, 1 }, { 6, 6, true }, { 7, 7, true } })
        tapSquare(Core.square(1, 1))
        tapSquare(Core.square(0, 0))
        H.check("man reaching the far row is crowned", Core.isKing(S.game, Core.square(0, 0)))
        H.shot("ck-08-crowned")
    end },
    { 0.5, function()
        if S:computerTurn() then return "wait" end
        -- Playing dark: the computer opens and the board is turned round.
        S:newGame{ mode = "computer", human = Core.DARK_SEAT }
        H.check("board is flipped when you are dark", S:flipped())
    end },
    { 0.5, function()
        if S:computerTurn() then return "wait" end
        H.check("computer (light) opened", #S.history == 1, #S.history)
        H.shot("ck-09-dark-flipped")
        local m = Core.moves(S.game)[1]
        tapSquare(m.from); tapSquare(m.to)
        H.check("dark can move by tapping the flipped board", #S.history == 2, #S.history)
    end },
    { 0.5, function()
        if S:computerTurn() then return "wait" end
        -- Hard level: one move, timed in CPU seconds.
        S:newGame{ mode = "computer", human = Core.LIGHT }
        S.level = "hard"
        local m = Core.moves(S.game)[3]
        tapSquare(m.from); tapSquare(m.to)
        H.check("hard: your move played", #S.history == 1)
    end },
    { 0.5, function()
        if S:computerTurn() then return "wait" end
        H.check("hard: computer replied", #S.history == 2, #S.history)
        S.level = "normal"
        -- Two players on one device.
        S:newGame{ mode = "two" }
        H.check("two players: light to move", S.game.turn == Core.LIGHT and S.status:find("Light") ~= nil, S.status)
        local m = Core.moves(S.game)[1]
        tapSquare(m.from); tapSquare(m.to)
        H.check("two players: dark to move next", S.game.turn == Core.DARK_SEAT and S.status:find("Dark") ~= nil, S.status)
        local m2 = Core.moves(S.game)[1]
        tapSquare(m2.from); tapSquare(m2.to)
        H.check("two players: dark moved and it is light's turn", #S.history == 2 and S.game.turn == Core.LIGHT)
        H.check("two players: undo takes back one move", (function() H.press("Undo"); return #S.history == 1 end)())
        H.shot("ck-10-two-players")
    end },
    { 0.5, function()
        -- A full game against the computer (normal) with random human taps, to a finish.
        S.stats = { wins = 0, losses = 0, draws = 0 }
        S:newGame{ mode = "computer", human = Core.LIGHT }
        S.level = "normal"
        local guard = 0
        while not Core.over(S.game) and guard < 400 do
            guard = guard + 1
            if S:computerTurn() then
                S:computerMove()
            else
                local list = Core.moves(S.game)
                local m = list[math.random(#list)]
                tapSquare(m.from); tapSquare(m.to)
            end
        end
        H.check("game against the computer finished", Core.over(S.game), Core.outcome(S.game))
        local s = S.stats
        H.check("result counted once in the record", s.wins + s.losses + s.draws == 1, string.format("%d/%d/%d", s.wins, s.losses, s.draws))
        H.check("capsule announces the result", S:capsuleText() == "YOU WIN" or S:capsuleText() == "THEY WIN" or S:capsuleText() == "A DRAW", S:capsuleText())
        H.shot("ck-11-finished")
        H.check("no taps accepted after the end", (function() local n = #S.history; tapSquare(Core.square(1, 6)); return #S.history == n and S.picked == nil end)())
    end },
    { 0.5, function()
        if S:computerTurn() then return "wait" end
        -- Taking back a finished game takes its result back.
        H.press("Undo")
        local s = S.stats
        H.check("undo of a finished game removes its result", s.wins + s.losses + s.draws == 0, string.format("%d/%d/%d", s.wins, s.losses, s.draws))
    end },
    { 0.5, function()
        S:showMenu()
    end },
    { 0.8, function()
        H.shot("ck-12-menu")
        H.closeDialogs()
        S:showRules()
    end },
    { 0.8, function()
        H.shot("ck-13-rules")
        H.closeDialogs()
        S:askNewGame()
    end },
    { 0.8, function()
        H.shot("ck-14-new-game")
        H.closeDialogs()
        S.stats = { wins = 3, losses = 1, draws = 2 }
        S:newGame{ mode = "computer", human = Core.LIGHT }
        local m = Core.moves(S.game)[2]
        tapSquare(m.from); tapSquare(m.to)
    end },
    { 0.5, function()
        if S:computerTurn() then return "wait" end
        S.saved_len = #S.history
        S.saved_level = S.level
        S:close()
    end },
    { 0.5, function()
        local saved = Store.load("checkers")
        H.check("state saved on close", saved and saved.history and #saved.history == S.saved_len and saved.stats ~= nil)
        S = H.open("checkers")
        H.check("reopened game restores the position", #S.history == #saved.history and S.game.turn == Core.LIGHT)
        H.check("record restored", S.stats.wins == 3 and S.stats.losses == 1 and S.stats.draws == 2)
        H.shot("ck-15-reopened")
    end },
})
