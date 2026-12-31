--[[--
The download meter on screen: a box with what is downloading, a bar when the size is known, how much has
come, how fast, and buttons (Cancel, or Skip and Stop). It stays invisible for the first moment, so a
quick request never flashes the screen.

  MeterUI.run(task, opts)    inside Trapper:wrap: runs task in a subprocess with the box up, as
                             Trapper:dismissableRunInSubprocess does, and reads the subprocess's
                             progress file each second. Returns completed, choice, task's results...
  MeterUI.offload(fn, opts)  for code written as `body, err = get(url)`: inside MeterUI.wrap the request
                             runs in a subprocess behind the box; anywhere else it runs in place. Either
                             way it is tracked and logged (crossplay_meter). Cancelled: nil, "stopped".
  MeterUI.wrap(fn)           runs fn in a Trapper coroutine where offload may use the box.
]]

local Blitbuffer = require("ffi/blitbuffer")
local ButtonTable = require("ui/widget/buttontable")
local CenterContainer = require("ui/widget/container/centercontainer")
local DataStorage = require("datastorage")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local ProgressWidget = require("ui/widget/progresswidget")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local logger = require("logger")
local _ = require("gettext")
local Screen = Device.screen

local Meter = require("crossplay_meter")

local MeterDialog = InputContainer:extend{
    name = "crossplay_meter",
    title = nil,
    detail = nil,
    buttons = nil,       -- { { id = "skip", text = "Skip" }, ... }; the last one is what Back does
    modal = true,
    invisible = true,    -- UIManager skips the repaint on close while nothing was drawn
    choice = nil,
}

function MeterDialog:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    self.width = math.floor(math.min(Screen:getWidth(), Screen:getHeight()) * 0.84)
    self.buttons = self.buttons or { { id = "cancel", text = _("Cancel") } }
    if Device:isTouchDevice() then
        -- Taps outside the box are swallowed, so nothing underneath reacts while it waits.
        self.ges_events.TapOutside = { GestureRange:new{ ges = "tap", range = self.dimen } }
    end
    if Device:hasKeys() then
        self.key_events.Close = { { Device.input.group.Back } }
    end
    self:rebuild()
end

function MeterDialog:rebuild()
    local pad = Size.padding.large
    local inner_w = self.width - 2 * (pad + Size.border.window)
    local group = VerticalGroup:new{ align = "left" }
    table.insert(group, TextBoxWidget:new{
        text = self.title or _("Downloading"), face = Font:getFace("tfont"), bold = true, width = inner_w,
    })
    if self.detail and self.detail ~= "" then
        table.insert(group, VerticalSpan:new{ width = Size.span.vertical_default })
        table.insert(group, TextBoxWidget:new{ text = self.detail, face = Font:getFace("cfont", 20), width = inner_w })
    end
    local line, fraction = Meter.describe(self.view or { bytes = 0, phase = "starting", elapsed_ms = 0 })
    table.insert(group, VerticalSpan:new{ width = Size.span.vertical_large })
    -- The bar keeps its place even before the size is known, so the box does not jump when it appears.
    table.insert(group, ProgressWidget:new{
        width = inner_w, height = Screen:scaleBySize(12), percentage = fraction or 0,
        fillcolor = fraction and Blitbuffer.COLOR_DARK_GRAY or Blitbuffer.COLOR_WHITE,
        bordersize = fraction and Size.border.thin or 0, margin_h = 0, margin_v = 0, radius = 0,
    })
    table.insert(group, VerticalSpan:new{ width = Size.span.vertical_default })
    table.insert(group, TextBoxWidget:new{ text = line, face = Font:getFace("cfont", 20), width = inner_w })
    table.insert(group, VerticalSpan:new{ width = Size.span.vertical_large })
    local row = {}
    for _i, b in ipairs(self.buttons) do
        local id = b.id
        table.insert(row, { text = b.text, callback = function() self:choose(id) end })
    end
    table.insert(group, ButtonTable:new{ width = inner_w, buttons = { row }, zero_sep = true, show_parent = self })
    self.frame = FrameContainer:new{
        background = Blitbuffer.COLOR_WHITE,
        radius = Size.radius.window,
        bordersize = Size.border.window,
        padding = pad,
        group,
    }
    self[1] = CenterContainer:new{ dimen = self.dimen, self.frame }
end

function MeterDialog:paintTo(bb, x, y)
    if self.invisible then return end
    InputContainer.paintTo(self, bb, x, y)
end

function MeterDialog:boxRegion()
    local size = self.frame:getSize()
    return Geom:new{
        x = math.floor((self.dimen.w - size.w) / 2), y = math.floor((self.dimen.h - size.h) / 2),
        w = size.w, h = size.h,
    }
end

--- Shows the latest numbers. The box keeps its size when it can; when it grows or shrinks, what is
-- underneath is repainted too.
--
-- On the Verta each second's update is a "fast" refresh. On the Libra Colour that is the panel's DU mode, which drives
-- a pixel to black or white and leaves one that should be gray as it was: the gray bar never grew, and the numbers
-- broke up (Asir, Dec 30: "The progress bar when updating/downloading stuff doesn't work properly in my libra").
-- "ui" there: it draws gray, does not flash, and is done well within the second.
local function twoTone() return require("crossplay_device").has("fast_is_two_tone") end

function MeterDialog:refresh()
    local before = (not self.invisible) and self:boxRegion() or nil
    self:rebuild()
    if self.invisible then return end
    local after = self:boxRegion()
    if before and (before.w ~= after.w or before.h ~= after.h) then
        UIManager:setDirty("all", "ui", before:combine(after))
    else
        UIManager:setDirty(self, twoTone() and "ui" or "fast", after)
    end
end

function MeterDialog:show()
    if not self.invisible then return end
    self.invisible = false
    self:rebuild()
    UIManager:setDirty(self, "ui", self:boxRegion())
end

function MeterDialog:setDetail(text)
    self.detail = text
    if not self.invisible then self:refresh() end
end

function MeterDialog:choose(id)
    self.choice = id
    local cb = self.dismiss_callback
    self.dismiss_callback = nil
    if cb then cb() end
end

function MeterDialog:onTapOutside() return true end

function MeterDialog:onClose()
    local last = self.buttons[#self.buttons]
    self:choose(last and last.id or "cancel")
    return true
end

local MeterUI = {
    Dialog = MeterDialog,
    SHOW_AFTER_MS = 800,
    contexts = setmetatable({}, { __mode = "k" }),
    dialogs = setmetatable({}, { __mode = "k" }),
    active = 0,
}

--- True while any MeterUI.run subprocess, MeterUI.wrap coroutine, or kept MeterDialog is active.
-- Checked by WifiSaver so long multi-file downloads (Sync Books, News, Updates, AMBOSS) never lose Wi-Fi mid-run.
function MeterUI.isBusy()
    if (MeterUI.active or 0) > 0 or next(MeterUI.contexts) ~= nil then return true end
    for dlg in pairs(MeterUI.dialogs) do
        if dlg.shown then return true end
    end
    return false
end

function MeterUI.dialog(opts)
    opts = opts or {}
    return MeterDialog:new{ title = opts.title, detail = opts.detail, buttons = opts.buttons }
end

function MeterUI.close(dialog)
    if not dialog then return end
    MeterUI.dialogs[dialog] = nil
    if not dialog.shown then return end
    local region = (not dialog.invisible) and dialog:boxRegion() or nil
    UIManager:close(dialog, region and "ui" or nil, region)
    dialog.shown = false
    dialog.invisible = true
end

local seq = 0
local function progressPath()
    seq = seq + 1
    local dir = require("crossplay_tmp").dir() -- not <data>/cache itself: see crossplay_tmp.lua
    return string.format("%s/crossplay-meter-%d-%d.txt", dir, os.time(), seq)
end

--- Runs task in a subprocess with the meter up. Call inside Trapper:wrap; elsewhere it runs in place.
-- opts: dialog (reuse one across steps) or title, detail and buttons for a new one; detail (for a reused
-- dialog); total (expected bytes); budget_ms (dismissed with choice "budget" after this long);
-- keep (leave the dialog up afterwards). Returns completed, choice, and task's results.
function MeterUI.run(task, opts)
    opts = opts or {}
    if not coroutine.running() then
        MeterUI.active = (MeterUI.active or 0) + 1
        local res = table.pack(pcall(task))
        MeterUI.active = math.max(0, (MeterUI.active or 1) - 1)
        if not res[1] then error(res[2], 0) end
        return true, nil, unpack(res, 2, res.n)
    end
    local dialog = opts.dialog or MeterUI.dialog(opts)
    if opts.dialog and opts.detail then dialog.detail = opts.detail end
    dialog.choice = nil
    local path = progressPath()
    os.remove(path)
    local started = Meter.clock()
    local window = Meter.window()
    dialog.view = Meter.view(nil, started, nil, { total = opts.total, started = started })
    if dialog.shown then
        MeterUI.dialogs[dialog] = true
        dialog:refresh()
    else
        dialog:rebuild()
        UIManager:show(dialog)
        dialog.shown = true
        MeterUI.dialogs[dialog] = true
    end
    local running = true
    local tick
    tick = function()
        if not running then return end
        local now = Meter.clock()
        dialog.view = Meter.view(Meter.readProgress(path), now, window, { total = opts.total, started = started })
        if dialog.invisible then
            if now - started >= (opts.show_after_ms or MeterUI.SHOW_AFTER_MS) then dialog:show() end
        else
            dialog:refresh()
        end
        if opts.budget_ms and now - started >= opts.budget_ms and not dialog.choice then
            dialog:choose("budget")
            return
        end
        UIManager:scheduleIn(1, tick)
    end
    UIManager:scheduleIn(math.min(opts.show_after_ms or MeterUI.SHOW_AFTER_MS, 1000) / 1000, tick)
    local total = opts.total
    MeterUI.active = (MeterUI.active or 0) + 1
    local ok, res = pcall(function()
        return table.pack(Trapper:dismissableRunInSubprocess(function()
            Meter.child = { path = path, total = total }
            return task()
        end, dialog))
    end)
    MeterUI.active = math.max(0, (MeterUI.active or 1) - 1)
    running = false
    UIManager:unschedule(tick)
    -- Trapper leaves its callback on the widget; a tap after the run must not resume anything.
    dialog.dismiss_callback = nil
    if not ok then
        os.remove(path)
        os.remove(path .. ".tmp")
        if not opts.keep then MeterUI.close(dialog) end
        error(res, 0)
    end
    if not res[1] then
        -- Ended from here: the subprocess never wrote its log lines, so write them from what it reported.
        local t = Meter.revive(Meter.readProgress(path))
        if t then
            t:finish(({ skip = "skipped", budget = "cut at the budget", stop = "stopped", cancel = "cancelled" })[dialog.choice]
                or ("ended (" .. tostring(dialog.choice) .. ")"))
        end
    end
    os.remove(path)
    os.remove(path .. ".tmp")
    if not opts.keep then MeterUI.close(dialog) end
    return res[1], dialog.choice, unpack(res, 2, res.n)
end

function MeterUI.inContext()
    local co = coroutine.running()
    return co ~= nil and MeterUI.contexts[co] == true
end

--- Runs fn in a Trapper coroutine where MeterUI.offload puts requests behind the meter. An error in fn
-- is raised again outside the coroutine, so it surfaces as it did before.
function MeterUI.wrap(fn)
    Trapper:wrap(function()
        local co = coroutine.running()
        MeterUI.contexts[co] = true
        local ok, err = xpcall(fn, debug.traceback)
        MeterUI.contexts[co] = nil
        if not ok then
            logger.err("CrossPlay: error in a metered task:", err)
            UIManager:nextTick(function() error(err, 0) end)
        end
    end)
end

--- See the module comment. opts: tag and url (for the log), title and detail (for the box), total,
-- quiet, outcome (as Meter.track), in_place (never offload: callbacks that must run here).
function MeterUI.offload(fn, opts)
    opts = opts or {}
    local tracked = function() return Meter.track(opts.tag or "HTTP", opts.url or "", fn, opts) end
    if opts.in_place or not MeterUI.inContext() then return tracked() end
    local res = table.pack(MeterUI.run(tracked, opts))
    if not res[1] then return nil, "stopped" end
    return unpack(res, 3, res.n)
end

return MeterUI
