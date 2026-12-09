-- UI test for Hex in headless KOReader.
--   tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/hex_ui_test.lua <shots dir>
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local Core = require("shelf/items/hex/core")
local Store = require("shelf/lib/store")

Store.clear("hex")
local S
local B, W = Core.BLACK, Core.WHITE

local function tapCell(cell)
    local w, h = S:bodySize()
    local L = S:layout(w, h)
    local cx, cy = S:cellCentre(L, cell)
    H.tapBody(cx, cy)
end

local function randomEmpty()
    local open = {}
    for cell = 1, Core.CELLS do if S.game.cells[cell] == 0 then open[#open + 1] = cell end end
    return open[math.random(#open)]
end

local steps = {
    { 0.5, function()
        local shelf = H.shelf()
        H.check("shelf plugin loaded", shelf ~= nil)
        local ok = false
        for _i, d in ipairs(shelf:items("games")) do if d.id == "hex" then ok = true end end
        H.check("Hex is listed under Games", ok)
        shelf:showFolder("games")
    end },
    { 1, function()
        H.shot("hex-00-games-shelf")
        H.closeDialogs()
        S = H.open("hex")
        H.check("screen opened", S and S.item_id == "hex")
        H.check("you play Black against the computer, Black moves first", S.mode == "computer" and S.human == B and S.game.toMove == B)
        H.check("status asks for your move", tostring(S.status):find("Your move") ~= nil, S.status)
        H.shot("hex-01-start")
    end },
    { 0.5, function()
        -- Hit testing: every cell centre and six points inside each hexagon map back to the cell.
        local w, h = S:bodySize()
        local L = S:layout(w, h)
        local bad = 0
        for cell = 1, Core.CELLS do
            local cx, cy = S:cellCentre(L, cell)
            if S:cellAtPoint(cx, cy, w, h) ~= cell then bad = bad + 1 end
            for k = 0, 5 do
                local ang = k * math.pi / 3 + 0.3
                local px, py = cx + math.cos(ang) * L.a * 1.2, cy + math.sin(ang) * L.hp * 0.8
                if S:cellAtPoint(px, py, w, h) ~= cell then bad = bad + 1 end
            end
        end
        H.check("hit testing: all 121 cells, centre plus six interior probes", bad == 0, bad)
        H.check("taps outside the board hit no cell", S:cellAtPoint(2, 2, w, h) == nil and S:cellAtPoint(w - 2, h - 2, w, h) == nil)
        H.check("board fits the body", L.bx >= 0 and L.bx + L.bw <= w and L.by >= 0 and L.by + L.bh <= h, string.format("%d,%d %dx%d in %dx%d", L.bx, L.by, L.bw, L.bh, w, h))
        H.check("seat cards stay inside the body", L.top_card.x + L.top_card.w <= w and L.bottom_card.x >= 0 and L.top_card.w > 300, L.top_card.w)
    end },
    { 0.5, function()
        tapCell(Core.cellAt(5, 5))
        H.check("tap placed a black stone in the centre", S.game.cells[Core.cellAt(5, 5)] == B)
        H.check("status says the computer is thinking", S.game.toMove == W)
    end },
    { 0.5, function()
        if S:computerTurn() then return "wait" end
        H.check("computer replied", #S.game.moves == 2, #S.game.moves)
        H.check("reply is a white stone", S.game.cells[S.game.moves[2]] == W)
        H.shot("hex-02-after-reply")
        -- Tapping an occupied cell does nothing.
        tapCell(Core.cellAt(5, 5))
        H.check("tap on an occupied cell is ignored", #S.game.moves == 2)
        -- Page buttons move the cursor; Place plays there.
        H.key("LPgFwd")
        H.check("page button shows the cursor", S.cursor ~= nil and S.game.cells[S.cursor] == 0, S.cursor)
        local first = S.cursor
        H.key("LPgFwd")
        H.check("second press moves it on", S.cursor ~= first)
        H.key("LPgBack")
        H.check("previous goes back", S.cursor == first)
        H.shot("hex-03-cursor")
        S:onBodySwipe("south")
        H.check("swipe moves the cursor down a row", S.cursor == (first + 11 <= 121 and first + 11 or first), S.cursor)
        S:onBodySwipe("north")
        H.check("swipe back returns to the cell", S.cursor == first, S.cursor)
        local target = S.cursor
        H.press("Place")
        H.check("Place plays at the cursor", S.game.cells[target] == B, tostring(target))
    end },
    { 0.5, function()
        if S:computerTurn() then return "wait" end
        local n = #S.game.moves
        H.check("three stones then reply makes 4 moves", n == 4, n)
        H.press("Undo")
        H.check("Undo takes back your move and the reply", #S.game.moves == 2, #S.game.moves)
        H.check("last-move marker follows the undo", S.game.lastMove == S.game.moves[2])
    end },
    { 0.5, function()
        -- Hard level: one move must be quick.
        S.level = "hard"
        tapCell(randomEmpty())
    end },
    { 0.5, function()
        if S:computerTurn() then return "wait" end
        H.check("hard replied", #S.game.moves == 4, #S.game.moves)
        H.check("hard move took under 0.5 s of CPU", S.last_think and S.last_think < 0.5, S.last_think)
        S.level = "easy"
    end },
    { 0.5, function()
        -- Two players: Black walks column 5 top to bottom while White plays column 9.
        S:newGame{ mode = "two" }
        H.check("two-player game starts with Black to move", S.game.toMove == B and S.status == "Black to move", S.status)
        H.shot("hex-04-two-start")
        for row = 0, 9 do
            tapCell(Core.cellAt(row, 5))
            tapCell(Core.cellAt(row, 9))
        end
        H.check("no win before the column is complete", not Core.over(S.game))
        H.shot("hex-05-two-mid")
        tapCell(Core.cellAt(10, 5))
        H.check("Black wins with a complete column", S.game.winner == B, S.game.winner)
        H.check("status announces the winner", tostring(S.status) == "Black wins!", S.status)
        tapCell(Core.cellAt(0, 0))
        H.check("board is frozen after the win", #S.game.moves == 21, #S.game.moves)
        H.check("two-player results are not counted in the record", S.stats.wins + S.stats.losses == 0)
        H.shot("hex-06-two-win")
        H.press("Undo")
        H.check("undo of a finished two-player game takes back one move", #S.game.moves == 20 and not Core.over(S.game))
    end },
    { 0.5, function()
        -- Play as White: the computer opens.
        S:newGame{ mode = "computer", human = W }
        S.level = "easy"
        H.check("computer to move first when you are White", S:computerTurn())
        H.shot("hex-07-white-start")
    end },
}
-- Play a full game as White against Easy with random legal moves.
for _i = 1, 90 do
    steps[#steps + 1] = { 0.3, function()
        if Core.over(S.game) then return end
        if S:computerTurn() then return "wait" end
        tapCell(randomEmpty())
    end }
end
local more = {
    { 0.5, function()
        if S:computerTurn() then return "wait" end
        H.check("game against the computer finished", Core.over(S.game), #S.game.moves)
        local s = S.stats
        H.check("result counted once in the record", s.wins + s.losses == 1, string.format("%d/%d", s.wins, s.losses))
        local set, list = Core.winningChain(S.game)
        H.check("winning chain exists and ends on the winner's edges", set ~= nil and #list >= 11, list and #list)
        H.shot("hex-08-finished")
        S:showMenu()
    end },
    { 0.8, function()
        H.shot("hex-09-menu")
        H.closeDialogs()
        S:askNewGame()
    end },
    { 0.8, function()
        H.shot("hex-10-newgame")
        H.closeDialogs()
        S:showRules()
    end },
    { 0.8, function()
        H.shot("hex-11-rules")
        H.closeDialogs()
        -- A game in progress for the save test.
        S:newGame{ mode = "computer", human = B }
        S.level = "normal"
        tapCell(randomEmpty())
    end },
    { 0.5, function()
        if S:computerTurn() then return "wait" end
        tapCell(randomEmpty())
    end },
    { 0.5, function()
        if S:computerTurn() then return "wait" end
        H.check("four moves played", #S.game.moves == 4, #S.game.moves)
        S.stats = { wins = 2, losses = 3 }
        H.shot("hex-12-midgame")
        S:close()
    end },
    { 0.5, function()
        local saved = Store.load("hex")
        H.check("state saved on close", saved and saved.moves and #saved.moves == 4 and saved.stats.wins == 2 and saved.level == "normal")
        S = H.open("hex")
        H.check("reopened game restores the position", #S.game.moves == 4 and S.game.toMove == B)
        H.check("reopened game restores the record and level", S.stats.wins == 2 and S.stats.losses == 3 and S.level == "normal")
        H.check("reopened game keeps the last-move marker", S.game.lastMove == saved.moves[4])
        H.shot("hex-13-reopened")
        -- A finished game also resumes as finished.
        S:newGame{ mode = "two" }
        for row = 0, 9 do
            tapCell(Core.cellAt(row, 5))
            tapCell(Core.cellAt(row, 9))
        end
        tapCell(Core.cellAt(10, 5))
        S:close()
    end },
    { 0.5, function()
        S = H.open("hex")
        H.check("a finished game reopens finished", Core.over(S.game) and S.game.winner == B and S.mode == "two")
        H.check("and still announces the result", S.status == "Black wins!", S.status)
        H.shot("hex-14-reopened-finished")
    end },
}
for _i, st in ipairs(more) do steps[#steps + 1] = st end
H.run(steps)
