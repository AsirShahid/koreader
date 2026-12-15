--[[--
The CrossPlay download meter for shelf items (crossplay.koplugin's crossplay_meter and
crossplay_meterui), with plain calls in its place when that plugin is not loaded.

  NetMeter.offload(fn, opts)       a request written as `body, err = get(url)`: behind the meter in a
                                   subprocess when run from GameScreen:think, in place otherwise; logged
                                   either way. opts: tag, url, title, detail, total, quiet, in_place.
  NetMeter.track(tag, url, fn, o)  logged only, in place (stepwise downloads that draw their own progress).
  NetMeter.wrap(fn)                what GameScreen:think runs its work in.
  NetMeter.speed(state, bytes)     ", 310 KB/s" for screens that show their own progress ("" at first).
]]

local ok_ui, MeterUI = pcall(require, "crossplay_meterui")
local ok_core, Meter = pcall(require, "crossplay_meter")

local NetMeter = {}

if ok_ui and ok_core and type(MeterUI) == "table" and type(Meter) == "table" then
    NetMeter.available = true
    NetMeter.offload = MeterUI.offload
    NetMeter.wrap = MeterUI.wrap
    NetMeter.track = Meter.track
    function NetMeter.speed(state, bytes)
        state.meter_window = state.meter_window or Meter.window()
        local now = Meter.clock()
        state.meter_window:note(now, bytes or 0)
        local rate = state.meter_window:rate(now)
        return rate and (", " .. Meter.formatRate(rate)) or ""
    end
else
    NetMeter.available = false
    function NetMeter.offload(fn) return fn() end
    function NetMeter.wrap(fn) fn() end
    function NetMeter.track(_tag, _url, fn) return fn() end
    function NetMeter.speed() return "" end
end

function NetMeter.runOnline(callback, what)
    local ok_nw, NW = pcall(require, "crossplay_nativewifi")
    if ok_nw and type(NW) == "table" and type(NW.runManual) == "function" then
        return NW.runManual(callback, what or "shelf download")
    end
    return require("ui/network/manager"):runWhenOnline(callback)
end

return NetMeter
