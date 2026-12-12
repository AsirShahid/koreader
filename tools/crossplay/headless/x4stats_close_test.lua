-- X4 reading time for a book that was waiting: closing it brings the time in (no Wi-Fi connect in the library
-- needed). Headless, stub server (package.loaded["crossplay_net"], inherited by the background job's fork).
-- Run: tools/crossplay/x4stats/run_close_e2e.sh SHOTS
local UIManager = require("ui/uimanager")
local DataStorage = require("datastorage")
local ReaderUI = require("apps/reader/readerui")
local FM = require("apps/filemanager/filemanager")
local SQ3 = require("lua-ljsqlite3/init")
local util = require("util")
local logger = require("logger")

local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-64s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local A, W = os.getenv("X4_BOOK_A"), os.getenv("X4_BOOK_W")
local mdA, mdW = util.partialMD5(A), util.partialMD5(W)
local db_path = DataStorage:getSettingsDir() .. "/statistics.sqlite3"
local function rows(md5)
    local ok, conn = pcall(SQ3.open, db_path)
    if not ok then return nil end
    local r = conn:rowexec(string.format(
        "SELECT count(*) FROM page_stat_data WHERE id_book = (SELECT id FROM book WHERE md5 = '%s');", md5))
    conn:close()
    return tonumber(r)
end

-- Stub sync server: 3 X4 sessions for W (under an X4-style key the server links to W's key), none for A.
local T0 = os.time() - 4 * 86400
local XKEY = "eeee4444eeee4444eeee4444eeee4444"
local lines = {
    string.format('{"doc":"%s","start":%d,"secs":900,"tz":-300,"from":0,"to":0,"title":"Waiting Book"}', XKEY, T0),
    string.format('{"doc":"%s","start":%d,"secs":1200,"tz":-300,"from":0,"to":0,"title":"Waiting Book"}', XKEY, T0 + 86400),
    string.format('{"doc":"%s","start":%d,"secs":600,"tz":-300,"from":0,"to":0,"title":"Waiting Book"}', XKEY, T0 + 2 * 86400),
}
local imports = 0
package.loaded["crossplay_net"] = {
    download = function(a, b, c)
        local dest = type(a) == "table" and c or b
        local fh = io.open(dest, "wb")
        fh:write(table.concat(lines, "\n") .. "\n")
        fh:close()
        return true
    end,
    getJSON = function(target)
        local asked = {}
        for k in (target:match("documents=([^&]*)") or ""):gmatch("[^,]+") do asked[k] = true end
        local req = {}
        for _i, k in ipairs({ mdW, XKEY }) do if asked[k] then req[#req + 1] = k end end
        return { books = #req > 0 and { { document = mdW, requested = req, days = {} } } or {} }
    end,
}
local ks = require("luasettings"):open(DataStorage:getSettingsDir() .. "/kosync.lua")
ks:saveSetting("settings", { custom_server = "http://stub.invalid", username = "t", userkey = "k" })
ks:flush()
local NetworkMgr = require("ui/network/manager")
NetworkMgr.isOnline = function() return true end
local cp = FM.instance.crossplay
local orig_import = cp.importX4Stats
getmetatable(cp).__index.importX4Stats = function(self, auto, ...)
    imports = imports + 1
    return orig_import(self, auto, ...)
end

local steps, i = {}, 0
local function step(d, fn) steps[#steps + 1] = { d, fn } end
local function run()
    i = i + 1
    local s = steps[i]
    if not s then
        io.stderr:write(failed == 0 and "X4 CLOSE PASS\n" or ("X4 CLOSE FAIL " .. failed .. "\n"))
        return UIManager:quit()
    end
    UIManager:scheduleIn(s[1], function()
        local ok, err = pcall(s[2])
        if not ok then check("step " .. i .. " ran", false, tostring(err)) end
        run()
    end)
end
local function close()
    if ReaderUI.instance then ReaderUI.instance:onClose() end
    if not FM.instance then FM:showFiles(A:match("^(.*)/")) end
end

step(2, function() ReaderUI:showReader(A) end)               -- statistics exist (book table)
step(4, function() close() end)
step(3, function() imports = 0; FM.instance.crossplay:importX4Stats(true) end)   -- as a Wi-Fi connect in the library
step(8, function()
    local s = FM.instance.crossplay.settings
    check("first import: W waits (never opened here)", (s.x4_stats_result or ""):find("Waiting Book waits", 1, true) ~= nil,
        (s.x4_stats_result or ""):sub(1, 100))
    check("waiting count saved", tonumber(s.x4_stats_waiting) == 1, tostring(s.x4_stats_waiting))
    check("W has no X4 rows yet", (rows(mdW) or 0) == 0)
    imports = 0
    ReaderUI:showReader(A)                                    -- a book the statistics already know
end)
step(4, function() close() end)
step(6, function()
    check("closing a book the statistics already knew: no import", imports == 0, imports .. " import(s)")
    imports = 0
    ReaderUI:showReader(W)                                    -- Asir opens and flips through it
end)
step(4, function() close() end)                              -- closes it: no Wi-Fi event, no menu tap
step(10, function()
    check("closing W started an import by itself", imports == 1, imports .. " import(s)")
    local s = FM.instance.crossplay.settings
    check("W's X4 sessions are in the statistics", (rows(mdW) or 0) > 0, tostring(rows(mdW)) .. " page rows")
    check("nothing waits any more", tonumber(s.x4_stats_waiting) == 0, tostring(s.x4_stats_waiting))
    check("result says 3 new sessions", (s.x4_stats_result or ""):find("3 new X4 session", 1, true) ~= nil, (s.x4_stats_result or ""):sub(1, 100))
    imports = 0
    ReaderUI:showReader(A)
end)
step(4, function() close() end)
step(6, function()
    check("closing another book with nothing waiting: no import", imports == 0, imports .. " import(s)")
end)
run()
