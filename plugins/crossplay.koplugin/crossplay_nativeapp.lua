--[[--
PocketBook's own controls from inside KOReader (CrossPlay 0.4, Verta): the pull-down control panel, the front-light
settings (where the automatic light is switched) and Bluetooth, opened with the InkView calls the firmware's own
status panel uses. Sources: PocketBook SDK inkview.h (`void OpenControlPanel(control_panel *ctx)`, whose struct is
"currently a stub", one int of flags; `void OpenFrontLightConfig()`, "if supported open special application") and
the libinkview event table (ssttevee/libinkview docs/api/events.md, from the 6.11 libinkview: EVT_PANEL_FRONT_LIGHT
-> OpenFrontLightConfig(), EVT_PANEL_BLUETOOTH -> OpenBTInfo(), EVT_PANEL_BLUETOOTH_A2DP -> OpenA2dpInfo()).
None of this is tried on the Verta before 0.4 is on it: every call is logged ("CrossPlay NATIVE ...").

The firmware's window covers KOReader. Meanwhile KOReader gets the firmware's hide and show events, which the
driver turns into a Suspend and a Resume (a sleep and a wake: Wi-Fi off, the lock, the battery log), and the
G-sensor's turns. While a call's window is open, this module
  * keeps NativeWifi's window open (NativeWifi.begin/finish): the same rules as for the firmware's Wi-Fi menu, so
    rotation is held back, no sleep or wake is counted, and the orientation is read again and the screen fully
    refreshed when it closes (NativeWifi.windowEnd);
  * drops the hide events themselves (a wrapper on the input's handleMiscEv), so the driver never makes a Suspend.

When the window closes is not known in advance: a call that starts an app of its own returns at once and the show
event after the hide says it is gone; a call that blocks returns when it is gone. So: returned after BLOCK_S or
more: gone, once its queued events are in (DRAIN_S); returned at once: gone at the first show event after a hide; no hide within NOTHING_S: nothing came
up; and never longer than CAP_S.
]]

local logger = require("logger")
local time = require("ui/time")
local NativeWifi = require("crossplay_nativewifi")

local NativeApp = {
    BLOCK_S = 1.0,
    DRAIN_S = 2,
    NOTHING_S = 5,
    CAP_S = 15 * 60,
    -- InkView event codes (ffi/inkview_h.lua; the test compares them).
    EVT = { SHOW = 23, HIDE = 24, FOREGROUND = 151, BACKGROUND = 152 },
    -- What each row opens. `ctx`: the call takes a control_panel* (one int of flags, unused).
    CALLS = {
        panel = { fn = "OpenControlPanel", decl = "void OpenControlPanel(void *ctx);", ctx = true },
        light = { fn = "OpenFrontLightConfig", decl = "void OpenFrontLightConfig(void);" },
        bt = { fn = "OpenBTInfo", decl = "void OpenBTInfo(void);" },
        a2dp = { fn = "OpenA2dpInfo", decl = "void OpenA2dpInfo(void);" },
    },
    ORDER = { "panel", "light", "bt", "a2dp" },
    installed = false,
}

local function monoMs() return time.to_ms(time.monotonic()) end
local function schedule(s, fn) require("ui/uimanager"):scheduleIn(s, fn) end
local function unschedule(fn) require("ui/uimanager"):unschedule(fn) end

--- The InkView library (tests put a table of functions here).
function NativeApp.lib()
    if NativeApp.iv == nil then
        local ok, iv = pcall(require, "ffi/inkview")
        NativeApp.iv = ok and iv or false
    end
    return NativeApp.iv or nil
end

local avail = {}
--- Whether this firmware's libinkview has the call `key` (declared on first use; a missing symbol is false).
function NativeApp.available(key)
    local c = NativeApp.CALLS[key]
    if not c then return false end
    if avail[key] ~= nil then return avail[key] end
    local iv = NativeApp.lib()
    local ok = false
    if iv then
        if type(iv) == "table" then
            ok = type(iv[c.fn]) == "function"
        else
            local ffi = require("ffi")
            pcall(ffi.cdef, c.decl)
            ok = pcall(function() return iv[c.fn] end)
        end
    end
    avail[key] = ok
    return ok
end
function NativeApp.forget() avail = {} end

--- One line, once per start: which of the calls this firmware has.
function NativeApp.inventory()
    if NativeApp.inventory_logged then return end
    NativeApp.inventory_logged = true
    local parts = {}
    for _i, key in ipairs(NativeApp.ORDER) do
        parts[#parts + 1] = NativeApp.CALLS[key].fn .. (NativeApp.available(key) and " yes" or " no")
    end
    logger.info("CrossPlay NATIVE calls in this firmware: " .. table.concat(parts, ", "))
end

local S = nil -- the open window: { key, what, t0, hidden, back, timers }
NativeApp.state = function() return S end

local function finish(why)
    if not S then return end
    local s = S
    S = nil
    for _i, t in ipairs(s.timers) do unschedule(t) end
    local now = monoMs()
    logger.info(string.format("CrossPlay NATIVE %s (%s): %s; open %.1f s%s", s.what, NativeApp.CALLS[s.key].fn, why,
        (now - s.t0) / 1000, s.hidden and string.format(", KOReader hidden %.1f s in", (s.hidden - s.t0) / 1000) or ""))
    NativeWifi.finish() -- AFTER_S more, then the orientation is read again and (a hide was seen) a full refresh
    if NativeApp.onClosed then pcall(NativeApp.onClosed, s.key, why) end
end
NativeApp.finish = finish

--- Opens PocketBook's own window `key` ("panel", "light", "bt", "a2dp") over KOReader. Returns true when the call
-- was made; false and why when it was not (not in this firmware, another one open, the call failed).
function NativeApp.open(key, what)
    local c = NativeApp.CALLS[key]
    if not c then return false, "unknown" end
    what = what or key
    if S then return false, "open" end
    if not NativeApp.available(key) then
        logger.info("CrossPlay NATIVE " .. what .. ": " .. c.fn .. " is not in this firmware")
        return false, "missing"
    end
    local iv = NativeApp.lib()
    NativeWifi.begin()
    S = { key = key, what = what, t0 = monoMs(), timers = {} }
    local ok, err = pcall(function()
        if c.ctx then
            local arg
            if type(iv) == "table" then arg = {} else arg = require("ffi").new("int[4]") end
            iv[c.fn](arg)
        else
            iv[c.fn]()
        end
    end)
    if not S then return ok end -- the window already closed while the call ran (a blocking one)
    local took = (monoMs() - S.t0) / 1000
    if not ok then
        finish("the call failed: " .. tostring(err))
        return false, "failed"
    end
    if took >= NativeApp.BLOCK_S then
        -- It blocked while its window was up: the hide and show it caused are still queued and arrive within moments
        -- (the driver's network-UI guard gives them 2 s the same way). Keep dropping hides until then.
        local why = string.format("the call returned after %.1f s, when its window was gone", took)
        local function drained() if S then finish(why) end end
        S.timers = { drained }
        schedule(NativeApp.DRAIN_S, drained)
        return true
    end
    local function nothing()
        if S and not S.hidden then finish("nothing came up (no hide within " .. NativeApp.NOTHING_S .. " s)") end
    end
    local function cap()
        if S then finish("still not back after " .. NativeApp.CAP_S .. " s; given up waiting") end
    end
    S.timers = { nothing, cap }
    schedule(NativeApp.NOTHING_S, nothing)
    schedule(NativeApp.CAP_S, cap)
    logger.info(string.format("CrossPlay NATIVE %s: %s() returned after %.2f s; waiting for its window to close", what, c.fn, took))
    return true
end

--- The input's misc-event handler: while a window of ours is open, its hide events are dropped (it is not a sleep),
-- and the first show after one closes it. Everything else goes to the driver as before.
function NativeApp.miscEvent(orig, this, ev)
    if S and ev then
        local E = NativeApp.EVT
        if ev.code == E.HIDE or ev.code == E.BACKGROUND then
            if not S.hidden then S.hidden = monoMs() end
            NativeWifi.suspend() -- counts it as the firmware's window, so its end brings the full refresh
            return nil
        elseif (ev.code == E.SHOW or ev.code == E.FOREGROUND) and S.hidden then
            -- (After a blocking call this is its queued show: the window is long gone, so close ours now too.)
            local r = orig(this, ev)
            finish("its window closed, KOReader is in front again")
            return r
        end
    end
    return orig(this, ev)
end

-- The events of a person using the reader. While the firmware's window covers KOReader they are meant for that
-- window, not for the page or the library below it.
local COVERED_INPUT = {
    onGesture = true, onKeyPress = true, onKeyRepeat = true, onKeyRelease = true, onGenericInput = true,
}

--- The "window" stage of CrossPlay's input router (crossplay_input.lua): from the firmware's hide event until its
-- show, KOReader is covered by the firmware's window, so touches and keys that still reach it are dropped.
function NativeApp.inputStage(_event, handler)
    local s = S
    if not (s and s.hidden and COVERED_INPUT[handler]) then return false end
    if not s.input_logged then
        s.input_logged = true
        logger.info("CrossPlay NATIVE input while covered by the firmware's window: dropped " .. tostring(handler))
    end
    return true
end

function NativeApp.install(Device)
    if NativeApp.installed then return true end
    if not NativeWifi.applies(Device) then return false end
    local input = Device.input
    if type(input) ~= "table" or type(input.handleMiscEv) ~= "function" then return false end
    local orig = input.handleMiscEv
    input.handleMiscEv = function(this, ev) return NativeApp.miscEvent(orig, this, ev) end
    NativeApp.installed = true
    local okr, Input = pcall(require, "crossplay_input")
    if okr then Input.register("window", NativeApp.inputStage) end
    pcall(NativeApp.inventory)
    return true
end

return NativeApp
