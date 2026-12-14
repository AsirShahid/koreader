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

-- Changes are logged per burst; the test drives the "burst ended" timer by hand.
local pending
Light.schedule = function(_, fn) pending = fn end
local function settle() if pending then local f = pending; pending = nil; f() end end

-- A single slider change through the wrapper logs before and after (the old one-line form).
powerd:setIntensityHW(40)
check("nothing written until the burst ends", grep("CrossPlay LIGHT set") == 0)
settle()
check("change logged with before and after", grep("set level 40: level=12 on=1 warmth=40 -> level=12 on=1 warmth=40 (firmware kept its value on 1 of 1)") == 1)
check("inventory logged once on first change", grep("CrossPlay LIGHT node") >= 1)

-- A long brightness swipe (60 steps), then a warmth swipe: one line each, and the warmth one is not lost.
log = {}
fw.honour = true
for i = 1, 60 do powerd:setIntensityHW(i) end
for w = 50, 70, 10 do powerd:setWarmthHW(w) end
settle()
check("brightness swipe = one line", grep("CrossPlay LIGHT set level") == 1)
check("with its range and step count", grep("set level 1 -> 60 in 60 steps: level=12 on=1 warmth=40 -> level=60 on=1 warmth=40") == 1)
check("firmware followed: no kept-value note", grep("kept its value") == 0)
check("warmth swipe after it still logged", grep("set warmth 50 -> 70 in 3 steps: level=60 on=1 warmth=40 -> level=60 on=1 warmth=70") == 1)

-- Firmware ignoring the level (the stuck-light case) is still visible in the one line.
log = {}
fw.honour = false
for i = 20, 25 do powerd:setIntensityHW(i) end
settle()
check("ignored steps counted", grep("set level 20 -> 25 in 6 steps") == 1 and grep("(firmware kept its value on 6 of 6)") == 1)
check("switching off (level 0) is not counted as ignored", (function()
    log = {}; powerd:setIntensityHW(0); settle(); return grep("kept its value") == 0 end)())

-- Cap: at most MAX_LINES lines per start, however many bursts.
for i = 1, 60 do powerd:setIntensityHW(i); settle() end
check("at most MAX_LINES change lines", grep("CrossPlay LIGHT set") <= Light.MAX_LINES)
fw.honour = false; fw.level = 12; fw.warmth = 40; fw.on = 1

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
-- 0.4: the firmware holding the level is told once per start, when the burst has ended (never mid-drag).
local told = {}
Light.onHeld = function(kind, info) told[#told + 1] = { kind = kind, info = info } end
local function fresh() Light.held = { level = 0, warmth = 0 }; Light.held_told = {}; told = {}; log = {} end
fresh(); fw.honour = false; fw.level = 12; fw.on = 1
powerd:setIntensityHW(30); powerd:setIntensityHW(31)
check("held: two kept changes are not enough", #told == 0)
powerd:setIntensityHW(32)
check("held: never told mid-burst", #told == 0)
settle()
check("held: told when the burst ends, with the level it kept", #told == 1 and told[1].kind == "level" and told[1].info.at == 12
    and told[1].info.steps == 3)
check("held: and logged", grep("CrossPlay LIGHT held: the firmware kept the level at 12 through 3 changes in a row") == 1)
powerd:setIntensityHW(33); settle(); powerd:setIntensityHW(34); settle(); powerd:setIntensityHW(35); settle()
check("held: once per start", #told == 1)
fresh()
powerd:setIntensityHW(30); settle(); powerd:setIntensityHW(31); settle()
fw.honour = true; powerd:setIntensityHW(40); settle(); fw.honour = false
powerd:setIntensityHW(41); settle(); powerd:setIntensityHW(42); settle()
check("held: a change that took starts the count again", #told == 0)
powerd:setIntensityHW(43); settle()
check("held: ... and three kept presses in a row after it tell", #told == 1)
fresh()
for _i = 1, 4 do powerd:setIntensityHW(0); settle() end
check("held: switching off is not a kept change", #told == 0)
fresh()
powerd:setWarmthHW(10); powerd:setWarmthHW(20); powerd:setWarmthHW(30); settle()
check("held: warmth held is told as warmth", #told == 1 and told[1].kind == "warmth" and told[1].info.at == fw.warmth)
-- hw_is_frontlight_auto (PocketBook's automatic brightness), where the firmware has it.
local fake_iv = package.loaded["ffi/inkview"]
Light.auto_fn = nil
check("auto: no such call in the firmware -> nil", Light.auto() == nil)
Light.auto_fn = nil; fake_iv.hw_is_frontlight_auto = function() return 1 end
check("auto: on", Light.auto() == 1)
fresh(); fw.level = 12
powerd:setIntensityHW(50); powerd:setIntensityHW(51); powerd:setIntensityHW(52); settle()
check("held: says the automatic light is on when the firmware says so", #told == 1 and told[1].info.auto == 1
    and grep("(automatic brightness: on)") == 1)
log = {}; Light.logInventory(true)
check("auto: in the inventory", grep("CrossPlay LIGHT automatic brightness (hw_is_frontlight_auto): on") == 1)
fake_iv.hw_is_frontlight_auto = nil; Light.auto_fn = nil; Light.onHeld = nil
os.execute("rm -rf " .. root)
print(string.format("%d checks, %d failed", total, failed))
os.exit(failed == 0 and 0 or 1)
