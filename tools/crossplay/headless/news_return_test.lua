-- HOOPS after a post, with the real Bookshelf as the home screen (Asir, Dec 14: "Pressing x on the hoops page
-- brought me here", KOReader's file browser in News/@joshlloyd.bsky.social - Josh Lloyd). A post opened from
-- HOOPS closes to the file browser in the post's own folder: Bookshelf comes back only after books it opened.
-- HOOPS then reopened over that folder, so X on it showed the folder. Now the return puts back what HOOPS was
-- opened over (the folder and Bookshelf), so X lands where it did before the post.
--   KO_EXTRA_PLUGINS=~/.cache/crossplay-headless/thirdparty/bookshelf.koplugin \
--     tools/crossplay/headless/run.sh tools/crossplay/headless/news_return_test.lua SHOTS 150
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local FM = require("apps/filemanager/filemanager")
local ReaderUI = require("apps/reader/readerui")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local time = require("ui/time")
local Screen = require("device").screen
local CPNews = require("crossplay_news")
local shots = os.getenv("KO_SHOTS")

local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-66s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local lines = {}
local info = logger.info
logger.info = function(...)
    local t = {}
    for k = 1, select("#", ...) do t[k] = tostring(select(k, ...)) end
    lines[#lines + 1] = table.concat(t, " ")
    return info(...)
end
local function logged(pat)
    for k = #lines, 1, -1 do if lines[k]:find(pat, 1, true) then return lines[k] end end
end

local function fm() return FM.instance end
local function fmPath() return fm() and fm().file_chooser and fm().file_chooser.path end
local function onStack(pred)
    for k, e in ipairs(UIManager._window_stack) do if pred(e.widget) then return k end end
end
local function bookshelfAt() return onStack(function(w) return w.name == "bookshelf" end) end
local function hoops() local k = onStack(function(w) return w.item_id == "news_hoops" end)
    return k and UIManager._window_stack[k].widget, k end
local function label(w)
    if w == ReaderUI.instance then return "reader" elseif w == FM.instance then return "fm" end
    if w.item_id == "news_hoops" then return "HOOPS" end
    return tostring(w.name or w.id or (w.text and ("text:" .. tostring(w.text):sub(1, 20))) or "?")
end
--- The topmost window that covers the screen (a toast or notification on top does not count).
local function top()
    local st = UIManager._window_stack
    for k = #st, 1, -1 do
        local w = st[k].widget
        if w == ReaderUI.instance or w == FM.instance or w.covers_fullscreen or w.name == "bookshelf" then
            return (w == ReaderUI.instance and "reader") or (w == FM.instance and "file browser")
                or (w.item_id == "news_hoops" and "HOOPS") or tostring(w.name or "?")
        end
    end
end
local function stack()
    local t = {}
    for _k, e in ipairs(UIManager._window_stack) do
        local w = e.widget
        t[#t + 1] = label(w)
    end
    return table.concat(t, " > ")
end
local function shot(name)
    if not shots then return end
    UIManager:setDirty("all", "full"); UIManager:forceRePaint()
    Screen:shot(shots .. "/" .. name .. ".png")
end
--- X on the HOOPS title bar, tapped where it is drawn. A message left over from start (headless only) is
-- dismissed first, as a tap would.
local function tapX(screen)
    local st = UIManager._window_stack
    for k = #st, 1, -1 do
        local w = st[k].widget
        if w == screen then break end
        if not w.covers_fullscreen then UIManager:close(w) end
    end
    local b = screen.title_bar and screen.title_bar.right_button
    local d = b and b.dimen
    if d and d.w and d.w > 0 then
        UIManager:sendEvent(Event:new("Gesture", { ges = "tap", time = time.now(),
            pos = Geom:new{ x = d.x + math.floor(d.w / 2), y = d.y + math.floor(d.h / 2), w = 0, h = 0 } }))
        return "tapped"
    end
    screen.title_bar.close_callback()
    return "called"
end

-- A home folder of the test's own: without one Bookshelf looks through the whole home directory of the machine.
if not G_reader_settings:readSetting("home_dir") then G_reader_settings:saveSetting("home_dir", os.getenv("KO_HOME") .. "/books") end

-- A real post: Josh Lloyd's feed through the real News downloader (as lloyd_epub_test).
local root = os.getenv("CROSSPLAY_ROOT")
local fh = assert(io.open(root .. "/tools/crossplay/news/feeds/lloyd-2026-12-12.xml", "rb"))
local raw = fh:read("*a")
fh:close()
local nd = fm().newsdownloader
nd:lazyInitialization()
local url = "https://crossplay.asir.dev/feeds/lloyd.xml"
require("epubdownloadbackend"):getCache():insert(url, CPNews.cacheEntry({}, (CPNews.fixFeed(raw)), os.time()))
pcall(nd.processFeedSource, nd, url, nil, nil, 5, {}, false, false, "Josh Lloyd", true, {}, {}, nil)
local post
for name in lfs.dir(nd.download_dir) do
    local d = nd.download_dir .. name
    if name ~= "." and name ~= ".." and lfs.attributes(d, "mode") == "directory" then
        for f in lfs.dir(d) do
            if not post and f:match("%.epub$") then post = { rel = name .. "/" .. f, path = d .. "/" .. f, dir = d } end
        end
    end
end
check("a Josh Lloyd post was built", post ~= nil, post and post.rel)
local home = fmPath()

local steps, i = {}, 0
local function step(d, fn) steps[#steps + 1] = { d, fn } end
local function finish()
    io.stderr:write(failed == 0 and "NEWS RETURN PASS\n" or ("NEWS RETURN FAIL " .. failed .. "\n"))
    logger.info = info
    UIManager:quit()
end
local function run()
    i = i + 1
    local s = steps[i]
    if not s or not post then return finish() end
    UIManager:scheduleIn(s[1], function()
        local ok, err = pcall(s[2])
        if not ok then check("step " .. i .. " ran without error", false, tostring(err)) end
        run()
    end)
end

-- Check what actually paints between the post and the list. Waiting for the final
-- stack alone missed a whole frame of the News directory on the Verta.
local trace
local paint = FM.paintTo
FM.paintTo = function(self, ...)
    if trace and top() == "file browser" then trace.browser = trace.browser + 1 end
    return paint(self, ...)
end
local show = UIManager.show
UIManager.show = function(self, widget, ...)
    if trace and widget and (widget.name == "end_document" or widget.name == "kinda_before_you_go") then
        trace.dialog = widget.name
    end
    return show(self, widget, ...)
end
local function watch() trace = { browser = 0 } end
local function returned(how)
    check(how .. ": no intervening file browser paint", trace.browser == 0, tostring(trace.browser))
    check(how .. ": no end dialog", trace.dialog == nil, tostring(trace.dialog))
    trace = nil
end
local function closePost() watch(); ReaderUI.instance:onHome() end

-- A. Bookshelf, HOOPS over it, a post, closed the way a finished post closes.
step(0.2, function()
    fm().bookshelf:handleEvent(Event:new("SetBookshelf", true))
    check("Bookshelf is the home screen", bookshelfAt() ~= nil, stack())
    fm().shelf:openNews("hoops")
end)
step(0.5, function()
    check("HOOPS opened over Bookshelf", top() == "HOOPS" and bookshelfAt() ~= nil, stack())
    hoops():openPost(post)
end)
step(2.5, function()
    check("the post is open", ReaderUI.instance and ReaderUI.instance.document ~= nil, stack())
    lines = {}
    local ui = ReaderUI.instance
    ui:handleEvent(Event:new("GotoPage", ui.document:getPageCount()))
end)
step(0.6, function()
    local ui = ReaderUI.instance
    check("on the last page", ui and ui.document:getCurrentPage() == ui.document:getPageCount())
    local InfoMessage = require("ui/widget/infomessage")
    for i = #UIManager._window_stack, 1, -1 do
        local w = UIManager._window_stack[i].widget
        if getmetatable(w) == InfoMessage then UIManager:close(w) end
    end
    G_reader_settings:saveSetting("end_document_action", "pop-up")
    watch()
    local Key = require("device/key")
    UIManager:sendEvent(Event:new("KeyPress", Key:new("RPgFwd", {})))
    UIManager:sendEvent(Event:new("KeyRelease", Key:new("RPgFwd", {})))
end)
step(1.5, function()
    check("page forward past the end goes straight to HOOPS", top() == "HOOPS" and not ReaderUI.instance, stack())
    -- On the old code dismiss the pop-up to exercise the independent return bug too.
    if ReaderUI.instance then
        local dialog = UIManager:getTopmostVisibleWidget()
        if dialog and dialog.name == "end_document" then UIManager:close(dialog) end
        ReaderUI.instance:onHome()
    end
end)
step(1.0, function()
    returned("finish")
    local _s, hk = hoops()
    local bk = bookshelfAt()
    check("back on HOOPS after the post", top() == "HOOPS", stack())
    check("Bookshelf is back under it", bk ~= nil and hk ~= nil and bk < hk, stack())
    check("the file browser is back where it was, not in the post's folder", fmPath() == home,
        tostring(fmPath()) .. " (was " .. tostring(home) .. ")")
    check("the log says what came back", (logged("after reading a post") or ""):find("Bookshelf back", 1, true) ~= nil,
        logged("after reading a post"))
    shot("a1-hoops-after-post")
    -- A second post from the list it came back to: the same origin is carried.
    hoops():show_view("unread", nil)
    hoops():openPost(post)
end)
step(2.5, function()
    watch()
    G_reader_settings:saveSetting("back_in_reader", "filebrowser")
    ReaderUI.instance:handleEvent(Event:new("Back"))
end)
step(2.5, function()
    returned("early exit")
    check("the Unread tab stays selected", hoops() and hoops().view == "unread")
    check("second post: HOOPS again, Bookshelf under it", top() == "HOOPS" and bookshelfAt() ~= nil, stack())
    check("... the file browser still where it was", fmPath() == home, tostring(fmPath()))
    hoops():show_view("all", nil)
    check("X tapped on HOOPS", tapX(hoops()) ~= nil)
end)
step(1.0, function()
    check("X lands on Bookshelf (where HOOPS was opened from)", top() == "bookshelf" and hoops() == nil, stack())
    check("... over the file browser where it was", fmPath() == home, tostring(fmPath()))
    shot("a2-after-x")
    -- B. Without Bookshelf: HOOPS from the plain file browser.
    fm().bookshelf:handleEvent(Event:new("SetBookshelf", false))
end)
step(0.5, function()
    check("B: Bookshelf closed, the file browser on top", bookshelfAt() == nil and top() == "file browser", stack())
    fm().shelf:openNews("hoops")
end)
step(0.5, function()
    hoops():openPost(post)
end)
step(2.5, function()
    lines = {}
    closePost()
end)
step(2.5, function()
    returned("plain file manager origin")
    check("B: back on HOOPS, no Bookshelf brought in", top() == "HOOPS" and bookshelfAt() == nil, stack())
    check("B: the file browser is back where it was", fmPath() == home, tostring(fmPath()))
    tapX(hoops())
end)
step(1.0, function()
    check("B: X lands on the file browser where it was", top() == "file browser" and fmPath() == home,
        tostring(top()) .. " " .. tostring(fmPath()))
    shot("b-after-x")
end)
run()
