-- The download box on the Libra Colour (Asir, Dec 30: "The progress bar when updating/downloading stuff doesn't work
-- properly in my libra"). KOReader's "fast" refresh is the panel's DU mode there: it can only drive a pixel to black or
-- to white, and one that should be gray stays as it was. The box was updated with it every second, and its bar is gray.
-- This keeps a copy of what such a panel shows (every refresh the box asks for, applied by that rule) and compares it
-- with what was drawn. Also: the shelf apps that use "fast" (timers, cursors), and the Verta, which keeps it.
--   KO_SCREEN_W=1264 KO_SCREEN_H=1680 tools/crossplay/headless/run.sh tools/crossplay/headless/meter_panel_test.lua SHOTS
local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local UIManager = require("ui/uimanager")
local Screen = Device.screen
local shots = os.getenv("KO_SHOTS")
local failed, checks = 0, 0
local function check(name, ok, extra)
    checks = checks + 1
    io.stderr:write(string.format("CHECK %-70s %s %s\n", name, ok and "PASS" or "FAIL", extra ~= nil and tostring(extra) or ""))
    if not ok then failed = failed + 1 end
end

local InfoMessage = require("ui/widget/infomessage")
for i = #UIManager._window_stack, 1, -1 do
    local w = UIManager._window_stack[i].widget
    if getmetatable(w) == InfoMessage then UIManager:close(w) end
end
UIManager:forceRePaint()

-- The panel ----------------------------------------------------------------------------------------------------
local W, HT = Screen:getWidth(), Screen:getHeight()
local panel = Blitbuffer.new(W, HT, Blitbuffer.TYPE_BB8)
local function level(bb, x, y) return bb:getPixel(x, y):getColor8().a end
local modes, inside = {}, false -- the emulator passes one kind of refresh on to the next: only the one asked for counts
local function clip(x, y, w, h)
    x, y = math.max(0, math.floor(x or 0)), math.max(0, math.floor(y or 0))
    return x, y, math.min(W, math.ceil(x + (w or W))) - x, math.min(HT, math.ceil(y + (h or HT))) - y
end
for _i, mode in ipairs({ "Full", "Partial", "FlashPartial", "UI", "FlashUI", "Fast", "A2" }) do
    local name = "refresh" .. mode .. "Imp"
    local real = Screen[name]
    if real then
        Screen[name] = function(self, x, y, w, h, d)
            if inside then return real(self, x, y, w, h, d) end
            modes[#modes + 1] = mode
            local px, py, pw, ph = clip(x, y, w, h)
            if mode == "Fast" or mode == "A2" then
                for j = py, py + ph - 1 do
                    for i = px, px + pw - 1 do
                        local v = level(Screen.bb, i, j)
                        if v >= 0xF0 then panel:setPixel(i, j, Blitbuffer.COLOR_WHITE)
                        elseif v <= 0x0F then panel:setPixel(i, j, Blitbuffer.COLOR_BLACK) end
                    end
                end
            else
                panel:blitFrom(Screen.bb, px, py, px, py, pw, ph)
            end
            inside = true
            real(self, x, y, w, h, d)
            inside = false
        end
    end
end
UIManager:setDirty("all", "full")
UIManager:forceRePaint()

--- How many pixels of a region the panel shows clearly wrong.
local function wrong(r)
    local n = 0
    for y = r.y, r.y + r.h - 1 do
        for x = r.x, r.x + r.w - 1 do
            if math.abs(level(panel, x, y) - level(Screen.bb, x, y)) > 40 then n = n + 1 end
        end
    end
    return n
end
--- How far the bar reaches on the panel, as a share of its length: the last column that is not white, on its middle row.
local function barSeen(dialog)
    local bar
    local ProgressWidget = require("ui/widget/progresswidget")
    local function find(w)
        if type(w) ~= "table" then return end
        if getmetatable(w) == ProgressWidget then bar = w return end
        for _i, c in ipairs(w) do find(c) end
    end
    find(dialog.frame)
    local d = bar.dimen
    local y, last = math.floor(d.y + d.h / 2), 0
    for x = d.x + 4, d.x + d.w - 5 do
        if level(panel, x, y) < 0xE0 then last = x - d.x end
    end
    return last / d.w, bar
end
local function save(name, r)
    local cut = Blitbuffer.new(r.w + 40, r.h + 40, Blitbuffer.TYPE_BB8)
    cut:fill(Blitbuffer.COLOR_WHITE)
    cut:blitFrom(panel, 20, 20, r.x, r.y, r.w, r.h)
    cut:writePNG(shots .. "/" .. name .. ".png")
    cut:free()
end

-- The box, as a sync of several books drives it ----------------------------------------------------------------
local MeterUI = require("crossplay_meterui")
local function view(bytes, total, ms)
    return { bytes = bytes, total = total, phase = bytes > 0 and "receiving" or "starting", elapsed_ms = ms, quiet_ms = 0,
        reconnects = 0, rate = bytes > 0 and 1.8e6 or nil }
end
local function drive(tag)
    modes = {}
    local dialog = MeterUI.dialog{ title = "Sync Books", detail = "Updating 1 of 3: Giant cell arteritis\n26.9 MB left in all",
        buttons = { { id = "skip", text = "Skip" }, { id = "stop", text = "Stop" } } }
    UIManager:show(dialog)
    dialog.shown = true
    dialog.view = view(0, 12.8e6, 800)
    dialog:show()
    UIManager:forceRePaint()
    local worst, off = 0, 0
    local function tick(bytes, total, ms, name)
        dialog.view = view(bytes, total, ms)
        dialog:refresh()
        UIManager:forceRePaint()
        local r = dialog:boxRegion()
        worst = math.max(worst, wrong(r))
        if bytes > 0 then off = math.max(off, math.abs(barSeen(dialog) - bytes / total)) end
        if name then save(tag .. "-" .. name, r) end
    end
    tick(1.9e6, 12.8e6, 1800)
    tick(4.4e6, 12.8e6, 2800)
    tick(8.1e6, 12.8e6, 3800, "63-percent")
    tick(12.1e6, 12.8e6, 4800)
    dialog.detail = "Updating 2 of 3: Kawasaki disease\n14.1 MB left in all"
    tick(0, 14.0e6, 100)
    tick(3.9e6, 14.0e6, 1800, "next-book")
    local asked = table.concat(modes, " ")
    UIManager:close(dialog)
    UIManager:forceRePaint()
    return worst, off, asked
end

local model = Device.model
Device.model = "Kobo_monza"
local worst, off, asked = drive("libra")
check("Libra: the bar on the panel is as long as it should be", off < 0.03, string.format("off by up to %.0f%% of its length", off * 100))
check("Libra: the panel shows what was drawn, numbers too", worst == 0, worst .. " pixels wrong")
check("Libra: no two-tone refresh, and none that flashes", not asked:find("Fast", 1, true) and not asked:find("Full", 1, true)
    and not asked:find("Partial", 1, true) and not asked:find("Flash", 1, true), asked)
Device.model = "PB635"
local _w, _o, verta = drive("verta")
check("the Verta keeps the quick refresh", verta:find("Fast Fast", 1, true) ~= nil, verta)

-- The shelf apps ------------------------------------------------------------------------------------------------
local GameScreen = require("shelf/lib/screen")
for _i, m in ipairs({ { "Kobo_monza", "ui" }, { "PB635", "fast" }, { model, "fast" } }) do
    Device.model = m[1]
    local s = setmetatable({}, { __index = GameScreen })
    check(tostring(m[1]) .. ": an app's quick refresh is \"" .. m[2] .. "\"", s:refreshMode("fast") == m[2])
    check(tostring(m[1]) .. ": its other refreshes are what they were", s:refreshMode("ui") == "ui" and s:refreshMode("full") == "full"
        and s:refreshMode("partial") == "partial")
end
Device.model = model

io.stderr:write(failed == 0 and "METER PANEL PASS\n" or string.format("METER PANEL FAIL %d of %d\n", failed, checks))
UIManager:quit()
