-- Recently read lists books only, and Before you go's X after a finished book, in headless KOReader with
-- Kinda installed. Driven by tools/crossplay/books/run_e2e.sh, which starts KOReader twice on one KO_HOME:
--   BOOKS_PHASE=history  the history on disk starts with two news posts (an xkcd and a HOOPS post) above two
--                        books, and "lastfile" is the xkcd post: CrossPlay's load-time clean drops them, a
--                        post read now leaves the history again, a book stays
--   BOOKS_PHASE=byg      Kinda's Before you go: X on an unfinished book comes back to the book, X after
--                        Mark as finished goes home, finished then unfinished comes back, "Read now" opens
--                        the next book instead of going home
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
