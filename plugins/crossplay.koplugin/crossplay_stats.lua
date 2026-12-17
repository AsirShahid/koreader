--[[--
One Reading Stats screen.

Reading statistics used to open as a different screen depending on where they were asked for (Asir, Dec 16:
"it's like there's several different screens that I can get to based on where I am checking my reading stats
from"):

    KOReader's Statistics plugin   five screens of its own (Current book, Reading progress, Time range, Calendar
                                   view, Today's timeline), from Tools > Reading statistics, from Kinda's
                                   Settings > Tools, and as five actions for a gesture or a button
    Kinda                          "Reading stats" in its Settings list and its library menu: a sixth screen
    Bookshelf                      the streak in its start menu and its "Reading calendar" row run two of
                                   KOReader's actions
    Apps > Reading Stats           a seventh, the X4's week chart

Now there is one: Reading Stats (the shelf plugin's shelf/items/readingstats, four tabs), and every one of those
ways in opens it on the tab that matches what was asked for:

    Reading progress, Kinda's Reading stats    Overview
    Current book                               that book, inside Books
    Calendar view, Bookshelf's calendar        Calendar
    Today's timeline                           today, inside the Calendar
    Time range                                 Totals

How, without touching KOReader's plugin or Kinda's files (both update themselves):

  * KOReader's five show-functions are replaced on the Statistics plugin's class (found from the instance the
    reader or the library carries), so the menu rows, the Dispatcher actions and anything that calls them land
    here. The sleep screen's use of Reading progress (it asks for the widget) is left alone.
  * Its menu (Tools > Reading statistics) gets "Reading Stats" as its first row, and its five rows move into
    "KOReader's own screens", where each still opens KOReader's own.
  * Kinda's reading_stats.show is wrapped (crossplay_hooks.lua: kinda.reading_stats).

Tools > Reading statistics > KOReader's own screens > "Everything opens Reading Stats" turns the sending off:
the actions, Kinda's row and Bookshelf's taps then open what they opened before. Reading Stats itself stays in
the menu and in Apps. When Reading Stats cannot open (the shelf plugin is off), the original screen opens.
]]

local logger = require("logger")
local _ = require("gettext")
local Hooks = require("crossplay_hooks")

local Stats = {
    -- KOReader's statistics screens and the tab of Reading Stats that stands in for each.
    ROUTES = {
        onShowReaderProgress = "overview",
        onShowBookStats = "book",
        onShowCalendarView = "calendar",
        onShowCalendarDayView = "day",
        onShowTimeRange = "totals",
    },
    orig = {},        -- name -> KOReader's own function
    passthrough = 0,  -- above 0 while one of KOReader's own screens was asked for by name
    cp = nil,         -- the CrossPlay plugin instance of the UI in front (its settings hold the switch)
    opened = 0,       -- how many times a way in was sent to Reading Stats this start (About, tests)
}

--- Whether the other ways in are sent to Reading Stats (the default).
function Stats.on()
    local s = Stats.cp and Stats.cp.settings
    if type(s) ~= "table" then s = G_reader_settings and G_reader_settings:readSetting("crossplay") end
    return not (type(s) == "table" and s.one_stats == false)
end

function Stats.set(on)
    local cp = Stats.cp
    if not cp then return false end
    cp.settings.one_stats = on and true or false
    cp:save()
    logger.info("CrossPlay STATS screen: sending every way in to Reading Stats " .. (on and "on" or "off"))
    return true
end

--- KOReader wraps a plugin's on... functions in a callable table (pluginloader.lua HandlerSandbox), so a handler
--- is a function or a table that can be called.
local function callable(v)
    if type(v) == "function" then return true end
    local mt = type(v) == "table" and getmetatable(v)
    return mt and type(mt.__call) == "function" or false
end

local function currentUI()
    local ok_r, ReaderUI = pcall(require, "apps/reader/readerui")
    if ok_r and ReaderUI and ReaderUI.instance then return ReaderUI.instance end
    local ok_f, FileManager = pcall(require, "apps/filemanager/filemanager")
    return ok_f and FileManager and FileManager.instance or nil
end

--- Opens Reading Stats on `tab` over `ui` (the UI in front when nil). False when it cannot (the caller then
--- shows what it showed before).
function Stats.open(ui, tab, from)
    ui = ui or currentUI()
    local shelf = ui and ui.shelf
    if not (shelf and type(shelf.openReadingStats) == "function") then return false end
    local ok, err = pcall(shelf.openReadingStats, shelf, { tab = tab })
    if not ok then
        logger.warn("CrossPlay STATS screen: Reading Stats could not open on " .. tostring(tab) .. ":", err)
        return false
    end
    Stats.opened = Stats.opened + 1
    logger.info("CrossPlay STATS screen: " .. tostring(from or "?") .. " -> Reading Stats (" .. tostring(tab) .. ")")
    return true
end

--- KOReader's own screen `name` (a key of ROUTES), whatever the switch says. For the rows of "KOReader's own
--- screens" and the same list in Reading Stats' menu.
function Stats.callOriginal(st, name, ...)
    local fn = Stats.orig[name] or (st and st[name])
    if not callable(fn) then return nil end
    Stats.passthrough = Stats.passthrough + 1
    local ok, res = pcall(fn, st, ...)
    Stats.passthrough = Stats.passthrough - 1
    if not ok then error(res, 0) end
    return res
end

--- The menu KOReader's Statistics plugin made, with Reading Stats first and its own five rows one level down.
--- Left as it is when fewer than three of the five rows are found (KOReader's menu changed).
function Stats.rewriteMenu(st, menu_items)
    local m = menu_items and menu_items.statistics
    local rows = m and m.sub_item_table
    if type(rows) ~= "table" or m.crossplay_one_stats then return false end
    local OWN = { [_("Current book")] = true, [_("Reading progress")] = true, [_("Time range")] = true,
                  [_("Calendar view")] = true, [_("Today's timeline")] = true }
    local keep, own = {}, {}
    for _i, row in ipairs(rows) do
        if type(row) == "table" and type(row.text) == "string" and OWN[row.text] and type(row.callback) == "function" then
            own[#own + 1] = row
        else
            keep[#keep + 1] = row
        end
    end
    if #own < 3 then
        logger.warn("CrossPlay STATS screen: KOReader's statistics menu has " .. #own .. " of its 5 screens; menu left as it is")
        return false
    end
    for _i, row in ipairs(own) do
        local cb = row.callback
        row.callback = function(...)
            Stats.passthrough = Stats.passthrough + 1
            local ok, err = pcall(cb, ...)
            Stats.passthrough = Stats.passthrough - 1
            if not ok then logger.warn("CrossPlay STATS screen: KOReader's own screen failed:", err) end
        end
    end
    local own_rows = {
        {
            text = _("Everything opens Reading Stats"),
            help_text = _("On: KOReader's statistics actions (for a gesture or a button), Kinda's Reading stats row and Bookshelf's streak and calendar all open the one Reading Stats screen, on the tab that matches. Off: each opens its own screen, as before. The rows below always open KOReader's own."),
            checked_func = function() return Stats.on() end,
            callback = function() Stats.set(not Stats.on()) end,
            separator = true,
        },
    }
    for _i, row in ipairs(own) do own_rows[#own_rows + 1] = row end
    local new = {
        {
            text = _("Reading Stats"),
            help_text = _("One screen for all of it: today, this week and your streak, the book you are reading and the time left in it, a calendar, every book, and totals. Also under Apps, and as the action \"Reading Stats\" for a gesture or a button."),
            callback = function() Stats.open(st and st.ui, "overview", "statistics menu") end,
            separator = true,
        },
    }
    for _i, row in ipairs(keep) do new[#new + 1] = row end
    if #keep > 0 then keep[#keep].separator = true end
    new[#new + 1] = {
        text = _("KOReader's own screens"),
        help_text = _("The five screens KOReader's Statistics plugin draws itself. Reading Stats shows the same numbers in one place; these stay here for when you want one of them."),
        sub_item_table = own_rows,
    }
    m.sub_item_table = new
    m.crossplay_one_stats = true
    return true
end

--- Replaces KOReader's five show-functions and its menu builder on the Statistics plugin's class, once. `ui` is
--- the reader or the library (it carries the plugin instance). Returns true, or false and why.
function Stats.installStatistics(ui)
    local inst = ui and ui.statistics
    if not inst then return false, "KOReader's Statistics plugin is not loaded" end
    local class = getmetatable(inst)
    if type(class) ~= "table" then return false, "the Statistics plugin has no class" end
    if rawget(class, "crossplay_one_stats") then return true end
    local hooked, missing = 0, {}
    for name, tab in pairs(Stats.ROUTES) do
        local orig = class[name]
        if callable(orig) then
            Stats.orig[name] = orig
            class[name] = function(self, ...)
                -- The sleep screen asks Reading progress for its widget: KOReader's own, always.
                local wants_widget = name == "onShowReaderProgress" and select(1, ...)
                if Stats.passthrough > 0 or wants_widget or not Stats.on() then return orig(self, ...) end
                if Stats.open(self.ui, tab, name) then return true end
                return orig(self, ...)
            end
            hooked = hooked + 1
        else
            missing[#missing + 1] = name
        end
    end
    local add = class.addToMainMenu
    if callable(add) then
        class.addToMainMenu = function(self, menu_items)
            add(self, menu_items)
            local ok, err = pcall(Stats.rewriteMenu, self, menu_items)
            if not ok then logger.warn("CrossPlay STATS screen: could not rearrange the statistics menu:", err) end
        end
    else
        missing[#missing + 1] = "addToMainMenu"
    end
    class.crossplay_one_stats = true
    table.sort(missing)
    logger.info("CrossPlay STATS screen: " .. hooked .. " of KOReader's 5 statistics screens lead to Reading Stats"
        .. (#missing > 0 and ("; not found: " .. table.concat(missing, ", ")) or ""))
    return true
end

--- Wraps Kinda's Reading stats (its Settings row and library menu call reading_stats.show at the tap).
function Stats.installKinda()
    local RS = Hooks.target("kinda.reading_stats")
    if not RS then return false end
    if RS.crossplay_wrapped then Hooks.confirm("kinda.reading_stats") return true end
    RS.crossplay_wrapped = true
    local show = RS.show
    RS.crossplay_orig_show = show -- the tests' way back to Kinda's own, for a run without this hook
    RS.show = function(...)
        if Stats.on() and Stats.open(nil, "overview", "Kinda's Reading stats") then return true end
        return show(...)
    end
    Hooks.confirm("kinda.reading_stats")
    return true
end

--- At every start of a UI (CrossPlay:init): Kinda now, KOReader's plugin once every plugin of this UI is made
--- (CrossPlay loads before Statistics).
function Stats.install(cp, UIManager)
    Stats.cp = cp
    pcall(Stats.installKinda)
    local ui = cp and cp.ui
    local function later()
        local ok, done, why = pcall(Stats.installStatistics, ui)
        if not ok then
            logger.warn("CrossPlay STATS screen: could not hook KOReader's statistics:", done)
        elseif not done and not Stats.told_missing then
            Stats.told_missing = true
            logger.info("CrossPlay STATS screen: " .. tostring(why))
        end
    end
    if UIManager then UIManager:nextTick(later) else later() end
end

return Stats