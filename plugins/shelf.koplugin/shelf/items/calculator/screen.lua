--[[--
Calculator screen. Port of CrossPlay's CalculatorActivity: a display (pending sum line, the number, a
rule under it) over a 4 x 5 pad of large keys, drawn in the TOYBOX look: square corners, thin outlines on
the digits, a heavy outline on the operators, and "=" filled black.

Tap a key. The C++ app maps no hardware keys, so neither does this one. What is on the display is saved
when the screen closes, so a half-typed sum is still there next time.

Between the display and the pad is the units line (not in the C++ app; units.lua). Tap it, say what the number
is (Length, then kilometers), and from then on it reads "8 km = 4.970969538 mi" for whatever is on the display.
A tap on the line lists the number in every other unit of that kind (a tap on one keeps that unit on the line),
with Other unit, Swap (the line turns around and its result goes to the display) and Off. The two units are
saved with the sum.

The menu has the switch for the same conversions in a book (reader.lua).
]]

local ButtonDialog = require("ui/widget/buttondialog")
local Calc = require("shelf/items/calculator/core")
local Draw = require("shelf/lib/draw")
local GameScreen = require("shelf/lib/screen")
local Store = require("shelf/lib/store")
local UIManager = require("ui/uimanager")
local Units = require("shelf/items/calculator/units")
local logger = require("logger")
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

The sums are exact decimals, so 0.1 + 0.2 - 0.3 is 0. Numbers carry ten digits. Very large or very small results switch to e notation (1e+20). Dividing by zero shows an error that only AC clears.

UNITS

Tap the line under the number (Convert units), then say what the number is: Length, then kilometers. The line now shows the number in another unit, and follows whatever you type or work out: 8 km = 4.970969538 mi.

Tap the line again to see the number in every other unit of that kind. Tap one of them to keep that unit on the line.

Swap turns the line around and puts its result on the display: 4.970969538 mi = 8 km. Other unit starts over with another unit or another kind of measurement. Off puts the line away.

Gallons, pints, cups, fluid ounces and tons are the American ones; the British pint and gallon are in the Volume list.

IN A BOOK

Hold a measurement (8km, 84F, 30 °C), or select one that is several words (5 meters per second, six feet two), and the menu that opens shows it converted on its first line: 8 km = 4.97 mi. A number and its unit can be held by either part. The dictionary is still there, as a button in that menu. The switch is in this app's menu (the icon at the top left).]]),
}

local SETTING_IN_BOOKS = "shelf_units_in_books" -- reader.lua reads the same key; nil is on

function Calculator:setup()
    local saved = Store.load(self.item_id)
    self.engine = Calc.Engine.restore(saved and saved.engine)
    local u = saved and saved.units
    local from, to = type(u) == "table" and Units.get(u.from), type(u) == "table" and Units.get(u.to)
    if from and to and from.cat == to.cat and from.id ~= to.id then self.units = { from = from.id, to = to.id } end
end

function Calculator:save()
    Store.save(self.item_id, { engine = self.engine:snapshot(), units = self.units })
end

function Calculator:getMenuItems()
    local on = G_reader_settings:nilOrTrue(SETTING_IN_BOOKS)
    return { {
        text = on and _("Conversions in books: on") or _("Conversions in books: off"),
        callback = function()
            G_reader_settings:saveSetting(SETTING_IN_BOOKS, not on)
            logger.info("Shelf UNITS: conversions in books switched " .. (on and "off" or "on"))
            self:message(on and _("A held or selected measurement in a book is no longer converted.")
                or _("Hold or select a measurement in a book (8km, 84F, 5 meters per second) and the menu shows it converted."), 4)
        end,
    } }
end

-- Units ---------------------------------------------------------------------

--- What the units line says: "8 km = 4.970969538 mi", the two units alone while there is no number to
-- convert (an error on the display), or the invitation when no units are chosen.
function Calculator:unitsLine()
    local u = self.units
    if not u then return _("Convert units") end
    local x = self.engine:number()
    local out = x and Units.convert(x, u.from, u.to)
    local shown = out and Calc.formatNumber(out)
    if not shown then return Units.label(u.from) .. " to " .. Units.label(u.to) end
    local typed = self.engine:display()
    return typed .. " " .. Units.label(u.from, typed) .. " = " .. shown .. " " .. Units.label(u.to, shown)
end

-- A dialog of rows of buttons; each closes it, then runs its callback.
function Calculator:rows(title, rows)
    local dialog
    local buttons = {}
    for _i, row in ipairs(rows) do
        local out = {}
        for _j, b in ipairs(row) do
            out[#out + 1] = { text = b.text, callback = function()
                UIManager:close(dialog)
                b.callback()
            end }
        end
        buttons[#buttons + 1] = out
    end
    dialog = ButtonDialog:new{ title = title, title_align = "center", buttons = buttons }
    UIManager:show(dialog)
    return dialog
end

function Calculator:chooseCategory()
    local rows = {}
    for i, c in ipairs(Units.CATEGORIES) do
        if i % 3 == 1 then rows[#rows + 1] = {} end
        table.insert(rows[#rows], { text = _(c.title), callback = function() self:chooseUnit(c) end })
    end
    return self:rows(_("What kind of measurement is the number?"), rows)
end

function Calculator:chooseUnit(c)
    local rows = {}
    for i, id in ipairs(c.units) do
        local u = Units.get(id)
        if i % 2 == 1 then rows[#rows + 1] = {} end
        table.insert(rows[#rows], {
            text = u.name == u.label and u.name or (u.name .. " (" .. u.label .. ")"),
            callback = function() self:setUnits(id) end,
        })
    end
    return self:rows(_(c.title) .. ": " .. _("the number is in"), rows)
end

--- The number on the display is in unit `from`. The unit it is shown in stays when it is of the same kind.
function Calculator:setUnits(from)
    local old = self.units
    local to = old and old.to
    if not (to and to ~= from and Units.get(to).cat == Units.get(from).cat) then to = Units.defaultTarget(from) end
    self.units = { from = from, to = to }
    logger.info("Shelf CALC: units line " .. from .. " to " .. tostring(to))
    self:refreshBody()
    return self:showConversions()
end

--- The number in every other unit of its kind; a tap keeps that unit on the line.
function Calculator:showConversions()
    local u = self.units
    local c = Units.category(Units.get(u.from).cat)
    local x = self.engine:number()
    local typed = self.engine:display()
    local rows = {}
    for _i, id in ipairs(c.units) do
        if id ~= u.from then
            local out = x and Units.convert(x, u.from, id)
            local shown = out and Calc.formatNumber(out)
            rows[#rows + 1] = { {
                text = shown and (shown .. " " .. Units.label(id, shown)) or Units.get(id).name,
                callback = function()
                    self.units = { from = u.from, to = id }
                    logger.info("Shelf CALC: units line " .. u.from .. " to " .. id)
                    self:refreshBody()
                end,
            } }
        end
    end
    rows[#rows + 1] = {
        { text = _("Other unit"), callback = function() self:chooseCategory() end },
        { text = _("Swap"), callback = function() self:swapUnits() end },
        { text = _("Off"), callback = function()
            self.units = nil
            logger.info("Shelf CALC: units line off")
            self:refreshBody()
        end },
    }
    local title = x and (typed .. " " .. Units.label(u.from, typed) .. " =") or Units.get(u.from).name
    return self:rows(title, rows)
end

--- The line turns around: its result goes to the display, in the unit it was shown in.
function Calculator:swapUnits()
    local u = self.units
    if not u then return end
    local x = self.engine:number()
    local out = x and Units.convert(x, u.from, u.to)
    local dec = out and Calc.Dec.fromNumber(out)
    self.units = { from = u.to, to = u.from }
    if dec then self.engine:load(dec) end
    logger.info("Shelf CALC: units line swapped, now " .. u.to .. " to " .. u.from)
    self:refreshBody()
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
    -- The units line: one wide key between the display and the pad.
    local strip = { x = margin, y = top + display_h + gap, w = w - 2 * margin, h = math.floor(Draw.S(46)) }
    local grid = {
        x = margin,
        y = strip.y + strip.h + gap,
        w = w - 2 * margin,
        h = h - (strip.y + strip.h + gap) - margin,
    }
    return { margin = margin, pending_h = pending_h, number_h = number_h, rule = rule, top = top,
             display_h = display_h, gap = gap, strip = strip, grid = grid }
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

    -- The units line, drawn as a key: a thin outline, its text at the largest size that fits.
    local st = L.strip
    Draw.frame(bb, x + st.x, y + st.y, st.w, st.h, Draw.S(1.3), Draw.BLACK)
    local line = self:unitsLine()
    local line_size = Draw.fitSize(line, st.w - 2 * Draw.S(8), st.h, { max = Draw.px2size(st.h * 0.88) })
    Draw.text(bb, line, x + st.x + st.w / 2, y + st.y + st.h / 2, { size = line_size, align = "center", valign = "middle" })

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
    local st = L.strip
    if lx >= st.x and lx < st.x + st.w and ly >= st.y and ly < st.y + st.h then
        if self.units then self:showConversions() else self:chooseCategory() end
        return false
    end
    local index = Calc.keyAt(L.grid, L.gap, lx, ly)
    if not index then return false end
    self.engine:press(Calc.PAD[index].key)
    return true
end

return Calculator
