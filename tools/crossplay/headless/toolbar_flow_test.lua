-- Kinda's reading toolbar counts pages as the status bar does (item 182, crossplay_kinda.lua installToolbarFlow).
-- Asir, Dec 28, two photos of the Glucocorticoids article: the status bar's thick bar had its chapter marks spread over the
-- whole bar and stood near the end of the body; Kinda's toolbar said "Page 73 of 171 . 43%", its marks all before the
-- knob. An AMBOSS article is its body with a glossary after it marked non-linear and hidden while reading: KOReader's
-- status bar, the AMBOSS list and the book's percent_finished count the body; the toolbar counted every page of the file.
--   * a generated article of that shape (six sections, the last "Self-check & Qbank", then a glossary with linear="no"),
--     its settings with the non-linear flows hidden, as AMBOSS sets up its folder:
--       FLOW_PHASE=control: the wrap taken off: the toolbar counts the whole file and disagrees with the status bar
--                          (what the photos showed);
--       default (as shipped): at the last page of the body the toolbar says "Page N of N . 100%", the slider's total, its
--                          marks and its knob are the status bar's; a tap on the slider goes to that page of the flow;
--                          in the glossary (reached by a link) it counts that flow, as the status bar does;
--   * a book without hidden flows (the wrap is inert): the whole file, as before.
-- Run: KO_EXTRA_PLUGINS=<thirdparty>/kinda.koplugin tools/crossplay/headless/run.sh tools/crossplay/headless/toolbar_flow_test.lua SHOTS 200
--      FLOW_PHASE=control (same)
local UIManager = require("ui/uimanager")
local DataStorage = require("datastorage")
local DocSettings = require("docsettings")
local ReaderUI = require("apps/reader/readerui")
local Event = require("ui/event")
local Screen = require("device").screen
local util = require("util")
local Archiver = require("ffi/archiver")

local PHASE = os.getenv("FLOW_PHASE") or "shipped"
local failed, checks = 0, 0
local function check(name, ok, extra)
    checks = checks + 1
    io.stderr:write(string.format("CHECK %-92s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local function finish()
    io.stderr:write(failed == 0 and "TOOLBARFLOW PASS\n" or ("TOOLBARFLOW FAIL " .. failed .. "\n"))
    UIManager:quit()
end

local KT = require("kinda/toolbar")
local Toolbar
for i = 1, 80 do
    local name, val = debug.getupvalue(KT.show, i)
    if not name then break end
    if name == "Toolbar" then Toolbar = val break end
end

-- A book shaped like the server's articles ---------------------------------------------------------------------------
local SECTIONS = { "Overview", "Pathophysiology", "Clinical features", "Diagnosis", "Treatment", "Self-check &amp; Qbank" }
local function makeBook(path)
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
    local items, spine, navpoints = {}, {}, {}
    items[#items + 1] = '<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>'
    for i, title in ipairs(SECTIONS) do
        items[#items + 1] = string.format('<item id="s%d" href="s%d.xhtml" media-type="application/xhtml+xml"/>', i, i)
        spine[#spine + 1] = string.format('<itemref idref="s%d"/>', i)
        navpoints[#navpoints + 1] = string.format('<navPoint id="n%d" playOrder="%d"><navLabel><text>%s</text></navLabel><content src="s%d.xhtml"/></navPoint>',
            i, i, title, i)
    end
    items[#items + 1] = '<item id="gloss" href="99-glossary.xhtml" media-type="application/xhtml+xml"/>'
    spine[#spine + 1] = '<itemref idref="gloss" linear="no"/>'
    w:addFileFromMemory("OEBPS/content.opf", '<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" '
        .. 'version="2.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
        .. "<dc:title>Flow Article</dc:title><dc:creator>CrossPlay</dc:creator><dc:identifier id=\"id\">flow-article</dc:identifier>"
        .. "<dc:language>en</dc:language></metadata><manifest>" .. table.concat(items) .. '</manifest><spine toc="ncx">'
        .. table.concat(spine) .. "</spine></package>", now)
    w:addFileFromMemory("OEBPS/toc.ncx", '<?xml version="1.0" encoding="UTF-8"?><ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">'
        .. '<head/><docTitle><text>Flow Article</text></docTitle><navMap>' .. table.concat(navpoints) .. "</navMap></ncx>", now)
    local function paras(n, tag)
        local t = {}
        for k = 1, n do
            t[#t + 1] = string.format("<p>%s paragraph %d. The lantern swung over the quiet road while the long afternoon wore on, and nobody "
                .. "in the village thought to ask who had left the gate open, or why the dog had not barked at all.</p>", tag, k)
        end
        return table.concat(t)
    end
    for i, title in ipairs(SECTIONS) do
        local n = (i == #SECTIONS) and 14 or 60
        w:addFileFromMemory(string.format("OEBPS/s%d.xhtml", i), '<?xml version="1.0" encoding="UTF-8"?><html xmlns="http://www.w3.org/1999/xhtml">'
            .. "<head><title>s</title></head><body><h1>" .. title .. "</h1>" .. paras(n, "Section " .. i) .. "</body></html>", now)
    end
    w:addFileFromMemory("OEBPS/99-glossary.xhtml", '<?xml version="1.0" encoding="UTF-8"?><html xmlns="http://www.w3.org/1999/xhtml">'
        .. "<head><title>g</title></head><body><h1>Glossary</h1>" .. paras(330, "Term") .. "</body></html>", now)
    w:close()
end

local steps, si = {}, 0
local function step(delay, fn) steps[#steps + 1] = { delay, fn } end
local function run()
    si = si + 1
    local s = steps[si]
    if not s then return finish() end
    UIManager:scheduleIn(s[1], function()
        local ok, err = pcall(s[2])
        if not ok then check("step " .. si .. " ran", false, tostring(err)) end
        run()
    end)
end
local function ui() return ReaderUI.instance end

local book = DataStorage:getDataDir() .. "/books/AMBOSS/Flow Article--r1.epub"
makeBook(book)
do
    local ds = DocSettings:open(book)
    ds:saveSetting("hide_nonlinear_flows", true) -- as AMBOSS sets up its folder (amboss_store.lua)
    ds:saveSetting("partial_rerendering", false)
    ds:flush()
end

-- What the toolbar says, read off the widget it builds.
local function toolbarNow()
    local tb = UIManager:getTopmostVisibleWidget()
    if not (tb and tb.name == "kinda_toolbar") then return nil end
    local g = tb[2][1]
    local row, slider = g[1], g[#g]
    return { tb = tb, text = row[3] and row[3].text or "", slider = slider }
end
local N = {}

step(0.5, function()
    check("the Kinda toolbar's class was found", type(Toolbar) == "table" and type(Toolbar.page_info) == "function")
    if PHASE == "control" and Toolbar.crossplay_orig then
        Toolbar.page_info, Toolbar.build_progress = Toolbar.crossplay_orig.page_info, Toolbar.crossplay_orig.build_progress
    elseif PHASE ~= "control" then
        check("CrossPlay wrapped it at start (installToolbarFlow)", type(Toolbar.crossplay_orig) == "table")
    end
    ReaderUI:showReader(book)
end)
step(14, function()
    local top = UIManager:getTopmostVisibleWidget()
    if top and top.text and top.text:find("rendered in color", 1, true) then UIManager:close(top) end
    local d = ui().document
    check(PHASE .. ": the article opened with its glossary hidden", d:hasHiddenFlows() == true)
    N.total, N.body, N.gloss = d:getPageCount(), d:getTotalPagesInFlow(0), d:getTotalPagesInFlow(1)
    io.stderr:write(string.format("FLOW pages: file %d, body %d, glossary %d\n", N.total, N.body, N.gloss))
    check(PHASE .. ": the body and the glossary are both several pages", N.body >= 25 and N.gloss >= 25 and N.total == N.body + N.gloss,
        string.format("%d + %d = %d", N.body, N.gloss, N.total))
    -- the last page of the body
    ui():handleEvent(Event:new("GotoPage", N.body))
end)
step(2, function()
    local footer = ui().view.footer
    local pb = footer.progress_bar
    check(PHASE .. ": the status bar counts the body (its bar's last page is the body's)", pb.last == N.body, tostring(pb.last))
    N.footer_ticks = {}
    for _i, t in ipairs(pb.ticks or {}) do N.footer_ticks[#N.footer_ticks + 1] = t end
    check(PHASE .. ": ... with six chapter marks", #N.footer_ticks == #SECTIONS, tostring(#N.footer_ticks))
    KT.show(ui())
end)
step(1.5, function()
    local t = toolbarNow()
    check(PHASE .. ": the toolbar is open", t ~= nil)
    if not t then return end
    local page, total, pct = t.text:match("Page (%d+) of (%d+)"), nil, nil
    page, total = t.text:match("Page (%d+) of (%d+)")
    pct = t.text:match("(%d+)%%")
    io.stderr:write("FLOW toolbar says: " .. t.text .. "\n")
    if PHASE == "control" then
        check("control: the toolbar counts the whole file, the glossary too", tonumber(total) == N.total and tonumber(page) == N.body, t.text)
        check("control: ... and says the end of the body is not the end", tonumber(pct) < 70, tostring(pct))
        check("control: ... its slider is the file's, not the status bar's", t.slider.total == N.total and t.slider.total ~= N.body, tostring(t.slider.total))
    else
        check("shipped: at the end of the body: Page N of N, 100%", tonumber(page) == N.body and tonumber(total) == N.body and tonumber(pct) == 100, t.text)
        check("shipped: the slider's total and knob are the status bar's", t.slider.total == N.body and t.slider.page == N.body,
            tostring(t.slider.page) .. "/" .. tostring(t.slider.total))
        local same = type(t.slider.ticks) == "table" and #t.slider.ticks == #N.footer_ticks
        for i = 1, #N.footer_ticks do same = same and t.slider.ticks[i] == N.footer_ticks[i] end
        check("shipped: the slider's chapter marks are the status bar's", same, table.concat(t.slider.ticks or {}, " ") .. " vs " .. table.concat(N.footer_ticks, " "))
        -- a tap on the slider: page_at gives a page of the flow, and the page of the file follows
        t.slider.on_change(1)
    end
    Screen:shot((os.getenv("KO_SHOTS") or ".") .. "/toolbar-" .. PHASE .. "-body-end.png")
end)
step(1.5, function()
    if PHASE ~= "control" then
        check("shipped: a tap at the start of the slider goes to page 1", ui():getCurrentPage() == 1, tostring(ui():getCurrentPage()))
        local t = toolbarNow()
        if t then t.slider.on_change(math.floor(N.body / 2)) end
    end
end)
step(1.5, function()
    if PHASE ~= "control" then
        check("shipped: ... at the middle to the middle page", ui():getCurrentPage() == math.floor(N.body / 2), tostring(ui():getCurrentPage()))
        local t = toolbarNow()
        if t then t.tb:close() end
        -- into the glossary, as a link would
        ui():handleEvent(Event:new("GotoPage", N.body + 3))
    end
end)
step(2, function()
    if PHASE == "control" then return end
    local d = ui().document
    check("shipped: the glossary page is page 3 of its flow", d:getPageFlow(ui():getCurrentPage()) == 1 and d:getPageNumberInFlow(ui():getCurrentPage()) == 3)
    KT.show(ui())
end)
step(1.5, function()
    if PHASE == "control" then return end
    local t = toolbarNow()
    check("shipped: in the glossary the toolbar counts the glossary: Page 3 of its pages", t and t.text:match("Page 3 of " .. N.gloss) ~= nil, t and t.text or "none")
    check("shipped: ... and no chapter mark of the body is on it", t and #(t.slider.ticks or {}) == 0, t and table.concat(t.slider.ticks or {}, " "))
    if t then t.slider.on_change(5) end
end)
step(1.5, function()
    if PHASE == "control" then return end
    check("shipped: a tap on its slider goes to that page of the glossary, not of the body", ui():getCurrentPage() == N.body + 5, tostring(ui():getCurrentPage()))
    local t = toolbarNow()
    if t then t.tb:close() end
    -- a book without hidden flows: the wrap changes nothing
    local fake_doc = { hasHiddenFlows = function() return false end, getPageCount = function() return 77 end }
    local fake = { ui = { document = fake_doc, getCurrentPage = function() return 12 end }, doc = Toolbar.doc }
    local p, n = Toolbar.page_info(fake)
    check("shipped: a book without hidden flows: the whole file, as before", p == 12 and n == 77, tostring(p) .. "/" .. tostring(n))
    local fake2 = { ui = { document = {}, getCurrentPage = function() return 3 end }, doc = Toolbar.doc }
    fake2.doc = function(self) return { getPageCount = function() return 9 end } end
    local p2, n2 = Toolbar.page_info(fake2)
    check("shipped: a document that does not know flows: the same", p2 == 3 and n2 == 9, tostring(p2) .. "/" .. tostring(n2))
end)
step(0.5, function() ReaderUI.instance:onClose() end)
run()
