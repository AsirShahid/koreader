--[[--
Calculator core: a port of CrossPlay's CalcEngine.h, CalcFormat.h, CalcKeys.h and CalcLayout.h.

Pure Lua, no KOReader modules. The arithmetic is DECIMAL, like the C++ (IBM decNumber there, a small
digit-array decimal here), so 0.1 + 0.2 - 0.3 is exactly 0. Sixteen working digits, ten shown, half-up
rounding, exponent range -99..99. Immediate execution (2 + 3 x 4 is 20), percent reads the pending
operator, equals repeats, errors are a wall that only AC and CE get through.

    local Calc = require("shelf/items/calculator/core")
    local e = Calc.Engine.new()
    e:press("7"); e:press("add"); e:press("5"); e:press("eq")
    e:display()   --> "12"

Key names: "0".."9", "dot", "add", "sub", "mul", "div", "eq", "pct", "neg", "ac", "ce", "del".

For the units line (units.lua, screen.lua): Engine:number() is the display as a Lua number, Engine:load(decimal)
puts a converted value on the display, Calc.formatNumber(x) writes a Lua number the way the display does.
]]

local Calc = {}

Calc.SIGNIFICANT_DIGITS = 10
Calc.WORKING_DIGITS = 16
Calc.MAX_ENTRY_DIGITS = 10
Calc.MAX_EXPONENT = 99
Calc.MAX_DISPLAY_CHARS = 16

-- ---------------------------------------------------------------------------
-- Keys and the pad (CalcKeys.h, CalcLayout.h kPadKeys). 4 columns x 5 rows, row-major.
-- ---------------------------------------------------------------------------

Calc.MUL = "\u{00D7}"
Calc.DIV = "\u{00F7}"
Calc.MINUS = "\u{2212}"

Calc.COLS, Calc.ROWS = 4, 5
Calc.PAD = {
    { key = "ac", label = "AC" },   { key = "del", label = "DEL" }, { key = "pct", label = "%" },  { key = "div", label = Calc.DIV, op = true },
    { key = "7", label = "7" },     { key = "8", label = "8" },     { key = "9", label = "9" },    { key = "mul", label = Calc.MUL, op = true },
    { key = "4", label = "4" },     { key = "5", label = "5" },     { key = "6", label = "6" },    { key = "sub", label = Calc.MINUS, op = true },
    { key = "1", label = "1" },     { key = "2", label = "2" },     { key = "3", label = "3" },    { key = "add", label = "+", op = true },
    { key = "neg", label = "+/-" }, { key = "0", label = "0" },     { key = "dot", label = "." },  { key = "eq", label = "=", op = true },
}

local OP_GLYPH = { add = "+", sub = Calc.MINUS, mul = Calc.MUL, div = Calc.DIV }

local function isDigitKey(k) return k:match("^%d$") ~= nil end
local function isBinaryOp(k) return k == "add" or k == "sub" or k == "mul" or k == "div" end
Calc.isBinaryOp = isBinaryOp

--- Rectangle of the key at 1-based `index` inside a pad grid { x, y, w, h } with a gap between keys.
function Calc.keyRect(grid, gap, index)
    local cellw = math.floor((grid.w - (Calc.COLS - 1) * gap) / Calc.COLS)
    local cellh = math.floor((grid.h - (Calc.ROWS - 1) * gap) / Calc.ROWS)
    local col = (index - 1) % Calc.COLS
    local row = math.floor((index - 1) / Calc.COLS)
    return { x = grid.x + col * (cellw + gap), y = grid.y + row * (cellh + gap), w = cellw, h = cellh }
end

--- Index of the key under a point, or nil. The gaps between keys answer nothing.
function Calc.keyAt(grid, gap, x, y)
    for i = 1, #Calc.PAD do
        local r = Calc.keyRect(grid, gap, i)
        if x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h then return i end
    end
    return nil
end

-- ---------------------------------------------------------------------------
-- Decimal numbers: { neg = bool, d = {digits, most significant first}, e = exponent }
-- value = (-1)^neg * d * 10^e
-- ---------------------------------------------------------------------------

local Dec = {}
Calc.Dec = Dec

local EMAX, EMIN = Calc.MAX_EXPONENT, -Calc.MAX_EXPONENT
local ETINY = EMIN - (Calc.WORKING_DIGITS - 1)

local function mk(neg, d, e)
    local first = 1
    while first < #d and d[first] == 0 do first = first + 1 end
    if first > 1 then
        local n = {}
        for i = first, #d do n[#n + 1] = d[i] end
        d = n
    end
    return { neg = neg, d = d, e = e }
end

local function isZero(x)
    for i = 1, #x.d do if x.d[i] ~= 0 then return false end end
    return true
end
Dec.isZero = isZero

function Dec.zero() return { neg = false, d = { 0 }, e = 0 } end

--- Parses "-12.50" style text (digits with an optional sign and one point).
function Dec.fromString(text)
    local neg = false
    if text:sub(1, 1) == "-" then neg = true; text = text:sub(2) end
    local int, frac = text:match("^(%d*)%.?(%d*)$")
    if not int or (int == "" and frac == "") then return nil end
    local d = {}
    for ch in (int .. frac):gmatch("%d") do d[#d + 1] = tonumber(ch) end
    return mk(neg, d, -#frac)
end

--- Rounds to `prec` significant digits, half up. Returns the number and whether digits were dropped.
local function roundDigits(x, prec)
    local n = #x.d
    if n <= prec then return x, false end
    local out = {}
    for i = 1, prec do out[i] = x.d[i] end
    local e = x.e + (n - prec)
    local up = x.d[prec + 1] >= 5
    local inexact = false
    for i = prec + 1, n do if x.d[i] ~= 0 then inexact = true break end end
    if up then
        local i = prec
        while i >= 1 do
            if out[i] < 9 then out[i] = out[i] + 1 break end
            out[i] = 0
            i = i - 1
        end
        if i < 1 then
            -- every digit was a nine: 1 followed by zeros, one power of ten higher
            out[1] = 1
            e = e + 1
        end
    end
    return { neg = x.neg, d = out, e = e }, inexact
end

--- Rounds to `prec` digits and applies the exponent limits. Returns the number, or nil plus a status
-- string ("overflow") when it cannot be held.
local function finish(x, prec)
    if isZero(x) then return { neg = x.neg, d = { 0 }, e = x.e } end
    local r = roundDigits(x, prec)
    local adjusted = r.e + #r.d - 1
    if adjusted > EMAX then return nil, "overflow" end
    if adjusted < EMIN and r.e < ETINY then
        -- subnormal: drop digits down to the tiny exponent; losing a nonzero digit is an underflow
        local drop = ETINY - r.e
        local lost = false
        for i = math.max(1, #r.d - drop + 1), #r.d do if r.d[i] ~= 0 then lost = true break end end
        if lost then return nil, "overflow" end
    end
    return r
end

local function cmpMag(a, b)
    -- a and b are digit arrays with no leading zeros (except a single 0)
    if #a ~= #b then return #a < #b and -1 or 1 end
    for i = 1, #a do
        if a[i] ~= b[i] then return a[i] < b[i] and -1 or 1 end
    end
    return 0
end

local function stripLead(d)
    local first = 1
    while first < #d and d[first] == 0 do first = first + 1 end
    if first == 1 then return d end
    local n = {}
    for i = first, #d do n[#n + 1] = d[i] end
    return n
end

local function padRight(d, zeros)
    if zeros <= 0 then return d end
    local n = {}
    for i = 1, #d do n[i] = d[i] end
    for _i = 1, zeros do n[#n + 1] = 0 end
    return n
end

local function addMag(a, b)
    local n = math.max(#a, #b)
    local out = {}
    local carry = 0
    for i = 0, n - 1 do
        local da = a[#a - i] or 0
        local db = b[#b - i] or 0
        local s = da + db + carry
        if s >= 10 then s = s - 10; carry = 1 else carry = 0 end
        out[n - i] = s
    end
    if carry > 0 then table.insert(out, 1, 1) end
    return out
end

-- a >= b required
local function subMag(a, b)
    local n = #a
    local out = {}
    local borrow = 0
    for i = 0, n - 1 do
        local da = a[#a - i]
        local db = b[#b - i] or 0
        local s = da - db - borrow
        if s < 0 then s = s + 10; borrow = 1 else borrow = 0 end
        out[n - i] = s
    end
    return stripLead(out)
end

function Dec.add(a, b, prec)
    local e = math.min(a.e, b.e)
    local da = padRight(a.d, a.e - e)
    local db = padRight(b.d, b.e - e)
    da, db = stripLead(da), stripLead(db)
    local neg, d
    if a.neg == b.neg then
        neg, d = a.neg, addMag(da, db)
    else
        local c = cmpMag(da, db)
        if c == 0 then
            neg, d = false, { 0 }
        elseif c > 0 then
            neg, d = a.neg, subMag(da, db)
        else
            neg, d = b.neg, subMag(db, da)
        end
    end
    if a.neg and b.neg and isZero({ d = d }) then neg = true end
    return finish({ neg = neg, d = d, e = e }, prec)
end

function Dec.negate(a) return { neg = not a.neg, d = a.d, e = a.e } end

function Dec.sub(a, b, prec) return Dec.add(a, Dec.negate(b), prec) end

function Dec.mul(a, b, prec)
    local na, nb = #a.d, #b.d
    local acc = {}
    for i = 1, na + nb do acc[i] = 0 end
    for i = na, 1, -1 do
        local carry = 0
        local da = a.d[i]
        for j = nb, 1, -1 do
            local k = i + j
            local cur = acc[k] + da * b.d[j] + carry
            acc[k] = cur % 10
            carry = math.floor(cur / 10)
        end
        acc[i] = acc[i] + carry
    end
    return finish({ neg = a.neg ~= b.neg, d = stripLead(acc), e = a.e + b.e }, prec)
end

--- Division. Returns the quotient, or nil plus "div0" (x / 0) or "undefined" (0 / 0) or "overflow".
function Dec.div(a, b, prec)
    if isZero(b) then
        if isZero(a) then return nil, "undefined" end
        return nil, "div0"
    end
    local neg = a.neg ~= b.neg
    if isZero(a) then
        return { neg = neg, d = { 0 }, e = math.max(EMIN - 15, math.min(EMAX, a.e - b.e)) }
    end
    local A, B = stripLead(a.d), stripLead(b.d)
    local shift = math.max(0, prec + 2 + #B - #A)
    A = padRight(A, shift)
    -- schoolbook long division
    local q = {}
    local rem = { 0 }
    for i = 1, #A do
        rem[#rem + 1] = A[i]
        rem = stripLead(rem)
        local count = 0
        while cmpMag(rem, B) >= 0 do
            rem = subMag(rem, B)
            count = count + 1
        end
        q[i] = count
    end
    return finish({ neg = neg, d = stripLead(q), e = a.e - b.e - shift }, prec)
end

--- The decimal nearest a Lua number, to fifteen digits (which drops the noise in the last place of a double:
-- 1609.344 / 1000 is 1.609344). Nil for a number that is not finite or is out of the calculator's range.
function Dec.fromNumber(x)
    if type(x) ~= "number" or x ~= x or x == math.huge or x == -math.huge then return nil end
    if x == 0 then return Dec.zero() end
    local lead, rest, exp = string.format("%.14e", math.abs(x)):match("^(%d)%.(%d+)e([%+%-]%d+)$")
    if not lead then return nil end
    local d = { tonumber(lead) }
    for ch in rest:gmatch("%d") do d[#d + 1] = tonumber(ch) end
    local e = tonumber(exp) - 14
    while #d > 1 and d[#d] == 0 do
        d[#d] = nil
        e = e + 1
    end
    return (finish({ neg = x < 0, d = d, e = e }, Calc.WORKING_DIGITS))
end

--- A decimal as a Lua number.
function Dec.toNumber(x)
    local digits = {}
    for i = 1, #x.d do digits[i] = string.char(48 + x.d[i]) end
    return tonumber((x.neg and "-" or "") .. table.concat(digits) .. "e" .. tostring(x.e))
end

-- ---------------------------------------------------------------------------
-- Display formatting (CalcFormat.h formatDecimal): fixed whenever it fits, trailing fraction zeros
-- go, scientific only when fixed cannot fit, never longer than the budget.
-- value = { coeff = {digits, 1-based}, digits = n, exponent = e, negative = bool }
-- ---------------------------------------------------------------------------

local function roundTo(coeff, digits, exponent, keep)
    local out = {}
    if keep >= digits then
        for i = 1, digits do out[i] = coeff[i] end
        return out, digits, exponent
    end
    for i = 1, keep do out[i] = coeff[i] end
    exponent = exponent + (digits - keep)
    if coeff[keep + 1] < 5 then return out, keep, exponent end
    local i = keep
    while i >= 1 do
        if out[i] < 9 then
            out[i] = out[i] + 1
            return out, keep, exponent
        end
        out[i] = 0
        i = i - 1
    end
    out[1] = 1
    return out, keep, exponent + 1
end

local function trimFraction(coeff, digits, exponent)
    while exponent < 0 and digits > 1 and coeff[digits] == 0 do
        digits = digits - 1
        exponent = exponent + 1
    end
    if digits == 1 and coeff[1] == 0 then exponent = 0 end
    return digits, exponent
end

local function fixedLength(digits, exponent, negative)
    local sign = negative and 1 or 0
    if exponent >= 0 then return sign + digits + exponent end
    if digits + exponent > 0 then return sign + digits + 1 end
    return sign + 2 + (-exponent - digits) + digits
end

local function digitsOf(n)
    local c = 1
    local e = n < 0 and -n or n
    while e >= 10 do c = c + 1; e = math.floor(e / 10) end
    return c
end

--- Returns the display string, or nil when even the shortest scientific form does not fit.
function Calc.formatDecimal(value, budget)
    if not value.coeff or value.digits <= 0 then return nil end
    local digits, exponent = value.digits, value.exponent
    local coeff = value.coeff
    digits, exponent = trimFraction(coeff, digits, exponent)
    local negative = value.negative and not (digits == 1 and coeff[1] == 0)

    if fixedLength(digits, exponent, negative) > budget and exponent < 0 then
        local whole = digits + exponent > 0 and digits + exponent or 1
        local room = budget - (negative and 1 or 0) - whole - 1
        if room >= 1 and whole + room < digits then
            local fd, n, rounded = roundTo(coeff, digits, exponent, whole + room)
            local trimmed, rexp = trimFraction(fd, n, rounded)
            if fixedLength(trimmed, rexp, negative) <= budget then
                coeff, digits, exponent = fd, trimmed, rexp
            end
        end
    end

    local out = {}
    local function put(c) out[#out + 1] = c end

    if fixedLength(digits, exponent, negative) <= budget then
        if negative then put("-") end
        if exponent >= 0 then
            for i = 1, digits do put(string.char(48 + coeff[i])) end
            for _i = 1, exponent do put("0") end
        elseif digits + exponent > 0 then
            local whole = digits + exponent
            for i = 1, whole do put(string.char(48 + coeff[i])) end
            put(".")
            for i = whole + 1, digits do put(string.char(48 + coeff[i])) end
        else
            put("0"); put(".")
            for _i = 1, -exponent - digits do put("0") end
            for i = 1, digits do put(string.char(48 + coeff[i])) end
        end
        return table.concat(out)
    end

    -- Scientific. The exponent is that of the leading digit.
    local adjusted = exponent + digits - 1
    local expDigits = digitsOf(adjusted)
    local fixedCost = (negative and 1 or 0) + 1 + 1 + 1 + expDigits
    local fraction = budget - fixedCost - 1
    if fraction < 0 then fraction = 0 end
    if fraction > digits - 1 then fraction = digits - 1 end
    if budget - fixedCost < 2 then fraction = 0 end
    if fixedCost > budget then return nil end

    local keep = fraction + 1
    local shown, _, scratch = roundTo(coeff, digits, exponent, keep)
    if scratch - exponent > digits - keep then
        adjusted = adjusted + 1
        expDigits = digitsOf(adjusted)
        fraction = 0
        if (negative and 1 or 0) + 1 + 1 + 1 + expDigits > budget then return nil end
    end

    if negative then put("-") end
    put(string.char(48 + shown[1]))
    if fraction > 0 then
        local last = fraction
        while last > 0 and shown[last + 1] == 0 do last = last - 1 end
        if last > 0 then
            put(".")
            for i = 2, last + 1 do put(string.char(48 + shown[i])) end
        end
    end
    put("e")
    put(adjusted < 0 and "-" or "+")
    local mag = adjusted < 0 and -adjusted or adjusted
    if expDigits >= 3 then put(string.char(48 + math.floor(mag / 100) % 10)) end
    if expDigits >= 2 then put(string.char(48 + math.floor(mag / 10) % 10)) end
    put(string.char(48 + mag % 10))
    return table.concat(out)
end

-- ---------------------------------------------------------------------------
-- The engine (CalcEngine.h)
-- ---------------------------------------------------------------------------

local Engine = {}
Engine.__index = Engine
Calc.Engine = Engine

function Engine.new()
    local self = setmetatable({}, Engine)
    self:clearAll()
    return self
end

local STATE_FIELDS = { "acc", "operand", "operandLive", "repeatOperand", "entry", "entryDigits", "entryLive",
                       "entryHasDot", "entryNegative", "error_", "pendingOp", "repeatOp", "display_", "pending_" }

--- Plain-data copy of the engine state (for saving). Decimals are tables of digits, so this is safe to store.
function Engine:snapshot()
    local s = {}
    for _i, k in ipairs(STATE_FIELDS) do s[k] = self[k] end
    return s
end

--- An engine restored from a snapshot; anything missing or malformed gives a fresh engine.
function Engine.restore(s)
    local self = Engine.new()
    if type(s) ~= "table" or type(s.acc) ~= "table" or type(s.display_) ~= "string" then return self end
    local function dec(x)
        if type(x) ~= "table" or type(x.d) ~= "table" or #x.d == 0 or type(x.e) ~= "number" then return nil end
        for _i, v in ipairs(x.d) do if type(v) ~= "number" or v < 0 or v > 9 then return nil end end
        return { neg = x.neg and true or false, d = x.d, e = x.e }
    end
    local acc, operand, rep = dec(s.acc), dec(s.operand), dec(s.repeatOperand)
    if not (acc and operand and rep) then return self end
    for _i, k in ipairs(STATE_FIELDS) do self[k] = s[k] end
    self.acc, self.operand, self.repeatOperand = acc, operand, rep
    return self
end

--- The number on the display as a Lua number (all its digits, not only the ten shown), or nil while it shows an error.
function Engine:number()
    if self.error_ then return nil end
    return Dec.toNumber(self:currentValue())
end

--- Puts a decimal on the display as a result: the next operator or = takes it, a digit starts a new number.
-- (The units line does this when its two units are swapped.) Refused while the display shows an error.
function Engine:load(value)
    if self.error_ or type(value) ~= "table" or type(value.d) ~= "table" then return false end
    self.operand = value
    self.operandLive = true
    self:resetEntry()
    self:refresh()
    return true
end

function Engine:display() return self.display_ end
function Engine:pending() return self.pending_ end
function Engine:hasError() return self.error_ end

function Engine:resetEntry()
    self.entry = "0"
    self.entryDigits = 0
    self.entryLive = false
    self.entryHasDot = false
    self.entryNegative = false
end

function Engine:clearAll()
    self:resetEntry()
    self.acc = Dec.zero()
    self.operand = Dec.zero()
    self.operandLive = false
    self.repeatOperand = Dec.zero()
    self.pendingOp = nil
    self.repeatOp = nil
    self.error_ = false
    self.pending_ = ""
    self.display_ = "0"
    self:refresh()
end

function Engine:fail(why)
    self.error_ = true
    self.display_ = why
    self.pending_ = ""
    return false
end

-- The number on screen: what is being typed, a computed operand, or the accumulator.
function Engine:currentValue()
    if not self.entryLive then
        return self.operandLive and self.operand or self.acc
    end
    return Dec.fromString((self.entryNegative and "-" or "") .. self.entry) or Dec.zero()
end

function Engine:takeResult(value)
    self.acc = value
    self.entryLive = false
    self.operandLive = false
    self:refresh()
end

local STATUS_MESSAGE = { div0 = "DIVIDE BY 0", undefined = "BAD INPUT", overflow = "OVERFLOW" }

-- Applies a binary operator. Returns the result, or false after failing into the error state.
function Engine:apply(op, lhs, rhs)
    local out, status
    local prec = Calc.WORKING_DIGITS
    if op == "add" then out, status = Dec.add(lhs, rhs, prec)
    elseif op == "sub" then out, status = Dec.sub(lhs, rhs, prec)
    elseif op == "mul" then out, status = Dec.mul(lhs, rhs, prec)
    elseif op == "div" then out, status = Dec.div(lhs, rhs, prec)
    else out = rhs end
    if not out then
        self:fail(STATUS_MESSAGE[status] or "BAD INPUT")
        return false
    end
    return out
end

function Engine:press(key)
    -- An error is a wall: only the clear keys get through.
    if self.error_ and key ~= "ac" and key ~= "ce" then return end
    if isDigitKey(key) then return self:pressDigit(tonumber(key)) end
    if key == "dot" then return self:pressDot() end
    if isBinaryOp(key) then return self:pressOperator(key) end
    if key == "eq" then return self:pressEquals() end
    if key == "pct" then return self:pressPercent() end
    if key == "neg" then return self:pressNegate() end
    if key == "ac" then return self:clearAll() end
    if key == "ce" then return self:clearEntry() end
    if key == "del" then return self:pressBackspace() end
end

-- CE clears the number being typed and nothing else, except after an error, where the whole sum goes.
function Engine:clearEntry()
    if self.error_ then return self:clearAll() end
    self:resetEntry()
    self.entryLive = true
    self.operandLive = false
    self:refresh()
end

function Engine:pressDigit(d)
    self.operandLive = false
    if not self.entryLive then
        self.entry = ""
        self.entryDigits = 0
        self.entryHasDot = false
        self.entryNegative = false
        self.entryLive = true
    end
    -- Refuse the eleventh digit rather than silently rounding it.
    if self.entryDigits >= Calc.MAX_ENTRY_DIGITS then return end
    if self.entryDigits == 0 and d == 0 and not self.entryHasDot then
        self.entry = "0"
        return self:refresh()
    end
    if self.entry == "0" and not self.entryHasDot then self.entry = "" end
    self.entry = self.entry .. tostring(d)
    self.entryDigits = self.entryDigits + 1
    self:refresh()
end

function Engine:pressDot()
    self.operandLive = false
    if not self.entryLive then
        self.entry = "0"
        self.entryDigits = 0
        self.entryHasDot = false
        self.entryNegative = false
        self.entryLive = true
    end
    if self.entryHasDot then return end
    self.entry = self.entry .. "."
    self.entryHasDot = true
    self:refresh()
end

function Engine:pressBackspace()
    -- Only the number being typed; a result is never backed off.
    if not self.entryLive then return end
    local len = #self.entry
    if len == 0 then return end
    local last = self.entry:sub(len, len)
    if last == "." then self.entryHasDot = false end
    if last:match("%d") and self.entryDigits > 0 then self.entryDigits = self.entryDigits - 1 end
    self.entry = self.entry:sub(1, len - 1)
    if self.entry == "" then
        self.entry = "0"
        self.entryDigits = 0
        self.entryNegative = false
    end
    self:refresh()
end

function Engine:pressNegate()
    if self.entryLive then
        self.entryNegative = not self.entryNegative
    elseif self.operandLive then
        self.operand = Dec.negate(self.operand)
    else
        self.acc = Dec.negate(self.acc)
    end
    self:refresh()
end

function Engine:pressOperator(op)
    -- Two operators in a row replace rather than stack.
    if not self.entryLive and self.pendingOp then
        self.pendingOp = op
        self:writePending()
        self:refresh()
        return
    end
    local rhs = self:currentValue()
    if not self.pendingOp then
        self.acc = rhs
    else
        local out = self:apply(self.pendingOp, self.acc, rhs)
        if not out then return end
        self.acc = out
    end
    self.pendingOp = op
    self.entryLive = false
    self.operandLive = false
    self.repeatOp = nil
    self:writePending()
    self:refresh()
end

function Engine:pressEquals()
    local rhs, op
    if self.pendingOp then
        rhs = self:currentValue()
        op = self.pendingOp
    elseif self.repeatOp then
        -- `2 + 3 =` then `=` again repeats the operator and the operand. A number typed since becomes
        -- the left-hand side: 5 + 3 = 7 = is 10.
        if self.entryLive or self.operandLive then self.acc = self:currentValue() end
        rhs = self.repeatOperand
        op = self.repeatOp
    else
        local value = self:currentValue()
        self.pending_ = ""
        return self:takeResult(value)
    end
    local out = self:apply(op, self.acc, rhs)
    if not out then return end
    self.repeatOperand = rhs
    self.repeatOp = op
    self.pendingOp = nil
    self.pending_ = ""
    self:takeResult(out)
end

-- 200 + 10 % is 220 and 200 x 10 % is 20: percent reads the pending operator.
function Engine:pressPercent()
    local x = self:currentValue()
    local out, status = Dec.div(x, Dec.fromString("100"), Calc.WORKING_DIGITS)
    if not out then return self:fail(STATUS_MESSAGE[status] or "BAD INPUT") end
    if self.pendingOp == "add" or self.pendingOp == "sub" then
        local scaled, st2 = Dec.mul(self.acc, out, Calc.WORKING_DIGITS)
        if not scaled then return self:fail(STATUS_MESSAGE[st2] or "BAD INPUT") end
        out = scaled
    end
    -- The percentage is a computed operand, not editable text.
    self.operand = out
    self.operandLive = true
    self:resetEntry()
    self:refresh()
end

--- A decimal value as a display string inside the character budget.
function Engine:writeNumber(value)
    local rounded = roundDigits(value, Calc.SIGNIFICANT_DIGITS)
    local shape = { coeff = rounded.d, digits = #rounded.d, exponent = rounded.e, negative = rounded.neg }
    return Calc.formatDecimal(shape, Calc.MAX_DISPLAY_CHARS) or "OVERFLOW"
end

--- A Lua number as the display writes one (ten digits), or nil when it cannot be shown.
function Calc.formatNumber(x)
    local dec = Dec.fromNumber(x)
    if not dec then return nil end
    local rounded = roundDigits(dec, Calc.SIGNIFICANT_DIGITS)
    return Calc.formatDecimal({ coeff = rounded.d, digits = #rounded.d, exponent = rounded.e, negative = rounded.neg },
        Calc.MAX_DISPLAY_CHARS)
end

function Engine:writePending()
    self.pending_ = self:writeNumber(self.acc) .. " " .. (OP_GLYPH[self.pendingOp] or "?")
end

function Engine:refresh()
    if self.error_ then return end
    if self.entryLive then
        -- What is being typed is shown as typed; only a minus in front of a zero is hidden.
        local anyDigit = self.entry:find("[1-9]") ~= nil
        self.display_ = ((self.entryNegative and anyDigit) and "-" or "") .. self.entry
        return
    end
    self.display_ = self:writeNumber(self.operandLive and self.operand or self.acc)
end

--- Presses a run of keys written the way a person says them: "12+3=" ("x" times, "n" +/-, "C" AC,
-- "E" CE, "<" DEL, "/" divide, "%" percent). Spaces are ignored.
function Engine:type(keys)
    local map = { ["."] = "dot", ["+"] = "add", ["-"] = "sub", x = "mul", ["/"] = "div", ["="] = "eq", ["%"] = "pct",
                  n = "neg", C = "ac", E = "ce", ["<"] = "del" }
    for ch in keys:gmatch(".") do
        if ch:match("%d") then self:press(ch)
        elseif map[ch] then self:press(map[ch])
        elseif ch ~= " " then error("bad key '" .. ch .. "' in \"" .. keys .. "\"") end
    end
    return self.display_
end

return Calc
