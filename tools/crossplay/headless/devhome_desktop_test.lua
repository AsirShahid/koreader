-- PocketBook's desktop without a restart (CrossPlay 0.4, crossplay_devhome.lua v2 shortcut), headless.
-- The shortcut is run as the real shell script it is, against a temporary tree with a fake KOReader launcher and a
-- fake PocketBook desktop that write what they saw to a trace; then the v1 -> v2 update and the menu action.
--   tools/crossplay/headless/run.sh tools/crossplay/headless/devhome_desktop_test.lua SHOTS 60
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local failed, checks = 0, 0
local function check(name, ok, extra)
    checks = checks + 1
    io.stderr:write(string.format("CHECK %-74s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end

UIManager:scheduleIn(1.0, function()
    local Home = require("crossplay_devhome")
    local R = os.getenv("KO_HOME") .. "/desktop-test"
    os.execute("rm -rf '" .. R .. "'")
    for _i, d in ipairs({ R, R .. "/system", R .. "/system/bin", R .. "/applications", R .. "/applications/koreader", R .. "/tmp" }) do
        lfs.mkdir(d)
    end
    Home.base = R
    Home.stock = R .. "/stock.app"
    Home.handoff = R .. "/tmp/crossplay-desktop"
    local env = {}
    Home.getenv = function(k) return env[k] end
    local file, parked = Home.file(), Home.file() .. ".crossplay-off"
    local trace = R .. "/trace"
    local function put(path, body, mode)
        local f = assert(io.open(path, "wb")); f:write(body); f:close()
        if mode then os.execute("chmod " .. mode .. " '" .. path .. "'") end
    end
    local function read(path)
        local f = io.open(path, "rb"); if not f then return nil end
        local b = f:read("*a"); f:close(); return b
    end
    local function exists(path) return lfs.symlinkattributes(path) ~= nil end
    -- The fake desktop and KOReader. KOReader's behaviour comes from R/ko-mode.
    put(Home.stock, '#!/bin/sh\necho "stock args=$* boot=${CROSSPLAY_BOOT:-} hook=${CROSSPLAY_HOOK:-}" >> \'' .. trace .. '\'\n', "755")
    local launcher = R .. "/applications/koreader.app"
    put(launcher, table.concat({
        "#!/bin/sh",
        'echo "ko args=$* boot=${CROSSPLAY_BOOT:-} hook=${CROSSPLAY_HOOK:-}" >> \'' .. trace .. "'",
        "mode=$(cat '" .. R .. "/ko-mode')",
        'case "$mode" in',
        "  handoff) mv '" .. parked .. "' '" .. file .. "'; echo x > '" .. Home.handoff .. "'; exit 0 ;;", -- onReady re-armed, then the action
        "  rearm) mv '" .. parked .. "' '" .. file .. "'; exit 0 ;;",
        '  *) exit "$mode" ;;',
        "esac", "" }, "\n"), "755")
    put(R .. "/applications/koreader/reader.lua", "#!/bin/sh\nexit 0\n", "755")
    local function boot(mode)
        put(R .. "/ko-mode", mode or "0")
        os.remove(trace)
        os.execute("'" .. file .. "' 'two words' 2>/dev/null; true")
        return read(trace) or ""
    end
    local function lines(t) local n = 0; for _l in t:gmatch("[^\n]+") do n = n + 1 end return n end

    -- 1. The v3 shortcut, run as the firmware runs it.
    G_reader_settings:delSetting("crossplay_boot_mode")
    assert(Home.set(true))
    check("armed: the shortcut is v3", Home.kind(file) == "ours" and (read(file) or ""):find("guarded startup v3", 1, true) ~= nil)
    local t = boot("0")
    check("boot: KOReader runs with the start marked (CROSSPLAY_BOOT=1, CROSSPLAY_HOOK=3) and the arguments",
        t:find("ko args=two words boot=1 hook=3", 1, true) == 1, t)
    check("KOReader's Exit: PocketBook's desktop runs next, in the same start, with the arguments",
        t:find("\nstock args=two words boot= hook=\n", 1, true) ~= nil and lines(t) == 2, t)
    check("... without CrossPlay's marks in its environment", not t:find("stock args=two words boot=1", 1, true))
    check("... and the shortcut was parked before KOReader ran (a hang never re-arms it)", not exists(file) and exists(parked))
    check("... and the uptime is marked PocketBook's (a relaunch by the firmware is not a second KOReader)", exists(Home.handoff))
    os.rename(parked, file)
    t = boot("0")
    check("the firmware starts the desktop again after that Exit: PocketBook's, KOReader not run",
        t == "stock args=two words boot= hook=\n" and exists(file), t)
    os.remove(Home.handoff) -- a restart empties /tmp
    t = boot("1")
    check("KOReader gave up (the launcher's crash limit, exit 1): PocketBook's desktop, not a dead screen",
        t:find("stock args=two words", 1, true) ~= nil, t)
    os.remove(Home.handoff)
    os.rename(parked, file)
    t = boot("handoff")
    check("PocketBook desktop (marker, exit 0): its desktop opens", t:find("stock args=two words", 1, true) ~= nil and lines(t) == 2, t)
    check("... and the shortcut stays armed for the next start", exists(file) and not exists(parked))
    t = boot("0")
    check("the desktop started again in that uptime (marker there): PocketBook's, KOReader not run",
        t == "stock args=two words boot= hook=\n", t)
    check("... the shortcut still armed", exists(file) and not exists(parked))
    os.remove(Home.handoff) -- a restart empties /tmp
    t = boot("rearm")
    check("next start (marker gone): KOReader again", t:find("ko args=two words boot=1 hook=2", 1, true) == 1, t)
    os.remove(Home.handoff) -- and a restart again
    put(parked, Home.body(), "755")
    t = boot("0")
    check("a boot already consumed (both names there): PocketBook's, KOReader not run", t == "stock args=two words boot= hook=\n", t)
    os.remove(parked)
    os.rename(launcher, launcher .. ".gone")
    t = boot("0")
    check("KOReader missing: PocketBook's, and the shortcut parked", t == "stock args=two words boot= hook=\n" and not exists(file), t)
    os.rename(launcher .. ".gone", launcher)
    os.rename(parked, file)
    -- The same run with the v1 body shows what changed (and that the trace tells them apart).
    put(file, Home.bodyV1(), "755")
    t = boot("0")
    check("control: the v1 shortcut ran KOReader and nothing after it", t == "ko args=two words boot=1 hook=\n" and not exists(Home.handoff), t)

    -- 2. v1 -> v2 at the next start: by a new file renamed over the old one, armed or parked.
    put(file, Home.bodyV1(), "755")
    check("v1 is recognised as ours (not 'unknown')", Home.kind(file) == "old" and Home.enabled() and Home.wanted())
    local ino = lfs.attributes(file, "ino")
    Home.startup()
    check("startup: the armed v1 shortcut is now v2", Home.kind(file) == "ours")
    check("... a new file (renamed over it, never written in place)", lfs.attributes(file, "ino") ~= ino)
    check("... executable, and no temporary file left", os.execute("test -x '" .. file .. "'") == 0 and not exists(file .. ".crossplay-new"))
    os.rename(file, parked)
    put(parked, Home.bodyV1(), "755")
    Home.startup()
    check("startup: a parked v1 shortcut is now v2 too", Home.kind(parked) == "ours" and not exists(file))
    put(parked, Home.bodyV1(), "755")
    G_reader_settings:saveSetting("crossplay_boot_mode", "keep")
    Home.onReady(true)
    check("a kept start from a v1 shortcut re-arms it as v2", Home.kind(file) == "ours" and not exists(parked))
    put(file, Home.LEGACY, "755")
    Home.startup()
    check("the 0.3.21 stub is left byte for byte", read(file) == Home.LEGACY)
    put(file, "#!/bin/sh\nexec something-else\n", "755")
    Home.startup()
    check("a shortcut that is not ours is left alone", read(file) == "#!/bin/sh\nexec something-else\n")
    os.remove(file)
    assert(Home.set(true))

    -- 3. The action. Home.exit is KOReader's own Exit; here it only counts.
    local exits = 0
    Home.exit = function() exits = exits + 1 end
    local function top() return UIManager:getTopmostVisibleWidget() end
    local function press(box, col) box.movable[1][1][3].buttons[1][col].callback() end
    local function shot(n) UIManager:forceRePaint(); require("device").screen:shot(os.getenv("KO_SHOTS") .. "/" .. n .. ".png") end
    os.remove(Home.handoff)
    env = { CROSSPLAY_BOOT = "1", CROSSPLAY_HOOK = "2" }
    check("session: a start from the v2 shortcut is 'hook'", Home.session() == "hook")
    check("asking opens a confirmation, nothing done yet", Home.openDesktop() == "handoff" and exits == 0 and not exists(Home.handoff))
    local box = top()
    check("... it says the next start is KOReader again (shortcut kept)", (box.text or ""):find("next start is KOReader again", 1, true) ~= nil, box.text)
    shot("desktop-confirm")
    press(box, 1)
    check("Cancel: no marker, KOReader stays", exits == 0 and not exists(Home.handoff))
    Home.openDesktop(); press(top(), 2)
    check("Open PocketBook: the marker is written, then KOReader exits", exists(Home.handoff) and exits == 1)
    os.remove(Home.handoff)
    os.rename(file, parked) -- a trial not kept yet: the shortcut is parked
    Home.openDesktop()
    check("not kept yet: it says the next start is PocketBook too", (top().text or ""):find("next start is PocketBook too", 1, true) ~= nil)
    press(top(), 1)
    os.rename(parked, file)
    env = { CROSSPLAY_BOOT = "1" }
    local r, why = Home.openDesktop()
    check("a start from the v1 shortcut: nothing after KOReader, so it says restart once, and does nothing",
        r == nil and why == "oldhook" and exits == 1 and not exists(Home.handoff))
    UIManager:close(top())
    env = {}
    check("PocketBook's desktop started KOReader: 'app'", Home.session() == "app")
    Home.openDesktop()
    check("... it offers to go back to it", (top().text or ""):find("go back to PocketBook's desktop", 1, true) ~= nil)
    press(top(), 2)
    check("... and exits without a marker (the desktop is underneath)", exits == 2 and not exists(Home.handoff))
    env = { CROSSPLAY_BOOT = "1", CROSSPLAY_HOOK = "2" }
    Home.handoff = R .. "/no-such-dir/crossplay-desktop"
    Home.openDesktop(); press(top(), 2)
    check("the marker cannot be written: KOReader does not exit", exits == 2)
    UIManager:close(top())
    Home.handoff = R .. "/tmp/crossplay-desktop"
    put(file, Home.LEGACY, "755")
    r, why = Home.openDesktop()
    check("the 0.3.21 stub: refused (it cannot hand over)", r == nil and why == "legacy" and exits == 2)
    UIManager:close(top())
    os.remove(file)

    -- 4. The menu: Tools > CrossPlay > Direct startup, USB, Bluetooth.
    local Device = require("device")
    Device.model = "PB635"
    Device.isPocketBook = function() return true end
    local cp = require("apps/filemanager/filemanager").instance.crossplay
    local items = {}
    cp:addToMainMenu(items)
    local own
    for _i, row in ipairs(items.crossplay.sub_item_table) do if row.text == "Direct startup, USB, Bluetooth" then own = row end end
    check("CrossPlay has 'Direct startup, USB, Bluetooth'", own ~= nil and own.enabled_func())
    local sub = own and own.sub_item_table_func() or {}
    check("... first the startup switch, as before", sub[1] and sub[1].text == "Start straight into KOReader" and sub[1].checked_func ~= nil)
    check("... then PocketBook desktop, enabled on the Verta", sub[2] and sub[2].text:find("PocketBook desktop", 1, true) == 1 and sub[2].enabled_func())
    check("... then the control panel, light settings and Bluetooth rows", #sub == 6)
    check("... which say so when the firmware lacks the call (linux has no libinkview)",
        sub[3] and sub[3].text_func():find("not in this firmware", 1, true) ~= nil and not sub[3].enabled_func(), sub[3] and sub[3].text_func())
    check("a Dispatcher action for a gesture or button registers without error",
        pcall(cp.onDispatcherRegisterActions, cp) and cp.onCrossPlayPocketBookDesktop ~= nil)
    local opened = 0
    local real = Home.openDesktop
    Home.openDesktop = function() opened = opened + 1 end
    cp:onCrossPlayPocketBookDesktop()
    Home.openDesktop = real
    check("... which asks, as the row does", opened == 1)

    io.stderr:write(string.format("DESKTOP %s: %d checks, %d failed\n", failed == 0 and "PASS" or "FAIL", checks, failed))
    UIManager:quit()
end)
