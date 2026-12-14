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
    DeviceHome.handoff = base .. "/crossplay-desktop" -- never the real /tmp marker of the machine running the test
    local Device = require("device")
    local cp = require("apps/filemanager/filemanager").instance.crossplay
    local items = {}
    cp:addToMainMenu(items)
    local function find(key)
        for _, row in ipairs(items.crossplay.sub_item_table) do
            if row.text == key then return row end
            -- 0.4: the startup switch is in the group "Direct startup, USB, Bluetooth".
            if row.sub_item_table_func and row.text == "Direct startup, USB, Bluetooth" then
                for _i, sub in ipairs(row.sub_item_table_func()) do if sub.text == key then return sub end end
            end
        end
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
    executable(DeviceHome.stock, [[echo stock]])
    check("KOReader missing: still not armed", not DeviceHome.set(true) and not read(f))
    executable(launch, [[echo "$CROSSPLAY_BOOT:$1"; exit 17]])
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
        os.remove(DeviceHome.handoff) -- every boot here is a new start: /tmp is empty
        local pipe = assert(io.popen("'" .. f .. "' 'two words'"))
        -- All of it: the v2 shortcut runs the desktop after KOReader, and a closed pipe would make it fail to write.
        local out = pipe:read("*a"); pipe:close(); return out:match("^[^\n]*")
    end
    row.callback()
    local confirm = top()
    check("USB warning before enable", confirm.text:find("USB", 1, true) and not read(f))
    shot("trial"); press(confirm, 1)
    check("cancel leaves stock untouched", not read(f))
    row.callback(); press(top(), 2)
    check("trial armed, menu checked", row.checked_func() and DeviceHome.enabled())
    check("script is executable", (lfs.attributes(f, "permissions") or ""):match("^..x"))
    check("script forwards arguments and marks KOReader launch", boot() == "1:two words")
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
    check("launcher lost after install: runs stock, stays disarmed", boot() == "stock" and not read(f))
    assert(os.rename(launch .. ".missing", launch))
    assert(DeviceHome.set(true)); row.callback(); press(top(), 2)
    check("restore from the menu leaves no active hook", not read(f) and not row.checked_func())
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
