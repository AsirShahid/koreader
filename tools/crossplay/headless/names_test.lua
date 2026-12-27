-- crossplay_names.lua in a running KOReader: CrossPlay's start puts it in place, Wi-Fi coming and going drops what
-- was kept, and Tools > CrossPlay > Wi-Fi and battery > Faster connections switches it (item 158; the sockets
-- themselves are in tools/crossplay/dns/run_test.sh).
--   tools/crossplay/headless/run.sh tools/crossplay/headless/names_test.lua SHOTS 90
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local logger = require("logger")

local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-76s %s %s\n", name, ok and "PASS" or "FAIL", tostring(extra or "")))
    if not ok then failed = failed + 1 end
end
local lines = {}
local info = logger.info
logger.info = function(...)
    local t = {}
    for k = 1, select("#", ...) do t[k] = tostring(select(k, ...)) end
    lines[#lines + 1] = table.concat(t, " ")
    return info(...)
end
local function logged(text)
    for k = #lines, 1, -1 do if lines[k]:find(text, 1, true) then return lines[k] end end
end

UIManager:scheduleIn(2, function()
    local ok, err = pcall(function()
        local Names = require("crossplay_names")
        local http = require("socket.http")
        local ltn12 = require("ltn12")
        local socket = require("socket")
        local cp = require("apps/filemanager/filemanager").instance.crossplay
        check("CrossPlay's start puts it in place, switched on", Names.installed == true and Names.enabled == true,
            tostring(Names.installed) .. " " .. tostring(Names.enabled))
        check("what it keeps is in CrossPlay's own cache folder", tostring(Names.file()):find("/cache/crossplay/names", 1, true) ~= nil,
            tostring(Names.file()))
        local r = Names.resolver()
        check("the resolver repeats a question after 1 s, 3 times (where there is a glibc one)",
            r == nil or (r.retrans == Names.RETRY_S and r.retry == Names.TRIES), r and (r.retrans .. " s, " .. r.retry .. " times"))
        -- A running KOReader has used the resolver before CrossPlay starts, which is where a current glibc swapped
        -- the setting back at the next lookup.
        socket.dns.getaddrinfo("localhost")
        r = Names.resolver()
        check("... and still after a real lookup", r == nil or (r.retrans == Names.RETRY_S and r.retry == Names.TRIES),
            r and (r.retrans .. " s, " .. r.retry .. " times"))

        -- A request of KOReader's own goes through it: the name is asked of the module, once.
        local asked = 0
        local real_resolve = Names.resolve
        Names.resolve = function(_host)
            asked = asked + 1
            return nil, "temporary failure in name resolution"
        end
        local function request()
            local t0 = socket.gettime()
            local code = socket.skip(1, http.request({ url = "http://names-test.invalid/x", sink = ltn12.sink.table({}) }))
            return code, socket.gettime() - t0
        end
        local code, s = request()
        check("a plain socket.http request asks the module for the name, once", asked == 1, asked)
        check("... and fails with the resolver's own words", tostring(code):find("temporary failure in name resolution", 1, true) ~= nil and s < 2,
            tostring(code))

        -- Wi-Fi going and coming drops what was kept.
        Names.keep("kept.test", { "10.0.0.1" }, "10.0.0.1")
        check("an address is kept", Names.kept("kept.test") ~= nil)
        UIManager:broadcastEvent(Event:new("NetworkDisconnected"))
        check("Wi-Fi down: it is dropped", Names.kept("kept.test") == nil)
        Names.keep("kept.test", { "10.0.0.1" }, "10.0.0.1")
        -- Only CrossPlay's own part of coming online is looked at here: its jobs on connecting stay out of it.
        local SyncAll = require("crossplay_syncall")
        local busy = SyncAll.busy
        SyncAll.busy = function() return true end
        lines = {}
        Names.last_up = nil -- the start's own connection was a moment ago, and one line a connection is enough
        UIManager:broadcastEvent(Event:new("NetworkConnected"))
        SyncAll.busy = busy
        check("Wi-Fi up: it is dropped", Names.kept("kept.test") == nil)
        check("... and the resolver's state goes in the log", logged("CrossPlay DNS: Wi-Fi up; ") ~= nil, tostring(lines[#lines]))

        -- The switch.
        local items = {}
        cp:addToMainMenu(items)
        local row
        for _i, group in ipairs(items.crossplay.sub_item_table) do
            if group.text == "Wi-Fi and battery" then
                for _k, sub in ipairs(group.sub_item_table) do
                    if sub.text == "Faster connections" then row = sub end
                end
            end
        end
        check("Wi-Fi and battery has a Faster connections switch, ticked", row ~= nil and row.checked_func() == true)
        if row then
            Names.keep("kept.test", { "10.0.0.1" }, "10.0.0.1")
            row.callback()
            check("unticked: switched off, nothing kept, and the setting is written", Names.enabled == false and row.checked_func() == false
                and Names.kept("kept.test") == nil and cp.settings.fast_connect == false)
            asked = 0
            code = request()
            check("... a request is then KOReader's own: the module is not asked", asked == 0 and code ~= nil, asked .. " " .. tostring(code))
            row.callback()
            check("ticked again: switched on", Names.enabled == true and row.checked_func() == true and cp.settings.fast_connect ~= false)
            asked = 0
            request()
            check("... and a request asks the module again", asked == 1, asked)
        end
        Names.resolve = real_resolve
        Names.forgetAll()
    end)
    if not ok then check("the test ran", false, tostring(err)) end
    logger.info = info
    io.stderr:write(failed == 0 and "NAMES PASS\n" or ("NAMES FAIL " .. failed .. "\n"))
    UIManager:quit()
end)
