-- Real feeds through News downloader's own XML parser, as fetched and after CrossPlay's CDATA wrap.
-- Run: tools/crossplay/news/run_feed_parse.sh [DIR of *.xml]   (default: the saved fixtures in feeds/)
-- A feed that parsed before must still parse, with the same number of items; lloyd-*.xml must go from
-- failing to parsing.
local CPNews = require("crossplay_news")
local dir = arg[1]
local failed, total = 0, 0
local function check(name, ok, extra)
    total = total + 1
    print(string.format("CHECK %-58s %s %s", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local function parse(xml)
    local treehdl = require("lib/handler")
    local libxml = require("lib/xml")
    local h = treehdl.simpleTreeHandler()
    xml = xml:gsub("^\xef\xbb\xbf", "", 1)
    local ok, err = pcall(function() libxml.xmlParser(h):parse(xml) end)
    if not ok then return nil, tostring(err) end
    local root = h.root
    local items = 0
    if root.rss and root.rss.channel then
        local it = root.rss.channel.item
        items = type(it) == "table" and (it[1] and #it or 1) or 0
    elseif root.feed then
        local e = root.feed.entry
        items = type(e) == "table" and (e[1] and #e or 1) or 0
    end
    return items, root
end
--- How many items' descriptions carry HTML (the image text Josh Lloyd's feed adds as <p> blocks).
local function htmlDescriptions(root)
    local items = root.rss and root.rss.channel and root.rss.channel.item or {}
    if not items[1] then items = { items } end
    local n = 0
    for _i, it in ipairs(items) do
        if type(it.description) == "string" and it.description:find("<p>", 1, true) then n = n + 1 end
    end
    return n
end
-- Plain cases.
local x, n = CPNews.cdataRawHtml('<item><description>a<p>b</p><p>c</p></description></item>')
check("raw <p> wrapped", x == '<item><description><![CDATA[a<p>b</p><p>c</p>]]></description></item>' and n == 1, x)
x, n = CPNews.cdataRawHtml('<description><![CDATA[<p>x</p>]]></description>')
check("CDATA left alone", n == 0)
x, n = CPNews.cdataRawHtml('<description>&lt;p&gt;escaped&lt;/p&gt;</description><channel><description>plain</description>')
check("escaped and plain text left alone", n == 0 and x:find("&lt;p&gt;", 1, true) ~= nil)
x, n = CPNews.cdataRawHtml('<description>a ]]> b <br/></description>')
check("]]> inside is split safely", n == 1 and select(1, parse("<r>" .. x .. "</r>")) ~= nil, x)
x, n = CPNews.cdataRawHtml('<descriptionX>k<p>1</p></descriptionX><description/>')
check("other tags and self-closing ones untouched", n == 0 and x == '<descriptionX>k<p>1</p></descriptionX><description/>', x)
x, n = CPNews.cdataRawHtml('<content:encoded>q<p>1</p><p>2</p></content:encoded><summary type="html">s<b>x</b></summary>')
check("content:encoded and summary with attributes", n == 2, x)

-- Headlines for untitled posts.
check("first sentence", CPNews.headlineFrom("I'd stream Gui Santos in a 12-team league on Saturday. In a 14-teamer, I'd add him.")
    == "I'd stream Gui Santos in a 12-team league on Saturday.")
check("text before the image block", CPNews.headlineFrom("<![CDATA[Biggest DPM Fallers over the last 7 days<p>[Image, auto-read]</p><p>LOCKED ON</p>]]>")
    == "Biggest DPM Fallers over the last 7 days")
check("entities decoded once", CPNews.headlineFrom("Tom &amp; Jerry&#xA;&#xA;ride again today, again") == "Tom & Jerry ride again today, again")
local long = CPNews.headlineFrom(string.rep("word ", 40))
check("long text cut at a word, with an ellipsis", #long <= 93 and long:sub(-3) == "\u{2026}" and not long:find("wor\u{2026}", 1, true), long)
local tx, tn = CPNews.titleUntitled("<rss><channel><title>c</title><item><link>l</link><description>Hello there, a short post.</description></item><item><title>Has one</title><description>x</description></item></channel></rss>")
check("an untitled item gets a title, a titled one keeps its own", tn == 1 and tx:find("<item><title>Hello there, a short post.</title><link>", 1, true) ~= nil
    and select(2, tx:gsub("<title>", "")) == 3, tx)
check("a title with < and & is escaped", select(1, CPNews.titleUntitled("<item><description>&lt;3 Knicks &amp; Spurs</description></item>")):find("<title>&lt;3 Knicks &amp; Spurs</title>", 1, true) ~= nil)

for name in io.popen('ls "' .. dir .. '"'):lines() do
    if name:match("%.xml$") then
        local fh = io.open(dir .. "/" .. name, "rb")
        local raw = fh:read("*a")
        fh:close()
        local before, err = parse(raw)
        local _w, wrapped = CPNews.cdataRawHtml(raw)
        local fixed = CPNews.fixFeed(raw)
        local after, root = parse(fixed)
        local label = string.format("%s: %s -> %s items, %d wrapped", name,
            before and tostring(before) or "FAILS", after and tostring(after) or "FAILS", wrapped)
        if name:match("^lloyd") then
            check(name .. " failed before, parses after", before == nil and after and after > 0, label .. (err and (" (" .. err:sub(1, 60) .. ")") or ""))
            local h = after and htmlDescriptions(root) or 0
            check(name .. " keeps the image text as HTML in its posts", h == wrapped, h .. " of " .. tostring(after) .. " posts")
        else
            check(name .. " still parses with the same items", (before == nil) or (after == before), label)
        end
    end
end
print(string.format("%d checks, %d failed", total, failed))
os.exit(failed == 0 and 0 or 1)
