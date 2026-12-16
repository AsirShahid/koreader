-- One tap on a book in a Bookshelf list opens it (crossplay_shelf_tweaks.lua installListTapOpens), headless.
--   * in list view, a tap on the DESCRIPTION of a row whose book is not in the top panel opens that book, with no
--     preview tap first (Asir, Dec 16: the first tap only previewed, the firmer second press read as a long-press
--     and opened the details);
--   * a long-press on a row still opens the book's details on their Edit tab, and opens no book;
--   * covers keep Bookshelf's preview-then-open: a tap on a cover puts it in the top panel and opens nothing;
--   * the wrapper is installed once and only on the PB635; the expanded shelf, a bulk selection, catalogue records,
--     groups and stand-ins (skeletons) are left to Bookshelf.
-- Driven by tools/crossplay/listtap/run_e2e.sh after phase a of the hybrid test (same KO_HOME).
-- LISTTAP_MUTANT=off leaves the wrapper out: the tap check must then fail (it previews instead).
-- LISTTAP_ROTATE=1 runs the shelf in landscape (the Verta as Asir holds it).
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local InfoMessage = require("ui/widget/infomessage")
local ReaderUI = require("apps/reader/readerui")
local Screen = require("device").screen
local shots = os.getenv("KO_SHOTS")
local mutant = os.getenv("LISTTAP_MUTANT")

local failed, checks = 0, 0
local function check(name, ok, extra)
    checks = checks + 1
    io.stderr:write(string.format("CHECK %-74s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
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
local function topName()
    local w = top()
    if not w then return "none" end
    if w == ReaderUI.instance then return "reader" end
    return tostring(w.name or "?")
end
local function shot(name)
    UIManager:setDirty("all", "full"); UIManager:forceRePaint()
    Screen:shot(shots .. "/listtap-" .. name .. ".png")
end
local function gesture(kind, x, y)
    UIManager:sendEvent(Event:new("Gesture", {
        ges = kind, pos = Geom:new{ x = x, y = y, w = 0, h = 0 }, time = require("ui/time").realtime(),
    }))
end

local function walk(w, fn, seen, depth)
    seen = seen or {}; depth = depth or 0
    if type(w) ~= "table" or seen[w] or depth > 80 then return end
    seen[w] = true
    if fn(w) == "stop" then return end
    for i = 1, #w do walk(w[i], fn, seen, depth + 1) end
end
local function textOf(w)
    local out = {}
    walk(w, function(t) if type(t.text) == "string" and #t.text > 0 then out[#out + 1] = t.text end end)
    return table.concat(out, " / ")
end
-- List rows: ListRow's InputContainer (cover_w, and Tap + Hold + DoubleTap on the whole row).
local function listRows(shelf)
    local rows = {}
    walk(shelf, function(t)
        if t.cover_w ~= nil and type(t.ges_events) == "table" and t.ges_events.Tap and t.ges_events.Hold
                and t.ges_events.DoubleTap and t.dimen and t.dimen.w and t.dimen.w > 0 then
            rows[#rows + 1] = t
            return "stop"
        end
    end)
    return rows
end
-- The point a reader taps to touch a row's description: the text column, a little over half way down.
local function descPoint(r)
    local d = r.dimen
    return d.x + r.cover_w + math.floor((d.w - r.cover_w) / 2), d.y + math.floor(d.h * 0.6)
end
local function stem(path) return path and path:match("([^/]+)%.epub$") or "" end
local function heroPath(shelf)
    local b = shelf._preview_book or (shelf._currentHeroBook and shelf:_currentHeroBook())
    return b and b.filepath
end

local steps = {}
local function step(delay, fn) steps[#steps + 1] = { delay, fn } end
local function run(i)
    local s = steps[i]
    if not s then
        io.stderr:write(string.format("LISTTAP %s (%d checks)\n", failed == 0 and checks > 0 and "PASS" or ("FAIL " .. failed), checks))
        UIManager:quit()
        return
    end
    UIManager:scheduleIn(s[1], function()
        local ok, err = pcall(s[2])
        if not ok then check("step " .. i .. " ran", false, tostring(err)) end
        run(i + 1)
    end)
end

local ShelfTweaks = require("crossplay_shelf_tweaks")
local shelf, calls, target_path, cover_target = nil, {}, nil, nil
local function watch(name)
    local orig = shelf[name]
    shelf[name] = function(self, b, opts, ...)
        calls[#calls + 1] = { name = name, path = b and b.filepath, active = type(opts) == "table" and opts.active or nil }
        return orig(self, b, opts, ...)
    end
end
local function called(name)
    for _, c in ipairs(calls) do if c.name == name then return c end end
end

-- 1. Logic: which taps are CrossPlay's, against stand-ins.
step(5, function()
    clearNotices()
    local opened
    local function bwWith(fields)
        local bw = { _selection = { isActive = function() return fields.selecting == true end },
            _isRemoteRecord = function(_, b) return b.filepath:find("^OPDS://") ~= nil end,
            _openOnDoubleTap = function(_, b) opened = b.filepath end }
        for k, v in pairs(fields) do bw[k] = v end
        return { live = bw }
    end
    local book = { filepath = "/books/A.epub" }
    opened = nil
    check("logic: a book on the normal shelf opens", ShelfTweaks.openFromList(book, bwWith({})) == true and opened == "/books/A.epub")
    opened = nil
    check("logic: the expanded shelf keeps its own tap", ShelfTweaks.openFromList(book, bwWith({ _expanded = true })) == false and opened == nil)
    check("logic: a bulk selection keeps the pick", ShelfTweaks.openFromList(book, bwWith({ selecting = true })) == false and opened == nil)
    check("logic: a catalogue record keeps Bookshelf's tap", ShelfTweaks.openFromList({ filepath = "OPDS://x/1" }, bwWith({})) == false and opened == nil)
    check("logic: a loading stand-in does nothing", ShelfTweaks.openFromList({ filepath = "/b.epub", skeleton = true }, bwWith({})) == false)
    check("logic: no shelf on screen leaves it alone", ShelfTweaks.openFromList(book, { live = nil }) == false)
    check("logic: a closed shelf leaves it alone", ShelfTweaks.openFromList(book, bwWith({ _closed = true })) == false)
    check("logic: books are books; folders, series, authors are not",
        ShelfTweaks.isBookItem(book) and not ShelfTweaks.isBookItem({ kind = "folder", filepath = "/books" })
        and not ShelfTweaks.isBookItem({ books = {}, filepath = "/s" }) and not ShelfTweaks.isBookItem({ kind = "author" })
        and not ShelfTweaks.isBookItem({ kind = "opds_nav", filepath = "OPDS://n" }))
    -- A stand-in ListRow: the wrapper hands a book row a copy whose on_book_tap opens; groups get the caller's table.
    local seen = {}
    local LR = { new = function(o) seen[#seen + 1] = o return o end }
    check("install: other readers get no wrapper", ShelfTweaks.installListTapOpens({ model = "KindlePW5" }, LR) == false and LR._crossplay_tap_opens == nil)
    check("install: the Verta gets it", ShelfTweaks.installListTapOpens({ model = "PB635" }, LR, bwWith({})) == true)
    check("install: only once", ShelfTweaks.installListTapOpens({ model = "PB635" }, LR) == false)
    local taps = 0
    local shared = { item = book, on_book_tap = function() taps = taps + 1 end }
    local o = LR.new(shared)
    check("wrapper: a book row gets a copy, the caller's table is untouched", o ~= shared and shared.on_book_tap ~= o.on_book_tap and o.item == book)
    opened = nil
    o.on_book_tap(book, 1)
    check("wrapper: the row's tap opens and skips Bookshelf's preview", opened == "/books/A.epub" and taps == 0)
    local g = { item = { kind = "folder", filepath = "/books" }, on_book_tap = shared.on_book_tap }
    check("wrapper: a group row is passed through as it is", LR.new(g) == g)
end)

-- 2. The real shelf: Bookshelf on top, the Home shelf shown as a list.
step(1, function()
    clearNotices()
    shelf = top()
    check("Bookshelf on top", shelf and shelf.name == "bookshelf", topName())
    local Hooks = require("crossplay_hooks")
    check("hook: n/a on this emulator at start (not the Verta)", Hooks.state[ShelfTweaks.LIST_TAP_ID] ~= nil
        and Hooks.state[ShelfTweaks.LIST_TAP_ID].state == "n/a", Hooks.state[ShelfTweaks.LIST_TAP_ID] and Hooks.state[ShelfTweaks.LIST_TAP_ID].state)
    if mutant ~= "off" then
        check("hook: installs into the real Bookshelf as the Verta", ShelfTweaks.installListTapOpens({ model = "PB635" }) == true)
        check("hook: reports ok", Hooks.state[ShelfTweaks.LIST_TAP_ID].state == "ok", Hooks.state[ShelfTweaks.LIST_TAP_ID].detail)
    end
    local TabModel = require("lib/bookshelf_tab_model")
    local tabs = TabModel.load()
    local hit
    for _, t in ipairs(tabs) do if t.id == "all" then hit = t end end
    hit = hit or tabs[1]
    hit.view_mode = "list"
    TabModel.save(tabs)
    shelf:_selectChip(hit.id)
    shelf:_rebuild()
    UIManager:setDirty(shelf, "ui"); UIManager:forceRePaint()
    local rot = tonumber(os.getenv("LISTTAP_ROTATE") or "0")
    if rot ~= 0 then
        require("crossplay_corner").rotateLibrary(shelf, rot)
        UIManager:setDirty("all", "full"); UIManager:forceRePaint()
    end
end)

-- 3. Tap the description of a row whose book is not in the top panel.
step(1.5, function()
    shelf = top()
    shot("01-list")
    for _, n in ipairs({ "_previewBook", "_openBook", "_showBookDetail" }) do watch(n) end
    local hero = heroPath(shelf)
    local rows = listRows(shelf)
    check("list rows on screen", #rows >= 1, tostring(#rows))
    local r
    for _, row in ipairs(rows) do
        if not textOf(row):find(stem(hero), 1, true) then r = row break end
    end
    check("a row for a book that is not in the top panel", r ~= nil, "top panel: " .. stem(hero))
    if not r then return end
    target_path = nil
    for _, n in ipairs({ "Alpha Book", "Beta Book", "Gamma Book", "Chapters Fixture" }) do
        if textOf(r):find(n, 1, true) then target_path = n end
    end
    calls = {}
    local x, y = descPoint(r)
    io.stderr:write(string.format("INFO tap on the description of %s at %d,%d (top panel %s)\n", tostring(target_path), x, y, stem(hero)))
    gesture("tap", x, y)
end)
step(3, function()
    local opened = called("_openBook")
    check("one tap on the description opens that book", ReaderUI.instance ~= nil and topName() == "reader"
        and stem(ReaderUI.instance.document and ReaderUI.instance.document.file) == target_path,
        topName() .. " " .. tostring(ReaderUI.instance and ReaderUI.instance.document and stem(ReaderUI.instance.document.file)))
    check("... through Bookshelf's open, with no preview first", opened ~= nil and stem(opened.path) == target_path and called("_previewBook") == nil)
    check("... and no details", called("_showBookDetail") == nil)
    shot("02-opened")
    if ReaderUI.instance then ReaderUI.instance:onClose() end
end)

-- 4. A long-press on a row: the details, on their Edit tab; no book.
step(3, function()
    clearNotices()
    shelf = top()
    check("back on the shelf after closing the book", shelf and shelf.name == "bookshelf", topName())
    for _, n in ipairs({ "_previewBook", "_openBook", "_showBookDetail" }) do watch(n) end
    local rows = listRows(shelf)
    local r = rows[#rows]
    if not r then check("a row to hold", false) return end
    calls = {}
    local x, y = descPoint(r)
    gesture("hold", x, y)
end)
step(1.5, function()
    local d = called("_showBookDetail")
    check("a long-press still opens the details, on the Edit tab", d ~= nil and d.active == "edit", d and tostring(d.active))
    check("... and opens no book", called("_openBook") == nil and not ReaderUI.instance)
    shot("03-hold")
    local w = top()
    if w and w ~= shelf then UIManager:close(w) end
end)

-- 5. Covers keep Bookshelf's preview-then-open.
step(1, function()
    clearNotices()
    shelf = top()
    local TabModel = require("lib/bookshelf_tab_model")
    local tabs = TabModel.load()
    for _, t in ipairs(tabs) do if t.id == shelf.chip then t.view_mode = "covers" end end
    TabModel.save(tabs)
    shelf:_rebuild()
    UIManager:setDirty(shelf, "ui"); UIManager:forceRePaint()
end)
step(1.5, function()
    shelf = top()
    for _, n in ipairs({ "_previewBook", "_openBook", "_showBookDetail" }) do watch(n) end
    local hero = heroPath(shelf)
    cover_target = nil
    walk(shelf, function(t)
        if cover_target == nil and type(t.book) == "table" and type(t.book.filepath) == "string" and t.book.filepath ~= hero
                and t.dimen and t.dimen.w and t.dimen.w > 0 and t.dimen.y and t.dimen.y > Screen:getHeight() * 0.3
                and type(t.onTap) == "function" then
            cover_target = t
            return "stop"
        end
    end)
    check("a cover for a book that is not in the top panel", cover_target ~= nil)
    if not cover_target then return end
    calls = {}
    local d = cover_target.dimen
    gesture("tap", d.x + math.floor(d.w / 2), d.y + math.floor(d.h / 2))
end)
step(2, function()
    local p = called("_previewBook")
    check("covers: one tap previews the book (Bookshelf's own behaviour)", p ~= nil and cover_target and p.path == cover_target.book.filepath)
    check("covers: ... and opens nothing", called("_openBook") == nil and not ReaderUI.instance, topName())
    shot("04-cover-preview")
end)
run(1)
