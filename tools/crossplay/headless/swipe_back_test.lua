-- After a link in a book, a swipe to the right goes back to where the reader was (crossplay_reader_ux.lua, rev 3),
-- headless, with the pinned Kinda and Bookshelf loaded as on the Verta, through the real touch zones (a Gesture
-- event, as GestureDetector sends it) and KOReader's own ReaderLink:
--   * the settings step: "Swipe to go back" is switched on where it was never set, left alone where the reader
--     chose (off stays off), not written off a PocketBook, and the step runs once;
--   * the control (setting off, as on his Verta until now): after a link jump a swipe right is a page turn, and
--     the page he came from is not reached;
--   * with it on: one swipe right returns to the page the link was followed from; the next one says the history
--     is empty and stays; the one after is a page turn again; a swipe right with no jump before is a page turn.
-- Run: KO_EXTRA_PLUGINS="<kinda.koplugin> <bookshelf.koplugin>" run.sh swipe_back_test.lua SHOTS 150
local UIManager = require("ui/uimanager")
local DataStorage = require("datastorage")
local ReaderUI = require("apps/reader/readerui")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local Screen = require("device").screen

local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-76s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local function finish()
    io.stderr:write(failed == 0 and "SWIPEBACK PASS\n" or ("SWIPEBACK FAIL " .. failed .. "\n"))
    UIManager:quit()
end
local function waitFor(cond, timeout_s, cb)
    local t0 = os.time()
    local function poll()
        if cond() then return cb(true) end
        if os.time() - t0 > timeout_s then return cb(false) end
        UIManager:scheduleIn(0.2, poll)
    end
    poll()
end

local root = os.getenv("CROSSPLAY_ROOT") or "/home/ubuntu/projects/koreader"
local F = dofile(root .. "/tools/crossplay/dict/fixtures.lua")
local ReaderUX = require("crossplay_reader_ux")

local KEY = "swipe_to_go_back"
local VERTA = { model = "PB635", isPocketBook = function() return true end }
local function state(rev, value)
    G_reader_settings:saveSetting("crossplay_reader_ux_rev", rev)
    if value == nil then G_reader_settings:delSetting(KEY) else G_reader_settings:saveSetting(KEY, value) end
end

UIManager:scheduleIn(2, function()
    -- The settings step ------------------------------------------------------------------------------------------
    state(2, nil)
    check("rev 2, never set: the step runs", ReaderUX.install(VERTA) == true)
    check("rev 2, never set: Swipe to go back is on", G_reader_settings:readSetting(KEY) == true)
    check("marked as rev 3, and it runs once", G_reader_settings:readSetting("crossplay_reader_ux_rev") == 3 and ReaderUX.install(VERTA) == false)
    state(2, false)
    ReaderUX.install(VERTA)
    check("switched off by the reader: stays off", G_reader_settings:readSetting(KEY) == false)
    state(nil, nil)
    ReaderUX.install(VERTA)
    check("a fresh Verta gets it too", G_reader_settings:readSetting(KEY) == true)
    state(2, nil)
    check("not a PocketBook: nothing is written", ReaderUX.install({ model = "emu", isPocketBook = function() return false end }) == false
        and G_reader_settings:readSetting(KEY) == nil)

    -- A book of several pages ------------------------------------------------------------------------------------
    local book = DataStorage:getDataDir() .. "/books/Back Novel.epub"
    require("util").makePath(DataStorage:getDataDir() .. "/books")
    F.epub(book, { title = "Back Novel", subjects = { "Fiction" },
        text = string.rep("The lantern swung over the quiet road while the rain kept on. ", 14) })
    ReaderUI:showReader(book)
    waitFor(function() return ReaderUI.instance and ReaderUI.instance.document and ReaderUI.instance.link
        and ReaderUI.instance.crossplay end, 30, function(opened)
        check("the book opened", opened)
        if not opened then return finish() end
        local rui = ReaderUI.instance
        local doc = rui.document
        UIManager:scheduleIn(1.5, function()
            local pages = doc:getPageCount()
            check("the book has pages to jump over", pages >= 8, tostring(pages))
            if pages < 8 then return finish() end
            check("Kinda is loaded, as on the Verta", package.loaded["kinda/reader"] ~= nil or rui.kinda ~= nil)

            local W, H = Screen:getWidth(), Screen:getHeight()
            local function clearTop()
                while #UIManager._window_stack > 1 and UIManager._window_stack[#UIManager._window_stack].widget ~= rui do
                    UIManager:close(UIManager._window_stack[#UIManager._window_stack].widget)
                end
            end
            -- A swipe to the right across the middle of the page, shaped like GestureDetector's.
            local function swipeRight()
                clearTop()
                local x, y, d = math.floor(W * 0.3), math.floor(H * 0.5), math.floor(W * 0.4)
                UIManager:sendEvent(Event:new("Gesture", { ges = "swipe", direction = "east", distance = d,
                    pos = Geom:new{ x = x, y = y, w = 0, h = 0 }, end_pos = Geom:new{ x = x + d, y = y, w = 0, h = 0 },
                    time = require("ui/time").now() }))
            end
            local function page() return rui:getCurrentPage() end
            -- The place a link on page `from` would lead to: the top of page `to`.
            local function jump(from, to)
                rui.link:onClearLocationStack()
                rui.link:onClearForwardLocationStack()
                rui:handleEvent(Event:new("GotoPage", to))
                local target = doc:getXPointer()
                rui:handleEvent(Event:new("GotoPage", from))
                rui.link:onGotoLink({ xpointer = target })
            end
            local steps = {}
            local function nextStep()
                local s = table.remove(steps, 1)
                if not s then return finish() end -- (with Kinda as home, closing the book first ends the run)
                UIManager:scheduleIn(0.4, s)
            end
            local function add(fn) steps[#steps + 1] = fn end

            add(function()
                G_reader_settings:saveSetting(KEY, false)
                jump(2, 7)
                check("the link jump lands on its page and remembers where it came from", page() == 7 and #rui.link.location_stack == 1,
                    string.format("page=%d stack=%d", page(), #rui.link.location_stack))
                swipeRight()
                UIManager:scheduleIn(0.5, function()
                    check("control (setting off): a swipe right is a page turn, not the way back", page() == 6, tostring(page()))
                    nextStep()
                end)
            end)
            add(function()
                state(2, nil)
                check("the step switches it on", ReaderUX.install(VERTA) == true and G_reader_settings:readSetting(KEY) == true)
                jump(2, 7)
                swipeRight()
                UIManager:scheduleIn(0.5, function()
                    check("with it on: one swipe right returns to the page the link was on", page() == 2, tostring(page()))
                    check("... and the history is used up", #rui.link.location_stack == 0)
                    nextStep()
                end)
            end)
            add(function()
                swipeRight()
                UIManager:scheduleIn(0.5, function()
                    check("the next swipe right stays (KOReader says the history is empty)", page() == 2, tostring(page()))
                    nextStep()
                end)
            end)
            add(function()
                swipeRight()
                UIManager:scheduleIn(0.5, function()
                    check("the one after is a page turn again", page() == 1, tostring(page()))
                    nextStep()
                end)
            end)
            add(function()
                rui.link:onClearLocationStack()
                rui.link.swipe_back_resist = false
                rui:handleEvent(Event:new("GotoPage", 5))
                swipeRight()
                UIManager:scheduleIn(0.5, function()
                    check("no jump before: a swipe right is a plain page turn", page() == 4, tostring(page()))
                    nextStep()
                end)
            end)
            nextStep()
        end)
    end)
end)
