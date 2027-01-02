--[[--
Games and apps shelf: CrossPlay's Games and Apps folders inside KOReader.

Every item lives in shelf/items/<id>/ and is found automatically. Its main.lua returns a descriptor:

    return {
        title = "Connect Four",
        folder = "games",                      -- or "apps"
        summary = "Four in a line wins.",      -- one line, shown in the list
        screen = "shelf/items/connectfour/screen", -- module returning a GameScreen subclass
        -- or open = function(shelf) ... end   -- for items that are not a GameScreen
    }

The shelf never needs editing when an item is added: order comes from ORDER below (CrossPlay's
shelf order), and unknown items go after it, alphabetically.

What a folder shows is the reader's own choice (CrossPlay 0.4; CrossPlay's own shelf hides items since v1.16): hold
a row to pin it to the top or hide it, or tap the title bar's settings icon for the list of everything, each row
Shown or Hidden. Hiding only takes an item off the list: its saves stay, and showing it again brings it back as it
was (HOOPS and RSS keep their Dispatcher actions either way). Saved by item id (setting shelf_layout = { hidden = { [id] = true }, pinned = { id, ... } }),
never by row number, so an item added in a later release never inherits another's choice; an id no item has today
is kept, so an older build does not forget what a newer one hid.

@module koplugin.shelf
]]

local Dispatcher = require("dispatcher")
local Event = require("ui/event")
local InfoMessage = require("ui/widget/infomessage")
local Menu = require("ui/widget/menu")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template
local Screen = require("device").screen

local ORDER = {
    games = { "chess", "battleship", "connections", "solitaire", "hearts", "dungeon", "insider", "jaipur",
              "seasalt", "murdle", "checkers", "connectfour", "yahtzee", "knucklebones", "minesweeper", "sudoku",
              "picross", "toybattle", "forehead", "trivia", "wavelength", "go", "hex", "underhand", "wordle",
              "traintracks" },
    apps = { "school", "amboss", "study", "hackernews", "xkcd", "instapaper", "wallpapers", "wikipedia", "calculator", "notes",
             "hoops", "rss", "weather", "readingstats", "pomodoro", "sign" },
}

local Shelf = WidgetContainer:extend{
    name = "shelf",
    is_doc_only = false,
}

function Shelf:init()
    -- Sign keeps its screen while the reader sleeps: KOReader's own sleep screen leaves a kept screen alone
    -- (shelf/lib/sleepstatus.lua; CrossPlay's Verta lock reads the same status).
    pcall(function() require("shelf/lib/sleepstatus").installScreensaverHook() end)
    -- A Wallpapers set changed by this update reaches the sleep screen at start, not only when the app is
    -- opened (the lock reads copies, and the reader may go straight to a book).
    pcall(function() require("shelf/lib/wallpaperupdate").refresh() end)
    self:onDispatcherRegisterActions()
    -- In a book: Wikipedia (the highlight menu, the dictionary's button) reads the pack on the device when there is one;
    -- with no pack and Wi-Fi off it says why, instead of doing nothing (shelf/items/wikipedia/lookup.lua).
    do
        local ok, err = pcall(function() return require("shelf/items/wikipedia/lookup").install() end)
        if not ok then logger.warn("Shelf WIKIPEDIA: lookups from books are not hooked in: " .. tostring(err)) end
    end
    self.ui.menu:registerToMainMenu(self)
    -- In a book: a held or selected measurement is shown converted in the highlight menu (the Calculator's
    -- units; shelf/items/calculator/reader.lua).
    if self.ui.highlight then
        local ok, err = pcall(function() return require("shelf/items/calculator/reader").install(self.ui) end)
        if not (ok and err) then logger.warn("Shelf UNITS: conversions in books are not hooked in: " .. tostring(err)) end
    end
end

-- Feed posts are EPUBs, but they have their own read flag and a return destination.
-- Override just this reader's status handler, not the action for ordinary books or
-- even the same file opened manually. Kinda declining a post otherwise falls back
-- to KOReader's end_document menu, including Delete file and Open next file.
function Shelf:onReaderReady()
    local news = package.loaded["shelf/lib/newsapp"]
    local ret = news and news.pending_return
    local ui = self.ui
    if not (ret and ui.document and ui.status) then return end
    if ui.document.file ~= ret.path then
        news.pending_return = nil -- another book took over instead of returning to the list
        return
    end
    ret.closed = nil
    -- Back configured to leave the reader dispatches Home. Bookshelf normally
    -- parks a book under the library instead of closing it. Only for this post,
    -- let the event reach ReaderUI:onHome so the feed can resume on Show.
    if ui.bookshelf and ui.bookshelf.onHome then ui.bookshelf.onHome = function() end end
    local closing = false
    ui.status.onEndOfBook = function(status)
        if closing then return true end
        closing = true
        if G_reader_settings:isTrue("end_document_auto_mark") then status:markBook(true) end
        -- Let the page-turn event finish using the document before it is closed.
        UIManager:nextTick(function()
            if news.pending_return == ret and ui.document and ui.document.file == ret.path then
                ui:onHome()
            end
        end)
        return true
    end
end

-- The file manager has its instance and children when Show is dispatched, but has
-- not painted yet. Put the list on top now, not on a timer after the News folder
-- has reached the panel. Consume the return first: restoring Bookshelf may show UI.
function Shelf:onShow()
    local news = package.loaded["shelf/lib/newsapp"]
    local ret = news and news.pending_return
    if not ret or self.ui.document or not self.ui.file_chooser then return end
    news.pending_return = nil
    if not ret.closed and G_reader_settings:readSetting("lastfile") ~= ret.path then return end
    local ok, did = pcall(news.restoreOrigin, ret.origin)
    logger.info("Shelf: back to " .. tostring(ret.group) .. " after reading a post ("
        .. (ok and tostring(did) or ("could not restore: " .. tostring(did))) .. ")")
    news.open(self, ret.group, ret.folder, ret.page, ret.origin, ret.view)
end

--- The reader of a post opened from HOOPS or RSS closes: remember it, for the return to the list above.
function Shelf:onCloseDocument()
    local NewsApp = package.loaded["shelf/lib/newsapp"]
    local ret = NewsApp and NewsApp.pending_return
    local file = self.ui and self.ui.document and self.ui.document.file
    if ret and file and file == ret.path then ret.closed = true end
end

function Shelf:onDispatcherRegisterActions()
    Dispatcher:registerAction("shelf_games", { category = "none", event = "ShelfShowGames", title = _("Games"), general = true })
    Dispatcher:registerAction("shelf_apps", { category = "none", event = "ShelfShowApps", title = _("Apps"), general = true })
    Dispatcher:registerAction("shelf_hoops", { category = "none", event = "ShelfShowHoops", title = _("HOOPS"), general = true })
    Dispatcher:registerAction("shelf_rss", { category = "none", event = "ShelfShowRss", title = _("RSS"), general = true })
    Dispatcher:registerAction("shelf_reading_stats", { category = "none", event = "ShelfShowReadingStats", title = _("Reading Stats"), general = true })
end

--- The one Reading Stats screen (shelf/items/readingstats/screen.lua), from anywhere: the Apps folder, the action
-- "Reading Stats", and every other way to statistics that CrossPlay sends here (crossplay_stats.lua).
-- `opts` = { tab = "overview" | "calendar" | "day" | "books" | "book" | "totals", day = n, book = id }; "book" is one
-- book inside Books (the one named, else the open one, else the one read last).
-- One at a time: asked for again while it is up, the screen reads its numbers again and goes to that tab.
function Shelf:openReadingStats(opts)
    local StatsScreen = require("shelf/items/readingstats/screen")
    local live = StatsScreen.live
    if live then
        -- Still on screen? (A screen closed without its close call would otherwise swallow every later open.)
        local shown = false
        for _i, w in ipairs(UIManager._window_stack or {}) do
            if w.widget == live then shown = true break end
        end
        if not shown then
            StatsScreen.live = nil
            live = nil
        end
    end
    if live then
        live.shelf = self
        live:reload()
        live:goTo(opts)
        return live
    end
    return StatsScreen:new{ item_id = "readingstats", title = _("Reading Stats"), shelf = self, start = opts }:show()
end

--- School at an exam, a section, its guide or its questions: start = { exam, sec, open = "guide" | "questions" }.
-- From Bookshelf's School shelf (amboss.koplugin, school_shelf.lua).
function Shelf:openSchool(start)
    local School = require("shelf/items/school/screen")
    return School:new{ item_id = "school", title = _("School"), shelf = self, start = start }:show()
end

function Shelf:onShelfShowReadingStats()
    local ok, err = pcall(self.openReadingStats, self)
    if not ok then logger.err("shelf: Reading Stats could not open:", err) end
    return true
end

function Shelf:openNews(group, folder)
    return require("shelf/lib/newsapp").open(self, group, folder)
end

function Shelf:onShelfShowHoops() self:openNews("hoops") return true end
function Shelf:onShelfShowRss() self:openNews("rss") return true end

--- Closes the Games and Apps lists (a post or the news folder is about to replace them).
function Shelf:closeFolders()
    for _, m in ipairs(Shelf.open_folders or {}) do UIManager:close(m) end
    Shelf.open_folders = {}
end

function Shelf:onShelfShowGames() self:showFolder("games") return true end
function Shelf:onShelfShowApps() self:showFolder("apps") return true end

--- Items that open features KOReader or another fork plugin already has.
function Shelf:builtinItems()
    local ui = self.ui
    return {
        {
            id = "weather", folder = "apps", title = _("Weather"), summary = _("Today and the week (Weather plugin)"),
            available = function() return ui.weather ~= nil end,
            open = function() ui:handleEvent(Event:new("WeatherShow")) end,
        },
        {
            id = "hoops", folder = "apps", title = _("HOOPS"), summary = _("Basketball writing, newest first"),
            available = function() return ui.newsdownloader ~= nil end,
            open = function(shelf) shelf:openNews("hoops") end,
        },
        {
            id = "rss", folder = "apps", title = _("RSS"), summary = _("Your other feeds, newest first"),
            available = function() return ui.newsdownloader ~= nil end,
            open = function(shelf) shelf:openNews("rss") end,
        },
    }
end

function Shelf:discover()
    local found = {}
    local root = self.path .. "/shelf/items"
    if lfs.attributes(root, "mode") == "directory" then
        for id in lfs.dir(root) do
            if id:sub(1, 1) ~= "." and lfs.attributes(root .. "/" .. id .. "/main.lua", "mode") == "file" then
                local ok, desc = pcall(require, "shelf/items/" .. id .. "/main")
                if ok and type(desc) == "table" then
                    desc.id = desc.id or id
                    table.insert(found, desc)
                else
                    logger.warn("shelf: could not load item", id, desc)
                end
            end
        end
    end
    for _, desc in ipairs(self:builtinItems()) do
        if not desc.available or desc.available() then table.insert(found, desc) end
    end
    return found
end

-- The reader's choices ------------------------------------------------------------------------------------

--- { hidden = { [id] = true }, pinned = { id, ... } }, sanitised: whatever is wrong in the setting is dropped and
-- the folder shows everything it can (a damaged setting never hides anything by accident).
function Shelf.layout()
    local raw = G_reader_settings:readSetting("shelf_layout")
    local l = { hidden = {}, pinned = {} }
    if type(raw) ~= "table" then return l end
    if type(raw.hidden) == "table" then
        for id, v in pairs(raw.hidden) do
            if type(id) == "string" and v == true then l.hidden[id] = true end
        end
    end
    if type(raw.pinned) == "table" then
        local seen = {}
        for _i, id in ipairs(raw.pinned) do
            if type(id) == "string" and not seen[id] then seen[id] = true table.insert(l.pinned, id) end
        end
    end
    return l
end

function Shelf.saveLayout(l)
    G_reader_settings:saveSetting("shelf_layout", l)
end

function Shelf.isPinned(l, id)
    for i, v in ipairs(l.pinned) do if v == id then return i end end
end

--- Pin to the top (after the items already pinned) or unpin. A pinned item is shown again.
function Shelf.setPinned(id, on)
    local l = Shelf.layout()
    local at = Shelf.isPinned(l, id)
    if on and not at then
        table.insert(l.pinned, id)
        l.hidden[id] = nil
    elseif not on and at then
        table.remove(l.pinned, at)
    end
    Shelf.saveLayout(l)
    logger.info("Shelf: " .. id .. (on and " pinned" or " unpinned"))
end

--- Hide or show. A hidden item is unpinned.
function Shelf.setHidden(id, on)
    local l = Shelf.layout()
    l.hidden[id] = on and true or nil
    if on then
        local at = Shelf.isPinned(l, id)
        if at then table.remove(l.pinned, at) end
    end
    Shelf.saveLayout(l)
    logger.info("Shelf: " .. id .. (on and " hidden" or " shown"))
end

--- Everything a folder holds, hidden ones included, in the shelf's own order (the chooser's rows: hiding one
-- never moves the row under the finger).
function Shelf:allItems(folder)
    local rank = {}
    for i, id in ipairs(ORDER[folder] or {}) do rank[id] = i end
    local list = {}
    for _i, desc in ipairs(self:discover()) do
        if (desc.folder or "games") == folder and not desc.hidden then table.insert(list, desc) end
    end
    table.sort(list, function(a, b)
        local ra, rb = rank[a.id] or 1000, rank[b.id] or 1000
        if ra ~= rb then return ra < rb end
        return a.title < b.title
    end)
    return list
end

--- What the folder shows: pinned items first, in the order they were pinned, then the rest in the shelf's order,
-- hidden ones left out.
function Shelf:items(folder)
    local l = Shelf.layout()
    local pinned, rest = {}, {}
    for _i, desc in ipairs(self:allItems(folder)) do
        if not l.hidden[desc.id] then
            local at = Shelf.isPinned(l, desc.id)
            if at then table.insert(pinned, { at = at, desc = desc }) else table.insert(rest, desc) end
        end
    end
    table.sort(pinned, function(a, b) return a.at < b.at end)
    local list = {}
    for _i, p in ipairs(pinned) do table.insert(list, p.desc) end
    for _i, d in ipairs(rest) do table.insert(list, d) end
    return list
end

function Shelf:openItem(desc)
    local ok, err = pcall(function()
        if desc.open then
            desc.open(self)
        else
            local ScreenClass = require(desc.screen)
            ScreenClass:new{ item_id = desc.id, title = desc.title, shelf = self }:show()
        end
    end)
    if not ok then
        logger.err("shelf: opening", desc.id, "failed:", err)
        UIManager:show(InfoMessage:new{ text = desc.title .. _(" could not start:\n") .. tostring(err) })
    end
end

function Shelf.folderTitle(folder)
    return folder == "games" and _("Games") or _("Apps")
end

--- The rows of a folder as it shows now.
function Shelf:folderRows(folder)
    local l = Shelf.layout()
    local rows = {}
    for _i, desc in ipairs(self:items(folder)) do
        table.insert(rows, { text = desc.title, desc = desc, mandatory = Shelf.isPinned(l, desc.id) and _("Pinned") or nil })
    end
    if #rows == 0 then
        if #self:allItems(folder) > 0 then
            -- Everything hidden: the empty folder is its own way back (CrossPlay's rule too).
            table.insert(rows, { text = _("Everything here is hidden. Tap to choose what shows."), choose = true })
        else
            table.insert(rows, { text = _("Nothing here yet"), select_enabled = false })
        end
    end
    return rows
end

--- The list of everything in a folder, each row Shown or Hidden; a tap switches it. Closing it updates the folder.
function Shelf:showChooser(folder, on_done)
    local menu
    local function rows()
        local l = Shelf.layout()
        local out = {}
        for _i, desc in ipairs(self:allItems(folder)) do
            local hidden = l.hidden[desc.id] == true
            table.insert(out, { text = desc.title, desc = desc, dim = hidden,
                mandatory = hidden and _("Hidden") or (Shelf.isPinned(l, desc.id) and _("Shown, pinned") or _("Shown")) })
        end
        return out
    end
    menu = Menu:new{
        title = T(_("What %1 shows"), Shelf.folderTitle(folder)),
        subtitle = _("Tap a row to show or hide it"),
        item_table = rows(),
        is_borderless = true,
        is_popout = false,
        covers_fullscreen = true,
        width = Screen:getWidth(),
        height = Screen:getHeight(),
        items_per_page = Screen:getWidth() > Screen:getHeight() and 8 or 12,
    }
    -- No close_callback: Menu calls it after every tap, and the list stays open for as many as wanted.
    menu.onMenuChoice = function(_, item)
        if item.desc then
            Shelf.setHidden(item.desc.id, not Shelf.layout().hidden[item.desc.id])
            menu:switchItemTable(nil, rows(), -1)
        end
        return true
    end
    menu.onCloseWidget = function(this)
        Menu.onCloseWidget(this)
        if Shelf.chooser == this then Shelf.chooser = nil end
        if on_done then on_done() end
    end
    Shelf.chooser = menu
    UIManager:show(menu)
    return menu
end

--- Hold on a row: pin or unpin, hide, or the whole list.
function Shelf:showItemActions(folder, desc, refresh)
    local ButtonDialog = require("ui/widget/buttondialog")
    local dialog
    local pinned = Shelf.isPinned(Shelf.layout(), desc.id) ~= nil
    local function act(fn)
        return function()
            UIManager:close(dialog)
            fn()
            refresh()
        end
    end
    dialog = ButtonDialog:new{
        title = desc.title,
        title_align = "center",
        buttons = {
            { { text = pinned and _("Unpin") or _("Pin to the top"), callback = act(function() Shelf.setPinned(desc.id, not pinned) end) } },
            { { text = T(_("Hide from %1"), Shelf.folderTitle(folder)), callback = act(function() Shelf.setHidden(desc.id, true) end) } },
            { { text = _("Show or hide items"), callback = function()
                UIManager:close(dialog)
                self:showChooser(folder, refresh)
            end } },
        },
    }
    Shelf.item_actions = dialog
    UIManager:show(dialog)
    return dialog
end

function Shelf:showFolder(folder)
    local menu
    menu = Menu:new{
        title = Shelf.folderTitle(folder),
        item_table = self:folderRows(folder),
        is_borderless = true,
        is_popout = false,
        covers_fullscreen = true,
        width = Screen:getWidth(),
        height = Screen:getHeight(),
        items_per_page = Screen:getWidth() > Screen:getHeight() and 8 or 12,
        title_bar_left_icon = "appbar.settings",
    }
    local function refresh()
        menu:switchItemTable(nil, self:folderRows(folder), -1)
    end
    menu.onLeftButtonTap = function() self:showChooser(folder, refresh) end
    menu.onMenuChoice = function(_, item)
        if item.desc then self:openItem(item.desc) end
        return true
    end
    -- The "everything hidden" row opens the list over the folder; Menu would close the folder after it.
    menu.onMenuSelect = function(this, item)
        if item.choose then
            self:showChooser(folder, refresh)
            return true
        end
        return Menu.onMenuSelect(this, item)
    end
    menu.onMenuHold = function(_, item)
        if item.desc then self:showItemActions(folder, item.desc, refresh) end
        return true
    end
    menu.close_callback = function()
        UIManager:close(menu)
        for i, m in ipairs(Shelf.open_folders or {}) do
            if m == menu then table.remove(Shelf.open_folders, i) break end
        end
    end
    Shelf.open_folders = Shelf.open_folders or {}
    table.insert(Shelf.open_folders, menu)
    UIManager:show(menu)
    return menu
end

function Shelf:addToMainMenu(menu_items)
    menu_items.shelf_games = {
        text = _("Games"),
        sorting_hint = "tools",
        callback = function() self:showFolder("games") end,
    }
    menu_items.shelf_apps = {
        text = _("Apps"),
        sorting_hint = "tools",
        callback = function() self:showFolder("apps") end,
    }
end

return Shelf
