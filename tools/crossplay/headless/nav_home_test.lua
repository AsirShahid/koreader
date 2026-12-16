-- Kindle-style home screen (Kinda) and button navigation on the Verta's KOReader, headless.
-- Driven by tools/crossplay/nav/run_e2e.sh, which starts KOReader four times on one KO_HOME:
--   NAV_PHASE=a  first start after the update: defaults, then every button path with a book (NAV_BOOK)
--   NAV_PHASE=b  restart: Bookshelf no longer loaded, Kinda Home on top; switch to Bookshelf
--   NAV_PHASE=c  restart: Bookshelf on top, Kinda not loaded, Home/page keys left to Bookshelf; switch back
--   NAV_PHASE=d  restart: Kinda Home again, Bookshelf not loaded
-- Prints CHECK lines and "NAV <phase> PASS" / "NAV <phase> FAIL n".
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local Key = require("device/key")
local InfoMessage = require("ui/widget/infomessage")
local ReaderUI = require("apps/reader/readerui")
local FM = require("apps/filemanager/filemanager")
local shots = os.getenv("KO_SHOTS")
local phase = os.getenv("NAV_PHASE") or "a"
local book = os.getenv("NAV_BOOK")

local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-64s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local function clearNotices()
    for i = #UIManager._window_stack, 1, -1 do
        local e = UIManager._window_stack[i]
        if e and getmetatable(e.widget) == InfoMessage then UIManager:close(e.widget) end
    end
end
local function top()
    local st = UIManager._window_stack
    for i = #st, 1, -1 do
        local w = st[i].widget
        if getmetatable(w) ~= InfoMessage and not w.toast then return w end
    end
end
local function topName()
    local w = top()
    if not w then return "none" end
    if w == ReaderUI.instance then return "reader" end
    if w == FM.instance then return "library" end
    return tostring(w.name or w.item_id or "?")
end
local function stack()
    local t = {}
    for _, e in ipairs(UIManager._window_stack) do
        local w = e.widget
        t[#t + 1] = (w == ReaderUI.instance and "reader") or (w == FM.instance and "library") or tostring(w.name or w.item_id or "?")
    end
    return table.concat(t, " > ")
end
local function send(kind, name)
    UIManager:sendEvent(Event:new(kind, Key:new(name, {})))
end
local function tap(name) clearNotices(); send("KeyPress", name); send("KeyRelease", name) end
local function shot(name)
    clearNotices()
    UIManager:setDirty("all", "full")
    UIManager:forceRePaint()
    require("device").screen:shot(shots .. "/" .. name .. ".png")
end
local function page()
    local ui = ReaderUI.instance
    return ui and ui.document and ui.document:getCurrentPage()
end
local fulls = 0
local orig_setDirty = UIManager.setDirty
UIManager.setDirty = function(self, w, refreshtype, ...)
    if refreshtype == "full" then fulls = fulls + 1 end
    return orig_setDirty(self, w, refreshtype, ...)
end

local steps = {}
local function step(delay, fn) steps[#steps + 1] = { delay, fn } end
local function finish()
    io.stderr:write(failed == 0 and ("NAV " .. phase .. " PASS\n") or ("NAV " .. phase .. " FAIL " .. failed .. "\n"))
    G_reader_settings:flush()
    UIManager:quit()
end
local function run(i)
    local s = steps[i]
    if not s then return finish() end
    UIManager:scheduleIn(s[1], function()
        local ok, err = pcall(s[2])
        if not ok then check("step " .. i .. " ran without error", false, tostring(err)) end
        run(i + 1)
    end)
end

local function pluginsDir()
    if FM.instance and FM.instance.crossplay then return FM.instance.crossplay:pluginsDir() end
    -- No file browser instance (Bookshelf's widget is the window by itself): the crossplay plugin's own answer,
    -- else the repo's plugins folder beside this test.
    local ok, PL = pcall(require, "pluginloader")
    local cp = ok and PL and type(PL.getPluginInstance) == "function" and PL:getPluginInstance("crossplay")
    if type(cp) == "table" and type(cp.pluginsDir) == "function" then return cp:pluginsDir() end
    local src = debug.getinfo(1, "S").source:match("^@(.*)$") or ""
    return (src:match("^(.*)/[^/]+$") or ".") .. "/../../../plugins"
end
local function loaded(name) return FM.instance and FM.instance[name] ~= nil end
local Core
local function core()
    if not Core then
        local bs = (FM.instance and FM.instance.buttonshortcuts)
            or (ReaderUI.instance and ReaderUI.instance.buttonshortcuts)
        Core = bs and bs.Core
    end
    if Core and not Core.getConf then
        -- An older plugin (mutation run): read the settings directly.
        Core.getConf = function()
            local c = G_reader_settings:readSetting("buttonshortcuts") or {}
            c.actions = c.actions or {}
            return c
        end
    end
    return Core
end

if phase == "a" then
    -- The emulator's home folder is $HOME; on the Verta it is /mnt/ext1. Point it at the test books, or the
    -- Library's Home walks the whole server.
    G_reader_settings:saveSetting("home_dir", (book:match("^(.*)/[^/]+$")))
    step(1, function()
        clearNotices()
        local k = G_reader_settings:readSetting("kinda") or {}
        check("defaults: Kinda Z-Library source off", k.store_zlibrary == false)
        check("defaults: Kinda Anna's Archive source off", k.store_annas == false)
        check("defaults: Kinda update pop-up off", k.auto_update_check == false)
        local dis = G_reader_settings:readSetting("plugins_disabled") or {}
        check("defaults: Bookshelf disabled for the next start", dis.bookshelf == true and not dis.kinda)
        check("defaults: applied once (crossplay_home_rev 1)", G_reader_settings:readSetting("crossplay_home_rev") == 1)
        local conf = core().getConf()
        check("buttons: hold forward = rotate right", conf.actions.hold_page_fwd and conf.actions.hold_page_fwd.crossplay_rotate_right == true)
        check("buttons: hold back = rotate left", conf.actions.hold_page_back and conf.actions.hold_page_back.crossplay_rotate_left == true)
        check("buttons: both page buttons = full refresh", conf.actions.combo and conf.actions.combo.full_refresh == true)
        check("buttons: navigation on", conf.nav_keys == true)
        check("Kinda Home on top at start", topName() == "kinda_home", stack())
        check("CrossPlay, Shelf, Button shortcuts, Kinda loaded", loaded("crossplay") and loaded("shelf") and loaded("buttonshortcuts") and loaded("kinda"))
        check("Home screen menu reads Kinda", require("crossplay_home").current(pluginsDir()) == "kinda")
        ReaderUI:showReader(book)
    end)
    -- In a book ---------------------------------------------------------------------------------------
    local p0
    step(5, function()
        clearNotices()
        check("book open", topName() == "reader", stack())
        -- The holds turn the screen by default (hold_rotate_test covers that). Chapters are one menu choice away;
        -- the hold mechanism is checked with them here, where a page number shows the result.
        local acts = core().getConf().actions
        acts.hold_page_fwd, acts.hold_page_back = { next_chapter = true }, { prev_chapter = true }
        p0 = page()
        send("KeyPress", "RPgFwd")
        check("short press: page waits for the release (hold pending)", page() == p0, tostring(page()))
    end)
    step(0.15, function()
        send("KeyRelease", "RPgFwd")
    end)
    local p1
    step(0.8, function()
        p1 = page()
        check("short press forward turns one page", p1 == p0 + 1, p0 .. " -> " .. tostring(p1))
        send("KeyPress", "RPgFwd")
    end)
    local p2
    step(1.2, function()
        send("KeyRelease", "RPgFwd")
        p2 = page()
        local want = ReaderUI.instance.toc:getNextChapter(p1)
        check("hold forward jumps to the next chapter", want ~= nil and p2 == want, p1 .. " -> " .. tostring(p2) .. " (next chapter " .. tostring(want) .. ")")
        -- a few pages into the chapter, then hold back
        tap("RPgFwd")
    end)
    step(0.8, function()
        tap("RPgFwd")
    end)
    local p3
    step(0.8, function()
        p3 = page()
        send("KeyPress", "LPgBack")
    end)
    step(1.2, function()
        send("KeyRelease", "LPgBack")
        local p4 = page()
        check("hold back goes to the chapter start", p4 == p2, tostring(p3) .. " -> " .. tostring(p4) .. " (chapter start " .. p2 .. ")")
        fulls = 0
        send("KeyPress", "RPgFwd")
        send("KeyPress", "LPgBack")
        send("KeyRelease", "LPgBack")
        send("KeyRelease", "RPgFwd")
    end)
    step(0.8, function()
        check("both page buttons: full refresh, no page turn", fulls > 0 and page() == p2, "fulls=" .. fulls .. " page=" .. tostring(page()))
        local acts = core().getConf().actions
        acts.hold_page_fwd, acts.hold_page_back = { crossplay_rotate_right = true }, { crossplay_rotate_left = true }
        ReaderUI.instance.menu:onShowMenu()
    end)
    step(1, function()
        check("reader menu open", topName() ~= "reader", stack())
        tap("Home")
    end)
    step(0.8, function()
        check("Home closes the reader menu, book stays open", topName() == "reader" and page() == p2, stack())
        ReaderUI.instance.toc:onShowToc()
    end)
    step(1, function()
        check("table of contents open", topName() ~= "reader", stack())
        tap("Home")
    end)
    step(0.8, function()
        check("Home closes the table of contents, book stays open", topName() == "reader" and page() == p2, stack())
        local ok = pcall(function() require("kinda/toolbar").show(ReaderUI.instance) end)
        check("Kinda reading toolbar opens", ok and require("kinda/toolbar").is_shown())
    end)
    step(1, function()
        shot("reader-toolbar")
        tap("Home")
    end)
    step(0.8, function()
        check("Home closes the reading toolbar", not require("kinda/toolbar").is_shown() and topName() == "reader", stack())
        tap("Home")
    end)
    -- Home screen ------------------------------------------------------------------------------------
    step(4, function()
        check("Home in a book: book closed, Kinda Home on top", ReaderUI.instance == nil and topName() == "kinda_home", stack())
        shot("home")
        fulls = 0
        send("KeyPress", "LPgFwd")
        send("KeyPress", "LPgBack")
        send("KeyRelease", "LPgFwd")
        send("KeyRelease", "LPgBack")
    end)
    step(1.5, function()
        check("both page buttons on Home: full refresh, Home stays", fulls > 0 and topName() == "kinda_home", stack())
        tap("LPgFwd")
    end)
    step(4, function()
        local ui = ReaderUI.instance
        check("forward on Home opens the book being read", ui ~= nil and ui.document ~= nil and ui.document.file == book,
            ui and ui.document and ui.document.file or stack())
        check("...at the page it was left on", page() == p2, tostring(page()))
        tap("Home")
    end)
    step(4, function()
        check("Home again: back on Kinda Home", topName() == "kinda_home", stack())
        tap("LPgBack")
    end)
    -- Library ----------------------------------------------------------------------------------------
    local lib_pg
    step(1.5, function()
        check("back on Home opens the Library", topName() == "library", stack())
        shot("library")
        local fc = FM.instance.file_chooser
        local pg = fc.page
        send("KeyPress", "LPgFwd")
        local st = core().down.LPgFwd
        check("library: forward waits for the release (Rotate right can run here)", st and st.swallowed, st and tostring(st.swallowed) or "no state")
        check("library: no page turn on the press", fc.page == pg, pg .. " -> " .. fc.page)
        lib_pg = pg
    end)
    step(0.15, function()
        send("KeyRelease", "LPgFwd")
    end)
    step(0.6, function()
        local fc = FM.instance.file_chooser
        check("library: a short press turns the page on the release", fc.page == lib_pg + 1 or (fc.page_num or 1) == 1,
            lib_pg .. " -> " .. fc.page .. " of " .. tostring(fc.page_num))
        check("library: still portrait (a short press is not a hold)", require("device").screen:getRotationMode() == 0)
    end)
    step(0.8, function()
        tap("Home")
    end)
    step(1.5, function()
        check("Home in the Library: Kinda Home", topName() == "kinda_home", stack())
        -- Dialogs, settings and apps over Home
        UIManager:show(require("ui/widget/confirmbox"):new{ text = "Delete nothing?", ok_callback = function() end })
    end)
    step(0.8, function()
        check("a confirm box is open", topName() ~= "kinda_home", stack())
        tap("Home")
    end)
    step(0.8, function()
        check("Home cancels the confirm box", topName() == "kinda_home", stack())
        require("kinda/settings_page").show()
    end)
    step(1, function()
        check("Kinda Settings open", require("kinda/settings_page").is_shown(), stack())
        shot("settings")
        tap("Home")
    end)
    step(0.8, function()
        check("Home closes Kinda Settings", not require("kinda/settings_page").is_shown() and topName() == "kinda_home", stack())
        local shelf = FM.instance.shelf
        local apps = shelf:showFolder("apps")
        for _, it in ipairs(apps.item_table) do
            if it.desc and it.desc.id == "calculator" then apps:onMenuChoice(it) break end
        end
    end)
    step(1.2, function()
        check("Calculator open", top() and top().item_id == "calculator", stack())
        tap("Home")
    end)
    step(0.8, function()
        check("Home from an app: app and Apps list closed (Shelf's own Home)", topName() == "kinda_home", stack())
        -- Double press Home from an app: the first press closes the app to the library, the second (inside the
        -- double-press window) opens the book he was reading last.
        local shelf = FM.instance.shelf
        local apps = shelf:showFolder("apps")
        for _, it in ipairs(apps.item_table) do
            if it.desc and it.desc.id == "calculator" then apps:onMenuChoice(it) break end
        end
    end)
    step(1.2, function()
        check("Calculator open again (an app)", top() and top().item_id == "calculator", stack())
        check("double Home: the last book on record is the fixture book",
            G_reader_settings:readSetting("lastfile") == book, tostring(G_reader_settings:readSetting("lastfile")))
        clearNotices()
        send("KeyPress", "Home"); send("KeyRelease", "Home")
    end)
    step(0.12, function()
        -- The first press's Home is held for the window: the app is still open, nothing has been drawn in between.
        check("double Home from an app: the first press waits, the app is still on screen",
            top() and top().item_id == "calculator", stack())
        send("KeyPress", "Home"); send("KeyRelease", "Home")
    end)
    step(4, function()
        local ui = ReaderUI.instance
        check("double Home from an app: opens the last book read", ui ~= nil and ui.document ~= nil
            and ui.document.file == book, ui and ui.document and ui.document.file or stack())
        check("... the app and its Apps list are gone, the reader is on top", topName() == "reader", stack())
        tap("Home")
    end)
    step(4, function()
        check("Home again: back on Kinda Home", ReaderUI.instance == nil and topName() == "kinda_home", stack())
        -- Quick double press Home in a book: the first press closes the book, the second is a single press on
        -- the home screen (a book does not start a double press), so the reader is not bounced straight back in.
        tap("LPgFwd")
    end)
    step(4, function()
        check("book open again (forward on Home)", ReaderUI.instance ~= nil and topName() == "reader", stack())
        clearNotices()
        send("KeyPress", "Home"); send("KeyRelease", "Home")
    end)
    step(0.12, function()
        send("KeyPress", "Home"); send("KeyRelease", "Home")
    end)
    step(4, function()
        check("quick double Home in a book: left the book, did not bounce back in", ReaderUI.instance == nil
            and topName() == "kinda_home", stack())
        -- Turned off: stock behaviour.
        core().getConf().nav_keys = false
        require("kinda/settings_page").show()
    end)
    step(1, function()
        tap("Home")
    end)
    step(0.8, function()
        check("navigation off: Home leaves Settings open (stock)", require("kinda/settings_page").is_shown(), stack())
        require("kinda/settings_page").close_all()
        tap("LPgFwd")
    end)
    step(1.5, function()
        check("navigation off: forward on Home opens nothing (stock)", ReaderUI.instance == nil, stack())
        core().getConf().nav_keys = true
        -- Settings saved before this version: an assigned hold is kept, the other one is added once.
        local saved = G_reader_settings:readSetting("buttonshortcuts")
        G_reader_settings:saveSetting("buttonshortcuts", { hold_time = 0.7, actions = { combo = { full_refresh = true }, hold_page_back = { toggle_bookmark = true } } })
        local conf = core().getConf()
        check("migration: kept the user's hold back (bookmark)", conf.actions.hold_page_back.toggle_bookmark == true and conf.actions.hold_page_back.prev_chapter == nil)
        check("migration: added hold forward = rotate right", conf.actions.hold_page_fwd and conf.actions.hold_page_fwd.crossplay_rotate_right == true)
        check("migration: navigation on, runs once", conf.nav_keys == true and conf.defaults_rev == 3)
        G_reader_settings:saveSetting("buttonshortcuts", saved)
    end)
elseif phase == "b" then
    step(2, function()
        clearNotices()
        check("restart: Bookshelf not loaded", not loaded("bookshelf"))
        check("restart: Kinda Home on top", topName() == "kinda_home", stack())
        local Home = require("crossplay_home")
        Home.set("bookshelf", pluginsDir())
        local dis = G_reader_settings:readSetting("plugins_disabled") or {}
        check("switch to Bookshelf: start_with, Kinda off, Bookshelf on", G_reader_settings:readSetting("start_with") == "bookshelf" and dis.kinda == true and not dis.bookshelf)
        check("menu reads Bookshelf", Home.current(pluginsDir()) == "bookshelf")
    end)
elseif phase == "c" then
    step(6, function()
        clearNotices()
        check("Bookshelf on top", topName() == "bookshelf", stack())
        check("Kinda not loaded", not loaded("kinda") and package.loaded["kinda/home"] == nil)
        shot("bookshelf")
        tap("Home")
    end)
    step(1, function()
        check("Home on Bookshelf: still Bookshelf, top shelf", topName() == "bookshelf", stack())
        tap("LPgFwd")
    end)
    step(1, function()
        check("forward on Bookshelf: no book opened by navigation", ReaderUI.instance == nil and topName() == "bookshelf", stack())
        UIManager:close(top()) -- as if closed from its menu: the raw file browser
    end)
    step(1, function()
        check("Bookshelf closed: file browser on top", topName() == "library", stack())
        tap("Home")
    end)
    step(2, function()
        check("Home in the file browser brings Bookshelf back", topName() == "bookshelf", stack())
        check("double Home: the last book on record is the fixture book",
            G_reader_settings:readSetting("lastfile") == book, tostring(G_reader_settings:readSetting("lastfile")))
        -- Double press Home over a dialog (an app or something on top): the first press cancels the dialog, the
        -- second (inside the window) opens the book he was reading last.
        UIManager:show(require("ui/widget/confirmbox"):new{ text = "Delete nothing?", ok_callback = function() end })
    end)
    step(0.8, function()
        check("a confirm box is over Bookshelf", topName() ~= "bookshelf", stack())
        clearNotices()
        send("KeyPress", "Home"); send("KeyRelease", "Home")
    end)
    step(0.12, function()
        send("KeyPress", "Home"); send("KeyRelease", "Home")
    end)
    step(4, function()
        local ui = ReaderUI.instance
        check("double Home with a dialog on top: opens the last book read", ui ~= nil and ui.document ~= nil
            and ui.document.file == book, ui and ui.document and ui.document.file or stack())
        check("... the dialog is gone, the reader is on top", topName() == "reader", stack())
        tap("Home")
    end)
    local parked_ui
    step(4, function()
        check("Home in a Bookshelf book: back on the shelf", topName() == "bookshelf", stack())
        parked_ui = ReaderUI.instance -- Bookshelf keeps the reader parked under the shelf
        -- Double press on the shelf home, with the reader parked underneath: the first press goes to the top
        -- shelf, the second opens the book again (Bookshelf's own launch splices the parked reader back).
        clearNotices()
        send("KeyPress", "Home"); send("KeyRelease", "Home")
    end)
    step(0.12, function()
        send("KeyPress", "Home"); send("KeyRelease", "Home")
    end)
    step(4, function()
        local ui = ReaderUI.instance
        check("double Home on the Bookshelf home: back in the last book read", ui ~= nil and ui.document ~= nil
            and ui.document.file == book and topName() == "reader", ui and ui.document and ui.document.file or stack())
        check("... the parked reader itself, not a second copy of the book", parked_ui ~= nil and ui == parked_ui,
            tostring(parked_ui) .. " vs " .. tostring(ui))
        tap("Home")
    end)
    step(4, function()
        check("Home again: back on the shelf", topName() == "bookshelf", stack())
        -- Two Home presses a second apart are two single presses: nothing opens.
        clearNotices()
        send("KeyPress", "Home"); send("KeyRelease", "Home")
    end)
    step(1.0, function()
        send("KeyPress", "Home"); send("KeyRelease", "Home")
    end)
    step(2, function()
        check("two Home presses a second apart: on the shelf, nothing opened", topName() == "bookshelf", stack())
        require("crossplay_home").set("kinda", pluginsDir())
        local dis = G_reader_settings:readSetting("plugins_disabled") or {}
        check("switch back to Kinda", dis.bookshelf == true and not dis.kinda and G_reader_settings:readSetting("start_with") ~= "bookshelf")
    end)
else
    step(2, function()
        clearNotices()
        check("Kinda Home on top again", topName() == "kinda_home", stack())
        check("Bookshelf not loaded", not loaded("bookshelf"))
    end)
end
run(1)
