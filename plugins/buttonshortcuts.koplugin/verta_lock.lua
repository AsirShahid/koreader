-- Direct boot only. On multitasking InkView 6.12, LockDevice and iv_keylock_timer
-- both send REQ_KEYLOCK. Without the desktop this can go unanswered. Keep the
-- normal InkView event loop (and its CPU standby), lock only KOReader input,
-- and never inhibit the Menu key: it is the Verta's wake button.
-- What the lock shows (the same picture choice the reader had before, now that the firmware
-- cannot draw it): KOReader's own sleep screen when one is set (the Wallpapers app writes it),
-- else the firmware's lock picture drawn over the page, else KOReader's Sleeping message.
local UI = require('ui/uimanager')
local Widget = require('ui/widget/container/widgetcontainer')
local ImageWidget = require('ui/widget/imagewidget')
local Geom = require('ui/geometry')
local BB = require('ffi/blitbuffer')
local lfs = require('libs/libkoreader-lfs')
local logger = require('logger')
local time = require('ui/time')
local _ = require('gettext')
local Lock = {
    -- Where PocketBook keeps the lock picture: the user-area copy (what the Pokemon pack and
    -- similar packs replace) first, then the firmware's own folders.
    firmware_dirs = { '/mnt/ext1/system/resources/Line', '/ebrmain/system/resources/Line',
                      '/ebrmain/resources/Line', '/ebrmain/themes/Line' },
}

local function now() return time.boottime_or_realtime() end

-- Read only the stock choice. Accept either an index or literal minutes;
-- fall back to ten minutes if the value isn't available.
function Lock.interval(choice)
    if choice == 0 then return 0 end
    if choice == 1 or choice == 5 then return 300 end
    return 600
end

local function choice()
    local f = io.open('/mnt/ext1/system/config/global.cfg', 'r')
    if not f then return end
    local value
    for line in f:lines() do
        value = line:match('^%s*keylock%s*=%s*(%d+)%s*$')
        if value then break end
    end
    f:close()
    return tonumber(value)
end

--- The firmware picture for this orientation, or nil.
function Lock:firmwarePicture(landscape)
    local name = landscape and 'taskmgr_lock_background_landscape.bmp' or 'taskmgr_lock_background.bmp'
    for _, dir in ipairs(self.firmware_dirs) do
        local path = dir .. '/' .. name
        if lfs.attributes(path, 'mode') == 'file' then return path end
    end
end

-- The firmware draws the picture over the page, with #808040 left transparent. Decode it once
-- (cached by path, size and time) into an image whose alpha is 0 there, so ImageWidget can
-- blend it over whatever the screen holds.
local keyed_cache = {}
local function keyedPicture(path, w, h)
    local attr = lfs.attributes(path) or {}
    local stamp = path .. ':' .. tostring(attr.size) .. ':' .. tostring(attr.modification) .. ':' .. w .. 'x' .. h
    if keyed_cache.stamp == stamp then return keyed_cache.image end
    local RenderImage = require('ui/renderimage')
    local src = RenderImage:renderImageFile(path, false)
    if not src then return nil end
    if src:getWidth() ~= w or src:getHeight() ~= h then
        src = RenderImage:scaleBlitBuffer(src, w, h, true)
    end
    local out = BB.new(w, h, BB.TYPE_BBRGB32)
    local clear = BB.ColorRGB32(0, 0, 0, 0)
    for y = 0, h - 1 do
        for x = 0, w - 1 do
            local c = src:getPixel(x, y):getColorRGB32()
            if math.abs(c.r - 0x80) <= 3 and math.abs(c.g - 0x80) <= 3 and math.abs(c.b - 0x40) <= 3 then
                out:setPixel(x, y, clear)
            else
                out:setPixel(x, y, BB.ColorRGB32(c.r, c.g, c.b, 0xFF))
            end
        end
    end
    src:free()
    if keyed_cache.image then keyed_cache.image:free() end
    keyed_cache.stamp, keyed_cache.image = stamp, out
    return out
end

local function step(fn, ...)
    local ok, result = pcall(fn, ...)
    if not ok then logger.warn('ButtonShortcuts LOCAL LOCK:', result); return end
    return result
end

--- The touch panel switch, or nil. PocketBook's own lock turns the panel off
-- (hw_set_keylock calls hw_touch_enable); InkView exports the same switch as
-- TouchScreenEnable / IsTouchScreenEnabled (inkview.h, SDK 6.12). Keys are not
-- affected, so power always wakes. Missing library or symbol (desktop, older
-- firmware): nil, and the lock keeps the panel as it is.
function Lock:touchSwitch()
    if self.touch_api == nil then
        local ok, api = pcall(function()
            local ffi = require('ffi')
            local inkview = require('ffi/inkview')
            pcall(ffi.cdef, 'int TouchScreenEnable(bool onOff); bool IsTouchScreenEnabled(void);')
            local set, get = inkview.TouchScreenEnable, inkview.IsTouchScreenEnabled
            return { set = function(on) return set(on) end, get = function() return get() end }
        end)
        self.touch_api = ok and api or false
    end
    return self.touch_api or nil
end

--- Draws the sleep screen. Returns its kind ('screensaver', 'firmware' or 'koreader') and a
-- description for the log.
function Lock:showScreen()
    local Screensaver = require('ui/screensaver')
    local kind = G_reader_settings:readSetting('screensaver_type')
    if kind and kind ~= 'disable' then
        Screensaver:setup()
        Screensaver:show()
        local dir = G_reader_settings:readSetting('screensaver_dir') or ''
        local app = kind == 'random_image' and dir:sub(-#'/wallpapers/.sleep') == '/wallpapers/.sleep'
        return 'screensaver', (app and 'wallpapers ' or ('KOReader sleep screen ' .. kind .. ' '))
            .. tostring(Screensaver.image_file or '')
    end
    local screen = self.device.screen
    local w, h = screen:getWidth(), screen:getHeight()
    local path = self:firmwarePicture(w > h)
    if path then
        local t0 = time.monotonic()
        local ok, image = pcall(keyedPicture, path, w, h)
        if ok and image then
            local overlay = Widget:new{
                dimen = Geom:new{ x = 0, y = 0, w = w, h = h },
                ImageWidget:new{ image = image, image_disposable = false, alpha = true, width = w, height = h },
            }
            overlay.modal = true
            self.overlay = overlay
            UI:show(overlay, 'full')
            return 'firmware', string.format('firmware %s (%d ms)', path, time.to_ms(time.monotonic() - t0))
        end
        logger.warn('ButtonShortcuts LOCAL LOCK: could not draw', path, ok and '' or image)
    end
    Screensaver:setup()
    Screensaver:show()
    return 'koreader', G_reader_settings:isTrue('screensaver_show_message') and 'KOReader message'
        or 'KOReader message (off: page left as is)'
end

function Lock:enter(label)
    if self.locked then return end
    local device = self.device
    local gap = now() - self.last
    self.locked, self.started, self.mono = true, now(), time.monotonic()
    self.core.reset()
    step(device.input.resetState, device.input)
    local pd = device:getPowerDevice()
    self.light = step(pd.frontlightIntensity, pd)
    if self.light and self.light > 0 then step(pd.setIntensityHW, pd, 0) end
    -- Flush reading position and use the same sync and Wi-Fi policies as sleep.
    -- false keeps key delivery enabled, unlike PocketBookPowerD:beforeSuspend().
    local touch = self:touchSwitch()
    self.touch_off = touch ~= nil and step(touch.set, false) ~= nil
    local ok, kind, what = pcall(self.showScreen, self)
    if not ok then logger.warn('ButtonShortcuts LOCAL LOCK: sleep screen failed:', kind) end
    self.visual_kind = ok and kind or nil
    step(device._beforeSuspend, device, false)
    -- One line a hardware check can read: what asked, how long the reader had been quiet,
    -- the light as it was, and the wall-minus-monotonic offset (near zero while awake,
    -- hours after a standby, so it shows whether the device was asleep just before).
    logger.info(string.format('ButtonShortcuts LOCAL LOCK: %s; %d s since input; light was %s (turned off); %s; clock offset %+.1f s; screen: %s',
        label, math.max(0, math.floor(time.to_s(gap))), tostring(self.light),
        self.touch_off and 'touch panel off' or (touch and 'touch panel unchanged (switch failed)' or 'touch panel unchanged (no switch)'),
        now() - time.monotonic(), ok and tostring(what) or 'none (failed)'))
end

function Lock:wake(key_name)
    local device = self.device
    self.locked, self.down, self.last = false, nil, now()
    local pd = device:getPowerDevice()
    if self.light and self.light > 0 then step(pd.setIntensityHW, pd, self.light) end
    local touch_back = false
    if self.touch_off then
        local touch = self:touchSwitch()
        touch_back = touch ~= nil and step(touch.set, true) ~= nil
        self.touch_off = false
    end
    step(device.input.resetState, device.input)
    if self.overlay then
        step(UI.close, UI, self.overlay)
        self.overlay = nil
    elseif self.visual_kind then
        local Screensaver = require('ui/screensaver')
        step(Screensaver.close, Screensaver)
    end
    self.visual_kind = nil
    step(device._afterResume, device, false)
    UI:setDirty('all', 'full')
    local elapsed = self.last - self.started
    logger.info(string.format('ButtonShortcuts LOCAL WAKE: %s; %.1f s locked, about %.1f s CPU standby; light %s restored%s',
        key_name or 'power', time.to_s(elapsed), math.max(0, time.to_s(elapsed - (time.monotonic() - self.mono))),
        tostring(self.light), touch_back and '; touch panel on' or ''))
end

function Lock:consume(handler, event)
    local key = handler == 'onKeyPress' or handler == 'onKeyRelease' or handler == 'onKeyRepeat'
    local input = key or handler == 'onGesture' or handler == 'onGenericInput'
    if not self.locked then
        if input then
            -- An input this close to the timer resetting it is the useful case: it proves the
            -- idle clock was running and nothing else was holding the screen awake.
            local left = self:remaining()
            if left and left < time.s(30) then
                logger.info(string.format('ButtonShortcuts LOCAL IDLE: %s %d s before the lock reset it', handler, math.floor(time.to_s(left))))
            end
            self.last = now()
        end
        return false
    end
    if key and event.args and event.args[1] and event.args[1].key == 'Menu' then
        if handler == 'onKeyPress' then self.down = now() end
        if handler == 'onKeyRelease' then
            local down = self.down
            self.down = nil
            if down and now() - down < time.ms(1500) then
                self:wake((event.args[1].key or 'power') .. ' key')
            end
        end
    end
    return input or handler == 'onSetRotationMode' or handler == 'onRequestSuspend'
end

function Lock:remaining()
    if self.locked or self.background or self.idle_s == 0 then return end
    return self.last + time.s(self.idle_s) - now()
end

function Lock.install(core, device)
    local setting = choice()
    Lock.device, Lock.core, Lock.last = device, core, now()
    Lock.idle_s = Lock.interval(setting)
    logger.info('ButtonShortcuts LOCAL LOCK: direct boot; keylock', setting or 'unknown', 'idle seconds', Lock.idle_s)
    -- A crash or forced restart while locked can leave the panel off; turn it back on.
    local touch = Lock:touchSwitch()
    if touch and step(touch.get) == false and step(touch.set, true) ~= nil then
        logger.info('ButtonShortcuts LOCAL LOCK: touch panel was off at start; turned on')
    end
    -- KOReader's scheduleIn clock stops during standby. Bound the existing
    -- PocketBook input wait instead and compare CLOCK_BOOTTIME on return, before
    -- dispatching even the first tap. InkView already wakes for its keylock timer.
    -- No polling job, additional alarm or background process.
    local input = device.input
    local wait = input.waitEvent
    input.waitEvent = function(this, start, deadline)
        local left = Lock:remaining()
        if left then
            local bound = math.max(0, left)
            if bound > 0 and bound < time.s(2) then
                logger.info(string.format('ButtonShortcuts LOCAL IDLE: input wait shortened to %.1f s of the %d s lock timer',
                    time.to_s(bound), Lock.idle_s))
            end
            deadline = math.min(deadline or math.huge, start + bound)
        end
        local events = wait(this, start, deadline)
        if events then
            for _, event in ipairs(events) do
                if event == 'Suspend' then Lock.background = true end
                if event == 'Resume' then Lock.background, Lock.last = false, now() end
            end
        end
        left = Lock:remaining()
        if left and left <= 0 then
            Lock.last = now()
            step(core.sleepNow, 'idle ' .. Lock.idle_s .. ' s')
        end
        return events
    end
    return Lock
end

return Lock
