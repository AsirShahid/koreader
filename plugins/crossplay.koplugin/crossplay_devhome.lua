-- PocketBook Verta: keep the PocketBook desktop and start KOReader separately.
-- Never require KOReader to start in order to undo a bad boot.
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local UIManager = require("ui/uimanager")
local ConfirmBox = require("ui/widget/confirmbox")
local InfoMessage = require("ui/widget/infomessage")
local _ = require("gettext")

local Home = {
    base = "/mnt/ext1",
    stock = "/ebrmain/bin/bookshelf.app",
    LEGACY = '#!/bin/sh\nexec /mnt/ext1/applications/koreader.app "$@"\n',
    READY_SECONDS = 12,
}
local preference = "crossplay_boot_mode"

function Home.file() return Home.base .. "/system/bin/bookshelf.app" end
local function parked() return Home.file() .. ".crossplay-off" end
local function launcher() return Home.base .. "/applications/koreader.app" end
local function reader() return Home.base .. "/applications/koreader/reader.lua" end

-- The firmware sees the override only while the file is named bookshelf.app. Take it out of
-- service BEFORE exec, not in an exit handler: an early hang or power cycle never reaches one.
-- All paths are fixed by this module, not taken from arguments or user settings.
local function oldScript()
    return string.format([=[#!/bin/sh
# CrossPlay Verta, guarded startup v1
hook='%s'
off='%s'
stock='%s'
ko='%s'
reader='%s'
if [ ! -e "$off" ] && [ ! -L "$off" ] && mv "$hook" "$off"; then
    sync
    if [ -x "$ko" ] && [ -x "$reader" ]; then
        export CROSSPLAY_BOOT=1
        exec "$ko" "$@"
    fi
fi
exec "$stock" "$@"
]=], Home.file(), parked(), Home.stock, launcher(), reader())
end

-- v1 exec'd KOReader as bookshelf.app: the PB635 accepted Menu key presses but
-- REQ_KEYLOCK stopped producing a lock. Keep the firmware's desktop in its own
-- task. Give it a head start, then launch KOReader in a new process group; if
-- setsid is unavailable, fail back to stock rather than sharing that task.
local function script()
    return string.format([=[#!/bin/sh
# CrossPlay Verta, guarded startup v2
hook='%s'
off='%s'
stock='%s'
ko='%s'
reader='%s'
if [ ! -e "$off" ] && [ ! -L "$off" ] && mv "$hook" "$off"; then
    sync
    if [ -x "$ko" ] && [ -x "$reader" ]; then
        (
            sleep 5 || exit 1
            kill -0 "$$" 2>/dev/null || exit 1
            export CROSSPLAY_BOOT=2
            if command -v setsid >/dev/null 2>&1; then
                exec setsid "$ko"
            else
                exec busybox setsid "$ko"
            fi
        ) </dev/null >/dev/null 2>&1 &
    fi
fi
exec "$stock" "$@"
]=], Home.file(), parked(), Home.stock, launcher(), reader())
end

local function kind(path)
    local attr, _, errno = lfs.symlinkattributes(path)
    if not attr then return errno == 2 and "missing" or "unknown" end
    if attr.mode ~= "file" or attr.size > 4096 then return "unknown" end
    local f = io.open(path, "rb")
    if not f then return "unknown" end
    local body = f:read("*a")
    f:close()
    if body == script() then return "ours" end
    if body == oldScript() then return "v1" end
    if body == Home.LEGACY then return "legacy" end
    return "unknown"
end

--- The guarded shortcut's body, so a test can put the real thing in place.
function Home.body() return script() end

function Home.enabled()
    local state = kind(Home.file())
    return state == "ours" or state == "legacy"
end

--- Will KOReader start on the next boot? That is what the menu row shows.
-- Not `enabled()`: this guarded shortcut takes itself out of service before it execs KOReader
-- (`mv "$hook" "$off"` in the script above), so during a session that started from it the file is
-- parked and enabled() reads false. A reader who tapped Try once, or Keep, then opened CrossPlay
-- inside that same session saw an empty box (Asir, Dec 13). The parked hook plus a trial or keep
-- preference is the same promise, so both count.
function Home.wanted()
    local state = kind(Home.file())
    if state == "ours" or state == "legacy" then return true end
    if state ~= "missing" then return false end
    -- A parked hook only means "on" while this session came from it: that boot consumed the hook,
    -- and onReady re-arms it a few seconds in. A crash before the UI leaves it parked with no
    -- session, and the next boot is stock.
    if not Home.armed_this_boot then return false end
    local mode = G_reader_settings and G_reader_settings:readSetting(preference)
    if mode ~= "trial" and mode ~= "keep" then return false end
    return kind(parked()) == "ours"
end

local function executable(path)
    return lfs.attributes(path, "mode") == "file" and os.execute("test -x '" .. path .. "'") == 0
end

local function move(from, to)
    if kind(to) ~= "missing" then return false, _("File already exists or is inaccessible: ") .. to end
    local ok, err = os.rename(from, to)
    if not ok then return false, err end
    return true
end

local function prepare()
    for _i, path in ipairs({ Home.stock, launcher(), reader() }) do
        if not executable(path) then return false, _("Missing or not executable: ") .. path end
    end
    local off = parked()
    local state = kind(off)
    if state == "ours" and executable(off) then return true end
    if state == "v1" then
        local saved, err = move(off, off .. ".crossplay-v1")
        if not saved then return false, err end
        state = "missing"
    end
    if state ~= "missing" then return false, _("Cannot safely reuse ") .. off end
    -- Write to the inactive path, close and read back before making it visible to the firmware.
    local f, err = io.open(off, "wb")
    if not f then return false, err end
    local wrote, write_err = f:write(script())
    local closed, close_err = f:close()
    if not wrote or not closed then return false, write_err or close_err end
    if not executable(off) then os.execute("chmod 755 '" .. off .. "'") end
    if kind(off) ~= "ours" or not executable(off) then return false, _("Could not verify ") .. off end
    return true
end

local function remember(mode)
    G_reader_settings:saveSetting(preference, mode)
    G_reader_settings:flush()
end

function Home.set(on)
    local path = Home.file()
    local state = kind(path)
    if state == "unknown" then return false, _("Unrecognized desktop shortcut. Left unchanged: ") .. path end
    if on then
        if state == "ours" then return true end
        if state == "legacy" then return false, _("Turn off the old shortcut first.") end
        local ok, err = prepare()
        if not ok then return false, err end
        remember("trial")
        return move(parked(), path)
    end
    if state == "missing" then
        -- Mid-session the guarded shortcut is parked under its own name; turning it off must move
        -- that aside too, or the next boot would still come back to KOReader.
        if kind(parked()) == "ours" then
            local ok, err = os.rename(parked(), parked() .. ".off")
            if not ok then return false, err end
        end
        remember("off")
        return true
    end
    -- The old 56-byte stub also matches a hand-installed KOReader shortcut. Keep the original.
    local ok, err = move(path, state == "legacy" and path .. ".crossplay-0.3.21" or parked())
    if ok then remember("off") end
    return ok, err
end

local function notice(text)
    UIManager:show(InfoMessage:new{ text = text, timeout = 6 })
end
local function failed(err)
    logger.warn("CrossPlay DEVHOME:", err)
    notice(_("Could not change startup:\n") .. tostring(err))
end

function Home.prompt()
    local state = kind(Home.file())
    if state == "unknown" then return failed(_("Another desktop shortcut is present. Nothing was changed.")) end
    local on = not Home.wanted()
    local text = _("Start KOReader after PocketBook?\n\nThe desktop starts first for sleep and USB. KOReader follows after a few seconds. If it fails, restart to use PocketBook alone.")
    if state == "legacy" then
        text = _("The old shortcut has no startup recovery. Save it and restore PocketBook on the next boot? You can then try the new shortcut.")
    elseif not on then
        text = _("Return to PocketBook on the next boot? Use this for USB file transfer. You can turn direct startup back on later.")
    end
    UIManager:show(ConfirmBox:new{
        text = text, ok_text = on and _("Try once") or _("Restore PocketBook"),
        ok_callback = function()
            local ok, err = Home.set(on)
            if not ok then return failed(err) end
            notice(on and _("Restart the device to try KOReader once.") or _("Restart the device to use PocketBook."))
        end,
    })
end

-- A normal app launch (including one after a failed boot) never silently reinstates the override.
function Home.onReady(from_hook)
    if not from_hook or kind(Home.file()) ~= "missing" or kind(parked()) ~= "ours" then return end
    local mode = G_reader_settings:readSetting(preference)
    local function keep()
        local ok, err = prepare()
        if ok then ok, err = move(parked(), Home.file()) end
        if not ok then return failed(err) end
        if mode ~= "keep" then remember("keep") end
        logger.info("CrossPlay DEVHOME: KOReader ready, next boot enabled")
    end
    if mode == "keep" then return keep() end
    if mode ~= "trial" then return end
    UIManager:show(ConfirmBox:new{
        text = _("Keep starting KOReader after PocketBook?\n\nTest the power button before choosing Keep. If sleep fails, choose Use PocketBook and restart."),
        ok_text = _("Keep"), cancel_text = _("Use PocketBook"),
        ok_callback = keep, cancel_callback = function() remember("off") end,
    })
end

function Home.startup()
    local boot = os.getenv("CROSSPLAY_BOOT")
    local active, off = kind(Home.file()), kind(parked())
    -- Only migrate our exact v1 bytes. Do not revive an old parked shortcut on
    -- a normal launch (e.g. crash recovery or a previous Restore PocketBook).
    if active == "v1" or (boot == "1" and active == "missing" and off == "v1") then
        local mode = G_reader_settings:readSetting(preference)
        if active == "v1" then
            local saved, err = move(Home.file(), Home.file() .. ".crossplay-v1")
            if not saved then return failed(err) end
        end
        if mode ~= "keep" and mode ~= "trial" then return end
        local ok, err = Home.set(true)
        if not ok then return failed(err) end
        logger.info("CrossPlay DEVHOME: desktop-first trial armed for next boot")
        notice(_("Restart the device to try KOReader with PocketBook running for sleep."))
        return
    end
    if boot == "2" then
        logger.info("CrossPlay DEVHOME: started separately after PocketBook")
        Home.armed_this_boot = true
        UIManager:scheduleIn(Home.READY_SECONDS, function() Home.onReady(true) end)
    end
end

return Home
