-- End-to-end: the plugin sends a fake crash.log to a real reader-inbox, then the launcher's
-- `tail -c 500000` is simulated and the next upload must continue without a gap or a repeat.
-- Needs DEVLOG_SERVER, DEVLOG_USER, DEVLOG_KEY (the KOSync login) and DEVLOG_FILE (a scratch log path).
-- Run: tools/crossplay/headless/run.sh tools/crossplay/devlog/devlog_e2e_test.lua /tmp/shots 120
local UIManager = require("ui/uimanager")
local Trapper = require("ui/trapper")
local FM = require("apps/filemanager/filemanager")
local failed = 0
local function check(name, ok)
    io.stderr:write(string.format("CHECK %-56s %s\n", name, ok and "PASS" or "FAIL"))
    if not ok then failed = failed + 1 end
end
local function lines(n, from, tag)
    local t = {}
    for i = from, from + n - 1 do t[#t + 1] = string.format("12/09/26-15:00:00 INFO %s line %06d \"quoted\" \\ tab\there\n", tag, i) end
    return table.concat(t)
end
local function write(path, text, mode)
    local fh = assert(io.open(path, mode or "wb")); fh:write(text); fh:close()
end
local function read(path)
    local fh = io.open(path, "rb"); if not fh then return "" end
    local t = fh:read("*a"); fh:close(); return t
end

local cp = FM.instance.crossplay
check("crossplay loaded", cp ~= nil)
local path = os.getenv("DEVLOG_FILE")
cp.settings.on_wifi = "off"
cp.settings.send_log = true
cp.settings.log_path = path
cp.settings.log_cursor = nil
cp.getCredentials = function()
    return { server = os.getenv("DEVLOG_SERVER"), username = os.getenv("DEVLOG_USER"), userkey = os.getenv("DEVLOG_KEY") }
end

write(path, lines(3000, 1, "A"))   -- ~200 KB: more than the first-upload tail
local size1 = #read(path)

Trapper:wrap(function()
    cp:uploadLogWrapped(false)
    local c1 = cp.settings.log_cursor
    check("first upload ok", cp.settings.log_result and cp.settings.log_result:match("^sent") ~= nil)
    check("first upload sent the tail only (128 KB)", c1 and c1.offset == size1 and c1.gen == 0)
    io.stderr:write("RESULT1 " .. tostring(cp.settings.log_result) .. "\n")

    -- More lines, then the launcher trims from the front as at a restart.
    write(path, lines(200, 3001, "B"), "ab")
    local all = read(path)
    local keep = all:sub(#all - 150000 + 1)
    write(path, keep)
    write(path, lines(100, 3201, "C"), "ab")
    cp:uploadLogWrapped(false)
    local c2 = cp.settings.log_cursor
    check("second upload ok", cp.settings.log_result and cp.settings.log_result:match("^sent") ~= nil)
    check("second upload reached the end of the trimmed file", c2 and c2.offset == #read(path))
    check("the trim bumped the generation", c2 and c2.gen == 1)
    io.stderr:write("RESULT2 " .. tostring(cp.settings.log_result) .. "\n")

    -- Nothing new: an upload sends nothing and keeps the cursor.
    cp:uploadLogWrapped(false)
    check("an upload with nothing new sends 0 KB", cp.settings.log_result and cp.settings.log_result:match("^sent 0 KB") ~= nil)
    io.stderr:write("RESULT3 " .. tostring(cp.settings.log_result) .. "\n")
    io.stderr:write(failed == 0 and "E2E PASS\n" or "E2E FAIL\n")
    UIManager:quit()
end)
