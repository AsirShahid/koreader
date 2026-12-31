-- Item 149: the home screen's book card has the book's author the first time it is drawn after a book that KOReader
-- had never read into its library (no book info row): an AMBOSS article fetched on a tap, a file put on the card by
-- hand. Before, the card drew the file's name and no author, and the real ones came about a second later in a
-- second redraw (Asir, Dec 23: "the author line not rendering properly right away when switching from amboss to a
-- real book"). CrossPlay now queues the open book for a background read when it opens (CrossPlay:reindexOpened).
-- Driven by tools/crossplay/authorline/run_e2e.sh on the Verta's "Bookshelf + Kinda's reading menus" home.
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local Key = require("device/key")
local ReaderUI = require("apps/reader/readerui")
local BIM = require("bookinfomanager")
local Reindex = require("crossplay_reindex")
local Screen = require("device").screen
local shots = os.getenv("KO_SHOTS")
local article, novel = os.getenv("AUTHORLINE_ARTICLE"), os.getenv("AUTHORLINE_NOVEL")
local synced = os.getenv("AUTHORLINE_SYNCED") -- read for its text only, as the sweep after a sync does
local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-74s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local function send(kind, name) UIManager:sendEvent(Event:new(kind, Key:new(name, {}))) end
local function tapKey(name) send("KeyPress", name); send("KeyRelease", name) end
local function shelf()
    for _, e in ipairs(UIManager._window_stack) do
        if e.widget.name == "bookshelf" then return e.widget end
    end
end
local function top()
    local st = UIManager._window_stack
    local w = st[#st] and st[#st].widget
    return w and ((w == ReaderUI.instance and "reader") or tostring(w.name or "?")) or "none"
end
local function row(fp)
    local ok, r = pcall(BIM.getBookInfo, BIM, fp, false)
    return ok and r or nil
end
local function pending()
    local n = 0
    for _ in pairs(G_reader_settings:readSetting(Reindex.KEY) or {}) do n = n + 1 end
    return n
end

-- Bookshelf's own reads of a book, after the fact: the card must not need one.
local shelf_reads = {}
local extract = BIM.extractInBackground
BIM.extractInBackground = function(self, files)
    if Reindex.idle() then
        for _i, f in ipairs(files) do
            shelf_reads[f.filepath] = true
            io.stderr:write(string.format("SHELF READ %s %sx%s on %s, row %s\n", f.filepath:match("[^/]+$"),
                tostring(f.cover_specs and f.cover_specs.max_cover_w), tostring(f.cover_specs and f.cover_specs.max_cover_h),
                top(), tostring((row(f.filepath) or {}).cover_fetched)))
        end
    end
    return extract(self, files)
end
local function coverFits(fp)
    local s, r = shelf(), row(fp)
    local d = s and s._hero_dims
    return r ~= nil and d ~= nil and not Reindex.coverShort(r, { max_cover_w = d.hero_cover_w, max_cover_h = d.hero_cover_h })
        and r.has_cover == "Y", r and (tostring(r.cover_w) .. "x" .. tostring(r.cover_h)) or "no row"
end

-- Every text the book card draws.
local SKIP = { parent = true, bw = true, ui = true, dialog = true, show_parent = true, face = true, bb = true, _bb = true,
    book = true, cover_bb = true, image = true, _image = true }
local function texts(w, acc, seen, budget)
    if type(w) ~= "table" or seen[w] or budget.n <= 0 then return end
    seen[w] = true
    budget.n = budget.n - 1
    if type(w.text) == "string" and w.text ~= "" and type(w.paintTo) == "function" then acc[#acc + 1] = w.text end
    for k, v in pairs(w) do
        if type(v) == "table" and not SKIP[k] then texts(v, acc, seen, budget) end
    end
end
local function card()
    local s, acc = shelf(), {}
    if s and s._hero_card then texts(s._hero_card, acc, {}, { n = 4000 }) end
    return acc
end
local function has(acc, want)
    for _, t in ipairs(acc) do
        if t:find(want, 1, true) then return true end
    end
    return false
end
local function shot(name) Screen:shot(shots .. "/" .. name .. ".png") end -- the frame as it stands, nothing forced

local steps, i = {}, 0
local function step(d, fn) steps[#steps + 1] = { d, fn } end
local function finish()
    io.stderr:write(failed == 0 and "AUTHOR LINE PASS\n" or ("AUTHOR LINE FAIL " .. failed .. "\n"))
    G_reader_settings:flush()
    UIManager:quit()
end
local function run()
    i = i + 1
    local s = steps[i]
    if not s then return finish() end
    UIManager:scheduleIn(s[1], function()
        local ok, err = pcall(s[2])
        if not ok then check("step " .. i .. " ran without error", false, tostring(err)) end
        run()
    end)
end

step(6, function()
    check("home is the shelf", top() == "bookshelf", top())
    check("the article was never read into the library (no book info row)", row(article) == nil)
    shelf():_launchReader(article)
end)
step(8, function()
    check("the article is open", top() == "reader", top())
    local r = row(article)
    check("opened, it was read in the background: a finished row", r ~= nil and Reindex.rowState(r, true) == "done",
        r and tostring(r.in_progress) or "no row")
    check("... with the author the file names", r ~= nil and r.authors == "AMBOSS", tostring(r and r.authors))
    check("... and its cover, at the card's size", coverFits(article))
    check("the read is over for KOReader too, within seconds", not BIM:isExtractingInBackground() and Reindex.idle())
    tapKey("Home")
end)
step(0.4, function()
    shot("authorline-article-first-home")
    local acc = card()
    check("first Home after the article: the shelf is on top", top() == "bookshelf", top())
    check("... and its book card has the author at once", has(acc, "AMBOSS"), table.concat(acc, " | "):sub(1, 160))
    check("... under the article's title", has(acc, "The Heart"))
end)
-- A book the library already knows is not queued again, and its card is as it was.
step(2, function()
    check("the novel has a row already (the shelf read it)", row(novel) ~= nil)
    shelf():_launchReader(novel)
end)
step(6, function()
    -- The article leaves the queue when the run that read it looks again (it polls once a second while a read runs).
    check("the queue is empty again, and a book with a finished row was not queued", pending() == 0, tostring(pending()))
    tapKey("Home")
end)
step(0.4, function()
    shot("authorline-novel-home")
    local acc = card()
    check("Home after the novel: its author at once", has(acc, "Jane Austen"), table.concat(acc, " | "):sub(1, 160))
    check("... and not the article's", not has(acc, "AMBOSS"))
    check("Bookshelf never had to read the article itself", not shelf_reads[article])
end)
-- A synced book: its row has the text and no cover until it is opened.
step(2, function() extract(BIM, { { filepath = synced } }) end)
step(12, function()
    local r = row(synced)
    check("the synced book has its text and no cover", r ~= nil and r.has_meta == "Y" and r.cover_fetched ~= "Y")
    shelf_reads[synced] = nil -- the shelf may have asked for it before, on another screen
    shelf():_launchReader(synced)
end)
step(8, function()
    check("opened, its cover is there at the card's size", coverFits(synced))
    tapKey("Home")
end)
step(1.5, function()
    shot("authorline-synced-home")
    check("home: Bookshelf did not read it again", not shelf_reads[synced] and top() == "bookshelf", top())
end)
run()
