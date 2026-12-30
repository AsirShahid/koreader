-- A colour Kobo: the Wallpapers pictures on KOReader's own sleep screen (buttonshortcuts wallpaper_sleep.lua), over
-- a page of a book, through KOReader's own power events (Device:onPowerEvent, as a Kobo's power button). Checked
-- pixel by pixel: where the picture is clear the page is untouched, where it is drawn the art's own colours are on
-- the screen, and after the wake the page is back. Portrait, both landscapes, night mode both ways, a BGR
-- framebuffer, the sleep screen delays, and every other sleep screen left to KOReader.
-- Run: KO_SCREEN_W=1264 KO_SCREEN_H=1680 tools/crossplay/headless/run.sh tools/crossplay/headless/wallpaper_sleep_test.lua SHOTS 200
local Device = require('device')
local UI = require('ui/uimanager')
local Event = require('ui/event')
local BB = require('ffi/blitbuffer')
local ffi = require('ffi')
local lfs = require('libs/libkoreader-lfs')
local Png = require('ffi/png')
local Screen = Device.screen
local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format('CHECK %-68s %s %s\n', name, ok and 'PASS' or 'FAIL', extra or ''))
    if not ok then failed = failed + 1 end
end
local shots, home = os.getenv('KO_SHOTS'), os.getenv('KO_HOME')

-- Colour fixtures (RGB). fill(x, y) returns r, g, b.
local function writePng(path, w, h, fill)
    local buf = ffi.new('uint8_t[?]', w * h * 3)
    for y = 0, h - 1 do
        for x = 0, w - 1 do
            local i = (y * w + x) * 3
            buf[i], buf[i + 1], buf[i + 2] = fill(x, y)
        end
    end
    assert(Png.encodeToFile(path, buf, w, h, 3))
end

local function rgb(bb, x, y)
    local c = bb:getPixel(x, y):getColorRGB32()
    return c.r, c.g, c.b
end

--- The screen as it is now, to compare against.
local function grab()
    UI:forceRePaint()
    local W, H = Screen:getWidth(), Screen:getHeight()
    local out = BB.new(W, H, BB.TYPE_BBRGB32)
    for y = 0, H - 1, 2 do
        for x = 0, W - 1, 2 do out:setPixel(x, y, Screen.bb:getPixel(x, y):getColorRGB32()) end
    end
    return out
end

local function differs(a, x, y, r, g, b)
    local r2, g2, b2 = rgb(a, x, y)
    return math.abs(r - r2) > 2 or math.abs(g - g2) > 2 or math.abs(b - b2) > 2
end

--- Pixels (every 2nd) where the screen is not `before`.
local function changed(before)
    local n = 0
    for y = 0, Screen:getHeight() - 1, 2 do
        for x = 0, Screen:getWidth() - 1, 2 do
            if differs(before, x, y, rgb(Screen.bb, x, y)) then n = n + 1 end
        end
    end
    return n
end

--- The screen under a picture file drawn 1:1 on it: clear pixels that do not show the page, art pixels that are
--- not the file's colour (`map` turns the expected colour, for night mode and a BGR screen), how many art pixels
--- are coloured, and how many clear pixels had ink of the page under them.
local function compare(path, before, map)
    local art = require('ui/renderimage'):renderImageFile(path, false)
    if art:getWidth() ~= Screen:getWidth() or art:getHeight() ~= Screen:getHeight() then
        return { size = art:getWidth() .. 'x' .. art:getHeight() }
    end
    local out = { page = 0, art = 0, clear = 0, drawn = 0, colour = 0, ink = 0 }
    for y = 0, Screen:getHeight() - 1, 2 do
        for x = 0, Screen:getWidth() - 1, 2 do
            local c = art:getPixel(x, y):getColorRGB32()
            if c.alpha == 0 then
                out.clear = out.clear + 1
                if rgb(before, x, y) < 100 then out.ink = out.ink + 1 end
                if differs(before, x, y, rgb(Screen.bb, x, y)) then out.page = out.page + 1 end
            elseif c.alpha == 255 then
                out.drawn = out.drawn + 1
                local r, g, b = c.r, c.g, c.b
                if math.max(r, g, b) - math.min(r, g, b) > 60 then out.colour = out.colour + 1 end
                if map then r, g, b = map(r, g, b) end
                if differs(Screen.bb, x, y, r, g, b) then out.art = out.art + 1 end
            end
        end
    end
    art:free()
    return out
end

local function summary(c)
    return c.size or string.format('page %d/%d art %d/%d colour %d ink %d', c.page, c.clear, c.art, c.drawn, c.colour, c.ink)
end

local function sleep()
    Device:onPowerEvent('Suspend')
    UI:forceRePaint()
end
local function wake()
    Device:onPowerEvent('Resume')
    UI:forceRePaint()
end

local function run()
    local Ship = require('shelf/items/wallpapers/ship')
    local Sleep = require('shelf/items/wallpapers/sleep')
    local Screensaver = require('ui/screensaver')
    local InfoMessage = require('ui/widget/infomessage')

    -- A Kobo Libra Colour: the model, a colour screen (the emulator has one), no real suspend.
    Device.model = 'Kobo_monza'
    Device.suspend = function() end
    Device.resume = function() end
    check('the harness screen is a Libra Colour\'s', Screen:getWidth() == 1264 and Screen:getHeight() == 1680,
        Screen:getWidth() .. 'x' .. Screen:getHeight())
    check('colour screen', Device:hasColorScreen() == true and Screen.bb:getType() == BB.TYPE_BBRGB32)
    check('the hook is installed (no direct-boot lock here)', Screensaver.crossplay_wallpapers == true)

    -- A book underneath.
    local book = home .. '/books/page.html'
    local f = assert(io.open(book, 'w'))
    f:write('<html><body>')
    for i = 1, 60 do
        f:write('<p>Paragraph ' .. i .. '. The lamp had burned low and the room was quiet except for the wind at the'
            .. ' window, and she read on because the book would not let her put it down.</p>')
    end
    f:write('</body></html>')
    f:close()
    require('apps/reader/readerui'):showReader(book)

    local root = home .. '/card'
    local env = { root = root, settings = G_reader_settings, lfs = lfs }
    local paths = Sleep.paths(root)
    check('the colour set is installed on a colour screen', Ship.install(env, paths) == #Ship.files)
    local function choose(name)
        assert(Sleep.commit(env, paths, { name }))
        Sleep.applySettings(env, paths, 1, nil)
        G_reader_settings:saveSetting('screensaver_show_message', false)
    end

    local steps, i = {}, 0
    local function step(delay, fn) steps[#steps + 1] = { delay, fn } end
    local function next_step()
        i = i + 1
        local s = steps[i]
        if not s then return end
        UI:scheduleIn(s[1], function()
            local ok, err = pcall(s[2])
            if not ok then check('step ' .. i .. ' ran', false, tostring(err)) end
            next_step()
        end)
    end

    local function ready(rotation)
        for n = #UI._window_stack, 1, -1 do
            local e = UI._window_stack[n]
            if e and getmetatable(e.widget) == InfoMessage then UI:close(e.widget) end
        end
        if rotation then
            local ReaderUI = require('apps/reader/readerui')
            ReaderUI.instance:handleEvent(Event:new('SetRotationMode', rotation))
        end
        UI:setDirty('all', 'full')
        UI:forceRePaint()
    end

    local STARTERS = 'Pokemon 2 Starters.png'
    local before

    -- 1. Portrait, over the page; then a second sleep.
    step(4, function()
        check('a book is open under it', require('apps/reader/readerui').instance ~= nil)
        choose(STARTERS)
        ready(0)
    end)
    step(2, function()
        before = grab()
        Screen:shot(shots .. '/kobo-0-page.png')
        sleep()
    end)
    step(1, function()
        local c = compare(paths.sleep .. '/' .. STARTERS, before)
        check('portrait: asleep behind KOReader\'s sleep screen widget', Device.screen_saver_mode == true
            and Screensaver.screensaver_widget ~= nil and UI:getTopmostVisibleWidget().name == 'ScreenSaver')
        check('portrait: not turned', Screen:getRotationMode() == 0)
        check('portrait: the page is untouched in the clear areas', c.page == 0 and c.ink > 500, summary(c))
        check('portrait: the art is on screen in its own colours', c.art == 0 and c.colour > 5000, summary(c))
        check('portrait: what is shown is the colour file', require('ffi/sha2').md5(io.open(paths.sleep .. '/' .. STARTERS, 'rb'):read('*a'))
            == require('ffi/sha2').md5(io.open(Ship.dir() .. '/colour/' .. STARTERS, 'rb'):read('*a')))
        Screen:shot(shots .. '/kobo-1-portrait.png')
        wake()
    end)
    step(1.5, function()
        check('wake: the picture is gone and the page is back', changed(before) == 0 and not Device.screen_saver_mode
            and Screensaver.screensaver_widget == nil, changed(before) .. ' pixels differ')
        sleep()
    end)
    step(1, function()
        local c = compare(paths.sleep .. '/' .. STARTERS, before)
        check('a second sleep draws it again', c.page == 0 and c.art == 0, summary(c))
        wake()
    end)
    step(1.5, function()
        check('... and the page is back again', changed(before) == 0, changed(before) .. ' pixels differ')
    end)

    -- 2. Both landscapes: the landscape copy, the screen not turned.
    for _n, rot in ipairs({ 1, 3 }) do
        step(0.2, function() ready(rot) end)
        step(2, function()
            before = grab()
            sleep()
        end)
        step(1, function()
            local c = compare(paths.sleep_wide .. '/' .. STARTERS, before)
            check('landscape ' .. rot .. ': not turned', Screen:getRotationMode() == rot and Screen:getWidth() == 1680)
            check('landscape ' .. rot .. ': the landscape copy over the page, 1:1, in colour', c.page == 0 and c.art == 0
                and (c.colour or 0) > 3000 and (c.ink or 0) > 500, summary(c))
            Screen:shot(shots .. '/kobo-2-landscape-' .. rot .. '.png')
            wake()
        end)
        step(1.5, function()
            check('landscape ' .. rot .. ': wake restores the page and the rotation', changed(before) == 0
                and Screen:getRotationMode() == rot, changed(before) .. ' pixels differ')
        end)
    end

    -- 3. A portrait-only supplied picture in landscape: the page stays, and the reader is asleep all the same.
    step(0.2, function()
        choose('Starry Night.png')
        ready(1)
    end)
    step(2, function()
        before = grab()
        sleep()
    end)
    step(1, function()
        check('portrait-only in landscape: the page stays as it is', changed(before) == 0
            and Screen:getRotationMode() == 1, changed(before) .. ' pixels differ')
        check('... asleep all the same (power wakes)', Device.screen_saver_mode == true and Screensaver.screensaver_widget ~= nil)
        wake()
    end)
    step(1.5, function()
        check('... and awake again', not Device.screen_saver_mode and Screensaver.screensaver_widget == nil)
        ready(0)
    end)
    step(2, function()
        before = grab()
        sleep()
    end)
    step(1, function()
        local c = compare(paths.sleep .. '/Starry Night.png', before)
        check('Starry Night in portrait: see-through, in colour', c.page == 0 and c.art == 0 and c.colour > 50000, summary(c))
        Screen:shot(shots .. '/kobo-3-starry.png')
        wake()
    end)

    -- 4. The reader's own opaque picture (a JPEG name is not needed for this): upright in landscape.
    step(1.5, function()
        writePng(paths.library .. '/own.png', 1264, 1680, function(x)
            if x < 632 then return 220, 30, 30 end
            return 30, 30, 220
        end)
        choose('own.png')
        ready(1)
    end)
    step(2, function()
        before = grab()
        sleep()
    end)
    step(1, function()
        local r1, g1, b1 = rgb(Screen.bb, 400, 632)
        local r2, g2, b2 = rgb(Screen.bb, 1280, 632)
        check('own opaque picture in landscape: fills the screen upright, not turned', Screen:getRotationMode() == 1
            and r1 > 200 and b1 < 60 and b2 > 200 and r2 < 60,
            string.format('%d,%d,%d | %d,%d,%d', r1, g1, b1, r2, g2, b2))
        Screen:shot(shots .. '/kobo-4-own-landscape.png')
        wake()
    end)
    step(1.5, function()
        check('... wake restores the page', changed(before) == 0 and Screen:getRotationMode() == 1)
        ready(0)
    end)
    step(2, function()
        before = grab()
        sleep()
    end)
    step(1, function()
        local r, _g, b = rgb(Screen.bb, 300, 800)
        check('own opaque picture in portrait: KOReader\'s own sleep screen, in colour', r > 200 and b < 60
            and Screensaver.screensaver_widget ~= nil and Screensaver.image_file == paths.sleep .. '/own.png')
        wake()
    end)

    -- 5. Night mode. The emulator inverts in software (the buffer is what shows); with hardware inversion (a Libra
    -- Colour) the buffer is shown inverted, so the art must be in it inverted.
    step(1.5, function()
        choose(STARTERS)
        Screen:toggleNightMode()
        ready(0)
    end)
    step(2, function()
        before = grab()
        sleep()
    end)
    local function inverse(r, g, b) return 255 - r, 255 - g, 255 - b end
    step(1, function()
        -- an inverted buffer: getPixel gives the inverse of what the buffer holds and the panel shows
        local c = compare(paths.sleep .. '/' .. STARTERS, before, inverse)
        check('night, software inversion: page untouched, art shows in its own colours',
            Screen.bb:getInverse() == 1 and c.page == 0 and c.art == 0, summary(c))
        Screen:shot(shots .. '/kobo-5-night-sw.png')
        wake()
    end)
    local can, hw = Device.canHWInvert, nil
    step(1.5, function()
        check('night: wake restores the night page', changed(before) == 0, changed(before) .. ' pixels differ')
        Screen:toggleNightMode() -- back to day, the emulator's way
        Device.canHWInvert = function() return true end
        hw = Screen.setHWNightmode
        Screen.setHWNightmode = function() end
        Screen:toggleNightMode()
        ready()
    end)
    step(2, function()
        before = grab()
        sleep()
    end)
    step(1, function()
        local c = compare(paths.sleep .. '/' .. STARTERS, before, inverse)
        check('night, hardware inversion: page untouched, art stored inverted',
            Screen.bb:getInverse() == 0 and c.page == 0 and c.art == 0, summary(c))
        wake()
    end)
    step(1.5, function()
        Screen:toggleNightMode()
        Device.canHWInvert, Screen.setHWNightmode = can, hw
        ready()
    end)

    -- 6. A BGR framebuffer (a Libra Colour): KOReader has MuPDF decode into that order, so the buffer holds blue
    -- first. An orange point of the art (Charmander) must arrive that way round.
    local bgr_was, mupdf = Device.hasBGRFrameBuffer, require('ffi/mupdf')
    step(2, function()
        before = grab()
        Device.hasBGRFrameBuffer = function() return true end
        mupdf.bgr = true
        -- the lock's code keeps one canvas: a touched file is decoded again
        lfs.touch(paths.sleep .. '/' .. STARTERS, 1, 1)
        sleep()
    end)
    step(1, function()
        mupdf.bgr = false
        local c = compare(paths.sleep .. '/' .. STARTERS, before, function(r, g, b) return b, g, r end)
        mupdf.bgr = true
        check('BGR screen: the art is in the buffer blue first', c.page == 0 and c.art == 0, summary(c))
        wake()
    end)
    -- KOReader's JPEG reader ignores the colour order, so an own JPEG is drawn by the same code there.
    step(1.5, function()
        local red = BB.new(1264, 1680, BB.TYPE_BBRGB24)
        red:paintRectRGB32(0, 0, 1264, 1680, BB.ColorRGB32(220, 30, 30, 255)) -- (fill would make it gray)
        red:writeToFile(paths.library .. '/own.jpg', 'jpg', 95)
        red:free()
        choose('own.jpg')
        ready(0)
    end)
    step(2, function()
        before = grab()
        sleep()
    end)
    step(1, function()
        local r, _g, b = rgb(Screen.bb, 300, 800)
        check('BGR screen: an own JPEG is in the buffer blue first too', b > 190 and r < 70, r .. ' ' .. b)
        wake()
    end)
    step(1.5, function()
        check('... and wakes to the page', changed(before) == 0, changed(before) .. ' pixels differ')
        Device.hasBGRFrameBuffer, mupdf.bgr = bgr_was, false
        lfs.touch(paths.sleep .. '/' .. STARTERS, 2, 2)
        choose(STARTERS)
        ready()
    end)

    -- 7. screensaver_delay: seconds, tap, gesture.
    step(2, function()
        before = grab()
        G_reader_settings:saveSetting('screensaver_delay', '1')
        sleep()
    end)
    step(1, function()
        wake()
        check('delay 1 s: still shown right after the wake', Screensaver.screensaver_widget ~= nil)
    end)
    step(2, function()
        check('delay 1 s: gone after it, page back', Screensaver.screensaver_widget == nil and not Device.screen_saver_mode
            and changed(before) == 0, changed(before) .. ' pixels differ')
        G_reader_settings:saveSetting('screensaver_delay', 'tap')
        sleep()
    end)
    step(1, function()
        wake()
        check('delay tap: stays after the wake', Screensaver.screensaver_widget ~= nil and Device.screen_saver_lock == true)
        local w = UI:getTopmostVisibleWidget()
        w:handleEvent(Event:new('ExitScreensaver'))
    end)
    step(1, function()
        check('delay tap: a tap closes it, page back', Screensaver.screensaver_widget == nil and not Device.screen_saver_mode
            and changed(before) == 0, changed(before) .. ' pixels differ')
        G_reader_settings:saveSetting('screensaver_delay', 'gesture')
        local is_touch = Device.isTouchDevice
        Device.isTouchDevice = function() return true end
        sleep()
        Device.isTouchDevice = is_touch
        check('delay gesture: KOReader\'s lock widget is up', Screensaver.screensaver_lock_widget ~= nil)
        wake()
    end)
    step(1, function()
        if Screensaver.screensaver_lock_widget then Screensaver.screensaver_lock_widget:onClose() end
    end)
    step(1, function()
        check('delay gesture: the gesture closes both, page back', Screensaver.screensaver_widget == nil
            and Screensaver.screensaver_lock_widget == nil and not Device.screen_saver_mode and changed(before) == 0,
            changed(before) .. ' pixels differ')
        G_reader_settings:saveSetting('screensaver_delay', 'disable')
        ready(1)
    end)

    -- 8. Every other sleep screen is KOReader's own.
    local function ours(w) return w ~= nil and w._kinda_lock == true and w.covers_fullscreen == false end
    step(2, function()
        before = grab()
        G_reader_settings:saveSetting('screensaver_type', 'cover')
        sleep()
    end)
    step(1, function()
        check('cover mode: KOReader\'s own, turned upright', not ours(Screensaver.screensaver_widget)
            and Screensaver.screensaver_widget ~= nil and Screen:getRotationMode() == 0, tostring(Screen:getRotationMode()))
        wake()
    end)
    step(1.5, function()
        check('... and turned back on wake', Screen:getRotationMode() == 1 and changed(before) == 0,
            changed(before) .. ' pixels differ')
        G_reader_settings:saveSetting('screensaver_type', 'random_image')
        G_reader_settings:saveSetting('screensaver_dir', root) -- another folder of pictures, not the app's
        sleep()
    end)
    step(1, function()
        check('another picture folder: KOReader\'s own', not ours(Screensaver.screensaver_widget)
            and Screen:getRotationMode() == 0)
        wake()
    end)
    step(1.5, function()
        choose(STARTERS)
        Screensaver:setup('poweroff', 'Powered off')
        Screensaver:show()
        check('power off: KOReader\'s own (with its message)', not ours(Screensaver.screensaver_widget))
        Screensaver:close_widget()
        Device.screen_saver_mode = false
        ready(1)
    end)
    -- A failure in the drawing falls back to KOReader's sleep screen.
    step(2, function()
        local Lock = require('verta_lock')
        local orig = Lock.overlayPicture
        Lock.overlayPicture = function() error('boom') end
        before = grab()
        sleep()
        Lock.overlayPicture = orig
        check('an error in the drawing: KOReader draws it', Screensaver.screensaver_widget ~= nil
            and not ours(Screensaver.screensaver_widget) and Device.screen_saver_mode == true)
        wake()
    end)
    step(1.5, function()
        check('... and wakes as usual', changed(before) == 0 and Screen:getRotationMode() == 1
            and not Device.screen_saver_mode, changed(before) .. ' pixels differ')
        ready(0)
        io.stderr:write(failed == 0 and 'WALLPAPER SLEEP PASS\n' or ('WALLPAPER SLEEP FAIL ' .. failed .. '\n'))
        UI:quit()
    end)
    next_step()
end

UI:scheduleIn(0.5, function()
    local ok, err = pcall(run)
    if not ok then
        io.stderr:write('HARNESS ERROR ' .. tostring(err) .. '\n')
        UI:quit()
    end
end)
