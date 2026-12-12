--[[--
Reading time from the X4 Pro (CrossPoint) in KOReader's own statistics, so the Verta's Statistics plugin and
the Reading Stats app count both readers.

Where it comes from: crosspoint-sync (the progress sync server) keeps every reading session the X4 uploads
(start, seconds; no pages). Two of its API calls, with the sync login:
  GET /api/v1/stats/sessions/export          the account's sessions, one JSON line each. Lines with tz = 1
                                             (SEED_UTC_OFFSET) are the server's day totals from other sources,
                                             KOReader's own history among them: left out, so nothing comes back
                                             twice. The rest are measured sessions.
  GET /api/v1/stats/activity/books?documents=...
                                             per book: its canonical key (the binary partial MD5 KOReader uses;
                                             the X4's file-name keys are aliases of it), the keys asked for, and
                                             per day the positions synced (from, to).

Where it goes: KOReader's statistics.sqlite3 (statistics.koplugin, schema 20221111), page_stat_data rows
(id_book, page, start_time, duration, total_pages) for a book row that already exists: KOReader names a
book by title, authors and MD5, so a book never opened on this reader waits until it is (each run tries
again). Time is exact. Pages are estimated: the X4 records time, not pages, so a session's pages come from
the positions the X4 synced, read off linearly over its reading time, at the book's own pace past the last
sync. KOReader counts at most max_sec (120 s) per page, so a session spreads over at least
seconds / max_sec pages and none of its time is lost. The last page is used only when the X4 reached the end
(the Reading Stats app counts a book finished there).

Each session goes in once: a session is skipped when the book already has a row inside its time span.
]]

local X4Stats = {
    SEED_TZ = 1,         -- crosspoint-sync's SEED_UTC_OFFSET: day totals, not measured sessions
    MAX_SEC = 120,       -- KOReader's default per-page cap (statistics max_sec)
    DEFAULT_PAGE_S = 60, -- pace when the X4 never synced a position for the book (KOReader's avg_time default)
    BATCH = 40,          -- documents per activity request (the server takes 50)
}

--- Measured sessions from the export: { doc, start, secs }, oldest first.
function X4Stats.parseExport(text, decode)
    local out = {}
    for line in tostring(text or ""):gmatch("[^\r\n]+") do
        local ok, s = pcall(decode, line)
        if ok and type(s) == "table" and type(s.doc) == "string" and tonumber(s.start) and tonumber(s.secs)
                and tonumber(s.tz) ~= X4Stats.SEED_TZ and tonumber(s.secs) > 0 then
            out[#out + 1] = { doc = s.doc, start = math.floor(tonumber(s.start)), secs = math.floor(tonumber(s.secs)),
                title = type(s.title) == "string" and s.title ~= "" and s.title or nil }
        end
    end
    table.sort(out, function(a, b) return a.start < b.start end)
    return out
end

--- The local day of a time, tz as JavaScript's getTimezoneOffset (minutes, ET = 300), like the server's ?tz=.
function X4Stats.day(t, tz)
    return os.date("!%Y-%m-%d", t - (tz or 0) * 60)
end

--- Where in the book (0..1) each session started and ended. `days` = the server's per-day activity for the
-- book ({ day, syncs, from, to }); `pages` = KOReader's page count, for the pace when nothing was synced.
-- @treturn table { [i] = { a, b } } in the order of `sessions`
function X4Stats.positions(sessions, days, tz, pages)
    local by_day = {}
    for _i, d in ipairs(days or {}) do by_day[d.day] = d end
    -- Anchors on the cumulative reading-time axis: where the book stood at that many seconds of X4 reading.
    local anchors = {}
    local first = sessions[1] and by_day[X4Stats.day(sessions[1].start, tz)]
    anchors[1] = { c = 0, p = (first and tonumber(first.from) and first.from > 0) and first.from or 0 }
    local c = 0
    for i, s in ipairs(sessions) do
        c = c + s.secs
        local d = X4Stats.day(s.start, tz)
        local next_s = sessions[i + 1]
        local last_of_day = not next_s or X4Stats.day(next_s.start, tz) ~= d
        local info = by_day[d]
        if last_of_day and info and (tonumber(info.syncs) or 0) > 0 and (tonumber(info.to) or 0) > 0 then
            anchors[#anchors + 1] = { c = c, p = info.to }
        end
    end
    local a0, an = anchors[1], anchors[#anchors]
    local pace = (an.c > a0.c and an.p > a0.p) and (an.p - a0.p) / (an.c - a0.c)
        or 1 / ((pages and pages > 0 and pages or 300) * X4Stats.DEFAULT_PAGE_S)
    local function at(x)
        for k = 1, #anchors - 1 do
            local l, r = anchors[k], anchors[k + 1]
            if x <= r.c then
                if r.c == l.c then return r.p end
                return l.p + (r.p - l.p) * (x - l.c) / (r.c - l.c)
            end
        end
        return math.min(1, an.p + pace * (x - an.c))
    end
    local out, cum = {}, 0
    for i, s in ipairs(sessions) do
        out[i] = { a = at(cum), b = at(cum + s.secs) }
        cum = cum + s.secs
    end
    return out
end

--- Page rows for one session: { page, start_time, duration }. `used` (page -> seconds already on it, from
-- earlier sessions and this reader's own reading) is updated, so no page goes over max_sec across sessions:
-- KOReader counts at most max_sec per page, and anything above it would be lost. Every second is kept while
-- the book has room; pages stay within 1..pages, and the last page is used only when b reached the end.
function X4Stats.pageRecords(session, a, b, pages, max_sec, used)
    max_sec = max_sec or X4Stats.MAX_SEC
    used = used or {}
    if not (pages and pages > 0) or session.secs <= 0 then return {} end
    local top = (math.max(a, b) >= 0.999 or pages == 1) and pages or (pages - 1)
    local lo, hi = math.min(a, b), math.max(a, b)
    local first = math.max(1, math.min(top, math.floor(lo * pages) + 1))
    local last = math.max(first, math.min(top, math.ceil(hi * pages)))
    local need = math.ceil(session.secs / max_sec)
    if last - first + 1 < need then
        last = math.min(top, first + need - 1)
        first = math.max(1, last - need + 1)
    end
    -- An even share over the estimated pages; a page with less room takes less and the rest moves on, past
    -- the estimate if need be (forward, then back from the first page).
    local share = math.max(1, math.ceil(session.secs / (last - first + 1)))
    local out, t, remaining = {}, session.start, session.secs
    local function put(page, d)
        out[#out + 1] = { page = page, start_time = t, duration = d }
        used[page] = (used[page] or 0) + d
        t, remaining = t + d, remaining - d
    end
    local p, step = first, 1
    while remaining > 0 do
        if step == 1 and p > top then p, step = first - 1, -1 end
        if step == -1 and p < 1 then break end
        local room = max_sec - (used[p] or 0)
        local d = math.min(room, remaining, (p >= first and p <= last) and share or max_sec)
        if d >= 1 then put(p, d) end
        p = p + step
    end
    -- No room anywhere (a book of a few pages): the rest on the first page; KOReader caps it, the raw row keeps it.
    if remaining > 0 then put(first, remaining) end
    table.sort(out, function(x, y) return x.start_time < y.start_time end)
    return out
end

-- KOReader side --------------------------------------------------------------------------------------------

local function urlencode(s)
    return (tostring(s):gsub("[^%w%-_%.~,]", function(ch) return string.format("%%%02X", ch:byte()) end))
end

--- Local offset as getTimezoneOffset gives it (minutes west of UTC: ET = 300).
function X4Stats.tzOffset(now)
    now = now or os.time()
    local utc = os.time(os.date("!*t", now))
    local loc = os.time(os.date("*t", now))
    return math.floor((utc - loc) / 60 + 0.5)
end

--- Fetches and imports. Runs in a subprocess (crossplay_bg). Returns a plain table for the log.
-- opts: { db = path, max_sec = n, cache = dir, net = Net (tests), tz = minutes }
function X4Stats.run(creds, opts)
    opts = opts or {}
    local rapidjson = require("rapidjson")
    local Net = opts.net or require("crossplay_net")
    local headers = { ["x-auth-user"] = creds.username, ["x-auth-key"] = creds.userkey }
    local tz = opts.tz or X4Stats.tzOffset()
    local api = creds.server .. "/api/v1/stats"
    local result = { imported = 0, seconds = 0, books = {}, waiting = {}, already = 0 }

    -- 1. The sessions.
    local export = (opts.cache or ".") .. "/crossplay-x4-sessions.jsonl"
    local ok, err = Net.download(api .. "/sessions/export?tz=" .. tz, export, headers, nil, "STATS")
    if not ok then return { ok = false, err = "sessions: " .. tostring(err) } end
    local fh = io.open(export, "rb")
    local text = fh and fh:read("*a") or ""
    if fh then fh:close() end
    os.remove(export)
    local sessions = X4Stats.parseExport(text, rapidjson.decode)
    result.sessions = #sessions
    if #sessions == 0 then result.ok = true return result end

    -- 2. KOReader's books here (statistics names a book by title, authors and MD5).
    local SQ3 = require("lua-ljsqlite3/init")
    local okc, conn = pcall(SQ3.open, opts.db)
    if not okc or not conn then return { ok = false, err = "statistics database: " .. tostring(conn) } end
    local has_book = conn:rowexec("SELECT count(*) FROM sqlite_master WHERE type = 'table' AND name = 'book';")
    if tonumber(has_book) == 0 then
        conn:close()
        return { ok = false, err = "KOReader's statistics are off or empty (no book table yet)" }
    end
    local local_by_md5 = {}
    local lstmt = conn:prepare("SELECT id, pages, title, md5 FROM book WHERE md5 IS NOT NULL ORDER BY last_open DESC;")
    for row in lstmt:rows() do
        local md5 = tostring(row[4])
        if not local_by_md5[md5] then
            local_by_md5[md5] = { id = tonumber(row[1]), pages = tonumber(row[2]), title = row[3] and tostring(row[3]) }
        end
    end
    -- How many books KOReader's statistics know: a later close with more means a book was opened here since.
    result.local_books = tonumber(conn:rowexec("SELECT count(*) FROM book WHERE md5 IS NOT NULL;")) or 0

    -- 3. Which book each key names, and the positions synced per day. The server answers for any key a book
    -- is known by, so the X4's keys and this reader's (which may be an alias, not the server's main key) meet.
    local keys, seen = {}, {}
    for _i, s in ipairs(sessions) do
        if not seen[s.doc] then seen[s.doc] = true keys[#keys + 1] = s.doc end
    end
    for md5 in pairs(local_by_md5) do
        if not seen[md5] and md5:match("^%x+$") then seen[md5] = true keys[#keys + 1] = md5 end
    end
    local book_of, days_of, here_of = {}, {}, {}
    for i = 1, #keys, X4Stats.BATCH do
        local part = {}
        for k = i, math.min(#keys, i + X4Stats.BATCH - 1) do part[#part + 1] = urlencode(keys[k]) end
        local body, berr = Net.getJSON(api .. "/activity/books?tz=" .. tz .. "&documents=" .. table.concat(part, ","), headers, "STATS")
        if not body then conn:close() return { ok = false, err = "books: " .. tostring(berr) } end
        for _j, b in ipairs(type(body.books) == "table" and body.books or {}) do
            if type(b.document) == "string" then
                days_of[b.document] = type(b.days) == "table" and b.days or {}
                for _k, r in ipairs(type(b.requested) == "table" and b.requested or {}) do
                    book_of[r] = b.document
                    if local_by_md5[r] and not here_of[b.document] then here_of[b.document] = local_by_md5[r] end
                end
            end
        end
    end
    local per_book, order, title_of = {}, {}, {}
    for _i, s in ipairs(sessions) do
        local canon = book_of[s.doc] or s.doc
        if not per_book[canon] then per_book[canon] = {} order[#order + 1] = canon end
        table.insert(per_book[canon], s)
        title_of[canon] = title_of[canon] or s.title
    end

    -- 4. Into KOReader's statistics.
    local exists = conn:prepare("SELECT count(*) FROM page_stat_data WHERE id_book = ? AND start_time >= ? AND start_time < ?;")
    local insert = conn:prepare("INSERT OR IGNORE INTO page_stat_data VALUES (?, ?, ?, ?, ?);")
    for _i, canon in ipairs(order) do
        local list = per_book[canon]
        local here = here_of[canon] or local_by_md5[canon]
        local id_book, pages, title = here and here.id, here and here.pages, here and here.title
        if not id_book or not pages or pages < 1 then
            local secs = 0
            for _k, s in ipairs(list) do secs = secs + s.secs end
            result.waiting[#result.waiting + 1] = { title = title_of[canon] or canon:sub(1, 12), sessions = #list, seconds = secs }
        else
            local pos = X4Stats.positions(list, days_of[canon], tz, pages)
            local added, secs = 0, 0
            -- Seconds already on each page (this reader's own reading, earlier imports), as KOReader counts them.
            local used = {}
            local ustmt = conn:prepare("SELECT page, sum(duration) FROM page_stat WHERE id_book = ? GROUP BY page;")
            ustmt:reset():bind(id_book)
            for urow in ustmt:rows() do used[tonumber(urow[1])] = tonumber(urow[2]) end
            conn:exec("BEGIN;")
            for k, s in ipairs(list) do
                local n = tonumber(exists:reset():bind(id_book, s.start, s.start + s.secs):step()[1])
                if n > 0 then
                    result.already = result.already + 1
                else
                    for _r, rec in ipairs(X4Stats.pageRecords(s, pos[k].a, pos[k].b, pages, opts.max_sec, used)) do
                        insert:reset():bind(id_book, rec.page, rec.start_time, rec.duration, pages):step()
                    end
                    added, secs = added + 1, secs + s.secs
                end
            end
            -- The book's totals, as the Statistics plugin computes them (capped per distinct page).
            local tp, tt = conn:rowexec(string.format([[
                SELECT count(*), sum(durations) FROM (
                    SELECT min(sum(duration), %d) AS durations FROM page_stat WHERE id_book = %d GROUP BY page);]],
                opts.max_sec or X4Stats.MAX_SEC, id_book))
            conn:exec(string.format("UPDATE book SET total_read_time = %d, total_read_pages = %d WHERE id = %d;",
                tonumber(tt) or 0, tonumber(tp) or 0, id_book))
            conn:exec("COMMIT;")
            result.imported, result.seconds = result.imported + added, result.seconds + secs
            result.books[#result.books + 1] = { title = title or title_of[canon], sessions = added, seconds = secs,
                total_seconds = tonumber(tt) or 0, total_pages = tonumber(tp) or 0 }
        end
    end
    conn:close()
    result.ok = true
    return result
end

--- One line for the log and the menu.
function X4Stats.summary(r)
    if not r then return "no result" end
    if not r.ok then return "failed: " .. tostring(r.err) end
    local function mins(s) return math.floor((s or 0) / 60 + 0.5) end
    local parts = { string.format("%d new X4 session(s), %d min", r.imported or 0, mins(r.seconds)) }
    for _i, b in ipairs(r.books or {}) do
        if (b.sessions or 0) > 0 then
            parts[#parts + 1] = string.format("%s +%d min (now %d min, %d pages)", tostring(b.title), mins(b.seconds),
                mins(b.total_seconds), b.total_pages or 0)
        end
    end
    if (r.already or 0) > 0 then parts[#parts + 1] = string.format("%d already here", r.already) end
    for _i, w in ipairs(r.waiting or {}) do
        parts[#parts + 1] = string.format("%s waits until it is opened on this reader (%d session(s), %d min)",
            tostring(w.title), w.sessions, mins(w.seconds))
    end
    return table.concat(parts, "; ")
end

return X4Stats
