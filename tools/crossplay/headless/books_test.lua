-- Recently read lists books only, and Before you go's X after a finished book, in headless KOReader with
-- Kinda installed. Driven by tools/crossplay/books/run_e2e.sh, which starts KOReader twice on one KO_HOME:
--   BOOKS_PHASE=history  the history on disk starts with two news posts (an xkcd and a HOOPS post) above two
--                        books, and "lastfile" is the xkcd post: CrossPlay's load-time clean drops them, a
--                        post read now leaves the history again, a book stays
--   BOOKS_PHASE=byg      Kinda's Before you go: X on an unfinished book comes back to the book, X after
--                        Mark as finished goes home, finished then unfinished comes back, "Read now" opens
--                        the next book instead of going home
--   BOOKS_PHASE=keys     the page buttons at the end of a book (item 161): forward on the last page marks the
--                        book finished, back undoes it, forward on a finished book closes it; a tap past the
--                        end marks nothing; a book finished before stays finished; a book on hold goes back
--                        on hold; both buttons are the full refresh; a held button's repeats close nothing
-- BOOKS_OLD=1 skips the new hooks the way 0.3.10 lacked them (the mutation run). Prints CHECK lines and
-- "BOOKS <phase> PASS" / "BOOKS <phase> FAIL n".
local UIManager = require("ui/uimanager")
local InfoMessage = require("ui/widget/infomessage")
local ReaderUI = require("apps/reader/readerui")
local FM = require("apps/filemanager/filemanager")
local DocSettings = require("docsettings")
local ReadHistory = require("readhistory")

local shots = os.getenv("KO_SHOTS")
local phase = os.getenv("BOOKS_PHASE") or "history"
local dir = os.getenv("BOOKS_DIR")
local news = os.getenv("BOOKS_NEWS")
local old = os.getenv("BOOKS_OLD") == "1"
local A, B, C = dir .. "/Book A.epub", dir .. "/Book B.epub", dir .. "/Book C.epub"
local XKCD = news .. "/xkcd.com/24-12-12_10-00_Holes.epub"
local HOOPS = news .. "/HOOPS Feed/24-12-12_09-00_Desk notes.epub"

local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-66s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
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
    if w == FM.instance then return "library" end
    return tostring(w.name or w.item_id or "?")
end
local function shot(name)
    clearNotices()
    UIManager:setDirty("all", "full")
    UIManager:forceRePaint()
    require("device").screen:shot(shots .. "/" .. name .. ".png")
end
local function files(list)
    local t = {}
    for _i, f in ipairs(list) do t[#t + 1] = (f:match("([^/]+)$") or f):gsub("%.epub$", "") end
    return table.concat(t, ", ")
end
local function histFiles()
    local t = {}
    for _i, item in ipairs(ReadHistory.hist) do t[#t + 1] = item.file end
    return t
end
local function onDisk()
    local ok, data = pcall(dofile, require("datastorage"):getDataDir() .. "/history.lua")
    local t = {}
    for _i, v in ipairs(ok and data or {}) do t[#t + 1] = v.file end
    return t
end
local function has(list, file)
    for _i, f in ipairs(list) do if f == file then return true end end
    return false
end
local function home() -- back to the home screen the way Kinda's "‹ Home" does it
    if ReaderUI.instance then ReaderUI.instance:onHome() end
end

local steps = {}
local function step(delay, fn) steps[#steps + 1] = { delay, fn } end
local function finish()
    io.stderr:write(failed == 0 and ("BOOKS " .. phase .. " PASS\n") or ("BOOKS " .. phase .. " FAIL " .. failed .. "\n"))
    G_reader_settings:flush()
    UIManager:quit()
end
local function run(i)
    local s = steps[i]
    if not s then return finish() end
    UIManager:scheduleIn(s[1], function()
        local ok, err = pcall(s[2])
        if not ok then check("step " .. i .. " ran without error", false, tostring(err)) end
        run(i + 1)
    end)
end

local Data
local function page() -- the Before you go page on top
    local w = top()
    return w and w.name == "kinda_before_you_go" and w or nil
end
local function centre(r) return { x = r.x + math.floor(r.w / 2), y = r.y + math.floor(r.h / 2) } end
local function tapOn(p, which)
    UIManager:forceRePaint() -- paintTo fills the hit boxes
    local r = p.hit and p.hit[which]
    if not r then check("Before you go has a " .. which .. " box", false) return end
    p:onTap(nil, { pos = centre(r) })
end
local function endOfBook()
    clearNotices()
    ReaderUI.instance.status:onEndOfBook()
end

if phase == "history" then
    step(2, function()
        clearNotices()
        Data = require("kinda/data")
        local h = histFiles()
        if old then
            check("(0.3.10) the posts are still in the history", has(h, XKCD) and has(h, HOOPS), files(h))
            check("(0.3.10) the current book is the xkcd post", Data.current_book() == XKCD, tostring(Data.current_book()))
            shot("home-before")
            return
        end
        check("history starts with the two books only", #h == 2 and h[1] == B and h[2] == A, files(h))
        check("the xkcd post is not in the history", not has(h, XKCD))
        check("the HOOPS post is not in the history", not has(h, HOOPS))
        check("history file on disk has no post", not has(onDisk(), XKCD) and not has(onDisk(), HOOPS), files(onDisk()))
        check("lastfile is the newest book, not the post", G_reader_settings:readSetting("lastfile") == B,
            tostring(G_reader_settings:readSetting("lastfile")))
        check("Kinda: current book is Book B", Data.current_book() == B, tostring(Data.current_book()))
        check("Kinda: recent books are B, A", files(Data.recent_files(4)) == "Book B, Book A", files(Data.recent_files(4)))
        check("the posts' files are still there", io.open(XKCD, "r") ~= nil and io.open(HOOPS, "r") ~= nil)
        check("Kinda Home on top", topName() == "kinda_home", topName())
        shot("home-after")
    end)
    -- A post read now: on top of the history while open (HOOPS and RSS rely on lastfile), gone once closed.
    local c_time
    step(2, function() ReaderUI:showReader(C) end)
    step(5, function()
        clearNotices()
        home()
    end)
    step(3, function()
        c_time = ReadHistory.hist[1] and ReadHistory.hist[1].time
        check("a book read is in the history, on top", ReadHistory.hist[1] and ReadHistory.hist[1].file == C, files(histFiles()))
        check("lastfile is that book", G_reader_settings:readSetting("lastfile") == C)
        ReaderUI:showReader(XKCD)
    end)
    step(5, function()
        clearNotices()
        check("post open in the reader", ReaderUI.instance ~= nil and ReaderUI.instance.document ~= nil
            and ReaderUI.instance.document.file == XKCD)
        if not old then
            check("while open the post is lastfile (HOOPS returns to its list by it)",
                G_reader_settings:readSetting("lastfile") == XKCD, tostring(G_reader_settings:readSetting("lastfile")))
        end
        home()
    end)
    step(3, function()
        local h = histFiles()
        if old then
            check("(0.3.10) the post stays in the history", has(h, XKCD), files(h))
            check("(0.3.10) and is the current book", Data.current_book() == XKCD, tostring(Data.current_book()))
            shot("home-article-old")
            return
        end
        check("the post is gone from the history after closing", not has(h, XKCD), files(h))
        check("history file on disk has no post", not has(onDisk(), XKCD), files(onDisk()))
        check("lastfile is back on Book C", G_reader_settings:readSetting("lastfile") == C,
            tostring(G_reader_settings:readSetting("lastfile")))
        check("Book C is still first, its time not bumped by the post",
            h[1] == C and ReadHistory.hist[1].time == c_time, files(h) .. " " .. tostring(ReadHistory.hist[1].time) .. " vs " .. tostring(c_time))
        check("Kinda: recent books are C, B, A", files(Data.recent_files(4)) == "Book C, Book B, Book A", files(Data.recent_files(4)))
        check("the post's sidecar stays (HOOPS marks it opened)", DocSettings:hasSidecarFile(XKCD))
        shot("home-after-article")
    end)
    -- The other post, opened from a file browser rather than HOOPS: same.
    step(2, function() ReaderUI:showReader(HOOPS) end)
    step(5, function() clearNotices(); home() end)
    step(3, function()
        if old then return end
        check("second post leaves the history too", not has(histFiles(), HOOPS), files(histFiles()))
        check("lastfile still Book C", G_reader_settings:readSetting("lastfile") == C)
    end)
elseif phase == "keys" then
    local Event = require("ui/event")
    local Key = require("device/key")
    local Geom = require("ui/geometry")
    local Device = require("device")
    -- This module's log lines, as they are written.
    local logs = {}
    do
        local logger = require("logger")
        local real = logger.info
        logger.info = function(...)
            local first = ...
            if type(first) == "string" and first:find("^CrossPlay BOOKS") then logs[#logs + 1] = first end
            return real(...)
        end
    end
    local function logged(text)
        local n = 0
        for _i, line in ipairs(logs) do
            if line:find(text, 1, true) then n = n + 1 end
        end
        return n
    end
    local fulls = 0
    local orig_setDirty = UIManager.setDirty
    UIManager.setDirty = function(self, w, refreshtype, ...)
        if refreshtype == "full" then fulls = fulls + 1 end
        return orig_setDirty(self, w, refreshtype, ...)
    end
    local function send(kind, name) UIManager:sendEvent(Event:new(kind, Key:new(name, {}))) end
    -- A short press of a page button, as the Verta sends it: down, then up.
    local function press(name) clearNotices(); send("KeyPress", name); send("KeyRelease", name) end
    local function status(file)
        local ui = ReaderUI.instance
        local s
        if ui and ui.document and ui.document.file == file then
            s = ui.doc_settings:readSetting("summary")
        else
            s = DocSettings:open(file):readSetting("summary")
        end
        return s and s.status or "none"
    end
    local function pageNow() return ReaderUI.instance.document:getCurrentPage() end
    local function pages() return ReaderUI.instance.document:getPageCount() end
    local function lastPage()
        clearNotices()
        ReaderUI.instance:handleEvent(Event:new("GotoPage", pages()))
    end
    local function onLastPage(file)
        return topName() == "reader" and ReaderUI.instance.document.file == file and pageNow() == pages()
    end
    -- A tap on the right of the page, through the same door as the Verta's: what turns forward by touch.
    local function tapForward()
        clearNotices()
        local S = Device.screen
        UIManager:sendEvent(Event:new("Gesture", {
            ges = "tap", pos = Geom:new{ x = math.floor(S:getWidth() * 0.9), y = math.floor(S:getHeight() * 0.5), w = 0, h = 0 },
            time = require("ui/time").realtime(),
        }))
    end
    local function conf()
        local bs = (ReaderUI.instance and ReaderUI.instance.buttonshortcuts) or (FM.instance and FM.instance.buttonshortcuts)
        return bs.Core.getConf()
    end
    local function closed() return ReaderUI.instance == nil or ReaderUI.instance.document == nil end
    -- The phase before this one left books finished: each starts here as a book being read.
    local function reading()
        local ds = ReaderUI.instance.doc_settings
        local s = ds:readSetting("summary") or {}
        s.status = "reading"
        ds:saveSetting("summary", s)
    end

    step(2, function()
        check("Before you go hook installed", require("kinda/before_you_go").crossplay_wrapped == true)
        ReaderUI:showReader(A)
    end)
    -- 0. In the middle of the book a press is a page turn and nothing else.
    local mid
    step(5, function()
        clearNotices()
        reading()
        check("book A open, not finished", topName() == "reader" and status(A) ~= "complete", topName() .. " " .. status(A))
        check("the book has pages", pages() >= 10, tostring(pages()))
        ReaderUI.instance:handleEvent(Event:new("GotoPage", 3))
        mid = pageNow()
        press("RPgFwd")
    end)
    step(0.8, function()
        check("[middle] forward turns one page, marks nothing, shows no page", pageNow() == mid + 1 and status(A) ~= "complete"
            and topName() == "reader", "page " .. (pageNow() - mid) .. ", " .. status(A) .. ", " .. topName())
        lastPage()
    end)
    -- 1. A tap past the end: Before you go as it was, nothing marked. Back comes back to the last page.
    step(0.8, function()
        check("on the last page", onLastPage(A), tostring(pageNow()) .. " of " .. tostring(pages()))
        tapForward()
    end)
    step(1.5, function()
        check("[tap] a tap past the end shows Before you go", page() ~= nil, topName())
        check("[tap] ... and marks nothing", status(A) ~= "complete", status(A))
        press("LPgBack")
    end)
    step(1.2, function()
        check("[tap] back on an unmarked page: on the last page again, the book open", onLastPage(A), topName())
        check("[tap] ... still not finished", status(A) ~= "complete", status(A))
        -- 2. The forward button past the end: finished with that one press.
        press("RPgFwd")
    end)
    step(1.5, function()
        check("[button] forward on the last page shows Before you go", page() ~= nil, topName())
        check("[button] ... and the book is marked finished by that press", status(A) == "complete", status(A))
        check("[button] ... logged", logged("marked as finished (the page button that turned past the last page)") == 1, table.concat(logs, " / "))
        shot("keys-1-forward-marked-finished")
        -- 3. Back undoes it; the page stays.
        press("LPgBack")
    end)
    step(1.2, function()
        check("[undo] back takes the mark off", status(A) ~= "complete", status(A))
        check("[undo] ... the status is what it was", status(A) == "reading" or status(A) == "none", status(A))
        check("[undo] ... and Before you go is still up", page() ~= nil, topName())
        check("[undo] ... logged", logged("no longer marked as finished (page back)") == 1)
        shot("keys-2-back-undid-it")
        press("LPgBack")
    end)
    step(1.2, function()
        check("[undo] back again: on the last page, the book open and not finished", onLastPage(A) and status(A) ~= "complete",
            topName() .. " " .. status(A))
        -- 4. Forward, forward: finished, then closed.
        press("RPgFwd")
    end)
    step(1.5, function()
        check("[close] forward again: Before you go, finished", page() ~= nil and status(A) == "complete", topName() .. " " .. status(A))
        press("RPgFwd")
    end)
    step(3, function()
        check("[close] forward on the finished book closes it", closed(), topName())
        check("[close] ... the home screen is on top", topName() == "kinda_home", topName())
        check("[close] ... the book is finished on disk", status(A) == "complete", status(A))
        check("[close] ... logged", logged("page forward on a finished book, closing it") == 1)
        shot("keys-3-forward-closed-the-book")
        ReaderUI:showReader(A)
    end)
    -- 5. A book finished before: back leaves the mark alone.
    step(5, function()
        clearNotices()
        check("[finished before] book A open again, still finished", topName() == "reader" and status(A) == "complete", status(A))
        lastPage()
    end)
    step(0.8, function() press("RPgFwd") end)
    step(1.5, function()
        check("[finished before] forward on the last page shows Before you go", page() ~= nil and status(A) == "complete", topName())
        press("LPgBack")
    end)
    step(1.5, function()
        check("[finished before] back: on the last page, the book open", onLastPage(A), topName())
        check("[finished before] ... and it stays finished", status(A) == "complete", status(A))
        press("RPgFwd")
    end)
    step(1.5, function()
        check("[finished before] forward: Before you go", page() ~= nil, topName())
        press("RPgFwd")
    end)
    step(3, function()
        check("[finished before] forward again closes the book", closed() and topName() == "kinda_home", topName())
        ReaderUI:showReader(B)
    end)
    -- 6. A tap brings the page up, the buttons do the rest; a mark made by a tap is undone by back too.
    step(5, function()
        clearNotices()
        reading()
        lastPage()
    end)
    step(0.8, function() tapForward() end)
    step(1.5, function()
        local p = page()
        check("[tap then buttons] Before you go, not finished", p ~= nil and status(B) ~= "complete", topName() .. " " .. status(B))
        if p then tapOn(p, "finished") end
    end)
    step(0.8, function()
        check("[tap then buttons] a tap on Mark as finished marks it", status(B) == "complete", status(B))
        press("LPgBack")
    end)
    step(1.2, function()
        check("[tap then buttons] back undoes a mark made by a tap", status(B) ~= "complete" and page() ~= nil, status(B) .. " " .. topName())
        press("RPgFwd")
    end)
    step(1.2, function()
        check("[tap then buttons] forward on the page marks it finished", status(B) == "complete" and page() ~= nil, status(B) .. " " .. topName())
        check("[tap then buttons] ... logged", logged("marked as finished (page forward on Before you go)") == 1)
        -- 7. Both buttons together are the full refresh, and do nothing else.
        fulls = 0
        send("KeyPress", "RPgFwd")
        send("KeyPress", "LPgBack")
        send("KeyRelease", "LPgBack")
        send("KeyRelease", "RPgFwd")
    end)
    step(1.5, function()
        check("[both] both buttons on the page: a full refresh", fulls > 0, "fulls=" .. fulls)
        check("[both] ... the page stays and the mark stays", page() ~= nil and status(B) == "complete", topName() .. " " .. status(B))
        press("RPgFwd")
    end)
    step(3, function()
        check("[tap then buttons] forward closes the finished book", closed() and topName() == "kinda_home", topName())
        ReaderUI:showReader(C)
    end)
    -- 8. A book on hold goes back on hold. And with page turns on the press (Tools > Button shortcuts > Instant page
    -- turns), a button held down past the end marks once and its repeats close nothing.
    step(5, function()
        clearNotices()
        local s = ReaderUI.instance.doc_settings:readSetting("summary") or {}
        s.status = "abandoned"
        ReaderUI.instance.doc_settings:saveSetting("summary", s)
        conf().instant_page_turn = true
        lastPage()
    end)
    step(0.8, function()
        check("[on hold] book C on its last page, on hold", onLastPage(C) and status(C) == "abandoned", topName() .. " " .. status(C))
        clearNotices()
        send("KeyPress", "RPgFwd")
        check("[held] with turns on the press: Before you go at once, finished", page() ~= nil and status(C) == "complete",
            topName() .. " " .. status(C))
        send("KeyRepeat", "RPgFwd")
        send("KeyRepeat", "RPgFwd")
        send("KeyRepeat", "RPgFwd")
    end)
    step(0.6, function()
        send("KeyRepeat", "RPgFwd")
        send("KeyRelease", "RPgFwd")
    end)
    step(1.2, function()
        check("[held] the repeats and the release do nothing more: the page is up, the book open and finished",
            page() ~= nil and not closed() and status(C) == "complete", topName() .. " " .. status(C))
        conf().instant_page_turn = false
        press("LPgBack")
    end)
    step(1.2, function()
        check("[on hold] back: the book is on hold again, not just unfinished", status(C) == "abandoned", status(C))
        check("[on hold] ... and Before you go is still up", page() ~= nil, topName())
        press("LPgBack")
    end)
    step(1.2, function()
        check("[on hold] back again: on the last page", onLastPage(C) and status(C) == "abandoned", topName() .. " " .. status(C))
        -- 9. With "Home and page buttons navigate" off, the page's buttons are as they were: nothing.
        conf().nav_keys = false
        tapForward()
    end)
    step(1.5, function()
        check("[switch off] Before you go by a tap", page() ~= nil and status(C) == "abandoned", topName() .. " " .. status(C))
        press("RPgFwd")
    end)
    step(1.2, function()
        check("[switch off] forward on the page does nothing", page() ~= nil and status(C) == "abandoned", topName() .. " " .. status(C))
        conf().nav_keys = true
        local n = 0
        for _i, line in ipairs(logs) do
            if line:find("end of the book", 1, true) then n = n + 1 end
        end
        check("the log has a line for each thing the buttons did at the end", n == 14, tostring(n) .. ": " .. table.concat(logs, " / "))
    end)
else
    local BYG
    step(2, function()
        BYG = require("kinda/before_you_go")
        if old and BYG.crossplay_orig_show then BYG.show = BYG.crossplay_orig_show end -- as 0.3.10: no hook
        check("Before you go hook installed", old or BYG.crossplay_wrapped == true)
        -- C is the next book in Up next
        local RC = require("readcollection")
        RC:addItem(C, RC.default_collection_name)
        check("Up next holds Book C", #require("kinda/data").reading_list() >= 1)
        ReaderUI:showReader(A)
    end)
    -- (a) not finished: X comes back to the book
    step(5, function()
        clearNotices()
        endOfBook()
    end)
    step(2, function()
        local p = page()
        check("(a) Before you go shown at the end of the book", p ~= nil, topName())
        if not p then return end
        tapOn(p, "close")
    end)
    step(2, function()
        check("(a) X on an unfinished book: back on the book's last page", topName() == "reader"
            and ReaderUI.instance.document.file == A, topName())
    end)
    -- (b) Mark as finished, then X: home
    step(1, function()
        endOfBook()
    end)
    step(2, function()
        local p = page()
        check("(b) Before you go shown again", p ~= nil, topName())
        if not p then return end
        tapOn(p, "finished")
    end)
    step(1, function()
        local ds = ReaderUI.instance and ReaderUI.instance.doc_settings
        local s = ds and ds:readSetting("summary")
        check("(b) Mark as finished marks the book finished", s and s.status == "complete", tostring(s and s.status))
        shot("byg-finished")
        local p = page()
        if p then tapOn(p, "close") end
    end)
    step(3, function()
        check("(b) X after Mark as finished: the book is closed", ReaderUI.instance == nil or ReaderUI.instance.document == nil,
            topName())
        check("(b) and Kinda Home is on top, not the last page", topName() == "kinda_home", topName())
        shot("byg-home")
        ReaderUI:showReader(B)
    end)
    -- (c) finished, then unmarked: X comes back to the book
    step(5, function()
        clearNotices()
        endOfBook()
    end)
    step(2, function()
        local p = page()
        if not p then check("(c) Before you go shown", false, topName()) return end
        tapOn(p, "finished")
        tapOn(p, "finished")
    end)
    step(1, function()
        local ds = ReaderUI.instance.doc_settings
        local s = ds:readSetting("summary")
        check("(c) finished then unmarked: not complete", s and s.status ~= "complete", tostring(s and s.status))
        local p = page()
        if p then tapOn(p, "close") end
    end)
    step(2, function()
        check("(c) X: back on the book", topName() == "reader" and ReaderUI.instance.document.file == B, topName())
    end)
    -- (d) finished, Read now: the next book opens, no detour home
    step(1, function()
        endOfBook()
    end)
    step(2, function()
        local p = page()
        if not p then check("(d) Before you go shown", false, topName()) return end
        check("(d) Up next offers a book", p.hit and p.hit.read_now ~= nil)
        tapOn(p, "finished")
        local p2 = page()
        if p2 then tapOn(p2, "read_now") end
    end)
    step(6, function()
        clearNotices()
        check("(d) Read now opens Book C straight away", ReaderUI.instance ~= nil and ReaderUI.instance.document ~= nil
            and ReaderUI.instance.document.file == C, topName() .. " " .. tostring(ReaderUI.instance and ReaderUI.instance.document and ReaderUI.instance.document.file))
        local ds = DocSettings:open(B)
        local s = ds:readSetting("summary")
        check("(d) Book B was marked finished on the way", s and s.status == "complete", tostring(s and s.status))
    end)
end
run(1)
