--[[--
Front-light probe for PocketBook readers (CrossPlay).

On the Verta (PB635, firmware 6.12) the light turns on and off from KOReader, but the level does not move:
min, max, the slider and the +/- buttons all leave it where it is. KOReader sets the level with inkview's
SetFrontlightState and reads it straight back with GetFrontlightState, so a firmware that ignores the call,
or answers with a fixed value, both look like this. This module writes what the firmware says to the log:

  * every level or warmth change KOReader makes: "CrossPlay LIGHT set level 40: level=12 on=1 warmth=0 -> ...";
    a swipe or slider drag (many changes less than BURST_S apart) makes one line, "set level 47 -> 15 in 38
    steps: ... -> ..." (at most MAX_LINES lines per start);
  * once per start, the light nodes in /sys/class/backlight and /sys/class/leds (value, max, writable or not)
    and the light keys in PocketBook's global.cfg;
  * Light.test(): a fixed sequence (low, high, the raw inkview call, warmth low and high, then restore), with a
    pause after each step because firmware can apply light changes late.

Nothing here changes how the light is set; it only reads and logs. It is installed for PocketBook devices only.

CrossPlay 0.4: the probe also tells the reader. When the firmware keeps its level through HELD_STEPS changes in a
row (a drag, or button presses, every one ignored), Light.onHeld runs once per start, when the burst has ended (main.lua shows why and offers
PocketBook's light settings: crossplay_nativeapp.lua). Light.auto() asks libinkview directly whether PocketBook's
automatic brightness is on (hw_is_frontlight_auto, SDK inkview.h), where the firmware has the call; it is logged
with the inventory. The Verta's own log of Dec 11 to 14 shows neither problem: 183 level changes, none kept, and
no automatic-light key in global.cfg.
]]

local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local Caps = require("crossplay_device")
local has_gettext, gettext = pcall(require, "gettext")
local _ = has_gettext and gettext or function(text) return text end

local Light = {
    MAX_LINES = 40,
    lines = 0,
    installed = false,
    inventory_logged = false,
    HELD_STEPS = 3,
    held = { level = 0, warmth = 0 }, -- changes in a row the firmware kept, by kind
    held_told = {},
    onHeld = nil, -- function(kind, info) set by main.lua
}

local function inkview()
    local ok, iv = pcall(require, "ffi/inkview")
    return ok and iv or nil
end

--- What the firmware reports right now: { level, on, warmth } (numbers, or "err" when the call is missing).
function Light.state()
    local iv = inkview()
    if not iv then return nil end
    local function get(fn)
        local ok, v = pcall(function() return iv[fn]() end)
        return ok and tonumber(v) or "err"
    end
    return { level = get("GetFrontlightState"), on = get("GetFrontlightEnabled"), warmth = get("GetFrontlightColor") }
end

--- PocketBook's automatic brightness as libinkview reports it (hw_is_frontlight_auto: 1 on, 0 off), or nil where
--- the firmware has no such call.
function Light.auto()
    if Light.auto_fn == nil then
        local iv = inkview()
        local fn = false
        if type(iv) == "table" then
            fn = type(iv.hw_is_frontlight_auto) == "function" and iv.hw_is_frontlight_auto or false
        elseif iv then
            local ok_ffi, ffi = pcall(require, "ffi")
            if ok_ffi then pcall(ffi.cdef, "int hw_is_frontlight_auto(void);") end
            local ok, f = pcall(function() return iv.hw_is_frontlight_auto end)
            fn = ok and f or false
        end
        Light.auto_fn = fn
    end
    if not Light.auto_fn then return nil end
    local ok, v = pcall(Light.auto_fn)
    return ok and tonumber(v) or nil
end

function Light.fmt(s)
    if not s then return "no inkview" end
    return string.format("level=%s on=%s warmth=%s", tostring(s.level), tostring(s.on), tostring(s.warmth))
end

local function readLine(path)
    local fh = io.open(path, "r")
    if not fh then return "-" end
    local v = fh:read("*l") or ""
    fh:close()
    return v
end

local function writable(path)
    -- Opening for update writes nothing; it only tells whether this user may write the node.
    local fh = io.open(path, "r+")
    if fh then fh:close(); return "rw" end
    return "ro"
end

--- The light nodes the kernel exposes, one line each.
function Light.sysfs(bases)
    local out = {}
    for _, base in ipairs(bases or { "/sys/class/backlight", "/sys/class/leds" }) do
        local ok, iter, dir = pcall(lfs.dir, base)
        if ok and iter then
            for name in iter, dir do
                local lname = name:lower()
                local relevant = base:find("backlight", 1, true) or lname:find("light", 1, true) or lname:find("warm", 1, true)
                    or lname:find("cold", 1, true) or lname:find("cool", 1, true) or lname:find("front", 1, true)
                    or lname:find("lcd", 1, true) or lname:find("fl", 1, true)
                if name ~= "." and name ~= ".." and relevant then
                    local p = base .. "/" .. name
                    table.insert(out, string.format("%s brightness=%s(%s) actual=%s max=%s", p,
                        readLine(p .. "/brightness"), writable(p .. "/brightness"),
                        readLine(p .. "/actual_brightness"), readLine(p .. "/max_brightness")))
                end
            end
        else
            table.insert(out, base .. " unreadable")
        end
    end
    if #out == 0 then table.insert(out, "no light nodes found") end
    return out
end

--- Light-related lines from PocketBook's own settings (auto light, warmth schedule and the like).
function Light.configLines(path)
    local out = {}
    local fh = io.open(path or "/mnt/ext1/system/config/global.cfg", "r")
    if not fh then return { "global.cfg unreadable" } end
    for line in fh:lines() do
        local l = line:lower()
        if l:find("light", 1, true) or l:find("bright", 1, true) or l:find("front", 1, true) or l:find("warm", 1, true)
            or l:find("smart", 1, true) or l:find("temperature", 1, true) or l:find("auto_fl", 1, true) then
            table.insert(out, line)
            if #out >= 20 then break end
        end
    end
    fh:close()
    if #out == 0 then table.insert(out, "no light keys in global.cfg") end
    return out
end

function Light.logInventory(force)
    if Light.inventory_logged and not force then return end
    Light.inventory_logged = true
    for _, l in ipairs(Light.sysfs()) do logger.info("CrossPlay LIGHT node " .. l) end
    for _, l in ipairs(Light.configLines()) do logger.info("CrossPlay LIGHT cfg " .. l) end
    local auto = Light.auto()
    logger.info("CrossPlay LIGHT automatic brightness (hw_is_frontlight_auto): "
        .. (auto == nil and "no such call in this firmware" or auto ~= 0 and "on" or "off"))
end

function Light.note(text)
    if Light.lines >= Light.MAX_LINES then return end
    Light.lines = Light.lines + 1
    logger.info("CrossPlay LIGHT " .. text)
    if Light.lines == Light.MAX_LINES then logger.info("CrossPlay LIGHT (more changes not logged this start)") end
end

-- One swipe or slider drag sends dozens of changes (a brightness swipe on Dec 12 sent 40 in one second and used
-- up the whole MAX_LINES budget, so a warmth swipe after it left no trace). Changes of one kind less than
-- BURST_S apart make one line, written when the burst ends or a change of the other kind starts:
--   "set level 47 -> 15 in 38 steps: level=47 ... -> level=15 ..." (+ "firmware kept its value on N of M"),
-- and a single change keeps the old "set level 40: <before> -> <after>" form.
Light.BURST_S = 1.5
Light.burst = nil

--- Debounced call of fn after `seconds` (UIManager; replaced in tests).
function Light.schedule(seconds, fn)
    local UIManager = require("ui/uimanager")
    UIManager:unschedule(fn)
    UIManager:scheduleIn(seconds, fn)
end

local function ignored(kind, v, after)
    if type(after) ~= "table" then return false end
    local got = tonumber(kind == "level" and after.level or after.warmth)
    if got == nil or tonumber(v) == nil then return false end
    if kind == "level" and tonumber(v) <= 0 then return false end -- level 0 switches the light off instead
    return got ~= tonumber(v)
end

function Light.flush()
    local b = Light.burst
    if not b then return end
    Light.burst = nil
    local text
    if b.steps == 1 then
        text = string.format("set %s %s: %s -> %s", b.kind, tostring(b.last), Light.fmt(b.before), Light.fmt(b.after))
    else
        text = string.format("set %s %s -> %s in %d steps: %s -> %s", b.kind, tostring(b.first), tostring(b.last),
            b.steps, Light.fmt(b.before), Light.fmt(b.after))
    end
    if b.ignored > 0 then text = text .. string.format(" (firmware kept its value on %d of %d)", b.ignored, b.steps) end
    Light.note(text)
    Light.checkHeld(b.kind, b.after)
end

--- One change KOReader made (kind "level" or "warmth"), with the firmware's state before and after.
function Light.record(kind, v, before, after)
    local b = Light.burst
    if b and b.kind ~= kind then Light.flush() b = nil end
    if not b then
        b = { kind = kind, first = v, steps = 0, ignored = 0, before = before }
        Light.burst = b
    end
    b.steps = b.steps + 1
    b.last = v
    b.after = after
    local kept = ignored(kind, v, after)
    if kept then b.ignored = b.ignored + 1 end
    Light.held[kind] = kept and (Light.held[kind] or 0) + 1 or 0
    Light.schedule(Light.BURST_S, Light.flush)
end

--- At the end of a burst (never mid-drag): the firmware kept its value through HELD_STEPS changes in a row.
function Light.checkHeld(kind, after)
    if (Light.held[kind] or 0) < Light.HELD_STEPS or Light.held_told[kind] then return end
    Light.held_told[kind] = true
    local at = type(after) == "table" and tonumber(kind == "level" and after.level or after.warmth) or nil
    local auto = Light.auto()
    logger.info(string.format("CrossPlay LIGHT held: the firmware kept the %s at %s through %d changes in a row "
        .. "(automatic brightness: %s); telling the reader once", kind, tostring(at), Light.held[kind],
        auto == nil and "unknown" or auto ~= 0 and "on" or "off"))
    if Light.onHeld then
        local ok, err = pcall(Light.onHeld, kind, { at = at, steps = Light.held[kind], auto = auto })
        if not ok then logger.warn("CrossPlay LIGHT held notice failed:", err) end
    end
end

--- Wraps the power device's level and warmth setters with before/after logging. PocketBook only.
function Light.install(Device)
    if Light.installed then return false end
    if not (Device and Caps.has("light_probe", Device) and Device:hasFrontlight()) then return false end
    local powerd = Device:getPowerDevice()
    if not powerd then return false end
    Light.installed = true
    local set_level, set_warmth = powerd.setIntensityHW, powerd.setWarmthHW
    if set_level then
        powerd.setIntensityHW = function(pd, v)
            local before = Light.state()
            local r = set_level(pd, v)
            pcall(function()
                Light.logInventory()
                Light.record("level", v, before, Light.state())
            end)
            return r
        end
    end
    if set_warmth then
        powerd.setWarmthHW = function(pd, v)
            local before = Light.state()
            local r = set_warmth(pd, v)
            pcall(function()
                Light.logInventory()
                Light.record("warmth", v, before, Light.state())
            end)
            return r
        end
    end
    return true
end

--- Toasts that stayed on a PocketBook until the next touch, and the guard against it.
---
--- Asir, Dec 14: "the front light indicator when I press bottom left still stays until I press the screen or
--- change the page", and the same for warmth and brightness (one widget: KOReader's Notification, a toast).
--- A toast closes from a UIManager timer, two seconds after it is shown. On a PocketBook that timer does not
--- run in a quiet reader. KOReader turns InkView's auto-standby on (Device:setAutoStandby, sleep mode 1), and
--- InkView suspends the CPU after about two seconds without a touch, knowing nothing of KOReader's timers.
--- UIManager's clock (CLOCK_MONOTONIC) does not tick while suspended, so the timer waits for the next touch
--- (ffi/input_pocketbook.lua documents the suspend; the Verta's log of Dec 14 shows it: awake 11 s of a 15.6
--- minute lock). KOReader's auto-standby plugin holds standby back for only 1 s after an input (its "min"
--- delay; at 60 % battery or less not at all), less than the toast's 2 s: the reader fell asleep with the toast
--- on the page, and the next touch woke it and closed the toast. The earlier fix repainted the closing strip
--- in the "flashui" mode, but a close that never happens repaints nothing; and on a PocketBook "flashui" is
--- the same InkView PartialUpdate as "ui" (ffi/framebuffer_pocketbook.lua: only "full" calls FullUpdate).
---
--- Light.installToasts holds standby back while a toast with a timeout is on the screen
--- (UIManager:preventStandby when it is shown, UIManager:allowStandby once when it closes), so the timer runs
--- and the toast clears by itself; the closing strip is still repainted in the flashing mode. Class-wide, so the
--- front-light toggle, warmth, brightness and every other toast. PocketBook only, once per start.
function Light.installToasts(Device)
    Device = Device or require("device")
    local Notification = require("ui/widget/notification")
    local InfoMessage = require("ui/widget/infomessage")
    if Notification._crossplay_toasts and InfoMessage._crossplay_toasts then return false end
    if not Caps.has("pocketbook", Device) then return false end
    local UIManager = require("ui/uimanager")

    if not Notification._crossplay_toasts then
        Notification._crossplay_toasts = true
        local show, close = Notification.onShow, Notification.onCloseWidget
        Notification.onShow = function(self)
            local r = show(self)
            if self.timeout and not self._crossplay_standby_held then
                self._crossplay_standby_held = true
                UIManager:preventStandby()
            end
            return r
        end
        Notification.onCloseWidget = function(self)
            close(self)
            if self._crossplay_standby_held then
                self._crossplay_standby_held = nil
                pcall(UIManager.allowStandby, UIManager)
            end
            local dimen = self.frame and self.frame.dimen
            if dimen then
                UIManager:setDirty(nil, function() return "flashui", dimen end)
            end
        end
    end

    if not InfoMessage._crossplay_toasts then
        InfoMessage._crossplay_toasts = true
        local im_show, im_close = InfoMessage.onShow, InfoMessage.onCloseWidget
        InfoMessage.onShow = function(self)
            local needs_hold = (self.timeout ~= nil) or (self.show_delay ~= nil and self.invisible)
            local r = im_show(self)
            if needs_hold and not self._crossplay_standby_held then
                self._crossplay_standby_held = true
                UIManager:preventStandby()
            elseif not needs_hold and self._crossplay_standby_held then
                self._crossplay_standby_held = nil
                pcall(UIManager.allowStandby, UIManager)
            end
            return r
        end
        InfoMessage.onCloseWidget = function(self)
            local was_visible = not self.invisible and not self.no_refresh_on_close
            local dimen = self.movable and self.movable.dimen
            im_close(self)
            if self._crossplay_standby_held then
                self._crossplay_standby_held = nil
                pcall(UIManager.allowStandby, UIManager)
            end
            if was_visible and dimen then
                UIManager:setDirty(nil, function() return "flashui", dimen end)
            end
        end
    end

    logger.info("CrossPlay LIGHT toasts: standby is held while a toast or timed InfoMessage is up, its strip is flashed on close")
    return true
end

--- Routes "flashui" refreshes through InkView's PartialUpdateHQ on monochrome PocketBook screens so
--- closing toasts, InfoMessages, and menus do not leave ghosting behind without flashing the whole page.
function Light.installRegionalFlash(Device)
    Device = Device or require("device")
    if not Caps.has("pocketbook", Device) then return false end
    if Device.hasColorScreen and Device:hasColorScreen() then return false end
    local screen = Device.screen
    if not screen or screen._crossplay_regional_flash or not screen.refreshFlashUIImp then return false end

    local orig = screen.refreshFlashUIImp
    local function refreshFlashUI(fb, x, y, w, h, dither)
        local iv = inkview()
        local bb = fb and (fb.full_bb or fb.bb)
        if iv and iv.PartialUpdateHQ and bb then
            x, y, w, h = bb:getBoundedRect(x, y, w, h)
            x, y, w, h = bb:getPhysicalRect(x, y, w, h)
            if w > 0 and h > 0 then
                iv.PartialUpdateHQ(x, y, w, h)
                return
            end
        end
        return orig(fb, x, y, w, h, dither)
    end
    if jit and jit.off then jit.off(refreshFlashUI) end
    screen.refreshFlashUIImp = refreshFlashUI
    screen._crossplay_regional_flash = true
    logger.info("CrossPlay LIGHT regional flash: flashui uses PartialUpdateHQ")
    return true
end

--- Bookshelf's own quiet refreshes ("ui", InkView's PartialUpdate) left the old text of a list row on the Verta's
--- panel under the new one (Asir's photo, Dec 28: two titles and two page counts in one row of AMBOSS > Continue).
--- The framebuffer itself was right: headless, every page turn, a row repainted after Home and a book closed for
--- good match a full repaint pixel for pixel (tools/crossplay/shelfrepaint). So on a monochrome PocketBook whose
--- "flashui" is PartialUpdateHQ (installRegionalFlash above), the Bookshelf window's "ui" refreshes go out as
--- "flashui": the panel is cleaned without a flash. Its other modes, and every other window, are left alone.
function Light.installShelfRefresh(Device, UIManager)
    Device = Device or require("device")
    UIManager = UIManager or require("ui/uimanager")
    if not Caps.has("pocketbook", Device) then return false end
    if Device.hasColorScreen and Device:hasColorScreen() then return false end
    local screen = Device.screen
    if not (screen and screen._crossplay_regional_flash) then return false end
    if UIManager._crossplay_shelf_refresh then return false end
    local function clean(mode) if mode == "ui" then return "flashui" end return mode end
    local orig = UIManager.setDirty
    UIManager.setDirty = function(self, widget, refreshtype, refreshregion, refreshdither)
        if type(widget) == "table" and widget.name == "bookshelf" then
            if type(refreshtype) == "function" then
                local named = refreshtype
                refreshtype = function(...)
                    local mode, region, dither = named(...)
                    return clean(mode), region, dither
                end
            else
                refreshtype = clean(refreshtype)
            end
        end
        return orig(self, widget, refreshtype, refreshregion, refreshdither)
    end
    UIManager._crossplay_shelf_refresh = true
    logger.info("CrossPlay LIGHT shelf: Bookshelf's quiet refreshes use the regional flash (PartialUpdateHQ)")
    return true
end

--- The two front-light messages the reader sees.
---
--- Toggling said only "Frontlight enabled." / "Frontlight disabled.", so the level it came back to was
--- invisible (Asir, Dec 13: "it should tell me what level the brightness is"). The toggle now says the level
--- ("Frontlight 47") or "Frontlight off". How the toast clears is Light.installToasts, above.
---
--- Installed on a reader UI (PocketBook with a front light only), once per UI.
function Light.installNotices(ui)
    if not ui or ui._crossplay_light_notices then return false end
    local Device = require("device")
    if not (Caps.has("light_probe", Device) and Device:hasFrontlight()) then return false end
    local Notification = require("ui/widget/notification")
    ui._crossplay_light_notices = true

    local dl = ui.devicelistener
    local powerd = Device:getPowerDevice()
    if dl and dl.onToggleFrontlight and powerd then
        local function toggle(self)
            local cb = function()
                local text
                if powerd:isFrontlightOn() then
                    local s = Light.state()
                    local level = s and tonumber(s.level)
                    if not level or level < 0 then level = powerd:frontlightIntensity() end
                    text = string.format(_("Frontlight %d"), level)
                else
                    text = _("Frontlight off")
                end
                Notification:notify(text)
            end
            if not powerd:toggleFrontlight(cb) then
                Notification:notify(_("Frontlight unchanged."))
            end
            powerd:updateResumeFrontlightState()
            return true
        end
        dl.onToggleFrontlight = toggle
        logger.info("CrossPlay LIGHT toggle notice: shows the level")
    end
    -- Normally done at start (main.lua); a no-op when it already is.
    Light.installToasts(Device)
    return true
end

--- A fixed test sequence. `wait(seconds, fn)` schedules fn; `done(summary)` gets a short verdict.
function Light.test(Device, wait, done)
    local powerd = Device:getPowerDevice()
    local start = Light.state() or {}
    Light.lines = 0
    Light.logInventory(true)
    logger.info("CrossPlay LIGHT test start: " .. Light.fmt(start) .. " koreader_level=" .. tostring(powerd.fl_intensity))
    local seen_levels = {}
    local function record(label)
        local s = Light.state() or {}
        seen_levels[#seen_levels + 1] = s.level
        logger.info(string.format("CrossPlay LIGHT test %s: %s", label, Light.fmt(s)))
    end
    local steps = {
        function() powerd:setIntensity(10) end, function() record("after level 10") end,
        function() powerd:setIntensity(80) end, function() record("after level 80") end,
        function()
            local iv = inkview()
            if iv then pcall(function() iv.SetFrontlightEnabled(1); iv.SetFrontlightState(30) end) end
        end, function() record("after raw SetFrontlightState(30)") end,
    }
    if Device:hasNaturalLight() then
        table.insert(steps, function() powerd:setWarmth(0, true) end)
        table.insert(steps, function() record("after warmth 0") end)
        table.insert(steps, function() powerd:setWarmth(100, true) end)
        table.insert(steps, function() record("after warmth 100") end)
    end
    local i = 0
    local function nextStep()
        i = i + 1
        if i > #steps then
            -- Put back what was there; a fixed-level firmware leaves this a no-op anyway.
            pcall(function()
                if type(start.level) == "number" and start.level > 0 then powerd:setIntensity(start.level) end
                if type(start.warmth) == "number" and start.warmth >= 0 and Device:hasNaturalLight() then
                    powerd:setWarmth(start.warmth, true)
                end
            end)
            local moved = false
            for _, v in ipairs(seen_levels) do
                if v ~= start.level then moved = true end
            end
            local verdict = moved and "the firmware reports the level changing" or "the firmware reports the same level every time"
            logger.info("CrossPlay LIGHT test end: " .. verdict)
            -- What the reader is shown. A level that never moves is PocketBook's automatic light (brightness
            -- and SMARTlight follow its hourly schedule) holding it: Verta manual, firmware 6.12, "Frontlight".
            local shown = moved and _("the light level changes as it should.")
                or _("the light level never changed.\n\nPocketBook's automatic light is probably on, and it keeps setting the brightness itself. Leave KOReader, swipe down from the top of the screen, and in the light panel turn the automatic switch off. Then the brightness slider here works.")
            if done then done(verdict, shown) end
            return
        end
        local ok, err = pcall(steps[i])
        if not ok then logger.warn("CrossPlay LIGHT test step " .. i .. " failed: " .. tostring(err)) end
        wait(i % 2 == 1 and 1.5 or 0.2, nextStep)
    end
    nextStep()
end

return Light
