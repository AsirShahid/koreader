-- Bookshelf's start menu animation is turned off once on the Verta (crossplay_shelf_tweaks.lua), headless.
-- Run: tools/crossplay/headless/run.sh tools/crossplay/headless/shelf_tweaks_test.lua SHOTS 60
local UIManager = require("ui/uimanager")
local DataStorage = require("datastorage")
local LuaSettings = require("luasettings")
local lfs = require("libs/libkoreader-lfs")
local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-62s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end

UIManager:scheduleIn(1.5, function()
    local ShelfTweaks = require("crossplay_shelf_tweaks")
    local path = ShelfTweaks.settingsPath()
    local dir = path:match("^(.*)/[^/]+$")
    lfs.mkdir(dir)
    local function writeSettings(t)
        local s = LuaSettings:open(path)
        for k, v in pairs(t) do s:saveSetting(k, v) end
        s:flush()
    end
    local function read(key)
        return LuaSettings:open(path):readSetting(key)
    end

    -- Not on this reader, nothing happens.
    writeSettings({ chip_font_scale = 120 })
    check("other devices are left alone", ShelfTweaks.install({ model = "KindlePW5" }) == false)

    -- No setting chosen yet: it is turned off, once.
    check("the Verta gets it", ShelfTweaks.install({ model = "PB635" }) == true)
    check("start menu animation off", read("start_menu_animation") == "off", tostring(read("start_menu_animation")))
    check("Bookshelf's other settings are untouched", read("chip_font_scale") == 120, tostring(read("chip_font_scale")))
    check("written once", ShelfTweaks.install({ model = "PB635" }) == false)
    check("still off after the second call", read("start_menu_animation") == "off")

    -- He chose a speed himself: it is never overwritten.
    os.remove(path)
    G_reader_settings:saveSetting("crossplay_shelf_tweaks_rev", 0)
    writeSettings({ start_menu_animation = "slow" })
    check("a chosen speed is not replaced", ShelfTweaks.install({ model = "PB635" }) == false)
    check("his choice is kept", read("start_menu_animation") == "slow", tostring(read("start_menu_animation")))

    -- No Bookshelf settings file at all: nothing to edit, and the revision stays open for a later start.
    os.remove(path)
    G_reader_settings:saveSetting("crossplay_shelf_tweaks_rev", 0)
    check("no settings file: nothing written", ShelfTweaks.install({ model = "PB635" }) == false)

    io.stderr:write(failed == 0 and "SHELF TWEAKS PASS\n" or ("SHELF TWEAKS FAIL " .. failed .. "\n"))
    UIManager:quit()
end)
