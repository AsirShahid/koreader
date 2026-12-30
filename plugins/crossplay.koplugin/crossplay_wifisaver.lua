--[[--
Wi-Fi off when it is not needed (PocketBook).

On PocketBook, KOReader leaves Wi-Fi to the firmware ("the host system does things properly",
NetworkListener:onSuspend acts only where KOReader manages Wi-Fi itself). Up to KOReader 463 its own keep-alive
(pocketbook/device.lua keepWifiAlive: inkview NetMgrPing every 30 s) reset the firmware's Wi-Fi power-off
timer for as long as Wi-Fi was on. So once anything connected (Progress sync at a book open, wake or sleep,
CrossPlay's jobs), Wi-Fi stayed on, through sleep too. Device log, Dec 11 ET: 20 keep-alive pings during a
10-minute sleep (22:06:31 -> 22:16:29). KOReader's own "Disable Wi-Fi connection when inactive" is not offered
on PocketBook (no getNetworkInterfaceName).
Since upstream's #16589 (Dec 24, in nightly 464) the keep-alive pings only while packets move (more than 2 in 30 s),
and the firmware switches an idle connection off itself, 60 to 90 s after the last ping. The saver stays: the few
packets of a busy network are enough for a ping, and the firmware does nothing about sleep.
The other half, keepUp: a CrossPlay job can be quiet for longer than the firmware waits (a Wikipedia part being
checked on the card), so while one runs CrossPlay pings itself, whether the idle checks are on or not.

Here:
  * sleep (the Suspend event; on PocketBook it also comes when KOReader goes to the background): Wi-Fi off,
    after the other Suspend handlers have run (Progress sync pushes first, or queues);
  * awake: every CHECK_S the bytes this reader sent on the Wi-Fi interface are read (/proc/net/dev); after
    IDLE_CHECKS quiet windows in a row (under IDLE_TX_BYTES each), with no CrossPlay job running, Wi-Fi off.
    Real use (a sync, a download, browsing) sends far more than the firmware's pings;
  * switched off by someone else (the firmware's own timer, or by hand): no longer counted as on, and the radio is
    powered down, unless a job is running: then the firmware may still reconnect, and the checks go on.
"Off" is KOReader's disableWifi (NetworkDisconnecting, so Progress sync pushes, then NetDisconnect) and then the
radio's power (inkview WiFiPower(0), the counterpart of the WiFiPower(1) KOReader uses to switch it on).
]]

local logger = require("logger")
local Caps = require("crossplay_device")

local WifiSaver = {
    CHECK_S = 30,
    IDLE_CHECKS = 2,            -- two quiet half-minutes after syncs/downloads finish
    IDLE_TX_BYTES = 4 * 1024,   -- per window; pings and DHCP stay far below, a sync or upload far above
    IDLE_RX_BYTES = 64 * 1024,  -- per window; campus LAN chatter stays below, any real download far above
    on_since = nil,             -- when Wi-Fi came up, while it is counted as on
    by_koreader = nil,          -- KOReader said it is switching Wi-Fi off (NetworkDisconnecting)
    holds = {},                 -- refcounted active-job holds (Sync Books, News, Updates, Log)
    force = nil,                -- tests: run off PocketBook
}

--- Holds Wi-Fi awake while a foreground job (Sync Books, News, Updates, Log) is running.
-- Refcounted by key so nested/repeated calls match their releases.
function WifiSaver.hold(key)
    if key == nil then return end
    WifiSaver.holds[key] = (WifiSaver.holds[key] or 0) + 1
end

function WifiSaver.release(key)
    if key == nil then return end
    local n = (WifiSaver.holds[key] or 0) - 1
    WifiSaver.holds[key] = n > 0 and n or nil
end

-- Pure parts ---------------------------------------------------------------------------------------------

local function isIgnoredIface(name)
    return name == "lo"
        or name:find("^dummy") ~= nil
        or name:find("^sit") ~= nil
        or name:find("^ip6tnl") ~= nil
        or name:find("^tunl") ~= nil
end

--- Bytes sent by `iface`, from the text of /proc/net/dev.
function WifiSaver.txBytes(dev_text, iface)
    if not (dev_text and iface) then return nil end
    for line in tostring(dev_text):gmatch("[^\n]+") do
        local name, rest = line:match("^%s*([^%s:]+):%s*(.*)$")
        if name == iface then
            local f = {}
            for n in rest:gmatch("%d+") do f[#f + 1] = tonumber(n) end
            return f[9] -- receive: bytes packets errs drop fifo frame compressed multicast; then transmit bytes
        end
    end
    return nil
end

--- { rx, tx, ifaces } summed across all non-loopback interfaces in /proc/net/dev.
-- Summing non-loopback interfaces catches traffic even when /proc/net/wireless lists one interface (e.g. eth0)
-- while packets move on another (e.g. wlan0), and reading rx as well as tx catches downloads if a driver
-- under-reports tx_bytes.
function WifiSaver.netBytes(dev_text, iface)
    if not dev_text then return nil end
    local rx, tx, found = 0, 0, false
    local names = {}
    for line in tostring(dev_text):gmatch("[^\n]+") do
        local name, rest = line:match("^%s*([^%s:]+):%s*(.*)$")
        if name and not isIgnoredIface(name) then
            local f = {}
            for n in rest:gmatch("%d+") do f[#f + 1] = tonumber(n) end
            if f[1] and f[9] then
                rx = rx + f[1]
                tx = tx + f[9]
                found = true
                names[#names + 1] = name
            end
        end
    end
    if not found then return nil end
    return { rx = rx, tx = tx, ifaces = names, iface = iface }
end

function WifiSaver.formatDelta(prev_net, cur_net, start_net, fallback_iface)
    if type(prev_net) ~= "table" or type(cur_net) ~= "table" then return "" end
    local label = (cur_net.ifaces and #cur_net.ifaces > 0) and table.concat(cur_net.ifaces, "+") or tostring(fallback_iface or "?")
    local drx = math.max(0, (cur_net.rx or 0) - (prev_net.rx or 0))
    local dtx = math.max(0, (cur_net.tx or 0) - (prev_net.tx or 0))
    local s = string.format(", %s rx=+%d B tx=+%d B", label, drx, dtx)
    if type(start_net) == "table" then
        local srx = math.max(0, (cur_net.rx or 0) - (start_net.rx or 0))
        local stx = math.max(0, (cur_net.tx or 0) - (start_net.tx or 0))
        s = s .. string.format(" (session rx=+%d B tx=+%d B)", srx, stx)
    end
    return s
end

--- One check: returns the new quiet count and whether to switch off.
-- prev/cur may be numbers (tx bytes) or { rx, tx } tables from netBytes().
function WifiSaver.step(prev, cur, quiet, busy, opts)
    opts = opts or {}
    local need = opts.idle_checks or WifiSaver.IDLE_CHECKS
    local tx_limit = opts.idle_tx_bytes or WifiSaver.IDLE_TX_BYTES
    local rx_limit = opts.idle_rx_bytes or WifiSaver.IDLE_RX_BYTES
    if busy or not (prev and cur) then return 0, false end
    local ptx = type(prev) == "table" and prev.tx or prev
    local ctx = type(cur) == "table" and cur.tx or cur
    local prx = type(prev) == "table" and prev.rx or nil
    local crx = type(cur) == "table" and cur.rx or nil
    if not (ptx and ctx) or ctx < ptx then return 0, false end
    if prx and crx and crx < prx then return 0, false end
    local dtx = ctx - ptx
    local drx = (prx and crx) and (crx - prx) or 0
    if dtx < tx_limit and drx < rx_limit then
        quiet = (quiet or 0) + 1
        return quiet, quiet >= need
    end
    return 0, false
end

-- KOReader side --------------------------------------------------------------------------------------------

function WifiSaver.deps()
    local d
    d = {
        NetworkMgr = require("ui/network/manager"),
        UIManager = require("ui/uimanager"),
        readFile = function(p)
            local f = io.open(p, "rb")
            if not f then return nil end
            local t = f:read("*a")
            f:close()
            return t
        end,
        now = os.time,
        inkview = (function() local ok, iv = pcall(require, "ffi/inkview") return ok and iv or nil end)(),
    }
    d.busy = function()
        if next(WifiSaver.holds) ~= nil then return true end
        local okb, Bg = pcall(require, "crossplay_bg")
        if okb and Bg.jobs and next(Bg.jobs) ~= nil then return true end
        local okm, MeterUI = pcall(require, "crossplay_meterui")
        if okm then
            if MeterUI.isBusy and MeterUI.isBusy() then return true end
            if MeterUI.contexts and next(MeterUI.contexts) ~= nil then return true end
        end
        local okc, Meter = pcall(require, "crossplay_meter")
        if okc then
            if Meter.active ~= nil then return true end
            if Meter.last_http_at and (d.now() - Meter.last_http_at) < WifiSaver.CHECK_S then return true end
        end
        return false
    end
    return d
end

function WifiSaver.applies(Device)
    return WifiSaver.force or (Device ~= nil and Caps.has("wifi_saver", Device)) or false
end

--- Ensures manual Wi-Fi turn-off also powers down the PocketBook radio (koreader#12705)
--- even if core patches are disabled.
function WifiSaver.install(Device, NetworkMgr)
    if not WifiSaver.applies(Device) then return false end
    NetworkMgr = NetworkMgr or require("ui/network/manager")
    if type(NetworkMgr) ~= "table" or type(NetworkMgr.turnOffWifi) ~= "function" then return false end
    if NetworkMgr._crossplay_wifipower_off then return true end
    NetworkMgr._crossplay_wifipower_off = true
    local orig = NetworkMgr.turnOffWifi
    NetworkMgr.turnOffWifi = function(self, complete_callback, ...)
        local res = table.pack(orig(self, complete_callback, ...))
        local ok, iv = pcall(require, "ffi/inkview")
        if ok and iv and iv.WiFiPower then pcall(iv.WiFiPower, 0) end
        return table.unpack(res, 1, res.n)
    end
    return true
end

local function iface(d)
    local text = d.readFile("/proc/net/wireless")
    if not text then return nil end
    local Meter = require("crossplay_meter")
    local w = Meter.parseWireless(text)
    return w and w.iface or nil
end

--- Wi-Fi is not counted as on any more: the log line, with how long it was.
local function ended(d, why)
    local mins = WifiSaver.on_since and math.floor((d.now() - WifiSaver.on_since) / 60 + 0.5) or nil
    WifiSaver.on_since = nil
    logger.info(string.format("CrossPlay WIFI off: %s%s", why, mins and string.format(" (on %d min)", mins) or ""))
end

local function radioOff(d)
    if d.inkview then pcall(function() d.inkview.WiFiPower(0) end) end
end

--- Switches Wi-Fi (and the radio) off. `why` goes in the log.
function WifiSaver.off(why)
    local d = WifiSaver.deps()
    if not d.NetworkMgr:isWifiOn() then return false end
    WifiSaver.stopChecks()
    ended(d, why) -- first: disableWifi announces it, and onDisconnected must not take it for someone else's doing
    d.NetworkMgr:disableWifi(function() radioOff(d) end)
    return true
end

--- KOReader is about to switch Wi-Fi off (NetworkDisconnecting: the saver, or the menu).
function WifiSaver.onDisconnecting()
    WifiSaver.by_koreader = true
end

--- Wi-Fi is off: the NetworkDisconnected event, or a check that found it off. True when it was still counted as on,
-- so when this was not the saver.
function WifiSaver.onDisconnected()
    local who = WifiSaver.by_koreader and "by hand" or "by the firmware"
    WifiSaver.by_koreader = nil
    if not WifiSaver.on_since then
        WifiSaver.stopChecks()
        return false
    end
    local d = WifiSaver.deps()
    if WifiSaver.check_fn and d.busy() then return false end -- the checks go on, and pick a reconnection up
    WifiSaver.stopChecks()
    ended(d, who)
    radioOff(d)
    return true
end

function WifiSaver.stopChecks()
    if WifiSaver.check_fn then
        WifiSaver.deps().UIManager:unschedule(WifiSaver.check_fn)
        WifiSaver.check_fn = nil
    end
    WifiSaver.last_tx, WifiSaver.last_net, WifiSaver.start_net, WifiSaver.quiet = nil, nil, nil, 0
end

--- Starts the idle checks (called when Wi-Fi connects).
function WifiSaver.startChecks()
    local d = WifiSaver.deps()
    WifiSaver.stopChecks()
    WifiSaver.on_since = WifiSaver.on_since or d.now()
    pcall(function()
        local M = require("crossplay_meter")
        if M and M.instrument then M.instrument() end
    end)
    local name = iface(d)
    if not name then
        logger.info("CrossPlay WIFI saver: no wireless interface in /proc/net/wireless, idle checks off")
        return false
    end
    local init_net = WifiSaver.netBytes(d.readFile("/proc/net/dev"), name)
    WifiSaver.start_net = init_net
    WifiSaver.last_net = init_net
    WifiSaver.last_tx = init_net and init_net.tx or nil
    local function tick()
        WifiSaver.check_fn = nil
        local dd = WifiSaver.deps()
        local busy, on = dd.busy(), dd.NetworkMgr:isWifiOn()
        if not on and not busy then WifiSaver.onDisconnected() return end
        local prev_net = WifiSaver.last_net
        local cur_net = WifiSaver.netBytes(dd.readFile("/proc/net/dev"), name)
        local off
        WifiSaver.quiet, off = WifiSaver.step(prev_net, cur_net, WifiSaver.quiet, busy)
        WifiSaver.last_net = cur_net
        WifiSaver.last_tx = cur_net and cur_net.tx or nil
        if off then
            local stat = WifiSaver.formatDelta(prev_net, cur_net, WifiSaver.start_net, name)
            WifiSaver.off(string.format("idle %d min%s", WifiSaver.CHECK_S * WifiSaver.IDLE_CHECKS / 60, stat))
            return
        end
        WifiSaver.check_fn = tick
        dd.UIManager:scheduleIn(WifiSaver.CHECK_S, tick)
    end
    WifiSaver.check_fn = tick
    d.UIManager:scheduleIn(WifiSaver.CHECK_S, tick)
    return true
end

function WifiSaver.stopKeepUp()
    if WifiSaver.keep_fn then
        WifiSaver.deps().UIManager:unschedule(WifiSaver.keep_fn)
        WifiSaver.keep_fn = nil
    end
end

--- Pings the firmware every CHECK_S while a CrossPlay job runs (called when Wi-Fi connects, with the idle checks on
-- or off). Ends with Wi-Fi, but not while a job runs: the firmware may reconnect by itself after a short drop.
function WifiSaver.startKeepUp()
    WifiSaver.stopKeepUp()
    local function tick()
        WifiSaver.keep_fn = nil
        local d = WifiSaver.deps()
        local busy, on = d.busy(), d.NetworkMgr:isWifiOn()
        if not on and not busy then return end
        -- In a pcall: a firmware before 5.8 has no NetMgrPing, and asking InkView for it throws.
        if on and busy then pcall(function() d.inkview.NetMgrPing() end) end
        WifiSaver.keep_fn = tick
        d.UIManager:scheduleIn(WifiSaver.CHECK_S, tick)
    end
    WifiSaver.keep_fn = tick
    WifiSaver.deps().UIManager:scheduleIn(WifiSaver.CHECK_S, tick)
end

--- At sleep: after the other Suspend handlers (Progress sync pushes or queues first).
-- Even if REQ_KEYLOCK dropped NET_CONNECTED right before Suspend (so isWifiOn() already reads false while
-- WifiSaver.on_since is still set), power down the hardware radio with WiFiPower(0).
function WifiSaver.onSuspend()
    local d = WifiSaver.deps()
    local was_tracked = WifiSaver.on_since ~= nil
    local mins = was_tracked and math.floor((d.now() - WifiSaver.on_since) / 60 + 0.5) or nil
    WifiSaver.stopChecks()
    if d.NetworkMgr:isWifiOn() then
        d.UIManager:nextTick(function() WifiSaver.off("sleep") end)
        return true
    end
    if was_tracked then
        WifiSaver.on_since = nil
        d.UIManager:nextTick(function()
            if d.inkview and d.inkview.WiFiPower then pcall(d.inkview.WiFiPower, 0) end
            logger.info(string.format("CrossPlay WIFI off: sleep%s", mins and string.format(" (on %d min)", mins) or ""))
        end)
        return true
    end
    return false
end

return WifiSaver
