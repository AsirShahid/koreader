-- Automatic Progress sync while Wi-Fi is off, headless: no "Connecting to Wi-Fi…" box and no blocking
-- connect when a book opens or the reader sleeps; the sync happens once Wi-Fi is up.
-- Wi-Fi, the PocketBook netagent and the sync server are stand-ins (the emulator has none of them).
-- Test with the old quiet_sync preference both on and off. Neither may turn the radio on.
-- Run: tools/crossplay/quietsync/run_e2e.sh [SHOTS]
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local ReaderUI = require("apps/reader/readerui")
local FM = require("apps/filemanager/filemanager")
local InfoMessage = require("ui/widget/infomessage")
local NetworkMgr = require("ui/network/manager")
local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-62s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local book = os.getenv("QUIET_BOOK")
local shots = os.getenv("KO_SHOTS")
local old = os.getenv("QUIET_OLD") == "1"

-- The Verta's settings: automatic Progress sync, Wi-Fi switched on by actions that need it.
-- Progress sync keeps its own settings file (kosync.lua, key "settings").
local kcfg = { custom_server = "http://sync.invalid", username = "u", userkey = "k",
    auto_sync = true, sync_forward = 2, sync_backward = 1, checksum_method = 0 }
do
    local LuaSettings = require("luasettings")
    local ks = LuaSettings:open(require("datastorage"):getSettingsDir() .. "/kosync.lua")
    local cur = ks:readSetting("settings") or {}
    for k, v in pairs(kcfg) do cur[k] = v end
    ks:saveSetting("settings", cur)
    ks:flush()
    -- A Progress sync already loaded (file browser) shares the settings table.
    if FM.instance.kosync and FM.instance.kosync.settings then
        for k, v in pairs(kcfg) do FM.instance.kosync.settings[k] = v end
    end
end
G_reader_settings:saveSetting("wifi_enable_action", "turn_on")
FM.instance.crossplay.settings.quiet_sync = not old
FM.instance.crossplay:save()

-- Wi-Fi: off until the test says otherwise. turnOnWifi is the blocking NetConnect on the Verta.
local online = false
local turn_on_calls = 0
NetworkMgr.isOnline = function() return online end
NetworkMgr.isWifiOn = function() return online end
NetworkMgr.isConnected = function() return online end
NetworkMgr.hasLeaseForCurrentNetwork = function() return true end
NetworkMgr.getCurrentNetwork = function() return nil end
NetworkMgr.turnOnWifi = function(_self, cb) turn_on_calls = turn_on_calls + 1 if cb then cb() end end

-- The firmware's netagent: a script that notes its arguments.
local Quiet = require("crossplay_quietsync")
-- QUIET_MODEL=Kobo_monza: the Libra Colour, by its own entry in the device table, not forced.
local model = os.getenv("QUIET_MODEL") or "PB635"
Quiet.force = model == "PB635" or nil
require("device").model = model
Quiet.NETAGENT = shots .. "/netagent"
local fh = io.open(Quiet.NETAGENT, "w")
fh:write("#!/bin/sh\necho \"$*\" >> " .. shots .. "/netagent.calls\n")
fh:close()
os.execute("chmod +x '" .. Quiet.NETAGENT .. "'")
if model ~= "PB635" then Quiet.NETAGENT = "/nonexistent/netagent" end -- PocketBook's program; a Kobo has none
local function netagentCalls()
    local f = io.open(shots .. "/netagent.calls")
    if not f then return "" end
    local t = f:read("*a")
    f:close()
    return (t:gsub("\n", " | "))
end

-- The sync server.
local pulls, pushes = 0, 0
package.loaded["KOSyncClient"] = {
    new = function(self, o) return setmetatable(o or {}, { __index = self }) end,
    get_progress = function(_self, _u, _k, _doc, cb) pulls = pulls + 1 cb(true, {}) end,
    update_progress = function(_self, _u, _k, _doc, _m, _p, _pc, _d, _id, cb) pushes = pushes + 1 cb(true, {}) end,
}

-- Every box shown.
local boxes = {}
local orig_show = UIManager.show
UIManager.show = function(self, w, ...)
    if getmetatable(w) == InfoMessage then boxes[#boxes + 1] = tostring(w.text) end
    return orig_show(self, w, ...)
end
local function connectingBoxes()
    local n = 0
    for _i, t in ipairs(boxes) do if t:find("Connecting to Wi-Fi", 1, true) then n = n + 1 end end
    return n
end
local Queue = require("KOSyncQueue")
Queue:clear()

ReaderUI:showReader(book)
UIManager:scheduleIn(4, function()
    local k = ReaderUI.instance and ReaderUI.instance.kosync
    check("legacy preference loaded as requested", ReaderUI.instance.crossplay.settings.quiet_sync == (not old))
    check("Progress sync loaded with automatic sync on", k ~= nil and k.settings.auto_sync == true,
        k and ("auto_sync " .. tostring(k.settings.auto_sync)) or "no kosync")
    UIManager:forceRePaint()
    require("device").screen:shot(shots .. "/opened-offline.png")
    check("open offline: no \"Connecting to Wi-Fi\" box", connectingBoxes() == 0, #boxes .. " box(es): " .. table.concat(boxes, " | "):sub(1, 80))
    check("open offline: no blocking connect (NetConnect)", turn_on_calls == 0, turn_on_calls .. " call(s)")
    check("open offline: no netagent or polling", netagentCalls() == "" and not Quiet.poll, netagentCalls())
    check("no pull yet (nothing to pull from)", pulls == 0)
    local connections = 0
    local broadcast = UIManager.broadcastEvent
    UIManager.broadcastEvent = function(self, ev, ...)
        if ev.handler == "onNetworkConnected" then connections = connections + 1 end
        return broadcast(self, ev, ...)
    end
    -- A real connection, not a timer from a background attempt.
    online = true
    UIManager:broadcastEvent(Event:new("NetworkConnected"))
    UIManager:scheduleIn(2, function()
        UIManager.broadcastEvent = broadcast
        check("only the manual connection was announced", connections == 1, connections .. " announcements")
        check("connected: Progress sync pulled", pulls >= 1, pulls .. " pull(s)")
        check("still no box", connectingBoxes() == 0)
        -- Wi-Fi drops (PocketBook does in sleep), then the reader goes to sleep with the book open.
        online = false
        local pushes_before = pushes
        UIManager:broadcastEvent(Event:new("Suspend"))
        UIManager:scheduleIn(2, function()
            check("sleep offline: no box", connectingBoxes() == 0, table.concat(boxes, " | "):sub(1, 80))
            check("sleep offline: no blocking connect", turn_on_calls == 0, turn_on_calls .. " call(s)")
            check("sleep offline: position queued", Queue:count() == 1, Queue:count() .. " queued")
            check("nothing pushed while offline", pushes == pushes_before)
            UIManager:broadcastEvent(Event:new("Resume"))
            UIManager:scheduleIn(1.5, function()
                check("wake offline: no radio, scan, box or polling", turn_on_calls == 0 and netagentCalls() == ""
                    and not Quiet.poll and connectingBoxes() == 0, netagentCalls())
                online = true
                UIManager:broadcastEvent(Event:new("NetworkConnected"))
            end)
            UIManager:scheduleIn(3, function()
                check("next connection: queued position sent", pushes > pushes_before and Queue:count() == 0,
                    (pushes - pushes_before) .. " push(es), " .. Queue:count() .. " left")
                -- Connecting from the library may precede the next ReaderReady. The queue must
                -- drain before that online pull, even without another NetworkConnected event.
                local ks = ReaderUI.instance.kosync
                Quiet.queue(ks)
                local before = pushes
                ks:getProgress(true, false)
                if model == "PB635" then check("already online: queued progress sent before open/wake pull", pushes == before + 1 and Queue:count() == 0) end
                -- A manual request needs explicit Wi-Fi consent. No radio before that.
                online = false
                local n_turn = turn_on_calls
                ReaderUI.instance.kosync:getProgress(true, true)
                UIManager:scheduleIn(0.3, function()
                    local box = UIManager:getTopmostVisibleWidget()
                    if model == "PB635" then check("Pull offline: explicit consent before connecting", turn_on_calls == n_turn
                        and getmetatable(box) == require("ui/widget/confirmbox")) end
                    if box and box.ok_callback then
                        UIManager:close(box)
                        box.ok_callback()
                    end
                    check("confirmed Pull invokes the manual connection once", turn_on_calls == n_turn + 1)
                    io.stderr:write(failed == 0 and "QUIET PASS\n" or ("QUIET FAIL " .. failed .. "\n"))
                    UIManager:quit()
                end)
            end)
        end)
    end)
end)
