-- Tools > CrossPlay on a (faked) Kobo Libra Colour with a fake Kobo file tree: the two rows, the Wi-Fi fix put back
-- at start, the switch refused without the fix, the confirmation, on, off, and the good-start marks.
-- Driven by tools/crossplay/autostart/run_e2e.sh (which sets the model and CPA_ROOT). Real taps on the real menu.
-- Prints CHECK lines and "AUTOSTART PASS" / "AUTOSTART FAIL n".
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local Device = require("device")
local InfoMessage = require("ui/widget/infomessage")
local lfs = require("libs/libkoreader-lfs")
local FM = require("apps/filemanager/filemanager")
local shots = os.getenv("KO_SHOTS")
local root = assert(os.getenv("CPA_ROOT"))

local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-70s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end

local KO = root .. "/mnt/onboard/.adds/koreader"
local RULE = root .. "/etc/udev/rules.d/99-crossplay-autostart.rules"
local DEST = root .. "/usr/local/crossplay-autostart"
local function read(path)
    local fh = io.open(path, "rb")
    if not fh then return nil end
    local data = fh:read("*a")
    fh:close()
    return data
end
local function fixed() return (read(KO .. "/enable-wifi.sh") or ""):find("wmt_launcher", 1, true) ~= nil end
local function exists(path) return lfs.attributes(path, "mode") ~= nil end

local function top()
    local st = UIManager._window_stack
    return st[#st] and st[#st].widget
end
local function shot(name)
    UIManager:setDirty("all", "full")
    UIManager:forceRePaint()
    Device.screen:shot(shots .. "/" .. name .. ".png")
end
local function label(it)
    local ok, t = pcall(function() return it.text_func and it.text_func() or it.text end)
    return ok and tostring(t) or "?"
end
local function tapIn(dimen)
    UIManager:sendEvent(Event:new("Gesture", { ges = "tap", time = require("ui/time").realtime(),
        pos = Geom:new{ x = dimen.x + math.floor(dimen.w / 2), y = dimen.y + math.floor(dimen.h / 2), w = 0, h = 0 } }))
end

local menu -- the TouchMenu
local function row(prefix)
    UIManager:forceRePaint()
    for _, w in ipairs(menu.item_group) do
        if type(w) == "table" and w.item and label(w.item):sub(1, #prefix) == prefix then return w end
    end
end
local function tapRow(prefix)
    local w = row(prefix)
    check("row on screen: " .. prefix, w ~= nil)
    if w then tapIn(w.dimen) end
end
local function ticked(prefix)
    local w = row(prefix)
    return w ~= nil and w.item.checked_func() == true
end
--- The text of the InfoMessage or ConfirmBox on top, and close it.
local function popup()
    local w = top()
    return w and w.text or ""
end
local function dismiss()
    if top() and getmetatable(top()) == InfoMessage then UIManager:close(top()) end
end
--- A button of the dialog on top, by its text.
local function button(text)
    local seen = {}
    local function find(w, depth)
        if type(w) ~= "table" or seen[w] or depth > 12 then return end
        seen[w] = true
        if w.text == text and w.callback and w.dimen then return w end
        for _, child in ipairs(w) do
            local b = find(child, depth + 1)
            if b then return b end
        end
    end
    return find(top(), 0)
end

local steps = {}
local function step(delay, fn) steps[#steps + 1] = { delay, fn } end
local function run(i)
    local s = steps[i]
    if not s then
        io.stderr:write(failed == 0 and "AUTOSTART PASS\n" or ("AUTOSTART FAIL " .. failed .. "\n"))
        return UIManager:quit()
    end
    UIManager:scheduleIn(s[1], function()
        local ok, err = pcall(s[2])
        if not ok then check("step " .. i .. " ran without error", false, tostring(err)) end
        run(i + 1)
    end)
end

local A
step(3, function()
    check("this is the faked Libra Colour", Device.model == "Kobo_monza")
    check("the fix was back before the plugins loaded (core patch file, early)", _G.CPA_FIXED_EARLY == true)
    A = require("crossplay_autostart")
    check("the module works in the fake tree", A.root == root)
    A.isRoot = function() return true end
    check("the plugin's start ran", A.started == true)
    check("off by default: nothing on the system partition", not exists(RULE) and not exists(DEST))
    for i = #UIManager._window_stack, 1, -1 do
        local w = UIManager._window_stack[i].widget
        if getmetatable(w) == InfoMessage then UIManager:close(w) end
    end
    local fm = FM.instance
    fm.menu:onShowMenu()
    menu = fm.menu.menu_container[1]
    for t, tab in ipairs(menu.tab_item_table) do
        if tab.id == "tools" then menu.bar:switchToTab(t) end
    end
end)
step(1, function()
    tapRow("CrossPlay")
end)
step(1, function()
    local names = {}
    for k, it in ipairs(menu.item_table) do names[k] = label(it) end
    local list = table.concat(names, " | ")
    check("row: Open KOReader when the Kobo starts", list:find("Open KOReader when the Kobo starts", 1, true) ~= nil, list)
    check("row: Wi-Fi fix for this Kobo, right below it",
        list:find("Open KOReader when the Kobo starts | Wi-Fi fix for this Kobo", 1, true) ~= nil)
    check("PocketBook's row is not there", not list:find("Direct startup", 1, true))
    check("CrossPlay still fits on one page", menu.page_num == 1, menu.page_num .. " pages, " .. #names .. " rows")
    check("switch off, fix ticked", not ticked("Open KOReader") and ticked("Wi-Fi fix"))
    shot("1-menu-off")
    tapRow("Wi-Fi fix")
end)
step(1, function()
    check("fix off: KOReader's own script is back", not fixed() and not exists(KO .. "/enable-wifi.sh.crossplay-stock"))
    check("fix off: said", popup():find("Wi-Fi fix off", 1, true) ~= nil, popup())
    dismiss()
    check("fix row unticked", not ticked("Wi-Fi fix"))
    tapRow("Open KOReader")
end)
step(1, function()
    check("switch without the fix: says to turn the fix on first", popup():find("Wi-Fi fix for this Kobo", 1, true) ~= nil, popup())
    check("... no question asked, nothing installed", button("Turn on") == nil and not exists(RULE))
    shot("2-needs-fix")
    dismiss()
    tapRow("Wi-Fi fix")
end)
step(1, function()
    check("fix on by its own row", fixed() and exists(KO .. "/enable-wifi.sh.crossplay-stock"))
    check("... autostart still not installed", not exists(RULE))
    dismiss()
    tapRow("Open KOReader")
end)
step(1, function()
    local text = popup()
    check("the confirmation is up", button("Turn on") ~= nil and button("Cancel") ~= nil)
    check("confirmation: the off switch and the factory reset warning",
        text:find("no-koreader-autostart", 1, true) ~= nil and text:find("factory reset", 1, true) ~= nil
        and text:find("KOBOeReader", 1, true) ~= nil, text)
    local sentences = select(2, (text .. " "):gsub("%.%s", ""))
    check("confirmation: at most 5 sentences", sentences <= 5, sentences)
    check("nothing is written while the question is up", not exists(RULE) and not exists(DEST))
    shot("3-confirm")
    local b = button("Cancel")
    if b then tapIn(b.dimen) end
end)
step(1, function()
    check("Cancel: nothing installed", not exists(RULE) and not exists(DEST) and not ticked("Open KOReader"))
    tapRow("Open KOReader")
end)
step(1, function()
    local b = button("Turn on")
    check("asked again", b ~= nil)
    if b then tapIn(b.dimen) end
end)
step(1, function()
    check("on: rule and both scripts installed", exists(RULE) and exists(DEST .. "/autostart.sh") and exists(DEST .. "/on-boot.sh"))
    check("on: said", popup():find("Restart the Kobo", 1, true) ~= nil, popup())
    dismiss()
    check("on: the row is ticked", ticked("Open KOReader"))
    shot("4-menu-on")
    local w = row("Open KOReader")
    UIManager:show(InfoMessage:new{ text = w.item.help_text_func() })
end)
step(1, function()
    check("long press help starts with the state", popup():sub(1, 8) == "Now: on.", popup())
    shot("5-help")
    dismiss()
    local function strike()
        local f = assert(io.open(KO .. "/autostart.strikes", "w"))
        f:write("1\n")
        f:close()
    end
    strike()
    UIManager:broadcastEvent(Event:new("PowerOff"))
    check("Power off from KOReader clears the failed-start count", not exists(KO .. "/autostart.strikes"))
    strike()
    UIManager:broadcastEvent(Event:new("Reboot"))
    check("Restart from KOReader clears it too", not exists(KO .. "/autostart.strikes"))
    lfs.mkdir(root .. "/mnt/onboard/no-koreader-autostart-turned-off-after-2-failed-starts")
    menu:updateItems()
end)
step(1, function()
    check("turned itself off: the row says so, unticked", row("Open KOReader at start: turned itself off") ~= nil
        and not ticked("Open KOReader"))
    shot("6-menu-turned-off")
    lfs.rmdir(root .. "/mnt/onboard/no-koreader-autostart-turned-off-after-2-failed-starts")
    local f = assert(io.open(KO .. "/enable-wifi.sh", "w"))
    f:write(assert(read(KO .. "/enable-wifi.sh.crossplay-stock")))
    f:close()
    menu:updateItems()
end)
step(1, function()
    check("stock script back: the row says it needs the fix", row("Open KOReader at start: needs Wi-Fi fix") ~= nil)
    shot("7-menu-waiting")
    tapRow("Open KOReader")
end)
step(1, function()
    check("off: rule and scripts removed", not exists(RULE) and not exists(DEST))
    check("off: said", popup():find("starts as before", 1, true) ~= nil, popup())
    dismiss()
    check("off: unticked", not ticked("Open KOReader"))
    check("the real system partition was not touched", not exists("/usr/local/crossplay-autostart")
        and not exists("/etc/udev/rules.d/99-crossplay-autostart.rules"))
end)
run(1)
