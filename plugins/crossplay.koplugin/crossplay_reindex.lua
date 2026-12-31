--[[--
Books Sync Books wrote stay queued until KOReader has read each one again (its book info row).

Bookshelf builds its Series, Authors and Genres shelves from KOReader's book info cache (BookInfoManager, BIM).
Sync drops a replaced book's row so the new file is read again, and a new book has no row yet. Until the book is
read it belongs to no series. On Dec 18 the Verta showed Discworld as 23 of 41 books and Percy Jackson without
#1 and #3: the server had rewritten those EPUBs (publisher descriptions), Sync replaced them, and the one
background read that followed was killed before it reached them. Bookshelf starting its own extraction kills it
(BIM keeps one job at a time), and so does the restart after an update, which came 24 to 30 s after a sync on
Dec 17 and Dec 18.

Now every replaced or new path waits in a ledger (G_reader_settings key crossplay_reindex_pending, path -> times
queued) until its row is finished. The ledger is worked only while nothing else is extracting, so it never cuts
Bookshelf's own cover reads short; rows left half-read are dropped and queued again; and it is picked up again
after every start. Each start also sweeps the books folder once for books with no row at all (those an older
version left unread), so the shelves fill without Scan all library metadata.
]]

local M = {}

M.KEY = "crossplay_reindex_pending"
--- A path queued this many times without a finished row is given up on (a file that crashes the engine).
M.MAX_TRIES = 4
--- Seconds between looks while an extraction (ours or anyone's) is running, and the most one wait may last.
M.POLL_S = 1
M.MAX_WAIT_S = 1200
--- BIM marks a book unsupported after three cut-short reads; for a file Sync just wrote that is not a bad file.
M.INTERRUPTED = "too many interruptions or crashes"

--- What a BIM row says about a book: "done", "missing" (no row), "cut" (a read was cut short) or "bad".
function M.rowState(row, fresh)
    if not row then return "missing" end
    if (tonumber(row.in_progress) or 0) > 0 then return "cut" end
    if row.unsupported then
        if fresh and row.unsupported == M.INTERRUPTED then return "cut" end
        return "bad"
    end
    return "done"
end

--- True when a finished row still lacks the cover the book card needs: none was looked for (a read without cover_specs
--- takes the text only), or the one kept is under 80% of the size asked for (Bookshelf's own tolerance).
function M.coverShort(row, specs)
    if not (row and specs) or row.unsupported or row.ignore_cover then return false end
    if row.cover_fetched ~= "Y" then return true end
    if row.has_cover ~= "Y" then return false end -- the file has none
    local have_w, have_h = tonumber(row.cover_w), tonumber(row.cover_h)
    local w, h = tostring(row.cover_sizetag or ""):match("(%d+)x(%d+)")
    w, h = tonumber(w), tonumber(h)
    if not (have_w and have_h and w and h) or w == 0 or h == 0 then return false end
    local scale = math.min(1, specs.max_cover_w / w, specs.max_cover_h / h)
    return have_w < w * scale * 0.8 or have_h < h * scale * 0.8
end

--- Cover sizes wanted with the read (path -> cover_specs): the open book's, for the home screen's card. In memory only;
--- after a restart the book is read for its text and Bookshelf fetches the cover, as before.
M.covers = {}

--- Adds paths to a ledger table (path -> times queued), keeping counts already there. Returns how many were new.
function M.merge(ledger, paths)
    local n = 0
    for _i, fp in ipairs(paths or {}) do
        if type(fp) == "string" and fp ~= "" and ledger[fp] == nil then
            ledger[fp] = 0
            n = n + 1
        end
    end
    return n
end

--- Splits a ledger into what still needs a read. getRow(fp) -> BIM row or nil; exists(fp) -> bool.
--- Returns { todo = {fp...}, drop = {fp...} (rows to delete first), done = n, bad = {fp...}, gone = {fp...},
--- given_up = {fp...} } with todo sorted, so a run reads books in a stable order.
function M.plan(ledger, getRow, exists)
    local p = { todo = {}, drop = {}, done = 0, bad = {}, gone = {}, given_up = {} }
    for fp, tries in pairs(ledger) do
        if not exists(fp) then
            p.gone[#p.gone + 1] = fp
        else
            local row = getRow(fp)
            local st = M.rowState(row, true)
            if st == "done" and M.coverShort(row, M.covers[fp]) and (tonumber(tries) or 0) < M.MAX_TRIES then
                p.todo[#p.todo + 1] = fp
            elseif st == "done" then
                p.done = p.done + 1
            elseif st == "bad" then
                p.bad[#p.bad + 1] = fp
            elseif (tonumber(tries) or 0) >= M.MAX_TRIES then
                p.given_up[#p.given_up + 1] = fp
            else
                p.todo[#p.todo + 1] = fp
                if st == "cut" then p.drop[#p.drop + 1] = fp end
            end
        end
    end
    table.sort(p.todo)
    return p
end

--- One walk of dir (recursive, skipping .sdr and dot names) against BIM's rows, read in one batch. rows:
--- { [filepath] = { in_progress =, unsupported =, series = } }. isBook(fp) -> bool. listDir(dir) -> iterator of
--- names; attr(fp) -> "file" / "directory" / nil. Returns { unread = {fp...} sorted (no row or half-read: what the
--- sweep queues; unsupported rows are left alone, the sweep is not for bad files), files = n, done = n, bad = n,
--- series = { [name] = books with a finished row in it } }: the series counts are what Bookshelf's Series shelf
--- can show.
function M.scan(dir, rows, isBook, listDir, attr)
    local s = { unread = {}, files = 0, done = 0, bad = 0, series = {} }
    local stack = { (dir:gsub("/+$", "")) }
    while #stack > 0 do
        local d = table.remove(stack)
        local ok, iter, state, init = pcall(listDir, d)
        if ok and iter then
            for name in iter, state, init do
                if name ~= "." and name ~= ".." and name:sub(1, 1) ~= "." then
                    local fp = d .. "/" .. name
                    local mode = attr(fp)
                    if mode == "directory" then
                        if not name:match("%.sdr$") then stack[#stack + 1] = fp end
                    elseif mode == "file" and isBook(fp) then
                        s.files = s.files + 1
                        local row = rows[fp]
                        local st = M.rowState(row, false)
                        if st == "missing" or st == "cut" then
                            s.unread[#s.unread + 1] = fp
                        elseif st == "bad" then
                            s.bad = s.bad + 1
                        else
                            s.done = s.done + 1
                            local name_s = type(row.series) == "string" and row.series:match("^%s*(.-)%s*$") or ""
                            if name_s ~= "" then s.series[name_s] = (s.series[name_s] or 0) + 1 end
                        end
                    end
                end
            end
        end
    end
    table.sort(s.unread)
    return s
end

--- Books under dir that KOReader can open and BIM has no finished row for (see scan).
function M.unread(dir, rows, isBook, listDir, attr)
    return M.scan(dir, rows, isBook, listDir, attr).unread
end

--- The library check line the server reads (~/.hermes/scripts/verta_library_watch.py compares the series counts
--- with the books it serves): "CrossPlay LIBRARY: F book file(s) in the books folder, D read, U unread, B
--- unreadable; series: Name=n|Name=n" (names sorted; '|' and '=' in a name become '/' and '-').
function M.censusLine(s)
    local names = {}
    for name in pairs(s.series) do names[#names + 1] = name end
    table.sort(names)
    local parts = {}
    for _i, name in ipairs(names) do
        parts[#parts + 1] = name:gsub("|", "/"):gsub("=", "-") .. "=" .. s.series[name]
    end
    return string.format("CrossPlay LIBRARY: %d book file(s) in the books folder, %d read, %d unread, %d unreadable;"
        .. " series: %s", s.files, s.done, #s.unread, s.bad, table.concat(parts, "|"))
end

--- Logs the library check (after every re-read run, and once a start when nothing needed reading). scanned: a
--- scan already made this moment (the start sweep's), else one is made now. Returns the scan, or nil without a
--- books folder or BIM.
function M.census(env, scanned)
    local s = scanned
    if not s then
        if not (env.books_dir and env.allRows) then return nil end
        local rows = env.allRows()
        if not rows then return nil end
        s = M.scan(env.books_dir, rows, env.isBook, env.listDir, env.attr)
    end
    env.log(M.censusLine(s))
    return s
end

-- Runtime state: one runner at a time per KOReader process.
M._running = false
M._timer = nil

function M.idle()
    return not M._running
end

local function load(settings)
    local t = settings:readSetting(M.KEY)
    return type(t) == "table" and t or {}
end

local function store(settings, ledger)
    if next(ledger) == nil then
        settings:delSetting(M.KEY)
    else
        settings:saveSetting(M.KEY, ledger)
    end
    -- Flushed now: the restart that follows an update must find the ledger.
    pcall(settings.flush, settings)
end

--- Queues paths (replaced or new books) and starts working the ledger.
function M.add(env, paths)
    local ledger = load(env.settings)
    local n = M.merge(ledger, paths)
    if n > 0 then store(env.settings, ledger) end
    M.run(env)
    return n
end

--- Queues books under env.books_dir that have no finished row (once a start), then works the ledger.
function M.sweep(env)
    local rows = env.allRows and env.allRows() or nil
    if not rows then return M.run(env) end
    local scanned = M.scan(env.books_dir, rows, env.isBook, env.listDir, env.attr)
    local found = scanned.unread
    if #found > 0 then
        env.log(string.format("CrossPlay REINDEX: %d book(s) in the books folder were never read into the library;"
            .. " queued", #found))
        M.add(env, found)
    elseif not M.run(env) then
        -- Nothing to read: the check now (a run logs its own when it ends).
        pcall(M.census, env, scanned)
    end
    return #found
end

local function schedule(env, s, fn)
    M._timer = fn
    env.ui:scheduleIn(s, fn)
end

--- Works the ledger: waits while anything is extracting, drops half-read rows, starts one background read for
--- every path still without a finished row, and when that read ends (or is killed) looks again. Calls
--- env.onRound(paths) after each read so Bookshelf can take the new rows, and env.log for the log lines.
--- env: settings, ui (scheduleIn), bim (getBookInfo, deleteBookInfo, extractInBackground,
--- isExtractingInBackground), exists(fp), log(msg), onRound(paths), now() (seconds).
function M.run(env)
    if M._running then return false end
    local ledger = load(env.settings)
    if next(ledger) == nil then return false end
    M._running = true
    local t_start = env.now()
    local rounds = 0
    -- Every path this run has seen (books added mid-run join it), and those that left unread (bad, given up, gone).
    local seen, lost = {}, {}
    local function count(t)
        local n = 0
        for _k in pairs(t) do n = n + 1 end
        return n
    end

    local step
    local function finish(msg)
        M._running = false
        M._timer = nil
        if msg then env.log(msg) end
        -- What the library holds now, for the server's check (needs the books folder; skipped without it).
        pcall(M.census, env)
    end
    local function waitThen(fn)
        local waited = env.now()
        local function poll()
            M._timer = nil
            if env.reap then pcall(env.reap) end
            local ok, busy = pcall(env.bim.isExtractingInBackground, env.bim)
            if ok and busy and env.now() - waited < M.MAX_WAIT_S then
                return schedule(env, M.POLL_S, poll)
            end
            fn()
        end
        poll()
    end
    step = function()
        ledger = load(env.settings)
        for fp in pairs(ledger) do seen[fp] = true end
        local p = M.plan(ledger, function(fp)
            local ok, row = pcall(env.bim.getBookInfo, env.bim, fp, false)
            return ok and row or nil
        end, env.exists)
        for _i, list in ipairs({ p.bad, p.given_up, p.gone }) do
            for _j, fp in ipairs(list) do lost[fp] = true end
        end
        -- Finished, gone or bad paths leave the ledger.
        local keep = {}
        for _i, fp in ipairs(p.todo) do keep[fp] = ledger[fp] end
        for fp in pairs(M.covers) do
            if keep[fp] == nil then M.covers[fp] = nil end
        end
        for _i, fp in ipairs(p.given_up) do
            env.log("CrossPlay REINDEX: gave up on " .. fp .. " (no finished read after "
                .. M.MAX_TRIES .. " tries)")
        end
        if #p.todo == 0 then
            store(env.settings, keep)
            if rounds > 0 then pcall(env.onRound, {}) end
            local n_seen, n_lost = count(seen), count(lost)
            return finish(string.format("CrossPlay REINDEX: %d of %d book(s) read into the library in %d pass(es),"
                .. " %d s%s", n_seen - n_lost, n_seen, rounds, env.now() - t_start,
                n_lost > 0 and string.format(" (%d unreadable or gone)", n_lost) or ""))
        end
        for _i, fp in ipairs(p.drop) do pcall(env.bim.deleteBookInfo, env.bim, fp) end
        local files = {}
        for _i, fp in ipairs(p.todo) do
            keep[fp] = (tonumber(keep[fp]) or 0) + 1
            files[#files + 1] = { filepath = fp, cover_specs = M.covers[fp] }
        end
        store(env.settings, keep)
        rounds = rounds + 1
        env.log(string.format("CrossPlay REINDEX: pass %d, reading %d book(s)%s", rounds, #files,
            #p.drop > 0 and string.format(" (%d cut short before)", #p.drop) or ""))
        local ok, started = pcall(env.bim.extractInBackground, env.bim, files)
        if not ok or started == false then
            return finish("CrossPlay REINDEX: could not start a background read (" .. tostring(started)
                .. "); kept for the next start")
        end
        -- Give the subprocess a moment to show up, then wait until nothing extracts and look again.
        schedule(env, 0.5, function()
            M._timer = nil
            waitThen(function()
                pcall(env.onRound, p.todo)
                step()
            end)
        end)
    end
    -- Never start while another read runs: starting one kills it (BIM keeps one job).
    waitThen(step)
    return true
end

--- Stops a pending look (tests, and a second plugin instance taking over).
function M.cancel(env)
    if M._timer and env and env.ui and env.ui.unschedule then env.ui:unschedule(M._timer) end
    M._timer = nil
    M._running = false
end

return M
