-- Every book of a series that Sync Books replaces comes back in its Bookshelf series stack, even when the read that
-- follows is cut short (Bookshelf starting its own extraction kills it) or KOReader restarts before it ends (the
-- restart after an update came 24-30 s after a sync on Dec 17 and 18). Dec 18 on the Verta: Discworld showed 23 of
-- 41 books and Percy Jackson lacked #1 and #3 after the server rewrote those EPUBs; the server's tags were whole.
-- Six KOReader starts, driven by tools/crossplay/booksync/run_series_e2e.sh:
--   SERIES_PHASE=a  file browser home (no book on screen), CrossPlay's books folder = the test library
--   SERIES_PHASE=b  every v1 book read (as a library scan does); the "Test Saga" stack has all N
--   SERIES_PHASE=c  all N swapped to v2 as Sync does, CrossPlay:invalidateUpdatedBooks, the read killed 0.3 s in;
--                   within the same session every book is read again and the stack has all N
--   SERIES_PHASE=d  all N swapped to v3, the read killed 0.3 s in and KOReader quits at once (restart)
--   SERIES_PHASE=e  after that restart, the stack has all N with the v3 text
--   SERIES_PHASE=f  rows of 5 books deleted with nothing queued (what 0.5.4-0.5.6 left on the Verta), quit;
--   SERIES_PHASE=g  after a restart the start sweep reads them and the stack has all N
local UIManager = require("ui/uimanager")
local InfoMessage = require("ui/widget/infomessage")
local FM = require("apps/filemanager/filemanager")
local phase = os.getenv("SERIES_PHASE") or "a"
local dir = os.getenv("SAGA_DIR")
local vdir = os.getenv("SAGA_VERSIONS")
local N = tonumber(os.getenv("SAGA_N") or "24")
local SERIES = "Test Saga"
local failed = 0
local function check(name, ok, extra)
    if not ok then failed = failed + 1 end
    io.stderr:write(string.format("CHECK %-74s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
end
local function clearNotices()
    for i = #UIManager._window_stack, 1, -1 do
        local e = UIManager._window_stack[i]
        if e and getmetatable(e.widget) == InfoMessage then UIManager:close(e.widget) end
    end
end
local function finish()
    io.stderr:write(failed == 0 and ("BOOKSYNC SERIES " .. phase .. " PASS\n")
        or string.format("BOOKSYNC SERIES %s FAIL %d\n", phase, failed))
    UIManager:quit()
end
local function guarded(fn)
    return function()
        local ok, err = pcall(fn)
        if not ok then check("phase " .. phase .. " ran without error", false, tostring(err)); finish() end
    end
end
local function waitFor(cond, timeout_s, done)
    local t0 = os.time()
    local function poll()
        local ok, v = pcall(cond)
        if ok and v then return done(true) end
        if os.time() - t0 >= timeout_s then return done(false) end
        UIManager:scheduleIn(1, guarded(poll))
    end
    poll()
end
local BIM = require("bookinfomanager")
-- Bookshelf is loaded but not the home screen here, so its modules are not on the path until it shows: add them,
-- to read the Series shelf the way it builds it.
package.path = os.getenv("KO_HOME") .. "/plugins/bookshelf.koplugin/?.lua;" .. package.path
local function path(i) return string.format("%s/Saga Book %02d/Saga Book %02d - Saga Author.epub", dir, i, i) end
local function row(fp)
    local ok, info = pcall(function() return BIM:getBookInfo(fp, false) end)
    return ok and info or nil
end
local function readRows(version)
    -- Books whose row is finished and carries this version's text (v1 has none).
    local n = 0
    for i = 1, N do
        local r = row(path(i))
        if r and (tonumber(r.in_progress) or 0) == 0 and not r.unsupported and r.series
                and r.series:find(SERIES, 1, true) == 1
                and (version == "v1" or (r.description or ""):find(version, 1, true)) then
            n = n + 1
        end
    end
    return n
end
-- What the user sees: the members of the series stack in Bookshelf's Series shelf.
local function stackSize()
    local ok, Repo = pcall(require, "lib/bookshelf_book_repository")
    if not (ok and type(Repo) == "table") then return -1 end
    local groups = Repo.getSeriesGroups(1000, 0)
    for _, g in ipairs(groups or {}) do
        if g.series_name == SERIES then return #(g.books or {}) end
    end
    return 0
end
local function swap(version)
    local replaced = {}
    for i = 1, N do
        local fp = path(i)
        local src = assert(io.open(string.format("%s/%s/%02d.epub", vdir, version, i), "rb"))
        local data = src:read("*a")
        src:close()
        local out = assert(io.open(fp .. ".part", "wb"))
        out:write(data)
        out:close()
        assert(os.rename(fp .. ".part", fp))
        replaced[#replaced + 1] = fp
    end
    return replaced
end
local function ledgerSize()
    local t = G_reader_settings:readSetting("crossplay_reindex_pending")
    local n = 0
    for _k in pairs(type(t) == "table" and t or {}) do n = n + 1 end
    return n
end

if phase == "a" then
    UIManager:scheduleIn(2, guarded(function()
        clearNotices()
        -- The file browser at the books folder shows only the author's folder, so no book is on screen and
        -- nothing but CrossPlay reads them: on the Verta most of the 155 replaced books were off screen too.
        -- (With Bookshelf as home and 24 books, the shelf shows and reads every one itself.)
        G_reader_settings:saveSetting("start_with", "filemanager")
        local cp = FM.instance.crossplay
        cp.settings.books_dir = dir:gsub("/[^/]+$", "")
        cp.settings.last_sync = os.time()     -- Sync Books has run on this reader (the start sweep needs it)
        cp:save()
        G_reader_settings:flush()
        check("home is the file browser; CrossPlay's books folder is the test library",
            G_reader_settings:readSetting("start_with") == "filemanager"
            and (G_reader_settings:readSetting("crossplay") or {}).books_dir == cp.settings.books_dir,
            tostring(cp.settings.books_dir))
        finish()
    end))
elseif phase == "b" then
    UIManager:scheduleIn(3, guarded(function()
        clearNotices()
        for i = 1, N do BIM:extractBookInfo(path(i)) end
        local Repo = require("lib/bookshelf_book_repository")
        Repo.reloadLightMeta()
        check("v1: every book read", readRows("v1") == N, readRows("v1") .. " of " .. N)
        check("v1: the Test Saga stack has every book", stackSize() == N, "stack " .. stackSize())
        finish()
    end))
elseif phase == "c" then
    UIManager:scheduleIn(10, guarded(function()
        clearNotices()
        local replaced = swap("v2")
        FM.instance.crossplay:invalidateUpdatedBooks(replaced, 0)
        UIManager:scheduleIn(0.3, guarded(function()
            -- What Bookshelf starting its own extraction (or KOReader's exit) does to a running read.
            BIM:terminateBackgroundJobs()
            local left = N - readRows("v2")
            check("v2: the cut-short read left books unread (the case under test)", left > 0, left .. " unread")
            waitFor(function() return readRows("v2") == N and stackSize() == N end, 90, function(held)
                check("v2: within 90 s every book is read again, without a restart", readRows("v2") == N,
                    readRows("v2") .. " of " .. N)
                check("v2: the Test Saga stack has every book again", stackSize() == N, "stack " .. stackSize())
                finish()
            end)
        end))
    end))
elseif phase == "d" then
    UIManager:scheduleIn(10, guarded(function()
        clearNotices()
        local replaced = swap("v3")
        FM.instance.crossplay:invalidateUpdatedBooks(replaced, 0)
        UIManager:scheduleIn(0.3, guarded(function()
            BIM:terminateBackgroundJobs()
            local left = N - readRows("v3")
            check("v3: the read was cut short and KOReader quits now (restart)", left > 0, left .. " unread")
            G_reader_settings:flush()
            finish()
        end))
    end))
elseif phase == "e" then
    UIManager:scheduleIn(3, guarded(function()
        clearNotices()
        waitFor(function() return readRows("v3") == N and stackSize() == N end, 90, function()
            check("after the restart every v3 book is read within 90 s", readRows("v3") == N,
                readRows("v3") .. " of " .. N)
            check("after the restart the Test Saga stack has every book", stackSize() == N, "stack " .. stackSize())
            waitFor(function() return ledgerSize() == 0 end, 10, function()
                check("nothing is left queued", ledgerSize() == 0, ledgerSize() .. " queued")
                finish()
            end)
        end)
    end))
elseif phase == "f" then
    UIManager:scheduleIn(10, guarded(function()
        clearNotices()
        -- Wait out the start sweep (nothing to do), then leave 5 books without a row and nothing queued.
        waitFor(function() return require("crossplay_reindex").idle() and not BIM:isExtractingInBackground() end, 20,
            function()
                for i = 3, 23, 5 do BIM:deleteBookInfo(path(i)) end
                G_reader_settings:delSetting("crossplay_reindex_pending")
                G_reader_settings:flush()
                check("5 books left without a row, nothing queued", readRows("v3") == N - 5 and ledgerSize() == 0,
                    readRows("v3") .. " read, " .. ledgerSize() .. " queued")
                finish()
            end)
    end))
else
    UIManager:scheduleIn(3, guarded(function()
        clearNotices()
        waitFor(function() return readRows("v3") == N and stackSize() == N end, 90, function()
            check("after a restart the start sweep read the 5 unread books", readRows("v3") == N,
                readRows("v3") .. " of " .. N)
            check("the Test Saga stack has every book", stackSize() == N, "stack " .. stackSize())
            -- The library check line the server reads, from KOReader's real book info rows.
            waitFor(function() return require("crossplay_reindex").idle() end, 10, function()
                local env = FM.instance.crossplay:reindexEnv()
                local got
                env.log = function(m) got = m end
                require("crossplay_reindex").census(env)
                local want = string.format("CrossPlay LIBRARY: %d book file(s) in the books folder, %d read, 0 unread,"
                    .. " 0 unreadable; series: %s=%d", N, N, SERIES, N)
                check("the library check line counts every book in its series", got == want, tostring(got))
                finish()
            end)
        end)
    end))
end
