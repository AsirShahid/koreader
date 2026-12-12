-- crossplay_x4stats.lua logic, plain LuaJIT: tools/crossplay/x4stats/run_test.sh
local X4 = require("crossplay_x4stats")
local checks, failed = 0, 0
local function check(cond, what)
    checks = checks + 1
    if not cond then failed = failed + 1; print("FAIL " .. what) end
end
local function eq(a, b, what) check(a == b, what .. " (got " .. tostring(a) .. ", want " .. tostring(b) .. ")") end
local function decode(line)
    -- the export's lines are flat objects of numbers and strings: enough of a JSON reader for the test
    local t = {}
    for k, v in line:gmatch('"([%w_]+)"%s*:%s*("?[^,}]*"?)') do
        t[k] = v:match('^"(.*)"$') or tonumber(v)
    end
    if not next(t) then error("not json") end
    return t
end

-- parseExport: measured sessions only, oldest first.
local text = table.concat({
    '{"doc":"aaa","start":2000,"secs":300,"tz":-300,"from":0,"to":0,"title":"A"}',
    '{"doc":"aaa","start":1000,"secs":600,"tz":0,"from":0,"to":0,"title":"A"}',
    '{"doc":"bbb","start":1500,"secs":900,"tz":1,"from":0,"to":0,"title":"Seeded day total"}',
    '{"doc":"ccc","start":1600,"secs":0,"tz":-300}',
    'not json',
}, "\n")
local s = X4.parseExport(text, decode)
eq(#s, 2, "seeds (tz 1), empty sessions and bad lines left out")
eq(s[1].start, 1000, "oldest first")

-- day(): ET (tz 300). 2026-12-08 03:00 UTC is still Dec 7 in New York.
eq(X4.day(os.time({ year = 2026, month = 12, day = 8, hour = 3 }) - (os.time() - os.time(os.date("!*t"))), 300), "2026-12-07",
    "local day with the offset")

-- positions(): anchored days, an unsynced day between them, and sessions past the last sync.
local T0 = 1796616000 -- 2026-12-07 05:00 UTC = 00:00 ET
local function at(day, hour) return T0 + day * 86400 + hour * 3600 end
local sessions = {
    { start = at(0, 20), secs = 1000 }, { start = at(0, 21), secs = 1000 },   -- Dec 7: synced 0.05 -> 0.06
    { start = at(1, 20), secs = 2000 },                                         -- Dec 8: no sync
    { start = at(2, 20), secs = 2000 },                                         -- Dec 9: synced to 0.16
    { start = at(3, 20), secs = 1000 },                                         -- Dec 10: no sync, past the last
}
local days = {
    { day = "2026-12-07", syncs = 4, from = 0.05, to = 0.06 },
    { day = "2026-12-08", syncs = 0, from = 0, to = 0 },
    { day = "2026-12-09", syncs = 1, from = 0.06, to = 0.16 },
    { day = "2026-12-11", syncs = 2, from = 0.16, to = 0.19 },  -- another reader's day: no X4 session, no anchor
}
local p = X4.positions(sessions, days, 300, 400)
local function near(a, b) return math.abs(a - b) < 1e-9 end
check(near(p[1].a, 0.05), "starts at the first day's synced start")
check(near(p[2].b, 0.06), "Dec 7 ends where it synced")
check(near(p[3].a, 0.06) and near(p[4].b, 0.16), "the unsynced day shares the span to the next sync by time")
check(near(p[3].b, 0.06 + 0.10 * 2000 / 4000), "split in proportion to reading time")
-- pace of the anchored part: 0.11 over 6000 s
check(near(p[5].b, 0.16 + 0.11 / 6000 * 1000), "past the last sync at the book's own pace, not another reader's")

-- No sync at all: the default pace, 60 s a page.
local q = X4.positions({ { start = at(0, 1), secs = 600 } }, {}, 300, 200)
check(near(q[1].a, 0) and near(q[1].b, 600 / (200 * 60)), "no sync: from the start at 60 s a page")

-- pageRecords(): every second kept, at most max_sec a page, inside the book, last page only at the end.
local function total(rs) local t = 0 for _i, r in ipairs(rs) do t = t + r.duration end return t end
local function maxd(rs) local m = 0 for _i, r in ipairs(rs) do m = math.max(m, r.duration) end return m end
local r = X4.pageRecords({ start = 5000, secs = 1000 }, 0.10, 0.11, 400, 120)
eq(total(r), 1000, "seconds kept")
check(maxd(r) <= 120, "no page over max_sec (spread wider than the 4 pages read)")
eq(r[1].page, 41, "starts at the session's first page")
check(r[1].start_time == 5000 and r[#r].start_time + r[#r].duration == 6000, "rows fill the session's span")
local ascending = true
for k = 2, #r do if r[k].start_time <= r[k - 1].start_time or r[k].page ~= r[k - 1].page + 1 then ascending = false end end
check(ascending, "consecutive pages, rising start times")
local z = X4.pageRecords({ start = 1, secs = 2000 }, 0.995, 0.998, 400, 120)
check(z[#z].page <= 399 and total(z) == 2000 and maxd(z) <= 120, "near the end: pushed back, last page never used")
local e = X4.pageRecords({ start = 1, secs = 100 }, 0.99, 1.0, 400, 120)
eq(e[#e].page, 400, "the last page when the X4 reached the end")
local tiny = X4.pageRecords({ start = 1, secs = 3 }, 0.1, 0.5, 400, 120)
check(#tiny == 3 and total(tiny) == 3, "a few seconds: a second a page, no empty rows")
local small = X4.pageRecords({ start = 1, secs = 1000 }, 0, 0.5, 4, 120)
check(total(small) == 1000 and small[#small].page <= 3, "a tiny book: time kept even if a page must go over the cap")
eq(#X4.pageRecords({ start = 1, secs = 100 }, 0, 0.1, 0, 120), 0, "no page count, no rows")

-- Across sessions: consecutive sessions share their boundary page; no page may go over max_sec in total.
do
    local used, all = {}, 0
    local pos = X4.positions(sessions, days, 300, 400)
    local per_page = {}
    for k, ss in ipairs(sessions) do
        for _i, rec in ipairs(X4.pageRecords(ss, pos[k].a, pos[k].b, 400, 120, used)) do
            per_page[rec.page] = (per_page[rec.page] or 0) + rec.duration
            all = all + rec.duration
        end
    end
    local over, capped = 0, 0
    for _p, d in pairs(per_page) do
        if d > 120 then over = over + 1 end
        capped = capped + math.min(d, 120)
    end
    eq(all, 7000, "every second of the five sessions placed")
    eq(over, 0, "no page over 120 s across sessions")
    eq(capped, 7000, "KOReader's capped total equals the X4's time")
    -- A page already holding this reader's own 100 s takes only 20 more.
    local u2 = { [41] = 100 }
    local r2 = X4.pageRecords({ start = 1, secs = 300 }, 0.10, 0.11, 400, 120, u2)
    check(u2[41] == 120 and total(r2) == 300, "room left on a page this reader already read is respected")
    -- The end of the book: spills back below the estimate instead of losing time.
    local u3 = {}
    for pg = 380, 399 do u3[pg] = 120 end
    local r3 = X4.pageRecords({ start = 1, secs = 600 }, 0.95, 0.99, 400, 120, u3)
    local okp = true
    for _i, rr in ipairs(r3) do if rr.page >= 380 then okp = false end end
    check(total(r3) == 600 and okp, "full pages near the end: placed on earlier pages, nothing lost")
end

-- summary()
local line = X4.summary({ ok = true, imported = 3, seconds = 1800, already = 2,
    books = { { title = "The MVP Machine", sessions = 3, seconds = 1800, total_seconds = 3600, total_pages = 40 } },
    waiting = { { title = "The No-Stats All-Star", sessions = 7, seconds = 2461 } } })
check(line:find("3 new X4 session(s), 30 min", 1, true) and line:find("The MVP Machine +30 min (now 60 min, 40 pages)", 1, true)
    and line:find("2 already here", 1, true) and line:find("No-Stats All-Star waits until it is opened", 1, true), line)
eq(X4.summary({ ok = false, err = "x" }), "failed: x", "failure line")

print(string.format("%d checks, %d failed", checks, failed))
os.exit(failed == 0 and 0 or 1)
