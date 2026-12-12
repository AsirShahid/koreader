--[[--
Key tester: a full screen widget that lists the last few key events KOReader receives
(key name, press / repeat / release, and how long the key has been held).

It sits on top of everything, so keys pressed while it is open are only shown here
and never reach the reader. Tap the screen or press Back to close it.
]]

local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local InputContainer = require("ui/widget/container/inputcontainer")
local LeftContainer = require("ui/widget/container/leftcontainer")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local time = require("ui/time")
local logger = require("logger")
local _ = require("gettext")
local Screen = Device.screen

local MAX_ROWS = 12

local KeyTester = InputContainer:extend{
    name = "buttonshortcuts_keytester",
    covers_fullscreen = true,
    modal = true,
    on_close = nil, -- optional function called after closing
}

function KeyTester:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    self.events = {}      -- newest first
    self.count = 0
    self.pressed_at = {} -- key name -> time of last press
    self.ges_events = {
        TapClose = {
            GestureRange:new{ ges = "tap", range = self.dimen },
        },
    }
    self:build()
end

function KeyTester:build()
    local pad = Size.padding.large
    local inner_w = self.dimen.w - 2 * pad - 2 * Size.border.window
    local title = TextWidget:new{
        text = _("Key tester"),
        face = Font:getFace("x_smalltfont", 30),
        bold = true,
    }
    local hint = TextBoxWidget:new{
        text = _("Press the physical buttons. Each press, repeat and release is listed below with the key name KOReader received and how long the key was held. Buttons KOReader does not know about show nothing.\n\nTap the screen or press Back to close."),
        face = Font:getFace("cfont", 22),
        width = inner_w,
    }
    local col = { math.floor(inner_w * 0.10), math.floor(inner_w * 0.34), math.floor(inner_w * 0.24), math.floor(inner_w * 0.32) }
    local row_face = Font:getFace("infont", 26)
    local function row(cells, bold)
        local group = HorizontalGroup:new{}
        for i, text in ipairs(cells) do
            table.insert(group, LeftContainer:new{
                dimen = Geom:new{ w = col[i], h = Size.item.height_default },
                TextWidget:new{ text = text, face = row_face, bold = bold, max_width = col[i] },
            })
        end
        return group
    end

    local list = VerticalGroup:new{ align = "left" }
    table.insert(list, row({ "#", _("Key"), _("Event"), _("Held") }, true))
    if #self.events == 0 then
        table.insert(list, VerticalSpan:new{ width = Size.span.vertical_large })
        table.insert(list, TextWidget:new{ text = _("Waiting for a key press..."), face = row_face })
    end
    for _j, ev in ipairs(self.events) do
        table.insert(list, row({
            tostring(ev.n),
            ev.name,
            ev.kind,
            ev.ms and (tostring(ev.ms) .. " ms") or "-",
        }))
    end

    local content = VerticalGroup:new{
        align = "left",
        title,
        VerticalSpan:new{ width = Size.span.vertical_large },
        hint,
        VerticalSpan:new{ width = Size.span.vertical_large * 2 },
        list,
    }
    self[1] = FrameContainer:new{
        width = self.dimen.w,
        height = self.dimen.h,
        background = Blitbuffer.COLOR_WHITE,
        bordersize = Size.border.window,
        padding = pad,
        content,
    }
end

function KeyTester:record(kind, key)
    local name = tostring(key)
    local now = time.now()
    local ms
    if kind == "press" then
        self.pressed_at[name] = now
    else
        local t0 = self.pressed_at[name]
        ms = t0 and time.to_ms(now - t0) or nil
        if kind == "release" then
            self.pressed_at[name] = nil
        end
    end
    self.count = self.count + 1
    -- Also to the device log, so key names reach the sync server without a photo.
    logger.info(string.format("ButtonShortcuts KEY %s %s%s", name, kind, ms and (" " .. tostring(ms) .. " ms") or ""))
    table.insert(self.events, 1, { n = self.count, name = name, kind = kind, ms = ms })
    while #self.events > MAX_ROWS do
        table.remove(self.events)
    end
    self:build()
    UIManager:setDirty(self, "ui")
end

local function isBack(key)
    local back = Device.input and Device.input.group and Device.input.group.Back
    return back ~= nil and key:match({ back })
end

function KeyTester:onKeyPress(key)
    if isBack(key) then
        logger.info("ButtonShortcuts KEY " .. tostring(key) .. " press (Back: closed the tester)")
        self:onTapClose()
    else
        self:record("press", key)
    end
    return true
end

function KeyTester:onKeyRepeat(key)
    if not isBack(key) then
        self:record("repeat", key)
    end
    return true
end

function KeyTester:onKeyRelease(key)
    if not isBack(key) then
        self:record("release", key)
    end
    return true
end

function KeyTester:onTapClose()
    UIManager:close(self)
    return true
end

function KeyTester:onCloseWidget()
    if self.on_close then
        self.on_close()
        self.on_close = nil
    end
    UIManager:setDirty(nil, "ui")
end

return KeyTester
