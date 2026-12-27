-- Shelf folders: pinning and hiding (CrossPlay 0.4; CrossPlay's own shelf hides items since v1.16).
--   * hold a row: Pin to the top / Unpin, Hide, or the whole list; pinned rows first in the order pinned, marked;
--   * the title bar's settings icon: every item, Shown / Shown, pinned / Hidden (dimmed); a tap switches it, and
--     the folder follows when the list closes;
--   * a folder with everything hidden says so and its one row opens the list (the way back);
--   * saved by item id in shelf_layout; a damaged setting hides nothing; ids no item has today are kept;
--   * the new items are listed: Train Tracks in Games, Pomodoro and Sign in Apps; a tap on a moved row opens the
--     right item;
--   * the help in an item's menu: How to use in every app that has one, How to play in every game (item 166).
-- Run: KO_DISPLAY=:N tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/shelf_layout_ui_test.lua SHOTS 180
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local UIManager = require("ui/uimanager")

G_reader_settings:delSetting("shelf_layout")
G_reader_settings:makeFalse("flash_ui") -- taps and holds act at once, no highlight round trip

local shelf, menu
local HELP_S

--- A button labelled `text` inside `widget` (as the harness's H.press finds one), or nil.
local function findButton(widget, text, seen)
    seen = seen or {}
    if type(widget) ~= "table" or seen[widget] then return nil end
    seen[widget] = true
    if widget.text == text and type(widget.callback) == "function" then return widget end
    for k, v in pairs(widget) do
        if type(v) == "table" and k ~= "show_parent" and k ~= "parent" and k ~= "screen" and k ~= "shelf" and k ~= "ui" then
            local found = findButton(v, text, seen)
            if found then return found end
        end
    end
    return nil
end

local function ids(list)
    local t = {}
    for i, d in ipairs(list) do t[i] = d.id end
    return t
end
local function titles(m)
    local t = {}
    for i, it in ipairs(m.item_table) do t[i] = it.text end
    return t
end
local function rowOf(m, text)
    for _i, w in ipairs(m.item_group) do
        if w.text == text and w.dimen then return w end
    end
end
-- Goes to the page holding the row, as a reader would.
local function toPage(m, text)
    for i, it in ipairs(m.item_table) do
        if it.text == text then
            local page = math.ceil(i / m.perpage)
            if m.page ~= page then m:onGotoPage(page) end
            return
        end
    end
end
local function holdRow(m, text)
    toPage(m, text)
    UIManager:forceRePaint()
    local w = rowOf(m, text)
    if not H.check("row '" .. text .. "' is on screen", w ~= nil) then return end
    H.hold(w.dimen.x + w.dimen.w / 2, w.dimen.y + w.dimen.h / 2)
end
local function tapRow(m, text)
    toPage(m, text)
    UIManager:forceRePaint()
    local w = rowOf(m, text)
    if not H.check("row '" .. text .. "' is on screen", w ~= nil) then return end
    H.tap(w.dimen.x + w.dimen.w / 2, w.dimen.y + w.dimen.h / 2)
end
local function entry(m, text)
    for _i, it in ipairs(m.item_table) do if it.text == text then return it end end
end
local function onStack(w)
    for _i, e in ipairs(UIManager._window_stack) do if e.widget == w then return true end end
    return false
end
local function saved() return G_reader_settings:readSetting("shelf_layout") or {} end
--- Closes the list with its X, as a reader would.
local function closeChooser(ch)
    UIManager:forceRePaint()
    local b = ch.title_bar and ch.title_bar.right_button
    if H.check("the list has a close button", b and b.dimen) then
        H.tap(b.dimen.x + b.dimen.w / 2, b.dimen.y + b.dimen.h / 2)
    end
end

H.run({
    { 0.5, function()
        shelf = H.shelf()
        H.check("shelf loaded", shelf ~= nil and shelf.layout ~= nil)
        local games, apps = ids(shelf:items("games")), ids(shelf:items("apps"))
        H.check("Train Tracks is last in Games", games[#games] == "traintracks", games[#games])
        H.check("Pomodoro and Sign end Apps", apps[#apps - 1] == "pomodoro" and apps[#apps] == "sign", table.concat(apps, ","))
        H.check("nothing chosen: a folder shows everything", #shelf:items("apps") == #shelf:allItems("apps")
            and #shelf:items("games") == #shelf:allItems("games"))

        -- A damaged setting hides nothing it should not; ids no item has today are kept.
        G_reader_settings:saveSetting("shelf_layout", "junk")
        H.check("a setting that is not a table: everything shown", #shelf:items("apps") == #shelf:allItems("apps"))
        G_reader_settings:saveSetting("shelf_layout", { hidden = { sign = "yes", [5] = true, pomodoro = true, gone = true },
            pinned = { "sign", 7, "sign", "gone2" } })
        local l = shelf.layout()
        H.check("sanitised: only true hides, by name", l.hidden.pomodoro == true and l.hidden.sign == nil and l.hidden[5] == nil)
        H.check("sanitised: pins are names, once each", #l.pinned == 2 and l.pinned[1] == "sign" and l.pinned[2] == "gone2")
        apps = ids(shelf:items("apps"))
        H.check("pinned Sign first, hidden Pomodoro gone", apps[1] == "sign" and not table.concat(apps, ","):find("pomodoro"))
        shelf.setHidden("readingstats", true)
        H.check("ids no item has today are kept", saved().hidden.gone == true and saved().pinned[2] == "gone2")
        G_reader_settings:delSetting("shelf_layout")
    end },

    -- Hold a row: pin.
    { 0.3, function()
        shelf:showFolder("apps")
        menu = H.top()
        H.check("Apps folder open", menu and menu.title == "Apps" or (menu and menu.title_bar ~= nil), menu and menu.title)
        H.check("its title bar has the settings icon", menu.title_bar and menu.title_bar.left_button ~= nil)
        holdRow(menu, "Sign")
    end },
    { 0.3, function()
        local dlg = shelf.item_actions
        H.check("hold opens the item's choices", dlg ~= nil and onStack(dlg))
        H.shot("layout-01-hold-sign")
        H.press("Pin to the top")
    end },
    { 0.3, function()
        local t = titles(menu)
        H.check("Sign pinned to the top", t[1] == "Sign" and entry(menu, "Sign").mandatory == "Pinned", t[1])
        H.check("saved by id", saved().pinned and saved().pinned[1] == "sign")
        holdRow(menu, "Calculator")
    end },
    { 0.3, function()
        H.press("Pin to the top")
    end },
    { 0.3, function()
        local t = titles(menu)
        H.check("Calculator pinned after Sign", t[1] == "Sign" and t[2] == "Calculator", t[1] .. "," .. t[2])
        H.shot("layout-02-pinned")
        holdRow(menu, "Sign")
    end },
    { 0.3, function()
        H.check("a pinned row offers Unpin", H.press("Unpin"))
    end },
    { 0.3, function()
        local t = titles(menu)
        H.check("Sign unpinned: Calculator first, Sign back in its place", t[1] == "Calculator" and t[#t] == "Sign"
            and entry(menu, "Sign").mandatory == nil, t[1] .. " .. " .. t[#t])
        holdRow(menu, "xkcd")
    end },

    -- Hold a row: hide.
    { 0.3, function()
        H.press("Hide from Apps")
    end },
    { 0.3, function()
        H.check("xkcd hidden from the folder", entry(menu, "xkcd") == nil and saved().hidden.xkcd == true)
        -- The list of everything, from the title bar.
        UIManager:forceRePaint()
        local b = menu.title_bar.left_button
        H.tap(b.dimen.x + b.dimen.w / 2, b.dimen.y + b.dimen.h / 2)
    end },
    { 0.3, function()
        local ch = shelf.chooser
        H.check("the settings icon opens the list", ch ~= nil and H.top() == ch)
        H.check("the list has every item, hidden ones too", #ch.item_table == #shelf:allItems("apps"))
        local x, c = entry(ch, "xkcd"), entry(ch, "Calculator")
        H.check("hidden rows say Hidden, dimmed", x and x.mandatory == "Hidden" and x.dim == true)
        H.check("pinned rows say Shown, pinned", c and c.mandatory == "Shown, pinned")
        H.check("the list keeps the shelf's own order", ch.item_table[1].desc.id == shelf:allItems("apps")[1].id)
        H.shot("layout-03-chooser")
        tapRow(ch, "xkcd")
        tapRow(ch, "Wikipedia")
    end },
    { 0.3, function()
        local ch = shelf.chooser
        H.check("a tap shows a hidden item", entry(ch, "xkcd").mandatory == "Shown" and not entry(ch, "xkcd").dim)
        H.check("a tap hides a shown one", entry(ch, "Wikipedia").mandatory == "Hidden")
        H.check("the rows stay where they were", ch.item_table[1].desc.id == shelf:allItems("apps")[1].id)
        H.check("the list stays open between taps", H.top() == ch)
        closeChooser(ch)
    end },
    { 0.3, function()
        H.check("the list closed, back on the folder", H.top() == menu and shelf.chooser == nil)
        H.check("the folder follows: xkcd back, Wikipedia gone", entry(menu, "xkcd") ~= nil and entry(menu, "Wikipedia") == nil)
        -- A moved row opens the right item.
        tapRow(menu, "Calculator")
    end },
    { 0.5, function()
        local top = H.top()
        H.check("tapping the pinned row opens Calculator", top and top.item_id == "calculator", top and tostring(top.item_id))
        if top and top.item_id == "calculator" then UIManager:close(top) end
        UIManager:close(menu)
    end },

    -- Everything hidden: the empty folder is its own way back.
    { 0.3, function()
        for _i, d in ipairs(shelf:allItems("games")) do shelf.setHidden(d.id, true) end
        H.check("setHidden unpins", (function() shelf.setPinned("chess", true) shelf.setHidden("chess", true)
            return shelf.isPinned(shelf.layout(), "chess") == nil end)())
        shelf:showFolder("games")
        menu = H.top()
        H.check("everything hidden: one row that says so", #menu.item_table == 1 and menu.item_table[1].choose == true,
            menu.item_table[1] and menu.item_table[1].text)
        H.shot("layout-04-all-hidden")
        tapRow(menu, menu.item_table[1].text)
    end },
    { 0.3, function()
        H.check("its row opens the list", shelf.chooser ~= nil and H.top() == shelf.chooser)
        tapRow(shelf.chooser, "Train Tracks")
    end },
    { 0.3, function()
        H.check("still on the list after a tap", H.top() == shelf.chooser)
        closeChooser(shelf.chooser)
    end },
    { 0.3, function()
        H.check("the list closed back onto the Games folder (still open)", onStack(menu) and H.top() == menu and shelf.chooser == nil)
        H.check("Games shows Train Tracks again", #menu.item_table == 1 and menu.item_table[1].desc
            and menu.item_table[1].desc.id == "traintracks")
        H.shot("layout-05-one-shown")
        UIManager:close(menu)
        G_reader_settings:delSetting("shelf_layout")
        H.check("cleared: everything back", #shelf:items("games") == #shelf:allItems("games"))
    end },
    -- The help in an item's menu (item 166; Asir, Dec 27: "Let's fix the how to play for everything. Why is it even
    -- play"): every item with help, from each folder's own list.
    { 0.3, function()
        local GameScreen = require("shelf/lib/screen")
        local counts, wrong, apps = { games = 0, apps = 0 }, {}, {}
        for _i, folder in ipairs({ "games", "apps" }) do
            for _j, desc in ipairs(shelf:allItems(folder)) do
                local ok, cls = pcall(function() return desc.screen and require(desc.screen) end)
                if ok and type(cls) == "table" and cls.rules then
                    counts[folder] = counts[folder] + 1
                    if folder == "apps" then apps[#apps + 1] = desc.id end
                    local want = folder == "apps" and "How to use" or "How to play"
                    local got = GameScreen.helpLabel(desc.id)
                    if got ~= want then wrong[#wrong + 1] = desc.id .. "=" .. tostring(got) end
                end
            end
        end
        H.check("every app with help says How to use, every game How to play", #wrong == 0 and counts.apps >= 10 and counts.games >= 20,
            counts.apps .. " apps (" .. table.concat(apps, " ") .. "), " .. counts.games .. " games; wrong: " .. table.concat(wrong, " "))
        HELP_S = H.open("calculator")
    end },
    { 0.8, function()
        H.closeDialogs()
        HELP_S:showMenu()
    end },
    { 0.4, function()
        H.check("The Calculator menu has How to use", findButton(H.top(), "How to use") ~= nil)
        H.check("... and no How to play", findButton(H.top(), "How to play") == nil)
        H.shot("layout-06-app-menu")
        H.press("How to use")
    end },
    { 0.5, function()
        local top = H.top()
        H.check("its help is titled How to use: Calculator", top ~= nil and top.title == "How to use: Calculator", tostring(top and top.title))
        H.shot("layout-07-app-help")
        H.closeDialogs()
        HELP_S:close()
    end },
    { 0.6, function()
        HELP_S = H.open("sudoku")
    end },
    { 0.8, function()
        H.closeDialogs()
        HELP_S:showMenu()
    end },
    { 0.4, function()
        H.check("a game's menu still has How to play", findButton(H.top(), "How to play") ~= nil
            and findButton(H.top(), "How to use") == nil)
        H.press("How to play")
    end },
    { 0.5, function()
        local top = H.top()
        H.check("... and its help is titled How to play: Sudoku", top ~= nil and top.title == "How to play: Sudoku", tostring(top and top.title))
        H.closeDialogs()
        HELP_S:close()
    end },
})
