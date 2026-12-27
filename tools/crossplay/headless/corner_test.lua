-- The bottom-right corner in a book (crossplay_corner.lua), headless at the Verta's size.
-- Driven by tools/crossplay/corner/run_e2e.sh.
--   * one tap is the status bar's own tap (its next content), after the 0.4 s it waits for a second tap; it
--     never turns the page and opens no menu (Asir, Dec 26: "I do want night mode toggle on bottom right double
--     tap but I don't id to skip pages. I think bottom right used to go through the bottom bar before. Not next
--     page."). Until 0.5.12 it opened the rotation menu, and in 0.5.13 it turned the page.
--   * the right part of the status bar does the same, and the rest of the status bar cycles at once, as it did
--   * two taps toggle night mode, open no menu, turn no page and leave the status bar as it was
--   * two taps further apart than the limit are two taps on the status bar
--   * all of it in landscape, and gone with the switch off
--   * the rotation menu itself, which the library's top-right corner still opens: its rows, a turn, the ways out
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local Device = require("device")
local ReaderUI = require("apps/reader/readerui")
local InfoMessage = require("ui/widget/infomessage")
local shots = os.getenv("KO_SHOTS")

-- This module's log lines, as they are written.
local logs = {}
do
    local logger = require("logger")
    local real = logger.info
    logger.info = function(...)
        local first = ...
        if type(first) == "string" and first:find("^CrossPlay CORNER") then logs[#logs + 1] = first end
        return real(...)
    end
end
local function logged(text)
    local n = 0
    for _i, line in ipairs(logs) do
        if line:find(text, 1, true) then n = n + 1 end
    end
    return n
end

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
local function closeMenu()
    -- Our own rows dialog, not a ButtonDialog: close whatever is on top of the reader.
    local w = top()
    if w and w ~= ReaderUI.instance and getmetatable(w) ~= InfoMessage then UIManager:close(w) end
end
local function footer()
    return ReaderUI.instance.view.footer
end
local function pageNow()
    return ReaderUI.instance.view.state.page
end
local function night()
    return G_reader_settings:isTrue("night_mode")
end
local function onlyBook()
    return top() == ReaderUI.instance
end
local function corner()
    local S = Device.screen
    return S:getWidth() - 55, S:getHeight() - 55
end
-- In the corner's target but above the status bar's own strip (the bottom thirteenth).
local function corner_above_bar()
    local S = Device.screen
    return S:getWidth() - 55, math.floor(S:getHeight() * 0.87)
end
local function footer_right()
    local S = Device.screen
    return math.floor(S:getWidth() * 0.75), S:getHeight() - 40
end
local function footer_left()
    local S = Device.screen
    return math.floor(S:getWidth() * 0.30), S:getHeight() - 40
end

-- How often the status bar went to its next content, and every page turn asked for.
local cycles, turns = 0, 0
local function watch()
    local f = footer()
    if f.test_watched then return end
    f.test_watched = true
    local toggle = f.onToggleFooterMode
    f.onToggleFooterMode = function(self, ...)
        cycles = cycles + 1
        return toggle(self, ...)
    end
    local ui = ReaderUI.instance
    for _i, mod in ipairs({ ui.rolling, ui.paging }) do
        if mod and mod.onGotoViewRel then
            local turn = mod.onGotoViewRel
            mod.onGotoViewRel = function(self, ...)
                turns = turns + 1
                return turn(self, ...)
            end
        end
    end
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
    check("the book has pages to turn", ReaderUI.instance.document:getPageCount() >= 16 and pageNow() < 3,
        "page " .. tostring(pageNow()) .. " of " .. tostring(ReaderUI.instance.document:getPageCount()))
    check("the log names the corner: one tap the status bar, two taps night mode",
        logged("CrossPlay CORNER bottom right: one tap the status bar, two taps night mode") == 1, table.concat(logs, " / "))
    watch()
end)

-- A real tap (XTest) goes through the gesture detector into the zone, not just a
-- gesture event handed to the widget.
local real_page, real_mode
step(0.3, function()
    real_page, real_mode = pageNow(), footer().mode
    cycles, turns = 0, 0
    local x, y = corner()
    os.execute("python3 " .. os.getenv("KO_CORNER_XTAP") .. " single " .. x .. " " .. y .. " &")
end)
step(1.2, function(last)
    -- The tap comes from a separate process through X: under load (the release gates run four suites at once) it
    -- can land late, and the bar then waits its 0.4 s; so wait for it, up to 6 s more.
    if cycles == 0 and turns == 0 and onlyBook() and not last then return "wait" end
    check("real input: one tap is one tap on the status bar", cycles == 1 and footer().mode ~= real_mode,
        "cycles " .. cycles .. ", mode " .. tostring(real_mode) .. " -> " .. tostring(footer().mode))
    check("real input: ... no page is turned", pageNow() == real_page and turns == 0, "page " .. (pageNow() - real_page) .. ", turns " .. turns)
    check("real input: ... and no menu opens", onlyBook(), topName())
    closeMenu()
end)

-- One tap in the corner: the status bar's next content, after the wait for a second tap. No page, no menu.
local footer_mode, page
step(0.6, function()
    footer_mode, page = footer().mode, pageNow()
    cycles, turns = 0, 0
    tapAt(corner())
    -- (in the same moment: the tap is waiting for a second one)
    check("one tap in the corner does nothing at once (it waits for a second tap)", cycles == 0 and turns == 0
        and pageNow() == page and onlyBook(), "cycles " .. cycles .. ", turns " .. turns)
end)
step(0.7, function()
    check("... then the status bar shows its next content", cycles == 1 and footer().mode ~= footer_mode,
        "cycles " .. cycles .. ", mode " .. tostring(footer_mode) .. " -> " .. tostring(footer().mode))
    check("... the page is not turned", pageNow() == page and turns == 0, "page " .. (pageNow() - page) .. ", turns " .. turns)
    check("... and no menu comes", onlyBook() and not rotationMenuOpen(), topName())
    shot("corner-one-tap")
    closeMenu()
end)

-- The corner's target above the bar's own strip: the same, not the page turn the page around it makes.
step(0.3, function()
    footer_mode, page = footer().mode, pageNow()
    cycles, turns = 0, 0
    tapAt(corner_above_bar())
end)
step(0.7, function()
    check("the corner above the bar: the status bar's next content too", cycles == 1 and footer().mode ~= footer_mode,
        "cycles " .. cycles)
    check("... and no page turned", pageNow() == page and turns == 0 and onlyBook(), "page " .. (pageNow() - page) .. ", turns " .. turns)
end)

-- The right part of the status bar.
step(0.3, function()
    footer_mode, page = footer().mode, pageNow()
    cycles, turns = 0, 0
    tapAt(footer_right())
end)
step(0.7, function()
    check("right part of the status bar: its next content", cycles == 1 and footer().mode ~= footer_mode, "cycles " .. cycles)
    check("... and no page turned", pageNow() == page and turns == 0 and onlyBook(), "page " .. (pageNow() - page) .. ", " .. topName())
    closeMenu()
end)

-- The rest of the status bar still cycles its content, at once.
local left_before
step(0.3, function()
    left_before = footer().mode
    cycles = 0
    tapAt(footer_left())
    check("rest of the status bar cycles at once, as it did", cycles == 1 and footer().mode ~= left_before,
        "mode " .. tostring(left_before) .. " -> " .. tostring(footer().mode))
end)
step(0.5, function()
    check("... once", cycles == 1 and not rotationMenuOpen(), "cycles " .. cycles)
end)

-- Two taps: night mode, no menu, no page turned, and the status bar as it was.
local night_page, night_mode
step(0.3, function()
    night_page, night_mode = pageNow(), footer().mode
    cycles, turns = 0, 0
    tapAt(corner())
end)
step(0.12, function()
    tapAt(corner())
end)
step(0.6, function()
    check("two taps turn night mode on", night())
    check("two taps open no menu", onlyBook(), topName())
    check("two taps turn no page", pageNow() == night_page and turns == 0, "page " .. (pageNow() - night_page) .. ", turns " .. turns)
    check("two taps leave the status bar as it was", cycles == 0 and footer().mode == night_mode,
        "cycles " .. cycles .. ", mode " .. tostring(night_mode) .. " -> " .. tostring(footer().mode))
    shot("corner-night")
end)
step(0.2, function()
    tapAt(corner())
end)
step(0.12, function()
    tapAt(corner())
end)
step(0.6, function()
    check("two taps turn night mode off", not night())
    check("... the page and the bar as they were again", pageNow() == night_page and turns == 0 and cycles == 0,
        "page " .. (pageNow() - night_page) .. ", cycles " .. cycles)
end)
-- The status bar's part is one target with the corner: a tap on each is two taps.
step(0.3, function()
    tapAt(footer_right())
end)
step(0.12, function()
    tapAt(corner())
end)
step(0.6, function()
    check("a tap on the bar's right part and one in the corner are two taps: night mode on", night() and pageNow() == night_page
        and cycles == 0, "page " .. (pageNow() - night_page) .. ", cycles " .. cycles)
    tapAt(corner())
end)
step(0.12, function()
    tapAt(footer_right())
end)
step(0.6, function()
    check("... and off", not night() and pageNow() == night_page and cycles == 0 and onlyBook(), "cycles " .. cycles)
end)

-- Two taps further apart than the limit: two taps on the status bar.
step(0.3, function()
    cycles, turns = 0, 0
    tapAt(corner())
end)
step(0.6, function()
    tapAt(corner())
end)
step(0.7, function()
    check("two taps 0.6 s apart are two taps on the status bar, not night mode", cycles == 2 and not night() and onlyBook()
        and turns == 0, "cycles " .. cycles .. ", night " .. tostring(night()) .. ", turns " .. turns)
end)
-- Three quick taps: night mode on the second, the third is a tap of its own.
step(0.3, function()
    cycles, turns = 0, 0
    tapAt(corner())
end)
step(0.1, function()
    tapAt(corner())
end)
step(0.1, function()
    tapAt(corner())
end)
step(0.7, function()
    check("three quick taps: night mode once, then one tap on the status bar", night() and cycles == 1 and turns == 0,
        "cycles " .. cycles .. ", turns " .. turns)
    tapAt(corner())
end)
step(0.1, function()
    tapAt(corner())
end)
step(0.6, function()
    check("... and off again", not night())
end)

-- Landscape.
local land_page
step(0.2, function()
    Device.screen:setRotationMode(3)
    UIManager:broadcastEvent(Event:new("ScreenResize", Device.screen:getSize()))
    UIManager:onRotation()
end)
step(0.7, function()
    land_page = pageNow()
    cycles, turns = 0, 0
    tapAt(corner())
end)
step(0.7, function()
    check("landscape: one tap is one tap on the status bar", cycles == 1, "cycles " .. cycles)
    check("landscape: ... no page turned and no menu", pageNow() == land_page and turns == 0 and onlyBook(),
        "page " .. (pageNow() - land_page) .. ", " .. topName())
    shot("corner-landscape")
    cycles = 0
    tapAt(corner())
end)
step(0.12, function()
    tapAt(corner())
end)
step(0.6, function()
    check("landscape: two taps turn night mode on, the page and the bar as they were", night() and pageNow() == land_page
        and cycles == 0, "page " .. (pageNow() - land_page) .. ", cycles " .. cycles)
    tapAt(corner())
end)
step(0.12, function()
    tapAt(corner())
end)
step(0.6, function()
    check("landscape: ... and off", not night() and pageNow() == land_page)
    Device.screen:setRotationMode(0)
    UIManager:broadcastEvent(Event:new("ScreenResize", Device.screen:getSize()))
    UIManager:onRotation()
    check("none of those taps put the rotation menu up", logged("CrossPlay CORNER: rotation menu (") == 0,
        tostring(logged("CrossPlay CORNER: rotation menu (")))
    check("each pair of taps has its night mode line", logged("CrossPlay CORNER two taps: night mode") == 8,
        tostring(logged("CrossPlay CORNER two taps: night mode")))
    check("each single tap has its status bar line", logged("CrossPlay CORNER one tap: the status bar") == 8
        and logged("(from the corner above it)") == 1, tostring(logged("CrossPlay CORNER one tap: the status bar")) .. ", above: "
        .. tostring(logged("(from the corner above it)")))
end)

-- The rotation menu itself. A tap in a book no longer opens it; the library's top-right corner does
-- (library_corners_test.lua), and a held page button turns the screen. What follows is the menu's own
-- behaviour, with the menu put up over the book by the test and turning the book the way the reader is turned.
-- Picking a turn, or leaving the menu without one, leaves nothing over what is under it. 0.3.22 closed only
-- the inner box: an invisible full-screen layer stayed on top, sized to the old orientation, took
-- every tap and key (Back, Home, Menu, sleep and wake) and drew the menu again after each turn
-- (Asir, Dec 13: "trapping me on the book ... never left the screen and moved around after I rotated").
local function openMenu()
    return require("crossplay_corner").rotationMenu(function(turn)
        if turn == 2 then
            UIManager:broadcastEvent(Event:new("InvertRotation"))
        else
            UIManager:broadcastEvent(Event:new("IterateRotation", turn < 0))
        end
    end)
end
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
local function key(name)
    local Key = require("device/key")
    UIManager:sendEvent(Event:new("KeyPress", Key:new(name, {})))
    UIManager:sendEvent(Event:new("KeyRelease", Key:new(name, {})))
end
local rot_before, page_before
step(1.0, function()
    rot_before = Device.screen:getRotationMode()
    openMenu()
end)
step(0.7, function()
    local rows = rowsOf(top())
    check("menu: four rows", #rows == 4, tostring(#rows) .. " row(s)")
    local labels = {}
    for _i, row in ipairs(rows) do labels[#labels + 1] = textOf(row) end
    local seen = table.concat(labels, "|")
    -- The names say what happens to the screen, and each row carries its turn icon.
    check("menu has the three rotations", seen:find("Rotate left", 1, true) ~= nil
        and seen:find("Upside down", 1, true) ~= nil and seen:find("Rotate right", 1, true) ~= nil, seen)
    shot("corner-menu")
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
    openMenu()
end)
step(0.7, function()
    check("turn: the menu opens again in the new orientation", rotationMenuOpen(), topName())
    local row = rowNamed("Rotate right")
    if row then
        local d = row.dimen
        tapAt(d.x + math.floor(d.w / 2), d.y + math.floor(d.h / 2))
    end
end)
step(1.2, function()
    check("turn: back upright", Device.screen:getRotationMode() == rot_before, "rotation " .. Device.screen:getRotationMode())
    check("turn: nothing left after the second turn", onlyBook(), topName())
    page_before = pageNow()
    openMenu()
end)
step(0.7, function()
    check("dismiss: menu open", rotationMenuOpen(), topName())
    -- Left edge, middle height: a page-turn zone if the tap went through.
    tapAt(40, math.floor(Device.screen:getHeight() / 2))
end)
step(0.5, function()
    check("dismiss: a tap outside the box closes the menu", onlyBook(), topName())
    check("dismiss: ... without turning the screen", Device.screen:getRotationMode() == rot_before)
    check("dismiss: ... or the page", pageNow() == page_before, tostring(pageNow()) .. " vs " .. tostring(page_before))
    openMenu()
end)
step(0.7, function()
    check("hold: menu open", rotationMenuOpen(), topName())
    -- Asir's press: held past the interval, so the detector sends a hold, not a tap.
    holdAt(40, math.floor(Device.screen:getHeight() / 2))
end)
step(0.5, function()
    check("hold: a slow press outside closes it too", onlyBook(), topName())
    check("hold: ... without turning the page", pageNow() == page_before)
    openMenu()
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
    openMenu()
end)
step(0.7, function()
    check("dismiss: menu open again", rotationMenuOpen(), topName())
    key("Back")
end)
step(0.4, function()
    check("dismiss: Back closes the menu", onlyBook(), topName())
    openMenu()
end)
step(0.7, function()
    check("dismiss: menu open for Home", rotationMenuOpen(), topName())
    key("Home")
end)
step(0.6, function()
    -- The Verta has no Back key: ButtonShortcuts turns Home into Back over a window that takes Back.
    check("dismiss: Home closes the menu and stays in the book", onlyBook(), topName())
    openMenu()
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

-- A tap that is still waiting when the corner is told to forget it (the book closes, the reader sleeps) does nothing.
step(0.3, function()
    cycles, turns = 0, 0
    tapAt(corner())
    require("crossplay_corner").cancel()
end)
step(0.7, function()
    check("a waiting tap that is cancelled does nothing later", cycles == 0 and turns == 0 and onlyBook(), "cycles " .. cycles)
end)

-- Switch off: the corner goes back to the stock behaviour (status bar cycles), and two taps are two taps.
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
    check("its help says what the corner does now, and where the screen is turned",
        found ~= nil and tostring(found.help_text):find("never turns the page", 1, true) ~= nil
        and tostring(found.help_text):find("night mode", 1, true) ~= nil
        and tostring(found.help_text):find("hold a page button", 1, true) ~= nil
        and tostring(found.help_text):find("turns the page forward", 1, true) == nil
        and tostring(found.help_text):find("opens the rotation menu", 1, true) == nil, found and tostring(found.help_text))
    if found then found.callback() end
    check("switch now off", cp.settings.corner_shortcuts == false)
end)
step(0.3, function()
    check("zones removed", ReaderUI.instance._crossplay_corner_installed == nil)
    tapAt(corner())
end)
step(0.12, function()
    tapAt(corner())
end)
step(0.6, function()
    check("off: two taps in the corner no longer switch night mode, and no menu", not night() and not rotationMenuOpen(), topName())
    shot("corner-off")
    closeMenu()
    -- and back on for the record
    ReaderUI.instance.crossplay.settings.corner_shortcuts = true
    require("crossplay_corner").install(ReaderUI.instance)
end)

run(1)
