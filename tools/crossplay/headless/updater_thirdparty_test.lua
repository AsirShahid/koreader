-- CrossPlay updater: third-party plugins in crossplay-plugins.zip install only when missing or older.
-- Run: tools/crossplay/headless/run.sh tools/crossplay/headless/updater_thirdparty_test.lua SHOTS 60
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local util = require("util")
local Updater = require("crossplay_updater")

local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-60s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local function write(path, text)
    util.makePath(path:match("^(.*)/[^/]+$"))
    local fh = assert(io.open(path, "w"))
    fh:write(text)
    fh:close()
end
local function read(path)
    local fh = io.open(path, "r")
    if not fh then return nil end
    local t = fh:read("*a")
    fh:close()
    return t
end
local function plugin(dir, name, version, body, opts)
    opts = opts or {}
    local meta = opts.meta or (version and ('local _ = require("gettext")\nreturn { fullname = _("' .. name .. '"), version = "' .. version .. '", }\n')
        or 'return { fullname = "' .. name .. '" }\n')
    write(dir .. "/" .. name .. ".koplugin/_meta.lua", meta)
    write(dir .. "/" .. name .. ".koplugin/main.lua", "-- " .. body .. "\nreturn {}\n")
    if opts.marker then write(dir .. "/" .. name .. ".koplugin/" .. Updater.MARKER, "owner/repo v" .. tostring(version) .. "\n") end
end

local root = os.getenv("KO_SHOTS") .. "/updater-tp"
require("ffi/util").purgeDir(root)
local pd = root .. "/plugins"
local st = pd .. "/.crossplay-staging"
-- Installed now
plugin(pd, "crossplay", "0.3.7", "old crossplay")
plugin(pd, "kinda", "2.4.0", "kinda older")
plugin(pd, "bookshelf", "7.0.0", "bookshelf newer (updated itself)")
plugin(pd, "samever", "1.2.0", "same version live")
plugin(pd, "nover", nil, "live with no version")
-- In the update
plugin(st, "crossplay", "0.3.8", "new crossplay")
plugin(st, "kinda", "2.5.0", "kinda pinned", { marker = true })
plugin(st, "bookshelf", "6.9.0", "bookshelf pinned", { marker = true, meta = 'local _ = require("lib/bookshelf_i18n").gettext\nreturn {\n    name = "bookshelf",\n    version = "6.9.0",\n}\n' })
plugin(st, "samever", "1.2.0", "same version staged", { marker = true })
plugin(st, "nover", "1.0.0", "staged with version", { marker = true })
plugin(st, "fresh", "3.0.0", "not installed before", { marker = true })

check("metaVersion reads a _meta that requires its own module", Updater.metaVersion(st .. "/bookshelf.koplugin") == "6.9.0")
local ok, err, done, notes = Updater.install(pd, { "crossplay.koplugin", "kinda.koplugin", "bookshelf.koplugin", "samever.koplugin", "nover.koplugin", "fresh.koplugin" })
check("install ok", ok == true, tostring(err))
local installed = {}
for _, n in ipairs(done or {}) do installed[n] = true end
local function body(name) return (read(pd .. "/" .. name .. ".koplugin/main.lua") or ""):match("^%-%- ([^\n]+)") end
check("own plugin replaced", body("crossplay") == "new crossplay" and installed["crossplay.koplugin"])
check("third-party older on the reader: replaced", body("kinda") == "kinda pinned" and installed["kinda.koplugin"], notes and notes["kinda.koplugin"])
check("third-party newer on the reader: kept", body("bookshelf") == "bookshelf newer (updated itself)" and not installed["bookshelf.koplugin"], notes and notes["bookshelf.koplugin"])
check("third-party same version: kept", body("samever") == "same version live" and not installed["samever.koplugin"], notes and notes["samever.koplugin"])
check("third-party with unreadable version on the reader: kept", body("nover") == "live with no version" and not installed["nover.koplugin"], notes and notes["nover.koplugin"])
check("third-party not installed before: installed", body("fresh") == "not installed before" and installed["fresh.koplugin"], notes and notes["fresh.koplugin"])
check("marker file travels with the installed copy", lfs.attributes(pd .. "/kinda.koplugin/" .. Updater.MARKER, "mode") == "file")
check("staging and old copies cleaned up", lfs.attributes(st, "mode") == nil and lfs.attributes(pd .. "/.crossplay-old", "mode") == nil)
check("returned list is what was installed", done and #done == 3, table.concat(done or {}, ","))

-- Test offline USB zip unpack + findLocalZip
local zsrc = root .. "/zipsrc"
plugin(zsrc .. "/crossplay-plugins", "crossplay", "0.3.12", "usb crossplay")
write(zsrc .. "/crossplay-plugins/crossplay.koplugin/crossplay_version.lua", 'return "0.3.12"\n')
plugin(zsrc .. "/crossplay-plugins", "amboss", "0.1.0", "usb amboss")
local zpath = root .. "/crossplay-plugins.zip"
os.execute("cd '" .. zsrc .. "' && python3 -m zipfile -c '" .. zpath .. "' crossplay-plugins")
local pd2 = root .. "/plugins2"
plugin(pd2, "crossplay", "0.3.10", "old 0.3.10")
local ures = Updater.unpackZip(zpath, pd2, false)
check("unpackZip extracts USB crossplay-plugins.zip and reads version",
    ures and ures.ok and ures.version == "0.3.12" and #(ures.plugins or {}) == 2,
    ures and tostring(ures.version) or "nil")
local ok2, err2 = Updater.install(pd2, ures.plugins)
check("unpackZip + install upgrades 0.3.10 to 0.3.12 and adds amboss",
    ok2 and lfs.attributes(pd2 .. "/amboss.koplugin/main.lua", "mode") == "file", tostring(err2))

require("ffi/util").purgeDir(root)
io.stderr:write(failed == 0 and "UPDATER TP PASS\n" or ("UPDATER TP FAIL " .. failed .. "\n"))
UIManager:quit()
