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

-- Pictures drawn over the page. The firmware draws its lock picture over the page with #808040 left
-- transparent; a Wallpapers picture with transparent PNG pixels or that key colour is drawn the same way
-- (Asir, Dec 14: "how can I make the pokemon one or ones like it transparent"). The result is a canvas the
-- size of the screen, alpha 0 wherever the page shows, the picture fitted upright and centred in the
-- orientation the reader is held in (never turned), for ImageWidget to blend over the page.
Lock.SEE_THROUGH_MIN = 0.02 -- share of sampled pixels that must be clear for "see-through"

-- A colour Kobo's framebuffer is BGR: KOReader has MuPDF decode into that order (red and blue change places in
-- the buffer), while its own JPEG and GIF readers do not, and show those files with the two swapped. So on such a
-- screen every picture goes through MuPDF. Elsewhere (the Verta) this is RenderImage:renderImageFile as before.
local function bgr()
    local ok, Device = pcall(require, 'device')
    return ok and Device.hasBGRFrameBuffer ~= nil and Device:hasBGRFrameBuffer() == true
end

function Lock.decode(path)
    local RenderImage = require('ui/renderimage')
    if bgr() then
        local f = io.open(path, 'rb')
        if f then
            local data = f:read('*a')
            f:close()
            local image = data and #data > 0 and RenderImage:renderImageDataWithMupdf(data, #data)
            if image then return image end
        end
    end
    return RenderImage:renderImageFile(path, false)
end

local function isKey(c, swapped)
    local r, b = c.r, c.b
    if swapped then r, b = b, r end
    return math.abs(r - 0x80) <= 3 and math.abs(c.g - 0x80) <= 3 and math.abs(b - 0x40) <= 3
end

--- Shares of a sample grid that are transparent (alpha below half) and key coloured.
local function clearShares(bb)
    local w, h = bb:getWidth(), bb:getHeight()
    local stride = math.max(1, math.floor(math.min(w, h) / 64))
    local n, clear, keyed = 0, 0, 0
    local swapped = bgr()
    for y = 0, h - 1, stride do
        for x = 0, w - 1, stride do
            local c = bb:getPixel(x, y):getColorRGB32()
            n = n + 1
            if c.alpha < 128 then clear = clear + 1 elseif isKey(c, swapped) then keyed = keyed + 1 end
        end
    end
    return clear / n, keyed / n
end

-- A see-through picture is drawn as large as its art allows. It grows from "fits inside the screen" toward
-- "covers the screen" until its main art just fits, and rests on the bottom edge; nothing of that art is cut.
-- The main art is the run of rows (or columns) holding the most ink, clear stretches shorter than ART_GAP
-- joined, plus any other run at least ART_SIDE of it; a small separate piece (Snorlax's corner of leaves) is
-- trimmed instead. The four Pokemon pictures are portrait art under a clear top, so in landscape Bulbasaur
-- spans the whole width, the starters and Abra nearly (1392 and 1384 of 1448), and Snorlax, a tall scene, as
-- wide as its ears to its flowers allow (1127, was 794): before, the whole canvas was fitted inside the
-- screen, which made every one of them 74 percent in landscape (Asir, Dec 14: "Wallpapers should fit the
-- screen properly ... fine portrait and bad landscape, like the Snorlax one I'm using rn").
Lock.ART_LINE = 0.02 -- a line with less art than this share of its length is clear
Lock.ART_GAP = 0.03  -- clear stretches shorter than this share of the picture do not split the art
Lock.ART_SIDE = 0.2  -- another run of art with at least this share of the largest one's ink is kept too

--- Placement of a see-through sw x sh picture on a w x h screen: (s, axis, first, n) = the scale, the axis it is
-- trimmed on ('rows' or 'cols', nil when nothing is trimmed), the first source line shown on it (0-based) and
-- how many. counts[i] = art pixels in source line i (1-based) along that axis (rows when w / sw > h / sh).
function Lock.artPlacement(sw, sh, w, h, counts)
    local fit, cover = math.min(w / sw, h / sh), math.max(w / sw, h / sh)
    if cover - fit < 1e-9 or not counts then return fit, nil, 0, nil end
    local rows = w / sw > h / sh
    local L, across, E = rows and sh or sw, rows and sw or sh, rows and h or w
    local runs, a, last = {}, nil, nil
    local minc, gap = across * Lock.ART_LINE, L * Lock.ART_GAP
    for i = 1, L do
        if (counts[i] or 0) >= minc then
            if a and i - last > gap then runs[#runs + 1] = { a, last }; a = nil end
            a = a or i
            last = i
        end
    end
    if a then runs[#runs + 1] = { a, last } end
    if #runs == 0 then return fit, nil, 0, nil end
    local sums, most = {}, 0
    for k, r in ipairs(runs) do
        local t = 0
        for i = r[1], r[2] do t = t + counts[i] end
        sums[k], most = t, math.max(most, t)
    end
    local first, final -- 0-based source lines of the art
    for k, r in ipairs(runs) do
        if sums[k] >= most * Lock.ART_SIDE then
            first = math.min(first or r[1] - 1, r[1] - 1)
            final = math.max(final or r[2] - 1, r[2] - 1)
        end
    end
    local s = math.max(fit, math.min(cover, E / (final - first + 1)))
    local n = math.min(L, math.floor(E / s + 0.5))
    if n >= L then return s, nil, 0, nil end
    -- The window holding the art: as low as it goes (rows: scenes rest on the ground), else centred.
    local st = rows and (L - n) or math.floor((L - n) / 2)
    st = math.max(final + 1 - n, math.min(first, st))
    st = math.max(0, math.min(L - n, st))
    return s, rows and 'rows' or 'cols', st, n
end

--- Art pixels per source row (or column) of an RGB32 picture: alpha at least half, every 2nd pixel across.
local function artCounts(bb, rows)
    local ffi = require('ffi')
    local sw, sh = bb:getWidth(), bb:getHeight()
    local p, stride = ffi.cast('uint8_t*', bb.data), bb.stride
    local out = {}
    if rows then
        for y = 0, sh - 1 do
            local row, n = p + y * stride, 0
            for x = 0, sw - 1, 2 do if row[x * 4 + 3] >= 128 then n = n + 2 end end
            out[y + 1] = n
        end
    else
        for x = 1, sw do out[x] = 0 end
        for y = 0, sh - 1, 2 do
            local row = p + y * stride
            for x = 0, sw - 1 do if row[x * 4 + 3] >= 128 then out[x + 1] = out[x + 1] + 2 end end
        end
    end
    return out
end

local picture_cache = {}  -- one canvas: { stamp, image, how }
local opaque_seen = {}    -- stamps of pictures already found opaque (no second decode)

--- (canvas, how) for `path` on a w x h screen, or nil when the picture has no see-through areas.
-- `keyed` (the firmware pictures) treats #808040 as clear whatever its share.
function Lock.overlayPicture(path, w, h, keyed)
    local attr = lfs.attributes(path) or {}
    local stamp = path .. ':' .. tostring(attr.size) .. ':' .. tostring(attr.modification) .. ':' .. w .. 'x' .. h
    if picture_cache.stamp == stamp then return picture_cache.image, picture_cache.how end
    if opaque_seen[stamp] then return nil end
    local RenderImage = require('ui/renderimage')
    local src = Lock.decode(path)
    if not src then return nil end
    local clear, key = clearShares(src)
    local use_key = keyed or key >= Lock.SEE_THROUGH_MIN
    if not use_key and clear < Lock.SEE_THROUGH_MIN then
        src:free()
        opaque_seen[stamp] = true
        return nil
    end
    local how = clear >= Lock.SEE_THROUGH_MIN and 'transparent pixels' or '#808040'
    if use_key then
        -- Key colour to alpha before any scaling, so the edges blend instead of fringing olive.
        local sw, sh = src:getWidth(), src:getHeight()
        local out = BB.new(sw, sh, BB.TYPE_BBRGB32)
        local none = BB.ColorRGB32(0, 0, 0, 0)
        local swapped = bgr()
        for y = 0, sh - 1 do
            for x = 0, sw - 1 do
                local c = src:getPixel(x, y):getColorRGB32()
                if isKey(c, swapped) then out:setPixel(x, y, none) else out:setPixel(x, y, c) end
            end
        end
        src:free()
        src = out
    elseif src:getType() ~= BB.TYPE_BBRGB32 then
        local out = BB.new(src:getWidth(), src:getHeight(), BB.TYPE_BBRGB32)
        out:blitFrom(src, 0, 0, 0, 0, src:getWidth(), src:getHeight())
        src:free()
        src = out
    end
    local sw, sh = src:getWidth(), src:getHeight()
    local rows = w / sw > h / sh
    local counts = math.abs(w / sw - h / sh) > 1e-9 and artCounts(src, rows) or nil
    local s, axis, first, n = Lock.artPlacement(sw, sh, w, h, counts)
    local fw, fh
    if axis then
        -- Only the window that is shown is scaled: the lines outside it are clear or a trimmed side piece.
        local win = BB.new(rows and sw or n, rows and n or sh, BB.TYPE_BBRGB32)
        if rows then win:blitFrom(src, 0, 0, 0, first, sw, n) else win:blitFrom(src, 0, 0, first, 0, n, sh) end
        src:free()
        src = win
        fw = rows and math.min(w, math.max(1, math.floor(sw * s + 0.5))) or w
        fh = rows and h or math.min(h, math.max(1, math.floor(sh * s + 0.5)))
    else
        fw, fh = math.max(1, math.floor(sw * s + 0.5)), math.max(1, math.floor(sh * s + 0.5))
    end
    if fw ~= src:getWidth() or fh ~= src:getHeight() then src = RenderImage:scaleBlitBuffer(src, fw, fh, true) end
    how = string.format('%s, %dx%d', how, fw, fh)
    Lock.last_place = { s = s, axis = axis, first = first, n = n, w = fw, h = fh }
    local canvas = src
    if fw ~= w or fh ~= h then
        canvas = BB.new(w, h, BB.TYPE_BBRGB32)
        -- BB:fill keeps the alpha byte on RGB32; zero all four bytes so the margins are clear.
        require('ffi').fill(canvas.data, canvas.stride * canvas.h, 0)
        canvas:blitFrom(src, math.floor((w - fw) / 2), math.floor((h - fh) / 2), 0, 0, fw, fh)
        src:free()
    end
    if picture_cache.image then picture_cache.image:free() end
    picture_cache.stamp, picture_cache.image, picture_cache.how = stamp, canvas, how
    return canvas, how
end

--- An opaque picture filling a w x h screen in the orientation the reader is held in (centre-cropped):
-- a canvas for showOverlay, or nil. KOReader's own sleep screen turns the screen upright before it draws
-- a picture, so a reader holding the Verta in landscape saw the picture on its side (Asir, Dec 15: the
-- framed print in landscape). Every picture drawn here keeps the rotation.
function Lock.fillPicture(path, w, h)
    local RenderImage = require('ui/renderimage')
    local ok, src = pcall(Lock.decode, path)
    if not ok or not src then return nil end
    if src:getType() ~= BB.TYPE_BBRGB32 then
        local rgb = BB.new(src:getWidth(), src:getHeight(), BB.TYPE_BBRGB32)
        rgb:blitFrom(src, 0, 0, 0, 0, src:getWidth(), src:getHeight())
        src:free()
        src = rgb
    end
    local sw, sh = src:getWidth(), src:getHeight()
    local s = math.max(w / sw, h / sh)
    local fw, fh = math.max(1, math.floor(sw * s + 0.5)), math.max(1, math.floor(sh * s + 0.5))
    if fw ~= sw or fh ~= sh then
        local scaled = RenderImage:scaleBlitBuffer(src, fw, fh, true)
        src:free()
        src = scaled
    end
    local canvas = BB.new(w, h, BB.TYPE_BBRGB32)
    canvas:blitFrom(src, 0, 0, math.floor((fw - w) / 2), math.floor((fh - h) / 2), w, h)
    src:free()
    return canvas
end

local function step(fn, ...)
    local ok, result = pcall(fn, ...)
    if not ok then logger.warn('ButtonShortcuts LOCAL LOCK:', result); return end
    return result
end

-- What apps leave for the sleep screen (shelf/lib/sleepstatus.lua, CrossPlay 0.4): Sign keeps its page as the
-- sleep screen; Pomodoro leaves a line ("Focus ends 3:25 PM") drawn in a band at the bottom, and the lock wakes
-- the reader when that line changes ("Focus done at 3:25 PM") to redraw it; a running timer holds off the idle
-- lock. Read from package.loaded only, never required: without the shelf the lock is as before. The apps write
-- it when their state changes; nothing here calls into an app.
Lock.wall = os.time -- the clock the apps' times are in; tests replace it

function Lock:status()
    local S = package.loaded['shelf/lib/sleepstatus']
    if type(S) ~= 'table' or type(S.state) ~= 'function' then return nil end
    local ok, st = pcall(S.state, Lock.wall())
    return ok and type(st) == 'table' and st or nil
end

local function linesText(st)
    return st and type(st.lines) == 'table' and #st.lines > 0 and table.concat(st.lines, '\n') or nil
end

--- The band's frame and where it goes; never smaller than `min` (the band it replaces), so a redraw covers the
-- old band whole and nothing under the lock is repainted (the page there may have moved on; e-ink would show
-- pieces of it around the band).
function Lock:bandFrame(text, min)
    local Font = require('ui/font')
    local TextWidget = require('ui/widget/textwidget')
    local VerticalGroup = require('ui/widget/verticalgroup')
    local FrameContainer = require('ui/widget/container/framecontainer')
    local CenterContainer = require('ui/widget/container/centercontainer')
    local screen = self.device.screen
    local w, h = screen:getWidth(), screen:getHeight()
    local pad, border = screen:scaleBySize(10), screen:scaleBySize(2)
    local group = VerticalGroup:new{ align = 'center' }
    for line in text:gmatch('[^\n]+') do
        table.insert(group, TextWidget:new{ text = line, face = Font:getFace('cfont', 22), bold = true,
            max_width = w - 8 * pad })
    end
    local inner = group:getSize()
    local iw, ih = inner.w, inner.h
    if min then
        iw = math.max(iw, min.w - 4 * pad - 2 * border)
        ih = math.max(ih, min.h - 2 * pad - 2 * border)
    end
    local frame = FrameContainer:new{
        background = BB.COLOR_WHITE, bordersize = border, radius = screen:scaleBySize(8),
        padding = pad, padding_left = 2 * pad, padding_right = 2 * pad,
        CenterContainer:new{ dimen = Geom:new{ w = iw, h = ih }, group },
    }
    local size = frame:getSize()
    return frame, Geom:new{ x = math.floor((w - size.w) / 2), y = h - size.h - 3 * pad, w = size.w, h = size.h }
end

--- The band of status lines at the bottom of the sleep screen. Returns the widget.
function Lock:showBand(text)
    local frame, dimen = self:bandFrame(text)
    local band = Widget:new{ dimen = dimen, frame = frame }
    band.paintTo = function(this, bb) this.frame:paintTo(bb, this.dimen.x, this.dimen.y) end
    band.modal = true
    UI:show(band, 'ui', dimen)
    return band
end

function Lock:closeBand(refresh)
    if self.band then
        local dimen = self.band.dimen
        if refresh then step(UI.close, UI, self.band, 'ui', dimen) else step(UI.close, UI, self.band) end
    end
    self.band, self.band_text = nil, nil
end

--- True while locked when the band no longer says what the apps say (its time passed, an app wrote).
function Lock:bandStale()
    if not self.locked or self.visual_kind == 'kept' then return false end
    return linesText(self:status()) ~= self.band_text
end

function Lock:redrawBand()
    local text = linesText(self:status())
    if self.band and text then
        -- In place: only the band is painted and refreshed.
        local ok, frame, dimen = pcall(self.bandFrame, self, text, self.band.dimen)
        if ok then
            self.band.frame, self.band.dimen = frame, dimen
            UI:setDirty(self.band, 'ui', dimen)
        else
            logger.warn('ButtonShortcuts LOCAL LOCK: status band:', frame)
        end
    elseif self.band then
        self:closeBand(true)
    elseif text then
        self.band = step(self.showBand, self, text)
    end
    self.band_text = text -- what was asked for, even if drawing failed: never redrawn in a loop
    self.sleep_not_before = now() + Lock.SLEEP_SETTLE
    self.settle_until = self.sleep_not_before
    logger.info('ButtonShortcuts LOCAL LOCK: sleep screen status now: ' .. (text and text:gsub('\n', ' / ') or 'none'))
end

--- While locked, when the input wait must return even without a key: the end of a redraw's settle, or the moment
-- the status changes. nil: nothing due.
function Lock:lockedWakeAt()
    local at
    if self.settle_until then
        if self.settle_until > now() then at = self.settle_until else self.settle_until = nil end
    end
    if self.visual_kind ~= 'kept' then
        local st = self:status()
        if st and st.next_change then
            local t = now() + time.s(math.max(0, st.next_change - Lock.wall()))
            if not at or t < at then at = t end
        end
    end
    return at
end

-- While locked, CrossPlay puts the reader to sleep itself for up to 30 minutes at a time. InkView's own
-- loop (iv_process_event_loop_ex) caps a sleep at 5 minutes unless PocketBook's keylock is set (then 2 hours,
-- "deep"), and only the firmware desktop sets that lock, so the locked Verta woke every 5 minutes: about 11 s
-- awake in a 15.6-minute lock (device log, Dec 14; Asir: "it does bother me just a little bit"). GoSleep is
-- InkView's public call, with the same shallow sleep (deep = 0) InkView uses here and KOReader uses on other
-- PocketBooks; it refuses by itself while the network, audio or a fresh input is busy. A button wakes it as now.
-- Cost: PocketBook's auto power-off can come up to 30 minutes late while locked.
Lock.LONG_SLEEP_MS = 30 * 60 * 1000
Lock.DEEP_SLEEP_MS = 2 * 60 * 60 * 1000
Lock.SLEEP_SETTLE = time.s(2)   -- after the lock, let the sleep screen finish refreshing
Lock.SLEEP_BACKOFF = time.s(10) -- after a refused sleep, wait this long before trying again
Lock.SLEEP_RETRIES = 3          -- quick retries around a refusal; then leave the next sleep to InkView
Lock.SLEEPS_PER_WAIT = 4        -- 2 hours, InkView's own cap under the keylock; then one normal wait
Lock.DEEP_SLEEPS_PER_WAIT = 2   -- 2 * 2h = 4 hours before one normal wait

-- The hw_* calls GoSleep itself tests before suspending (libinkview 6.11, GoSleep's disassembly). Only called to
-- name the busy flag in a refused-sleep log line; names are for the log, unknown symbols are skipped.
-- Note: hw_querynetwork() packs present hardware bits in 0x00FF and active connection bits in 0x0F00 (NET_CONNECTED).
Lock.BUSY_FLAGS = {
    { 'player', 'hw_is_player_playing' }, { 'audiobook', 'hw_is_audio_book_playing' },
    { 'browser', 'hw_is_browser_playing' }, { 'reader-player', 'hw_is_reader_player_playing' },
    { 'screen-reader', 'hw_is_screen_playing' }, { 'tts', 'hw_isttsplaying' },
    { 'scanning', 'hw_isscanning' }, { 'adobe-scan', 'hw_isadobescanning' },
    { 'text-recognition', 'hw_istextrecognizing' }, { 'usb-sound', 'hw_isUsbSndAttached' },
    { 'usb-suspended', 'hw_isusblinked' }, { 'usb-memory', 'hw_isUsbStorMounted' },
    { 'charging', 'hw_ischarging' }, { 'network', 'hw_querynetwork', 0x0F00 }, { 'bt-busy', 'is_bt_busy' },
    { 'user-action', 'hw_useraction' }, { 'network-device', 'hw_check_net_dev_working' },
    { 'a2-update', 'IsInA2Update' }, { 'update-pending', 'hw_is_update_pending' },
}

--- Busy flags that made GoSleep refuse, as a comma-separated list, or nil when none of its checks answers busy
-- (the remaining reason is its private input_active check or the monitor). Never throws.
function Lock:busyReasons()
    local ok, ffi = pcall(require, 'ffi')
    local ok2, inkview = pcall(require, 'ffi/inkview')
    if not (ok and ok2) then return nil end
    local bit = require('bit')
    local out = {}
    for _, flag in ipairs(Lock.BUSY_FLAGS) do
        local name, symbol, mask = flag[1], flag[2], flag[3]
        pcall(ffi.cdef, 'int ' .. symbol .. '(void);')
        local okc, value = pcall(function() return inkview[symbol]() end)
        local n = okc and tonumber(value) or nil
        if n and ((mask and bit.band(n, mask) ~= 0) or (not mask and n ~= 0)) then
            out[#out + 1] = name
        end
    end
    return #out > 0 and table.concat(out, ', ') or nil
end

--- The pause between two sleeps; 350 ms lets InkView's post-RTC-wakeup monitor settle before the next GoSleep.
function Lock.pause()
    local ok, util = pcall(require, 'ffi/util')
    if ok and util.usleep then util.usleep(350 * 1000) end
end

--- InkView's sleep calls, or nil (desktop, older firmware). `sleep_api` is for tests.
function Lock:sleepApi()
    if self.sleep_api == nil then
        local ok, api = pcall(function()
            local inkview = require('ffi/inkview')
            local go, mode, keylock, active = inkview.GoSleep, inkview.GetSleepmode, inkview.hw_get_keylock, inkview.IsTaskActive
            local out = {
                go = function(ms, deep) return go(ms, deep) end,
                mode = function() return mode() end,
                keylock = function() return keylock() end,
                active = function() return active() end,
            }
            local okm, setmode = pcall(function() return inkview.iv_sleepmode end)
            if okm and setmode then
                out.set_mode = function(on) return setmode(on and 1 or 0) end
            end
            local okw, wait_update = pcall(function() return inkview.WaitForUpdateComplete end)
            if okw and wait_update then
                out.wait_update = function() return wait_update() end
            end
            return out
        end)
        self.sleep_api = ok and api or false
    end
    return self.sleep_api or nil
end

function Lock.deepEnabled()
    return G_reader_settings and G_reader_settings:isTrue('crossplay_deep_sleep') or false
end

--- One-shot 60-second RTC-bounded probe for deep=1 sleep on PB635.
-- Because GoSleep takes an explicit millisecond RTC alarm, the device wakes in 60 s even if Menu were masked.
function Lock:probeDeepSleep(on_done)
    local api = self:sleepApi()
    if not api then
        if on_done then on_done(false, 'InkView sleep API not available') end
        return false
    end
    if api.wait_update then pcall(api.wait_update) end
    local wall0, mono0 = now(), time.monotonic()
    local ok, res = pcall(api.go, 60 * 1000, 1)
    local slept_s = time.to_s((now() - wall0) - (time.monotonic() - mono0))
    local alarm = slept_s >= 55
    local woke_early = ok and res ~= 0 and slept_s >= 1 and not alarm
    logger.info(string.format('ButtonShortcuts DEEP SLEEP PROBE: ok=%s res=%s slept=%.1f s (%s)',
        tostring(ok), tostring(res), slept_s, alarm and 'RTC alarm' or (woke_early and 'early wake' or 'refused/short')))
    if woke_early and G_reader_settings then
        G_reader_settings:saveSetting('crossplay_deep_sleep', true)
        G_reader_settings:flush()
    end
    if on_done then
        on_done(ok and slept_s >= 1, string.format('Slept %.1f s (%s)', slept_s,
            woke_early and 'woke early — 2h deep sleep enabled!'
            or (alarm and 'woke by 60s RTC alarm' or 'refused or too short')))
    end
    return ok and slept_s >= 1
end

function Lock:longSleep()
    local limit = Lock.deepEnabled() and Lock.DEEP_SLEEPS_PER_WAIT or Lock.SLEEPS_PER_WAIT
    for n = 1, limit do
        if self:bandStale() then return 'status' end
        local outcome = self:sleepOnce()
        -- Only a full sleep (the alarm) goes straight back to sleep. A button, the charger or anything else
        -- that woke the reader early is read by the normal wait right after this.
        if outcome ~= 'alarm' then return end
        if n < limit then Lock.pause() end
    end
end

function Lock:sleepOnce()
    if not self.locked or self.background then return end
    local api = self:sleepApi()
    if not api then return end
    if now() < (self.sleep_not_before or 0) then return end
    local ok1, mode = pcall(api.mode)
    local ok2, keylock = pcall(api.keylock)
    local ok3, active = pcall(api.active)
    local why = (not (ok1 and ok2 and ok3)) and 'InkView did not answer'
        or (mode <= 0 and 'sleep mode off') or (keylock ~= 0 and "PocketBook's keylock is on")
        or (active == 0 and 'KOReader is not the active task') or nil
    if why then
        if not self.sleep_skip_logged then
            self.sleep_skip_logged = true
            logger.info('ButtonShortcuts LOCAL SLEEP: not used while locked: ' .. why)
        end
        self.sleep_not_before = now() + Lock.SLEEP_BACKOFF
        self.sleep_attempts = (self.sleep_attempts or 0) + 1
        if self.sleep_attempts <= Lock.SLEEP_RETRIES then
            self.sleep_retry_at = self.sleep_not_before
        else
            self.sleep_retry_at = nil
        end
        return
    end
    -- A status line that changes while asleep ("Focus ends" to "Focus done"): wake then to redraw it.
    local deep = Lock.deepEnabled() and 1 or 0
    local ms = deep == 1 and Lock.DEEP_SLEEP_MS or Lock.LONG_SLEEP_MS
    local st = self.visual_kind ~= 'kept' and self:status()
    if st and st.next_change then
        local left = (st.next_change - Lock.wall()) * 1000
        if left <= 0 then return end
        ms = math.max(1000, math.min(ms, math.ceil(left)))
        if left < Lock.LONG_SLEEP_MS then deep = 0 end
    end
    if api.wait_update then pcall(api.wait_update) end
    local wall0, mono0 = now(), time.monotonic()
    local ok = pcall(api.go, ms, deep)
    local slept = (now() - wall0) - (time.monotonic() - mono0)
    if not ok or slept < time.ms(100) then
        self.sleep_refused = self.sleep_refused + 1
        self.sleep_not_before = now() + Lock.SLEEP_BACKOFF
        self.sleep_attempts = (self.sleep_attempts or 0) + 1
        if self.sleep_attempts <= Lock.SLEEP_RETRIES then
            -- The wait wrapper returns to UIManager at this time, so the next waitEvent tries GoSleep again.
            self.sleep_retry_at = self.sleep_not_before
        else
            self.sleep_retry_at = nil
        end
        if not self.sleep_busy_logged then
            self.sleep_busy_logged = true
            local okb, busy = pcall(self.busyReasons, self)
            logger.info('ButtonShortcuts LOCAL SLEEP: refused by InkView; busy: '
                .. ((okb and busy) or 'none of its hw flags (input active or monitor busy)'))
        end
        return 'refused'
    end
    self.sleep_count = self.sleep_count + 1
    self.sleep_total = self.sleep_total + slept
    self.sleep_attempts, self.sleep_retry_at = 0, nil
    if slept >= time.ms(ms) - math.min(time.s(5), time.ms(ms) / 2) then return 'alarm' end
    return 'early'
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
            pcall(ffi.cdef, 'int hw_touch_enable(int);')
            pcall(ffi.cdef, 'int TouchScreenEnable(bool onOff); bool IsTouchScreenEnabled(void);')
            local get = inkview.IsTouchScreenEnabled
            -- The firmware's own switch first: PocketBook's keylock uses it (hw_set_keylock -> hw_touch_enable).
            -- Only the sleep lock switches the panel. A restart on the old button hold also happened
            -- with neither API called: PB635 reserves that hold for forced exit (Verta manual p. 121).
            -- Look up optional symbols separately so either one can be missing.
            local hw, ts
            pcall(function() hw = inkview.hw_touch_enable end)
            pcall(function() ts = inkview.TouchScreenEnable end)
            local set, how
            if hw then
                set = function(on) return hw(on and 1 or 0) end
                how = 'hw_touch_enable'
            elseif ts then
                set = function(on) return ts(on) end
                how = 'TouchScreenEnable'
            end
            if not set then return nil end
            return { set = set, get = function() return get() end, how = how }
        end)
        self.touch_api = ok and api or false
    end
    return self.touch_api or nil
end

--- Draws the sleep screen. Returns its kind ('screensaver', 'firmware' or 'koreader') and a
-- description for the log.
function Lock:showOverlay(image, w, h)
    local overlay = Widget:new{
        dimen = Geom:new{ x = 0, y = 0, w = w, h = h },
        ImageWidget:new{ image = image, image_disposable = false, alpha = true, width = w, height = h },
    }
    overlay.modal = true
    self.overlay = overlay
    UI:show(overlay, 'full')
end

function Lock:showScreen()
    local st = self:status()
    if st and st.keep then
        -- Sign: its page is the sleep screen. Nothing drawn; the e-ink panel keeps it with the power off.
        return 'kept', 'kept by ' .. tostring(st.keep) .. ' (its page stays on the screen)'
    end
    local Screensaver = require('ui/screensaver')
    local kind = G_reader_settings:readSetting('screensaver_type')
    local screen = self.device.screen
    local w, h = screen:getWidth(), screen:getHeight()
    if kind and kind ~= 'disable' then
        local dir = G_reader_settings:readSetting('screensaver_dir') or ''
        local app = kind == 'random_image' and dir:sub(-#'/wallpapers/.sleep') == '/wallpapers/.sleep'
        -- Held in landscape the sleep screen reads the landscape copies (.sleep-wide): a supplied picture
        -- made for landscape is drawn from its own file, a picture of the reader's own was copied there as it
        -- is (placed below), and a supplied picture made for portrait only has no copy: the page stays.
        local wide_dir = app and (dir .. '-wide') or nil
        local use_wide = wide_dir ~= nil and w > h and lfs.attributes(wide_dir, 'mode') == 'directory'
        if use_wide then G_reader_settings:saveSetting('screensaver_dir', wide_dir) end
        local okS, errS = pcall(Screensaver.setup, Screensaver)
        if use_wide then G_reader_settings:saveSetting('screensaver_dir', dir) end
        if not okS then logger.warn('ButtonShortcuts LOCAL LOCK: screensaver setup:', errS) end
        local label = app and 'wallpapers ' or ('KOReader sleep screen ' .. kind .. ' ')
        local file = Screensaver.image_file
        if use_wide and not (file and file:find(wide_dir .. '/', 1, true) == 1) then
            -- nothing of the chosen set has a landscape copy (portrait-only pictures): leave the page
            pcall(Screensaver.cleanup, Screensaver)
            return 'kept', label .. 'chosen set has no landscape copy; portrait only (the page stays)'
        end
        if file and not Screensaver.image then
            local t0 = time.monotonic()
            local ok, image, how = pcall(Lock.overlayPicture, file, w, h, false)
            if ok and image then
                -- Not shown through KOReader: nothing turned, the page stays under the clear areas.
                Screensaver:cleanup()
                self:showOverlay(image, w, h)
                return 'seethrough', string.format('%s%s see-through over the page (%s, %d ms)', label, file, how,
                    time.to_ms(time.monotonic() - t0))
            end
            if not ok then logger.warn('ButtonShortcuts LOCAL LOCK: could not read', file, image) end
            -- Opaque, and the reader is holding the Verta in landscape: draw it here, filling the screen
            -- upright, rather than let KOReader's sleep screen turn the device to portrait first (which
            -- left the picture on its side). In portrait KOReader's own sleep screen still draws it.
            if ok and not image and w > h then
                local filled = Lock.fillPicture(file, w, h)
                if filled then
                    Screensaver:cleanup()
                    self:showOverlay(filled, w, h)
                    return 'filled', string.format('%s%s filling the screen (opaque, landscape)', label, file)
                end
            end
        end
        Screensaver:show()
        return 'screensaver', label .. tostring(Screensaver.image_file or '')
    end
    local path = self:firmwarePicture(w > h)
    if path then
        local t0 = time.monotonic()
        local ok, image = pcall(Lock.overlayPicture, path, w, h, true)
        if ok and image then
            self:showOverlay(image, w, h)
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
    self.sleep_not_before, self.sleep_count, self.sleep_total, self.sleep_refused = now() + Lock.SLEEP_SETTLE, 0, 0, 0
    self.sleep_skip_logged, self.sleep_attempts, self.sleep_retry_at, self.sleep_busy_logged = nil, 0, nil, nil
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
    self.settle_until = self.sleep_not_before
    local status = ''
    if self.visual_kind ~= 'kept' then
        local text = linesText(self:status())
        if text then
            self.band = step(self.showBand, self, text)
            status = '; status: ' .. text:gsub('\n', ' / ')
        end
        self.band_text = text
    end
    local Power = package.loaded['crossplay_power']
    if type(Power) == 'table' and type(Power.releaseAutoStandby) == 'function' then
        pcall(Power.releaseAutoStandby)
    end
    step(device._beforeSuspend, device, false)
    -- One line a hardware check can read: what asked, how long the reader had been quiet,
    -- the light as it was, and the wall-minus-monotonic offset (near zero while awake,
    -- hours after a standby, so it shows whether the device was asleep just before).
    logger.info(string.format('ButtonShortcuts LOCAL LOCK: %s; %d s since input; light was %s (turned off); %s; clock offset %+.1f s; screen: %s%s',
        label, math.max(0, math.floor(time.to_s(gap))), tostring(self.light),
        self.touch_off and 'touch panel off' or (touch and 'touch panel unchanged (switch failed)' or 'touch panel unchanged (no switch)'),
        time.to_s(now() - time.monotonic()), ok and tostring(what) or 'none (failed)', status))
end

function Lock:wake(key_name)
    local device = self.device
    self.locked, self.down, self.last = false, nil, now()
    local pd = device:getPowerDevice()
    if self.light and self.light > 0 then step(pd.setIntensityHW, pd, self.light) end
    local touch_back = false
    if self.touch_off then
        -- The panel goes back on at every wake. Turning touch off with the buttons is a gesture filter now
        -- (Core.stageTouch), not the panel: leaving the panel off here would leave the reader without touch.
        local touch = self:touchSwitch()
        touch_back = touch ~= nil and step(touch.set, true) ~= nil
        self.touch_off = false
    end
    step(device.input.resetState, device.input)
    self:closeBand(false)
    self.settle_until = nil
    if self.overlay then
        step(UI.close, UI, self.overlay)
        self.overlay = nil
    elseif self.visual_kind and self.visual_kind ~= 'kept' then
        local Screensaver = require('ui/screensaver')
        step(Screensaver.close, Screensaver)
    end
    self.visual_kind = nil
    step(device._afterResume, device, false)
    UI:setDirty('all', 'full')
    local elapsed = self.last - self.started
    local sleeps = ''
    if (self.sleep_count or 0) > 0 or (self.sleep_refused or 0) > 0 then
        sleeps = string.format('; %d CrossPlay sleeps, %.0f s asleep in them, %d refused by InkView',
            self.sleep_count or 0, time.to_s(self.sleep_total or 0), self.sleep_refused or 0)
    end
    logger.info(string.format('ButtonShortcuts LOCAL WAKE: %s; %.1f s locked, about %.1f s CPU standby; light %s restored%s%s',
        key_name or 'power', time.to_s(elapsed), math.max(0, time.to_s(elapsed - (time.monotonic() - self.mono))),
        tostring(self.light), touch_back and '; touch panel on' or '', sleeps))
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
    -- An app holding the reader awake (a running Pomodoro): no idle lock; the idle time counts again from when it
    -- lets go, as CrossPlay resets its inactivity timer while preventAutoSleep() holds.
    local st = self:status()
    if st and st.awake then
        if self.held_by ~= st.awake then
            self.held_by = st.awake
            logger.info('ButtonShortcuts LOCAL IDLE: no idle lock while ' .. tostring(st.awake) .. ' holds the reader awake')
        end
        return
    end
    if self.held_by then
        logger.info('ButtonShortcuts LOCAL IDLE: ' .. tostring(self.held_by) .. ' let go; idle lock in ' .. self.idle_s .. ' s')
        self.held_by = nil
        self.last = now()
    end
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
        if Lock.locked then
            -- A retry already due: drop it and attempt GoSleep again; one still in the future: wait only to it.
            if Lock.sleep_retry_at and now() >= Lock.sleep_retry_at then Lock.sleep_retry_at = nil end
            if not Lock.sleep_retry_at then
                -- A status line to redraw: return without waiting so the loop paints it, then sleep again.
                if Lock:bandStale() then Lock:redrawBand() return end
                Lock:longSleep()
                if Lock:bandStale() then Lock:redrawBand() return end
            end
            local mono_now = time.now()
            if Lock.locked and Lock.sleep_retry_at and now() < Lock.sleep_retry_at then
                deadline = math.min(deadline or math.huge, mono_now + (Lock.sleep_retry_at - now()))
            end
            local at = Lock:lockedWakeAt()
            if at then deadline = math.min(deadline or math.huge, mono_now + math.max(0, at - now())) end
        end
        local left = Lock:remaining()
        if left then
            local bound = math.max(0, left)
            if bound > 0 and bound < time.s(2) then
                logger.info(string.format('ButtonShortcuts LOCAL IDLE: input wait shortened to %.1f s of the %d s lock timer',
                    time.to_s(bound), Lock.idle_s))
            end
            deadline = math.min(deadline or math.huge, start + bound)
        end
        -- Between a lock/redraw settle or a refused GoSleep and its retry, InkView's own auto-standby would
        -- take a 5-minute sleep (hijacking the CPU before GoSleep runs). Hold sleep mode off for that short wait only.
        local held, api
        local short_wait = Lock.locked and ((Lock.sleep_retry_at and Lock.sleep_retry_at > now())
            or (Lock.settle_until and Lock.settle_until > now()))
        if short_wait then
            api = Lock:sleepApi()
            if api and api.set_mode then
                local okm, mode = pcall(api.mode)
                if okm and mode and mode > 0 and pcall(api.set_mode, false) then held = true end
            end
        end
        local okw, events = pcall(wait, this, start, deadline)
        if held then pcall(api.set_mode, true) end
        if not okw then error(events) end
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