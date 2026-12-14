--[[--
What the open shelf app wants the sleep screen to show (CrossPlay 0.4).

Apps WRITE here when their own state changes; the lock and KOReader's sleep screen only READ, at the moment
the reader goes to sleep and when a written status says it changes. Nothing here calls back into an app, so a
lock never runs app code half-way through something, and what it shows is always the app's last word (the
"cached" status). Plain data only.

  SleepStatus.set(id, spec)    spec (all optional):
      keep = true      this screen IS the sleep screen (Sign): nothing is drawn over it, the page stays as it is.
      text = "..."     one short status line for the band at the bottom of the sleep screen (Pomodoro:
                       "Focus ends 3:25 PM").
      until_time = t   (os.time()) when `text` stops being true; from then on `after_text` is shown instead. The
                       Verta's lock wakes the reader then and redraws the band ("Focus done at 3:25 PM").
      after_text = "..."
      awake = true     hold off the idle auto-lock while set (a running timer).
  SleepStatus.clear(id)
  SleepStatus.state(now)       -> { keep = id or nil, lines = { ... }, next_change = t or nil, awake = id or nil }
  SleepStatus.lockOwner()      -> "crossplay"  the reader's own lock draws the sleep screen (Verta, direct startup)
                                  "firmware"   PocketBook draws its lock picture over KOReader (opened by hand)
                                  "koreader"   KOReader's sleep screen (other devices, the emulator)
  SleepStatus.generation       bumped on every set or clear, so a reader can tell that something changed.

Nothing is drawn on the sleep screen unless an app has left a status: no clock, date or battery band of its own.
On the Verta (direct startup) verta_lock.lua reads this; elsewhere KOReader's sleep screen keeps a kept screen, and
`awake` pauses KOReader's auto-suspend (PluginShare.pause_auto_suspend, only ever cleared if this set it).
]]

local SleepStatus = {
    entries = {},
    order = {},
    generation = 0,
}

local function copy(spec)
    local out = {}
    for k, v in pairs(spec or {}) do out[k] = v end
    return out
end

-- KOReader's auto-suspend (Kindle, Kobo; the Verta's own idle lock reads `awake` itself) is paused while an app
-- holds the reader awake. Plain Lua (the core tests) has no pluginshare: nothing to do.
local function syncAutoSuspend()
    local ok, PluginShare = pcall(require, "pluginshare")
    if not ok or type(PluginShare) ~= "table" then return end
    local want = false
    for _i, id in ipairs(SleepStatus.order) do
        if SleepStatus.entries[id] and SleepStatus.entries[id].awake then want = true end
    end
    if want and not SleepStatus.paused_autosuspend then
        SleepStatus.paused_autosuspend = true
        PluginShare.pause_auto_suspend = true
    elseif not want and SleepStatus.paused_autosuspend then
        SleepStatus.paused_autosuspend = nil
        PluginShare.pause_auto_suspend = false
    end
end

function SleepStatus.set(id, spec)
    if type(id) ~= "string" or id == "" then return end
    if not SleepStatus.entries[id] then table.insert(SleepStatus.order, id) end
    SleepStatus.entries[id] = copy(spec)
    SleepStatus.generation = SleepStatus.generation + 1
    syncAutoSuspend()
end

function SleepStatus.clear(id)
    if not SleepStatus.entries[id] then return end
    SleepStatus.entries[id] = nil
    for i, v in ipairs(SleepStatus.order) do
        if v == id then table.remove(SleepStatus.order, i) break end
    end
    SleepStatus.generation = SleepStatus.generation + 1
    syncAutoSuspend()
end

function SleepStatus.reset()
    SleepStatus.entries, SleepStatus.order = {}, {}
    SleepStatus.generation = SleepStatus.generation + 1
    syncAutoSuspend()
end

--- What the sleep screen should show at `now` (os.time()). The latest writer wins `keep`; lines keep the
-- order the apps first wrote them in.
function SleepStatus.state(now)
    now = now or os.time()
    local st = { lines = {} }
    for _i, id in ipairs(SleepStatus.order) do
        local e = SleepStatus.entries[id]
        if e then
            if e.keep then st.keep = id end
            if e.awake then st.awake = id end
            local text = e.text
            local t = tonumber(e.until_time)
            if t then
                if now >= t then
                    text = e.after_text
                elseif not st.next_change or t < st.next_change then
                    st.next_change = t
                end
            end
            if type(text) == "string" and text ~= "" then st.lines[#st.lines + 1] = text end
        end
    end
    return st
end

function SleepStatus.keep() return SleepStatus.state().keep ~= nil end
function SleepStatus.awake() return SleepStatus.state().awake ~= nil end

--- Who draws the sleep screen on this reader, so an app can say what will happen (Sign's note).
function SleepStatus.lockOwner()
    local Lock = package.loaded["verta_lock"]
    if type(Lock) == "table" and Lock.device ~= nil then return "crossplay" end
    local ok, Device = pcall(require, "device")
    if ok and Device and Device.isPocketBook and Device:isPocketBook() then return "firmware" end
    return "koreader"
end

--- True while the reader is asleep behind CrossPlay's lock or KOReader's sleep screen. An app that ticks (a
-- countdown) skips its repaint then: the screen under the lock is not looked at, and a repaint there could show
-- through a see-through sleep picture. It recomputes from the clock when it paints again after the wake.
function SleepStatus.isAsleep()
    local Lock = package.loaded["verta_lock"]
    if type(Lock) == "table" and Lock.locked then return true end
    local Screensaver = package.loaded["ui/screensaver"]
    return type(Screensaver) == "table" and (Screensaver.screensaver_widget ~= nil or Screensaver._crossplay_kept ~= nil)
end

--- KOReader's own sleep screen (Kindle, Kobo, the emulator; the Verta's lock calls it too): a kept screen is left
-- as it is. Installed once by the shelf plugin.
function SleepStatus.installScreensaverHook()
    local okS, Screensaver = pcall(require, "ui/screensaver")
    if not okS or type(Screensaver) ~= "table" or Screensaver._crossplay_sleepstatus then return false end
    Screensaver._crossplay_sleepstatus = true
    local show, close = Screensaver.show, Screensaver.close
    Screensaver.show = function(self, ...)
        local st = SleepStatus.state()
        if st.keep then
            self._crossplay_kept = st.keep
            require("logger").info("SleepStatus: " .. st.keep .. " keeps its screen as the sleep screen")
            return
        end
        self._crossplay_kept = nil
        return show(self, ...)
    end
    Screensaver.close = function(self, ...)
        if self._crossplay_kept then
            self._crossplay_kept = nil
            return
        end
        return close(self, ...)
    end
    return true
end

return SleepStatus
