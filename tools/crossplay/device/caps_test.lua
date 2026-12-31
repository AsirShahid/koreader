-- Device capability table tests (plain LuaJIT): the PB635 profile, the PocketBook family layer, a reader that is
-- neither, memoization, the modules that read the table, and a guard that no plugin Lua code names the model.
--   tools/crossplay/device/run_test.sh
local failed, total = 0, 0
local function check(name, ok) total = total + 1; if not ok then failed = failed + 1; print("FAIL " .. name) end end
package.loaded["logger"] = { info = function() end, warn = function() end, dbg = function() end }

local Caps = require("crossplay_device")

local function pocketbook(model) return { model = model, isPocketBook = function() return true end } end
local function other(model) return { model = model, isPocketBook = function() return false end } end

-- What the PocketBook family has and the Verta adds. Written out in full on purpose: changing one is a decision.
local FAMILY = { "light_notice", "light_probe", "pocketbook", "pocketbook_menu", "quiet_sync", "reading_defaults", "toast_hold", "wifi_saver" }
local VERTA_ONLY = { "direct_boot_lock", "disable_wipe_anim", "fast_autostandby", "gsensor_log", "gsensor_sync", "kinda_lock_overlay_off",
    "list_tap_opens", "manual_wifi_only", "native_wifi_menu", "page_button_rotation_fix", "power_is_menu", "shelf_follows_rotation",
    "sleep_action_fix", "supports_guarded_boot", "touch_hold_ms", "touch_toggle" }
local function join(a) return table.concat(a, ",") end

-- 1. The Verta ---------------------------------------------------------------------------------------------
local v = pocketbook("PB635")
for _, n in ipairs(FAMILY) do check("Verta has family capability " .. n, Caps.has(n, v)) end
for _, n in ipairs(VERTA_ONLY) do check("Verta has " .. n, Caps.has(n, v)) end
check("Verta: nothing else is on", #Caps.names(v) == #FAMILY + #VERTA_ONLY)
check("Verta: power button arrives as Menu", Caps.has("power_is_menu", v) == true)
check("Verta: Wi-Fi manual only", Caps.has("manual_wifi_only", v) == true)
check("Verta: hold interval 900 ms", Caps.value("touch_hold_ms", v) == 900)
check("Verta: a capability that does not exist is off", Caps.has("flies_to_the_moon", v) == false and Caps.value("flies_to_the_moon", v) == nil)
-- The profile is found by the model string alone, so a stand-in Device with only a model is a Verta too (the
-- tests of the plugins pass one), but it is not a PocketBook, so the family layer is not on.
local bare = { model = "PB635" }
check("model alone: profile applies", Caps.has("touch_hold_ms", bare) and Caps.has("power_is_menu", bare))
check("model alone: family layer does not", not Caps.has("pocketbook", bare) and not Caps.has("wifi_saver", bare))
local emu = other("PB635")
check("model PB635 but isPocketBook false (the emulator in the tests): profile only",
    Caps.has("manual_wifi_only", emu) and not Caps.has("pocketbook", emu))

-- 2. A PocketBook that has no profile ------------------------------------------------------------------------
local q = pocketbook("PB999")
for _, n in ipairs(FAMILY) do check("unknown PocketBook has " .. n, Caps.has(n, q)) end
for _, n in ipairs(VERTA_ONLY) do check("unknown PocketBook does not have " .. n, not Caps.has(n, q)) end
check("unknown PocketBook: exactly the family", join(Caps.names(q)) == join(FAMILY))
check("PocketBook without a model string: the family only", join(Caps.names(pocketbook(nil))) == join(FAMILY))

-- 3. Readers that are not PocketBooks -------------------------------------------------------------------------
for _, d in ipairs({ other("kobo"), other(nil), { model = "emulator" }, {} }) do
    check("not a PocketBook (" .. tostring(d.model) .. "): nothing on", #Caps.names(d) == 0
        and not Caps.has("pocketbook", d) and not Caps.has("wifi_saver", d) and Caps.value("touch_hold_ms", d) == nil)
end
check("a Device with a broken isPocketBook counts as not a PocketBook",
    #Caps.names({ model = "x", isPocketBook = function() error("boom") end }) == 0)
check("a model that merely looks like a Verta does not get its profile", not Caps.has("power_is_menu", pocketbook("PB635X")) and not Caps.has("power_is_menu", pocketbook("pb635")))

-- 3b. The Kobo Libra Colour ------------------------------------------------------------------------------------
local monza = other("Kobo_monza")
check("Libra Colour: Open KOReader at start and the Wi-Fi fix", Caps.has("kobo_autostart", monza) == true)
check("Libra Colour: what makes it the Verta's twin, and nothing of PocketBook's", join(Caps.names(monza))
    == join({ "disable_wipe_anim", "fast_is_two_tone", "holds_turn_by_place", "home_parks", "kinda_lock_overlay_off", "kobo_autostart", "light_notice", "list_tap_opens", "opens_as_held", "pair_is_home", "quiet_sync", "reading_defaults",
        "shelf_follows_rotation", "toast_hold", "touch_hold_ms", "touch_toggle", "upper_page_button", "verta_twin" }))
for _, m in ipairs({ "Kobo_spaColour", "Kobo_spaBW", "Kobo_io", "Kobo_monzaTolino", "kobo_monza" }) do
    check(m .. " does not get it", not Caps.has("kobo_autostart", other(m)))
end
check("the Verta does not get it", not Caps.has("kobo_autostart", v))

-- 4. Memoized -------------------------------------------------------------------------------------------------
check("same table every time", rawequal(Caps.get(v), Caps.get(pocketbook("PB635"))))
check("same table for the same non-PocketBook model", rawequal(Caps.get(other("kobo")), Caps.get(other("kobo"))))
check("another model, another table", not rawequal(Caps.get(v), Caps.get(q)))
local flip = { model = "PB777", yes = false }
flip.isPocketBook = function(self) return self.yes end
check("not a PocketBook yet: nothing", #Caps.names(flip) == 0)
flip.yes = true
check("a Device that becomes a PocketBook gets the family", Caps.has("wifi_saver", flip))
local before_reset = Caps.get(v)
Caps.reset()
check("reset forgets what was worked out, and the answer is the same", not rawequal(before_reset, Caps.get(v)) and Caps.has("power_is_menu", v))

-- 5. Default Device and the log line -------------------------------------------------------------------------
package.loaded["device"] = pocketbook("PB635")
check("no Device given: KOReader's own", Caps.has("manual_wifi_only") and Caps.value("touch_hold_ms") == 900)
check("describe: model and the sorted list of what is on",
    Caps.describe(v) == "CrossPlay DEVICE PB635: " .. (function()
        local all = {}
        for _, n in ipairs(FAMILY) do all[#all + 1] = n end
        for _, n in ipairs(VERTA_ONLY) do all[#all + 1] = n end
        table.sort(all)
        for i, n in ipairs(all) do if n == "touch_hold_ms" then all[i] = "touch_hold_ms=900" end end
        return join(all):gsub(",", ", ")
    end)())
check("describe: a reader with nothing on says so", Caps.describe({ model = "kobo" }) == "CrossPlay DEVICE kobo: no special handling")
package.loaded["device"] = other("kobo")
check("default Device that is not a PocketBook: nothing", #Caps.names() == 0)
package.loaded["device"] = nil
check("no Device at all: nothing, no error", #Caps.names() == 0)

-- 6. The modules that read the table (the same answers the model checks gave) -------------------------------
local Touch = require("crossplay_touch")
check("touch: the Verta applies", Touch.applies({ model = "PB635" }) == true)
check("touch: another model does not", Touch.applies({ model = "PB999" }) == false and Touch.applies(pocketbook("PB999")) == false)
check("touch: no Device does not", Touch.applies(nil) == false)
local Tweaks = require("crossplay_shelf_tweaks")
check("shelf tweaks: the Verta applies", Tweaks.applies({ model = "PB635" }) == true)
check("shelf tweaks: another model does not", Tweaks.applies(pocketbook("PB999")) == false and Tweaks.applies(nil) == false)
local Saver = require("crossplay_wifisaver")
check("wifi saver: any PocketBook applies", Saver.applies(pocketbook("PB999")) == true and Saver.applies(pocketbook("PB635")) == true)
check("wifi saver: a reader that is not one does not", Saver.applies(other("kobo")) == false and Saver.applies({}) == false and Saver.applies(nil) == false)

-- 7. Guard: no plugin Lua code names the model outside crossplay_device.lua -------------------------------------
-- Text after "--" on a line is a comment, and so is a --[[ ... ]] block; a model name there is only history.
local root = os.getenv("CROSSPLAY_ROOT") or "."
local function strip(text)
    text = text:gsub("%-%-%[(=*)%[.-%]%1%]", "")
    local out = {}
    for line in (text .. "\n"):gmatch("(.-)\n") do out[#out + 1] = (line:gsub("%-%-.*$", "")) end
    return out
end
-- The stripper itself: a model name in a string stays, one in a comment goes.
check("guard: a string is code", strip('x = "PB635"')[1]:find("PB635", 1, true) ~= nil)
check("guard: a line comment is not", strip("x = 1 -- PB635 only")[1]:find("PB635", 1, true) == nil)
check("guard: a block comment is not", strip("--[[\nPB635\n]]\nx = 1")[1]:find("PB635", 1, true) == nil
    and strip("--[[\nPB635\n]]\nx = 1")[2]:find("PB635", 1, true) == nil)
check("guard: a model name in code after a block comment is found",
    (function() for _, l in ipairs(strip("--[[ c ]]\nif Device.model == 'PB635' then end")) do if l:find("PB635", 1, true) then return true end end end)() == true)
local p = io.popen("find '" .. root .. "/plugins' -name '*.lua' 2>/dev/null")
local files = {}
for f in p:lines() do files[#files + 1] = f end
p:close()
check("guard: found the plugin Lua files", #files > 50)
local hits = {}
for _, f in ipairs(files) do
    if not f:find("crossplay_device.lua", 1, true) then
        local h = io.open(f, "r")
        local text = h:read("*a"); h:close()
        for i, line in ipairs(strip(text)) do
            if line:find("PB635", 1, true) then hits[#hits + 1] = f:gsub("^.*/plugins/", "") .. ":" .. i end
        end
    end
end
if #hits > 0 then print("model name in code: " .. table.concat(hits, ", ")) end
check("guard: no plugin code names PB635 outside crossplay_device.lua", #hits == 0)

print(string.format("%d checks, %d failed", total, failed))
os.exit(failed == 0 and 0 or 1)
