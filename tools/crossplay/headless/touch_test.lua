-- The Verta's long-press interval is raised once so a steady tap is not a hold (crossplay_touch.lua), headless:
--   tools/crossplay/headless/run.sh tools/crossplay/headless/touch_test.lua SHOTS 60
local UIManager = require("ui/uimanager")
local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-62s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end

UIManager:scheduleIn(1.5, function()
    local Touch = require("crossplay_touch")
    local GD = require("device/gesturedetector")
    local function ms_of(v)
        if type(v) == "number" then return v end
        if v and v.tonumber then return v:tonumber() end
        return v
    end

    check("the Verta is the reader it applies to", Touch.applies({ model = "PB635" }) == true)
    check("another reader is left alone", Touch.applies({ model = "KindlePW5" }) == false)

    -- Unset, as the Verta ships: 900 ms is written, and the live detector reads it.
    G_reader_settings:delSetting("ges_hold_interval_ms")
    check("unset is raised", Touch.install({ model = "PB635" }) == true)
    check("... the setting says 900", G_reader_settings:readSetting("ges_hold_interval_ms") == 900,
        tostring(G_reader_settings:readSetting("ges_hold_interval_ms")))
    check("... the running detector says 900 ms", ms_of(GD.ges_hold_interval) == 900000, tostring(ms_of(GD.ges_hold_interval)))

    -- A later choice wins: install again and on another start, the value stands.
    G_reader_settings:saveSetting("ges_hold_interval_ms", 1200)
    check("a chosen 1200 is kept", Touch.install({ model = "PB635" }) == false)
    check("... and is not overwritten", G_reader_settings:readSetting("ges_hold_interval_ms") == 1200,
        tostring(G_reader_settings:readSetting("ges_hold_interval_ms")))
    GD.ges_hold_interval = require("ui/time").ms(1200)
    check("... the running detector keeps 1200 ms", ms_of(GD.ges_hold_interval) == 1200000, tostring(ms_of(GD.ges_hold_interval)))

    -- Another model never writes it.
    G_reader_settings:delSetting("ges_hold_interval_ms")
    check("a Kindle writes nothing", Touch.install({ model = "KindlePW5" }) == false)
    check("... the setting stays unset", G_reader_settings:readSetting("ges_hold_interval_ms") == nil)

    if failed == 0 then
        io.stderr:write("TOUCH PASS\n")
    else
        io.stderr:write("TOUCH FAIL " .. failed .. "\n")
    end
    UIManager:quit()
end)
