--[[--
Sync & update now (CrossPlay 0.4 as "Sync everything now"; the name says what it also does since Dec 19, when Asir
asked: "name should maybe be changed to indicate it's an update too?").

On the Verta, Wi-Fi only comes on when asked for, so each sync used to be its own trip: Sync books now, Refresh news,
Bring in reading time from the X4, AMBOSS: sync plan & highlights, Send device log now, each with its own Wi-Fi
question. This runs them all from one tap (Settings > CrossPlay, Bookshelf's start menu, or Hold Home through the
Dispatcher action crossplay_sync_all), with ONE Wi-Fi question (NativeWifi.runManual) and ONE Wi-Fi hold
(WifiSaver.hold("sync_all")) for the whole run, one stage after the other, behind the download meter:

  0. the update question comes first (SyncAll.updateFirst; Asir, Dec 19: "I don't like how when I do a sync
               everything ... the button to confirm he install is at the end. Because it leads to me having to
               wait for the books to come before confirming the update"). GitHub is asked for a newer CrossPlay
               release before anything else. When there is one, the install question is on screen within seconds
               of Wi-Fi coming up; Install downloads the release at once, and the stages below then run with
               nothing left to answer. It is put in place by stage 8, after them, so KOReader restarts once, at
               the end. No answer in a minute (the reader was put down): the question goes away, the sync runs,
               and stage 8 asks again as it always did, so an unanswered question never holds the books back.

  1. progress  the open book's position is queued, then every queued position goes up (KOSyncQueue), then the
               open book's newer position, if any, comes down (KOSync's own pull, with its own prompt setting);
  2. books     /inbox/manifest, new and changed books (BookSync, sha256), KOReader's caches dropped for them;
  3. amboss    AMBOSS action_queue.json and return_queue.json up, plan_cache.json refreshed (Store.syncWithServer);
  3b. school   the answers to the practice sites' questions both ways, then exams that changed (School's sync.lua);
  4. stats     reading time both ways: the X4's sessions into statistics.sqlite3, this reader's own rows up to
               crosspoint-sync (X4Stats.sync);
  5. news      feeds that are due, only when turned on in the profile (off by default: it is the slow one);
  6. dictionary the general English dictionary, once, when the reader has none (crossplay_dict.lua; 22 MB, so it
               comes after the quick stages and before the log, which then carries its lines);
  7. log       the new part of crash.log (PUT /inbox/log);
  8. update    what step 0 found: a release accepted there is put in place and KOReader restarts at once; one
               that was not answered there is asked about now; a check that failed there (the network was not
               ready yet) is made again. No update: the summary says the version is the newest; an update the
               reader declines is named in the summary. The restart leaves no time for the summary, so it is
               kept in the settings and shown when KOReader is back (SyncAll.afterRestart), with a line that
               says which version is running now. The log goes up a second time then, in the background: stage 7
               sent it before the release was in place, so the new version's first start was not in it.

A stage that fails or is stopped does not stop the ones after it. The stages report into one closing summary instead
of a box each. When this action is what turned Wi-Fi on, the summary offers to turn it off right away
(WifiSaver.off("sync complete")) instead of leaving the radio on until the Wi-Fi saver's idle checks see a quiet
minute. From the tap to the end, Wi-Fi's own jobs on connecting (Sync Books, X4 reading time, the log, AMBOSS)
wait (SyncAll.busy), so nothing runs twice.

Only one run at a time: a second tap while the Wi-Fi question of the first is still open used to start a second
run next to the first as soon as Wi-Fi was up (the Verta's log, Dec 18 22:29: two runs side by side, each
breaking the other's book downloads, "Synced 0 of 4 books"). SyncAll.run now refuses to start while one is going.

Which stages run is the profile, settings.sync_all (Settings > CrossPlay > Sync & update includes).
]]

local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template
local UIManager = require("ui/uimanager")

local SyncAll = {
    KEY = "sync_all",          -- the WifiSaver hold
    PENDING_S = 120,           -- from the tap to the start: the Wi-Fi question may be up, Wi-Fi coming on
    PROGRESS_WAIT_S = 30,      -- the longest wait for the server's answers to the queued positions
    ASK_S = 60,                -- the install question at the start waits this long, then the sync goes on without it
    CARRY_S = 600,             -- a summary kept over the update's restart is shown when KOReader is back this soon
    CARRY_SHOW_S = 3,          -- ... this long after the start, once the home screen is up
    LOG_WAIT_S = 20,           -- Turn Wi-Fi off waits this long at most for a log that is going up
    running = false,
    pending_until = nil,
    last = nil,                -- { lines = { {id, label, state, text} }, wifi_by_us, seconds }
}

SyncAll.DEFAULTS = { progress = true, books = true, amboss = true, school = true, stats = true, news = false, dictionary = true,
    log = true, update = true }

SyncAll.STAGES = {
    { id = "progress", label = _("Reading progress") },
    { id = "books", label = _("Books") },
    { id = "amboss", label = _("AMBOSS") },
    { id = "school", label = _("School") },
    { id = "stats", label = _("Reading time") },
    { id = "news", label = _("News") },
    { id = "dictionary", label = _("Dictionary") },
    { id = "log", label = _("Device log") },
    { id = "update", label = _("CrossPlay updates") },
}

--- The stages to run: the defaults, with the user's own choices over them.
function SyncAll.profile(settings)
    local own = type(settings and settings.sync_all) == "table" and settings.sync_all or {}
    local p = {}
    for k, v in pairs(SyncAll.DEFAULTS) do
        if own[k] == nil then p[k] = v else p[k] = own[k] == true end
    end
    return p
end

--- True from the tap to the end of the run: Wi-Fi's own jobs on connecting wait.
function SyncAll.busy()
    return SyncAll.running or (SyncAll.pending_until ~= nil and os.time() < SyncAll.pending_until)
end

--- For a job Wi-Fi scheduled at `t` (os.time()): true while a run is going on or when one started since `t`. That
-- run did the job, so it is skipped, not run a second time right after (a connection a few seconds before the
-- tap: its X4 import, due 5 s later, came just after the run ended; release gates, Dec 14).
function SyncAll.ranSince(t)
    return SyncAll.busy() or (SyncAll.started_at ~= nil and t ~= nil and SyncAll.started_at >= t)
end

--- Inside the run's coroutine: start(done) begins something that calls done(...) later (KOSync's requests answer
-- on a later tick). Returns done's arguments packed, or nil and why after timeout_s.
function SyncAll.await(start, timeout_s)
    local co = coroutine.running()
    local st = { done = false }
    local timer
    local function finish(...)
        if st.done then return end
        st.done = true
        st.res = table.pack(...)
        if timer then UIManager:unschedule(timer) end
        if st.waiting then UIManager:nextTick(function() coroutine.resume(co) end) end
    end
    local ok, err = pcall(start, finish)
    if not ok then return nil, tostring(err) end
    if not st.done then
        if not co then return nil, "not inside the run" end
        timer = function()
            if st.done then return end
            st.done, st.timed_out = true, true
            coroutine.resume(co)
        end
        UIManager:scheduleIn(timeout_s, timer)
        st.waiting = true
        coroutine.yield()
    end
    if st.timed_out then return nil, T(_("no answer in %1 s"), timeout_s) end
    return st.res
end

-- 1. Progress ----------------------------------------------------------------------------------------------

local function kosyncSettings(cp)
    local ks = cp.ui and cp.ui.kosync
    if ks and ks.settings then return ks.settings end
    local DataStorage = require("datastorage")
    local ok, s = pcall(function()
        return require("luasettings"):open(DataStorage:getSettingsDir() .. "/kosync.lua"):readSetting("settings")
    end)
    return ok and s or {}
end

--- KOSync's API description, next to its client (the plugin is reader-only: in the library it is not loaded).
local function kosyncSpec()
    local found = package.searchpath and package.searchpath("KOSyncClient", package.path)
    return found and (found:match("^(.*)/[^/]+$") .. "/api.json") or "plugins/kosync.koplugin/api.json"
end

--- The queue with KOSync's own client, where there is no KOSync instance (the library).
local function drainWithout(settings, done)
    local KOSyncClient = require("KOSyncClient")
    local client = KOSyncClient:new{ custom_url = settings.custom_server, service_spec = kosyncSpec() }
    require("KOSyncQueue"):drain(function(item, callback)
        client:update_progress(settings.username, settings.userkey, item.document, item.metadata, item.progress,
            item.percentage, item.device, item.device_id, callback)
    end, done)
end

function SyncAll.stageProgress(cp)
    local ks = cp.ui and cp.ui.kosync
    local settings = kosyncSettings(cp)
    if not (settings.username and settings.userkey) then
        return "skipped", _("Progress sync is not logged in.")
    end
    local Queue = require("KOSyncQueue")
    local in_book = cp.ui and cp.ui.document and ks
    if in_book then
        local digest = ks:getDocumentDigest()
        if digest then
            Queue:push({
                document = digest,
                metadata = ks.getMetadata and ks:getMetadata() or nil,
                progress = ks:getLastProgress(),
                percentage = ks:getLastPercent(),
                device = settings.kosync_hostname or require("device").model,
                device_id = ks.device_id,
            })
        end
    end
    local queued = Queue:count()
    local sent = 0
    if queued > 0 then
        local res, err = SyncAll.await(function(done)
            -- KOSync's own Wi-Fi handler may be sending the queue already: wait for it instead.
            if Queue._draining then
                local function poll()
                    if Queue._draining then UIManager:scheduleIn(0.5, poll) else done(nil) end
                end
                poll()
            elseif ks then
                ks:drainQueue(done)
            else
                drainWithout(settings, done)
            end
        end, SyncAll.PROGRESS_WAIT_S)
        if not res then
            return "failed", T(_("%1 position(s) not sent: %2"), queued, err)
        end
        sent = queued - Queue:count()
    end
    local left = Queue:count()
    local pulled = ""
    if in_book then
        -- KOSync's own pull: a newer position from another reader is taken as Progress sync is set to (ask or not).
        ks.pull_timestamp = 0
        local ok = pcall(ks.getProgress, ks, false, false)
        pulled = ok and (" " .. _("Checked for a newer position.")) or ""
    end
    if left > 0 then
        return "failed", T(_("%1 of %2 positions sent; the rest go next time."), sent, queued) .. pulled
    end
    if queued == 0 then return "ok", _("Nothing to send.") .. pulled end
    return "ok", (sent == 1 and _("1 position sent.") or T(_("%1 positions sent."), sent)) .. pulled
end

-- 2. Books -------------------------------------------------------------------------------------------------

function SyncAll.stageBooks(cp, ctx)
    local Bg = require("crossplay_bg")
    if Bg.running("books") or Bg.running("books-check") then
        return "skipped", _("Already syncing in the background.")
    end
    local report = {}
    cp:syncBooksWrapped(ctx.creds, false, report)
    if #report == 0 then return "skipped", _("Stopped.") end
    local text = table.concat(report, " "):gsub("\n+", " ")
    return report.failed and "failed" or "ok", text
end

-- 3. AMBOSS ------------------------------------------------------------------------------------------------

function SyncAll.stageAmboss(cp)
    local disabled = G_reader_settings:readSetting("plugins_disabled") or {}
    if disabled.amboss then return "off", _("The AMBOSS plugin is turned off.") end
    local ok, Store = pcall(require, "amboss_store")
    if not ok or type(Store) ~= "table" or not Store.syncWithServer then return "off", _("AMBOSS is not installed.") end
    local creds, why = Store.getCredentials(cp.ui)
    if not creds then return "skipped", tostring(why) end
    local MeterUI = require("crossplay_meterui")
    local completed, _c, res = MeterUI.run(function() return Store.syncWithServer(creds) end, {
        title = _("AMBOSS"), detail = _("Sending highlights and answers, getting the plan"),
    })
    if not completed then return "skipped", _("Stopped.") end
    pcall(function() require("amboss_bookshelf").notifyChanged(cp.ui) end)
    if not res then return "failed", _("no answer") end
    local returns, actions = tonumber(res.sent_returns) or 0, tonumber(res.sent_actions) or 0
    local sent = {}
    if returns > 0 then sent[#sent + 1] = T(_("highlights and answers from %1 book(s)"), returns) end
    if actions > 0 then sent[#sent + 1] = T(_("%1 request(s)"), actions) end
    local text = #sent > 0 and T(_("Sent %1."), table.concat(sent, _(" and "))) or _("Nothing to send.")
    if not res.plan_updated then
        -- The plan was not reached: the stage is not finished, whatever went up (which stays sent). Until 0.5.11
        -- one return sent made this line read as done, with "Plan unchanged (not reached)." at its end, and on
        -- Dec 22 the shelf of the day before was taken for the server's (item 148).
        local why = tostring(res.err or _("no answer"))
        local tries = tonumber(res.plan_tries) or 1
        local plan_text = tries > 1 and T(_("The lecture plan did not come (%1; tried twice)."), why)
            or T(_("The lecture plan did not come (%1)."), why)
        local at = tonumber(res.plan_shown_at)
        local at_text = (at and at > 0) and SyncAll.planDay(at) or nil
        plan_text = plan_text .. " " .. (at_text and T(_("The AMBOSS shelf still shows the plan of %1."), at_text)
            or _("The AMBOSS shelf has no plan yet."))
        return "failed", (#sent > 0 and (text .. " ") or "") .. plan_text,
            string.format("%d return(s), %d action(s) sent; plan not reached in %d tr%s (%s); shelf shows the plan of %s",
                returns, actions, tries, tries == 1 and "y" or "ies", why, at_text or "none")
    end
    text = text .. " " .. _("Plan updated.")
    local removed, kept = tonumber(res.removed_withdrawn) or 0, tonumber(res.kept_withdrawn) or 0
    if removed > 0 then text = text .. " " .. T(_.ngettext("Removed %1 withdrawn copy.", "Removed %1 withdrawn copies.", removed), removed) end
    if kept > 0 then text = text .. " " .. T(_.ngettext("Kept %1 withdrawn copy (opened here, or not the same file).", "Kept %1 withdrawn copies (opened here, or not the same file).", kept), kept) end
    return "ok", text, string.format("%d return(s), %d action(s) sent; plan updated; withdrawn removed %d, kept %d",
        returns, actions, removed, kept)
end

--- The day a plan was made, as the summary names it: "Dec 21".
function SyncAll.planDay(at)
    return os.date("%b ", at) .. tostring(tonumber(os.date("%d", at)))
end

-- 3b. School ------------------------------------------------------------------------------------------------

--- Answers to the practice sites' questions both ways, then the exams that changed or whose day is near.
function SyncAll.stageSchool(cp)
    local disabled = G_reader_settings:readSetting("plugins_disabled") or {}
    if disabled.shelf then return "off", _("The Games and Apps plugin is turned off.") end
    local ok, Sync = pcall(require, "shelf/items/school/sync")
    if not ok or type(Sync) ~= "table" then return "off", _("School is not installed.") end
    local creds, why = Sync.creds(cp.ui)
    if not creds then return "skipped", tostring(why) end
    local request = Sync.request()
    local completed, _c, res = require("crossplay_meterui").run(function() return Sync.run(creds, request) end, {
        title = _("School"), detail = _("Answers, exams and their pictures"),
    })
    -- Stopped or not: packs that came are on the disk.
    require("shelf/items/school/data").forget()
    if not completed then return "skipped", _("Stopped.") end
    if not res then return "failed", _("no answer") end
    local sum = Sync.apply(res)
    pcall(function() require("amboss_bookshelf").notifyChanged(cp.ui) end)
    local t = {}
    if sum.sent > 0 then t[#t + 1] = T(_("%1 answer(s) sent"), sum.sent) end
    if sum.came > 0 then t[#t + 1] = T(_("%1 came from the site"), sum.came) end
    if sum.packs > 0 then t[#t + 1] = T(_("%1 exam(s) updated"), sum.packs) end
    local text = #t > 0 and (table.concat(t, ", ") .. ".") or _("Up to date.")
    if res.err then return "failed", (#t > 0 and (text .. " ") or "") .. T(_("Not everything came: %1"), res.err) end
    return "ok", text
end

-- 4. Reading time ------------------------------------------------------------------------------------------

SyncAll.BG_WAIT_S = 60 -- a background X4 import already running: wait for it, then both ways here

function SyncAll.stageStats(cp, ctx)
    local Bg = require("crossplay_bg")
    if Bg.running("x4stats") then
        -- Wi-Fi's own import (from before the tap) is the way in; the way up is only here, so wait for it.
        SyncAll.await(function(done)
            local function poll()
                if Bg.running("x4stats") then UIManager:scheduleIn(0.5, poll) else done() end
            end
            poll()
        end, SyncAll.BG_WAIT_S)
        if Bg.running("x4stats") then return "skipped", _("Still bringing in the X4's reading time in the background.") end
    end
    local DataStorage = require("datastorage")
    local X4Stats = require("crossplay_x4stats")
    local Meter = require("crossplay_meter")
    local MeterUI = require("crossplay_meterui")
    -- The open book's pages since the last page turn written first, as on a sleep, so they go up too.
    local stats = cp.ui and cp.ui.statistics
    if stats and stats.insertDB then pcall(stats.insertDB, stats) end
    local school = package.loaded["shelf/items/school/stats"]
    if school then school.flush() end
    local stats_settings = G_reader_settings:readSetting("statistics") or {}
    -- Once: the reading since Dec 20 goes up again. What the Verta sent from Dec 22 to 26 went to the server that stood
    -- in for the main one and did not come back with it, so the Libra's calendar has those five days empty (Asir,
    -- Dec 30). The server keeps a page it already has as it is.
    local again = (tonumber(cp.settings.x4_push_again_rev) or 0) < 1
    if again and cp.settings.x4_push_cursor then
        cp.settings.x4_push_cursor = math.min(cp.settings.x4_push_cursor, 1797656400) -- 2026-12-19 00:00 EST
    end
    local opts = {
        db = DataStorage:getSettingsDir() .. "/statistics.sqlite3",
        cache = require("crossplay_tmp").dir(),
        max_sec = tonumber(stats_settings.max_sec) or X4Stats.MAX_SEC,
        books_dir = cp.settings.books_dir,
        info_db = DataStorage:getSettingsDir() .. "/bookinfo_cache.sqlite3",
        push = true,
        push_after = cp.settings.x4_push_cursor,
        timezone = cp.settings.stats_timezone or "America/New_York",
    }
    local completed, _c, res = MeterUI.run(function() return X4Stats.sync(ctx.creds, opts) end, {
        title = _("Reading time"), detail = _("The X4's sessions in, this reader's reading up"),
    })
    if not completed then return "skipped", _("Stopped.") end
    res = res or { ok = false, err = _("no answer") }
    local h = res.history
    if type(h) == "table" and cp.applyHistory then cp:applyHistory(h) end
    local line = X4Stats.summary(res)
    Meter.log("CrossPlay STATS X4 " .. line)
    cp.settings.x4_stats_last = os.time()
    cp.settings.x4_stats_result = line
    if res.ok then
        cp.settings.x4_stats_waiting = #(res.waiting or {})
        cp.settings.x4_stats_books = res.local_books
    end
    local up = X4Stats.pushSummary(res.push)
    if up then Meter.log("CrossPlay STATS UP " .. up) end
    if res.push and res.push.ok then
        cp.settings.x4_push_cursor = res.push.cursor
        cp.settings.x4_push_again_rev = 1
    end
    cp:save()
    local detail = line .. (up and ("; " .. up) or "")
    if not res.ok then return "failed", T(_("The X4's time could not be fetched: %1"), tostring(res.err)), detail end
    local down = (res.imported or 0) > 0
        and T(_("%1 X4 session(s) added (%2 min)."), res.imported, math.floor((res.seconds or 0) / 60 + 0.5))
        or _("No new X4 sessions.")
    if type(h) == "table" and (h.rows or 0) > 0 then
        down = down .. " " .. T(_("%1 min read on your other reader added."), math.floor((h.seconds or 0) / 60 + 0.5))
    end
    local p = res.push
    if p and not p.ok then return "failed", down .. " " .. T(_("Sending this reader's time failed: %1"), tostring(p.err)), detail end
    local upt = (p and (p.rows or 0) > 0) and T(_("This reader's time sent for %1 book(s)."), p.books or 0)
        or _("Nothing new to send.")
    if p and #(p.refused or {}) > 0 then upt = upt .. " " .. T(_("Refused for %1 book(s); see the log."), #p.refused) end
    return "ok", down .. " " .. upt, detail
end

-- 5. News --------------------------------------------------------------------------------------------------

function SyncAll.stageNews(cp, ctx)
    if not (cp.ui and cp.ui.newsdownloader) then return "off", _("News downloader is turned off.") end
    local Bg = require("crossplay_bg")
    if Bg.running("news") then return "skipped", _("Already updating in the background.") end
    local News = require("crossplay_news")
    local report = {}
    ctx.CP.news_running = true
    local ok, err = pcall(News.runWrapped, cp, "due", false, { report = report })
    ctx.CP.news_running = false
    if not ok then return "failed", tostring(err) end
    return "ok", (table.concat(report, " "):gsub("\n+", " "))
end

-- 6. Dictionary --------------------------------------------------------------------------------------------

--- The general English dictionary, only while the reader has none (and never again after it was fetched once).
function SyncAll.stageDictionary(cp)
    return require("crossplay_dict").stage(cp)
end

-- 7. Log ---------------------------------------------------------------------------------------------------

function SyncAll.stageLog(cp)
    if not cp.settings.send_log then return "off", _("Sending the device log is turned off.") end
    local Bg = require("crossplay_bg")
    if Bg.running("log") then return "skipped", _("Already sending in the background.") end
    local report = {}
    local recorded = cp:uploadLogWrapped(false, report)
    if #report > 0 then return "skipped", table.concat(report, " ") end
    if not recorded then return "skipped", _("Stopped.") end
    local r = tostring(cp.settings.log_result or "")
    if r:find("^failed") then return "failed", r end
    if r:find("^sent 0 KB in 0 part") then return "ok", _("Nothing new."), r end
    return "ok", (r:gsub("^sent", _("Sent"))) .. ".", r
end

-- 8. CrossPlay updates ------------------------------------------------------------------------------------

--- One GitHub lookup. Returns a table with one of:
--   line = { state, text }   nothing to install: this is the newest release, or the check was stopped
--   failed = text            the check could not be made (it is made again by the stage at the end)
--   rel, ota_meta            a newer release, and the KOReader core that comes with it, if any
local function updateLookup(cp)
    local Updater = require("crossplay_updater")
    local VERSION = require("crossplay_version")
    local MeterUI = require("crossplay_meterui")
    local DataStorage = require("datastorage")
    local completed, _c, rel = MeterUI.run(function()
        return Updater.latest()
    end, { title = _("CrossPlay updates"), detail = _("Checking GitHub for a newer release") })
    if not completed then return { line = { "skipped", _("Stopped.") } } end
    if not (rel and rel.ok) then
        return { failed = T(_("Could not check for updates: %1"), rel and rel.err or "?") }
    end
    cp.settings.last_update_check = os.time()
    cp:save()
    if not Updater.newer(rel.version, VERSION) then
        return { line = { "ok", T(_("CrossPlay %1 is the newest release."), VERSION) } }
    end
    local ota_meta
    if rel.ota_url then
        local ok_o, meta = pcall(require("crossplay_net").getJSON, rel.ota_url, nil, "UPDATE")
        if ok_o and type(meta) == "table" and meta.version and meta.sha256 and meta.url then
            local cur_rev = ""
            local rfh = io.open(DataStorage:getFullDataDir() .. "/git-rev", "r")
            if rfh then cur_rev = (rfh:read("*l") or ""):gsub("%s+$", ""); rfh:close() end
            if meta.version ~= cur_rev and Updater.otaFits(meta, cur_rev ~= "" and cur_rev or nil) then ota_meta = meta end
        end
    end
    return { rel = rel, ota_meta = ota_meta }
end

--- The install question. `first`: asked before the sync, so it says when the release goes in.
local function offerText(up, first)
    local VERSION = require("crossplay_version")
    local ota_note = up.ota_meta and ("\n" .. T(_("Also includes KOReader core %1."), up.ota_meta.version)) or ""
    local ask = first and _("Install it at the end of this sync? KOReader then restarts by itself.") or _("Install it?")
    return T(_("CrossPlay %1 is available (you have %2).\n\n%3%4\n\n%5"), up.rel.version, VERSION, up.rel.notes or "",
        ota_note, ask)
end

--- Downloads the release into the staging folder. Returns its result, or nil and the stage line that says why not.
local function updateFetch(cp, up)
    local Updater = require("crossplay_updater")
    local MeterUI = require("crossplay_meterui")
    local DataStorage = require("datastorage")
    local plugins_dir = cp:pluginsDir()
    local rel, ota_meta = up.rel, up.ota_meta
    local done, _c2, res = MeterUI.run(function()
        local r = Updater.fetch(rel, plugins_dir)
        if r and r.ok and ota_meta then
            local ok_s, s_err = Updater.stageKoreaderOta(ota_meta, DataStorage:getDataDir() .. "/ota")
            if not ok_s then logger.warn("CrossPlay OTA stage skipped:", s_err) end
        end
        return r
    end, { title = _("CrossPlay updates"), detail = T(_("Downloading CrossPlay %1"), rel.version),
        total = tonumber(rel.bytes) })
    if not done then return nil, { "skipped", _("Stopped.") } end
    if not (res and res.ok) then
        return nil, { "failed", T(_("The update failed: %1"), res and res.err or "?") }
    end
    return res
end

--- The install question with a time limit, inside the run's coroutine. Returns true (Install), false (Not now, or
-- a tap outside the box), or nil when nobody answered within timeout_s: the box is taken down again.
function SyncAll.askInstall(text, timeout_s)
    local box
    local res = SyncAll.await(function(done)
        box = require("ui/widget/confirmbox"):new{
            text = text,
            ok_text = _("Install"),
            cancel_text = _("Not now"),
            ok_callback = function() done(true) end,
            cancel_callback = function() done(false) end,
        }
        UIManager:show(box)
    end, timeout_s)
    if not res then
        if box then UIManager:close(box) end
        return nil
    end
    return res[1] == true
end

--- Before the first stage: is there a newer release, and does the reader want it? (the module comment, step 0).
-- Returns what the stage at the end goes by: updateLookup's table, with
--   accepted = true and staged = the downloaded release, when Install was tapped (staged is missing when the
--              download failed: the stage tries once more);
--   line     when it was declined, or the download was stopped;
--   unanswered = true when the question timed out.
function SyncAll.updateFirst(cp, ctx)
    local up = updateLookup(cp)
    if not up.rel then return up end
    local go = SyncAll.askInstall(offerText(up, true), SyncAll.ASK_S)
    if go == nil then
        up.unanswered = true
    elseif go == false then
        up.line = { "ok", T(_("CrossPlay %1 is available; not installed."), up.rel.version) }
    else
        up.accepted = true
        local res, line = updateFetch(cp, up)
        if res then
            up.staged = res
        elseif line[1] == "skipped" then
            up.line = line
        else
            up.fetch_failed = line[2]
        end
    end
    return up
end

--- What updateFirst came to, for the log.
function SyncAll.describeFirst(up)
    if type(up) ~= "table" then return "not made" end
    if up.failed then return "check failed, made again at the end (" .. tostring(up.failed) .. ")" end
    if up.unanswered then return up.rel.version .. " available; no answer, asked again at the end" end
    if up.staged then return up.rel.version .. " accepted and downloaded; installed at the end" end
    if up.accepted and not up.line then return up.rel.version .. " accepted; download failed, tried again at the end" end
    return tostring(up.line and up.line[2] or "?")
end

--- The last stage: finishes what updateFirst began (the module comment, stage 8). Installing restarts KOReader on
-- the spot, so the run stops there; its summary is shown after the restart. A release found on USB storage is
-- offered here too. Without updateFirst (the stage run by itself) it checks, asks and installs in one go.
function SyncAll.stageUpdate(cp, ctx)
    local Updater = require("crossplay_updater")
    local VERSION = require("crossplay_version")
    local Trapper = require("ui/trapper")
    local plugins_dir = cp:pluginsDir()
    local up = ctx.update
    local usb_zip = not (up and up.accepted) and not ctx.usb_declined and Updater.findLocalZip(plugins_dir) or nil
    if usb_zip then
        local res = Updater.unpackZip(usb_zip, plugins_dir, false)
        if not (res and res.ok) then
            return "failed", T(_("Found an update on USB storage, but could not unpack it: %1"), res and res.err or "?")
        end
        local zver = res.version or _("unknown")
        local go = Trapper:confirm(T(_("CrossPlay %1 found on USB storage (%2; you have %3).\n\nInstall it offline?"),
            zver, usb_zip, VERSION), _("Not now"), _("Install"))
        if not go then
            require("ffi/util").purgeDir(plugins_dir .. "/.crossplay-staging")
            return "ok", T(_("CrossPlay %1 is on USB storage; not installed."), zver)
        end
        if not cp:finishPluginInstall(plugins_dir, res, zver) then
            return "failed", T(_("CrossPlay %1 could not be put in place."), zver)
        end
        ctx.restarting, ctx.installed = true, zver
        os.remove(usb_zip)
        return "ok", T(_("CrossPlay %1 installed; restarting KOReader."), zver)
    end
    -- Not checked at the start, or the check failed there (Wi-Fi was only just up): now.
    if not up or up.failed then
        up = updateLookup(cp)
        if up.failed then return "failed", up.failed end
    end
    if up.line then return up.line[1], up.line[2] end
    if not up.accepted then
        local go = Trapper:confirm(offerText(up, false), _("Not now"), _("Install"))
        if not go then
            return "ok", T(_("CrossPlay %1 is available; not installed."), up.rel.version)
        end
    end
    local res = up.staged
    if not res then
        local line
        res, line = updateFetch(cp, up)
        if not res then return line[1], line[2] end
    end
    if not cp:finishPluginInstall(plugins_dir, res, up.rel.version) then
        return "failed", T(_("CrossPlay %1 could not be put in place."), up.rel.version)
    end
    ctx.restarting, ctx.installed = true, up.rel.version
    return "ok", T(_("CrossPlay %1 installed; restarting KOReader."), up.rel.version)
end

SyncAll.RUN = {
    progress = SyncAll.stageProgress, books = SyncAll.stageBooks, amboss = SyncAll.stageAmboss,
    school = SyncAll.stageSchool,
    stats = SyncAll.stageStats, news = SyncAll.stageNews, dictionary = SyncAll.stageDictionary, log = SyncAll.stageLog,
    update = SyncAll.stageUpdate,
}

-- The run --------------------------------------------------------------------------------------------------

function SyncAll.summaryText(last)
    local problems = 0
    local out = {}
    for _i, l in ipairs(last.lines) do
        if l.state == "failed" then problems = problems + 1 end
        local head = l.label
        if l.state == "failed" then head = head .. " " .. _("(failed)")
        elseif l.state == "skipped" then head = head .. " " .. _("(skipped)") end
        out[#out + 1] = head .. ": " .. (l.text ~= "" and l.text or _("done."))
    end
    local title = problems == 0 and T(_("Sync & update: done in %1 s."), last.seconds)
        or T(_("Sync & update: %1 problem(s), %2 s."), problems, last.seconds)
    return title .. "\n\n" .. table.concat(out, "\n"), problems
end

function SyncAll.showSummary(last)
    local text, problems = SyncAll.summaryText(last)
    if last.wifi_by_us then
        UIManager:show(require("ui/widget/confirmbox"):new{
            text = text .. "\n\n" .. _("Wi-Fi was turned on for this sync."),
            ok_text = _("Turn Wi-Fi off"),
            cancel_text = _("Keep Wi-Fi on"),
            ok_callback = function() SyncAll.wifiOff("sync complete") end,
        })
    else
        -- (after the update's restart nobody may be looking: it stays until it is tapped away)
        UIManager:show(require("ui/widget/infomessage"):new{ text = text,
            timeout = (problems == 0 and not last.keep) and 8 or nil })
    end
end

--- The summary's Turn Wi-Fi off: at once, or as soon as a log that is going up in the background is through
-- (after the update's restart, SyncAll.logAfterRestart), at most LOG_WAIT_S later.
function SyncAll.wifiOff(why)
    local Bg = require("crossplay_bg")
    local WifiSaver = require("crossplay_wifisaver")
    if not Bg.running("log") then return WifiSaver.off(why) end
    local t0 = os.time()
    logger.info("CrossPlay SYNCALL: Wi-Fi goes off when the device log is through")
    local function wait()
        if Bg.running("log") and os.time() - t0 < SyncAll.LOG_WAIT_S then return UIManager:scheduleIn(0.5, wait) end
        WifiSaver.off(why)
    end
    UIManager:scheduleIn(0.5, wait)
    return false
end

--- Back after the update's restart: the log goes up again, in the background, while Wi-Fi is still on from the
-- run. Stage 7 sent it before the release was put in place, so this start, the first of the new version, was not
-- in it; until now that only went up when the library's own timer (20 s after a start) still found the network,
-- which the summary's Turn Wi-Fi off, tapped sooner, took away. Returns what it did, for the log.
function SyncAll.logAfterRestart(cp)
    if not cp.settings.send_log or not SyncAll.profile(cp.settings).log then return "off" end
    if require("crossplay_bg").running("log") then return "already going up" end
    if not require("ui/network/manager"):isOnline() then return "no network; it goes up with the next sync" end
    local started, why = cp:uploadLogBackground()
    return started and "going up" or ("not sent: " .. tostring(why))
end

--- A run that ended in the update's restart: its summary, kept in the settings for the start that follows.
function SyncAll.carry(cp, last, version)
    local lines = {}
    for i, l in ipairs(last.lines or {}) do
        lines[i] = { id = l.id, label = tostring(l.label), state = l.state, text = tostring(l.text or "") }
    end
    cp.settings.sync_all_carry = { at = os.time(), seconds = last.seconds, wifi_by_us = last.wifi_by_us and true or false,
        version = version, lines = lines }
    cp:save()
    pcall(function() G_reader_settings:flush() end)
end

--- Once a start: shows the summary a run left behind when it restarted KOReader for an update, with a line that
-- says which version is running now. opts.restart_pending: this start is about to restart again (the core fixes
-- of the update, crossplay_core.lua), so it is left for the start after that. Returns true when one will be shown.
function SyncAll.afterRestart(cp, opts)
    local carry = cp.settings.sync_all_carry
    if type(carry) ~= "table" then return false end
    if type(opts) == "table" and opts.restart_pending then return false end
    cp.settings.sync_all_carry = nil
    cp:save()
    local age = os.time() - (tonumber(carry.at) or 0)
    if type(carry.lines) ~= "table" or age < 0 or age > SyncAll.CARRY_S then
        logger.info("CrossPlay SYNCALL: a summary from before a restart is too old to show (" .. tostring(age) .. " s)")
        return false
    end
    local Updater = require("crossplay_updater")
    local VERSION = require("crossplay_version")
    local wanted = carry.version and tostring(carry.version) or nil
    for _i, l in ipairs(carry.lines) do
        if l.id == "update" then
            if wanted and Updater.newer(wanted, VERSION) then
                l.state = "failed"
                l.text = T(_("CrossPlay %1 did not go in: this is still %2."), wanted, VERSION)
            else
                l.state = "ok"
                l.text = T(_("CrossPlay %1 is installed."), VERSION)
            end
        end
    end
    logger.info(string.format("CrossPlay SYNCALL: back after the update's restart (%d s); CrossPlay %s; showing the run's summary",
        age, VERSION))
    UIManager:scheduleIn(SyncAll.CARRY_SHOW_S, function()
        local okl, what = pcall(SyncAll.logAfterRestart, cp)
        logger.info("CrossPlay SYNCALL: the device log, with this start in it: " .. tostring(okl and what or ("failed: " .. tostring(what))))
        local wifi = carry.wifi_by_us and require("ui/network/manager"):isWifiOn() and true or false
        SyncAll.last = { lines = carry.lines, wifi_by_us = wifi, seconds = tonumber(carry.seconds) or 0, keep = true }
        SyncAll.showSummary(SyncAll.last)
    end)
    return true
end

--- Runs the stages; call where the network is up (NativeWifi.runManual's callback). CP is the CrossPlay class,
-- whose syncing / news_running flags keep the single actions from starting meanwhile.
function SyncAll.run(cp, CP, creds, wifi_off_before, after, opts)
    local MeterUI = require("crossplay_meterui")
    local WifiSaver = require("crossplay_wifisaver")
    local NetworkMgr = require("ui/network/manager")
    local Trapper = require("ui/trapper")
    if SyncAll.running then
        -- (a second tap while the first one's Wi-Fi question was open: the run it started is the run)
        logger.info("CrossPlay SYNCALL: a run is going on; not started a second time")
        return false
    end
    -- Wi-Fi was off at the first of two such taps: this run is what it was turned on for.
    if SyncAll.pending_wifi_off and os.time() < SyncAll.pending_wifi_off then wifi_off_before = true end
    SyncAll.pending_until, SyncAll.pending_wifi_off = nil, nil
    SyncAll.running = true
    SyncAll.started_at = os.time()
    CP.syncing = true
    WifiSaver.hold(SyncAll.KEY)
    local started = os.time()
    local ctx = { creds = creds, profile = SyncAll.profile(cp.settings), CP = CP,
        usb_declined = type(opts) == "table" and opts.usb_declined or nil }
    local lines = {}
    logger.info("CrossPlay SYNCALL: start; Wi-Fi " .. (wifi_off_before and "turned on for it" or "was already on"))
    MeterUI.wrap(function()
        local ok_all, err_all = pcall(function()
            -- The update question first, so nothing is left to answer once the books start coming.
            if ctx.profile.update then
                local t0 = os.time()
                local ok, up = pcall(SyncAll.updateFirst, cp, ctx)
                if ok then
                    ctx.update = up
                else
                    logger.warn("CrossPlay SYNCALL update first: failed, the stage at the end does it all:", up)
                    pcall(Trapper.reset, Trapper)
                end
                logger.info(string.format("CrossPlay SYNCALL update first: %s (%d s)", SyncAll.describeFirst(ctx.update),
                    os.time() - t0))
            end
            for _i, st in ipairs(SyncAll.STAGES) do
                local state, text
                if not ctx.profile[st.id] then
                    state, text = "off", _("Not included (Sync & update includes).")
                else
                    local t0 = os.time()
                    local ok, s, t, detail = pcall(SyncAll.RUN[st.id], cp, ctx)
                    if ok then
                        state, text = s or "ok", t or ""
                    else
                        state, text = "failed", tostring(s)
                        pcall(Trapper.reset, Trapper)
                    end
                    logger.info(string.format("CrossPlay SYNCALL %s: %s in %d s: %s", st.id, state, os.time() - t0,
                        ok and detail or text))
                end
                lines[#lines + 1] = { id = st.id, label = st.label, state = state, text = text }
                if ctx.restarting then break end
            end
        end)
        if not ok_all then logger.err("CrossPlay SYNCALL: stopped:", err_all) end
        WifiSaver.release(SyncAll.KEY)
        CP.syncing = false
        local wifi_by_us = (wifi_off_before and NetworkMgr:isWifiOn()) and true or false
        SyncAll.last = { lines = lines, wifi_by_us = wifi_by_us, seconds = os.time() - started }
        SyncAll.running = false
        cp.settings.sync_all_last = os.time()
        cp:save()
        logger.info(string.format("CrossPlay SYNCALL: done in %d s%s", SyncAll.last.seconds,
            ctx.restarting and "; restarting for the update, the summary is shown after it"
            or (wifi_by_us and "; offering to turn Wi-Fi off" or "")))
        if ctx.restarting then
            SyncAll.carry(cp, SyncAll.last, ctx.installed)
        else
            SyncAll.showSummary(SyncAll.last)
        end
        if after then pcall(after) end
    end)
    return true
end

--- The campus USB route: a crossplay-plugins.zip on the Verta drive is offered before the Wi-Fi question, as the
-- old Check for CrossPlay updates row did, so it installs with no network at all (eduroam refuses the Verta).
-- Install restarts KOReader and no sync runs; Not now (or a tap outside) clears the staging folder and continues
-- with go({ usb_declined = true }), so the update stage does not offer the same zip again. A zip that cannot be
-- unpacked is reported and the sync continues. Returns true when it took over the tap.
function SyncAll.offerUsbFirst(cp, go)
    local Updater = require("crossplay_updater")
    local plugins_dir = cp:pluginsDir()
    local usb_zip = Updater.findLocalZip(plugins_dir)
    if not usb_zip then return false end
    local InfoMessage = require("ui/widget/infomessage")
    local res = Updater.unpackZip(usb_zip, plugins_dir, false)
    if not (res and res.ok) then
        logger.warn("CrossPlay SYNCALL: USB update could not be unpacked: " .. tostring(res and res.err))
        UIManager:show(InfoMessage:new{
            text = T(_("Found an update on USB storage, but could not unpack it: %1"), res and res.err or "?"),
            timeout = 4,
        })
        go({ usb_declined = true })
        return true
    end
    local zver = res.version or _("unknown")
    logger.info("CrossPlay SYNCALL: USB update " .. tostring(zver) .. " offered before Wi-Fi")
    UIManager:show(require("ui/widget/confirmbox"):new{
        text = T(_("CrossPlay %1 found on USB storage (%2; you have %3).\n\nInstall it offline?"),
            zver, usb_zip, require("crossplay_version")),
        ok_text = _("Install"),
        cancel_text = _("Not now"),
        ok_callback = function()
            if cp:finishPluginInstall(plugins_dir, res, zver) then os.remove(usb_zip) end
        end,
        cancel_callback = function()
            require("ffi/util").purgeDir(plugins_dir .. "/.crossplay-staging")
            go({ usb_declined = true })
        end,
    })
    return true
end

--- The tap (menu row, start-menu row, Hold Home): one Wi-Fi question, then the run.
function SyncAll.start(cp, CP, after)
    local InfoMessage = require("ui/widget/infomessage")
    if SyncAll.running then
        UIManager:show(InfoMessage:new{ text = _("Sync & update is already running."), timeout = 2 })
        return
    end
    if CP.syncing or CP.news_running then
        UIManager:show(InfoMessage:new{ text = _("A sync or refresh is already running. Try again when it ends."), timeout = 3 })
        return
    end
    local NetworkMgr = require("ui/network/manager")
    local function go(opts)
        local creds, err = cp:getCredentials()
        if not creds then
            UIManager:show(InfoMessage:new{ text = err })
            return
        end
        local wifi_off_before = not NetworkMgr:isWifiOn()
        if wifi_off_before then SyncAll.pending_wifi_off = os.time() + SyncAll.PENDING_S end
        SyncAll.pending_until = os.time() + SyncAll.PENDING_S
        logger.info("CrossPlay SYNCALL: tap; Wi-Fi " .. (wifi_off_before and "off" or "on"))
        require("crossplay_nativewifi").runManual(function()
            SyncAll.run(cp, CP, creds, wifi_off_before, after, opts)
        end, "sync everything")
    end
    if SyncAll.profile(cp.settings).update and SyncAll.offerUsbFirst(cp, go) then return end
    go()
end

return SyncAll
