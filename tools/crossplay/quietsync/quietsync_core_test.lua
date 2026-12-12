-- crossplay_quietsync.lua logic, plain LuaJIT: tools/crossplay/quietsync/run_test.sh
package.preload["logger"] = function()
    local t = { lines = {} }
    local function add(...) t.lines[#t.lines + 1] = table.concat({ ... }, " ") end
    t.info, t.dbg, t.warn, t.err = add, add, add, add
    return t
end
local logger = require("logger")
local Q = require("crossplay_quietsync")
local checks, failed = 0, 0
local function check(cond, what)
    checks = checks + 1
    if not cond then failed = failed + 1; print("FAIL " .. what) end
end
local function eq(a, b, what) check(a == b, what .. " (got " .. tostring(a) .. ", want " .. tostring(b) .. ")") end

-- decide()
eq(Q.decide("pull", true, false, false), "connect", "automatic pull offline: connect in the background")
eq(Q.decide("push", true, false, false), "queue", "automatic push offline (sleep): queue")
eq(Q.decide("pull", true, false, true), "original", "online: KOReader's own sync")
eq(Q.decide("pull", true, true, false), "original", "by hand (interactive): KOReader's own path and box")
eq(Q.decide("push", false, false, false), "original", "no networking asked (periodic push): untouched")

-- command(): both firmware steps, in the background, no output.
local cmd = Q.command("/usr/bin/netagent")
eq(cmd, "( /usr/bin/netagent wifi on; /usr/bin/netagent connect ) >/dev/null 2>&1 &", "the shell line")
check(cmd:sub(-1) == "&", "runs in the background")

-- connect() with stubs: one attempt at a time, give-up, retry pause, keep-alive on success.
local clock = 1000
local scheduled, ran, checks_cb = {}, {}, nil
local wifi_on = false
local fake = {
    NetworkMgr = {
        isWifiOn = function() return wifi_on end,
        scheduleConnectivityCheck = function(_self, cb) checks_cb = cb end,
    },
    UIManager = {
        scheduleIn = function(_self, s, fn) scheduled[#scheduled + 1] = { at = clock + s, fn = fn } end,
        unschedule = function() end,
    },
    lfs = { attributes = function(path) return path == "/usr/bin/netagent" and "file" or nil end },
    run = function(c) ran[#ran + 1] = c end,
    now = function() return clock end,
}
Q.deps = function() return fake end
local function tick(to)
    clock = to
    local due = {}
    for i = #scheduled, 1, -1 do
        if scheduled[i].at <= clock then due[#due + 1] = table.remove(scheduled, i) end
    end
    for _i, s in ipairs(due) do s.fn() end
end

check(Q.connect("open") == true and #ran == 1, "first attempt runs netagent")
check(Q.connect("wake") == false and #ran == 1, "a second attempt while connecting does not")
tick(clock + 48)
check(Q.failed_at == 1048 and Q.connecting_since == nil, "no connection after 45 s: gave up")
check(#ran == 2 and ran[2]:find("wifi off", 1, true) ~= nil, "failed attempt powers the Wi-Fi radio back off")
check(table.concat(logger.lines, "\n"):find("not connected after 45 s", 1, true) ~= nil, "and logged it")
tick(clock + 60)
check(Q.connect("open") == false and #ran == 2, "no retry within 30 min of a failure")
tick(clock + 1800)
check(Q.connect("open") == true and #ran == 3, "retried after 30 min")
-- Sleep arriving mid-connect cancels and powers radio off before netagent finishes associating:
check(Q.onSuspend() == true and Q.connecting_since == nil and #ran == 4 and ran[4]:find("wifi off", 1, true) ~= nil,
    "sleep mid-connect powers radio off")
-- Next normal connect succeeds:
Q.failed_at = nil
check(Q.connect("open") == true and #ran == 5, "fresh connect starts")
wifi_on = true
checks_cb()
check(Q.connecting_since == nil and Q.failed_at == nil, "connected: state cleared")
check(table.concat(logger.lines, "\n"):find("connected after", 1, true) ~= nil, "connected line in the log")
local keep = false
for _i, s in ipairs(scheduled) do if s.at == clock + 30 then keep = true end end
check(keep, "keep-alive scheduled every 30 s (Wi-Fi stays up while reading)")
tick(clock + 48)
check(Q.failed_at == nil, "the give-up timer of a connected attempt does nothing")

-- No netagent (not a PocketBook): nothing runs.
local ran_before = #ran
fake.lfs = { attributes = function() return nil end }
Q.failed_at, Q.connecting_since = nil, nil
check(Q.connect("open") == false and #ran == ran_before, "no netagent: nothing runs")

-- install(): wraps one instance, only on PocketBook (or forced), once.
local calls = {}
local ks = {
    settings = {}, device_id = "dev",
    getProgress = function(_self, e, i) calls[#calls + 1] = "get " .. tostring(e) .. " " .. tostring(i) end,
    updateProgress = function(_self, e, i, s) calls[#calls + 1] = "update " .. tostring(e) .. " " .. tostring(i) end,
}
check(Q.install(ks, { isPocketBook = function() return false end }) == false, "not installed off PocketBook")
check(Q.install(ks, { isPocketBook = function() return true end }) == true, "installed on PocketBook")
check(Q.install(ks, { isPocketBook = function() return true end }) == false, "once")
local online = true
fake.NetworkMgr.isOnline = function() return online end
ks:getProgress(true, false)
eq(calls[#calls], "get true false", "online: the original pull")
online = false
local n = #calls
ks:getProgress(true, true)
eq(calls[#calls], "get true true", "offline by hand: the original (KOReader's box)")
ks:getProgress(false, false)
eq(calls[#calls], "get false false", "no networking asked: the original")
n = #calls
ks:getProgress(true, false)
eq(#calls, n, "offline automatic pull: not the original")

print(string.format("%d checks, %d failed", checks, failed))
os.exit(failed == 0 and 0 or 1)
