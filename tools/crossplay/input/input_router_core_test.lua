-- The input router (crossplay_input.lua) with a fake UIManager: the order is fixed whatever the registration order,
-- the first consumer stops the chain, observers never consume, a failing stage is skipped and logged once.
-- Run: tools/crossplay/input/run_test.sh
local logs = { info = {}, err = {} }
package.loaded["logger"] = {
    info = function(...) local t = {} for i = 1, select("#", ...) do t[i] = tostring((select(i, ...))) end logs.info[#logs.info + 1] = table.concat(t, " ") end,
    err = function(...) local t = {} for i = 1, select("#", ...) do t[i] = tostring((select(i, ...))) end logs.err[#logs.err + 1] = table.concat(t, " ") end,
}
-- A UIManager that counts every assignment to sendEvent.
local assigned, slot = 0, nil
local UIManager = setmetatable({}, {
    __index = function(_t, k) if k == "sendEvent" then return slot end end,
    __newindex = function(_t, k, v) if k == "sendEvent" then assigned = assigned + 1; slot = v end end,
})
local originals, trace
local function freshUI()
    assigned, originals = 0, 0
    slot = function(_self, _event) originals = originals + 1; trace[#trace + 1] = "orig"; return "orig result" end
    assigned = 0
end
package.loaded["ui/uimanager"] = UIManager
local Input = require("crossplay_input")

local failed, total = 0, 0
local function eq(a, b, name)
    total = total + 1
    if a ~= b then failed = failed + 1; print("FAIL " .. name .. "\n  got  " .. tostring(a) .. "\n  want " .. tostring(b)) end
end

local ORDER = { "lock", "power", "window", "corners", "keys" }
local function recorder(name, result) return function(_event, _handler) trace[#trace + 1] = name; return result end end
local function setup(perm, consume_at, with_observer)
    Input.reset()
    trace = {}
    freshUI()
    for _i, idx in ipairs(perm) do
        local name = ORDER[idx]
        Input.register(name, recorder(name, consume_at == name))
    end
    if with_observer then Input.observe("trace", function() trace[#trace + 1] = "obs"; return true end) end
end
local function fire() return UIManager:sendEvent({ handler = "onGesture", args = {} }) end

-- Every registration order of the five stages gives the one fixed dispatch order.
local function permutations(list, n, out)
    n = n or #list
    out = out or {}
    if n <= 1 then
        local copy = {}
        for i, v in ipairs(list) do copy[i] = v end
        out[#out + 1] = copy
    else
        for i = 1, n do
            list[i], list[n] = list[n], list[i]
            permutations(list, n - 1, out)
            list[i], list[n] = list[n], list[i]
        end
    end
    return out
end
local perms = permutations({ 1, 2, 3, 4, 5 })
eq(#perms, 120, "all 120 registration orders are tried")
local bad_order, bad_wrap = 0, 0
for _i, perm in ipairs(perms) do
    setup(perm, nil, true)
    local r = fire()
    local got = table.concat(trace, ",")
    if got ~= "lock,obs,power,window,corners,keys,orig" then bad_order = bad_order + 1; print("  order " .. table.concat(perm, "") .. ": " .. got) end
    if assigned ~= 1 or originals ~= 1 or r ~= "orig result" then bad_wrap = bad_wrap + 1 end
end
eq(bad_order, 0, "dispatch order is lock, observer, power, window, corners, keys under every registration order")
eq(bad_wrap, 0, "five stages wrap sendEvent once, the original runs once and its result is returned")

-- The first consumer stops the chain; the original is not called; the router answers true.
for k, name in ipairs(ORDER) do
    setup({ 5, 4, 3, 2, 1 }, name, true)
    local r = fire()
    local want = { "lock" }
    if k > 1 then want[#want + 1] = "obs" end
    for j = 2, k do want[#want + 1] = ORDER[j] end
    eq(table.concat(trace, ","), table.concat(want, ","), name .. " consuming stops the chain")
    eq(r, true, name .. " consumed: dispatch returns true")
    eq(originals, 0, name .. " consumed: the original is not called")
end

-- The lock consuming means observers do not even see the event (the old order: lock, trace, rest).
setup({ 1, 2, 3, 4, 5 }, "lock", true)
fire()
eq(table.concat(trace, ","), "lock", "an event the lock ate is not seen by observers")

-- Observers never consume, however many there are, and they get the event and the handler.
Input.reset(); trace = {}; freshUI()
local seen
Input.register("keys", recorder("keys", false))
Input.observe("a", function(e, h) seen = h; return true end)
Input.observe("b", function() trace[#trace + 1] = "b"; return true end)
eq(fire(), "orig result", "observers returning true do not consume")
eq(seen, "onGesture", "an observer gets the handler")
eq(table.concat(trace, ","), "b,keys,orig", "two observers both run; then the stages; then the original")
Input.observe("a", function() trace[#trace + 1] = "a2" end)
trace = {}
fire()
eq(table.concat(trace, ","), "a2,b,keys,orig", "observing under a name again replaces that observer, keeping its place")

-- A failing stage is skipped (not consumed) and logged once; a failing observer likewise.
setup({ 1, 2, 3, 4, 5 }, nil, false)
Input.register("power", function() trace[#trace + 1] = "power"; error("boom") end)
Input.observe("bad", function() error("observer boom") end)
logs.err = {}
local r = fire()
eq(table.concat(trace, ","), "lock,power,window,corners,keys,orig", "an erroring stage is skipped, the rest still run")
eq(r, "orig result", "an erroring stage does not consume")
fire(); fire()
local power_logs, obs_logs = 0, 0
for _i, l in ipairs(logs.err) do
    if l:find("stage power failed", 1, true) and l:find("boom", 1, true) then power_logs = power_logs + 1 end
    if l:find("observer bad", 1, true) then obs_logs = obs_logs + 1 end
end
eq(power_logs, 1, "the stage error is logged once, with its message")
eq(obs_logs, 1, "the observer error is logged once")
eq(originals, 3, "the original ran once per event")

-- Registering a name that is not in ORDER is an error.
Input.reset(); freshUI(); trace = {}
local ok, err = pcall(Input.register, "dance", function() end)
eq(ok, false, "an unknown stage name is refused")
eq(tostring(err):find("unknown stage dance", 1, true) ~= nil, true, "the error names the stage")
eq(assigned, 0, "a refused name does not install the wrapper")
eq(pcall(Input.register, "keys", "not a function"), false, "a stage needs a function")

-- describe() and the one chain line.
Input.reset(); freshUI(); trace = {}
eq(Input.describe(), "lock > power > window > touch > corners > home > light > keys (registered: none)", "describe with nothing registered")
Input.register("keys", function() return false end)
Input.register("lock", function() return false end)
Input.register("corners", function() return false end)
Input.register("power", function() return false end)
eq(Input.describe(), "lock > power > window > touch > corners > home > light > keys (registered: lock, power, corners, keys)", "describe lists the registered stages in order")
logs.info = {}
fire(); fire(); fire()
local chain = {}
for _i, l in ipairs(logs.info) do if l:find("CrossPlay INPUT chain: ", 1, true) then chain[#chain + 1] = l end end
eq(#chain, 1, "the chain is logged once, at the first event")
eq(chain[1], "CrossPlay INPUT chain: lock > power > window > touch > corners > home > light > keys (registered: lock, power, corners, keys)", "the chain line")
Input.register("window", function() return false end)
fire(); fire()
chain = {}
for _i, l in ipairs(logs.info) do if l:find("CrossPlay INPUT chain: ", 1, true) then chain[#chain + 1] = l end end
eq(#chain, 2, "a stage registered later is logged once more")

-- Registering the same name again replaces it (no second wrapper).
local before = assigned
local calls = 0
Input.register("keys", function() calls = calls + 1; return true end)
eq(assigned, before, "registering again does not wrap again")
eq(fire(), true, "the replacing function is the one that runs")
eq(calls, 1, "and it ran once")

-- A nil event (never sent in practice) goes through as an event nobody wants.
trace = {}
Input.reset(); freshUI()
Input.register("keys", function(e, h) return h == nil and e == nil and false end)
eq(UIManager:sendEvent(nil), "orig result", "a nil event reaches the original")

-- reset() puts the original back.
local before_reset = slot
Input.reset()
eq(slot ~= before_reset and slot ~= nil, true, "reset puts the original sendEvent back")

print(string.format("%d checks, %d failed", total, failed))
os.exit(failed == 0 and 0 or 1)
