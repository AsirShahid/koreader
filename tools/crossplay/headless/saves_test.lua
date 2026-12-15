-- The reading place is written once a minute instead of once every 15 (crossplay_saves.lua), once, on the
-- Verta, and only while he never set it: a crash then costs a page or two rather than ten (Asir, Dec 14:
-- "Holding page up and down caused the book to crash? After that I opened the book and it was like 10 pages
-- back").
--   tools/crossplay/headless/run.sh tools/crossplay/headless/saves_test.lua SHOTS 60
local UIManager = require("ui/uimanager")
local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-58s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end

UIManager:scheduleIn(1.5, function()
    local Saves = require("crossplay_saves")
    local Device = { model = "PB635" } -- a stand-in Verta
    check("the Verta applies", Saves.applies(Device) == true)
    -- A settings object of its own, so the reader's own settings are not touched.
    local function fresh(t)
        local d = t or {}
        return {
            readSetting = function(_, k) return d[k] end,
            saveSetting = function(_, k, v) d[k] = v end,
            flush = function() end,
            data = d,
        }
    end

    check("it is the interval KOReader reads", Saves.KEY == "auto_save_settings_interval_minutes")
    check("3 minutes, and KOReader's default is 15", Saves.MINUTES == 3 and Saves.KOREADER_DEFAULT_MINUTES == 15)
    check("another reader does not", Saves.applies({ model = "KindlePW5" }) == false and Saves.applies(nil) == false)

    -- The Verta, the key never set: 3 minutes.
    local s = fresh()
    check("never set: 3 minutes", Saves.install(Device, s) == true and s.data[Saves.KEY] == 3, tostring(s.data[Saves.KEY]))
    check("... the revision is recorded", s.data.crossplay_save_interval_rev == Saves.REV)
    check("... and not again", Saves.install(Device, s) == false and s.data[Saves.KEY] == 3)

    -- KOReader's own default already written (15): 3 minutes.
    s = fresh({ auto_save_settings_interval_minutes = 15 })
    check("KOReader's default 15: 3 minutes", Saves.install(Device, s) == true and s.data[Saves.KEY] == 3,
        tostring(s.data[Saves.KEY]))

    -- Rev 1 (1 minute) upgrades cleanly to 3 minutes.
    s = fresh({ auto_save_settings_interval_minutes = 1, crossplay_save_interval_rev = 1 })
    check("rev 1 (1 min): upgrades to 3 minutes", Saves.install(Device, s) == true and s.data[Saves.KEY] == 3,
        tostring(s.data[Saves.KEY]))

    -- A value he chose: left alone, but the revision is recorded so it is not looked at again.
    s = fresh({ auto_save_settings_interval_minutes = 5 })
    check("a chosen 5 minutes is left alone", Saves.install(Device, s) == false and s.data[Saves.KEY] == 5,
        tostring(s.data[Saves.KEY]))
    check("... and recorded", s.data.crossplay_save_interval_rev == Saves.REV)

    -- A stand-in that is not the Verta.
    s = fresh()
    check("another reader is left alone", Saves.install({ model = "KindlePW5" }, s) == false and s.data[Saves.KEY] == nil)

    io.stderr:write(failed == 0 and "SAVES PASS\n" or ("SAVES FAIL " .. failed .. "\n"))
    UIManager:quit()
end)
