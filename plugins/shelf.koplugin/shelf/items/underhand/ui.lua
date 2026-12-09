--[[--
Drawing helpers for the Underhand screens: a small painter that works in body-local coordinates and records
tap areas, symbol bitmaps scaled by whole numbers (nearest neighbour, so they stay crisp), and text fitting.

Everything here needs KOReader (it draws through shelf/lib/draw), unlike core.lua and view.lua.
]]

local Draw = require("shelf/lib/draw")
local TextBoxWidget = require("ui/widget/textboxwidget")
local Icons = require("shelf/items/underhand/icons")

local Ui = {}

Ui.INK = Draw.BLACK
Ui.PAPER = Draw.WHITE
Ui.GREY = Draw.LIGHT

-- Layout sizes, in pixels at the Verta's width (1072 px, 300 dpi). Everything else is derived from these.
Ui.MARGIN = 28
Ui.GAP = 14
Ui.TOKEN = 48       -- a resource symbol in a row of tokens: the 24 px bitmap at 2x
Ui.BAR_ICON = 64    -- the symbol in the resource bar: the 32 px bitmap at 2x
Ui.BETWEEN = 22     -- between tokens
Ui.ROW_H = 64       -- a row of tokens, and a chip is a little less
Ui.CHIP_PAD = 12
Ui.CHIP_GAP = 16
Ui.BAR_H = 124
Ui.STATUS_H = 64
Ui.BUTTON_H = 104

-- Text sizes as line heights in pixels.
Ui.SMALL = 36
Ui.BODY = 48
Ui.NUMBER = 44
Ui.DISPLAY = 96

-- Symbols -----------------------------------------------------------------------------------

local RESOURCE_ICONS = { "relic", "money", "cultist", "food", "prisoner", "suspicion" }
Ui.RESOURCE_ICONS = RESOURCE_ICONS

local runs_cache = {}

-- Horizontal runs of ink of one bitmap: { { x, y, length }, ... }, found once.
local function runsOf(name)
    local cached = runs_cache[name]
    if cached then return cached end
    local rows = Icons[name]
    local runs = {}
    for y, row in ipairs(rows) do
        local x = 1
        while x <= #row do
            if row:sub(x, x) == "1" then
                local start = x
                while x <= #row and row:sub(x, x) == "1" do x = x + 1 end
                runs[#runs + 1] = { start - 1, y - 1, x - start }
            else
                x = x + 1
            end
        end
    end
    runs_cache[name] = runs
    return runs
end

Ui.runsOf = runsOf

-- Painter ----------------------------------------------------------------------------------

local Painter = {}
Painter.__index = Painter
Ui.Painter = Painter

--- A painter for a body at absolute (ox, oy), w by h. Coordinates passed to it are body-local.
function Painter.new(bb, ox, oy, w, h)
    return setmetatable({ bb = bb, ox = ox, oy = oy, w = w, h = h, hits = {} }, Painter)
end

function Painter:fill(x, y, w, h, color)
    Draw.rect(self.bb, self.ox + x, self.oy + y, w, h, color or Ui.INK)
end

function Painter:frame(x, y, w, h, t, color)
    Draw.frame(self.bb, self.ox + x, self.oy + y, w, h, t or 2, color or Ui.INK)
end

function Painter:line(x0, y0, x1, y1, t, color)
    Draw.line(self.bb, self.ox + x0, self.oy + y0, self.ox + x1, self.oy + y1, t, color)
end

function Painter:disc(cx, cy, r, color)
    Draw.disc(self.bb, self.ox + cx, self.oy + cy, r, color)
end

function Painter:circle(cx, cy, r, t, color)
    Draw.circle(self.bb, self.ox + cx, self.oy + cy, r, t, color)
end

--- Font size for a line `px` tall.
local function sz(px) return Draw.px2size(px) end
Ui.sz = sz

--- Width and height of one line of text.
function Ui.textSize(str, px, bold)
    return Draw.textSize(str, { size = sz(px), bold = bold })
end

--- One line. opts: px (line height), bold, color, align ("left" | "center" | "right"), valign, maxw.
--- x is the left edge, centre or right edge by align; y the top, middle or bottom by valign.
function Painter:text(str, x, y, opts)
    opts = opts or {}
    return Draw.text(self.bb, str, self.ox + x, self.oy + y, {
        size = sz(opts.px or Ui.SMALL), bold = opts.bold, color = opts.color,
        align = opts.align, valign = opts.valign, maxw = opts.maxw,
    })
end

--- Wrapped text inside width w; returns its height. opts: px, bold, color, align, bg (paper colour behind the
--- text: Draw.para always paints white, which shows as a band on a grey option).
function Painter:para(str, x, y, w, opts)
    opts = opts or {}
    local tb = TextBoxWidget:new{
        text = tostring(str),
        face = Draw.face({ size = sz(opts.px or Ui.BODY), bold = opts.bold }),
        width = math.floor(w),
        alignment = opts.align or "left",
        fgcolor = opts.color or Ui.INK,
        bgcolor = opts.bg or Ui.PAPER,
    }
    local h = tb:getSize().h
    tb:paintTo(self.bb, self.ox + math.floor(x), self.oy + math.floor(y))
    tb:free()
    return h
end

--- Height wrapped text would take at `px`.
function Ui.paraHeight(str, w, px, bold)
    return Draw.paraHeight(str, w, { size = sz(px), bold = bold })
end

--- The largest line height <= base (and >= least) at which `text` wrapped in w fits in maxh. Returns px, height.
function Ui.fitPara(text, w, maxh, base, least, bold)
    local px = base
    while true do
        local h = Ui.paraHeight(text, w, px, bold)
        if h <= maxh or px <= least then return px, h end
        px = px - 2
    end
end

--- One line of text, shrunk until it fits in w. Returns px.
function Ui.fitLine(text, w, base, least, bold)
    local px = base
    while px > least do
        if (Ui.textSize(text, px, bold)) <= w then break end
        px = px - 2
    end
    return px
end

--- A symbol from icons.lua by name ("relic", "skull", ...), `bm` the bitmap size (24 or 32), scaled by the whole
--- number `f`, top-left at (x, y).
function Painter:icon(name, bm, f, x, y, color)
    local runs = runsOf(name .. bm)
    local bb = self.bb
    local ax, ay = self.ox + math.floor(x), self.oy + math.floor(y)
    color = color or Ui.INK
    for _i, run in ipairs(runs) do
        bb:paintRect(ax + run[1] * f, ay + run[2] * f, run[3] * f, f, color)
    end
end

--- A resource symbol (1..6) in a row of tokens (48 px) or in the bar (64 px).
function Painter:resource(resource, x, y, size, color)
    if size >= Ui.BAR_ICON then
        self:icon(RESOURCE_ICONS[resource], 32, math.floor(size / 32), x, y, color)
    else
        self:icon(RESOURCE_ICONS[resource], 24, math.floor(size / 24), x, y, color)
    end
end

--- A tap area (body-local), answered by `action` with `value`. Later areas win over earlier ones.
function Painter:hit(x, y, w, h, action, value)
    if w <= 0 or h <= 0 then return end
    self.hits[#self.hits + 1] = { x = x, y = y, w = w, h = h, action = action, value = value }
end

--- The area that answers a tap at body-local (lx, ly), or nil.
function Ui.hitAt(hits, lx, ly)
    for i = #hits, 1, -1 do
        local a = hits[i]
        if lx >= a.x and lx < a.x + a.w and ly >= a.y and ly < a.y + a.h then return a end
    end
    return nil
end

--- A button: black when primary, outlined otherwise.
function Painter:button(x, y, w, h, text, action, value, primary)
    if primary then
        self:fill(x, y, w, h, Ui.INK)
    else
        self:frame(x, y, w, h, 4)
    end
    local px = Ui.fitLine(text, w - 24, Ui.SMALL + 4, 24, true)
    self:text(text, x + w / 2, y + h / 2, { px = px, bold = true, align = "center", valign = "middle",
        color = primary and Ui.PAPER or Ui.INK })
    self:hit(x, y, w, h, action, value)
end

--- Four corner marks round a rect and nothing between.
function Painter:brackets(x, y, w, h, arm, weight)
    arm = arm or 28
    weight = weight or 5
    self:fill(x, y, arm, weight)
    self:fill(x, y, weight, arm)
    self:fill(x + w - arm, y, arm, weight)
    self:fill(x + w - weight, y, weight, arm)
    self:fill(x, y + h - weight, arm, weight)
    self:fill(x, y + h - arm, weight, arm)
    self:fill(x + w - arm, y + h - weight, arm, weight)
    self:fill(x + w - weight, y + h - arm, weight, arm)
end

return Ui
