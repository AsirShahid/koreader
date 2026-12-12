-- The path from Kinda's Home to the home-screen switch, at Verta size, with screenshots: Settings list, its Tools
-- menu page 1, the CrossPlay submenu, the Home screen choices. Taps by position, then runs the row as a tap does.
local UIManager = require("ui/uimanager")
local Screen = require("device").screen
local shots = os.getenv("KO_SHOTS")
local function shot(n) UIManager:setDirty("all", "full"); UIManager:forceRePaint(); Screen:shot(shots .. "/" .. n .. ".png") end
local function stack() return UIManager._window_stack or {} end
local function top()
    for i = #stack(), 1, -1 do
        local w = stack()[i] and stack()[i].widget
        if w and w.dimen and not w.toast then return w end
    end
end
local function label(it)
    if not it then return "nil" end
    if it.text then return it.text end
    if it.text_func then local ok, t = pcall(it.text_func); return ok and tostring(t) or "?" end
    return tostring(it.title or it.id)
end
local steps, i = {}, 0
local function step(d, fn) steps[#steps + 1] = { d, fn } end
local function run()
    i = i + 1
    local s = steps[i]
    if not s then io.stderr:write("HOMEWALK DONE\n") return UIManager:quit() end
    UIManager:scheduleIn(s[1], function()
        local ok, err = pcall(s[2])
        if not ok then io.stderr:write("STEP FAIL " .. i .. ": " .. tostring(err) .. "\n") end
        run()
    end)
end

step(5, function() shot("1-kinda-home") end)
step(1, function()
    -- The emulator's "Documents will be rendered in color" notice sits over the page; close notices first.
    for i = #stack(), 1, -1 do
        local w = stack()[i].widget
        if type(w.text) == "string" then UIManager:close(w) end
    end
    -- Swipe down from the top edge on Kinda opens its control centre, whose Settings row does this.
    require("kinda/settings_page").show()
end)
step(2, function()
    local page = top()
    io.stderr:write(string.format("SETTINGS page=%s header_h=%s row_h=%s rows=%s\n", tostring(page and page.title),
        tostring(page and page.header_h), tostring(page and page.row_h), tostring(page and page.rows and #page.rows)))
    shot("2-kinda-settings")
    -- Tools is the 7th row of the list (Wi-Fi, Appearance, Screen, Reading, Library, Search, Tools, Device, ...).
    local y = page.header_h + math.floor(6.5 * page.row_h)
    page:onTap(nil, { pos = { x = math.floor(Screen:getWidth() / 2), y = y } })
    io.stderr:write("tapped Tools at y=" .. y .. "\n")
end)
step(2, function()
    local lp = top()
    local it = lp.item_table or {}
    local names = {}
    for k = 1, math.min(#it, 10) do names[#names + 1] = k .. ":" .. label(it[k]) end
    io.stderr:write("TOOLS menu page=" .. tostring(lp.page) .. " of " .. tostring(lp.page_num) .. ": " .. table.concat(names, " | ") .. "\n")
    shot("3-tools-page1")
    local k
    for j = 1, #it do if label(it[j]):find("CrossPlay", 1, true) then k = j break end end
    io.stderr:write("CrossPlay is row " .. tostring(k) .. "\n")
    -- Kinda renders the Tools page with its own widget, which has no onMenuSelect: draw the same submenu in a
    -- plain KOReader menu for the picture.
    if k then
        local sub = it[k].sub_item_table or {}
        io.stderr:write("CROSSPLAY rows: " .. #sub .. "\n")
        UIManager:show(require("ui/widget/touchmenu"):new{ title = label(it[k]), item_table = sub })
    end
end)
step(2, function()
    local w = top()
    local it = w.item_table or {}
    local names = {}
    for k = 1, math.min(#it, 8) do names[#names + 1] = k .. ":" .. label(it[k]) end
    io.stderr:write("CROSSPLAY submenu: " .. table.concat(names, " | ") .. "\n")
    shot("4-crossplay-menu")
    if it[1] and it[1].sub_item_table then
        local choices = {}
        for k, c in ipairs(it[1].sub_item_table) do
            local tick = c.checked_func and c.checked_func() and " (ticked)" or ""
            local on = (not c.enabled_func) or c.enabled_func() and "" or " (greyed out)"
            choices[#choices + 1] = k .. ":" .. label(c) .. tick .. on
        end
        io.stderr:write("HOME SCREEN choices: " .. table.concat(choices, " | ") .. "\n")
        UIManager:show(require("ui/widget/touchmenu"):new{ title = label(it[1]), item_table = it[1].sub_item_table })
    end
end)
step(2, function()
    local w = top()
    local it = w.item_table or {}
    local names = {}
    for k = 1, #it do names[#names + 1] = k .. ":" .. label(it[k]) end
    io.stderr:write("CHOICES ON SCREEN: " .. table.concat(names, " | ") .. "\n")
    shot("5-home-screen-choices")
end)
run()
