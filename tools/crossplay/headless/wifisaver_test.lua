-- Wi-Fi off when not in use (crossplay_wifisaver.lua), headless, with a book open and the real Progress sync.
-- Wi-Fi, /proc and the radio are stand-ins; the check period is shortened (1 s for 30 s).
-- WIFI_OLD=1 runs with the switch off (the old behaviour): it must fail.
-- Run: tools/crossplay/wifisaver/run_e2e.sh [SHOTS]
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local ReaderUI = require("apps/reader/readerui")
local FM = require("apps/filemanager/filemanager")
local NetworkMgr = require("ui/network/manager")
local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-62s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local old = os.getenv("WIFI_OLD") == "1"
local seq = {}   -- order of what happened

-- Progress sync as CrossPlay setup leaves it (its own settings file), talking to a stand-in server.
do
    local ks = require("luasettings"):open(require("datastorage"):getSettingsDir() .. "/kosync.lua")
    ks:saveSetting("settings", { custom_server = "http://sync.invalid", username = "u", userkey = "k",
        auto_sync = true, sync_forward = 2, sync_backward = 1, checksum_method = 0 })
    ks:flush()
end
G_reader_settings:saveSetting("wifi_enable_action", "turn_on")
package.loaded["KOSyncClient"] = {
    new = function(self, o) return setmetatable(o or {}, { __index = self }) end,
    get_progress = function(_self, _u, _k, _doc, cb) seq[#seq + 1] = "pull"; cb(true, {}) end,
    update_progress = function(_self, _u, _k, _doc, _m, _p, _pc, _d, _id, cb) seq[#seq + 1] = "push"; cb(true, {}) end,
}

-- Wi-Fi: on. turnOffWifi is the firmware's NetDisconnect.
local online = true
NetworkMgr.isOnline = function() return online end
NetworkMgr.isWifiOn = function() return online end
NetworkMgr.isConnected = function() return online end
NetworkMgr.turnOffWifi = function(_self, cb) seq[#seq + 1] = "wifi off"; online = false; if cb then cb() end end
local power = {}
local pings = 0
package.loaded["ffi/inkview"] = { WiFiPower = function(v) power[#power + 1] = v; seq[#seq + 1] = "radio " .. v end,
    NetMgrPing = function() pings = pings + 1 end }

-- /proc: the Verta's interface and a transmit counter the test moves.
local W = require("crossplay_wifisaver")
W.force = true
W.CHECK_S = 1
local tx = 0
local real_deps = W.deps
W.deps = function()
    local d = real_deps()
    d.readFile = function(p)
        if p == "/proc/net/wireless" then return "Inter-| sta-|\n face | tus |\n  eth0: 0000   45.  -60.  -256\n" end
        if p == "/proc/net/dev" then return "  eth0: 0 0 0 0 0 0 0 0 " .. tx .. " 0 0 0 0 0 0 0\n" end
    end
    return d
end
FM.instance.crossplay.settings.wifi_saver = not old

local logs = {}
local logger = require("logger")
local orig_info = logger.info
logger.info = function(...)
    local t = table.concat((function(...) local o = {} for i = 1, select("#", ...) do o[i] = tostring(select(i, ...)) end return o end)(...), " ")
    if t:find("CrossPlay WIFI", 1, true) or t:find("CrossPlay BATTERY", 1, true) then logs[#logs + 1] = t end
    return orig_info(...)
end
local function seen(pat) for _i, l in ipairs(logs) do if l:find(pat, 1, true) then return l end end end

ReaderUI:showReader(os.getenv("WIFI_BOOK"))
-- The library schedules background book and stats checks at +3 and +5 s. They
-- correctly reset the idle count. Start the accelerated clock after both finish.
UIManager:scheduleIn(9, function()
    check("idle fixture has no background job", not W.deps().busy())
    -- 1. Reading with Wi-Fi on: a sync moves data, then nothing but the firmware's pings.
    UIManager:broadcastEvent(Event:new("NetworkConnected"))
    tx = 60000
    UIManager:scheduleIn(1.2, function()
        check("a window with real use: Wi-Fi kept", online)
        check("no job: CrossPlay does not ping", pings == 0, pings)
        tx = tx + 1500
        UIManager:scheduleIn(1.0, function()
            tx = tx + 1500
            UIManager:scheduleIn(1.2, function()
                check("two quiet windows while reading: Wi-Fi off", not online, table.concat(seq, ", "))
                check("radio powered down", power[#power] == 0)
                -- (the minutes in the line follow the check period, shortened here)
                check("logged as idle", seen("CrossPlay WIFI off: idle") ~= nil, tostring(logs[#logs]))
                -- 2. Wi-Fi back (a sync), then the reader goes to sleep with it on.
                online, seq, power = true, {}, {}
                UIManager:broadcastEvent(Event:new("NetworkConnected"))
                UIManager:scheduleIn(1.5, function()
                    seq = {}
                    -- Progress sync skips an automatic push within 25 s of the last one (it pushed when Wi-Fi
                    -- went off above); a real sleep comes later than that.
                    ReaderUI.instance.kosync.push_timestamp = 0
                    UIManager:broadcastEvent(Event:new("Suspend"))
                    UIManager:scheduleIn(1, function()
                        local order = table.concat(seq, ", ")
                        check("sleep: Wi-Fi off", not online, order)
                        check("Progress sync pushed before Wi-Fi went off",
                            order:find("push", 1, true) ~= nil and order:find("push", 1, true) < (order:find("wifi off", 1, true) or 0), order)
                        check("battery line notes Wi-Fi was on at sleep", seen("sleep, Wi-Fi was on") ~= nil or seen("CrossPlay BATTERY") == nil,
                            tostring(seen("CrossPlay BATTERY")))
                        check("logged", seen("CrossPlay WIFI off: sleep") ~= nil)
                        UIManager:broadcastEvent(Event:new("Resume"))
                        -- 3. Regression for the 0.3.19 Sync Books bug: /proc/net/dev stuck at rx=0, tx=0 while
                        --    MeterUI.run (Sync Books / News / Updates / AMBOSS) or WifiSaver.hold("sync") runs
                        --    longer than 2 * CHECK_S. Wi-Fi must stay ON throughout, then turn off once idle.
                        local MeterUI = require("crossplay_meterui")
                        local Trapper = require("ui/trapper")
                        online, seq, power, tx = true, {}, {}, 0
                        UIManager:broadcastEvent(Event:new("NetworkConnected"))
                        Trapper:wrap(function()
                            local done, _choice, val = MeterUI.run(function()
                                local ffi = require("ffi")
                                local t0 = os.clock()
                                require("socket").sleep(2.6)
                                return "ok:" .. tostring(t0 >= 0)
                            end, { title = "Sync Books", detail = "Downloading test book" })
                            check("MeterUI.run finished without Wi-Fi drop", done and val == "ok:true" and online,
                                "done=" .. tostring(done) .. " online=" .. tostring(online))
                            -- Now hold across two windows with tx=0, rx=0 (e.g. between books / confirm box / log upload).
                            W.hold("sync")
                            local pings_before = pings
                            UIManager:scheduleIn(2.6, function()
                                check("WifiSaver.hold keeps Wi-Fi on across 2+ idle windows", online)
                                check("... and pings the firmware, which would end a quiet connection", pings >= pings_before + 2, pings - pings_before)
                                W.release("sync")
                                UIManager:scheduleIn(2.6, function()
                                    check("after sync finishes and 2 quiet windows pass: Wi-Fi turns off", not online)
                                    check("idle log includes /proc/net/dev counter delta",
                                        tostring(logs[#logs]):find("rx=+0 B tx=+0 B", 1, true) ~= nil,
                                        tostring(logs[#logs]))
                                    logger.info = orig_info
                                    io.stderr:write(failed == 0 and "WIFISAVER PASS\n" or ("WIFISAVER FAIL " .. failed .. "\n"))
                                    UIManager:quit()
                                end)
                            end)
                        end)
                    end)
                end)
            end)
        end)
    end)
end)
