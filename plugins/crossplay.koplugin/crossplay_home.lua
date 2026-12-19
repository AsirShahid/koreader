--[[--
Home screen choice for CrossPlay: Kindle-style (Kinda), Bookshelf, or KOReader's own file browser.

Kinda (RodrickRK/kinda.koplugin) and Bookshelf (AndyHazz/bookshelf.koplugin) are third-party plugins that
ship with CrossPlay: pinned in tools/crossplay/thirdparty.txt, put in crossplay-plugins.zip, and installed
by the CrossPlay updater only when missing or older than the pinned copy (crossplay_updater.lua), so a copy
that updated itself is never downgraded. Both take over the start screen, so only one is active; the other
sits in KOReader's disabled-plugins list. A switch takes effect after a restart.

Defaults applied once (setting crossplay_home_rev), and again right after an update installs these plugins:
  * Kinda's bundled Z-Library and Anna's Archive store sources off (books come from the sync server).
  * Kinda's own update check off: it asks in a pop-up when Wi-Fi connects, and CrossPlay's rule is that
    nothing automatic shows a box. CrossPlay's update carries Kinda instead.
  * Home screen = Kinda when it is installed; Bookshelf stays disabled until picked in
    Tools > CrossPlay > Home screen (unless start_with was already bookshelf).
Settings the user already changed are kept.
]]
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local Hooks = require("crossplay_hooks")

local M = {}
M.REV = 1

local function plugin(dir, name)
    return dir ~= nil and lfs.attributes(dir .. "/" .. name .. ".koplugin/main.lua", "mode") == "file"
end
M.installed = plugin

local function disabled()
    local d = G_reader_settings:readSetting("plugins_disabled")
    if type(d) ~= "table" then d = {} end
    return d
end

local function kindaConf()
    local k = G_reader_settings:readSetting("kinda")
    if type(k) ~= "table" then k = {} end
    return k
end

--- "kinda", "bookshelf_kinda", "bookshelf" or "filebrowser": what KOReader will show at the next start.
--- "bookshelf_kinda" is Bookshelf as the home screen with Kinda still loaded for its reading menus (the
--- toolbar, Aa sheet, Settings list, control centre, Before you go): Kinda's own Home, bottom bar and Library
--- header are switched off, so only Bookshelf draws a home screen.
function M.current(dir)
    local d = disabled()
    if G_reader_settings:readSetting("start_with") == "bookshelf" and not d.bookshelf and plugin(dir, "bookshelf") then
        if plugin(dir, "kinda") and not d.kinda and kindaConf().home == false then return "bookshelf_kinda" end
        return "bookshelf"
    end
    if plugin(dir, "kinda") and not d.kinda and kindaConf().home ~= false then return "kinda" end
    return "filebrowser"
end

--- Kinda's "one layout for every book" (setting same_layout, on by default) drops a book's own font size,
--- spacing, margins, boldness, zoom and font when the book opens, unless the book is marked
--- kinda_custom_layout. Kinda sets that mark only for changes made while it is installed, so every book set up
--- before Kinda arrived would lose its layout on the first open. Run once, before Kinda opens anything: mark
--- each book in the history whose saved layout differs from the shared default, with Kinda's own comparison
--- (kinda/layout.lua `changed`: the shared value is copt_<name> / cre_font in KOReader's settings; here the
--- built-in default stands in where that is unset, as it is what the book would get).
M.LAYOUT_KEYS = { "font_size", "line_spacing", "h_page_margins", "t_page_margin", "b_page_margin",
    "sync_t_b_page_margins", "font_base_weight", "render_dpi", "word_spacing", "word_expansion",
    "font_hinting", "font_kerning", "embedded_css", "embedded_fonts", "smooth_scaling", "nightmode_images" }

local function flat(v)
    if type(v) == "table" then return table.concat(v, ",") end
    return v
end

--- KOReader's built-in cre defaults (what a book gets where KOReader's settings have no copt_<name> of their
-- own). Shared with crossplay_kinda.lua's layout check.
function M.builtinLayoutDefaults()
    local d = {}
    local ok, options = pcall(require, "ui/data/creoptions")
    if not ok or type(options) ~= "table" then return d end
    for _i, tab in ipairs(options) do
        for _j, opt in ipairs(tab.options or {}) do
            if opt.name and d[opt.name] == nil and opt.default_value ~= nil then d[opt.name] = opt.default_value end
        end
    end
    return d
end

--- @treturn int,int books marked, books with a sidecar looked at
function M.keepOwnLayouts()
    local ReadHistory = require("readhistory")
    local DocSettings = require("docsettings")
    local builtin = M.builtinLayoutDefaults()
    local want = {}
    for _i, name in ipairs(M.LAYOUT_KEYS) do
        local v = G_reader_settings:readSetting("copt_" .. name)
        if v == nil then v = builtin[name] end
        want[name] = v ~= nil and tostring(flat(v)) or nil
    end
    local want_font = G_reader_settings:readSetting("cre_font") or "Noto Serif"
    local marked, seen, names = 0, 0, {}
    for _i, item in ipairs(ReadHistory.hist or {}) do
        local file = item.file
        if file and lfs.attributes(file, "mode") == "file" and DocSettings:hasSidecarFile(file) then
            seen = seen + 1
            local ds = DocSettings:open(file)
            if not ds:readSetting("kinda_custom_layout") then
                local own = false
                for _j, name in ipairs(M.LAYOUT_KEYS) do
                    local v = ds:readSetting("copt_" .. name)
                    if v ~= nil and want[name] ~= nil and tostring(flat(v)) ~= want[name] then own = true break end
                end
                local face = ds:readSetting("font_face")
                if face ~= nil and face ~= want_font then own = true end
                if own then
                    ds:saveSetting("kinda_custom_layout", true)
                    ds:flush()
                    marked = marked + 1
                    names[#names + 1] = (file:match("([^/]+)$") or file)
                end
            end
        end
    end
    logger.info(string.format("CrossPlay HOME kept the own layout of %d of %d opened books%s", marked, seen,
        #names > 0 and (": " .. table.concat(names, ", "):sub(1, 300)) or ""))
    return marked, seen
end

--- Games, Apps, CrossPlay and Button shortcuts first in KOReader's Tools tab. As plugins KOReader's menu order
--- does not list, they came after "More tools": on page 2 of Kinda's Settings > Tools (9 rows a page at the
--- Verta's size) and of KOReader's own Tools tab, where Asir could not find them (Dec 12).
M.TOOLS_FIRST = { "shelf_games", "shelf_apps", "crossplay", "crossplay_home", "buttonshortcuts" }
M.ORDER_TABLES = { "ui/elements/filemanager_menu_order", "ui/elements/reader_menu_order" }
--- Both menus: the Library's and the reader's. Inside a book they were left out, and CrossPlay sat at row 16 of 21
--- in Settings > Tools, behind the page break (Asir, Dec 12: "settings, tools, second page, cross play").
function M.menuOrder()
    local changed = false
    for _i, modname in ipairs(M.ORDER_TABLES) do
        local ok, order = pcall(require, modname)
        if ok and type(order) == "table" and type(order.tools) == "table" and order.tools[1] ~= M.TOOLS_FIRST[1] then
            local listed = {}
            for _j, id in ipairs(order.tools) do listed[id] = true end
            local pos = 1
            for _j, id in ipairs(M.TOOLS_FIRST) do
                if not listed[id] then
                    table.insert(order.tools, pos, id)
                    pos = pos + 1
                end
            end
            table.insert(order.tools, pos, "----------------------------")
            logger.info("CrossPlay HOME Tools order (" .. modname:match("[^/]+$") .. "): " .. table.concat(order.tools, " ", 1, math.min(#order.tools, 7)))
            changed = true
        end
    end
    return changed
end

--- Bookshelf's start menu (☰) gets Games, Apps and CrossPlay, once (setting crossplay_bookshelf_shortcuts), as
--- entries of Bookshelf's own kinds: a KOReader menu path for a leaf, and a menu page for CrossPlay's submenu.
--- Runs where Bookshelf is loaded (its lib/ is on package.path then); removing them later is respected.
M.BOOKSHELF_SHORTCUTS = {
    { id = "cp_games", type = "action", label = "Games", icon = "\xEE\xA6\x95",          -- U+E995 gamepad
      menu_path = { { id = "tools" }, { id = "shelf_games" } } },
    { id = "cp_apps", type = "action", label = "Apps", icon = "\xEE\x9C\xBA",            -- U+E73A apps
      menu_path = { { id = "tools" }, { id = "shelf_apps" } } },
    { id = "cp_crossplay", type = "action", label = "CrossPlay", icon = "\xEF\x80\x93", -- U+F013 cog
      menu_path = { { id = "tools" }, { id = "crossplay" } }, menu_page = true },
}
-- A one-time batch that was applied at an earlier start has nothing left to hook: Bookshelf's start menu model is
-- only looked at when it is loaded already (crossplay_hooks.lua).
local DONE = { noload = true, idle = { "n/a", "already applied" } }

function M.addBookshelfShortcuts()
    if G_reader_settings:readSetting("crossplay_bookshelf_shortcuts") then
        Hooks.probe("bookshelf.start_menu_shortcuts", DONE)
        return false
    end
    local Model = Hooks.target("bookshelf.start_menu_shortcuts")
    if not Model then return false end
    Hooks.confirm("bookshelf.start_menu_shortcuts")
    local items = Model.load() -- seeds Bookshelf's defaults the first time
    local have = {}
    local function walk(list)
        for _i, it in ipairs(list or {}) do
            if it.id then have[it.id] = true end
            if it.type == "folder" then walk(it.children) end
        end
    end
    walk(items)
    local pos, added = 1, {}
    -- After Bookshelf's reading-streak card if it leads the menu, so the shortcuts are the first rows.
    if items[1] and items[1].type == "module" then pos = 2 end
    for _i, e in ipairs(M.BOOKSHELF_SHORTCUTS) do
        if not have[e.id] then
            local copy = {}
            for k, v in pairs(e) do copy[k] = v end
            table.insert(items, pos, copy)
            pos = pos + 1
            added[#added + 1] = e.label
        end
    end
    if #added > 0 then
        table.insert(items, pos, { id = "cp_div", type = "divider" })
        Model.save(items)
    end
    G_reader_settings:saveSetting("crossplay_bookshelf_shortcuts", true)
    logger.info("CrossPlay HOME Bookshelf start menu: added " .. (#added > 0 and table.concat(added, ", ") or "nothing"))
    return #added > 0
end

--- A second batch, for the things used often enough to be one tap from ☰: send the log (Asir, Dec 12:
--- sending the log took "settings, tools, second page, cross play, second page, send logs"). It runs CrossPlay's
--- dispatcher actions, so it works from the shelf and from a book alike. Once (crossplay_bookshelf_shortcuts_rev 2),
--- after CrossPlay's own row; anything removed later stays removed. (Sync books was in this batch until Dec 15, when
--- Asir said "The sync books in the hamburger menu should be the new sync everything thing": rev 4 turns it into
--- Sync everything, or drops it where Sync everything is already a row.)
M.BOOKSHELF_SHORTCUTS_2 = {
    { id = "cp_sendlog", type = "action", label = "Send log", icon = "\xEF\x81\xA2",     -- U+F062 arrow up
      action = { crossplay_send_log = true } },
}
function M.addBookshelfShortcuts2()
    if (tonumber(G_reader_settings:readSetting("crossplay_bookshelf_shortcuts_rev")) or 1) >= 2 then
        Hooks.probe("bookshelf.start_menu_shortcuts_2", DONE)
        return false
    end
    local Model = Hooks.target("bookshelf.start_menu_shortcuts_2")
    if not Model then return false end
    Hooks.confirm("bookshelf.start_menu_shortcuts_2")
    local items = Model.load()
    local have, pos = {}, nil
    for k, it in ipairs(items) do
        if it.id then have[it.id] = true end
        if it.id == "cp_crossplay" then pos = k + 1 end
    end
    if not pos then
        -- Shortcuts removed, or the first batch not made yet: leave the menu alone (the first batch adds nothing then).
        if G_reader_settings:readSetting("crossplay_bookshelf_shortcuts") then
            G_reader_settings:saveSetting("crossplay_bookshelf_shortcuts_rev", 2)
        end
        return false
    end
    local added = {}
    for _i, e in ipairs(M.BOOKSHELF_SHORTCUTS_2) do
        if not have[e.id] then
            local copy = {}
            for k, v in pairs(e) do copy[k] = v end
            table.insert(items, pos, copy)
            pos = pos + 1
            added[#added + 1] = e.label
        end
    end
    if #added > 0 then Model.save(items) end
    G_reader_settings:saveSetting("crossplay_bookshelf_shortcuts_rev", 2)
    logger.info("CrossPlay HOME Bookshelf start menu (2): added " .. (#added > 0 and table.concat(added, ", ") or "nothing"))
    return #added > 0
end

--- Sync & update (crossplay_syncall.lua; "Sync everything" until rev 6 below) as the first row of ☰, once
--- (crossplay_bookshelf_shortcuts_rev 3); removing it later is respected. First, after Bookshelf's reading-streak
--- card if that leads the menu.
M.BOOKSHELF_SHORTCUT_SYNCALL = { id = "cp_syncall", type = "action", label = "Sync & update", icon = "\xEF\x83\x82", -- U+F0C2 cloud
    action = { crossplay_sync_all = true } }
function M.addBookshelfShortcuts3()
    if (tonumber(G_reader_settings:readSetting("crossplay_bookshelf_shortcuts_rev")) or 1) >= 3 then
        Hooks.probe("bookshelf.start_menu_shortcuts_3", DONE)
        return false
    end
    local Model = Hooks.target("bookshelf.start_menu_shortcuts_3")
    if not Model then return false end
    Hooks.confirm("bookshelf.start_menu_shortcuts_3")
    local items = Model.load()
    local have = false
    local function walk(list)
        for _i, it in ipairs(list or {}) do
            if it.id == "cp_syncall" then have = true end
            if it.type == "folder" then walk(it.children) end
        end
    end
    walk(items)
    if not have then
        local copy = {}
        for k, v in pairs(M.BOOKSHELF_SHORTCUT_SYNCALL) do copy[k] = v end
        copy.action = { crossplay_sync_all = true }
        table.insert(items, (items[1] and items[1].type == "module") and 2 or 1, copy)
        Model.save(items)
    end
    G_reader_settings:saveSetting("crossplay_bookshelf_shortcuts_rev", 3)
    logger.info("CrossPlay HOME Bookshelf start menu (3): " .. (have and "Sync & update already there" or "added Sync & update"))
    return not have
end

--- The ☰ "Sync books" row is gone (crossplay_bookshelf_shortcuts_rev 4): Sync everything does its work and more
--- (Asir, Dec 15: "The sync books in the hamburger menu should be the new sync everything thing"). Where Sync
--- everything is already a row the old Sync books row is dropped; where it is not (the reader removed it), the
--- Sync books row becomes Sync everything in its own place, so ☰ still has one sync row where they put it.
function M.addBookshelfShortcuts4()
    if (tonumber(G_reader_settings:readSetting("crossplay_bookshelf_shortcuts_rev")) or 1) >= 4 then
        Hooks.probe("bookshelf.start_menu_shortcuts_4", DONE)
        return false
    end
    local Model = Hooks.target("bookshelf.start_menu_shortcuts_4")
    if not Model then return false end
    Hooks.confirm("bookshelf.start_menu_shortcuts_4")
    local items = Model.load()
    local have_all, at = false, nil
    for k, it in ipairs(items) do
        if it.id == "cp_syncall" then have_all = true end
        if it.id == "cp_syncbooks" then at = k end
    end
    local what = "nothing"
    if at then
        if have_all then
            table.remove(items, at)
            what = "removed Sync books (Sync everything is already there)"
        else
            local copy = {}
            for k, v in pairs(M.BOOKSHELF_SHORTCUT_SYNCALL) do copy[k] = v end
            copy.action = { crossplay_sync_all = true }
            items[at] = copy
            what = "Sync books is Sync everything now"
        end
        Model.save(items)
    end
    G_reader_settings:saveSetting("crossplay_bookshelf_shortcuts_rev", 4)
    logger.info("CrossPlay HOME Bookshelf start menu (4): " .. what)
    return what ~= "nothing"
end

--- Night mode, Reading calendar and the old Sync books row are gone from ☰ (crossplay_bookshelf_shortcuts_rev 5),
--- so the menu fits on one page in portrait (Asir, Dec 15: "From the hamburger menu let's remove night mode,
--- reading calendar, sync books (only leaving sync everything) so it fits in 1 page on portrait"). Sync
--- everything stays; a Sync books row still there from before rev 4 goes too. Removed once: anything he puts
--- back later stays.
M.BOOKSHELF_SHORTCUTS_5_REMOVE = { sm_night = true, sm_cal = true, cp_syncbooks = true }
M.BOOKSHELF_SHORTCUTS_5_LABELS = { ["Night mode"] = true, ["Reading calendar"] = true, ["Sync books"] = true }
function M.addBookshelfShortcuts5()
    if (tonumber(G_reader_settings:readSetting("crossplay_bookshelf_shortcuts_rev")) or 1) >= 5 then
        Hooks.probe("bookshelf.start_menu_shortcuts_5", DONE)
        return false
    end
    local Model = Hooks.target("bookshelf.start_menu_shortcuts_5")
    if not Model then return false end
    Hooks.confirm("bookshelf.start_menu_shortcuts_5")
    local items = Model.load()
    local kept, gone = {}, {}
    for _i, it in ipairs(items) do
        local drop = M.BOOKSHELF_SHORTCUTS_5_REMOVE[it.id]
            or (type(it.label) == "string" and M.BOOKSHELF_SHORTCUTS_5_LABELS[it.label])
        if drop and it.type ~= "folder" then
            gone[#gone + 1] = tostring(it.id or it.label)
        else
            kept[#kept + 1] = it
        end
    end
    if #gone > 0 then Model.save(kept) end
    G_reader_settings:saveSetting("crossplay_bookshelf_shortcuts_rev", 5)
    logger.info("CrossPlay HOME Bookshelf start menu (5): removed " .. (#gone > 0 and table.concat(gone, ", ") or "nothing"))
    return #gone > 0
end

--- The ☰ row says what it also does (crossplay_bookshelf_shortcuts_rev 6; Asir, Dec 19, on Sync everything: "name
--- should maybe be changed to indicate it's an update too?"). The row a reader has from rev 3 or 4 is stored with its
--- label, so it is renamed where it still carries that one; a name he gave it himself stays. Once.
M.BOOKSHELF_SYNCALL_OLD_LABEL = "Sync everything"
function M.addBookshelfShortcuts6()
    if (tonumber(G_reader_settings:readSetting("crossplay_bookshelf_shortcuts_rev")) or 1) >= 6 then
        Hooks.probe("bookshelf.start_menu_shortcuts_6", DONE)
        return false
    end
    local Model = Hooks.target("bookshelf.start_menu_shortcuts_6")
    if not Model then return false end
    Hooks.confirm("bookshelf.start_menu_shortcuts_6")
    local items = Model.load()
    local renamed = 0
    local function walk(list)
        for _i, it in ipairs(list or {}) do
            if it.id == "cp_syncall" and it.label == M.BOOKSHELF_SYNCALL_OLD_LABEL then
                it.label = M.BOOKSHELF_SHORTCUT_SYNCALL.label
                renamed = renamed + 1
            end
            if it.type == "folder" then walk(it.children) end
        end
    end
    walk(items)
    if renamed > 0 then Model.save(items) end
    G_reader_settings:saveSetting("crossplay_bookshelf_shortcuts_rev", 6)
    logger.info("CrossPlay HOME Bookshelf start menu (6): "
        .. (renamed > 0 and "Sync everything is called Sync & update now" or "nothing to rename"))
    return renamed > 0
end

--- Apply the one-time defaults. Returns true when something changed.
function M.applyDefaults(dir, force)
    pcall(M.menuOrder)
    -- Before the rev check: devices that got 0.3.8 (rev 1) without this still need it once.
    if plugin(dir, "kinda") and not G_reader_settings:readSetting("crossplay_layout_kept")
            and not disabled().kinda and kindaConf().same_layout ~= false then
        local ok, err = pcall(M.keepOwnLayouts)
        if not ok then logger.warn("CrossPlay HOME keep layouts failed: " .. tostring(err)) end
        G_reader_settings:saveSetting("crossplay_layout_kept", true)
        G_reader_settings:flush()
    end
    if not force and (tonumber(G_reader_settings:readSetting("crossplay_home_rev")) or 0) >= M.REV then return false end
    local changed = {}
    if plugin(dir, "kinda") then
        local k = kindaConf()
        for _i, key in ipairs({ "store_zlibrary", "store_annas", "auto_update_check" }) do
            if k[key] == nil then
                k[key] = false
                changed[#changed + 1] = "kinda." .. key .. "=false"
            end
        end
        G_reader_settings:saveSetting("kinda", k)
    end
    local d = disabled()
    if plugin(dir, "bookshelf") and d.bookshelf == nil and G_reader_settings:readSetting("start_with") ~= "bookshelf"
            and plugin(dir, "kinda") and not d.kinda then
        d.bookshelf = true
        G_reader_settings:saveSetting("plugins_disabled", d)
        changed[#changed + 1] = "bookshelf disabled (Kinda is the home screen)"
    end
    if plugin(dir, "kinda") or plugin(dir, "bookshelf") then
        G_reader_settings:saveSetting("crossplay_home_rev", M.REV)
    end
    if #changed > 0 then
        logger.info("CrossPlay HOME defaults: " .. table.concat(changed, ", "))
        G_reader_settings:flush()
    end
    return #changed > 0
end

--- The three Kinda settings the "bookshelf_kinda" choice turns off (they draw a second home screen), and the
--- interface size it sets to Standard (Kinda's default, Large, makes the reading toolbar and sheets heavy on a
--- plain page: Asir, Dec 12, "looks kinda out of place" / "yeah change it"). Their values before are kept in
--- crossplay_kinda_saved and put back by any other choice. The size is put back only while it is still the
--- Standard this set: a size picked by hand inside the mode stays.
local HYBRID_OFF = { "home", "navbar", "library_header" }
local HYBRID_SIZE = "standard"

local function restoreKinda()
    local saved = G_reader_settings:readSetting("crossplay_kinda_saved")
    if type(saved) ~= "table" then return end
    local k = kindaConf()
    for _i, key in ipairs(HYBRID_OFF) do
        local v = saved[key]
        if v == "unset" then v = nil end -- Kinda's own default (on)
        k[key] = v
    end
    if saved.ui_size ~= nil and k.ui_size == HYBRID_SIZE then
        local v = saved.ui_size
        if v == "unset" then v = nil end -- Kinda's own default (large)
        k.ui_size = v
    end
    G_reader_settings:saveSetting("kinda", k)
    G_reader_settings:delSetting("crossplay_kinda_saved")
end

--- Make `choice` the home screen at the next start.
function M.set(choice, dir)
    local d = disabled()
    local start = G_reader_settings:readSetting("start_with")
    if choice ~= "bookshelf_kinda" then restoreKinda() end
    if choice == "kinda" then
        d.kinda = nil
        d.bookshelf = true
        local k = kindaConf()
        k.home = true
        G_reader_settings:saveSetting("kinda", k)
        if start == "bookshelf" then G_reader_settings:saveSetting("start_with", "filemanager") end
    elseif choice == "bookshelf_kinda" then
        d.bookshelf = nil
        d.kinda = nil
        d.coverbrowser = nil
        local k = kindaConf()
        local saved = G_reader_settings:readSetting("crossplay_kinda_saved")
        if type(saved) ~= "table" then
            saved = {}
            for _i, key in ipairs(HYBRID_OFF) do
                if k[key] == nil then saved[key] = "unset" else saved[key] = k[key] end
            end
        end
        if saved.ui_size == nil then
            -- First time in the mode: remember the size and set Standard. Choosing the mode again keeps a size
            -- picked by hand since.
            saved.ui_size = (k.ui_size == nil) and "unset" or k.ui_size
            k.ui_size = HYBRID_SIZE
        end
        G_reader_settings:saveSetting("crossplay_kinda_saved", saved)
        for _i, key in ipairs(HYBRID_OFF) do k[key] = false end
        G_reader_settings:saveSetting("kinda", k)
        G_reader_settings:saveSetting("start_with", "bookshelf")
    elseif choice == "bookshelf" then
        d.bookshelf = nil
        d.kinda = true
        -- Bookshelf draws its shelves from the cover browser's book data.
        d.coverbrowser = nil
        G_reader_settings:saveSetting("start_with", "bookshelf")
    else
        d.kinda = true
        d.bookshelf = true
        if start == "bookshelf" then G_reader_settings:saveSetting("start_with", "filemanager") end
    end
    G_reader_settings:saveSetting("plugins_disabled", d)
    G_reader_settings:flush()
    logger.info("CrossPlay HOME screen set to " .. tostring(choice))
end

return M
