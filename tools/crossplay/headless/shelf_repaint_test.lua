-- What the Bookshelf leaves on screen after a page turn or a changed list must be what a full repaint draws.
-- Verta photo, Dec 28: in AMBOSS > Continue two titles stood drawn over each other (Nephritic over Nephrotic
-- syndrome) and the page counts likewise, while the grey cover boxes and the bars were clean.
-- Driven by tools/crossplay/shelfrepaint/run_e2e.sh after phase a of the hybrid test (same KO_HOME).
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
    io.stderr:write(string.format("CHECK %-78s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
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
        io.stderr:write(string.format("SHELFREPAINT %s (%d checks)\n", failed == 0 and checks > 0 and "PASS" or ("FAIL " .. failed), checks))
        UIManager:quit()
        return
    end
    UIManager:scheduleIn(s[1], function()
        local ok, err = pcall(s[2])
        if not ok then check("step " .. i .. " ran", false, tostring(err)) end
        run(i + 1)
    end)
end

local BS, Store, shelf
local DIR = "AMBOSS/BMD/Unit 1/"
local FIRST = "02 Parts of a bone and how to describe a fracture"
local titles = {}
local function pathOf(title) return Store.booksDir() .. "/" .. DIR .. title .. "--r1.epub" end

-- The screen as the shelf left it against the screen after a full repaint: how many pixels differ, and where.
local function settle(name)
    UIManager:forceRePaint()
    local natural = Screen.bb:copy()
    natural:writePNG(shots .. "/repaint-" .. name .. "-as-left.png")
    UIManager:setDirty("all", "full"); UIManager:forceRePaint()
    Screen:shot(shots .. "/repaint-" .. name .. "-full.png")
    local bb = Screen.bb
    local w, h = bb:getWidth(), bb:getHeight()
    local n, x0, y0, x1, y1 = 0, w, h, -1, -1
    for y = 0, h - 1 do
        for x = 0, w - 1 do
            if natural:getPixel(x, y):getColor8().a ~= bb:getPixel(x, y):getColor8().a then
                n = n + 1
                if x < x0 then x0 = x end
                if y < y0 then y0 = y end
                if x > x1 then x1 = x end
                if y > y1 then y1 = y end
            end
        end
    end
    natural:free()
    return n, n > 0 and string.format("%d px differ in x %d-%d, y %d-%d", n, x0, x1, y0, y1) or "identical"
end
local function pageOf(s) return tostring(s._page or s.page or "?") end

step(5, function()
    clearNotices()
    BS = require("amboss_bookshelf")
    Store = require("amboss_store")
    shelf = top()
    check("Bookshelf on top", shelf and shelf.name == "bookshelf", topName())
    local cp = G_reader_settings:readSetting("crossplay")
    cp = type(cp) == "table" and cp or {}
    cp.books_dir = os.getenv("KO_HOME") .. "/books"
    G_reader_settings:saveSetting("crossplay", cp)
    G_reader_settings:saveSetting("amboss_defaults_v1", nil)
    G_reader_settings:saveSetting("amboss_defaults_v2", nil)
    Store.applyOneTimeDefaults()
    for f in lfs.dir(Store.booksDir() .. "/" .. DIR) do
        local t = f:match("^(.*)%-%-r1%.epub$")
        if t then titles[#titles + 1] = t end
    end
    table.sort(titles)
    local articles = {}
    for i, title in ipairs(titles) do
        articles["A" .. i] = { title = title, course = "BMD", block = "Unit 1", book_id = "amboss-A" .. i .. "-r1",
            relpath = DIR .. title .. "--r1.epub", revision = 1, delivered = true }
        if title ~= FIRST then
            local ds = DocSettings:open(pathOf(title))
            ds:saveSetting("percent_finished", 0.1 + (i % 7) / 100)
            ds:saveSetting("doc_pages", 90 + i)
            ds:saveSetting("summary", { status = "reading" })
            ds:flush()
        end
    end
    Store.savePlan({ v = 1, generated_at = os.time(), this_week = {}, completed_sessions = {}, all_sessions = {},
        articles = articles, review_books = {} })
    check("the articles are on the reader", #titles >= 20, tostring(#titles))
    shelf:_selectChip("amboss")
    shelf:_rebuild()
    UIManager:setDirty(shelf, "ui"); UIManager:forceRePaint()
end)
step(2, function()
    clearNotices()
    shelf = top()
    local rec = itemNamed(shelf, "Continue reading")
    check("the AMBOSS tab, with Continue reading", shelf.chip == "amboss" and rec ~= nil, tostring(shelf.chip))
    if rec then shelf:_expandOpdsNav(rec) end
end)
step(2.5, function()
    clearNotices()
    shelf = top()
    check("Continue is open", depth(shelf) == 1, tostring(depth(shelf)))
    local n, what = settle("01-continue")
    check("Continue, first page: as a full repaint draws it", n == 0, what)
end)
for k = 1, 3 do
    step(1, function()
        shelf = top()
        shelf:onNextPage()
    end)
    step(2.5, function()
        clearNotices()
        shelf = top()
        local n, what = settle(string.format("%02d-turn", k + 1))
        check("page turn " .. k .. ": as a full repaint draws it", n == 0, what .. " (page " .. pageOf(shelf) .. ")")
    end)
end
-- A book opened from this page, its type made bigger (so its page count changes) and left at its middle by
-- Home: Bookshelf repaints just that row (the book it was sent Home from). Then another is closed for good.
local function firstBookOnPage(skip)
    for _i, rec in ipairs(top()._page_items or {}) do
        if type(rec) == "table" and rec.filepath and rec.filepath ~= skip then return rec end
    end
end
local opened
step(1, function()
    clearNotices()
    shelf = top()
    local rec = firstBookOnPage()
    check("a book on this page of Continue", rec ~= nil, rec and nameOf(rec) or "none")
    if rec then opened = rec.filepath; shelf:_openBook(rec) end
end)
step(8, function()
    clearNotices()
    local ui = ReaderUI.instance
    check("it is open", ui and ui.document and ui.document.file == opened, topName())
    local doc = ui.document
    local before = doc:getPageCount()
    ui:handleEvent(Event:new("SetFontSize", (doc.configurable.font_size or 22) + 6))
    local after = doc:getPageCount()
    info(string.format("its pages: %d before the bigger type, %d after", before, after))
    ui:handleEvent(Event:new("GotoPage", math.max(2, math.floor(after / 2))))
end)
step(2, function()
    clearNotices()
    ReaderUI.instance:handleEvent(Event:new("Home"))
end)
step(4, function()
    clearNotices()
    shelf = top()
    check("Home: back on Continue", shelf and shelf.name == "bookshelf" and depth(shelf) == 1, topName())
    local n, what = settle("05-home")
    check("its row after Home: as a full repaint draws it", n == 0, what .. " (page " .. pageOf(shelf) .. ")")
    local rec = firstBookOnPage(opened)
    check("another book on this page", rec ~= nil, rec and nameOf(rec) or "none")
    if rec then opened = rec.filepath; shelf:_openBook(rec) end
end)
step(8, function()
    clearNotices()
    local ui = ReaderUI.instance
    check("the other book is open", ui and ui.document and ui.document.file == opened, topName())
    ui:handleEvent(Event:new("GotoPage", 4))
end)
step(2, function()
    clearNotices()
    ReaderUI.instance:onClose()
end)
step(4, function()
    clearNotices()
    shelf = top()
    check("closed: back on Continue", shelf and shelf.name == "bookshelf" and depth(shelf) == 1, topName())
    local n, what = settle("06-closed")
    check("its row after the book closed: as a full repaint draws it", n == 0, what .. " (page " .. pageOf(shelf) .. ")")
end)
run(1)
