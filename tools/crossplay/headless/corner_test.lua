-- Bottom-right corner shortcuts (crossplay_corner.lua), headless at the Verta's size.
-- Driven by tools/crossplay/corner/run_e2e.sh.
--   * one tap opens the three-action rotation menu where the finger is
--   * the right part of the status bar no longer cycles the status bar
--   * the rest of the status bar still cycles it
--   * two taps toggle night mode and open no menu
--   * both work in landscape, after a restart, and go away with the switch off
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local Device = require("device")
local ReaderUI = require("apps/reader/readerui")
local InfoMessage = require("ui/widget/infomessage")
local shots = os.getenv("KO_SHOTS")

local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-70s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local function clear()
    for i = #UIManager._window_stack, 1, -1 do
        local e = UIManager._window_stack[i]
        if e and getmetatable(e.widget) == InfoMessage then UIManager:close(e.widget) end
    end
end
local function top()
    local st = UIManager._window_stack
    for i = #st, 1, -1 do
        local w = st[i].widget
        if getmetatable(w) ~= InfoMessage and not w.toast then return w end
    end
end
local function topName()
    local w = top()
    if not w then return "none" end
    if w == ReaderUI.instance then return "reader" end
    return tostring(w.name or "?")
end
local function shot(name)
    clear()
    UIManager:setDirty("all", "full")
    UIManager:forceRePaint()
    Device.screen:shot(shots .. "/" .. name .. ".png")
end
local function gustAt(ges, x, y)
    UIManager:sendEvent(Event:new("Gesture", {
        ges = ges, pos = Geom:new{ x = x, y = y, w = 0, h = 0 },
        time = require("ui/time").realtime(),
    }))
end
local function tapAt(x, y) gustAt("tap", x, y) end
-- What the gesture detector sends when a press outlasts the hold interval (900 ms on the Verta).
local function holdAt(x, y) gustAt("hold", x, y) end
local function rotationMenuOpen()
    local w = top()
    if not w or w == ReaderUI.instance then return false end
    local function has_row(x, depth)
        if type(x) ~= "table" or (depth or 0) > 6 then return false end
        if x.onTapRow then return true end
        for i = 1, #x do
            if has_row(x[i], (depth or 0) + 1) then return true end
        end
        return false
    end
    return has_row(w)
end
local function menu()
    local w = top()
    return w and w.buttontable and w
end
local function closeMenu()
    -- Our own rows dialog, not a ButtonDialog: close whatever is on top of the reader.
    local w = top()
    if w and w ~= ReaderUI.instance and getmetatable(w) ~= InfoMessage then UIManager:close(w) end
end
local function footer()
    return ReaderUI.instance.view.footer
end
local function corner()
    local S = Device.screen
    return S:getWidth() - 55, S:getHeight() - 55
end
local function footer_right()
    local S = Device.screen
    return math.floor(S:getWidth() * 0.75), S:getHeight() - 40
end
local function footer_left()
    local S = Device.screen
    return math.floor(S:getWidth() * 0.30), S:getHeight() - 40
end

local steps = {}
local function step(delay, fn) steps[#steps + 1] = { delay, fn } end
local wait_tries = 0
local function run(i)
    local s = steps[i]
    if not s then
        clear()
        io.stderr:write(failed == 0 and "CORNER PASS\n" or ("CORNER FAIL " .. failed .. "\n"))
        G_reader_settings:flush()
        return UIManager:quit()
    end
    UIManager:scheduleIn(s[1], function()
        -- A step may return "wait" to be tried again 0.3 s later (up to 20 times); its last try is told so.
        local ok, err = pcall(s[2], wait_tries >= 20)
        if ok and err == "wait" and wait_tries < 20 then
            wait_tries = wait_tries + 1
            steps[i] = { 0.3, s[2] }
            return run(i)
        end
        wait_tries = 0
        if not ok then check("step " .. i .. " ran without error", false, tostring(err)) end
        run(i + 1)
    end)
end

ReaderUI:showReader(os.getenv("KO_TEST_BOOK"))

-- The emulator puts an info box over the book (none on the Verta).
step(3, function()
    clear()
    check("book open", top() == ReaderUI.instance, topName())
    local ui = ReaderUI.instance
    check("corner zones installed", ui._crossplay_corner_installed == true
        and ui._zones.crossplay_corner_actions ~= nil and ui._zones.crossplay_corner_footer ~= nil)
    check("footer still registered", ui._zones.readerfooter_tap ~= nil)
    check("stock corner overridden", ui._zones.tap_right_bottom_corner == nil
        or (function()
            for _, z in ipairs(ui._ordered_touch_zones) do
                if z.def.id == "crossplay_corner_actions" then return true end
            end
        end)())
end)

-- A real tap (XTest) goes through the gesture detector into the zone, not just a
-- gesture event handed to the widget.
step(0.3, function()
    local x, y = corner()
    os.execute("python3 " .. os.getenv("KO_CORNER_XTAP") .. " single " .. x .. " " .. y .. " &")
end)
step(0.9, function(last)
    -- The tap comes from a separate process through X: under load (the release gates run four suites at once) it
    -- can land after 0.9 s, so wait for it, up to 6 s more.
    if not rotationMenuOpen() and not last then return "wait" end
    check("real input: one tap opens the menu", rotationMenuOpen(), topName())
    closeMenu()
end)

-- One tap in the corner: the rotation menu, not the status bar.
local footer_mode, page
step(0.3, function()
    footer_mode, page = footer().mode, ReaderUI.instance.view.state.page
    local x, y = corner()
    tapAt(x, y)
end)
local function rowsOf(w, out)
    out = out or {}
    if type(w) ~= "table" then return out end
    if w.onTapRow then out[#out + 1] = w end
    for i = 1, #w do rowsOf(w[i], out) end
    return out
end
local function textOf(row)
    local t = ""
    local function walk(w)
        if type(w) ~= "table" then return end
        if type(w.text) == "string" then t = t .. " " .. w.text end
        for i = 1, #w do walk(w[i]) end
    end
    walk(row)
    return t
end
step(0.7, function()
    local rows = rowsOf(top())
    check("one tap in the corner opens the menu", #rows == 3, tostring(#rows) .. " row(s)")
    local labels = {}
    for _i, row in ipairs(rows) do labels[#labels + 1] = textOf(row) end
    local seen = table.concat(labels, "|")
    -- The names say what happens to the screen, and each row carries its turn icon.
    check("menu has the three rotations", seen:find("Rotate left", 1, true) ~= nil
        and seen:find("Upside down", 1, true) ~= nil and seen:find("Rotate right", 1, true) ~= nil, seen)
    check("status bar not cycled", footer().mode == footer_mode, "mode " .. tostring(footer().mode))
    check("page did not change", ReaderUI.instance.view.state.page == page)
    shot("corner-menu")
    closeMenu()
end)

-- The right part of the status bar: the old build cycled it here.
step(0.3, function()
    tapAt(footer_right())
end)
step(0.7, function()
    check("right part of the status bar opens the menu", rotationMenuOpen(), topName())
    closeMenu()
end)

-- The rest of the status bar still cycles its content.
local left_before
step(0.3, function()
    left_before = footer().mode
    tapAt(footer_left())
end)
step(0.5, function()
    check("rest of the status bar still cycles", not rotationMenuOpen() and footer().mode ~= left_before,
        "mode " .. tostring(left_before) .. " -> " .. tostring(footer().mode))
end)

-- Two taps: night mode, no menu.
step(0.3, function()
    local x, y = corner()
    tapAt(x, y)
end)
step(0.12, function()
    local x, y = corner()
    tapAt(x, y)
end)
step(0.4, function()
    check("two taps turn night mode on", G_reader_settings:isTrue("night_mode"))
    check("two taps open no menu", not rotationMenuOpen(), topName())
    shot("corner-night")
end)
step(0.2, function()
    local x, y = corner()
    tapAt(x, y)
end)
step(0.12, function()
    local x, y = corner()
    tapAt(x, y)
end)
step(0.4, function()
    check("two taps turn night mode off", not G_reader_settings:isTrue("night_mode"))
end)

-- Landscape.
step(0.2, function()
    Device.screen:setRotationMode(3)
    UIManager:broadcastEvent(Event:new("ScreenResize", Device.screen:getSize()))
    UIManager:onRotation()
end)
step(0.5, function()
    local x, y = corner()
    tapAt(x, y)
end)
step(0.7, function()
    check("landscape: one tap opens the menu", rotationMenuOpen(), topName())
    shot("corner-landscape")
    closeMenu()
    Device.screen:setRotationMode(0)
    UIManager:broadcastEvent(Event:new("ScreenResize", Device.screen:getSize()))
    UIManager:onRotation()
end)

-- Picking a turn, or leaving the menu without one, leaves nothing over the book. 0.3.22 closed only
-- the inner box: an invisible full-screen layer stayed on top, sized to the old orientation, took
-- every tap and key (Back, Home, Menu, sleep and wake) and drew the menu again after each turn
-- (Asir, Dec 13: "trapping me on the book ... never left the screen and moved around after I rotated").
local function rowNamed(label)
    local found
    local function walk(x, depth)
        if found or type(x) ~= "table" or depth > 8 then return end
        if x.onTapRow then
            local function text(n, d)
                if type(n) ~= "table" or d > 4 then return end
                if n.text then return n.text end
                for i = 1, #n do local t = text(n[i], d + 1); if t then return t end end
            end
            if text(x, 0) == label then found = x; return end
        end
        for i = 1, #x do walk(x[i], depth + 1) end
    end
    walk(top(), 0)
    return found
end
local function onlyBook()
    return top() == ReaderUI.instance
end
local function key(name)
    local Key = require("device/key")
    UIManager:sendEvent(Event:new("KeyPress", Key:new(name, {})))
    UIManager:sendEvent(Event:new("KeyRelease", Key:new(name, {})))
end
local rot_before, page_before
step(0.3, function()
    rot_before = Device.screen:getRotationMode()
    tapAt(corner())
end)
step(0.7, function()
    local row = rowNamed("Rotate left")
    check("turn: the menu has a Rotate left row", row ~= nil, topName())
    if row then
        local d = row.dimen
        tapAt(d.x + math.floor(d.w / 2), d.y + math.floor(d.h / 2))
    end
end)
step(1.2, function()
    check("turn: a real tap on Rotate left turns the book", Device.screen:getRotationMode() ~= rot_before,
        "rotation " .. Device.screen:getRotationMode())
    check("turn: nothing is left over the book", onlyBook(), topName())
    shot("corner-after-turn")
    tapAt(corner())
end)
step(0.7, function()
    check("turn: the corner works again in the new orientation", rotationMenuOpen(), topName())
    local row = rowNamed("Rotate right")
    if row then
        local d = row.dimen
        tapAt(d.x + math.floor(d.w / 2), d.y + math.floor(d.h / 2))
    end
end)
step(1.2, function()
    check("turn: back upright", Device.screen:getRotationMode() == rot_before, "rotation " .. Device.screen:getRotationMode())
    check("turn: nothing left after the second turn", onlyBook(), topName())
    page_before = ReaderUI.instance.view.state.page
    tapAt(corner())
end)
step(0.7, function()
    check("dismiss: menu open", rotationMenuOpen(), topName())
    -- Left edge, middle height: a page-turn zone if the tap went through.
    tapAt(40, math.floor(Device.screen:getHeight() / 2))
end)
step(0.5, function()
    check("dismiss: a tap outside the box closes the menu", onlyBook(), topName())
    check("dismiss: ... without turning the screen", Device.screen:getRotationMode() == rot_before)
    check("dismiss: ... or the page", ReaderUI.instance.view.state.page == page_before,
        tostring(ReaderUI.instance.view.state.page) .. " vs " .. tostring(page_before))
    tapAt(corner())
end)
step(0.7, function()
    check("hold: menu open", rotationMenuOpen(), topName())
    -- Asir's press: held past the interval, so the detector sends a hold, not a tap.
    holdAt(40, math.floor(Device.screen:getHeight() / 2))
end)
step(0.5, function()
    check("hold: a slow press outside closes it too", onlyBook(), topName())
    check("hold: ... without turning the page", ReaderUI.instance.view.state.page == page_before)
    tapAt(corner())
end)
step(0.7, function()
    check("hold: menu open on the box", rotationMenuOpen(), topName())
    local w = top()
    local c = w.box and w.box.dimen or nil
    if c then holdAt(c.x + c.w / 2, c.y + c.h / 2) end
end)
step(0.4, function()
    check("hold: a press on the box leaves it open", rotationMenuOpen(), topName())
    tapAt(40, math.floor(Device.screen:getHeight() / 2))
end)
step(0.6, function()
    check("hold: the tap after it closes", onlyBook(), topName())
    tapAt(corner())
end)
step(0.7, function()
    check("dismiss: menu open again", rotationMenuOpen(), topName())
    key("Back")
end)
step(0.4, function()
    check("dismiss: Back closes the menu", onlyBook(), topName())
    tapAt(corner())
end)
step(0.7, function()
    check("dismiss: menu open for Home", rotationMenuOpen(), topName())
    key("Home")
end)
step(0.6, function()
    -- The Verta has no Back key: ButtonShortcuts turns Home into Back over a window that takes Back.
    check("dismiss: Home closes the menu and stays in the book", onlyBook(), topName())
    tapAt(corner())
end)
step(0.7, function()
    check("accelerometer: menu open", rotationMenuOpen(), topName())
    -- What the G-sensor sends (Input:handleMiscGyroEv): SetRotationMode to the window on top.
    UIManager:sendEvent(Event:new("SetRotationMode", 1))
end)
step(1.2, function()
    check("accelerometer: a turn from the device closes the menu", onlyBook(), topName())
    check("accelerometer: ... and still turns the book", Device.screen:getRotationMode() == 1, "rotation " .. Device.screen:getRotationMode())
    UIManager:sendEvent(Event:new("SetRotationMode", rot_before))
end)
step(1.0, function()
    check("accelerometer: back upright", Device.screen:getRotationMode() == rot_before)
end)

-- Installing again (a second ReaderReady on the same UI) must not duplicate zones.
step(0.3, function()
    require("crossplay_corner").install(ReaderUI.instance)
    local n = 0
    for _, z in ipairs(ReaderUI.instance._ordered_touch_zones) do
        if z.def.id == "crossplay_corner_actions" or z.def.id == "crossplay_corner_footer" then n = n + 1 end
    end
    check("installing twice keeps one pair of zones", n == 2, tostring(n))
end)

-- Switch off: the corner goes back to the stock behaviour (status bar cycles).
step(0.3, function()
    local cp = ReaderUI.instance.crossplay
    check("switch on by default", cp and cp.settings.corner_shortcuts ~= false)
    local menu_items = {}
    cp:addToMainMenu(menu_items)
    local found
    for _, item in ipairs(menu_items.crossplay.sub_item_table) do
        local ok, t = pcall(function() return item.text_func and item.text_func() or item.text end)
        if ok and tostring(t):find("Corner shortcuts") then found = item end
    end
    check("switch is in Tools > CrossPlay", found ~= nil)
    if found then found.callback() end
    check("switch now off", cp.settings.corner_shortcuts == false)
end)
step(0.3, function()
    check("zones removed", ReaderUI.instance._crossplay_corner_installed == nil)
    local x, y = corner()
    tapAt(x, y)
end)
step(0.6, function()
    check("off: corner no longer opens the menu", not rotationMenuOpen(), topName())
    shot("corner-off")
    -- and back on for the record
    ReaderUI.instance.crossplay.settings.corner_shortcuts = true
    require("crossplay_corner").install(ReaderUI.instance)
end)

run(1)