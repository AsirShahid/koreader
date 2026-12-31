-- Held page buttons, the cases of Dec 26 (Asir): a hold that did a full refresh instead of turning the screen, a
-- hold in a shelf app, and an extra-long hold that turns twice.
--   tools/crossplay/headless/run.sh tools/crossplay/headless/hold_rotate_cases_test.lua SHOTS 200
--   KO_EXTRA_PLUGINS=~/.cache/crossplay-headless/thirdparty/bookshelf.koplugin ... also runs the app over Bookshelf.
--
-- 1. "sometimes I'll hold a next page button and orientation won't actually change ... And then I'll need to hold it
--    again and it'll work". KOReader discards input while a book is laid out again after a turn
--    (ReaderRolling:onUpdatePos), so a button let go during the turn never sends its release. Its state stayed
--    behind as held, and the next press of a page button counted as both buttons: a full refresh, no turn. In his
--    log: Dec 22 11:31:15, Dec 26 08:18:41 (the same button, renamed by the turn), Dec 23 17:43:40 (the other one).
-- 2. "holding the side buttons doesn't let me change wikipedia orientation. Does that apply to other apps?" It did,
--    to every shelf app and game: a hold was only taken in a book and in the library.
-- 3. "Maybe an extra long hold can be a double change of orientation": kept down Core.SECOND_TURN_S after the
--    turn, the button turns the screen once more.
-- Key events go through KOReader's own Input:handleKeyBoardEv with the Verta's codes and page-button table, as in
-- hold_rotate_test.lua, so a release sent while KOReader discards input is discarded here too.
local UIManager = require("ui/uimanager")
local Device = require("device")
local DataStorage = require("datastorage")
local Event = require("ui/event")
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
    io.stderr:write(string.format("CHECK %-70s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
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
local Screen = Device.screen

-- Every action a key runs, by trigger.
local ran = {}
local orig_exec = Core.execute
Core.execute = function(trigger) ran[#ran + 1] = trigger return orig_exec(trigger) end
local function ranCount(trigger, from)
    local n = 0
    for k = from or 1, #ran do if ran[k] == trigger then n = n + 1 end end
    return n
end
local function ranSince(from) return table.concat(ran, ",", from) end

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
-- 0 release. Returns the key name KOReader made of it at the current rotation, "nil" when KOReader discarded it.
local function phys(button, value)
    local e = input:handleKeyBoardEv({ type = C.EV_KEY, code = CODE[button], value = value, time = { sec = os.time(), usec = 0 } })
    if e and type(e) == "table" then UIManager:sendEvent(e) end
    return e and type(e) == "table" and e.args and e.args[1] and e.args[1].key or tostring(e)
end
local function rota() return Screen:getRotationMode() end
local function downCount()
    local n = 0
    for _k in pairs(Core.down) do n = n + 1 end
    return n
end
local function top() return Core.topWidget() end

local steps, i = {}, 0
local function step(d, fn) steps[#steps + 1] = { d, fn } end
local lib_dir
local function finish()
    Core.execute = orig_exec
    pcall(function()
        Screen:setRotationMode(0)
        Device.model, Device.inkview_translates_buttons = saved.model, saved.translates
        input.rotation_map, input.rotation_ignored_fds = saved.map, saved.ignored
        input.event_map[CODE.back], input.event_map[CODE.fwd] = saved.back, saved.fwd
        Core.page_rotation_fixed = saved.fixed
        G_reader_settings:saveSetting("buttonshortcuts", saved.conf)
        G_reader_settings:saveSetting("home_dir", saved.home_dir)
        if lib_dir then os.execute("rm -rf '" .. lib_dir .. "'") end
    end)
    io.stderr:write(string.format("%d checks\n", checks))
    io.stderr:write(failed == 0 and "HOLD ROTATE CASES PASS\n" or ("HOLD ROTATE CASES FAIL " .. failed .. "\n"))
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

--- A held button as steps: press, `n` repeats 0.25 s apart (5 unless given: 1.25 s, the hold time is 0.5 s here),
-- release. `after` gets the key names.
local function hold(button, after, n)
    local names = {}
    step(0.3, function() names[#names + 1] = phys(button, 1) end)
    for _k = 1, n or 5 do
        step(0.25, function() names[#names + 1] = phys(button, 2) end)
    end
    step(0.1, function() names[#names + 1] = phys(button, 0) end)
    step(0.5, function() after(names) end)
end
--- A hold let go while the screen turns: press, and the release right after the hold has run (0.55 s). In a book
-- KOReader is then discarding input, so the release never arrives. `after` gets the names and whether it was so.
local function holdLost(button, after, wait)
    local names, discarding = {}, false
    step(0.3, function() names[#names + 1] = phys(button, 1) end)
    step(0.55, function()
        discarding = input._key_ev_handler ~= nil
        names[#names + 1] = phys(button, 0)
    end)
    step(wait or 0.6, function() after(names, discarding) end)
end
--- A short press as steps: press, release 0.15 s later.
local function tap(button, after)
    local names = {}
    step(0.3, function() names[#names + 1] = phys(button, 1) end)
    step(0.15, function() names[#names + 1] = phys(button, 0) end)
    step(0.5, function() after(names) end)
end
--- A hold whose turn takes the reader `gap` seconds in which no key event gets through (a large book being laid out
-- again), then `n` repeats 0.25 s apart and the release.
local function holdSlow(button, gap, n, after)
    step(0.3, function() phys(button, 1) end)
    step(0.75 + gap, function() phys(button, 2) end)
    for _k = 2, n do
        step(0.25, function() phys(button, 2) end)
    end
    step(0.1, function() phys(button, 0) end)
    step(0.5, function() after() end)
end

local RIGHT = { [0] = 1, [1] = 2, [2] = 3, [3] = 0 }
local LEFT = { [0] = 3, [3] = 2, [2] = 1, [1] = 0 }
local mark, from

-- A shelf app, with its page keys counted.
local app, keys
local function openApp(ui, id)
    keys = { next = 0, prev = 0 }
    for _i, desc in ipairs(ui.shelf:discover()) do
        if desc.id == id then
            ui.shelf:openItem(desc)
            app = top()
            app.onKeyNext = function() keys.next = keys.next + 1 end
            app.onKeyPrev = function() keys.prev = keys.prev + 1 end
            return app
        end
    end
    error("no shelf item " .. id)
end
local function appFits()
    return app.dimen ~= nil and app.dimen.w == Screen:getWidth() and app.dimen.h == Screen:getHeight(),
        string.format("app %sx%s, screen %dx%d", tostring(app.dimen and app.dimen.w), tostring(app.dimen and app.dimen.h),
            Screen:getWidth(), Screen:getHeight())
end
local function shot(name)
    UIManager:forceRePaint()
    Screen:shot((os.getenv("KO_SHOTS") or "/tmp") .. "/" .. name .. ".png")
end

-- 0. The Verta's table, a library, a book ------------------------------------------------------------------------
local book
local function fcNow() return FileManager.instance.file_chooser end
step(1.0, function()
    G_reader_settings:delSetting("buttonshortcuts")
    local conf = Core.getConf()
    conf.hold_time = 0.5 -- the steps below are timed for it (the default is 0.4 since Dec 31: hold_rotate_test, kobo_twin_test)
    check("defaults: hold forward = Rotate right, hold back = Rotate left",
        conf.actions.hold_page_fwd.crossplay_rotate_right == true and conf.actions.hold_page_back.crossplay_rotate_left == true)
    Device.model, Device.inkview_translates_buttons = "PB635", false
    Core.page_rotation_fixed = nil
    check("Verta page-button table applied", Core.fixPageRotation(Device) == true)
    lib_dir = DataStorage:getDataDir() .. "/hold-cases-lib"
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
    Screen:setRotationMode(0)
    FileManager.instance.file_chooser:changeToPath(lib_dir)
    local stack = UIManager._window_stack
    for k = #stack, 1, -1 do
        local w = stack[k].widget
        if w == FileManager.instance then break end
        UIManager:close(w)
    end
end)
step(1.0, function()
    check("the library is the window on top, in portrait", top() == FileManager.instance and rota() == 0, tostring(rota()))
    check("the wait for a second turn is 1 s", Core.SECOND_TURN_S == 1.0, tostring(Core.SECOND_TURN_S))
end)

-- 1. A shelf app over the library ---------------------------------------------------------------------------------
step(0.3, function()
    openApp(FileManager.instance, "calculator")
    check("app: a shelf app is on top", app ~= nil and app.name == "shelf_screen" and top() == app, tostring(app and app.name))
    check("app: it is a screen a held page button may turn", Core.turnableApp ~= nil and Core.turnableApp() == app)
    mark = #ran + 1
end)
tap("fwd", function(names)
    check("app, a short press of the right-hand button: its page key, once", keys.next == 1 and keys.prev == 0,
        keys.next .. " next, " .. keys.prev .. " prev, read as " .. tostring(names[1]))
    check("... no turn, no hold action", rota() == 0 and #ran == mark - 1, tostring(rota()) .. " " .. ranSince(mark))
end)
step(0.1, function() mark, keys.next, keys.prev = #ran + 1, 0, 0 end)
hold("fwd", function(names)
    check("app, the right-hand button held: turned right (0 -> 1)", rota() == 1, tostring(rota()) .. ", read as " .. tostring(names[1]))
    check("... the hold action ran once", ranCount("hold_page_fwd", mark) == 1, ranSince(mark))
    check("... the app is still on top", top() == app)
    check("... and laid out for the turned screen", appFits())
    check("... no page key reached the app (press, repeats, release)", keys.next == 0 and keys.prev == 0,
        keys.next .. " next, " .. keys.prev .. " prev")
    check("... nothing left held, no combo", downCount() == 0 and ranCount("combo", mark) == 0)
    check("... the library under it keeps the turn (fm_rotation_mode)", G_reader_settings:readSetting("fm_rotation_mode") == 1)
    check("... the log names the app", logged("under the app calculator") ~= nil)
    shot("hc-01-app-turned-right")
end)
step(0.1, function() mark, keys.next, keys.prev = #ran + 1, 0, 0 end)
tap("fwd", function(names)
    check("app turned, a short press of the same button: read as back, the app's other page key",
        names[1] == "LPgBack" and keys.prev == 1 and keys.next == 0, tostring(names[1]) .. " " .. keys.next .. "/" .. keys.prev)
    check("... no combo", ranCount("combo", mark) == 0, ranSince(mark))
end)
step(0.1, function() mark, keys.next, keys.prev = #ran + 1, 0, 0 end)
hold("back", function()
    check("app, the left-hand button held: turned left (1 -> 0)", rota() == 0, tostring(rota()))
    check("... laid out for portrait again, no page key, nothing held", select(1, appFits()) and keys.next + keys.prev == 0 and downCount() == 0)
end)
step(0.1, function() mark = #ran + 1 end)
hold("fwd", function()
    check("app, the right-hand button kept down: two turns (0 -> 1 -> 2)", rota() == 2, tostring(rota()))
    check("... its hold action ran twice, no more", ranCount("hold_page_fwd", mark) == 2 and #ran == mark + 1, ranSince(mark))
    check("... the app is laid out for the screen upside down", appFits())
    check("... no page key reached the app, nothing left held", keys.next + keys.prev == 0 and downCount() == 0,
        keys.next .. "/" .. keys.prev .. " " .. downCount())
end, 14)
step(0.3, function()
    UIManager:close(app)
end)
step(0.6, function()
    check("app closed: the library is on top, turned as the app left it", top() == FileManager.instance and rota() == 2, tostring(rota()))
    local d = FileManager.instance.dimen
    check("... and laid out for that screen", d ~= nil and d.w == Screen:getWidth() and d.h == Screen:getHeight())
end)

-- 2. The library: an extra-long hold ------------------------------------------------------------------------------
step(0.1, function() mark = #ran + 1 end)
hold("fwd", function()
    check("library, the right-hand button kept down: two turns (2 -> 3 -> 0)", rota() == 0, tostring(rota()))
    check("... its hold action ran twice", ranCount("hold_page_fwd", mark) == 2 and #ran == mark + 1, ranSince(mark))
    check("... the log says so", logged("a second turn") ~= nil)
    check("... nothing left held, no combo", downCount() == 0 and ranCount("combo", mark) == 0)
end, 14)
step(0.1, function() mark = #ran + 1 end)
hold("fwd", function()
    check("library, an ordinary hold (let go 0.6 s after the turn): one turn (0 -> 1)", rota() == 1 and ranCount("hold_page_fwd", mark) == 1,
        tostring(rota()) .. " " .. ranSince(mark))
end, 4)
step(0.1, function() mark = #ran + 1 end)
hold("back", function()
    check("library, a hold let go 0.85 s after the turn: still one turn (1 -> 0)", rota() == 0 and ranCount("hold_page_back", mark) == 1,
        tostring(rota()) .. " " .. ranSince(mark))
end, 5)
-- The wait runs from the first key repeat that gets through after the turn, not from the turn: a large book is
-- laid out again for a while with input discarded, and a button still down when its page appears must not turn
-- the screen a second time at once.
step(0.1, function() mark = #ran + 1 end)
holdSlow("fwd", 2.0, 4, function()
    check("a turn that takes 2 s, the button let go 0.75 s after it shows: one turn (0 -> 1)", rota() == 1 and ranCount("hold_page_fwd", mark) == 1,
        tostring(rota()) .. " " .. ranSince(mark))
    check("... nothing left held", downCount() == 0)
    mark = #ran + 1
end)
holdSlow("back", 2.0, 9, function()
    check("a turn that takes 2 s, the button kept down 2 s more: two turns (1 -> 0 -> 3)", rota() == 3 and ranCount("hold_page_back", mark) == 2,
        tostring(rota()) .. " " .. ranSince(mark))
    mark = #ran + 1
end)
hold("fwd", function()
    check("library, back to portrait (3 -> 0)", rota() == 0, tostring(rota()))
end)

-- 3. A shelf app over Bookshelf (when Bookshelf is loaded: KO_EXTRA_PLUGINS) -----------------------------------------
local has_bookshelf = FileManager.instance.bookshelf ~= nil
local function bookshelfAt()
    for _k, w in ipairs(UIManager._window_stack) do
        if w.widget.name == "bookshelf" then return w.widget end
    end
end
if has_bookshelf then
    step(0.5, function() FileManager.instance.bookshelf:handleEvent(Event:new("SetBookshelf", true)) end)
    step(1.5, function()
        check("Bookshelf: it is the home screen", bookshelfAt() ~= nil and top() == bookshelfAt())
        openApp(FileManager.instance, "calculator")
        check("Bookshelf: the app is over it", top() == app and bookshelfAt() ~= nil)
        mark = #ran + 1
    end)
    hold("fwd", function()
        check("app over Bookshelf, the right-hand button held: turned right (0 -> 1)", rota() == 1, tostring(rota()))
        check("... the app on top, laid out for the turned screen", top() == app and select(1, appFits()), select(2, appFits()))
        check("... Bookshelf under it took the turn", (function()
            local d = bookshelfAt() and bookshelfAt().dimen
            return d ~= nil and d.w == Screen:getWidth() and d.h == Screen:getHeight()
        end)())
        check("... the hold action ran once, no page key, nothing held", ranCount("hold_page_fwd", mark) == 1 and keys.next + keys.prev == 0
            and downCount() == 0, ranSince(mark))
        shot("hc-02-app-over-bookshelf-turned")
    end)
    step(0.3, function() UIManager:close(app) end)
    step(0.8, function()
        check("app closed: Bookshelf on top", top() == bookshelfAt())
        mark = #ran + 1
    end)
    hold("back", function()
        check("Bookshelf, the left-hand button held: back to portrait (1 -> 0)", rota() == 0, tostring(rota()))
    end)
    step(0.3, function() FileManager.instance.bookshelf:handleEvent(Event:new("SetBookshelf", false)) end)
    step(1.0, function() check("Bookshelf closed: the file browser on top", top() == FileManager.instance and bookshelfAt() == nil) end)
else
    step(0.1, function() io.stderr:write("HARNESS Bookshelf is not loaded: the app over Bookshelf is not run\n") end)
end

-- 4. In a book: a button let go while the screen turns ----------------------------------------------------------------
step(0.3, function() ReaderUI:showReader(book) end)
local function page() local d = ReaderUI.instance and ReaderUI.instance.document return d and d:getCurrentPage() end
step(3.0, function()
    check("book open, in portrait", ReaderUI.instance ~= nil and ReaderUI.instance.document ~= nil and rota() == 0, tostring(rota()))
    ReaderUI.instance:handleEvent(Event:new("GotoPage", 9))
    mark = #ran + 1
end)
hold("fwd", function()
    check("book, the right-hand button held: turned right (0 -> 1)", rota() == 1 and downCount() == 0, tostring(rota()))
    mark = #ran + 1
end)
-- His Dec 26 08:18:41: the left-hand button turns 1 -> 0 and is let go during the turn; it is LPgFwd at 1, LPgBack at 0.
holdLost("back", function(names, discarding)
    check("book, the left-hand button held, let go during the turn: turned left (1 -> 0)", rota() == 0, tostring(rota()))
    check("... KOReader was discarding input: the release never arrived", discarding and names[2] == "nil", tostring(discarding) .. " " .. tostring(names[2]))
    check("... the button was forward when pressed", names[1] == "LPgFwd", tostring(names[1]))
    mark = #ran + 1
end)
hold("back", function(names)
    check("the same button held again (now read as back): it turns, left (0 -> 3)", rota() == 3,
        tostring(rota()) .. ", read as " .. tostring(names[1]) .. ", ran " .. ranSince(mark))
    check("... its hold ran once", ranCount("hold_page_back", mark) == 1, ranSince(mark))
    check("... not both buttons: no full refresh", ranCount("combo", mark) == 0 and ranCount("hold_combo", mark) == 0, ranSince(mark))
    check("... nothing left held", downCount() == 0, tostring(next(Core.down)))
    mark = #ran + 1
end)
-- His Dec 23 17:43:40: no rename (3 -> 0), then the OTHER button.
holdLost("fwd", function(names, discarding)
    check("book, the right-hand button held, let go during the turn: turned right (3 -> 0)", rota() == 0 and discarding and names[2] == "nil",
        tostring(rota()) .. " " .. tostring(names[2]))
    mark = #ran + 1
end)
hold("back", function()
    check("then the other button held: it turns, left (0 -> 3)", rota() == 3, tostring(rota()) .. ", ran " .. ranSince(mark))
    check("... not both buttons: no full refresh", ranCount("combo", mark) == 0 and ranCount("hold_combo", mark) == 0, ranSince(mark))
    mark = #ran + 1
end)
-- And a short press after a lost release turns a page.
local p0
holdLost("fwd", function(names, discarding)
    check("book, once more let go during the turn (3 -> 0)", rota() == 0 and discarding and names[2] == "nil", tostring(rota()))
    mark, p0 = #ran + 1, page()
end)
tap("back", function(names)
    check("then a short press of the other button: one page back", names[1] == "LPgBack" and page() == p0 - 1,
        tostring(names[1]) .. " " .. tostring(p0) .. " -> " .. tostring(page()))
    check("... not both buttons: no full refresh, no hold", #ran == mark - 1, ranSince(mark))
end)

-- 5. In a book: an extra-long hold -----------------------------------------------------------------------------------
step(0.1, function() mark = #ran + 1 end)
hold("fwd", function()
    check("book, the right-hand button kept down: two turns (0 -> 1 -> 2)", rota() == 2, tostring(rota()) .. " " .. ranSince(mark))
    check("... its hold action ran twice, no more", ranCount("hold_page_fwd", mark) == 2 and #ran == mark + 1, ranSince(mark))
    check("... nothing left held, no combo", downCount() == 0 and ranCount("combo", mark) == 0)
end, 14)
step(0.1, function() mark = #ran + 1 end)
hold("fwd", function()
    check("book, kept down far longer (6 s): two turns and no third (2 -> 3 -> 0)", rota() == 0 and ranCount("hold_page_fwd", mark) == 2,
        tostring(rota()) .. " " .. ranSince(mark))
end, 24)
step(0.1, function() mark = #ran + 1 end)
hold("back", function()
    check("book, a hold let go 0.85 s after the turn: one turn (0 -> 3)", rota() == 3 and ranCount("hold_page_back", mark) == 1,
        tostring(rota()) .. " " .. ranSince(mark))
end, 5)
step(0.1, function() mark = #ran + 1 end)
-- Let go during the turn and nothing pressed for 3 s: no second turn by itself (it goes by repeats, not a timer).
holdLost("fwd", function(names, discarding)
    check("book, let go during the turn, then 3 s of nothing: one turn (3 -> 0)", rota() == 0 and discarding
        and ranCount("hold_page_fwd", mark) == 1 and #ran == mark, tostring(rota()) .. " " .. ranSince(mark))
end, 3.0)

-- 6. A shelf app over a book -------------------------------------------------------------------------------------------
step(0.3, function()
    openApp(ReaderUI.instance, "calculator")
    check("app over a book: on top", top() == app and app.name == "shelf_screen")
    mark, from = #ran + 1, rota()
end)
hold("back", function()
    check("app over a book, the left-hand button held: turned left (0 -> 3)", rota() == 3, tostring(rota()))
    check("... the app laid out for it, on top", top() == app and select(1, appFits()), select(2, appFits()))
    check("... the hold ran once, no page key, nothing held", ranCount("hold_page_back", mark) == 1 and keys.next + keys.prev == 0
        and downCount() == 0, ranSince(mark))
    shot("hc-03-app-over-book-turned")
end)
step(0.3, function() UIManager:close(app) end)
step(0.8, function()
    check("app closed: the book on top, turned with it", top() == ReaderUI.instance and rota() == 3, tostring(rota()))
    local d = ReaderUI.instance.dimen or (ReaderUI.instance.view and ReaderUI.instance.view.dimen)
    check("... and the book is laid out for that screen", d ~= nil and d.w == Screen:getWidth(), tostring(d and d.w) .. " vs " .. Screen:getWidth())
    shot("hc-04-book-after-app")
end)

-- 7. The two app windows that are not an app's own screen: a wallpaper's preview and the Sign's page ---------------
-- (Asir, Dec 26, after the apps and games: "Also fix the turning for other apps".) Each lies over its app's screen,
-- which lies over the book: a hold turns all three, and each is laid out for the turned screen.
local layer
local function fits(w)
    return w ~= nil and w.dimen ~= nil and w.dimen.w == Screen:getWidth() and w.dimen.h == Screen:getHeight(),
        string.format("%sx%s, screen %dx%d", tostring(w and w.dimen and w.dimen.w), tostring(w and w.dimen and w.dimen.h),
            Screen:getWidth(), Screen:getHeight())
end
local function bookFits()
    local d = ReaderUI.instance.dimen or (ReaderUI.instance.view and ReaderUI.instance.view.dimen)
    return d ~= nil and d.w == Screen:getWidth()
end
step(0.3, function()
    openApp(ReaderUI.instance, "wallpapers")
    local name = app.names and app.names[1]
    if not name then -- no picture in this KO_HOME: one of KOReader's own
        name = "hold-cases.png"
        util.makePath(app.paths.library)
        os.execute(string.format("cp 'resources/koreader.png' '%s/%s'", app.paths.library, name))
        app.names = { name }
    end
    app.sheet = { file = name }
    app:showPreview()
    layer = top()
    check("preview: a wallpaper's preview is on top, over the Wallpapers screen", layer ~= app and layer.name == "shelf_wallpaper_preview",
        tostring(layer and layer.name))
    check("preview: it is a window a held page button may turn", Core.turnableApp() == layer)
    layer.onNext = function() keys.next = keys.next + 1 return true end
    layer.onPrev = function() keys.prev = keys.prev + 1 return true end
    mark, from, keys.next, keys.prev = #ran + 1, rota(), 0, 0
end)
hold("fwd", function()
    check("preview, the right-hand button held: turned right", rota() == RIGHT[from], from .. " -> " .. rota())
    check("... the preview is still on top, laid out for the turned screen", top() == layer and select(1, fits(layer)), select(2, fits(layer)))
    check("... the Wallpapers screen under it too", select(1, appFits()), select(2, appFits()))
    check("... and the book under both", bookFits())
    check("... the hold ran once, no page key reached the preview, nothing left held", #ran == mark and keys.next + keys.prev == 0
        and downCount() == 0, ranSince(mark) .. " " .. keys.next .. "/" .. keys.prev)
    check("... the log names the window", logged("under the app shelf_wallpaper_preview") ~= nil)
    shot("hc-05-preview-turned")
end)
step(0.1, function() mark, keys.next, keys.prev = #ran + 1, 0, 0 end)
tap("fwd", function(names)
    check("preview, a short press: one step to another picture, no turn", keys.next + keys.prev == 1 and #ran == mark - 1,
        tostring(names[1]) .. " " .. keys.next .. "/" .. keys.prev .. " " .. ranSince(mark))
end)
step(0.3, function()
    UIManager:close(layer)
    UIManager:close(app)
end)
step(0.8, function()
    openApp(ReaderUI.instance, "sign")
    local SignPage = require("shelf/items/sign/page")
    layer = SignPage:new{ sign = { text = "BACK SOON", dark = false, set_at = os.time(), turn = 0 }, twelve_hour = false }
    UIManager:show(layer, "full")
    UIManager:forceRePaint()
    check("sign: the Sign's page is on top, over the Sign screen", top() == layer and layer.name == "sign_page" and app.name == "shelf_screen",
        tostring(top() and top().name))
    check("sign: it is a window a held page button may turn", Core.turnableApp() == layer)
    mark, from = #ran + 1, rota()
end)
hold("back", function()
    UIManager:forceRePaint()
    check("sign, the left-hand button held: turned left", rota() == LEFT[from], from .. " -> " .. rota())
    check("... the page is still on top, laid out for the turned screen", top() == layer and select(1, fits(layer)), select(2, fits(layer)))
    check("... its picture was drawn again for that size", layer.picture_size ~= nil and layer.picture_size.w == Screen:getWidth()
        and layer.picture_size.h == Screen:getHeight(), tostring(layer.picture_size and layer.picture_size.w))
    check("... the Sign screen under it and the book under both too", select(1, appFits()) and bookFits(), select(2, appFits()))
    check("... the hold ran once, nothing left held", #ran == mark and downCount() == 0, ranSince(mark))
    shot("hc-06-sign-turned")
end)
step(0.3, function()
    UIManager:close(layer)
    UIManager:close(app)
end)
step(0.8, function()
    check("both closed: the book on top, turned with them and laid out", top() == ReaderUI.instance and bookFits(), tostring(rota()))
end)
run()
