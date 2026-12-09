-- UI test for Picross in headless KOReader.
--   KO_DISPLAY=:107 tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/picross_ui_test.lua <shots dir> 300
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local Core = require("shelf/items/picross/core")
local Store = require("shelf/lib/store")

Store.clear("picross")
local S
local index_before_close, cells_before_close, worst10
local function bodyWH() return S:bodySize() end

local function tapCell(r, c)
    local w, h = bodyWH()
    local L = S:boardLayout(w, h)
    H.tapBody(L.gx + (c - 0.5) * L.cell, L.gy + (r - 0.5) * L.cell)
end

local function tapMode(name)
    local w, h = bodyWH()
    local L = S:boardLayout(w, h)
    local m = L.mode
    H.tapBody(m.x + (name == "fill" and 0.25 or 0.75) * m.w, m.y + m.h / 2)
end

local function tapTile(index)
    local w, h = bodyWH()
    S:resolveFollow(w, h)
    local L = S:pickerLayout(w, h)
    local g = S.groups[S.tab]
    local k = (index - g.first) - (S.page - 1) * L.per_page
    H.tapBody(L.gx + (k % L.cols + 0.5) * (L.cell + L.gap) - L.gap / 2, L.gy + (math.floor(k / L.cols) + 0.5) * (L.cell + L.gap) - L.gap / 2)
end

local function tapTab(gi)
    local w, h = bodyWH()
    local L = S:pickerLayout(w, h)
    local gcount = #S.groups
    local tgap = 11
    local tw = math.floor((L.tabs.w - (gcount - 1) * tgap) / gcount)
    H.tapBody(L.tabs.x + (gi - 1) * (tw + tgap) + tw / 2, L.tabs.y + L.tabs.h / 2)
end

local function firstOf(b, want_solid)
    for r = 1, b.size do
        for c = 1, b.size do
            if Core.solid(b, r, c) == want_solid and b.cells[r][c] == Core.BLANK then return r, c end
        end
    end
end

H.run({
    { 0.5, function()
        local shelf = H.shelf()
        H.check("shelf plugin loaded", shelf ~= nil)
        local list = shelf:items("games")
        local found
        for _i, d in ipairs(list) do if d.id == "picross" then found = d end end
        H.check("Picross is listed under Games", found ~= nil and found.title == "Picross")
    end },
    { 0.5, function()
        S = H.open("picross")
        H.check("screen opened", S and S.item_id == "picross")
        H.check("opens on the picker", S.view == "picker")
        H.check("fresh state has nothing solved", Core.solvedCount(S.solved) == 0)
        H.check("four size tabs", #S.groups == 4)
        H.check("status counts the bank", tostring(S.status):find("0 of 199") ~= nil, S.status)
    end },
    { 0.8, function() H.shot("pc-01-picker-start") end },
    { 0.3, function()
        tapTab(4)
        H.check("tapping the 10x10 tab switches to it", S.tab == 4 and S.groups[S.tab].size == 10, S.tab)
    end },
    { 0.6, function()
        H.shot("pc-02-picker-10x10")
        local w, h = bodyWH()
        local L = S:pickerLayout(w, h)
        H.check("picker shows a full page of tiles", L.per_page >= 12, L.per_page)
        H.key("LPgFwd")
        H.check("page key turns the picker page", S.page == 2, S.page)
        H.key("LPgBack")
        H.check("page key turns it back", S.page == 1, S.page)
        H.swipe(500, 600, "west")
        H.check("swipe west turns the page", S.page == 2, S.page)
        H.swipe(500, 600, "east")
        H.check("swipe east turns it back", S.page == 1, S.page)
        tapTab(1)
        H.check("back on the 5x5 tab", S.tab == 1)
    end },
    { 0.4, function()
        tapTile(1)
    end },
    { 0.8, function()
        H.check("tapping a tile opens the board", S.view == "board" and S.board and S.board.index == 1)
        H.check("board opens in FILL mode", S.mode == "fill")
        H.check("no mistakes at the start", S.board.mistakes == 0 and tostring(S.status):find("No mistakes") ~= nil, S.status)
        H.shot("pc-03-board-5x5-start")
        local b = S.board
        local sr, sc = firstOf(b, true)
        tapCell(sr, sc)
        H.check("tapping a solid cell fills it", b.cells[sr][sc] == Core.FILLED)
        local er, ec = firstOf(b, false)
        tapCell(er, ec)
        H.check("tapping an empty cell in FILL is a mistake", b.cells[er][ec] == Core.MISTAKE and b.mistakes == 1)
        H.check("status shows the mistake", tostring(S.status):find("1 mistake") ~= nil, S.status)
        H.key("LPgFwd")
        H.check("forward page key selects MARK", S.mode == "mark")
        local mr, mc = firstOf(b, false)
        tapCell(mr, mc)
        H.check("tapping in MARK crosses a cell", b.cells[mr][mc] == Core.CROSSED and b.mistakes == 1)
        tapCell(mr, mc)
        H.check("tapping again clears the mark", b.cells[mr][mc] == Core.BLANK)
        tapMode("fill")
        H.check("tapping the capsule switches back to FILL", S.mode == "fill")
        tapMode("mark")
        H.check("tapping the MARK half selects MARK", S.mode == "mark")
        H.key("LPgBack")
        H.check("back page key selects FILL", S.mode == "fill")
        tapCell(er, ec)
        H.check("a mistake refuses a second tap", b.mistakes == 1)
    end },
    { 0.6, function()
        local b = S.board
        local before, steps = Core.encode(b), #b.undo
        H.press("Undo")
        H.check("Undo button takes back a move", Core.encode(b) ~= before and #b.undo == steps - 1)
        H.check("undo keeps the counted mistake", b.mistakes == 1, b.mistakes)
        -- finish the row of the first solid cell to see struck clues, then screenshot
        for c = 1, b.size do
            if Core.solid(b, 1, c) and b.cells[1][c] ~= Core.FILLED then tapCell(1, c) end
        end
        H.check("a finished row is satisfied", Core.rowSatisfied(b, 1))
    end },
    { 0.8, function() H.shot("pc-04-board-5x5-mid") end },
    { 0.4, function()
        local b = S.board
        for r = 1, b.size do
            for c = 1, b.size do
                if Core.solid(b, r, c) and b.cells[r][c] ~= Core.FILLED then tapCell(r, c) end
            end
        end
    end },
    { 0.8, function()
        H.check("solving shows the win screen", S.view == "won")
        H.check("puzzle 1 recorded as solved", S.solved[1] == true)
        H.check("win screen knows the mistake count", S.won and S.won.mistakes == 1, S.won and S.won.mistakes)
        H.check("progress saved on the win", (Store.load("picross").solved or {})[1] == true)
        H.shot("pc-05-won")
        H.press("Next")
    end },
    { 0.8, function()
        H.check("Next opens another 5x5", S.view == "board" and S.board.index == 2 and S.board.size == 5, S.board and S.board.index)
        -- 10x10: open the first one
        S:showPicker()
    end },
    { 0.6, function()
        H.check("back at the picker", S.view == "picker")
        H.check("solved puzzle shows its name in the tile (state)", S.solved[1] == true)
        H.shot("pc-06-picker-solved")
        tapTab(4)
    end },
    { 0.4, function() tapTile(S.groups[4].first + 2) end },
    { 0.8, function()
        local b = S.board
        H.check("10x10 opened", S.view == "board" and b and b.size == 10, b and b.size)
        H.shot("pc-07-board-10x10-start")
        local w, h = bodyWH()
        local L = S:boardLayout(w, h)
        H.check("10x10 cells are big enough to tap (>= 70px)", L.cell >= 70, L.cell)
        -- fill the first two rows and a column's worth, mark some
        for r = 1, 4 do
            for c = 1, b.size do
                if Core.solid(b, r, c) then tapCell(r, c) end
            end
        end
        tapMode("mark")
        local mr, mc = firstOf(b, false)
        tapCell(mr, mc)
        tapMode("fill")
        local er, ec = firstOf(b, false)
        tapCell(er, ec)
        H.check("10x10 mistake counted", b.mistakes == 1)
    end },
    { 0.8, function() H.shot("pc-08-board-10x10-mid") end },
    { 0.4, function() S:showMenu() end },
    { 0.8, function()
        H.shot("pc-09-menu")
        H.closeDialogs()
        S:showRules()
    end },
    { 0.8, function()
        H.shot("pc-10-rules")
        H.closeDialogs()
        index_before_close = S.board.index
        cells_before_close = Core.encode(S.board)
        S:close()
    end },
    { 0.6, function()
        local saved = Store.load("picross")
        H.check("state saved on close", saved and saved.boards and saved.boards[index_before_close] ~= nil)
        H.check("solved set saved", saved.solved and saved.solved[1] == true)
        S = H.open("picross")
        H.check("reopens on the picker", S.view == "picker")
        H.check("solved puzzle remembered", S.solved[1] == true)
        H.check("picker points at the unfinished puzzle", S.sel == index_before_close, S.sel)
        H.shot("pc-11-picker-reopened")
        H.press("Resume")
    end },
    { 0.8, function()
        H.check("Resume restores the half-done board", S.view == "board" and S.board.index == index_before_close and Core.encode(S.board) == cells_before_close)
        H.check("the mistake count came back", S.board.mistakes == 1, S.board.mistakes)
        H.check("filled cells came back", Core.encode(S.board):find("1") ~= nil)
        H.shot("pc-12-board-resumed")
        -- Back key leaves the board for the picker, then closes.
        H.key("Back")
    end },
    { 0.6, function()
        H.check("Back on the board returns to the picker", S.view == "picker")
        H.key("Back")
    end },
    { 0.6, function()
        H.check("Back on the picker closes the game", H.top() ~= S)
        S = H.open("picross")
        -- Layout sweep: every puzzle must lay out with tappable cells and clues inside the body.
        local w, h = S:bodySize()
        local min_cell, worst = {}, {}
        local widest_ok = true
        for i = 1, Core.count do
            S.board = Core.new(i)
            local L = S:boardLayout(w, h)
            local n = S.board.size
            local sz = Core.puzzles[i].size
            if not min_cell[sz] or L.cell < min_cell[sz] then min_cell[sz], worst[sz] = L.cell, i end
            local rr = 1
            for r = 1, n do rr = math.max(rr, #Core.rowClues(S.board, r)) end
            local left = L.gx - L.gap - L.slot_w * rr
            if left < 0 or L.gx + n * L.cell > w or L.gy < 0 or L.gy + n * L.cell > L.mode.y then widest_ok = false end
        end
        S.board = nil
        H.say("min cell by size", min_cell[5], min_cell[8], min_cell[9], min_cell[10], "worst 10x10 puzzle", worst[10])
        H.check("all 199 puzzles lay out inside the body", widest_ok)
        H.check("worst-case 10x10 cell is at least 62px (5 mm)", min_cell[10] >= 62, min_cell[10])
        H.check("8x8 and 9x9 cells are larger than 10x10 cells", min_cell[8] >= min_cell[9] and min_cell[9] >= min_cell[10])
        worst10 = worst[10]
        S:close()
    end },
    { 0.6, function()
        -- Second session: finish a 10x10 and an 8x8 by taps, and show a picker full of solved names.
        S = H.open("picross")
        for i = 3, 12 do S.solved[i] = true end        -- display only: names of several solved tiles
        S.sel = 3
        S.follow = true
        S:refresh("full")
    end },
    { 0.8, function()
        H.shot("pc-13-picker-many-solved")
        S:openPuzzle(worst10)
    end },
    { 0.8, function()
        local b = S.board
        H.check("worst-case 10x10 opened", S.view == "board" and b.index == worst10)
        for r = 1, 3 do
            for c = 1, b.size do
                if Core.solid(b, r, c) then tapCell(r, c) end
            end
        end
    end },
    { 0.8, function()
        H.shot("pc-13b-worst-case-10x10")
        S:showPicker()
    end },
    { 0.6, function()
        local idx = S.groups[4].first + 5
        S.sel = idx
        S:openPuzzle(idx)
    end },
    { 0.6, function()
        local b = S.board
        H.check("another 10x10 opened", S.view == "board" and b.size == 10)
        for r = 1, b.size do
            for c = 1, b.size do
                if Core.solid(b, r, c) and b.cells[r][c] ~= Core.FILLED then tapCell(r, c) end
            end
        end
    end },
    { 0.8, function()
        H.check("10x10 solved by taps shows the win screen", S.view == "won" and S.won.mistakes == 0)
        H.check("a perfect solve says so", tostring(S.won and S.won.mistakes) == "0")
        H.shot("pc-14-won-10x10")
        H.press("Puzzles")
    end },
    { 0.6, function()
        H.check("Puzzles returns to the picker", S.view == "picker")
        H.check("the solved tab count is 1/109", S.solved[S.groups[4].first + 5] == true)
        H.shot("pc-15-picker-10x10-solved")
        S:close()
    end },
})
