-- The Contents list of an AMBOSS book has room for two-digit numbers (Asir, Dec 23 and Dec 27: "10." and "11." lose
-- their first digit at the left edge of the Verta; the 12-23 diagnosis was never turned into a fix). Headless at the
-- Verta's size, on a front page shaped like the builder's (its stylesheet's list and heading rules, "Contents" as
-- h2#visible-contents and the list right after it, thirteen sections and a nested list under the seventh), a small
-- left and right page margin and a large font as in his photo.
--   * the plugin sets up the tweak at start: the CSS file is there, switched on for all books with KOReader's own
--     defaults kept, and the file is written again when it differs;
--   * with it on: no dark pixel in the three leftmost columns of the screen (no digit cut off);
--   * with it off for the book (the control): there is one, so the test would catch the bug coming back;
--   * a book that is not an AMBOSS build (no h2#visible-contents) looks the same with the tweak on and off;
--   * switched off in the menu, it stays off at the next start; a home that never had it gets it.
-- Screenshots: amboss-listnum-1-on.png, -2-off.png, -3-other.png.
-- Driven by tools/crossplay/ambosslistnum/run_e2e.sh.
local UIManager = require("ui/uimanager")
local ReaderUI = require("apps/reader/readerui")
local DataStorage = require("datastorage")
local DocSettings = require("docsettings")
local Screen = require("device").screen
local lfs = require("libs/libkoreader-lfs")
local shots = os.getenv("KO_SHOTS")

local failed, checks = 0, 0
local function check(name, ok, extra)
    checks = checks + 1
    io.stderr:write(string.format("CHECK %-94s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local function info(text) io.stderr:write("INFO " .. text .. "\n") end
local steps = {}
local function step(delay, fn) steps[#steps + 1] = { delay, fn } end
local function run(i)
    local s = steps[i]
    if not s then
        io.stderr:write(string.format("AMBOSSLISTNUM %s (%d checks)\n", failed == 0 and checks > 0 and "PASS" or ("FAIL " .. failed), checks))
        UIManager:quit()
        return
    end
    UIManager:scheduleIn(s[1], function()
        local ok, err = pcall(s[2])
        if not ok then check("step " .. i .. " ran", false, tostring(err)) end
        run(i + 1)
    end)
end
local function shot(name)
    UIManager:setDirty("all", "full"); UIManager:forceRePaint()
    if shots then Screen:shot(shots .. "/amboss-listnum-" .. name .. ".png") end
end

local ID = "List_numbers_room.css"
local Store = require("amboss_store")
local cssPath = DataStorage:getDataDir() .. "/styletweaks/AMBOSS/" .. ID
local function readFile(p)
    local f = io.open(p, "rb")
    if not f then return nil end
    local t = f:read("*a")
    f:close()
    return t
end

--- Dark pixels in the `w` leftmost columns of the screen.
local function darkAtLeft(w)
    UIManager:forceRePaint()
    local bb, n = Screen.bb, 0
    for y = 0, Screen:getHeight() - 1 do
        for x = 0, w - 1 do
            if bb:getPixel(x, y):getColor8().a < 140 then n = n + 1 end
        end
    end
    return n
end
--- A sum over every third pixel: the same screen gives the same figure.
local function fingerprint()
    UIManager:forceRePaint()
    local bb, sum = Screen.bb, 0
    for y = 0, Screen:getHeight() - 1, 3 do
        for x = 0, Screen:getWidth() - 1, 3 do
            sum = (sum * 31 + bb:getPixel(x, y):getColor8().a + x + y) % 2147483647
        end
    end
    return sum
end
local function openWith(path, margins, size)
    local ds = DocSettings:open(path)
    ds:saveSetting("copt_h_page_margins", margins)
    ds:saveSetting("copt_font_size", size)
    ds:flush()
    ReaderUI:showReader(path)
end
local function tweakOn(on)
    local st = ReaderUI.instance.styletweak
    if on then st.doc_tweaks[ID] = nil else st.doc_tweaks[ID] = false end
    st:updateCssText(true)
end

local home = os.getenv("KO_HOME")
local AMB = home .. "/books/AMBOSS/PHD/Unit 1/Anaphylaxis fixture--r1.epub"
local OTHER = home .. "/books/Other fixture.epub"

-- 1. What the plugin did at start ------------------------------------------------------------------------------------
step(0.5, function()
    local css = readFile(cssPath)
    check("the tweak's CSS file is there, for the Contents list only", css ~= nil and css:find("h2#visible-contents + ol", 1, true) ~= nil
        and css:find("margin-left: 2.2em !important", 1, true) ~= nil, tostring(cssPath))
    local gt = G_reader_settings:readSetting("style_tweaks")
    check("it is switched on for all books (its selector keeps it to AMBOSS builds)", type(gt) == "table" and gt[ID] == true, type(gt))
    local okc, CssTweaks = pcall(require, "ui/data/css_tweaks")
    local kept = okc and type(CssTweaks.DEFAULT_GLOBAL_STYLE_TWEAKS) == "table"
    for id in pairs(kept and CssTweaks.DEFAULT_GLOBAL_STYLE_TWEAKS or {}) do kept = kept and type(gt) == "table" and gt[id] == true end
    check("... and KOReader's own default tweaks are still on", kept)
    check("it is marked as set up (amboss_defaults_v3)", G_reader_settings:readSetting("amboss_defaults_v3") == true)
end)

-- 2. The Contents list of an AMBOSS book -----------------------------------------------------------------------------
step(0.5, function() openWith(AMB, { 6, 6 }, 30) end)
step(5, function()
    local ui = ReaderUI.instance
    check("the AMBOSS book is open", ui ~= nil and ui.document ~= nil and ui.document.file == AMB, tostring(ui and ui.document and ui.document.file))
    check("... with the tweak on for it", ui and ui.styletweak:isTweakEnabled(ID) == true)
    local n = darkAtLeft(3)
    info("tweak on: " .. n .. " dark pixels in the three leftmost columns")
    check("tweak on: no digit is cut off at the left edge of the screen", n == 0, tostring(n))
    shot("1-on")
    tweakOn(false)
end)
step(3, function()
    local n = darkAtLeft(3)
    info("tweak off for the book: " .. n .. " dark pixels in the three leftmost columns")
    check("control, tweak off: the first digit of 10. to 13. is cut off, so the test would catch the bug", n > 0, tostring(n))
    shot("2-off")
    tweakOn(true)
end)
step(3, function()
    local n = darkAtLeft(3)
    check("on again: nothing is cut off", n == 0, tostring(n))
end)

-- 3. A book that is not an AMBOSS build is not touched -----------------------------------------------------------------
step(0.5, function() openWith(OTHER, { 6, 6 }, 30) end)
local with
step(5, function()
    local ui = ReaderUI.instance
    check("the other book is open", ui ~= nil and ui.document ~= nil and ui.document.file == OTHER, tostring(ui and ui.document and ui.document.file))
    with = fingerprint()
    shot("3-other")
    tweakOn(false)
end)
step(3, function()
    local without = fingerprint()
    check("a book without the Contents heading looks the same with the tweak on and off", with == without, tostring(with) .. " / " .. tostring(without))
end)

-- 4. Another start: off stays off, a home that never had it gets it, the file is put back ----------------------------
step(0.5, function()
    local gt = G_reader_settings:readSetting("style_tweaks")
    gt[ID] = nil
    Store.applyOneTimeDefaults()
    check("switched off in the menu, it is not switched on again at the next start", gt[ID] == nil, tostring(gt[ID]))
    G_reader_settings:saveSetting("amboss_defaults_v3", nil)
    Store.applyOneTimeDefaults()
    check("a home from before this release gets it switched on once", G_reader_settings:readSetting("style_tweaks")[ID] == true)
    local f = assert(io.open(cssPath, "wb"))
    f:write("h2#visible-contents + ol { margin-left: 0 !important; }\n")
    f:close()
    Store.applyOneTimeDefaults()
    check("the CSS file is written again when it differs", (readFile(cssPath) or ""):find("margin-left: 2.2em !important", 1, true) ~= nil)
    G_reader_settings:saveSetting("style_tweaks", nil)
    G_reader_settings:saveSetting("amboss_defaults_v3", nil)
    Store.applyOneTimeDefaults()
    local gt2 = G_reader_settings:readSetting("style_tweaks")
    check("with no table saved yet, KOReader's defaults are kept and the tweak is added", type(gt2) == "table" and gt2[ID] == true)
end)
run(1)
