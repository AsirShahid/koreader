-- HOOPS/RSS logic (shelf/lib/news.lua) under KOReader's LuaJIT and lfs. Run: tools/crossplay/news/run_test.sh
local lfs = require("libs/libkoreader-lfs")
local News = require("shelf/lib/news")
local failed, total = 0, 0
local function check(name, ok) total = total + 1; if not ok then failed = failed + 1; print("FAIL " .. name) end end
local function eq(a, b, name) check(name .. " (got " .. tostring(a) .. ")", a == b) end

-- names
local p = News.parseName("26-12-11_21-30_Basketball Monster_ The waiver wire.epub")
eq(p.title, "Basketball Monster: The waiver wire", "title from file name")
eq(os.date("%Y-%m-%d %H:%M", p.ts), "2026-12-11 21:30", "time from file name")
local q = News.parseName("No date here.epub")
check("undated file has no time", q.ts == nil and q.title == "No date here")
eq(News.unsafe("Hacker News_ Front Page"), "Hacker News: Front Page", "folder made readable")

-- feed titles
eq(News.channelTitle([==[<?xml version="1.0"?><rss><channel><title><![CDATA[Above the rim]]></title><item><title>Post</title></item></channel></rss>]==]), "Above the rim", "RSS channel title, CDATA")
eq(News.channelTitle([[<feed xmlns="http://www.w3.org/2005/Atom"><title type="text">Josh &amp; Co</title><entry><title>x</title></entry></feed>]]), "Josh &amp; Co", "Atom feed title, raw")
eq(News.channelTitle([[<rss><channel><item><title>only items</title></item></channel></rss>]]), nil, "no channel title before the first item")
eq(News.opfTitle([[<metadata><dc:title>Knicks &amp; the 2nd apron: what now?</dc:title></metadata>]], function(s) return (s:gsub("&amp;", "&")) end), "Knicks & the 2nd apron: what now?", "dc:title decoded")

-- groups and labels
eq(News.groupOf("HOOPS: The Ringer"), "hoops", "HOOPS comment")
eq(News.groupOf("Hacker News front page (150+ points)"), "rss", "other comment")
eq(News.groupOf(nil), "rss", "no comment")
eq(News.shortLabel("HOOPS: Josh Lloyd's BBM notes (private)"), "Josh Lloyd's BBM notes", "short label")
eq(News.shortLabel("", "fallback"), "fallback", "empty label falls back")
eq(News.shortLabel("Hacker News front page (150+ points)"), "Hacker News front page", "trailing note dropped")

-- folder index from cached XML, kept across a cache miss
local config = {
    { "https://a.example/feed", comment = "HOOPS: Above The Rim" },
    { "https://b.example/rss", comment = "Hacker News front page (150+ points)" },
    { "https://c.example/gone", comment = "HOOPS: Old feed" },
}
local xml = {
    ["https://a.example/feed"] = "<rss><channel><title>Above the rim</title><item/></channel></rss>",
    ["https://b.example/rss"] = "<rss><channel><title>Hacker News: Front Page</title><item/></channel></rss>",
}
local safe = function(t) return (t:gsub("[:/\\?*\"<>|]", "_")) end
local idx = News.folderIndex(config, function(u) return xml[u] end, safe, { ["Old feed"] = { label = "Old feed", group = "hoops" } })
check("HOOPS folder mapped", idx["Above the rim"] and idx["Above the rim"].group == "hoops" and idx["Above the rim"].label == "Above The Rim")
check("RSS folder mapped through the safe name", idx["Hacker News_ Front Page"] and idx["Hacker News_ Front Page"].group == "rss")
check("uncached feed keeps its saved mapping", idx["Old feed"] and idx["Old feed"].group == "hoops")

-- ages
local now = os.time{ year = 2026, month = 12, day = 11, hour = 22, min = 0 }
eq(News.ageText(os.time{ year = 2026, month = 12, day = 11, hour = 9, min = 5 }, now), "09:05", "today")
eq(News.ageText(os.time{ year = 2026, month = 12, day = 10, hour = 23, min = 0 }, now), "Yesterday", "yesterday")
eq(News.ageText(os.time{ year = 2026, month = 12, day = 8, hour = 8, min = 0 }, now), "Tue", "this week")
eq(News.ageText(os.time{ year = 2026, month = 11, day = 3, hour = 8, min = 0 }, now), "Nov 3", "this year")
eq(News.ageText(os.time{ year = 2025, month = 11, day = 3, hour = 8, min = 0 }, now), "Nov 3, 2025", "last year")

-- collect over a real folder tree
local root = (os.getenv("TMPDIR") or "/tmp") .. "/crossplay-news-core"
os.execute("rm -rf '" .. root .. "' && mkdir -p '" .. root .. "/Above the rim' '" .. root .. "/Hacker News_ Front Page' '" .. root .. "/Unknown feed' '" .. root .. "/.hidden'")
local function touch(path) local f = io.open(path, "w"); f:write("x"); f:close() end
touch(root .. "/Above the rim/26-12-10_08-00_Older post.epub")
touch(root .. "/Above the rim/26-12-11_20-00_Newer post_ part two.epub")
touch(root .. "/Above the rim/26-12-11_20-00_Newer post_ part two.epub.sdr")  -- not an epub
touch(root .. "/Above the rim/._26-12-11_20-00_junk.epub")                    -- AppleDouble
touch(root .. "/Hacker News_ Front Page/26-12-11_21-00_Show HN.epub")
touch(root .. "/Unknown feed/26-12-09_10-00_Mystery.epub")
touch(root .. "/feed_config.lua")
local posts = News.collect(root, {
    lfs = lfs, index = idx, titles = {}, read = { ["Above the rim/26-12-10_08-00_Older post.epub"] = 1 },
    title_of = function(path) if path:find("Show HN") then return "Show HN: A real title" end end,
    opened = function() return false end,
})
eq(#posts, 4, "four posts (no sidecars, junk, hidden or loose files)")
eq(posts[1].title, "Show HN: A real title", "newest first, EPUB title preferred")
eq(posts[2].title, "Newer post: part two", "file-name title when the EPUB has none")
check("read flag from the read set", posts[3].read == true and posts[2].read == false)
check("unknown folder goes to RSS with its own name", posts[4].group == "rss" and posts[4].feed == "Unknown feed")
local hoops = News.filter(posts, "hoops")
eq(#hoops, 2, "HOOPS filter")
local feeds = News.feeds(News.filter(posts, "rss"))
check("feeds with counts", #feeds == 2 and feeds[1].label == "Hacker News front page" and feeds[1].unread == 1)
eq(News.unreadCount(posts), 3, "unread count")
-- 0.3.6 on the Verta saved every folder as RSS (names were in comments it could not see). The feed list
-- now wins over that saved map, even for a feed whose XML is not cached.
do
    local saved = { ["Basketball Monster_ Josh Lloyd"] = { label = "Basketball Monster_ Josh Lloyd", group = "rss", url = "https://x/lloyd.xml" },
        ["Gone feed"] = { label = "Gone feed", group = "rss", url = "https://x/gone.xml" } }
    local cfg = { { "https://x/lloyd.xml", limit = 4, comment = "HOOPS: Josh Lloyd's BBM notes (private)" } }
    local ix = News.folderIndex(cfg, function() return nil end, safe, saved)
    eq(ix["Basketball Monster_ Josh Lloyd"].group, "hoops", "saved RSS folder moves to HOOPS without its XML")
    eq(ix["Basketball Monster_ Josh Lloyd"].label, "Josh Lloyd's BBM notes", "and takes the feed's name")
    eq(ix["Gone feed"].group, "rss", "a folder whose feed left the list keeps its saved entry")
end

os.execute("rm -rf '" .. root .. "'")
print(string.format("%d checks, %d failed", total, failed))
os.exit(failed == 0 and 0 or 1)
