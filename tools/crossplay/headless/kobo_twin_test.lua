-- The Kobo as the Verta's twin. Driven by tools/crossplay/kobotwin/run_e2e.sh (phases a and b, see there).
-- Prints CHECK lines and "KOBOTWIN <phase> PASS" / "KOBOTWIN <phase> FAIL n".
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local Device = require("device")
local Key = require("device/key")
local ReaderUI = require("apps/reader/readerui")
local FM = require("apps/filemanager/filemanager")
local ReadHistory = require("readhistory")
local DocSettings = require("docsettings")
local shots, home = os.getenv("KO_SHOTS"), os.getenv("KO_HOME")
local phase, real = os.getenv("KT_PHASE"), os.getenv("KT_REAL") == "1"
local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-72s %s %s\n", phase .. ": " .. name, ok and "PASS" or "FAIL", extra ~= nil and tostring(extra) or ""))
    if not ok then failed = failed + 1 end
end
local function shot(name)
    UIManager:forceRePaint()
    Device.screen:shot(shots .. "/" .. name .. ".png")
end
local function finish()
    io.stderr:write(failed == 0 and ("KOBOTWIN " .. phase .. " PASS\n") or ("KOBOTWIN " .. phase .. " FAIL " .. failed .. "\n"))
    G_reader_settings:flush()
    UIManager:quit()
end
--- One step after another; a step that raises ends the test.
local function steps(list)
    local i = 0
    local function nxt()
        i = i + 1
        local s = list[i]
        if not s then return finish() end
        UIManager:scheduleIn(s[1], function()
            local ok, err = xpcall(s[2], debug.traceback)
            if not ok then check("step " .. i, false, err) return finish() end
            nxt()
        end)
    end
    nxt()
end
local function closeDialogs()
    for i = #UIManager._window_stack, 1, -1 do
        local w = UIManager._window_stack[i].widget
        if w.ok_callback or w.text and w.timeout then UIManager:close(w) end
    end
end
local function dialogText()
    for i = #UIManager._window_stack, 1, -1 do
        local w = UIManager._window_stack[i].widget
        if type(w.text) == "string" and w.ok_callback then return w.text end
    end
end
local function toast()
    for i = #UIManager._window_stack, 1, -1 do
        local w = UIManager._window_stack[i].widget
        if w.toast and type(w.text) == "string" then return w.text end
    end
end
local function press(kind, name) UIManager:sendEvent(Event:new(kind, Key:new(name, {}))) end
local said, ui_repaint
local turn_lines = {}
local cp = function() return (ReaderUI.instance or FM.instance).crossplay end
local dir = home .. "/plugins"
local Home = require("crossplay_home")

if phase == "a" then
    steps({
        { 8, function()
            check("this start was on Kinda's home", G_reader_settings:readSetting("start_with") == "bookshelf"
                and require("crossplay_home").current(dir) == "bookshelf_kinda", Home.current(dir))
            check("a restart is asked for, once", (dialogText() or ""):find("Verta", 1, true) ~= nil, dialogText())
            local layout = G_reader_settings:readSetting("amboss_article_layout_v1") or {}
            check("articles are left-aligned and hyphenated", layout.hyphenation == true and (layout.alignment or {}).text_align_most_left == true)
            do -- his own choice in Aa is kept, and the setup does not come back
                local KS = require("crossplay_kobosetup")
                G_reader_settings:saveSetting("amboss_article_layout_v1", { hyphenation = false, copt_font_size = 31 })
                check("... once only", KS.articles(Device) == false and G_reader_settings:readSetting("amboss_article_layout_v1").alignment == nil)
                G_reader_settings:delSetting(KS.ARTICLES)
                KS.articles(Device)
                local l = G_reader_settings:readSetting("amboss_article_layout_v1")
                check("... and what he chose himself stays", l.hyphenation == false and l.copt_font_size == 31 and l.alignment.text_align_most_left == true)
                G_reader_settings:saveSetting("amboss_article_layout_v1", layout)
            end
            do -- fewer refreshes on the colour panel, once, and never over his own choice
                local KS = require("crossplay_kobosetup")
                local real = require("crossplay_shelf_tweaks").store()
                check("quieter refreshes are set", G_reader_settings:isFalse("refresh_on_pages_with_images") and G_reader_settings:isFalse("flash_ui")
                    and G_reader_settings:isTrue("avoid_flashing_ui") and real ~= nil and real.read("shelf_page_animation") == "off"
                    and real.read("full_screen_animation") == "off")
                local kept = { shelf_page_animation = "slow" }
                local stub = { read = function(k) return kept[k] end, save = function(k, v) kept[k] = v end }
                G_reader_settings:saveSetting("flash_ui", true)
                check("... once only", KS.screen(Device, stub) == false and kept.full_screen_animation == nil)
                G_reader_settings:delSetting(KS.SCREEN)
                KS.screen(Device, stub)
                check("... and his own choices stay", G_reader_settings:isTrue("flash_ui") and kept.shelf_page_animation == "slow"
                    and kept.full_screen_animation == "off")
                G_reader_settings:saveSetting("flash_ui", false)
            end
            check("the accelerometer is off", G_reader_settings:isTrue("input_ignore_gsensor") and Device.test_gsensor == false)
            shot("a-restart-question")
            closeDialogs()
        end },
    })
    return
end

if phase == "c" then
    -- A book opens as the reader is held, whatever it was closed in; the page buttons by position.
    local book = home .. "/books/" .. os.getenv("KT_OPEN")
    local Screen = Device.screen
    local map = Device.input.rotation_map
    local function reads(name, rota) return map[rota] and map[rota][name] or name end
    check("buttons on the right (0): the upper one is forward", reads("RPgBack", 0) == "RPgFwd" and reads("RPgFwd", 0) == "RPgBack")
    check("buttons on the left (2): the upper one is forward", reads("RPgFwd", 2) == "RPgFwd" and reads("RPgBack", 2) == "RPgBack")
    check("landscape: the right-hand one is forward", reads("RPgBack", 1) == "RPgFwd" and reads("RPgFwd", 3) == "RPgFwd")
    local function openAt(rota)
        local now = Screen:getRotationMode()
        if now ~= rota then require("crossplay_corner").rotateLibrary(FM.instance, (rota - now) % 4) end
    end
    steps({
        { 8, function() closeDialogs() openAt(2) end },
        { 3, function()
            check("the library is held with the buttons on the left", Screen:getRotationMode() == 2, Screen:getRotationMode())
            ReaderUI:showReader(book)
        end },
        { 5, function()
            check("the book opens that way", ReaderUI.instance ~= nil and Screen:getRotationMode() == 2, Screen:getRotationMode())
            check("the light's own message, with the level, is installed", ReaderUI.instance._crossplay_light_notices == true
                or not Device:hasFrontlight(), "front light " .. tostring(Device:hasFrontlight()))
            check("holding both buttons switches touch", require("util").tableSize(G_reader_settings:readSetting("buttonshortcuts").actions.hold_combo or {}) == 1)
            check("no late re-layout of the text", G_reader_settings:readSetting("cre_partial_rerendering") == false)
            ReaderUI.instance:handleEvent(Event:new("SetRotationMode", 1))
        end },
        { 2, function() ReaderUI.instance:onHome() end }, -- as he leaves a book: back to the library
        { 2, function()
            if not FM.instance then FM:showFiles(home .. "/books") end
        end },
        { 3, function() openAt(0) end },
        { 3, function() ReaderUI:showReader(book) end },
        { 5, function()
            check("closed in landscape, opened upright: upright", ReaderUI.instance ~= nil and Screen:getRotationMode() == 0, Screen:getRotationMode())
            shot("c-1-book")
            ReaderUI.instance:onClose()
        end },
    })
    return
end

if phase == "d" then
    -- The Libra has no Home button: both page buttons together are one (Asir, Dec 30: "There's no good, easy way to go
    -- to the home screen without that dedicated button"). The presses are the reader's: down, down, up, up.
    local book = home .. "/books/" .. os.getenv("KT_OPEN")
    local Notification = require("ui/widget/notification")
    local Core
    local function conf() return Core.getConf() end
    local function top()
        for i = #UIManager._window_stack, 1, -1 do
            local w = UIManager._window_stack[i].widget
            if not w.toast then return w end
        end
    end
    local function stack()
        local t = {}
        for _i, e in ipairs(UIManager._window_stack) do t[#t + 1] = tostring(e.widget.name or e.widget.item_id or e.widget.title or "?") end
        return table.concat(t, " > ")
    end
    local function onShelf() return top() ~= nil and top().name == "bookshelf" end
    local function inBook() return ReaderUI.instance ~= nil and top() == ReaderUI.instance end
    local function pair(first, second)
        first, second = first or "RPgFwd", second or "RPgBack"
        press("KeyPress", first) press("KeyPress", second)
        press("KeyRelease", first) press("KeyRelease", second)
    end
    local function one(name) press("KeyPress", name) press("KeyRelease", name) end
    local function page() return ReaderUI.instance and ReaderUI.instance.document:getCurrentPage() end
    local function app(id)
        local shelf = (ReaderUI.instance or FM.instance or {}).shelf or require("pluginloader"):getPluginInstance("shelf")
        for _i, desc in ipairs(shelf:discover()) do if desc.id == id then shelf:openItem(desc) end end
    end
    local shown
    local real_show = UIManager.show
    UIManager.show = function(self, w, ...)
        if w and w.toast and type(w.text) == "string" then shown = w.text end
        return real_show(self, w, ...)
    end
    local at, turns
    steps({
        { 8, function()
            closeDialogs()
            Core = require("pluginloader"):getPluginInstance("buttonshortcuts").Core
            check("both page buttons are Home", conf().actions.combo.crossplay_home == true and conf().actions.combo.full_refresh == nil)
            local labels = {}
            for _i, item in ipairs(require("pluginloader"):getPluginInstance("buttonshortcuts"):genMenu()) do
                labels[#labels + 1] = item.text_func and item.text_func() or item.text or ""
            end
            local menu = table.concat(labels, " | ")
            check("the menu says so", menu:find("Both page buttons: Home button", 1, true) ~= nil, menu)
            check("and that holding both switches touch", menu:find("Hold both page buttons: Toggle touch screen", 1, true) ~= nil)
            ReaderUI:showReader(book)
        end },
        { 5, function()
            check("in the book", inBook(), stack())
            at = page()
            one("RPgFwd")
        end },
        { 1, function()
            check("one button alone still turns the page", page() == at + 1, tostring(at) .. " -> " .. tostring(page()))
            at = page()
            press("KeyPress", "RPgFwd") press("KeyPress", "RPgBack")
        end },
        { 0.3, function()
            check("nothing happens while they are down", inBook() and page() == at, stack())
            press("KeyRelease", "RPgFwd") press("KeyRelease", "RPgBack")
        end },
        { 3, function()
            check("both together in a book: the home screen", onShelf(), stack())
            check("no page was turned on the way", ReaderUI.instance == nil or page() == at, page())
            shot("d-1-home")
            pair()
        end },
        { 0.2, function() check("on the shelf the first press waits for a second", onShelf(), stack()) pair("RPgBack", "RPgFwd") end },
        { 5, function()
            check("twice on the home screen: back in the last book", inBook() and ReaderUI.instance.document.file == book, stack())
            check("at its page", page() == at, page())
            ReaderUI.instance:handleEvent(Event:new("ShowToc"))
        end },
        { 1.5, function() check("the contents are over the book", ReaderUI.instance ~= nil and not inBook(), stack()) pair() end },
        { 1.5, function()
            check("over a menu: closes it, the book stays", inBook(), stack())
            pair()
        end },
        { 3, function()
            check("home again", onShelf(), stack())
            app("calculator")
        end },
        { 1.5, function() check("an app is open", top().item_id == "calculator", stack()) pair() end },
        { 2, function()
            check("both together in an app: the home screen", onShelf(), stack())
            app("readingstats")
        end },
        { 2.5, function() check("Reading Stats is open", top().item_id == "readingstats", stack()) pair() end },
        { 0.25, function() pair() end },
        { 5, function()
            check("twice in an app: the last book", inBook(), stack())
            pair()
        end },
        -- An unhurried second pair: its first button inside the window, its second after it (Asir, Dec 31).
        { 3, function() check("home for the slow pair", onShelf(), stack()) pair() end },
        { 0.3, function() press("KeyPress", "RPgFwd") end },
        { 0.35, function()
            check("one button of the second pair is down: still waiting", Core.home_pending == true, stack())
            press("KeyPress", "RPgBack") press("KeyRelease", "RPgFwd") press("KeyRelease", "RPgBack")
        end },
        { 5, function() check("a slow second pair: the last book", inBook(), stack()) pair() end },
        { 3, function()
            check("home for the rocked pair", onShelf(), stack())
            press("KeyPress", "RPgFwd") press("KeyPress", "RPgBack") press("KeyRelease", "RPgFwd")
        end },
        { 0.2, function()
            press("KeyPress", "RPgFwd") press("KeyRelease", "RPgFwd") press("KeyRelease", "RPgBack")
        end },
        { 5, function() check("second pair with one button never let go: the last book", inBook(), stack()) pair() end },
        { 3, function() check("home for the single pair", onShelf(), stack()) pair() end },
        { 1, function() check("a single pair does not go on waiting", Core.home_pending == nil and onShelf(), stack()) ReaderUI:showReader(book) end },
        { 5, function()
            check("in the book for landscape", inBook(), stack())
            ReaderUI.instance:handleEvent(Event:new("SetRotationMode", 1))
        end },
        { 2, function() pair() end },
        { 3, function()
            check("held in landscape: the home screen too", onShelf(), stack())
            Core.rotate(-1)
        end },
        { 2, function() ReaderUI:showReader(book) end },
        { 5, function()
            check("in the book once more", inBook(), stack())
            turns = Device.screen:getRotationMode()
            shown = nil
            press("KeyPress", "RPgBack") press("KeyPress", "RPgFwd")
        end },
        { 1.4, function()
            check("both held: touch is off, and the note says how to get it back", Core.touch_user_off == true
                and (shown or ""):find("Hold both", 1, true) ~= nil, shown)
            press("KeyRelease", "RPgBack") press("KeyRelease", "RPgFwd")
        end },
        { 1.5, function()
            check("... and that is no Home, no turn of the screen", inBook() and Device.screen:getRotationMode() == turns, stack())
            press("KeyPress", "RPgBack") press("KeyPress", "RPgFwd")
        end },
        { 1.4, function()
            check("both held again: touch is on", Core.touch_user_off == false, shown)
            press("KeyRelease", "RPgBack") press("KeyRelease", "RPgFwd")
            Core.touch_user_off = true
            pair()
        end },
        { 3, function()
            check("Home from a book turns touch back on, as on the Verta", onShelf() and Core.touch_user_off == false, stack())
            -- What he set himself stays; KOReader's own File browser becomes Home; the choice is made once.
            conf().actions.combo, conf().pair_home_rev = { toggle_frontlight = true }, nil
            Core.applyTouchDefault(Device)
            check("another action he gave the pair is kept", conf().actions.combo.toggle_frontlight == true and not Core.pairIsHome())
            conf().actions.combo, conf().pair_home_rev = { filemanager = true }, nil
            Core.applyTouchDefault(Device)
            check("File browser on the pair becomes Home", Core.pairIsHome() and conf().actions.combo.filemanager == nil)
            conf().actions.combo = { full_refresh = true }
            Core.applyTouchDefault(Device)
            check("switched back by him: not changed again", conf().actions.combo.full_refresh == true and not Core.pairIsHome())
            local model = Device.model
            Device.model = "PB635"
            conf().actions.combo, conf().pair_home_rev = { full_refresh = true }, nil
            Core.applyTouchDefault(Device)
            check("the Verta keeps its full refresh", conf().actions.combo.full_refresh == true and conf().pair_home_rev == nil)
            conf().actions.combo = { crossplay_home = true }
            check("and never a timer for holding both", not Core.pairIsHome())
            Device.model = model
        end },
    })
    return
end

if phase == "e" then
    -- The same with a finger (Asir, Dec 30: "Could there be a screen gesture or something for the Home Screen too?
    -- Pressing the back/forward button together isn't as comfortable as just the home button."). The strokes go in as
    -- the panel's own events, so KOReader reads them, and reports them on the way, as on the reader.
    local ffi = require("ffi")
    local C = ffi.C
    require("ffi/linux_input_h")
    local util = require("ffi/util")
    local Screen = Device.screen
    local book = home .. "/books/" .. os.getenv("KT_OPEN")
    local Core, PB
    local read = {} -- what KOReader's detector called the last stroke
    local function top()
        for i = #UIManager._window_stack, 1, -1 do
            local w = UIManager._window_stack[i].widget
            if not w.toast then return w end
        end
    end
    local function stack()
        local t = {}
        for _i, e in ipairs(UIManager._window_stack) do t[#t + 1] = tostring(e.widget.name or e.widget.item_id or e.widget.title or "?") end
        return table.concat(t, " > ") .. " [" .. table.concat(read, ", ") .. "]"
    end
    local function onShelf() return top() ~= nil and top().name == "bookshelf" end
    local function inBook() return ReaderUI.instance ~= nil and top() == ReaderUI.instance end
    local function page() return ReaderUI.instance and ReaderUI.instance.document:getCurrentPage() end
    --- Where the panel, which does not turn with the screen, has this point of the screen.
    local function raw(x, y)
        local W, H, r = Screen:getWidth(), Screen:getHeight(), Screen:getRotationMode()
        if r == 1 then return y, W - x elseif r == 2 then return W - x, H - y elseif r == 3 then return H - y, x end
        return x, y
    end
    --- A finger along `points` (shares of the screen as it is held), `ms` between the frames.
    local function finger(points, ms)
        local sec, usec = util.gettime()
        local t0, evs = sec * 1000000 + usec, {}
        local function add(k, type_, code, value)
            local us = t0 + k * ms * 1000
            evs[#evs + 1] = { type = type_, code = code, value = value, time = { sec = math.floor(us / 1000000), usec = us % 1000000 } }
        end
        for k, p in ipairs(points) do
            local x, y = raw(p[1] * Screen:getWidth(), p[2] * Screen:getHeight())
            add(k, C.EV_ABS, C.ABS_MT_SLOT, 0)
            if k == 1 then add(k, C.EV_ABS, C.ABS_MT_TRACKING_ID, 0) end
            add(k, C.EV_ABS, C.ABS_MT_POSITION_X, math.floor(x))
            add(k, C.EV_ABS, C.ABS_MT_POSITION_Y, math.floor(y))
            add(k, C.EV_SYN, C.SYN_REPORT, 0)
        end
        add(#points + 1, C.EV_ABS, C.ABS_MT_SLOT, 0)
        add(#points + 1, C.EV_ABS, C.ABS_MT_TRACKING_ID, -1)
        add(#points + 1, C.EV_SYN, C.SYN_REPORT, 0)
        read = {}
        for _i, ev in ipairs(evs) do
            for _j, e in ipairs(Device.input:handleTouchEv(ev) or {}) do
                local g = e.args[1]
                if read[#read] ~= g.ges then read[#read + 1] = g.ges end
                UIManager:handleInputEvent(e)
            end
        end
    end
    local function line(x0, y0, x1, y1, n)
        local t = {}
        for k = 0, n do t[#t + 1] = { x0 + (x1 - x0) * k / n, y0 + (y1 - y0) * k / n } end
        return t
    end
    local function up() finger(line(0.55, 0.99, 0.52, 0.7, 8), 15) end
    local function app(id)
        local shelf = (ReaderUI.instance or FM.instance or {}).shelf or require("pluginloader"):getPluginInstance("shelf")
        for _i, desc in ipairs(shelf:discover()) do if desc.id == id then shelf:openItem(desc) end end
    end
    --- What an edge slide opened: the light's in a book is KOReader's Gestures plugin, which wants a front light, and this
    -- KOReader has none. All that counts here is that the stroke was not Home.
    local function closeOver()
        while top() and top() ~= ReaderUI.instance do UIManager:close(top()) end
    end
    local at, dialog, viewer
    local list = {
        { 8, function()
            closeDialogs()
            Core = require("pluginloader"):getPluginInstance("buttonshortcuts").Core
            PB = require("kinda/page_browser")
            for _i, item in ipairs(require("pluginloader"):getPluginInstance("buttonshortcuts"):genMenu()) do
                if (item.text or ""):find("Swipe up from the bottom edge", 1, true) then at = item end
            end
            check("the menu has a row for it, on", at ~= nil and at.checked_func() == true)
            ReaderUI:showReader(book)
        end },
        { 5, function() check("in the book", inBook(), stack()) at = page() up() end },
        { 0.1, function() check("Kinda's page browser did not open on the way", not PB.is_shown(), stack()) end },
        { 3, function()
            check("a stroke up from the bottom edge in a book: the home screen", onShelf(), stack())
            check("no page was turned", ReaderUI.instance == nil or page() == at, page())
            up()
        end },
        { 0.25, function() up() end },
        { 5, function()
            check("twice on the home screen: back in the last book, at its page", inBook() and page() == at, stack() .. " " .. tostring(page()))
            finger(line(0.55, 0.88, 0.52, 0.6, 8), 15)
        end },
        { 1.5, function()
            check("begun above the edge: the page browser, as before", PB.is_shown() and not inBook(), stack())
            up()
        end },
        { 1.5, function() check("over it: closed, the book stays", not PB.is_shown() and inBook(), stack()) finger(line(0.5, 0.99, 0.5, 0.75, 30), 60) end },
        { 3, function()
            check("a slow drag, 1.8 s: the home screen", onShelf() and read[#read] == "pan_release", stack())
            ReaderUI:showReader(book)
        end },
        { 4, function()
            check("in the book again", inBook(), stack())
            local there = line(0.5, 0.99, 0.5, 0.75, 8)
            for _i, p in ipairs(line(0.5, 0.75, 0.5, 0.97, 8)) do there[#there + 1] = p end
            finger(there, 15)
        end },
        { 1.5, function() check("up and back down: called off", inBook() and page() == at and not PB.is_shown(), stack()) finger(line(0.5, 0.99, 0.5, 0.92, 5), 15) end },
        { 1.5, function() check("too short: nothing", inBook() and page() == at and not PB.is_shown(), stack()) finger(line(0.7, 0.98, 0.3, 0.97, 8), 15) end },
        { 1.5, function() check("along the bottom to the left: the next page", inBook() and page() == at + 1, stack() .. " " .. page()) finger(line(0.3, 0.98, 0.7, 0.97, 8), 15) end },
        { 1.5, function() check("to the right: back", inBook() and page() == at, stack() .. " " .. page()) finger(line(0.05, 0.99, 0.05, 0.6, 8), 15) end },
        { 1.5, function() check("up the left edge: the light's, not Home", not onShelf() and ReaderUI.instance ~= nil, stack()) closeOver() finger(line(0.95, 0.99, 0.95, 0.6, 8), 15) end },
        { 1.5, function()
            check("up the right edge: the same", not onShelf() and ReaderUI.instance ~= nil, stack())
            closeOver()
            -- A thumb from the corner of the hand: an arc.
            finger({ { 0.62, 0.99 }, { 0.6, 0.93 }, { 0.56, 0.87 }, { 0.5, 0.82 }, { 0.42, 0.78 } }, 25)
        end },
        { 3, function() check("a thumb's arc: the home screen", onShelf(), stack()) ReaderUI:showReader(book) end },
        -- The strokes that did nothing before Dec 31: begun 12 mm up, and more sideways than up.
        { 5, function() finger(line(0.5, 0.915, 0.48, 0.7, 8), 15) end },
        { 3, function() check("begun a little higher: the home screen", onShelf(), stack()) ReaderUI:showReader(book) end },
        { 5, function() finger(line(0.75, 0.98, 0.45, 0.8, 8), 15) end },
        { 3, function() check("a slanted stroke: the home screen", onShelf(), stack()) app("calculator") end },
        { 1.5, function() check("an app is open", top().item_id == "calculator", stack()) up() end },
        { 2, function() check("in an app: the home screen", onShelf(), stack()) app("readingstats") end },
        { 2.5, function() check("Reading Stats is open", top().item_id == "readingstats", stack()) up() end },
        { 2, function()
            check("in Reading Stats: the home screen, not its next page", onShelf(), stack())
            G_reader_settings:saveSetting("virtual_keyboard_enabled", true) -- this KOReader has a real one, too
            dialog = require("ui/widget/inputdialog"):new{ title = "Test", input = "", buttons = { { { text = "Close", id = "close", callback = function() UIManager:close(dialog) end } } } }
            UIManager:show(dialog)
            dialog:onShowKeyboard()
        end },
        { 1.5, function() up() end },
        { 1.5, function()
            check("over the keyboard: left to the keys", UIManager:isWidgetShown(dialog) and dialog:isKeyboardVisible() == true
                and stack():find("VirtualKeyboard", 1, true) ~= nil, stack())
            dialog:onCloseKeyboard()
            UIManager:close(dialog)
            viewer = require("ui/widget/imageviewer"):new{ image = require("ffi/blitbuffer").new(300, 300), fullscreen = true, with_title_bar = false }
            UIManager:show(viewer)
        end },
        { 1, function() up() end },
        { 1.5, function()
            check("over a picture: moves the picture", UIManager:isWidgetShown(viewer), stack())
            UIManager:close(viewer)
        end },
    }
    for _i, r in ipairs({ 1, 2, 3 }) do
        list[#list + 1] = { 0.5, function() ReaderUI:showReader(book) end }
        list[#list + 1] = { 4, function() ReaderUI.instance:handleEvent(Event:new("SetRotationMode", r)) end }
        list[#list + 1] = { 2.5, function() check("turned to " .. r .. ", in the book", inBook() and Screen:getRotationMode() == r, stack()) up() end }
        list[#list + 1] = { 3, function() check("turned to " .. r .. ": from the edge that is at the bottom now", onShelf(), stack()) end }
    end
    list[#list + 1] = { 0.5, function() ReaderUI:showReader(book) end }
    list[#list + 1] = { 4, function() Core.touch_user_off = true up() end }
    list[#list + 1] = { 2, function()
        check("touch switched off: no Home from a brush of the edge", inBook(), stack())
        Core.touch_user_off = false
        Core.getConf().home_swipe = false
        up()
    end }
    list[#list + 1] = { 2, function()
        check("switched off in the menu: the page browser, as before", PB.is_shown(), stack())
        Core.getConf().home_swipe = nil
        local model = Device.model
        Device.model = "PB635"
        check("the Verta has its button: off there", not Core.homeSwipeOn())
        Core.getConf().home_swipe = true
        check("... unless he switches it on", Core.homeSwipeOn())
        Core.getConf().home_swipe = nil
        Device.model = model
    end }
    steps(list)
    return
end

local feed = require("rapidjson").load(os.getenv("KT_FEED_FILE"))
local open_rel = os.getenv("KT_OPEN")
local open_file = home .. "/books/" .. open_rel
local open_item, with_file, rows = nil, {}, 0
for _i, b in ipairs(feed.books) do
    rows = rows + #b.pages
    if type(b.path) == "string" and require("libs/libkoreader-lfs").attributes(home .. "/books/" .. b.path, "mode") == "file" then
        with_file[#with_file + 1] = b
        if b.path == open_rel then open_item = b end
    end
end
table.sort(with_file, function(x, y) return x.last > y.last end)
local function count(sql)
    local conn = require("lua-ljsqlite3/init").open(require("datastorage"):getSettingsDir() .. "/statistics.sqlite3")
    local n = tonumber(conn:rowexec(sql))
    conn:close()
    return n
end
local Core
steps({
    { 9, function()
        closeDialogs()
        local bw = require("lib/bookshelf_widget").live
        check("Bookshelf is the home screen with Kinda loaded", bw ~= nil and Home.current(dir) == "bookshelf_kinda", Home.current(dir))
        check("no second restart question", dialogText() == nil, dialogText())
        local Store = require("lib/bookshelf_settings_store")
        check("a grid of 6 by 2, the menu on the right", Store.read("bookshelf_columns") == 6 and Store.read("bookshelf_rows") == 2
            and bw:_startMenuPosition() == "right")
        local lines = require("crossplay_shelflog").lines(require("lib/bookshelf_tab_model").load(), home .. "/books/AMBOSS")
        for i, l in ipairs(lines) do io.stderr:write("SHELF " .. l .. "\n") end
        check("Home: covers by author, without AMBOSS", (lines[1] or ""):find("covers; sort author_surname, series_name, series_index; filters leaves out", 1, true) ~= nil, lines[1])
        check("Recent: covers with series boxes, AMBOSS too", (lines[2] or ""):find("covers, rows 2, series boxes, tiles stack; sort last_opened desc; filters none", 1, true) ~= nil, lines[2])
        check("set up once", G_reader_settings:readSetting("crossplay_kobosetup_rev") == 1)
        shot("b-1-home")
        check("the other reader's books came in on their own at the first start", #ReadHistory.hist == #with_file, #ReadHistory.hist)
        cp():importX4Stats(true)
    end },
    { 12, function()
        check("every page of the other reader is in the statistics", count("SELECT count(*) FROM page_stat_data;") == rows,
            count("SELECT count(*) FROM page_stat_data;") .. " of " .. rows)
        check("each book once", count("SELECT count(*) FROM book;") == count("SELECT count(DISTINCT md5) FROM book;"), count("SELECT count(*) FROM book;"))
        check("the Recent list holds every one of its books", #ReadHistory.hist == #with_file, #ReadHistory.hist .. " of " .. #with_file)
        local same = true
        for i, b in ipairs(with_file) do
            if not ReadHistory.hist[i] or ReadHistory.hist[i].time ~= b.last then same = false end
        end
        check("in the order they were read, at those times", same)
        check("the newest is the current book", G_reader_settings:readSetting("lastfile") == ReadHistory.hist[1].file, ReadHistory.hist[1].file:match("[^/]+$"))
        check("a book has its percentage before it is opened", math.abs((DocSettings:open(open_file):readSetting("percent_finished") or 0) - open_item.pct) < 0.001)
        do -- Reading Stats' "Open book" finds each of them before it was ever opened here, also one 0.6.2 left without its MD5
            local StatFiles = require("shelf/items/readingstats/files")
            local other = home .. "/books/" .. with_file[#with_file].path
            local ds = DocSettings:open(other)
            local md5 = ds:readSetting("partial_md5_checksum")
            local found = StatFiles.find(md5)
            check("Reading Stats finds a book never opened here", found ~= nil and found:match("[^/]+$") == other:match("[^/]+$"), found)
            ds:delSetting("partial_md5_checksum")
            ds:flush()
            require("crossplay_history").seedSidecar({ file = other, md5 = md5, pct = 0.5, last = os.time() })
            check("a place without its MD5 gets it at the next sync", DocSettings:open(other):readSetting("partial_md5_checksum") == md5)
        end
        local bw = require("lib/bookshelf_widget").live
        if bw._setActiveChip then bw:_setActiveChip("recent") elseif bw.setActiveTab then bw:setActiveTab("recent") end
        require("lib/bookshelf_settings_store").save("active_chip", "recent")
        bw.chip = "recent"
        bw:_rebuild()
        UIManager:setDirty(bw, "ui")
    end },
    { 6, function()
        shot("b-2-recent")
        cp():importX4Stats(true)
    end },
    { 8, function()
        check("a second time changes nothing", count("SELECT count(*) FROM page_stat_data;") == rows and #ReadHistory.hist == #with_file)
        ReaderUI:showReader(open_file)
    end },
    { real and 15 or 5, function()
        local ui = ReaderUI.instance
        local top = UIManager._window_stack[#UIManager._window_stack].widget
        check("nothing over the page: no question about an older version", top == ui, top.text or top.name)
        check("a page of the current engine", ui.doc_settings:readSetting("cre_dom_version") == ui.document:getLatestDomVersion())
        check("the book opens where the other reader was", ui and math.abs(ui.rolling:getLastPercent() - open_item.pct) < 0.02,
            ui and string.format("%.3f, want %.3f", ui.rolling:getLastPercent(), open_item.pct))
        check("statistics use the same row", count("SELECT count(*) FROM book WHERE md5 = '" .. ui.doc_settings:readSetting("partial_md5_checksum") .. "';") == 1)
        shot("b-3-book")
        Core = nil
        for _i, m in ipairs(ui) do if m.name == "buttonshortcuts" then Core = m end end
        -- What is on the screen at each repaint asked for at once: the start of the turn must be there before the turn is.
        said = {}
        local repaint = UIManager.forceRePaint
        UIManager.forceRePaint = function(...)
            repaint(...)
            local text = toast()
            if text and text:find("You can let go", 1, true) then
                said[#said + 1] = { text = text, rota = Device.screen:getRotationMode() }
                Device.screen:shot(shots .. "/b-4-turning.png")
            end
        end
        ui_repaint = rawget(UIManager, "_repaint")
        local logger = require("logger")
        local info = logger.info
        logger.info = function(...)
            local s = tostring((...))
            if s:find("ButtonShortcuts TURN", 1, true) then turn_lines[#turn_lines + 1] = s end
            return info(...)
        end
        press("KeyPress", "RPgFwd")
    end },
    { 0.25, function() check("0.25 s is not a hold yet", Device.screen:getRotationMode() == 0, Device.screen:getRotationMode()) end },
    { 0.4, function()
        check("the upper button held: turned right after 0.4 s", Device.screen:getRotationMode() == 1, Device.screen:getRotationMode())
        check("said before the turn, once: turning right, let go", #said == 1 and said[1].rota == 0
            and said[1].text:find("Turning right", 1, true) ~= nil, #said .. " " .. tostring(said[1] and said[1].rota))
    end },
    { 0.3, function()
        check("a note says so, and that holding on turns again", (toast() or ""):find("Keep holding", 1, true) ~= nil, toast())
        local notes = 0
        for _i, e in ipairs(UIManager._window_stack) do if e.widget.toast then notes = notes + 1 end end
        check("one note, not KOReader's own as well", notes == 1, notes)
        local Timing = package.loaded["turn_timing"]
        check("the turn was timed, and the timing is over", Timing ~= nil and Timing.running() == false)
        check("... the reader's methods are its own again", rawget(UIManager, "_repaint") == ui_repaint
            and rawget(ReaderUI.instance.document, "getCurrentPos") == nil and rawget(ReaderUI.instance.rolling, "handleEvent") == nil)
        local line = turn_lines[1] or ""
        local total, sum = tonumber(line:match("TURN (%d+) ms")), 0
        for ms in line:gsub("^.-%):?", "", 1):gsub("; panel %d+ more", ""):gmatch(" (%-?%d+)%f[,%z]") do sum = sum + tonumber(ms) end
        check("... two lines, whose steps add up to the total", #turn_lines == 2 and total ~= nil and math.abs(total - sum) <= 12,
            line .. " | sum " .. sum)
        check("... with the page's layout and drawing among them", line:find("layout", 1, true) and line:find("draw page", 1, true))
        shot("b-4-turned")
        press("KeyRepeat", "RPgFwd")
    end },
    { 0.8, function()
        press("KeyRepeat", "RPgFwd")
        check("not again before a second", Device.screen:getRotationMode() == 1)
    end },
    { 0.4, function() press("KeyRepeat", "RPgFwd") end },
    { 0.4, function()
        check("held a second more: half a turn", Device.screen:getRotationMode() == 2, Device.screen:getRotationMode())
        check("its note is the only one", (toast() or ""):find("halfway", 1, true) ~= nil, toast())
        press("KeyRelease", "RPgFwd")
    end },
    { 2.5, function()
        check("the note goes by itself", toast() == nil, toast())
        local Corner = require("crossplay_corner")
        check("the rotation menu says auto-rotate is off", Corner.autoRotateOff() == true)
        check("turned on, the accelerometer works", Corner.toggleAutoRotate() == false and Device.test_gsensor == true)
        check("turned off, it does not", Corner.toggleAutoRotate() == true and Device.test_gsensor == false)
        require("ui/event")
        ReaderUI.instance:handleEvent(Event:new("SetRotationMode", 0))
    end },
    { 1, function() ReaderUI.instance:onClose() end },
})
