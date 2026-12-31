-- Finishing an article on the Libra Colour with the page buttons (Asir, Dec 30: "The buttons I use to mark at finished
-- and then go back to the shelf after I finish an article aren't working on the libra"): forward on the last page marks
-- it finished, forward again goes to the shelf. Real key codes (193 the upper button, 194 the lower one, upright), in
-- every orientation, and in every state a book can be in when its end is reached.
-- Driven by tools/crossplay/kobotwin/run_finish.sh.
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local Device = require("device")
local DocSettings = require("docsettings")
local ReaderUI = require("apps/reader/readerui")
local FM = require("apps/filemanager/filemanager")
local C = require("ffi").C
require("ffi/linux_input_h")
local input = Device.input
local shots, home = os.getenv("KO_SHOTS"), os.getenv("KO_HOME")
local lfs = require("libs/libkoreader-lfs")
local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-86s %s %s\n", name, ok and "PASS" or "FAIL", extra ~= nil and tostring(extra) or ""))
    if not ok then failed = failed + 1 end
end
local function stack()
    local t = {}
    for _i, e in ipairs(UIManager._window_stack) do t[#t + 1] = tostring(e.widget.name or e.widget.item_id or e.widget.title or "?") end
    return table.concat(t, " > ")
end
local function top()
    for i = #UIManager._window_stack, 1, -1 do
        local w = UIManager._window_stack[i].widget
        if not w.toast then return w end
    end
end
local function phys(code, value)
    local e = input:handleKeyBoardEv({ type = C.EV_KEY, code = code, value = value, time = { sec = os.time(), usec = 0 } })
    if type(e) == "table" then UIManager:sendEvent(e) end
end
-- Upright, both on the right edge: 193 above 194 (y down). Seen after a clockwise quarter turn: (x, y) -> (-y, x).
local PLACE = { [193] = { 1, -1 }, [194] = { 1, 1 } }
local function rota() return Device.screen:getRotationMode() end
local function lead()
    local function seen(code)
        local x, y = PLACE[code][1], PLACE[code][2]
        for _k = 1, rota() do x, y = -y, x end
        return x, y
    end
    local ax, ay = seen(193)
    local bx, by = seen(194)
    if ay ~= by then return ay < by and 193 or 194 end
    return ax > bx and 193 or 194
end
local function other(code) return code == 193 and 194 or 193 end

-- The first start on a Kobo sets the home screen up and asks for a restart: nothing is tested in that one.
if os.getenv("FINISH_PHASE") == "setup" then
    UIManager:scheduleIn(8, function() G_reader_settings:flush() UIManager:quit() end)
    return
end

local list, i = {}, 0
local function step(d, fn) list[#list + 1] = { d, fn } end
local function run()
    i = i + 1
    local s = list[i]
    if not s then
        io.stderr:write(failed == 0 and "FINISH PASS\n" or ("FINISH FAIL " .. failed .. "\n"))
        return UIManager:quit()
    end
    UIManager:scheduleIn(s[1], function()
        local ok, err = xpcall(s[2], debug.traceback)
        if not ok then check("step " .. i .. " ran without error", false, err) end
        run()
    end)
end
local down
local function tapKey(which, held) -- a short press of the upper/right (or the other) button
    step(0.35, function() down = which == "fwd" and lead() or other(lead()) phys(down, 1) end)
    step(held or 0.09, function() phys(down, 0) end)
end

local dir = home .. "/books/AMBOSS/PHD/Unit 1 class cut/"
local files = {}
for f in lfs.dir(dir) do if f:match("%.epub$") then files[#files + 1] = f end end
table.sort(files)
local function status(file)
    if not DocSettings:hasSidecarFile(file) then return nil end
    return (DocSettings:open(file):readSetting("summary") or {}).status
end
local function doc() return ReaderUI.instance and ReaderUI.instance.document end
local function lastPage() return doc():getLastLinearPage() end

--- One article read to its end. opts: rota, before(step) = what happens in the book first, held = how long a press lasts
local function finish(name, file, opts)
    local label = name .. ": "
    step(0.3, function()
        if FM.instance then FM.instance:onSetRotationMode(opts.rota or 0) end
        if not opts.keep then DocSettings:open(file):purge() end
        local shelf
        for _k, e in ipairs(UIManager._window_stack) do if e.widget.name == "bookshelf" then shelf = e.widget end end
        if opts.elsewhere == "no shelf" and shelf then UIManager:close(shelf) end
        if opts.columns then
            local ds = DocSettings:open(file)
            ds:saveSetting("copt_visible_pages", opts.columns)
            ds:flush()
        end
        if opts.elsewhere or not shelf then ReaderUI:showReader(file) -- a list, Reading Stats, a download: not the shelf itself
        else shelf:_launchReader(file) end
    end)
    step(3.5, function() check(label .. "open", doc() ~= nil and doc().file == file, stack()) end)
    if opts.before then opts.before() end
    step(0.6, function()
        ReaderUI.instance:handleEvent(Event:new("GotoPage", doc():getPrevPage(lastPage())))
    end)
    tapKey("fwd", opts.held)
    step(0.9, function()
        check(label .. "on the last page", doc() ~= nil and doc():getCurrentPage() == lastPage() and top() == ReaderUI.instance,
            string.format("page %s, last %s of %s, hidden pages %s, turned %d, %s", tostring(doc() and doc():getCurrentPage()), tostring(doc() and lastPage()),
                tostring(doc() and doc():getPageCount()), tostring(doc() and doc():hasHiddenFlows()), rota(), stack()))
    end)
    tapKey("fwd", opts.held)
    step(1.1, function()
        local w = top()
        check(label .. "forward on it: Before you go, marked finished", w and w.name == "kinda_before_you_go" and w:summary().status == "complete",
            string.format("%s, page %s", stack(), tostring(doc() and doc():getCurrentPage())))
        if opts.shot then Device.screen:shot(shots .. "/" .. opts.shot .. ".png") end
        if opts.on_page then opts.on_page() end
    end)
    if opts.on_page then step(1.5, function() end) end
    tapKey("fwd", opts.held)
    step(2.5, function()
        check(label .. "forward again: the shelf", top() and top().name == "bookshelf", stack())
        check(label .. "and it stays finished", status(file) == "complete", status(file))
        if top() and top().name == "kinda_before_you_go" then UIManager:close(top()) end
        if ReaderUI.instance then ReaderUI.instance:onHome() end
    end)
    step(2, function() end)
end

step(8, function()
    for k = #UIManager._window_stack, 1, -1 do
        local w = UIManager._window_stack[k].widget
        if w.ok_callback or w.text and w.timeout then UIManager:close(w) end
    end
    local Core = require("pluginloader"):getPluginInstance("buttonshortcuts").Core
    input.event_map[193], input.event_map[194] = "RPgBack", "RPgFwd"
    input.rotation_ignored_fds = {}
    input.rotation_map = { [0] = {}, [1] = {}, [2] = {}, [3] = {} }
    Core.page_rotation_fixed, Device.inkview_translates_buttons = nil, false
    check("the Libra's page-button table applied", Core.fixPageRotation(Device) == true)
    check("the shelf is the home screen", top() ~= nil and top().name == "bookshelf", stack())
end)
local function hold(which, seconds)
    step(0.4, function() down = which == "fwd" and lead() or other(lead()) phys(down, 1) end)
    for _k = 1, math.floor((seconds or 0.9) / 0.1) do step(0.1, function() phys(down, 2) end) end
    step(0.05, function() phys(down, 0) end)
    step(2.5, function() io.stderr:write("NOTE turned to " .. rota() .. "\n") end)
end
local only = os.getenv("FINISH_ONLY")
for n, f in ipairs(files) do
    local file, short = dir .. f, f:match("^(%w+)")
    if not only or short:find(only, 1, true) then
        for r = (n == 1 or only) and 0 or 2, (n == 1 or only) and 3 or 2 do
            finish(string.format("%s, turned %d", short, r), file, { rota = r, shot = r == 2 and (short .. "-end") or nil })
        end
        if n == 1 or only then
            finish(short .. ", turned with a hold in the book", file, { rota = 1, before = function() hold("other") end })
            finish(short .. ", turned with a hold and back", file, { rota = 2, before = function() hold("fwd") hold("other") end })
            finish(short .. ", after a sleep", file, { rota = 2, before = function()
                step(0.5, function() UIManager:broadcastEvent(Event:new("Suspend")) end)
                step(1.5, function() UIManager:broadcastEvent(Event:new("Resume")) end)
                step(2, function() end)
            end })
            finish(short .. ", asleep on Before you go", file, { rota = 2, on_page = function()
                UIManager:broadcastEvent(Event:new("Suspend"))
                UIManager:scheduleIn(0.7, function() UIManager:broadcastEvent(Event:new("Resume")) end)
            end })
            finish(short .. ", read again when finished", file, { rota = 2, keep = true })
            finish(short .. ", opened by another screen than the shelf", file, { rota = 2, elsewhere = true })
            finish(short .. ", the next one after that, from the shelf", file, { rota = 2 })
            finish(short .. ", opened from the file list, no shelf under it", file, { rota = 1, elsewhere = "no shelf" })
            finish(short .. ", the next one after that too", file, { rota = 1 })
            finish(short .. ", two columns", file, { rota = 1, columns = 2 })
            finish(short .. ", a notice comes up over Before you go", file, { rota = 1, on_page = function()
                UIManager:show(require("ui/widget/notification"):new{ text = "A notice", timeout = 6 })
            end })
            finish(short .. ", slower presses", file, { rota = 2, held = 0.3 })
        end
    end
end
run()
