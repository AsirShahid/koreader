--[[--
PocketBook's own Wi-Fi menu must not look like a sleep and a turn of the reader (CrossPlay, Verta).

KOReader turns Wi-Fi on with InkView's NetConnect. When that cannot reach a known network, the firmware runs its
own app, /ebrmain/bin/net_configurator.app (the list of networks and the keyboard), on top of KOReader. KOReader
is blocked inside NetConnect while it runs. When it closes, KOReader's InkView event queue holds what happened
meanwhile, and KOReader maps it like this (pocketbook/device.lua handleMiscEv):

  * EVT_HIDE / EVT_BACKGROUND -> "Suspend", EVT_FOREGROUND / EVT_SHOW -> "Resume": a sleep and a wake, a second
    apart, with no power key (so CrossPlay's Wi-Fi saver switched Wi-Fi off the moment the menu closed);
  * the firmware's orientation event -> MSC_GYRO -> Input:handleMiscGyroEv -> SetRotationMode: the screen turned
    by itself and the page reflowed ("rotating by itself", "page shifting when the Wi-Fi menu opens").

The device log of Dec 12 shows it, in this order, at 16:32:54 -> 16:33:28 ET: NetConnect, net_configurator.app
(net list ... net add), "Wi-Fi successfully restored", "sleep, Wi-Fi was on", "wake", "CrossPlay WIFI off: sleep
(on 0 min)", "ROTATION sensor: 0 -> 1 (landscape, turned clockwise) (0.9 s after a wake)".

This module marks the time around every Wi-Fi turn-on on the Verta (the call, plus AFTER_S seconds, because the
queued events only arrive after it returns). In that time, unless the power key asked for a sleep:
  * a Suspend is the menu, not a sleep: Wi-Fi stays on, no sleep or wake bookkeeping (crossplay main.lua);
  * rotation events from the sensor are held back (buttonshortcuts, Core.watchSensor);
  * the wake sync of the orientation waits (buttonshortcuts, ButtonShortcuts:onResume).
When the time is over and something was held back or a Suspend was seen, KOReader reads the G-sensor again, the
same call the wake sync makes, so a real turn of the reader made meanwhile still happens, and a full refresh
clears the firmware app's screen when the menu was seen.

A silent connection still powers the radio and scans for networks. On the Verta only an explicit Wi-Fi
control or an accepted confirmation may do that, in the library as well as the reader. Decline implicit
requests before KOReader sets pending_connection or opens a dialog. Never retain an offline callback:
it may belong to a book that is already closed when a real connection comes up.
]]

local logger = require("logger")
local Caps = require("crossplay_device")
local _ = require("gettext")
local UIManager = require("ui/uimanager")
local time = require("ui/time")

local NativeWifi = {
    AFTER_S = 6,
    wrapped = false,
}

local function monoMs() return time.to_ms(time.monotonic()) end

local S = {}
local function fresh()
    S = { started = nil, returned = nil, inside = false, slept = false, over = false, dropped = 0, menu_seen = false, timer = nil }
end
fresh()
NativeWifi.fresh = fresh

--- Where the sync after the window comes from (buttonshortcuts sets it; nil = none).
NativeWifi.sync = nil

function NativeWifi.applies(Device)
    return Device ~= nil and Caps.has("native_wifi_menu", Device)
end

--- True from the start of a Wi-Fi turn-on until AFTER_S seconds after it returned, unless the power key asked
--- for a sleep in between.
function NativeWifi.active()
    if S.started == nil or S.slept or S.over then return false end
    if S.inside then return true end
    return S.returned ~= nil and (monoMs() - S.returned) < NativeWifi.AFTER_S * 1000
end

--- The power key put the reader to sleep: whatever Suspend follows is a real one.
function NativeWifi.sleepPressed()
    if S.started ~= nil then S.slept = true end
end

--- A Suspend event: true when it is the firmware's Wi-Fi menu, not a sleep.
function NativeWifi.suspend()
    if not NativeWifi.active() then return false end
    S.menu_seen = true
    return true
end

--- A rotation event from the sensor: true when it is to be held back.
function NativeWifi.gyro()
    if not NativeWifi.active() then return false end
    S.dropped = S.dropped + 1
    return true
end

function NativeWifi.windowEnd()
    S.timer = nil
    S.over = true -- closed for good, so the re-read below is not held back by the window it ends
    if S.slept or not (S.menu_seen or S.dropped > 0) then return end
    local call_s = (S.returned and S.started) and (S.returned - S.started) / 1000 or 0
    logger.info(string.format("CrossPlay WIFI native menu: %s; Wi-Fi turn-on took %.1f s, %d rotation event(s) held back; reading the G-sensor again%s",
        S.menu_seen and "the firmware's Wi-Fi menu came and went" or "no menu seen", call_s, S.dropped,
        S.menu_seen and ", full refresh" or ""))
    local menu_seen = S.menu_seen
    S.dropped, S.menu_seen = 0, false
    if NativeWifi.sync then
        local ok, err = pcall(NativeWifi.sync)
        if not ok then logger.warn("CrossPlay WIFI native menu: orientation sync failed:", err) end
    end
    if menu_seen then UIManager:setDirty("all", "full") end
end

function NativeWifi.begin()
    if S.timer then UIManager:unschedule(S.timer) end
    fresh()
    S.started = monoMs()
    S.inside = true
end

function NativeWifi.finish()
    if S.started == nil then return end
    S.inside = false
    S.returned = monoMs()
    if S.timer then UIManager:unschedule(S.timer) end
    S.timer = NativeWifi.windowEnd
    UIManager:scheduleIn(NativeWifi.AFTER_S, S.timer)
end

-- runWhenOnline doesn't say whether a tap or a timer asked. Only explicit menu actions use this helper.
-- `what` names the caller for the device log: when this box turns up unasked, the log says
-- which action raised it instead of leaving it a mystery.
function NativeWifi.runManual(callback, what)
    local mgr = require("ui/network/manager")
    what = what or "an action"
    if not NativeWifi.applies(require("device")) then return mgr:runWhenOnline(callback) end
    if mgr:isOnline() then return callback() end
    if mgr.pending_connection then
        logger.info("CrossPlay WIFI guard: " .. what .. " needs the network; a connection is already pending, so no box")
        return false
    end
    logger.info("CrossPlay WIFI guard: " .. what .. " needs the network; asking")
    UIManager:show(require("ui/widget/confirmbox"):new{
        text = _("This action needs an internet connection. Turn on Wi-Fi?"),
        ok_text = _("Turn on Wi-Fi"),
        cancel_callback = function()
            logger.info("CrossPlay WIFI guard: " .. what .. " cancelled")
        end,
        ok_callback = function()
            logger.info("CrossPlay WIFI guard: Wi-Fi asked for " .. what)
            local function ready()
                if mgr:isOnline() then return callback() end
                logger.info("CrossPlay WIFI guard: still offline after the Wi-Fi attempt for " .. what)
                UIManager:show(require("ui/widget/infomessage"):new{ text = _("No internet connection."), timeout = 3 })
            end
            if mgr:isOnline() then return callback() end
            mgr:enableWifi(ready, true)
        end,
    })
end

local function decline() return false end

-- The interactive flag is passed by the Wi-Fi menu, control centre and Wi-Fi gesture. Reject earlier
-- than turnOnWifi too: requestToTurnOnWifi sets pending_connection and enableWifi aborts on failure.
local function explicitOnly(fn)
    return function(self, callback, interactive, ...)
        if interactive ~= true then return false end
        return fn(self, callback, interactive, ...)
    end
end

function NativeWifi.install(Device, NetworkMgr)
    if NativeWifi.wrapped then return true end
    if not NativeWifi.applies(Device) or type(NetworkMgr) ~= "table" or type(NetworkMgr.turnOnWifi) ~= "function" then
        return false
    end
    local orig = NetworkMgr.turnOnWifi
    NetworkMgr.turnOnWifi = explicitOnly(function(self, complete_callback, interactive, ...)
        NativeWifi.begin()
        local res = table.pack(pcall(orig, self, complete_callback, interactive, ...))
        NativeWifi.finish()
        if not res[1] then error(res[2], 0) end
        return table.unpack(res, 2, res.n)
    end)
    if not NetworkMgr._crossplay_manual then
        NetworkMgr._crossplay_manual = true
        NetworkMgr.enableWifi = explicitOnly(NetworkMgr.enableWifi)
        NetworkMgr.requestToTurnOnWifi = explicitOnly(NetworkMgr.requestToTurnOnWifi)
        -- Do not change wifi_enable_action: KOSync turns off offline progress tracking if it is "prompt".
        NetworkMgr.beforeWifiAction = decline
        NetworkMgr.turnOnWifiAndWaitForConnection = decline
        NetworkMgr.goOnlineToRun = function(self, callback)
            if not self:isOnline() then return false end
            callback()
            return true
        end
        -- Keep this setting reachable: Progress sync requires "Turn on" to enable automatic tracking.
        -- The guard above still vetoes every implicit connection, regardless of the stored value.
        local beforeMenu = NetworkMgr.getBeforeWifiActionMenuTable
        NetworkMgr.getBeforeWifiActionMenuTable = function(self)
            local row = beforeMenu(self)
            row.help_text = _("CrossPlay keeps Wi-Fi manual even with Turn on selected. KOReader requires Turn on for automatic progress sync.")
            return row
        end
        logger.info("CrossPlay WIFI manual only: no automatic connections or scans")
    end
    NativeWifi.wrapped = true
    return true
end

return NativeWifi
