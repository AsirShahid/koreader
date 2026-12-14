--[[--
Automatic Progress sync without "Connecting to Wi-Fi…" (PocketBook).

On PB635, offline pulls wait for a genuine NetworkConnected and pushes are queued. Explicit actions
ask first. No netagent, retry timer or scan, even with 0.3.21's quiet_sync disabled.
The background connection path below remains for other PocketBooks only.

KOReader's Progress sync, with auto sync on (CrossPlay setup turns it on, with wifi_enable_action = turn_on),
pulls the latest position when a book opens and when the reader wakes, and pushes it when the reader goes to
sleep. When Wi-Fi is off it first switches Wi-Fi on through NetworkMgr:beforeWifiAction, which shows
"Connecting to Wi-Fi…" and, on PocketBook, calls inkview's NetConnect: a blocking call, so the reader froze
behind the box for up to about 7 s (device log, Dec 11: "Time To Connect [6734]"). PocketBook drops Wi-Fi in
sleep, so this happened after any sleep, and only then: the "sometimes" Asir reported on Dec 12.

Here those automatic calls never take the foreground path. For a call that would have to switch Wi-Fi on
(ensure_networking, not interactive, not online):
  * a pull (book opened, reader woke): Wi-Fi is brought up in the background with the firmware's own
    commands (`netagent wifi on`, `netagent connect`: what NetConnect runs, per the device log), and
    one cancellable check announces NetworkConnected when it is up. Progress sync then sends anything
    queued and pulls (its own NetworkConnected handler), and CrossPlay's background jobs run as on any connect.
  * a push (going to sleep): the position is queued (KOSyncQueue, as the fork already does when a book is
    closed offline) and goes up on the next connection.
Calls made by hand (Push / Pull in the menu: interactive) keep KOReader's own path and its box. While
Wi-Fi is up, KOReader's sync runs unchanged (no box: it is already connected).

A background attempt that does not connect gives up quietly after GIVE_UP_S and is not retried for
RETRY_AFTER_S (no known network in range, e.g. on campus). Each attempt writes one "CrossPlay WIFI quiet"
line to the log.
]]

local logger = require("logger")
local Caps = require("crossplay_device")

local Quiet = {
    NETAGENT = "/usr/bin/netagent",
    GIVE_UP_S = 45,
    POLL_S = 1,             -- only while a background connection is pending
    RETRY_AFTER_S = 30 * 60,
    KEEPALIVE_S = 30,       -- as KOReader's keepWifiAlive (inkview NetMgrPing every 30 s)
    connecting_since = nil,
    failed_at = nil,
    force = nil,            -- tests: install off PocketBook
}

--- What to do with one Progress sync call.
-- @treturn string "original" (KOReader's own path), "queue" (push later) or "connect" (pull once connected)
function Quiet.decide(kind, ensure_networking, interactive, online)
    if not ensure_networking or interactive or online then return "original" end
    return kind == "push" and "queue" or "connect"
end

--- Whether a new background attempt may start now.
function Quiet.mayConnect(now)
    if Quiet.connecting_since and now - Quiet.connecting_since < Quiet.GIVE_UP_S + 5 then return false, "already connecting" end
    if Quiet.failed_at and now - Quiet.failed_at < Quiet.RETRY_AFTER_S then return false, "last attempt failed" end
    return true
end

--- The shell line that brings Wi-Fi up without waiting for it.
function Quiet.command(netagent)
    netagent = netagent or Quiet.NETAGENT
    return string.format("( %s wifi on; %s connect ) >/dev/null 2>&1 &", netagent, netagent)
end

--- The shell line that switches the hardware Wi-Fi radio back off after an unconnected scan or sleep.
function Quiet.offCommand(netagent)
    netagent = netagent or Quiet.NETAGENT
    return string.format("%s wifi off >/dev/null 2>&1 &", netagent)
end

-- KOReader side ------------------------------------------------------------------------------------------

local function deps()
    return {
        NetworkMgr = require("ui/network/manager"),
        manual_only = Caps.has("manual_wifi_only"),
        UIManager = require("ui/uimanager"),
        lfs = require("libs/libkoreader-lfs"),
        run = os.execute,
        now = os.time,
        announce = function(mgr)
            -- PocketBook uses inkview, not a wpa_supplicant lease. Mirror the
            -- successful Wi-Fi restore without touching manual callback state.
            mgr.wifi_was_on = true
            G_reader_settings:makeTrue("wifi_was_on")
            require("ui/uimanager"):broadcastEvent(require("ui/event"):new("NetworkConnected"))
        end,
    }
end
Quiet.deps = deps

local function keepAlive()
    local d = Quiet.deps()
    d.UIManager:unschedule(keepAlive)
    if not d.NetworkMgr:isWifiOn() then return end
    local ok, inkview = pcall(require, "ffi/inkview")
    if ok and inkview and inkview.NetMgrPing then pcall(inkview.NetMgrPing) end
    d.UIManager:scheduleIn(Quiet.KEEPALIVE_S, keepAlive)
end
Quiet.keepAlive = keepAlive

--- Powers the Wi-Fi radio off when a background connect gave up (e.g. on campus) or was interrupted by sleep.
-- On PocketBook NetworkMgr:isWifiOn() checks NET_CONNECTED, not radio power, so an unconnected `netagent wifi on`
-- would otherwise leave the radio powered on and scanning for the whole session.
function Quiet.powerOffRadio(why)
    local d = Quiet.deps()
    d.UIManager:unschedule(keepAlive)
    if d.NetworkMgr and d.NetworkMgr.isWifiOn and d.NetworkMgr:isWifiOn() then return false end
    if d.lfs.attributes(Quiet.NETAGENT, "mode") == "file" then
        d.run(Quiet.offCommand())
    end
    local ok, inkview = pcall(require, "ffi/inkview")
    if ok and inkview and inkview.WiFiPower then pcall(inkview.WiFiPower, 0) end
    logger.info("CrossPlay WIFI quiet: radio powered off (" .. tostring(why) .. ")")
    return true
end

local function cancelPoll()
    if Quiet.poll then Quiet.deps().UIManager:unschedule(Quiet.poll) end
    Quiet.poll, Quiet.connecting_since = nil, nil
end

function Quiet.onSuspend()
    if not Quiet.connecting_since then return false end
    cancelPoll()
    Quiet.powerOffRadio("sleep during connect")
    return true
end

--- Brings Wi-Fi up in the background. `why` goes in the log.
function Quiet.connect(why)
    local d = Quiet.deps()
    if d.manual_only then return false end
    local now = d.now()
    local may, reason = Quiet.mayConnect(now)
    if not may then
        logger.dbg("CrossPlay WIFI quiet: not now (" .. reason .. ") for " .. tostring(why))
        return false
    end
    if d.lfs.attributes(Quiet.NETAGENT, "mode") ~= "file" then
        logger.info("CrossPlay WIFI quiet: no " .. Quiet.NETAGENT .. "; " .. tostring(why) .. " waits for Wi-Fi")
        return false
    end
    local mgr = d.NetworkMgr
    if mgr.pending_connection or mgr.pending_connectivity_check then return false end
    cancelPoll()
    Quiet.connecting_since = now
    logger.info("CrossPlay WIFI quiet: connecting in the background for " .. tostring(why))
    d.run(Quiet.command())
    -- KOReader's shared connectivityCheck broadcasts before its callback and
    -- unscheduling it would also cancel a manual connection. Own only this timer.
    -- Compare closures, not timestamps: two wakes can be in the same second.
    local function poll()
        if Quiet.poll ~= poll then return end
        if mgr.pending_connection or mgr.pending_connectivity_check then
            cancelPoll() -- a manual connection took over; leave its radio alone
            return
        end
        local elapsed = d.now() - now
        mgr:queryNetworkState()
        if mgr.is_connected then
            cancelPoll()
            Quiet.failed_at = nil
            logger.info(string.format("CrossPlay WIFI quiet: connected after %d s", elapsed))
            keepAlive()
            d.announce(mgr)
        elseif elapsed >= Quiet.GIVE_UP_S or elapsed < 0 then
            cancelPoll()
            Quiet.failed_at = d.now()
            logger.info(string.format("CrossPlay WIFI quiet: not connected after %d s; sync waits for Wi-Fi", elapsed))
            Quiet.powerOffRadio("not connected")
        else
            d.UIManager:scheduleIn(Quiet.POLL_S, poll)
        end
    end
    Quiet.poll = poll
    d.UIManager:scheduleIn(Quiet.POLL_S, poll)
    return true
end

--- Queues a position the way KOSync:_onCloseDocument does offline.
function Quiet.queue(kosync)
    local doc_digest = kosync:getDocumentDigest()
    if not doc_digest then return false end
    local Device = require("device")
    require("KOSyncQueue"):push({
        document = doc_digest,
        metadata = kosync.getMetadata and kosync:getMetadata() or nil,
        progress = kosync:getLastProgress(),
        percentage = kosync:getLastPercent(),
        device = kosync.settings.kosync_hostname or Device.model,
        device_id = kosync.device_id,
    })
    logger.info("CrossPlay WIFI quiet: offline at sleep, position queued for the next connection")
    return true
end

--- A pulled reading position moves the page back only when it really is further back (item 75).
-- Progress sync calls the server's place newer when its TIME is later than this reader's last page turn, and
-- CrossPlay's setup takes newer places without asking. BookBridge, the audiobook mirror behind the sync
-- server, answers a pull with the place it last got, re-stamped with the time of the request and as a
-- chapter-level locator ("#_doc_fragment_10_ ch6"). So a reader that had read on (or had not yet sent its
-- last pages) went back to that chapter's start without a question (Asir, Dec 14: "the page it opened to was
-- behind the page I actually stopped at last night", "going back by a page or maybe 2"; device log Dec 13
-- 22:48 to 22:49, page 80 to 79). Before Progress sync decides, the place is compared with this one:
--   * within one page of here: already here, nothing moves (no question);
--   * further back: not newer, whatever its time, so Progress sync's own rule for an older place applies
--     (CrossPlay sets it to ask);
--   * further on: unchanged, so an X4 or audiobook handoff still turns the page by itself.
-- A pull by hand (Pull progress now) still goes wherever it is told, past one page.
function Quiet.placeCheck(body, kosync)
    if type(body) ~= "table" or type(body.percentage) ~= "number" then return nil end
    if not kosync then
        local RUI = package.loaded["apps/reader/readerui"]
        kosync = RUI and RUI.instance and RUI.instance.kosync
    end
    local doc = kosync and kosync.ui and kosync.ui.document
    if not (doc and kosync.getLastPercent) then return nil end
    local Math = require("optmath")
    local remote, here = Math.roundPercent(body.percentage), kosync:getLastPercent()
    local pages = tonumber(doc.getPageCount and doc:getPageCount()) or 0
    local page = pages > 0 and 1 / pages or 0
    local who = tostring(body.device or "?")
    if math.abs(remote - here) <= page then
        if remote ~= here then
            body.percentage = here -- Progress sync's own "already synchronized"
            logger.info(string.format("CrossPlay SYNC pull: %.2f%% from %s is within a page of here (%.2f%%); page kept",
                remote * 100, who, here * 100))
        end
        return "here"
    end
    if remote < here then
        if body.timestamp ~= nil then
            body.timestamp = nil -- decided by place: an older place, so Progress sync asks before going there
        end
        logger.info(string.format("CrossPlay SYNC pull: %.2f%% from %s is behind your %.2f%%; not newer, it asks first",
            remote * 100, who, here * 100))
        return "behind"
    end
    logger.info(string.format("CrossPlay SYNC pull: %.2f%% from %s is further on than your %.2f%%; Progress sync takes it",
        remote * 100, who, here * 100))
    return "ahead"
end

--- Puts placeCheck in front of every pull answer (once). The original call is kept in Quiet.transport.
function Quiet.guardPulls(Client)
    Client = Client or (package.loaded["KOSyncClient"] or require("KOSyncClient"))
    if type(Client) ~= "table" or Client._crossplay_place then return false end
    Client._crossplay_place = true
    Quiet.transport = Client.get_progress
    Client.get_progress = function(client, username, password, document, callback)
        local cb = callback
        if type(callback) == "function" then
            cb = function(ok, body)
                if ok then
                    local okc, err = pcall(Quiet.placeCheck, body)
                    if not okc then logger.warn("CrossPlay SYNC pull: place check failed:", err) end
                end
                return callback(ok, body)
            end
        end
        return Quiet.transport(client, username, password, document, cb)
    end
    return true
end

--- Wraps one Progress sync instance. Returns true when installed.
function Quiet.install(kosync, Device)
    if not kosync or kosync._crossplay_quiet then return false end
    if not (Quiet.force or (Device ~= nil and Caps.has("quiet_sync", Device))) then return false end
    local manual_only = Device ~= nil and Caps.has("manual_wifi_only", Device)
    kosync._crossplay_quiet = true
    local okg, errg = pcall(Quiet.guardPulls)
    if not okg then logger.warn("CrossPlay SYNC pull: place check not installed:", errg) end
    local orig_get, orig_update = kosync.getProgress, kosync.updateProgress
    kosync.getProgress = function(self, ensure_networking, interactive, ...)
        local NetworkMgr = Quiet.deps().NetworkMgr
        if manual_only and ensure_networking then
            if interactive then
                return require("crossplay_nativewifi").runManual(function() orig_get(self, false, true) end, "progress sync pull")
            end
            if not NetworkMgr:isOnline() then return end -- KOSync pulls on NetworkConnected
            -- The library can connect before KOSync (a reader-only plugin) exists. In that case
            -- an online book open is our first chance to send the positions saved offline.
            if self.settings.username and self.settings.userkey and require("KOSyncQueue"):count() > 0 then
                return self:drainQueue(function()
                    if self.ui == require("apps/reader/readerui").instance and NetworkMgr:isOnline() then
                        orig_get(self, false, false)
                    end
                end)
            end
            return orig_get(self, false, false, ...)
        end
        local what = Quiet.decide("pull", ensure_networking, interactive, ensure_networking and not interactive and NetworkMgr:isOnline())
        if what == "original" then return orig_get(self, ensure_networking, interactive, ...) end
        Quiet.connect("Progress sync (pull)")
    end
    kosync.updateProgress = function(self, ensure_networking, interactive, on_suspend, ...)
        local NetworkMgr = Quiet.deps().NetworkMgr
        if manual_only and ensure_networking then
            if interactive then
                return require("crossplay_nativewifi").runManual(function() orig_update(self, false, true, on_suspend) end, "progress sync push")
            end
            if not NetworkMgr:isOnline() then
                if self.settings.username and self.settings.userkey then Quiet.queue(self) end
                return
            end
            return orig_update(self, false, false, on_suspend, ...)
        end
        local what = Quiet.decide("push", ensure_networking, interactive, ensure_networking and not interactive and NetworkMgr:isOnline())
        if what == "original" then return orig_update(self, ensure_networking, interactive, on_suspend, ...) end
        pcall(Quiet.queue, self)
    end
    return true
end

return Quiet
