-- The Wallpapers app's pictures on KOReader's own sleep screen (Kobo and the other readers where KOReader draws
-- it), the way the Verta's lock draws them (verta_lock.lua, Lock:showScreen): a see-through picture goes over
-- the page without turning the screen, in landscape from the landscape copies (.sleep-wide), and an opaque one
-- fills the screen upright however the reader is held. KOReader's own sleep screen turns the screen to portrait
-- and fills behind every picture with black or white, so a see-through picture showed a solid background
-- (Asir, Dec 30, on a Kobo Libra Colour: "It's not the see through thing I liked on my verta").
--
-- Only for pictures from the app (screensaver_type random_image, screensaver_dir .../wallpapers/.sleep) and only
-- for an ordinary sleep. Every other sleep screen, power off and reboot, and any error here, are KOReader's own.
-- What is shown is KOReader's ScreenSaverWidget, so waking, screensaver_delay, taps, keys and the exit gesture
-- work as with its own sleep screen.
local Device = require('device')
local UI = require('ui/uimanager')
local BB = require('ffi/blitbuffer')
local lfs = require('libs/libkoreader-lfs')
local logger = require('logger')
local time = require('ui/time')
local Lock = require('verta_lock')
local Screen = Device.screen

local WallpaperSleep = {}

local APP = '/wallpapers/.sleep'

--- The app's sleep folder when it is what the sleep screen is set to, else nil.
local function appDir()
    if G_reader_settings:readSetting('screensaver_type') ~= 'random_image' then return end
    local dir = G_reader_settings:readSetting('screensaver_dir')
    if type(dir) == 'string' and dir:sub(-#APP) == APP then return dir end
end

local function under(file, dir) return type(file) == 'string' and file:sub(1, #dir + 1) == dir .. '/' end

--- Screensaver:setup picks the picture. Held in landscape it picks from the landscape copies instead, as the
--- Verta's lock does: a picture made for portrait only has no copy there.
function WallpaperSleep.setup(screensaver, orig, event, ...)
    screensaver.crossplay_wide = nil
    local dir = not event and not Lock.device and appDir() -- the direct-boot lock does this itself
    local wide = dir and Screen:getWidth() > Screen:getHeight() and dir .. '-wide'
    if not wide or lfs.attributes(wide, 'mode') ~= 'directory' then return orig(screensaver, event, ...) end
    G_reader_settings:saveSetting('screensaver_dir', wide)
    local ok, err = pcall(orig, screensaver, event, ...)
    G_reader_settings:saveSetting('screensaver_dir', dir)
    if not ok then error(err, 0) end
    screensaver.crossplay_wide = wide
end

--- Night mode inverts the whole screen at the end, so the art is inverted beforehand, pixel by pixel where it
--- is drawn (premultiplied: alpha - colour). ImageWidget's own way inverts its whole rectangle, which would turn
--- the page under the clear areas back into a day page.
local function forNight(image)
    local out = image:copy()
    local ffi = require('ffi')
    local p = ffi.cast('uint8_t*', out.data)
    for y = 0, out.h - 1 do
        local row = p + y * out.stride
        for i = 0, out.w * 4 - 4, 4 do
            local a = row[i + 3]
            for k = i, i + 2 do row[k] = row[k] < a and a - row[k] or 0 end -- (rounding after scaling)
        end
    end
    return out
end

--- What to draw for the picture setup() chose: (kind, canvas or nil, description), or nil for KOReader's own.
function WallpaperSleep.picture(screensaver)
    local dir = not Lock.device and appDir()
    if not dir or screensaver.screensaver_type ~= 'random_image' or (screensaver.prefix or '') ~= '' then return end
    local status = package.loaded['shelf/lib/sleepstatus']
    if status and status.state().keep then return end -- Sign: its page is the sleep screen
    local file, wide = screensaver.image_file, screensaver.crossplay_wide
    local w, h = Screen:getWidth(), Screen:getHeight()
    if wide and not under(file, wide) then
        return 'kept', nil, 'chosen set has no landscape copy; portrait only (the page stays)'
    end
    if not under(file, wide or dir) then return end
    local t0 = time.monotonic()
    local image, how = Lock.overlayPicture(file, w, h, false)
    if image then
        return 'seethrough', image, string.format('%s see-through over the page (%s, %d ms)', file, how,
            time.to_ms(time.monotonic() - t0))
    end
    -- Opaque: in portrait KOReader's own sleep screen draws it; in landscape that would turn the screen.
    -- On a BGR screen (a colour Kobo) a JPEG is drawn here too: KOReader's JPEG reader would swap its red and blue.
    local swapped = Device:hasBGRFrameBuffer() and file:lower():match('%.jpe?g$')
    if w > h or swapped then
        local filled = Lock.fillPicture(file, w, h)
        if filled then return 'filled', filled, file .. ' filling the screen (opaque)' end
    end
end

--- The tail of Screensaver:show with our picture in place of its widget. Returns false to leave it to KOReader.
function WallpaperSleep.show(screensaver)
    if not screensaver.ui then return false end
    local kind, image, what = WallpaperSleep.picture(screensaver)
    if not kind then return false end

    local ScreenSaverWidget = require('ui/widget/screensaverwidget')
    local Geom = require('ui/geometry')
    local child
    if image then
        local night = Screen.night_mode
        child = require('ui/widget/imagewidget'):new{
            image = night and forNight(image) or image,
            -- the see-through canvas is cached by the lock's code; the other two are made for this sleep
            image_disposable = night or kind == 'filled',
            original_in_nightmode = false,
            alpha = true,
            width = Screen:getWidth(),
            height = Screen:getHeight(),
        }
        if night and kind == 'filled' then image:free() end
    else
        child = require('ui/widget/widget'):new{ dimen = Geom:new{ x = 0, y = 0, w = 0, h = 0 } }
    end
    local with_gesture_lock = Device:isTouchDevice() and G_reader_settings:readSetting('screensaver_delay') == 'gesture'
    local widget = ScreenSaverWidget:new{
        widget = child,
        background = nil,
        -- false: the page is painted under it
        covers_fullscreen = kind == 'filled',
    }
    widget.modal = true
    widget.dithered = true
    widget._kinda_lock = true -- Kinda's time, date and quote stay off these, as on the Verta
    local lock_widget = with_gesture_lock
        and require('ui/widget/screensaverlockwidget'):new{ ui = screensaver.ui } or nil

    Device.screen_saver_mode = true
    Device.orig_rotation_mode = nil -- nothing was turned
    UI:setIgnoreTouchInput(false)
    screensaver.screensaver_widget, screensaver.screensaver_lock_widget = widget, lock_widget
    UI:show(widget, 'full')
    local flashes = G_reader_settings:readSetting('screensaver_extra_flash_count', 0)
    if flashes > 0 and screensaver.flashBlack then
        local delay_ms = G_reader_settings:readSetting('screensaver_extra_flash_delay', 1000)
        Device.screensaver_suspend_wait_timeout = Device:getScreensaverSuspendWaitTimeout(flashes, delay_ms)
        screensaver.bb_copy = Screen.bb:copy()
        for i = 1, flashes do
            UI:scheduleIn(0.5 + (i - 1) * (delay_ms / 1000), screensaver.flashBlack, screensaver, i == flashes)
        end
    elseif lock_widget then
        UI:show(lock_widget)
    end
    logger.info('CrossPlay WALLPAPER SLEEP: ' .. what)
    return true
end

--- Once, on a reader whose sleep screen KOReader draws.
function WallpaperSleep.install()
    local Screensaver = require('ui/screensaver')
    if Screensaver.crossplay_wallpapers then return false end
    Screensaver.crossplay_wallpapers = true
    local setup, show = Screensaver.setup, Screensaver.show
    Screensaver.setup = function(self, ...) return WallpaperSleep.setup(self, setup, ...) end
    Screensaver.show = function(self, ...)
        local ok, done = pcall(WallpaperSleep.show, self)
        if ok and done then return end
        if not ok then logger.warn('CrossPlay WALLPAPER SLEEP failed, KOReader draws it:', done) end
        return show(self, ...)
    end
    return true
end

return WallpaperSleep
