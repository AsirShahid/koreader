--[[
Where the time of a screen turn in a book goes (Asir, Dec 31: "time each step of a turn on the Libra and tell me where the
time goes"). While a held button turns a book, the calls a turn is made of are timed, and the log gets two lines:

  ButtonShortcuts TURN 2310 ms (cpu 2050): layout 1200, ... , other 12
  ButtonShortcuts TURN cpu: ...

Each figure is a step's own time, without the steps inside it, so they add up to the total. The total runs from the hold
to the moment the turned page has been handed to the screen; on a Kobo "panel" follows, the wait until it is drawn there.
Everything timed is put back as soon as that page is out, so nothing else pays for it.
]]
local time = require("ui/time")
local logger = require("logger")

local Timing = { SHOW_MS = 5 } -- steps shorter than this go into "small steps"

local run -- the turn being timed: { t0, c0, stack, own, saved, armed }

local function nowUs() return tonumber(time.to_us(time.monotonic())) end

local function readLine(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local s = f:read("*l")
    f:close()
    return s
end

--- "2 of 2 cores, performance, 2000 of 2000 MHz": what the processor was doing at this moment.
local function cpuState()
    local base = "/sys/devices/system/cpu/"
    local dir
    for _i, d in ipairs({ base .. "cpufreq/policy0/", base .. "cpu0/cpufreq/" }) do
        if readLine(d .. "scaling_governor") then dir = d break end
    end
    local function mhz(name)
        local v = dir and tonumber(readLine(dir .. name) or "")
        return v and string.format("%.0f", v / 1000) or "?"
    end
    return string.format("cores online %s of %s, %s, %s of %s MHz", readLine(base .. "online") or "?",
        readLine(base .. "possible") or "?", dir and readLine(dir .. "scaling_governor") or "?",
        mhz("scaling_cur_freq"), mhz("cpuinfo_max_freq"))
end

local cpu_part
local function cpuPart()
    if cpu_part then return cpu_part end
    cpu_part = "?"
    local f = io.open("/proc/cpuinfo", "r")
    if f then
        cpu_part = (f:read("*a") or ""):match("CPU part%s*:%s*(%S+)") or "?"
        f:close()
    end
    return cpu_part
end

local function enter(label)
    local s = run.stack
    s[#s + 1] = { label = label, at = nowUs(), inner = 0 }
    return #s
end

--- Ends the step at `depth`; anything above it was left by an error and counts as part of it.
local function leave(r, depth)
    local s = r.stack
    local step = s[depth]
    if not step then return end
    for i = #s, depth, -1 do s[i] = nil end
    local took = nowUs() - step.at
    r.own[step.label] = (r.own[step.label] or 0) + took - step.inner
    if s[depth - 1] then s[depth - 1].inner = s[depth - 1].inner + took end
end

--- Times obj[key] under `label` (a string, or a function of the call's arguments) until the turn is over.
local function wrap(obj, key, label, after)
    local orig = type(obj) == "table" and obj[key]
    if type(orig) ~= "function" then return end
    local r = run
    local before = rawget(obj, key)
    local function timed(...)
        if run ~= r then return orig(...) end
        local depth = enter(type(label) == "function" and label(...) or label)
        local function done(...)
            leave(r, depth)
            if after then after() end
            return ...
        end
        return done(orig(...))
    end
    rawset(obj, key, timed)
    r.saved[#r.saved + 1] = { obj = obj, key = key, before = before, timed = timed }
end

local function restore()
    local r = run
    run = nil
    if not r then return end
    for i = #r.saved, 1, -1 do
        local s = r.saved[i]
        if rawget(s.obj, s.key) == s.timed then rawset(s.obj, s.key, s.before) end
    end
end

local function report()
    local r = run
    local total, cpu = nowUs() - r.t0, os.clock() - r.c0
    if cpu < 0 then cpu = cpu + 4294.967296 end -- a 32-bit clock() starts over after 71 minutes of CPU time
    restore()
    local sum, small, list = 0, 0, {}
    for label, us in pairs(r.own) do
        sum = sum + us
        if us >= Timing.SHOW_MS * 1000 then list[#list + 1] = { label, us } else small = small + us end
    end
    table.sort(list, function(a, b) return a[2] > b[2] end)
    local out = {}
    for _i, e in ipairs(list) do out[#out + 1] = string.format("%s %.0f", e[1], e[2] / 1000) end
    out[#out + 1] = string.format("small steps %.0f", small / 1000)
    out[#out + 1] = string.format("other %.0f", (total - sum) / 1000)
    local at_end = cpuState()
    local panel = ""
    local Device = require("device")
    if Device:isKobo() then
        local t = nowUs()
        pcall(function() Device.screen:refreshWaitForLast() end)
        panel = string.format("; panel %.0f more", (nowUs() - t) / 1000)
    end
    logger.info(string.format("ButtonShortcuts TURN %.0f ms (cpu %.0f)%s: %s", total / 1000, cpu * 1000, panel, table.concat(out, ", ")))
    logger.info(string.format("ButtonShortcuts TURN cpu part %s; start: %s; end: %s; %s", cpuPart(), r.cpu, at_end, r.book))
end

local function bookLine(ui)
    local ok, s = pcall(function()
        local doc = ui.document
        local c = doc.configurable or {}
        return string.format("%s pages, font %s, partial rendering %s, %s", tostring(doc:getPageCount()), tostring(c.font_size),
            tostring(ui.rolling ~= nil and doc:isPartialRerenderingEnabled()), tostring(doc.file):match("[^/]*$"))
    end)
    return ok and s or "book ?"
end

local function begin(core)
    restore()
    local ReaderUI = package.loaded["apps/reader/readerui"]
    local ui = ReaderUI and ReaderUI.instance
    if not (ui and ui.document) then return end
    local UIManager = require("ui/uimanager")
    local screen = require("device").screen
    local book, cpu = bookLine(ui), cpuState()
    run = { stack = {}, own = {}, saved = {}, book = book, cpu = cpu }
    wrap(core, "turnStarts", "note")
    for _i, m in ipairs({ { "setViewDimen", "set size" }, { "getCurrentPos", "layout" }, { "_readMetadata", "pages and contents" },
            { "cacheFlows", "flows" }, { "gotoXPointer", "find place" }, { "enableInternalHistory", "history" },
            { "getDocumentRenderingHash", "hash" }, { "getToc", "contents" }, { "buildAlternativeToc", "contents" },
            { "getPageMap", "page labels" }, { "drawCurrentView", "draw page" } }) do
        wrap(ui.document, m[1], m[2])
    end
    local function eventLabel(name)
        return function(_self, event) return name .. "." .. tostring(event and event.handler):gsub("^on", "") end
    end
    for i, child in ipairs(ui) do wrap(child, "handleEvent", eventLabel(tostring(child.name or i))) end
    for _i, entry in ipairs(UIManager._window_stack) do
        if entry.widget ~= ui then wrap(entry.widget, "handleEvent", eventLabel("window " .. tostring(entry.widget.name or "?"))) end
    end
    for _i, m in ipairs({ "refreshFullImp", "refreshPartialImp", "refreshUIImp", "refreshFlashUIImp", "refreshFlashPartialImp",
            "refreshNoMergeUIImp", "refreshNoMergePartialImp", "refreshFastImp", "refreshA2Imp" }) do
        wrap(screen, m, "hand to screen")
    end
    wrap(screen, "refreshWaitForLastImp", "wait for screen")
    wrap(UIManager, "_repaint", "draw rest", function()
        if run and run.armed and #run.stack == 0 then
            local ok, err = pcall(report)
            if not ok then
                restore()
                logger.warn("ButtonShortcuts TURN timing failed:", err)
            end
        end
    end)
    run.t0, run.c0 = nowUs(), os.clock()
end

--- Runs turn(...), timed when a book is open. The report follows the next repaint, which draws the turned page.
function Timing.time(core, turn, ...)
    local ok, err = pcall(begin, core)
    if not ok then
        restore()
        logger.warn("ButtonShortcuts TURN timing did not start:", err)
    end
    local okt, errt = pcall(turn, ...)
    if not okt then
        restore()
        error(errt, 0)
    end
    if run then
        run.stack = {}
        run.armed = true
    end
end

function Timing.running() return run ~= nil end

return Timing
