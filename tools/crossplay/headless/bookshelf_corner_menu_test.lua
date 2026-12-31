-- Bookshelf footer corners while its start menu is open (crossplay_corner.lua bookshelfStartMenuOnTop /
-- onBookshelfStartMenuTap): the hamburger's corner closes the menu, the opposite footer corner opens the other
-- menu in one tap, and KOReader's bottom-left ToggleFrontlight no longer eats the tap.
-- Run: tools/crossplay/bookmenu/run_e2e.sh SHOTS      (BOOKMENU PASS)
-- BOOKMENU_MUTANT=1 turns the corner hook off: the old code must fail the tap checks.
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local Device = require("device")
local FM = require("apps/filemanager/filemanager")
local Dispatcher = require("dispatcher")

local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-68s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end

local lines = {}
local logger = require("logger")
local orig_info = logger.info
logger.info = function(...)
    local o = {}
    for i = 1, select("#", ...) do o[i] = tostring(select(i, ...)) end
    lines[#lines + 1] = table.concat(o, " ")
    return orig_info(...)
end
local function has(pat)
    for i = #lines, 1, -1 do if lines[i]:find(pat, 1, true) then return lines[i] end end
    return nil
end

-- Count ToggleFrontlight Dispatcher actions (what the file manager's bottom-left tap runs by default).
local light_calls = 0
local orig_exec = Dispatcher.execute
Dispatcher.execute = function(self, settings, props)
    if type(settings) == "table" and settings.toggle_frontlight then light_calls = light_calls + 1 end
    return orig_exec(self, settings, props)
end

local function clear_notices()
    local InfoMessage = require("ui/widget/infomessage")
    for i = #UIManager._window_stack, 1, -1 do
        local e = UIManager._window_stack[i]
        if e and getmetatable(e.widget) == InfoMessage then UIManager:close(e.widget) end
    end
end
local function top()
    local st = UIManager._window_stack
    for i = #st, 1, -1 do
        local w = st[i].widget
        if not (type(w) == "table" and w.toast) then return w end
    end
end
local function isStartMenu(w)
    return type(w) == "table" and type(w._root_rows) == "table" and type(w._root_region) == "table"
        and type(w._close) == "function"
end
local function isMicroGrid(w)
    return type(w) == "table" and type(w._grid_rect) == "table" and type(w.onTapClose) == "function"
end
local function shelfWidget()
    for k = #UIManager._window_stack, 1, -1 do
        local w = UIManager._window_stack[k].widget
        if type(w) == "table" and w.name == "bookshelf" and w._openStartMenu then return w end
    end
end
local function tapAt(x, y)
    UIManager:sendEvent(Event:new("Gesture", {
        ges = "tap", pos = Geom:new{ x = x, y = y, w = 0, h = 0 },
        time = require("ui/time").realtime(),
    }))
    UIManager:_checkTasks()
end
local function center(d) return d.x + math.floor(d.w / 2), d.y + math.floor(d.h / 2) end
local function rectText(d)
    return d and string.format("%d,%d %dx%d", d.x, d.y, d.w, d.h) or "nil"
end

local steps = {}
local function step(d, fn) steps[#steps + 1] = { d, fn } end
local i = 0
local function run()
    i = i + 1
    local s = steps[i]
    if not s then
        Dispatcher.execute = orig_exec
        logger.info = orig_info
        io.stderr:write(failed == 0 and "BOOKMENU PASS\n" or ("BOOKMENU FAIL " .. failed .. "\n"))
        UIManager:quit()
        return
    end
    UIManager:scheduleIn(s[1], function()
        local ok, err = pcall(s[2])
        if not ok then check("step " .. i .. " ran", false, tostring(err)) end
        run()
    end)
end

local BW
local Store

step(3.5, function()
    clear_notices()
    BW = shelfWidget()
    check("Bookshelf is the home screen on top", BW ~= nil)
    Store = require("lib/bookshelf_settings_store")
    Store.save("start_menu_position", "right")
    Store.save("micro_fullscreen_button", true)
    BW:_rebuild()
    UIManager:setDirty(BW, "ui")
    UIManager:forceRePaint()
    if os.getenv("BOOKMENU_MUTANT") then
        require("crossplay_corner").bookshelfStartMenuOnTop = function() return nil end
    end
end)

step(1.5, function()
    local w = Device.screen:getWidth()
    check("start menu hamburger at bottom right", BW._burger_dimen and BW._burger_dimen.x > w / 2,
        rectText(BW._burger_dimen))
    check("full-screen grid button at bottom left", BW._micromod_dimen and BW._micromod_dimen.x < w / 4,
        rectText(BW._micromod_dimen))
    lines, light_calls = {}, 0
    -- Open the start menu through its real footer button.
    local x, y = center(BW._burger_dimen)
    tapAt(x, y)
end)

step(1.5, function()
    check("tapping the bottom-right hamburger opens the start menu", isStartMenu(top()),
        top() and tostring(top().name or top()._root_rows ~= nil))
    lines, light_calls = {}, 0
    -- The bottom-left grid menu button, under the open start menu.
    local x, y = center(BW._micromod_dimen)
    tapAt(x, y)
    UIManager:forceRePaint()
end)

step(1.5, function()
    check("bottom-left menu tap did not toggle the front light", light_calls == 0, light_calls .. " call(s)")
    check("the start menu closed", not isStartMenu(top()), top() and tostring(top().name))
    check("the bottom-left grid menu opened in one tap", isMicroGrid(top()) or BW._micro_fullscreen ~= nil,
        top() and tostring(top().name))
    check("the corner hook logged the switch", has("CrossPlay CORNER bookshelf: the other footer menu opened over the start menu") ~= nil,
        tostring(has("CrossPlay CORNER bookshelf:") or "no line"))
end)

step(1, function()
    -- Close the grid menu from its own close X in the bottom-left corner (Bookshelf's own priority path).
    lines, light_calls = {}, 0
    local x, y = center(BW._micromod_dimen)
    tapAt(x, y)
    UIManager:forceRePaint()
end)

step(1, function()
    check("the grid menu's close X closes it without a light toggle", not isMicroGrid(top()) and light_calls == 0,
        string.format("micro=%s light=%d", tostring(isMicroGrid(top())), light_calls))
end)

step(0.8, function()
    -- Open the start menu, then tap its own close X over the hamburger.
    lines, light_calls = {}, 0
    local x, y = center(BW._burger_dimen)
    tapAt(x, y)
end)

step(1.2, function()
    check("start menu reopened from the hamburger", isStartMenu(top()))
    lines, light_calls = {}, 0
    local x, y = center(BW._burger_dimen)
    tapAt(x, y)
    UIManager:forceRePaint()
end)

step(1.2, function()
    check("tapping the close X corner closes the menu", not isStartMenu(top()))
    check("... with no light toggle", light_calls == 0, light_calls .. " call(s)")
    check("... and the corner hook logged it", has("CrossPlay CORNER bookshelf: start menu closed from its own button") ~= nil)
end)

step(0.8, function()
    -- The mirrored layout: start menu on the left, grid on the right.
    Store.save("start_menu_position", "left")
    BW:_rebuild()
    UIManager:setDirty(BW, "ui")
    UIManager:forceRePaint()
end)

step(1.2, function()
    local w = Device.screen:getWidth()
    check("left layout: hamburger bottom left", BW._burger_dimen and BW._burger_dimen.x < w / 4,
        rectText(BW._burger_dimen))
    check("left layout: grid bottom right", BW._micromod_dimen and BW._micromod_dimen.x > w / 2,
        rectText(BW._micromod_dimen))
    lines, light_calls = {}, 0
    local x, y = center(BW._burger_dimen)
    tapAt(x, y)
end)

step(1.2, function()
    check("left layout: bottom-left hamburger opens the start menu", isStartMenu(top()))
    lines, light_calls = {}, 0
    local x, y = center(BW._burger_dimen)
    tapAt(x, y) -- its close X in the bottom-left corner, where the light toggle used to win
    UIManager:forceRePaint()
end)

step(1.2, function()
    check("left layout: bottom-left close X closes without toggling the light",
        not isStartMenu(top()) and light_calls == 0, light_calls .. " call(s)")
end)

step(0.8, function()
    lines, light_calls = {}, 0
    local x, y = center(BW._burger_dimen)
    tapAt(x, y)
end)

step(1.2, function()
    lines, light_calls = {}, 0
    local x, y = center(BW._micromod_dimen)
    tapAt(x, y)
    UIManager:forceRePaint()
end)

step(1.2, function()
    check("left layout: bottom-right grid opens over the start menu", isMicroGrid(top()) or BW._micro_fullscreen ~= nil)
    check("... without toggling the light", light_calls == 0, light_calls .. " call(s)")
end)

-- A start menu that says its modules are disabled when nothing crashed ----------------------------------------------
-- (Asir, Dec 26: "Earlier it said reading stats were disabled but then it kinda fixed itself".) Bookshelf marks an
-- open of the start menu as in progress (lib/bookshelf_module_breaker armOpen, in StartMenu:init) and clears the mark
-- at the menu's first paint. A mark that is there when a menu is made means, to Bookshelf, that the paint before it
-- took KOReader down, and that menu comes up with every module switched off, each row reading "<its name> (disabled -
-- tap to retry)". On the Verta the menu's open animation is off (crossplay_shelf_tweaks.lua), so a menu is not painted
-- when it is made but at KOReader's next repaint, and KOReader handles every input event that is waiting, and then
-- every task that is due, before it repaints (UIManager:handleInput). Two taps on the hamburger that were waiting
-- together therefore leave a mark with no crash:
--   * a book parked under the shelf: each tap asks for the menu once the book is closed (two tasks). The first makes
--     the menu, the second makes another over it before any paint, sees the first one's mark, and has its modules off;
--   * no book: the first made the menu, the second closed it from its own button before any paint (until Dec 31). The mark stayed,
--     and the next menu has its modules off.
-- His log, Dec 26: Home in a book 18:08:45, the library is made again 18:08:50 (the parked book closed), "start menu
-- closed from its own button" 18:08:51, Sync tapped in the menu 18:08:53. KOReader had been running since Dec 25.
local Key = require("device/key")
local ReaderUI = require("apps/reader/readerui")
local Breaker, Park
local book = os.getenv("BOOKMENU_BOOK")
local function shot(name)
    UIManager:forceRePaint()
    Device.screen:shot((os.getenv("KO_SHOTS") or "/tmp") .. "/" .. name .. ".png")
end
-- One tap of several that were waiting: KOReader hands every waiting event to the windows before it runs a task or
-- paints, so nothing runs between this and the next.
local function waitingTap(x, y)
    UIManager:sendEvent(Event:new("Gesture", {
        ges = "tap", pos = Geom:new{ x = x, y = y, w = 0, h = 0 },
        time = require("ui/time").realtime(),
    }))
end
local function startMenus()
    local list = {}
    for _k, e in ipairs(UIManager._window_stack) do
        if isStartMenu(e.widget) then list[#list + 1] = e.widget end
    end
    return list
end
local function closeMenus()
    for _k, m in ipairs(startMenus()) do m:_close() end
    if isMicroGrid(top()) then top():onTapClose() end
    UIManager:forceRePaint()
end
-- The page of the menu its modules are on (off the Verta, Bookshelf opens the menu on its last page).
local function firstPage(sm)
    if sm and sm._reload then
        sm._page = 1
        sm:_reload()
    end
end
local function key(name)
    UIManager:sendEvent(Event:new("KeyPress", Key:new(name, {})))
    UIManager:sendEvent(Event:new("KeyRelease", Key:new(name, {})))
end

step(0.8, function()
    closeMenus()
    Breaker = require("lib/bookshelf_module_breaker")
    Park = require("lib/bookshelf_reader_park")
    Store.save("start_menu_position", "right")
    -- The Verta's: no open animation, no "Closing book" box (crossplay_shelf_tweaks.lua DEFAULTS).
    Store.save("start_menu_animation", "off")
    Store.save("show_close_msg", false)
    -- A Reading stats row in the menu, as his has.
    local Model = require("lib/bookshelf_start_menu_model")
    local items = Model.load()
    local have = false
    for _k, it in ipairs(items) do if it.type == "module" and it.module == "stats" then have = true end end
    if not have then
        table.insert(items, 1, { id = "cp_test_stats", type = "module", module = "stats" })
        Model.save(items)
    end
    BW:_rebuild()
    UIManager:setDirty(BW, "ui")
    UIManager:forceRePaint()
end)

-- 1. No book: two taps that were waiting together.
step(1.2, function()
    check("quick taps: before them, no menu and no open marked as in progress", #startMenus() == 0 and not Breaker.openCrashed(Store))
    lines = {}
    local x, y = center(BW._burger_dimen)
    waitingTap(x, y) -- makes the menu
    local made = startMenus()
    check("quick taps: the first makes the menu, which is not drawn yet", #made == 1 and not made[1]._open_painted,
        #made .. " menu(s), painted " .. tostring(made[1] and made[1]._open_painted))
    waitingTap(x, y) -- lands on the menu's own button
    check("quick taps: the second leaves it open, he has not seen it yet (Asir, Dec 31)", #startMenus() == 1
        and has("a tap from before the start menu was drawn") ~= nil, #startMenus() .. " menu(s)")
    UIManager:forceRePaint()
    waitingTap(x, y)
    check("... and so does one made while the panel was drawing it", #startMenus() == 1, #startMenus() .. " menu(s)")
    closeMenus()
    waitingTap(x, y) -- made again, and gone before it is drawn
    for _k, m in ipairs(startMenus()) do m:_close() end
    check("... and no open is left marked as in progress", not Breaker.openCrashed(Store))
    check("... which the log says", has("the start menu was closed before it was drawn") ~= nil)
end)
step(1.0, function()
    lines = {}
    local x, y = center(BW._burger_dimen)
    tapAt(x, y)
end)
step(1.5, function()
    local sm = top()
    check("the menu opened after them has its modules on", isStartMenu(sm) and sm._safe_mode == false,
        tostring(sm and sm._safe_mode))
    check("... it is drawn, and its mark is cleared by the paint as always", isStartMenu(sm) and sm._open_painted == true
        and not Breaker.openCrashed(Store))
    firstPage(sm)
    shot("bookmenu-after-quick-taps")
    closeMenus()
end)

-- 2. A drawn menu closed from its button: nothing to clear, nothing said.
step(0.8, function()
    lines = {}
    local x, y = center(BW._burger_dimen)
    tapAt(x, y)
end)
step(1.2, function()
    check("a drawn menu: open and painted", isStartMenu(top()) and top()._open_painted == true)
    local x, y = center(BW._burger_dimen)
    tapAt(x, y)
    UIManager:forceRePaint()
    check("a drawn menu closed from its button: nothing to clear, nothing logged", #startMenus() == 0
        and has("the start menu was closed before it was drawn") == nil and not Breaker.openCrashed(Store))
end)

-- 3. A book parked under the shelf: two taps that were waiting together.
step(0.8, function()
    check("there is a book to park", book ~= nil and io.open(book, "rb") ~= nil, tostring(book))
    BW:_launchReader(book)
end)
step(5, function()
    check("the book is open", ReaderUI.instance ~= nil and top() == ReaderUI.instance, tostring(top() and top().name))
    key("Home")
end)
step(3, function()
    BW = shelfWidget()
    check("Home parks the book under the shelf", Park.isParked() == true and ReaderUI.instance ~= nil and BW ~= nil and top() == BW,
        "parked " .. tostring(Park.isParked()) .. ", top " .. tostring(top() and top().name))
    check("... no menu, no open marked as in progress", #startMenus() == 0 and not Breaker.openCrashed(Store))
    lines = {}
    local x, y = center(BW._burger_dimen)
    waitingTap(x, y)
    waitingTap(x, y)
    check("parked: neither tap has made a menu yet (Bookshelf closes the book first)", #startMenus() == 0, #startMenus() .. " menu(s)")
end)
step(4, function()
    local menus = startMenus()
    check("parked: the book is closed and the library is back under the shelf", not Park.isParked() and ReaderUI.instance == nil,
        "parked " .. tostring(Park.isParked()))
    check("parked: the two taps made one start menu", #menus == 1, #menus .. " menu(s)")
    local sm = menus[#menus]
    check("... with its modules on", sm ~= nil and sm._safe_mode == false, tostring(sm and sm._safe_mode))
    check("... and the log says the second open was left out", has("a second open is left out") ~= nil)
    check("... no open is left marked as in progress", not Breaker.openCrashed(Store))
    firstPage(sm)
    shot("bookmenu-after-quick-taps-parked")
    closeMenus()
    check("... one close leaves the shelf", #startMenus() == 0 and top() == shelfWidget(), tostring(top() and top().name))
    BW = shelfWidget()
end)

-- 4. What a crash leaves is still honoured: a mark that is there when the menu is made, with no menu on screen.
step(0.8, function()
    Breaker.armOpen(Store)
    lines = {}
    local x, y = center(BW._burger_dimen)
    tapAt(x, y)
end)
step(1.5, function()
    local sm = top()
    check("a mark left by a crash: the menu still opens with its modules off", isStartMenu(sm) and sm._safe_mode == true,
        tostring(sm and sm._safe_mode))
    shot("bookmenu-modules-off-after-a-crash")
    closeMenus()
    check("... and that menu, drawn and closed, leaves no mark", not Breaker.openCrashed(Store))
end)

run()
