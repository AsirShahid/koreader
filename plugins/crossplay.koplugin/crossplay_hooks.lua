--[[--
Which of CrossPlay's hooks into the self-updating third-party plugins (Kinda, Bookshelf) took hold.

Kinda and Bookshelf update themselves, and the updater keeps a newer copy on the reader (crossplay_updater.lua).
Every CrossPlay wrapper into their internals is pcall-guarded, so when an upstream release renames a function
the wrapper used to turn into a silent no-op. Each hook site now reports to this registry instead:

    "ok"       hooked, and everything it needs is there
    "waiting"  the target module is not loaded yet; the hook is checked again when it loads
    "n/a"      the plugin is absent or not in use (Bookshelf while Kinda is the home screen), or the hook has
               nothing to do on this reader (a one-time setup that is already done)
    "skipped"  the plugin is there but its code changed: the detail names exactly what is missing

SPECS is the one list of what each hook needs from the other plugin: modules, the functions on them and
the names its source must still contain (fields of widgets that only exist while one is open). The install
functions and the tests read it, so they cannot drift apart. The start line in the log ("thirdparty=" and
"hooks=") and Tools > CrossPlay > About show the result.
]]

local Hooks = {}

-- Versions pinned in tools/crossplay/thirdparty.txt (a logic test compares this with the file). The order is
-- the order they are listed in.
Hooks.PINNED = {
    { folder = "kinda.koplugin", name = "kinda", version = "2.8.1" },
    { folder = "bookshelf.koplugin", name = "bookshelf", version = "7.0.2" },
    { folder = "glimpse.koplugin", name = "glimpse", version = "1.6.0" },
    { folder = "audiobook.koplugin", name = "audiobook", version = "0.6.20" },
}

Hooks.MARKER = ".crossplay-thirdparty"

-- What each hook needs. `needs`: "path" (a function), "path:table", "path:any" (anything set), "path=text" (set,
-- and tostring of it is that text); dotted paths are
-- looked up inside the module. `text`: names the module's own source must still contain; a table of names is met by
-- any one of them (upstream versions that differ, all of them supported). `text_in`: the same for other modules
-- (a module this version does not have is not checked). `also`: more modules the hook calls into. `lazy`: only
-- looked at when already loaded (the hook's target is not CrossPlay's to load at start), unless the caller asks for a load.
Hooks.SPECS = {
    ["kinda.control_centre"] = { plugin = "kinda", module = "kinda/control_centre", needs = { "show", "is_shown" },
        text = { "kinda_control_centre", "onPan", "onPanRelease", "onSwipe", "onTap" } },
    ["kinda.settings_row"] = { plugin = "kinda", module = "kinda/settings_page", needs = { "show", "is_shown" },
        -- The list of entries of a row: `refs` up to Kinda 2.7, `parts` from 2.8.0 (Kinda.SETTINGS_ROW has both).
        text = { "kinda_settings", "header_h", "row_h", "rows", { "row.refs", "cat.parts" } } },
    ["kinda.home"] = { plugin = "kinda", module = "kinda/home", needs = { "show", "is_shown" },
        text = { 'name = "kinda_home"', "UIManager:nextTick(M.show)" } },
    ["kinda.before_you_go"] = { plugin = "kinda", module = "kinda/before_you_go", needs = { "show" },
        text = { "kinda_before_you_go", "read_next", "summary", "toggle_finished" } },
    ["kinda.lock_screen"] = { plugin = "kinda", module = "kinda/settings", needs = { "get", "DEFAULTS.lock_screen:any" } },
    ["kinda.settings_keys"] = { plugin = "kinda", module = "kinda/settings",
        needs = { "DEFAULTS.home:any", "DEFAULTS.navbar:any", "DEFAULTS.library_header:any", "DEFAULTS.ui_size:any",
                  "DEFAULTS.same_layout:any", "DEFAULTS.store_zlibrary:any", "DEFAULTS.store_annas:any",
                  "DEFAULTS.auto_update_check:any" } },
    ["kinda.home_nav"] = { plugin = "kinda", module = "kinda/home", needs = { "is_shown", "close" }, lazy = true },
    -- Kinda's same_layout mark (crossplay_kinda.lua installLayoutKeep): wraps Layout.check; needs check/enabled and
    -- the CUSTOM / copt_ names its comparison rests on.
    ["kinda.layout"] = { plugin = "kinda", module = "kinda/layout",
        needs = { "check", "install", "enabled", "is_custom" }, text = { "kinda_custom_layout", "copt_font_size" } },
    -- Kinda's reading toolbar (crossplay_kinda.lua installToolbarFlow): its Toolbar class is an upvalue of show; page_info and
    -- build_progress are wrapped so a hidden non-linear flow is counted as the status bar counts it.
    ["kinda.toolbar"] = { plugin = "kinda", module = "kinda/toolbar", needs = { "show", "is_shown" },
        text = { "kinda_toolbar", "page_info", "build_progress", "getTocTicksFlattened", "getChapterPagesLeft" } },
    ["kinda.reader"] = { plugin = "kinda", module = "kinda/reader",
        needs = { "install" }, text = { "kinda_bottom_swipe", "kinda_bottom_pan" } },
    -- Kinda's Reading stats (its Settings row and library menu) opens the one Reading Stats screen
    -- (crossplay_stats.lua installKinda wraps show; both callers require the module at the tap). From Kinda 2.8.0
    -- the Settings page only names the entry, and kinda/menu_items makes the call.
    ["kinda.reading_stats"] = { plugin = "kinda", module = "kinda/reading_stats", needs = { "show", "load_stats" },
        text = { "kinda_reading_stats" },
        text_in = { ["kinda/settings_page"] = { { 'require("kinda/reading_stats").show()', '"kinda:reading_stats"' } },
                    ["kinda/menu_items"] = { 'require("kinda/reading_stats").show()' },
                    ["kinda/library_menu"] = { 'require("kinda/reading_stats").show()' } } },
    -- The star of Kinda's toolbar opens the bookmarks (crossplay_bookmarks.lua): KOReader's ReaderBookmark is
    -- what is wrapped, and it knows the star by the toolbar being the window on top when the page's bookmark is
    -- asked for. Rests on the toolbar's widget name, its close, and the call the star makes.
    ["kinda.toolbar_star"] = { plugin = "kinda", module = "kinda/toolbar", needs = { "show", "is_shown" }, lazy = true,
        text = { 'name = "kinda_toolbar"', "function Toolbar:close()", "ui.bookmark:onToggleBookmark(); self:refresh()" } },
    ["bookshelf.image_fallback"] = { plugin = "bookshelf", module = "lib/bookshelf_book_repository",
        needs = { "currentFilepath", "isBookFile" } },
    ["bookshelf.cache_drop"] = { plugin = "bookshelf", module = "lib/bookshelf_book_repository", lazy = true,
        needs = { "forgetBook", "invalidateWalkCache", "reloadLightMeta", "invalidateLightMeta", "invalidateBookCache",
                  "invalidateProgressCache" },
        also = { { module = "lib/bookshelf_scaled_cover_cache", needs = { "drop" } } } },
    -- The start menu's Reading streak card counts the days Reading Stats counts (crossplay_stats.lua
    -- installBookshelfStreak): Bookshelf hands out its modules through `get`, and the card makes its figures from the
    -- one list collectDays returns (Bookshelf 7; the versions before it kept the query inside queryStreak).
    ["bookshelf.streak"] = { plugin = "bookshelf", module = "lib/bookshelf_start_menu_modules", needs = { "get" },
        text_in = { ["micromodules/reading_streak"] = { "local function collectDays(conn, prev, now)",
            "_days = collectDays(conn, _days, os.time())", "return { list = list, max = max, top = top, full_at = full_at }" } } },
    ["bookshelf.settings_defaults"] = { plugin = "bookshelf", module = "lib/bookshelf_settings_store",
        needs = { "read", "save" }, text = { "show_close_msg" },
        text_in = { ["lib/bookshelf_page_wipe"] = { "start_menu_animation" } } },
    ["bookshelf.park"] = { plugin = "bookshelf", module = "lib/bookshelf_reader_park", needs = { "park" },
        text = { "_pre_read_rotation" } },
    ["bookshelf.start_menu_shortcuts"] = { plugin = "bookshelf", module = "lib/bookshelf_start_menu_model", needs = { "load", "save" } },
    ["bookshelf.start_menu_shortcuts_2"] = { plugin = "bookshelf", module = "lib/bookshelf_start_menu_model", needs = { "load", "save" } },
    ["bookshelf.start_menu_shortcuts_3"] = { plugin = "bookshelf", module = "lib/bookshelf_start_menu_model", needs = { "load", "save" } },
    ["bookshelf.start_menu_shortcuts_4"] = { plugin = "bookshelf", module = "lib/bookshelf_start_menu_model", needs = { "load", "save" } },
    ["bookshelf.start_menu_shortcuts_5"] = { plugin = "bookshelf", module = "lib/bookshelf_start_menu_model", needs = { "load", "save" } },
    ["bookshelf.start_menu_shortcuts_6"] = { plugin = "bookshelf", module = "lib/bookshelf_start_menu_model", needs = { "load", "save" } },
    -- The library corners (crossplay_corner.lua libraryOnTop) know Bookshelf's home by its widget's name and its
    -- rotation handler, and leave its row of tabs alone by the row's rectangle (`_chip_bar`, Corner.onShelfTabs);
    -- probed at their first use after Bookshelf has made its widget. The footer corners while the start menu is
    -- open use the widget's button rects and the menu's own fields (Corner.bookshelfStartMenuOnTop /
    -- onBookshelfStartMenuTap).
    ["bookshelf.library_corners"] = { plugin = "bookshelf", module = "lib/bookshelf_widget", lazy = true,
        needs = { "onSetRotationMode", "name=bookshelf" },
        text = { "self._chip_bar = ", "self._burger_dimen = btn.dimen", "self._micromod_dimen = btn.dimen",
            "function BookshelfWidget:_openMicroModulesFullscreen" },
        text_in = { ["lib/bookshelf_start_menu"] = { "self._root_region =", "self._root_rows", "function StartMenu:_close", "self.bw" } } },
    ["bookshelf.start_menu_paging"] = { plugin = "bookshelf", module = "lib/bookshelf_start_menu", needs = { "_reload" }, lazy = true,
        text = { "_root_pager", "_fly_page", "_flyout_for", "has_next", "has_prev", "on_next", "on_prev" } },
    -- The start menu opens on its first page, pages fill from the top and its pager arrows wrap
    -- (crossplay_shelf_tweaks.lua wraps init, _build, _pageSlice and _pagerRow): init seeds the page past the
    -- end ("open on the LAST page"), so the wrapper puts page 1 in its place on the first build of an open;
    -- Bookshelf tiles from the bottom (short remainder on page 1), so the wrapper slices from the top instead;
    -- the arrows past an end jump to the other end. Checked here because that seeding line, the bottom-tiling
    -- comment and the four functions are what it rests on.
    ["bookshelf.start_menu_first_page"] = { plugin = "bookshelf", module = "lib/bookshelf_start_menu",
        needs = { "init", "_build", "_pagerRow", "_pageSlice" },
        text = { "self._page     = #self._items", "self:_build()", "Pages are tiled from the BOTTOM" } },
    -- The start menu's modules are not switched off when nothing crashed (crossplay_shelf_tweaks.lua
    -- installStartMenuMark wraps open and onCloseWidget): one menu at a time, and a menu closed before its first
    -- paint clears Bookshelf's "open in progress" mark. Rests on the mark being armed where the menu is made and
    -- cleared behind `_open_painted` at its first paint, on `_live` naming the menu on screen, and on the
    -- breaker's endOpen.
    ["bookshelf.start_menu_mark"] = { plugin = "bookshelf", module = "lib/bookshelf_start_menu",
        needs = { "open", "onCloseWidget", "paintTo" },
        text = { "pcall(Breaker.armOpen, Store)", "pcall(Breaker.endOpen, Store)", "self._open_painted = true",
            "StartMenu._live = menu", "if StartMenu._live == self then StartMenu._live = nil end" },
        also = { { module = "lib/bookshelf_module_breaker", needs = { "armOpen", "endOpen", "openCrashed" } } } },
    -- One tap on a book in a list opens it (crossplay_shelf_tweaks.lua installListTapOpens wraps ListRow.new and
    -- gives a book row a copy of its options whose on_book_tap opens through BookshelfWidget:_openOnDoubleTap).
    -- Rests on the row handing a book's tap to opts.on_book_tap, on the widget's direct open and remote-record
    -- test, and on BookshelfWidget.live naming the shelf on screen.
    ["bookshelf.list_tap_opens"] = { plugin = "bookshelf", module = "lib/bookshelf_list_row", needs = { "new" },
        text = { "return opts.on_book_tap, opts.on_book_hold", "function row:onTap", "tap_cb == opts.on_book_tap" },
        text_in = { ["lib/bookshelf_widget"] = { "function BookshelfWidget:_openOnDoubleTap",
            "function BookshelfWidget:_isRemoteRecord", "BookshelfWidget.live = self", "bw._expanded" } } },
    -- What Bookshelf's shelves are set to, in the device log (crossplay_shelflog.lua): reads them, changes none.
    -- The layout line reads the cover grid's columns and rows from the settings store: the keys are checked in the
    -- widget that sizes the top panel by them.
    ["bookshelf.shelf_log"] = { plugin = "bookshelf", module = "lib/bookshelf_tab_model", needs = { "load" },
        also = { { module = "lib/bookshelf_settings_store", needs = { "read" } } },
        text_in = { ["lib/bookshelf_widget"] = { '"bookshelf_columns"', '"bookshelf_rows"', '"top_panel_rows_taken"' } } },
    ["amboss.list_status"] = { plugin = "bookshelf", module = "lib/bookshelf_list_row", needs = { "new" },
        text = { "local text_w = L.text_w", "group[#group + 1] = text_col", "local positioned = CenterContainer:new" } },
    -- Rads lessons get a series, so Recent stacks them (amboss_bookshelf.lua installRadsSeries): rests on both record
    -- builders passing a book's details through _withComicInfo before its series is read.
    ["amboss.rads_series"] = { plugin = "bookshelf", module = "lib/bookshelf_book_repository", needs = { "_withComicInfo" },
        text = { "info = Repo._withComicInfo(filepath, info)", "info = Repo._withComicInfo(fp, info or {})" } },
    ["amboss.tab_model"] = { plugin = "bookshelf", module = "lib/bookshelf_tab_model", needs = { "load", "save" } },
    ["amboss.start_menu"] = { plugin = "bookshelf", module = "lib/bookshelf_start_menu_model", needs = { "load", "save" } },
    ["amboss.module_kit"] = { plugin = "bookshelf", module = "lib/bookshelf_module_kit", needs = { "valueCard" } },
    -- The AMBOSS tab's style (amboss_bookshelf.lua applyViewDefault): the key a shelf's style is stored under and
    -- the Auto value are read from Bookshelf's own module, never written as literals.
    ["amboss.view_mode"] = { plugin = "bookshelf", module = "lib/bookshelf_view_mode",
        needs = { "CHIP_KEY:string", "AUTO:string", "chipOverride", "densityKeys" } },
    -- No module to load: the Bookshelf plugin object the file manager carries (checked where it registers).
    ["amboss.source_api"] = { plugin = "bookshelf", inline = true },
}

local NAMES = { kinda = "Kinda", bookshelf = "Bookshelf" }

local STATES = { ok = true, waiting = true, ["n/a"] = true, skipped = true }

Hooks.state = {} -- id -> { state, detail }
Hooks.order = {} -- ids, in the order they first reported
Hooks.failed = {} -- id -> true while this attempt found something missing (confirm() then keeps "skipped")
Hooks.plugins_dir = nil -- set by CrossPlay:init; else found from this file's own place

local function log(level, ...)
    local okl, logger = pcall(require, "logger")
    if okl and logger and logger[level] then logger[level](...) end
end

--- Forget everything reported so far (tests, to run an install function again with fresh state).
function Hooks.reset()
    Hooks.state, Hooks.order, Hooks.failed = {}, {}, {}
end

--- One hook reports its outcome. A line "CrossPlay HOOKS" is logged for a change of state or detail, and for the
-- first report when it is "skipped" or "waiting"; an "ok" or "n/a" that never changed is only counted.
function Hooks.note(id, state, detail)
    if not STATES[state] then
        detail = "unknown state " .. tostring(state) .. (detail and (": " .. detail) or "")
        state = "skipped"
    end
    local old = Hooks.state[id]
    if not old then table.insert(Hooks.order, id) end
    Hooks.state[id] = { state = state, detail = detail }
    local changed = old and (old.state ~= state or old.detail ~= detail)
    if changed or (not old and (state == "skipped" or state == "waiting")) then
        local text = "CrossPlay HOOKS " .. id .. " " .. state .. (detail and (": " .. detail) or "")
        if old and old.state ~= state then text = text .. " (was " .. old.state .. ")" end
        log(state == "skipped" and "warn" or "info", text)
    end
    return state
end

--- A hook finished installing: "ok", unless this attempt already found something missing.
function Hooks.confirm(id, detail)
    if Hooks.failed[id] then return Hooks.state[id] and Hooks.state[id].state end
    return Hooks.note(id, "ok", detail)
end

--- Is the plugin loaded in this KOReader (enabled, so its folder is on package.path)?
function Hooks.inUse(plugin)
    return package.path:find("/" .. plugin .. ".koplugin/?.lua", 1, true) ~= nil
end

local source_cache = {}

--- The source text of a module, for the name checks; nil when it cannot be found.
local function sourceOf(modname)
    local path = package.searchpath(modname, package.path)
    if not path then return nil end
    if source_cache[path] == nil then
        local fh = io.open(path, "rb")
        source_cache[path] = fh and (fh:read("*a") or "") or false
        if fh then fh:close() end
    end
    return source_cache[path] or nil
end

local function lookup(mod, path)
    local v = mod
    for part in path:gmatch("[^.]+") do
        if type(v) ~= "table" then return nil end
        v = v[part]
    end
    return v
end

--- What is missing from `mod` (module `modname`): "short.name" for each need that is not there.
local function missingNeeds(mod, modname, needs)
    local short, missing = modname:match("[^/]+$"), {}
    for _i, need in ipairs(needs or {}) do
        local path, text = need:match("^([^:=]+)=(.*)$")
        local want
        if not path then
            path, want = need:match("^([^:]+):?(.*)$")
            if want == "" then want = "function" end
        end
        local v = type(mod) == "table" and lookup(mod, path) or nil
        local ok
        if text then ok = v ~= nil and tostring(v) == text
        elseif want == "any" then ok = v ~= nil else ok = type(v) == want end
        if text then path = path .. "=" .. text end
        if not ok then missing[#missing + 1] = short .. "." .. path end
    end
    return missing
end

local function missingText(modname, names)
    local src, missing = sourceOf(modname), {}
    if not src then return missing end -- no source to read (a packed build): nothing to say
    for _i, name in ipairs(names or {}) do
        local any = type(name) == "table" and name or { name }
        local found = false
        for _j, n in ipairs(any) do found = found or src:find(n, 1, true) ~= nil end
        if not found then
            missing[#missing + 1] = '"' .. table.concat(any, '" or "') .. '" not in ' .. modname:match("[^/]+$")
        end
    end
    return missing
end

--- Loads (or finds) one module for a hook. Returns the module, or nil plus a state and detail to report.
local function findModule(modname, plugin, noload)
    local mod = package.loaded[modname]
    if mod ~= nil then return mod end
    if not Hooks.inUse(plugin) then return nil, "n/a", (NAMES[plugin] or plugin) .. " is not loaded" end
    if noload then return nil, "waiting", modname .. " is not loaded yet" end
    local ok, m = pcall(require, modname)
    if not ok then
        return nil, "skipped", modname:match("[^/]+$") .. " does not load (" .. tostring(m):match("^[^\n]*"):sub(1, 120) .. ")"
    end
    return m
end

--- The module hook `id` hooks into, after checking what it needs (SPECS). nil when the hook cannot attach; the
-- state is reported here ("n/a", "waiting" or "skipped"). A name missing from the module's source is reported as
-- "skipped" but the module is still returned, as the functions the hook calls are all there.
-- opts.load: load a lazy module too (the caller is about to use it). opts.idle = { state, detail }: what to
-- report instead of "waiting" when the module is not loaded (a one-time setup that is done needs nothing).
function Hooks.target(id, opts)
    opts = opts or {}
    local spec = Hooks.SPECS[id]
    if not spec or not spec.module then
        Hooks.note(id, "skipped", "no hook spec for " .. tostring(id))
        return nil
    end
    Hooks.failed[id] = nil
    local noload = opts.noload or (spec.lazy and not opts.load)
    local mod, state, detail = findModule(spec.module, spec.plugin, noload)
    if not mod then
        if state == "waiting" and opts.idle then state, detail = opts.idle[1], opts.idle[2] end
        if state == "skipped" then Hooks.failed[id] = true end
        Hooks.note(id, state, detail)
        return nil
    end
    local missing = missingNeeds(mod, spec.module, spec.needs)
    if #missing > 0 then
        Hooks.failed[id] = true
        Hooks.note(id, "skipped", table.concat(missing, ", ") .. " missing")
        return nil
    end
    local texts = missingText(spec.module, spec.text)
    for other, names in pairs(spec.text_in or {}) do
        for _i, t in ipairs(missingText(other, names)) do texts[#texts + 1] = t end
    end
    for _i, extra in ipairs(spec.also or {}) do
        local m2, st2, d2 = findModule(extra.module, spec.plugin, noload)
        if m2 then
            for _j, t in ipairs(missingNeeds(m2, extra.module, extra.needs)) do texts[#texts + 1] = t .. " missing" end
        elseif st2 == "skipped" then
            texts[#texts + 1] = d2
        end
    end
    if #texts > 0 then
        Hooks.failed[id] = true
        Hooks.note(id, "skipped", table.concat(texts, ", "))
    end
    return mod
end

--- Look at a hook that has no install function of its own (it works through the module at the time it is used),
-- and report it ("ok" when everything it needs is there). Returns the module.
function Hooks.probe(id, opts)
    local mod = Hooks.target(id, opts)
    if mod then Hooks.confirm(id) end
    return mod
end

--- Probe every hook with a lazy module (not loaded by CrossPlay at start): "waiting" until it loads.
function Hooks.probeLazy()
    local ids = {}
    for id, spec in pairs(Hooks.SPECS) do
        if spec.lazy then ids[#ids + 1] = id end
    end
    table.sort(ids)
    for _i, id in ipairs(ids) do pcall(Hooks.probe, id) end
end

--- "hooks=ok (9 ok, 2 n/a)", or "hooks=skipped: id (what is missing), id2 (...)".
function Hooks.summary()
    local counts, skipped = { ok = 0, waiting = 0, ["n/a"] = 0 }, {}
    for _i, id in ipairs(Hooks.order) do
        local s = Hooks.state[id]
        if s.state == "skipped" then
            skipped[#skipped + 1] = id .. " (" .. (s.detail or "?") .. ")"
        else
            counts[s.state] = counts[s.state] + 1
        end
    end
    if #skipped > 0 then return "hooks=skipped: " .. table.concat(skipped, ", ") end
    local parts = {}
    for _i, st in ipairs({ "ok", "waiting", "n/a" }) do
        if counts[st] > 0 then parts[#parts + 1] = counts[st] .. " " .. st end
    end
    return "hooks=ok" .. (#parts > 0 and (" (" .. table.concat(parts, ", ") .. ")") or " (none reported yet)")
end

--- The ids that are skipped now, with their detail: { { id, detail }, ... }.
function Hooks.skipped()
    local out = {}
    for _i, id in ipairs(Hooks.order) do
        local s = Hooks.state[id]
        if s.state == "skipped" then out[#out + 1] = { id = id, detail = s.detail } end
    end
    return out
end

--- The same, for the About box: the summary, then one line for each skipped hook.
function Hooks.describe()
    local text = Hooks.summary():gsub("^hooks=", "")
    local lines = {}
    for _i, s in ipairs(Hooks.skipped()) do lines[#lines + 1] = "  " .. s.id .. ": " .. (s.detail or "?") end
    if #lines > 0 then text = "skipped (CrossPlay's wrappers for these are off)\n" .. table.concat(lines, "\n") end
    return text
end

local function metaVersion(dir)
    local okU, Updater = pcall(require, "crossplay_updater")
    if okU and type(Updater) == "table" and Updater.metaVersion then return Updater.metaVersion(dir) end
    return nil
end

--- The folder the plugins live in: set by CrossPlay:init, else the folder this file sits in, one level up.
function Hooks.pluginsDir()
    if Hooks.plugins_dir then return Hooks.plugins_dir end
    local src = debug.getinfo(1, "S").source or ""
    return src:match("^@(.*)/[^/]+%.koplugin/[^/]+%.lua$")
end

--- "kinda 2.8.1, bookshelf 7.1.0 (pinned 7.0.2)": the third-party plugins installed, with the version in each
-- folder's _meta.lua; a copy that updated itself (or is older) names the version CrossPlay pins.
-- Folders: the pinned ones, and any other folder carrying the .crossplay-thirdparty marker.
function Hooks.versions(dir)
    dir = dir or Hooks.pluginsDir()
    if not dir then return "unknown" end
    local lfs = require("libs/libkoreader-lfs")
    local Updater = require("crossplay_updater")
    local list, seen = {}, {}
    for _i, p in ipairs(Hooks.PINNED) do
        list[#list + 1] = p
        seen[p.folder] = true
    end
    if lfs.attributes(dir, "mode") == "directory" then
        local extra = {}
        for entry in lfs.dir(dir) do
            if entry:match("%.koplugin$") and not seen[entry]
                and lfs.attributes(dir .. "/" .. entry .. "/" .. Hooks.MARKER, "mode") == "file" then
                extra[#extra + 1] = entry
            end
        end
        table.sort(extra)
        for _i, entry in ipairs(extra) do list[#list + 1] = { folder = entry, name = entry:gsub("%.koplugin$", "") } end
    end
    local out = {}
    for _i, p in ipairs(list) do
        local live = dir .. "/" .. p.folder
        if lfs.attributes(live .. "/main.lua", "mode") == "file" then
            local have = metaVersion(live)
            local text = p.name .. " " .. (have or "?")
            if have and p.version and have ~= p.version then
                text = text .. " (pinned " .. p.version .. (Updater.newer(have, p.version) and "" or ", older") .. ")"
            end
            out[#out + 1] = text
        end
    end
    return #out > 0 and table.concat(out, ", ") or "none"
end

return Hooks