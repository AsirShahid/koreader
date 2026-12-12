--[[--
Wi-Fi off when it is not needed (PocketBook).

On PocketBook, KOReader leaves Wi-Fi to the firmware ("the host system does things properly",
NetworkListener:onSuspend acts only where KOReader manages Wi-Fi itself), but KOReader's own keep-alive
(pocketbook/device.lua keepWifiAlive: inkview NetMgrPing every 30 s) resets the firmware's Wi-Fi power-off
timer for as long as Wi-Fi is on. So once anything connects (Progress sync at a book open, wake or sleep,
CrossPlay's jobs), Wi-Fi stays on, through sleep too. Device log, Dec 11 ET: 20 keep-alive pings during a
10-minute sleep (22:06:31 -> 22:16:29). KOReader's own "Disable Wi-Fi connection when inactive" is not offered
on PocketBook (no getNetworkInterfaceName), and its tx_packets test would count those pings as activity.

Here:
  * sleep (the Suspend event; on PocketBook it also comes when KOReader goes to the background): Wi-Fi off,
    after the other Suspend handlers have run (Progress sync pushes first, or queues);
  * awake: every CHECK_S the bytes this reader sent on the Wi-Fi interface are read (/proc/net/dev); after
    IDLE_CHECKS quiet windows in a row (under IDLE_TX_BYTES each), with no CrossPlay job running, Wi-Fi off.
    Real use (a sync, a download, browsing) sends far more than the firmware's pings.
"Off" is KOReader's disableWifi (NetworkDisconnecting, so Progress sync pushes, then NetDisconnect) and then the
radio's power (inkview WiFiPower(0), the counterpart of the WiFiPower(1) KOReader uses to switch it on).
]]

local logger = require("logger")

local WifiSaver = {
    CHECK_S = 60,
    IDLE_CHECKS = 2,            -- 2 quiet minutes without real use once syncs/downloads finish
    IDLE_TX_BYTES = 8 * 1024,   -- per window; pings and DHCP stay far below, a sync or download far above
    force = nil,                -- tests: run off PocketBook
}

-- Pure parts ---------------------------------------------------------------------------------------------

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

--- One check: returns the new quiet count and whether to switch off.
function WifiSaver.step(prev_tx, cur_tx, quiet, busy, opts)
    opts = opts or {}
    local need = opts.idle_checks or WifiSaver.IDLE_CHECKS
    local limit = opts.idle_tx_bytes or WifiSaver.IDLE_TX_BYTES
    if busy or not (prev_tx and cur_tx) or cur_tx < prev_tx then return 0, false end
    if cur_tx - prev_tx < limit then
        quiet = (quiet or 0) + 1
        return quiet, quiet >= need
    end
    return 0, false
end

-- KOReader side --------------------------------------------------------------------------------------------

function WifiSaver.deps()
    return {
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
        busy = function()
            local okb, Bg = pcall(require, "crossplay_bg")
            if okb and Bg.jobs and next(Bg.jobs) ~= nil then return true end
            local okm, MeterUI = pcall(require, "crossplay_meterui")
            if okm and MeterUI.contexts and next(MeterUI.contexts) ~= nil then return true end
            return false
        end,
    }
end

function WifiSaver.applies(Device)
    return WifiSaver.force or (Device and Device.isPocketBook and Device:isPocketBook()) or false
end

local function iface(d)
    local text = d.readFile("/proc/net/wireless")
    if not text then return nil end
    local Meter = require("crossplay_meter")
    local w = Meter.parseWireless(text)
    return w and w.iface or nil
end

--- Switches Wi-Fi (and the radio) off. `why` goes in the log.
function WifiSaver.off(why)
    local d = WifiSaver.deps()
    if not d.NetworkMgr:isWifiOn() then return false end
    local mins = WifiSaver.on_since and math.floor((d.now() - WifiSaver.on_since) / 60 + 0.5) or nil
    WifiSaver.stopChecks()
    d.NetworkMgr:disableWifi(function()
        if d.inkview and d.inkview.WiFiPower then pcall(d.inkview.WiFiPower, 0) end
    end)
    logger.info(string.format("CrossPlay WIFI off: %s%s", why, mins and string.format(" (on %d min)", mins) or ""))
    WifiSaver.on_since = nil
    return true
end

function WifiSaver.stopChecks()
    if WifiSaver.check_fn then
        WifiSaver.deps().UIManager:unschedule(WifiSaver.check_fn)
        WifiSaver.check_fn = nil
    end
    WifiSaver.last_tx, WifiSaver.quiet = nil, 0
end

--- Starts the idle checks (called when Wi-Fi connects).
function WifiSaver.startChecks()
    local d = WifiSaver.deps()
    WifiSaver.stopChecks()
    WifiSaver.on_since = WifiSaver.on_since or d.now()
    local name = iface(d)
    if not name then
        logger.info("CrossPlay WIFI saver: no wireless interface in /proc/net/wireless, idle checks off")
        return false
    end
    WifiSaver.last_tx = WifiSaver.txBytes(d.readFile("/proc/net/dev"), name)
    local function tick()
        WifiSaver.check_fn = nil
        local dd = WifiSaver.deps()
        if not dd.NetworkMgr:isWifiOn() then WifiSaver.stopChecks() return end
        local cur = WifiSaver.txBytes(dd.readFile("/proc/net/dev"), name)
        local off
        WifiSaver.quiet, off = WifiSaver.step(WifiSaver.last_tx, cur, WifiSaver.quiet, dd.busy())
        WifiSaver.last_tx = cur
        if off then
            WifiSaver.off(string.format("idle %d min", WifiSaver.CHECK_S * WifiSaver.IDLE_CHECKS / 60))
            return
        end
        WifiSaver.check_fn = tick
        dd.UIManager:scheduleIn(WifiSaver.CHECK_S, tick)
    end
    WifiSaver.check_fn = tick
    d.UIManager:scheduleIn(WifiSaver.CHECK_S, tick)
    return true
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
