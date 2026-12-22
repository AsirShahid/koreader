--[[--
Units: the measurements the Calculator converts, and reading a measurement out of a line of a book.

Pure Lua, no KOReader modules. Two users:

  * the Calculator's units line (screen.lua): Units.CATEGORIES, Units.get, Units.convert;
  * the reader (reader.lua): Units.selectionLines for selected text and Units.heldLines for a held word with
    the words around it. Both answer lines such as "8 km = 4.97 mi", or nil when there is no measurement.

What is read: a number (digits with thousands commas, a decimal point or comma, a fraction, or English number
words: "twenty-five", "a hundred", "half a", "two and a half") and a unit after it, attached ("8km", "84F"),
after a space ("8 km") or after a hyphen ("a ten-mile walk"). Feet with inches and pounds with ounces are read
together ("5 ft 10 in", 5'10", "five foot ten"). A length per second, minute or hour is a speed ("5 meters per
second", "km/h", "miles an hour"). Two numbers before one unit are a range ("5-10 km", "5 to 10 km").

What is left alone on purpose: a unit written as a letter or two needs digits before it ("one in ten" is not
inches, "5 C" is a temperature but "five C" is not), "in" and "t" must touch their number, a unit that goes on
into one this file does not know ("5 g/dL", "2 L per minute", "m/s squared") is not read as its first half, and
money ("$5m") is not a length. Milligrams and other units that only move a decimal point are for the Calculator.

Where two countries disagree the American unit is the answer and the British one follows in brackets
("2 pints = 946 mL (UK: 1.14 L)").
]]

local Units = {}

Units.MINUS = "\226\136\146" -- U+2212
Units.MAX_STRAY_WORDS = 3    -- a selection with more words than this beside its measurements is prose, not a measurement
Units.MAX_LINES = 2

-- ---------------------------------------------------------------------------
-- The units. `k` multiplies into the base unit of the category (m, kg, m/s, L, m2, kPa, kJ, kW);
-- temperature has functions to and from Celsius (so 32 F is exactly 0 C, with no kelvin in between).
-- ---------------------------------------------------------------------------

local U = {}
Units.CATEGORIES = {}

local function category(id, title)
    local c = { id = id, title = title, units = {} }
    Units.CATEGORIES[#Units.CATEGORIES + 1] = c
    return c
end

-- opts: one = label for exactly 1 ("cup"), hidden = not in the Calculator's list, alt = { label, k },
--       to / from = functions for temperature.
local function unit(c, id, label, k, name, opts)
    local u = { id = id, cat = c.id, label = label, k = k, name = name }
    for key, v in pairs(opts or {}) do u[key] = v end
    U[id] = u
    if not u.hidden then c.units[#c.units + 1] = id end
    return u
end

local length = category("length", "Length")
unit(length, "mm", "mm", 0.001, "millimeters")
unit(length, "cm", "cm", 0.01, "centimeters")
unit(length, "m", "m", 1, "meters")
unit(length, "km", "km", 1000, "kilometers")
unit(length, "in", "in", 0.0254, "inches")
unit(length, "ft", "ft", 0.3048, "feet")
unit(length, "yd", "yd", 0.9144, "yards")
unit(length, "mi", "mi", 1609.344, "miles")
unit(length, "nmi", "nmi", 1852, "nautical miles")

local weight = category("weight", "Weight")
unit(weight, "mg", "mg", 1e-6, "milligrams")
unit(weight, "g", "g", 0.001, "grams")
unit(weight, "kg", "kg", 1, "kilograms")
unit(weight, "t", "t", 1000, "metric tons")
unit(weight, "oz", "oz", 0.028349523125, "ounces")
unit(weight, "lb", "lb", 0.45359237, "pounds")
unit(weight, "st", "st", 6.35029318, "stone")
unit(weight, "ton", "US tons", 907.18474, "US tons", { one = "US ton", read = "tons", read_one = "ton",
    alt = { label = "UK", k = 1016.0469088 } })

local temperature = category("temperature", "Temperature")
unit(temperature, "C", "\194\176C", nil, "Celsius", { to = function(x) return x end, from = function(x) return x end })
unit(temperature, "F", "\194\176F", nil, "Fahrenheit", { to = function(x) return (x - 32) * 5 / 9 end,
    from = function(x) return x * 9 / 5 + 32 end })
unit(temperature, "K", "K", nil, "kelvin", { to = function(x) return x - 273.15 end, from = function(x) return x + 273.15 end })

local speed = category("speed", "Speed")
unit(speed, "m/s", "m/s", 1, "meters per second")
unit(speed, "km/h", "km/h", 1000 / 3600, "kilometers per hour")
unit(speed, "mph", "mph", 0.44704, "miles per hour")
unit(speed, "kn", "kn", 1852 / 3600, "knots")
unit(speed, "ft/s", "ft/s", 0.3048, "feet per second")

local volume = category("volume", "Volume")
unit(volume, "mL", "mL", 0.001, "milliliters")
unit(volume, "L", "L", 1, "liters")
unit(volume, "m3", "m\194\179", 1000, "cubic meters")
unit(volume, "tsp", "tsp", 0.00492892159375, "teaspoons")
unit(volume, "tbsp", "tbsp", 0.01478676478125, "tablespoons")
unit(volume, "fl_oz", "fl oz", 0.0295735295625, "fluid ounces")
unit(volume, "cup", "cups", 0.2365882365, "cups", { one = "cup" })
unit(volume, "pt", "pints", 0.473176473, "pints", { one = "pint", alt = { label = "UK", k = 0.56826125 } })
unit(volume, "qt", "qt", 0.946352946, "quarts")
unit(volume, "gal", "gal", 3.785411784, "gallons", { alt = { label = "UK", k = 4.54609 } })
unit(volume, "ft3", "ft\194\179", 28.316846592, "cubic feet")
unit(volume, "uk_pt", "UK pints", 0.56826125, "UK pints", { one = "UK pint" })
unit(volume, "uk_gal", "UK gal", 4.54609, "UK gallons")
unit(volume, "cm3", "cm\194\179", 0.001, "cubic centimeters", { hidden = true })
unit(volume, "in3", "in\194\179", 0.016387064, "cubic inches", { hidden = true })
unit(volume, "yd3", "yd\194\179", 764.554857984, "cubic yards", { hidden = true })

local area = category("area", "Area")
unit(area, "cm2", "cm\194\178", 0.0001, "square centimeters")
unit(area, "m2", "m\194\178", 1, "square meters")
unit(area, "ha", "ha", 10000, "hectares")
unit(area, "km2", "km\194\178", 1e6, "square kilometers")
unit(area, "in2", "in\194\178", 0.00064516, "square inches")
unit(area, "ft2", "ft\194\178", 0.09290304, "square feet")
unit(area, "yd2", "yd\194\178", 0.83612736, "square yards")
unit(area, "acre", "acres", 4046.8564224, "acres", { one = "acre" })
unit(area, "mi2", "mi\194\178", 2589988.110336, "square miles")

local pressure = category("pressure", "Pressure")
unit(pressure, "kPa", "kPa", 1, "kilopascals")
unit(pressure, "hPa", "hPa", 0.1, "hectopascals (millibars)")
unit(pressure, "bar", "bar", 100, "bar")
unit(pressure, "atm", "atm", 101.325, "atmospheres")
unit(pressure, "psi", "psi", 6.894757293168, "pounds per square inch")
unit(pressure, "mmHg", "mmHg", 0.133322387415, "millimeters of mercury")
unit(pressure, "inHg", "inHg", 3.386389, "inches of mercury")

local energy = category("energy", "Energy")
unit(energy, "J", "J", 0.001, "joules")
unit(energy, "kJ", "kJ", 1, "kilojoules")
unit(energy, "cal", "cal", 0.004184, "calories (small)")
unit(energy, "kcal", "kcal", 4.184, "kilocalories (food Calories)")
unit(energy, "Wh", "Wh", 3.6, "watt hours")
unit(energy, "kWh", "kWh", 3600, "kilowatt hours")
unit(energy, "BTU", "BTU", 1.05505585262, "British thermal units")

local power = category("power", "Power")
unit(power, "W", "W", 0.001, "watts")
unit(power, "kW", "kW", 1, "kilowatts")
unit(power, "hp", "hp", 0.74569987158227, "horsepower")

--- The unit with this id, or nil.
function Units.get(id) return U[id] end

--- The category with this id, or nil.
function Units.category(id)
    for _i, c in ipairs(Units.CATEGORIES) do
        if c.id == id then return c end
    end
    return nil
end

local function toBase(u, x) return u.to and u.to(x) or x * u.k end
local function fromBase(u, x) return u.from and u.from(x) or x / u.k end

--- `x` of unit `from` in unit `to` (ids). Nil when the two are not the same kind of measurement.
function Units.convert(x, from, to)
    local a, b = U[from], U[to]
    if not (a and b and a.cat == b.cat and type(x) == "number") then return nil end
    return fromBase(b, toBase(a, x))
end

-- ---------------------------------------------------------------------------
-- Writing numbers
-- ---------------------------------------------------------------------------

local function commas(digits)
    local out = digits:reverse():gsub("(%d%d%d)", "%1,"):reverse()
    return (out:gsub("^,", ""))
end

local function trimZeros(text)
    if text:find(".", 1, true) then text = text:gsub("0+$", ""):gsub("%.$", "") end
    return text
end

local function sci(a, sig)
    local mant, exp = string.format("%." .. (sig - 1) .. "e", a):match("^(.-)e([%+%-]%d+)$")
    return trimZeros(mant) .. "e" .. tostring(tonumber(exp))
end

-- A whole number of 1,000 or more, rounded to four digits that count: 3,106,856 reads 3,107,000.
local function wholeNumber(a)
    local digits = string.format("%.0f", a)
    if #digits > 4 then
        local unit = 10 ^ (#digits - 4)
        digits = string.format("%.0f", math.floor(a / unit + 0.5) * unit)
    end
    return commas(digits)
end

--- A converted value for reading: three significant digits (four from 1,000 up, as a whole number), no trailing zeros.
function Units.fmt(x, sig)
    sig = sig or 3
    if type(x) ~= "number" or x ~= x or x == math.huge or x == -math.huge then return "?" end
    local a = math.abs(x)
    local out
    if a == 0 then
        out = "0"
    elseif a >= 1e15 or a < 1e-4 then
        out = sci(a, sig)
    elseif a >= 10 ^ sig then
        out = wholeNumber(a)
    else
        out = string.format("%." .. sig .. "g", a)
        if out:find("e", 1, true) then out = wholeNumber(a) else out = trimZeros(out) end
    end
    if out == "0" then return out end
    return (x < 0 and Units.MINUS or "") .. out
end

-- A temperature: one decimal below 100 degrees, which is what a thermometer shows; whole degrees above (an oven).
local function fmtTemp(x)
    local a = math.abs(x)
    local out
    if a >= 99.95 then out = commas(string.format("%.0f", a)) else out = trimZeros(string.format("%.1f", a)) end
    if out == "0" then return out end
    return (x < 0 and Units.MINUS or "") .. out
end

-- The number as it was written: whole numbers whole, otherwise up to six digits.
local function fmtIn(x)
    local a = math.abs(x)
    local out
    if a < 1e15 and a == math.floor(a) then
        out = commas(string.format("%.0f", a))
    else
        out = string.format("%.6g", a)
        if out:find("e", 1, true) then
            out = sci(a, 6)
        else
            out = trimZeros(out)
            local whole, rest = out:match("^(%d+)(.*)$")
            if whole and #whole > 3 then out = commas(whole) .. rest end
        end
    end
    if out == "0" then return out end
    return (x < 0 and Units.MINUS or "") .. out
end

local function labelOf(u, shown, reading)
    if shown == "1" then return (reading and u.read_one) or u.one or (reading and u.read) or u.label end
    return (reading and u.read) or u.label
end

-- ---------------------------------------------------------------------------
-- What a measurement is converted to. Each entry is a unit id, or { id, min =, max = } with limits in the
-- category's base unit (so 180 cm also gets feet and inches, and 3,000 m also gets miles).
-- ---------------------------------------------------------------------------

local TARGETS = {
    mm = { "in" },
    cm = { "in", { "ft_in", min = 0.3048, max = 3.048 } },
    m = { "ft", { "ft_in", min = 0.3048, max = 3.048 }, { "mi", min = 1609.344 } },
    km = { "mi" },
    ["in"] = { { "mm", max = 0.01 }, { "cm", min = 0.01 } },
    ft = { "m", { "km", min = 1000 } },
    yd = { "m" },
    mi = { "km" },
    nmi = { "km", "mi" },
    ft_in = { "cm", "m" },
    g = { "oz", { "lb", min = 0.45359237 } },
    kg = { "lb" },
    oz = { { "g", max = 1 }, { "kg", min = 1 } },
    lb = { "kg" },
    lb_oz = { "kg" },
    st = { "kg", "lb" },
    t = { "ton", "lb" },
    ton = { "t" },
    C = { "F" },
    F = { "C" },
    K = { "C", "F" },
    ["m/s"] = { "mph", "km/h" },
    ["km/h"] = { "mph" },
    mph = { "km/h" },
    kn = { "mph", "km/h" },
    ["ft/s"] = { "m/s", "mph" },
    mL = { "fl_oz", { "tsp", max = 0.03 }, { "cup", min = 0.1 } },
    L = { "gal", "qt" },
    m3 = { "ft3" },
    tsp = { "mL" },
    tbsp = { "mL" },
    fl_oz = { "mL" },
    cup = { "mL" },
    pt = { { "mL", max = 1 }, { "L", min = 1 } },
    qt = { { "mL", max = 1 }, { "L", min = 1 } },
    gal = { "L" },
    ft3 = { "m3", "L" },
    cm3 = { "in3", "fl_oz" },
    in3 = { "cm3" },
    yd3 = { "m3" },
    cm2 = { "in2" },
    m2 = { "ft2", { "acre", min = 4046.8564224 } },
    ha = { "acre" },
    km2 = { "mi2" },
    in2 = { "cm2" },
    ft2 = { "m2" },
    yd2 = { "m2" },
    acre = { "ha" },
    mi2 = { "km2" },
    kPa = { "psi" },
    hPa = { "inHg", "psi" },
    bar = { "psi" },
    atm = { "kPa", "psi" },
    psi = { "kPa", "bar" },
    mmHg = { "kPa" },
    inHg = { "hPa" },
    kcal = { "kJ" },
    kJ = { "kcal" },
    BTU = { "kJ" },
    kW = { "hp" },
    hp = { "kW" },
}

-- For the Calculator: units a book's text is never read for, and what each is first shown in.
local FIRST_SHOWN = { mg = "g", J = "kJ", cal = "J", Wh = "kJ", kWh = "kJ", W = "kW", uk_pt = "L", uk_gal = "L", hPa = "kPa" }

--- The unit a number of unit `id` is shown in first: what a reader of the other system would ask for
-- (kilometers in miles, Fahrenheit in Celsius), else the next unit of its kind.
function Units.defaultTarget(id)
    local u = U[id]
    if not u then return nil end
    if FIRST_SHOWN[id] then return FIRST_SHOWN[id] end
    for _i, spec in ipairs(TARGETS[id] or {}) do
        local tid = type(spec) == "table" and spec[1] or spec
        if U[tid] and not U[tid].hidden and U[tid].cat == u.cat then return tid end
    end
    for _i, other in ipairs(Units.category(u.cat).units) do
        if other ~= id then return other end
    end
    return nil
end

--- The label of unit `id` after a number written as `shown` ("1" gets the singular: 1 cup, 2 cups).
function Units.label(id, shown)
    local u = U[id]
    return u and labelOf(u, shown) or ""
end

-- Feet and inches from meters: "5 ft 10.9 in". Inches to one decimal; 12 of them are another foot.
local function feetInches(meters)
    local total = math.abs(meters) / 0.0254
    local tenths = math.floor(total * 10 + 0.5)
    local feet = math.floor(tenths / 120)
    local inches = (tenths - feet * 120) / 10
    return string.format("%d ft %s in", feet, trimZeros(string.format("%.1f", inches)))
end

local function writeTarget(id, lo, hi, cat)
    if id == "ft_in" then
        if hi then return feetInches(lo) .. " to " .. feetInches(hi) end
        return feetInches(lo)
    end
    local t = U[id]
    local f = cat == "temperature" and fmtTemp or Units.fmt
    local a = f(fromBase(t, lo))
    if hi then
        local b = f(fromBase(t, hi))
        return a .. " to " .. b .. " " .. labelOf(t, b)
    end
    return a .. " " .. labelOf(t, a)
end

--- One line for a measurement found by Units.find: "8 km = 4.97 mi". Nil when there is nothing to convert to.
function Units.describe(m)
    local u = m.unit
    local lo, hi = toBase(u, m.lo), m.hi and toBase(u, m.hi) or nil
    local list = TARGETS[m.kind or u.id]
    if not list and u.cat == "speed" then
        list = u.metric and { "mph" } or { "km/h" }
    end
    if not list then return nil end
    local parts = { m.echo }
    local size = math.max(math.abs(lo), hi and math.abs(hi) or 0)
    for _i, spec in ipairs(list) do
        local id, min, max = spec, nil, nil
        if type(spec) == "table" then id, min, max = spec[1], spec.min, spec.max end
        if (not min or size >= min) and (not max or size < max) then
            parts[#parts + 1] = writeTarget(id, lo, hi, u.cat)
        end
    end
    if #parts < 2 then return nil end
    local line = table.concat(parts, " = ")
    if u.alt then
        -- The same number of the other country's unit, in the first unit that fits it.
        local scale = u.alt.k / u.k
        for _i, spec in ipairs(list) do
            local id, min, max = spec, nil, nil
            if type(spec) == "table" then id, min, max = spec[1], spec.min, spec.max end
            if (not min or size * scale >= min) and (not max or size * scale < max) then
                line = line .. " (" .. u.alt.label .. ": " .. writeTarget(id, lo * scale, hi and hi * scale or nil, u.cat) .. ")"
                break
            end
        end
    end
    return line
end

-- ---------------------------------------------------------------------------
-- Reading text: characters
-- ---------------------------------------------------------------------------

local DEGREE = { ["\194\176"] = true, ["\194\186"] = true, ["\203\154"] = true } -- degree sign, masculine ordinal, ring above
local PRIME = { ["'"] = 1, ["\226\128\178"] = 3, ["\226\128\153"] = 3 }           -- ' U+2032 U+2019
local DPRIME = { ['"'] = 1, ["\226\128\179"] = 3 }                                -- " U+2033
local DPRIME_AFTER_FEET = { ['"'] = 1, ["\226\128\179"] = 3, ["\226\128\157"] = 3 } -- and U+201D, as typeset books have it
local FRACTION = {
    ["\194\189"] = 1 / 2, ["\194\188"] = 1 / 4, ["\194\190"] = 3 / 4,
    ["\226\133\147"] = 1 / 3, ["\226\133\148"] = 2 / 3,
    ["\226\133\155"] = 1 / 8, ["\226\133\156"] = 3 / 8, ["\226\133\157"] = 5 / 8, ["\226\133\158"] = 7 / 8,
}

-- Past spaces on one line (the no-break, thin, narrow and hair spaces too). A line break is not a space.
local function skipSpaces(s, p)
    while true do
        local c = s:sub(p, p)
        if c == " " or c == "\t" then
            p = p + 1
        elseif s:sub(p, p + 1) == "\194\160" then
            p = p + 2
        elseif c == "\226" and (s:sub(p, p + 2) == "\226\128\137" or s:sub(p, p + 2) == "\226\128\175"
            or s:sub(p, p + 2) == "\226\128\138" or s:sub(p, p + 2) == "\226\128\130" or s:sub(p, p + 2) == "\226\128\131") then
            p = p + 3
        else
            return p
        end
    end
end

-- Length in bytes of a hyphen at p ("-", U+2010, U+2011), or nil.
local function hyphenAt(s, p)
    if s:sub(p, p) == "-" then return 1 end
    local c = s:sub(p, p + 2)
    if c == "\226\128\144" or c == "\226\128\145" then return 3 end
    return nil
end

-- Length in bytes of a dash between two numbers at p (a hyphen, U+2010 to U+2015, U+2212), or nil.
local function dashAt(s, p)
    if s:sub(p, p) == "-" then return 1 end
    local c = s:sub(p, p + 2)
    if c:match("^\226\128[\144-\149]$") or c == Units.MINUS then return 3 end
    return nil
end

-- True when the byte at p begins a letter or is a digit: ASCII, or a UTF-8 letter (accented Latin, Greek and
-- beyond). The signs of U+0080..U+00BF and the punctuation of U+2000..U+2BFF are not letters.
local function wordByteAt(s, p)
    local b = s:byte(p)
    if not b then return false end
    if b < 0x80 then return (b >= 48 and b <= 57) or (b >= 65 and b <= 90) or (b >= 97 and b <= 122) end
    if b < 0xC3 then return false end -- continuation bytes and U+0080..U+00BF
    if b == 0xE2 then return false end
    return true
end

local function letterAt(s, p)
    local b = s:byte(p)
    if not b then return false end
    if b >= 48 and b <= 57 then return false end
    return wordByteAt(s, p)
end

-- The ASCII word at p in lower case and the position after it.
local function wordAt(s, p)
    local w = s:match("^%a+", p)
    if not w then return nil end
    return w:lower(), p + #w
end

-- The byte position before p where the previous character begins.
local function prevChar(s, p)
    local q = p - 1
    while q > 1 and s:byte(q) >= 0x80 and s:byte(q) < 0xC0 do q = q - 1 end
    return q
end

-- ---------------------------------------------------------------------------
-- Reading text: numbers
-- ---------------------------------------------------------------------------

local ONES = { zero = 0, one = 1, two = 2, three = 3, four = 4, five = 5, six = 6, seven = 7, eight = 8, nine = 9, ten = 10,
    eleven = 11, twelve = 12, thirteen = 13, fourteen = 14, fifteen = 15, sixteen = 16, seventeen = 17, eighteen = 18,
    nineteen = 19 }
local TENS = { twenty = 20, thirty = 30, forty = 40, fifty = 50, sixty = 60, seventy = 70, eighty = 80, ninety = 90 }
local BIG = { thousand = 1e3, million = 1e6, billion = 1e9 }
local PART = { half = 1 / 2, halves = 1 / 2, quarter = 1 / 4, quarters = 1 / 4, third = 1 / 3, thirds = 1 / 3 }

-- Past the spaces at p, or past one hyphen. Returns the new position, or nil when there is neither.
local function skipJoin(s, p)
    local q = skipSpaces(s, p)
    if q > p then return q end
    local h = hyphenAt(s, p)
    if h then return p + h end
    return nil
end

-- " of a", " of an" after "a quarter" and "three quarters": the position after it, or p.
local function skipOfA(s, p)
    local q = skipSpaces(s, p)
    local w, j = wordAt(s, q)
    if q > p and w == "of" then
        local q2 = skipSpaces(s, j)
        local w2, j2 = wordAt(s, q2)
        if q2 > j and (w2 == "a" or w2 == "an") then return j2 end
    end
    return p
end

-- " and a half", "-and-a-quarter" after a number: the part and the position after it, or nil.
local function andAPart(s, p)
    local q = skipJoin(s, p)
    local w, j = wordAt(s, q or p)
    if not (q and w == "and") then return nil end
    q = skipJoin(s, j)
    w, j = wordAt(s, q or j)
    if not (q and (w == "a" or w == "an" or w == "one")) then return nil end
    q = skipJoin(s, j)
    w, j = wordAt(s, q or j)
    if q and (w == "half" or w == "quarter" or w == "third") then return PART[w], j end
    return nil
end

-- A number in words at p. Returns { v, e (last byte), words = true, article = true for a bare "a" } or nil.
local function wordNumberAt(s, p)
    local w, j = wordAt(s, p)
    if not w then return nil end
    local neg = false
    if w == "minus" or w == "negative" then
        local q = skipSpaces(s, j)
        if q == j then return nil end
        neg = true
        p = q
        w, j = wordAt(s, p)
        if not w then return nil end
    end
    local function done(v, after, article)
        return { v = neg and -v or v, e = after - 1, words = true, article = article or nil }
    end

    if w == "half" then -- "half a mile", "half an inch", "half mile"
        local q = skipSpaces(s, j)
        local w2, j2 = wordAt(s, q)
        if q > j and (w2 == "a" or w2 == "an") then return done(1 / 2, j2) end
        return done(1 / 2, j)
    end

    local total, current, state = 0, 0, nil
    local pos, after = p, nil
    if w == "a" or w == "an" then
        local q = skipSpaces(s, j)
        if q == j then return nil end
        local w2, j2 = wordAt(s, q)
        if w2 == "half" or w2 == "quarter" or w2 == "third" then -- "a half mile", "a quarter of a mile"
            return done(PART[w2], skipOfA(s, j2))
        elseif w2 == "hundred" or w2 == "dozen" or BIG[w2 or ""] then -- "a hundred", "a thousand", "a dozen"
            current, state, pos = 1, "ones", q
        else
            return done(1, j, true)
        end
    elseif not (ONES[w] or TENS[w]) then
        return nil -- "hundred yards" after "a few" is not a hundred
    end

    while true do
        local word, nxt = wordAt(s, pos)
        if not word then break end
        if ONES[word] then
            if state == "ones" or (state == "tens" and ONES[word] >= 10) then break end
            current, state = current + ONES[word], "ones"
        elseif TENS[word] then
            if state == "ones" or state == "tens" then break end
            current, state = current + TENS[word], "tens"
        elseif word == "hundred" then
            if current == 0 or current >= 100 then break end
            current, state = current * 100, "hundred"
        elseif word == "dozen" then
            if current == 0 then break end
            current, state = current * 12, "hundred"
        elseif BIG[word] then
            if current == 0 then break end
            total, current, state = total + current * BIG[word], 0, "big"
        elseif word == "and" and (state == "hundred" or state == "big") then
            -- "one hundred and five": only when a number goes on after it
            local q = skipSpaces(s, nxt)
            local w2 = wordAt(s, q)
            if not (q > nxt and w2 and (ONES[w2] or TENS[w2])) then break end
            pos = q
            word = nil
        else
            break
        end
        if word then
            after = nxt
            local q = skipJoin(s, nxt)
            if not q then break end
            pos = q
        end
    end
    if not after then return nil end
    local v = total + current

    -- "ninety-nine point five"
    do
        local q = skipSpaces(s, after)
        local w1, j1 = wordAt(s, q)
        if q > after and w1 == "point" then
            local digits, at = "", j1
            while true do
                local q2 = skipSpaces(s, at)
                local d, dj = wordAt(s, q2)
                if d == "oh" then d = "zero" end
                if not (q2 > at and d and ONES[d] and ONES[d] < 10) then break end
                digits, at = digits .. ONES[d], dj
            end
            if digits ~= "" then return done(v + tonumber("0." .. digits), at) end
        end
    end

    -- "three quarters of a mile", "two thirds", "one half"
    local q = skipJoin(s, after)
    local pw, pj = wordAt(s, q or after)
    if q and PART[pw or ""] and v >= 1 and v <= 9 and state == "ones" then
        return done(v * PART[pw], skipOfA(s, pj))
    end
    local part, part_end = andAPart(s, after)
    if part then return done(v + part, part_end) end
    return done(v, after)
end

-- A number in digits at p (a sign before it is looked for by the caller). Returns { v, e, digits = true } or nil.
local function digitNumberAt(s, p)
    local j = p
    local int = s:match("^%d+", j)
    local grouped = false
    if int then
        j = j + #int
        if #int <= 3 then
            while s:match("^,%d%d%d", j) and not s:match("^,%d%d%d%d", j) do
                int = int .. s:sub(j + 1, j + 3)
                j = j + 4
                grouped = true
            end
        end
    end
    local frac = s:match("^%.(%d+)", j)
    if frac then
        j = j + 1 + #frac
    elseif int and not grouped then
        frac = s:match("^,(%d%d?)%f[%D]", j) -- a decimal comma: "8,5 km"
        if frac then j = j + 1 + #frac end
    end
    local v
    if int or frac then v = tonumber((int or "0") .. "." .. (frac or "0")) end

    -- A fraction: alone ("1/2 inch", a fraction sign) or after a whole number ("3 1/2", "1" and a fraction sign).
    local function fractionAt(q)
        for len = 2, 3 do
            local f = FRACTION[s:sub(q, q + len - 1)]
            if f then return f, q + len end
        end
        local a, b = s:match("^(%d+)/(%d+)", q)
        if a and tonumber(b) > 0 and tonumber(b) <= 64 and tonumber(a) < tonumber(b) and not s:match("^%d+/%d+[%d/]", q) then
            return tonumber(a) / tonumber(b), q + #a + 1 + #b
        end
        return nil
    end
    if not v then
        local f, after = fractionAt(p)
        if not f then return nil end
        return { v = f, e = after - 1, digits = true }
    end
    if not frac then
        local below = s:match("^/(%d+)", j)
        if below and int and not grouped and tonumber(below) > 0 and tonumber(below) <= 64 and tonumber(int) < tonumber(below)
            and not s:match("^/%d+[%d/]", j) then
            v, j = tonumber(int) / tonumber(below), j + 1 + #below -- "1/2"
        else
            local f, after = fractionAt(skipSpaces(s, j)) -- "3 1/2", "1" and a fraction sign
            if f then v, j = v + f, after end
        end
    end

    -- "5 million", "2 dozen"
    local q = skipSpaces(s, j)
    local w, wj = wordAt(s, q)
    if q > j and w and not letterAt(s, wj) then
        if BIG[w] then v, j = v * BIG[w], wj
        elseif w == "hundred" then v, j = v * 100, wj
        elseif w == "dozen" then v, j = v * 12, wj end
    end
    local part, part_end = andAPart(s, j)
    if part then v, j = v + part, part_end end
    return { v = v, e = j - 1, digits = true }
end

local CURRENCY = { ["$"] = true, ["\194\163"] = true, ["\226\130\172"] = true, ["\194\165"] = true }

-- A number that can begin at p, with its sign. Returns { v, s, e, digits | words, article } or nil.
-- `strict` (the scan) also asks that the number is not the tail of a word, of another number or of a price.
local function numberAt(s, p, strict)
    local b = s:byte(p)
    if not b then return nil end
    local start, neg = p, false
    local sign = (s:sub(p, p) == "-" and 1) or (s:sub(p, p + 2) == Units.MINUS and 3) or nil
    if sign then
        if not s:match("^%.?%d", p + sign) then return nil end
        neg = true
        p = p + sign
        b = s:byte(p)
    end
    local digit_start = (b >= 48 and b <= 57) or (b == 46 and s:match("^%.%d", p)) or FRACTION[s:sub(p, p + 1)] or FRACTION[s:sub(p, p + 2)]
    if digit_start then
        if strict and start > 1 then
            local q = prevChar(s, start)
            local before = s:sub(q, start - 1)
            if wordByteAt(s, q) or CURRENCY[before] then return nil end
            if (before == "." or before == ",") and q > 1 and s:sub(q - 1, q - 1):match("%d") then return nil end
            if not sign and (before == "-" or before == Units.MINUS) then
                -- "-5" after a space or at the start is minus five; "covid-19" and "5-10" are not
                local q2 = q > 1 and prevChar(s, q) or nil
                if not q2 or not (wordByteAt(s, q2) or s:sub(q2, q - 1) == ")") then
                    neg = true
                    start = q
                end
            end
        end
        local n = digitNumberAt(s, p)
        if not n then return nil end
        n.s = start
        if neg then n.v = -n.v end
        return n
    end
    if sign then return nil end
    if not s:match("^%a", p) then return nil end
    if strict and p > 1 and wordByteAt(s, prevChar(s, p)) then return nil end
    local w, j = wordAt(s, p)
    if w == "minus" or w == "negative" then -- "minus 5"
        local q = skipSpaces(s, j)
        if q > j and s:match("^%.?%d", q) then
            local d = digitNumberAt(s, q)
            if d then
                d.s, d.v = p, -d.v
                return d
            end
        end
    end
    local n = wordNumberAt(s, p)
    if n then n.s = p end
    return n
end

-- ---------------------------------------------------------------------------
-- Reading text: units
-- ---------------------------------------------------------------------------

local NAMES = {}  -- lower-case name, up to four words -> unit id; read after digits and after number words
local function names(id, ...)
    for _i, n in ipairs({ ... }) do NAMES[n] = id end
end
names("mm", "millimeter", "millimeters", "millimetre", "millimetres")
names("cm", "centimeter", "centimeters", "centimetre", "centimetres")
names("m", "meter", "meters", "metre", "metres")
names("km", "kilometer", "kilometers", "kilometre", "kilometres")
names("in", "inch", "inches")
names("ft", "foot", "feet")
names("yd", "yard", "yards")
names("mi", "mile", "miles")
names("nmi", "nautical mile", "nautical miles")
names("g", "gram", "grams", "gramme", "grammes")
names("kg", "kilogram", "kilograms", "kilogramme", "kilogrammes", "kilo", "kilos")
names("t", "tonne", "tonnes", "metric ton", "metric tons")
names("oz", "ounce", "ounces")
names("lb", "pound", "pounds")
names("st", "stone")
names("ton", "ton", "tons")
names("kn", "knot", "knots")
names("mL", "milliliter", "milliliters", "millilitre", "millilitres")
names("L", "liter", "liters", "litre", "litres")
names("tsp", "teaspoon", "teaspoons")
names("tbsp", "tablespoon", "tablespoons")
names("fl_oz", "fluid ounce", "fluid ounces")
names("cup", "cup", "cups")
names("pt", "pint", "pints")
names("qt", "quart", "quarts")
names("gal", "gallon", "gallons")
names("ha", "hectare", "hectares")
names("acre", "acre", "acres")
names("kPa", "kilopascal", "kilopascals")
names("atm", "atmosphere", "atmospheres")
names("psi", "pounds per square inch", "pound per square inch")
names("mmHg", "millimeters of mercury", "millimetres of mercury")
names("inHg", "inches of mercury")
names("kcal", "calorie", "calories", "kilocalorie", "kilocalories")
names("kJ", "kilojoule", "kilojoules")
names("kW", "kilowatt", "kilowatts")
names("hp", "horsepower")
names("mph", "miles per hour", "miles an hour")
names("km/h", "kilometers per hour", "kilometres per hour", "kilometers an hour", "kilometres an hour")

-- Symbols: read after digits only. One letter is matched as written; longer ones in any case, unless marked
-- "=" (as written: "5 atm" is a pressure, "5 ATM" is not).
-- "!" = must touch the number or follow a hyphen ("5in", "5t"); "in" may also stand apart where no word follows
-- it or the number has a fraction ("0.25 in", "12 in.", never "5 in the morning").
local SYMBOLS = {}
local function symbols(id, ...)
    for _i, text in ipairs({ ... }) do
        local tight, exact = false, false
        if text:sub(1, 1) == "!" then tight, text = true, text:sub(2) end
        if text:sub(1, 1) == "=" then exact, text = true, text:sub(2) end
        local fold = #text > 1 and not exact
        SYMBOLS[#SYMBOLS + 1] = { text = fold and text:lower() or text, id = id, fold = fold, tight = tight }
    end
end
symbols("mm", "mm")
symbols("cm", "cm")
symbols("m", "m")
symbols("km", "km", "kms")
symbols("in", "!in")
symbols("ft", "ft")
symbols("yd", "yd", "yds")
symbols("mi", "=mi")
symbols("nmi", "nmi")
symbols("g", "g")
symbols("kg", "kg", "kgs")
symbols("t", "!t")
symbols("oz", "oz")
symbols("lb", "lb", "lbs")
symbols("mph", "mph", "m.p.h", "m. p. h")
symbols("km/h", "kph", "kmh", "kmph", "k.p.h")
symbols("kn", "=kt", "=kts")
symbols("mL", "ml")
symbols("L", "L", "l")
symbols("tsp", "tsp")
symbols("tbsp", "tbsp")
symbols("fl_oz", "fl oz", "fl. oz", "fl.oz")
symbols("qt", "qt")
symbols("gal", "gal")
symbols("cm3", "cc")
symbols("ha", "=ha")
symbols("kPa", "kpa")
symbols("hPa", "hpa", "mbar")
symbols("bar", "=bar")
symbols("atm", "=atm")
symbols("psi", "psi", "p.s.i")
symbols("mmHg", "mmhg", "mm hg")
symbols("inHg", "inhg")
symbols("kcal", "kcal", "cal")
symbols("kJ", "kj")
symbols("BTU", "btu")
symbols("kW", "kw")
symbols("hp", "hp")
table.sort(SYMBOLS, function(a, b)
    if #a.text ~= #b.text then return #a.text > #b.text end
    return a.text < b.text
end)

local NOT_AFTER_A = { st = true, kn = true } -- "a stone wall", "a knot in the rope"
local AREA_OF = { cm = "cm2", m = "m2", km = "km2", ["in"] = "in2", ft = "ft2", yd = "yd2", mi = "mi2" }
local VOLUME_OF = { cm = "cm3", m = "m3", ["in"] = "in3", ft = "ft3", yd = "yd3" }
local METRIC_LENGTH = { mm = true, cm = true, m = true, km = true }
local TIME = { s = 1, sec = 1, secs = 1, second = 1, seconds = 1, min = 60, mins = 60, minute = 60, minutes = 60,
    h = 3600, hr = 3600, hrs = 3600, hour = 3600, hours = 3600 }
local TIME_LABEL = { [1] = "s", [60] = "min", [3600] = "h" }

-- A unit name at p: the longest of up to four words. Returns id, position after, or nil.
local function nameAt(s, p)
    local ends, words = {}, {}
    local q = p
    for i = 1, 4 do
        local w, j = wordAt(s, q)
        if not w or letterAt(s, j) then break end
        words[i], ends[i] = w, j
        local nxt = skipJoin(s, j)
        if not nxt then break end
        q = nxt
    end
    for n = #words, 1, -1 do
        local id = NAMES[table.concat(words, " ", 1, n)]
        if id then return id, ends[n] end
    end
    return nil
end

-- A unit symbol at p. Returns id, position after, the entry, or nil.
local function symbolAt(s, p)
    for _i, sym in ipairs(SYMBOLS) do
        local got = s:sub(p, p + #sym.text - 1)
        if sym.fold then got = got:lower() end
        if got == sym.text then
            local after = p + #sym.text
            -- "m2", "ft3": a power written as a plain digit
            local power = s:match("^[23]", after)
            if power and not wordByteAt(s, after + 1) and (power == "2" and AREA_OF or VOLUME_OF)[sym.id] then
                return (power == "2" and AREA_OF or VOLUME_OF)[sym.id], after + 1, sym
            end
            -- "6ft2in": feet and pounds may run into the digits of their inches and ounces
            if not wordByteAt(s, after) or ((sym.id == "ft" or sym.id == "lb") and s:match("^%d", after)) then
                return sym.id, after, sym
            end
        end
    end
    return nil
end

-- A temperature scale at p: "°F", "° C", "degrees Fahrenheit", "deg C", "Celsius", and "F" or "C" alone after digits.
local function temperatureAt(s, p, num)
    local q, marked = p, false
    if DEGREE[s:sub(q, q + 1)] then
        q, marked = q + 2, true
    else
        local w, j = wordAt(s, q)
        if w == "degrees" or w == "degree" or w == "deg" then
            q, marked = j, true
            if s:sub(q, q) == "." then q = q + 1 end
        end
    end
    local q2 = skipSpaces(s, q)
    local raw = s:match("^%a+", q2)
    if not raw or letterAt(s, q2 + #raw) then return nil end
    local low = raw:lower()
    local id
    if low == "fahrenheit" then id = "F"
    elseif low == "celsius" or low == "centigrade" then id = "C"
    elseif low == "kelvin" or low == "kelvins" then id = "K"
    elseif #raw == 1 and (marked or num.digits) then
        if raw == "F" or (marked and raw == "f") then id = "F"
        elseif raw == "C" or (marked and raw == "c") then id = "C"
        elseif marked and raw == "K" then id = "K" end
    end
    if not id then return nil end
    return id, q2 + #raw
end

-- "per second", "/h", "an hour" at p: seconds, position after. Nil when there is no such thing.
local function perTimeAt(s, p)
    local q = skipSpaces(s, p)
    local slash = s:sub(q, q) == "/"
    if slash then
        q = skipSpaces(s, q + 1)
    else
        local w, j = wordAt(s, q)
        if not (q > p and (w == "per" or w == "an" or w == "a" or w == "each")) then return nil end
        local q2 = skipSpaces(s, j)
        if q2 == j then return nil end
        q = q2
        local t = wordAt(s, q)
        if (w == "a" or w == "an") and not (t == "second" or t == "minute" or t == "hour") then return nil end
    end
    local t, j = wordAt(s, q)
    if not (t and TIME[t]) or wordByteAt(s, j) then return nil end
    return TIME[t], j
end

-- True when the text at p makes what was read so far part of a unit this file does not know:
-- "/dL", " per minute", " squared".
local function goesOn(s, p)
    local q = skipSpaces(s, p)
    if s:sub(q, q) == "/" and s:match("^/%s*%a", q) then return true end
    if s:sub(q, q + 1) == "\194\178" or s:sub(q, q + 1) == "\194\179" then return true end
    local w = wordAt(s, q)
    if q > p and (w == "per" or w == "squared" or w == "cubed") then return true end
    return false
end

-- The unit at p, for the number before it. `gap` is what stood between them: "" (touching), " " or "-".
-- Returns { unit, e = position after, kind } or nil.
local function unitAt(s, p, num, gap)
    local id, after, plain_length

    local tid, tafter = temperatureAt(s, p, num)
    if tid then return { unit = U[tid], e = tafter } end

    -- "square meters", "sq ft", "cubic feet", "cu. yd"
    local w, j = wordAt(s, p)
    if w == "square" or w == "sq" or w == "cubic" or w == "cu" then
        local q = j
        if s:sub(q, q) == "." then q = q + 1 end
        local q2 = skipSpaces(s, q)
        if q2 > j or q > j then
            local lid, lafter = nameAt(s, q2)
            if not lid and num.digits then lid, lafter = symbolAt(s, q2) end
            local map = (w == "square" or w == "sq") and AREA_OF or VOLUME_OF
            if lid and map[lid] then return { unit = U[map[lid]], e = lafter } end
        end
    end

    id, after = nameAt(s, p)
    if not id and num.digits then
        local sym
        id, after, sym = symbolAt(s, p)
        if id and sym.tight and gap == " " then
            local q = skipSpaces(s, after)
            local word_follows = q > after and wordByteAt(s, q)
            if not (id == "in" and (num.v ~= math.floor(num.v) or not word_follows)) then id = nil end
        end
    end

    -- Feet and inches as marks: 5'10", 6'2, and a lone prime.
    if not id and num.digits and gap == "" then
        local quote_before = num.s > 1 and s:sub(num.s - 1, num.s - 1) == '"'
        for mark, len in pairs(PRIME) do
            if s:sub(p, p + len - 1) == mark then
                local at = p + len
                if s:sub(at, at) == " " and s:match("^ %d+%.?%d*[\"\226]", at) then at = at + 1 end -- 5' 10"
                local inches = s:match("^%d+%.?%d*", at)
                if inches and tonumber(inches) < 12 then
                    local q = at + #inches
                    for dmark, dlen in pairs(DPRIME_AFTER_FEET) do
                        if s:sub(q, q + dlen - 1) == dmark then q = q + dlen break end
                    end
                    if not wordByteAt(s, q) then
                        return { unit = U.ft, e = q, kind = "ft_in", value = num.v + tonumber(inches) / 12,
                                 echo = fmtIn(num.v) .. " ft " .. fmtIn(tonumber(inches)) .. " in" }
                    end
                elseif len == 3 and mark == "\226\128\178" and not wordByteAt(s, p + len) then
                    return { unit = U.ft, e = p + len }
                end
            end
        end
        if not quote_before then
            for mark, len in pairs(DPRIME) do
                if s:sub(p, p + len - 1) == mark and not wordByteAt(s, p + len) then return { unit = U["in"], e = p + len } end
            end
        end
    end
    if not id then return nil end

    -- A length goes on: squared, cubed, per second.
    if U[id].cat == "length" then
        local sup = s:sub(after, after + 1)
        local sw, sj = nil, nil
        local q = skipSpaces(s, after)
        if q > after then sw, sj = wordAt(s, q) end
        if sup == "\194\178" and AREA_OF[id] then
            id, after = AREA_OF[id], after + 2
        elseif sup == "\194\179" and VOLUME_OF[id] then
            id, after = VOLUME_OF[id], after + 2
        elseif sw == "squared" and AREA_OF[id] and not letterAt(s, sj) then
            id, after = AREA_OF[id], sj
        elseif sw == "cubed" and VOLUME_OF[id] and not letterAt(s, sj) then
            id, after = VOLUME_OF[id], sj
        else
            local seconds, pafter = perTimeAt(s, after)
            if seconds then
                if goesOn(s, pafter) then return nil end -- "m/s squared", "meters per second per second"
                local k = U[id].k / seconds
                for _i, sid in ipairs(speed.units) do
                    if math.abs(U[sid].k - k) < 1e-9 * k then return { unit = U[sid], e = pafter } end
                end
                return { unit = { id = id .. "/" .. TIME_LABEL[seconds], cat = "speed", k = k, metric = METRIC_LENGTH[id],
                                  label = U[id].label .. "/" .. TIME_LABEL[seconds] }, e = pafter }
            end
            plain_length = true
        end
    end
    if goesOn(s, after) then return nil end
    return { unit = U[id], e = after, plain = plain_length }
end

-- ---------------------------------------------------------------------------
-- Reading text: measurements
-- ---------------------------------------------------------------------------

-- The unit after a number, with feet and inches or pounds and ounces read together.
-- Returns a measurement without its start, or nil.
local function measureAfter(s, num)
    local p = num.e + 1
    local gap, q = "", skipSpaces(s, p)
    if q > p then
        gap = " "
    else
        local h = hyphenAt(s, p)
        if h then gap, q = "-", p + h end
    end
    if num.words and gap == "" then return nil end
    local found = unitAt(s, q, num, gap)
    if not found then return nil end
    if num.article and NOT_AFTER_A[found.unit.id] then return nil end
    local m = { unit = found.unit, lo = found.value or num.v, e = found.e - 1, kind = found.kind, echo = found.echo,
                article = num.article, words = num.words }
    if found.kind then return m end

    -- A second, smaller part: "5 ft 10 in", "five foot ten", "7 lb 3 oz".
    local id = found.unit.id
    if (id == "ft" and found.plain) or id == "lb" then
        local from = found.e
        if s:match("^[%.,] ", from) then from = from + 1 end -- "5 ft. 10 in.", "5 feet, 10 inches"
        local q2 = skipJoin(s, from) or (s:match("^%d", from) and from) -- "6ft2in"
        local second = q2 and numberAt(s, q2, false)
        if second and not second.article and second.v >= 0 and second.v == math.abs(second.v) then
            local p2 = second.e + 1
            local gap2, q3 = "", skipSpaces(s, p2)
            if q3 > p2 then
                gap2 = " "
            else
                local h = hyphenAt(s, p2)
                if h then gap2, q3 = "-", p2 + h end
            end
            local small
            if not (second.words and gap2 == "") then
                -- after feet, "in" may stand apart from its number
                small = unitAt(s, q3, second, (id == "ft" and gap2 == " ") and "-" or gap2)
            end
            local want = id == "ft" and "in" or "oz"
            local per = id == "ft" and 12 or 16
            if small and small.unit.id == want and not small.kind and second.v < per then
                m.lo, m.e, m.kind = num.v + second.v / per, small.e - 1, id .. "_" .. want
                m.echo = fmtIn(num.v) .. " " .. id .. " " .. fmtIn(second.v) .. " " .. want
            elseif not small and id == "ft" and second.v < 12 and second.v == math.floor(second.v)
                and not wordByteAt(s, second.e + 1) and not unitAt(s, q3, second, gap2) then
                -- "five foot ten", "6 ft 2": the singular or the abbreviation, and nothing that reads as another
                -- unit. After "feet" only where the phrase ends or says "tall" ("six feet two", not "ten feet two men").
                local written = s:sub(q, found.e - 1):lower()
                local next_word = wordAt(s, skipSpaces(s, second.e + 1))
                if written == "foot" or written == "ft" or (written == "feet" and (not next_word or next_word == "tall")) then
                    m.lo, m.e, m.kind = num.v + second.v / 12, second.e, "ft_in"
                    m.echo = fmtIn(num.v) .. " ft " .. fmtIn(second.v) .. " in"
                end
            end
        end
    end
    return m
end

-- "between" just before p (for "between 5 and 10 km").
local function afterBetween(s, p)
    local before = s:sub(math.max(1, p - 12), p - 1):lower()
    return before:match("between%s+$") ~= nil
end

-- The measurement that begins at p, or nil.
local function measurementAt(s, p)
    local num = numberAt(s, p, true)
    if not num then return nil end
    local m = measureAfter(s, num)
    if not m then
        -- A range: a dash or "to" or "or" (or "and" after "between"), then the number that carries the unit.
        local q = skipSpaces(s, num.e + 1)
        local spaced = q > num.e + 1
        local d = dashAt(s, q)
        local second_at
        if d then
            second_at = skipSpaces(s, q + d)
        elseif spaced then
            local w, j = wordAt(s, q)
            if (w == "to" or w == "or" or (w == "and" and afterBetween(s, num.s))) and skipSpaces(s, j) > j then
                second_at = skipSpaces(s, j)
            end
        end
        local second = second_at and numberAt(s, second_at, false)
        if second and not second.article and not num.article then
            m = measureAfter(s, second)
            if m and not m.kind then
                m.hi, m.lo = m.lo, num.v
                m.words = num.words and second.words or nil
            else
                m = nil
            end
        end
    end
    if not m then return nil end
    m.s = num.s
    if not m.echo then
        local a = fmtIn(m.lo)
        if m.hi then
            local b = fmtIn(m.hi)
            m.echo = a .. " to " .. b .. " " .. labelOf(m.unit, b, true)
        else
            m.echo = a .. " " .. labelOf(m.unit, a, true)
        end
    end
    return m
end

--- Every measurement in `text`, in order: { s, e (byte span), unit, lo, hi, echo, article, words }.
function Units.find(text)
    local out = {}
    if type(text) ~= "string" then return out end
    local p, n = 1, #text
    while p <= n do
        local b = text:byte(p)
        local m
        -- a number can begin at a digit, a point, a sign, a fraction sign or a letter
        if (b >= 48 and b <= 57) or b == 46 or b == 45 or b >= 0xC2 or (b >= 65 and b <= 90) or (b >= 97 and b <= 122) then
            local ok, got = pcall(measurementAt, text, p)
            if ok then m = got end
        end
        if m and m.e >= p then
            out[#out + 1] = m
            p = m.e + 1
        elseif b >= 0xC0 then
            p = p + 1
            while p <= n and text:byte(p) >= 0x80 and text:byte(p) < 0xC0 do p = p + 1 end
        elseif (b >= 65 and b <= 90) or (b >= 97 and b <= 122) then
            p = p + #text:match("^%a+", p) -- a word that is not a number: on to the next one
        else
            p = p + 1
        end
    end
    return out
end

-- How many words of `text` are outside the spans of `found`.
local function strayWords(text, found)
    local count, p = 0, 1
    local function tally(piece)
        for token in piece:gmatch("[^%s]+") do
            for i = 1, #token do
                if wordByteAt(token, i) then count = count + 1 break end
            end
        end
    end
    for _i, m in ipairs(found) do
        tally(text:sub(p, m.s - 1))
        p = m.e + 1
    end
    tally(text:sub(p))
    return count
end

--- Lines for selected text: one per measurement (two at most), or nil when the selection holds none or is
-- mostly something else.
function Units.selectionLines(text)
    local found = Units.find(text)
    if #found == 0 then return nil end
    if strayWords(text, found) > Units.MAX_STRAY_WORDS then return nil end
    local lines = {}
    for _i, m in ipairs(found) do
        local line = Units.describe(m)
        if line then lines[#lines + 1] = line end
        if #lines >= Units.MAX_LINES then break end
    end
    if #lines == 0 then return nil end
    return lines, found
end

--- Lines for a held word with the text before and after it: the measurement the word is part of, or nil.
-- A unit after a bare "a" or "an" is left to the dictionary ("a foot", "a stone").
function Units.heldLines(before, word, after)
    before, word, after = before or "", word or "", after or ""
    if word == "" then return nil end
    local from, to = #before + 1, #before + #word
    for _i, m in ipairs(Units.find(before .. word .. after)) do
        if m.s <= to and m.e >= from then
            if m.article then return nil end
            local line = Units.describe(m)
            if line then return { line }, { m } end
            return nil
        end
    end
    return nil
end

return Units
