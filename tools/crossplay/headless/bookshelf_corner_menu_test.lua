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

run()
