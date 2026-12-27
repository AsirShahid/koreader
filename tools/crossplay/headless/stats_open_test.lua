-- Reading Stats opens a book (shelf/items/readingstats/files.lua, Stats:openInReader). Run by
-- tools/crossplay/statsopen/run_e2e.sh: STATSOPEN_PHASE=seed (the file browser in front, no third-party plugins), then
-- STATSOPEN_PHASE=open (the pinned Kinda and Bookshelf, Bookshelf's home in front). Checks that need the book to have
-- opened are marked "[open]"; STATSOPEN_MUTANT=1 makes the button do nothing, and every one of them must then fail.
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local DataStorage = require("datastorage")
local Dispatcher = require("dispatcher")
local FM = require("apps/filemanager/filemanager")
local ReaderUI = require("apps/reader/readerui")
local SQ3 = require("lua-ljsqlite3/init")
local UIManager = require("ui/uimanager")
local util = require("util")
local Screen = require("shelf/items/readingstats/screen")
local Files = require("shelf/items/readingstats/files")

local PHASE = os.getenv("STATSOPEN_PHASE") or "seed"
local DIR = os.getenv("STATSOPEN_DIR")
local A, B, C = DIR .. "/Open Fixture A.epub", DIR .. "/Open Fixture B.epub", DIR .. "/Open Fixture C.epub"
local DB_PATH = DataStorage:getSettingsDir() .. "/statistics.sqlite3"

if os.getenv("STATSOPEN_MUTANT") == "1" then
    Screen.openInReader = function() return true end
    H.say("MUTANT: the open button does nothing")
end

local function rows(sql, ...)
    local conn = SQ3.open(DB_PATH)
    local stmt = conn:prepare(sql)
    stmt:reset()
    if select("#", ...) > 0 then stmt:bind(...) end
    local out = {}
    for r in stmt:rows() do
        local t = {}
        for i = 1, #r do t[i] = type(r[i]) == "cdata" and tonumber(r[i]) or r[i] end
        out[#out + 1] = t
    end
    stmt:close()
    conn:close()
    return out
end
local function exec(sql)
    local conn = SQ3.open(DB_PATH)
    conn:exec(sql)
    conn:close()
end
local function idOf(title) local r = rows("SELECT id FROM book WHERE title = ?;", title)[1] return r and r[1] end
local function live() return Screen.live end
local function readerFile()
    local ui = ReaderUI.instance
    return ui and ui.document and ui.document.file or nil
end
local function onBook(title)
    local s = live()
    local b = s and s:book()
    return s ~= nil and H.top() == s and s.tab == "books" and b ~= nil and (title == nil or b.title == title)
end
--- Taps the middle of what was painted under `id` on Reading Stats.
local function tapHit(id)
    local s = live()
    if not s then return false end
    UIManager:forceRePaint()
    local r = s:hitRect(id)
    if not r then return false end
    H.current = s
    H.tapBody(r.x + r.w / 2, r.y + r.h / 2)
    return true
end
local function infoText()
    local InfoMessage = require("ui/widget/infomessage")
    for _i, e in ipairs(UIManager._window_stack) do
        if getmetatable(e.widget) == InfoMessage then return tostring(e.widget.text), e.widget end
    end
end
local function action(name)
    Dispatcher:execute({ [name] = true })
    UIManager:forceRePaint()
end
local function closeStats()
    if live() then live():close() end
    UIManager:forceRePaint()
end
--- Leaves the book the way Home does (the reader closes and the library comes back; under Bookshelf, its own way).
local function leaveBook()
    local ui = ReaderUI.instance
    if ui and ui.document then
        H.dismissInfo()
        ui:handleEvent(require("ui/event"):new("Home"))
    end
end
local function stackIndex(pred)
    for k, e in ipairs(UIManager._window_stack) do if pred(e.widget) then return k end end
end
-- What is drawn between a tap on Open and the new book (Asir, Dec 26: "Opening a book from the stats page first goes
-- to the home screen?"): every paint of a window that was under Reading Stats at the tap (Bookshelf's home, the file
-- browser, the book being read). Reading Stats itself, KOReader's "Opening file" message and the new book do not
-- count. `shot`: also a screenshot of what is on the screen while the new book loads, taken right after the repaint
-- KOReader does before it starts on the book (ReaderUI:showReaderCoroutine).
local drawn, unwatch = nil, {}
local function watchPaints(shot)
    drawn = {}
    local s = live()
    for _i, e in ipairs(UIManager._window_stack) do
        local w = e.widget
        if type(w) == "table" and w ~= s and not unwatch[w] then
            local name = (w == ReaderUI.instance and "the book being read") or (w == FM.instance and "the file browser")
                or (w.name == "bookshelf" and "Bookshelf's home") or tostring(w.name or "a window")
            local own, paint = rawget(w, "paintTo"), w.paintTo
            w.paintTo = function(self, ...)
                if drawn then drawn[#drawn + 1] = name end
                return paint(self, ...)
            end
            unwatch[w] = function() rawset(w, "paintTo", own) end
        end
    end
    if shot then
        local orig = ReaderUI.showReaderCoroutine
        ReaderUI.showReaderCoroutine = function(self, ...)
            ReaderUI.showReaderCoroutine = orig
            local force = UIManager.forceRePaint
            UIManager.forceRePaint = function(um, ...)
                UIManager.forceRePaint = force
                force(um, ...)
                pcall(function() require("device").screen:shot(H.out .. "/" .. shot .. ".png") end)
            end
            local ok, err = pcall(orig, self, ...)
            UIManager.forceRePaint = force
            if not ok then error(err, 0) end
        end
    end
end
--- Ends the watch: how many paints there were, and of what (each name once, in order).
local function stopWatch()
    local got = drawn or {}
    drawn = nil
    for _w, undo in pairs(unwatch) do undo() end
    unwatch = {}
    local seen, names = {}, {}
    for _i, n in ipairs(got) do
        if not seen[n] then seen[n] = true names[#names + 1] = n end
    end
    return #got, #names > 0 and table.concat(names, ", ") or "nothing"
end

local steps = {}
local function add(delay, fn) steps[#steps + 1] = { delay, fn } end

if PHASE == "seed" then
    -- Each book opened once in the reader, as on the Verta: the statistics plugin names it and the sidecar has its md5.
    for _i, path in ipairs({ A, B, C }) do
        add(0.5, function() ReaderUI:showReader(path) end)
        add(2.0, function()
            if readerFile() ~= path then return "wait" end
            leaveBook()
        end)
        add(1.0, function() if readerFile() then return "wait" end end)
    end
    add(0.5, function()
        local base = os.time() - 2 * 86400
        for i, path in ipairs({ A, B, C }) do
            local md5 = Files.sidecarMd5(path)
            local r = md5 and rows("SELECT id, pages FROM book WHERE md5 = ?;", md5)[1]
            H.check("statistics know " .. path:match("[^/]+$") .. " by its sidecar md5", r ~= nil, md5)
            if r then
                local conn = SQ3.open(DB_PATH)
                local st = conn:prepare("INSERT OR IGNORE INTO page_stat_data (id_book, page, start_time, duration, total_pages) VALUES (?, ?, ?, 60, ?);")
                for p = 1, 10 do st:reset():bind(r[1], p, base + i * 3600 + p * 61, r[2] or 100):step() end
                st:close()
                conn:close()
            end
        end
        H.check("the file browser is in front (no Bookshelf in this start)", Files.front() == "library", (Files.front()))
        local idB = idOf("Open Fixture B")
        local s = FM.instance.shelf:openReadingStats({ tab = "books", book = idB })
        UIManager:forceRePaint()
        H.check("library: Reading Stats shows B inside Books", s == live() and onBook("Open Fixture B"))
        H.check("library: its button says Open book", s and s:openLabel(s:book()) == "Open book" and s:hitRect("open:button") ~= nil
            and s:hitRect("open:title") ~= nil)
        H.shot("so-open-01-library-book")
        watchPaints("so-open-01b-library-while-b-opens")
        tapHit("open:button")
    end)
    add(1.5, function()
        if readerFile() ~= B then return "wait" end
    end)
    add(0.5, function()
        local n, what = stopWatch()
        local lo = Screen.last_open or {}
        H.check("[open] library: Open book opens B in the reader", readerFile() == B, readerFile())
        H.check("[open] library: Reading Stats is closed", live() == nil)
        H.check("[open] library: ... under the new book, and the file browser was not drawn on the way", readerFile() == B
            and n == 0 and lo.closed == "under the new book", n .. " paint(s): " .. what .. "; closed " .. tostring(lo.closed))
        H.check("[open] library: found in the history, opened the file browser's way", lo.where == "history" and lo.how == "library",
            tostring(lo.where) .. " / " .. tostring(lo.how))
        closeStats()
        leaveBook()
    end)
    add(1.0, function()
        if readerFile() then return "wait" end
        -- For the next start: A replaced by a retitled copy (its sidecar kept, as Sync Books does), B out of the
        -- history (only the folder walk can find it), C deleted.
        local before = Files.sidecarMd5(A)
        local i = assert(io.open(os.getenv("STATSOPEN_A2"), "rb"))
        local data = i:read("*a")
        i:close()
        local o = assert(io.open(A, "wb"))
        o:write(data)
        o:close()
        H.check("A swapped: the sidecar keeps the first md5, the new file has another", Files.sidecarMd5(A) == before
            and util.partialMD5(A) ~= before, tostring(before) .. " / " .. tostring(util.partialMD5(A)))
        local RH = require("readhistory")
        RH:removeItemByPath(B)
        H.check("B is out of the history", RH:getIndexByFile(B) == nil)
        os.remove(C)
        H.check("C's file is gone", require("libs/libkoreader-lfs").attributes(C, "mode") == nil)
        G_reader_settings:flush()
    end)
else
    local reader_a, was_in_b
    add(1.0, function()
        H.dismissInfo()
        local front = Files.front()
        H.check("Bookshelf's home is in front", front == "bookshelf", front)
        local idA = idOf("Open Fixture A")
        H.check("the statistics hold A under its old title, B and C", idA and idOf("Open Fixture B") and idOf("Open Fixture C"))
        local s = FM.instance.shelf:openReadingStats({ tab = "books", book = idA })
        UIManager:forceRePaint()
        H.check("Reading Stats shows A inside Books", s == live() and onBook("Open Fixture A"))
        H.check("its button says Open book", s and s:openLabel(s:book()) == "Open book" and s:hitRect("open:button") ~= nil)
        H.shot("so-open-02-bookshelf-book")
        watchPaints("so-open-02b-bookshelf-while-a-opens")
        tapHit("open:button")
    end)
    add(2.0, function()
        if readerFile() ~= A then return "wait" end
    end)
    add(1.0, function()
        local n, what = stopWatch()
        H.dismissInfo()
        local lo = Screen.last_open or {}
        H.check("[open] Bookshelf: Open book opens A (the retitled copy, found by its sidecar md5)", readerFile() == A, readerFile())
        H.check("[open] ... and Bookshelf's home was not drawn on the way (Reading Stats closed under the book)",
            readerFile() == A and n == 0 and lo.closed == "under the new book", n .. " paint(s): " .. what .. "; closed " .. tostring(lo.closed))
        H.check("[open] ... found in the history and opened through Bookshelf", lo.where == "history" and lo.how == "bookshelf",
            tostring(lo.where) .. " / " .. tostring(lo.how))
        H.check("[open] ... Reading Stats is closed and the book is in front", live() == nil and Files.front() == "reader", (Files.front()))
        local bi = stackIndex(function(w) return type(w) == "table" and w.name == "bookshelf" end)
        local ri = stackIndex(function(w) return w == ReaderUI.instance end)
        local bw = bi and UIManager._window_stack[bi].widget
        H.check("[open] ... Bookshelf is under the book and knows it opened it (closing it comes back there)",
            bi ~= nil and ri ~= nil and bi < ri and bw._opened_book == true, tostring(bi) .. " < " .. tostring(ri))
        reader_a = ReaderUI.instance
        action("book_statistics")
        local s = live()
        local b = s and s:book()
        H.check("[open] in A, Current book: the open book, under its new title, says Back to reading",
            onBook("Open Fixture A, Second Edition") and b.open == true and s:openLabel(b) == "Back to reading", b and b.title)
        H.shot("so-open-03-back-to-reading")
        tapHit("open:button")
    end)
    add(1.0, function()
        H.check("[open] Back to reading: Reading Stats closes, the same reader and book stay", live() == nil
            and reader_a ~= nil and ReaderUI.instance == reader_a and readerFile() == A)
        action("book_statistics")
        local s = live()
        if s then s:goTo({ tab = "books", book = idOf("Open Fixture B") }) end
        UIManager:forceRePaint()
        H.check("in A, B's page says Open book", onBook("Open Fixture B") and s:openLabel(s:book()) == "Open book")
        H.shot("so-open-04-other-book-in-reader")
        watchPaints("so-open-04b-in-a-while-b-opens")
        tapHit("open:title")
    end)
    add(2.0, function()
        if readerFile() ~= B then return "wait" end
    end)
    add(1.0, function()
        local n, what = stopWatch()
        H.dismissInfo()
        local lo = Screen.last_open or {}
        H.check("[open] a tap on B's title in A switches the reader to B", readerFile() == B, readerFile())
        H.check("[open] ... and neither A nor Bookshelf's home was drawn on the way", readerFile() == B and n == 0
            and lo.closed == "under the new book", n .. " paint(s): " .. what .. "; closed " .. tostring(lo.closed))
        H.check("[open] ... B was found by the folder walk (it is not in the history)", lo.where == "folder" and Files.walked >= 1,
            tostring(lo.where) .. ", " .. tostring(Files.walked) .. " sidecars read")
        H.check("[open] ... and opened as a switch of book", lo.how == "reader", tostring(lo.how))
        action("shelf_reading_stats")
        local s = live()
        if s then s:goTo({ tab = "books", book = idOf("Open Fixture C") }) end
        tapHit("open:button")
    end)
    add(0.8, function()
        local text = infoText()
        H.check("[open] C (deleted): the reader says it is not on it any more", text == "Open Fixture C is not on this reader any more.", text)
        H.check("... Reading Stats stays, and B stays open", live() ~= nil and readerFile() == B)
        H.shot("so-open-05-not-on-reader")
        H.dismissInfo()
        closeStats()
        was_in_b = readerFile() == B
        leaveBook()
    end)
    add(1.5, function()
        UIManager:forceRePaint()
        local front = Files.front()
        if front ~= "bookshelf" and readerFile() then return "wait" end
        H.check("[open] leaving B (switched to from inside A) comes back to Bookshelf", was_in_b and front == "bookshelf",
            tostring(was_in_b) .. ", " .. tostring(front))
        H.shot("so-open-06-after-close")
    end)
end

H.run(steps)
