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
    local found = false
    for _, it in ipairs(items.crossplay.sub_item_table) do
        if it.text == "Test front light (writes to the log)" then found = true end
    end
    check("CrossPlay: Test front light entry", found)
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
