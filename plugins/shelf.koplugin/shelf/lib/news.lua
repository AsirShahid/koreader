--[[--
HOOPS and RSS on the Verta, read the way the X4's apps read them: posts newest first with the feed's
name, unread ones marked, a list of feeds with their unread counts. The posts are the EPUBs KOReader's
News downloader writes, one folder per feed:

    <news dir>/<feed title, made filename-safe>/<yy-mm-dd_HH-MM_>(post title, filename-safe).epub

Which feed a folder belongs to (and so HOOPS or RSS, and its short name) comes from News downloader's
feed list, where every HOOPS feed's comment starts with "HOOPS:". The folder name is the feed's own
<title>, so the link is made by reading that title from the copy of the feed News downloader keeps in
its cache, and remembered, so it survives the cache dropping it.

Plain logic only (no widgets); the screens are in shelf/lib/newsapp.lua. Tested in
tools/crossplay/news/news_core_test.lua.
]]

local News = {}

local DAYS = { "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" }
local MONTHS = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }

local function trim(s)
    return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

--- A name News downloader made filename-safe, made readable again: "Basketball Monster_ Josh Lloyd"
-- -> "Basketball Monster: Josh Lloyd". Only "_ " is turned back (a colon is the one that reads wrong).
function News.unsafe(name)
    return (trim(name):gsub("_ ", ": "))
end

--- A post's file name: the time News downloader stamped on it (local time, from the feed's own date)
-- and the title it carries. Files without a stamp (feeds with no dates) give ts = nil.
function News.parseName(filename)
    local base = tostring(filename or ""):gsub("%.epub$", "")
    local yy, mo, dd, hh, mi, rest = base:match("^(%d%d)%-(%d%d)%-(%d%d)_(%d%d)%-(%d%d)_(.*)$")
    if yy then
        local ts = os.time{ year = 2000 + tonumber(yy), month = tonumber(mo), day = tonumber(dd),
            hour = tonumber(hh), min = tonumber(mi), sec = 0 }
        return { ts = ts, title = News.unsafe(rest) }
    end
    return { ts = nil, title = News.unsafe(base) }
end

local function stripCdata(s)
    return (s:gsub("<!%[CDATA%[(.-)%]%]>", "%1"))
end

--- The feed's own title from its XML: the first <title> of an RSS <channel> before its first <item>,
-- or of an Atom <feed> before its first <entry>. Raw text (entities not decoded), or nil.
function News.channelTitle(xml)
    if type(xml) ~= "string" then return nil end
    local head = xml
    local cut = xml:find("<item[%s>]") or xml:find("<entry[%s>]")
    if cut then head = xml:sub(1, cut - 1) end
    local start = head:find("<channel[%s>]") or head:find("<feed[%s>]") or 1
    local t = head:match("<title[^>]*>(.-)</title>", start)
    if not t then return nil end
    t = trim(stripCdata(t))
    return t ~= "" and t or nil
end

--- The post's real title from the EPUB's content.opf (News downloader writes it as <dc:title>).
function News.opfTitle(opf, decode)
    if type(opf) ~= "string" then return nil end
    local t = opf:match("<dc:title[^>]*>(.-)</dc:title>")
    if not t then return nil end
    t = trim(stripCdata(t))
    if decode then t = decode(t) end
    t = trim(t)
    return t ~= "" and t or nil
end

--- HOOPS or RSS, from the comment News downloader's list carries for the feed.
function News.groupOf(comment)
    return tostring(comment or ""):match("^%s*HOOPS") and "hoops" or "rss"
end

--- The short name shown beside each post: "HOOPS: Josh Lloyd's BBM notes (private)" -> "Josh Lloyd's BBM notes",
-- "Hacker News front page (150+ points)" -> "Hacker News front page".
function News.shortLabel(comment, fallback)
    local s = trim(comment)
    s = s:gsub("^HOOPS%s*:%s*", ""):gsub("%s*%b()%s*$", "")
    s = trim(s)
    if s == "" then return fallback end
    return s
end

--- Which folder belongs to which feed: { [folder] = { label, group, url } }.
-- config: News downloader's feed list. cached(url) -> feed XML or nil. safe(title) -> the folder name
-- News downloader makes from a title (util.getSafeFilename after util.htmlEntitiesToUtf8). known: the
-- mapping saved last time, kept for feeds whose XML is no longer cached.
function News.folderIndex(config, cached, safe, known)
    local index = {}
    -- What the feed list says now wins over the saved mapping: a renamed feed, or one now marked "HOOPS:"
    -- (0.3.6 saved every feed as RSS on the Verta), moves even before its XML is cached again.
    local by_url = {}
    for _i, feed in ipairs(type(config) == "table" and config or {}) do
        if type(feed) == "table" and type(feed[1]) == "string" then by_url[feed[1]] = feed end
    end
    for folder, v in pairs(type(known) == "table" and known or {}) do
        local feed = type(v) == "table" and v.url and by_url[v.url]
        if feed then
            index[folder] = {
                label = News.shortLabel(feed.comment, nil) or v.label,
                group = News.groupOf(feed.comment),
                url = v.url,
            }
        else
            index[folder] = v
        end
    end
    for _i, feed in ipairs(type(config) == "table" and config or {}) do
        if type(feed) == "table" and type(feed[1]) == "string" then
            local url = feed[1]
            local xml = cached and cached(url)
            local title = xml and News.channelTitle(xml)
            if title then
                local folder = safe(title)
                if folder and folder ~= "" then
                    local host = url:match("^%a[%w+.%-]*://([^/?#:]+)") or url
                    index[folder] = {
                        label = News.shortLabel(feed.comment, nil) or News.unsafe(folder) or host,
                        group = News.groupOf(feed.comment),
                        url = url,
                    }
                end
            end
        end
    end
    return index
end

--- When a post came out, short: "21:30" today, "Yesterday", "Tue" this week, "Dec 3" before that.
function News.ageText(ts, now)
    if not ts then return "" end
    now = now or os.time()
    local d, n = os.date("*t", ts), os.date("*t", now)
    local day = function(t) return os.time{ year = t.year, month = t.month, day = t.day, hour = 12 } end
    local days = math.floor((day(n) - day(d)) / 86400 + 0.5)
    if days <= 0 then return string.format("%02d:%02d", d.hour, d.min) end
    if days == 1 then return "Yesterday" end
    if days < 7 then return DAYS[d.wday] end
    if d.year == n.year then return string.format("%s %d", MONTHS[d.month], d.day) end
    return string.format("%s %d, %d", MONTHS[d.month], d.day, d.year)
end

--- Every post under `dir`, newest first.
-- opts: lfs; index (folderIndex); titles (rel -> title cache, filled in place); read (rel -> time);
-- title_of(path) -> title from the EPUB or nil; opened(path) -> true if KOReader has opened it before;
-- mtime fallback for undated files.
function News.collect(dir, opts)
    local lfs = opts.lfs
    local posts = {}
    dir = tostring(dir or ""):gsub("/+$", "")
    local ok, iter, state = pcall(lfs.dir, dir)
    if not ok or not iter then return posts end
    for folder in iter, state do
        local fpath = dir .. "/" .. folder
        if folder:sub(1, 1) ~= "." and lfs.attributes(fpath, "mode") == "directory" then
            local feed = opts.index and opts.index[folder]
            local label = feed and feed.label or News.unsafe(folder)
            local group = feed and feed.group or "rss"
            for name in lfs.dir(fpath) do
                if name:sub(1, 1) ~= "." and name:lower():match("%.epub$") then
                    local path = fpath .. "/" .. name
                    local rel = folder .. "/" .. name
                    local parsed = News.parseName(name)
                    local title = opts.titles and opts.titles[rel]
                    if not title and opts.title_of then
                        title = opts.title_of(path)
                        if title and opts.titles then opts.titles[rel] = title end
                    end
                    local ts = parsed.ts or lfs.attributes(path, "modification")
                    posts[#posts + 1] = {
                        path = path, rel = rel, folder = folder, feed = label, group = group,
                        ts = ts, title = title or parsed.title,
                        read = (opts.read and opts.read[rel]) and true or (opts.opened and opts.opened(path)) or false,
                    }
                end
            end
        end
    end
    table.sort(posts, function(a, b)
        if (a.ts or 0) ~= (b.ts or 0) then return (a.ts or 0) > (b.ts or 0) end
        return a.rel < b.rel
    end)
    return posts
end

--- The posts of one group (and one feed, when given).
function News.filter(posts, group, folder)
    local out = {}
    for _i, p in ipairs(posts) do
        if (not group or p.group == group) and (not folder or p.folder == folder) then out[#out + 1] = p end
    end
    return out
end

--- The feeds among `posts`, each with its post and unread counts, in the order of their newest post.
function News.feeds(posts)
    local by, list = {}, {}
    for _i, p in ipairs(posts) do
        local f = by[p.folder]
        if not f then
            f = { folder = p.folder, label = p.feed, total = 0, unread = 0, newest = p.ts }
            by[p.folder] = f
            list[#list + 1] = f
        end
        f.total = f.total + 1
        if not p.read then f.unread = f.unread + 1 end
    end
    return list
end

function News.unreadCount(posts)
    local n = 0
    for _i, p in ipairs(posts) do if not p.read then n = n + 1 end end
    return n
end

return News
