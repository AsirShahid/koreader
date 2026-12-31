-- An AMBOSS article read from the AMBOSS tab shows where it is on the list it was opened from as soon as the list
-- is back, and what is queued for the server is where the book was closed (Asir, Dec 26: "I finished one of my
-- amboss articles but it showed at 70% for a bit"). Headless, with the pinned Bookshelf and Kinda at the Verta's
-- size, on two articles shaped like the server's: sections and a self-check in the reading order, a glossary
-- outside it (linear="no", hidden while reading, so KOReader's figure is the share of the article).
--   * read to the end, Mark as finished on Before you go, X: the list says finished at once. Bookshelf does not
--     fetch a source's list again when a book closes, so the row kept what the list last had: 0% here, 70% on
--     the Verta, where Home had been pressed at 70% before (Home leaves the book open under the shelf and
--     Bookshelf repaints that one row itself);
--   * what is queued for the server at that close says finished, 100%, with the highlight made in that sitting:
--     KOReader saves a book's settings after the plugins have seen the close, so the queue held the figure and
--     the highlights of the save before (0% and none for an article read in one sitting);
--   * Home at the middle of the other article: its row says 50% at once (Bookshelf's own repaint, kept);
--   * opening the first article from the list closes the second for good: queued as reading, 50%, and the
--     shelf, which is under the new book then, is not drawn again;
--   * back on the list after that: both rows are as the books were left.
-- Screenshots: amboss-progress-01-list-before.png, -02-after-finishing.png, -03-home-at-half.png, -04-back-again.png.
-- Driven by tools/crossplay/ambossprogress/run_e2e.sh after phase a of the hybrid test (same KO_HOME).
local UIManager = require("ui/uimanager")
local InfoMessage = require("ui/widget/infomessage")
local Event = require("ui/event")
local ReaderUI = require("apps/reader/readerui")
local DocSettings = require("docsettings")
local Screen = require("device").screen
local lfs = require("libs/libkoreader-lfs")
local shots = os.getenv("KO_SHOTS")

local failed, checks = 0, 0
local function check(name, ok, extra)
    checks = checks + 1
    io.stderr:write(string.format("CHECK %-86s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local function info(text) io.stderr:write("INFO " .. text .. "\n") end
local function clearNotices()
    for i = #UIManager._window_stack, 1, -1 do
        local e = UIManager._window_stack[i]
        if e and getmetatable(e.widget) == InfoMessage then UIManager:close(e.widget) end
    end
end
local function top()
    local st = UIManager._window_stack
    for i = #st, 1, -1 do
        local w = st[i].widget
        if getmetatable(w) ~= InfoMessage and not w.toast then return w end
    end
end
local function topName() local w = top() return tostring(w and w.name) end
local function shot(name)
    UIManager:setDirty("all", "full"); UIManager:forceRePaint()
    Screen:shot(shots .. "/amboss-progress-" .. name .. ".png")
end
local function walk(w, fn, seen, depth)
    seen = seen or {}; depth = depth or 0
    if type(w) ~= "table" or seen[w] or depth > 80 then return end
    seen[w] = true
    fn(w)
    for i = 1, #w do walk(w[i], fn, seen, depth + 1) end
end
-- Every figure with a percent sign the shelf draws, but for the status bar's (battery, light).
local function percents(shelf)
    local out = {}
    walk(shelf, function(t)
        if type(t.text) == "string" and t.text:find("%d%s?%%") and not t.text:find("G ", 1, true) then out[#out + 1] = t.text end
    end)
    return table.concat(out, " | ")
end
local function nameOf(rec) return tostring(rec.label or rec.display_title or rec.title or "") end
local function itemNamed(shelf, name)
    for _i, key in ipairs({ "_page_items", "_items", "items" }) do
        for _j, rec in ipairs(type(shelf[key]) == "table" and shelf[key] or {}) do
            if type(rec) == "table" and nameOf(rec):find(name, 1, true) then return rec end
        end
    end
end
local function depth(shelf) return #(shelf._drilldown_path or {}) end

local steps = {}
local function step(delay, fn) steps[#steps + 1] = { delay, fn } end
local function run(i)
    local s = steps[i]
    if not s then
        io.stderr:write(string.format("AMBOSSPROGRESS %s (%d checks)\n", failed == 0 and checks > 0 and "PASS" or ("FAIL " .. failed), checks))
        UIManager:quit()
        return
    end
    UIManager:scheduleIn(s[1], function()
        local ok, err = pcall(s[2])
        if not ok then check("step " .. i .. " ran", false, tostring(err)) end
        run(i + 1)
    end)
end

local GROUP = "BMD · Unit 1"
local CUTS = "Unit 1 class cut"
local ONE, TWO = "Fixture article one", "Fixture article two"
local MARKED = "the afternoon light moved slowly"
local BS, Store, shelf
local chosenSize, chosenSpacing, originalDefault
local exposed = 0
local function watchExit()
    local ui = ReaderUI.instance
    local paint = ui.paintTo
    ui.paintTo = function(self, ...)
        if top() == self then exposed = exposed + 1 end
        return paint(self, ...)
    end
end
local redraws = 0
local function pathOf(title) return Store.booksDir() .. "/AMBOSS/BMD/Unit 1/" .. title .. "--r1.epub" end
local function sidecar(title)
    local ds = DocSettings:open(pathOf(title))
    local s = ds:readSetting("summary")
    return tonumber(ds:readSetting("percent_finished")) or 0, type(s) == "table" and s.status or nil
end
local function queued(title)
    local q = Store.loadReturnQueue()
    for _k, b in pairs(type(q.books) == "table" and q.books or {}) do
        if type(b) == "table" and tostring(b.path):find(title, 1, true) then return b end
    end
end
-- Every article the AMBOSS tab knows, as its lists would show it.
local function allRecords() return BS.levelItems({ kind = "all" }) end -- falls through to every record
local function cutPath(file) return Store.booksDir() .. "/AMBOSS/BMD/" .. CUTS .. "/" .. file end
local function cutsByPath()
    local out = {}
    for _i, r in ipairs(allRecords()) do
        local file = tostring(r.relpath):match("class cut/([^/]+)$")
        if file then out[file] = r.status end
    end
    return out
end
local function allByTitle()
    local out = {}
    for _i, r in ipairs(allRecords()) do if r.title then out[r.title] = r.status end end
    return out
end
local function near(a, b) return math.abs((tonumber(a) or -1) - b) < 0.011 end
-- The pages of the article itself (flow 0), in order.
local function articlePages(doc)
    local out = {}
    for p = 1, doc:getPageCount() do
        if doc:getPageFlow(p) == 0 then out[#out + 1] = p end
    end
    return out
end
local function page() -- Kinda's Before you go page on top
    local w = top()
    return w and w.name == "kinda_before_you_go" and w or nil
end
local function tapOn(p, which)
    UIManager:forceRePaint() -- paintTo fills the hit boxes
    local r = p.hit and p.hit[which]
    if not r then check("Before you go has a " .. which .. " box", false) return end
    p:onTap(nil, { pos = { x = r.x + math.floor(r.w / 2), y = r.y + math.floor(r.h / 2) } })
end
local function openFromList(title)
    clearNotices()
    shelf = top()
    local rec = itemNamed(shelf, title)
    check("'" .. title .. "' is a row of the list", rec ~= nil and shelf.name == "bookshelf", topName())
    if rec then shelf:_openBook(rec) end
end
-- The shelf on top, inside the group. `closed` true: the book is closed for good; false: it is still open under
-- the shelf (Bookshelf keeps a book it was sent Home from).
local function backOnList(what, closed)
    clearNotices()
    shelf = top()
    local open = ReaderUI.instance ~= nil and ReaderUI.instance.document ~= nil
    check(what .. ": back on the list it was opened from, the book " .. (closed and "closed" or "still open under the shelf"),
        shelf and shelf.name == "bookshelf" and depth(shelf) == 2 and open == not closed,
        topName() .. " depth " .. tostring(shelf and shelf._drilldown_path and depth(shelf)) .. (open and ", a book is open" or ", no book is open"))
    return shelf and shelf.name == "bookshelf"
end

-- 1. The plan: two articles of one group, both on the Verta, neither opened.
step(5, function()
    clearNotices()
    BS = require("amboss_bookshelf")
    Store = require("amboss_store")
    shelf = top()
    check("Bookshelf on top", shelf and shelf.name == "bookshelf", topName())
    -- The books folder of this run, and AMBOSS's own defaults for its folder there (the glossary hidden), as a
    -- first start on the Verta sets them.
    local cp = G_reader_settings:readSetting("crossplay")
    cp = type(cp) == "table" and cp or {}
    cp.books_dir = os.getenv("KO_HOME") .. "/books"
    G_reader_settings:saveSetting("crossplay", cp)
    G_reader_settings:saveSetting("amboss_defaults_v1", nil)
    G_reader_settings:saveSetting("amboss_defaults_v2", nil)
    Store.applyOneTimeDefaults()
    local articles = {}
    for i, title in ipairs({ ONE, TWO }) do
        articles["A" .. i] = { title = title, course = "BMD", block = "Unit 1", book_id = "amboss-A" .. i .. "-r1",
            relpath = "AMBOSS/BMD/Unit 1/" .. title .. "--r1.epub", revision = 1, delivered = true }
    end
    -- Their class cuts, on the reader and never opened: of article one, and of an article nobody has read.
    for _i, n in ipairs({ "one", "three" }) do
        local id = n == "one" and "A1" or "A3"
        articles[id .. "-cut"] = { title = "Cut of " .. n, course = "BMD", block = CUTS, class_cut_of = id, delivered = true,
            book_id = "amboss-" .. id .. "-cut-r2", relpath = "AMBOSS/BMD/" .. CUTS .. "/Cut of " .. n .. (n == "one" and "--r2.epub" or "--r1.epub") }
    end
    Store.savePlan({ v = 1, generated_at = os.time(), this_week = {}, completed_sessions = {}, all_sessions = {},
        articles = articles, review_books = {} })
    check("both articles are on the Verta", lfs.attributes(pathOf(ONE), "mode") == "file" and lfs.attributes(pathOf(TWO), "mode") == "file", pathOf(ONE))
    -- Count the times the shelf draws a source's list again.
    local orig = shelf._redrawForSource
    shelf._redrawForSource = function(self, ...)
        redraws = redraws + 1
        return orig(self, ...)
    end
    shelf:_selectChip("amboss")
    shelf:_rebuild()
    UIManager:setDirty(shelf, "ui"); UIManager:forceRePaint()
end)
step(2, function()
    clearNotices()
    shelf = top()
    local rec = itemNamed(shelf, "Courses & blocks")
    check("the AMBOSS tab, with Courses & blocks", shelf.chip == "amboss" and rec ~= nil, tostring(shelf.chip))
    if rec then shelf:_expandOpdsNav(rec) end
end)
step(2.5, function()
    clearNotices()
    shelf = top()
    local rec = itemNamed(shelf, GROUP)
    check("... and the group " .. GROUP, rec ~= nil and depth(shelf) == 1, tostring(depth(shelf)))
    if rec then shelf:_expandOpdsNav(rec) end
end)
step(2.5, function()
    clearNotices()
    shelf = top()
    shot("01-list-before")
    local a, b = itemNamed(shelf, ONE), itemNamed(shelf, TWO)
    check("the group's list: both articles, unread", depth(shelf) == 2 and a and b and a.status == "unread" and b.status == "unread"
        and (a.book_pct or 0) == 0, tostring(a and a.status) .. " / " .. tostring(b and b.status))
    local cuts = cutsByPath()
    check("[cut] the cut of an unread article is unread", cuts["Cut of one--r2.epub"] == "unread", tostring(cuts["Cut of one--r2.epub"]))
    openFromList(ONE)
end)

-- 2. Article one in one sitting: a highlight, read to the end, Mark as finished, X.
local marked = false
step(8, function()
    clearNotices()
    local ui = ReaderUI.instance
    check("article one is open", ui and ui.document and ui.document.file == pathOf(ONE), topName())
    local doc = ui.document
    originalDefault = G_reader_settings:readSetting("copt_font_size")
    chosenSize = doc.configurable.font_size == 26 and 25 or 26
    chosenSpacing = doc.configurable.line_spacing == 120 and 115 or 120
    ui:handleEvent(Event:new("SetFontSize", chosenSize))
    ui:handleEvent(Event:new("SetLineSpace", chosenSpacing))
    doc.configurable.h_page_margins = { 17, 17 }
    ui:handleEvent(Event:new("SetPageHorizMargins", { 17, 17 }))
    ui:handleEvent(Event:new("SetFontBaseWeight", 1))
    ui.styletweak:onToggleStyleTweak({ "text_align_most_left", true }, nil, true)
    check("article type changed in the reader", doc.configurable.font_size == chosenSize
        and doc.configurable.line_spacing == chosenSpacing)
    check("... with its glossary hidden, as AMBOSS books are set up", doc:hasHiddenFlows() == true)
    local pages = articlePages(doc)
    info(string.format("article one: %d pages in the file, %d of them the article", doc:getPageCount(), #pages))
    ui:handleEvent(Event:new("GotoPage", pages[2]))
    marked = pcall(function()
        local xp = doc:getXPointer()
        ui.annotation:addItem({ datetime = os.date("%Y-%m-%d %H:%M:%S"), drawer = "lighten", color = "gray", text = MARKED,
            page = xp, pos0 = xp, pos1 = xp, chapter = "Section 1", pageno = 2 })
    end)
    check("a highlight is made on its second page", marked)
    ui:handleEvent(Event:new("GotoPage", pages[#pages]))
end)
step(2, function()
    clearNotices()
    local pct = sidecar(ONE)
    info(string.format("before the end: the book's settings on the card say %.0f%% (KOReader has not saved since the book opened)", pct * 100))
    redraws = 0
    ReaderUI.instance.status:onEndOfBook()
end)
step(2.5, function()
    local p = page()
    check("Before you go at the end of the article", p ~= nil, topName())
    if p then tapOn(p, "finished") end
end)
step(1.5, function()
    local p = page()
    if p then watchExit() end
    if p then tapOn(p, "close") end
end)
step(4, function()
    if not backOnList("finished", true) then return end
    check("[X] no last page exposed on exit", exposed == 0, tostring(exposed))
    exposed = 0
    shot("02-after-finishing")
    local finished, unread = false, false
    walk(shelf, function(t)
        if t.text == "Finished" then finished = true end
        if t.text == "Unread" then unread = true end
    end)
    check("the rendered list distinguishes finished and unread", finished and unread)
    local pct, st = sidecar(ONE)
    info(string.format("article one's settings: percent_finished %.3f, status %s; the shelf draws: %s; the list was drawn again %d time(s)",
        pct, tostring(st), percents(shelf), redraws))
    check("the book's own settings: complete, at the end of the article (the hidden glossary is not counted)",
        st == "complete" and pct >= 0.98, string.format("%.3f %s", pct, tostring(st)))
    local rec = itemNamed(shelf, ONE)
    check("the list says finished at once", rec ~= nil and rec.status == "finished", tostring(rec and rec.status))
    check("... at 100%, not the figure it had before the book was opened", rec ~= nil and (tonumber(rec.book_pct) or 0) >= 0.98,
        tostring(rec and rec.book_pct))
    check("... and was drawn again once, not more", redraws == 1, tostring(redraws))
    local q = queued(ONE)
    check("what is queued for the server says finished, 100%", q ~= nil and q.status == "finished" and (tonumber(q.percent_read) or 0) >= 0.98,
        tostring(q and q.status) .. " " .. tostring(q and q.percent_read))
    local has = false
    for _i, a in ipairs(q and q.annotations or {}) do
        if a.text == MARKED then has = true end
    end
    check("... with the highlight made in that sitting", has, tostring(q and q.annotations and #q.annotations) .. " highlight(s) queued")
    local other = itemNamed(shelf, TWO)
    check("the other article is still unread", other ~= nil and other.status == "unread", tostring(other and other.status))
    openFromList(TWO)
end)

-- 3. Article two, read to the middle, Home: the book stays open under the shelf, its row says 50%.
local half
step(8, function()
    clearNotices()
    local ui = ReaderUI.instance
    check("article two is open", ui and ui.document and ui.document.file == pathOf(TWO), topName())
    local doc = ui.document
    local pages = articlePages(doc)
    check("article type carried to the next article", doc.configurable.font_size == chosenSize
        and doc.configurable.line_spacing == chosenSpacing,
        tostring(doc.configurable.font_size) .. " / " .. tostring(doc.configurable.line_spacing))
    check("article margins, weight and alignment follow too", doc.configurable.h_page_margins[1] == 17
        and doc.configurable.font_base_weight == 1 and ui.styletweak:isTweakEnabled("text_align_most_left"))
    check("medical images stay uninverted", doc.configurable.nightmode_images == 0)
    check("the global font setting for books is unchanged", G_reader_settings:readSetting("copt_font_size") == originalDefault)
    local at = math.max(2, math.floor(#pages / 2))
    half = at / #pages
    info(string.format("article two: %d pages in the file, %d of them the article; going to its page %d = %.0f%%",
        doc:getPageCount(), #pages, at, half * 100))
    ui:handleEvent(Event:new("GotoPage", pages[at]))
end)
step(2, function()
    clearNotices()
    ReaderUI.instance:handleEvent(Event:new("Home"))
end)
step(4, function()
    if not backOnList("Home at the middle", false) then return end
    for _i, rec in ipairs(shelf._page_items or {}) do
        info("row " .. tostring(rec.title) .. " status=" .. tostring(rec.status) .. " pct=" .. tostring(rec.book_pct) .. " source=" .. tostring(rec.source_kind))
    end
    shot("03-home-at-half")
    local reading = false
    walk(shelf, function(t) if t.text == string.format("Reading %.0f%%", half * 100) then reading = true end end)
    check("Home updates the visible reading label on the parked article", reading)
    local drawn = percents(shelf)
    info("the shelf draws: " .. drawn)
    check("its row says 50% at once (Bookshelf's own repaint of the book it was sent Home from)",
        drawn:find(string.format("%.0f%% of", half * 100), 1, true) ~= nil, drawn)
    redraws = 0
    openFromList(ONE)
end)

-- 4. Opening article one from the list closes article two for good.
step(8, function()
    clearNotices()
    local ui = ReaderUI.instance
    check("article one is open, at its last page", ui and ui.document and ui.document.file == pathOf(ONE), topName())
    check("same type when reopening an article", ui.document.configurable.font_size == chosenSize)
    local q = queued(TWO)
    check("article two is queued as it was left: reading, 50%", q ~= nil and q.status == "reading" and near(q.percent_read, half),
        tostring(q and q.status) .. " " .. tostring(q and q.percent_read))
    check("the shelf under the new book was not drawn again", redraws == 0, tostring(redraws))
    ui.status:onEndOfBook()
end)
step(2.5, function()
    local p = page()
    check("Before you go again (the article is finished already)", p ~= nil, topName())
    if p then tapOn(p, "close") end
end)
step(4, function()
    if not backOnList("finished already", true) then return end
    shot("04-back-again")
    info("the shelf draws: " .. percents(shelf))
    local one, two = itemNamed(shelf, ONE), itemNamed(shelf, TWO)
    check("article one is still finished", one ~= nil and one.status == "finished" and (tonumber(one.book_pct) or 0) >= 0.98,
        tostring(one and one.status) .. " " .. tostring(one and one.book_pct))
    check("article two's row is as the book was left: reading, 50%", two ~= nil and two.status == "reading" and near(two.book_pct, half),
        tostring(two and two.status) .. " " .. tostring(two and two.book_pct))
    local _p, st = sidecar(ONE)
    check("X on a book that was finished already leaves it finished", st == "complete", tostring(st))
    shelf:_selectChip("amboss")
    shelf:_rebuild()
end)
step(1.5, function()
    clearNotices(); shelf = top()
    local folder = itemNamed(shelf, "Continue reading")
    check("only one unfinished article after reopening a finished one", folder and folder.book_count == 1)
    if folder then shelf:_expandOpdsNav(folder) end
end)
step(1.5, function()
    clearNotices(); shelf = top()
    check("Continue contains only the half-read article", depth(shelf) == 1 and not itemNamed(shelf, ONE) and itemNamed(shelf, TWO))
    openFromList(TWO)
end)

-- 5. Article two finished with the page buttons alone (item 161; Asir, Dec 26: "If I finish a book/article and
-- press the next page button it should mark at finished ... If it's marked as finished and I press page next then
-- it should close the book"). The presses go the way the Verta's do, and the end of the article is found by
-- KOReader itself: the last page before the hidden glossary.
local Key = require("device/key")
local function press(name)
    clearNotices()
    UIManager:sendEvent(Event:new("KeyPress", Key:new(name, {})))
    UIManager:sendEvent(Event:new("KeyRelease", Key:new(name, {})))
end
step(8, function()
    clearNotices()
    local ui = ReaderUI.instance
    check("[buttons] article two is open again", ui and ui.document and ui.document.file == pathOf(TWO), topName())
    local pages = articlePages(ui.document)
    ui:handleEvent(Event:new("GotoPage", pages[#pages]))
end)
step(2, function()
    local _p, st = sidecar(TWO)
    check("[buttons] ... on its last page, not finished", st ~= "complete", tostring(st))
    redraws = 0
    press("RPgFwd")
end)
step(2.5, function()
    check("[buttons] forward on the article's last page: Before you go", page() ~= nil, topName())
    local ds = ReaderUI.instance and ReaderUI.instance.doc_settings
    local s = ds and ds:readSetting("summary")
    check("[buttons] ... and the article is marked finished by that press", type(s) == "table" and s.status == "complete",
        tostring(type(s) == "table" and s.status))
    shot("05-forward-marked-the-article-finished")
    watchExit()
    press("RPgFwd")
end)
step(4, function()
    clearNotices(); shelf = top()
    check("Continue drops the finished article immediately", shelf and shelf.name == "bookshelf" and depth(shelf) == 1
        and not itemNamed(shelf, TWO) and not itemNamed(shelf, ONE) and not (ReaderUI.instance and ReaderUI.instance.document), topName())
    shot("06-continue-empty")
    shelf:_selectChip("amboss")
    shelf:_rebuild()
end)
step(1, function()
    local folder = itemNamed(shelf, "Continue reading")
    check("empty Continue has a zero badge", folder and folder.book_count == 0)
    shelf:_expandOpdsNav(itemNamed(shelf, "Courses & blocks"))
end)
step(1, function() shelf:_expandOpdsNav(itemNamed(shelf, GROUP)) end)
step(1, function()
    if not backOnList("[buttons] forward again", true) then return end
    check("[buttons] no last page exposed between Before you go and shelf", exposed == 0, tostring(exposed))
    shot("06-forward-closed-the-article")
    local two = itemNamed(shelf, TWO)
    check("[buttons] the list says article two is finished, at 100%", two ~= nil and two.status == "finished"
        and (tonumber(two.book_pct) or 0) >= 0.98, tostring(two and two.status) .. " " .. tostring(two and two.book_pct))
    local q = queued(TWO)
    check("[buttons] what is queued for the server says finished, 100%", q ~= nil and q.status == "finished"
        and (tonumber(q.percent_read) or 0) >= 0.98, tostring(q and q.status) .. " " .. tostring(q and q.percent_read))
    local one = itemNamed(shelf, ONE)
    check("[buttons] article one is as it was: finished", one ~= nil and one.status == "finished", tostring(one and one.status))
end)

-- 6. The class cut of a finished article counts as read (Asir, Dec 30); an article's own status is never changed by its cut.
step(1, function()
    local cuts = cutsByPath()
    check("[cut] article one finished: its unopened cut is finished", cuts["Cut of one--r2.epub"] == "finished", tostring(cuts["Cut of one--r2.epub"]))
    check("[cut] ... and so is the earlier edition kept on the reader", cuts["Cut of one--r1.epub"] == "finished", tostring(cuts["Cut of one--r1.epub"]))
    check("[cut] the cut of an unread article stays unread", cuts["Cut of three--r1.epub"] == "unread", tostring(cuts["Cut of three--r1.epub"]))
    check("[cut] nothing is written for the cut itself", not DocSettings:hasSidecarFile(cutPath("Cut of one--r2.epub")))
    -- Finished on the other reader: only the plan knows.
    local plan = Store.loadPlan()
    plan.all_sessions = { { lecture_id = "L", course = "BMD", block = "Unit 1", date = "2026-12-10", title = "Lecture",
        matches = { { eid = "A3", book_id = "amboss-A3-r1", read_status = "finished", percent_read = 1 } } } }
    Store.savePlan(plan)
    cuts = cutsByPath()
    check("[cut] full article finished on the other reader: its cut too", cuts["Cut of three--r1.epub"] == "finished", tostring(cuts["Cut of three--r1.epub"]))
    -- The cut read, the full article not.
    plan.all_sessions[1].matches[1].read_status = "unread"
    Store.savePlan(plan)
    local ds = DocSettings:open(cutPath("Cut of three--r1.epub"))
    ds:saveSetting("summary", { status = "complete" }); ds:flush()
    plan.articles.A3 = { title = "Fixture article three", course = "BMD", block = "Unit 1", book_id = "amboss-A3-r1",
        relpath = "AMBOSS/BMD/Unit 1/Fixture article three--r1.epub", delivered = true }
    Store.savePlan(plan)
    local all = allByTitle()
    check("[cut] a finished cut does not finish the full article", all["Cut of three"] == "finished" and all["Fixture article three"] == "unread",
        tostring(all["Cut of three"]) .. " / " .. tostring(all["Fixture article three"]))
end)

run(1)