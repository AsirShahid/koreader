--[[--
Calculator screen. Port of CrossPlay's CalculatorActivity: a display (pending sum line, the number, a
rule under it) over a 4 x 5 pad of large keys, drawn in the TOYBOX look: square corners, thin outlines on
the digits, a heavy outline on the operators, and "=" filled black.

Tap a key. The C++ app maps no hardware keys, so neither does this one. What is on the display is saved
when the screen closes, so a half-typed sum is still there next time.
]]

local Calc = require("shelf/items/calculator/core")
local Draw = require("shelf/lib/draw")
local GameScreen = require("shelf/lib/screen")
local Store = require("shelf/lib/store")
local _ = require("gettext")

local Calculator = GameScreen:extend{
    item_id = "calculator",
    title = _("Calculator"),
    rules = _([[A pocket calculator. Tap the keys.

It works the way a desk calculator does: each operator finishes the sum so far, so 2 + 3 x 4 is 20.

% reads the operator before it: 200 + 10 % is 220 (ten percent of 200 added), 200 x 10 % is 20.

Press = again to repeat the last step: 2 + 3 = = = gives 5, 8, 11.

Two operators in a row: the second one wins.

DEL takes one digit off the number you are typing. AC clears everything.

The sums are exact decimals, so 0.1 + 0.2 - 0.3 is 0. Numbers carry ten digits. Very large or very small results switch to e notation (1e+20). Dividing by zero shows an error that only AC clears.]]),
}

local GAP = 14

function Calculator:setup()
    local saved = Store.load(self.item_id)
    self.engine = Calc.Engine.restore(saved and saved.engine)
end

function Calculator:save()
    Store.save(self.item_id, { engine = self.engine:snapshot() })
end

-- Geometry ------------------------------------------------------------------

function Calculator:layout(w, h)
    local margin = Draw.S(12)
    local pending_h = math.floor(Draw.S(30))
    local number_h = math.floor(Draw.S(80))
    local rule = math.max(3, Draw.S(2))
    local display_h = pending_h + number_h + rule
    local top = margin
    local gap = Draw.S(7)
    local grid = {
        x = margin,
        y = top + display_h + gap,
        w = w - 2 * margin,
        h = h - (top + display_h + gap) - margin,
    }
    return { margin = margin, pending_h = pending_h, number_h = number_h, rule = rule, top = top,
             display_h = display_h, gap = gap, grid = grid }
end

-- Drawing -------------------------------------------------------------------

function Calculator:paintBody(bb, x, y, w, h)
    local L = self:layout(w, h)
    local e = self.engine
    local air = Draw.S(5)

    -- Pending line: "12 +" right-aligned, small. Always reserved so the number never jumps.
    local pending = e:pending()
    if pending ~= "" then
        Draw.text(bb, pending, x + w - L.margin - air, y + L.top, { size = Draw.px2size(L.pending_h * 1.0), align = "right" })
    end

    -- The number at the largest size that fits, right-aligned.
    local text = e:display()
    local maxw = w - 2 * L.margin - 2 * air
    local numtop = y + L.top + L.pending_h
    local size
    if e:hasError() then
        size = Draw.fitSize(text, maxw, L.number_h * 0.5, { bold = true, max = Draw.px2size(L.number_h * 0.5) })
    else
        size = Draw.fitSize(text, maxw, L.number_h * 0.95, { bold = true, max = Draw.px2size(L.number_h * 0.95) })
    end
    Draw.text(bb, text, x + w - L.margin - air, numtop + L.number_h, { size = size, bold = true, align = "right", valign = "bottom" })
    Draw.rect(bb, x + L.margin, numtop + L.number_h, w - 2 * L.margin, L.rule, Draw.BLACK)

    -- The pad.
    local grid = { x = x + L.grid.x, y = y + L.grid.y, w = L.grid.w, h = L.grid.h }
    for i, key in ipairs(Calc.PAD) do
        local r = Calc.keyRect(grid, L.gap, i)
        local filled = key.key == "eq"
        if filled then
            Draw.rect(bb, r.x, r.y, r.w, r.h, Draw.BLACK)
        else
            Draw.frame(bb, r.x, r.y, r.w, r.h, key.op and Draw.S(4) or Draw.S(1.3), Draw.BLACK)
        end
        local chars = select(2, key.label:gsub("[^\128-\191]", ""))
        local size = Draw.px2size(r.h * (chars > 2 and 0.32 or (key.op and 0.56 or 0.42)))
        Draw.text(bb, key.label, r.x + r.w / 2, r.y + r.h / 2, {
            size = size, bold = key.op or false, align = "center", valign = "middle",
            color = filled and Draw.WHITE or Draw.BLACK,
        })
    end
end

-- Input ---------------------------------------------------------------------

function Calculator:onBodyTap(lx, ly, w, h)
    local L = self:layout(w, h)
    local index = Calc.keyAt(L.grid, L.gap, lx, ly)
    if not index then return false end
    self.engine:press(Calc.PAD[index].key)
    return true
end

return Calculator
