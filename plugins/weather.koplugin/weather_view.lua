--[[--
Full-screen weather view. Portrait: one column. Landscape: current conditions
and the 7-day list side by side, with the hourly strip underneath.
If the content is taller than the screen, all fonts are scaled down to fit.
--]]

local Blitbuffer = require("ffi/blitbuffer")
local ButtonTable = require("ui/widget/buttontable")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InputContainer = require("ui/widget/container/inputcontainer")
local LeftContainer = require("ui/widget/container/leftcontainer")
local LineWidget = require("ui/widget/linewidget")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TitleBar = require("ui/widget/titlebar")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local WeatherUtil = require("weather_util")
local T = require("ffi/util").template
local _ = require("gettext")
local Screen = Device.screen

local WeatherView = InputContainer:extend{
    name = "weather_view",
    covers_fullscreen = true,
    -- set by the caller:
    summary = nil,       -- result of WeatherUtil.summarize()
    title = nil,         -- location label
    status = nil,        -- e.g. "Updated 3:45 PM"
    units = "imperial",
    twelve_hour = false,
    on_refresh = nil,    -- function()
    on_close = nil,      -- function()
}

function WeatherView:init()
    self.key_events = {}
    if Device:hasKeys() then
        self.key_events.Close = { { Device.input.group.Back } }
    end
    self:rebuild()
end

function WeatherView:rebuild()
    local W, H = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = W, h = H }
    local scale = 1
    local frame
    for _i = 1, 6 do
        local total
        frame, total = self:buildFrame(W, H, scale)
        if total <= H then
            break
        end
        scale = scale * (H / total) * 0.97
    end
    self[1] = frame
end

local function face(name, size, scale)
    return Font:getFace(name, math.max(8, math.floor(size * scale + 0.5)))
end

local function text(str, name, size, scale, extra)
    local w = { text = str, face = face(name, size, scale) }
    for k, v in pairs(extra or {}) do
        w[k] = v
    end
    return TextWidget:new(w)
end

local function rule(width, thickness)
    return LineWidget:new{
        dimen = Geom:new{ w = width, h = thickness or Size.line.medium },
        background = Blitbuffer.COLOR_BLACK,
    }
end

-- Fixed-size, left aligned, vertically centered cell.
local function cell(widget, w, h)
    return LeftContainer:new{ dimen = Geom:new{ w = w, h = h }, widget }
end

function WeatherView:sectionHeader(label, width, scale)
    return VerticalGroup:new{
        align = "left",
        text(label, "tfont", 17, scale),
        VerticalSpan:new{ width = Size.span.vertical_small },
        rule(width, Size.line.thick),
        VerticalSpan:new{ width = Size.span.vertical_default },
    }
end

local function temp(v)
    return v and (v .. "\u{00B0}") or "-"
end

local function pct(v)
    return v and (v .. "%") or "-"
end

-- Big temperature + condition + today's high and low.
function WeatherView:currentBlock(width, scale)
    local s = self.summary
    local sym = WeatherUtil.unitSymbols(self.units)
    local big = text(s.temp and (s.temp .. "\u{00B0}" .. sym) or "-", "tfont", 78, scale)
    local gap = Screen:scaleBySize(24)
    local right_w = math.max(Screen:scaleBySize(80), width - big:getSize().w - gap)
    local right = VerticalGroup:new{ align = "left" }
    table.insert(right, TextBoxWidget:new{
        text = WeatherUtil.codeText(s.code),
        face = face("tfont", 30, scale),
        width = right_w,
    })
    local t = s.today_info
    if t then
        table.insert(right, VerticalSpan:new{ width = Size.span.vertical_small })
        table.insert(right, TextBoxWidget:new{
            text = T(_("High %1, low %2"), temp(t.hi), temp(t.lo)),
            face = face("cfont", 24, scale),
            width = right_w,
        })
    end
    return HorizontalGroup:new{
        align = "center",
        big,
        HorizontalSpan:new{ width = gap },
        right,
    }
end

-- Small table of labelled values (feels like, humidity, ...).
function WeatherView:detailsGrid(width, scale, cols)
    local s = self.summary
    local _sym, wind_unit = WeatherUtil.unitSymbols(self.units)
    local t = s.today_info
    local items = {
        { _("Feels like"), temp(s.feels) },
        { _("Humidity"), pct(s.humidity) },
        { _("Wind"), s.wind and (s.wind .. " " .. wind_unit) or "-" },
        { _("Rain chance"), pct(t and t.rain) },
        { _("Sunrise"), t and WeatherUtil.clock(t.sunrise, self.twelve_hour) or "-" },
        { _("Sunset"), t and WeatherUtil.clock(t.sunset, self.twelve_hour) or "-" },
    }
    local colw = math.floor(width / cols)
    local group = VerticalGroup:new{ align = "left" }
    for i = 1, #items, cols do
        local row = HorizontalGroup:new{ align = "top" }
        for j = i, math.min(i + cols - 1, #items) do
            local it = items[j]
            table.insert(row, VerticalGroup:new{
                align = "left",
                text(it[1], "cfont", 17, scale, { max_width = colw - Screen:scaleBySize(6) }),
                text(it[2], "tfont", 24, scale, { max_width = colw - Screen:scaleBySize(6) }),
            })
            -- pad to the column width
            local used = row[#row]:getSize().w
            if used < colw then
                table.insert(row, HorizontalSpan:new{ width = colw - used })
            end
        end
        table.insert(group, row)
        table.insert(group, VerticalSpan:new{ width = Size.span.vertical_large })
    end
    return group
end

-- Next 12 hours as boxed cells, `cols` per row.
function WeatherView:hourlyBlock(width, scale, cols)
    local hours = self.summary.hours
    local colw = math.floor(width / cols)
    local pad = Screen:scaleBySize(2)
    local inner_w = colw - 2 * (Size.border.thin + pad)
    local group = VerticalGroup:new{ align = "left" }
    if #hours == 0 then
        table.insert(group, text(_("No hourly data."), "cfont", 20, scale))
        return group
    end
    for i = 1, #hours, cols do
        local contents, maxh = {}, 0
        for j = i, math.min(i + cols - 1, #hours) do
            local hr = hours[j]
            local vg = VerticalGroup:new{
                align = "center",
                text(WeatherUtil.hourLabel(hr.time, self.twelve_hour), "cfont", 18, scale, { max_width = inner_w }),
                text(temp(hr.temp), "tfont", 28, scale, { max_width = inner_w }),
                text(pct(hr.rain), "cfont", 18, scale, { max_width = inner_w }),
                TextBoxWidget:new{
                    text = WeatherUtil.codeText(hr.code),
                    face = face("cfont", 16, scale),
                    width = inner_w,
                    alignment = "center",
                },
            }
            maxh = math.max(maxh, vg:getSize().h)
            table.insert(contents, vg)
        end
        local row = HorizontalGroup:new{ align = "top" }
        for _k, vg in ipairs(contents) do
            -- top-align: pad shorter cells at the bottom
            local missing = maxh - vg:getSize().h
            if missing > 0 then
                table.insert(vg, VerticalSpan:new{ width = missing })
                vg:resetLayout()
            end
            table.insert(row, FrameContainer:new{
                bordersize = Size.border.thin,
                padding = pad,
                margin = 0,
                CenterContainer:new{
                    dimen = Geom:new{ w = inner_w, h = maxh },
                    vg,
                },
            })
        end
        table.insert(group, row)
    end
    return group
end

-- 7-day list: day, condition, high / low, rain.
function WeatherView:dailyBlock(width, scale)
    local days = self.summary.days
    local group = VerticalGroup:new{ align = "left" }
    if #days == 0 then
        table.insert(group, text(_("No daily data."), "cfont", 20, scale))
        return group
    end
    local pad = Screen:scaleBySize(4)
    local w_day = math.floor(width * 0.22)
    local w_cond = math.floor(width * 0.36)
    local w_temp = math.floor(width * 0.24)
    local w_rain = width - w_day - w_cond - w_temp
    local row_h = text("Ag", "tfont", 24, scale):getSize().h + 2 * pad
    for i, d in ipairs(days) do
        local wd, md = WeatherUtil.dayNames(d.date)
        local day_label = d.is_today and _("Today") or (wd .. " " .. md:match("%d+$"))
        table.insert(group, HorizontalGroup:new{
            align = "center",
            cell(text(day_label, "tfont", 22, scale, { max_width = w_day - pad }), w_day, row_h),
            cell(text(WeatherUtil.codeText(d.code), "cfont", 22, scale, { max_width = w_cond - pad }), w_cond, row_h),
            cell(text(temp(d.hi) .. " / " .. temp(d.lo), "tfont", 22, scale, { max_width = w_temp - pad }), w_temp, row_h),
            cell(text(pct(d.rain), "cfont", 22, scale, { max_width = w_rain - pad }), w_rain, row_h),
        })
        if i < #days then
            table.insert(group, rule(width, Size.line.thin))
        end
    end
    return group
end

function WeatherView:buildFrame(W, H, scale)
    local landscape = W > H
    local hpad = Screen:scaleBySize(20)
    local inner_w = W - 2 * hpad
    local vgap = VerticalSpan:new{ width = math.floor(Screen:scaleBySize(14) * scale) }

    local titlebar = TitleBar:new{
        width = W,
        fullscreen = true,
        title = self.title or "",
        subtitle = self.status,
        subtitle_fullwidth = true,
        with_bottom_line = true,
        close_callback = function() self:onClose() end,
        show_parent = self,
    }
    local buttons = ButtonTable:new{
        width = inner_w,
        show_parent = self,
        buttons = {{
            { text = _("Refresh"), callback = function() self:onRefresh() end },
            { text = _("Close"), callback = function() self:onClose() end },
        }},
    }

    local body = VerticalGroup:new{ align = "left" }
    local function add(w) table.insert(body, w) end
    if landscape then
        local gap = Screen:scaleBySize(30)
        local col_w = math.floor((inner_w - gap) / 2)
        local left = VerticalGroup:new{ align = "left" }
        table.insert(left, self:currentBlock(col_w, scale))
        table.insert(left, vgap)
        table.insert(left, self:detailsGrid(col_w, scale, 3))
        local right = VerticalGroup:new{ align = "left" }
        table.insert(right, self:sectionHeader(_("Next 7 days"), col_w, scale))
        table.insert(right, self:dailyBlock(col_w, scale))
        add(HorizontalGroup:new{ align = "top", left, HorizontalSpan:new{ width = gap }, right })
        add(vgap)
        add(self:sectionHeader(_("Next 12 hours"), inner_w, scale))
        add(self:hourlyBlock(inner_w, scale, 12))
    else
        add(self:currentBlock(inner_w, scale))
        add(vgap)
        add(self:detailsGrid(inner_w, scale, 3))
        add(vgap)
        add(self:sectionHeader(_("Next 12 hours"), inner_w, scale))
        add(self:hourlyBlock(inner_w, scale, 6))
        add(vgap)
        add(self:sectionHeader(_("Next 7 days"), inner_w, scale))
        add(self:dailyBlock(inner_w, scale))
    end

    local vg = VerticalGroup:new{ align = "left" }
    table.insert(vg, titlebar)
    table.insert(vg, VerticalSpan:new{ width = math.floor(Screen:scaleBySize(10) * scale) })
    table.insert(vg, HorizontalGroup:new{ HorizontalSpan:new{ width = hpad }, body })
    local total = vg:getSize().h
    vg:resetLayout() -- sizes are cached, more children follow
    local btn_h = buttons:getSize().h
    -- Buttons sit at the bottom edge of the screen.
    local spare = H - total - btn_h - Screen:scaleBySize(6)
    if spare > 0 then
        table.insert(vg, VerticalSpan:new{ width = spare })
    end
    table.insert(vg, HorizontalGroup:new{ HorizontalSpan:new{ width = hpad }, buttons })
    table.insert(vg, VerticalSpan:new{ width = Screen:scaleBySize(6) })

    return FrameContainer:new{
        background = Blitbuffer.COLOR_WHITE,
        bordersize = 0,
        padding = 0,
        margin = 0,
        vg,
    }, total + btn_h + Screen:scaleBySize(6)
end

function WeatherView:onShow()
    UIManager:setDirty(self, function()
        return "ui", self.dimen
    end)
end

function WeatherView:onCloseWidget()
    UIManager:setDirty(nil, function()
        return "partial", self.dimen
    end)
end

function WeatherView:onClose()
    UIManager:close(self)
    if self.on_close then
        self.on_close()
    end
    return true
end

function WeatherView:onRefresh()
    if self.on_refresh then
        self.on_refresh()
    end
    return true
end

function WeatherView:onScreenResize()
    self:rebuild()
    UIManager:setDirty(self, "ui")
    return false
end

function WeatherView:onSetRotationMode()
    self:rebuild()
    UIManager:setDirty(self, "ui")
    return false
end

return WeatherView
