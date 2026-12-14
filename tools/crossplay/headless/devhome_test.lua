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
    assert(lfs.mkdir(base))
    DeviceHome.base = base
    local Device = require("device")
    local cp = require("apps/filemanager/filemanager").instance.crossplay
    local items = {}
    cp:addToMainMenu(items)
    local function find(key)
        for _, row in ipairs(items.crossplay.sub_item_table) do if row.text == key then return row end end
    end
    local row = find("Start straight into KOReader")
    local ok, enabled = pcall(row.enabled_func)
    check("desktop row safe on non-Verta", ok and not enabled, tostring(enabled))
    Device.model = "PB635"
    Device.isPocketBook = function() return true end
    cp:addToMainMenu(items)
    row = find("Start straight into KOReader")
    ok, enabled = pcall(row.enabled_func)
    check("desktop row evaluates on the Verta", ok and enabled, tostring(enabled))
    local wifi = find("Wi-Fi and battery").sub_item_table[2]
    check("Verta has a manual control instead of quiet connect", wifi.text == "Wi-Fi connection (manual only)")
    local f = DeviceHome.file()
    local function put(path, body)
        local out = assert(io.open(path, "wb")); assert(out:write(body)); assert(out:close())
    end
    local function read(path)
        local fh = io.open(path, "rb"); if not fh then return nil end
        local content = fh:read("*a"); fh:close(); return content
    end
    local function mkdir(dir) assert(lfs.mkdir(dir)) end
    mkdir(base .. "/system"); mkdir(base .. "/system/bin")
    put(f, "a different user's launcher")
    check("foreign launcher is not ours", not DeviceHome.enabled())
    check("refuses to disable a foreign launcher", not DeviceHome.set(false) and read(f) == "a different user's launcher")
    check("refuses to replace a foreign launcher", not DeviceHome.set(true) and read(f) == "a different user's launcher")
    if failed > 0 then io.stderr:write("DEVHOME FAIL " .. failed .. "\n"); UIManager:quit(); return end
    assert(os.rename(f, f .. ".fixture"))
    DeviceHome.stock = base .. "/stock.app"
    local launch = base .. "/applications/koreader.app"
    mkdir(base .. "/applications"); mkdir(base .. "/applications/koreader")
    local function executable(path, body)
        put(path, "#!/bin/sh\n" .. body .. "\n")
        assert(os.execute("chmod 755 '" .. path .. "'") == 0)
    end
    check("no launchers: nothing armed", not DeviceHome.set(true) and not read(f))
    -- The stock desktop must still own the firmware task when KOReader starts.
    -- Capture the real process groups so a second app in the desktop's group cannot pass.
    executable(DeviceHome.stock, [[
        echo "stock:$CROSSPLAY_BOOT:$1"
        test -x "$KO_HOME/devhome-test/applications/koreader.app" || exit 0
        ps -o pgid= -p $$ > "$KO_HOME/stock.group"
        for i in $(seq 1 85); do test ! -f "$KO_HOME/ko.group" || exit 0; sleep .1; done
        exit 1]])
    check("KOReader missing: still not armed", not DeviceHome.set(true) and not read(f))
    executable(launch, [[
        if test -s "$KO_HOME/stock.group"; then
            echo "reader:$CROSSPLAY_BOOT:$#" > "$KO_HOME/ko.args"
            ps -o pgid= -p $$ > "$KO_HOME/ko.group"
        fi
        exit 17]])
    executable(base .. "/applications/koreader/reader.lua", "exit 0")
    local function top() return UIManager:getTopmostVisibleWidget() end
    local function shot(n)
        UIManager:forceRePaint(); Device.screen:shot(os.getenv("KO_SHOTS") .. "/" .. n .. ".png")
    end
    local function press(box, col)
        -- Actual ConfirmBox button callbacks, including dialog dismissal.
        box.movable[1][1][3].buttons[1][col].callback()
    end
    local function boot()
        os.remove(os.getenv("KO_HOME") .. "/ko.group")
        os.remove(os.getenv("KO_HOME") .. "/ko.args")
        os.remove(os.getenv("KO_HOME") .. "/stock.group")
        local pipe = assert(io.popen("'" .. f .. "' 'two words'"))
        local out = pipe:read("*l"); pipe:close(); return out
    end
    row.callback()
    local confirm = top()
    check("USB warning before enable", confirm.text:find("USB", 1, true) and not read(f))
    shot("trial"); press(confirm, 1)
    check("cancel leaves stock untouched", not read(f))
    row.callback(); press(top(), 2)
    check("trial armed, menu checked", row.checked_func() and DeviceHome.enabled())
    check("script is executable", (lfs.attributes(f, "permissions") or ""):match("^..x"))
    check("desktop retains the boot arguments, not KOReader's flag", boot() == "stock::two words")
    local home = os.getenv("KO_HOME")
    check("reader starts after desktop without desktop arguments", read(home .. "/ko.args") == "reader:2:0\n")
    check("reader is in a separate group from firmware lock owner", read(home .. "/ko.group") and
          read(home .. "/ko.group") ~= read(home .. "/stock.group"))
    check("crashed before UI: no next-boot override", not read(f) and not row.checked_func())
    DeviceHome.onReady(false)
    check("opening normally does not re-arm after failure", not read(f))
    assert(DeviceHome.set(true)); boot(); DeviceHome.onReady(true)
    check("first successful boot asks before keeping", top().text:find("Keep", 1, true) and not read(f))
    shot("keep"); press(top(), 1)
    check("declining keeps the next boot stock", not read(f))
    assert(DeviceHome.set(true)); boot(); DeviceHome.onReady(true); press(top(), 2)
    check("accepted: next launch armed", row.checked_func())
    boot(); check("regular launches also disarm first", not read(f))
    DeviceHome.onReady(true)
    check("regular success re-arms without another question", row.checked_func())
    assert(os.rename(launch, launch .. ".missing"))
    check("launcher lost after install: runs stock, stays disarmed", boot() == "stock::two words" and not read(f))
    assert(os.rename(launch .. ".missing", launch))
    assert(DeviceHome.set(true)); row.callback(); press(top(), 2)
    check("restore from the menu leaves no active hook", not read(f) and not row.checked_func())
    local v1 = string.format([=[#!/bin/sh
# CrossPlay Verta, guarded startup v1
hook='%s'
off='%s'
stock='%s'
ko='%s'
reader='%s'
if [ ! -e "$off" ] && [ ! -L "$off" ] && mv "$hook" "$off"; then
    sync
    if [ -x "$ko" ] && [ -x "$reader" ]; then
        export CROSSPLAY_BOOT=1
        exec "$ko" "$@"
    fi
fi
exec "$stock" "$@"
]=], f, f .. ".crossplay-off", DeviceHome.stock, launch, base .. "/applications/koreader/reader.lua")
    local off = f .. ".crossplay-off"
    put(off, v1)
    DeviceHome.startup()
    check("an inactive old hook never arms on upgrade", not read(f) and not row.checked_func())
    check("a fresh trial replaces the disabled v1 safely", DeviceHome.set(true) and read(f) ~= v1)
    assert(os.rename(f, f .. ".v2fixture"))
    put(f, v1)
    G_reader_settings:saveSetting("crossplay_boot_mode", "keep")
    DeviceHome.startup()
    check("the enabled desktop replacement becomes a guarded trial", read(f) == DeviceHome.body() and read(f) ~= v1
        and G_reader_settings:readSetting("crossplay_boot_mode") == "trial")
    check("migration saves the old hook intact", read(f .. ".crossplay-v1") == v1)
    assert(os.rename(f, f .. ".migrated"))
    -- Simulate updating from an already running v1 launch. Only an exact
    -- parked shortcut plus the launch marker permits this migration.
    assert(os.rename(off .. ".crossplay-v1", off))
    local getenv = os.getenv
    os.getenv = function(k) if k == "CROSSPLAY_BOOT" then return "1" end; return getenv(k) end
    DeviceHome.startup()
    os.getenv = getenv
    check("an in-session v1 upgrade arms v2, not v1", read(f) == DeviceHome.body() and read(off .. ".crossplay-v1") == v1)
    assert(os.rename(f, f .. ".migrated-live"))
    put(f, DeviceHome.LEGACY)
    check("legacy hook identified without rewriting it", DeviceHome.enabled() and read(f) == DeviceHome.LEGACY)
    check("disabling legacy keeps original bytes", DeviceHome.set(false) and not read(f) and read(f .. ".crossplay-0.3.21") == DeviceHome.LEGACY)
    put(f, DeviceHome.LEGACY)
    check("occupied backup cannot be overwritten", not DeviceHome.set(false) and read(f) == DeviceHome.LEGACY)
    DeviceHome.base = base .. "/readonly"
    local root = DeviceHome.base
    mkdir(root); mkdir(root .. "/applications"); mkdir(root .. "/applications/koreader")
    executable(root .. "/applications/koreader.app", "exit 0")
    executable(root .. "/applications/koreader/reader.lua", "exit 0")
    mkdir(root .. "/system"); mkdir(root .. "/system/bin")
    assert(os.execute("chmod 500 '" .. root .. "/system/bin'") == 0)
    local ok2, why2 = DeviceHome.set(true)
    check("an unwritable bin is reported and stays unarmed", not ok2 and type(why2) == "string" and not read(DeviceHome.file()), tostring(why2))
    assert(os.execute("chmod 700 '" .. root .. "/system/bin'") == 0)
    io.stderr:write(failed == 0 and "DEVHOME PASS\n" or ("DEVHOME FAIL " .. failed .. "\n"))
    UIManager:quit()
end)
