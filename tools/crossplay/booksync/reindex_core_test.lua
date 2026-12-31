-- Pure-logic tests for crossplay_reindex.lua (the queue of books Sync wrote that KOReader has not read yet).
-- Run: tools/crossplay/booksync/run_test.sh (after booksync_core_test.lua)
local Reindex = require("crossplay_reindex")

local failed, passed = 0, 0
local function check(name, ok, extra)
    if ok then
        passed = passed + 1
    else
        failed = failed + 1
        io.stderr:write(string.format("FAIL %-66s %s\n", name, tostring(extra or "")))
    end
end

-- rowState
check("no row is missing", Reindex.rowState(nil) == "missing")
check("finished row is done", Reindex.rowState({ in_progress = 0 }) == "done")
check("half-read row is cut", Reindex.rowState({ in_progress = 2 }) == "cut")
check("unreadable file is bad", Reindex.rowState({ in_progress = 0, unsupported = "not readable by engine" }, true) == "bad")
check("interrupted 3x is cut for a file Sync just wrote",
    Reindex.rowState({ in_progress = 0, unsupported = Reindex.INTERRUPTED }, true) == "cut")
check("interrupted 3x is bad for the start sweep",
    Reindex.rowState({ in_progress = 0, unsupported = Reindex.INTERRUPTED }, false) == "bad")

-- merge keeps counts and skips junk
local L = { ["/b/x.epub"] = 2 }
check("merge adds only new paths", Reindex.merge(L, { "/b/x.epub", "/b/y.epub", "", false, "/b/y.epub" }) == 1)
check("merge keeps an existing count", L["/b/x.epub"] == 2 and L["/b/y.epub"] == 0)

-- plan
local rows = {
    ["/b/done.epub"] = { in_progress = 0 },
    ["/b/cut.epub"] = { in_progress = 1 },
    ["/b/bad.epub"] = { in_progress = 0, unsupported = "not readable by engine" },
    ["/b/tired.epub"] = nil,
}
local ledger = { ["/b/done.epub"] = 1, ["/b/cut.epub"] = 1, ["/b/bad.epub"] = 0, ["/b/missing.epub"] = 0,
    ["/b/gone.epub"] = 0, ["/b/tired.epub"] = Reindex.MAX_TRIES }
local exists = function(fp) return fp ~= "/b/gone.epub" end
local p = Reindex.plan(ledger, function(fp) return rows[fp] end, exists)
check("plan: todo is the cut and the missing, sorted",
    #p.todo == 2 and p.todo[1] == "/b/cut.epub" and p.todo[2] == "/b/missing.epub", table.concat(p.todo, ","))
check("plan: the cut row is dropped first", #p.drop == 1 and p.drop[1] == "/b/cut.epub")
check("plan: done, bad, gone counted", p.done == 1 and #p.bad == 1 and #p.gone == 1 and p.gone[1] == "/b/gone.epub")
check("plan: a path queued MAX_TRIES times is given up", #p.given_up == 1 and p.given_up[1] == "/b/tired.epub")

-- unread: walks folders, skips .sdr and dot names, picks no-row and half-read books, not bad ones or non-books
local tree = {
    ["/lib"] = { "A", ".hidden", "loose.epub", "cover.jpg" },
    ["/lib/A"] = { "One", "Two", "One.sdr" },
    ["/lib/A/One"] = { "One.epub" },
    ["/lib/A/Two"] = { "Two.epub" },
    ["/lib/A/One.sdr"] = { "metadata.epub.lua" },
    ["/lib/.hidden"] = { "h.epub" },
}
local function listDir(d)
    local names = tree[d] or {}
    local i = 0
    return function() i = i + 1; return names[i] end
end
local function attr(fp)
    if tree[fp] then return "directory" end
    return "file"
end
local isBook = function(fp) return fp:match("%.epub$") ~= nil end
local found = Reindex.unread("/lib/", {
    ["/lib/A/One/One.epub"] = { in_progress = 0 },
    ["/lib/A/Two/Two.epub"] = { in_progress = 1 },
}, isBook, listDir, attr)
check("unread: the half-read and the never-read book, nothing else",
    #found == 2 and found[1] == "/lib/A/Two/Two.epub" and found[2] == "/lib/loose.epub", table.concat(found, ","))

-- run, with fakes: waits while another read runs (never kills it), reads in passes until every row is finished,
-- drops a cut-short row before reading it again, and empties the ledger.
local now = 0
local timers = {}
local ui = {
    scheduleIn = function(_self, s, fn) timers[#timers + 1] = { at = now + s, fn = fn } end,
    unschedule = function(_self, fn)
        for i = #timers, 1, -1 do if timers[i].fn == fn then table.remove(timers, i) end end
    end,
}
local function tick(max)
    for _i = 1, max or 10000 do
        if #timers == 0 then return end
        table.sort(timers, function(a, b) return a.at < b.at end)
        local t = table.remove(timers, 1)
        now = math.max(now, t.at)
        t.fn()
    end
end
local store = {}
local settings = {
    readSetting = function(_self, k) return store[k] end,
    saveSetting = function(_self, k, v) store[k] = v end,
    delSetting = function(_self, k) store[k] = nil end,
    flush = function() end,
}
local bimrows = {}
local others_busy_until = 3       -- Bookshelf's own read runs for the first 3 s
local our_job = nil               -- { files, ends_at, kill_after }
local kills_of_others, extract_calls, deleted = 0, 0, {}
local bim = {
    getBookInfo = function(_self, fp) return bimrows[fp] end,
    deleteBookInfo = function(_self, fp) bimrows[fp] = nil; deleted[#deleted + 1] = fp end,
    isExtractingInBackground = function()
        if now < others_busy_until then return true end
        if our_job then
            -- The job reads one book per second; the first job is killed after 2 books (the shelf starts its own).
            local n = math.floor(now - our_job.started)
            if our_job.kill_after and n >= our_job.kill_after then n = our_job.kill_after end
            for i = 1, math.min(n, #our_job.files) do
                bimrows[our_job.files[i].filepath] = { in_progress = 0 }
            end
            if our_job.kill_after and n >= our_job.kill_after then
                -- Killed mid-book: the next one is left half-read.
                local nxt = our_job.files[n + 1]
                if nxt then bimrows[nxt.filepath] = { in_progress = 1 } end
                our_job = nil
                return false
            end
            if n >= #our_job.files then our_job = nil; return false end
            return true
        end
        return false
    end,
    extractInBackground = function(_self, files)
        if now < others_busy_until then kills_of_others = kills_of_others + 1 end
        extract_calls = extract_calls + 1
        our_job = { files = files, started = now, kill_after = extract_calls == 1 and 2 or nil }
        return true
    end,
}
local logs, rounds_seen = {}, 0
local env = {
    settings = settings, ui = ui, bim = bim, now = function() return now end,
    exists = function() return true end,
    log = function(m) logs[#logs + 1] = m end,
    onRound = function() rounds_seen = rounds_seen + 1 end,
}
local paths = {}
for i = 1, 6 do paths[i] = string.format("/lib/Saga/%02d.epub", i) end
check("add queues 6", Reindex.add(env, paths) == 6)
check("ledger stored at once (survives a restart)", store[Reindex.KEY] ~= nil and store[Reindex.KEY][paths[1]] == 0)
tick()
check("never started while Bookshelf's own read ran", kills_of_others == 0, kills_of_others)
check("every book read in the end", (function()
    for _i, fp in ipairs(paths) do if Reindex.rowState(bimrows[fp]) ~= "done" then return false end end
    return true end)())
check("two passes: the first was cut short after 2 books", extract_calls == 2, extract_calls)
check("the half-read row was dropped before the second pass", #deleted == 1 and deleted[1] == paths[3],
    table.concat(deleted, ","))
check("Bookshelf told after each pass", rounds_seen >= 2, rounds_seen)
check("ledger emptied", store[Reindex.KEY] == nil)
check("runner idle", Reindex.idle())
check("summary logged", logs[#logs]:find("6 of 6 book%(s%) read into the library in 2 pass") ~= nil, logs[#logs])

-- A file that never reads (every job dies on it) is given up after MAX_TRIES and the runner stops.
bimrows, deleted, extract_calls, logs, others_busy_until = {}, {}, 0, {}, 0
bim.extractInBackground = function(_self, files)
    extract_calls = extract_calls + 1
    our_job = nil
    for _i, f in ipairs(files) do bimrows[f.filepath] = { in_progress = 1 } end
    return true
end
Reindex.add(env, { "/lib/broken.epub" })
tick()
check("a book that never reads is tried MAX_TRIES times", extract_calls == Reindex.MAX_TRIES, extract_calls)
check("then given up and logged", (logs[#logs - 1] or ""):find("gave up on /lib/broken.epub", 1, true) ~= nil,
    table.concat(logs, " | "))
check("summary counts it as unread", logs[#logs]:find("0 of 1 book%(s%).*1 unreadable or gone") ~= nil, logs[#logs])
check("ledger empty, runner idle", store[Reindex.KEY] == nil and Reindex.idle())

-- A second add while running joins the same run instead of starting another.
bimrows, extract_calls, logs = {}, 0, {}
bim.extractInBackground = function(_self, files)
    extract_calls = extract_calls + 1
    our_job = { files = files, started = now }
    return true
end
Reindex.add(env, { "/lib/a.epub" })
Reindex.add(env, { "/lib/b.epub" })
tick()
check("a book added mid-run is read too", Reindex.rowState(bimrows["/lib/b.epub"]) == "done")
check("still one runner (passes, not parallel jobs)", extract_calls == 2, extract_calls)

-- sweep: queues never-read books from the folder and reads them.
bimrows, extract_calls, logs = { ["/lib/A/One/One.epub"] = { in_progress = 0 } }, 0, {}
env.books_dir = "/lib"
env.isBook, env.listDir, env.attr = isBook, listDir, attr
env.allRows = function()
    local t = {}
    for fp, r in pairs(bimrows) do t[fp] = r end
    return t
end
check("sweep finds the 2 unread books", Reindex.sweep(env) == 2)
tick()
check("sweep: both read", Reindex.rowState(bimrows["/lib/A/Two/Two.epub"]) == "done"
    and Reindex.rowState(bimrows["/lib/loose.epub"]) == "done")
check("sweep: a run's end logs the library check", (function()
    for _i, l in ipairs(logs) do
        if l:find("^CrossPlay LIBRARY: 3 book file%(s%) in the books folder, 3 read, 0 unread, 0 unreadable") then
            return true
        end
    end
    return false end)(), table.concat(logs, " | "))
logs = {}
check("sweep: nothing found means no run", Reindex.sweep(env) == 0 and Reindex.idle())
check("sweep: with nothing to read it still logs the library check once", #logs == 1
    and logs[1]:find("^CrossPlay LIBRARY: 3 book file%(s%)") ~= nil, table.concat(logs, " | "))

-- scan and the check line: files, read, unread, unreadable, and series counts from finished rows only
local tree2 = {
    ["/L"] = { "a.epub", "b.epub", "c.epub", "d.epub", "e.epub", "f.epub", "notes.txt.sdr" },
    ["/L/notes.txt.sdr"] = {},
}
local function listDir2(d)
    local names = tree2[d] or {}
    local i = 0
    return function() i = i + 1; return names[i] end
end
local function attr2(fp) return tree2[fp] and "directory" or "file" end
local rows2 = {
    ["/L/a.epub"] = { in_progress = 0, series = "Discworld" },
    ["/L/b.epub"] = { in_progress = 0, series = " Discworld " },
    ["/L/c.epub"] = { in_progress = 0, series = "A|B=C" },
    ["/L/d.epub"] = { in_progress = 1, series = "Discworld" },        -- half-read: unread, not counted
    ["/L/e.epub"] = { in_progress = 0, unsupported = "not readable by engine", series = "Discworld" },
    -- f.epub: no row
}
local sc = Reindex.scan("/L/", rows2, isBook, listDir2, attr2)
check("scan: 6 files, 3 read, 2 unread, 1 unreadable", sc.files == 6 and sc.done == 3 and #sc.unread == 2
    and sc.bad == 1, string.format("%d %d %d %d", sc.files, sc.done, #sc.unread, sc.bad))
check("scan: series from finished rows only, names trimmed", sc.series["Discworld"] == 2 and sc.series["A|B=C"] == 1)
local line = Reindex.censusLine(sc)
check("check line format, names sorted, | and = escaped", line == "CrossPlay LIBRARY: 6 book file(s) in the books"
    .. " folder, 3 read, 2 unread, 1 unreadable; series: A/B-C=1|Discworld=2", line)
check("no books folder: no check", Reindex.census({ log = function() end }) == nil)

-- The open book is read with its cover (Asir, Dec 30: "Took some time for the cover to load").
local specs = { max_cover_w = 500, max_cover_h = 750 }
local function r(t) t.in_progress = 0; return t end
check("cover: never looked for is short", Reindex.coverShort(r{}, specs) == true)
check("cover: the file has none is not short", Reindex.coverShort(r{ cover_fetched = "Y" }, specs) == false)
check("cover: a list-row thumbnail is short", Reindex.coverShort(r{ cover_fetched = "Y", has_cover = "Y",
    cover_w = 87, cover_h = 131, cover_sizetag = "1000x1500" }, specs) == true)
check("cover: 80% of the card is enough", Reindex.coverShort(r{ cover_fetched = "Y", has_cover = "Y",
    cover_w = 410, cover_h = 615, cover_sizetag = "1000x1500" }, specs) == false)
check("cover: a small original is not short", Reindex.coverShort(r{ cover_fetched = "Y", has_cover = "Y",
    cover_w = 100, cover_h = 150, cover_sizetag = "100x150" }, specs) == false)
check("cover: none asked for, never short", Reindex.coverShort(r{}, nil) == false)
bimrows, extract_calls, logs = { ["/lib/text.epub"] = { in_progress = 0 } }, 0, {}
local asked, reaped = {}, 0
bim.extractInBackground = function(_self, files)
    extract_calls = extract_calls + 1
    for _i, f in ipairs(files) do
        asked[f.filepath] = f.cover_specs or false
        bimrows[f.filepath] = { in_progress = 0, cover_fetched = f.cover_specs and "Y" or nil }
    end
    our_job = nil
    return true
end
env.reap = function() reaped = reaped + 1 end
Reindex.covers["/lib/text.epub"] = specs
Reindex.add(env, { "/lib/text.epub", "/lib/other.epub" })
tick()
check("a text-only row is read again with the cover", asked["/lib/text.epub"] == specs)
check("a book not opened is read for its text only", asked["/lib/other.epub"] == false)
check("one pass, ledger and cover list empty", extract_calls == 1 and store[Reindex.KEY] == nil
    and next(Reindex.covers) == nil, extract_calls)
check("finished reads are taken off KOReader's list", reaped > 0)
bimrows, extract_calls = {}, 0
bim.extractInBackground = function(_self, files)
    extract_calls = extract_calls + 1
    for _i, f in ipairs(files) do bimrows[f.filepath] = { in_progress = 0 } end
    return true
end
Reindex.covers["/lib/stuck.epub"] = specs
Reindex.add(env, { "/lib/stuck.epub" })
tick()
check("a cover that never comes ends after MAX_TRIES", extract_calls == Reindex.MAX_TRIES and Reindex.idle()
    and store[Reindex.KEY] == nil, extract_calls)

io.stderr:write(string.format("reindex_core_test: %d passed, %d failed\n", passed, failed))
os.exit(failed == 0 and 0 or 1)
