-- The CrossPlay row "Start straight into KOReader" shows whether KOReader will start on the NEXT boot,
-- not whether the guarded shortcut file happens to be in place right now (crossplay_devhome.lua):
--   tools/crossplay/headless/run.sh tools/crossplay/headless/devhome_state_test.lua SHOTS 60
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-62s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end

UIManager:scheduleIn(1.5, function()
    local Home = require("crossplay_devhome")
    local base = os.getenv("KO_HOME") or "/tmp"
    local root = base .. "/devhome-case"
    os.execute("rm -rf '" .. root .. "'")
    os.execute("mkdir -p '" .. root .. "/system/bin'")
    Home.base = root
    Home.handoff = root .. "/crossplay-desktop" -- never the real /tmp marker of the machine running the test
    local file = root .. "/system/bin/bookshelf.app"
    local parked = file .. ".crossplay-off"
    local function write(path, body) local f = io.open(path, "wb"); f:write(body); f:close(); os.execute("chmod 755 '" .. path .. "'") end
    local function clear() os.remove(file); os.remove(parked); G_reader_settings:delSetting("crossplay_boot_mode") end

    clear()
    check("nothing set up, the box is empty", Home.wanted() == false)
    check("... and the shortcut is not in place", Home.enabled() == false)

    -- A trial mid-session: the script moved the hook to the parked name before exec'ing KOReader.
    Home.armed_this_boot = true
    write(parked, Home.body())
    G_reader_settings:saveSetting("crossplay_boot_mode", "trial")
    check("a trial that is running reads as on", Home.wanted() == true)
    check("... while the live file is gone, as the guard left it", Home.enabled() == false)

    -- What Asir saw: kept, KOReader running from the hook, so the file is parked again.
    G_reader_settings:saveSetting("crossplay_boot_mode", "keep")
    check("a kept startup reads as on", Home.wanted() == true)
    check("... even though the parked hook is what carries it", Home.enabled() == false)

    -- Between boots the hook is back in place: both answers agree.
    os.rename(parked, file)
    check("at rest, the box is on", Home.wanted() == true)
    check("... and the shortcut is in place", Home.enabled() == true)

    -- Turning it off inside the session that started from the hook must stop the next boot too.
    os.rename(file, parked)
    G_reader_settings:saveSetting("crossplay_boot_mode", "keep")
    check("off mid-session answers true", Home.set(false) == true)
    check("... the parked hook is moved aside", lfs.symlinkattributes(parked) == nil)
    check("... and kept, not deleted", lfs.attributes(parked .. ".off", "mode") == "file")
    check("... the preference says off", G_reader_settings:readSetting("crossplay_boot_mode") == "off")
    check("... so the box is empty", Home.wanted() == false)

    -- Restored to PocketBook: parked hook left behind, preference off.
    os.rename(file, parked)
    G_reader_settings:saveSetting("crossplay_boot_mode", "off")
    check("restored to PocketBook, the box is empty", Home.wanted() == false)

    -- A parked trial the session did not come from (a crash before the UI): next boot is stock.
    clear()
    write(parked, Home.body())
    G_reader_settings:saveSetting("crossplay_boot_mode", "trial")
    Home.armed_this_boot = false
    check("a crashed trial reads as off", Home.wanted() == false)
    Home.armed_this_boot = true

    -- Nothing parked and no preference: empty.
    clear()
    G_reader_settings:saveSetting("crossplay_boot_mode", "keep")
    check("a pref without a hook reads as off", Home.wanted() == false)
    Home.armed_this_boot = false

    -- The 0.3.21 stub counts as on, as enabled() always said.
    write(file, Home.LEGACY)
    check("the old stub still reads as on", Home.wanted() == true)
    check("... and enabled() agrees", Home.enabled() == true)

    -- Something else's shortcut is never claimed.
    clear()
    write(file, "#!/bin/sh\nexec /ebrmain/bin/other.app\n")
    check("an unknown shortcut reads as off", Home.wanted() == false)
    check("... and enabled() agrees", Home.enabled() == false)

    os.execute("rm -rf '" .. root .. "'")
    if failed == 0 then
        io.stderr:write("DEVHOME STATE PASS\n")
    else
        io.stderr:write("DEVHOME STATE FAIL " .. failed .. "\n")
    end
    UIManager:quit()
end)
