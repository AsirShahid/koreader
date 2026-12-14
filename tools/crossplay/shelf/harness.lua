--[[--
UI test helpers for shelf items, used from scripts run by tools/crossplay/headless/run.sh.

    local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
    H.run({
        { 0.5, function() H.open("connectfour") end },
        { 1, function() H.tapBody(300, 400); H.shot("after-tap") end },
        { 1, function() H.check("game started", H.screen().game ~= nil) end },
    })

Each step is { delay_seconds, fn }. A step returning "wait" is retried every 0.5 s (up to 60 times),
for waiting on a computer move. H.run quits KOReader at the end and prints
"RESULT <passed> passed, <failed> failed"; any Lua error in a step counts as a failure.
]]

local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
local time = require("ui/time")
local Screen = require("device").screen

local H = { passed = 0, failed = 0, out = os.getenv("KO_SHOTS") or "/tmp" }

function H.say(...)
    local t = {}
    for i = 1, select("#", ...) do t[i] = tostring(select(i, ...)) end
    io.stderr:write("HARNESS " .. table.concat(t, " ") .. "\n")
end

function H.check(name, cond, extra)
    if cond then H.passed = H.passed + 1 else H.failed = H.failed + 1 end
    io.stderr:write(string.format("CHECK %-60s %s%s\n", name, cond and "PASS" or "FAIL", extra and ("  " .. tostring(extra)) or ""))
    return cond
end

function H.shot(name)
    UIManager:forceRePaint()
    Screen:shot(H.out .. "/" .. name .. ".png")
    io.stderr:write("SHOT " .. H.out .. "/" .. name .. ".png\n")
end

function H.top() return UIManager:getTopmostVisibleWidget() end

--- The shelf plugin instance (from the file browser).
function H.shelf()
    local FM = require("apps/filemanager/filemanager")
    return FM.instance and FM.instance.shelf
end

--- Opens an item by id; returns its screen (the new top widget).
function H.open(id)
    local shelf = H.shelf()
    assert(shelf, "shelf plugin not loaded")
    for _, desc in ipairs(shelf:discover()) do
        if desc.id == id then
            shelf:openItem(desc)
            H.current = H.top()
            return H.current
        end
    end
    error("no shelf item " .. id)
end

--- The item screen opened by H.open (stays the same while dialogs are on top).
function H.screen() return H.current end

local function gesture(kind, x, y, extra)
    local ges = { ges = kind, pos = Geom:new{ x = math.floor(x), y = math.floor(y), w = 0, h = 0 }, time = time.now() }
    for k, v in pairs(extra or {}) do ges[k] = v end
    UIManager:sendEvent(Event:new("Gesture", ges))
end

function H.tap(x, y) gesture("tap", x, y) end
function H.hold(x, y) gesture("hold", x, y) end
function H.swipe(x, y, direction) gesture("swipe", x, y, { direction = direction, distance = 200 }) end

--- Tap at body-local coordinates of the current screen.
function H.tapBody(lx, ly)
    local b = H.current.body_dimen
    H.tap(b.x + lx, b.y + ly)
end

function H.holdBody(lx, ly)
    local b = H.current.body_dimen
    H.hold(b.x + lx, b.y + ly)
end

--- Press and release a key by name: "LPgFwd", "LPgBack", "Menu", "Home", "Back".
function H.key(name)
    local Key = require("device/key")
    UIManager:sendEvent(Event:new("KeyPress", Key:new(name, {})))
    UIManager:sendEvent(Event:new("KeyRelease", Key:new(name, {})))
end

local function findButton(widget, text, seen)
    if type(widget) ~= "table" or seen[widget] then return nil end
    seen[widget] = true
    if widget.text == text and type(widget.callback) == "function" then return widget end
    for k, v in pairs(widget) do
        if type(v) == "table" and k ~= "show_parent" and k ~= "parent" and k ~= "screen" and k ~= "shelf" and k ~= "ui" then
            local found = findButton(v, text, seen)
            if found then return found end
        end
    end
    return nil
end

--- Finds a button labelled `text` in the top widget (dialog or screen) and taps it. The screen is painted first,
-- so the button's position is where it is now: a step that runs in the same loop pass as a change of layout (a
-- deal landing) otherwise tapped where the button was before, which happened under the release gates' load.
function H.press(text)
    UIManager:forceRePaint()
    local top = H.top()
    local b = findButton(top, text, {})
    if not b then
        H.check("button '" .. text .. "' exists", false)
        return false
    end
    if b.dimen and b.dimen.w and b.dimen.w > 0 then
        H.tap(b.dimen.x + b.dimen.w / 2, b.dimen.y + b.dimen.h / 2)
    else
        b.callback()
    end
    return true
end

--- Closes every dialog above the item screen.
function H.closeDialogs()
    while H.top() and H.top() ~= H.current and H.top() ~= H.shelf().ui do
        UIManager:close(H.top())
    end
end

--- Closes KOReader's own info popups (first-run notices such as "Documents will be rendered in
-- color" and "Book info cache database updated") so they do not cover screenshots.
function H.dismissInfo()
    local InfoMessage = require("ui/widget/infomessage")
    local closed = 0
    for _i = 1, 10 do
        local found
        for _j, w in ipairs(UIManager._window_stack) do
            if getmetatable(w.widget) == InfoMessage then found = w.widget break end
        end
        if not found then break end
        UIManager:close(found)
        closed = closed + 1
    end
    if closed > 0 then UIManager:forceRePaint() end
    return closed
end

function H.run(steps)
    -- Let startup finish, then clear its popups before the first step.
    table.insert(steps, 1, { 1.5, function() H.dismissInfo() end })
    local i = 0
    local tries = 0
    local function nextStep()
        i = i + 1
        if not steps[i] then
            io.stderr:write(string.format("RESULT %d passed, %d failed\n", H.passed, H.failed))
            UIManager:quit()
            return
        end
        UIManager:scheduleIn(steps[i][1], function()
            local ok, res = pcall(steps[i][2])
            if not ok then
                H.check("step " .. i .. " ran without error", false, res)
            elseif res == "wait" and tries < 60 then
                tries = tries + 1
                i = i - 1
                steps[i + 1] = { 0.5, steps[i + 1][2] }
            else
                tries = 0
            end
            nextStep()
        end)
    end
    nextStep()
end

return H
