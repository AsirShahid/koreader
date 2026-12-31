--[[--
One input router for CrossPlay (0.4): the only wrapper on UIManager.sendEvent.

Before this, ButtonShortcuts (the lock, the power key as sleep, button shortcuts) and CrossPlay (the library
corners) each wrapped UIManager.sendEvent, so who saw an event first depended on which plugin loaded last. The
corner wrapper was the outer one, so a tap in the library's top left corner reached the front light toggle even
while the in-KOReader lock was engaged (the lock draws its sleep screen without pushing a widget, so the library
still counted as on top), and never reached the lock's idle timer.

Now every part registers a stage under a fixed name, and a tap, a key or any other event meets the stages in the
same order whatever the load order was:

  1. lock     the in-KOReader lock of direct boot (buttonshortcuts verta_lock.lua): eats input while locked,
              resets the idle timer otherwise
  2. power    the power key as sleep (ButtonShortcuts' sleep action)
  3. window   input while the firmware's own window covers KOReader (crossplay_nativeapp.lua)
  4. touch    touch gestures while the user turned the touch screen off with the buttons (buttonshortcuts
              Core.stageTouch): dropped before any widget or corner shortcut sees them; keys pass
  5. corners  the library's top corners (crossplay_corner.lua)
  6. home     a stroke up from the bottom edge as a press of Home (buttonshortcuts home_swipe.lua)
  7. light    the light's edge slides while a full-screen page is over the book or the library
              (crossplay_screenlight.lua)
  8. keys     button shortcuts (buttonshortcuts Core.onKey)

A stage is fn(event, handler) and returns true to consume the event. Observers (Input.observe) see every event
after the lock stage has let it through and before the other stages; they never consume. A stage that raises an
error is logged and counts as "not consumed", except the lock, which fails closed in its own function.

`Input.current` is the event being dealt with right now (nil between events), for code that needs to know what
set it off: see Input.dispatch.
]]

local logger = require("logger")

local Input = {
    ORDER = { "lock", "power", "window", "touch", "corners", "home", "light", "keys" },
    stages = {},        -- name -> fn
    observers = {},     -- list of { name, fn }, in the order they were added
    errors_logged = {}, -- stage or observer name -> true once its error was logged
    orig = nil,         -- UIManager.sendEvent before the router
    wrapper = nil,
    installed = false,
    chain_pending = false,
}

local known = {}
for _i, name in ipairs(Input.ORDER) do known[name] = true end

local function uimanager() return Input.uimanager or require("ui/uimanager") end

local function logError(name, err)
    if Input.errors_logged[name] then return end
    Input.errors_logged[name] = true
    logger.err("CrossPlay INPUT stage " .. tostring(name) .. " failed (treated as not consumed): " .. tostring(err))
end

--- "lock > power > window > corners > keys (registered: lock, power, corners, keys)"
function Input.describe()
    local reg = {}
    for _i, name in ipairs(Input.ORDER) do
        if Input.stages[name] then reg[#reg + 1] = name end
    end
    return table.concat(Input.ORDER, " > ") .. " (registered: " .. (#reg > 0 and table.concat(reg, ", ") or "none") .. ")"
end

local function runObservers(event, handler)
    for _i, o in ipairs(Input.observers) do
        local ok, err = pcall(o.fn, event, handler)
        if not ok then logError("observer " .. o.name, err) end
    end
end

--- Walks the stages in ORDER. Returns true when one consumed the event, otherwise calls the original once.
local function walk(self, event)
    if Input.chain_pending then
        Input.chain_pending = false
        logger.info("CrossPlay INPUT chain: " .. Input.describe())
    end
    local handler = event and event.handler
    for _i, name in ipairs(Input.ORDER) do
        local fn = Input.stages[name]
        if fn then
            local ok, consumed = pcall(fn, event, handler)
            if not ok then
                logError(name, consumed)
            elseif consumed then
                return true
            end
        end
        if name == "lock" then runObservers(event, handler) end
    end
    return Input.orig(self, event)
end

local failed_at -- where the last failure in KOReader's handling was (set by the handler below, read once)
local function onFailure(err)
    failed_at = debug.traceback(tostring(err), 2)
    return err
end

--- What `walk` does, with `Input.current` set to the event for as long as it is being dealt with: through the
-- stages, a short press that a stage replays, and everything KOReader does with it. It is nil between events, and
-- an event sent from inside another has its own turn and gives the outer one back. So code far down a handler can
-- ask what set it off (crossplay_books.lua: was the page turned past the end of the book by a page button?).
-- A failure in KOReader's own handling goes on up as it did, with the same error value; what is added is that the
-- event is no longer current, and one log line that has where it failed (the re-raise would hide it).
function Input.dispatch(self, event)
    local outer = Input.current
    Input.current = event
    local ok, res = xpcall(walk, onFailure, self, event)
    Input.current = outer
    if not ok then
        logger.err("CrossPlay INPUT: " .. tostring(event and event.handler) .. " failed in KOReader's handling:\n" .. tostring(failed_at))
        failed_at = nil
        error(res, 0)
    end
    return res
end

local function install()
    if Input.installed then return end
    local UIManager = uimanager()
    Input.orig = UIManager.sendEvent
    Input.wrapper = function(self, event) return Input.dispatch(self, event) end
    UIManager.sendEvent = Input.wrapper
    Input.installed = true
end

--- Registers the stage `name` (one of ORDER). Registering a name again replaces its function. The chain is
-- logged once, at the first event after the registrations (again if a stage registers later).
function Input.register(name, fn)
    if not known[name] then
        error("crossplay_input: unknown stage " .. tostring(name) .. " (known: " .. table.concat(Input.ORDER, ", ") .. ")", 2)
    end
    if type(fn) ~= "function" then error("crossplay_input: stage " .. name .. " needs a function", 2) end
    install()
    Input.stages[name] = fn
    Input.chain_pending = true
    return true
end

--- Registers an observer: fn(event, handler), called after the lock stage and before the others, never consuming.
function Input.observe(name, fn)
    if type(fn) ~= "function" then error("crossplay_input: observer " .. tostring(name) .. " needs a function", 2) end
    install()
    for _i, o in ipairs(Input.observers) do
        if o.name == name then o.fn = fn return true end
    end
    Input.observers[#Input.observers + 1] = { name = name, fn = fn }
    return true
end

--- The sendEvent the router wraps (what runs when no stage consumes), for code that must bypass the stages.
function Input.original(...)
    return Input.orig(...)
end

--- For tests: puts UIManager.sendEvent back (when the router's wrapper is still the one in place) and forgets
-- every stage, observer and logged error.
function Input.reset()
    if Input.installed then
        local UIManager = uimanager()
        if UIManager.sendEvent == Input.wrapper then UIManager.sendEvent = Input.orig end
    end
    Input.stages, Input.observers, Input.errors_logged = {}, {}, {}
    Input.orig, Input.wrapper, Input.installed, Input.chain_pending = nil, nil, false, false
    Input.current = nil
end

return Input
