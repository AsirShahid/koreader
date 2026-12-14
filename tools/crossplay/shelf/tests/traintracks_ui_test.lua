-- UI test for Train Tracks in headless KOReader.
--   KO_DISPLAY=:961 tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/traintracks_ui_test.lua <shots dir> 240
-- Plays complete puzzles through taps (Easy and Medium solved square by square), holds, page keys and the footer
-- buttons, checks the win, closes, reopens and confirms an unfinished Hard puzzle comes back exactly.
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local Core = require("shelf/items/traintracks/core")
local Game = require("shelf/items/traintracks/game")
local Store = require("shelf/lib/store")

Store.clear("traintracks")
local S
local before   -- state captured before closing, compared after reopening

local function geo()
    local w, h = S:bodySize()
    return S:boardGeometry(w, h, S.game.puzzle.size), w, h
end

local function squareXY(r, c)
    local g = geo()
    return g.grid_x + (c + 0.5) * g.cell, g.grid_y + (r + 0.5) * g.cell
end

local function tapSquare(r, c)
    local x, y = squareXY(r, c)
    H.tapBody(x, y)
end

local function holdSquare(r, c)
    local x, y = squareXY(r, c)
    H.holdBody(x, y)
end

-- Route squares (non-given) in order of index.
local function routeSquares(game)
    local out = {}
    for i = 0, Core.MAX_CELLS - 1 do
        if game.puzzle.solution[i] ~= 0 and game.puzzle.given[i] == 0 then out[#out + 1] = i end
    end
    return out
end

local function cellOf(i) return Core.rowOf(i), Core.colOf(i) end

local function tapRoute(game, from, to)
    local squares = routeSquares(game)
    for k = from, math.min(to, #squares) do
        local r, c = cellOf(squares[k])
        if game.board.cell[squares[k]] ~= Core.TRACK then tapSquare(r, c) end
    end
    return #squares
end

local function boardSnapshot(game)
    local t = {}
    for i = 0, Core.MAX_CELLS - 1 do t[#t + 1] = game.board.cell[i] .. ":" .. game.board.pin[i] end
    return table.concat(t, ",")
end

local function strayCell(game)
    for i = 0, Core.MAX_CELLS - 1 do
        local r, c = cellOf(i)
        if Core.inside(game.puzzle, r, c) and game.puzzle.solution[i] == 0 and game.board.cell[i] == Core.EMPTY then return i end
    end
end

H.run({
    { 0.5, function()
        local shelf = H.shelf()
        H.check("shelf plugin loaded", shelf ~= nil)
        local found
        for _i, d in ipairs(shelf:items("games")) do if d.id == "traintracks" then found = d end end
        H.check("Train Tracks is listed under Games", found ~= nil and found.title == "Train Tracks")
        shelf:showFolder("games")
    end },
    { 1, function()
        H.shot("tt-00-games-shelf")
        H.closeDialogs()
        S = H.open("traintracks")
        H.check("screen opened", S and S.item_id == "traintracks")
        H.check("first visit opens the new puzzle screen", S.view == "new" and S.game == nil)
        H.check("puzzle is being laid", S.preview == nil and S.deal ~= nil)
        S:startPreview(0, 7)   -- a known seed
    end },
    { 0.3, function()
        if not S.preview then return "wait" end
        H.check("Easy preview landed (6x6)", S.preview.puzzle.size == 6 and S.preview.level == 0)
        H.shot("tt-01-new-easy")
    end },
    { 0.3, function()
        -- Tap the Medium button on the level row.
        local w, h = S:bodySize()
        local L = S:levelRowLayout(w, h)
        H.tapBody(L.x + (L.w + L.gap) * 1 + L.w / 2, L.y + L.h / 2)
        H.check("Medium chosen, a new puzzle is being laid", S.menu_level == 1 and S.preview == nil)
    end },
    { 0.3, function()
        if not S.preview then return "wait" end
        H.check("Medium preview landed (8x8)", S.preview.puzzle.size == 8)
        H.shot("tt-02-new-medium")
        -- Tapping the same difficulty deals a different puzzle.
        local first_seed = S.preview.seed
        local w, h = S:bodySize()
        local L = S:levelRowLayout(w, h)
        H.tapBody(L.x + (L.w + L.gap) * 1 + L.w / 2, L.y + L.h / 2)
        H.check("tapping the chosen level deals again", S.preview == nil)
        S.first_seed = first_seed
    end },
    { 0.3, function()
        if not S.preview then return "wait" end
        H.check("a different Medium puzzle", S.preview.seed ~= S.first_seed)
        -- Easy again for the first game, with a known seed.
        S:startPreview(0, 7)
    end },
    { 0.3, function()
        if not S.preview then return "wait" end
        -- How to play: four pages, by button and by page keys.
        H.press("How to play")
    end },
    { 0.8, function()
        H.check("how to play opened on page 1", S.view == "howto" and S.how_page == 1)
        H.shot("tt-03-howto-1")
        H.key("LPgFwd")
    end },
    { 0.8, function()
        H.check("forward key turns the page", S.how_page == 2)
        H.shot("tt-04-howto-2")
        H.press("Next")
    end },
    { 0.8, function()
        H.check("Next button turns the page", S.how_page == 3)
        H.shot("tt-05-howto-3")
        H.key("LPgFwd")
    end },
    { 0.8, function()
        H.check("on page 4", S.how_page == 4)
        H.shot("tt-06-howto-4")
        H.key("LPgBack")
    end },
    { 0.8, function()
        H.check("back key turns back", S.how_page == 3)
        H.key("LPgFwd")
    end },
    { 0.8, function()
        H.press("Got it")
    end },
    { 0.8, function()
        H.check("Got it returns to the new puzzle screen with the puzzle still there", S.view == "new" and S.preview ~= nil and S.preview.seed == 7)
        H.press("Play puzzle")
    end },
    { 0.8, function()
        H.check("Play puzzle opens the board", S.view == "board" and S.game and not S.game.solved and S.game.puzzle.size == 6)
        H.check("preview became the game", S.preview == nil and S.game.seed == 7)
        H.shot("tt-07-board-start")
        S.easy_start = boardSnapshot(S.game)
        S.n_route = tapRoute(S.game, 1, 4)
    end },
    { 0.5, function()
        local squares = routeSquares(S.game)
        local laid = 0
        for k = 1, 4 do if S.game.board.cell[squares[k]] == Core.TRACK then laid = laid + 1 end end
        H.check("taps lay track on the squares tapped", laid == math.min(4, #squares), laid)
        H.check("an unsolved puzzle is not solved by a few taps", not S.game.solved)
        -- A stray square: tap through the piece cycle.
        S.stray = strayCell(S.game)
        local r, c = cellOf(S.stray)
        S.stray_rc = { r, c }
        tapSquare(r, c)
        H.check("first tap lays track with an automatic piece", S.game.board.cell[S.stray] == Core.TRACK and S.game.board.pin[S.stray] == 0)
        tapSquare(r, c)
        H.check("second tap leaves the piece undecided", S.game.board.pin[S.stray] == Core.PIN_UNKNOWN)
        for k = 0, 5 do
            tapSquare(r, c)
            H.check("tap " .. (k + 3) .. " gives piece " .. k, S.game.board.pin[S.stray] == Core.PIECES[k])
        end
        tapSquare(r, c)
        H.check("after the last piece it is undecided again", S.game.board.pin[S.stray] == Core.PIN_UNKNOWN)
        -- A hold clears, a second hold crosses.
        holdSquare(r, c)
        H.check("hold on track clears it", S.game.board.cell[S.stray] == Core.EMPTY)
        holdSquare(r, c)
        H.check("hold on empty crosses it", S.game.board.cell[S.stray] == Core.CROSS)
        tapSquare(r, c)
        H.check("tap on a cross lays undecided track", S.game.board.cell[S.stray] == Core.TRACK and S.game.board.pin[S.stray] == Core.PIN_UNKNOWN)
    end },
    { 0.5, function()
        -- Undo and redo with the page keys.
        local snap = boardSnapshot(S.game)
        H.key("LPgBack")
        H.check("back key undoes", boardSnapshot(S.game) ~= snap and S.game.board.cell[S.stray] == Core.CROSS)
        H.key("LPgFwd")
        H.check("forward key redoes", boardSnapshot(S.game) == snap)
        -- Check flags the stray track.
        H.press("Check")
        H.check("Check flags the stray square and says how many are wrong", S.notice ~= nil and S.notice:find("^%d+ wrong$") ~= nil and S.game.marked[S.stray] == 1 and S.game.checks == 1, tostring(S.notice))
    end },
    { 0.5, function()
        H.shot("tt-08-board-check")
        -- A hint lays a correct square.
        local hints = S.game.hints
        H.press("Hint")
        H.check("Hint counted and shown", S.game.hints == hints + 1 and S.hint_cell ~= nil and S.notice == "Hint 1", tostring(S.notice))
        H.check("the hint square is track on the route", S.game.puzzle.solution[S.hint_cell] ~= 0 and S.game.board.cell[S.hint_cell] == Core.TRACK)
    end },
    { 0.5, function()
        H.shot("tt-09-board-hint")
        S:showMenu()
    end },
    { 0.8, function()
        H.shot("tt-10-menu")
        H.closeDialogs()
        -- Take the stray square back (hold twice: clear, then cross) and finish the route by taps.
        local r, c = table.unpack(S.stray_rc)
        holdSquare(r, c)
        H.check("stray track cleared", S.game.board.cell[S.stray] == Core.EMPTY)
        tapRoute(S.game, 1, S.n_route)
    end },
    { 0.8, function()
        H.check("every route square laid solves the puzzle", S.game.solved == true)
        H.check("status says solved", tostring(S.status):find("Solved") ~= nil, S.status)
        H.check("solved board shows only the route", (function()
            for i = 0, Core.MAX_CELLS - 1 do
                if (S.game.board.cell[i] == Core.TRACK) ~= (S.game.puzzle.solution[i] ~= 0) then return false end
            end
            return true
        end)())
        H.shot("tt-11-solved-easy")
        local before_tap = boardSnapshot(S.game)
        tapSquare(0, 0)
        H.check("taps do nothing on a solved board", boardSnapshot(S.game) == before_tap)
        H.press("New puzzle")
    end },
    { 0.8, function()
        H.check("New puzzle goes to the new puzzle screen on the same level", S.view == "new" and S.menu_level == 0)
        local saved = Store.load("traintracks")
        H.check("the solved game was saved", saved and saved.text and saved.text:find("^6 0 1 0 0") ~= nil, saved and saved.text and saved.text:sub(1, 30))
    end },
    { 0.3, function()
        if not S.preview then return "wait" end
        -- Medium, solved by taps too.
        S:startPreview(1, 11)
    end },
    { 0.3, function()
        if not S.preview then return "wait" end
        H.press("Play puzzle")
    end },
    { 0.8, function()
        H.check("Medium board (8x8)", S.view == "board" and S.game.puzzle.size == 8)
        S.n_route = tapRoute(S.game, 1, 1000)
    end },
    { 0.8, function()
        H.check("Medium solved through taps", S.game.solved == true)
        H.check("clean win recorded", S.game.hints == 0 and S.game.checks == 0)
        H.shot("tt-12-solved-medium")
        H.press("New puzzle")
    end },
    { 0.3, function()
        if not S.preview then return "wait" end
        H.check("front door after a solve is the new puzzle screen", S.view == "new")
        H.shot("tt-13-new-after-solve")
        -- Hard, left unfinished.
        local w, h = S:bodySize()
        local L = S:levelRowLayout(w, h)
        H.tapBody(L.x + (L.w + L.gap) * 2 + L.w / 2, L.y + L.h / 2)
        H.check("Hard chosen", S.menu_level == 2)
    end },
    { 0.3, function()
        if not S.preview then return "wait" end
        H.check("Hard preview landed (10x10)", S.preview.puzzle.size == 10)
        H.shot("tt-14-new-hard")
        H.press("Play puzzle")
    end },
    { 0.8, function()
        H.check("Hard board", S.view == "board" and S.game.puzzle.size == 10)
        H.shot("tt-15-hard-start")
        local n = tapRoute(S.game, 1, 14)
        local r, c = cellOf(strayCell(S.game))
        holdSquare(r, c)   -- cross
        local r2, c2 = cellOf(routeSquares(S.game)[20])
        tapSquare(r2, c2)
        tapSquare(r2, c2)  -- undecided piece
        H.check("Hard board has moves on it", #S.game.board.history.moves >= 10)
        H.check("an undecided piece on the board", S.game.board.pin[routeSquares(S.game)[20]] == Core.PIN_UNKNOWN)
        H.press("Check")
        H.shot("tt-16-hard-mid")
        before = {
            snap = boardSnapshot(S.game), seed = S.game.seed, attempt = S.game.attempt, moves = #S.game.board.history.moves,
            cursor = S.game.board.history.cursor, checks = S.game.checks, marked = 0, level = S.game.level,
        }
        for i = 0, Core.MAX_CELLS - 1 do before.marked = before.marked + S.game.marked[i] end
        S:close()
    end },
    { 0.5, function()
        local saved = Store.load("traintracks")
        H.check("unfinished game saved on close", saved and saved.text ~= nil)
        S = H.open("traintracks")
        H.check("reopening puts you back on the board", S.view == "board" and S.game ~= nil and not S.game.solved)
        H.check("same puzzle comes back (level, seed, attempt)", S.game.level == before.level and S.game.seed == before.seed and S.game.attempt == before.attempt)
        H.check("same squares and pieces come back", boardSnapshot(S.game) == before.snap)
        H.check("undo history comes back", #S.game.board.history.moves == before.moves and S.game.board.history.cursor == before.cursor)
        H.check("CHECK count and flags come back", S.game.checks == before.checks)
        local marked = 0
        for i = 0, Core.MAX_CELLS - 1 do marked = marked + S.game.marked[i] end
        H.check("CHECK flags kept", marked == before.marked, marked .. " vs " .. before.marked)
        H.shot("tt-17-reopened-hard")
        H.key("LPgBack")
        H.check("undo works after a reload", #S.game.board.history.moves == before.moves and S.game.board.history.cursor == before.cursor - 1)
        H.key("LPgFwd")
        H.check("redo works after a reload", boardSnapshot(S.game) == before.snap)
    end },
    { 0.5, function()
        -- Back walks toward the front door: board, then the start screen, then out.
        H.key("Back")
    end },
    { 0.8, function()
        H.check("Back from the board goes to the start screen", S.view == "menu")
        H.shot("tt-18-start-screen")
        -- Tapping the picture continues.
        local w, h = S:bodySize()
        H.tapBody(w / 2, h / 2)
    end },
    { 0.8, function()
        H.check("tapping the picture continues the puzzle", S.view == "board" and boardSnapshot(S.game) == before.snap)
        H.press("Hint")
        H.check("a hint on the Hard board adds track", S.game.hints == 1 and S.hint_cell ~= nil)
        H.key("Back")
    end },
    { 0.8, function()
        H.check("on the start screen again", S.view == "menu")
        S:showMenu()
    end },
    { 0.8, function()
        H.shot("tt-19-start-menu")
        H.closeDialogs()
        S:close()
    end },
    { 0.5, function()
        S = H.open("traintracks")
        H.check("left on the start screen, the game reopens there", S.view == "menu" and S.game ~= nil and not S.game.solved)
        H.press("Continue")
    end },
    { 0.8, function()
        H.check("Continue opens the board with the hint kept", S.view == "board" and S.game.hints == 1)
        H.key("Back")
    end },
    { 0.8, function()
        -- New puzzle from the start screen leaves the saved puzzle alone until Play puzzle.
        H.press("New puzzle")
    end },
    { 0.3, function()
        if not S.preview then return "wait" end
        H.check("new puzzle screen over an unfinished game", S.view == "new" and S.game ~= nil and not S.game.solved)
        local seed = S.game.seed
        H.key("Back")
        H.check("Back from the new puzzle screen goes to the start screen and keeps the puzzle", S.view == "menu" and S.game.seed == seed)
        H.key("Back")
    end },
    { 1, function()
        -- Back from the front door closes the game.
        local gone = H.top() ~= S
        H.check("Back from the front door leaves the game", gone, tostring(H.top() and H.top().name))
        local saved = Store.load("traintracks")
        H.check("the unfinished game is still saved", saved and saved.text and saved.text:find("^6 %d 1") ~= nil)
    end },
})
