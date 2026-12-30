-- Hook health: every CrossPlay hook into Kinda and Bookshelf reports what happened (crossplay_hooks.lua), the start
-- line and the About box carry it, and a change upstream shows up as a named "skipped" hook.
--   KO_EXTRA_PLUGINS="<kinda.koplugin> <bookshelf.koplugin>" \
--     tools/crossplay/headless/run.sh tools/crossplay/headless/hooks_health_test.lua SHOTS 120
-- Default: the plugins pinned in tools/crossplay/thirdparty.txt (tools/crossplay/thirdparty.sh unpacks them).
-- With CROSSPLAY_THIRDPARTY_OVERRIDE_DIR set (the weekly upstream job, .github/workflows/crossplay-upstream-plugins.yml)
-- the plugins are the newest upstream releases: the versions line and hook summary are printed, and any skipped hook
-- fails the run.
--
-- The checks, in order: the registry's own rules; the pinned versions table against thirdparty.txt; a fresh start of
-- CrossPlay's init (start line, every hook reported and ok, About); then, for each hook, the module it hooks into
-- with one thing taken away: the summary must name exactly that hook with what is missing.
local UIManager = require("ui/uimanager")
local logger = require("logger")
local lfs = require("libs/libkoreader-lfs")
local FM = require("apps/filemanager/filemanager")

local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-70s %s %s\n", name, ok and "PASS" or "FAIL", ok and "" or tostring(extra or "")))
    if not ok then failed = failed + 1 end
end
local function say(text) io.stderr:write("HOOKS HEALTH " .. text .. "\n") end

local override = os.getenv("CROSSPLAY_THIRDPARTY_OVERRIDE_DIR")
if override == "" then override = nil end

--- Runs fn with logger.info and logger.warn captured; returns the captured lines.
local function capture(fn)
    local lines = {}
    local oi, ow = logger.info, logger.warn
    local function take(...)
        local t = { ... }
        for i = 1, #t do t[i] = tostring(t[i]) end
        lines[#lines + 1] = table.concat(t, " ")
    end
    logger.info = function(...) take(...) return oi(...) end
    logger.warn = function(...) take(...) return ow(...) end
    local ok, err = pcall(fn)
    logger.info, logger.warn = oi, ow
    if not ok then check("capture: no error", false, err) end
    return lines
end
local function hasLine(lines, needle)
    for _i, l in ipairs(lines) do if l:find(needle, 1, true) then return l end end
end

--- A shallow copy of a loaded module with some fields taken away (what an upstream release that renamed them looks like).
local function without(name, drop, dropDefaults)
    local real = package.loaded[name] or require(name)
    local c = {}
    for k, v in pairs(real) do c[k] = v end
    setmetatable(c, getmetatable(real))
    for _i, f in ipairs(drop or {}) do c[f] = nil end
    if dropDefaults then
        local d = {}
        for k, v in pairs(real.DEFAULTS) do d[k] = v end
        for _i, f in ipairs(dropDefaults) do d[f] = nil end
        c.DEFAULTS = d
    end
    return c
end

UIManager:scheduleIn(1.5, function()
    local Hooks = require("crossplay_hooks")
    local Updater = require("crossplay_updater")
    local KindaFix = require("crossplay_kinda")
    local Books = require("crossplay_books")
    local OneStats = require("crossplay_stats")
    local ShelfTweaks = require("crossplay_shelf_tweaks")
    local Home = require("crossplay_home")
    local fm = FM.instance
    local root = os.getenv("CROSSPLAY_ROOT") or "."

    ----------------------------------------------------------------------------------------------------
    -- 1. The registry's own rules
    ----------------------------------------------------------------------------------------------------
    local saved_state = { Hooks.state, Hooks.order, Hooks.failed }
    Hooks.reset()
    check("empty registry: hooks=ok, nothing reported yet", Hooks.summary() == "hooks=ok (none reported yet)", Hooks.summary())
    Hooks.note("a.one", "ok")
    Hooks.note("a.two", "ok")
    Hooks.note("b.three", "n/a", "not loaded")
    Hooks.note("b.four", "waiting", "later")
    check("ok, waiting and n/a only: hooks=ok with counts", Hooks.summary() == "hooks=ok (2 ok, 1 waiting, 1 n/a)", Hooks.summary())
    local lines = capture(function() Hooks.note("c.five", "skipped", "five.go missing") end)
    check("skipped: hooks=skipped: id (detail)", Hooks.summary() == "hooks=skipped: c.five (five.go missing)", Hooks.summary())
    check("skipped: one HOOKS line in the log", hasLine(lines, "CrossPlay HOOKS c.five skipped: five.go missing") ~= nil, table.concat(lines, "|"))
    Hooks.note("d.six", "skipped", "six.x, six.y missing")
    check("two skipped: comma separated, in the order reported",
        Hooks.summary() == "hooks=skipped: c.five (five.go missing), d.six (six.x, six.y missing)", Hooks.summary())
    check("describe names each skipped hook", (Hooks.describe():find("c.five: five.go missing", 1, true) ~= nil)
        and (Hooks.describe():find("d.six: six.x, six.y missing", 1, true) ~= nil), Hooks.describe())
    lines = capture(function() Hooks.note("c.five", "skipped", "five.go missing") end)
    check("the same report again logs nothing", #lines == 0, table.concat(lines, "|"))
    lines = capture(function() Hooks.note("b.four", "ok") end)
    check("waiting to ok logs one line with the old state", hasLine(lines, "CrossPlay HOOKS b.four ok (was waiting)") ~= nil, table.concat(lines, "|"))
    lines = capture(function() Hooks.note("c.five", "ok") end)
    check("skipped to ok logs one line", hasLine(lines, "CrossPlay HOOKS c.five ok (was skipped)") ~= nil, table.concat(lines, "|"))
    Hooks.reset()
    Hooks.note("e.seven", "bogus")
    check("an unknown state counts as skipped", #Hooks.skipped() == 1, Hooks.summary())
    Hooks.reset()
    Hooks.state, Hooks.order, Hooks.failed = saved_state[1], saved_state[2], saved_state[3]

    ----------------------------------------------------------------------------------------------------
    -- 2. Versions: the pinned table against thirdparty.txt, and what the installed folders say
    ----------------------------------------------------------------------------------------------------
    local pinned_file = {}
    do
        local fh = io.open(root .. "/tools/crossplay/thirdparty.txt", "r")
        check("tools/crossplay/thirdparty.txt is readable", fh ~= nil)
        for line in (fh and fh:lines() or function() end) do
            if not line:match("^%s*#") then
                local folder, _repo, tag = line:match("^(%S+)%s+(%S+)%s+(%S+)")
                if folder then pinned_file[folder] = tag:gsub("^v", "") end
            end
        end
        if fh then fh:close() end
    end
    local table_ok, why = true, nil
    for _i, p in ipairs(Hooks.PINNED) do
        if pinned_file[p.folder] ~= p.version then table_ok, why = false, p.folder .. " table " .. p.version .. " file " .. tostring(pinned_file[p.folder]) end
    end
    local n_table, n_file = #Hooks.PINNED, 0
    for _ in pairs(pinned_file) do n_file = n_file + 1 end
    check("pinned versions table matches thirdparty.txt", table_ok and n_table == n_file and n_file > 0, why or (n_table .. " vs " .. n_file))

    -- A made-up plugins folder: a copy that updated itself, an older one, a marked one outside the table, an unmarked stranger.
    do
        local tmp = os.getenv("KO_SHOTS") .. "/versions-fixture"
        os.execute("rm -rf '" .. tmp .. "' && mkdir -p '" .. tmp .. "'")
        local function plugin(folder, version, marked)
            os.execute("mkdir -p '" .. tmp .. "/" .. folder .. "'")
            local fh = io.open(tmp .. "/" .. folder .. "/main.lua", "w") fh:write("return {}\n") fh:close()
            fh = io.open(tmp .. "/" .. folder .. "/_meta.lua", "w") fh:write('return {\n    version = "' .. version .. '",\n}\n') fh:close()
            if marked then fh = io.open(tmp .. "/" .. folder .. "/" .. Hooks.MARKER, "w") fh:write("x y\n") fh:close() end
        end
        local pk, pb = Hooks.PINNED[1], Hooks.PINNED[2]
        plugin(pk.folder, pk.version, true)
        plugin(pb.folder, "99.1.0", true)
        plugin("extra.koplugin", "1.0", true)
        plugin("stranger.koplugin", "3.0", false)
        local want = pk.name .. " " .. pk.version .. ", " .. pb.name .. " 99.1.0 (pinned " .. pb.version .. "), extra 1.0"
        check("versions: pinned as is, self-updated marked, marked extra listed, stranger left out", Hooks.versions(tmp) == want, Hooks.versions(tmp))
        plugin(pb.folder, "0.0.1", true)
        check("versions: an older copy says so", Hooks.versions(tmp):find(pb.name .. " 0.0.1 (pinned " .. pb.version .. ", older)", 1, true) ~= nil, Hooks.versions(tmp))
        os.execute("rm -rf '" .. tmp .. "'")
        check("versions: an empty folder says none", Hooks.versions(os.getenv("KO_SHOTS")) == "none", Hooks.versions(os.getenv("KO_SHOTS")))
    end

    -- The folders this run loaded: the pinned versions, or (upstream job) the ones in the override folder.
    local live = Hooks.versions(fm.crossplay:pluginsDir())
    say("versions: " .. live)
    check("Kinda is loaded (the test needs it)", Hooks.inUse("kinda"))
    check("Bookshelf is loaded (the test needs it)", Hooks.inUse("bookshelf"))
    for _i, p in ipairs(Hooks.PINNED) do
        local dir = fm.crossplay:pluginsDir() .. "/" .. p.folder
        if lfs.attributes(dir .. "/main.lua", "mode") == "file" then
            local have = Updater.metaVersion(dir)
            local entry = live:match(p.name .. " ([^,]+)")
            if override then
                check(p.name .. ": the upstream copy is in use, " .. tostring(have), entry ~= nil and entry:find(have, 1, true) == 1, entry)
                if have ~= p.version then
                    check(p.name .. ": a copy that differs from the pin says (pinned " .. p.version .. ")", entry:find("(pinned " .. p.version, 1, true) ~= nil, entry)
                end
            else
                check(p.name .. ": installed version is the pinned " .. p.version, have == p.version and entry == p.version, tostring(have) .. " / " .. tostring(entry))
            end
        end
    end

    ----------------------------------------------------------------------------------------------------
    -- 3. A start of CrossPlay's init: the start line, every hook reported, About
    ----------------------------------------------------------------------------------------------------
    local cls = getmetatable(fm.crossplay).__index
    local flag_keys = { "start_with", "crossplay_shelf_tweaks_rev", "crossplay_bookshelf_shortcuts",
        "crossplay_bookshelf_shortcuts_rev", "amboss_bookshelf_setup_v1", "amboss_bookshelf_setup_v2" }
    local saved = {}
    for _i, k in ipairs(flag_keys) do saved[k] = G_reader_settings:readSetting(k) end
    -- The Verta's rules for the Bookshelf hooks, through the device table (crossplay_device.lua) the plugins ask:
    -- only the capabilities those hooks hang on, so the rest of init stays on the emulator's rules.
    local Caps = require("crossplay_device")
    local real_has = Caps.has
    local VERTA_HOOK_CAPS = { disable_wipe_anim = true, shelf_follows_rotation = true, list_tap_opens = true }
    local function asVerta(on)
        Caps.has = on and function(name, D)
            if VERTA_HOOK_CAPS[name] then return true end
            return real_has(name, D)
        end or real_has
    end
    local function freshFlags()
        G_reader_settings:saveSetting("start_with", "bookshelf") -- so the current-book fallback applies
        G_reader_settings:saveSetting("crossplay_shelf_tweaks_rev", 0)
        G_reader_settings:saveSetting("crossplay_bookshelf_shortcuts", nil)
        G_reader_settings:saveSetting("crossplay_bookshelf_shortcuts_rev", nil)
        G_reader_settings:saveSetting("amboss_bookshelf_setup_v1", nil)
        G_reader_settings:saveSetting("amboss_bookshelf_setup_v2", nil)
    end
    local function restoreFlags()
        for _i, k in ipairs(flag_keys) do G_reader_settings:saveSetting(k, saved[k]) end
    end

    -- The same init a start runs, on the Verta's rules (the checks that name the device are the ones stubbed).
    Hooks.reset()
    freshFlags()
    asVerta(true)
    cls.start_logged = nil
    lines = capture(function() fm.crossplay:init() end)
    local BS = require("amboss_bookshelf")
    -- Amboss registers with Bookshelf in its own init (and again on the next tick); do that part and its render here.
    BS.register(fm)
    local due = require("bookshelf_modules/amboss_due")
    pcall(due.render, { width = 400, scale_pct = 100 })
    asVerta(false)
    restoreFlags()

    local start = hasLine(lines, "CrossPlay: start plugins=")
    check("start line is written", start ~= nil, table.concat(lines, "|"):sub(1, 300))
    start = start or ""
    -- The watcher on the server reads the start line with this pattern: it must keep matching.
    check("start line: the beginning is unchanged (plugins= koreader=)", start:match("CrossPlay: start plugins=(%S+) koreader=(%S+) ") ~= nil, start)
    check("start line: model= ... keyboard= colemak= still before the new fields",
        start:match("CrossPlay: start plugins=%S+ koreader=%S+ model=.- keyboard=%S+ colemak=%S+ thirdparty=") ~= nil, start)
    check("start line: ends with thirdparty=<versions> hooks=<summary>",
        start:match(" thirdparty=.- hooks=[^\n]*$") ~= nil and start:find("thirdparty=" .. live .. " hooks=", 1, true) ~= nil, start)
    say("start line: " .. start:match("colemak=%S+ (thirdparty=.*)$") or start)
    local sum = Hooks.summary()
    local at_start = start:match(" (hooks=.*)$") or ""
    local counted, wanted = 0, 0
    for n in at_start:gmatch("(%d+) [%a/]+") do counted = counted + tonumber(n) end
    for id in pairs(Hooks.SPECS) do if not id:match("^amboss%.") then wanted = wanted + 1 end end
    check("start line: counts every hook of that init (Amboss's own report later)", counted >= wanted and wanted > 0, at_start)
    say("hooks now: " .. sum)
    local sk = Hooks.skipped()
    local names = {}
    for _i, s in ipairs(sk) do names[#names + 1] = s.id .. " (" .. tostring(s.detail) .. ")" end
    check("the hooks of a fresh init: none skipped" .. (override and " (upstream copies)" or ""), #sk == 0, table.concat(names, ", "))
    check("the summary starts hooks=ok when nothing is skipped", #sk > 0 or sum:find("^hooks=ok") ~= nil, sum)
    -- Every hook in the registry reported, and with both plugins loaded each one is "ok" (lazy ones were loaded for it).
    for _i, id in ipairs(Hooks.order) do Hooks.failed[id] = nil end
    for id, spec in pairs(Hooks.SPECS) do
        if spec.lazy then Hooks.probe(id, { load = true }) end
    end
    local ids = {}
    for id in pairs(Hooks.SPECS) do ids[#ids + 1] = id end
    table.sort(ids)
    local not_ok = {}
    for _i, id in ipairs(ids) do
        local s = Hooks.state[id]
        if not s then
            not_ok[#not_ok + 1] = id .. " never reported"
        elseif s.state ~= "ok" then
            not_ok[#not_ok + 1] = id .. " " .. s.state .. " (" .. tostring(s.detail) .. ")"
        end
    end
    check("all " .. #ids .. " hooks reported, and each is ok with Kinda and Bookshelf loaded", #not_ok == 0, table.concat(not_ok, "; "))
    check("... summary is hooks=ok", Hooks.summary():find("^hooks=ok") ~= nil, Hooks.summary())
    say("every hook: " .. Hooks.summary())
    -- The library corners probe their hook themselves, at their first use once Bookshelf's widget module is loaded.
    do
        local Corner = require("crossplay_corner")
        Hooks.state["bookshelf.library_corners"] = { state = "waiting", detail = "reset by the test" }
        Corner.bs_probed = nil
        Corner.libraryOnTop()
        local s = Hooks.state["bookshelf.library_corners"]
        check("library corners: probed at first use, ok on this Bookshelf", s.state == "ok", s.state .. " " .. tostring(s.detail))
        Hooks.state["bookshelf.library_corners"] = { state = "waiting", detail = "reset by the test" }
        Corner.libraryOnTop()
        check("... and only once per start", Hooks.state["bookshelf.library_corners"].state == "waiting")
        Hooks.probe("bookshelf.library_corners")
    end

    local About
    fm.crossplay:showAbout()
    local top = UIManager._window_stack[#UIManager._window_stack].widget
    About = top and top.text or ""
    check("About shows the third-party versions", About:find("Third-party plugins: " .. live, 1, true) ~= nil, About)
    check("About shows the live hook summary", About:find("Hooks into them: " .. Hooks.describe(), 1, true) ~= nil, About)
    say("About: " .. About:match("Third%-party plugins:.*$"):gsub("\n", " | "))
    UIManager:close(top)
    Hooks.failed["kinda.control_centre"] = true
    Hooks.note("kinda.control_centre", "skipped", "control_centre.show missing")
    fm.crossplay:showAbout()
    top = UIManager._window_stack[#UIManager._window_stack].widget
    About = top and top.text or ""
    check("About names a skipped hook and what is missing", About:find("kinda.control_centre: control_centre.show missing", 1, true) ~= nil, About)
    UIManager:close(top)
    Hooks.failed["kinda.control_centre"] = nil
    KindaFix.installControlCentre()
    check("... and it is ok again once the module is whole", Hooks.state["kinda.control_centre"].state == "ok")

    ----------------------------------------------------------------------------------------------------
    -- 4. Upstream drift: one thing taken away from the module, then the hook's own install function runs again
    ----------------------------------------------------------------------------------------------------
    local function loaded(name) return package.loaded[name] or require(name) end
    local verta = { model = "PB635" }
    local real_add = Home.addBookshelfShortcuts

    -- Kinda's Settings page as Kinda ships it, so a case can tell whether CrossPlay wrapped its show.
    local unwrapped_sp = without("kinda/settings_page", { "crossplay_wrapped" })
    unwrapped_sp.show = unwrapped_sp.crossplay_orig_show or unwrapped_sp.show
    local kinda_show = unwrapped_sp.show

    -- Each case: the hook id, what to swap into package.loaded (name -> stub), what runs the hook, what the summary says.
    local cases = {
        { id = "kinda.control_centre", mods = { ["kinda/control_centre"] = without("kinda/control_centre", { "show" }) },
            run = function() KindaFix.installControlCentre() end, want = "control_centre.show missing" },
        { id = "kinda.control_centre", label = "(is_shown)", mods = { ["kinda/control_centre"] = without("kinda/control_centre", { "is_shown" }) },
            run = function() KindaFix.installControlCentre() end, want = "control_centre.is_shown missing" },
        { id = "kinda.settings_row", mods = { ["kinda/settings_page"] = without("kinda/settings_page", { "is_shown" }) },
            run = function() KindaFix.installSettingsRow() end, want = "settings_page.is_shown missing" },
        -- Kinda renames the list of a row's entries again (`refs`, then `parts`): a row it cannot read must not be
        -- added, as the tap on it ends KOReader (Kinda 2.8.0 with CrossPlay 0.5.27).
        { id = "kinda.settings_row", label = "(row entries renamed)", mods = { ["kinda/settings_page"] = unwrapped_sp },
            pre = function() Hooks.SPECS["kinda.settings_row"].text[5] = { "_no_refs_", "_no_parts_" } end,
            post = function() Hooks.SPECS["kinda.settings_row"].text[5] = { "row.refs", "cat.parts" } end,
            run = function() KindaFix.installSettingsRow() end, want = '"_no_refs_" or "_no_parts_" not in settings_page' },
        { id = "kinda.home", mods = { ["kinda/home"] = without("kinda/home", { "show" }) },
            run = function() KindaFix.installHomeUnderApps() end, want = "home.show missing" },
        { id = "kinda.before_you_go", mods = { ["kinda/before_you_go"] = without("kinda/before_you_go", { "show" }) },
            run = function() Books.installBeforeYouGo() end, want = "before_you_go.show missing" },
        { id = "kinda.lock_screen", mods = { ["kinda/settings"] = without("kinda/settings", {}, { "lock_screen" }) },
            run = function() KindaFix.probeSettings() end, want = "settings.DEFAULTS.lock_screen missing" },
        { id = "kinda.settings_keys", mods = { ["kinda/settings"] = without("kinda/settings", {}, { "store_annas", "ui_size" }) },
            run = function() KindaFix.probeSettings() end, want = "settings.DEFAULTS.ui_size, settings.DEFAULTS.store_annas missing", unordered = true },
        { id = "kinda.home_nav", mods = { ["kinda/home"] = without("kinda/home", { "close" }) },
            run = function() Hooks.probe("kinda.home_nav", { load = true }) end, want = "home.close missing" },
        { id = "kinda.layout", mods = { ["kinda/layout"] = without("kinda/layout", { "check" }) },
            run = function() KindaFix.installLayoutKeep() end, want = "layout.check missing" },
        { id = "bookshelf.image_fallback", mods = { ["lib/bookshelf_book_repository"] = without("lib/bookshelf_book_repository", { "currentFilepath" }) },
            pre = function() G_reader_settings:saveSetting("start_with", "bookshelf") end,
            run = function() Books.installBookshelfFallback() end, want = "bookshelf_book_repository.currentFilepath missing" },
        { id = "bookshelf.cache_drop", mods = { ["lib/bookshelf_book_repository"] = without("lib/bookshelf_book_repository", { "forgetBook" }) },
            run = function() Hooks.probe("bookshelf.cache_drop") end, want = "bookshelf_book_repository.forgetBook missing" },
        { id = "bookshelf.cache_drop", label = "(cover cache)", mods = { ["lib/bookshelf_scaled_cover_cache"] = without("lib/bookshelf_scaled_cover_cache", { "drop" }) },
            run = function() Hooks.probe("bookshelf.cache_drop") end, want = "bookshelf_scaled_cover_cache.drop missing" },
        { id = "bookshelf.settings_defaults", mods = { ["lib/bookshelf_settings_store"] = without("lib/bookshelf_settings_store", { "save" }) },
            pre = function() G_reader_settings:saveSetting("crossplay_shelf_tweaks_rev", 0) asVerta(true) end, post = function() asVerta(false) end,
            run = function() ShelfTweaks.install(verta) end, want = "bookshelf_settings_store.save missing" },
        { id = "bookshelf.park", mods = { ["lib/bookshelf_reader_park"] = without("lib/bookshelf_reader_park", { "park" }) },
            pre = function() asVerta(true) end, post = function() asVerta(false) end,
            run = function() ShelfTweaks.installPark(verta) end, want = "bookshelf_reader_park.park missing" },
        { id = "bookshelf.start_menu_shortcuts", mods = { ["lib/bookshelf_start_menu_model"] = without("lib/bookshelf_start_menu_model", { "load" }) },
            pre = function() G_reader_settings:saveSetting("crossplay_bookshelf_shortcuts", nil) end,
            run = function() Home.addBookshelfShortcuts() end, want = "bookshelf_start_menu_model.load missing" },
        { id = "bookshelf.start_menu_shortcuts_2", mods = { ["lib/bookshelf_start_menu_model"] = without("lib/bookshelf_start_menu_model", { "save" }) },
            pre = function() G_reader_settings:saveSetting("crossplay_bookshelf_shortcuts_rev", 1) end,
            run = function() Home.addBookshelfShortcuts2() end, want = "bookshelf_start_menu_model.save missing" },
        { id = "bookshelf.start_menu_shortcuts_3", mods = { ["lib/bookshelf_start_menu_model"] = without("lib/bookshelf_start_menu_model", { "load", "save" }) },
            pre = function() G_reader_settings:saveSetting("crossplay_bookshelf_shortcuts_rev", 2) end,
            run = function() Home.addBookshelfShortcuts3() end, want = "bookshelf_start_menu_model.load, bookshelf_start_menu_model.save missing" },
        { id = "bookshelf.start_menu_shortcuts_4", mods = { ["lib/bookshelf_start_menu_model"] = without("lib/bookshelf_start_menu_model", { "save" }) },
            pre = function() G_reader_settings:saveSetting("crossplay_bookshelf_shortcuts_rev", 3) end,
            run = function() Home.addBookshelfShortcuts4() end, want = "bookshelf_start_menu_model.save missing" },
        { id = "bookshelf.start_menu_shortcuts_5", mods = { ["lib/bookshelf_start_menu_model"] = without("lib/bookshelf_start_menu_model", { "save" }) },
            pre = function() G_reader_settings:saveSetting("crossplay_bookshelf_shortcuts_rev", 4) end,
            run = function() Home.addBookshelfShortcuts5() end, want = "bookshelf_start_menu_model.save missing" },
        { id = "bookshelf.start_menu_shortcuts_6", mods = { ["lib/bookshelf_start_menu_model"] = without("lib/bookshelf_start_menu_model", { "load" }) },
            pre = function() G_reader_settings:saveSetting("crossplay_bookshelf_shortcuts_rev", 5) end,
            run = function() Home.addBookshelfShortcuts6() end, want = "bookshelf_start_menu_model.load missing" },
        { id = "bookshelf.streak", mods = { ["lib/bookshelf_start_menu_modules"] = without("lib/bookshelf_start_menu_modules", { "get" }) },
            run = function() OneStats.installBookshelfStreak() end, want = "bookshelf_start_menu_modules.get missing" },
        { id = "bookshelf.streak", label = "(source name)", mods = {},
            pre = function() table.insert(Hooks.SPECS["bookshelf.streak"].text_in["micromodules/reading_streak"], "_no_such_count_") end,
            post = function() table.remove(Hooks.SPECS["bookshelf.streak"].text_in["micromodules/reading_streak"]) end,
            run = function() OneStats.installBookshelfStreak() end, want = '"_no_such_count_" not in reading_streak' },
        { id = "bookshelf.shelf_log", mods = { ["lib/bookshelf_tab_model"] = without("lib/bookshelf_tab_model", { "load" }) },
            run = function() require("crossplay_shelflog").log("start") end, want = "bookshelf_tab_model.load missing" },
        { id = "bookshelf.start_menu_first_page", mods = { ["lib/bookshelf_start_menu"] = without("lib/bookshelf_start_menu", { "_build" }) },
            pre = function() asVerta(true) end, post = function() asVerta(false) end,
            run = function() ShelfTweaks.installStartMenuFirstPage({ model = "PB635" }) end, want = "bookshelf_start_menu._build missing" },
        -- The start menu's "open in progress" mark (crossplay_shelf_tweaks.lua installStartMenuMark): its close
        -- handler is gone, or the breaker no longer clears the mark by that name.
        { id = "bookshelf.start_menu_mark", mods = { ["lib/bookshelf_start_menu"] = without("lib/bookshelf_start_menu", { "onCloseWidget" }) },
            run = function() ShelfTweaks.installStartMenuMark() end, want = "bookshelf_start_menu.onCloseWidget missing" },
        { id = "bookshelf.start_menu_mark", label = "(breaker)", mods = { ["lib/bookshelf_module_breaker"] = without("lib/bookshelf_module_breaker", { "endOpen" }) },
            run = function() ShelfTweaks.installStartMenuMark() end, want = "bookshelf_module_breaker.endOpen missing" },
        { id = "bookshelf.list_tap_opens", mods = { ["lib/bookshelf_list_row"] = without("lib/bookshelf_list_row", { "new" }) },
            pre = function() asVerta(true) end, post = function() asVerta(false) end,
            run = function() ShelfTweaks.installListTapOpens({ model = "PB635" }) end, want = "bookshelf_list_row.new missing" },
        -- Bookshelf stops handing a book row's tap to opts.on_book_tap: the copy's tap would never be asked.
        { id = "bookshelf.list_tap_opens", label = "(tap dispatch renamed)", mods = {},
            pre = function() Hooks.SPECS["bookshelf.list_tap_opens"].text[1] = "return opts.on_item_tap, opts.on_book_hold" end,
            post = function() Hooks.SPECS["bookshelf.list_tap_opens"].text[1] = "return opts.on_book_tap, opts.on_book_hold" end,
            run = function() Hooks.probe("bookshelf.list_tap_opens", { load = true }) end,
            want = '"return opts.on_item_tap, opts.on_book_hold" not in bookshelf_list_row' },
        { id = "bookshelf.library_corners", mods = { ["lib/bookshelf_widget"] = without("lib/bookshelf_widget", { "onSetRotationMode" }) },
            run = function() Hooks.probe("bookshelf.library_corners", { load = true }) end, want = "bookshelf_widget.onSetRotationMode missing" },
        { id = "bookshelf.library_corners", label = "(widget renamed)", mods = { ["lib/bookshelf_widget"] = (function()
                local w = without("lib/bookshelf_widget", {}) w.name = "bookshelf_home" return w end)() },
            run = function() Hooks.probe("bookshelf.library_corners", { load = true }) end, want = "bookshelf_widget.name=bookshelf missing" },
        -- Bookshelf renames its row of tabs: the corners could no longer leave it alone (Corner.onShelfTabs).
        { id = "bookshelf.library_corners", label = "(tab row renamed)", mods = {},
            pre = function() Hooks.SPECS["bookshelf.library_corners"].text[1] = "self._tab_row = " end,
            post = function() Hooks.SPECS["bookshelf.library_corners"].text[1] = "self._chip_bar = " end,
            run = function() Hooks.probe("bookshelf.library_corners", { load = true }) end, want = '"self._tab_row = " not in bookshelf_widget' },
        { id = "bookshelf.start_menu_paging", mods = { ["lib/bookshelf_start_menu"] = without("lib/bookshelf_start_menu", { "_reload" }) },
            run = function() Hooks.probe("bookshelf.start_menu_paging", { load = true }) end, want = "bookshelf_start_menu._reload missing" },
        { id = "amboss.tab_model", mods = { ["lib/bookshelf_tab_model"] = without("lib/bookshelf_tab_model", { "save" }) },
            pre = function() G_reader_settings:saveSetting("amboss_bookshelf_setup_v1", nil) end,
            run = function() BS.applyOneTimeSetup() end, want = "bookshelf_tab_model.save missing" },
        { id = "amboss.start_menu", mods = { ["lib/bookshelf_start_menu_model"] = without("lib/bookshelf_start_menu_model", { "load" }) },
            pre = function()
                G_reader_settings:saveSetting("amboss_bookshelf_setup_v1", nil)
                -- Only the Amboss hook is under test: CrossPlay's own batch (it reaches the same module) stays out of it.
                Home.addBookshelfShortcuts = function() return false end
            end, post = function() Home.addBookshelfShortcuts = real_add end,
            run = function() BS.applyOneTimeSetup() end, want = "bookshelf_start_menu_model.load missing" },
        { id = "amboss.module_kit", mods = { ["lib/bookshelf_module_kit"] = without("lib/bookshelf_module_kit", { "valueCard" }) },
            run = function() due.render({ width = 400, scale_pct = 100 }) end, want = "bookshelf_module_kit.valueCard missing" },
        -- Bookshelf renames the key a shelf's style is stored under: the AMBOSS tab's list default is not written.
        { id = "amboss.view_mode", mods = { ["lib/bookshelf_view_mode"] = without("lib/bookshelf_view_mode", { "CHIP_KEY" }) },
            pre = function() G_reader_settings:saveSetting("amboss_bookshelf_setup_v2", nil) end,
            run = function() BS.applyViewDefault() end, want = "bookshelf_view_mode.CHIP_KEY missing" },
        { id = "amboss.source_api", mods = {}, run = function()
                BS.register({ bookshelf = { SOURCE_API = 1 } })
            end, want = "bookshelf.registerSource missing" },
        { id = "amboss.source_api", label = "(old API)", mods = {}, run = function()
                BS.register({ bookshelf = { SOURCE_API = 0, registerSource = function() return true end } })
            end, want = "bookshelf.SOURCE_API is 0, needs 1 or more" },
        -- A name the hook reads from the module's own source (a widget field) is gone.
        { id = "bookshelf.start_menu_paging", label = "(source name)", mods = {},
            pre = function() table.insert(Hooks.SPECS["bookshelf.start_menu_paging"].text, "_no_such_field_") end,
            post = function() table.remove(Hooks.SPECS["bookshelf.start_menu_paging"].text) end,
            run = function() Hooks.probe("bookshelf.start_menu_paging", { load = true }) end, want = '"_no_such_field_" not in bookshelf_start_menu' },
        { id = "kinda.control_centre", label = "(source name)", mods = {},
            pre = function() table.insert(Hooks.SPECS["kinda.control_centre"].text, "_no_such_panel_") end,
            post = function() table.remove(Hooks.SPECS["kinda.control_centre"].text) end,
            run = function() KindaFix.installControlCentre() end, want = '"_no_such_panel_" not in control_centre' },
        -- Kinda's Reading stats opens the one Reading Stats screen (crossplay_stats.lua): its show is gone, or a
        -- caller no longer asks the module at the tap (it would keep Kinda's own show and miss the wrapper).
        { id = "kinda.reading_stats", mods = { ["kinda/reading_stats"] = without("kinda/reading_stats", { "show" }) },
            run = function() OneStats.installKinda() end, want = "reading_stats.show missing" },
        { id = "kinda.reading_stats", label = "(a caller keeps its own copy)", mods = {},
            pre = function() Hooks.SPECS["kinda.reading_stats"].text_in["kinda/library_menu"][1] = "_asks_at_the_tap_" end,
            post = function() Hooks.SPECS["kinda.reading_stats"].text_in["kinda/library_menu"][1] = 'require("kinda/reading_stats").show()' end,
            run = function() OneStats.installKinda() end, want = '"_asks_at_the_tap_" not in library_menu' },
        -- The module itself is gone (renamed upstream): the plugin is loaded, the file is not there.
        { id = "kinda.before_you_go", label = "(module renamed)", mods = {},
            pre = function() Hooks.SPECS["kinda.before_you_go"].module = "kinda/before_you_go_renamed" end,
            post = function() Hooks.SPECS["kinda.before_you_go"].module = "kinda/before_you_go" end,
            run = function() Books.installBeforeYouGo() end, want_prefix = "before_you_go_renamed does not load (" },
    }

    for _i, case in ipairs(cases) do
        local label = case.id .. (case.label and (" " .. case.label) or "")
        local originals = {}
        for name, stub in pairs(case.mods) do
            originals[name] = package.loaded[name]
            package.loaded[name] = stub
        end
        Hooks.reset()
        if case.pre then case.pre() end
        local ok, err = pcall(case.run)
        local sk2 = Hooks.skipped()
        local detail = sk2[1] and sk2[1].detail or ""
        if case.post then case.post() end
        for name, orig in pairs(originals) do package.loaded[name] = orig end
        check("drift " .. label .. ": runs without an error", ok, err)
        local names2 = {}
        for _j, s in ipairs(sk2) do names2[#names2 + 1] = s.id .. " (" .. tostring(s.detail) .. ")" end
        check("drift " .. label .. ": exactly this hook is skipped", #sk2 == 1 and sk2[1].id == case.id, table.concat(names2, ", "))
        if case.want_prefix then
            check("drift " .. label .. ": the detail says " .. case.want_prefix, detail:sub(1, #case.want_prefix) == case.want_prefix, detail)
        elseif case.unordered then
            -- Names in the order of Lua's table walk: same set, any order.
            local a, b = {}, {}
            for n in detail:gsub(" missing$", ""):gmatch("[^,]+") do a[#a + 1] = n:match("^%s*(.-)%s*$") end
            for n in case.want:gsub(" missing$", ""):gmatch("[^,]+") do b[#b + 1] = n:match("^%s*(.-)%s*$") end
            table.sort(a) table.sort(b)
            check("drift " .. label .. ": the detail names what is missing", table.concat(a, ",") == table.concat(b, ",") and detail:find(" missing$") ~= nil, detail)
        else
            check("drift " .. label .. ": the detail says " .. case.want, detail == case.want, detail)
        end
        check("drift " .. label .. ": the summary names it",
            Hooks.summary():sub(1, 16 + #case.id) == "hooks=skipped: " .. case.id .. " ", Hooks.summary())
    end
    check("a Settings page whose rows CrossPlay cannot fill is left as Kinda made it",
        unwrapped_sp.show == kinda_show and unwrapped_sp.crossplay_wrapped == nil)
    KindaFix.installSettingsRow() -- the real page is wrapped already
    -- Whole again (every module back as it was): the same hooks report ok.
    Hooks.reset()
    freshFlags()
    asVerta(true)
    Home.addBookshelfShortcuts = real_add
    cls.start_logged = true
    capture(function() fm.crossplay:init() end)
    BS.register(fm)
    pcall(due.render, { width = 400, scale_pct = 100 })
    asVerta(false)
    restoreFlags()
    local after = {}
    for _i, s in ipairs(Hooks.skipped()) do after[#after + 1] = s.id .. " (" .. tostring(s.detail) .. ")" end
    check("after the drift cases, a fresh init is hooks=ok again", #after == 0, table.concat(after, ", "))

    ----------------------------------------------------------------------------------------------------
    -- 5. A hook whose target has not loaded yet waits, and says so when it attaches
    ----------------------------------------------------------------------------------------------------
    do
        local name = "lib/bookshelf_start_menu"
        local real = package.loaded[name] or require(name)
        Hooks.reset()
        package.loaded[name] = nil
        lines = capture(function() Hooks.probe("bookshelf.start_menu_paging") end)
        local s = Hooks.state["bookshelf.start_menu_paging"]
        check("a lazy module not loaded yet: waiting", s and s.state == "waiting", s and s.state)
        check("... one HOOKS line, as waiting", hasLine(lines, "CrossPlay HOOKS bookshelf.start_menu_paging waiting") ~= nil, table.concat(lines, "|"))
        check("... a waiting hook does not make the summary skipped", Hooks.summary() == "hooks=ok (1 waiting)", Hooks.summary())
        package.loaded[name] = real
        lines = capture(function() Hooks.probe("bookshelf.start_menu_paging") end)
        check("... once it is loaded the hook is ok", Hooks.state["bookshelf.start_menu_paging"].state == "ok")
        check("... and the change is logged once", hasLine(lines, "CrossPlay HOOKS bookshelf.start_menu_paging ok (was waiting)") ~= nil, table.concat(lines, "|"))
        -- A plugin that is not loaded at all is n/a, whatever its hooks look for.
        local real_in_use = Hooks.inUse
        local keep = package.loaded["kinda/before_you_go"]
        Hooks.inUse = function() return false end
        package.loaded["kinda/before_you_go"] = nil
        Hooks.reset()
        Hooks.target("kinda.before_you_go")
        local sn = Hooks.state["kinda.before_you_go"]
        Hooks.inUse = real_in_use
        package.loaded["kinda/before_you_go"] = keep
        check("a plugin that is not loaded: n/a, not skipped", sn and sn.state == "n/a" and sn.detail == "Kinda is not loaded", sn and (sn.state .. " " .. tostring(sn.detail)))
        Hooks.reset()
    end

    io.stderr:write(failed == 0 and "HOOKS HEALTH PASS\n" or ("HOOKS HEALTH FAIL " .. failed .. "\n"))
    UIManager:quit()
end)