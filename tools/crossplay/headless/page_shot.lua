-- One reading page at 1072x1448, for composing menu mockups.
-- Run: KO_TEST_BOOK=/path/book.epub tools/crossplay/headless/run.sh tools/crossplay/headless/page_shot.lua SHOTS 90
local UIManager = require("ui/uimanager")
local Screen = require("device").screen
local DataStorage = require("datastorage")
local lfs = require("libs/libkoreader-lfs")
local ReaderUI = require("apps/reader/readerui")

local function closeDialogs()
    local stack = UIManager._window_stack
    if not stack then return end
    for i = #stack, 1, -1 do
        local w = stack[i] and stack[i].widget
        if w and not w.cropping_widget and not (ReaderUI.instance and w == ReaderUI.instance) then
            pcall(function() UIManager:close(w) end)
        end
    end
end

UIManager:scheduleIn(2.0, function()
    local dir = DataStorage:getDataDir() .. "/books"
    local book
    for f in lfs.dir(dir) do
        if f:sub(-5):lower() == ".epub" then book = dir .. "/" .. f break end
    end
    if not book then
        io.stderr:write("PAGE no book\n")
        UIManager:quit()
        return
    end
    ReaderUI:showReader(book)
    UIManager:scheduleIn(4.0, function()
        closeDialogs()
        -- a text page, not the cover
        local Event = require("ui/event")
        local ui = ReaderUI.instance
        if ui then
            ui:handleEvent(Event:new("GotoPage", 20))
        end
        UIManager:scheduleIn(3.0, function()
            closeDialogs()
            Screen:shot((os.getenv("KO_SHOTS") or ".") .. "/page.png")
            io.stderr:write("PAGE shot\n")
            UIManager:quit()
        end)
    end)
end)
