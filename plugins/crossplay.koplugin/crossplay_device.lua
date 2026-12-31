--[[--
What this reader can and cannot do, in one place (CrossPlay 0.4).

Before this module, each plugin asked "is this the Verta?" with its own `Device.model == "PB635"` or
`Device:isPocketBook()`. Now they ask for what they need ("does the power button arrive as Menu?", "may Wi-Fi come
up by itself?") and this table answers. A new model is one profile below, not a hunt through every plugin.

    local Caps = require("crossplay_device")
    Caps.has("manual_wifi_only", Device)     --> true or false
    Caps.value("touch_hold_ms", Device)      --> 900 on the Verta, nil elsewhere
    Caps.get(Device)                         --> the whole table (shared; do not change it)

`Device` is optional and defaults to KOReader's own. Two layers, the second over the first:
  1. FAMILY: every PocketBook (Device:isPocketBook() is true).
  2. PROFILES: one per model string (Device.model), over the family layer.
A reader that is neither (the emulator, another Kobo, a Kindle) gets an empty table: every capability is off, so the
plugins behave there exactly as stock KOReader.

A profile is matched by the model string alone, so a test can pass `{ model = "PB635" }` without a full Device.
The family layer needs Device:isPocketBook(), as a real PocketBook has.

Adding a sibling model (the Verta Color, a PocketBook Q):
  * Run it once and read its model string in the log: the start line says "CrossPlay DEVICE <model> ...".
  * Add `PROFILES.<that string> = { ... }` below, listing only what is true for it. Copy a line from PB635 when the
    behaviour is the same (its power button, its Wi-Fi menu), and leave out what was never seen on it.
  * Nothing else changes: the plugins read names, not model strings. Add a check in
    tools/crossplay/device/caps_test.lua for the new profile.
]]--

local Caps = {}

-- What every PocketBook has in common (the names say what the plugin does with it).
local FAMILY = {
    pocketbook = true,        -- it is a PocketBook at all
    wifi_saver = true,        -- Wi-Fi goes off after a quiet time and before a sleep (crossplay_wifisaver)
    quiet_sync = true,        -- progress sync waits for a connection instead of starting one (crossplay_quietsync)
    light_probe = true,       -- the front-light level and warmth are logged, and a held light is told (crossplay_light)
    reading_defaults = true,  -- no late re-layout of the text, the highlight menu at the finger, swipe back after a link (crossplay_reader_ux)
    light_notice = true,      -- switching the front light on says its level, off says so (crossplay_light)
    toast_hold = true,        -- a note on the screen goes by itself, also when the reader would doze off (crossplay_light)
    pocketbook_menu = true,   -- the "Direct startup, USB, Bluetooth" menu: PocketBook's desktop and its own apps
}

-- One entry per model string. Only what has been seen on that reader goes in.
local PROFILES = {
    -- PocketBook Verta, firmware 6.12.
    PB635 = {
        power_is_menu = true,             -- the power button reaches KOReader as the Menu key: default "power sleeps"
        sleep_action_fix = true,          -- the Sleep action must sleep whatever window is on top (buttonshortcuts)
        direct_boot_lock = true,          -- with direct startup, KOReader draws the lock screen (verta_lock)
        page_button_rotation_fix = true,  -- the page buttons are swapped for the rotation the Verta is held in
        gsensor_sync = true,              -- after a wake the screen is set to the G-sensor's reading
        gsensor_log = true,               -- every turn the G-sensor causes goes to the log
        kinda_lock_overlay_off = true,    -- Kinda's time, date and quote stay off the sleep picture
        disable_wipe_anim = true,         -- Bookshelf's start menu opens in one refresh, no "Closing book..." box
        shelf_follows_rotation = true,    -- leaving a book turned in another orientation parks it
        list_tap_opens = true,            -- one tap on a book in a Bookshelf list opens it (no preview tap first)
        manual_wifi_only = true,          -- Wi-Fi only comes up by an explicit control or an accepted confirmation
        native_wifi_menu = true,          -- PocketBook's own Wi-Fi list must not look like a sleep or a turn
        touch_hold_ms = 900,              -- a steady tap is not a long press (KOReader's own is 500)
        supports_guarded_boot = true,     -- PocketBook's desktop can be reached and left again without a restart
        touch_toggle = true,              -- InkView's touch switch: the buttons can turn the touch panel off and on
        fast_autostandby = true,          -- PocketBook RK3566: suspend between page turns even above 60% battery
    },
    -- Kobo Libra Colour, firmware 4.46: Asir's second reader, kept like the Verta where that is a matter of taste.
    Kobo_monza = {
        quiet_sync = true,                -- a book opens with Wi-Fi off: no scan, no "Connecting" box; the place syncs
                                          -- when Wi-Fi is next on (Asir, Dec 30: "Trying to scan for WiFi network")
        upper_page_button = true,         -- the upper (or right-hand) page button turns forward, as on the Verta
        holds_turn_by_place = true,       -- held, that button turns the screen right, the lower (or left-hand) one left
        fast_is_two_tone = true,          -- KOReader's "fast" refresh is DU here: gray is not drawn at all (crossplay_meterui, shelf)
        home_parks = true,                -- every way home slides the shelf over the open book: closing it takes 3 s here
        opens_as_held = true,             -- a book opens the way the reader is being held, never turned
        reading_defaults = true,          -- as on every PocketBook, above
        light_notice = true,
        toast_hold = true,
        pair_is_home = true,              -- no Home button on it: both page buttons together are one (buttonshortcuts)
        touch_toggle = true,              -- both page buttons held: touch off and on (dropped in CrossPlay's input, nothing in the firmware)
        touch_hold_ms = 900,              -- a steady tap is not a long press (KOReader's own is 500)
        verta_twin = true,                -- the Verta's home screen, shelves and menu side, once (crossplay_kobosetup)
        kinda_lock_overlay_off = true,    -- Kinda's time, date and quote stay off the sleep picture
        disable_wipe_anim = true,         -- Bookshelf's start menu opens in one refresh, no "Closing book..." box
        shelf_follows_rotation = true,    -- leaving a book turned in another orientation parks it
        list_tap_opens = true,            -- one tap on a book in a Bookshelf list opens it (no preview tap first)
        kobo_autostart = true,            -- Open KOReader when the Kobo starts, and the MediaTek Wi-Fi fix (crossplay_autostart)
    },
}

local memo = {}

local function isPocketBook(Device)
    if type(Device) ~= "table" or type(Device.isPocketBook) ~= "function" then return false end
    local ok, yes = pcall(Device.isPocketBook, Device)
    return ok and yes == true
end

local function realDevice()
    local ok, Device = pcall(require, "device")
    if ok and type(Device) == "table" then return Device end
    return nil
end

--- The capability table for `Device` (default: KOReader's own). Kept per model and per PocketBook-or-not, so the
--- same table comes back every time; callers must not change it.
function Caps.get(Device)
    if Device == nil then Device = realDevice() end
    if type(Device) ~= "table" then return {} end
    local model = Device.model
    local pb = isPocketBook(Device)
    local key = tostring(model) .. "|" .. (pb and "pb" or "no")
    local t = memo[key]
    if t then return t end
    t = {}
    if pb then
        for k, v in pairs(FAMILY) do t[k] = v end
    end
    local profile = type(model) == "string" and PROFILES[model] or nil
    if profile then
        for k, v in pairs(profile) do t[k] = v end
    end
    memo[key] = t
    return t
end

--- True when the capability is on (a number such as touch_hold_ms counts as on).
function Caps.has(name, Device)
    local v = Caps.get(Device)[name]
    return v ~= nil and v ~= false
end

--- The capability's value (a number, say), or nil when it is off.
function Caps.value(name, Device)
    local v = Caps.get(Device)[name]
    if v == false then return nil end
    return v
end

--- The names that are on, sorted.
function Caps.names(Device)
    local out = {}
    for k, v in pairs(Caps.get(Device)) do
        if v ~= nil and v ~= false then out[#out + 1] = k end
    end
    table.sort(out)
    return out
end

--- The line CrossPlay logs once per start: the model and what is on.
function Caps.describe(Device)
    if Device == nil then Device = realDevice() end
    local model = type(Device) == "table" and Device.model or nil
    local parts = {}
    for _, name in ipairs(Caps.names(Device)) do
        local v = Caps.get(Device)[name]
        parts[#parts + 1] = (v == true) and name or (name .. "=" .. tostring(v))
    end
    return "CrossPlay DEVICE " .. tostring(model or "unknown") .. ": "
        .. (#parts > 0 and table.concat(parts, ", ") or "no special handling")
end

--- For tests: forget what was worked out.
function Caps.reset()
    memo = {}
end

return Caps
