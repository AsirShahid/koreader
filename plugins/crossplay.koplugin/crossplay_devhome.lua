-- PocketBook Verta: optional, one-boot-at-a-time replacement for the desktop shortcut.
-- See koreader/koreader#11742. This is NOT a firmware replacement. Never require KOReader to start in order to
-- undo a bad boot.
--
-- PocketBook's own desktop, without a restart (CrossPlay 0.4, v2 shortcut): USB file transfer to a computer,
-- Bluetooth pairing and the firmware's settings live in PocketBook's desktop, which a direct startup replaces.
-- The v2 shortcut runs KOReader as a child instead of exec'ing it, and when KOReader ends (Exit, CrossPlay's
-- "PocketBook desktop", or the launcher giving up after repeated crashes) it execs PocketBook's desktop in the
-- same process, the way it already does when it is parked. The shortcut stays armed on disk, so the next start
-- is KOReader again. Before that exec it leaves a marker in /tmp (tmpfs on the Verta: gone at the next start), as
-- "PocketBook desktop" does before KOReader exits, so any relaunch of the desktop in this uptime (by the firmware,
-- which may restart its desktop when KOReader's task ends) is PocketBook's and never a second KOReader.
-- A v1 shortcut (CrossPlay 0.3.21 to 0.3.x) is recognised as ours and replaced by v2 at the next start, by a new
-- file renamed over it, never written in place.
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local UIManager = require("ui/uimanager")
local ConfirmBox = require("ui/widget/confirmbox")
local InfoMessage = require("ui/widget/infomessage")
local _ = require("gettext")

local Home = {
    base = "/mnt/ext1",
    stock = "/ebrmain/bin/bookshelf.app",
    handoff = "/tmp/crossplay-desktop", -- this uptime belongs to PocketBook's desktop
    LEGACY = '#!/bin/sh\nexec /mnt/ext1/applications/koreader.app "$@"\n',
    READY_SECONDS = 12,
    ASK_SECONDS = 4, -- after an app start, before asking about a direct start that did not finish
    getenv = os.getenv, -- tests replace it
}
local preference = "crossplay_boot_mode"

function Home.file() return Home.base .. "/system/bin/bookshelf.app" end
local function parked() return Home.file() .. ".crossplay-off" end
local function launcher() return Home.base .. "/applications/koreader.app" end
local function launcherBak() return Home.base .. "/system/bin/koreader.app.bak" end
local function reader() return Home.base .. "/applications/koreader/reader.lua" end

-- The firmware sees the override only while the file is named bookshelf.app. Take it out of
-- service BEFORE starting KOReader, not in an exit handler: an early hang or power cycle never reaches one.
-- All paths are fixed by this module, not taken from arguments or user settings.
local function script()
    return string.format([=[#!/bin/sh
# CrossPlay Verta, guarded startup v3
hook='%s'
off='%s'
stock='%s'
ko='%s'
bak='%s'
reader='%s'
desk='%s'
# This uptime was handed to PocketBook's desktop (CrossPlay: PocketBook desktop). /tmp is empty at every start.
if [ -e "$desk" ]; then
    exec "$stock" "$@"
fi
if [ ! -e "$off" ] && [ ! -L "$off" ] && mv "$hook" "$off"; then
    sync
    if [ ! -x "$ko" ] && [ -x "$bak" ]; then
        cp -p "$bak" "$ko" 2>/dev/null && chmod +x "$ko" 2>/dev/null && sync
    fi
    if [ -x "$ko" ] && [ -x "$reader" ]; then
        CROSSPLAY_BOOT=1 CROSSPLAY_HOOK=3 "$ko" "$@"
        # KOReader has ended: PocketBook's desktop for the rest of this uptime (USB, Bluetooth, its settings),
        # also if the firmware starts the desktop again by itself.
        : > "$desk" 2>/dev/null
        exec "$stock" "$@"
    fi
fi
exec "$stock" "$@"
]=], Home.file(), parked(), Home.stock, launcher(), launcherBak(), reader(), Home.handoff)
end

-- CrossPlay 0.4: v2 shortcut without koreader.app.bak self-heal. Recognised, and replaced by v3.
local function scriptV2()
    return string.format([=[#!/bin/sh
# CrossPlay Verta, guarded startup v2
hook='%s'
off='%s'
stock='%s'
ko='%s'
reader='%s'
desk='%s'
# This uptime was handed to PocketBook's desktop (CrossPlay: PocketBook desktop). /tmp is empty at every start.
if [ -e "$desk" ]; then
    exec "$stock" "$@"
fi
if [ ! -e "$off" ] && [ ! -L "$off" ] && mv "$hook" "$off"; then
    sync
    if [ -x "$ko" ] && [ -x "$reader" ]; then
        CROSSPLAY_BOOT=1 CROSSPLAY_HOOK=2 "$ko" "$@"
        # KOReader has ended: PocketBook's desktop for the rest of this uptime (USB, Bluetooth, its settings),
        # also if the firmware starts the desktop again by itself.
        : > "$desk" 2>/dev/null
        exec "$stock" "$@"
    fi
fi
exec "$stock" "$@"
]=], Home.file(), parked(), Home.stock, launcher(), reader(), Home.handoff)
end

-- CrossPlay 0.3.21 to 0.3.x: exec'd KOReader, so nothing ran after it. Recognised, and replaced by v2.
local function scriptV1()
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

local function kind(path)
    local attr, _, errno = lfs.symlinkattributes(path)
    if not attr then return errno == 2 and "missing" or "unknown" end
    if attr.mode ~= "file" or attr.size > 4096 then return "unknown" end
    local f = io.open(path, "rb")
    if not f then return "unknown" end
    local body = f:read("*a")
    f:close()
    if body == script() then return "ours" end
    if body == scriptV2() or body == scriptV1() then return "old" end
    if body == Home.LEGACY then return "legacy" end
    return "unknown"
end
local function ours(state) return state == "ours" or state == "old" end

--- The guarded shortcut's body, so a test can put the real thing in place (and the v1 body, as 0.3.x left it).
function Home.body() return script() end
function Home.bodyV1() return scriptV1() end
Home.kind = function(path) return kind(path) end

function Home.enabled()
    local state = kind(Home.file())
    return ours(state) or state == "legacy"
end

--- Will KOReader start on the next boot? That is what the menu row shows.
-- Not `enabled()`: this guarded shortcut takes itself out of service before it execs KOReader
-- (`mv "$hook" "$off"` in the script above), so during a session that started from it the file is
-- parked and enabled() reads false. A reader who tapped Try once, or Keep, then opened CrossPlay
-- inside that same session saw an empty box (Asir, Dec 13). The parked hook plus a trial or keep
-- preference is the same promise, so both count.
function Home.wanted()
    local state = kind(Home.file())
    if ours(state) or state == "legacy" then return true end
    if state ~= "missing" then return false end
    -- A parked hook only means "on" while this session came from it: that boot consumed the hook,
    -- and onReady re-arms it a few seconds in. A crash before the UI leaves it parked with no
    -- session, and the next boot is stock.
    if not Home.armed_this_boot then return false end
    local mode = G_reader_settings and G_reader_settings:readSetting(preference)
    if mode ~= "trial" and mode ~= "keep" then return false end
    return ours(kind(parked()))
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

local function writeVerified(path)
    local f, err = io.open(path, "wb")
    if not f then return false, err end
    local wrote, write_err = f:write(script())
    local closed, close_err = f:close()
    if not wrote or not closed then return false, write_err or close_err end
    if not executable(path) then os.execute("chmod 755 '" .. path .. "'") end
    if kind(path) ~= "ours" or not executable(path) then return false, _("Could not verify ") .. path end
    return true
end

--- Replaces an older CrossPlay shortcut at `path` (v1) by this version's: written beside it, read back, then
-- renamed over it, so the name always holds a whole script and a shell reading the old one keeps its own copy.
local function refresh(path)
    if kind(path) ~= "old" then return true end
    local new = path .. ".crossplay-new"
    os.remove(new)
    local ok, err = writeVerified(new)
    if ok then ok, err = os.rename(new, path) end
    if not ok then
        os.remove(new)
        logger.warn("CrossPlay DEVHOME: could not update the startup shortcut " .. path .. ":", err)
        return false, err
    end
    logger.info("CrossPlay DEVHOME: startup shortcut updated to v2 (KOReader's end opens PocketBook's desktop): " .. path)
    return true
end

--- Brings a v1 shortcut, armed or parked, to v2. Every start; a no-op once done.
function Home.refresh()
    local ok1, err1 = refresh(Home.file())
    local ok2, err2 = refresh(parked())
    return ok1 and ok2, err1 or err2
end

local function prepare()
    for _i, path in ipairs({ Home.stock, launcher(), reader() }) do
        if not executable(path) then return false, _("Missing or not executable: ") .. path end
    end
    local off = parked()
    local state = kind(off)
    if state == "old" then
        local ok, err = refresh(off)
        if not ok then return false, err end
        state = kind(off)
    end
    if state == "ours" and executable(off) then return true end
    if state ~= "missing" then return false, _("Cannot safely reuse ") .. off end
    -- Write to the inactive path, close and read back before making it visible to the firmware.
    return writeVerified(off)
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
        if ours(state) then return refresh(path) end
        if state == "legacy" then return false, _("Turn off the old shortcut first.") end
        local ok, err = prepare()
        if not ok then return false, err end
        remember("trial")
        return move(parked(), path)
    end
    if state == "missing" then
        -- Mid-session the guarded shortcut is parked under its own name; turning it off must move
        -- that aside too, or the next boot would still come back to KOReader.
        if ours(kind(parked())) then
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
    local text = _("Try KOReader on the next boot?\n\nFor USB file transfer, Bluetooth and PocketBook's settings, CrossPlay's \"PocketBook desktop\" opens PocketBook's own home screen without a restart. After KOReader opens, choose whether to keep it. If startup fails, restart the device to return to PocketBook.")
    if state == "legacy" then
        text = _("The old shortcut has no startup recovery. Save it and restore PocketBook on the next boot? You can then try the new shortcut.")
    elseif not on then
        text = _("Return to PocketBook on the next boot? You can turn direct startup back on later.\n\nFor USB file transfer or Bluetooth only, \"PocketBook desktop\" in CrossPlay is enough: it needs no restart and keeps this setting.")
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
    if not from_hook or kind(Home.file()) ~= "missing" or not ours(kind(parked())) then return end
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
        text = _("Keep starting in KOReader?\n\nFor USB file transfer or Bluetooth, use “PocketBook desktop” in CrossPlay: PocketBook's home screen opens without a restart, and the next start is KOReader again."),
        ok_text = _("Keep"), cancel_text = _("Use PocketBook"),
        ok_callback = keep, cancel_callback = function() remember("off") end,
    })
end

--- A kept direct startup whose last start never got as far as onReady, seen from a start out of PocketBook's
-- desktop: the shortcut took itself out of service before it ran KOReader and nothing put it back (KOReader hung,
-- crashed or lost power in its first seconds). The boot after that is PocketBook's, by design, and so is every
-- later one. Until 0.5.9 nothing said so: on Dec 20 the Verta's KOReader froze one second into a start, and the
-- reader found PocketBook's home screen, its own lock picture in place of his wallpapers, and no reason.
function Home.failedStart()
    if Home.getenv("CROSSPLAY_BOOT") == "1" then return false end
    if not G_reader_settings or G_reader_settings:readSetting(preference) ~= "keep" then return false end
    return kind(Home.file()) == "missing" and ours(kind(parked()))
end

--- Says what happened and asks, once per start, whether the next start should be KOReader again. Never silent:
-- a start out of PocketBook's desktop still does not put the shortcut back by itself.
function Home.afterFailedStart()
    if not Home.failedStart() then return false end
    local box = ConfirmBox:new{
        text = _("The last start straight into KOReader did not finish, so the reader now starts in PocketBook (with PocketBook's lock picture instead of your wallpapers).\n\nStart straight into KOReader again?"),
        ok_text = _("Start in KOReader"), cancel_text = _("Use PocketBook"),
        -- One of the two buttons: a tap beside the box or Back would otherwise be "Use PocketBook" for good, and
        -- the box comes up by itself, possibly under a touch that is already on its way (or in a pocket).
        dismissable = false,
        flush_events_on_show = true,
        ok_callback = function()
            local ok, err = prepare()
            if ok then ok, err = move(parked(), Home.file()) end
            if not ok then return failed(err) end
            logger.info("CrossPlay DEVHOME: direct startup turned back on after a start that did not finish; next boot enabled")
            notice(_("Restart the reader to start in KOReader."))
        end,
        cancel_callback = function()
            remember("off")
            logger.info("CrossPlay DEVHOME: direct startup left off after a start that did not finish (Use PocketBook)")
        end,
    }
    -- Whatever else closes the box (the Home button, a Close sent to every window when the firmware shuts down)
    -- is not an answer: ConfirmBox's own onClose would call cancel_callback, which is "Use PocketBook" for good.
    -- The box goes away, nothing is written, and the next start asks again.
    function box:onClose()
        logger.info("CrossPlay DEVHOME: the question was put away without an answer; the next start asks again")
        UIManager:close(self)
        return true
    end
    UIManager:show(box)
    return true
end

function Home.startup()
    -- A v1/v2 shortcut, armed or parked, becomes v3 (never the file a running shell reads: that is v3 already).
    local okr, errr = pcall(Home.refresh)
    if not okr then logger.warn("CrossPlay DEVHOME: shortcut update failed:", errr) end
    -- Keep a backup of koreader.app outside applications/ in case a firmware OTA removes it (koreader#12693).
    pcall(function()
        local src, dst = launcher(), launcherBak()
        local sa = lfs.attributes(src)
        local da = lfs.attributes(dst)
        if sa and sa.mode == "file" and (not da or da.size ~= sa.size) then
            local f = io.open(src, "rb")
            if f then
                local data = f:read("*a")
                f:close()
                local out = io.open(dst, "wb")
                if out then
                    out:write(data)
                    out:close()
                    os.execute("chmod +x '" .. dst .. "' 2>/dev/null")
                end
            end
        end
    end)
    if Home.getenv("CROSSPLAY_BOOT") == "1" then
        Home.armed_this_boot = true
        UIManager:scheduleIn(Home.READY_SECONDS, function() Home.onReady(true) end)
    elseif Home.failedStart() then
        logger.warn("CrossPlay DEVHOME: the last start straight into KOReader did not finish (its shortcut is still parked), so this start came from PocketBook's desktop; asking whether to turn it back on")
        UIManager:scheduleIn(Home.ASK_SECONDS, function() Home.afterFailedStart() end)
    end
end

--- How this KOReader was started: "hook" (the v2/v3 shortcut, which opens PocketBook's desktop when KOReader
-- ends), "oldhook" (a v1 shortcut, which exec'd KOReader: nothing runs after it), "app" (PocketBook's desktop
-- started it, and is underneath).
function Home.session()
    if Home.getenv("CROSSPLAY_BOOT") ~= "1" then return "app" end
    local hk = Home.getenv("CROSSPLAY_HOOK")
    return (hk == "2" or hk == "3") and "hook" or "oldhook"
end

--- KOReader ends the way its own Exit does (Event "Exit": the book is closed and saved, then UIManager:quit).
function Home.exit()
    local Event = require("ui/event")
    UIManager:broadcastEvent(Event:new("Exit"))
end

local function handOff()
    local f, err = io.open(Home.handoff, "wb")
    if not f then return false, err end
    f:write(os.date("%Y-%m-%d %H:%M:%S") .. " CrossPlay: PocketBook's desktop until the next start\n")
    f:close()
    if lfs.attributes(Home.handoff, "mode") ~= "file" then return false, _("Could not write ") .. Home.handoff end
    return true
end

--- "PocketBook desktop": PocketBook's own home screen now, for USB transfer, Bluetooth and its settings, without
-- a restart and without touching the next start. Returns what it did ("handoff", "exit", or nil and why).
function Home.openDesktop()
    if kind(Home.file()) == "legacy" then
        failed(_("The old desktop shortcut cannot hand over to PocketBook. Turn off \"Start straight into KOReader\" first."))
        return nil, "legacy"
    end
    local session = Home.session()
    if session == "oldhook" then
        logger.info("CrossPlay DEVHOME: PocketBook desktop asked in a start from the v1 shortcut: restart once first")
        notice(_("This start came from the previous version's shortcut, which cannot open PocketBook's desktop afterwards. It is updated now: restart the device once, then this works."))
        return nil, "oldhook"
    end
    local next_ko = ours(kind(Home.file()))
    local text
    if session == "app" then
        text = _("Close KOReader and go back to PocketBook's desktop?")
    elseif next_ko then
        text = _("Open PocketBook's desktop?\n\nKOReader closes and PocketBook's own home screen opens: connect to a computer to transfer files, pair Bluetooth headphones, change its settings.\n\nThe next start is KOReader again. To come back sooner, open KOReader from PocketBook's applications.")
    else
        text = _("Open PocketBook's desktop?\n\nKOReader closes and PocketBook's own home screen opens.\n\nDirect startup is not kept yet, so the next start is PocketBook too.")
    end
    UIManager:show(ConfirmBox:new{
        text = text, ok_text = _("Open PocketBook"),
        ok_callback = function()
            if session == "hook" then
                local ok, err = handOff()
                if not ok then return failed(err) end
            end
            logger.info(string.format("CrossPlay DEVHOME: to PocketBook's desktop (%s start); next start: %s", session,
                (session == "app" and Home.enabled() or next_ko) and "KOReader" or "PocketBook"))
            Home.exit()
        end,
    })
    return session == "app" and "exit" or "handoff"
end

return Home
