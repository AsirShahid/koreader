-- Pure-logic tests for the download meter (crossplay_meter) and the news rules (crossplay_news): no UI,
-- no network. Run: tools/crossplay/meter/run_test.sh
local Meter = require("crossplay_meter")
local News = require("crossplay_news")

local checks, failed = 0, 0
local function check(cond, what)
    checks = checks + 1
    if not cond then failed = failed + 1; print("FAIL " .. what) end
end
local function eq(a, b, what)
    check(a == b, what .. ": expected " .. tostring(b) .. ", got " .. tostring(a))
end

-- A clock and /proc the tests drive.
local now = 1000000
Meter.clock = function() return now end
local files = {
    ["/proc/net/wireless"] = "Inter-| sta-|   Quality        |   Discarded packets               | Missed | WE\n"
        .. " face | tus | link level noise |  nwid  crypt   frag  retry   misc | beacon | 22\n"
        .. " wlan0: 0000   54.  -61.  -256        0      0      0      0      0        0\n",
    ["/proc/meminfo"] = "MemTotal:  1000000 kB\nMemFree: 100 kB\nMemAvailable:  204800 kB\n",
}
local real_read = Meter.readFile
Meter.readFile = function(path) if files[path] then return files[path] end return real_read(path) end
local logged = {}
Meter.log = function(line) logged[#logged + 1] = line end

-- Words and numbers
eq(Meter.formatBytes(812), "812 B", "bytes")
eq(Meter.formatBytes(214747), "210 KB", "kilobytes")
eq(Meter.formatBytes(7474688), "7.1 MB", "megabytes")
eq(Meter.formatRate(3400), "3.3 KB/s", "slow rate keeps a decimal")
eq(Meter.formatRate(310 * 1024), "310 KB/s", "fast rate")
eq(Meter.formatRate(2.5 * 1024 * 1024), "2.5 MB/s", "MB/s")
eq(Meter.formatDuration(42), "0:42", "duration")
eq(Meter.formatDuration(3725), "1:02:05", "hours")
eq(Meter.logName("https://user:pw@www.teamziller.com/rss/?token=SECRET#x"), "www.teamziller.com/rss/", "log name drops login, query, fragment")
check(#Meter.logName("https://h.example/" .. string.rep("a", 200)) <= 72, "log name is capped")
eq(Meter.hostOf("https://api.open-meteo.com/v1/forecast?latitude=1"), "api.open-meteo.com", "host")

-- The link and memory
local w = Meter.parseWireless(files["/proc/net/wireless"])
check(w and w.iface == "wlan0" and w.level == -61 and w.link == 54, "wireless line parsed")
local w2 = Meter.parseWireless(" eth0: 0000   70.  195.  0  0 0 0 0 0 0\n")
check(w2 and w2.level == -61, "unsigned level converted to dBm")
check(Meter.parseWireless("Inter-| sta-|\n face | tus |\n") == nil, "no interface, no reading")
-- PocketBook Verta (firmware 6.12): eth0 is listed but the driver leaves every field at 0.
local w3 = Meter.parseWireless(" eth0: 0000    0.    0.    0.       0      0      0      0      0        0\n")
check(w3 and w3.iface == "eth0" and w3.level == nil and w3.link == nil, "all-zero line is no reading, not 0 dBm")
eq(Meter.memAvailableKB(), 204800, "MemAvailable")
eq(Meter.describeLink(), "wlan0 signal -61 dBm, link 54", "link phrase")

-- Speed window: nil for the first second, then bytes per second, falling in a stall.
do
    local win = Meter.window()
    win:note(0, 0)
    check(win:rate(500) == nil, "no speed before a second")
    win:note(1000, 10240)
    eq(math.floor(win:rate(1000)), 10240, "10 KB in a second")
    win:note(2000, 10240)
    win:note(3000, 10240)
    check(win:rate(3000) < 4000, "speed falls while nothing arrives")
    for t = 3500, 12000, 500 do win:note(t, 10240) end
    eq(win:rate(12000), 0, "old samples drop out of the window")
end

-- Progress file round trip
do
    local p = Meter.decodeProgress(Meter.encodeProgress({ bytes = 5, total = 10, reconnects = 1, phase = "receiving",
        started = 123, first_byte = 124, last_byte = 125 }))
    check(p and p.bytes == 5 and p.total == 10 and p.reconnects == 1 and p.phase == "receiving" and p.last_byte == 125,
        "progress encodes and decodes")
    check(Meter.decodeProgress("garbage") == nil, "bad progress is nil")
    local path = os.tmpname()
    Meter.writeProgress(path, { bytes = 7, total = 0, reconnects = 0, phase = "waiting", started = 1, first_byte = 0, last_byte = 0 })
    local back = Meter.readProgress(path)
    check(back and back.bytes == 7 and back.phase == "waiting", "progress file written and read")
    os.remove(path)
end

-- A subprocess ended from the screen: its last progress file still writes its log lines.
do
    logged = {}
    now = 0
    local t = Meter.new("BOOK", "https://srv.example/book/one?kb=1")
    t:attempt(); now = 300; t:connected(300); now = 500; t:answered(200)
    t:sawHeaders({ ["content-length"] = "204800" })
    now = 600; t:onBytes(4096); now = 3600; t:onBytes(4096); t:busy(12)
    local p = Meter.decodeProgress(Meter.encodeProgress(t))
    check(p.stats and p.stats.tag == "BOOK" and p.stats.name == "srv.example/book/one" and p.stats.status == 200
        and p.stats.longest_gap == 3000 and p.stats.https, "stats survive the progress file")
    now = 9000
    local r = Meter.revive(p)
    r:finish("skipped")
    eq(#logged, 3, "revived request logs three lines")
    check(logged[1]:find("NET BOOK srv.example/book/one: skipped, status 200, 8192 of 204800 B in 9000 ms", 1, true),
        "revived line 1: " .. tostring(logged[1]))
    check(logged[2]:find("answer 500 ms, first byte 600 ms, 1 conn, connect 300 ms (tcp+tls), longest gap 3000 ms (1 over 2 s)", 1, true),
        "revived line 2: " .. tostring(logged[2]))
    check(Meter.revive(Meter.decodeProgress("crossplay-meter 1 1 0 0 waiting 1 0 0\n")) == nil, "no stats, nothing to revive")
end

-- What the screen says
do
    local line, frac = Meter.describe(Meter.view(nil, 5000, nil, { started = 2000 }))
    check(line:find("Connecting, 3 s", 1, true) and frac == nil, "connecting: " .. line)
    line = Meter.describe(Meter.view({ bytes = 0, total = 0, reconnects = 0, phase = "waiting", started = 2000,
        first_byte = 0, last_byte = 0 }, 14000, nil, { started = 2000 }))
    check(line:find("waiting for the server, 12 s", 1, true), "waiting: " .. line)
    local win = Meter.window()
    win:note(0, 0)
    local v = Meter.view({ bytes = 100 * 1024, total = 400 * 1024, reconnects = 0, phase = "receiving", started = 0,
        first_byte = 100, last_byte = 2000 }, 2000, win, { started = 0 })
    line, frac = Meter.describe(v)
    check(math.abs(frac - 0.25) < 0.001, "bar at a quarter")
    check(line:find("100 KB of 400 KB", 1, true) and line:find("KB/s", 1, true) and line:find("left", 1, true),
        "receiving with a size: " .. line)
    v = Meter.view({ bytes = 50000, total = 0, reconnects = 0, phase = "receiving", started = 0, first_byte = 10,
        last_byte = 1000 }, 9000, nil, { started = 0 })
    line, frac = Meter.describe(v)
    check(frac == nil and line:find("nothing arriving for 8 s", 1, true), "stall: " .. line)
    v = Meter.view({ bytes = 50000, total = 0, reconnects = 1, phase = "reconnecting", started = 0, first_byte = 10,
        last_byte = 1000 }, 1500, nil, { started = 0 })
    check(Meter.describe(v):find("reconnecting (try 2)", 1, true), "reconnecting")
    v = Meter.view(nil, 0, nil, { started = 0, total = 2048 })
    check(select(2, Meter.describe(v)) == nil, "no bar before the first byte even with a size")
end

-- One request's log lines
do
    logged = {}
    now = 0
    local t = Meter.new("RSS", "https://www.teamziller.com/rss/?k=1")
    t:attempt(); now = 900; t:connected(900); now = 1200; t:answered(200)
    t:sawHeaders({ ["content-length"] = "102786" })
    now = 1300; t:onBytes(1000)
    now = 1400; t:onBytes(1000)
    eq(t.total, 102786, "size from Content-Length")
    now = 1500
    t:finish("complete")
    eq(#logged, 1, "a quick clean request is one line")
    check(logged[1]:find("CrossPlay NET RSS www.teamziller.com/rss/: complete, status 200, 2000 B in 1500 ms, rssi -61 dBm", 1, true),
        "quick line: " .. tostring(logged[1]))

    logged = {}
    now = 0
    t = Meter.new("RSS", "https://www.teamziller.com/rss/")
    t:attempt(); now = 2000; t:connected(2000); now = 4000; t:answered(200)
    now = 5000; t:onBytes(10000)
    now = 14000; t:onBytes(10000)   -- a 9 s gap
    t:busy(30); t:busy(250)
    now = 45000
    t:finish("cut short", 200)
    eq(#logged, 3, "a slow request is three lines")
    check(logged[1]:find("RSS www.teamziller.com/rss/: cut short, status 200, 20000 B in 45000 ms, 2.2 KB/s", 1, true), "line 1: " .. tostring(logged[1]))
    check(logged[2]:find("answer 4000 ms, first byte 5000 ms, 1 conn, connect 2000 ms (tcp+tls), longest gap 9000 ms (1 over 2 s), rssi -61/-61 dBm, mem 200/200 MB free", 1, true),
        "line 2: " .. tostring(logged[2]))
    check(logged[3]:find("reader busy 280 ms in the sink (longest 250 ms)", 1, true), "line 3: " .. tostring(logged[3]))

    -- Complete but slow (the ble.28 Ringer: 64 s): still the full three lines.
    logged = {}
    now = 0
    t = Meter.new("RSS", "https://wp.theringer.com/topic/nba/feed/")
    t:attempt(); t:connected(800); t:answered(200); now = 1000; t:onBytes(4096)
    now = 64000; t:onBytes(4096)
    t:finish("complete")
    eq(#logged, 3, "a complete but slow request is three lines")

    logged = {}
    now = 0
    t = Meter.new("XKCD", "https://x.example/pack", { quiet = true })
    t:attempt(); t:connected(10); t:answered(206); t:onBytes(5); now = 200
    t:finish("complete")
    eq(#logged, 0, "quiet: a quick clean request logs nothing")

    -- A redirect hop is a connection, not a reconnect.
    now = 0
    t = Meter.new("UPDATE", "https://github.com/x")
    t:attempt(); t:connected(5); t:answered(302); t:attempt()
    eq(t.reconnects, 0, "redirect is not a reconnect")
    t:connected(5); t:answered(200); t:onBytes(10); t:attempt()
    eq(t.reconnects, 1, "a new connection after bytes is a reconnect")
    eq(t.phase, "reconnecting", "phase says so")
    local r = Meter.new("UPDATE", "https://github.com/x")
    r:attempt(); r:connected(5); r:answered(302)
    r:sawHeaders({ ["content-length"] = "50" })
    check(r.total == 0, "a redirect's headers do not set the size")

    -- A redirect's own Content-Length is not the file's size; the caller's size wins over headers.
    t = Meter.new("BOOK", "https://s/x", { total = 999 })
    t:answered(200); t:sawHeaders({ ["content-length"] = "12" })
    eq(t.total, 999, "caller's size kept")

    -- What the connect was made of, where crossplay_names.lua reported it: a line of its own before the last.
    -- (The Verta, Dec 26 10:42: 83 B in 7836 ms, connect 6042 ms.)
    logged = {}
    now = 0
    t = Meter.new("WIKIPEDIA", "https://packs.ma-r-s.com/wikipedia/languages.json")
    t:attempt()
    t:noteNames({ lookup_ms = 5012, tcp_ms = 31, rest_ms = 999, used = "104.21.2.163", kept = false })
    now = 6042; t:connected(6042); now = 7835; t:answered(200); t:onBytes(83); now = 7836
    t:finish("complete")
    eq(#logged, 4, "a slow request with the split of its connect is four lines")
    check(logged[2]:find("connect 6042 ms (tcp+tls)", 1, true), "split: line 2 is as it was: " .. tostring(logged[2]))
    eq(logged[3], "CrossPlay NET   connect: name lookup 5012 ms (asked), TCP 31 ms to 104.21.2.163, TLS 999 ms", "split line, asked")
    check(logged[4]:find("reader busy", 1, true), "split: the last line is still the sink's: " .. tostring(logged[4]))
    local function splitLine(url, names, connected)
        logged = {}
        now = 0
        local tr = Meter.new("X", url)
        tr:attempt()
        for _i, n in ipairs(names) do tr:noteNames(n) end
        if connected then now = connected; tr:connected(connected) end
        now = 9000
        tr:finish("failed")
        for _i, l in ipairs(logged) do if l:find("CrossPlay NET   connect: ", 1, true) then return l end end
    end
    eq(splitLine("https://h.example/a", { { lookup_ms = 0, tcp_ms = 40, rest_ms = 800, used = "10.0.0.1", kept = true } }, 840),
        "CrossPlay NET   connect: name lookup 0 ms (kept), TCP 40 ms to 10.0.0.1, TLS 800 ms", "split line, kept")
    eq(splitLine("http://h.example/a", { { lookup_ms = 12, tcp_ms = 40, rest_ms = 1, used = "10.0.0.1", kept = false } }, 52),
        "CrossPlay NET   connect: name lookup 12 ms (asked), TCP 40 ms to 10.0.0.1", "split line, plain http has no TLS")
    eq(splitLine("https://h.example/a", { { lookup_ms = 7004, tcp_ms = 0, rest_ms = 0, no_address = true, err = "temporary failure in name resolution" } }),
        "CrossPlay NET   connect: name lookup 7004 ms (no address)", "split line, the lookup failed")
    eq(splitLine("https://h.example/a", { { lookup_ms = 30, tcp_ms = 5, rest_ms = 365, used = "10.0.0.2", kept = true, again = true } }, 400),
        "CrossPlay NET   connect: name lookup 30 ms (kept address failed, asked again), TCP 5 ms to 10.0.0.2, TLS 365 ms", "split line, asked again")
    eq(splitLine("https://h.example/a", { { lookup_ms = 30, tcp_ms = 3000, rest_ms = 2, kept = false } }),
        "CrossPlay NET   connect: name lookup 30 ms (asked), TCP 3000 ms, no address connected", "split line, nothing connected")
    eq(splitLine("https://h.example/a", { { lookup_ms = 1, tcp_ms = 2, rest_ms = 97, used = "10.0.0.1", kept = true },
        { lookup_ms = 900, tcp_ms = 900, rest_ms = 900, used = "10.0.0.9", kept = false } }, 100),
        "CrossPlay NET   connect: name lookup 1 ms (kept), TCP 2 ms to 10.0.0.1, TLS 97 ms", "split line is the first connection's, as connect is")
    -- TLS is what crossplay_names.lua measured, not connect less the rest: the two hooks may sit either way round.
    eq(splitLine("https://h.example/a", { { lookup_ms = 5000, tcp_ms = 30, rest_ms = 700, used = "10.0.0.1", kept = false } }, 730),
        "CrossPlay NET   connect: name lookup 5000 ms (asked), TCP 30 ms to 10.0.0.1, TLS 700 ms", "split line, a connect that leaves the name out")
    check(splitLine("https://h.example/a", {}, 100) == nil, "no split reported: no such line")
end

-- outcomeOf
do
    local t = Meter.new("X", "https://h/p")
    eq(Meter.outcomeOf(t, "body"), "complete", "value is complete")
    eq(Meter.outcomeOf(t, nil, "timeout"), "no answer (timeout)", "no status is no answer")
    t.status = 404
    eq(Meter.outcomeOf(t, nil, "not found"), "failed (not found)", "status is failed")
    t.total, t.bytes = 100, 40
    eq(Meter.outcomeOf(t, nil), "cut short", "partial body is cut short")
end

-- countingSink: bytes and time in the caller's sink
do
    now = 0
    local t = Meter.new("X", "https://h/p")
    local got = {}
    local sink = Meter.countingSink(t, function(chunk) got[#got + 1] = chunk; now = now + 7; return 1 end)
    sink("abc"); sink("de"); sink(nil)
    eq(t.bytes, 5, "counted")
    eq(t.busy_ms, 14, "sink time")
    eq(#got, 2, "chunks passed through (end of stream too)")
end

-- track(): nested requests count toward the outer; errors pass through and are logged.
do
    logged = {}
    Meter.instrument = function() return false end
    local r1, r2 = Meter.track("A", "https://h/a", function()
        return Meter.track("B", "https://h/b", function() return "inner", 2 end)
    end)
    check(r1 == "inner" and r2 == 2, "results pass through")
    eq(#logged, 1, "nested request logged once, as the outer")
    check(logged[1]:find("NET A h/a: complete, status ?", 1, true), "a returned value is complete: " .. tostring(logged[1]))
    logged = {}
    local ok, err = pcall(Meter.track, "C", "https://h/c", function() error("boom", 0) end)
    check(not ok and err == "boom", "errors pass through")
    check(logged[1] and logged[1]:find("error (boom)", 1, true), "error logged")
    check(Meter.active == nil, "no request left in hand")
end

-- News: which feeds, in which order (rss::refreshOrder on the X4)
do
    local feeds = { { url = "ringer" }, { url = "ziller" }, { url = "poetry" }, { url = "rim" } }
    local t0 = 2000000
    local order = News.order(feeds, {}, t0, News.FRESH_S)
    eq(table.concat(order, ","), "1,2,3,4", "never read: list order")
    local checked = { ringer = t0 - 60, ziller = t0 - 3 * 3600, poetry = t0 - 31 * 60 }
    order = News.order(feeds, checked, t0, News.FRESH_S)
    eq(table.concat(order, ","), "4,2,3", "due only, never-read first, then longest unread; the Ringer was just read")
    order = News.order(feeds, checked, t0, 0)
    eq(table.concat(order, ","), "4,2,3,1", "all: every feed, longest unread first")
    order = News.order(feeds, { ringer = t0 + 3600 }, t0, News.FRESH_S)
    check(#order == 4, "a stamp from the future is not fresh")
    order = News.order(feeds, checked, 0, News.FRESH_S)
    eq(table.concat(order, ","), "1,2,3,4", "no clock: everything, in list order")
    -- A stopped refresh: the feeds it reached are stamped, so the next one starts after them.
    local after_stop = { ringer = t0, ziller = t0 + 40 }
    order = News.order(feeds, after_stop, t0 + 100, 0)
    eq(table.concat(order, ","), "3,4,1,2", "carries on where it stopped")
end

-- News: salvaging a cut feed
do
    local rss = '<?xml version="1.0"?><rss version="2.0"><channel><title>T</title>'
        .. '<item><title>a</title><link>l</link></item><item><title>b</title><link>l</link></item><item><title>c</ti'
    local fixed, n = News.salvage(rss)
    eq(n, 2, "two whole posts kept")
    check(fixed and fixed:sub(-#"</item></channel></rss>") == "</item></channel></rss>", "RSS closed after the last whole post")
    local atom = '<?xml version="1.0"?><feed xmlns="http://www.w3.org/2005/Atom"><title>T</title><entry><title>a</title></entry><entry><ti'
    fixed, n = News.salvage(atom)
    check(n == 1 and fixed:sub(-#"</entry></feed>") == "</entry></feed>", "Atom closed after the last whole entry")
    local rdf = '<rdf:RDF xmlns:rdf="x"><channel></channel><item><title>a</title></item><it'
    fixed, n = News.salvage(rdf)
    check(n == 1 and fixed:sub(-#"</rdf:RDF>") == "</rdf:RDF>", "RSS 1.0 closed")
    check(News.salvage('<rss><channel><item><title>a') == nil, "no whole post: nothing")
    check(News.salvage('<html><body>hi</body></html>') == nil, "not a feed: nothing")
    check(News.salvage(nil) == nil and News.salvage("") == nil, "empty: nothing")
end

-- News: the cache entry News downloader will use, and the date it checks
do
    eq(News.httpDate(0), "Thu, 01 Jan 1970 00:00:00 GMT", "RFC 1123 date")
    eq(News.httpDate(1796872800), "Thu, 10 Dec 2026 03:20:00 GMT", "RFC 1123 date now")
    local e = News.cacheEntry({ ETag = '"abc"', ["Retry-After"] = "120", ["Cache-Control"] = "no-cache", n = 5 }, "<rss/>", 0)
    eq(e.headers.etag, '"abc"', "ETag kept for the next conditional request")
    eq(e.headers["cache-control"], "max-age=" .. News.CACHE_S, "marked fresh")
    check(e.headers["retry-after"] == nil and e.headers.n == nil, "retry-after and non-strings dropped")
    eq(e.headers.date, "Thu, 01 Jan 1970 00:00:00 GMT", "date set")
    eq(e.content, "<rss/>", "body")
end

-- News: the config entries and the summary
do
    local entries = News.entries({
        { "https://wp.theringer.com/topic/nba/feed/", limit = 8, include_images = true, comment = "HOOPS: The Ringer" },
        { "https://www.teamziller.com/rss/", limit = 5, include_images = true, filter_element = "div.a,div.b" },
        { limit = 3 },                      -- no URL: skipped
        { "https://x.example/feed" },       -- no limit: skipped (News downloader needs both)
    }, false)
    eq(#entries, 2, "two usable feeds")
    eq(entries[1].label, "HOOPS: The Ringer", "label from the comment")
    eq(entries[2].label, "www.teamziller.com", "label from the host")
    check(entries[2].filter_element[2] == "div.b" and entries[1].enable_filter == true, "options parsed")
    check(News.entries({ { "u", limit = 1, include_images = true } }, true)[1].include_images == false,
        "never download images wins")
    eq(News.summary("due", 8, { read = 6, cut = 1, skipped = 0, failed = 1, stopped = false }, 123),
        "refresh (due): 6 of 8 feeds read, 1 cut short, 0 skipped, 1 failed, 123 s", "summary")
end

-- Feed names from the Lua comments CrossPlay setup writes (the Verta's file, Dec 11).
do
    -- crossplay_setup needs KOReader only to apply a setup; serializeFeeds is plain.
    for _i, m in ipairs({ "luasettings", "datastorage", "libs/libkoreader-lfs", "util", "logger", "gettext" }) do
        if not package.loaded[m] then package.preload[m] = function() return setmetatable({}, { __call = function(_s, x) return x end }) end end
    end
    local Setup = require("crossplay_setup")
    local text = Setup.serializeFeeds({
        { "https://crossplay.asir.dev/feeds/lloyd.xml", limit = 4, download_full_article = false, comment = "HOOPS: Basketball Monster: Josh Lloyd" },
        { "https://hnrss.org/frontpage?points=150", limit = 10, download_full_article = true, include_images = false, comment = "Hacker News front page (150+ points)" },
        { "https://xkcd.com/atom.xml", limit = 4 },
    })
    local names = News.lineComments(text)
    eq(names["https://crossplay.asir.dev/feeds/lloyd.xml"], "HOOPS: Basketball Monster: Josh Lloyd", "a HOOPS name with a colon in it")
    eq(names["https://hnrss.org/frontpage?points=150"], "Hacker News front page (150+ points)", "a name with brackets")
    eq(names["https://xkcd.com/atom.xml"], nil, "no comment, no name")
    local config = News.withComments(assert(loadstring(text))(), text)
    eq(config[1].comment, "HOOPS: Basketball Monster: Josh Lloyd", "loaded config gets the name back")
    local e = News.entries(config)
    eq(e[1].label, "HOOPS: Basketball Monster: Josh Lloyd", "entries label from the comment (was the host before)")
    eq(e[3].label, "xkcd.com", "still the host without one")
    local mine = { { "https://a.example/f", limit = 1, comment = "Mine" } }
    eq(News.withComments(mine, '{ "https://a.example/f", limit = 1 }, -- Other')[1].comment, "Mine", "a comment field wins")
    eq(next(News.lineComments(" -- set limit to \"0\" means no limit.\n { \"https://b/\", limit = 0 },")), nil, "help text lines are not names")
end

print(string.format("%d checks, %d failed", checks, failed))
os.exit(failed == 0 and 0 or 1)
