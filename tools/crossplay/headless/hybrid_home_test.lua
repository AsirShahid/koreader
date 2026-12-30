-- "Bookshelf + Kinda's reading menus" on the Verta's KOReader, headless.
-- Bookshelf is the home screen; Kinda stays loaded for the menus inside a book (toolbar, Aa, Settings list,
-- control centre) with its own Home, bottom bar and Library header off.
-- Driven by tools/crossplay/hybrid/run_e2e.sh, which starts KOReader three times on one KO_HOME:
--   HYBRID_PHASE=a  Kinda Home on top; the user already turned Kinda's bottom bar off; choose the hybrid
--   HYBRID_PHASE=b  restart: Bookshelf on top with Kinda loaded; book opened from the shelf, toolbar, Settings list,
--                   buttons; then choose Kinda again
--   HYBRID_PHASE=c  restart: Kinda Home on top, Bookshelf not loaded, the user's own bottom-bar choice kept
-- Prints CHECK lines and "HYBRID <phase> PASS" / "HYBRID <phase> FAIL n".
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local Key = require("device/key")
local InfoMessage = require("ui/widget/infomessage")
local ReaderUI = require("apps/reader/readerui")
local FM = require("apps/filemanager/filemanager")
local shots = os.getenv("KO_SHOTS")
local phase = os.getenv("HYBRID_PHASE") or "a"
local book = os.getenv("HYBRID_BOOK")
local image = book:match("^(.+)/") .. "/xkcd/img/3334.png"

local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-70s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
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
local function tapKey(name) clearNotices(); send("KeyPress", name); send("KeyRelease", name) end
local function tapAt(x, y)
    UIManager:sendEvent(Event:new("Gesture", { ges = "tap", pos = Geom:new{ x = x, y = y, w = 0, h = 0 }, time = require("ui/time").realtime() }))
end
local function shot(name)
    clearNotices()
    UIManager:setDirty("all", "full")
    UIManager:forceRePaint()
    require("device").screen:shot(shots .. "/" .. name .. ".png")
end

local steps = {}
local function step(delay, fn) steps[#steps + 1] = { delay, fn } end
local function finish()
    io.stderr:write(failed == 0 and ("HYBRID " .. phase .. " PASS\n") or ("HYBRID " .. phase .. " FAIL " .. failed .. "\n"))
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

local function pluginsDir() return FM.instance.crossplay:pluginsDir() end
local function loaded(name) return FM.instance and FM.instance[name] ~= nil end
local function kinda() return G_reader_settings:readSetting("kinda") or {} end
local function disabled() return G_reader_settings:readSetting("plugins_disabled") or {} end
local function radios()
    -- The Home screen menu as the user sees it: which radio row is ticked.
    local menu = FM.instance.crossplay:homeScreenMenu()
    local ticked, rows = nil, {}
    for _, it in ipairs(menu.sub_item_table) do
        rows[#rows + 1] = it.text
        if it.checked_func() then ticked = it.text end
    end
    return ticked, table.concat(rows, " | "), menu.text_func()
end

if phase == "a" then
    G_reader_settings:saveSetting("home_dir", (book:match("^(.*)/[^/]+$")))
    step(1, function()
        clearNotices()
        check("Kinda Home on top at start", topName() == "kinda_home", stack())
        local Home = require("crossplay_home")
        check("menu reads Kinda", Home.current(pluginsDir()) == "kinda")
        -- The user had turned Kinda's bottom bar off by hand: that must survive a round trip.
        local k = kinda()
        k.navbar = false
        G_reader_settings:saveSetting("kinda", k)
        Home.set("bookshelf_kinda", pluginsDir())
        k = kinda()
        local d = disabled()
        check("hybrid: Kinda Home, bottom bar and Library header off", k.home == false and k.navbar == false and k.library_header == false)
        check("hybrid: Kinda and Bookshelf both enabled", not d.kinda and not d.bookshelf, "kinda=" .. tostring(d.kinda) .. " bookshelf=" .. tostring(d.bookshelf))
        check("hybrid: start_with = bookshelf", G_reader_settings:readSetting("start_with") == "bookshelf")
        check("hybrid: menu reads the hybrid", Home.current(pluginsDir()) == "bookshelf_kinda")
        local saved = G_reader_settings:readSetting("crossplay_kinda_saved")
        check("hybrid: earlier values kept (home unset, bar off, header unset, size unset)",
            type(saved) == "table" and saved.home == "unset" and saved.navbar == false and saved.library_header == "unset"
            and saved.ui_size == "unset")
        check("hybrid: Kinda interface size is Standard", k.ui_size == "standard", tostring(k.ui_size))
        -- choosing it again keeps the first record, not the hybrid's own "false"
        Home.set("bookshelf_kinda", pluginsDir())
        saved = G_reader_settings:readSetting("crossplay_kinda_saved")
        check("hybrid chosen twice: saved values not overwritten", saved and saved.home == "unset" and saved.navbar == false and saved.ui_size == "unset")
        -- a size picked by hand inside the mode survives choosing the mode again, and leaving it
        k = kinda()
        k.ui_size = "xlarge"
        G_reader_settings:saveSetting("kinda", k)
        Home.set("bookshelf_kinda", pluginsDir())
        check("hybrid chosen again: a size picked by hand is kept", kinda().ui_size == "xlarge", tostring(kinda().ui_size))
        Home.set("kinda", pluginsDir())
        check("leaving the hybrid: a size picked by hand is kept", kinda().ui_size == "xlarge", tostring(kinda().ui_size))
        k = kinda()
        k.ui_size = nil -- back to Kinda's default for the rest of the test
        G_reader_settings:saveSetting("kinda", k)
        Home.set("bookshelf_kinda", pluginsDir())
        saved = G_reader_settings:readSetting("crossplay_kinda_saved")
        check("hybrid entered afresh: size recorded unset and set to Standard", saved and saved.ui_size == "unset" and kinda().ui_size == "standard", tostring(kinda().ui_size))
        -- Just before restart: the user opened an xkcd PNG from the file browser after a book.
        local history = require("readhistory")
        history:addItem(book)
        history:addItem(image)
        check("image was last before restart", G_reader_settings:readSetting("lastfile") == image)
        G_reader_settings:flush()
    end)
elseif phase == "b" then
    step(6, function()
        clearNotices()
        local Home = require("crossplay_home")
        check("restart: Bookshelf on top", topName() == "bookshelf", stack())
        check("restart: Kinda and Bookshelf both loaded", loaded("kinda") and loaded("bookshelf"))
        check("restart: no Kinda Home anywhere in the stack", not stack():find("kinda_home", 1, true), stack())
        local ticked, rows, title = radios()
        check("Home screen menu: hybrid row ticked", ticked == "Bookshelf + Kinda's reading menus", tostring(ticked))
        check("Home screen menu: four rows", rows == "Kindle-style (Kinda) | Bookshelf + Kinda's reading menus | Bookshelf | KOReader's file browser", rows)
        check("Tools row title names the hybrid", title == "Home screen: Bookshelf + Kinda's reading menus", title)
        shot("hybrid-bookshelf")
    end)
    -- The shelf is a full-screen window ABOVE FileManager. Both taps previously
    -- escaped to the shelf's Settings shortcut despite passing the bare FM test.
    local listener, oldLight, lights, shelf
    local screen = require("device").screen
    step(0.2, function()
        shelf = top()
        -- Count actual delivery to KOReader’s device listener, not just a gesture match.
        listener = FM.instance.devicelistener
        oldLight, lights = listener.onToggleFrontlight, 0
        listener.onToggleFrontlight = function() lights = lights + 1; return true end
        tapAt(40, 30)
    end)
    step(0.5, function()
        clearNotices()
        check("shelf left tap dispatches light once, not Settings", lights == 1 and top() == shelf, stack())
        if topName() == "kinda_settings" then tapKey("Home") end
    end)
    -- Full screen shelves (a swipe up): Bookshelf's row of tabs moves up into both top corners. Its first tab (the
    -- book icon that brings the home back) and its last (search) are Bookshelf's, not the light and the rotation
    -- menu; the clock line above the row keeps the light (Asir, Dec 14: "I somehow did this and idk how to get the
    -- old home screen back").
    local lights_before, rot_taps, real_rot, bar_d = nil, 0, nil, nil
    local Corner = require("crossplay_corner")
    local function expand()
        shelf:_setExpanded(true)
        shelf:_rebuild()
        UIManager:setDirty(shelf, "ui")
        UIManager:forceRePaint()
    end
    step(0.3, function()
        lights_before, lights = lights, 0
        real_rot = Corner.onLibraryTap
        Corner.onLibraryTap = function(...) rot_taps = rot_taps + 1; return real_rot(...) end
        expand()
    end)
    step(0.5, function()
        local w, h = screen:getWidth(), screen:getHeight()
        local bar = shelf._chip_bar
        bar_d = bar and bar.dimen
        check("full screen shelves: Bookshelf's row of tabs reaches into both top corners",
            shelf._expanded == true and bar_d ~= nil and bar_d.y < 0.12 * h and bar_d.x < 0.16 * w and bar_d.x + bar_d.w > 0.84 * w,
            bar_d and string.format("tabs %d,%d %dx%d on %dx%d", bar_d.x, bar_d.y, bar_d.w, bar_d.h, w, h) or "no tab row")
        shot("shelf-full-screen")
        if bar_d then tapAt(bar_d.x + math.floor(bar_d.h / 2), bar_d.y + math.floor(bar_d.h / 2)) end
    end)
    step(0.6, function()
        clearNotices()
        check("... its book icon brings the home back (not the light)", lights == 0 and shelf._expanded == false and top() == shelf,
            string.format("lights %d, expanded %s, %s", lights, tostring(shelf._expanded), stack()))
        shot("shelf-home-back")
        expand()
    end)
    step(0.5, function()
        bar_d = shelf._chip_bar and shelf._chip_bar.dimen or bar_d
        tapAt(bar_d.x + bar_d.w - math.floor(bar_d.h / 2), bar_d.y + math.floor(bar_d.h / 2))
    end)
    step(0.8, function() -- past the rotation corner's 0.4 s wait for a second tap
        check("... its last tab (search) is Bookshelf's, not the rotation menu", rot_taps == 0, rot_taps .. " rotation tap(s), " .. stack())
        -- Bookshelf's search is an InputDialog with its keyboard as a window above it; close both, as its Close does.
        local above = {}
        for i = #UIManager._window_stack, 1, -1 do
            local w = UIManager._window_stack[i].widget
            if w == shelf then break end
            above[#above + 1] = w
        end
        for _i, w in ipairs(above) do UIManager:close(w) end
        UIManager:forceRePaint()
        check("... search closed again, the shelf on top", top() == shelf, stack())
        if not shelf._expanded then expand() end
        tapAt(40, math.max(2, math.floor(bar_d.y / 2)))
    end)
    step(0.5, function()
        clearNotices()
        check("... the clock line's left corner still toggles the light", lights == 1 and shelf._expanded == true,
            string.format("lights %d, expanded %s", lights, tostring(shelf._expanded)))
        Corner.onLibraryTap = real_rot
        shelf:_setExpanded(false)
        shelf:_rebuild()
        UIManager:setDirty(shelf, "ui")
        lights = lights_before
    end)
    for _, turn in ipairs({ { 3, 1, "portrait" }, { 1, 0, "landscape" } }) do
        step(0.4, function() tapAt(screen:getWidth() - 40, 30) end)
        step(0.7, function()
            local dialog = top()
            local rows = dialog and dialog.rows
            local row = rows and rows[turn[1]]
            check(turn[3] .. ": right tap opens rotation on Bookshelf", row and row.onTapRow ~= nil, stack())
            if not row or not row.onTapRow then
                if topName() == "kinda_settings" then tapKey("Home") end
                return
            end
            check("rotation labels have an opaque background over book covers",
                dialog.box.background and dialog.box.background == require("ffi/blitbuffer").COLOR_WHITE)
            shot("shelf-turn-" .. turn[3])
            local d = row.dimen
            tapAt(d.x + math.floor(d.w / 2), d.y + math.floor(d.h / 2))
        end)
        step(0.5, function()
            check(turn[3] .. ": menu closes and shelf redraws in new orientation", top() == shelf
                and screen:getRotationMode() == turn[2] and shelf._last_geom_w == screen:getWidth()
                and shelf._last_geom_h == screen:getHeight(), stack())
            shot("shelf-after-" .. turn[3])
        end)
    end
    -- Leaving the menu without a turn: a tap outside it (over a book cover, which must not open) or Home.
    local rot_kept
    step(0.4, function() rot_kept = screen:getRotationMode(); tapAt(screen:getWidth() - 40, 30) end)
    step(0.7, function()
        check("library: menu open to dismiss", top() and top().rows ~= nil, stack())
        tapAt(40, math.floor(screen:getHeight() / 2))
    end)
    step(0.8, function()
        check("library: a tap outside closes it, opens no book, keeps the rotation",
            top() == shelf and not ReaderUI.instance and screen:getRotationMode() == rot_kept, stack())
        tapAt(screen:getWidth() - 40, 30)
    end)
    step(0.7, function() tapKey("Home") end)
    step(0.6, function()
        check("library: Home closes it and stays on the shelf", top() == shelf, stack())
    end)
    local night = G_reader_settings:isTrue("night_mode")
    for _, expected in ipairs({ not night, night }) do
        step(0.2, function() tapAt(screen:getWidth() - 40, 30) end)
        step(0.12, function() tapAt(screen:getWidth() - 40, 30) end)
        step(0.5, function()
            check("shelf double tap toggles night without a menu", top() == shelf
                and G_reader_settings:isTrue("night_mode") == expected, stack())
            if topName() == "kinda_settings" then tapKey("Home") end
        end)
    end
    step(0.2, function()
        tapAt(math.floor(screen:getWidth() / 2), 30)
    end)
    step(0.5, function()
        check("top centre still opens Settings", topName() == "kinda_settings", stack())
        tapAt(40, 30)
        check("Settings above the shelf owns its taps", lights == 1 and topName() == "kinda_settings", stack())
        listener.onToggleFrontlight = oldLight
        if topName() == "kinda_settings" then tapKey("Home") end
    end)
    step(0.5, function()
        local bw = top()
        local card = bw and bw._hero_card
        local repo = require("lib/bookshelf_book_repository")
        local history = require("readhistory")
        check("restart after image: top card shows the previous book", card and card.book and card.book.filepath == book,
            tostring(card and card.book and card.book.filepath))
        check("image still last in KOReader, with original history order", G_reader_settings:readSetting("lastfile") == image
            and history.hist[1].file == image and history.hist[2].file == book)
        local saved = history.hist
        history.hist = { saved[1] }
        check("no actual books read: welcome remains", repo.currentFilepath() == nil)
        history.hist = saved
        check("book opened from the shelf itself", bw and bw._launchReader ~= nil)
        if card and card.book then card.on_tap(card.book) else bw:_launchReader(book) end
    end)
    local p0
    step(5, function()
        clearNotices()
        check("book open on top of the shelf", topName() == "reader" and ReaderUI.instance.document.file == book, stack())
        p0 = ReaderUI.instance.document:getCurrentPage()
        tapAt(536, 724)
    end)
    local Toolbar
    step(1.5, function()
        Toolbar = require("kinda/toolbar")
        check("centre tap opens Kinda's reading toolbar", Toolbar.is_shown(), stack())
        shot("hybrid-toolbar")
        tapKey("Home")
    end)
    step(1, function()
        check("Home closes the toolbar one step, book stays open", not Toolbar.is_shown() and topName() == "reader", stack())
        tapAt(536, 724)
    end)
    step(1.5, function()
        check("toolbar opens again", Toolbar.is_shown(), stack())
        tapAt(976, 66) -- the toolbar's menu button
    end)
    step(1.5, function()
        local SP = require("kinda/settings_page")
        check("toolbar menu button opens Kinda's Settings list", SP.is_shown(), stack())
        shot("hybrid-settings")
        local page = top()
        -- Inside a book Kinda 2.8.0 starts its list with Reading; Wi-Fi and Sync is then the row after that.
        local wifi = page.rows[2].key == "reading" and 3 or 2
        check("Wi-Fi and Sync is directly below CrossPlay, not inside it", page.rows[1].title == "CrossPlay"
            and page.rows[wifi].title == "Wi-Fi and Sync", page.rows[2].title .. " / " .. page.rows[3].title)
        tapAt(300, page.header_h + math.floor(page.row_h * (wifi - 0.5)))
    end)
    step(0.5, function()
        local list = top()
        local progress
        for i, entry in ipairs(list.items or {}) do
            if entry.text == "Progress sync" then progress = i end
        end
        check("in-book Wi-Fi and Sync includes Progress sync", list.title == "Wi-Fi and Sync" and progress, stack())
        if progress then tapAt(300, list.header_h + math.floor(list.row_h * (progress - 0.5))) end
    end)
    step(0.5, function()
        local list = top()
        local automatic
        for _, entry in ipairs(list.items or {}) do
            if entry.text == "Automatically keep documents in sync" then automatic = true end
        end
        check("in-book Progress sync exposes automatic tracking", list.title == "Progress sync" and automatic, stack())
        require("kinda/settings_page").close_all()
    end)
    step(1.5, function()
        check("Settings list closed, book on top", topName() == "reader", stack())
        tapAt(536, 724)
    end)
    step(1.5, function()
        check("toolbar opens once more", Toolbar.is_shown(), stack())
        tapAt(134, 66) -- the toolbar's "< Home"
    end)
    step(3, function()
        check("toolbar Home closes the book and shows Bookshelf", topName() == "bookshelf" and ReaderUI.instance == nil, stack())
        check("Kinda Home was not built", not stack():find("kinda_home", 1, true), stack())
        local card = top()._hero_card
        check("after reading: book still current", card and card.book and card.book.filepath == book
            and G_reader_settings:readSetting("lastfile") == book)
        shot("hybrid-after-home")
        tapKey("Home")
    end)
    step(1.5, function()
        check("Home on the shelf: still Bookshelf, top shelf", topName() == "bookshelf", stack())
        local Home = require("crossplay_home")
        Home.set("kinda", pluginsDir())
        local k, d = kinda(), disabled()
        check("switch to Kinda: Home on, user's bar choice kept, header back to default",
            k.home == true and k.navbar == false and k.library_header == nil, "home=" .. tostring(k.home) .. " navbar=" .. tostring(k.navbar) .. " header=" .. tostring(k.library_header))
        check("switch to Kinda: Bookshelf off, Kinda on, start_with not bookshelf",
            d.bookshelf == true and not d.kinda and G_reader_settings:readSetting("start_with") ~= "bookshelf")
        check("switch to Kinda: saved record removed, size back to Kinda's default (Large)",
            G_reader_settings:readSetting("crossplay_kinda_saved") == nil and k.ui_size == nil, tostring(k.ui_size))
        check("menu reads Kinda", Home.current(pluginsDir()) == "kinda")
        -- the other routes out of the hybrid restore Kinda's settings too
        Home.set("bookshelf_kinda", pluginsDir())
        Home.set("bookshelf", pluginsDir())
        k, d = kinda(), disabled()
        -- (Kinda's Home was switched on by the step above, so that is the value to come back)
        check("hybrid -> plain Bookshelf: Kinda off, values restored, menu reads Bookshelf",
            d.kinda == true and not d.bookshelf and k.home == true and k.navbar == false and k.library_header == nil
            and Home.current(pluginsDir()) == "bookshelf",
            "kinda=" .. tostring(d.kinda) .. " bookshelf=" .. tostring(d.bookshelf) .. " home=" .. tostring(k.home) .. " navbar=" .. tostring(k.navbar) .. " header=" .. tostring(k.library_header) .. " current=" .. Home.current(pluginsDir()))
        Home.set("bookshelf_kinda", pluginsDir())
        Home.set("filebrowser", pluginsDir())
        k, d = kinda(), disabled()
        check("hybrid -> file browser: both off, values restored, menu reads file browser",
            d.kinda == true and d.bookshelf == true and k.home == true and k.navbar == false and k.library_header == nil
            and Home.current(pluginsDir()) == "filebrowser" and G_reader_settings:readSetting("crossplay_kinda_saved") == nil,
            "kinda=" .. tostring(d.kinda) .. " bookshelf=" .. tostring(d.bookshelf) .. " home=" .. tostring(k.home) .. " current=" .. Home.current(pluginsDir()))
        Home.set("kinda", pluginsDir())
        check("back to Kinda for the next start", Home.current(pluginsDir()) == "kinda")
    end)
else
    step(2, function()
        clearNotices()
        check("Kinda Home on top again", topName() == "kinda_home", stack())
        check("Bookshelf not loaded", not loaded("bookshelf"))
        local k = kinda()
        check("Kinda settings: Home on, user's bottom-bar choice kept", k.home == true and k.navbar == false)
        shot("hybrid-kinda-again")
    end)
end
run(1)
