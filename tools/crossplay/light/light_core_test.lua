-- Front-light probe tests with a fake inkview, power device and sysfs (plain LuaJIT, KOReader's lfs).
--   tools/crossplay/light/run_test.sh
local failed, total = 0, 0
local function check(name, ok) total = total + 1; if not ok then failed = failed + 1; print("FAIL " .. name) end end
local log = {}
package.loaded["logger"] = {
    info = function(...) log[#log + 1] = table.concat({ ... }, " ") end,
    warn = function(...) log[#log + 1] = "WARN " .. table.concat({ ... }, " ") end,
    dbg = function() end,
}
local function grep(pat) local n = 0; for _, l in ipairs(log) do if l:find(pat, 1, true) then n = n + 1 end end return n end

-- Fake firmware. honour=false behaves like the Verta report: on/off works, the level never moves.
local fw = { level = 12, on = 1, warmth = 40, honour = false }
package.loaded["ffi/inkview"] = {
    GetFrontlightState = function() return fw.level end,
    GetFrontlightEnabled = function() return fw.on end,
    GetFrontlightColor = function() return fw.warmth end,
    SetFrontlightState = function(v) if fw.honour then fw.level = v end end,
    SetFrontlightEnabled = function(v) fw.on = v end,
    SetFrontlightColor = function(v) if fw.honour then fw.warmth = v end end,
}
local Light = require("crossplay_light")

local powerd = { fl_intensity = 12 }
function powerd:setIntensityHW(v) local iv = require("ffi/inkview"); iv.SetFrontlightEnabled(v == 0 and 0 or 1); if v > 0 then iv.SetFrontlightState(v) end end
function powerd:setWarmthHW(v) require("ffi/inkview").SetFrontlightColor(v) end
function powerd:setIntensity(v) self.fl_intensity = v; self:setIntensityHW(v) end
function powerd:setWarmth(v) self:setWarmthHW(v) end
local Device = {
    isPocketBook = function() return true end, hasFrontlight = function() return true end,
    hasNaturalLight = function() return true end, getPowerDevice = function() return powerd end,
}
local Kobo = { isPocketBook = function() return false end, hasFrontlight = function() return true end }
check("not installed on other devices", Light.install(Kobo) == false)
check("installed on PocketBook", Light.install(Device) == true)
check("installed once", Light.install(Device) == false)

-- Fake sysfs for the inventory.
local tmp = os.getenv("TMPDIR") or "/tmp"
local root = tmp .. "/crossplay-light-test"
os.execute("rm -rf " .. root .. " && mkdir -p " .. root .. "/backlight/backlight_cool " .. root .. "/leds/mmc0")
local function put(p, v) local f = io.open(p, "w"); f:write(v .. "\n"); f:close() end
put(root .. "/backlight/backlight_cool/brightness", "37"); put(root .. "/backlight/backlight_cool/max_brightness", "100")
local nodes = Light.sysfs({ root .. "/backlight", root .. "/leds", root .. "/missing" })
local joined = table.concat(nodes, "\n")
check("backlight node listed with value and max", joined:find("backlight_cool brightness=37(rw) actual=- max=100", 1, true) ~= nil)
check("unrelated led skipped", joined:find("mmc0", 1, true) == nil)
check("missing class reported", joined:find("missing unreadable", 1, true) ~= nil)
local cfg = root .. "/global.cfg"
put(cfg, "language=en\nfrontlight_level=30\nsmartlight_enable=1\nfont=x")
local cl = table.concat(Light.configLines(cfg), "\n")
check("light keys from global.cfg", cl:find("frontlight_level=30", 1, true) and cl:find("smartlight_enable=1", 1, true) and not cl:find("language", 1, true))

-- A slider change through the wrapper logs before and after.
powerd:setIntensityHW(40)
check("change logged with before and after", grep("set level 40: level=12 on=1 warmth=40 -> level=12 on=1 warmth=40") == 1)
check("inventory logged once on first change", grep("CrossPlay LIGHT node") >= 1)
for i = 1, 60 do powerd:setIntensityHW(i) end
check("at most MAX_LINES change lines", grep("CrossPlay LIGHT set level") <= Light.MAX_LINES)

-- The test sequence, with an immediate scheduler.
local verdict
local function now(_, fn) fn() end
local shown
Light.test(Device, now, function(v, t) verdict, shown = v, t end)
check("ignored level reported as same level", verdict == "the firmware reports the same level every time")
check("the reader is told to turn PocketBook's automatic light off", type(shown) == "string" and shown:find("automatic switch off", 1, true) ~= nil)
check("raw call step logged", grep("after raw SetFrontlightState(30): level=12") == 1)
check("warmth steps logged", grep("test after warmth 0") == 1 and grep("test after warmth 100") == 1)

fw.honour = true; fw.level = 12; log = {}
Light.test(Device, now, function(v, t) verdict, shown = v, t end)
check("honoured level reported as changing", verdict == "the firmware reports the level changing")
check("and no automatic-light advice then", type(shown) == "string" and not shown:find("automatic", 1, true))
check("level 80 seen", grep("after level 80: level=80") == 1)
check("restored to the starting level", fw.level == 12)
check("restored warmth", fw.warmth == 40)
os.execute("rm -rf " .. root)
print(string.format("%d checks, %d failed", total, failed))
os.exit(failed == 0 and 0 or 1)
