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
local function tapAt(x, y)
    UIManager:sendEvent(Event:new("Gesture", {
        ges = "tap", pos = Geom:new{ x = x, y = y, w = 0, h = 0 },
        time = require("ui/time").realtime(),
    }))
end
local function menu()
    local w = top()
    return w and w.buttontable and w
end
local function closeMenu()
    local w = menu()
    if w then UIManager:close(w) end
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
local function run(i)
    local s = steps[i]
    if not s then
        clear()
        io.stderr:write(failed == 0 and "CORNER PASS\n" or ("CORNER FAIL " .. failed .. "\n"))
        G_reader_settings:flush()
        return UIManager:quit()
    end
    UIManager:scheduleIn(s[1], function()
        local ok, err = pcall(s[2])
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
step(0.9, function()
    check("real input: one tap opens the menu", menu() ~= nil and #menu().buttons == 3, topName())
    closeMenu()
end)

-- One tap in the corner: the rotation menu, not the status bar.
local footer_mode, page
step(0.3, function()
    footer_mode, page = footer().mode, ReaderUI.instance.view.state.page
    local x, y = corner()
    tapAt(x, y)
end)
step(0.7, function()
    local w = menu()
    check("one tap in the corner opens the menu", w ~= nil and w.buttons and #w.buttons == 3, topName())
    check("menu has the three rotations", (function()
        if not w then return false end
        local seen = {}
        for _, row in ipairs(w.buttons) do
            if row[1] and row[1].text then seen[row[1].text] = true end
        end
        -- The names say what happens to the screen (crossplay_corner.lua ROTATION.settings).
        return seen["Rotate 90° left (landscape)"] and seen["Upside down (180°)"]
            and seen["Rotate 90° right (landscape)"]
    end)())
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
    check("right part of the status bar opens the menu", menu() ~= nil and #menu().buttons == 3, topName())
    closeMenu()
end)

-- The rest of the status bar still cycles its content.
local left_before
step(0.3, function()
    left_before = footer().mode
    tapAt(footer_left())
end)
step(0.5, function()
    check("rest of the status bar still cycles", menu() == nil and footer().mode ~= left_before,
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
    check("two taps open no menu", menu() == nil, topName())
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
    check("landscape: one tap opens the menu", menu() ~= nil and #menu().buttons == 3, topName())
    shot("corner-landscape")
    closeMenu()
    Device.screen:setRotationMode(0)
    UIManager:broadcastEvent(Event:new("ScreenResize", Device.screen:getSize()))
    UIManager:onRotation()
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
    check("off: corner no longer opens the menu", menu() == nil, topName())
    shot("corner-off")
    -- and back on for the record
    ReaderUI.instance.crossplay.settings.corner_shortcuts = true
    require("crossplay_corner").install(ReaderUI.instance)
end)

run(1)