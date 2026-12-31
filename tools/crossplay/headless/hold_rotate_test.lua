-- Hold a page button to turn the screen (Asir, Dec 16: "hold page up or page down and have my verta change
-- orientation in that direction"). Hold forward = Rotate right, hold back = Rotate left, in the library and in a book.
-- Key events go through KOReader's own Input:handleKeyBoardEv with the Verta's codes and its page-button table
-- (Core.fixPageRotation), so a key held across a turn changes its name exactly as on the reader.
--   tools/crossplay/headless/run.sh tools/crossplay/headless/hold_rotate_test.lua SHOTS 150
-- One button goes round all four orientations (Asir, Dec 18): the right-hand button (forward in portrait) always turns
-- right, the left-hand one always left, though their page-turn names change with the rotation (Core.holdTrigger).
-- Mutation runs: HOLD_ROTATE_MUTANT=noadopt (the held key's state is not handed to its new name),
-- HOLD_ROTATE_MUTANT=chapters (the old default holds) and HOLD_ROTATE_MUTANT=logical (the holds follow the
-- page-turn names, as before Dec 18) must fail.
local UIManager = require("ui/uimanager")
local Device = require("device")
local Dispatcher = require("dispatcher")
local DataStorage = require("datastorage")
local ReaderUI = require("apps/reader/readerui")
local FileManager = require("apps/filemanager/filemanager")
local logger = require("logger")
local util = require("util")
local ffi = require("ffi")
local C = ffi.C
require("ffi/linux_input_h")

local failed, checks = 0, 0
local function check(name, ok, extra)
    checks = checks + 1
    io.stderr:write(string.format("CHECK %-66s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local lines = {}
local info = logger.info
logger.info = function(...)
    local t = {}
    for k = 1, select("#", ...) do t[k] = tostring(select(k, ...)) end
    lines[#lines + 1] = table.concat(t, " ")
    return info(...)
end
local function logged(pat, from)
    for k = #lines, from or 1, -1 do if lines[k]:find(pat, 1, true) then return lines[k] end end
end

local Core = FileManager.instance.buttonshortcuts.Core
local MUTANT = os.getenv("HOLD_ROTATE_MUTANT")
if MUTANT == "noadopt" then Core.adoptTurnedHold = function() return nil end end
if MUTANT == "logical" then
    Core.holdTrigger = function(name)
        if name:find("Fwd", 1, true) then return "hold_page_fwd" end
        if name:find("Back", 1, true) then return "hold_page_back" end
        return ({ Home = "hold_home", Menu = "hold_menu" })[name]
    end
end

-- Every action a key runs, by trigger.
local ran = {}
local orig_exec = Core.execute
Core.execute = function(trigger) ran[#ran + 1] = trigger return orig_exec(trigger) end
local function ranCount(trigger, from)
    local n = 0
    for k = from or 1, #ran do if ran[k] == trigger then n = n + 1 end end
    return n
end

-- The Verta: its two page-button codes and page-button table.
local input = Device.input
local CODE = { back = 91001, fwd = 91002 }
local saved = { model = Device.model, translates = Device.inkview_translates_buttons, map = input.rotation_map,
    ignored = input.rotation_ignored_fds, back = input.event_map[CODE.back], fwd = input.event_map[CODE.fwd],
    fixed = Core.page_rotation_fixed, conf = util.tableDeepCopy(G_reader_settings:readSetting("buttonshortcuts")),
    home_dir = G_reader_settings:readSetting("home_dir") }
input.event_map[CODE.back] = "LPgBack"
input.event_map[CODE.fwd] = "LPgFwd"
input.rotation_ignored_fds = {}
input.rotation_map = {
    [0] = {},
    [1] = { Up = "Right", Right = "Down", Down = "Left", Left = "Up", LPgBack = "LPgFwd", LPgFwd = "LPgBack", RPgBack = "RPgFwd", RPgFwd = "RPgBack" },
    [2] = { Up = "Down", Right = "Left", Down = "Up", Left = "Right", LPgFwd = "LPgBack", LPgBack = "LPgFwd", RPgFwd = "RPgBack", RPgBack = "RPgFwd" },
    [3] = { Up = "Left", Right = "Up", Down = "Right", Left = "Down" },
}

--- One physical event on a button ("back" = the left one in portrait, "fwd" = the right one): 1 press, 2 repeat,
-- 0 release. Returns the key name KOReader made of it at the current rotation.
local function phys(button, value)
    local e = input:handleKeyBoardEv({ type = C.EV_KEY, code = CODE[button], value = value, time = { sec = os.time(), usec = 0 } })
    if e and type(e) == "table" then UIManager:sendEvent(e) end
    return e and type(e) == "table" and e.args and e.args[1] and e.args[1].key or tostring(e)
end
local function rota() return Device.screen:getRotationMode() end
local function downCount()
    local n = 0
    for _k in pairs(Core.down) do n = n + 1 end
    return n
end

local steps, i = {}, 0
local function step(d, fn) steps[#steps + 1] = { d, fn } end
local function finish()
    Core.execute = orig_exec
    pcall(function()
        Device.screen:setRotationMode(0)
        Device.model, Device.inkview_translates_buttons = saved.model, saved.translates
        input.rotation_map, input.rotation_ignored_fds = saved.map, saved.ignored
        input.event_map[CODE.back], input.event_map[CODE.fwd] = saved.back, saved.fwd
        Core.page_rotation_fixed = saved.fixed
        G_reader_settings:saveSetting("buttonshortcuts", saved.conf)
        G_reader_settings:saveSetting("home_dir", saved.home_dir)
    end)
    io.stderr:write(string.format("%d checks\n", checks))
    io.stderr:write(failed == 0 and "HOLD ROTATE PASS\n" or ("HOLD ROTATE FAIL " .. failed .. "\n"))
    logger.info = info
    UIManager:quit()
end
local function run()
    i = i + 1
    local s = steps[i]
    if not s then return finish() end
    UIManager:scheduleIn(s[1], function()
        local ok, err = pcall(s[2])
        if not ok then check("step " .. i .. " ran without error", false, tostring(err)) end
        run()
    end)
end

--- A held button as steps: press, a repeat every 0.25 s for 1.25 s (the hold time is 0.4 s), release.
-- `probe` runs before each repeat (to note the position once the screen has turned); `after` gets the key names.
local function hold(button, probe, after)
    local names = {}
    step(0.3, function() names[#names + 1] = phys(button, 1) end)
    for _k = 1, 5 do
        step(0.25, function()
            if probe then probe() end
            names[#names + 1] = phys(button, 2)
        end)
    end
    step(0.1, function() names[#names + 1] = phys(button, 0) end)
    step(0.4, function() after(names) end)
end
--- A short press as steps: press, release 0.15 s later.
local function tap(button, after)
    local names = {}
    step(0.3, function() names[#names + 1] = phys(button, 1) end)
    step(0.15, function() names[#names + 1] = phys(button, 0) end)
    step(0.5, function() after(names) end)
end

-- 0. Defaults, actions, migration --------------------------------------------------------------------------------
local lib_dir, book
-- The file browser rebuilds its list on a turn (FileManager:rotate), so look it up each time.
local function fcNow() return FileManager.instance.file_chooser end
step(1.0, function()
    -- A fresh settings file gets the new defaults.
    G_reader_settings:delSetting("buttonshortcuts")
    local conf = Core.getConf()
    if MUTANT == "chapters" then
        conf.actions.hold_page_fwd = { next_chapter = true }
        conf.actions.hold_page_back = { prev_chapter = true }
    end
    check("defaults: hold forward = Rotate right", conf.actions.hold_page_fwd and conf.actions.hold_page_fwd.crossplay_rotate_right == true)
    check("defaults: hold back = Rotate left", conf.actions.hold_page_back and conf.actions.hold_page_back.crossplay_rotate_left == true)
    check("defaults: both page buttons still a full refresh", conf.actions.combo and conf.actions.combo.full_refresh == true)
    check("defaults: revision 5, a hold of 0.4 s", conf.defaults_rev == 5 and conf.hold_time == 0.4, tostring(conf.defaults_rev))
    local r = Dispatcher:menuTextFunc({ crossplay_rotate_right = true })
    local l = Dispatcher:menuTextFunc({ crossplay_rotate_left = true })
    check("dispatcher: Rotate right registered", r:find("Rotate right", 1, true) ~= nil, r)
    check("dispatcher: Rotate left registered", l:find("Rotate left", 1, true) ~= nil, l)
    local mine = G_reader_settings:readSetting("buttonshortcuts")

    -- Revision 2 settings with both chapter holds untouched: both become rotations.
    G_reader_settings:saveSetting("buttonshortcuts", { hold_time = 0.7, defaults_rev = 2, nav_keys = true,
        actions = { combo = { full_refresh = true }, hold_page_fwd = { next_chapter = true }, hold_page_back = { prev_chapter = true } } })
    local m = Core.getConf()
    check("migration: chapter defaults become Rotate right / left",
        m.actions.hold_page_fwd.crossplay_rotate_right == true and m.actions.hold_page_fwd.next_chapter == nil
        and m.actions.hold_page_back.crossplay_rotate_left == true and m.actions.hold_page_back.prev_chapter == nil)
    check("migration: runs once (revision 5 saved)", G_reader_settings:readSetting("buttonshortcuts").defaults_rev == 5)
    check("migration: a hold still at the old 0.7 s becomes 0.4 s", G_reader_settings:readSetting("buttonshortcuts").hold_time == 0.4, G_reader_settings:readSetting("buttonshortcuts").hold_time)
    G_reader_settings:saveSetting("buttonshortcuts", { hold_time = 0.5, defaults_rev = 4, nav_keys = true, actions = mine.actions })
    check("migration: revision 4's 0.5 s becomes 0.4 s", Core.getConf().hold_time == 0.4)
    G_reader_settings:saveSetting("buttonshortcuts", { hold_time = 0.8, defaults_rev = 4, nav_keys = true, actions = mine.actions })
    check("migration: a hold time he chose stays", Core.getConf().hold_time == 0.8)
    -- Revision 2 with the user's own choices: kept, and a cleared hold stays cleared.
    G_reader_settings:saveSetting("buttonshortcuts", { hold_time = 0.7, defaults_rev = 2, nav_keys = true,
        actions = { combo = { full_refresh = true }, hold_page_back = { toggle_bookmark = true },
            hold_page_fwd = { next_chapter = true, full_refresh = true } } })
    m = Core.getConf()
    check("migration: the user's hold back (bookmark) kept", m.actions.hold_page_back.toggle_bookmark == true
        and m.actions.hold_page_back.crossplay_rotate_left == nil)
    check("migration: a hold with more than the chapter kept", m.actions.hold_page_fwd.next_chapter == true
        and m.actions.hold_page_fwd.full_refresh == true and m.actions.hold_page_fwd.crossplay_rotate_right == nil)
    G_reader_settings:saveSetting("buttonshortcuts", { hold_time = 0.7, defaults_rev = 2, nav_keys = true,
        actions = { combo = { full_refresh = true }, hold_page_back = { prev_chapter = true } } })
    m = Core.getConf()
    check("migration: a hold the user cleared stays cleared", m.actions.hold_page_fwd == nil
        and m.actions.hold_page_back.crossplay_rotate_left == true)
    -- Revision 1 (no revision): a missing hold is added as the new default.
    G_reader_settings:saveSetting("buttonshortcuts", { hold_time = 0.7, actions = { combo = { full_refresh = true } } })
    m = Core.getConf()
    check("migration from revision 1: holds added as rotations", m.actions.hold_page_fwd.crossplay_rotate_right == true
        and m.actions.hold_page_back.crossplay_rotate_left == true and m.defaults_rev == 5)
    G_reader_settings:saveSetting("buttonshortcuts", mine)

    -- The Verta's table and a library with several pages.
    Device.model, Device.inkview_translates_buttons = "PB635", false
    Core.page_rotation_fixed = nil
    check("Verta page-button table applied", Core.fixPageRotation(Device) == true)
    lib_dir = DataStorage:getDataDir() .. "/hold-rotate-lib"
    os.execute("rm -rf '" .. lib_dir .. "' && mkdir -p '" .. lib_dir .. "'")
    for k = 1, 90 do
        local f = assert(io.open(string.format("%s/file %02d.txt", lib_dir, k), "w"))
        f:write("x\n")
        f:close()
    end
    book = lib_dir .. "/book.txt"
    local out = assert(io.open(book, "w"))
    for k = 1, 1500 do out:write(string.format("Line %d of a plain text book, long enough to page in either orientation.\n", k)) end
    out:close()
    G_reader_settings:saveSetting("home_dir", lib_dir)
    Device.screen:setRotationMode(0)
    FileManager.instance.file_chooser:changeToPath(lib_dir)
    -- The emulator's first start leaves a notice up ("Documents will be rendered in color"); a hold over a dialog
    -- is not a library hold.
    local stack = UIManager._window_stack
    for k = #stack, 1, -1 do
        local w = stack[k].widget
        if w == FileManager.instance then break end
        UIManager:close(w)
    end
end)
step(1.0, function()
    check("the library is the window on top", Core.topWidget() == FileManager.instance)
    check("library has several pages", (fcNow().page_num or 1) > 1, tostring(fcNow().page_num))
    check("portrait to start", rota() == 0, tostring(rota()))
end)

-- 1. Library: the right-hand button, held four times, goes round clockwise and back ------------------------------
local mark, lib_page
local ROUND = { [0] = 1, [1] = 2, [2] = 3, [3] = 0 }
step(0.2, function() mark, lib_page = #ran + 1, fcNow().page end)
hold("fwd", nil, function(names)
    check("library hold, right-hand button: turned right (0 -> 1)", rota() == 1, tostring(rota()))
    check("... the hold action ran once", ranCount("hold_page_fwd", mark) == 1, table.concat(ran, ",", mark))
    check("... the key read as forward when pressed", names[1] == "LPgFwd", names[1])
    check("... and as back after the turn (the Verta's table)", names[#names] == "LPgBack", names[#names])
    check("... its state was handed to the new name", logged("held LPgFwd reads as LPgBack") ~= nil)
    check("... nothing left held", downCount() == 0, tostring(next(Core.down)))
    check("... no combo", ranCount("combo", mark) == 0)
    check("... the list did not page", fcNow().page == lib_page, lib_page .. " -> " .. tostring(fcNow().page))
    check("... the library keeps the turn (fm_rotation_mode)", G_reader_settings:readSetting("fm_rotation_mode") == 1)
    fcNow():onGotoPage(2)
    mark, lib_page = #ran + 1, fcNow().page
end)
-- The same button again, a short press: in this landscape it is the lower one, so it turns back a page.
tap("fwd", function(names)
    check("library, then a short press of the same button: read as back", names[1] == "LPgBack", names[1])
    check("... no combo (a stale held key would make one)", ranCount("combo", mark) == 0, table.concat(ran, ",", mark))
    check("... it paged back", fcNow().page == lib_page - 1, lib_page .. " -> " .. tostring(fcNow().page))
    check("... nothing left held", downCount() == 0)
    mark = #ran + 1
end)
-- Held again it reads as back, but it is still the right-hand button: it keeps turning right, round to portrait.
for _k = 1, 3 do
    local from
    step(0.1, function() from, mark = rota(), #ran + 1 end)
    hold("fwd", nil, function(names)
        check(string.format("library, the right-hand button held again: turned right (%d -> %d)", from, ROUND[from]),
            rota() == ROUND[from], tostring(rota()) .. ", read as " .. tostring(names[1]))
        check("... its rotation hold ran once (hold_page_fwd)", ranCount("hold_page_fwd", mark) == 1 and ranCount("hold_page_back", mark) == 0,
            table.concat(ran, ",", mark))
        check("... nothing left held, no combo", downCount() == 0 and ranCount("combo", mark) == 0)
    end)
end
step(0.1, function()
    check("library: four holds of one button went round and back to portrait", rota() == 0, tostring(rota()))
    check("... the log names the physical button", logged("the right-hand button in portrait") ~= nil)
    check("... the list stayed on its page", fcNow().page == lib_page - 1, tostring(fcNow().page))
end)

-- 2. In a book ----------------------------------------------------------------------------------------------------
step(0.3, function() ReaderUI:showReader(book) end)
local function page() local d = ReaderUI.instance and ReaderUI.instance.document return d and d:getCurrentPage() end
step(3.0, function()
    check("book open", ReaderUI.instance ~= nil and ReaderUI.instance.document ~= nil)
    ReaderUI.instance:handleEvent(require("ui/event"):new("GotoPage", 5))
    check("portrait in the book", rota() == 0, tostring(rota()))
    mark = #ran + 1
end)
local seen_after
local function probe(r0) return function() if rota() ~= r0 and not seen_after then seen_after = page() end end end
step(0.2, function() seen_after = nil end)
hold("fwd", probe(0), function(names)
    check("book hold, right-hand button: turned right (0 -> 1)", rota() == 1, tostring(rota()))
    check("... the hold action ran once", ranCount("hold_page_fwd", mark) == 1, table.concat(ran, ",", mark))
    check("... no page turned by the repeats or release after the turn", seen_after ~= nil and page() == seen_after,
        tostring(seen_after) .. " -> " .. tostring(page()))
    check("... nothing left held", downCount() == 0)
    check("... no combo", ranCount("combo", mark) == 0)
    mark = #ran + 1
end)
local p0
step(0.2, function() p0 = page() end)
-- Page turns keep their rule: in this landscape the left-hand button is the upper one, forward.
tap("back", function(names)
    check("book short press, upper button: read as forward", names[1] == "LPgFwd", names[1])
    check("... one page forward", page() == p0 + 1, tostring(p0) .. " -> " .. tostring(page()))
    check("... no combo", ranCount("combo", mark) == 0)
    p0 = page()
end)
tap("fwd", function(names)
    check("book short press, lower button: read as back, no combo", names[1] == "LPgBack" and ranCount("combo", mark) == 0,
        names[1] .. " " .. table.concat(ran, ",", mark))
    check("... one page back", page() == p0 - 1, tostring(p0) .. " -> " .. tostring(page()))
    mark = #ran + 1
end)
-- The right-hand button again, three times: 1 -> 2 -> 3 -> 0.
for _k = 1, 3 do
    local from
    step(0.1, function() from, mark, seen_after = rota(), #ran + 1, nil end)
    hold("fwd", function() if from and rota() ~= from and not seen_after then seen_after = page() end end, function(names)
        check(string.format("book, the right-hand button held again: turned right (%d -> %d)", from, ROUND[from]),
            rota() == ROUND[from], tostring(rota()) .. ", read as " .. tostring(names[1]) .. " .. " .. tostring(names[#names]))
        check("... no page turned after the turn", seen_after ~= nil and page() == seen_after, tostring(seen_after) .. " -> " .. tostring(page()))
        check("... nothing left held, no combo", downCount() == 0 and ranCount("combo", mark) == 0)
    end)
end
step(0.1, function()
    check("book: the right-hand button went round all four and back to portrait", rota() == 0, tostring(rota()))
end)
-- The left-hand button, four times: 0 -> 3 -> 2 -> 1 -> 0. In upside down, a short press still pages by the rule.
local LEFT = { [0] = 3, [3] = 2, [2] = 1, [1] = 0 }
for k = 1, 4 do
    local from
    step(0.1, function() from, mark, seen_after = rota(), #ran + 1, nil end)
    hold("back", function() if from and rota() ~= from and not seen_after then seen_after = page() end end, function(names)
        check(string.format("book, the left-hand button held: turned left (%d -> %d)", from, LEFT[from]),
            rota() == LEFT[from], tostring(rota()) .. ", read as " .. tostring(names[1]) .. " .. " .. tostring(names[#names]))
        check("... its rotation hold ran once (hold_page_back)", ranCount("hold_page_back", mark) == 1 and ranCount("hold_page_fwd", mark) == 0,
            table.concat(ran, ",", mark))
        check("... no page turned after the turn", seen_after ~= nil and page() == seen_after, tostring(seen_after) .. " -> " .. tostring(page()))
        check("... nothing left held, no combo", downCount() == 0 and ranCount("combo", mark) == 0)
    end)
    if k == 2 then
        -- Upside down: the left-hand button of portrait is now on the right, so it pages forward.
        step(0.2, function() p0, mark = page(), #ran + 1 end)
        tap("back", function(names)
            check("upside down, a short press of that button (now on the right): forward", rota() == 2 and names[1] == "LPgFwd"
                and page() == p0 + 1, tostring(rota()) .. " " .. tostring(names[1]) .. " " .. tostring(p0) .. " -> " .. tostring(page()))
            check("... no hold, no combo", #ran == mark - 1, table.concat(ran, ",", mark))
        end)
    end
end
step(0.1, function()
    check("book: the left-hand button went round all four and back to portrait", rota() == 0, tostring(rota()))
    check("... no combo across the whole book run", ranCount("combo", 1) == 0)
end)

-- 3. Holds that do not turn the screen follow the page direction --------------------------------------------------
step(0.2, function()
    local conf = Core.getConf()
    local keep = util.tableDeepCopy(conf.actions)
    check("rotation holds: at 1 the key read as back is the right-hand button (hold_page_fwd)",
        Core.holdTrigger("LPgBack", 1) == "hold_page_fwd" and Core.holdTrigger("LPgFwd", 1) == "hold_page_back")
    check("... at 2 too, at 3 and 0 the names are the portrait ones",
        Core.holdTrigger("LPgBack", 2) == "hold_page_fwd" and Core.holdTrigger("LPgFwd", 3) == "hold_page_fwd"
        and Core.holdTrigger("LPgFwd", 0) == "hold_page_fwd")
    conf.actions.hold_page_fwd = { next_chapter = true }
    conf.actions.hold_page_back = { prev_chapter = true }
    check("chapter holds: the hold follows the page direction (forward = next chapter in every rotation)",
        Core.holdTrigger("LPgFwd", 1) == "hold_page_fwd" and Core.holdTrigger("LPgBack", 1) == "hold_page_back"
        and Core.holdTrigger("LPgFwd", 2) == "hold_page_fwd")
    conf.actions = keep
end)
step(0.3, function()
    -- The reader stays open: closing it with no library under it would end KOReader before the verdict.
    os.execute("rm -rf '" .. lib_dir .. "'")
end)
run()
