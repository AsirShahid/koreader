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
    -- A kept direct start that never got to "ready" (the Verta, Dec 20: KOReader froze one second into a start).
    -- The shortcut stays parked, the next boot is PocketBook's, and KOReader is opened there as an app: it says so
    -- and asks, instead of leaving the reader on PocketBook's desktop with no reason.
    check("armed and kept: nothing to ask", DeviceHome.failedStart() == false and DeviceHome.afterFailedStart() == false)
    boot()
    check("a kept start that never got ready: the next boot is PocketBook's", not read(f) and not row.checked_func())
    check("... which the next app start can tell", DeviceHome.failedStart() == true)
    DeviceHome.onReady(false)
    check("... and still does not put back by itself", not read(f))
    local env = DeviceHome.getenv
    DeviceHome.getenv = function(name) if name == "CROSSPLAY_BOOT" then return "1" end return env(name) end
    check("a start from the shortcut is not asked (it is handled by onReady)", DeviceHome.failedStart() == false)
    DeviceHome.getenv = env
    local before = top()
    DeviceHome.startup()
    check("startup only schedules the question (nothing on screen yet)", top() == before)
    os.remove(base .. "/system/bin/koreader.app.bak") -- startup's backup of the launcher: the "launcher lost" case below is without one
    check("asked", DeviceHome.afterFailedStart() == true and top() ~= before and top().text:find("did not finish", 1, true) ~= nil
        and top().text:find("wallpapers", 1, true) ~= nil, tostring(top().text))
    -- The box came up by itself: only one of its two buttons is an answer. A tap beside it or Back (a touch
    -- already on its way, or a pocket) must not be "Use PocketBook" for good.
    do
        local box = top()
        local Event, Geom, Key = require("ui/event"), require("ui/geometry"), require("device/key")
        check("the question holds input off while it comes up (a touch already on its way does not reach a button)",
            box.dismissable == false and box.flush_events_on_show == true and Device.input._abs_ev_handler ~= nil)
        UIManager:forceRePaint() -- on screen, its buttons where they are drawn
        UIManager:sendEvent(Event:new("Gesture", { ges = "tap", pos = Geom:new{ x = 4, y = 4, w = 0, h = 0 }, time = 0 }))
        check("a tap beside the question leaves it there and decides nothing",
            top() == box and G_reader_settings:readSetting("crossplay_boot_mode") == "keep" and DeviceHome.failedStart() == true,
            tostring(G_reader_settings:readSetting("crossplay_boot_mode")))
        UIManager:sendEvent(Event:new("KeyPress", Key:new("Back", {})))
        check("Back leaves it there too", top() == box and G_reader_settings:readSetting("crossplay_boot_mode") == "keep")
        Device.input:inhibitInputUntil(false) -- the box holds input off for a moment when it comes up; not here
        -- Home (Button shortcuts closes the window in front with it) and the Close the firmware's shutdown sends
        -- to every window put the question away without an answer: nothing written, asked again next time.
        UIManager:broadcastEvent(Event:new("Close"))
        check("a Close from outside puts the question away without choosing Use PocketBook",
            top() ~= box and G_reader_settings:readSetting("crossplay_boot_mode") == "keep" and DeviceHome.failedStart() == true,
            tostring(G_reader_settings:readSetting("crossplay_boot_mode")))
        check("... and the next start asks again", DeviceHome.afterFailedStart() == true and top() ~= box
            and tostring(top().text):find("did not finish", 1, true) ~= nil)
        UIManager:forceRePaint()
    end
    shot("failed-start"); press(top(), 1)
    check("Use PocketBook: nothing armed, the preference says off, not asked again",
        not read(f) and G_reader_settings:readSetting("crossplay_boot_mode") == "off" and DeviceHome.failedStart() == false
        and DeviceHome.afterFailedStart() == false)
    assert(DeviceHome.set(true)); boot(); DeviceHome.onReady(true); press(top(), 2)
    check("kept again from the menu", row.checked_func() and G_reader_settings:readSetting("crossplay_boot_mode") == "keep")
    boot()
    check("the same failure again", DeviceHome.failedStart() == true and not read(f))
    DeviceHome.afterFailedStart(); press(top(), 2)
    check("Start in KOReader: the shortcut is back for the next boot, still kept",
        read(f) == DeviceHome.body() and row.checked_func() and G_reader_settings:readSetting("crossplay_boot_mode") == "keep"
        and DeviceHome.failedStart() == false)
    check("... with a line saying a restart is needed", top() ~= nil and tostring(top().text):find("Restart the reader", 1, true) ~= nil, tostring(top() and top().text))
    UIManager:close(top())
    -- A trial that never got ready is the old case: one try, over, nothing asked.
    assert(DeviceHome.set(false)); assert(DeviceHome.set(true)); boot()
    check("a trial that never got ready is not asked about", G_reader_settings:readSetting("crossplay_boot_mode") == "trial"
        and DeviceHome.failedStart() == false and DeviceHome.afterFailedStart() == false)
    assert(DeviceHome.set(true)); boot(); DeviceHome.onReady(true); press(top(), 2)
    check("back to kept and armed for the rest of this test", row.checked_func() and read(f) == DeviceHome.body())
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
