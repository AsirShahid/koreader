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
local Screen = require("device").screen

local ORDER = {
    games = { "chess", "battleship", "connections", "solitaire", "hearts", "dungeon", "insider", "jaipur",
              "seasalt", "murdle", "checkers", "connectfour", "yahtzee", "knucklebones", "minesweeper", "sudoku",
              "picross", "toybattle", "forehead", "trivia", "wavelength", "go", "hex", "underhand", "wordle" },
    apps = { "amboss", "study", "hackernews", "xkcd", "instapaper", "wallpapers", "wikipedia", "calculator", "notes",
             "hoops", "rss", "weather", "readingstats" },
}

local Shelf = WidgetContainer:extend{
    name = "shelf",
    is_doc_only = false,
}

function Shelf:init()
    self:onDispatcherRegisterActions()
    self.ui.menu:registerToMainMenu(self)
    -- A post opened from HOOPS or RSS was just closed: back to the list it came from.
    local NewsApp = package.loaded["shelf/lib/newsapp"]
    local ret = NewsApp and NewsApp.pending_return
    if ret and not self.ui.document then
        NewsApp.pending_return = nil
        -- ret.closed: the post's reader just closed (CloseDocument below). Posts do not stay in the reading
        -- history (crossplay_books.lua), so "lastfile" is no longer the post and cannot say that.
        if ret.closed or G_reader_settings:readSetting("lastfile") == ret.path then
            logger.info("Shelf: back to " .. tostring(ret.group) .. " after reading a post")
            UIManager:scheduleIn(0.3, function() NewsApp.open(self, ret.group, ret.folder, ret.page) end)
        end
    end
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

function Shelf:items(folder)
    local rank = {}
    for i, id in ipairs(ORDER[folder] or {}) do rank[id] = i end
    local list = {}
    for _, desc in ipairs(self:discover()) do
        if (desc.folder or "games") == folder and not desc.hidden then table.insert(list, desc) end
    end
    table.sort(list, function(a, b)
        local ra, rb = rank[a.id] or 1000, rank[b.id] or 1000
        if ra ~= rb then return ra < rb end
        return a.title < b.title
    end)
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

function Shelf:showFolder(folder)
    local list = self:items(folder)
    local menu
    local item_table = {}
    for _, desc in ipairs(list) do
        table.insert(item_table, { text = desc.title, desc = desc })
    end
    if #item_table == 0 then
        table.insert(item_table, { text = _("Nothing here yet"), select_enabled = false })
    end
    menu = Menu:new{
        title = folder == "games" and _("Games") or _("Apps"),
        item_table = item_table,
        is_borderless = true,
        is_popout = false,
        covers_fullscreen = true,
        width = Screen:getWidth(),
        height = Screen:getHeight(),
        items_per_page = 12,
    }
    menu.onMenuChoice = function(_, item)
        if item.desc then self:openItem(item.desc) end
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
