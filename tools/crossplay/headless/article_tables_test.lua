-- Tables in AMBOSS and Rads articles: laid out as blocks, so no line is cut at a page break (item 181,
-- crossplay_articletables.lua).
-- Asir, Dec 28: "Text cutoff mid line" (the Glucocorticoids article, landscape, a large font). KOReader's engine splits a
-- table row taller than a page at a pixel, not at a line: the top line of a page is cut in half, the bottom one too.
--   1. The rules on their own: ReaderStyleTweak:getCssText() gets them for a book in the AMBOSS folder and for no other,
--      not when the book's style tweaks are off (nil), not when the switch (stack_tables in the AMBOSS settings) is off.
--   2. A generated article in the AMBOSS folder with a label | list table (one row taller than three pages) and a
--      three-column comparison table, opened at font 29 in landscape with partial rendering off (the Verta's way); every
--      page is looked at in pixels, at the rows just inside the page's top and bottom edge, for glyph pixels cut by the edge
--      (a rule across the page is not one):
--      TABLES_PHASE=control: the switch is off: cut lines are found (the fixture does what the real article did);
--      default (as shipped): none, the rules are in the style sheet, the log says so, and a book outside the AMBOSS folder
--      keeps its style sheet as it is.
-- Run: tools/crossplay/headless/run.sh tools/crossplay/headless/article_tables_test.lua SHOTS 300
--      TABLES_PHASE=control tools/crossplay/headless/run.sh tools/crossplay/headless/article_tables_test.lua SHOTS 300
local UIManager = require("ui/uimanager")
local DataStorage = require("datastorage")
local DocSettings = require("docsettings")
local ReaderUI = require("apps/reader/readerui")
local Event = require("ui/event")
local Screen = require("device").screen
local logger = require("logger")
local util = require("util")
local Archiver = require("ffi/archiver")
local ArticleTables = require("crossplay_articletables")
local Store = require("amboss_store")

local PHASE = os.getenv("TABLES_PHASE") or "shipped"
local FONT = 29
local failed, checks = 0, 0
local function check(name, ok, extra)
    checks = checks + 1
    io.stderr:write(string.format("CHECK %-90s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local function finish()
    io.stderr:write(failed == 0 and "ARTICLETABLES PASS\n" or ("ARTICLETABLES FAIL " .. failed .. "\n"))
    UIManager:quit()
end

local log_lines = {}
local orig_info = logger.info
logger.info = function(...)
    local first = ...
    if type(first) == "string" and first:find("CrossPlay TABLES", 1, true) == 1 then log_lines[#log_lines + 1] = first end
    return orig_info(...)
end

-- 1. The rules on their own ---------------------------------------------------------------------------------------
local RST = require("apps/reader/modules/readerstyletweak")
local books = DataStorage:getDataDir() .. "/books"
local amboss_dir = Store.ambossDir()
local amboss_book = amboss_dir .. "/Unit 1/Table Article--r1.epub"
local plain_book = books .. "/Plain Tables.epub"
local function cssFor(file, base)
    local self = { ui = { document = { file = file } }, css_text = base }
    return RST.getCssText(self)
end
local function setSwitch(v)
    local s = Store.settings()
    s.stack_tables = v
    Store.saveSettings(s)
end
if PHASE ~= "control" then
    setSwitch(nil)
    check("the rules are hooked into ReaderStyleTweak (CrossPlay installed them at start)", RST._crossplay_article_tables == true)
    local got = cssFor(amboss_book, "p { color: black; }")
    check("an AMBOSS-folder book: its own tweaks first, then the rules", type(got) == "string" and got:find("^p { color: black; }\n") ~= nil
        and got:find("display: block !important", 1, true) ~= nil and got:find("td:first-child, th { font-weight: bold", 1, true) ~= nil)
    check("... with no tweaks of its own: the rules alone", cssFor(amboss_book, "") == ArticleTables.CSS)
    check("a book outside the AMBOSS folder: its style sheet as it was", cssFor(plain_book, "p { color: black; }") == "p { color: black; }"
        and cssFor(plain_book, "") == "")
    check("an AMBOSS book with style tweaks off for it (nil): none either", cssFor(amboss_book, nil) == nil)
    setSwitch(false)
    check("the switch off (AMBOSS menu: Stack table cells in articles): the book's style sheet as it was", cssFor(amboss_book, "p { color: black; }") == "p { color: black; }")
    setSwitch(nil)
    check("the switch back on (unset is on)", cssFor(amboss_book, "") == ArticleTables.CSS)
    check("the Radiology lessons live under AMBOSS: counted", ArticleTables.wanted({ document = { file = amboss_dir .. "/Radiology/Lesson--r1.epub" } }) == true)
end

-- 2. A real article -----------------------------------------------------------------------------------------------
local function makeBook(path, title)
    util.makePath(path:match("^(.*)/[^/]*$"))
    local w = Archiver.Writer:new()
    assert(w:open(path, "epub"), "cannot write " .. path)
    w:setZipCompression("store")
    local now = os.time()
    w:addFileFromMemory("mimetype", "application/epub+zip", now)
    w:addFileFromMemory("META-INF/container.xml", '<?xml version="1.0"?><container version="1.0" '
        .. 'xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" '
        .. 'media-type="application/oebps-package+xml"/></rootfiles></container>', now)
    w:setZipCompression("deflate")
    w:addFileFromMemory("OEBPS/content.opf", '<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" '
        .. 'version="2.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
        .. "<dc:title>" .. title .. "</dc:title><dc:creator>CrossPlay</dc:creator><dc:identifier id=\"id\">" .. title:gsub("%W", "-")
        .. "</dc:identifier><dc:language>en</dc:language></metadata><manifest><item id=\"c0\" href=\"c0.html\" "
        .. 'media-type="application/xhtml+xml"/></manifest><spine><itemref idref="c0"/></spine></package>', now)
    local function li(n, area)
        local t = {}
        for k = 1, n do
            t[#t + 1] = string.format("<li>Finding %d of area %d: a plain sentence, long enough that many of these findings wrap onto a second line.</li>", k, area)
        end
        return "<ul>" .. table.concat(t) .. "</ul>"
    end
    local function paras(n, col)
        local t = {}
        for k = 1, n do
            t[#t + 1] = string.format("<p>Point %d about %s: some words that make the narrow column wrap several times over.</p>", k, col)
        end
        return table.concat(t)
    end
    local body = {}
    body[#body + 1] = "<h1>" .. title .. "</h1><p>A short introduction before the first table.</p>"
    body[#body + 1] = '<table class="narrow-table"><thead><tr><th>Area</th><th>Findings</th></tr></thead><tbody>'
        .. "<tr><td>First area</td><td>" .. li(3, 1) .. "</td></tr>"
        .. "<tr><td>Second area</td><td>" .. li(48, 2) .. "</td></tr>"
        .. "<tr><td>Third area</td><td>" .. li(4, 3) .. "</td></tr></tbody></table>"
    body[#body + 1] = "<p>Between the tables.</p>"
    body[#body + 1] = '<table class="narrow-table"><thead><tr><th>Feature</th><th>Left</th><th>Right</th></tr></thead><tbody>'
        .. "<tr><td>Definition</td><td>" .. paras(2, "left") .. "</td><td>" .. paras(2, "right") .. "</td></tr>"
        .. "<tr><td>Mechanism</td><td>" .. paras(16, "left") .. "</td><td>" .. paras(14, "right") .. "</td></tr>"
        .. "<tr><td>Outcome</td><td>" .. paras(3, "left") .. "</td><td>" .. paras(2, "right") .. "</td></tr></tbody></table>"
    body[#body + 1] = "<p>The end of the article.</p>"
    w:addFileFromMemory("OEBPS/c0.html", '<?xml version="1.0" encoding="UTF-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>c0</title>'
        .. "<style>table { border-collapse: collapse; } td, th { vertical-align: top; padding: 4px; }</style></head><body>"
        .. table.concat(body) .. "</body></html>", now)
    w:close()
end

local steps, si = {}, 0
local function step(delay, fn) steps[#steps + 1] = { delay, fn } end
local function astep(delay, fn) steps[#steps + 1] = { delay, fn, true } end
local function run()
    si = si + 1
    local s = steps[si]
    if not s then return finish() end
    UIManager:scheduleIn(s[1], function()
        local ok, err = pcall(s[2], run)
        if not ok then check("step " .. si .. " ran", false, tostring(err)) end
        if not s[3] or not ok then run() end
    end)
end
local function ui() return ReaderUI.instance end

-- Glyph pixels at the page's edge rows: a line cut by the edge. A rule across the page (a long dark run) is not one.
local function darkInfo(y, x0, x1)
    local n, run_, longest = 0, 0, 0
    for x = x0, x1 do
        local v = Screen.bb:getPixel(x, y):getColor8().a
        if v < 110 then
            n = n + 1
            run_ = run_ + 1
            if run_ > longest then longest = run_ end
        else
            run_ = 0
        end
    end
    return n, longest
end
local function edgeCut(rows, x0, x1)
    for _i, y in ipairs(rows) do
        local n, longest = darkInfo(y, x0, x1)
        if n > 0 and longest < 0.4 * (x1 - x0 + 1) then return true, y, n end
    end
    return false
end

local result = { pages = 0, cut_pages = {}, margins = nil }
makeBook(amboss_book, "Table Article")
makeBook(plain_book, "Plain Tables")

step(0.5, function()
    if PHASE == "control" then setSwitch(false) else setSwitch(nil) end
    local ds = DocSettings:open(amboss_book)
    ds:saveSetting("partial_rerendering", false)
    ds:flush()
    ReaderUI:showReader(amboss_book)
end)
step(12, function()
    -- the emulator is a colour screen: its one-time "rendered in color" message is closed
    for _i = 1, 3 do
        local top = UIManager:getTopmostVisibleWidget()
        if top and top.text and top.text:find("rendered in color", 1, true) then UIManager:close(top) end
    end
    check(PHASE .. ": the article opened", ui() ~= nil and ui().document ~= nil and ui().document.file == amboss_book)
    ui():handleEvent(Event:new("SetFontSize", FONT))
    UIManager:broadcastEvent(Event:new("SetRotationMode", 3))
end)
step(10, function()
    local d = ui().document
    local css = ui().styletweak:getCssText() or ""
    local stacked = css:find("display: block !important", 1, true) ~= nil
    if PHASE == "control" then
        check("control: the switch is off, the style sheet has no table rules", not stacked)
        check("control: ... and the log says nothing of stacking", #log_lines == 0, tostring(#log_lines))
    else
        check("shipped: the style sheet has the table rules", stacked)
        check("shipped: the log says the article's tables are stacked", #log_lines >= 1 and log_lines[1]:find(amboss_book, 1, true) ~= nil, tostring(log_lines[1]))
    end
    local m = d:getPageMargins()
    result.margins = m
    result.pages = d:getPageCount()
    io.stderr:write(string.format("TBL screen %dx%d font %s margins top=%s bottom=%s left=%s right=%s pages=%d\n", Screen:getWidth(), Screen:getHeight(),
        tostring(d.configurable and d.configurable.font_size), tostring(m and m.top), tostring(m and m.bottom), tostring(m and m.left), tostring(m and m.right), result.pages))
    check(PHASE .. ": landscape at font " .. FONT .. ", several pages", Screen:getWidth() > Screen:getHeight() and result.pages >= 12, tostring(result.pages))
    ui():handleEvent(Event:new("GotoPage", 1))
end)
-- every page
local function scan(page, done)
    if page > math.min(result.pages, 140) then return done() end
    ui():handleEvent(Event:new("GotoPage", page))
    UIManager:scheduleIn(0.35, function()
        local m = result.margins
        local W, H = Screen:getWidth(), Screen:getHeight()
        local x0, x1 = math.floor(W * 0.06), math.floor(W * 0.96)
        local top = (m and m.top) or 28
        local bottom = H - ((m and m.bottom) or 56)
        local cut_top = edgeCut({ top, top + 1, top + 2 }, x0, x1)
        local cut_bottom = edgeCut({ bottom - 3, bottom - 2, bottom - 1 }, x0, x1)
        if (page == 2 or page == 3 or page == 7) and os.getenv("KO_SHOTS") then Screen:shot(os.getenv("KO_SHOTS") .. "/" .. PHASE .. "-p" .. page .. ".png") end
        if cut_top or cut_bottom then
            result.cut_pages[#result.cut_pages + 1] = string.format("%d%s%s", page, cut_top and "T" or "", cut_bottom and "B" or "")
        end
        scan(page + 1, done)
    end)
end
astep(1, function(done) scan(1, done) end)
step(0.5, function()
    io.stderr:write("TBL pages with a cut edge line: " .. (#result.cut_pages > 0 and table.concat(result.cut_pages, " ") or "none") .. "\n")
    if PHASE == "control" then
        check("control: lines cut at a page edge are found (the fixture does what the real article did)", #result.cut_pages >= 2, table.concat(result.cut_pages, " "))
    else
        check("shipped: no page has a line cut at its top or bottom edge", #result.cut_pages == 0, table.concat(result.cut_pages, " "))
    end
end)
-- The reader is left open: closing the last one ends the run before the verdict line is written.
step(0.5, function() setSwitch(nil) end)
run()
