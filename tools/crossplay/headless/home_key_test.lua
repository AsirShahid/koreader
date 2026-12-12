-- Home key inside KOReader (Verta, with PocketBook's own Home action set to None), headless.
-- Run: tools/crossplay/headless/run.sh tools/crossplay/headless/home_key_test.lua SHOTS
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local Key = require("device/key")
local FM = require("apps/filemanager/filemanager")
local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-56s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local InfoMessage = require("ui/widget/infomessage")
local function clearNotices()
    -- The emulator's own start-up notices (colour rendering and the like) sit on top and take keys.
    for i = #UIManager._window_stack, 1, -1 do
        local w = UIManager._window_stack[i] and UIManager._window_stack[i].widget
        if w and getmetatable(w) == InfoMessage then UIManager:close(w) end
    end
end
local function top()
    local st = UIManager._window_stack
    for i = #st, 1, -1 do
        local w = st[i].widget
        if getmetatable(w) ~= InfoMessage and not w.toast then return w end
    end
end
local function home()
    clearNotices()
    UIManager:sendEvent(Event:new("KeyPress", Key:new("Home", {})))
    UIManager:sendEvent(Event:new("KeyRelease", Key:new("Home", {})))
end
local function stack()
    local t = {}
    for _, e in ipairs(UIManager._window_stack) do t[#t + 1] = tostring(e.widget.name or e.widget.item_id or e.widget.title or "?") end
    return table.concat(t, " > ")
end
local fm = FM.instance
local shelf = fm.shelf

-- 1. An app opened from Apps: Home closes it and the Apps list.
local apps0 = shelf:showFolder("apps")
local calc
for _, it in ipairs(apps0.item_table) do if it.desc and it.desc.id == "calculator" then calc = it end end
apps0:onMenuChoice(calc)
UIManager:scheduleIn(1, function()
    check("Calculator is open", top() and top().item_id == "calculator", stack())
    home()
    UIManager:scheduleIn(0.5, function()
        check("Home from an app lands in the library (Apps list closed too)", top() == FM.instance, stack())
        -- 2. HOOPS: same.
        shelf:openNews("hoops")
        UIManager:scheduleIn(0.5, function()
            check("HOOPS is open", top() and top().group == "hoops")
            home()
            UIManager:scheduleIn(0.5, function()
                check("Home from HOOPS lands in the library", top() == FM.instance, stack())
                -- 3. The Apps list itself (a Menu): stock KOReader closes it.
                shelf:showFolder("apps")
                home()
                UIManager:scheduleIn(0.5, function()
                    check("Home from the Apps list lands in the library", top() == FM.instance, stack())
                    io.stderr:write(failed == 0 and "HOME KEY PASS\n" or ("HOME KEY FAIL " .. failed .. "\n"))
                    UIManager:quit()
                end)
            end)
        end)
    end)
end)
