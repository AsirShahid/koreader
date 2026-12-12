-- Kinda's "one layout for every book" must not wipe the layout of books set up before Kinda arrived.
-- Two KOReader starts on one KO_HOME (tools/crossplay/layout/run_e2e.sh):
--   LAYOUT_PHASE=1  no Kinda (as on 0.3.6/0.3.7): book A gets its own font size, book C its own font, B stays default
--   LAYOUT_PHASE=2  Kinda installed, first start: CrossPlay marked A and C (not B) before Kinda's init;
--                   A reopens at its size, C in its font, B at the default.
local UIManager = require("ui/uimanager")
local ReaderUI = require("apps/reader/readerui")
local DocSettings = require("docsettings")
local Event = require("ui/event")

local phase = os.getenv("LAYOUT_PHASE")
local books = os.getenv("LAYOUT_BOOKS")
local A, B, C = books .. "/Layout A.epub", books .. "/Layout B.epub", books .. "/Layout C.epub"
local SIZE, FONT = 31, "Noto Sans"

local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-62s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local steps, i = {}, 0
local function step(delay, fn) steps[#steps + 1] = { delay, fn } end
local function run()
    i = i + 1
    local s = steps[i]
    if not s then
        io.stderr:write(failed == 0 and ("LAYOUT " .. phase .. " PASS\n") or ("LAYOUT " .. phase .. " FAIL " .. failed .. "\n"))
        UIManager:quit()
        return
    end
    UIManager:scheduleIn(s[1], function()
        local ok, err = pcall(s[2])
        if not ok then check("step " .. i .. " ran", false, tostring(err)) end
        run()
    end)
end
local function close()
    if ReaderUI.instance then ReaderUI.instance:onClose() end
    -- Nothing else on screen would end KOReader; in real use closing a book goes back home.
    local FM = require("apps/filemanager/filemanager")
    if not FM.instance then FM:showFiles(os.getenv("LAYOUT_BOOKS")) end
end
local function size() return ReaderUI.instance.document.configurable.font_size end
local function face() return ReaderUI.instance.font.font_face end

if phase == "1" then
    step(3, function()
        check("Kinda not loaded (as on 0.3.6)", package.loaded["kinda/layout"] == nil)
        ReaderUI:showReader(A)
    end)
    step(5, function()
        ReaderUI.instance:handleEvent(Event:new("SetFontSize", SIZE))
        check("A: own font size set", size() == SIZE, tostring(size()))
        close()
    end)
    step(3, function() ReaderUI:showReader(B) end)
    step(5, function() close() end)
    step(3, function() ReaderUI:showReader(C) end)
    step(5, function()
        ReaderUI.instance.font:onSetFont(FONT)
        check("C: own font set", face() == FONT, tostring(face()))
        close()
    end)
    step(3, function()
        check("A sidecar holds its size", DocSettings:open(A):readSetting("copt_font_size") == SIZE)
        check("C sidecar holds its font", DocSettings:open(C):readSetting("font_face") == FONT)
    end)
else
    local default_size
    step(3, function()
        check("Kinda loaded", package.loaded["kinda/layout"] ~= nil)
        check("A marked as its own layout", DocSettings:open(A):readSetting("kinda_custom_layout") == true)
        check("B (default layout) not marked", DocSettings:open(B):readSetting("kinda_custom_layout") == nil)
        check("C marked as its own layout", DocSettings:open(C):readSetting("kinda_custom_layout") == true)
        check("done once", G_reader_settings:readSetting("crossplay_layout_kept") == true)
        ReaderUI:showReader(B)
    end)
    step(5, function()
        default_size = size()
        check("B opens at the default size", default_size ~= SIZE, tostring(default_size))
        close()
    end)
    step(3, function() ReaderUI:showReader(A) end)
    step(5, function()
        check("A reopens at its own size with Kinda", size() == SIZE, tostring(size()))
        close()
    end)
    step(3, function() ReaderUI:showReader(C) end)
    step(5, function()
        check("C reopens in its own font with Kinda", face() == FONT, tostring(face()))
        close()
    end)
end
run()
