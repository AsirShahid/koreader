-- Josh Lloyd's feed (raw HTML in <description>) through the real News downloader, headless: CrossPlay wraps
-- it in CDATA when it seeds the cache, News downloader builds the EPUBs, and the image text is in them.
-- Run: tools/crossplay/headless/run.sh tools/crossplay/headless/lloyd_epub_test.lua SHOTS 120
local UIManager = require("ui/uimanager")
local FM = require("apps/filemanager/filemanager")
local lfs = require("libs/libkoreader-lfs")
local CPNews = require("crossplay_news")
local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-56s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local root = os.getenv("CROSSPLAY_ROOT") or "/home/ubuntu/projects/koreader"
local fh = io.open(root .. "/tools/crossplay/news/feeds/lloyd-2026-12-12.xml", "rb")
local raw = fh:read("*a")
fh:close()
local url = "https://crossplay.asir.dev/feeds/lloyd.xml"
local nd = FM.instance.newsdownloader
nd:lazyInitialization()
local cache = require("epubdownloadbackend"):getCache()

local function build(xml)
    cache:insert(url, CPNews.cacheEntry({}, xml, os.time()))
    local unsupported = {}
    local ok, err = pcall(nd.processFeedSource, nd, url, nil, nil, 5, unsupported, false, false, "Josh Lloyd",
        true, {}, {}, nil)
    return ok and #unsupported == 0, (not ok and tostring(err)) or (unsupported[1] and tostring(unsupported[1][2]))
end
local function epubs()
    local list = {}
    for name in lfs.dir(nd.download_dir) do
        local d = nd.download_dir .. name
        if name ~= "." and name ~= ".." and lfs.attributes(d, "mode") == "directory" then
            for f in lfs.dir(d) do if f:match("%.epub$") then list[#list + 1] = d .. "/" .. f end end
        end
    end
    return list
end

local ok, why = build(raw)
check("as published: News downloader refuses it (the Verta's error)", not ok, why)
check("and builds nothing", #epubs() == 0, #epubs() .. " epubs")
local fixed, note = CPNews.fixFeed(raw)
ok, why = build(fixed)
check("fixed (" .. tostring(note) .. "): News downloader takes it", ok, why)
local list = epubs()
check("five posts built (the feed's limit)", #list == 5, #list .. " epubs")
-- An EPUB of a post with image text holds it.
local with_text = 0
for _i, p in ipairs(list) do
    local z = io.popen("unzip -p '" .. p .. "' '*.html' '*.xhtml' 2>/dev/null")
    local html = z:read("*a")
    z:close()
    if html:find("Image, auto-read", 1, true) or html:find("DARKO", 1, true) then with_text = with_text + 1 end
end
check("posts with image text carry it in the EPUB", with_text >= 1, with_text .. " of " .. #list)
-- The headline HOOPS shows is the EPUB's title, from the post's first sentence.
local names = {}
for _i, p in ipairs(list) do names[#names + 1] = p:match("[^/]+$") end
table.sort(names)
check("EPUBs are named after the posts' first sentences", table.concat(names, "|"):find("Gui Santos", 1, true) ~= nil,
    table.concat(names, " | "):sub(1, 200))

-- News downloader's own note at the end of every post made from a feed's text: "If this is only a summary,
-- the full article can be downloaded by ... changing 'Download full article' to 'true'." (Asir, Dec 12, on
-- Tom Ziller's feed, which already carries all the text the site shows a non-paying reader). Dropped from
-- new posts by CrossPlay's hook; the posts built above, before the hook, still carry it.
local function epub_html(path)
    local z = io.popen("unzip -p '" .. path .. "' '*.html' '*.xhtml' 2>/dev/null")
    local h = z:read("*a")
    z:close()
    return h
end
local function carry_note(list2)
    local n = 0
    for _i, p in ipairs(list2) do
        -- the apostrophes are escaped in the EPUB's XHTML
        local h = epub_html(p):gsub("&apos;", "'"):gsub("&#39;", "'")
        if h:find("If this is only a summary", 1, true) then n = n + 1 end
    end
    return n
end
do
    local note = CPNews.SUMMARY_NOTE
    local html = "<body>\n<article>Text</article>\n<br>\n<footer><small>" .. note .. "</small></footer>\n</body>"
    local out, hit = CPNews.stripSummaryNote(html)
    check("strip: the note and its <br> are removed, the article stays", hit and out == "<body>\n<article>Text</article>\n\n</body>", out)
    local failed_note = "Downloading the full article failed. To retry, delete this file and sync again."
    local html2 = "<article>T</article>\n<br>\n<footer><small>" .. failed_note .. "</small></footer>"
    local out2, hit2 = CPNews.stripSummaryNote(html2)
    check("strip: the failed-download footer stays", hit2 == false and out2 == html2)
    check("strip: a translated note is found by its own text", CPNews.stripSummaryNote("<footer><small>Un resumen</small></footer>", "Un resumen") == "")
    check("strip: no html, no error", select(2, CPNews.stripSummaryNote(nil)) == false)
end
check("before the hook: every post carries the summary note (upstream behaviour)", carry_note(list) == #list,
    carry_note(list) .. " of " .. #list)
os.execute("rm -rf '" .. nd.download_dir .. "'/*/")
check("posts cleared for the rebuild", #epubs() == 0)
local Backend = require("epubdownloadbackend")
check("hook installs on News downloader's backend", CPNews.installQuietFooter(Backend) == true)
ok, why = build(fixed)
check("rebuilt with the hook", ok, why)
local list2 = epubs()
check("same five posts again", #list2 == 5, #list2 .. " epubs")
check("no post carries the summary note now", carry_note(list2) == 0, carry_note(list2) .. " of " .. #list2)
local still = 0
for _i, p in ipairs(list2) do
    local h = epub_html(p)
    if h:find("Image, auto-read", 1, true) or h:find("DARKO", 1, true) then still = still + 1 end
end
check("posts still hold their text (image text)", still == with_text, still .. " vs " .. with_text)
io.stderr:write(failed == 0 and "LLOYD PASS\n" or ("LLOYD FAIL " .. failed .. "\n"))
UIManager:quit()
