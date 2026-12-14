-- Which call the touch switch uses (verta_lock.lua Lock:touchSwitch). The firmware's own hw_touch_enable is
-- preferred: PocketBook's keylock goes through it (hw_set_keylock -> hw_touch_enable) and the lock's own
-- touch-off already relies on it. TouchScreenEnable is only the fallback, because it took the reader down once
-- with a book open (Dec 14, 15:14:06: the log ends at "TOUCH off" and the launcher started KOReader again in
-- the same second; no Lua traceback). Headless has no InkView, so both came from the same stand-in here.
--   tools/crossplay/headless/run.sh tools/crossplay/headless/touch_switch_test.lua SHOTS 60
local UIManager = require("ui/uimanager")
local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-58s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end

UIManager:scheduleIn(1.5, function()
    local Lock = require("verta_lock")
    local loaded = package.loaded["ffi/inkview"]
    local calls = {}
    local function fake(with_hw)
        package.loaded["ffi/inkview"] = {
            IsTouchScreenEnabled = function() return true end,
            TouchScreenEnable = function(on) calls[#calls + 1] = "ts:" .. tostring(on) return 1 end,
            hw_touch_enable = with_hw and function(v) calls[#calls + 1] = "hw:" .. tostring(v) return 0 end or nil,
        }
        Lock.touch_api = nil
        return Lock:touchSwitch()
    end

    local api = fake(true)
    check("the switch exists", api ~= nil)
    check("the firmware switch is preferred", api and api.how == "hw_touch_enable", api and tostring(api.how))
    calls = {}
    if api then api.set(false) end
    check("... off goes through hw_touch_enable(0)", calls[1] == "hw:0", table.concat(calls, ","))

    api = fake(false)
    check("without it, TouchScreenEnable stands in", api and api.how == "TouchScreenEnable", api and tostring(api.how))
    calls = {}
    if api then api.set(true) end
    check("... on goes through TouchScreenEnable(true)", calls[1] == "ts:true", table.concat(calls, ","))

    -- No switch at all: nil, so the action says so instead of calling anything.
    package.loaded["ffi/inkview"] = { IsTouchScreenEnabled = function() return true end }
    Lock.touch_api = nil
    Lock.touch_api = nil
    check("a reader with neither: no switch", Lock:touchSwitch() == nil)

    package.loaded["ffi/inkview"] = loaded
    Lock.touch_api = nil
    io.stderr:write(failed == 0 and "TOUCH SWITCH PASS\n" or ("TOUCH SWITCH FAIL " .. failed .. "\n"))
    UIManager:quit()
end)
