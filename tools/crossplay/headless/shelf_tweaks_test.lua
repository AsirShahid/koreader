-- Bookshelf's start menu animation and "Closing book..." box are turned off once on the Verta
-- (crossplay_shelf_tweaks.lua), each only while never set, headless,
-- with Bookshelf itself loaded (its settings store is what has to change):
--   KO_EXTRA_PLUGINS=~/.cache/crossplay-headless/thirdparty/bookshelf.koplugin \
--     tools/crossplay/headless/run.sh tools/crossplay/headless/shelf_tweaks_test.lua SHOTS 60
local UIManager = require("ui/uimanager")
local LuaSettings = require("luasettings")
local DataStorage = require("datastorage")
local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-62s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end

UIManager:scheduleIn(1.5, function()
    local ShelfTweaks = require("crossplay_shelf_tweaks")
    local Store = ShelfTweaks.store()
    check("Bookshelf's settings store is reachable", Store ~= nil)
    if not Store then
        io.stderr:write("SHELF TWEAKS FAIL no Bookshelf (set KO_EXTRA_PLUGINS)\n")
        return UIManager:quit()
    end
    local path = DataStorage:getSettingsDir() .. "/bookshelf/settings.lua"
    local function onDisk(key) return LuaSettings:open(path):readSetting(key) end
    local function reset(rev)
        Store.save("start_menu_animation", nil)
        Store.save("show_close_msg", nil)
        G_reader_settings:saveSetting("crossplay_shelf_tweaks_rev", rev)
    end

    -- Not on this reader, nothing happens.
    reset(0)
    check("other devices are left alone", ShelfTweaks.install({ model = "KindlePW5" }) == false)
    check("... and the animation is untouched", Store.read("start_menu_animation") == nil)
    check("... and the closing box is untouched", Store.read("show_close_msg") == nil)

    -- The Verta as 0.3.22 left it: revision 1 recorded, the key nowhere (Bookshelf wrote it away).
    reset(1)
    Store.save("chip_font_scale", 120)
    check("a Verta on revision 1 gets it again", ShelfTweaks.install({ model = "PB635" }) == true)
    check("Bookshelf's running value is off", Store.read("start_menu_animation") == "off", tostring(Store.read("start_menu_animation")))
    local PageWipe = require("lib/bookshelf_page_wipe")
    check("Bookshelf's start menu wipe is off", PageWipe.speedOf("start_menu_animation") == "off", tostring(PageWipe.speedOf("start_menu_animation")))
    check("the file says off", onDisk("start_menu_animation") == "off", tostring(onDisk("start_menu_animation")))
    -- What broke revision 1: Bookshelf's next save writes its whole table back.
    Store.save("chip_font_scale", 121)
    check("still off on disk after Bookshelf saves again", onDisk("start_menu_animation") == "off", tostring(onDisk("start_menu_animation")))
    check("Bookshelf's other settings are untouched", onDisk("chip_font_scale") == 121, tostring(onDisk("chip_font_scale")))
    check("the Closing book box is off too", Store.read("show_close_msg") == false and onDisk("show_close_msg") == false,
        tostring(onDisk("show_close_msg")))
    check("written once", ShelfTweaks.install({ model = "PB635" }) == false)
    check("still off after the second call", Store.read("start_menu_animation") == "off")

    -- He chose a speed himself: it is never overwritten.
    reset(0)
    Store.save("start_menu_animation", "slow")
    ShelfTweaks.install({ model = "PB635" })
    check("a chosen speed is not replaced", Store.read("start_menu_animation") == "slow", tostring(Store.read("start_menu_animation")))

    -- The Verta as 0.3.26 left it: revision 2, animation off, the box never set. Only the box changes.
    reset(2)
    Store.save("start_menu_animation", "off")
    check("a Verta on revision 2 gets the box off", ShelfTweaks.install({ model = "PB635" }) == true)
    check("... box off, animation as it was", Store.read("show_close_msg") == false and Store.read("start_menu_animation") == "off")

    -- He turned the box back on in Bookshelf's settings: kept.
    reset(0)
    Store.save("show_close_msg", true)
    ShelfTweaks.install({ model = "PB635" })
    check("a box turned back on stays on", Store.read("show_close_msg") == true, tostring(Store.read("show_close_msg")))
    check("Bookshelf reads it as on", require("lib/bookshelf_settings_store").nilOrTrue("show_close_msg") == true)

    -- Revision 5 (Dec 20): the swipe up for full screen shelves. Revision 4 wrote "full_screen_up", which Bookshelf
    -- reads nowhere, so on the Verta the swipe stayed on.
    local Gestures = require("lib/bookshelf_gestures")
    reset(4)
    Store.save("full_screen_up", false) -- as revision 4 left the Verta
    Store.save("gesture_full_screen_up", nil)
    Store.save("home_expanded", false)
    check("Bookshelf stores that gesture under the key CrossPlay writes", Gestures.key("full_screen_up") == "gesture_full_screen_up",
        tostring(Gestures.key("full_screen_up")))
    check("as revision 4 left it, Bookshelf has the swipe on", Gestures.on("full_screen_up") == true)
    check("a Verta on revision 4 gets it again", ShelfTweaks.install({ model = "PB635" }) == true)
    check("Bookshelf has the swipe up for full screen shelves off", Gestures.on("full_screen_up") == false,
        tostring(Store.read("gesture_full_screen_up")))
    check("... on disk too", onDisk("gesture_full_screen_up") == false, tostring(onDisk("gesture_full_screen_up")))
    check("... and its other gestures are on", Gestures.on("refresh") == true and Gestures.on("density") == true
        and Gestures.on("top_panel_rows") == true and Gestures.on("full_screen_down") == true)
    check("written once", ShelfTweaks.install({ model = "PB635" }) == false)
    -- He ticked it again in Bookshelf's gesture list (that stores "on" as nothing): it stays on.
    Gestures.set("full_screen_up", true)
    check("ticked again in Bookshelf's list: on, and not switched off again", ShelfTweaks.install({ model = "PB635" }) == false
        and Gestures.on("full_screen_up") == true)
    Store.save("gesture_full_screen_up", nil)
    Store.save("full_screen_up", nil)
    Store.save("home_expanded", nil)

    -- No Bookshelf: nothing written, and the revision stays open for a later start.
    reset(0)
    check("no Bookshelf: nothing written", ShelfTweaks.install({ model = "PB635" }, false) == false)
    check("no Bookshelf: revision left open", (G_reader_settings:readSetting("crossplay_shelf_tweaks_rev") or 0) == 0)
    reset(0)

    io.stderr:write(failed == 0 and "SHELF TWEAKS PASS\n" or ("SHELF TWEAKS FAIL " .. failed .. "\n"))
    UIManager:quit()
end)