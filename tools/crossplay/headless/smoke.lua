-- Smoke test: every fork plugin loads, registers its menu entry, and Weather and Colemak work.
-- Run: tools/crossplay/headless/run.sh tools/crossplay/headless/smoke.lua /tmp/shots
-- Prints "CHECK <name> PASS|FAIL" lines and "SMOKE PASS" or "SMOKE FAIL" at the end.
local UIManager = require("ui/uimanager")
local Screen = require("device").screen
local FM = require("apps/filemanager/filemanager")
local out = os.getenv("KO_SHOTS")
local failed = 0
local function check(name, ok)
    io.stderr:write(string.format("CHECK %-48s %s\n", name, ok and "PASS" or "FAIL"))
    if not ok then failed = failed + 1 end
end
local function shot(name) UIManager:forceRePaint(); Screen:shot(out .. "/" .. name .. ".png") end
local function closeTop() local t = UIManager:getTopmostVisibleWidget() if t then UIManager:close(t) end end

local fm = FM.instance
check("crossplay loaded", fm.crossplay ~= nil)
check("weather loaded", fm.weather ~= nil)
check("buttonshortcuts loaded", fm.buttonshortcuts ~= nil)
check("colemak loaded", fm.colemak ~= nil)
check("amboss loaded", fm.amboss ~= nil)
check("colemak layout registered",
    require("ui/widget/virtualkeyboard").lang_to_keyboard_layout.colemak == "en_colemak_keyboard")
fm.crossplay.settings.on_wifi = "off"
do
    local items = {}
    fm.crossplay:addToMainMenu(items)
    -- Anywhere in CrossPlay's menu: it is under "Log and diagnostics" now that the often-used rows come first.
    local function find(list, text)
        for _, it in ipairs(list) do
            if it.text == text then return true end
            if type(it.sub_item_table) == "table" and find(it.sub_item_table, text) then return true end
        end
        return false
    end
    check("CrossPlay: Test front light entry", find(items.crossplay.sub_item_table, "Test front light (writes to the log)"))
    check("CrossPlay: Sync everything now first, what it includes, then Send device log now", (function()
        local function label(it)
            local ok, t = pcall(function() return it.text_func and it.text_func() or it.text end)
            return ok and tostring(t) or ""
        end
        local rows = items.crossplay.sub_item_table
        return label(rows[1]):find("^Sync everything now") ~= nil and label(rows[2]) == "Sync everything includes"
            and label(rows[3]):find("^Send device log now") ~= nil
    end)())
    check("light probe not installed off PocketBook", require("crossplay_light").installed == false)
end

fm.menu:onShowMenu()
UIManager:scheduleIn(1, function()
    local menu = fm.menu.menu_container[1]
    local seen = {}
    for _, tab in ipairs(menu.tab_item_table) do
        for _, item in ipairs(tab) do
            local text = item.text or (item.text_func and item.text_func()) or ""
            seen[text] = true
        end
    end
    check("Tools: CrossPlay entry", seen["CrossPlay"])
    check("Tools: Weather entry", seen["Weather"])
    check("Tools: Button shortcuts entry", seen["Button shortcuts"])
    fm.menu:onCloseFileManagerMenu()
    require("dispatcher"):execute({ weather_show = true })
    UIManager:scheduleIn(8, function()
        shot("smoke-weather")
        local top = UIManager:getTopmostVisibleWidget()
        check("Weather view opens from the dispatcher", top ~= nil and top ~= fm)
        closeTop()
        io.stderr:write(failed == 0 and "SMOKE PASS\n" or ("SMOKE FAIL (" .. failed .. ")\n"))
        UIManager:quit()
    end)
end)
