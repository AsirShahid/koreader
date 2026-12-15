--[[--
HOOPS and the other news feeds, read the way the X4's RSS app reads them (firmware 2.1.0-ble.29).

KOReader's News downloader fetches every feed from the top each time, in one blocking request per feed
that cannot be cancelled and shows nothing while it waits. This drives it one feed at a time instead:

  * Which feeds: on its own (Wi-Fi connected) only feeds not read in the last 30 minutes; by hand, every
    feed ("Refresh all news"). Either way the feed read longest ago goes first, so a refresh that was
    stopped carries on where it stopped instead of starting over at the top.
  * Each feed's XML is fetched in a subprocess behind the download meter, with Skip and Stop, and gets
    45 seconds. A feed cut by Skip or the budget keeps the whole posts that arrived.
  * The XML goes into News downloader's own cache, then its processFeedSource builds the EPUBs as usual
    (images included, with its own progress and cancel).

News downloader itself is unchanged (it is upstream's), and its own "Sync news feeds" still works.
Logic first, plain Lua and tested in tools/crossplay/meter; the runner at the bottom needs KOReader.
]]

local News = {
    FRESH_S = 30 * 60,  -- refresh on its own skips feeds read this recently
    BUDGET_S = 45,      -- each feed's share of a refresh
    CACHE_S = 300,      -- how long the seeded copy counts as fresh to News downloader
}

local DAYS = { "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" }
local MONTHS = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }

--- RFC 1123 date in English whatever the locale ("Thu, 10 Dec 2026 03:15:00 GMT").
function News.httpDate(t)
    local d = os.date("!*t", t)
    return string.format("%s, %02d %s %04d %02d:%02d:%02d GMT", DAYS[d.wday], d.day, MONTHS[d.month], d.year,
        d.hour, d.min, d.sec)
end

local function commaList(opt)
    local out = {}
    if type(opt) == "string" then
        for part in opt:gmatch("([^,]+)") do out[#out + 1] = part end
    end
    return out
end

local function hostOf(url)
    return (tostring(url or "")):match("^%a[%w+.%-]*://([^/?#:]+)") or tostring(url or "")
end

--- The feed names written as Lua comments after each entry, { [url] = name }. CrossPlay setup writes the
-- feed list that way ({ "https://...", limit = 4 }, -- HOOPS: Josh Lloyd), and Lua drops comments when it
-- loads the file, so the names (and "HOOPS:") have to be read from the text. Only a comment on the same
-- line as the entry counts; comment-only lines (News downloader's own help text) are not names.
function News.lineComments(text)
    local out = {}
    for line in tostring(text or ""):gmatch("[^\r\n]+") do
        local url, rest = line:match('^%s*{%s*"([^"]+)"(.*)$')
        if not url then url, rest = line:match("^%s*{%s*'([^']+)'(.*)$") end
        if url then
            -- the comment after the entry's closing brace; text inside strings never holds "}, --" here
            local name = rest:match("}%s*,?%s*%-%-%s*(.-)%s*$")
            if name and name ~= "" then out[url] = name end
        end
    end
    return out
end

--- Fills each feed's `comment` (when the entry has none) from those line comments.
function News.withComments(config, text)
    local names = News.lineComments(text)
    for _i, feed in ipairs(type(config) == "table" and config or {}) do
        if type(feed) == "table" and type(feed[1]) == "string" and (type(feed.comment) ~= "string" or feed.comment == "")
                and names[feed[1]] then
            feed.comment = names[feed[1]]
        end
    end
    return config
end

--- News downloader's feed list, names included. Returns ok, config (or the error).
function News.loadConfig(path)
    local ok, config = pcall(dofile, path)
    if not ok or type(config) ~= "table" then return false, config end
    local fh = io.open(path, "rb")
    local text = fh and fh:read("*a")
    if fh then fh:close() end
    return true, News.withComments(config, text)
end

--- The feeds in News downloader's config, with the options its processFeedSource takes.
function News.entries(config, never_download_images)
    local out = {}
    for _i, feed in ipairs(type(config) == "table" and config or {}) do
        if type(feed) == "table" and type(feed[1]) == "string" and feed.limit then
            out[#out + 1] = {
                url = feed[1],
                limit = tonumber(feed.limit),
                label = (type(feed.comment) == "string" and feed.comment ~= "") and feed.comment or hostOf(feed[1]),
                download_full_article = feed.download_full_article or false,
                include_images = (not never_download_images) and feed.include_images or false,
                enable_filter = feed.enable_filter or feed.enable_filter == nil,
                filter_element = commaList(feed.filter_element),
                block_element = commaList(feed.block_element),
                credentials = feed.credentials,
                http_auth = feed.http_auth,
                max_age = feed.max_age,
            }
        end
    end
    return out
end

--- Which feeds to read, in order: indexes into `feeds`, the one read longest ago first, never-read feeds
-- in list order. With fresh_s > 0, feeds read less than fresh_s ago are left out. A stamp from the future
-- is a clock that moved, not a fresh feed. The same rule as rss::refreshOrder on the X4.
function News.order(feeds, checked, now, fresh_s)
    checked = checked or {}
    local order, pos = {}, {}
    for i, f in ipairs(feeds) do
        local c = tonumber(checked[f.url]) or 0
        local fresh = now and now > 0 and fresh_s and fresh_s > 0 and c > 0 and c <= now and now - c < fresh_s
        if not fresh then
            order[#order + 1] = i
            pos[i] = #order
        end
    end
    if not now or now == 0 then return order end
    table.sort(order, function(a, b)
        local ca, cb = tonumber(checked[feeds[a].url]) or 0, tonumber(checked[feeds[b].url]) or 0
        if ca ~= cb then return ca < cb end
        return pos[a] < pos[b]
    end)
    return order
end

local function lastEnd(text, close)
    local at, from = nil, 1
    while true do
        local s, e = text:find(close, from, true)
        if not s then return at end
        at, from = e, e + 1
    end
end

local function count(text, needle)
    local n, from = 0, 1
    while true do
        local s, e = text:find(needle, from, true)
        if not s then return n end
        n, from = n + 1, e + 1
    end
end

--- A feed cut off partway, closed after its last whole post so it parses. Returns the XML and how many
-- posts it holds, or nil when not even one whole post arrived.
function News.salvage(xml)
    if type(xml) ~= "string" or xml == "" then return nil, 0 end
    local head = xml:sub(1, 4096)
    local close_item, tail
    if head:find("<feed[%s>]") then
        close_item, tail = "</entry>", "</feed>"
    elseif head:find("<rdf:RDF") then
        close_item, tail = "</item>", "</rdf:RDF>"
    elseif head:find("<rss[%s>]") or head:find("<channel[%s>]") then
        close_item, tail = "</item>", "</channel></rss>"
    else
        return nil, 0
    end
    local e = lastEnd(xml, close_item)
    if not e then return nil, 0 end
    local cut = xml:sub(1, e)
    return cut .. tail, count(cut, close_item)
end

--- What goes into News downloader's cache: the real headers (ETag, Last-Modified for next time), marked
-- fresh for CACHE_S so its processFeedSource uses this copy instead of fetching the feed again.
function News.cacheEntry(headers, body, now)
    local h = {}
    for k, v in pairs(type(headers) == "table" and headers or {}) do
        if type(k) == "string" and type(v) == "string" then h[k:lower()] = v end
    end
    h["cache-control"] = "max-age=" .. News.CACHE_S
    h["date"] = News.httpDate(now)
    h["retry-after"] = nil
    return { headers = h, content = body }
end

--- Wraps HTML written raw inside <description>, <content:encoded> and <summary> in CDATA, as RSS expects
-- (escaped or CDATA). News downloader's XML parser fails on such a feed at the second repeated tag
-- ("handler.lua:230: bad argument #1 to 'insert'"); Josh Lloyd's enriched feed puts <p> and <br/> there,
-- which the X4's own parser reads, so the feed stays as it is and the Verta's copy is fixed here.
-- Content already in CDATA, or with no "<" in it, is left alone. Returns the XML and how many it wrapped.
local RAW_TAGS = { "description", "content:encoded", "summary" }
function News.cdataRawHtml(xml)
    if type(xml) ~= "string" then return xml, 0 end
    local wrapped = 0
    for _i, tag in ipairs(RAW_TAGS) do
        local out, pos = {}, 1
        local open, close = "<" .. tag, "</" .. tag .. ">"
        while true do
            local a = xml:find(open, pos, true)
            if not a then break end
            local after = xml:sub(a + #open, a + #open)
            local gt = xml:find(">", a, true)
            -- the tag itself (not <descriptionX>), not self-closing, and closed later
            local c = gt and xml:find(close, gt, true)
            if not (gt and c and (after == ">" or after:match("%s")) and xml:sub(gt - 1, gt - 1) ~= "/") then
                out[#out + 1] = xml:sub(pos, (gt or a + #open - 1))
                pos = (gt or a + #open - 1) + 1
            else
                local inner = xml:sub(gt + 1, c - 1)
                out[#out + 1] = xml:sub(pos, gt)
                if inner:find("<", 1, true) and not inner:match("^%s*<!%[CDATA%[") then
                    out[#out + 1] = "<![CDATA[" .. inner:gsub("%]%]>", "]]]]><![CDATA[>") .. "]]>"
                    wrapped = wrapped + 1
                else
                    out[#out + 1] = inner
                end
                out[#out + 1] = close
                pos = c + #close
            end
        end
        out[#out + 1] = xml:sub(pos)
        xml = table.concat(out)
    end
    return xml, wrapped
end

local ENTITIES = { amp = "&", lt = "<", gt = ">", quot = '"', apos = "'", nbsp = " " }
local function decodeEntities(t)
    t = t:gsub("&#[xX](%x+);", function(h) local n = tonumber(h, 16) return n and n < 128 and string.char(n) or " " end)
    t = t:gsub("&#(%d+);", function(d) local n = tonumber(d) return n and n < 128 and string.char(n) or " " end)
    return (t:gsub("&(%a+);", function(e) return ENTITIES[e] end))
end
local function xmlEscape(t) return (t:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;")) end

--- A headline from a post's description: the text before its first paragraph or line break (else all of
-- it), first sentence, at most `max` characters at a word boundary.
function News.headlineFrom(desc, max)
    max = max or 90
    local inner = tostring(desc or ""):gsub("^%s*<!%[CDATA%[(.-)%]%]>%s*$", "%1")
    local head = inner:match("^(.-)<[pP][%s>]") or inner:match("^(.-)<[bB][rR]")
    local function plain(t)
        t = decodeEntities(t:gsub("<[^>]*>", " "))
        return (t:gsub("%s+", " "):gsub("^ ", ""):gsub(" $", ""))
    end
    local text = head and plain(head) or ""
    if text == "" then text = plain(inner) end
    if text == "" then return nil end
    local sentence = text:match("^(.-[%.%?!])%s")
    if sentence and #sentence >= 20 then text = sentence end
    if #text > max then
        local cut = text:sub(1, max):match("^(.*)%s") or text:sub(1, max)
        -- don't end inside a UTF-8 character
        cut = cut:gsub("[\192-\255][\128-\191]*$", "")
        text = cut .. "\u{2026}"
    end
    return text
end

--- RSS items with no <title> (Bluesky's feeds) get one from their description: News downloader turns away
-- a feed whose first item has none, and names each post's EPUB after it. Returns the XML and how many.
function News.titleUntitled(xml)
    if type(xml) ~= "string" then return xml, 0 end
    local added, out, pos = 0, {}, 1
    while true do
        local a = xml:find("<item", pos, true)
        if not a then break end
        local nxt = xml:sub(a + 5, a + 5)
        local gt = xml:find(">", a, true)
        local c = gt and xml:find("</item>", gt, true)
        if not (gt and c and (nxt == ">" or nxt:match("%s"))) then
            out[#out + 1] = xml:sub(pos, a + 4)
            pos = a + 5
        else
            local body = xml:sub(gt + 1, c - 1)
            out[#out + 1] = xml:sub(pos, gt)
            -- a <title> of the item itself, not one inside its CDATA description
            local bare = body:gsub("<!%[CDATA%[.-%]%]>", "")
            if not bare:find("<title[%s>]") then
                local desc = body:match("<description[^>]*>(.-)</description>")
                local title = desc and News.headlineFrom(desc)
                if title then
                    out[#out + 1] = "<title>" .. xmlEscape(title) .. "</title>"
                    added = added + 1
                end
            end
            out[#out + 1] = body .. "</item>"
            pos = c + 7
        end
    end
    out[#out + 1] = xml:sub(pos)
    return table.concat(out), added
end

--- Drops RSS <item> blocks that are paywall-only teaser stubs (e.g. Substack "This post is for paying subscribers only").
function News.stripPaywallStubs(xml)
    if type(xml) ~= "string" then return xml, 0 end
    if not xml:find("This post is for paying subscribers only", 1, true) then return xml, 0 end
    local out, pos, dropped = {}, 1, 0
    while true do
        local a = xml:find("<item[%s>]", pos)
        if not a then break end
        local _, c = xml:find("</item>", a, true)
        if not c then break end
        local item = xml:sub(a, c)
        out[#out + 1] = xml:sub(pos, a - 1)
        if item:find("This post is for paying subscribers only", 1, true) then
            dropped = dropped + 1
        else
            out[#out + 1] = item
        end
        pos = c + 1
    end
    out[#out + 1] = xml:sub(pos)
    return table.concat(out), dropped
end

--- What CrossPlay does to a feed's XML before News downloader reads it. Returns the XML and a note for the
-- log (nil when nothing changed).
function News.fixFeed(xml)
    local wrapped, titled, dropped
    xml, dropped = News.stripPaywallStubs(xml)
    xml, wrapped = News.cdataRawHtml(xml)
    xml, titled = News.titleUntitled(xml)
    local parts = {}
    if dropped > 0 then parts[#parts + 1] = string.format("dropped %d paywall stub(s)", dropped) end
    if wrapped > 0 then parts[#parts + 1] = string.format("wrapped raw HTML in %d descriptions", wrapped) end
    if titled > 0 then parts[#parts + 1] = string.format("gave %d untitled posts a title", titled) end
    return xml, #parts > 0 and table.concat(parts, ", ") or nil
end

--- One line for the log and the summary.
--- News downloader ends every post it builds from a feed's own text with this note (upstream main.lua,
-- createFromDescription). The feeds here are set up by CrossPlay and "Download full article" is not something
-- the reader chooses per post, so the note only confuses: on Tom Ziller's feed it points at a setting that
-- changes nothing, because the feed already carries every word the site shows a reader who is not a paying
-- subscriber (the paid posts are cut at the site, with "This post is for paying subscribers only").
News.SUMMARY_NOTE = "If this is only a summary, the full article can be downloaded by going to the News Downloader settings and changing 'Download full article' to 'true'."

--- The html News downloader is about to turn into an EPUB, without that note (in whatever language the note
-- was translated to: `note` is the text it will use). Other footers (a failed full download) stay.
function News.stripSummaryNote(html, note)
    if type(html) ~= "string" then return html, false end
    note = note or News.SUMMARY_NOTE
    local a, b = html:find("<footer><small>" .. note .. "</small></footer>", 1, true)
    if not a then return html, false end
    -- the <br> News downloader puts before the footer goes with it
    local head = html:sub(1, a - 1):gsub("<br>%s*$", "")
    return head .. html:sub(b + 1), true
end

--- Makes News downloader's EPUB builder drop the note above. Once per run (the flag lives on the class);
-- the posts already on the reader keep theirs.
function News.installQuietFooter(Backend)
    if type(Backend) ~= "table" or type(Backend.createEpub) ~= "function" then return false end
    if Backend.crossplay_quiet_footer then return true end
    Backend.crossplay_quiet_footer = true
    local createEpub = Backend.createEpub
    local note = require("gettext")(News.SUMMARY_NOTE)
    Backend.createEpub = function(self, epub_path, html, ...)
        local ok, clean = pcall(News.stripSummaryNote, html, note)
        return createEpub(self, epub_path, ok and clean or html, ...)
    end
    return true
end

function News.summary(scope, n, counts, seconds)
    local parts = {
        string.format("%d of %d feeds read", counts.read, n),
        string.format("%d cut short", counts.cut),
        string.format("%d skipped", counts.skipped),
        string.format("%d failed", counts.failed),
    }
    if counts.stopped then parts[#parts + 1] = "stopped" end
    return string.format("refresh (%s): %s, %d s", scope, table.concat(parts, ", "), seconds or 0)
end

--- Fetches one feed's XML into `part`. Runs in the subprocess. Returns a plain table (it is serialized).
function News.fetchTo(url, part, opts)
    opts = opts or {}
    local http = require("socket.http")
    local socket = require("socket")
    local socketutil = require("socketutil")
    os.remove(part)
    local fh, ferr = io.open(part, "wb")
    if not fh then return { ok = false, status = 0, err = "could not write " .. tostring(ferr) } end
    local headers = {
        ["User-Agent"] = opts.user_agent or "KOReader-CrossPlay",
        ["Accept"] = "application/rss+xml, application/atom+xml, application/xml;q=0.9, text/xml;q=0.9, */*;q=0.5",
        ["Accept-Encoding"] = "identity",
    }
    if opts.authorization then headers["Authorization"] = opts.authorization end
    -- On screen the budget is enforced by the meter and this is a backstop; in the background (no screen)
    -- opts.total_s is the budget itself.
    socketutil:set_timeout(15, opts.total_s or ((opts.budget_s or News.BUDGET_S) + 30))
    local code, resp, status = socket.skip(1, http.request{
        url = url, method = "GET", headers = headers, sink = socketutil.file_sink(fh),
    })
    socketutil:reset_timeout()
    pcall(fh.close, fh)
    local plain = {}
    for k, v in pairs(type(resp) == "table" and resp or {}) do
        if type(k) == "string" and type(v) == "string" then plain[k] = v end
    end
    local res = { status = type(code) == "number" and code or 0, headers = plain }
    if type(code) ~= "number" then res.err = tostring(code or status or "no answer") end
    res.ok = res.err == nil and res.status >= 200 and res.status < 300
    return res
end

--- Removes downloaded news article files older than `days` (default 14) under `root_dir`.
function News.pruneOldArticles(root_dir, days)
    if type(root_dir) ~= "string" or root_dir == "" then return 0 end
    local ok_lfs, lfs = pcall(require, "libs/libkoreader-lfs")
    if not ok_lfs or not lfs then return 0 end
    local cutoff = os.time() - (tonumber(days) or 14) * 86400
    local removed = 0
    local function scan(dir)
        local ok_iter, iter, obj = pcall(lfs.dir, dir)
        if not ok_iter then return end
        for entry in iter, obj do
            if entry ~= "." and entry ~= ".." then
                local full = dir .. "/" .. entry
                local attr = lfs.attributes(full)
                if attr and attr.mode == "directory" then
                    scan(full)
                elseif attr and attr.mode == "file" and entry:match("%.epub$") and (attr.modification or os.time()) < cutoff then
                    if os.remove(full) then removed = removed + 1 end
                end
            end
        end
    end
    scan(root_dir)
    return removed
end

-- The runner (KOReader) ---------------------------------------------------------------------------------

local function readAll(path)
    local fh = io.open(path, "rb")
    if not fh then return nil end
    local s = fh:read("*a")
    fh:close()
    return s
end

--- In the background (Wi-Fi connecting): the whole refresh, fetch and EPUBs, in a low-priority subprocess
-- (crossplay_bg.lua), nothing on screen. on_done(line) runs in KOReader afterwards. Returns false and why
-- when it did not start (nothing due, no feeds, already running).
function News.runBackground(cp, scope, on_done)
    local logger = require("logger")
    local Bg = require("crossplay_bg")
    local Meter = require("crossplay_meter")
    if Bg.running("news") then return false, "already running" end
    local nd = cp.ui and cp.ui.newsdownloader
    if not nd then return false, "News downloader is off" end
    if type(nd.lazyInitialization) == "function" then nd:lazyInitialization() end
    if type(nd.processFeedSource) ~= "function" or not nd.feed_config_path then return false, "News downloader has changed" end
    local ok, config = News.loadConfig(nd.feed_config_path)
    if not ok or type(config) ~= "table" then return false, "feed list unreadable" end
    local never_images = nd.settings and nd.settings.isTrue and nd.settings:isTrue("never_download_images")
    local feeds = News.entries(config, never_images)
    local checked = cp.settings.news_checked or {}
    local order = News.order(feeds, checked, os.time(), scope == "due" and News.FRESH_S or 0)
    if #order == 0 then
        Meter.log(string.format("CrossPlay NEWS refresh (%s, background): nothing due, %d feeds read in the last %d min",
            scope, #feeds, News.FRESH_S / 60))
        return false, "nothing due"
    end
    local DownloadBackend = package.loaded["epubdownloadbackend"] or require("epubdownloadbackend")
    pcall(News.installQuietFooter, DownloadBackend)
    local part = require("crossplay_tmp").path("crossplay-news-bg.part")
    local user_agent = "KOReader-CrossPlay/" .. require("crossplay_version")

    local function job(status)
        local cache = DownloadBackend and DownloadBackend.getCache and DownloadBackend:getCache()
        local started = os.time()
        local counts = { read = 0, cut = 0, skipped = 0, failed = 0, stopped = false }
        local failures, done = {}, {}
        for pos, idx in ipairs(order) do
            local f = feeds[idx]
            status{ pos = pos, total = #order, label = f.label }
            local body, headers, how
            if f.credentials then
                how = "direct"
            else
                local auth
                if f.http_auth and f.http_auth.username and f.http_auth.password then
                    auth = "Basic " .. require("mime").b64(f.http_auth.username .. ":" .. f.http_auth.password)
                end
                local fok, res = pcall(Meter.track, "NEWS", f.url, function()
                    return News.fetchTo(f.url, part, { authorization = auth, user_agent = user_agent, total_s = News.BUDGET_S })
                end, { outcome = function(t, r)
                    if r and r.ok then return "complete" end
                    return Meter.outcomeOf(t, nil, r and r.err)
                end })
                res = fok and res or { ok = false, err = tostring(res) }
                if res.ok then
                    body, headers, how = readAll(part), res.headers, "read"
                else
                    local salvaged, posts = News.salvage(readAll(part))
                    local why = "failed: " .. tostring(res.err or res.status)
                    if salvaged then
                        body, headers, how = salvaged, res.headers, "cut"
                        Meter.log(string.format("CrossPlay NEWS %s: %s, kept %d whole posts", f.url, why, posts))
                    else
                        how = "failed"
                        Meter.log(string.format("CrossPlay NEWS %s: %s, no whole post arrived", f.url, why))
                    end
                end
                os.remove(part)
            end
            done[f.url] = os.time()
            if body or how == "direct" then
                if body then
                    local note
                    body, note = News.fixFeed(body)
                    if note then Meter.log("CrossPlay NEWS " .. f.url .. ": " .. note) end
                end
                if body and cache then cache:insert(f.url, News.cacheEntry(headers, body, os.time())) end
                local unsupported = {}
                local pok, perr = pcall(nd.processFeedSource, nd, f.url, f.credentials, f.http_auth, f.limit, unsupported,
                    f.download_full_article, f.include_images, f.label, f.enable_filter, f.filter_element,
                    f.block_element, f.max_age)
                if not pok or #unsupported > 0 then
                    counts.failed = counts.failed + 1
                    local why = not pok and tostring(perr) or tostring(unsupported[1][2])
                    failures[#failures + 1] = f.label .. ": " .. why
                    Meter.log("CrossPlay NEWS " .. f.url .. ": News downloader could not use it: " .. why)
                elseif how == "cut" then
                    counts.cut = counts.cut + 1
                else
                    counts.read = counts.read + 1
                end
            else
                counts.failed = counts.failed + 1
                failures[#failures + 1] = f.label
            end
        end
        local line = News.summary(scope .. ", background", #order, counts, os.time() - started)
        Meter.log("CrossPlay NEWS " .. line)
        return { checked = done, counts = counts, failures = failures, line = line }
    end

    local started, why = Bg.start("news", job, function(res, err)
        -- Each feed that had its turn starts the next refresh after it, even if the job was cut off.
        local got = res and res.checked or {}
        local c = cp.settings.news_checked or {}
        for url, t in pairs(got) do c[url] = t end
        cp.settings.news_checked = c
        cp.settings.news_last = os.time()
        cp.settings.news_result = res and res.line or ("background refresh: " .. tostring(err))
        cp:save()
        if err then logger.warn("CrossPlay NEWS background refresh:", err) end
        if on_done then on_done(res and res.line, err) end
    end, { max_s = (#order + 2) * (News.BUDGET_S + 90), on_status = function(st)
        local UIManager = require("ui/uimanager")
        local Event = require("ui/event")
        UIManager:broadcastEvent(Event:new("CrossPlayNewsProgress", st))
    end })
    return started, why
end

--- Refreshes news. scope "due" (on its own: only feeds not read lately) or "all" (by hand). `cp` is the
-- CrossPlay plugin instance. Call inside Trapper:wrap.
function News.runWrapped(cp, scope, auto, opts)
    opts = opts or {}
    local InfoMessage = require("ui/widget/infomessage")
    local Trapper = require("ui/trapper")
    local UIManager = require("ui/uimanager")
    local logger = require("logger")
    local _ = require("gettext")
    local T = require("ffi/util").template
    local Meter = require("crossplay_meter")
    local MeterUI = require("crossplay_meterui")

    -- opts.report (Sync everything): what would be shown goes into this list instead, one line each.
    local function say(text, timeout)
        if opts.report then
            opts.report[#opts.report + 1] = text
        else
            UIManager:show(InfoMessage:new{ text = text, timeout = timeout })
        end
    end
    local nd = cp.ui and cp.ui.newsdownloader
    if not nd then
        if not auto then
            say(_("News downloader is turned off. Turn it on in Tools > More tools > Plugin management."))
        end
        return
    end
    if type(nd.lazyInitialization) == "function" then nd:lazyInitialization() end
    if type(nd.processFeedSource) ~= "function" or not nd.feed_config_path then
        -- A News downloader this was not written against: let it do the whole job its own way.
        logger.warn("CrossPlay NEWS: News downloader has changed; running its own Sync news feeds")
        nd:loadConfigAndProcessFeeds()
        return
    end
    local ok, config = News.loadConfig(nd.feed_config_path)
    if not ok or type(config) ~= "table" then
        if not auto then
            say(T(_("The news feed list could not be read:\n%1"), tostring(config)))
        end
        return
    end
    local never_images = nd.settings and nd.settings.isTrue and nd.settings:isTrue("never_download_images")
    local feeds = News.entries(config, never_images)
    local all_count = #feeds
    if opts.only then
        local picked = {}
        for _i, f in ipairs(feeds) do if opts.only(f) then picked[#picked + 1] = f end end
        feeds = picked
    end
    local checked = cp.settings.news_checked or {}
    local now = os.time()
    local order = News.order(feeds, checked, now, scope == "due" and News.FRESH_S or 0)
    if #order == 0 then
        Meter.log(string.format("CrossPlay NEWS refresh (%s): nothing due, %d feeds read in the last %d min",
            scope, #feeds, News.FRESH_S / 60))
        if not auto then
            say((#feeds == 0 and opts.only and all_count > 0)
                    and T(_("None of your %1 news feeds belongs to %2."), all_count, opts.title or _("this app"))
                    or #feeds == 0 and _("There are no news feeds yet. Add some in Tools > News downloader > Edit news feeds.")
                    or (opts.report and _("Every feed was read in the last 30 minutes."))
                    or _("Every feed was read in the last 30 minutes.\n\nRefresh all news reads them again anyway."), 4)
        end
        return
    end

    local started = os.time()
    local dialog = MeterUI.dialog{
        title = opts.title or _("News"),
        buttons = { { id = "skip", text = _("Skip") }, { id = "stop", text = _("Stop") } },
    }
    local counts = { read = 0, cut = 0, skipped = 0, failed = 0, stopped = false }
    local failures = {}
    local DownloadBackend = package.loaded["epubdownloadbackend"] or require("epubdownloadbackend")
    pcall(News.installQuietFooter, DownloadBackend)
    local cache = DownloadBackend and DownloadBackend.getCache and DownloadBackend:getCache()
    local part = require("crossplay_tmp").path("crossplay-news.part")
    local user_agent = "KOReader-CrossPlay/" .. require("crossplay_version")

    for pos, idx in ipairs(order) do
        local f = feeds[idx]
        local body, headers, how
        if f.credentials then
            how = "direct"   -- a login-cookie feed: News downloader signs in and fetches it itself
        else
            local auth
            if f.http_auth and f.http_auth.username and f.http_auth.password then
                auth = "Basic " .. require("mime").b64(f.http_auth.username .. ":" .. f.http_auth.password)
            end
            local completed, choice, res = MeterUI.run(function()
                return Meter.track("NEWS", f.url, function()
                    return News.fetchTo(f.url, part, { authorization = auth, user_agent = user_agent })
                end, { outcome = function(t, r)
                    if r and r.ok then return "complete" end
                    return Meter.outcomeOf(t, nil, r and r.err)
                end })
            end, {
                dialog = dialog, keep = true, budget_ms = News.BUDGET_S * 1000,
                detail = T(_("%1 of %2: %3"), pos, #order, f.label),
            })
            if not completed and choice == "stop" then
                counts.stopped = true
                os.remove(part)
                Meter.log("CrossPlay NEWS " .. f.url .. ": stopped by hand, not marked read")
                break
            end
            if completed and res and res.ok then
                body, headers, how = readAll(part), res.headers, "read"
            else
                -- Skip, the budget, or a body that broke off: keep the whole posts that came.
                local salvaged, posts = News.salvage(readAll(part))
                local why = not completed and (choice == "skip" and "skipped" or "cut at the budget")
                    or ("failed: " .. tostring(res and (res.err or res.status) or "?"))
                if salvaged then
                    body, headers = salvaged, res and res.headers
                    how = choice == "skip" and "skipped" or "cut"
                    Meter.log(string.format("CrossPlay NEWS %s: %s, kept %d whole posts", f.url, why, posts))
                else
                    how = choice == "skip" and "skipped" or "failed"
                    Meter.log(string.format("CrossPlay NEWS %s: %s, no whole post arrived", f.url, why))
                end
            end
            os.remove(part)
        end
        -- Read, cut, skipped or failed, this feed has had its turn: the next refresh starts after it.
        checked[f.url] = os.time()
        cp.settings.news_checked = checked
        cp:save()

        if body or how == "direct" then
            if body then
                    local note
                    body, note = News.fixFeed(body)
                    if note then Meter.log("CrossPlay NEWS " .. f.url .. ": " .. note) end
                end
                if body and cache then cache:insert(f.url, News.cacheEntry(headers, body, os.time())) end
            MeterUI.close(dialog)
            local unsupported = {}
            local message = T(_("News %1 of %2: %3"), pos, #order, f.label)
            Trapper:info(message)
            local pok, perr = pcall(nd.processFeedSource, nd, f.url, f.credentials, f.http_auth, f.limit, unsupported,
                f.download_full_article, f.include_images, message, f.enable_filter, f.filter_element,
                f.block_element, f.max_age)
            Trapper:clear()
            if not pok or #unsupported > 0 then
                counts.failed = counts.failed + 1
                local why = not pok and tostring(perr) or tostring(unsupported[1][2])
                failures[#failures + 1] = f.label .. ": " .. why
                Meter.log("CrossPlay NEWS " .. f.url .. ": News downloader could not use it: " .. why)
            elseif how == "cut" then
                counts.cut = counts.cut + 1
            elseif how == "skipped" then
                counts.skipped = counts.skipped + 1
            else
                counts.read = counts.read + 1
            end
        elseif how == "skipped" then
            counts.skipped = counts.skipped + 1
        else
            counts.failed = counts.failed + 1
            failures[#failures + 1] = f.label
        end
    end
    MeterUI.close(dialog)
    Trapper:clear()

    local line = News.summary(scope, #order, counts, os.time() - started)
    Meter.log("CrossPlay NEWS " .. line)
    cp.settings.news_last = os.time()
    cp.settings.news_result = line
    cp:save()

    local text = T(_("News: %1 of %2 feeds read."), counts.read, #order)
    if counts.cut > 0 then text = text .. "\n" .. T(_("Cut short at %1 s, whole posts kept: %2."), News.BUDGET_S, counts.cut) end
    if counts.skipped > 0 then text = text .. "\n" .. T(_("Skipped: %1."), counts.skipped) end
    if counts.failed > 0 then
        text = text .. "\n" .. T(_("Failed: %1."), counts.failed)
        for i = 1, math.min(#failures, 4) do text = text .. "\n\u{2022} " .. failures[i] end
    end
    if counts.stopped then text = text .. "\n" .. _("Stopped. The next refresh starts with the feeds not read yet.") end
    if opts.report then
        say(text)
    elseif auto then
        UIManager:show(InfoMessage:new{ text = text, timeout = 4 })
    elseif opts.on_done then
        UIManager:show(InfoMessage:new{ text = text, timeout = 3 })
        opts.on_done()
    else
        local go = Trapper:confirm(text .. "\n\n" .. _("Open HOOPS?"), _("Close"), _("Open"))
        if go then
            local Event = require("ui/event")
            if not (cp.ui and cp.ui.shelf and cp.ui:handleEvent(Event:new("ShelfShowHoops"))) and nd.openDownloadsFolder then
                nd:openDownloadsFolder()
            end
        end
    end
end

return News
