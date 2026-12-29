-- HOOPS and RSS end to end, headless (fixture from tools/crossplay/news/make_fixture.py).
-- Run: tools/crossplay/news/run_e2e.sh SHOTS
local UIManager = require("ui/uimanager")
local FM = require("apps/filemanager/filemanager")
local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-58s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local shots = os.getenv("KO_SHOTS")
local Screen = require("device").screen
local function shot(name)
    -- The emulator's own start-up notices (color rendering, cache) are not the Verta's: close them first.
    local InfoMessage = require("ui/widget/infomessage")
    local stack = UIManager._window_stack
    for i = #stack, 1, -1 do
        local w = stack[i] and stack[i].widget
        if w and getmetatable(w) == InfoMessage then
            UIManager:close(w)
        end
    end
    UIManager:setDirty("all", "full")
    UIManager:forceRePaint()
    Screen:shot(shots .. "/" .. name .. ".png")
end
local function topNews()
    local stack = UIManager._window_stack
    for i = #stack, 1, -1 do
        local w = stack[i].widget
        if w.group and w.feed_list then return w end
    end
end
local function tap(scr, id, value)
    UIManager:forceRePaint()
    local r = scr:findHit(id, value)
    if not r then return false end
    scr:onBodyTap(r.x + r.w / 2, r.y + r.h / 2)
    return true
end
local function step(delay, fn) return function() UIManager:scheduleIn(delay, fn) end end
local function finish()
    io.stderr:write(failed == 0 and "NEWS APP PASS\n" or ("NEWS APP FAIL " .. failed .. "\n"))
    UIManager:quit()
end

-- Fixture into News downloader's folder, its feed list, and its cache.
local fx = os.getenv("NEWS_FIXTURE")
local fm = FM.instance
local nd = fm.newsdownloader
nd:lazyInitialization()
os.execute(string.format("cp -r '%s/news/.' '%s' && cp '%s/feed_config.lua' '%s'", fx, nd.download_dir, fx, nd.feed_config_path))
local cache = require("epubdownloadbackend"):getCache()
for url, xml in pairs(dofile(fx .. "/feeds.lua")) do cache:insert(url, { headers = {}, content = xml }) end
fm.crossplay.settings.news_last = os.time() - 600
-- The Verta after 0.3.6: every folder saved as RSS (the feed names were in Lua comments it could not read).
do
    local LuaSettings = require("luasettings")
    local DataStorage = require("datastorage")
    local st = LuaSettings:open(DataStorage:getSettingsDir() .. "/crossplay_news.lua")
    local folders = {}
    for url in pairs(dofile(fx .. "/feeds.lua")) do
        local xml = dofile(fx .. "/feeds.lua")[url]
        local title = xml:match("<title>(.-)</title>")
        folders[require("util").getSafeFilename(require("util").htmlEntitiesToUtf8(title))] = { label = title, group = "rss", url = url }
    end
    st:saveSetting("folders", folders)
    st:flush()
end
-- What HOOPS's Refresh reads: only the feeds named "HOOPS: ..." in the list (0 on the Verta in 0.3.6).
do
    local CPNews = require("crossplay_news")
    local ShelfNews = require("shelf/lib/news")
    local ok, cfg = CPNews.loadConfig(nd.feed_config_path)
    local hoops, rss = 0, 0
    for _i, e in ipairs(CPNews.entries(ok and cfg or {})) do
        if ShelfNews.groupOf(e.label) == "hoops" then hoops = hoops + 1 else rss = rss + 1 end
    end
    check("HOOPS Refresh would read the HOOPS feeds (7), RSS the rest (2)", hoops == 7 and rss == 2, hoops .. " / " .. rss)
end
fm.crossplay.settings.on_wifi = "off"

local apps = fm.shelf:showFolder("apps")
local titles = {}
for _, it in ipairs(apps.item_table) do titles[it.text] = true end
check("Apps lists HOOPS and RSS", titles["HOOPS"] and titles["RSS"])
check("the old combined entry is gone", not titles["News, RSS and HOOPS"])
shot("1-apps")
local item
for _, it in ipairs(apps.item_table) do if it.text == "HOOPS" then item = it end end
apps:onMenuChoice(item)

UIManager:scheduleIn(1, function()
    local s = topNews()
    check("HOOPS opens", s and s.title == "HOOPS", s and s.title)
    local rows = s:rows()
    check("12 HOOPS posts, newest first", #rows == 12 and rows[1].title == "Thursday Desk: Injuries, Lines and Late Scratches", rows[1] and rows[1].title)
    local only = true
    for _, p in ipairs(rows) do if p.group ~= "hoops" then only = false end end
    check("only HOOPS feeds", only)
    check("status: unread and last refresh", s.status:find("12 unread", 1, true) ~= nil, s.status)
    shot("2-hoops")
    s:turnList(1)
    shot("2b-hoops-page2")
    s:turnList(-1)
    check("Feeds tab", tap(s, "strip_feeds"))
    UIManager:scheduleIn(0.5, function()
        check("feeds view lists 7 feeds", s.view == "feeds" and #s:rows() == 7, #s:rows())
        shot("3-feeds")
        local idx
        for i, f in ipairs(s.feed_list) do if f.label == "Knicks Film School" then idx = i end end
        check("tap a feed", tap(s, "feed", idx))
        UIManager:scheduleIn(0.5, function()
            check("one feed's posts", s.folder ~= nil and #s:rows() == 2)
            shot("4-one-feed")
            s:onShelfClose()
            check("Back from a feed returns to All", s.view == "all" and s.folder == nil)
            s:onShelfClose()
            UIManager:scheduleIn(0.5, function()
                check("Back from All closes HOOPS", topNews() == nil)
                fm.shelf:openNews("hoops")
                UIManager:scheduleIn(0.5, function()
                    local s2 = topNews()
                    s2:turnList(1)
                    UIManager:forceRePaint()
                    local index = s2.L.rows + 1
                    check("tap a post on page two", s2.page == 1 and tap(s2, "post", index))
                    UIManager:scheduleIn(3, function()
                        local ReaderUI = require("apps/reader/readerui")
                        check("post opens in the reader", ReaderUI.instance ~= nil and ReaderUI.instance.document ~= nil)
                        shot("5-reader")
                        ReaderUI.instance:onHome()  -- what Back / Close does in the reader
                        UIManager:scheduleIn(3, function()
                            local s3 = topNews()
                            check("closing the book returns to HOOPS", s3 ~= nil and s3.group == "hoops")
                            check("page two stays selected", s3 and s3.page == 1 and s3.view == "all")
                            check("the opened post is now read", s3 and s3:rows()[index].read == true)
                            check("status counts one fewer", s3 and s3.status:find("11 unread", 1, true) ~= nil, s3 and s3.status)
                            shot("6-back-in-hoops")
                            s3:close()
                            UIManager:scheduleIn(0.5, function()
                                FM.instance.shelf:openNews("rss")
                                UIManager:scheduleIn(0.5, function()
                                    local r = topNews()
                                    local rr = r and r:rows() or {}
                                    check("RSS holds xkcd and Hacker News only", r and r.title == "RSS" and #rr == 4, #rr)
                                    check("RSS feed names", rr[1] and rr[1].feed == "Hacker News front page", rr[1] and rr[1].feed)
                                    shot("7-rss")
                                    check("tap an RSS post", tap(r, "post", 1))
                                    UIManager:scheduleIn(2, function()
                                        ReaderUI.instance:handleEvent(require("ui/event"):new("EndOfBook"))
                                        UIManager:scheduleIn(1, function()
                                            local returned = topNews()
                                            check("RSS also returns directly to its own list", returned and returned.group == "rss" and not ReaderUI.instance)
                                            finish()
                                        end)
                                    end)
                                end)
                            end)
                        end)
                    end)
                end)
            end)
        end)
    end)
end)
