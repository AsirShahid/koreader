--[[--
Fixes and shortcuts for Kinda: the control centre (below) and CrossPlay as the first row of its Settings list
(addSettingsRow, at the end of this file).

Fix 1: Kinda's control centre (the panel a swipe down from the top opens, with Wi-Fi, dark mode, rotate and a
brightness slider).

The front light came on by itself whenever the panel was opened by swiping down in a book, even with the light off
(Asir, Dec 12: "if I'm reading and I open the kinda top menu, the light automatically turns on even if it was
off"). Kinda opens the panel on the first downward pan of the swipe (kinda/reader.lua, kinda_top_pan), while the
finger is still moving. The rest of that swipe's pan events then reach the panel, and when the finger passes the
brightness row the slider reads them as a drag: kinda/control_centre.lua Panel:onPan -> apply_slider_x ->
set_brightness -> setIntensity. On PocketBook any level above 0 also switches the light on, so the swipe set a
level from the finger's x position and lit the light.

A new panel now ignores pans until the swipe that opened it has ended (its swipe, pan release or a tap arrives),
with a 3 s limit in case the end of that swipe never reaches the panel. A tap or drag started afterwards works as
before. Library swipes, which open the panel after the swipe has ended, are not affected. Kinda 2.8.0 has a guard of
its own (Panel.armed: no drag until the next touch); this one stays for the Kinda versions before it.
]]

local UIManager = require("ui/uimanager")
local logger = require("logger")
local Caps = require("crossplay_device")
local Hooks = require("crossplay_hooks")
local has_gettext, gettext = pcall(require, "gettext")
local _ = has_gettext and gettext or function(text) return text end

local Kinda = {
    HOLD_LIMIT_S = 3,
}

--- Make `panel` (a Kinda control-centre widget) ignore pans until its opening gesture is over.
function Kinda.guardPanel(panel)
    if type(panel) ~= "table" or panel.crossplay_guarded then return false end
    panel.crossplay_guarded = true
    panel.crossplay_hold = true
    for _i, name in ipairs({ "onPanRelease", "onSwipe", "onTap" }) do
        local orig = panel[name]
        if type(orig) == "function" then
            panel[name] = function(self, ...)
                self.crossplay_hold = nil
                return orig(self, ...)
            end
        end
    end
    local pan = panel.onPan
    if type(pan) == "function" then
        panel.onPan = function(self, ...)
            if self.crossplay_hold then return true end
            return pan(self, ...)
        end
    end
    UIManager:scheduleIn(Kinda.HOLD_LIMIT_S, function() panel.crossplay_hold = nil end)
    return true
end

--- Wraps Kinda's control-centre `show` once. False when Kinda is not loaded (Bookshelf alone, or the file
-- browser) or has changed beyond this hook (crossplay_hooks.lua says which: kinda.control_centre).
function Kinda.installControlCentre()
    local CC = Hooks.target("kinda.control_centre")
    if not CC then return false end
    if CC.crossplay_wrapped then Hooks.confirm("kinda.control_centre") return true end
    CC.crossplay_wrapped = true
    local show = CC.show
    CC.crossplay_orig_show = show -- the tests' way back to Kinda's own, for a run without this hook
    CC.show = function(...)
        local was_shown = CC.is_shown()
        local shown = show(...)
        if shown and not was_shown then
            local okp, err = pcall(function()
                local stack = UIManager._window_stack
                local top = stack and stack[#stack] and stack[#stack].widget
                if top and top.name == "kinda_control_centre" then Kinda.guardPanel(top) end
            end)
            if not okp then logger.warn("CrossPlay KINDA control centre guard failed:", err) end
        end
        return shown
    end
    Hooks.confirm("kinda.control_centre")
    return true
end

--- Kinda's "one layout for every book" (kinda/layout.lua, setting same_layout, on by default) keeps a book's
--- own font size, spacing, margins, boldness and font only when the book is marked kinda_custom_layout; otherwise
--- it strips them every time the book opens. Kinda marks a book when its layout differs from the shared one it
--- reads from KOReader's settings (copt_font_size etc., layout.lua `changed`). With those settings unset (the
--- usual state: only Aa -> Layout -> "Use for all books" writes them), the shared value is nil and Kinda's
--- comparison skips the key, so a font size (or spacing, margin, boldness) change made while reading is never
--- marked. The next reopen then drops it back to the default: Asir, Dec 15, reading The Hot Hand: "the font keeps
--- getting smaller after I keep making it bigger". The reopen is usually KOReader's own: a few seconds after a
--- settings change its partial-rerendering automation reloads the document (the small cre.render.* state icon in
--- the top-left corner is that automation at work).
--- Wrap Layout.check once: before Kinda's own check, mark the book when any layout value it holds differs from
--- the shared one, KOReader's built-in default standing in where the shared one is unset (the comparison
--- keepOwnLayouts uses for books set up before Kinda arrived).
function Kinda.installLayoutKeep()
    local Layout = Hooks.target("kinda.layout")
    if not Layout then return false end
    if Layout.crossplay_wrapped then Hooks.confirm("kinda.layout") return true end
    Layout.crossplay_wrapped = true
    local orig_check = Layout.check
    Layout.crossplay_orig_check = orig_check -- the tests' way back to Kinda's own
    local Home = require("crossplay_home")
    local builtin
    local function flat(v)
        if type(v) == "table" then return table.concat(v, ",") end
        return v
    end
    Layout.check = function(ui)
        local ok, err = pcall(function()
            if Layout.suppress or not Layout.enabled() then return end
            local ds = ui and ui.doc_settings
            if not ds then return end
            if ds:readSetting("kinda_custom_layout") then return end
            -- On a close the document is already gone when settings are flushed; the layout table still lives
            -- on the modules (Kinda's own check reads it the same way).
            local c = (ui.document and ui.document.configurable)
                or (ui.config and ui.config.configurable) or (ui.font and ui.font.configurable)
            if type(c) ~= "table" then return end
            builtin = builtin or Home.builtinLayoutDefaults()
            for _i, name in ipairs(Home.LAYOUT_KEYS) do
                local cur = c[name]
                local shared = G_reader_settings:readSetting("copt_" .. name)
                if shared == nil then shared = builtin[name] end
                if cur ~= nil and shared ~= nil and tostring(flat(cur)) ~= tostring(flat(shared)) then
                    ds:saveSetting("kinda_custom_layout", true)
                    return
                end
            end
            local face = ui.font and ui.font.font_face
            local want_font = G_reader_settings:readSetting("cre_font") or "Noto Serif"
            if face ~= nil and face ~= want_font then ds:saveSetting("kinda_custom_layout", true) end
        end)
        if not ok then logger.warn("CrossPlay KINDA layout keep failed:", err) end
        return orig_check(ui)
    end
    Hooks.confirm("kinda.layout")
    return true
end

--- CrossPlay as the first row of Kinda's Settings list (Settings > CrossPlay), so Send log, Sync books and Check for
--- updates are two taps from the toolbar's ⋮ instead of Settings > Tools > (page 2) > CrossPlay > (page 2) > Send log
--- (Asir, Dec 12). Kinda builds that list from a fixed table of rows with a `refs` lookup in KOReader's menu
--- ("crossplay/*" = the entries of CrossPlay's own menu), so a row of the same shape opens CrossPlay's menu as a
--- Kinda list, with its checkmarks, submenus and callbacks working as they do elsewhere in Settings.
--- Kinda 2.8.0 renamed `refs` to `parts` and reads it without a check: a tap on a row that has only `refs` ends
--- KOReader ("bad argument #1 to 'ipairs'"). A row of ours carries its entries under both names (rowEntries).
local function rowEntries(row, entries)
    row.refs, row.parts = entries, entries
    return row
end
Kinda.SETTINGS_ROW = rowEntries({ title = "CrossPlay", icon = "appbar.tools", summary = "Send log, sync books, updates" },
    { "crossplay/*" })

--- Kinda 2.8.0 starts Settings > Tools with entries of its own (the plugin store, a Dictionary and Wikipedia group),
--- ahead of KOReader's Tools tab, which Home.menuOrder has start with Games, Apps, CrossPlay and Home screen. The
--- Tools row gets a stand-in that names those first; everything Kinda lists follows, each entry once. Kinda's own
--- table of categories is not changed. Up to 2.7 the row has no `parts` and is left alone. True when it was done.
function Kinda.toolsFirst(rows)
    local okh, Home = pcall(require, "crossplay_home")
    if not (okh and type(Home) == "table" and type(Home.TOOLS_FIRST) == "table") then return false end
    for i, r in ipairs(rows) do
        if r.key == "tools" and type(r.parts) == "table" then
            local parts = {}
            for _j, id in ipairs(Home.TOOLS_FIRST) do parts[#parts + 1] = id end
            for _j, part in ipairs(r.parts) do parts[#parts + 1] = part end
            rows[i] = setmetatable({ parts = parts }, { __index = r })
            return true
        end
    end
    return false
end

function Kinda.addSettingsRow(page)
    if type(page) ~= "table" or type(page.rows) ~= "table" then return false end
    for _i, r in ipairs(page.rows) do if r.crossplay_row then return false end end
    local row = {}
    for k, v in pairs(Kinda.SETTINGS_ROW) do row[k] = v end
    row.crossplay_row = true
    row.title = _(row.title)
    row.summary = _(row.summary)
    table.insert(page.rows, 1, row)
    Kinda.toolsFirst(page.rows)
    local ok_pl, PL = pcall(require, "pluginloader")
    local has_bs = ok_pl and PL and type(PL.getPluginInstance) == "function" and PL:getPluginInstance("bookshelf") ~= nil
    if has_bs then
        -- Bookshelf only registers its menu entries in the Library; a book's reader menu has no
        -- bookshelf_tab, so a row there would collect nothing and do nothing on tap.
        local ok_u, RUI = pcall(require, "apps/reader/readerui")
        local ok_f, FM = pcall(require, "apps/filemanager/filemanager")
        local ui = (ok_u and RUI.instance) or (ok_f and FM.instance)
        local menu = ui and ui.menu
        if menu and menu.tab_item_table == nil and menu.setUpdateItemTable then menu:setUpdateItemTable() end
        local in_menu = false
        for _i, tab in ipairs(menu and menu.tab_item_table or {}) do
            if tab.id == "bookshelf_tab" then in_menu = true break end
        end
        if in_menu then
            local has_bs_row = false
            for _i, r in ipairs(page.rows) do if r.crossplay_bookshelf_row then has_bs_row = true break end end
            if not has_bs_row then
                table.insert(page.rows, math.min(#page.rows + 1, 3), rowEntries({
                    title = _("Bookshelf settings"),
                    -- IconWidget looks in resources/icons/mdlight by name: the house is "home", not the SVGs' old
                    -- "appbar.home" file name (that showed icon-not-found).
                    icon = "home",
                    summary = _("Library shelves, start menu, and covers"),
                    -- Bookshelf's main-menu entries live in its own top-level tab, id "bookshelf_tab" (the menu
                    -- order module inserts that tab with Bookshelf.MENU_ORDER); "bookshelf/*" collected nothing,
                    -- so the list page was empty and the row did nothing on tap.
                    crossplay_bookshelf_row = true,
                }, { "bookshelf_tab/*" }))
            end
        end
    end
    -- Kinda shrinks the rows just enough to keep every one on screen (kinda/settings_page.lua Page:init).
    local okU, UI = pcall(require, "kinda/ui")
    local pad = okU and UI and UI.S and UI.S(8) or 8
    local fit = math.floor((require("device").screen:getHeight() - page.header_h - pad) / math.max(1, #page.rows))
    page.row_h = math.min(page.row_h, fit)
    return true
end

--- Wraps Kinda's Settings page `show` once. False when Kinda is not loaded or has changed beyond this hook
-- (crossplay_hooks.lua: kinda.settings_row). Also when only a name its source must hold is missing: a row Kinda
-- cannot read ends KOReader at the tap, and without the row CrossPlay is still in Settings > Tools.
function Kinda.installSettingsRow()
    local SP = Hooks.target("kinda.settings_row")
    if not SP or Hooks.failed["kinda.settings_row"] then return false end
    if SP.crossplay_wrapped then Hooks.confirm("kinda.settings_row") return true end
    SP.crossplay_wrapped = true
    local show = SP.show
    SP.crossplay_orig_show = show -- the tests' way back to Kinda's own, for a run without this hook
    SP.show = function(...)
        local was_shown = SP.is_shown()
        local shown = show(...)
        if shown and not was_shown then
            local okp, err = pcall(function()
                local stack = UIManager._window_stack
                local top = stack and stack[#stack] and stack[#stack].widget
                if top and top.name == "kinda_settings" then Kinda.addSettingsRow(top) end
            end)
            if not okp then logger.warn("CrossPlay KINDA settings row failed:", err) end
        end
        return shown
    end
    Hooks.confirm("kinda.settings_row")
    return true
end

--- Kinda's Home stays under what lies over it when the screen turns (item 195). Kinda rebuilds its Home with the file
--- browser: it closes it and shows a new one on the next tick, as the top window. Up to 2.7 that never ran for a turn
--- (KOReader's FileManager.rotate still pointed at the unwrapped function); 2.8 wraps it too, so a turn inside
--- Reading Stats or a game left the reader on Home, with the app hidden behind it. The new Home goes back below the
--- windows that were over the old one.
function Kinda.installHomeUnderApps()
    local KH = Hooks.target("kinda.home")
    if not KH then return false end
    if KH.crossplay_under_apps then Hooks.confirm("kinda.home") return true end
    local FileManager = require("apps/filemanager/filemanager")
    KH.crossplay_under_apps = true
    local over -- the windows over Home at the last rebuild, until the new Home is up
    local function indexOf(what)
        for i, entry in ipairs(UIManager._window_stack) do
            if entry.widget == what or entry.widget.name == what then return i end
        end
        return nil
    end
    for _i, name in ipairs({ "reinit", "rotate" }) do
        local orig = FileManager[name]
        if type(orig) == "function" then
            FileManager[name] = function(...)
                local at = indexOf("kinda_home")
                if at then
                    over = {}
                    for i = at + 1, #UIManager._window_stack do over[#over + 1] = UIManager._window_stack[i].widget end
                end
                return orig(...)
            end
        end
    end
    local show = KH.show
    KH.show = function(...)
        local was_shown, above = KH.is_shown(), over
        over = nil
        local home = show(...)
        if was_shown or not above or type(home) ~= "table" then return home end
        local from, to = indexOf(home), nil
        for _i, w in ipairs(above) do
            local at = indexOf(w)
            if at and (not to or at < to) then to = at end
        end
        if from and to and to < from then
            table.insert(UIManager._window_stack, to, table.remove(UIManager._window_stack, from))
            logger.info("CrossPlay KINDA Home rebuilt after a turn, under "
                .. tostring(UIManager._window_stack[to + 1].widget.name or "a window"))
        end
        return home
    end
    Hooks.confirm("kinda.home")
    return true
end

--- Kinda's lock screen (time, date and a quote drawn over KOReader's sleep screen) is on by default. It never
-- showed on the Verta while PocketBook's firmware drew the lock; once the direct-boot lock drew KOReader's sleep
-- screen (0.3.26), it covered the Wallpapers picture (Asir, Dec 14: "I don't like the time/date/quote over the
-- wallpaper"). Off on the PB635 while never set; Tools > Kinda > "Lock screen: time, date and quote" turns it
-- back on, and that choice is kept. Returns true when it wrote the setting.
function Kinda.installLockScreenDefault(Device)
    if not (Device and Caps.has("kinda_lock_overlay_off", Device)) then return false end
    local wrote = false
    local t = G_reader_settings:readSetting("kinda")
    if type(t) ~= "table" then t = {} end
    if t.lock_screen == nil then
        t.lock_screen = false
        wrote = true
        logger.info("CrossPlay KINDA lock screen overlay (time, date, quote) off: the Verta's sleep screen shows the picture alone")
    end
    -- Each book keeps the orientation it was last read in (Kinda 2.7.0+ would open it in the Library's): read by
    -- installBookRotationKeep below, since Kinda itself has no such setting. true lets Kinda's behaviour through.
    if t.carry_rotation_into_books == nil then
        t.carry_rotation_into_books = false
        wrote = true
    end
    if wrote then G_reader_settings:saveSetting("kinda", t) end
    return wrote
end

--- Run fn(...) with writes of `key` to `config` (a DocSettings) dropped when they would change it; any other key
-- is written as usual. Returns the value that was dropped (nil when none was), then fn's results.
function Kinda.keepOwnRotation(config, key, fn, ...)
    local saved = config:readSetting(key)
    local own = rawget(config, "saveSetting")
    local save = config.saveSetting
    local dropped
    rawset(config, "saveSetting", function(c, k, v, ...)
        if k == key and v ~= saved then dropped = v return c end
        return save(c, k, v, ...)
    end)
    local res = { n = 0 }
    local function grab(...) res = { n = select("#", ...), ... } end
    grab(pcall(fn, ...))
    rawset(config, "saveSetting", own)
    if not res[1] then error(res[2], 0) end
    return dropped, unpack(res, 2, res.n)
end

--- Kinda 2.7.0+ opens every book from the Library in the Library's rotation, like a Kindle (release notes: "books
-- you open from the Library open in the same rotation"; kinda/control_centre.lua carry_rotation_into_books, which
-- wraps ReaderUI.showReader and ReaderView.onReadSettings when Kinda's main.lua loads and reads no setting). It
-- writes the Library's rotation into the book's settings just before KOReader reads them, so a book read in
-- landscape reopened upright from an upright shelf. Up to Kinda 2.5.0 (the Verta's pin) and in stock KOReader each
-- book keeps its own. With `kinda.carry_rotation_into_books` false (the Verta's default, installLockScreenDefault)
-- that write is dropped while the book's settings are read; true or unset leaves Kinda alone. Wraps
-- ReaderView.onReadSettings once, outside Kinda's wrapper (Kinda's goes on at plugin load, before any plugin's
-- init). On a Kinda without the carry-over nothing is written, so nothing is dropped.
function Kinda.installBookRotationKeep()
    local okr, ReaderView = pcall(require, "apps/reader/modules/readerview")
    if not okr or type(ReaderView) ~= "table" or type(ReaderView.onReadSettings) ~= "function" then return false end
    if ReaderView.crossplay_rotation_inner then return true end
    local inner = ReaderView.onReadSettings
    ReaderView.crossplay_rotation_inner = inner -- the tests' way back
    ReaderView.onReadSettings = function(self, config, ...)
        local t = G_reader_settings:readSetting("kinda")
        if not (type(t) == "table" and t.carry_rotation_into_books == false and type(config) == "table"
                and type(config.readSetting) == "function") then
            return inner(self, config, ...)
        end
        local key = (self.ui and self.ui.paging) and "kopt_rotation_mode" or "copt_rotation_mode"
        local res = { n = 0 }
        local function grab(...) res = { n = select("#", ...), ... } end
        grab(Kinda.keepOwnRotation(config, key, inner, self, config, ...))
        local dropped = res[1]
        if dropped ~= nil then
            logger.info(string.format("CrossPlay KINDA book keeps its own rotation %s (Kinda would open it at the Library's %s)",
                tostring(config:readSetting(key) or "unset (upright)"), tostring(dropped)))
        end
        return unpack(res, 2, res.n)
    end
    return true
end

--- Narrows Kinda's bottom-fifth page-browser swipe/pan zones to the center 70% (`ratio_x = 0.15, ratio_w = 0.70`)
-- so upward brightness/warmth edge swipes on the left and right edges are not stolen by Kinda's page browser.
function Kinda.installReaderSwipeZones()
    local KR = Hooks.target("kinda.reader")
    if not KR then return false end
    if KR.crossplay_swipe_wrapped then Hooks.confirm("kinda.reader") return true end
    KR.crossplay_swipe_wrapped = true
    local orig_install = KR.install
    KR.install = function(ui, ...)
        if ui and type(ui.registerTouchZones) == "function" then
            local orig_reg = ui.registerTouchZones
            ui.registerTouchZones = function(u, zones, ...)
                if type(zones) == "table" then
                    for _i, z in ipairs(zones) do
                        if (z.id == "kinda_bottom_swipe" or z.id == "kinda_bottom_pan")
                                and type(z.screen_zone) == "table" then
                            z.screen_zone = {
                                ratio_x = 0.15,
                                ratio_y = z.screen_zone.ratio_y or 0.8,
                                ratio_w = 0.70,
                                ratio_h = z.screen_zone.ratio_h or 0.2,
                            }
                        end
                    end
                end
                return orig_reg(u, zones, ...)
            end
            local ok, err = pcall(orig_install, ui, ...)
            ui.registerTouchZones = orig_reg
            if not ok then error(err) end
            return
        end
        return orig_install(ui, ...)
    end
    Hooks.confirm("kinda.reader")
    logger.info("CrossPlay KINDA reader swipe zones: bottom-fifth edge swipes reserved for light/warmth")
    return true
end

--- Kinda's reading toolbar (the panel a tap in the middle opens) counted every page of the file, KOReader's status bar
--- does not: a section marked non-linear that is hidden while reading (an AMBOSS article's glossary after the body) is
--- no part of the book there. Asir, Dec 28, with the two side by side on the Glucocorticoids article: the status bar
--- (a thick bar with the chapter marks, "00:01" after it) stood at the end of the body, with its marks spread over the
--- whole bar; the toolbar's slider said "Page 73 of 171 . 43%", its marks all before the knob, as the glossary
--- (the other 57%) has none. The AMBOSS list, the status bar and the book's saved percent_finished all go by the body.
--- With hidden flows the toolbar now says what the status bar says: the page in its flow, the pages of the flow, the
--- percent of it, the chapter marks of the flow, and a tap or drag on the slider goes to that page of the flow.
--- A book without hidden flows is untouched.
local function flowNow(ui)
    local doc = ui and ui.document
    if not (doc and type(doc.hasHiddenFlows) == "function" and doc:hasHiddenFlows()) then return nil end
    local raw = ui.getCurrentPage and ui:getCurrentPage()
    if type(raw) ~= "number" then return nil end
    local flow = doc:getPageFlow(raw)
    return { doc = doc, raw = raw, flow = flow, page = doc:getPageNumberInFlow(raw), total = doc:getTotalPagesInFlow(flow) }
end

--- The page of the file that is page `p` of flow `flow`; nil when there is none.
local function rawPageOf(doc, flow, p)
    if doc:getPageFlow(p) == flow and doc:getPageNumberInFlow(p) == p then return p end
    for raw = 1, doc:getPageCount() do
        if doc:getPageFlow(raw) == flow and doc:getPageNumberInFlow(raw) == p then return raw end
    end
    return nil
end
Kinda.flowNow, Kinda.rawPageOf = flowNow, rawPageOf

function Kinda.installToolbarFlow()
    local KT = Hooks.target("kinda.toolbar")
    if not KT then return false end
    if KT.crossplay_flow_wrapped then Hooks.confirm("kinda.toolbar") return true end
    -- The Toolbar class is a local of kinda/toolbar; M.show builds it, so it is an upvalue of that function.
    local Toolbar
    for i = 1, 80 do
        local name, val = debug.getupvalue(KT.show, i)
        if not name then break end
        if name == "Toolbar" then Toolbar = val break end
    end
    if type(Toolbar) ~= "table" or type(Toolbar.page_info) ~= "function" or type(Toolbar.build_progress) ~= "function" then
        return false
    end
    KT.crossplay_flow_wrapped = true
    local orig_page_info, orig_build = Toolbar.page_info, Toolbar.build_progress
    Toolbar.crossplay_orig = { page_info = orig_page_info, build_progress = orig_build }

    Toolbar.page_info = function(self)
        local okf, f = pcall(flowNow, self.ui)
        if okf and f and f.total and f.total > 0 then return f.page, f.total end
        return orig_page_info(self)
    end

    Toolbar.build_progress = function(self)
        local okf, f = pcall(flowNow, self.ui)
        local toc = self.ui and self.ui.toc
        if not (okf and f and toc and type(toc.getTocTicksFlattened) == "function") then return orig_build(self) end
        -- The marks and the time left are asked of the table of contents with pages of the file: marks of this flow only,
        -- as pages of the flow (ReaderFooter:setTocMarkers does the same), and the time left from the page we are on.
        local own_ticks, own_left = rawget(toc, "getTocTicksFlattened"), rawget(toc, "getChapterPagesLeft")
        local class_ticks, class_left = toc.getTocTicksFlattened, toc.getChapterPagesLeft
        toc.getTocTicksFlattened = function(t, ...)
            local out = {}
            for _i, pageno in ipairs(class_ticks(t, ...) or {}) do
                if f.doc:getPageFlow(pageno) == f.flow then out[#out + 1] = f.doc:getPageNumberInFlow(pageno) end
            end
            return out
        end
        if type(class_left) == "function" then
            toc.getChapterPagesLeft = function(t, _page, ...) return class_left(t, f.raw, ...) end
        end
        local ok, g = pcall(orig_build, self)
        toc.getTocTicksFlattened, toc.getChapterPagesLeft = own_ticks, own_left
        if not ok then error(g) end
        -- A tap or a drag on the slider says a page of the flow: go to that page of the file.
        local slider = type(g) == "table" and g[#g] or nil
        if type(slider) == "table" and type(slider.on_change) == "function" then
            local Event = require("ui/event")
            slider.on_change = function(p)
                local raw = rawPageOf(f.doc, f.flow, p) or p
                self.ui:handleEvent(Event:new("GotoPage", raw))
                self:refresh()
            end
        end
        return g
    end
    Hooks.confirm("kinda.toolbar")
    logger.info("CrossPlay KINDA toolbar: pages counted as the status bar counts them (a hidden glossary after an article is not part of it)")
    return true
end

--- The Kinda settings CrossPlay writes (the lock screen overlay above, the Home choices in crossplay_home.lua) must
-- still be settings Kinda has. Reports kinda.lock_screen and kinda.settings_keys; a rename upstream would
-- otherwise leave the values we write unread.
function Kinda.probeSettings()
    Hooks.probe("kinda.lock_screen")
    Hooks.probe("kinda.settings_keys")
end

return Kinda
