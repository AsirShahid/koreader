-- The Kobo Libra Colour autostart module (plain LuaJIT, a fake Kobo file tree): the checks, what install and
-- uninstall write, the Wi-Fi fix and its return after an update, states, the good-start mark and the boot log.
--   tools/crossplay/autostart/run_test.sh
local lfs = require("libs/libkoreader-lfs")

local root = assert(os.getenv("CROSSPLAY_ROOT"))
local plugin = root .. "/plugins/crossplay.koplugin"
local tmp = assert(os.getenv("AUTOSTART_TMP"))

local logged = {}
local function note(...)
    local parts = { ... }
    for i = 1, select("#", ...) do parts[i] = tostring(parts[i]) end
    logged[#logged + 1] = table.concat(parts, " ")
end
package.loaded["logger"] = { info = note, warn = note, dbg = function() end }
package.loaded["gettext"] = function(s) return s end

local failed, total = 0, 0
local function check(name, ok, extra)
    total = total + 1
    if not ok then
        failed = failed + 1
        print("FAIL " .. name .. (extra and ("  [" .. tostring(extra) .. "]") or ""))
    end
end

local A = require("crossplay_autostart")
local monza = { model = "Kobo_monza" }
A.isRoot = function() return true end
local reloads = 0
A.reloadUdev = function() reloads = reloads + 1 end

local function read(path)
    local fh = io.open(path, "rb")
    if not fh then return nil end
    local data = fh:read("*a")
    fh:close()
    return data
end
local function put(path, data)
    local fh = assert(io.open(path, "wb"))
    fh:write(data)
    fh:close()
end
local function exists(path) return lfs.symlinkattributes(path, "mode") ~= nil end
local function said(text)
    for _, l in ipairs(logged) do if l:find(text, 1, true) then return true end end
    return false
end

local STOCK = read(plugin .. "/kobo/enable-wifi.sh.stock")
local OURS = read(plugin .. "/kobo/enable-wifi.sh")
local n = 0
local T, KO, ONB, ENABLE, BACKUP, RULE, DEST
local function newTree()
    n = n + 1
    T = tmp .. "/t" .. n
    assert(os.execute("mkdir -p '" .. T .. "/mnt/onboard/.adds/koreader' '" .. T .. "/etc/udev/rules.d' '" .. T .. "/etc/init.d' '"
        .. T .. "/usr/local' '" .. T .. "/dev' '" .. T .. "/tmp'") == 0)
    ONB = T .. "/mnt/onboard"
    KO = ONB .. "/.adds/koreader"
    ENABLE = KO .. "/enable-wifi.sh"
    BACKUP = ENABLE .. ".crossplay-stock"
    RULE = T .. "/etc/udev/rules.d/99-crossplay-autostart.rules"
    DEST = T .. "/usr/local/crossplay-autostart"
    put(KO .. "/koreader.sh", "#!/bin/sh\n")
    put(ENABLE, STOCK)
    put(T .. "/etc/init.d/rcS", "LIBC_FATAL_STDERR_=1 /usr/local/Kobo/nickel -platform kobo -skipFontLoad &\n"
        .. "[ $PLATFORM != freescale ] && rm -rf /dev/mmcblk1* && udevadm trigger &\n")
    put(T .. "/dev/mmcblk0", string.rep("\0", 512))
    A.root = T
    logged = {}
end
--- Every path in the tree with its contents: "nothing was changed" means this stays the same.
local function snapshot()
    local out = {}
    local function walk(dir)
        for e in lfs.dir(dir) do
            if e ~= "." and e ~= ".." then
                local p = dir .. "/" .. e
                if lfs.attributes(p, "mode") == "directory" then
                    out[#out + 1] = p .. "/"
                    walk(p)
                else
                    out[#out + 1] = p .. "=" .. read(p)
                end
            end
        end
    end
    walk(T)
    table.sort(out)
    return table.concat(out, "\n")
end
local function refused(name, fn, words)
    local before = snapshot()
    local ok, why = fn()
    check(name .. ": refused", ok == false, why)
    check(name .. ": says why in words", type(why) == "string" and why:find(words, 1, true) ~= nil, why)
    check(name .. ": nothing changed", snapshot() == before)
end

-- 1. The shipped files ---------------------------------------------------------------------------------------
check("the kept stock script is this fork's platform/kobo/enable-wifi.sh", STOCK == read(root .. "/platform/kobo/enable-wifi.sh"))
check("the fixed script starts the MediaTek daemons", OURS:find("wmt_launcher", 1, true) ~= nil and OURS ~= STOCK)
check("the fixed script carries the author and the licence",
    OURS:find("@Milor123", 1, true) ~= nil and OURS:find("AGPL-3.0, attribution required", 1, true) ~= nil)
for _, f in ipairs({ "autostart.sh", "on-boot.sh", "99-crossplay-autostart.rules" }) do
    check("payload " .. f .. " is in the plugin folder", read(plugin .. "/kobo/" .. f) ~= nil)
end

-- 2. Off until switched on ------------------------------------------------------------------------------------
newTree()
local before = snapshot()
check("fresh: state off", A.status().state == "off")
check("fresh: Wi-Fi script is stock", A.wifiState() == "stock")
check("fresh: no fix to put back", A.reapply() == false)
A.refresh()
A.goodStart("test")
check("fresh: nothing written by a start's housekeeping", snapshot() == before)
A.started = nil
local scheduled
A.start({}, function(s, fn) scheduled = { s, fn } end)
check("fresh: the plugin's start writes nothing", snapshot() == before)
check("good start is counted after 5 minutes", scheduled and scheduled[1] == 300)
A.started = nil

-- 3. The Wi-Fi fix on its own ---------------------------------------------------------------------------------
newTree()
check("wifi: install", A.installWifi(monza) == true)
check("wifi: enable-wifi.sh is ours", read(ENABLE) == OURS and A.wifiState() == "fixed")
check("wifi: the original is kept beside it, byte for byte", read(BACKUP) == STOCK)
check("wifi: no temporary file left", not exists(ENABLE .. ".crossplay-new") and not exists(BACKUP .. ".crossplay-new"))
check("wifi: nothing on the system partition", not exists(RULE) and not exists(DEST))
check("wifi: logged", said("CrossPlay AUTOSTART Wi-Fi fix installed"))
check("wifi: a second install is fine and keeps the stock original", A.installWifi(monza) == true and read(BACKUP) == STOCK)
check("wifi: uninstall", A.uninstallWifi() == true)
check("wifi: the original is back and the kept copy gone", read(ENABLE) == STOCK and not exists(BACKUP))

-- a KOReader update puts the stock script back
newTree()
A.installWifi(monza)
put(ENABLE, STOCK)
logged = {}
check("update: the fix is put back", A.reapply() == true and read(ENABLE) == OURS and read(BACKUP) == STOCK)
check("update: and logged", said("CrossPlay AUTOSTART Wi-Fi fix put back"))
check("update: nothing to do the next time", A.reapply() == false)
put(ENABLE, STOCK .. "# changed upstream\n")
logged = {}
check("a script CrossPlay does not know is left alone", A.reapply() == false and read(ENABLE) == STOCK .. "# changed upstream\n")
check("... and said", said("was not put back"))
check("... uninstall leaves it too and drops the kept copy", A.uninstallWifi() == true
    and read(ENABLE) == STOCK .. "# changed upstream\n" and not exists(BACKUP))

-- the fix put there by hand (no kept copy)
newTree()
put(ENABLE, OURS)
check("by hand: install keeps the stock script", A.installWifi(monza) == true and read(BACKUP) == STOCK)
os.remove(BACKUP)
check("by hand: uninstall restores stock from the plugin's copy", A.uninstallWifi() == true and read(ENABLE) == STOCK)

-- 4. Checks before anything is written -------------------------------------------------------------------------
newTree()
refused("wifi, another model", function() return A.installWifi({ model = "Kobo_spaColour" }) end, "not a Kobo Libra Colour")
A.isRoot = function() return false end
refused("wifi, not root", function() return A.installWifi(monza) end, "not running as root")
A.isRoot = function() return true end
os.remove(KO .. "/koreader.sh")
refused("wifi, no koreader.sh", function() return A.installWifi(monza) end, "koreader.sh")
newTree()
put(ENABLE, "#!/bin/sh\n# somebody else's\n")
refused("wifi, unknown script", function() return A.installWifi(monza) end, "not one CrossPlay knows")
newTree()
os.remove(ENABLE)
refused("wifi, no script", function() return A.installWifi(monza) end, "was not found")

newTree()
refused("autostart without the fix", function() return A.install(monza) end, "Wi-Fi fix for this Kobo")
local function fixedTree()
    newTree()
    put(ENABLE, OURS)
    put(BACKUP, STOCK)
end
fixedTree()
refused("autostart, another model", function() return A.install({ model = "Kobo_io" }) end, "not a Kobo Libra Colour")
refused("autostart, emulator", function() return A.install({ model = "emulator" }) end, "not a Kobo Libra Colour")
A.isRoot = function() return false end
refused("autostart, not root", function() return A.install(monza) end, "not running as root")
A.isRoot = function() return true end
os.remove(KO .. "/koreader.sh")
refused("autostart, no koreader.sh", function() return A.install(monza) end, "koreader.sh")
fixedTree()
os.execute("rmdir '" .. T .. "/etc/udev/rules.d'")
refused("autostart, no udev folder", function() return A.install(monza) end, "/etc/udev/rules.d")
fixedTree()
put(ENABLE, OURS .. "# edited\n")
refused("autostart, edited Wi-Fi script", function() return A.install(monza) end, "not one CrossPlay knows")
fixedTree()
put(T .. "/etc/init.d/rcS", "/usr/local/Kobo/nickel -platform kobo &\n")
refused("autostart, rcS without the late udevadm trigger", function() return A.install(monza) end, "rcS")
fixedTree()
os.remove(T .. "/dev/mmcblk0")
refused("autostart, boot counter unreadable", function() return A.install(monza) end, "boot counter")
fixedTree()
lfs.mkdir(ONB .. "/no-koreader-autostart")
put(ONB .. "/no-koreader-autostart/note", "x")
refused("autostart, an off-switch folder with things in it", function() return A.install(monza) end, "not empty")

-- 5. Install and uninstall ---------------------------------------------------------------------------------------
fixedTree()
put(KO .. "/autostart.strikes", "2\n")
lfs.mkdir(ONB .. "/no-koreader-autostart-turned-off-after-2-failed-starts")
put(ONB .. "/No-KOReader-Autostart", "")
reloads = 0
check("install", A.install(monza) == true)
check("install: rule, same bytes", read(RULE) == read(plugin .. "/kobo/99-crossplay-autostart.rules"))
check("install: scripts, same bytes", read(DEST .. "/autostart.sh") == read(plugin .. "/kobo/autostart.sh")
    and read(DEST .. "/on-boot.sh") == read(plugin .. "/kobo/on-boot.sh"))
for path, want in pairs({ [DEST .. "/autostart.sh"] = "rwxr-xr-x", [DEST .. "/on-boot.sh"] = "rwxr-xr-x", [RULE] = "rw-r--r--" }) do
    check("install: mode of " .. path:match("[^/]+$"), lfs.attributes(path, "permissions") == want, lfs.attributes(path, "permissions"))
end
check("install: this boot is already marked", lfs.attributes(T .. "/tmp/crossplay-autostart", "mode") == "directory")
check("install: old strikes and every off switch removed", not exists(KO .. "/autostart.strikes")
    and not exists(ONB .. "/No-KOReader-Autostart") and not exists(ONB .. "/no-koreader-autostart-turned-off-after-2-failed-starts"))
check("install: udev told", reloads == 1)
check("install: state on", A.status().state == "on")
check("uninstall", A.uninstall() == true)
check("uninstall: nothing left on the system partition", not exists(RULE) and not exists(DEST))
check("uninstall: the Wi-Fi fix stays (its own switch)", read(ENABLE) == OURS and read(BACKUP) == STOCK)
check("uninstall: udev told, state off", reloads == 2 and A.status().state == "off")

-- A failure halfway removes what was written: the rules folder refuses the last file.
fixedTree()
os.execute("chmod 555 '" .. T .. "/etc/udev/rules.d'")
before = snapshot()
local ok, why = A.install(monza)
os.execute("chmod 755 '" .. T .. "/etc/udev/rules.d'")
if ok then
    print("note: running as root, the halfway-failure case cannot be made with file modes")
else
    check("halfway: says which file", why:find("99-crossplay-autostart.rules", 1, true) ~= nil, why)
    check("halfway: no rule, no scripts, no folder", not exists(RULE) and not exists(DEST))
    check("halfway: the drive is as before", read(ENABLE) == OURS and not exists(KO .. "/autostart.strikes"))
end
-- A second kind: a script that does not read back the same.
fixedTree()
local real_open = io.open
io.open = function(path, mode)
    if mode == "rb" and path:find("on-boot.sh.crossplay-new", 1, true) then path = "/dev/null" end
    return real_open(path, mode)
end
ok, why = A.install(monza)
io.open = real_open
check("read-back: refused and named", ok == false and why:find("on-boot.sh", 1, true) ~= nil and why:find("read back", 1, true) ~= nil, why)
check("read-back: nothing left", not exists(RULE) and not exists(DEST))

-- 6. States ------------------------------------------------------------------------------------------------------
fixedTree()
A.install(monza)
check("state on: line", A.statusLine() == "Now: on.", A.statusLine())
put(ENABLE, STOCK)
local s = A.status()
check("state waiting (stock script back)", s.state == "waiting" and s.wifi == "stock")
check("state waiting: the reason", A.statusLine():find("waiting for the Wi-Fi fix", 1, true) ~= nil
    and A.statusLine():find("script is back", 1, true) ~= nil, A.statusLine())
put(ENABLE, "new upstream script\n")
check("state waiting (script changed)", A.status().state == "waiting" and A.statusLine():find("does not know it", 1, true) ~= nil)
put(ENABLE, OURS)
put(ONB .. "/no-koreader-autostart", "")
check("state off switch", A.status().state == "off_switch" and A.statusLine():find("on the drive", 1, true) ~= nil)
os.remove(ONB .. "/no-koreader-autostart")
lfs.mkdir(ONB .. "/no-koreader-autostart-turned-off-after-2-failed-starts")
check("state turned itself off", A.status().state == "auto_off"
    and A.statusLine():find("turned itself off after two failed starts", 1, true) ~= nil)
put(KO .. "/autostart.log", "CrossPlay AUTOSTART 2026-01-01 10:00:00 not starting: a computer is connected\n")
check("state line shows what the last start did", A.statusLine():find("Last start: not starting: a computer is connected", 1, true) ~= nil)

-- 7. The good-start mark, script refresh, the boot log ------------------------------------------------------------
fixedTree()
A.install(monza)
put(KO .. "/autostart.strikes", "1\n")
logged = {}
A.goodStart("KOReader has run for 5 minutes")
check("good start clears the count", not exists(KO .. "/autostart.strikes") and said("this start counts as good"))
put(DEST .. "/autostart.sh", "old version\n")
A.refresh()
check("a CrossPlay update's script replaces the installed one", read(DEST .. "/autostart.sh") == read(plugin .. "/kobo/autostart.sh")
    and lfs.attributes(DEST .. "/autostart.sh", "permissions") == "rwxr-xr-x")
os.execute("rm -r '" .. T .. "/tmp/crossplay-autostart'")
put(ENABLE, STOCK)
A.started = nil
A.start({}, function() end)
check("start: the fix goes back", read(ENABLE) == OURS)
check("start: marks that KOReader ran in this boot", read(T .. "/tmp/crossplay-autostart/ran") ~= nil)
A.started = nil

local settings = {}
put(KO .. "/autostart.log", "CrossPlay AUTOSTART a\nCrossPlay AUTOSTART b\n")
logged = {}
check("boot log: copied", A.copyLog(settings) == 2 and said("CrossPlay AUTOSTART b"))
check("boot log: not twice", A.copyLog(settings) == 0)
put(KO .. "/autostart.log", "CrossPlay AUTOSTART a\nCrossPlay AUTOSTART b\nCrossPlay AUTOSTART c\n")
logged = {}
check("boot log: only what is new", A.copyLog(settings) == 1 and said("CrossPlay AUTOSTART c") and not said("CrossPlay AUTOSTART b"))
local many = {}
for i = 1, 50 do many[i] = "CrossPlay AUTOSTART line " .. i end
put(KO .. "/autostart.log", table.concat(many, "\n") .. "\n")
check("boot log: 20 lines at most", A.copyLog(settings) == 20)

-- 8. Menu rows and the confirmation's words ---------------------------------------------------------------------
fixedTree()
local rows = A.menuRows()
check("two rows", #rows == 2)
check("row 1 wording", rows[1].text_func() == "Open KOReader when the Kobo starts" and rows[1].checked_func() == false)
check("row 2 wording", rows[2].text == "Wi-Fi fix for this Kobo" and rows[2].checked_func() == true)
A.install(monza)
check("row 1 ticked when on", rows[1].checked_func() == true)
put(ENABLE, STOCK)
check("row 1 says it needs the fix", rows[1].text_func() == "Open KOReader at start: needs Wi-Fi fix" and rows[2].checked_func() == false)
local source = read(plugin .. "/crossplay_autostart.lua")
check("no em dash in the module", not source:find("\226\128\148", 1, true))

print(string.format("%d checks, %d failed", total, failed))
if failed == 0 then print("AUTOSTART LOGIC PASS") end
os.exit(failed == 0 and 0 or 1)
