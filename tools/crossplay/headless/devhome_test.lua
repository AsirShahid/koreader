-- The PocketBook desktop swap (crossplay_devhome.lua), against a temporary folder, headless.
-- Run: tools/crossplay/headless/run.sh tools/crossplay/headless/devhome_test.lua SHOTS 60
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-58s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end

UIManager:scheduleIn(1.0, function()
    local DeviceHome = require("crossplay_devhome")
    local base = os.getenv("KO_HOME") .. "/devhome-test"
    os.execute("rm -rf '" .. base .. "'; mkdir -p '" .. base .. "'")
    DeviceHome.base = base

    check("off when the file is absent", DeviceHome.enabled() == false)
    local ok, why = DeviceHome.set(true)
    check("turning it on works", ok == true, tostring(why))
    local f = DeviceHome.file()
    check("it writes the stub where the firmware looks", lfs.attributes(f, "mode") == "file", f)
    local fh = io.open(f, "r")
    local body = fh:read("*a"); fh:close()
    check("the stub runs the launcher", body == DeviceHome.STUB, body:gsub("\n", "\\n"))
    local mode = lfs.attributes(f, "permissions")
    check("the stub is executable", mode == "rwxr-xr-x", tostring(mode))
    check("it reads as on", DeviceHome.enabled() == true)
    check("turning it on twice is harmless", DeviceHome.set(true) == true)
    check("still one file", lfs.attributes(f, "mode") == "file")
    check("turning it off works", DeviceHome.set(false) == true)
    check("off again", DeviceHome.enabled() == false)
    check("off twice is harmless", DeviceHome.set(false) == true)

    -- A folder that cannot be written to answers with a reason instead of throwing.
    os.execute("rm -rf '" .. base .. "'; mkdir -p '" .. base .. "/system'; chmod 500 '" .. base .. "/system'")
    local ok2, why2 = DeviceHome.set(true)
    check("an unwritable folder is reported", ok2 == false and type(why2) == "string", tostring(why2))
    os.execute("chmod 700 '" .. base .. "/system'")

    io.stderr:write(failed == 0 and "DEVHOME PASS\n" or ("DEVHOME FAIL " .. failed .. "\n"))
    UIManager:quit()
end)
