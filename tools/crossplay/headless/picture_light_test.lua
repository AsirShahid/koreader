-- The light for a picture opened full screen in an AMBOSS or Rads article (crossplay_picturelight.lua; Asir, Dec 30: "it
-- should change the lighting to be what's best for viewing the image"). The picture is opened as he does it, with a long
-- press on it in the book. The light is a stand-in with the two readers' ways: a Kobo's (switching off fades and ends
-- later) and a PocketBook's (off keeps the last level it was given, and the next toggle brings that one back).
--   KO_SCREEN_W=1264 KO_SCREEN_H=1680 tools/crossplay/headless/run.sh tools/crossplay/headless/picture_light_test.lua SHOTS 200
-- PL_BOOK=/path/article.epub: also pictures of a real article, for the eye.
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local Device = require("device")
local Geom = require("ui/geometry")
local ReaderUI = require("apps/reader/readerui")
local FM = require("apps/filemanager/filemanager")
local util = require("util")
local Screen = Device.screen
local shots, home = os.getenv("KO_SHOTS"), os.getenv("KO_HOME")
local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-84s %s %s\n", name, ok and "PASS" or "FAIL", extra ~= nil and tostring(extra) or ""))
    if not ok then failed = failed + 1 end
end
local list, i = {}, 0
local function step(d, fn) list[#list + 1] = { d, fn } end
local function run()
    i = i + 1
    local s = list[i]
    if not s then
        io.stderr:write(failed == 0 and "PICTURE LIGHT PASS\n" or ("PICTURE LIGHT FAIL " .. failed .. "\n"))
        return UIManager:quit()
    end
    UIManager:scheduleIn(s[1], function()
        local ok, err = xpcall(s[2], debug.traceback)
        if not ok then check("step " .. i .. " ran without error", false, err) end
        run()
    end)
end

-- The books ----------------------------------------------------------------------------------------------------
local PNG = shots .. "/picture-fixture.png"
do
    local Blitbuffer = require("ffi/blitbuffer")
    local bb = Blitbuffer.new(600, 400, Blitbuffer.TYPE_BB8)
    for x = 0, 599 do bb:paintRect(x, 0, 1, 400, Blitbuffer.Color8(math.floor(x * 255 / 599))) end
    bb:writePNG(PNG)
    bb:free()
end
local function makeBook(path)
    util.makePath(path:match("^(.*)/"))
    local dir = shots .. "/epub"
    os.execute("rm -rf '" .. dir .. "' && mkdir -p '" .. dir .. "/META-INF'")
    local function w(name, text) local f = io.open(dir .. "/" .. name, "w") f:write(text) f:close() end
    w("mimetype", "application/epub+zip")
    w("META-INF/container.xml", '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="c.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
    w("c.opf", '<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="i"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Picture</dc:title><dc:identifier id="i">x</dc:identifier><dc:language>en</dc:language></metadata><manifest><item id="a" href="a.xhtml" media-type="application/xhtml+xml"/><item id="p" href="p.png" media-type="image/png"/></manifest><spine><itemref idref="a"/></spine></package>')
    w("a.xhtml", '<?xml version="1.0" encoding="UTF-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>a</title></head><body><p><img src="p.png" alt="p"/></p><p>Text under the picture.</p></body></html>')
    os.execute("cp '" .. PNG .. "' '" .. dir .. "/p.png' && rm -f '" .. path .. "' && cd '" .. dir .. "' && python3 -c \"import zipfile,sys;z=zipfile.ZipFile(sys.argv[1],'w');[z.write(n) for n in ('mimetype','META-INF/container.xml','c.opf','a.xhtml','p.png')];z.close()\" '" .. path .. "'")
end
local AMBOSS = home .. "/books/AMBOSS/PHD/Unit 1/Picture--r1.epub"
local RADS = home .. "/books/AMBOSS/Radiology/Chest/01 Picture.epub"
local NOVEL = home .. "/books/Author/Picture.epub"

-- The light ----------------------------------------------------------------------------------------------------
local pd = Device:getPowerDevice()
local hw = { on = true, level = 0, warmth = 0, log = {} }
local function stand(kind)
    Device.hasFrontlight = function() return true end
    Device.hasNaturalLight = function() return true end
    pd.fl_min, pd.fl_max, pd.fl_warmth_max, pd.warmth_scale = 0, 100, 100, 1
    pd.setWarmthHW = function(_self, v) hw.warmth = v hw.log[#hw.log + 1] = "w" .. v end
    pd.setIntensityHW = function(self, v)
        hw.on = v > 0
        if v > 0 or kind == "kobo" then hw.level = v end
        hw.log[#hw.log + 1] = "l" .. v
        self.is_fl_on = v > 0
    end
    pd.isFrontlightOnHW = function() return hw.on end
    if kind == "pocketbook" then
        pd.isFrontlightOn = function() return hw.on end
        pd.frontlightIntensityHW = function(self) self.fl_intensity = hw.level return hw.level end
        pd.frontlightIntensity = function(self) return hw.on and self:frontlightIntensityHW() or 0 end
        pd.frontlightWarmth = function(self) self.fl_warmth = hw.warmth return hw.warmth end
        pd.turnOffFrontlightHW = nil
    else
        pd.isFrontlightOn, pd.frontlightIntensityHW, pd.frontlightIntensity, pd.frontlightWarmth = nil, nil, nil, nil
        pd.turnOffFrontlightHW = function(self, cb)
            UIManager:scheduleIn(0.2, function() hw.on, hw.level = false, 0 hw.log[#hw.log + 1] = "faded" if cb then cb() end end)
            return true
        end
    end
end
local function set(level, warmth, on)
    pd:setIntensity(level)
    pd:setWarmth(warmth, true)
    if on == false then pd:turnOffFrontlight() end
    pd:updateResumeFrontlightState()
end
local function now() return string.format("%s level %s warmth %s", pd:isFrontlightOn() and "on" or "off", tostring(pd:frontlightIntensity()), tostring(pd:frontlightWarmth())) end

-- The picture --------------------------------------------------------------------------------------------------
local ImageViewer = require("ui/widget/imageviewer")
local function viewer()
    for k = #UIManager._window_stack, 1, -1 do
        local w = UIManager._window_stack[k].widget
        if getmetatable(w) == ImageViewer then return w end
    end
end
local function openPicture()
    local ui = ReaderUI.instance
    ui.highlight:onHold(nil, { ges = "hold", pos = Geom:new{ x = math.floor(Screen:getWidth() / 2), y = math.floor(Screen:getHeight() * 0.15), w = 0, h = 0 } })
end
local function book(file)
    step(0.3, function() ReaderUI:showReader(file) end)
    step(3, function() check("open: " .. file:sub(#home + 8), ReaderUI.instance and ReaderUI.instance.document.file == file) end)
end
local function button(n)
    local v = viewer()
    local b = v.button_table.buttons_layout[1][n]
    b.callback()
end
local function shot(name) UIManager:forceRePaint() Screen:shot(shots .. "/" .. name .. ".png") end

step(6, function()
    for k = #UIManager._window_stack, 1, -1 do
        local w = UIManager._window_stack[k].widget
        if w.ok_callback or w.text and w.timeout then UIManager:close(w) end
    end
    local c = G_reader_settings:readSetting("crossplay") or {}
    c.books_dir = home .. "/books"
    G_reader_settings:saveSetting("crossplay", c)
    check("the article is known as one", require("crossplay_dict").isAmbossBook(AMBOSS) == true, require("amboss_store").booksDir())
    makeBook(AMBOSS) makeBook(RADS) makeBook(NOVEL)
    stand("kobo")
    G_reader_settings:delSetting("crossplay_picture_light")
    check("installed", require("crossplay_picturelight").install(Device) == true)
end)
for _k, kind in ipairs({ "kobo", "pocketbook" }) do
    local n = kind .. ": "
    step(0.1, function() stand(kind) G_reader_settings:delSetting("crossplay_picture_light") set(12, 70) end)
    book(AMBOSS)
    step(0.2, function() hw.log = {} openPicture() end)
    step(0.1, function() check(n .. "the picture is up, the light not yet touched", viewer() ~= nil and #hw.log == 0, table.concat(hw.log, " ")) end)
    step(0.6, function() check(n .. "warm 12 % becomes white 80 %", now() == "on level 80 warmth 0", now()) end)
    step(0.1, function() hw.log = {} viewer():onClose() end)
    step(0.4, function()
        check(n .. "closed: warm 12 % again", now() == "on level 12 warmth 70", now())
        check(n .. "never bright and warm on the way", table.concat(hw.log, " ") == "l12 w70", table.concat(hw.log, " "))
        set(35, 40, false)
    end)
    step(0.5, function() check(n .. "reading with the light off", now():find("^off") ~= nil, now()) openPicture() end)
    step(0.8, function() check(n .. "the picture turns it on", now() == "on level 80 warmth 0", now()) viewer():onClose() end)
    step(0.8, function()
        check(n .. "closed: off again", now():find("^off") ~= nil and not hw.on, now())
        check(n .. "it wakes from sleep off, too", pd.fl_was_on == false, pd.fl_was_on)
        pd:turnOnFrontlight()
    end)
    step(0.3, function() check(n .. "and the next toggle brings his own level back", now() == "on level 35 warmth 40", now()) set(95, 0) openPicture() end)
    step(0.8, function() check(n .. "reading brighter than the picture's light: left as bright", now() == "on level 95 warmth 0", now()) viewer():onClose() end)
    step(0.4, function() check(n .. "... and after", now() == "on level 95 warmth 0", now()) set(12, 70) openPicture() end)
    step(0.8, function()
        viewer():onTap(nil, { pos = Geom:new{ x = 600, y = 700, w = 0, h = 0 } })
        local b = viewer().button_table:getButtonById("crossplay_light")
        check(n .. "a tap shows the row with the level", viewer().buttons_visible == true and b ~= nil and b.text == "Light: 80 %", b and b.text)
        check(n .. "the viewer's own buttons are still there", viewer().button_table:getButtonById("scale") ~= nil
            and viewer().button_table:getButtonById("rotate") ~= nil and viewer().button_table:getButtonById("close") ~= nil)
        shot(kind .. "-buttons")
        button(1) button(1)
    end)
    step(0.3, function()
        check(n .. "less, twice: 60 %", now() == "on level 60 warmth 0" and viewer().button_table:getButtonById("crossplay_light").text == "Light: 60 %", now())
        button(2)
    end)
    step(0.3, function()
        check(n .. "the middle: the light he reads with", now() == "on level 12 warmth 70", now())
        check(n .. "... and says so", viewer().button_table:getButtonById("crossplay_light").text == "Light: as you read")
        viewer():onClose()
    end)
    step(0.4, function() check(n .. "closed: nothing changed", now() == "on level 12 warmth 70", now()) hw.log = {} openPicture() end)
    step(0.8, function()
        check(n .. "switched off, the next picture leaves the light alone", #hw.log == 0, table.concat(hw.log, " "))
        button(3)
    end)
    step(0.3, function() check(n .. "more: on again, at his 60 %", now() == "on level 60 warmth 0", now()) viewer():onClose() end)
    step(0.4, function() openPicture() end)
    step(0.8, function()
        check(n .. "the next picture has his 60 %", now() == "on level 60 warmth 0", now())
        viewer():handleEvent(Event:new("Exit")) -- what KOReader broadcasts first; the picture alone gets it here
        check(n .. "leaving KOReader with a picture up: his light first", now() == "on level 12 warmth 70", now())
    end)
    step(0.3, function() viewer():onClose() end)
    step(0.3, function() check(n .. "... and closing it then changes nothing", now() == "on level 12 warmth 70", now()) hw.log = {} openPicture() end)
    step(0.05, function() viewer():onClose() end)
    step(0.8, function() check(n .. "opened and closed at once: never lit", #hw.log == 0, table.concat(hw.log, " ")) end)
end
step(0.1, function() stand("kobo") G_reader_settings:delSetting("crossplay_picture_light") set(12, 70) end)
book(RADS)
step(0.2, openPicture)
step(0.8, function() check("Rads: the same", viewer() ~= nil and now() == "on level 80 warmth 0", now()) viewer():onClose() end)
step(0.4, function() check("Rads: and back", now() == "on level 12 warmth 70", now()) end)
-- The space around the picture, against the ground of the buttons under it: white in light mode, black in dark mode.
-- The fixture runs from black at its left edge to white at its right edge, and keeps that in both.
local function clearNotes()
    for k = #UIManager._window_stack, 1, -1 do
        local w = UIManager._window_stack[k].widget
        if w == viewer() then break end
        UIManager:close(w)
    end
end
local function pixel(x, y) return Screen.bb:getPixel(math.floor(x), math.floor(y)):getColor8().a end
local function near(a, b) return math.abs(a - b) <= 12 end
local function around(name, dark)
    local wg, d = viewer()._image_wg, viewer().button_table.dimen
    local iw, ih = wg._bb:getWidth(), wg._bb:getHeight()
    local x, y = wg.dimen.x - wg._offset_x, wg.dimen.y - wg._offset_y
    local ground = pixel(d.x + 12, d.y + 12)
    local W = wg.dimen.x + wg.dimen.w / 2
    local above, below = pixel(W, wg.dimen.y + 4), pixel(W, wg.dimen.y + wg.dimen.h - 4)
    local black, white = pixel(x + 3, y + ih / 2), pixel(x + iw - 4, y + ih / 2)
    check(name .. ": the space above and below is the ground's colour", y - wg.dimen.y > 20 and near(above, ground) and near(below, ground),
        above .. " " .. below .. " ground " .. ground)
    check(name .. ": the picture keeps its own colours", near(black, dark and ground or 255 - ground) and near(white, dark and 255 - ground or ground), black .. " " .. white)
end
step(0.2, openPicture)
step(0.8, function()
    clearNotes()
    viewer():onTap(nil, { pos = Geom:new{ x = 600, y = 700, w = 0, h = 0 } })
    UIManager:forceRePaint()
    around("light mode", false)
    UIManager:broadcastEvent(Event:new("ToggleNightMode"))
end)
step(0.8, function()
    UIManager:forceRePaint()
    around("dark mode", true)
    shot("dark")
    viewer():onZoomIn(3)
    UIManager:forceRePaint()
    shot("dark-zoomed")
    UIManager:broadcastEvent(Event:new("ToggleNightMode"))
    viewer():onClose()
end)
book(NOVEL)
step(0.2, function() hw.log = {} openPicture() end)
step(0.8, function()
    check("another book: its picture leaves the light alone", viewer() ~= nil and #hw.log == 0, table.concat(hw.log, " "))
    check("... and has no light row", viewer().button_table:getButtonById("crossplay_light") == nil)
    viewer():onClose()
end)
local real = os.getenv("PL_BOOK")
if real then
    local file = home .. "/books/AMBOSS/PHD/Unit 1/real.epub"
    step(0.1, function() os.execute("cp '" .. real .. "' '" .. file .. "'") end)
    book(file)
    step(0.5, function()
        local doc = ReaderUI.instance.document
        for p = 1, doc:getPageCount() do
            ReaderUI.instance:handleEvent(Event:new("GotoPage", p))
            UIManager:forceRePaint()
            for y = 0.15, 0.85, 0.1 do
                if not viewer() then
                    local pos = { x = math.floor(Screen:getWidth() / 2), y = math.floor(Screen:getHeight() * y) }
                    if doc:getImageFromPosition({ x = pos.x, y = pos.y, page = p }, false, false) then
                        ReaderUI.instance.highlight:onHold(nil, { ges = "hold", pos = Geom:new{ x = pos.x, y = pos.y, w = 0, h = 0 } })
                    end
                end
            end
            if viewer() and viewer().image and viewer().image:getWidth() == viewer().image:getHeight() then viewer():onClose() end -- its QR code
            if viewer() then break end
        end
        check("a picture of the real article", viewer() ~= nil)
    end)
    step(0.8, function() clearNotes() shot("real-1") viewer():onTap(nil, { pos = Geom:new{ x = 600, y = 700, w = 0, h = 0 } }) shot("real-2-buttons") end)
    step(0.3, function() UIManager:broadcastEvent(Event:new("ToggleNightMode")) end)
    step(0.8, function() shot("real-3-dark") UIManager:broadcastEvent(Event:new("ToggleNightMode")) viewer():onClose() end)
end
step(0.3, function() end)
run()
