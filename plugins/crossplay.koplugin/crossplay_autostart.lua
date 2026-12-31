--[[--
Kobo Libra Colour: the MediaTek Wi-Fi fix, and "Open KOReader when the Kobo starts" (Tools > CrossPlay).

KOReader runs as root on a Kobo, so the plugin installs and removes both itself. Both are off until switched on.

The Wi-Fi fix replaces one KOReader file, enable-wifi.sh, with the one in kobo/ (Mateo Bohorquez G.'s patch,
@Milor123, AGPL-3.0, see its header). KOReader's own file is kept next to it (".crossplay-stock"); that file is
also the sign that the fix is on: a KOReader update puts its own script back, and the fix goes back at the next
start (core/1-crossplay-core.lua, before anything can switch Wi-Fi on; and the plugin's init).

Autostart adds one udev rule and two scripts on the system partition (kobo/autostart.sh says what they do at a
start). No file of Kobo's is edited. The scripts give up after 2 starts in a row on which KOReader never got as
far as 5 minutes, a power off or a restart; this plugin is what clears that count.

All paths hang off Autostart.root ("" on the reader), so the tests use a fake tree. Loadable with plain
loadfile (the early patch does that): UI modules are required only inside the menu's functions.
]]

local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")

local A = {
    root = os.getenv("CPA_ROOT") or "",
    HEALTHY_SECONDS = 300,
    dir = (debug.getinfo(1, "S").source:match("^@(.*)/[^/]*$") or ".") .. "/kobo",
}

local TAG = "CrossPlay AUTOSTART "
local KO = "/mnt/onboard/.adds/koreader"
local ONB = "/mnt/onboard"
local MARK = "/tmp/crossplay-autostart"
local DEST = "/usr/local/crossplay-autostart"
local RULES_DIR = "/etc/udev/rules.d"
local RULE = RULES_DIR .. "/99-crossplay-autostart.rules"
local OFF_NAME = "no-koreader-autostart"
local OFF_AUTO = ONB .. "/" .. OFF_NAME .. "-turned-off-after-2-failed-starts"
local ENABLE = KO .. "/enable-wifi.sh"
local BACKUP = ENABLE .. ".crossplay-stock"
local STRIKES = KO .. "/autostart.strikes"
local SHELL_LOG = KO .. "/autostart.log"
-- name in kobo/, name it gets, mode. The rule is last: until it exists nothing can run.
local SYSTEM_FILES = {
    { "autostart.sh", DEST .. "/autostart.sh", "755" },
    { "on-boot.sh", DEST .. "/on-boot.sh", "755" },
    { "99-crossplay-autostart.rules", RULE, "644" },
}

local function at(path) return A.root .. path end
local function isFile(path) return lfs.attributes(path, "mode") == "file" end
local function isDir(path) return lfs.attributes(path, "mode") == "directory" end

local function read(path)
    local fh = io.open(path, "rb")
    if not fh then return nil end
    local data = fh:read("*a")
    fh:close()
    return data
end

--- Writes under a temporary name, reads it back, then renames it over `path`. `mode` for the system partition
--- only (the drive is FAT, which has none to set).
local function write(path, data, mode)
    local tmp = path .. ".crossplay-new"
    os.remove(tmp)
    local fh, err = io.open(tmp, "wb")
    if not fh then return false, tostring(err) end
    local wrote, werr = fh:write(data)
    local closed, cerr = fh:close()
    local problem
    if not wrote or not closed then
        problem = tostring(werr or cerr)
    elseif read(tmp) ~= data then
        problem = "it did not read back the same"
    elseif mode and os.execute("chmod " .. mode .. " '" .. tmp .. "'") ~= 0 then
        problem = "its mode could not be set"
    end
    if not problem then
        local ok, rerr = os.rename(tmp, path)
        if ok then return true end
        problem = tostring(rerr)
    end
    os.remove(tmp)
    return false, problem
end

local function sync() os.execute("sync") end

function A.isRoot()
    local ffi = require("ffi")
    pcall(ffi.cdef, "unsigned int getuid(void);")
    local ok, uid = pcall(function() return ffi.C.getuid() end)
    return ok and tonumber(uid) == 0
end

function A.reloadUdev()
    if A.root == "" then os.execute("udevadm control --reload-rules") end
end

function A.available(Device)
    return require("crossplay_device").has("kobo_autostart", Device)
end

local function payload(name) return read(A.dir .. "/" .. name) end

--- KOReader's Wi-Fi script right now: "fixed" (ours), "stock", "unknown" (neither), or "missing".
--- A later change to kobo/enable-wifi.sh must keep the old text recognised, or readers with it read "unknown".
function A.wifiState()
    local have = read(at(ENABLE))
    if not have then return "missing" end
    if have == payload("enable-wifi.sh") then return "fixed" end
    if have == payload("enable-wifi.sh.stock") then return "stock" end
    return "unknown"
end

local UNKNOWN_SCRIPT = "KOReader's Wi-Fi script (enable-wifi.sh) is not one CrossPlay knows, so it was left alone."

--- The checks both switches share. Returns nil, or why not, in plain words.
local function common(Device)
    if not A.available(Device) then return "This reader is not a Kobo Libra Colour." end
    if not A.isRoot() then return "KOReader is not running as root." end
    if not isFile(at(KO .. "/koreader.sh")) then return "KOReader's start script (koreader.sh) was not found." end
    for _, name in ipairs({ "enable-wifi.sh", "enable-wifi.sh.stock", "autostart.sh", "on-boot.sh", "99-crossplay-autostart.rules" }) do
        if not payload(name) then return "This copy of CrossPlay is missing a Kobo file (" .. name .. "). Update CrossPlay." end
    end
end

local function failed(what, why)
    logger.warn(TAG .. what .. ": " .. tostring(why))
    return false, why
end

local function putFix()
    local had_backup = isFile(at(BACKUP))
    local stock = payload("enable-wifi.sh.stock")
    if read(at(BACKUP)) ~= stock then
        local ok, err = write(at(BACKUP), stock)
        if not ok then return false, "KOReader's own Wi-Fi script could not be kept: " .. err end
    end
    if A.wifiState() ~= "fixed" then
        local ok, err = write(at(ENABLE), payload("enable-wifi.sh"))
        if not ok then
            if not had_backup then os.remove(at(BACKUP)) end
            return false, "The new Wi-Fi script could not be written: " .. err
        end
    end
    sync()
    return true
end

function A.installWifi(Device)
    local why = common(Device)
    if why then return failed("Wi-Fi fix not installed", why) end
    local state = A.wifiState()
    if state == "missing" then return failed("Wi-Fi fix not installed", "KOReader's Wi-Fi script (enable-wifi.sh) was not found.") end
    if state == "unknown" then return failed("Wi-Fi fix not installed", UNKNOWN_SCRIPT) end
    local ok, err = putFix()
    if not ok then return failed("Wi-Fi fix not installed", err) end
    logger.info(TAG .. "Wi-Fi fix installed")
    return true
end

function A.uninstallWifi()
    if A.wifiState() == "fixed" then
        -- Restore the kept original; the shipped copy of it if the kept one is gone or damaged.
        local stock = payload("enable-wifi.sh.stock")
        if not stock then return failed("Wi-Fi fix not removed", "CrossPlay's copy of the original script is missing.") end
        local ok, err = write(at(ENABLE), stock)
        if not ok then return failed("Wi-Fi fix not removed", err) end
    end
    os.remove(at(BACKUP))
    sync()
    logger.info(TAG .. "Wi-Fi fix removed")
    return true
end

--- At a start: when the fix was on and a KOReader update put its own script back, the fix goes back.
--- Returns true when it did.
function A.reapply()
    if not isFile(at(BACKUP)) then return false end
    local state = A.wifiState()
    if state == "unknown" then
        logger.warn(TAG .. "the Wi-Fi fix was not put back: " .. UNKNOWN_SCRIPT)
    end
    if state ~= "stock" then return false end
    local ok, err = putFix()
    if not ok then return failed("the Wi-Fi fix could not be put back", err) end
    logger.info(TAG .. "Wi-Fi fix put back (an update had restored KOReader's own enable-wifi.sh)")
    return true
end

local function installed()
    return isFile(at(RULE)) and isFile(at(DEST .. "/autostart.sh")) and isFile(at(DEST .. "/on-boot.sh"))
end

--- The off switches at the top of the drive (any letter case, file or folder), as autostart.sh reads them.
local function offSwitches()
    local found = {}
    if isDir(at(ONB)) then
        for name in lfs.dir(at(ONB)) do
            if name:lower():sub(1, #OFF_NAME) == OFF_NAME then found[#found + 1] = name end
        end
    end
    return found
end

--- Everything "install" needs, checked before anything is written. Returns nil, or why not.
function A.check(Device)
    local why = common(Device)
    if why then return why end
    if not isDir(at(RULES_DIR)) then return "The folder " .. RULES_DIR .. " is missing on this Kobo." end
    local state = A.wifiState()
    if state == "stock" then return "Turn on \"Wi-Fi fix for this Kobo\" first, then try Wi-Fi once in KOReader." end
    if state ~= "fixed" then return UNKNOWN_SCRIPT end
    -- The rule fires on the "udevadm trigger" that Kobo's start script runs after it has started Nickel.
    local rcs = read(at("/etc/init.d/rcS")) or ""
    local nickel = rcs:find("Kobo/nickel ", 1, true)
    if not (nickel and rcs:find("udevadm trigger", nickel, true)) then
        return "This Kobo's start script (rcS) is not the kind autostart was made for."
    end
    local fh = io.open(at("/dev/mmcblk0"), "rb")
    local byte = fh and fh:seek("set", 311) and fh:read(1)
    if fh then fh:close() end
    if not byte then return "Kobo's boot counter cannot be read, so KOReader would never be opened." end
    for _, name in ipairs(offSwitches()) do
        local path = at(ONB .. "/" .. name)
        if isDir(path) then
            for entry in lfs.dir(path) do
                if entry ~= "." and entry ~= ".." then
                    return "The folder " .. name .. " on the drive is not empty. Delete it first."
                end
            end
        end
    end
end

local function removeSystemFiles()
    for i = #SYSTEM_FILES, 1, -1 do
        os.remove(at(SYSTEM_FILES[i][2]))
        os.remove(at(SYSTEM_FILES[i][2]) .. ".crossplay-new")
    end
    lfs.rmdir(at(DEST))
end

function A.install(Device)
    local why = A.check(Device)
    if why then return failed("not installed", why) end
    -- Nothing may start in THIS boot: nickel.sh runs "udevadm trigger" when KOReader is next left.
    if not isDir(at(MARK)) and not lfs.mkdir(at(MARK)) then return failed("not installed", "/tmp could not be written.") end
    if not isDir(at(DEST)) then
        local ok, err = lfs.mkdir(at(DEST))
        if not ok then return failed("not installed", "The system partition could not be written: " .. tostring(err)) end
    end
    for _, f in ipairs(SYSTEM_FILES) do
        local ok, err = write(at(f[2]), payload(f[1]), f[3])
        if not ok then
            removeSystemFiles()
            sync()
            return failed("not installed", "Writing " .. f[2] .. " failed (" .. err .. "). Nothing was left behind.")
        end
    end
    os.remove(at(STRIKES))
    for _, name in ipairs(offSwitches()) do os.remove(at(ONB .. "/" .. name)) end -- files and empty folders
    sync()
    A.reloadUdev()
    logger.info(TAG .. "on: KOReader opens at the next start")
    return true
end

function A.uninstall()
    if not A.isRoot() then return failed("not removed", "KOReader is not running as root.") end
    -- The rule first: without it nothing runs, whatever else is left.
    os.remove(at(RULE))
    if lfs.attributes(at(RULE), "mode") then return failed("not removed", "The start rule could not be deleted.") end
    removeSystemFiles()
    os.remove(at(STRIKES))
    lfs.rmdir(at(OFF_AUTO))
    sync()
    A.reloadUdev()
    logger.info(TAG .. "off: the Kobo starts as before")
    return true
end

local function lastShellLine()
    local last
    for line in (read(at(SHELL_LOG)) or ""):gmatch("[^\n]+") do last = line end
    return last
end

--- { state = "off" | "on" | "auto_off" | "off_switch" | "waiting", wifi = A.wifiState(), last = last boot line }
function A.status()
    local s = { state = "off", wifi = A.wifiState(), last = lastShellLine() }
    if not installed() then return s end
    if isDir(at(OFF_AUTO)) then
        s.state = "auto_off"
    elseif #offSwitches() > 0 then
        s.state = "off_switch"
    elseif s.wifi ~= "fixed" then
        s.state = "waiting"
    else
        s.state = "on"
    end
    return s
end

--- A start that worked (5 minutes of KOReader, or a power off or restart asked for in its menu): clear the count.
function A.goodStart(how)
    if isFile(at(STRIKES)) and os.remove(at(STRIKES)) then
        sync()
        logger.info(TAG .. "this start counts as good (" .. how .. ")")
    end
end

--- A CrossPlay update brings newer scripts: the installed copies follow. Only where autostart is on.
function A.refresh()
    if not installed() or not A.isRoot() then return end
    for _, f in ipairs(SYSTEM_FILES) do
        local want = payload(f[1])
        if want and read(at(f[2])) ~= want then
            local ok, err = write(at(f[2]), want, f[3])
            logger.info(TAG .. f[2] .. (ok and " updated" or (" could not be updated: " .. err)))
        end
    end
end

--- The boot script's own log (the iPad cannot see .adds) goes into KOReader's log, which "Send device log"
--- uploads: the lines added since the last copy, 20 at most. `settings` is CrossPlay's table.
function A.copyLog(settings)
    local lines = {}
    for _, path in ipairs({ SHELL_LOG, "/tmp/crossplay-autostart.log" }) do
        for line in (read(at(path)) or ""):gmatch("[^\n]+") do lines[#lines + 1] = line end
    end
    if #lines == 0 then return 0 end
    local from = math.max(1, #lines - 19)
    for i = #lines, from, -1 do
        if lines[i] == settings.kobo_autostart_log_seen then
            from = i + 1
            break
        end
    end
    for i = from, #lines do logger.info(lines[i]) end
    settings.kobo_autostart_log_seen = lines[#lines]
    return #lines - from + 1
end

--- Once per KOReader process, from the plugin's init on this reader.
function A.start(settings, schedule)
    if A.started then return end
    A.started = true
    A.reapply()
    A.refresh()
    A.copyLog(settings)
    if installed() then
        -- autostart.sh must not open KOReader again if it was already opened and left since this boot.
        lfs.mkdir(at(MARK))
        write(at(MARK .. "/ran"), "1\n")
    end
    schedule(A.HEALTHY_SECONDS, function() A.goodStart("KOReader has run for 5 minutes") end)
end

-- Menu ------------------------------------------------------------------------------------------------------

local function say(text, seconds)
    local UIManager = require("ui/uimanager")
    UIManager:show(require("ui/widget/infomessage"):new{ text = text, timeout = seconds })
end

local function refreshMenu(menu)
    if type(menu) == "table" and menu.updateItems then menu:updateItems() end
end

function A.statusLine()
    local _ = require("gettext")
    local s = A.status()
    local line
    if s.state == "on" then
        line = _("Now: on.")
    elseif s.state == "auto_off" then
        line = _("Now: turned itself off after two failed starts.")
    elseif s.state == "off_switch" then
        line = _("Now: off, because of the no-koreader-autostart file on the drive.")
    elseif s.state == "waiting" then
        line = s.wifi == "stock" and _("Now: waiting for the Wi-Fi fix. KOReader's own Wi-Fi script is back: turn on \"Wi-Fi fix for this Kobo\".")
            or _("Now: waiting for the Wi-Fi fix. KOReader's Wi-Fi script changed and CrossPlay does not know it yet.")
    else
        line = _("Now: off.")
    end
    if s.state ~= "off" and s.last then
        -- "CrossPlay AUTOSTART 2026-01-01 10:00:00 message": what the last start did.
        local msg = s.last:match("^CrossPlay AUTOSTART %S+ %S+ (.*)$")
        if msg then line = line .. "\n" .. _("Last start: ") .. msg end
    end
    return line
end

function A.toggle(menu)
    local _ = require("gettext")
    local state = A.status().state
    if state == "on" or state == "waiting" then
        local ok, why = A.uninstall()
        say(ok and _("Off. The Kobo starts as before.") or why, ok and 4 or nil)
        return refreshMenu(menu)
    end
    local why = A.check()
    if why then return say(why) end
    local UIManager = require("ui/uimanager")
    UIManager:show(require("ui/widget/confirmbox"):new{
        text = _("At each start you first see Kobo's own screen for about 10 seconds, then KOReader opens; touch the screen in that time to stay.\n\nLeaving KOReader still takes you to Kobo's own software.\n\nTo switch this off from the iPad, make a file or folder called no-koreader-autostart at the top level of the KOBOeReader drive.\n\nIf Kobo ever offers a factory reset at start, do not accept it. Hold the power button until the reader is off."),
        ok_text = _("Turn on"),
        ok_callback = function()
            local ok, err = A.install()
            say(ok and _("On. Restart the Kobo to try it.") or err, ok and 4 or nil)
            refreshMenu(menu)
        end,
    })
end

function A.toggleWifi(menu)
    local _ = require("gettext")
    local ok, why
    if A.wifiState() == "fixed" then
        ok, why = A.uninstallWifi()
        if ok then
            say(A.status().state == "waiting" and _("Wi-Fi fix off. KOReader will not open at start without it.")
                or _("Wi-Fi fix off."), 4)
        end
    else
        ok, why = A.installWifi()
        if ok then say(_("Wi-Fi fix on. Restart the Kobo, then switch Wi-Fi on in KOReader to test it.")) end
    end
    if not ok then say(why) end
    refreshMenu(menu)
end

function A.menuRows()
    local _ = require("gettext")
    return {
        {
            text_func = function()
                local state = A.status().state
                return state == "auto_off" and _("Open KOReader at start: turned itself off")
                    or state == "waiting" and _("Open KOReader at start: needs Wi-Fi fix")
                    or state == "off_switch" and _("Open KOReader at start: off by drive file")
                    or _("Open KOReader when the Kobo starts")
            end,
            help_text_func = function()
                return A.statusLine() .. "\n\n" .. _("Kobo's own software starts first. About 10 seconds later KOReader opens, unless the screen or a button was used, a computer or iPad is connected, or an update is waiting. After two starts on which KOReader did not work, this turns itself off.")
            end,
            checked_func = function()
                local state = A.status().state
                return state == "on" or state == "waiting"
            end,
            callback = function(menu) A.toggle(menu) end,
            keep_menu_open = true,
            check_callback_updates_menu = true,
        },
        {
            text = _("Wi-Fi fix for this Kobo"),
            help_text = _("Stops the reader from restarting when KOReader switches Wi-Fi on before Kobo's own software has used it. Changes one KOReader file (enable-wifi.sh) and keeps the original. Patch by Mateo Bohorquez G. (@Milor123), AGPL-3.0."),
            checked_func = function() return A.wifiState() == "fixed" end,
            callback = function(menu) A.toggleWifi(menu) end,
            keep_menu_open = true,
            check_callback_updates_menu = true,
            separator = true,
        },
    }
end

return A
