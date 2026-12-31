--[[--
Button shortcuts: assignable actions for long presses and a two-button combo on the physical buttons,
plus a key tester.

How it works
  Key events from the device arrive in UIManager:sendEvent() as KeyPress / KeyRepeat / KeyRelease.
  This plugin wraps UIManager.sendEvent once and looks at those three events only.
  Everything else passes through untouched. A key is intercepted only when an action is assigned to it,
  so with nothing assigned KOReader behaves exactly as stock.

  Hold Home / Hold Menu / Hold Page back / Hold Page forward (only while the reader or file browser
  is the top window):
    press   -> swallowed, hold timer starts
    held for the hold time -> action runs, the release is swallowed too
    released early -> the original press is replayed, so the normal short press behavior happens
                      (on release instead of on press).
  Both page buttons (one page button pressed while the other is held, in any window):
    the second press is swallowed and the action runs.
    If the first key had no hold action, its press already went through and turned a page.
    That page turn is undone (position restored) unless the key had already started repeating.
    If the first key had a hold action, its press was still pending, so it is simply cancelled
    and no page turn happens at all.
  Page keys with no hold action are never delayed: a short press turns the page instantly.
  On PB635, two quick presses of the pair run the saved hold_combo action. Never ask the user to hold
  both: the firmware force-closes the app (Verta manual p. 121). Single-key timings are unchanged.
  Other devices retain the one-second hold. With no second action the combo executes immediately.
  A hold whose actions cannot run where you are (Next chapter in the library) is not intercepted either.

Button navigation (nav_keys, on by default), for readers whose only keys are Home and the page buttons:
  Home with a menu, dialog or toolbar on top: a window with its own Home binding keeps it (Games and apps
    close to the library); otherwise Home acts as Back (closes the window, or goes up one menu level), and
    only a window that takes no Back gets KOReader's generic Home. Home in the reader or the library is
    stock KOReader (close the book / go to the home screen).
  Page buttons on Kinda's Home screen: forward opens the book you are reading, back opens the Library.
    They act on release, so both page buttons together still do the combo.
  Double press Home (two presses within 0.4 s): opens the book read last (KOReader's Open previous document),
    from the home screen, an app, a menu or a dialog; the first press still does what it does there.

Settings are stored in G_reader_settings under "buttonshortcuts":
  { hold_time = 0.4, undo_first_turn = true, nav_keys = true, defaults_rev = 5,
    actions = { hold_home = <dispatcher table>, hold_menu = ..., hold_page_back = ...,
                hold_page_fwd = ..., combo = ..., hold_combo = ... } }
The dispatcher tables are the same format gestures and profiles use.
Defaults: both page buttons = full refresh; hold forward = rotate right (90° clockwise), hold back = rotate left
(90° counter-clockwise), in a book and in the library (Asir, Dec 16: "hold page up or page down and have my verta
change orientation in that direction"); before revision 3 the holds were next chapter / previous chapter.
While a page hold turns the screen, the holds go by the physical button, named as in portrait (Core.holdTrigger):
the right-hand button always turns right and the left-hand one left, so one button goes round all four
orientations (Asir, Dec 18); page turns keep the upper-or-right-button-forward rule;
press both page buttons twice = Toggle touch screen on the Verta.
The Libra Colour has no Home button (capability pair_is_home; Asir, Dec 30: "There's no good, easy way to go to the home
screen without that dedicated button"), so there both page buttons together are one: action crossplay_home, which does
what a press of the Verta's Home does wherever you are (Core.pressHome), twice for the last book included. Touch is then
switched by holding both for Core.COMBO_HOLD_S; no Kobo firmware listens for that. A stroke up from the bottom edge of the
screen is the same press (home_swipe.lua, Core.stageHome).
A page hold that turns the screen also works over a shelf app or game (Core.turnableApp: Wikipedia, xkcd, ...;
Asir, Dec 26), where page presses then act on release as they do in a book. Kept down Core.SECOND_TURN_S after
the turn (from the first key repeat seen after it), the button turns the screen once more (Core.secondTurn). A key whose hold has run never counts as the
first key of a pair: its release can be lost while a book is laid out again after the turn (see Core.onKey).

Rotate left / Rotate right (actions "crossplay_rotate_left" / "crossplay_rotate_right"): KOReader's own rotation
actions only reach the reader, so in the library (and Bookshelf over it) they turn through CrossPlay's corner code,
the same path as the rotation menu. On the Verta the page buttons swap names between some rotations
(Core.VERTA_PAGE_SWAP), so a hold that turned the screen gets its repeats and release under the other key's name;
that release is matched back to the held key (Core.adoptTurnedHold), or the held state would stick and the next
press of the other button would run the both-buttons combo instead of turning a page.

Toggle touch screen (action "crossplay_toggle_touch"): while on, touch gestures (taps, holds, swipes, pins,
two-finger gestures) are dropped in CrossPlay's input router before any widget or corner shortcut sees them;
keys, and the gestures the keys synthesise for widget navigation, pass. The choice is the user's and outlives
the lock and a wake (Core.touch_user_off). It is kept in memory only, so a restart of KOReader always starts
with touch on. Turning touch off is refused while no button trigger holds the action, so it can always be turned
back on.
The Verta force-close also occurred with gesture filtering alone (0.4.4). The log did not establish
that either native touch API caused the exit. Only the sleep lock needs to switch the panel.

Touch waits for a page button after a wake (setting wake_touch_hold, off unless switched on; CrossPlay 0.5.10):
for a reader that wakes in a pocket. On Dec 21 2026 the Verta woke 36 s after it was locked and took touches
(19 minutes of it are in the log, 98% to 94%; his photo of 12:02 shows 42%). With the setting on, every wake starts with touch gestures dropped by the same
stage as above (Core.wake_hold); the first press of a page button or Home ends that, and the press itself does
what it always does, so waking and turning a page costs nothing. A sleep ends it too; the next wake starts its
own. A touch that is dropped, for this or because the user turned touch off, is not activity: it does not reset
the idle lock (Core.stageLock), so a reader nobody is holding locks again by itself; without the direct-boot
lock's idle timer the first dropped touch after Core.WAKE_HOLD_MAX_S asks for the lock, and touch goes on
waiting until the sleep has come (a refused lock opens nothing). Touch stays shut through the sleep, so a touch
decoded before it and dispatched after it does nothing. A finger already on the screen when the button is
pressed began its touch before it: the rest of that touch is dropped (Core.wake_tail), also when its lift came in
the same batch of input as the press. A tap while it waits says what to press, at most
Core.WAKE_HOLD_REMINDERS times a wake.
]]

local Dispatcher = require("dispatcher")
local Event = require("ui/event")
local SpinWidget = require("ui/widget/spinwidget")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local ffiUtil = require("ffi/util")
local logger = require("logger")
local time = require("ui/time")
local util = require("util")
local _ = require("gettext")
local T = ffiUtil.template

local SETTING = "buttonshortcuts"
local DEFAULT_HOLD_TIME = 0.4 -- 0.7 until revision 4 (Asir, Dec 30: "make the rotate to hold button a bit shorter"), 0.5
-- until revision 5 (Dec 31: "I need to [hold] the buttons for too long for the rotation. Especially in the libra")
local STALE_MS = 15000 -- ignore a "held" key we have not heard about for this long (lost release)

local DEFAULTS = {
    hold_time = DEFAULT_HOLD_TIME,
    undo_first_turn = true,
    nav_keys = true,
    instant_page_turn = false,
    defaults_rev = 5,
    actions = {
        combo = { full_refresh = true },
        hold_page_fwd = { crossplay_rotate_right = true },
        hold_page_back = { crossplay_rotate_left = true },
    },
}
-- Revision 2 added the chapter holds and button navigation. Settings saved before it get them once;
-- a hold the user had already assigned is kept.
-- Revision 3 turned the holds into Rotate right / Rotate left. Only a hold still on its old default (exactly
-- next chapter / previous chapter) is changed; anything the user assigned or cleared is kept.
-- Revision 4 shortened the hold from 0.7 s to 0.5 s, only where it was still 0.7.
local DEFAULTS_REV = 5
local REV3_REPLACES = {
    hold_page_fwd = "next_chapter",
    hold_page_back = "prev_chapter",
}

-- key name -> trigger used for its hold action
local HOLD_TRIGGER = {
    Home = "hold_home",
    Menu = "hold_menu",
    LPgBack = "hold_page_back",
    RPgBack = "hold_page_back",
    LPgFwd = "hold_page_fwd",
    RPgFwd = "hold_page_fwd",
}
local PAGE_DIR = {
    LPgBack = "back", RPgBack = "back",
    LPgFwd = "fwd", RPgFwd = "fwd",
}

local Core = {
    down = {},            -- key name -> state of keys currently held
    tester_open = false,
    bypass = false,       -- true while we run a dispatcher action (do not intercept our own events)
    -- Power button sleeps (Menu key on the Verta): monotonic ms, which stop while the reader sleeps,
    -- so the press that wakes it still falls inside the guard and cannot send it straight back to sleep.
    menu_down_at = nil,
    menu_guarded = false,
    sleep_guard_until = nil,
}

Core.PAIR_GAP_S = 0.75 -- after a pair refreshes on PB635, a second pair within this toggles touch
Core.COMBO_HOLD_S = 1.0     -- both page buttons held this long run the hold_combo action
local POWER_HOLD_MS = 1500   -- a longer hold belongs to the firmware (its power-off screen)
local AFTER_SLEEP_MS = 3000  -- presses this soon after asking for sleep are the wake press, not a new one
local AFTER_RESUME_MS = 1500

local function monoMs()
    return time.to_ms(time.monotonic())
end

-- What this reader needs comes from CrossPlay's device table (crossplay_device.lua). It is looked up on first
-- use, not at load: this plugin loads before CrossPlay's folder is on package.path. Without it every
-- capability is off, which is stock KOReader behaviour.
local device_caps, caps_missing_logged
local function hasCap(name, Device)
    if device_caps == nil then
        local ok, caps = pcall(require, "crossplay_device")
        if ok and type(caps) == "table" then device_caps = caps end
    end
    if device_caps == nil then
        if not caps_missing_logged then
            caps_missing_logged = true
            logger.info("ButtonShortcuts: CrossPlay's device table is missing, Verta-specific behaviour off")
        end
        return false
    end
    return device_caps.has(name, Device)
end

----------------------------------------------------------------------------------------------------
-- Settings
----------------------------------------------------------------------------------------------------

local function getConf()
    local conf = G_reader_settings:readSetting(SETTING)
    if type(conf) ~= "table" then
        conf = util.tableDeepCopy(DEFAULTS)
        G_reader_settings:saveSetting(SETTING, conf)
    end
    if type(conf.actions) ~= "table" then conf.actions = {} end
    if type(conf.hold_time) ~= "number" then conf.hold_time = DEFAULT_HOLD_TIME end
    local rev = tonumber(conf.defaults_rev) or 1
    if rev < DEFAULTS_REV then
        if rev < 2 then
            for _i, trig in ipairs({ "hold_page_fwd", "hold_page_back" }) do
                if conf.actions[trig] == nil then conf.actions[trig] = util.tableDeepCopy(DEFAULTS.actions[trig]) end
            end
            if conf.nav_keys == nil then conf.nav_keys = true end
        end
        if rev < 3 then
            for trig, old in pairs(REV3_REPLACES) do
                local t = conf.actions[trig]
                local only_old = type(t) == "table" and t[old] == true
                if only_old then
                    for k in pairs(t) do
                        if k ~= old and k ~= "settings" then only_old = false break end
                    end
                end
                if only_old then
                    conf.actions[trig] = util.tableDeepCopy(DEFAULTS.actions[trig])
                    logger.info("ButtonShortcuts defaults: " .. trig .. " was " .. old .. ", now " .. next(DEFAULTS.actions[trig]))
                end
            end
        end
        if (rev < 4 and conf.hold_time == 0.7) or (rev < 5 and conf.hold_time == 0.5) then conf.hold_time = DEFAULT_HOLD_TIME end
        conf.defaults_rev = DEFAULTS_REV
        G_reader_settings:saveSetting(SETTING, conf)
    end
    if conf.nav_keys == nil then conf.nav_keys = true end
    if conf.undo_first_turn == nil then conf.undo_first_turn = true end
    if conf.wake_rotation_sync == nil then conf.wake_rotation_sync = true end
    if conf.power_sleeps == nil then
        -- On the Verta the power button reaches KOReader as the Menu key (capability power_is_menu): a short
        -- press opened KOReader's menu instead of sleeping. Default the fix on there; other readers keep Menu
        -- as Menu.
        local ok, Device = pcall(require, "device")
        conf.power_sleeps = ok and hasCap("power_is_menu", Device) or false
    end
    return conf
end

local function hasAction(trigger)
    local t = getConf().actions[trigger]
    if type(t) ~= "table" then return false end
    for k in pairs(t) do
        if k ~= "settings" then return true end
    end
    return false
end

local function nowMs()
    return time.to_ms(time.now())
end

-- Dispatcher keeps its action definitions in a local table; reach it through a function that uses it.
local function actionDefs()
    if Core.defs ~= nil then return Core.defs or nil end
    Core.defs = false
    for _i, fn in ipairs({ Dispatcher.getDisplayList, Dispatcher.getNameFromItem, Dispatcher.registerAction }) do
        if type(fn) == "function" then
            for i = 1, 60 do
                local n, v = debug.getupvalue(fn, i)
                if n == nil then break end
                if n == "settingsList" and type(v) == "table" then
                    Core.defs = v
                    return v
                end
            end
        end
    end
    return nil
end

--- Can any action of this trigger run where the user is now? Next chapter cannot in the library, so a
-- hold there is not intercepted and the page button stays instant. Unknown actions count as usable.
local function usableHere(trigger)
    local t = getConf().actions[trigger]
    if type(t) ~= "table" then return false end
    local defs = actionDefs()
    if not defs then return true end
    for k in pairs(t) do
        if k ~= "settings" then
            local def = defs[k]
            if def == nil then return true end
            local ok, enabled = pcall(Dispatcher.isActionEnabled, Dispatcher, def)
            if not ok or enabled then return true end
        end
    end
    return false
end

----------------------------------------------------------------------------------------------------
-- Window helpers
----------------------------------------------------------------------------------------------------

-- Is the reader or the file browser the topmost (non toast) window?
local function topIsMain()
    local stack = UIManager._window_stack
    for i = #stack, 1, -1 do
        local w = stack[i].widget
        if not w.toast then
            local ReaderUI = package.loaded["apps/reader/readerui"]
            local FileManager = package.loaded["apps/filemanager/filemanager"]
            return (ReaderUI ~= nil and w == ReaderUI.instance)
                or (FileManager ~= nil and w == FileManager.instance)
                or (w.name == "bookshelf")
        end
    end
    return false
end

-- The topmost window that takes keys (toasts and passing notifications do not).
local function topWidget()
    local stack = UIManager._window_stack
    for i = #stack, 1, -1 do
        local w = stack[i].widget
        if not w.toast then return w end
    end
end
Core.topWidget = topWidget

----------------------------------------------------------------------------------------------------
-- Button navigation
----------------------------------------------------------------------------------------------------

-- Tells CrossPlay's hook registry (crossplay_hooks.lua) what a Kinda or Bookshelf module still offers, once per
-- id, the first time it is used. Nothing happens when the CrossPlay plugin is not there.
local hook_probed = {}
local function hookProbe(id)
    if hook_probed[id] then return end
    hook_probed[id] = true
    local okh, Hooks = pcall(require, "crossplay_hooks")
    if okh and type(Hooks) == "table" then pcall(Hooks.probe, id, { load = true }) end
end

local function kindaHome()
    hookProbe("kinda.home_nav")
    local ok, home = pcall(require, "kinda/home")
    if ok and type(home) == "table" and home.is_shown and home.is_shown() then return home end
end

--- Forward on Kinda's Home screen: open the book being read. Back: the Library.
function Core.homePage(dir)
    local home = kindaHome()
    if not home then return end
    if dir == "back" then
        logger.info("ButtonShortcuts NAV back on Home: Library")
        home.close()
        return
    end
    local file
    local okd, Data = pcall(require, "kinda/data")
    if okd and type(Data) == "table" and Data.current_book then file = Data.current_book() end
    if not file then
        local last = G_reader_settings:readSetting("lastfile")
        local lfs = require("libs/libkoreader-lfs")
        if last and lfs.attributes(last, "mode") == "file" then file = last end
    end
    if not file then
        logger.info("ButtonShortcuts NAV forward on Home: no book to open")
        return
    end
    logger.info("ButtonShortcuts NAV forward on Home: open current book")
    home.close()
    local FileManager = package.loaded["apps/filemanager/filemanager"]
    local ok, err = pcall(function()
        require("apps/filemanager/filemanagerutil").openFile(FileManager and FileManager.instance, file)
    end)
    if not ok then
        logger.warn("ButtonShortcuts NAV open failed:", err)
        require("apps/reader/readerui"):showReader(file)
    end
end

-- Find a key binding in a window or any widget inside it: returns the widget that owns it, the binding's
-- name and its table. `pred(name, seq)` picks the binding.
local function findBinding(w, pred, depth)
    depth = depth or 0
    if type(w) ~= "table" or depth > 10 then return end
    local ke = w.key_events
    if type(ke) == "table" then
        for name, seq in pairs(ke) do
            if type(seq) == "table" and not seq.is_inactive and pred(name, seq) then return w, name, seq end
        end
    end
    for _i, child in ipairs(w) do
        local o, n, s = findBinding(child, pred, depth + 1)
        if o then return o, n, s end
    end
end

local function seqHasKey(seq, keyname)
    for _i, one in ipairs(seq) do
        if type(one) == "table" then
            for _j, k in ipairs(one) do
                if k == keyname or (type(k) == "table" and util.arrayContains(k, keyname)) then return true end
            end
        end
    end
    return false
end

-- Run a binding the way InputContainer:onKeyPress does.
local function fire(owner, name, seq, key)
    owner:handleEvent(Event:new(seq.event or name, seq.args, key))
end

-- Bookshelf as the home screen (start_with = bookshelf, plugin loaded): its plugin module. Usually it hangs off
-- the file browser instance; with the shelf widget as its own window and no file browser instance (a parked
-- reader under the shelf, or after the raw file browser was closed) the plugin loader still has it.
local function bookshelfHome()
    if G_reader_settings:readSetting("start_with") ~= "bookshelf" then return end
    local FileManager = package.loaded["apps/filemanager/filemanager"]
    local fm = FileManager and FileManager.instance
    local bs = fm and fm.bookshelf
    if not (type(bs) == "table" and bs.onBookshelfGoHome ~= nil) then
        local ok, PL = pcall(require, "pluginloader")
        bs = ok and type(PL) == "table" and type(PL.getPluginInstance) == "function"
            and PL:getPluginInstance("bookshelf") or nil
    end
    if type(bs) == "table" and bs.onBookshelfGoHome ~= nil then return bs, fm end -- a callable table in v6.9
end

--- Home with a menu, dialog or toolbar on top. Returns true when handled here.
-- Order:
--   1. the window's own Home binding (Shelf's games and apps: ShelfHome, back to the library);
--   2. its Back binding, then its Close binding (TouchMenu: up one level; dialogs, lists, Kinda: close),
--      then anything bound to the Back key under another name;
--   3. KOReader's generic Home binding, which every focus-managed menu gets (close it, then go Home; from a
--      book's menu that would close the book, so it comes last).
-- Bindings are looked up rather than judged by handleEvent's return value: TouchMenu:onBack returns nil.
-- With Bookshelf as the home screen, Home on the shelf or in the file browser goes to its top shelf (its
-- own "go to home screen"); in a book Bookshelf already handles Home.
-- Double press of Home: opens the book he was reading last, from the home screen, an app, a menu or a dialog
-- (Asir, Dec 15: "if I'm on the home screen or an app or something. And I double tap. It goes to the recently
-- reading book"). A press whose Home this plugin does itself (a menu, dialog or app on top, the Bookshelf shelf)
-- holds that Home for DOUBLE_HOME_MS: nothing moves at once, a single press does its Home when the window passes,
-- and a second press inside the window runs that Home and opens the last book in the same turn, so the home
-- screen in between is never drawn (Asir, Dec 15: "When I double tap Hime button it does bring me to the book.
-- But only after first going to the home screen. Is that intentional"). A press KOReader's own handler must see
-- at once (the reader, the plain library, Kinda's home) acts now, and a second press inside the window still
-- opens the last book. In a book Home is KOReader's own and closes the book; it does not start a double press,
-- so a quick second press on the home screen goes to the top shelf and does not bounce straight back into the
-- book.
Core.DOUBLE_HOME_MS = 400 -- two Home presses closer together than this are a double press
Core.DOUBLE_HOME_MAX_MS = 1500 -- a second press begun inside the window has this long, from the first, to finish
Core.home_last_ms = nil -- time of a press that went to KOReader's own Home at once
Core.home_pending = nil -- a first press whose Home waits out the window (true while it does)
Core.home_pending_ev = nil -- the event that press carried
Core.home_timer = nil -- its scheduled fire

--- Open the book he was reading last: the "lastfile" ReadHistory keeps (the most recently opened document),
-- the same file KOReader's own "Open previous document" opens. With Bookshelf showing it goes through
-- Bookshelf's reader launch, so a reader Bookshelf still has parked under the shelf is spliced back on top
-- instead of the file loaded again, and Home returns to the shelf; otherwise through the file browser.
function Core.openLastBook()
    local lfs = require("libs/libkoreader-lfs")
    local last_file = G_reader_settings:readSetting("lastfile")
    if not (last_file and lfs.attributes(last_file, "mode") == "file") then
        logger.info("ButtonShortcuts NAV Home x2: no last book on record")
        UIManager:show(require("ui/widget/infomessage"):new{ text = _("No book has been opened yet.") })
        return true
    end
    Core.home_nav = true -- the release of this press is swallowed like every other Home this plugin acts on
    logger.info("ButtonShortcuts NAV Home x2: open the last book read (" .. last_file .. ")")
    UIManager:nextTick(function()
        local w = topWidget()
        if w and w.name == "bookshelf" and type(w._launchReader) == "function" then
            local ok, err = pcall(w._launchReader, w, last_file)
            if ok then return end
            logger.warn("ButtonShortcuts NAV Home x2: Bookshelf's launch failed, opening through the file browser:", err)
        end
        local FileManager = package.loaded["apps/filemanager/filemanager"]
        local fm = FileManager and FileManager.instance
        if fm and fm.onOpenLastDoc then
            fm:onOpenLastDoc()
            return
        end
        local ReaderUI = package.loaded["apps/reader/readerui"]
        if ReaderUI then
            local ok, err = pcall(ReaderUI.showReader, ReaderUI, last_file)
            if not ok then logger.warn("ButtonShortcuts NAV Home x2: opening the last book failed:", err) end
        end
    end)
    return true
end

--- What a single Home press does outside a book, from the window on top now. Returns true when handled here,
-- false to let KOReader's own Home handling have the press (the reader, the plain library, Kinda's home).
function Core.homeOnce(event)
    local w = topWidget()
    local bs, fm = bookshelfHome()
    if bs and w and (w.name == "bookshelf" or w == fm) then
        Core.home_nav = true
        logger.info("ButtonShortcuts NAV Home: Bookshelf top shelf")
        UIManager:nextTick(function() bs:handleEvent(Event:new("BookshelfGoHome")) end)
        return true
    end
    if topIsMain() then return false end -- reader / library: stock Home
    if not w or w.name == "kinda_home" or w.name == "bookshelf" then return false end
    Core.home_nav = true
    local key = event and event.args and event.args[1]
    local label = tostring(w.name or "window")
    local tries = {
        { "own Home", function(name, seq) return name ~= "Home" and seq.event ~= "Home" and seqHasKey(seq, "Home") end },
        { "Back", function(name, seq) return name == "Back" or seq.event == "Back" end },
        { "Close", function(name, seq) return name == "Close" or seq.event == "Close" end },
        { "Back key", function(_name, seq) return seqHasKey(seq, "Back") end },
        { "generic Home", function(name, seq) return name == "Home" or seq.event == "Home" end },
    }
    for _i, t in ipairs(tries) do
        local owner, name, seq = findBinding(w, t[2])
        if owner then
            logger.info(string.format("ButtonShortcuts NAV Home on %s: %s (%s)", label, t[1], tostring(seq.event or name)))
            fire(owner, name, seq, key)
            return true
        end
    end
    if w.name and w.name:match("^bookshelf") then
        logger.info("ButtonShortcuts NAV Home on " .. label .. ": close modal fallback")
        UIManager:close(w)
        return true
    end
    logger.info("ButtonShortcuts NAV Home: nothing on " .. label .. " takes it")
    return true
end

local function bookUnderOverlay()
    local ReaderUI = package.loaded["apps/reader/readerui"]
    local ui = ReaderUI and ReaderUI.instance
    if not ui then return false end
    local w = topWidget()
    if not w or w == ui or w.name == "bookshelf" or w.name == "kinda_home" or topIsMain() then return false end
    local stack = UIManager._window_stack
    if type(stack) ~= "table" then return false end
    for i = #stack - 1, 1, -1 do
        local under = stack[i] and stack[i].widget
        if under == ui then return true end
        -- A home screen between them: the book is only parked under it, and what is on top (Reading Stats opened
        -- from the shelf) is not over the book. Taken for that, the first Home acted at once, and two presses went
        -- to the top shelf instead of the book.
        if under and (under.name == "bookshelf" or under.name == "kinda_home") then return false end
    end
    return false
end

--- Is a single Home press here this plugin's own to do, so it can wait out the double-press window? The same
-- three cases homeOnce handles itself, except in-book overlays which dismiss at 0 ms.
function Core.homeIsOurs(w)
    if bookUnderOverlay() then return false end
    local bs, fm = bookshelfHome()
    if bs and w and (w.name == "bookshelf" or w == fm) then return true end
    if topIsMain() then return false end
    if not w or w.name == "kinda_home" or w.name == "bookshelf" then return false end
    return true
end

--- Drop the Home a first press is holding for the double-press window, without doing it.
function Core.dropPendingHome()
    if not Core.home_pending then return end
    if Core.home_timer and UIManager.unschedule then UIManager:unschedule(Core.home_timer) end
    Core.home_pending, Core.home_pending_ev, Core.home_timer = nil, nil, nil
end

--- Run the Home the first press was holding, now (in the same turn as the second press, before any repaint).
function Core.firePendingHome()
    if not Core.home_pending then return end
    local ev = Core.home_pending_ev
    Core.dropPendingHome()
    Core.homeOnce(ev)
end

--- Where Home is a pair or a stroke, is the next one already on its way? One of the two buttons is down, or a finger is on
-- the panel. The window is for its beginning: a pair takes two presses and a stroke has to be drawn, so the 0.4 s that
-- suit a button were over before the second one counted (Asir, Dec 31: "Both together, twice Leads to just the home
-- screen?").
function Core.homeComing()
    if not Core.pairIsHome() and not Core.homeSwipeOn() then return false end
    -- By time, not by its lift: an earlier stage (the corners) may take the tap that ends a touch.
    if Core.finger_at and nowMs() - Core.finger_at < 700 then return true end
    for name, st in pairs(Core.down) do
        if PAGE_DIR[name] and not st.fired and nowMs() - st.last <= STALE_MS then return true end
    end
    return false
end

function Core.navHome(handler, event)
    if handler ~= "onKeyPress" then
        if Core.home_nav then
            if handler == "onKeyRelease" then Core.home_nav = nil end
            return true
        end
        return false
    end
    Core.home_nav = nil
    local w = topWidget()
    local ReaderUI = package.loaded["apps/reader/readerui"]
    if ReaderUI and w == ReaderUI.instance then
        -- In a book: KOReader's own Home closes the book, and it does not start a double press.
        if Core.touch_user_off then
            Core.touch_user_off = false
            logger.info("ButtonShortcuts TOUCH on: restored automatically on Home from book")
        end
        Core.dropPendingHome()
        Core.home_last_ms = nil
        return Core.homeOnce(event) -- stock Home
    end
    if bookUnderOverlay() then
        -- In-book overlay (TOC, bookmarks, highlight menu, Kinda toolbar/Aa): dismiss at 0 ms.
        Core.dropPendingHome()
        Core.home_last_ms = nil
        return Core.homeOnce(event)
    end
    if Core.home_pending then
        -- Second press inside the window: the first press's Home is done now, then the last book opens, both in
        -- this turn, so the screen in between is never drawn.
        Core.home_nav = true
        Core.home_last_ms = nil
        Core.firePendingHome()
        Core.openLastBook()
        return true
    end
    if Core.home_last_ms and nowMs() - Core.home_last_ms <= Core.DOUBLE_HOME_MS then
        -- A first press that had to go to KOReader's own handler (already acted): this one goes to the book.
        Core.home_last_ms = nil
        if Core.openLastBook() then return true end
    end
    if Core.homeIsOurs(w) then
        -- Hold its Home for the double-press window: a second press replaces it with the book; a single press
        -- still does its Home once the window has passed.
        Core.home_pending, Core.home_pending_ev = true, event
        Core.home_nav = true
        local began = nowMs()
        Core.home_timer = function()
            if Core.homeComing() and nowMs() - began < Core.DOUBLE_HOME_MAX_MS then
                UIManager:scheduleIn(0.1, Core.home_timer)
                return
            end
            Core.home_timer = nil
            Core.firePendingHome()
        end
        UIManager:scheduleIn(Core.DOUBLE_HOME_MS / 1000, Core.home_timer)
        return true
    end
    Core.home_last_ms = nowMs()
    return Core.homeOnce(event)
end

-- Remember where the view is, so a page turn can be undone.
function Core.snapshot()
    local ReaderUI = package.loaded["apps/reader/readerui"]
    local FileManager = package.loaded["apps/filemanager/filemanager"]
    local ui = ReaderUI and ReaderUI.instance
    if ui and ui.document then
        local mod = ui.rolling or ui.paging
        if mod and mod.getBookLocation then
            return { kind = "reader", mod = mod, loc = mod:getBookLocation() }
        end
    elseif FileManager and FileManager.instance and FileManager.instance.file_chooser then
        local fc = FileManager.instance.file_chooser
        return { kind = "fm", fc = fc, page = fc.page }
    else
        local w = topWidget()
        if w and w.name == "bookshelf" and type(w._page) == "number" then
            return { kind = "bookshelf", w = w, page = w._page }
        end
    end
end

function Core.undo(snap)
    if not snap then return end
    if snap.kind == "reader" then
        local now_loc = snap.mod:getBookLocation()
        local same
        if type(now_loc) == "table" then
            same = util.tableEquals(now_loc, snap.loc)
        else
            same = now_loc == snap.loc
        end
        if not same and snap.loc then
            if type(snap.loc) == "string" then
                -- ReaderRolling: the location is a bare xpointer
                snap.mod:onGotoXPointer(snap.loc)
            else
                -- ReaderPaging: the location is a view context table
                snap.mod:onRestoreBookLocation(snap.loc)
            end
        end
    elseif snap.kind == "fm" then
        if snap.fc.page ~= snap.page and snap.page then
            snap.fc:onGotoPage(snap.page)
        end
    elseif snap.kind == "bookshelf" then
        if snap.w and snap.page and snap.w._page ~= snap.page then
            local delta = snap.page - (snap.w._page or 1)
            local ok, HM = pcall(require, "lib/bookshelf_hero_modules")
            if ok and HM and type(HM._gotoPage) == "function" then
                pcall(HM._gotoPage, snap.w, delta)
            end
        end
    end
end

----------------------------------------------------------------------------------------------------
-- Running an action
----------------------------------------------------------------------------------------------------

function Core.execute(trigger)
    local actions = getConf().actions[trigger]
    if type(actions) ~= "table" then return end
    -- "Full screen refresh" is delivered as an event that only the reader / file browser handle.
    -- When a menu or dialog is on top, do the refresh directly so the combo works there too.
    if actions.full_refresh and not topIsMain() then
        UIManager:setDirty("all", "full")
        actions = util.tableDeepCopy(actions)
        actions.full_refresh = nil
        local any = false
        for k in pairs(actions) do
            if k ~= "settings" then any = true break end
        end
        if not any then return end
    end
    Core.bypass = true
    local ok, err = pcall(Dispatcher.execute, Dispatcher, actions)
    Core.bypass = false
    if not ok then
        logger.err("buttonshortcuts: action failed for", trigger, err)
    end
end

local function currentRota()
    local ok, rota = pcall(function() return require("device").screen:getRotationMode() end)
    return ok and rota or nil
end

--- A shelf game or app on top (shelf/lib/screen.lua: Wikipedia, xkcd, the games): a full screen that lays itself
-- out again after a turn. Held page buttons turn the screen there too (Asir, Dec 26: "holding the side buttons
-- doesn't let me change wikipedia orientation. Does that apply to other apps? Let's fix that."). Menus, dialogs and
-- other windows are not: a hold over them stays the key it was.
-- The full-screen windows of the shelf's apps that lay themselves out again for a turned screen: the screen every
-- app and game is (GameScreen), and the two windows that are not one, the Wallpapers preview and the Sign's page.
local TURNABLE = { shelf_screen = true, shelf_wallpaper_preview = true, sign_page = true }
function Core.turnableApp(w)
    w = w or topWidget()
    if w and TURNABLE[w.name] and type(w.onSetRotationMode) == "function" then return w end
    return nil
end

--- What a shelf app lies over: the book, Bookshelf or the file browser, whichever is first below it.
local function mainBelow(app)
    local ReaderUI = package.loaded["apps/reader/readerui"]
    local FileManager = package.loaded["apps/filemanager/filemanager"]
    local stack = UIManager._window_stack
    local seen = false
    for i = #stack, 1, -1 do
        local w = stack[i].widget
        if w == app then
            seen = true
        elseif seen then
            if (ReaderUI and w == ReaderUI.instance) or (FileManager and w == FileManager.instance)
                    or (w.name == "bookshelf" and w.onSetRotationMode) then
                return w
            end
        end
    end
    return nil
end

--- Rotate left (-1), right (1) or upside down (2), in a book, in the library or in a shelf app. KOReader's own
-- IterateRotation only reaches the reader (DeviceListener); with the file browser or Bookshelf on top, the screen
-- turns through the corner code's library path, as the rotation menu's does. Without CrossPlay, KOReader's event is
-- sent. With a shelf app on top, what lies under it is turned the same way (so the library or the book keeps the
-- turn when the app closes), then the app lays itself out for the new size.
function Core.rotate(step)
    step = tonumber(step) or 1
    local before = currentRota()
    local w = topWidget()
    local app = Core.turnableApp(w)
    -- Every app window over what is turned, lowest first: a wallpaper's preview and the Sign's page lie over
    -- their app's own screen, and each is laid out again.
    local layers = {}
    if app then
        w = mainBelow(app)
        local above = w == nil
        for _i, entry in ipairs(UIManager._window_stack) do
            if above and Core.turnableApp(entry.widget) then layers[#layers + 1] = entry.widget end
            if entry.widget == w then above = true end
        end
    end
    local function relayApp()
        if not app then return "" end
        if currentRota() ~= before then
            for _i, layer in ipairs(layers) do pcall(layer.onSetRotationMode, layer, currentRota()) end
        end
        return ", under the app " .. tostring(app.item_id or app.name)
    end
    local FileManager = package.loaded["apps/filemanager/filemanager"]
    local fm = FileManager and FileManager.instance
    if w and fm and (w == fm or (w.name == "bookshelf" and w.onSetRotationMode)) then
        local okc, Corner = pcall(require, "crossplay_corner")
        if okc and type(Corner) == "table" and type(Corner.rotateLibrary) == "function" then
            local mode = Corner.rotateLibrary(w, step)
            local under = relayApp()
            logger.info(string.format("ButtonShortcuts ROTATION library %s: %s -> %s%s", step < 0 and "left"
                or (step == 2 and "upside down" or "right"), tostring(before), tostring(mode), under))
            return step
        end
    end
    if step == 2 then
        UIManager:broadcastEvent(Event:new("InvertRotation"))
    else
        UIManager:broadcastEvent(Event:new("IterateRotation", step < 0))
    end
    local under = relayApp()
    logger.info(string.format("ButtonShortcuts ROTATION %s: %s -> %s%s", step < 0 and "left"
        or (step == 2 and "upside down" or "right"), tostring(before), tostring(currentRota()), under))
    return step
end

-- Actions that turn the screen a step (CrossPlay's and KOReader's own).
local ROTATION_ACTIONS = { crossplay_rotate_right = true, crossplay_rotate_left = true, iterate_rotation = true,
    iterate_rotation_ccw = true }
local function turnsScreen(actions)
    if type(actions) ~= "table" then return false end
    for k in pairs(ROTATION_ACTIONS) do if actions[k] then return true end end
    return false
end

--- The name page key `name` has in portrait: the same physical button. KOReader's rotation table renames the page
--- buttons by rotation (on the Verta through Core.VERTA_PAGE_SWAP), and for page keys its entries are swaps, so the
--- same table turns a name back.
function Core.portraitName(name, rota)
    rota = rota or currentRota()
    local ok, map = pcall(function() return require("device").input.rotation_map end)
    local m = ok and type(map) == "table" and rota and map[rota]
    local back = type(m) == "table" and m[name] or nil
    if back and PAGE_DIR[back] and PAGE_DIR[back] ~= PAGE_DIR[name] then return back end
    return name
end

-- The Libra Colour (Asir, Dec 30: "the direction for rotation makes no sense sometimes"): its buttons lie one above
-- the other, and with the reader the other way up the upper one is the other button, so a direction tied to the button
-- looked reversed. There the upper (or right-hand) button turns right and the lower (or left-hand) one left, as they
-- lie when the turning starts. While he goes on turning, both buttons keep the direction they had: one button still goes
-- round all four. A page turned with a button, or this long without a turn, and the next hold goes by the place again.
Core.TURN_RUN_S = 8
function Core.turnsByPlace()
    local ok, yes = pcall(function() return require("crossplay_device").has("holds_turn_by_place") end)
    return ok and yes == true
end
function Core.placeTrigger(name, rota)
    local run = Core.turn_run
    if run and nowMs() - run.at < Core.TURN_RUN_S * 1000 then
        if Core.portraitName(name, rota) == run.button then return run.trigger end
        return run.trigger == "hold_page_fwd" and "hold_page_back" or "hold_page_fwd"
    end
    return HOLD_TRIGGER[name] -- the names follow the place (Core.LIBRA_PAGE_SWAP)
end

--- The trigger a held key runs. While a page hold turns the screen (the defaults: Rotate right / Rotate left), the
--- page holds belong to the physical buttons, named as in portrait: the right-hand button turns right, the left-hand
--- one left, in every orientation, so holding one button again and again goes round all four and back (Asir,
--- Dec 18: "one button should be able to be used to rotate through all 4 orientations"). Under the page-direction
--- names the button under the finger meant the other way after one turn: right-hand 0 -> 1 -> 0, left-hand
--- 0 -> 3 -> 2 -> 3 -> 2. Page holds that do anything else (chapter jumps) follow the page direction, as page turns do.
function Core.holdTrigger(name, rota)
    local trigger = HOLD_TRIGGER[name]
    if not PAGE_DIR[name] then return trigger end
    local actions = getConf().actions
    if not (turnsScreen(actions.hold_page_fwd) or turnsScreen(actions.hold_page_back)) then return trigger end
    if Core.turnsByPlace() then return Core.placeTrigger(name, rota) or trigger end
    return HOLD_TRIGGER[Core.portraitName(name, rota)] or trigger
end

--- A hold whose action turned the screen, its key still down. On the Verta the page buttons swap names between
-- some rotations (Core.VERTA_PAGE_SWAP, or the firmware's own mapping), so the same physical key now repeats and
-- releases under the other name. Without this its held state would stay behind, and the next press of the other
-- button would count as both buttons (the combo) instead of a page turn. Hands the state to the new name.
function Core.adoptTurnedHold(name)
    if not PAGE_DIR[name] then return nil end
    local rota = currentRota()
    if rota == nil then return nil end
    for other, st in pairs(Core.down) do
        if other ~= name and PAGE_DIR[other] and st.fired and st.rota_fired ~= nil and st.rota_fired ~= rota then
            Core.down[other] = nil
            Core.down[name] = st
            logger.info(string.format("ButtonShortcuts ROTATION held %s reads as %s after the turn (%d -> %d)",
                other, name, st.rota_fired, rota))
            return st
        end
    end
    return nil
end

-- A page button kept down this long after its hold turned the screen turns it once more.
Core.SECOND_TURN_S = 1.0 -- 1.5 until Dec 30

--- A note on the screen when a held button turned it, up while the button can still turn it again (Asir, Dec 30:
-- "there's no in screen indicator when I hold to rotate"). A toast: it takes no taps, goes by itself, and the
-- button's own repeats do not reach it. The one from the first turn goes before the second, which moves everything.
Core.TURN_NOTICE_S = 1.5
function Core.turnNotice(trigger, turns)
    local ok, err = pcall(function()
        if Core.turn_toast then UIManager:close(Core.turn_toast) end
        Core.turn_toast = nil
        if not turns then return end
        local a = getConf().actions[trigger] or {}
        local left = a.crossplay_rotate_left or a.iterate_rotation_ccw
        local text
        if turns == 2 then text = _("Turned halfway around")
        elseif left then text = _("↺ Turned left. Keep holding to turn again.")
        else text = _("↻ Turned right. Keep holding to turn again.") end
        Core.turn_toast = require("ui/widget/notification"):new{ text = text, timeout = Core.TURN_NOTICE_S }
        UIManager:show(Core.turn_toast)
    end)
    if not ok then logger.warn("ButtonShortcuts ROTATION notice failed:", err) end
end

--- Said the moment the hold counts, before the turn: a book takes 1 to 3 s to be laid out again (2.3 s on average on the
-- Libra, Dec 31), and with nothing on the screen until then the button seems to want a longer hold. Drawn at once and
-- taken off the window stack again before the turn, which draws over it.
function Core.turnStarts(trigger)
    local ok, err = pcall(function()
        local a = getConf().actions[trigger] or {}
        local left = a.crossplay_rotate_left or a.iterate_rotation_ccw
        local toast = require("ui/widget/notification"):new{
            text = left and _("↺ Turning left. You can let go.") or _("↻ Turning right. You can let go."), timeout = false }
        UIManager:show(toast)
        UIManager:forceRePaint()
        UIManager:close(toast)
    end)
    if not ok then logger.warn("ButtonShortcuts ROTATION start notice failed:", err) end
end

--- Runs a held button's turn. In a book KOReader tells the new rotation in degrees by itself; one note is enough.
function Core.executeTurn(trigger)
    local okt, Timing = pcall(require, "turn_timing") -- loaded in Core's install, while this folder is on the search path
    if okt and type(Timing) == "table" then return Timing.time(Core, Core.runTurn, trigger) end
    return Core.runTurn(trigger)
end

function Core.runTurn(trigger)
    Core.turnNotice()
    Core.turnStarts(trigger)
    local okn, Notification = pcall(require, "ui/widget/notification")
    local own = okn and rawget(Notification, "notify")
    if own then Notification.notify = function() return false end end
    local ok, err = pcall(Core.execute, trigger)
    if own then Notification.notify = own end
    if not ok then error(err, 0) end
end

--- An extra-long hold is a half turn: the button still held Core.SECOND_TURN_S after its hold turned the screen
-- turns it a second time, the same way (Asir, Dec 26: "Maybe an extra long hold can be a double change of
-- orientation"). Once per hold: a third step would be one step the other way. It goes by the key's repeats, not a
-- timer, because a release can be lost (KOReader discards input while a book is laid out again after the turn):
-- only a repeat that arrives after the wait shows the button is still down. The wait runs from the first repeat
-- seen after the turn, not from the turn itself: a large book takes a while to be laid out again, with input
-- discarded meanwhile, and the screen must have shown the first turn (and a finger that only wanted one must have
-- had time to let go) before a second one may follow.
function Core.secondTurn(st, name, now)
    if st.turns ~= 1 or not st.trigger then return false end
    now = now or nowMs()
    if not st.held_since then
        st.held_since = now
        return false
    end
    if now - st.held_since < Core.SECOND_TURN_S * 1000 then return false end
    st.turns = 2
    if not (topIsMain() or Core.turnableApp()) or not usableHere(st.trigger) then return false end
    st.rota_fired = currentRota() -- this turn can rename the key again (Core.adoptTurnedHold)
    logger.info(string.format("ButtonShortcuts ROTATION %s still held %.1f s after its turn: a second turn (%s)",
        tostring(name), (now - st.held_since) / 1000, st.trigger))
    Core.executeTurn(st.trigger)
    if Core.turn_run then Core.turn_run.at = nowMs() end
    Core.turnNotice(st.trigger, 2)
    return true
end

----------------------------------------------------------------------------------------------------
-- Key handling
----------------------------------------------------------------------------------------------------

local function cancelTimer(st)
    if st.timer then
        UIManager:unschedule(st.timer)
        st.timer = nil
    end
end

Core.HOLD_LATE_MS = 150 -- a hold timer this late ran after a busy spell; also the moment input then gets

--- Ends a page button's hold that has not run yet: no action, and no page turn when the button is let go.
function Core.dropHold(st, name, why)
    cancelTimer(st)
    st.discard = true
    logger.info("ButtonShortcuts HOLD of " .. tostring(name) .. " dropped: " .. why)
end

--- Home was pressed: a page button that is down with it was brushed, not held (they sit side by side on the Verta).
function Core.dropPageHolds()
    for name, st in pairs(Core.down) do
        if PAGE_DIR[name] and st.hold and st.timer then Core.dropHold(st, name, "Home was pressed") end
    end
end

--- CrossPlay's guard for PocketBook's own Wi-Fi menu (crossplay_nativewifi.lua), when CrossPlay is loaded: the
--- menu coming up over KOReader arrives as a sleep, a wake and a turn by itself.
local function nativeWifi()
    local ok, NW = pcall(require, "crossplay_nativewifi")
    return ok and type(NW) == "table" and NW or nil
end

--- Short press of the Menu key (the Verta's power button) puts the reader to sleep. Always consumes.
function Core.powerSleep(handler)
    local now = monoMs()
    if handler == "onKeyPress" then
        if Core.sleep_guard_until and now < Core.sleep_guard_until then
            Core.menu_guarded = true
            logger.info("ButtonShortcuts POWER press right after sleep or wake: ignored")
            return true
        end
        Core.menu_guarded = false
        Core.menu_down_at = now
        return true
    elseif handler == "onKeyRelease" then
        if Core.menu_guarded then
            Core.menu_guarded = false
            return true
        end
        local t0 = Core.menu_down_at
        Core.menu_down_at = nil
        if not t0 then return true end -- a release whose press we never saw (the wake press)
        local held = now - t0
        if held >= POWER_HOLD_MS then
            logger.info("ButtonShortcuts POWER held " .. held .. " ms: left to the firmware")
            return true
        end
        Core.sleepNow("POWER press " .. held .. " ms")
        return true
    end
    return true -- repeats
end

----------------------------------------------------------------------------------------------------
-- Page buttons page the Bookshelf start menu
----------------------------------------------------------------------------------------------------
-- With the hamburger menu open in landscape the rows span more pages than fit and the pager arrows sit
-- at the bottom of the panel, out of reach of the thumb that opened it. The page buttons change the
-- menu's page instead (Asir, Dec 13: "when I open the hamburger menu on landscape of the bookshelf
-- homepage, I should be able to use up/down buttons to look at the multiple pages in the menu"). The
-- menu pages itself from _root_pager (root panel) or _fly_page (an open folder); both are read here
-- rather than reimplemented, so the menu's own scroll-into-view and redraw still run. A menu that fits
-- on one page does nothing.
local shelf_menu_class
local function shelfStartMenu(w)
    if not w then return nil end
    if shelf_menu_class == nil then
        local ok, cls = pcall(require, "lib/bookshelf_start_menu")
        shelf_menu_class = ok and cls or false
        hookProbe("bookshelf.start_menu_paging")
    end
    if not shelf_menu_class then return nil end
    -- Instances carry their class as the metatable; subclasses chain through __index.
    local mt, guard = getmetatable(w), 0
    while type(mt) == "table" and guard < 8 do
        if mt == shelf_menu_class then return w end
        mt = mt.__index
        guard = guard + 1
    end
    return nil
end
Core.shelfStartMenu = shelfStartMenu

Core.START_MENU_LAST = 9999 -- a flyout page past the end: Bookshelf's _build clamps it to the last page

--- One page forward or back in the open start menu. `dir` is the key direction ("fwd"/"back", see
--- PAGE_DIR) or a signed step. True when the menu took it; false when it fits on one page or has no pager, so
--- the readout stays honest in the log. Paging wraps (Asir, Dec 15: "If I'm on the last page of that hamburger
--- menu, then the next page button or whatever should bring me back to the start"): forward on the last page
--- goes to page 1, back on page 1 goes to the last page, for the root list and for an open folder's flyout.
--- The menu's own pager arrows wrap the same way (crossplay_shelf_tweaks.lua wraps _pagerRow). "Past the end" is
--- Bookshelf's own way of asking for the last page: its init seeds _page that way.
function Core.shelfMenuPage(w, dir)
    if not w or not dir then return false end
    local step = (dir == "fwd" or dir == "forward") and 1 or (dir == "back") and -1 or tonumber(dir)
    if not step or step == 0 then return false end
    if w._flyout_for then
        local before = w._fly_page or 1
        local page = before + step
        if page < 1 then page = Core.START_MENU_LAST end -- past the end: _build clamps the flyout to its last page
        w._fly_page = page
        if w._reload then w:_reload() end
        if step > 0 and (w._fly_page or 1) <= before then
            w._fly_page = 1
            if w._reload then w:_reload() end
        end
        logger.info(string.format("ButtonShortcuts NAV start menu: folder page %d", w._fly_page or 1))
        return true
    end
    local pager = w._root_pager
    if not pager then return false end
    if step > 0 then
        if pager.has_next and pager.on_next then
            pager.on_next()
        elseif w._reload and w._items then
            w._page = 1
            w:_reload()
        else
            return false
        end
    else
        if pager.has_prev and pager.on_prev then
            pager.on_prev()
        elseif w._reload and w._items then
            w._page = #w._items + 1 -- past the end: the last page
            w:_reload()
        else
            return false
        end
    end
    logger.info(string.format("ButtonShortcuts NAV start menu: page %s", step > 0 and "forward" or "back"))
    return true
end

--- With the stock desktop, ask the firmware to lock. Direct boot instead locks inside KOReader. The power
-- button and the Sleep action both end here. KOReader's own Sleep action (RequestSuspend -> UIManager:suspend) is
-- not a sleep on a PocketBook: its Suspend handler only runs powerd:beforeSuspend, which blocks input and
-- broadcasts Suspend while the screen stays on.
function Core.sleepNow(label)
    local now = monoMs()
    Core.sleep_guard_until = now + AFTER_SLEEP_MS
    Core.last_sleep_ms = now
    local NW = nativeWifi()
    if NW then NW.sleepPressed() end
    if Core.verta_lock then return Core.verta_lock:enter(label) end
    logger.info("ButtonShortcuts " .. label .. ": sleep")
    Core.traceStart(label)
    UIManager:nextTick(function()
        local Device = require("device")
        local ok, err = pcall(Device.suspend, Device)
        if not ok then logger.err("ButtonShortcuts sleep failed:", err) end
    end)
end

--- One log line per sleep we ask for: did the firmware lock, how soon did KOReader come back, did the CPU really
-- sleep in between (the wall clock runs on while asleep, the monotonic clock one does not), and what reached KOReader
-- meanwhile. A sleep that "bounces" (resumed after a few seconds with the CPU never asleep) shows what undid the lock.
Core.TRACE_LOCK_WAIT_S = 15
local TRACE_EVENTS_MAX = 10

function Core.traceStart(label)
    local tr = { label = label, mono = monoMs(), wall = os.time(), events = {} }
    Core.trace = tr
    UIManager:scheduleIn(Core.TRACE_LOCK_WAIT_S, function()
        if Core.trace == tr and not tr.done and not tr.locked_ms then
            tr.done = true
            logger.info(string.format("ButtonShortcuts SLEEP trace: %s asked; the firmware did not lock within %g s%s", label,
                Core.TRACE_LOCK_WAIT_S, Core.traceEventsText(tr)))
        end
    end)
end

function Core.traceEventsText(tr)
    if #tr.events == 0 then return "" end
    return "; events: " .. table.concat(tr.events, ", ")
end

--- Called with every event that goes through UIManager:sendEvent while a sleep is in flight.
function Core.traceEvent(event)
    local tr = Core.trace
    if not tr or tr.done or #tr.events >= TRACE_EVENTS_MAX then return end
    local handler = event and event.handler
    if type(handler) ~= "string" then return end
    local name = handler:gsub("^on", "")
    local key = event.args and event.args[1]
    if type(key) == "table" and key.key then name = name .. " " .. tostring(key.key)
    elseif type(key) == "table" and key.ges then name = name .. " " .. tostring(key.ges) end
    table.insert(tr.events, string.format("%s @%.1fs", name, (monoMs() - tr.mono) / 1000))
end

function Core.traceLocked()
    local tr = Core.trace
    if tr and not tr.done and not tr.locked_ms then tr.locked_ms = monoMs() - tr.mono end
end

function Core.traceResumed()
    local tr = Core.trace
    if not tr or tr.done then return end
    tr.done = true
    local mono_s = (monoMs() - tr.mono) / 1000
    local wall_s = os.time() - tr.wall
    local asleep = math.max(wall_s - mono_s, 0)
    logger.info(string.format("ButtonShortcuts SLEEP trace: %s asked; %s; resumed %.1f s later (%d s on the wall clock, CPU asleep about %d s): %s%s",
        tr.label, tr.locked_ms and string.format("locked after %.1f s", tr.locked_ms / 1000) or "never locked",
        mono_s, wall_s, asleep, asleep >= 3 and "slept" or "BOUNCED, the CPU never slept", Core.traceEventsText(tr)))
end

--- Makes the Sleep action (Button shortcuts holds, gestures, profiles) a real sleep on the Verta. The action sends
-- RequestSuspend through UIManager:sendEvent, which reaches only the top window and the always-active ones, so with
-- any dialog open KOReader's own handler (DeviceListener) never sees it. It is taken here, in the sendEvent wrapper,
-- so a Sleep button sleeps whatever is on screen.
function Core.installSleepAction(Device)
    if not (Device and hasCap("sleep_action_fix", Device)) or Core.sleep_action then return false end
    if os.getenv("CROSSPLAY_BOOT") == "1" and hasCap("direct_boot_lock", Device) then
        Core.verta_lock = require("verta_lock").install(Core, Device)
    end
    Core.sleep_action = true
    -- Offer the action even where KOReader decided the device cannot suspend (canSuspend is set only when the raw
    -- input opened): the power button sleeps through Device:suspend either way, and so does this.
    local defs = actionDefs()
    if defs and defs.suspend then defs.suspend.condition = true end
    return true
end

function Core.onSleepAction()
    if Core.sleep_guard_until and monoMs() < Core.sleep_guard_until then
        logger.info("ButtonShortcuts SLEEP action right after sleep or wake: ignored")
        return
    end
    Core.sleepNow("SLEEP action")
end

function Core.onResumed()
    pcall(Core.traceResumed)
    Core.last_wake_ms = monoMs()
    Core.wake_keys, Core.wake_key_count = {}, 0
    Core.menu_down_at = nil
    Core.menu_guarded = false
    Core.sleep_guard_until = math.max(Core.sleep_guard_until or 0, monoMs() + AFTER_RESUME_MS)
end

--- Are both page buttons the Home button here (the Libra Colour, unless he gave the pair another action)?
function Core.pairIsHome()
    local okd, Device = pcall(require, "device")
    local combo = getConf().actions.combo
    return okd and hasCap("pair_is_home", Device) and type(combo) == "table" and combo.crossplay_home == true
end

--- A press of the Home button, for a reader without one: what the Verta's does (Core.navHome), or KOReader's own.
function Core.pressHome()
    local key = require("device/key"):new("Home", {})
    local press, release = Event:new("KeyPress", key), Event:new("KeyRelease", key)
    logger.info("ButtonShortcuts HOME: pressed for the button this reader does not have")
    if getConf().nav_keys and Core.navHome("onKeyPress", press) then
        Core.navHome("onKeyRelease", release)
        return true
    end
    Core.orig_sendEvent(UIManager, press)
    Core.orig_sendEvent(UIManager, release)
    return true
end

--- The router's "home" stage: a stroke up from the bottom edge presses Home (home_swipe.lua).
function Core.stageHome(event, handler)
    if handler ~= "onGesture" then return false end
    local ges = event.args and event.args[1]
    if type(ges) ~= "table" or ges.from_focus_navigation then return false end
    if not Core.homeSwipeOn() then return false end
    Core.finger_at = (ges.ges == "touch" or ges.ges == "pan") and nowMs() or nil
    local HomeSwipe = require("home_swipe")
    local ours, home = HomeSwipe.take(ges, function() return HomeSwipe.free(UIManager._window_stack) end)
    if home then
        logger.info("ButtonShortcuts HOME: a stroke up from the bottom edge")
        Core.pressHome()
    end
    return ours
end

function Core.homeSwipeOn()
    local okd, Device = pcall(require, "device")
    return okd and require("home_swipe").enabled(getConf(), hasCap("pair_is_home", Device))
end

--- The second page button came down while the first was held. Without a usable hold_combo action this is the
--- quick both-press as always. With one, PB635 runs the first pair as its quick action at once and treats a
--- second pair started within PAIR_GAP_S as hold_combo, with no timer and no hold. Other devices retain
--- their original hold timer.
function Core.startCombo(st, other)
    local home = Core.pairIsHome()
    if home and Core.home_pending then
        -- The second pair of a double press: at once, so it only has to begin inside the double-press window.
        Core.execute("combo")
        return
    end
    if not (hasAction("hold_combo") and usableHere("hold_combo")) then
        Core.execute("combo")
        return
    end
    -- Preserve existing actions, including a cleared or customized hold_combo. PB635 reserves the
    -- long chord for force-close; never start a hold timer here. Require two distinct press cycles.
    if Core.touchAvailable() and not home then
        local now = nowMs()
        local second = Core.pair_last_ms ~= nil and (now - Core.pair_last_ms) <= Core.PAIR_GAP_S * 1000
        if second then Core.pair_last_ms = nil end
        local pair = { pending = true, releases = 0, second = second, started = now }
        st.cs, other.cs = pair, pair
        return
    end
    local cs = { pending = true, st = st, other = other }
    st.cs, other.cs = cs, cs
    st.timer = function()
        st.timer = nil
        if not cs.pending then return end
        cs.pending = false
        Core.execute("hold_combo")
    end
    UIManager:scheduleIn(Core.COMBO_HOLD_S, st.timer)
end

--- PB635 runs a pair when the first of its two keys is released. Other readers resolve quick presses on the first.
function Core.comboReleased(cs)
    if not cs.pending then return end
    if cs.releases then
        cs.releases = cs.releases + 1
        if cs.releases > 1 then return end
        cs.pending = false
        if cs.second then
            logger.info("ButtonShortcuts PAIR: second pair, toggle touch screen")
            Core.execute("hold_combo")
        else
            Core.pair_last_ms = nowMs()
            if hasAction("combo") then logger.info("ButtonShortcuts PAIR: full refresh") end
            Core.execute("combo")
        end
        return
    end
    cs.pending = false
    cancelTimer(cs.st)
    Core.execute("combo")
end

----------------------------------------------------------------------------------------------------
-- Toggle touch screen
----------------------------------------------------------------------------------------------------

Core.touch_user_off = false -- the user turned touch gestures off with the buttons (in memory: a restart starts with touch on)

--- Can the buttons toggle touch on this reader? The Verta capability (touch_toggle); the switch itself is a
-- gesture filter here, so the firmware's touch symbol is not needed.
function Core.touchAvailable()
    local okd, Device = pcall(require, "device")
    return okd and Device ~= nil and hasCap("touch_toggle", Device) or false
end

-- One count per gesture a person would call one: the continuous ones (pan, hold_pan, two_finger_pan, inward_pan,
-- outward_pan) and the contact-down "touch" are left out, their end or their start is counted instead.
local WAKE_HOLD_COUNTED = {
    tap = true, double_tap = true, hold = true, swipe = true, multiswipe = true, pan_release = true,
    two_finger_tap = true, two_finger_swipe = true, two_finger_pan_release = true, two_finger_hold = true,
    pinch = true, spread = true, rotate = true,
}

--- Nobody pressed a button since the wake and the screen is still being touched. With the direct-boot lock's own
-- idle time, that timer ends this (these touches do not reset it). Without it, this asks for the lock, at the
-- first touch after Core.WAKE_HOLD_MAX_S; touch goes on waiting, so a lock the firmware refuses or delays leaves
-- nothing open, and it is asked again at most every Core.WAKE_HOLD_RETRY_S.
local function wakeHoldOverdue(hold)
    local lock = Core.verta_lock
    if lock and (tonumber(lock.idle_s) or 0) > 0 then return false end
    local now = time.boottime_or_realtime()
    local waited = time.to_s(now - hold.since)
    if waited < Core.WAKE_HOLD_MAX_S then return false end
    if hold.asked and time.to_s(now - hold.asked) < Core.WAKE_HOLD_RETRY_S then return false end
    hold.asked = now
    hold.asks = (hold.asks or 0) + 1
    logger.info(string.format("ButtonShortcuts TOUCH wake guard: no page button in %d s (%d touches dropped): locking again, touch keeps waiting (request %d)",
        math.floor(waited), hold.dropped, hold.asks))
    -- After the rest of this batch of input: a page button in it ends the wait, and then nothing is locked.
    UIManager:nextTick(function()
        if Core.wake_hold ~= hold or hold.asleep then return end
        Core.sleepNow("no page button after a wake")
    end)
    return true
end

--- Stage "touch" of CrossPlay's input router (crossplay_input.lua): with touch off, or while touch waits for a
-- page button after a wake, drops every touch gesture here, before any widget or corner shortcut gets it. Keys
-- pass, and so do the gestures the keys synthesise for focus navigation (from_focus_navigation). The firmware
-- panel is left alone: only the lock switches it.
function Core.stageTouch(event, handler)
    local why = Core.touchBlocked(event, handler)
    if not why then
        -- A gesture that passes while the tail is on is the fresh contact that ends it, or the tail has run out.
        if Core.wake_tail and handler == "onGesture" then
            local first = event and event.args and event.args[1]
            if type(first) == "table" and not first.from_focus_navigation then Core.wake_tail = nil end
        end
        return false
    end
    if why == "tail" then return true end
    local ges = event.args[1]
    local hold = Core.wake_hold
    -- Asleep: nothing is counted, said or asked for; the wake starts its own wait.
    if hold and hold.asleep then return true end
    if hold and WAKE_HOLD_COUNTED[ges.ges] then hold.dropped = hold.dropped + 1 end
    local now = monoMs()
    if ges.ges == "tap" and (not Core.touch_remind_at or (now - Core.touch_remind_at) >= 8000)
            and not (hold and hold.reminders >= Core.WAKE_HOLD_REMINDERS) then
        if hold then hold.reminders = hold.reminders + 1 end
        Core.touch_remind_at = now
        Core.touchNotice(why == "user" and (Core.pairIsHome() and _("Touch is off. Hold both page buttons to turn it on.")
                or _("Touch is off. Press both page buttons twice to turn it on."))
            or _("Press a page button to use the screen."), 2.5)
    end
    if hold then wakeHoldOverdue(hold) end
    return true
end

----------------------------------------------------------------------------------------------------
-- Touch waits for a page button after a wake
----------------------------------------------------------------------------------------------------

Core.wake_hold = nil           -- { since, dropped, reminders, asked, asks } from a wake until a page button or Home;
                               -- { asleep = true, ... } from a sleep until the wake (touch stays shut through it)
Core.wake_tail = nil           -- when the page button was pressed, until the next contact that comes down alone
Core.WAKE_TAIL_S = 3           -- ... or this long at most
Core.WAKE_HOLD_MAX_S = 600     -- where there is no idle lock of our own: ask for the lock after this long without a button
Core.WAKE_HOLD_RETRY_S = 60    -- ... and again at most this often while it has not come
Core.WAKE_HOLD_REMINDERS = 3   -- reminders per wake at most (each one redraws the screen)

--- Which of the touch stage's reasons would drop this event: "user" (touch turned off with the buttons), "wake"
-- (waiting for a page button after a wake, or asleep), "tail" (the rest of a touch that began before the page
-- button), or nil when it passes. Keys pass, and so do the gestures the keys synthesise for focus navigation.
-- Changes nothing.
function Core.touchBlocked(event, handler)
    if handler ~= "onGesture" or Core.tester_open or Core.bypass then return nil end
    if not (Core.touch_user_off or Core.wake_hold or Core.wake_tail) then return nil end
    local ges = event and event.args and event.args[1]
    if type(ges) ~= "table" or ges.from_focus_navigation then return nil end
    if Core.touch_user_off then return "user" end
    if Core.wake_hold then return "wake" end
    -- The tail. Every touch begins with the detector's "touch" (a contact came down); a gesture without one of
    -- its own since the page button belongs to a contact that was down before it: a thumb resting on the screen,
    -- or a lift that was decoded in the same batch of input as the press. It ends with the first contact that
    -- comes down alone (not beside one still down), and by the clock, so nothing can keep it on.
    if time.to_s(time.boottime_or_realtime() - Core.wake_tail) >= Core.WAKE_TAIL_S then return nil end
    if ges.ges == "touch" then
        local okd, Device = pcall(require, "device")
        local detector = okd and Device.input and Device.input.gesture_detector
        if not (type(detector) == "table" and (tonumber(detector.contact_count) or 0) > 1) then return nil end
    end
    return "tail"
end

--- A wake: with the setting on, touch waits for a page button. Each open view gets the Resume event: the wait of
-- this wake is already there for the second one (a sleep ends it, Core.wakeHoldSleep).
function Core.wakeHoldStart()
    Core.wake_tail = nil
    if not (getConf().wake_touch_hold and Core.touchAvailable()) then
        Core.wake_hold = nil
        return false
    end
    if Core.wake_hold and not Core.wake_hold.asleep then return true end
    Core.wake_hold = { since = time.boottime_or_realtime(), dropped = 0, reminders = 0 }
    Core.touch_remind_at = nil -- this wake's first tap is told what to press, whatever was said before the sleep
    logger.info("ButtonShortcuts TOUCH wake guard: touch waits for a page button")
    return true
end

--- A sleep: the wait is over, and the next wake starts its own. Touch stays shut through the sleep: a touch that
-- was decoded before it and is dispatched after it (a lift in the same batch of input as the Suspend) must not
-- act, whether or not a page button had been pressed since the last wake. Each open view gets the Suspend event.
function Core.wakeHoldSleep()
    Core.wake_tail = nil
    local hold = Core.wake_hold
    if hold and hold.asleep then return false end
    if hold then
        logger.info(string.format("ButtonShortcuts TOUCH wake guard: asleep again %.0f s after the wake, no page button pressed (%d touches dropped)",
            time.to_s(time.boottime_or_realtime() - hold.since), hold.dropped))
    elseif not (getConf().wake_touch_hold and Core.touchAvailable()) then
        return false
    end
    Core.wake_hold = { since = time.boottime_or_realtime(), dropped = 0, reminders = 0, asleep = true }
    return hold ~= nil
end

--- A page button or Home came down: touch is on again, for touches that begin from here. What a finger that was
-- already on the screen still does is dropped (Core.wake_tail, see Core.touchBlocked).
function Core.wakeHoldRelease(name)
    local hold = Core.wake_hold
    if not hold then return false end
    local now = time.boottime_or_realtime()
    Core.wake_hold = nil
    Core.wake_tail = now
    logger.info(string.format("ButtonShortcuts TOUCH wake guard: %s pressed %.0f s after the %s, %s (%d touches dropped)",
        tostring(name), time.to_s(now - hold.since), hold.asleep and "sleep, with no wake seen" or "wake",
        Core.touch_user_off and "touch stays off (turned off with the buttons)" or "touch on", hold.dropped))
    return true
end

--- The touch panel switch, or nil: needs the touch_toggle capability (the Verta) and InkView's switch.
function Core.touchSwitch()
    local okd, Device = pcall(require, "device")
    if not (okd and hasCap("touch_toggle", Device)) then return nil end
    local okl, Lock = pcall(require, "verta_lock")
    if not okl or type(Lock) ~= "table" then return nil end
    local ok, api = pcall(Lock.touchSwitch, Lock)
    return ok and api or nil
end

local function touchState(api)
    local ok, on = pcall(api.get)
    if ok and type(on) == "boolean" then return on end
end

--- A short notice that goes away by itself (a toast: any key closes it, nothing to tap).
function Core.touchNotice(text, timeout)
    local ok, err = pcall(function()
        local Notification = require("ui/widget/notification")
        UIManager:show(Notification:new{ text = text, timeout = timeout or 3 })
    end)
    if not ok then logger.warn("ButtonShortcuts TOUCH notice failed:", err) end
end

--- Is the action on a key trigger? Touch is only turned off while it is, so it can be turned back on.
function Core.touchKeyBound()
    local actions = getConf().actions
    for _i, trig in ipairs({ "hold_combo", "hold_home", "hold_menu", "hold_page_back", "hold_page_fwd", "combo" }) do
        local t = actions[trig]
        if type(t) == "table" and t.crossplay_toggle_touch then return true end
    end
    return false
end

--- The Toggle touch screen action. Returns true when touch was switched. Nothing in the firmware is called:
-- the gestures are dropped by Core.stageTouch while Core.touch_user_off is set.
function Core.toggleTouch()
    if not Core.touchAvailable() then
        logger.info("ButtonShortcuts TOUCH toggle: this reader has no touch toggle, nothing done")
        Core.touchNotice(_("Touch screen switch is not available on this device."))
        return false
    end
    local turn_on = Core.touch_user_off
    if not turn_on and not Core.touchKeyBound() then
        logger.info("ButtonShortcuts TOUCH off refused: no button holds Toggle touch screen to turn it back on")
        Core.touchNotice(_("Assign Toggle touch screen to a button first, or touch could not be turned back on."), 4)
        return false
    end
    Core.touch_user_off = not turn_on
    logger.info(turn_on
        and "ButtonShortcuts TOUCH on: touch gestures accepted again"
        or "ButtonShortcuts TOUCH off: touch gestures dropped until toggled again")
    if turn_on then
        Core.touchNotice(_("Touch screen on."))
    else
        local pair = getConf().actions.hold_combo
        Core.touchNotice(type(pair) == "table" and pair.crossplay_toggle_touch
            and (Core.pairIsHome() and _("Touch screen off. Hold both buttons to turn it on.")
                or _("Touch screen off. Press both buttons twice to turn it on.")) or _("Touch screen off."), 4)
    end
    return true
end

--- Touch on for whoever needs it (exit, the firmware's own screens): the panel is switched on if it is off
-- (the lock at sleep turns it off; a crash can leave it off). The user's choice is untouched.
function Core.touchRestore(why)
    local api = Core.touchSwitch()
    if api and touchState(api) ~= true and pcall(api.set, true) then
        logger.info("ButtonShortcuts TOUCH panel on for " .. tostring(why))
    end
end

--- Once per start, on a reader with the switch: a panel left off (a crash, a forced restart) is turned on, and
--- touch is turned on when KOReader exits so PocketBook's own screens are never left without it. Returns true
--- when installed.
function Core.installTouchToggle(Device)
    if Core.touch_installed or not (Device and hasCap("touch_toggle", Device)) then return false end
    Core.touch_installed = true
    Core.touch_user_off = false
    local api = Core.touchSwitch()
    if api and touchState(api) == false and pcall(api.set, true) then
        logger.info("ButtonShortcuts TOUCH panel was off at start; turned on")
    end
    local orig_exit = Device.exit
    if type(orig_exit) == "function" then
        Device.exit = function(self, ...)
            pcall(Core.touchRestore, "exit")
            return orig_exit(self, ...)
        end
    end
    return true
end

--- Press the pair twice = Toggle touch screen on the Verta. A decision made once per
--- settings file (touch_toggle_rev), so a user who clears it keeps it cleared.
function Core.applyTouchDefault(Device)
    local conf = getConf()
    if hasCap("pair_is_home", Device) and conf.pair_home_rev == nil then
        -- Once, and only over the default (a full refresh; it is in the control centre too) or over KOReader's own
        -- "File browser", which goes home from a book but not from an app or a menu.
        conf.pair_home_rev = 1
        local combo, only_old = conf.actions.combo, true
        for k in pairs(type(combo) == "table" and combo or {}) do
            if k ~= "full_refresh" and k ~= "filemanager" and k ~= "settings" then only_old = false end
        end
        if only_old and combo ~= nil then
            conf.actions.combo = { crossplay_home = true }
            logger.info("ButtonShortcuts defaults: both page buttons are now Home")
        end
        G_reader_settings:saveSetting(SETTING, conf)
    end
    if conf.touch_toggle_rev ~= nil then return false end
    conf.touch_toggle_rev = 1
    local given = false
    if hasCap("touch_toggle", Device) and conf.actions.hold_combo == nil then
        conf.actions.hold_combo = { crossplay_toggle_touch = true }
        given = true
    end
    G_reader_settings:saveSetting(SETTING, conf)
    return given
end

-- Returns true when the event has been consumed.
function Core.onKey(handler, event)
    if Core.tester_open or Core.bypass then
        return false
    end
    local key = event.args and event.args[1]
    if type(key) ~= "table" or not key.key then
        return false
    end
    local name = key.key
    if handler == "onKeyPress" then
        pcall(Core.notePageKey, name)
        pcall(Core.noteWakeKey, name)
        if Core.wake_hold and (PAGE_DIR[name] or name == "Home") then pcall(Core.wakeHoldRelease, name) end
    end
    if name == "Menu" and getConf().power_sleeps then
        return Core.powerSleep(handler)
    end
    local trigger = HOLD_TRIGGER[name]
    if not trigger then
        return false
    end
    -- A rotation hold belongs to the physical button (Core.holdTrigger); `trigger` is what the hold runs.
    if PAGE_DIR[name] and handler == "onKeyPress" then
        local okt, t = pcall(Core.holdTrigger, name)
        if okt and t then trigger = t end
    end
    if key.modifiers then
        for _mod, pressed in pairs(key.modifiers) do
            if pressed then return false end
        end
    end

    if name == "Home" and handler == "onKeyPress" then Core.dropPageHolds() end

    local hold_home = (name == "Home") and hasAction("hold_home") and topIsMain() and usableHere("hold_home")
    if name == "Home" and getConf().nav_keys and not hold_home and Core.navHome(handler, event) then
        return true
    end

    local now = nowMs()

    if handler == "onKeyPress" then
        local old = Core.down[name]
        if old then
            cancelTimer(old)
            if old.cs then old.cs.pending = false end
        end
        local st = { t0 = now, last = now, repeats = 0, key = key }
        Core.down[name] = st

        local dir = PAGE_DIR[name]
        -- Evaluated once; with the default combo set, the hold_combo lookup never runs on a single press.
        local combo_on = dir and (hasAction("combo") or hasAction("hold_combo"))
        if combo_on then
            for other_name, other in pairs(Core.down) do
                -- A key whose hold has already run is not the first key of a pair (not other.fired): it has done its
                -- work, and it may not even be down any more. KOReader discards input while a book is laid out again
                -- after a turn (ReaderRolling:onUpdatePos), so a button let go during the turn never sends its
                -- release, and its state stayed behind as "held". The next press, often the same button under the
                -- name the turn gave it, then counted as both buttons: a full refresh instead of the turn (Asir,
                -- Dec 26: "sometimes I'll hold a next page button and orientation won't actually change ... And then
                -- I'll need to hold it again and it'll work"; his log of Dec 22 11:31:15 and Dec 26 08:18:41).
                if other_name ~= name and PAGE_DIR[other_name] and PAGE_DIR[other_name] ~= dir
                        and (not other.combo or (Core.home_pending and other.cs and not other.cs.pending))
                        and not other.fired and now - other.last <= STALE_MS then
                    st.swallowed = true
                    st.combo = true
                    other.combo = true
                    cancelTimer(other)
                    if other.swallowed then
                        other.discard = true -- its pending short press must not be replayed
                    elseif other.snap and other.repeats == 0 and getConf().undo_first_turn then
                        Core.undo(other.snap)
                    end
                    Core.startCombo(st, other)
                    return true
                end
            end
        end

        if dir and getConf().nav_keys then
            local w = topWidget()
            if w and w.name == "kinda_home" then
                -- Acts on release, so pressing the other page button still makes the combo.
                st.swallowed = true
                st.nav = dir
                return true
            elseif shelfStartMenu(w) then
                -- The hamburger menu is open: its pager arrows are out of reach in landscape.
                st.swallowed = true
                st.shelf, st.shelf_widget = dir, w
                return true
            elseif w and (w.name == "kinda_toolbar" or w.name == "kinda_aa_sheet") then
                -- Forward page turns while Kinda's reading toolbar or Aa sheet is up.
                st.swallowed = true
                st.kinda_overlay, st.kinda_dir = w, dir
                return true
            elseif w and w.onZoomIn and w.onZoomOut and w.key_events and w.key_events.ZoomIn then
                -- ImageViewer single-image mode: PgFwd zooms in, PgBack zooms out.
                st.swallowed = true
                st.img_viewer, st.img_dir = w, dir
                return true
            elseif w and w.name and w.name:match("^bookshelf") and w.name ~= "bookshelf" then
                -- Universal Bookshelf modal PgFwd/PgBack scrolling.
                st.swallowed = true
                st.bs_modal, st.bs_dir = w, dir
                return true
            elseif w and type(w.crossplay_page_key) == "function" then
                -- A window that takes the page buttons itself: Kinda's Before you go page at the end of a book,
                -- with CrossPlay's hook (crossplay_books.lua: forward marks the book finished, then closes it;
                -- back undoes the mark). On release, so both buttons together are still the full refresh.
                st.swallowed = true
                st.own_keys, st.own_dir = w, dir
                return true
            end
        end

        local ReaderUI = package.loaded["apps/reader/readerui"]
        local in_book = ReaderUI and topWidget() == ReaderUI.instance
        local skip_hold = dir and in_book and getConf().instant_page_turn
        -- A page hold that turns the screen also works over a shelf app (Core.turnableApp).
        local turns = dir and turnsScreen(getConf().actions[trigger]) or false
        local here = topIsMain() or (turns and Core.turnableApp() ~= nil)
        if hasAction(trigger) and here and usableHere(trigger) and not skip_hold then
            st.swallowed = true
            st.hold = true
            st.hold_home = hold_home
            st.trigger = trigger
            -- A hold belongs to the page it began on, and to a button that is still down (Asir, Dec 29: "I double
            -- pressed the home button from stats to go back to my book and the screen rotated?"; his log, 21:24:16:
            -- a page button brushed with Home, the book opens with input discarded for 0.7 s, then this ran and
            -- turned the book). So nothing runs once another window is on top. And when it runs late, KOReader was
            -- busy and a release may be waiting to be read: input gets a moment first, and the release ends it.
            local began_on = topWidget()
            local due
            local function wait(seconds)
                due = nowMs() + seconds * 1000
                UIManager:scheduleIn(seconds, st.timer)
            end
            st.timer = function()
                if topWidget() ~= began_on then
                    Core.dropHold(st, name, "another page is on top")
                    return
                end
                if nowMs() - due > Core.HOLD_LATE_MS then return wait(Core.HOLD_LATE_MS / 1000) end
                st.timer = nil
                st.fired = true
                st.rota_fired = currentRota() -- the turn a Rotate action makes renames the key on the Verta
                -- Holds that ran before this one are over, whether their release was seen or not (see the pair
                -- check above): gone, so a key renamed by this turn is not taken for one of them.
                for other_name, other in pairs(Core.down) do
                    if other ~= st and PAGE_DIR[other_name] and other.fired then Core.down[other_name] = nil end
                end
                if trigger ~= HOLD_TRIGGER[name] then
                    logger.info(string.format("ButtonShortcuts ROTATION hold of %s at %s: the %s button in portrait, %s",
                        name, tostring(st.rota_fired), PAGE_DIR[Core.portraitName(name, st.rota_fired)] == "fwd" and "right-hand"
                        or "left-hand", trigger))
                end
                if turns then
                    local button = Core.portraitName(name, st.rota_fired) -- before the turn renames it
                    Core.executeTurn(trigger)
                    Core.turn_run = { button = button, trigger = trigger, at = nowMs() }
                    st.turns = 1
                    Core.turnNotice(trigger, 1)
                else
                    Core.execute(trigger)
                end
            end
            wait(getConf().hold_time)
            return true
        end

        if combo_on and getConf().undo_first_turn and topIsMain() then
            st.snap = Core.snapshot()
        end
        return false

    elseif handler == "onKeyRepeat" then
        local st = Core.down[name] or Core.adoptTurnedHold(name)
        if not st then return false end
        st.last = now
        if st.swallowed or st.combo then
            if st.turns == 1 and not st.combo then pcall(Core.secondTurn, st, name, now) end
            return true
        end
        st.repeats = st.repeats + 1
        return false

    elseif handler == "onKeyRelease" then
        local st = Core.down[name] or Core.adoptTurnedHold(name)
        Core.down[name] = nil
        if not st then return false end
        if PAGE_DIR[name] and not st.fired then Core.turn_run = nil end -- a page turned: the turning is over
        cancelTimer(st)
        if st.cs then Core.comboReleased(st.cs)
        elseif PAGE_DIR[name] then Core.pair_last_ms = nil end
        if st.swallowed then
            if st.nav and not st.discard and not st.combo then
                local dir = st.nav
                UIManager:nextTick(function() Core.homePage(dir) end)
            elseif st.shelf and not st.discard and not st.combo then
                local dir, w = st.shelf, st.shelf_widget
                UIManager:nextTick(function() Core.shelfMenuPage(w, dir) end)
            elseif st.kinda_overlay and not st.discard and not st.combo then
                local dir = st.kinda_dir
                UIManager:nextTick(function()
                    local ReaderUI = package.loaded["apps/reader/readerui"]
                    local rui = ReaderUI and ReaderUI.instance
                    if rui then rui:handleEvent(Event:new("GotoViewRel", dir == "fwd" and 1 or -1)) end
                end)
            elseif st.img_viewer and not st.discard and not st.combo then
                local v, dir = st.img_viewer, st.img_dir
                UIManager:nextTick(function()
                    if dir == "fwd" then v:onZoomIn(0.25) else v:onZoomOut(0.25) end
                end)
            elseif st.bs_modal and not st.discard and not st.combo then
                local m, dir = st.bs_modal, st.bs_dir
                UIManager:nextTick(function()
                    if dir == "fwd" then
                        if m.onGotoNextPage then m:onGotoNextPage()
                        elseif m.onNextPage then m:onNextPage() end
                    else
                        if m.onGotoPrevPage then m:onGotoPrevPage()
                        elseif m.onPrevPage then m:onPrevPage() end
                    end
                end)
            elseif st.own_keys and not st.discard and not st.combo then
                local w, dir = st.own_keys, st.own_dir
                UIManager:nextTick(function()
                    if topWidget() ~= w then return end -- it closed while the button was down
                    local okk, err = pcall(w.crossplay_page_key, w, dir)
                    if not okk then logger.warn("ButtonShortcuts NAV page button over " .. tostring(w.name) .. " failed:", err) end
                end)
            elseif st.hold and not st.fired and not st.discard then
                if st.hold_home and getConf().nav_keys then
                    if not Core.navHome("onKeyPress", st.key) then
                        local orig = Core.orig_sendEvent
                        orig(UIManager, Event:new("KeyPress", st.key))
                        orig(UIManager, event)
                    else
                        Core.navHome("onKeyRelease", event)
                    end
                else
                    -- Short press: do what stock KOReader would have done, now.
                    local orig = Core.orig_sendEvent
                    orig(UIManager, Event:new("KeyPress", st.key))
                    orig(UIManager, event)
                end
            end
            return true
        end
        return false
    end
    return false
end

----------------------------------------------------------------------------------------------------
-- Page buttons follow the screen on the Verta
----------------------------------------------------------------------------------------------------
-- The Verta's buttons sit on the bottom edge: Home, Back, Forward, Menu, left to right (Verta manual,
-- firmware 6.12.1004, "Appearance"). KOReader's rotation table assumes Kindle-style buttons on the side
-- edge with Back above Forward (device/input.lua rotation_map). For the upper-button rule below, that
-- table is already right on the Verta:
--   turned clockwise (1):         the row is on the left edge, Back above Forward  -> swap (stock swaps)
--   turned counter-clockwise (3): the row is on the right edge, Forward above Back -> no swap (stock does not)
--   upside down (2):              the row is on the top edge, Forward on the left   -> swap
-- So the row is kept here explicitly rather than left to KOReader: it is the one place that says which
-- button is the upper one at each rotation, and a change to KOReader's stock table then cannot quietly
-- flip the Verta. Asir changed the rule on Dec 13 ("the button that's higher up should be next page, that
-- one feels more comfortable to press in both orientations"); before that the lower button turned forward,
-- which this table inverted.
Core.VERTA_PAGE_SWAP = { [0] = false, [1] = true, [2] = true, [3] = false }

-- The Libra Colour's two buttons sit one above the other on the side edge, on the right when KOReader's screen is upright
-- (0). KOReader calls the top one Back there and keeps the lower one forward however it is turned; the same upper-or-right
-- rule as the Verta (Asir, Dec 30: "the buttons don't work the same way they do in the verta") is then:
--   upright (0):                  the row is on the right edge, Back above Forward -> swap
--   turned clockwise (1):         the row is on the bottom edge, Back at the right -> swap (stock swaps)
--   upside down (2):              the row is on the left edge, Forward above Back  -> no swap (stock swaps)
--   turned counter-clockwise (3): the row is on the top edge, Forward at the right -> no swap (stock does not)
-- The holds go by the button's name before this table (Core.portraitName): the upper one, held with the buttons on the
-- left as he does, still turns the screen right.
Core.LIBRA_PAGE_SWAP = { [0] = true, [1] = true, [2] = false, [3] = false }

function Core.fixPageRotation(Device)
    if Core.page_rotation_fixed then return false end
    if not Device or Device.inkview_translates_buttons then return false end
    local swaps = hasCap("page_button_rotation_fix", Device) and Core.VERTA_PAGE_SWAP
        or hasCap("upper_page_button", Device) and Core.LIBRA_PAGE_SWAP
    if not swaps then return false end
    local map = Device.input and Device.input.rotation_map
    if type(map) ~= "table" then return false end
    for rota, swap in pairs(swaps) do
        local t = {}
        for k, v in pairs(map[rota] or {}) do t[k] = v end   -- a copy: leave the arrow keys as they are
        for _i, side in ipairs({ "L", "R" }) do
            t[side .. "PgBack"] = swap and (side .. "PgFwd") or nil
            t[side .. "PgFwd"] = swap and (side .. "PgBack") or nil
        end
        map[rota] = t
    end
    Core.page_rotation_fixed = true
    logger.info("ButtonShortcuts ROTATION page buttons follow the screen (upper or right button turns forward)")
    return true
end

-- The first page-button press after each rotation goes to the log, so normal reading shows the table at work.
local PAGE_KEYS = { LPgBack = true, LPgFwd = true, RPgBack = true, RPgFwd = true }
function Core.notePageKey(name)
    if not (Core.page_rotation_fixed and PAGE_KEYS[name]) then return end
    local ok, rota = pcall(function() return require("device").screen:getRotationMode() end)
    if not ok or rota == Core.page_logged_rota then return end
    Core.page_logged_rota = rota
    local where = ({ [0] = "portrait", [1] = "landscape, turned clockwise", [2] = "upside down",
        [3] = "landscape, turned counter-clockwise" })[rota] or tostring(rota)
    logger.info(string.format("ButtonShortcuts ROTATION first page press at rotation %s (%s): %s", tostring(rota), where, name))
end

----------------------------------------------------------------------------------------------------
-- Auto-rotate after sleep on the Verta
----------------------------------------------------------------------------------------------------
-- InkView reports a turn only when the G-sensor differs from the orientation it has stored, and PocketBook's
-- own sleep screen resets that stored orientation. After a wake, KOReader's screen and InkView can disagree:
-- turning the reader then does nothing (auto-rotate looks off) or the screen flips on its own, until KOReader
-- restarts (koreader#11033, PocketBook Era). KOReader re-syncs at wake on the Era models only
-- (needs_orientation_sync_after_resume, pocketbook/powerd.lua). The same sync runs here for the Verta, guarded:
-- GetGSensorOrientation is declared in KOReader's InkView header but not confirmed in the Verta's firmware, so
-- a failure only writes a log line.
local ROTA_NAME = { [0] = "portrait", [1] = "landscape, turned clockwise", [2] = "upside down",
    [3] = "landscape, turned counter-clockwise" }
Core.ROTA_NAME = ROTA_NAME

local function sinceSleepWake()
    local now, parts = monoMs(), {}
    if Core.last_sleep_ms then parts[#parts + 1] = string.format("%.1f s after a sleep press", (now - Core.last_sleep_ms) / 1000) end
    if Core.last_wake_ms then parts[#parts + 1] = string.format("%.1f s after a wake", (now - Core.last_wake_ms) / 1000) end
    return #parts > 0 and (" (" .. table.concat(parts, ", ") .. ")") or ""
end

--- Sets KOReader's rotation from the G-sensor's reading, as a turn of the reader would. Returns what it did.
function Core.syncOrientation(Device, inkview, why)
    if not (Device and hasCap("gsensor_sync", Device)) then return "not a Verta" end
    if Device.needs_orientation_sync_after_resume then return "KOReader does it" end
    if not (Device.hasGSensor and Device:hasGSensor()) then return "no G-sensor" end
    if G_reader_settings:isTrue("input_ignore_gsensor") then return "auto-rotate is off" end
    if not getConf().wake_rotation_sync then return "switched off" end
    -- KOReader holds input for a moment after a wake or a rotation, and the G-sensor handler is a no-op while
    -- it does. Syncing then would update InkView but not the screen (the very mismatch this fixes): wait.
    if Device.input._gyro_ev_handler then return "input held" end
    local ok, o = pcall(function() return tonumber(inkview.GetGSensorOrientation()) end)
    if not ok or not o or o < 0 or o > 3 then
        logger.info("ButtonShortcuts ROTATION " .. tostring(why) .. ": no G-sensor reading (" .. tostring(o) .. ")")
        return "no reading"
    end
    pcall(inkview.iv_update_orientation, o)
    local before = Device.screen:getRotationMode()
    local gyro = Device.input.input.translateInkViewOrientation(o)
    local ev = Device.input:handleGyroEv({ value = gyro })
    if ev then UIManager:sendEvent(ev) end
    local after = Device.screen:getRotationMode()
    logger.info(string.format("ButtonShortcuts ROTATION %s: G-sensor %d, screen %s -> %s", tostring(why), o,
        tostring(before), after == before and "unchanged" or (tostring(after) .. " (" .. (ROTA_NAME[after] or "?") .. ")")))
    return after == before and "unchanged" or "rotated"
end

--- Every rotation the G-sensor causes goes to the log, with how long after a sleep press or a wake it came.
function Core.watchSensor(Device)
    if Core.sensor_watched or not (Device and hasCap("gsensor_log", Device)) then return false end
    local input = Device.input
    if not (input and input.handleMiscGyroEv) then return false end
    local orig = input.handleMiscGyroEv
    local function watched(this, ev)
        local NW = nativeWifi()
        if NW and NW.gyro() then
            logger.info("ButtonShortcuts ROTATION sensor: held back, the firmware's Wi-Fi menu is closing (read again after it)")
            return nil
        end
        local before = Device.screen:getRotationMode()
        local res = orig(this, ev)
        local target = res and res.args and res.args[1]
        if target == nil and Device.screen:getRotationMode() ~= before then target = Device.screen:getRotationMode() end
        if target ~= nil and target ~= before then
            logger.info(string.format("ButtonShortcuts ROTATION sensor: %s -> %s (%s)%s", tostring(before), tostring(target),
                ROTA_NAME[target] or "?", sinceSleepWake()))
        end
        return res
    end
    local active = input.handleGyroEv == orig
    input.handleMiscGyroEv = watched
    if active then input.handleGyroEv = watched end
    Core.sensor_watched = true
    return true
end

-- The first press of each key name after KOReader starts or wakes goes to the log (up to 8 names), so a
-- button that stops turning pages shows what it sends instead.
Core.wake_keys, Core.wake_key_count = {}, 0
function Core.noteWakeKey(name)
    if Core.wake_keys[name] or Core.wake_key_count >= 8 then return end
    Core.wake_keys[name] = true
    Core.wake_key_count = Core.wake_key_count + 1
    local ok, rota = pcall(function() return require("device").screen:getRotationMode() end)
    logger.info(string.format("ButtonShortcuts KEY first %s press since start or wake, rotation %s%s", tostring(name),
        ok and tostring(rota) or "?", sinceSleepWake()))
end

--- The input stages (registered with CrossPlay's router, or called in this order by the local wrapper below).
--- Stage 1: the in-KOReader lock. Fails closed: when its code raises while the lock is engaged, the event is eaten.
function Core.stageLock(event, handler)
    local lock = Core.verta_lock
    if not lock then return false end
    -- A touch the touch stage is about to drop is not activity: it must not reset the idle lock, or a reader
    -- being touched in a pocket would never lock again.
    if not lock.locked and Core.touchBlocked(event, handler) then return false end
    local ok, consumed = pcall(lock.consume, lock, handler, event)
    if ok then return consumed and true or false end
    if not Core.lock_error_logged then
        Core.lock_error_logged = true
        logger.err("buttonshortcuts: lock error (event " .. (lock.locked and "eaten" or "passed on") .. ")", consumed)
    end
    return lock.locked and true or false
end

--- Observer: the sleep trace notes the first events after a sleep request.
function Core.stageTrace(event, _handler)
    if Core.trace and not Core.trace.done then pcall(Core.traceEvent, event) end
end

--- Stage 2: the power key as sleep.
function Core.stagePower(event, handler)
    if handler == "onCrossPlayToggleTouch" then
        -- Taken here like the Sleep action: it must work with any window on top.
        local ok, err = pcall(Core.toggleTouch)
        if not ok then logger.err("buttonshortcuts: toggle touch error", err) end
        return true
    end
    if handler == "onCrossPlayHome" then
        local ok, err = pcall(Core.pressHome)
        if not ok then logger.err("buttonshortcuts: home error", err) end
        return true
    end
    if handler == "onCrossPlayRotate" then
        local ok, err = pcall(Core.rotate, event and event.args and event.args[1])
        if not ok then logger.err("buttonshortcuts: rotate error", err) end
        return true
    end
    if handler == "onRequestSuspend" and Core.sleep_action then
        local ok, err = pcall(Core.onSleepAction)
        if not ok then logger.err("buttonshortcuts: sleep action error", err) end
        return true
    end
    return false
end

--- Stage 5: button shortcuts.
function Core.stageKeys(event, handler)
    if handler == "onKeyPress" or handler == "onKeyRepeat" or handler == "onKeyRelease" then
        local ok, consumed = pcall(Core.onKey, handler, event)
        if not ok then
            logger.err("buttonshortcuts: key handler error", consumed)
        elseif consumed then
            return true
        end
    end
    return false
end

function Core.install()
    if Core.installed then return end
    Core.installed = true
    Dispatcher:init()
    -- Offered wherever the other actions are; on a reader without the switch it says so and does nothing.
    Dispatcher:registerAction("crossplay_toggle_touch", { category = "none", event = "CrossPlayToggleTouch",
        title = _("Toggle touch screen"), general = true })
    Dispatcher:registerAction("crossplay_home", { category = "none", event = "CrossPlayHome",
        title = _("Home button"), general = true })
    -- Rotate the book or the library (KOReader's own rotation actions do nothing on the library screen).
    Dispatcher:registerAction("crossplay_rotate_left", { category = "none", event = "CrossPlayRotate", arg = -1,
        title = _("Rotate left (book or library)"), general = true })
    Dispatcher:registerAction("crossplay_rotate_right", { category = "none", event = "CrossPlayRotate", arg = 1,
        title = _("Rotate right (book or library)"), general = true })
    -- When the firmware's Wi-Fi menu has closed (crossplay_nativewifi.lua), read the G-sensor again: the sensor
    -- turns held back meanwhile come out as a real turn of the reader only if the reader really was turned.
    local NW = nativeWifi()
    if NW then
        NW.sync = function()
            local okd, Device = pcall(require, "device")
            local oki, inkview = pcall(require, "ffi/inkview")
            if not (okd and oki) then return end
            local tries = 0
            local function attempt()
                tries = tries + 1
                local ok, res = pcall(Core.syncOrientation, Device, inkview, "Wi-Fi menu")
                if not ok then logger.warn("ButtonShortcuts ROTATION Wi-Fi menu sync failed:", res) end
                if ok and res == "input held" and tries < 10 then UIManager:scheduleIn(0.5, attempt) end
            end
            attempt()
        end
    end
    local okr, Input = pcall(require, "crossplay_input")
    if okr and type(Input) == "table" and type(Input.register) == "function" then
        -- CrossPlay's router owns the one wrapper on UIManager.sendEvent and fixes the order of all the input
        -- stages (lock, power, window, corners, keys), whatever the load order of the plugins.
        Input.register("lock", Core.stageLock)
        Input.observe("trace", Core.stageTrace)
        Input.register("power", Core.stagePower)
        Input.register("touch", Core.stageTouch)
        require("home_swipe") -- while this folder is on the search path
        pcall(require, "turn_timing")
        Input.register("home", Core.stageHome)
        Input.register("keys", Core.stageKeys)
        -- The short press replay below goes around every stage, to what UIManager.sendEvent was before.
        Core.orig_sendEvent = function(...) return Input.original(...) end
        logger.info("ButtonShortcuts INPUT stages registered with the CrossPlay router: lock, trace, power, touch, home, keys")
        return
    end
    -- CrossPlay is not there: one wrapper of our own, the stages in the same order.
    local orig = UIManager.sendEvent
    Core.orig_sendEvent = orig
    UIManager.sendEvent = function(self, event)
        local handler = event and event.handler
        if Core.stageLock(event, handler) then return end
        Core.stageTrace(event, handler)
        if Core.stagePower(event, handler) then return end
        if Core.stageTouch(event, handler) then return end
        if Core.stageKeys(event, handler) then return end
        return orig(self, event)
    end
end

function Core.reset()
    Core.pair_last_ms = nil
    Core.page_logged_rota = nil
    for _name, st in pairs(Core.down) do cancelTimer(st) end
    Core.down = {}
    Core.menu_down_at = nil
    Core.menu_guarded = false
    Core.home_nav = nil
    Core.finger_at = nil
    Core.dropPendingHome()
    Core.home_last_ms = nil
end

----------------------------------------------------------------------------------------------------
-- Plugin (menu)
----------------------------------------------------------------------------------------------------

local ButtonShortcuts = WidgetContainer:extend{
    name = "buttonshortcuts",
    is_doc_only = false,
    Core = Core, -- exposed for tests
}
Core.getConf = getConf -- for tests

local TRIGGERS = {
    { "hold_home", _("Hold Home") },
    { "hold_menu", _("Hold Menu") },
    { "hold_page_back", _("Hold Page back") },
    { "hold_page_fwd", _("Hold Page forward") },
    { "combo", _("Both page buttons") },
    { "hold_combo", _("Hold both page buttons") },
}

function ButtonShortcuts:init()
    Core.install()
    self.conf = getConf()
    pcall(Core.fixPageRotation, require("device"))
    pcall(Core.watchSensor, require("device"))
    local ok, err = pcall(Core.installSleepAction, require("device"))
    if not ok then logger.err("ButtonShortcuts sleep setup failed:", err) end
    -- Where KOReader draws the sleep screen, the Wallpapers pictures are drawn as on the Verta: see-through over
    -- the page, the screen not turned (wallpaper_sleep.lua).
    local okw, errw = pcall(function()
        if not hasCap("direct_boot_lock", require("device")) then require("wallpaper_sleep").install() end
    end)
    if not okw then logger.err("ButtonShortcuts wallpaper sleep screen setup failed:", errw) end
    local okt, errt = pcall(function()
        local Device = require("device")
        Core.applyTouchDefault(Device)
        Core.installTouchToggle(Device)
    end)
    if not okt then logger.err("ButtonShortcuts touch setup failed:", errt) end
    self.ui.menu:registerToMainMenu(self)
end

function ButtonShortcuts:onSuspend()
    pcall(Core.traceLocked)
    -- KOReader going to the background (the firmware's own screens) needs touch; our own lock keeps it off.
    local lock = Core.verta_lock
    if not (lock and lock.locked) then pcall(Core.touchRestore, "suspend") end
    -- The firmware's Wi-Fi menu opening arrives as a sleep; its closing is not a wake (onResume), so the wait stays.
    local NW = nativeWifi()
    if not (NW and NW.active()) then pcall(Core.wakeHoldSleep) end
end

function ButtonShortcuts:onResume()
    Core.onResumed()
    -- Closing the firmware's Wi-Fi menu arrives as a wake: CrossPlay reads the G-sensor once the menu is over.
    local NW = nativeWifi()
    if NW and NW.active() then return end
    pcall(Core.wakeHoldStart)
    -- One sync per wake (each open view gets the Resume event).
    if not Core.sync_scheduled then
        Core.sync_scheduled = true
        local tries = 0
        local function attempt()
            tries = tries + 1
            local okd, Device = pcall(require, "device")
            local oki, inkview = pcall(require, "ffi/inkview")
            if not (okd and oki) then Core.sync_scheduled = false return end
            local ok, res = pcall(Core.syncOrientation, Device, inkview, "wake")
            if not ok then logger.warn("ButtonShortcuts ROTATION wake sync failed:", res) end
            if ok and res == "input held" and tries < 10 then
                UIManager:scheduleIn(0.5, attempt)
            else
                if ok and res == "input held" then logger.info("ButtonShortcuts ROTATION wake: input still held after 5 s, not synced") end
                Core.sync_scheduled = false
            end
        end
        UIManager:scheduleIn(0.5, attempt)
    end
end

function ButtonShortcuts:onFlushSettings()
    if self.updated then
        G_reader_settings:saveSetting(SETTING, self.conf)
        self.updated = nil
    end
end

function ButtonShortcuts:addToMainMenu(menu_items)
    menu_items.buttonshortcuts = {
        text = _("Button shortcuts"),
        sorting_hint = "tools",
        sub_item_table = self:genMenu(),
    }
end

function ButtonShortcuts:genMenu()
    local items = {}
    for _i, trig in ipairs(TRIGGERS) do
        local id, title = trig[1], trig[2]
        if id == "hold_combo" and Core.touchAvailable() and not Core.pairIsHome() then title = _("Press both page buttons twice") end
        table.insert(items, {
            text_func = function()
                return T(_("%1: %2"), title, Dispatcher:menuTextFunc(self.conf.actions[id] or {}))
            end,
            help_text = (id == "hold_page_fwd" or id == "hold_page_back") and _("Forward and back are the buttons as they are in portrait: forward is the right-hand one. When a hold turns the screen, it stays with that button in every orientation, so holding the same button again keeps turning the same way, round all four orientations. Keep the button down about a second and a half after the screen has turned and it turns once more (a half turn in one hold). It turns in a book, in the library and in the shelf's apps and games. Other hold actions follow the page direction, like page turns.") or nil,
            sub_item_table_func = function()
                local sub = {}
                Dispatcher:addSubMenu(self, sub, self.conf.actions, id)
                return sub
            end,
        })
    end
    items[#items].separator = true

    table.insert(items, {
        text_func = function()
            return T(_("Hold time: %1 s"), string.format("%.1f", self.conf.hold_time))
        end,
        keep_menu_open = true,
        callback = function(touchmenu_instance)
            UIManager:show(SpinWidget:new{
                title_text = _("Hold time"),
                info_text = _("How long to hold Home, Menu or a page button before the hold action runs."),
                value = self.conf.hold_time,
                value_min = 0.3,
                value_max = 1.5,
                value_step = 0.1,
                value_hold_step = 0.5,
                precision = "%.1f",
                default_value = DEFAULT_HOLD_TIME,
                ok_text = _("Set"),
                callback = function(spin)
                    self.conf.hold_time = tonumber(string.format("%.1f", spin.value))
                    self.updated = true
                    if touchmenu_instance then touchmenu_instance:updateItems() end
                end,
            })
        end,
    })
    table.insert(items, {
        text = _("Undo first page turn on combo"),
        help_text = _("When you press both page buttons, the first button has already turned a page. With this on, that page turn is undone before the action runs."),
        checked_func = function() return self.conf.undo_first_turn end,
        callback = function()
            self.conf.undo_first_turn = not self.conf.undo_first_turn
            self.updated = true
        end,
    })
    table.insert(items, {
        text = _("Home and page buttons navigate"),
        help_text = _("Home closes the menu, dialog or toolbar on top one step at a time (it acts as Back); with nothing on top it does what KOReader does: from a book it goes to the home screen. On Kinda's Home screen the forward button opens the book you are reading and the back button opens the Library. With Bookshelf as the home screen, Home goes to its top shelf. Double press Home, on the home screen or in an app, to open the book you were reading last.\n\nOn PocketBook, Home reaches KOReader only after its single press is set to None in Settings > Personalize > Key mapping."),
        checked_func = function() return self.conf.nav_keys end,
        callback = function()
            self.conf.nav_keys = not self.conf.nav_keys
            Core.reset()
            self.updated = true
        end,
    })
    table.insert(items, {
        text = _("Swipe up from the bottom edge: Home"),
        help_text = _("A swipe up that begins at the very bottom of the screen does what a Home button does: it closes the menu or dialog on top, or leaves the book or app for the home screen. Twice opens the last book. Not in the left and right eighth, where swipes change the light, and not over the keyboard or a picture. In a book, a swipe up that begins a little higher opens the page browser."),
        checked_func = function() return Core.homeSwipeOn() end,
        callback = function()
            self.conf.home_swipe = not Core.homeSwipeOn()
            self.updated = true
        end,
    })
    table.insert(items, {
        text = _("Instant page turns (on key press)"),
        help_text = _("Turn pages immediately when a page button is pressed instead of waiting for release (disables hold actions on page buttons while reading)."),
        checked_func = function() return self.conf.instant_page_turn end,
        callback = function()
            self.conf.instant_page_turn = not self.conf.instant_page_turn
            self.updated = true
        end,
    })
    table.insert(items, {
        text = _("Power button sleeps"),
        help_text = _("On the PocketBook Verta the power button reaches KOReader as the Menu key, so a short press opened KOReader's menu. With this on, a short press puts the reader to sleep, as on PocketBook's own screens; open the menu by tapping the top of the screen. Holding the button still brings up PocketBook's power-off screen. On readers with a separate Menu button, that button sleeps too while this is on."),
        checked_func = function() return self.conf.power_sleeps end,
        callback = function()
            self.conf.power_sleeps = not self.conf.power_sleeps
            Core.reset()
            self.updated = true
        end,
    })
    if Core.touchAvailable() then
        table.insert(items, {
            text = _("Touch waits for a page button after a wake"),
            help_text = _("For a reader that wakes in a pocket or a bag. After a wake the screen ignores touches until you press a page button or Home. That press does what it always does, so waking and turning a page costs nothing; only a touch as the first thing after a wake needs a button first, and a tap says so. Touches that are ignored do not keep the reader awake: it locks again by itself. Coming back from one of PocketBook's own screens counts as a wake too."),
            checked_func = function() return self.conf.wake_touch_hold == true end,
            callback = function()
                self.conf.wake_touch_hold = not self.conf.wake_touch_hold
                if not self.conf.wake_touch_hold then Core.wake_hold, Core.wake_tail = nil, nil end
                logger.info("ButtonShortcuts TOUCH wake guard: switched " .. (self.conf.wake_touch_hold and "on" or "off"))
                self.updated = true
            end,
        })
    end
    local okd, Device = pcall(require, "device")
    if okd and hasCap("gsensor_sync", Device) then
        table.insert(items, {
            text = _("Fix rotation after wake"),
            help_text = _("PocketBook's sleep screen resets the firmware's idea of which way up the reader is, so after a wake turning the reader may not rotate the screen, or the screen may flip by itself. With this on, each wake reads the G-sensor and sets the screen to match, as KOReader does on the PocketBook Era. Has no effect when auto-rotate (the accelerometer) is off."),
            checked_func = function() return self.conf.wake_rotation_sync end,
            callback = function()
                self.conf.wake_rotation_sync = not self.conf.wake_rotation_sync
                self.updated = true
            end,
        })
    end
    table.insert(items, {
        text = _("Key tester"),
        help_text = _("Shows which key names your buttons send, and how long they were held."),
        callback = function()
            self:showKeyTester()
        end,
    })
    return items
end

function ButtonShortcuts:showKeyTester()
    local KeyTester = require("buttonshortcuts_keytester")
    Core.reset()
    Core.tester_open = true
    local tester = KeyTester:new{
        on_close = function()
            Core.tester_open = false
            Core.reset()
        end,
    }
    UIManager:show(tester)
    return tester
end

return ButtonShortcuts
