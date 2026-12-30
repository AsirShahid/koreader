-- CrossPlay 0.5.27: a reader on a colour screen tells reader-inbox so in its User-Agent, and only then gets the
-- colour editions of the AMBOSS books. The Verta (PB635, grayscale) must send exactly what it sent before.
-- Run: tools/crossplay/headless/run.sh tools/crossplay/headless/net_colour_ua_test.lua SHOTS 60
local UIManager = require("ui/uimanager")

local failed, checks = 0, 0
local function check(name, ok, extra)
    checks = checks + 1
    io.stderr:write(string.format("CHECK %-60s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end

local Net = require("crossplay_net")
local VERSION = require("crossplay_version")
local plain = "KOReader-CrossPlay/" .. VERSION
local yes = function() return true end
local no = function() return false end

check("grayscale screen: User-Agent unchanged", Net.userAgent({ hasColorScreen = no }) == plain, Net.userAgent({ hasColorScreen = no }))
check("colour screen: screen=color added", Net.userAgent({ hasColorScreen = yes }) == plain .. " (screen=color)", Net.userAgent({ hasColorScreen = yes }))
check("a device without hasColorScreen: unchanged", Net.userAgent({}) == plain)
check("hasColorScreen raising: unchanged", Net.userAgent({ hasColorScreen = function() error("boom") end }) == plain)
check("hasColorScreen returning a non-boolean: unchanged", Net.userAgent({ hasColorScreen = function() return "yes" end }) == plain)
local Device = package.loaded["device"]
local emu = Device and Device:hasColorScreen()
check("module User-Agent follows the loaded device", Net.user_agent == (emu and plain .. " (screen=color)" or plain), Net.user_agent)
check("server pattern matches the colour form", (plain .. " (screen=color)"):match("^KOReader.-%(screen=color%)$") ~= nil)
check("server pattern does not match the plain form", plain:match("%(screen=colou?r%)") == nil)

-- The real device classes: the Verta stays grayscale, the Libra Colour is a colour screen.
local function block(path, start)
    local f = io.open(path, "r")
    local src = f and f:read("*a") or ""
    if f then f:close() end
    local s = src:find(start, 1, true)
    if not s then return nil end
    local e = src:find("\nlocal %u%w+ = %u%w+:extend", s + #start) or #src
    return src:sub(s, e)
end
local verta = block("frontend/device/pocketbook/device.lua", "local PocketBook635 = PocketBook:extend{")
local monza = block("frontend/device/kobo/device.lua", "local KoboMonza = Kobo:extend{")
check("Verta (PB635) block found", verta ~= nil and verta:find('model = "PB635"', 1, true) ~= nil)
check("Verta does not declare a colour screen", verta ~= nil and not verta:find("hasColorScreen", 1, true))
check("PocketBook base is grayscale", (block("frontend/device/pocketbook/device.lua", "local PocketBook = Generic:extend{") or ""):find("hasColorScreen = yes", 1, true) == nil)
check("Libra Colour (KoboMonza) declares a colour screen", monza ~= nil and monza:find("hasColorScreen = yes", 1, true) ~= nil)

io.stderr:write((failed == 0 and checks > 0) and "NET COLOUR UA PASS\n" or ("NET COLOUR UA FAIL " .. failed .. "\n"))
UIManager:quit()
