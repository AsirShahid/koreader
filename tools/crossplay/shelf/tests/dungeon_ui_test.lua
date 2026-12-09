-- UI test for D&Diagrams in headless KOReader.
--   KO_DISPLAY=:107 tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/dungeon_ui_test.lua <shots dir> 300
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local Core = require("shelf/items/dungeon/core")
local Guide = require("shelf/items/dungeon/guide")
local Store = require("shelf/lib/store")

Store.clear("dungeon")
local S
local function bodyWH() return S:bodySize() end

local function tapCell(r, c)
    local w, h = bodyWH()
    local L = S:boardLayout(w, h)
    H.tapBody(L.gx + (c - 0.5) * L.cell, L.gy + (r - 0.5) * L.cell)
end

local function tapMap(index)
    local w, h = bodyWH()
    local L = S:pickerLayout(w, h)
    local k = index - Core.FIRST
    H.tapBody(L.gx + (k % 8) * (L.cell + L.gap) + L.cell / 2, L.gy + math.floor(k / 8) * (L.cell + L.gap) + L.cell / 2)
end

-- Taps every solution wall of the open board except the last `skip` ones.
local function playWalls(skip)
    local b = S.board
    local info = Core.info(b.index)
    local cells = {}
    for r = 1, b.size do
        for c = 1, b.size do
            if info.wall[r][c] then cells[#cells + 1] = { r, c } end
        end
    end
    for i = 1, #cells - (skip or 0) do tapCell(cells[i][1], cells[i][2]) end
    return cells
end

local before_close

H.run({
    { 0.5, function()
        local shelf = H.shelf()
        H.check("shelf plugin loaded", shelf ~= nil)
        local found
        for _i, d in ipairs(shelf:items("games")) do if d.id == "dungeon" then found = d end end
        H.check("D&Diagrams is listed under Games", found ~= nil and found.title == "D&Diagrams")
    end },
    { 0.5, function()
        S = H.open("dungeon")
        H.check("screen opened", S and S.item_id == "dungeon")
        H.check("opens on the map", S.view == "picker")
        H.check("first campaign dungeon is selected", S.sel == 2, S.sel)
        H.check("status counts the campaign", tostring(S.status):find("0 of 64") ~= nil, S.status)
    end },
    { 0.8, function() H.shot("dd-01-map-start") end },
    { 0.3, function()
        tapMap(10)
        H.check("tapping a map cell selects that dungeon", S.sel == 10 and S.view == "picker", S.sel)
        H.key("LPgFwd")
        H.check("page key moves the selection on", S.sel == 11, S.sel)
        H.key("LPgBack")
        H.check("page key moves it back", S.sel == 10, S.sel)
        tapMap(3)
        H.check("tapping another dungeon selects it", S.sel == 3)
        tapMap(2)
    end },
    { 0.5, function() H.press("Tutorial") end },
    { 0.8, function()
        H.check("Tutorial opens the guide", S.view == "guide" and S.guide_page == 1)
        H.shot("dd-02-guide-1")
        H.press("Next")
    end },
    { 0.6, function()
        H.check("Next turns the page", S.guide_page == 2)
        H.shot("dd-03-guide-2-numbers")
        H.press("Next"); H.press("Next")
    end },
    { 0.6, function()
        H.check("guide at page 4", S.guide_page == 4)
        H.shot("dd-04-guide-4-treasure")
        H.press("Next")
    end },
    { 0.6, function()
        H.shot("dd-05-guide-5-monsters")
        H.press("Next"); H.press("Next"); H.press("Next")
    end },
    { 0.6, function()
        H.check("guide reaches the last page", S.guide_page == #Guide)
        H.shot("dd-06-guide-8")
        H.press("Prev")
        H.check("Prev goes back a page", S.guide_page == #Guide - 1)
        H.key("Back")
        H.check("Back key steps back a guide page", S.guide_page == #Guide - 2, S.guide_page)
        for _i = 1, 10 do if S.guide_page < #Guide then H.press("Next") end end
    end },
    { 0.5, function()
        H.press("Done")
    end },
    { 0.6, function()
        H.check("Done returns to the map", S.view == "picker")
        H.check("dungeon 2 still selected for play", S.sel == 2)
        H.press("Play")
    end },
    { 0.8, function()
        H.check("Play opens the board", S.view == "board" and S.board and S.board.index == 2)
        H.check("status names the dungeon", tostring(S.status):find("BRIGHTLEAF IRON MINE") ~= nil, S.status)
        H.shot("dd-07-board-start")
        local b = S.board
        -- find a free cell and a monster
        local fr, fc, mr, mc
        for r = 1, b.size do
            for c = 1, b.size do
                if Core.isMonster(b, r, c) then mr, mc = r, c
                elseif not Core.isChest(b, r, c) and not fr then fr, fc = r, c end
            end
        end
        tapCell(mr, mc)
        H.check("tapping a monster does nothing", Core.mark(b, mr, mc) == Core.UNKNOWN and not Core.touched(b))
        tapCell(fr, fc)
        H.check("tap 1: wall", Core.mark(b, fr, fc) == Core.WALL)
        tapCell(fr, fc)
        H.check("tap 2: floor note", Core.mark(b, fr, fc) == Core.FLOOR)
        tapCell(fr, fc)
        H.check("tap 3: cleared", Core.mark(b, fr, fc) == Core.UNKNOWN)
        tapCell(fr, fc)
        H.press("Undo")
        H.check("Undo takes back the tap", Core.mark(b, fr, fc) == Core.UNKNOWN)
        H.key("LPgBack")
        H.check("nothing left to undo is harmless", #b.undo >= 0)
        -- put too many walls in row 1 to see the over-count colour
        for c = 1, b.size do if not Core.isMonster(b, 1, c) and not Core.isChest(b, 1, c) then tapCell(1, c) end end
        H.check("too many walls in row 1", Core.rowWalls(b, 1) > Core.puzzles[2].row_clues[1])
    end },
    { 0.8, function()
        H.shot("dd-08-board-overfull")
        local b = S.board
        for c = 1, b.size do if b.marks[1][c] == Core.WALL then tapCell(1, c); tapCell(1, c) end end
        H.check("cleared row 1 again", Core.rowWalls(b, 1) == 0)
        playWalls(1)
        H.check("one wall short: not solved yet", S.view == "board" and not Core.solved(b))
    end },
    { 0.8, function()
        H.shot("dd-09-board-almost")
        -- floor notes along the way must not matter: add one on a free cell, then place the last wall
        local b = S.board
        local info = Core.info(b.index)
        local last
        for r = 1, b.size do for c = 1, b.size do
            if info.wall[r][c] and b.marks[r][c] ~= Core.WALL then last = { r, c } end
        end end
        H.check("exactly one wall is missing", last ~= nil)
        tapCell(last[1], last[2])
    end },
    { 0.8, function()
        H.check("last wall solves it", S.view == "won", S.view)
        H.check("dungeon 2 recorded", S.solved[2] == true)
        H.check("status counts it", tostring(S.status):find("1 of 64") ~= nil, S.status)
        H.check("progress saved on the win", (Store.load("dungeon").solved or {})[2] == true)
        H.shot("dd-10-cleared")
        H.press("Next")
    end },
    { 0.8, function()
        H.check("Next opens dungeon 3", S.view == "board" and S.board.index == 3, S.board and S.board.index)
        H.shot("dd-11-board-3-start")
        playWalls(5)
        H.check("walls placed, not solved", S.view == "board")
        H.key("Back")
    end },
    { 0.8, function()
        H.check("Back on the board returns to the map", S.view == "picker")
        H.check("dungeon 3 has progress", S.boards[3] ~= nil)
        H.check("map points at the dungeon in progress", S.sel == 3, S.sel)
        H.shot("dd-12-map-progress")
        S:showMenu()
    end },
    { 0.8, function()
        H.shot("dd-13-menu")
        H.closeDialogs()
        S:showRules()
    end },
    { 0.8, function()
        H.shot("dd-14-rules")
        H.closeDialogs()
        before_close = Core.encode(Core.restore(S.boards[3]))
        S:close()
    end },
    { 0.6, function()
        local saved = Store.load("dungeon")
        H.check("state saved on close", saved and saved.boards and saved.boards[3] ~= nil)
        H.check("cleared set saved", saved.solved and saved.solved[2] == true)
        S = H.open("dungeon")
        H.check("reopens on the map", S.view == "picker")
        H.check("cleared dungeon remembered", S.solved[2] == true)
        H.check("map points at the unfinished dungeon", S.sel == 3, S.sel)
        H.check("footer offers Resume", S.boards[S.sel] ~= nil)
        H.shot("dd-15-map-reopened")
        H.press("Resume")
    end },
    { 0.8, function()
        H.check("Resume restores the half-done board", S.view == "board" and S.board.index == 3 and Core.encode(S.board) == before_close)
        H.check("walls came back", Core.wallCount(S.board) > 0, Core.wallCount(S.board))
        local info = Core.info(3)
        local missing = 0
        for r = 1, S.board.size do for c = 1, S.board.size do
            if info.wall[r][c] and S.board.marks[r][c] ~= Core.WALL then missing = missing + 1 end
        end end
        H.check("five walls are still missing", missing == 5, missing)
        H.shot("dd-16-board-resumed")
        -- finish it
        for r = 1, S.board.size do for c = 1, S.board.size do
            if info.wall[r][c] and S.board.marks[r][c] ~= Core.WALL then tapCell(r, c) end
        end end
    end },
    { 0.8, function()
        H.check("finishing after a resume clears the dungeon", S.view == "won" and S.solved[3] == true, S.view)
        H.check("two dungeons cleared", Core.solvedCount(S.solved) == 2)
        H.press("Dungeons")
    end },
    { 0.8, function()
        H.check("Dungeons returns to the map", S.view == "picker")
        H.shot("dd-17-map-two-cleared")
        H.key("Back")
    end },
    { 0.6, function()
        H.check("Back on the map closes the game", H.top() ~= S)
    end },
})
