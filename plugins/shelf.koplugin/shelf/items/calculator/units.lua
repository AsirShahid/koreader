--[[--
Units: the measurements the Calculator converts, and reading a measurement out of a line of a book.

Pure Lua, no KOReader modules. Two users:

  * the Calculator's units line (screen.lua): Units.CATEGORIES, Units.get, Units.convert;
  * the reader (reader.lua): Units.selectionLines for selected text and Units.heldLines for a held word with
    the words around it. Both answer lines such as "8 km = 4.97 mi", or nil when there is no measurement.

What is read: a number and a unit after it, attached ("8km", "84F"), after a space of any kind ("8 km") or after
a hyphen ("a ten-mile walk").

  * Numbers: digits with thousands commas (or the no-break and thin spaces of typeset books and the Swiss
    1'200; a plain space is not read as one), a decimal point, comma or raised dot, fractions ("3 1/2", "3/16", "1-1/4", the fraction
    signs, raised over lowered digits), powers of ten ("2.0 x 10^-3"), a sign ("-5", the real minus with or
    without a space after it, "minus five", "5+ miles"), and English number words ("twenty-five", "a hundred",
    "three score", "half a", "two and a half", "a mile and a half", "three quarters of a", "five-eighths of a",
    "ninety-nine point five", "point six", "nought point nought five", "a mile and three quarters", "a couple of",
    "a single"). A symbol of two letters or more may
    follow a number in words ("thirty-five mph").
  * Read together: feet with inches, pounds with ounces, stone with pounds, metres with centimetres ("5 ft 10 in",
    5'10", 6' 10 1/2", 6'-8", "five foot ten", "12 st 7 lb", "8st7lb", "a stone and two pounds", "one metre eighty tall"); a length per second, minute or hour as a speed ("5 meters per
    second", "km/h", "km h-1", "miles an hour", "a 70-mile-an-hour gale", "500 fpm"); two numbers before one unit,
    or two measurements joined by "to", as a range ("5-10 km", "from 2 m to 3 m", "a two- to three-mile walk").
  * Several numbers that share a unit, each converted, on one line: the sides of a size ("8 by 10 inches",
    "10-by-14-foot"), the two pressures of a blood pressure ("120/80 mmHg = 16/10.7 kPa"), a list ("9, 12 and
    15 cm").
  * A temperature that is a difference ("rose by 2 C", "10 C warmer", "up 2 F", a plus-or-minus, a Greek delta,
    "within 0.3 C of", "above preindustrial levels", "deviation: -0.6 C", "6 C apart", "2 C of warming") is a change: 2 C is then 3.6 F. "ten below zero Fahrenheit" is -10.
  * The British unit where the text names it ("long tons", "imperial pints", "9 imp. gal.", "4 pints (British)");
    otherwise the American one, with the British figure in brackets ("2 pints = 946 mL (UK: 1.14 L)").
  * A quantity shared out over things is still the quantity ("5 kg per person", "1,680 kJ per serving").
  * The typography of a book is taken out first (clean): soft hyphens and zero-width characters, the fraction
    slash, the one-character Celsius, Fahrenheit and kelvin signs.

What is left alone on purpose:

  * A unit written as a letter or two needs digits before it ("one in ten" is not inches, "five C" is not a
    temperature). "in" must touch its number unless nothing reads on after it or "of" does ("3 in of water");
    "K" must stand apart ("4K"), "st" too unless it cannot be an ordinal ("12st", never "1st" or "21st"); a
    recipe's "t." before an ingredient is a teaspoon and "T." a tablespoon, "payload 7 t" tonnes.
  * "pt" and "pts" are points far more often than pints: a pint only with a fraction, "of" or a liquid after it.
  * A number and a bare F or C (no degree sign) is a temperature only where something says so: a word about heat
    or weather near it ("it was 84F", "stored at 4C", "in 84F heat"), a fraction or a minus, a degree sign or the
    other scale in the same text, or next to nothing else ("84F" by itself). Otherwise it is a seat, a flat, a
    figure, an isotope, a fighter, a score, a patient, a catheter, an imaging category, a charge ("seats 12F and
    12E", "flat 23C", "Figure 2F", "[18F]", "F-16C", "112-108 F", "A 72F presented with", "a 6F sheath",
    "BI-RADS 4C", "a charge of 3 C"). The cost: "we hiked in 95F for six hours" is not read.
  * A unit that is also a word, after a bare "a" or a small number in words, without a sign that it measures:
    "two feet were numb", "a foot in the door", "a yard sale", "a ton of bricks", "a ton of excuses" (a ton after
    a bare "a" only before a material: "a ton of coal"), "thanks a ton", "three Cups",
    "tied two knots", "on all four feet", "3 yards had pools". "two feet deep", "a mile away", "a pint of milk"
    and "a two-foot drop" are read.
  * A unit's name inside a name or a title: "one Miles Davis record", "Three Mile Island", "Six Feet Under".
  * A symbol that means something else where it stands: "2h 15m", "10m readers", "9 g turns", "18 kt gold",
    "a 12-bar blues", "1 bar of soap", "12 pt type", "pt. 2", "a 3-pt shot", "5 pounds in cash", "a 5 K run",
    "2 K+ ions", "8 FT attempts" (free throws), "5 mM" (millimolar), "aged 3y 8m", "pain 7/10 in bed", "four stone
    pillars", "one pound fifty", "two pounds in loose change", "a figure-eight knot", "the 5 m's of marketing", a lap
    time or arcseconds written with primes, the 5' and 3' ends of a nucleic acid, "the 89' of play".
  * A unit that goes on into one this file does not know ("5 g/dL", "6 L/100 km", "2 L per minute", "80 mL h-1",
    "1.5 g kg-1 day-1", "160 lb-ft", "60 kW h", "m/s squared", "N·m"), money ("$5m"), a number after a slash, minutes and seconds of arc, a temperature colder than absolute
    zero, and a number in the paragraph above.
  * Milligrams and other units that only move a decimal point are for the Calculator. Lab values (mg/dL, mmol/L)
    need the analyte and are not converted.

These rules came out of four rounds of blind test cases written by a second model that had not seen this file
(tools/crossplay/shelf/tests/units_blind_cases_*.lua, each with its honest first score). The fourth round was
held out: on its 497 sure cases the first version of this file passed 66 %, the versions after one, two and
three rounds 88 %, 93 % and 95 %. So expect about one unusual phrasing in twenty to be missed or misread; the
word lists below are short on purpose, and a new round would still find some.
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
-- read in books, not listed in the Calculator
unit(length, "furlong", "furlongs", 201.168, "furlongs", { one = "furlong", hidden = true })
unit(length, "fathom", "fathoms", 1.8288, "fathoms", { one = "fathom", hidden = true })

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
-- as a book names them when it says which: "short tons", "long tons" (no other country's figure beside these)
unit(weight, "ton_us", "US tons", 907.18474, "US tons", { one = "US ton", hidden = true })
unit(weight, "long_ton", "UK tons", 1016.0469088, "UK (long) tons", { one = "UK ton", hidden = true })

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
unit(speed, "ft/min", "ft/min", 0.3048 / 60, "feet per minute", { hidden = true })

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
unit(volume, "cL", "cL", 0.01, "centiliters", { hidden = true })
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
unit(pressure, "inHg", "inHg", 25.4 * 0.133322387415, "inches of mercury")
unit(pressure, "cmH2O", "cmH2O", 0.0980665, "centimeters of water", { hidden = true })
unit(pressure, "mmH2O", "mmH2O", 0.00980665, "millimeters of water", { hidden = true })
unit(pressure, "torr", "torr", 101.325 / 760, "torr", { hidden = true })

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
    furlong = { "m", "mi" },
    fathom = { "ft", "m" },
    ft_in = { "cm", "m" },
    g = { "oz", { "lb", min = 0.45359237 } },
    kg = { "lb" },
    oz = { { "g", max = 1 }, { "kg", min = 1 } },
    lb = { "kg" },
    lb_oz = { "kg" },
    st = { "kg", "lb" },
    st_lb = { "kg", "lb" },
    m_cm = { "ft_in", "ft" },
    t = { "ton", "lb" },
    ton = { "t" },
    ton_us = { "t" },
    long_ton = { "t", "ton_us" },
    C = { "F" },
    F = { "C" },
    K = { "C", "F" },
    ["m/s"] = { "mph", "km/h" },
    ["km/h"] = { "mph" },
    mph = { "km/h" },
    kn = { "mph", "km/h" },
    ["ft/s"] = { "m/s", "mph" },
    ["ft/min"] = { "m/s", "mph" },
    cL = { "mL", "fl_oz" },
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
    uk_pt = { { "mL", max = 1 }, { "L", min = 1 } },
    uk_gal = { "L", "gal" },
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
    kPa = { { "mmHg", max = 50 }, "psi" }, -- a blood gas in mmHg, a tyre in psi
    hPa = { "inHg", "psi" },
    bar = { "psi" },
    atm = { "kPa", "psi" },
    psi = { "kPa", "bar" },
    mmHg = { "kPa" },
    inHg = { "hPa" },
    cmH2O = { "mmHg", "kPa" },
    mmH2O = { "cmH2O", "mmHg" },
    torr = { "kPa" },
    kcal = { "kJ" },
    kJ = { "kcal" },
    BTU = { "kJ" },
    kW = { "hp" },
    hp = { "kW" },
}

-- For the Calculator: units a book's text is never read for, and what each is first shown in.
local FIRST_SHOWN = { mg = "g", J = "kJ", cal = "J", Wh = "kJ", kWh = "kJ", W = "kW", uk_pt = "L", uk_gal = "L", hPa = "kPa", kPa = "psi" }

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
    if m.change and u.cat == "temperature" then
        -- A difference between two temperatures has no zero point: 2 C warmer is 3.6 F warmer, not 35.6 F.
        local function celsius(x) return u.id == "F" and x * 5 / 9 or x end
        local parts = { "change of " .. m.echo }
        for _i, id in ipairs(u.id == "C" and { "F" } or (u.id == "F" and { "C" } or { "C", "F" })) do
            local scale = id == "F" and 9 / 5 or 1
            local text = Units.fmt(celsius(m.lo) * scale)
            if m.hi then text = text .. " to " .. Units.fmt(celsius(m.hi) * scale) end
            parts[#parts + 1] = text .. " " .. U[id].label
        end
        return table.concat(parts, " = ")
    end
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

local JOIN = { x = " \195\151 ", ["/"] = "/", [","] = ", " }

--- One line for numbers that share a unit (Units.find gives them the same `list`): "120/80 mmHg = 16/10.7 kPa",
-- "8 x 10 in = 20.3 x 25.4 cm" (with the multiplication sign), "9, 12, 15 cm = 3.54, 4.72, 5.91 in". All of
-- them in the first unit that fits the largest. Nil where there is no such unit.
function Units.describeList(members)
    local u = members[1].unit
    local list = TARGETS[u.id]
    if not list and u.cat == "speed" then list = u.metric and { "mph" } or { "km/h" } end
    if not list then return nil end
    local size = 0
    for _i, m in ipairs(members) do size = math.max(size, math.abs(toBase(u, m.lo))) end
    local target
    for _i, spec in ipairs(list) do
        local id, min, max = spec, nil, nil
        if type(spec) == "table" then id, min, max = spec[1], spec.min, spec.max end
        if id ~= "ft_in" and U[id] and (not min or size >= min) and (not max or size < max) then
            target = U[id]
            break
        end
    end
    if not target then return nil end
    local f = u.cat == "temperature" and fmtTemp or Units.fmt
    local ins, outs = {}, {}
    for i, m in ipairs(members) do
        ins[i] = fmtIn(m.lo)
        outs[i] = f(fromBase(target, toBase(u, m.lo)))
    end
    local sep = JOIN[members[1].list.sep] or ", "
    if sep == ", " and #members == 2 then sep = " and " end -- "the 5 and 10 km races"
    return table.concat(ins, sep) .. " " .. labelOf(u, ins[#ins], true) .. " = "
        .. table.concat(outs, sep) .. " " .. labelOf(target, outs[#outs])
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
local MIDDLE_DOT = "\194\183"
local TIMES = "\195\151"
local OPEN_QUOTE, CLOSE_QUOTE = "\226\128\156", "\226\128\157"
local SUPERSCRIPT = { ["\226\129\176"] = 0, ["\194\185"] = 1, ["\194\178"] = 2, ["\194\179"] = 3, ["\226\129\180"] = 4,
    ["\226\129\181"] = 5, ["\226\129\182"] = 6, ["\226\129\183"] = 7, ["\226\129\184"] = 8, ["\226\129\185"] = 9 }
local SUBSCRIPT = {}
for i = 0, 9 do SUBSCRIPT["\226\130" .. string.char(128 + i)] = i end
local SUPER_MINUS, SUPER_PLUS = "\226\129\187", "\226\129\186"

-- What a book's typography adds that changes nothing: these go ...
local REMOVED = { ["\194\173"] = true, ["\226\128\139"] = true, ["\226\128\140"] = true, ["\226\128\141"] = true,
    ["\226\129\160"] = true, ["\239\187\191"] = true } -- soft hyphen, zero-width space and joiners, word joiner, BOM
-- ... and these are written the plain way: the fraction and division slashes, the one-character Celsius,
-- Fahrenheit and kelvin signs, the script l of litres, the dot operator.
local REWRITTEN = { ["\226\129\132"] = "/", ["\226\136\149"] = "/", ["\226\132\131"] = "\194\176C", ["\226\132\137"] = "\194\176F",
    ["\226\132\170"] = "\194\176K", ["\226\132\147"] = "L", ["\226\139\133"] = MIDDLE_DOT,
    ["\227\141\177"] = "hPa" }

local WIDE_SPACE = { ["\194\160"] = true, ["\226\128\137"] = true, ["\226\128\175"] = true, ["\226\128\138"] = true,
    ["\226\128\130"] = true, ["\226\128\131"] = true } -- no-break, thin, narrow no-break, hair, en and em spaces

--- The text as the reader of measurements wants it, and for every character of `text` (by the byte it begins
-- at, and for the position after the last one) where it is in the result.
local function clean(text)
    local out, map, n = {}, {}, 0
    local p, len = 1, #text
    while p <= len do
        local ch = text:match("^[%z\1-\127\194-\244][\128-\191]*", p) or text:sub(p, p)
        map[p] = n + 1
        local put = ch
        if (ch == "'" or ch == "\226\128\153") and text:sub(p - 1, p - 1):match("%d") and text:match("^%d%d%d%f[%D]", p + #ch) then
            put = "" -- the Swiss thousands mark: 1'200 m (inches after feet are never three digits)
        elseif REMOVED[ch] then
            put = ""
        elseif REWRITTEN[ch] then
            put = REWRITTEN[ch]
        elseif ch == MIDDLE_DOT and text:sub(p - 1, p - 1):match("%d") and text:sub(p + 2, p + 2):match("%d") then
            put = "." -- the raised decimal point of older British print: 37·5
        elseif WIDE_SPACE[ch] and not (text:sub(p - 1, p - 1):match("%d") and text:sub(p + #ch, p + #ch):match("%d")) then
            put = " " -- between two digits it stays: there it groups thousands, which a plain space does not
        end
        if put ~= "" then
            out[#out + 1] = put
            n = n + #put
        end
        p = p + #ch
    end
    map[len + 1] = n + 1
    return table.concat(out), map
end

--- `text` without the spaces around it (the no-break and thin ones too).
function Units.trim(text)
    local changed = true
    while changed do
        changed = false
        local t = text:match("^%s*(.-)%s*$")
        for _i, sp in ipairs({ "\194\160", "\226\128\137", "\226\128\175" }) do
            if t:sub(1, #sp) == sp then t = t:sub(#sp + 1) end
            if t:sub(-#sp) == sp then t = t:sub(1, -#sp - 1) end
        end
        if t ~= text then text, changed = t, true end
    end
    return text
end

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
    if b == 0xC3 then -- Latin letters, but for the multiplication and the division sign
        local c = s:byte(p + 1)
        return c ~= 0x97 and c ~= 0xB7
    end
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

local function set(list)
    local t = {}
    for w in list:gmatch("%S+") do t[w] = true end
    return t
end

-- The words before position p, nearest first, in lower case (up to `n`, from the 80 bytes before p).
local function wordsBefore(s, p, n)
    local all = {}
    for w in s:sub(math.max(1, p - 80), p - 1):gmatch("%a+") do all[#all + 1] = w:lower() end
    local out = {}
    for i = #all, math.max(1, #all - n + 1), -1 do out[#out + 1] = all[i] end
    return out
end

-- The words after position p in lower case (up to `n`), through spaces, commas and hyphens only.
local function wordsAfter(s, p, n)
    local out = {}
    local q = p
    while #out < n do
        local nxt = s:match("^[%s,%-]*()", q)
        local w, j = wordAt(s, nxt)
        if not w then break end
        out[#out + 1] = w
        q = j
    end
    return out
end

local function anyIn(words, list)
    for _i, w in ipairs(words) do
        if list[w] then return true end
    end
    return false
end

-- A whole number written in superscript digits at p, with its sign: value, position after. Nil when there is none.
local function superscriptInt(s, p)
    local sign = 1
    if s:sub(p, p + 2) == SUPER_MINUS then sign, p = -1, p + 3 elseif s:sub(p, p + 2) == SUPER_PLUS then p = p + 3 end
    local v, any = 0, false
    while true do
        local d = SUPERSCRIPT[s:sub(p, p + 1)]
        local len = 2
        if not d then d, len = SUPERSCRIPT[s:sub(p, p + 2)], 3 end
        if not d then break end
        v, any, p = v * 10 + d, true, p + len
    end
    if not any then return nil end
    return sign * v, p
end

local function subscriptInt(s, p)
    local v, any = 0, false
    while true do
        local d = SUBSCRIPT[s:sub(p, p + 2)]
        if not d then break end
        v, any, p = v * 10 + d, true, p + 3
    end
    if not any then return nil end
    return v, p
end

-- ---------------------------------------------------------------------------
-- Reading text: numbers
-- ---------------------------------------------------------------------------

local ONES = { zero = 0, one = 1, two = 2, three = 3, four = 4, five = 5, six = 6, seven = 7, eight = 8, nine = 9, ten = 10,
    eleven = 11, twelve = 12, thirteen = 13, fourteen = 14, fifteen = 15, sixteen = 16, seventeen = 17, eighteen = 18,
    nineteen = 19, nought = 0, naught = 0 }
local TENS = { twenty = 20, thirty = 30, forty = 40, fifty = 50, sixty = 60, seventy = 70, eighty = 80, ninety = 90 }
local BIG = { thousand = 1e3, million = 1e6, billion = 1e9 }
local PART = { half = 1 / 2, halves = 1 / 2, quarter = 1 / 4, quarters = 1 / 4, third = 1 / 3, thirds = 1 / 3,
    fourth = 1 / 4, fourths = 1 / 4, fifth = 1 / 5, fifths = 1 / 5, sixth = 1 / 6, sixths = 1 / 6, eighth = 1 / 8, eighths = 1 / 8,
    tenth = 1 / 10, tenths = 1 / 10, sixteenth = 1 / 16, sixteenths = 1 / 16, hundredth = 0.01, hundredths = 0.01,
    thousandth = 0.001, thousandths = 0.001, millionth = 1e-6, millionths = 1e-6 }
local GROUP_SPACES = { "\194\160", "\226\128\137", "\226\128\175" } -- what typesetters put between groups of three digits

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

-- " and a half", "-and-a-quarter" after a number or a unit: the part and the position after it, or nil.
local function andAPart(s, p)
    local q = skipJoin(s, p)
    local w, j = wordAt(s, q or p)
    if not (q and w == "and") then return nil end
    q = skipJoin(s, j)
    w, j = wordAt(s, q or j)
    if q and w and ONES[w] and ONES[w] >= 2 and ONES[w] <= 9 then -- "and three quarters", "and two thirds"
        local q2 = skipJoin(s, j)
        local w2, j2 = wordAt(s, q2 or j)
        if q2 and w2 and PART[w2] and w2:sub(-1) == "s" and ONES[w] * PART[w2] < 1 and not letterAt(s, j2) then
            return ONES[w] * PART[w2], j2
        end
        return nil
    end
    if not (q and (w == "a" or w == "an" or w == "one")) then return nil end
    q = skipJoin(s, j)
    w, j = wordAt(s, q or j)
    if q and (w == "half" or w == "quarter" or w == "third") and not letterAt(s, j) then return PART[w], j end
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

    if w == "point" then -- "point six centimetres"
        local digits, at = "", j
        while true do
            local q2 = skipSpaces(s, at)
            local d, dj = wordAt(s, q2)
            if d == "oh" then d = "zero" end
            if not (q2 > at and d and ONES[d] and ONES[d] < 10) then break end
            digits, at = digits .. ONES[d], dj
        end
        if digits == "" then return nil end
        return done(tonumber("0." .. digits), at)
    end

    if w == "half" then -- "half a mile", "half an inch", "half mile"
        local q = skipSpaces(s, j)
        local w2, j2 = wordAt(s, q)
        if q > j and (w2 == "a" or w2 == "an") then return done(1 / 2, j2) end
        return done(1 / 2, j)
    end

    local total, current, state = 0, 0, nil
    local pos, after, counted = p, nil, nil
    if w == "a" or w == "an" then
        local q = skipSpaces(s, j)
        if q == j then return nil end
        local w2, j2 = wordAt(s, q)
        if w2 and PART[w2] and w2:sub(-1) ~= "s" then -- "a half mile", "a quarter of a mile", "a tenth of an inch"
            return done(PART[w2], skipOfA(s, j2))
        elseif w2 == "single" then -- "a single inch of rain": one, said with weight
            return done(1, j2)
        elseif w2 == "couple" then -- "a couple of miles": two, as near as it is ever said
            local q3 = skipSpaces(s, j2)
            local w3, j3 = wordAt(s, q3)
            if q3 > j2 and w3 == "of" then return done(2, j3) end
            return done(2, j2)
        elseif w2 == "hundred" or w2 == "dozen" or w2 == "score" or BIG[w2 or ""] then -- "a hundred", "a dozen"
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
        elseif word == "dozen" or word == "score" then -- "two dozen", "three score"
            if current == 0 then break end
            current, state = current * (word == "dozen" and 12 or 20), "hundred"
            counted = nxt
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
    if counted == after then -- "a score of yards", "two dozen of"
        local q = skipSpaces(s, after)
        local w2, j2 = wordAt(s, q)
        if q > after and w2 == "of" then after = j2 end
    end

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

-- A fraction at q: a fraction sign, "5/8", or raised over lowered digits. Value, position after; or nil.
local function fractionAt(s, q)
    for len = 2, 3 do
        local f = FRACTION[s:sub(q, q + len - 1)]
        if f then return f, q + len end
    end
    local a, b = s:match("^(%d+)/(%d+)", q)
    if a and tonumber(b) > 0 and tonumber(b) <= 64 and tonumber(a) < tonumber(b) and s:sub(q + #a + 1 + #b, q + #a + 1 + #b) ~= "/" then
        return tonumber(a) / tonumber(b), q + #a + 1 + #b, tonumber(b) -- (a third number after another slash is a date)
    end
    local up, after_up = superscriptInt(s, q)
    if up and up >= 0 and s:sub(after_up, after_up) == "/" then
        local down, after_down = subscriptInt(s, after_up + 1)
        if down and down > 0 and up < down then return up / down, after_down end
    end
    return nil
end

-- A number in digits at p (a sign before it is looked for by the caller). Returns { v, e, digits = true } or nil.
local function digitNumberAt(s, p)
    local j = p
    local int = s:match("^%d+", j)
    local grouped = false
    if int then
        j = j + #int
        if #int <= 3 then
            while s:match("^,%d%d%d", j) and not s:match("^,%d%d%d%d", j) do -- 12,345
                int = int .. s:sub(j + 1, j + 3)
                j = j + 4
                grouped = true
            end
            for _i, sp in ipairs(GROUP_SPACES) do -- 12 345 with a no-break or thin space
                while not grouped or grouped == sp do
                    if not (s:sub(j, j + #sp - 1) == sp and s:match("^%d%d%d", j + #sp) and not s:match("^%d%d%d%d", j + #sp)) then break end
                    int = int .. s:sub(j + #sp, j + #sp + 2)
                    j = j + #sp + 3
                    grouped = sp
                end
            end
            if not grouped then -- 3.450,5 as the Continent writes it: only with its decimal comma
                local k, groups = j, ""
                while s:match("^%.%d%d%d", k) and not s:match("^%.%d%d%d%d", k) do
                    groups = groups .. s:sub(k + 1, k + 3)
                    k = k + 4
                end
                if groups ~= "" and s:match("^,%d", k) then int, j, grouped = int .. groups, k, "continental" end
            end
        end
    end
    local frac
    if grouped == "continental" then
        frac = s:match("^,(%d+)", j)
        j = j + 1 + #frac
    else
        frac = s:match("^%.(%d+)", j)
        if frac then
            j = j + 1 + #frac
        elseif int and grouped ~= true then
            frac = s:match("^,(%d%d?)%f[%D]", j) -- a decimal comma: "8,5 km", and after groups set off by spaces
            if frac then j = j + 1 + #frac end
        end
    end
    local v
    if int or frac then v = tonumber((int or "0") .. "." .. (frac or "0")) end

    local den -- the number under the slash of a fraction, where there is one
    if not v then
        local f, after, under = fractionAt(s, p)
        if not f then return nil end
        return { v = f, e = after - 1, digits = true, den = under }
    end
    if not frac then
        local below = s:match("^/(%d+)", j)
        local a, b = s:match("^%-(%d+)/(%d+)", j)
        if below and int and not grouped and tonumber(below) > 0 and tonumber(below) <= 64 and tonumber(int) < tonumber(below)
            and s:sub(j + 1 + #below, j + 1 + #below) ~= "/" then
            v, j, den = tonumber(int) / tonumber(below), j + 1 + #below, tonumber(below) -- "1/2"
        elseif a and tonumber(b) > 0 and tonumber(b) <= 64 and tonumber(a) < tonumber(b) and s:sub(j + 2 + #a + #b, j + 2 + #a + #b) ~= "/" then
            v, j, den = v + tonumber(a) / tonumber(b), j + 2 + #a + #b, tonumber(b) -- "1-1/4"
        else
            local f, after, under = fractionAt(s, skipSpaces(s, j)) -- "3 1/2", "1" and a fraction sign
            if f then v, j, den = v + f, after, under end
        end
    end

    -- Powers of ten: "1.25e+3", "2.0 x 10^-3" with a raised or a careted exponent.
    local e = s:match("^[eE]([%+%-]?%d+)", j)
    if e and not wordByteAt(s, j + 1 + #e) then
        v, j = v * 10 ^ tonumber(e), j + 1 + #e
    else
        local q = skipSpaces(s, j)
        local tl = (s:sub(q, q + 1) == TIMES and 2) or ((s:sub(q, q) == "x" or s:sub(q, q) == "*") and 1) or nil
        local q2 = tl and skipSpaces(s, q + tl)
        if q2 and s:sub(q2, q2 + 1) == "10" then
            local exp, after = superscriptInt(s, q2 + 2)
            if not exp and s:sub(q2 + 2, q2 + 2) == "^" then
                local sign, digits = s:match("^([%+%-]?)(%d+)", q2 + 3)
                local at = q2 + 3
                if not digits and s:sub(at, at + 2) == Units.MINUS then
                    sign, digits, at = "-", s:match("^%d+", at + 3), at + 3 - 1
                end
                if digits then exp, after = tonumber(digits) * (sign == "-" and -1 or 1), at + #sign + #digits end
            end
            if exp then v, j = v * 10 ^ exp, after end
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
    return { v = v, e = j - 1, digits = true, den = den }
end

local CURRENCY = { ["$"] = true, ["\194\163"] = true, ["\226\130\172"] = true, ["\194\165"] = true }
-- A number after one of these may name something: "page 12 in", "seat 23F", "Figure 2F", "grade 2C". It is then not
-- read with a unit of one letter, with "in" or with "pt" ("volume 5 cm3" and "size 12 mm" still are measurements).
local LABELS = set("page pages p pp chapter ch appendix section sec vol volume part pt figure fig room seat apartment apt "
    .. "suite gate flight no number grade class level size stage type phase item verse scene episode season platform "
    .. "channel route highway interstate model version rule article clause exit ward district zone equation eq example exhibit "
    .. "question lesson module issue rads birads tirads lirads pirads category score ph day week month year flat flats seats "
    .. "rooms gates apartments figures panel panels")

-- A number that can begin at p, with its sign. Returns { v, s, e, digits | words, article, joined } or nil.
-- `strict` (the scan) also asks that the number is not the tail of a word, of another number, of a ratio or of
-- a price, and notes when it follows a dash (joined) or a word such as "page" or "seat" (labelled).
local function numberAt(s, p, strict)
    local b = s:byte(p)
    if not b then return nil end
    local start, neg = p, false
    local sign = (s:sub(p, p) == "-" and 1) or (s:sub(p, p + 2) == Units.MINUS and 3) or (s:sub(p, p) == "+" and 1) or nil
    if sign then
        if not s:match("^%.?%d", p + sign) then return nil end
        neg = s:sub(p, p) ~= "+"
        p = p + sign
        b = s:byte(p)
    end
    local digit_start = (b >= 48 and b <= 57) or (b == 46 and s:match("^%.%d", p)) or FRACTION[s:sub(p, p + 1)] or FRACTION[s:sub(p, p + 2)]
        or superscriptInt(s, p)
    if digit_start then
        local joined, labelled
        if strict and start > 1 then
            local q = prevChar(s, start)
            local before = s:sub(q, start - 1)
            if wordByteAt(s, q) or CURRENCY[before] or before == "/" then return nil end
            if (before == "." or before == ",") and q > 1 and s:sub(q - 1, q - 1):match("[%d%.]") then return nil end -- "2..7" too
            for _i, sp in ipairs(GROUP_SPACES) do -- the low digits of "1 250" are not a number of their own
                if before == sp and s:sub(q - 1, q - 1):match("%d") and s:match("^%d%d%d%f[%D]", start) then return nil end
            end
            if not sign and dashAt(s, q) == #before then
                -- "-5" after a space or at the start is minus five; "covid-19", "747-8" and "112-108" are not
                local q2 = q > 1 and prevChar(s, q) or nil
                if q2 and (wordByteAt(s, q2) or s:sub(q2, q - 1) == ")") then
                    joined = true -- the number is the second part of a name, a score or a range
                elseif before == "-" or before == Units.MINUS then
                    neg = true
                    start = q
                end
            end
            if not sign and not joined and not neg and (before == " " or before == "\194\160" or before == "\226\128\175") then
                local m0 = q - 3
                if m0 >= 1 and s:sub(m0, m0 + 2) == Units.MINUS then
                    local lead = Units.trim(s:sub(1, m0 - 1))
                    if not lead:match("[%d%)]$") then neg, start = true, m0 end -- not "10 − 8": that is a sum
                end
            end
            local label = s:sub(math.max(1, start - 16), start - 1):match("(%a+)%.?,? $")
            if label and (LABELS[label:lower()] or label == "Table") then labelled = true end
        end
        local n = digitNumberAt(s, p)
        if not n then return nil end
        n.s, n.joined, n.labelled = start, joined, labelled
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
names("ft", "foot", "feet", "footer", "footers")
names("yd", "yard", "yards")
names("mi", "mile", "miles")
names("nmi", "nautical mile", "nautical miles")
names("furlong", "furlong", "furlongs")
names("fathom", "fathom", "fathoms")
names("g", "gram", "grams", "gramme", "grammes")
names("kg", "kilogram", "kilograms", "kilogramme", "kilogrammes", "kilo", "kilos")
names("t", "tonne", "tonnes", "metric ton", "metric tons")
names("oz", "ounce", "ounces")
names("lb", "pound", "pounds", "pounder", "pounders")
names("st", "stone")
names("ton", "ton", "tons")
names("ton_us", "short ton", "short tons", "us ton", "us tons")
names("long_ton", "long ton", "long tons", "imperial ton", "imperial tons")
names("kn", "knot", "knots")
names("mL", "milliliter", "milliliters", "millilitre", "millilitres")
names("L", "liter", "liters", "litre", "litres")
names("cL", "centiliter", "centiliters", "centilitre", "centilitres")
names("tsp", "teaspoon", "teaspoons", "teaspoonful", "teaspoonfuls", "teaspoonsful")
names("tbsp", "tablespoon", "tablespoons", "tablespoonful", "tablespoonfuls", "tablespoonsful")
names("fl_oz", "fluid ounce", "fluid ounces")
names("cup", "cup", "cups", "cupful", "cupfuls")
names("pt", "pint", "pints", "us pint", "us pints")
names("uk_pt", "imperial pint", "imperial pints", "uk pint", "uk pints", "british pint", "british pints")
names("qt", "quart", "quarts")
names("gal", "gallon", "gallons", "us gallon", "us gallons")
names("uk_gal", "imperial gallon", "imperial gallons", "uk gallon", "uk gallons", "british gallon", "british gallons")
names("ha", "hectare", "hectares")
names("acre", "acre", "acres")
names("kPa", "kilopascal", "kilopascals")
names("atm", "atmosphere", "atmospheres")
names("psi", "pounds per square inch", "pound per square inch")
names("mmHg", "millimeters of mercury", "millimetres of mercury")
names("hPa", "hectopascal", "hectopascals", "millibar", "millibars")
names("inHg", "inches of mercury", "inch of mercury", "inches hg")
names("cmH2O", "centimeters of water", "centimetres of water")
names("mmH2O", "millimeters of water", "millimetres of water")
names("torr", "torr")
names("kcal", "calorie", "calories", "kilocalorie", "kilocalories")
names("kJ", "kilojoule", "kilojoules")
names("BTU", "british thermal unit", "british thermal units")
names("kW", "kilowatt", "kilowatts")
names("hp", "horsepower", "brake horsepower")
names("mph", "miles per hour", "miles an hour", "mile per hour", "mile an hour")
names("km/h", "kilometers per hour", "kilometres per hour", "kilometers an hour", "kilometres an hour", "kilometer per hour",
    "kilometre per hour", "kilometer an hour", "kilometre an hour")

-- Symbols: read after digits only. One letter is matched as written; longer ones in any case, unless marked
-- "=" (as written: "5 atm" is a pressure, "5 ATM" is not).
-- "!" = must touch the number or follow a hyphen ("5in"); "in" may also stand apart where no word follows it or
-- the number has a fraction ("0.25 in", "12 in.", never "5 in the morning").
-- "~" = must stand apart from the number ("9 st", "310 K": never "1st", "4K").
local SYMBOLS = {}
local function symbols(id, ...)
    for _i, text in ipairs({ ... }) do
        local tight, exact, apart = false, false, false
        while true do
            local c = text:sub(1, 1)
            if c == "!" then tight = true elseif c == "=" then exact = true elseif c == "~" then apart = true else break end
            text = text:sub(2)
        end
        local fold = #text > 1 and not exact
        SYMBOLS[#SYMBOLS + 1] = { text = fold and text:lower() or text, id = id, fold = fold, tight = tight, apart = apart }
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
symbols("nmi", "nmi", "=NM", "n. mi", "n.mi", "n mi")
symbols("g", "g", "gm", "gms")
symbols("kg", "kg", "kgs")
symbols("t", "t")
symbols("oz", "oz", "ozs")
symbols("lb", "lb", "lbs")
symbols("st", "~=st")
symbols("K", "~K")
symbols("mph", "mph", "m.p.h", "m. p. h")
symbols("km/h", "kph", "kmh", "kmph", "k.p.h")
symbols("kn", "=kt", "=kts", "=kn", "=KT", "=KTS")
symbols("ft/min", "fpm")
symbols("mL", "ml", "mls")
symbols("cL", "=cl", "=cL")
symbols("L", "L", "l")
symbols("tsp", "tsp", "tsps")
symbols("tbsp", "tbsp", "tbsps", "tbs")
symbols("fl_oz", "fl oz", "fl. oz", "fl.oz", "floz", "fl-oz")
symbols("pt", "=pt", "=pts")
symbols("qt", "qt", "qts")
symbols("gal", "gal", "gals")
symbols("cm3", "cc", "c.c")
symbols("ha", "=ha")
symbols("ft2", "sqft", "sq.ft")
symbols("kPa", "kpa")
symbols("hPa", "hpa", "mbar")
symbols("bar", "=bar")
symbols("atm", "=atm")
symbols("psi", "psi", "p.s.i", "lb/in\194\178", "lb/in2", "lbs/in\194\178", "lbs/in2", "lbf/in\194\178", "lbf/in2", "lb/sq in", "lb/sq. in")
symbols("mmHg", "mmhg", "mm hg", "mm of mercury", "mm mercury")
symbols("inHg", "inhg", "in. hg", "in hg", "in.hg", "in of mercury", "in. of mercury")
symbols("cmH2O", "cmh2o", "cm h2o", "cmh\226\130\130o", "cm h\226\130\130o", "cm of water", "cm water")
symbols("mmH2O", "mmh2o", "mm h2o", "mmh\226\130\130o", "mm h\226\130\130o", "mm of water", "mm water")
symbols("kcal", "kcal", "cal")
symbols("kJ", "kj")
symbols("BTU", "btu", "b.t.u")
symbols("kW", "kw")
symbols("hp", "hp", "h.p", "bhp", "b.h.p")
table.sort(SYMBOLS, function(a, b)
    if #a.text ~= #b.text then return #a.text > #b.text end
    return a.text < b.text
end)

local NOT_AFTER_A = { st = true, kn = true } -- "a stone wall", "a knot in the rope"
local TONS = { ton = true, t = true, long_ton = true, ton_us = true }
local TON_OF = set("coal coke steel iron ore grain wheat corn rice sugar salt flour hay straw sand gravel cement concrete timber "
    .. "wood copper lead tin zinc gold silver rock stone earth soil dirt clay ice snow water fuel oil cargo freight ballast "
    .. "explosives tnt dynamite ammunition supplies food fish meat potatoes rubble scrap metal aluminium aluminum uranium "
    .. "carbon waste garbage rubbish manure fertilizer fertiliser cotton wool paper ash asphalt bitumen cocaine ivory")
local AREA_OF = { cm = "cm2", m = "m2", km = "km2", ["in"] = "in2", ft = "ft2", yd = "yd2", mi = "mi2" }
local VOLUME_OF = { cm = "cm3", m = "m3", ["in"] = "in3", ft = "ft3", yd = "yd3" }
local METRIC_LENGTH = { mm = true, cm = true, m = true, km = true }
local TIME = { s = 1, sec = 1, secs = 1, second = 1, seconds = 1, min = 60, mins = 60, minute = 60, minutes = 60,
    h = 3600, hr = 3600, hrs = 3600, hour = 3600, hours = 3600 }
local TIME_LABEL = { [1] = "s", [60] = "min", [3600] = "h" }
-- "2 level teaspoons", "1 scant cup": said of a spoon or a cup, between the number and the measure.
local SPOON_WORDS = set("level heaping heaped rounded scant generous full packed")
local SPOONS = { tsp = true, tbsp = true, cup = true }

-- Words that say the unit before them is not one. Each list is short on purpose: the common cases, not a dictionary.
local FONT_WORDS = set("font fonts type text size sized bold italic regular times helvetica arial garamond courier lead leading typeface print")
local MILLIONS_OF = set("people readers viewers users subscribers followers customers copies votes voters passengers visitors fans "
    .. "members workers jobs shares barrels views downloads households homes vehicles cars tonnes tons euros dollars pounds years "
    .. "listeners players students patients children adults americans britons residents refugees citizens")
local LIQUIDS = set("milk cream water stock broth beer ale lager stout bitter cider wine juice oil vinegar blood paint yogurt "
    .. "yoghurt buttermilk heavy double single whipping whole skim skimmed sour ice berries strawberries blueberries")
local ORDINAL_AFTER = set("century centuries day time place floor street edition birthday anniversary year grade round quarter half "
    .. "inning minute amendment of")
local STONE_THINGS = set("wall walls pillar pillars step steps house houses cottage cottages bridge bridges floor floors slab slabs "
    .. "block blocks column columns arch arches statue statues bench benches building buildings tower towers church churches "
    .. "barn barns fence fences path paths stair stairs gate gates post posts marker markers tablet tablets circle circles lions")
local MUSIC_AFTER = set("blues chorus intro solo phrase riff melody rest progression verse bridge section pattern loop vamp break")
local POWER_OF_TWO = { [2] = true, [4] = true, [8] = true, [16] = true, [32] = true, [64] = true }
local COMPOUND_AFTER = set("ft lb lbs lbf in m h hr")
local NUCLEIC = set("utr end ends terminus termini untranslated cap splice flanking overhang phosphate hydroxyl exonuclease "
    .. "primer strand region")
local HAVE = set("had have has")
local COUNTED_BEFORE = set("all both his her its their my your our hind front bare")
local TIMED = set("time times lap laps split splits pace clocked timed record finished")
local ARC_BEFORE = set("seeing parallax arc angular arcsec")
local ARC_AFTER = set("fwhm arcsec arcseconds")
local ELECTRIC = set("charge charges capacitance capacitor")
-- Near a number and a bare F or C, what makes it a temperature.
local TEMPERATURE_CUES = set("temperature temperatures temp temps degrees degree heat heated heating hot hotter warm warmer warmth "
    .. "cool cooler cold colder chilly freezing frozen freeze boiling boil boils melt melts melting weather forecast high highs "
    .. "low lows fever febrile afebrile oven bake baked baking preheat preheated roast thermostat thermometer outside inside "
    .. "outdoors indoors today tonight overnight morning afternoon evening night noon summer winter spring autumn sun sunny "
    .. "sunshine shade humid humidity heatwave climate mercury reached reach hit hits topped dipped plunged soared climbed "
    .. "hovered hovering averaged average ambient body core water air surface sea soil it celsius fahrenheit warming cooling "
    .. "thaw frost snow ice nearly almost about around roughly approximately over above below under barely stored incubated "
    .. "kept refrigerated cooled chilled")
local PATIENT_BEFORE = set("patient pt yo aged")
-- "5 kg per person", "1,680 kJ per serving": what the quantity is shared out over, not part of its unit
local PER_NOUNS = set("serving servings person head capita axle bottle can pack packet tablet slice portion piece side bag box child "
    .. "adult patient passenger player team game lap trip leg wheel tyre tire cylinder engine dose item man vehicle car household "
    .. "plant tree animal guest loaf batch glass mug bowl plate jar tin bucket")
-- symbols that may follow a number in words ("thirty-five mph"); the rest need digits
local WORD_SYMBOLS = set("km kms kg kgs cm mm ml oz lb lbs ft yd yds mph kph kmh psi kcal m.p.h k.p.h")
-- "11.8 U.S. gallons", "9 imp. gal.", "1 UK pt", "4 pints (British)"
local COUNTRY_BEFORE = { { "U.K.", "uk" }, { "UK", "uk" }, { "U.S.", "us" }, { "US", "us" }, { "imperial", "uk" }, { "Imperial", "uk" },
    { "imp.", "uk" }, { "Imp.", "uk" }, { "British", "uk" }, { "American", "us" } }
local COUNTRY_AFTER = { british = "uk", uk = "uk", ["u.k."] = "uk", imperial = "uk", imp = "uk", us = "us", ["u.s."] = "us", american = "us" }
local VARIANT = { uk = { pt = "uk_pt", gal = "uk_gal", ton = "long_ton" },
                  us = { pt = "pt", gal = "gal", ton = "ton_us", qt = "qt", fl_oz = "fl_oz", cup = "cup" } }
local THOUSANDS_OF = set("run race walk ride steps video resolution display screen tv monitor salary")
local FONT_BEFORE = set("set printed font type size typeset")
local G_FORCE_AFTER = set("acceleration force forces turn turns load loads loading maneuver maneuvers manoeuvre manoeuvres deceleration pull pullout centrifuge centrifugation")
local G_FORCE_BEFORE = set("pull pulled pulling pulls sustain sustained withstand withstood centrifuged spun")
local G_FORCE_IN = set("turn turns dive loop maneuver manoeuvre roll climb")
local KARAT_AFTER = set("gold yield warhead warheads bomb bombs nuclear device weapon weapons explosion blast tnt ring diamond white yellow rose")
local MONEY_AFTER = set("sterling note notes coin coins cash fine fee bill bills")
local MONEY_IN = set("cash change notes coins silver gold banknotes")
local MONEY_EACH = set("year week month day head annum night hour")
local MONEY_BEFORE = set("paid pay pays paying cost costs costing owe owes owed worth spent spend spends earn earns earned charge "
    .. "charged charges fined price priced salary wage wages rent fee lent lend borrowed borrow")
local KNOT_BEFORE = set("tie tied ties tying untie untied unties untying knotted figure")
local KNOT_AFTER = set("rope cord string lace shoelace hair thread yarn tie")
local CUP_BEFORE = set("washed wash washing rinsed dried drying broke broken smashed dropped bought buy stacked carried won win wins winning")
local CUP_AFTER = set("saucers saucer plates mugs glasses bowls")
local LETTER_NOT_SCALE = set("bra cup dating isotope isotopes labelled labeled sheath sheaths catheter catheters introducer dilator "
    .. "drain stent tube guide guiding pigtail capacitor capacitors street avenue road block wing ward terminal")
local ISOTOPE_NEAR = set("carbon radiocarbon fluorine isotope isotopes tracer")
local HEAT = set("heat weather temperatures temperature temps sun sunshine shade water conditions cold warmth air oven")
local PATIENT_AFTER = set("presents presenting presented admitted complains complaining")
local CLINICAL = set("fever cough pain dyspnea dyspnoea chest abdominal headache nausea vomiting history symptoms weakness syncope "
    .. "rash palpitations fatigue diabetes hypertension shortness sob chills diarrhea diarrhoea dizziness confusion weight swelling "
    .. "bleeding hx pmh copd chf htn dm ckd cad")
-- After a unit that is also an ordinary word, or after a bare "a": what makes it a measurement.
local CUE_AFTER = set("of long tall high wide deep thick away off from above below beneath under underneath over apart across ahead "
    .. "behind back down up further farther closer nearer shorter taller longer higher lower deeper wider thicker per by to or into "
    .. "beyond past short shy distant square cubic north south east west northeast northwest southeast southwest inland offshore out "
    .. "outside inside round around before after more less lighter heavier plus")
local DIMENSION = set("length height width depth diameter circumference thickness girth breadth radius")
local FIGURATIVE = set("prevention cure trouble fun work money sense truth courage luck difference people things stuff time love "
    .. "questions respect energy problems bricks flesh strength decency good hope doubt sympathy pain guilt laughs cash homework effort")
local CLOSERS = { ["."] = true, [","] = true, [";"] = true, [":"] = true, ["!"] = true, ["?"] = true, [")"] = true, ["]"] = true,
    ["("] = true, ['"'] = true, ["'"] = true, ["\n"] = true }
-- A temperature that is a change, not a reading: "rose by 2 C", "a rise of 2 C", "10 C warmer".
local CHANGE = set("rise rose risen rises rising increase increases increased increasing drop drops dropped dropping fall falls fell "
    .. "fallen falling decrease decreases decreased decreasing change changes changed changing warmed warming cooled cooling raise up down "
    .. "raised raising lowered lowering gain gained vary varies varied jump jumped climbed plunged dipped")
local CHANGE_NOUN = set("rise increase drop fall decrease change difference swing variation gain loss jump")
local FILLER = set("about around nearly roughly some almost another extra further approximately only just a")
local CHANGE_AFTER = set("warmer cooler colder hotter higher lower rise increase drop fall change difference swing apart")
local CHANGE_LABEL = set("deviation deviations anomaly anomalies offset drift bias error uncertainty tolerance")
local CHANGE_OF = set("warming cooling heating change difference")
local BASELINE = set("normal average usual baseline ambient expected preindustrial pre seasonal")
local GAP_NOUN = set("gap difference spread margin swing")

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
            -- "m2", "ft3", "cm^3": a power written as a plain digit
            local caret = s:sub(after, after) == "^" and 1 or 0
            local power = s:match("^[23]", after + caret)
            if power and not wordByteAt(s, after + caret + 1) and (power == "2" and AREA_OF or VOLUME_OF)[sym.id] then
                return (power == "2" and AREA_OF or VOLUME_OF)[sym.id], after + caret + 1, sym
            end
            -- "6ft2in", "8st7lb": feet, pounds and stone may run into the digits of their inches, ounces and pounds
            if not wordByteAt(s, after) or ((sym.id == "ft" or sym.id == "lb" or sym.id == "st") and s:match("^%d", after)) then
                return sym.id, after, sym
            end
        end
    end
    return nil
end

-- A temperature scale at p: a degree sign or "degrees" and the scale, the scale's name, and "F" or "C" alone
-- after digits. Returns id, position after, and true when it was a letter alone.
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
    local after = q2 + #raw
    local bare = not marked and #raw == 1
    if bare then
        -- A number and a letter are many things: a seat, an isotope, a size, a fighter, a patient.
        if num.joined or num.labelled or (num.s > 1 and s:sub(num.s - 1, num.s - 1) == "[") or s:sub(after, after) == "]" then return nil end
        if hyphenAt(s, after) and letterAt(s, after + hyphenAt(s, after)) then return nil end -- 18F-FDG, 14C-labelled
        local nxt = wordsAfter(s, after, 2)
        if LETTER_NOT_SCALE[nxt[1] or ""] then return nil end
        -- "in 12F by the window" is a seat or a flat; "in 84F heat" is the weather
        if wordsBefore(s, num.s, 1)[1] == "in" and s:sub(num.s - 1, num.s - 1) == " " and not HEAT[nxt[1] or ""] then return nil end
        local nxt4 = wordsAfter(s, after, 4)
        if raw == "F" and (PATIENT_AFTER[nxt[1] or ""] or (nxt[1] == "with" and anyIn(nxt4, CLINICAL))) then return nil end
        local lead = s:sub(math.max(1, num.s - 14), num.s - 1)
        if raw == "F" and (PATIENT_BEFORE[wordsBefore(s, num.s, 1)[1] or ""] or lead:match("[Cc]ase %d+:? $")) then return nil end
        if anyIn(wordsBefore(s, num.s, 3), ELECTRIC) then return nil end -- a charge of 3 C
        if anyIn(wordsBefore(s, num.s, 3), ISOTOPE_NEAR) then return nil end -- carbon-14 (14C)
        -- A number and a bare letter are a seat, a flat, a patient, a catheter, an isotope far more often than this
        -- list of them can say. So a temperature only where something says so: a word about heat or weather near
        -- it, a fraction or a minus, a degree sign or the other scale in the same text, or next to nothing else.
        local said = num.v ~= math.floor(num.v) or num.v < 0 or wordsBefore(s, num.s, 1)[1] == "at" -- "stored at 4C"
            or anyIn(wordsBefore(s, num.s, 6), TEMPERATURE_CUES) or anyIn(nxt4, TEMPERATURE_CUES)
            or anyIn(wordsBefore(s, num.s, 4), CHANGE) or CHANGE_AFTER[nxt[1] or ""] -- "rose by 2 C", "5 C warmer"
            or s:find("\194\176", 1, true) ~= nil or select(2, s:gsub("%d%s?[CF]%f[%W]", "")) >= 2
            or select(2, s:gsub("%a+", "")) <= 1
        if not said then return nil end
    end
    return id, after, bare
end

-- "per second", "/h", "an hour", and the reciprocal way of writing it ("km h-1" with its dot and raised minus
-- one) at p: seconds, position after. Nil when there is no such thing.
local function perTimeAt(s, p)
    -- the reciprocal form: an optional dot or space, the time, minus one
    do
        local q = p
        if s:sub(q, q + 1) == MIDDLE_DOT then q = q + 2 else q = skipSpaces(s, q) end
        local t = s:match("^%a+", q)
        if t and TIME[t] then
            local j = q + #t
            local exp, after = superscriptInt(s, j)
            if exp == -1 then return TIME[t], after end
            if s:match("^%-1%f[%D]", j) then return TIME[t], j + 2 end
            if s:sub(j, j + 2) == Units.MINUS and s:match("^1%f[%D]", j + 3) then return TIME[t], j + 4 end
            if s:sub(j, j + 2) == Units.MINUS and s:sub(j + 3, j + 4) == "\194\185" then return TIME[t], j + 5 end
        end
    end
    if s:sub(p, p + 1) == ". " and wordAt(s, p + 2) == "per" then p = p + 1 end -- "ft. per sec."
    local q = skipSpaces(s, p)
    if s:sub(p, p) == "." and s:sub(p + 1, p + 1) == "/" then q = p + 1 end -- "in./hr."
    local slash = s:sub(q, q) == "/"
    if slash then
        q = skipSpaces(s, q + 1)
    else
        local qj = skipJoin(s, p) -- a space, or the hyphen of "a 70-mile-an-hour gale"
        if not qj then return nil end
        local w, j = wordAt(s, qj)
        if not (w == "per" or w == "an" or w == "a" or w == "each") then return nil end
        local q2 = skipJoin(s, j)
        if not q2 then return nil end
        q = q2
        local t = wordAt(s, q)
        if (w == "a" or w == "an") and not (t == "second" or t == "minute" or t == "hour") then return nil end
    end
    local t, j = wordAt(s, q)
    if not (t and TIME[t]) or wordByteAt(s, j) then return nil end
    return TIME[t], j
end

-- True when the text at p makes what was read so far part of a unit this file does not know:
-- "/dL", "/100 km", " per minute", " squared", a dot and another unit.
local measureAfter -- (defined below; goesOn looks one measurement ahead)
local RECIPROCAL = { kg = true, g = true, mg = true, m = true, cm = true, mm = true, km = true, s = true, h = true, d = true,
    day = true, min = true, mol = true, l = true, L = true, ml = true, mL = true, dl = true, dL = true, K = true, W = true, yr = true, ha = true }
local function goesOn(s, p, cat)
    if perTimeAt(s, p) then return true end -- "80 mL h-1", "5 kg an hour": a rate
    do -- "1.5 g kg-1 day-1": divided by another unit, written as a power
        local q = p
        if s:sub(q, q + 1) == MIDDLE_DOT then q = q + 2 else q = skipSpaces(s, q) end
        local t = s:match("^%a+", q)
        if t and RECIPROCAL[t] then
            local j = q + #t
            local exp = superscriptInt(s, j)
            if (exp and exp < 0) or s:match("^%^?%-%d", j)
                or (s:sub(j, j + 2) == Units.MINUS and (s:match("^%d", j + 3) or s:sub(j + 3, j + 4) == "\194\185")) then
                return true
            end
        end
    end
    local q = skipSpaces(s, p)
    if s:sub(q, q) == "/" and s:match("^/%s*[%a%d]", q) then
        if cat then -- "840 kJ / 200 kcal": a second figure for the same thing, not "per"
            local n = numberAt(s, skipSpaces(s, q + 1), false)
            local second = n and measureAfter(s, n)
            if second and second.unit.cat == cat then return false end
        end
        return true
    end
    if s:sub(q, q + 1) == "\194\178" or s:sub(q, q + 1) == "\194\179" then return true end
    if s:sub(q, q + 1) == MIDDLE_DOT and letterAt(s, q + 2) then return true end
    if s:sub(p, p) == "^" then return true end
    local w, j = wordAt(s, q)
    if q > p and w == "per" then return not PER_NOUNS[wordAt(s, skipSpaces(s, j)) or ""] end
    if q > p and (w == "squared" or w == "cubed") then return true end
    return false
end

-- True when the unit `id` at p..after-1, written as a symbol (`sym`) or a name, is something else here.
local function somethingElse(s, p, after, id, sym, num, gap)
    local nxt = wordsAfter(s, after, 4)
    local first = nxt[1] or ""
    if sym and ((id == "ft" and s:sub(p, p + 1) == "FT") or (id == "mm" and s:sub(p, p + 1) == "mM")) then
        return true -- free throws; millimolar
    end
    if sym then
        local join = hyphenAt(s, after) or (s:sub(after, after + 1) == MIDDLE_DOT and 2) or nil
        local t = join and s:match("^%a+", after + join)
        if t and COMPOUND_AFTER[t:lower()] and not letterAt(s, after + join + #t) and not perTimeAt(s, after) then
            return true -- 160 lb-ft, ft-lbs (but "km·h-1" is a speed)
        end
        local a = s:sub(after, after) == "'" and 1 or (s:sub(after, after + 2) == "\226\128\153" and 3) or nil
        if a and s:sub(after + a, after + a) == "s" and not wordByteAt(s, after + a + 1) then return true end -- the 5 m's of marketing
    end
    if not sym and (id == "ft" or id == "yd" or id == "cup") then
        if HAVE[first] then return true end                                                   -- just 3 yards had pools
        if math.abs(num.v) <= 4 and COUNTED_BEFORE[wordsBefore(s, num.s, 1)[1] or ""] then return true end -- on all four feet
    end
    if id == "m" and sym then
        local lead = s:sub(1, num.s - 1)
        if lead:match("%d%s?hr?s?%s?$") or lead:match("%d%s?yr?s?%s?$") or s:match("^%s?%d+%s?s%f[%W]", after) then
            return true -- 2h 15m, 1m 48s, aged 3y 8m
        end
        if gap == "" and MILLIONS_OF[first] then return true end                                                     -- 10m readers
    elseif id == "g" and sym then
        if G_FORCE_AFTER[first] or anyIn(wordsBefore(s, num.s, 3), G_FORCE_BEFORE) then return true end
        if first == "in" and anyIn(nxt, G_FORCE_IN) then return true end
    elseif id == "kn" then
        if sym and KARAT_AFTER[first] then return true end                                    -- 18 kt gold, a 20 kt yield
        if anyIn(wordsBefore(s, num.s, 3), KNOT_BEFORE) or anyIn(nxt, KNOT_AFTER) then return true end
    elseif id == "K" and sym then
        if THOUSANDS_OF[first] or MILLIONS_OF[first] then return true end                     -- a 5 K run, 10 K followers
        if s:sub(after, after) == "+" or s:sub(after, after + 2) == SUPER_PLUS then return true end -- 2 K+ ions
    elseif id == "kW" then
        if s:match("^[%s%.]?h%f[%W]", after) or s:sub(after, after + 2) == MIDDLE_DOT .. "h" then return true end -- 60 kW h
    elseif id == "st" and not sym then
        if STONE_THINGS[first] then return true end                                           -- four stone pillars
    elseif id == "st" and sym then
        local ordinal = num.v % 10 == 1 and num.v % 100 ~= 11
        if ordinal and ORDINAL_AFTER[first] then return true end                              -- the 21 st century
    elseif id == "bar" then
        if gap == "-" and (first == "" or MUSIC_AFTER[first]) then return true end            -- a 12-bar blues
        if first == "of" and nxt[2] ~= "pressure" then return true end                        -- 1 bar of soap
    elseif id == "pt" and sym then
        if gap == "-" then return true end                                                    -- a 3-pt shot
        local q = after
        if s:sub(q, q) == "." then q = q + 1 end
        q = skipSpaces(s, q)
        if s:match("^%d", q) or s:match("^%u%f[%W]", q) or FONT_WORDS[first] then return true end -- pt. 2, pt. B, 12 pt type
        if anyIn(wordsBefore(s, num.s, 2), FONT_BEFORE) then return true end                  -- set in 12 pt
        -- Points far more often than pints (a score, a lead, a type size): a pint only where something says so.
        local word = wordsAfter(s, q, 1)[1] or ""
        if not (num.v ~= math.floor(num.v) or word == "of" or LIQUIDS[word]) then return true end
    elseif id == "lb" and not sym then
        local pence = nxt[2] == nil or nxt[2] == "pence" or nxt[2] == "p" or MONEY_IN[nxt[2]]
        if (TENS[first] and pence) -- "one pound fifty": never ounces
            or (first == "in" and (nxt[2] == "loose" or nxt[2] == "small") and MONEY_IN[nxt[3] or ""]) then
            return true
        end
        if MONEY_AFTER[first] or (first == "in" and MONEY_IN[nxt[2] or ""])
            or ((first == "a" or first == "per") and MONEY_EACH[nxt[2] or ""])
            or anyIn(wordsBefore(s, num.s, 3), MONEY_BEFORE) then
            return true
        end
    elseif id == "cup" then
        if s:sub(p, p):match("%u") and s:sub(p + 1, p + 1):match("%l") and num.s > 1 then return true end -- three Cups
        if anyIn(wordsBefore(s, num.s, 3), CUP_BEFORE) or anyIn(nxt, CUP_AFTER) then return true end
    elseif id == "yd" and not sym then
        if wordsBefore(s, num.s, 1)[1] == "whole" then return true end                        -- the whole nine yards
    elseif id == "in" and not sym then
        local before = wordsBefore(s, num.s, 1)[1]
        if num.article and (before == "give" or before == "gave" or before == "budge" or before == "budged") then return true end
    end
    return false
end

-- True when what follows the unit at p says it measures something: the phrase ends, or a word such as
-- "long", "away", "of" (not "of trouble"), "in diameter" follows.
local function cueAfter(s, p)
    local q = skipSpaces(s, p)
    if q > #s then return true end
    if CLOSERS[s:sub(q, q)] or s:sub(q, q + 2) == CLOSE_QUOTE or s:sub(q, q + 2) == "\226\128\153" then return true end
    if q > p and dashAt(s, q) then return true end
    local w, j = wordAt(s, q)
    if not w then return false end
    local w2 = wordAt(s, skipSpaces(s, j))
    if w == "in" then return DIMENSION[w2 or ""] == true end
    if w == "of" then return not FIGURATIVE[w2 or ""] end
    return CUE_AFTER[w] == true
end

-- The unit at p, for the number before it. `gap` is what stood between them: "" (touching), " " or "-".
-- Returns { unit, e = position after, kind, needs_cue, bare_letter } or nil.
local function unitAt(s, p, num, gap)
    local id, after, plain_length, sym

    local tid, tafter, bare = temperatureAt(s, p, num)
    if tid then return { unit = U[tid], e = tafter, bare_letter = bare } end

    -- "square meters", "sq ft", "cubic feet", "cu. yd", "900-square-foot"
    local w, j = wordAt(s, p)
    if w == "square" or w == "sq" or w == "cubic" or w == "cu" then
        local q = j
        if s:sub(q, q) == "." then q = q + 1 end
        local q2 = skipJoin(s, q) or q
        if q2 > j then
            local lid, lafter = nameAt(s, q2)
            if not lid and num.digits then lid, lafter = symbolAt(s, q2) end
            local map = (w == "square" or w == "sq") and AREA_OF or VOLUME_OF
            if lid and map[lid] then return { unit = U[map[lid]], e = lafter } end
        end
    end

    -- "11.8 U.S. gallons", "9 imp. gal.", "1 UK pt": the country, then the unit it changes
    for _i, form in ipairs(COUNTRY_BEFORE) do
        if s:sub(p, p + #form[1] - 1) == form[1] then
            local q = skipSpaces(s, p + #form[1])
            if q > p + #form[1] then
                local uid, uafter = nameAt(s, q)
                if not uid and num.digits then uid, uafter = symbolAt(s, q) end
                local variant = uid and VARIANT[form[2]][uid]
                if variant then return { unit = U[variant], e = uafter } end
            end
            break
        end
    end

    id, after = nameAt(s, p)
    if not id and (num.digits or (num.words and not num.article)) then
        id, after, sym = symbolAt(s, p)
        if id and not num.digits and not WORD_SYMBOLS[sym.text] then id = nil end -- "thirty-five mph", never "five C" or "two bar"
    end
    if id and sym then
        if sym.apart and gap ~= " " then
            -- "12st" and "8st7lb" are stone; "1st" and "21st" are ordinals; "4K" is not kelvin
            local ordinal = num.v % 10 == 1 and num.v % 100 ~= 11
            if not (id == "st" and gap == "" and num.v == math.floor(num.v) and (not ordinal or s:match("^%s?%d+%s?lbs?%f[%W]", after))) then id = nil end
        elseif sym.tight and gap == " " and id == sym.id then -- (not "340 in3", where the power says what it is)
            local q = skipSpaces(s, after)
            local word_follows = q > after and wordByteAt(s, q)
            local of_follows = word_follows and wordAt(s, q) == "of" -- "3 in of water"
            if not (id == "in" and (num.v ~= math.floor(num.v) or not word_follows or of_follows))
                or wordsBefore(s, num.s, 1)[1] == "all" then -- "they brought all 4 in"
                id = nil
            end
        elseif sym.tight and gap == "-" and hyphenAt(s, after) then
            id = nil -- 3-in-1 oil
        end
        if id and num.labelled and (#sym.text == 1 or sym.tight or id == "pt") then id = nil end
        if id == "t" and gap == " " then
            -- A tonne, or a recipe's teaspoon. With its dot before an ingredient it is the teaspoon ("1 t. vanilla");
            -- a small number before a word could be either, so it is neither ("2 t sugar"); "payload 7 t" is tonnes.
            local dotted = s:sub(after, after) == "."
            local q = skipSpaces(s, after + (dotted and 1 or 0))
            local word_follows = q > after and s:match("^%l", q) ~= nil
            if dotted and word_follows then
                id, after, sym = "tsp", after + 1, nil
            elseif word_follows and math.abs(num.v) < 5 then
                id = nil
            end
        end
    end
    -- "pain 7/10 in bed": inches come in halves, quarters, eighths, never tenths
    if id == "in" and sym and num.den and not POWER_OF_TWO[num.den] then id = nil end
    if not id and num.digits and gap == " " and (s:sub(p, p + 1) == "T." or s:sub(p, p + 1) == "c.") then
        local q = skipSpaces(s, p + 2) -- "1 T. olive oil", "1 3/4 c. flour": the recipe's tablespoon and cup, before an ingredient
        local cup = s:sub(p, p) == "c"
        local priced = cup and (num.v > 12 or ({ each = true, a = true, an = true, per = true, apiece = true })[wordAt(s, q) or ""]) -- 50 c. each
        if q > p + 2 and s:match("^%l", q) and not priced then id, after = (cup and "cup" or "tbsp"), p + 2 end
    end

    -- Feet and inches as marks: 5'10", 6' 10½", 6'-8", 6'2, and a lone prime. Not after a degree sign or a prime
    -- (minutes and seconds of arc), nor where the words before speak of a time ("lap time 2'09\"").
    if not id and num.digits and gap == "" then
        local q0 = num.s > 1 and prevChar(s, num.s) or nil
        local before = q0 and s:sub(q0, num.s - 1) or ""
        if before == " " and q0 > 1 then before = s:sub(prevChar(s, q0), q0 - 1) end -- "52° 14′ east"
        local near = wordsBefore(s, num.s, 3)
        local arc = DEGREE[before] or before == "\226\128\178" or before == "'" or anyIn(near, TIMED)
        local quote_before = before == '"'
        for mark, len in pairs(not arc and PRIME or {}) do
            if s:sub(p, p + len - 1) == mark then
                local at = p + len
                local dash = dashAt(s, at)
                if dash then at = at + dash end
                local spaced = skipSpaces(s, at)
                local second = s:match("^[%d\194\226]", spaced) and digitNumberAt(s, spaced) or nil
                local q, closed = second and second.e + 1 or nil, false
                if second then
                    for dmark, dlen in pairs(DPRIME_AFTER_FEET) do
                        if s:sub(q, q + dlen - 1) == dmark then q, closed = q + dlen, true break end
                    end
                end
                -- the inches must be closed by their mark unless they touch the feet's; "12'09" is a time
                local timed = second and s:sub(spaced, spaced) == "0" and second.v >= 1 and num.v >= 8
                if second and second.v < 12 and (closed or (spaced == p + len)) and not timed and not wordByteAt(s, q) then
                    return { unit = U.ft, e = q, kind = "ft_in", value = num.v + second.v / 12,
                             echo = fmtIn(num.v) .. " ft " .. fmtIn(second.v) .. " in" }
                elseif len == 3 and mark == "\226\128\178" and not dash and not wordByteAt(s, p + len) then
                    local nx = wordsAfter(s, p + len, 2)
                    if (num.v == 3 or num.v == 5) and NUCLEIC[nx[1] or ""] then return nil end -- the 5' UTR, the 3' end
                    if nx[1] == "of" and nx[2] == "play" then return nil end                   -- the 89' of play
                    return { unit = U.ft, e = p + len }
                end
            end
        end
        if not quote_before and not arc and not anyIn(near, ARC_BEFORE) then
            for mark, len in pairs(DPRIME) do
                if s:sub(p, p + len - 1) == mark and not wordByteAt(s, p + len) and not ARC_AFTER[wordsAfter(s, p + len, 1)[1] or ""] then
                    return { unit = U["in"], e = p + len }
                end
            end
            -- a closing curly quote as the inch mark of typeset books, where no speech was opened before it
            if s:sub(p, p + 2) == CLOSE_QUOTE and not s:sub(1, p - 1):find(OPEN_QUOTE, 1, true) and not wordByteAt(s, p + 3) then
                return { unit = U["in"], e = p + 3 }
            end
        end
    end
    if not id then return nil end

    -- A unit's name in capitals inside a name or a title: "one Miles Davis record", "Three Mile Island", "Six Feet Under".
    if not sym and id ~= "BTU" and num.words and s:sub(p, p):match("%u") and s:sub(p + 1, p + 1):match("%l") then
        if not s:sub(num.s, num.s):match("%u") or s:match("^[%s%-]+%u%l", after) then return nil end
    end
    -- "4 pints (British)", "40-gallon (UK) tank": the country after the unit
    do
        local open, word = s:match("^(%s?%()([%a%.]+)%)", after)
        local variant = word and COUNTRY_AFTER[word:lower()] and VARIANT[COUNTRY_AFTER[word:lower()]][id]
        if variant then return { unit = U[variant], e = after + #open + #word + 1 } end
    end
    if somethingElse(s, p, after, id, sym, num, gap) then return nil end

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
                                  len = id, seconds = seconds, label = U[id].label .. "/" .. TIME_LABEL[seconds] }, e = pafter }
            end
            plain_length = true
        end
    end
    if goesOn(s, after, U[id].cat) then return nil end

    -- A unit that is also an ordinary word, after a small number in words or a bare "a": only with a sign that
    -- it measures ("two feet deep", not "two feet were numb"). Not asked of "a two-foot drop".
    local needs_cue = false
    if gap ~= "-" and not sym and U[id] and (plain_length or U[id].cat ~= "length") then
        local a = math.abs(num.v)
        if num.article then
            needs_cue = true
        elseif num.words and ((id == "ft" and a <= 2) or (id == "st" and a == 1) or (id == "cup" and a == math.floor(a)) or (id == "yd" and a <= 3)
            or (id == "kn" and a <= 4)) then
            needs_cue = true
        end
    end
    return { unit = U[id], e = after, plain = plain_length, needs_cue = needs_cue }
end

-- ---------------------------------------------------------------------------
-- Reading text: measurements
-- ---------------------------------------------------------------------------

-- Two units written together as one measurement: the smaller unit and how many of it make the larger.
local PAIRS = { ft = { "in", 12 }, lb = { "oz", 16 }, st = { "lb", 14 }, m = { "cm", 100 } }

-- True when the temperature read before `after`, whose number begins at `start`, is a change and not a reading.
local function isChange(s, start, after)
    local before = wordsBefore(s, start, 4)
    local i = 1
    while FILLER[before[i] or ""] do i = i + 1 end
    local w = before[i] or ""
    if w == "by" or CHANGE[w] or (w == "of" and CHANGE_NOUN[before[i + 1] or ""]) then return true end
    if (w == "was" or w == "is" or w == "of") and GAP_NOUN[before[i + 1] or ""] then return true end -- the gap was 9 kelvins
    if CHANGE_LABEL[w] or (w == "of" and CHANGE_LABEL[before[i + 1] or ""]) then return true end -- deviation: -0.6 C
    local lead = s:sub(math.max(1, start - 14), start - 1)
    if lead:match("\194\177%s?$") or lead:find("\206\148", 1, true) then return true end -- plus or minus; a Greek delta
    local q = skipSpaces(s, after)
    local a, j = wordAt(s, q)
    if w == "within" and a == "of" then return true end -- within 0.3 C of baseline
    if a and CHANGE_AFTER[a] then return true end
    if a == "of" and CHANGE_OF[wordAt(s, skipSpaces(s, j)) or ""] then return true end -- 2 C of warming
    if (a == "above" or a == "below") and BASELINE[wordAt(s, skipSpaces(s, j)) or ""] then return true end
    return false
end

-- The unit after a number, with feet and inches, pounds and ounces or stone and pounds read together.
-- Returns a measurement without its start, or nil.
local SCALE = { fahrenheit = "F", celsius = "C", centigrade = "C", f = "F", c = "C" }

measureAfter = function(s, num)
    local p = num.e + 1
    do -- "ten below zero Fahrenheit", "10 degrees below zero F"
        local q = skipSpaces(s, p)
        local w, j = wordAt(s, q)
        if q > p and (w == "degrees" or w == "degree") then
            q = skipSpaces(s, j)
            w, j = wordAt(s, q)
        end
        local q2 = w == "below" and skipSpaces(s, j) or nil
        local w2, j2 = wordAt(s, q2 or p)
        if q2 and q > p and w2 == "zero" then
            local q3 = skipSpaces(s, j2)
            local scale = s:match("^%a+", q3)
            local id = scale and SCALE[scale:lower()]
            if id and q3 > j2 and not letterAt(s, q3 + #scale) and (#scale > 1 or scale == scale:upper()) then
                return { unit = U[id], lo = -math.abs(num.v), e = q3 + #scale - 1, words = num.words }
            end
        end
    end
    if s:sub(p, p) == "+" then p = p + 1 end -- "5+ miles"
    local gap, q = "", skipSpaces(s, p)
    if q > p then
        gap = " "
    else
        local h = hyphenAt(s, p)
        if h then gap, q = "-", p + h end
    end
    -- A line break (not a paragraph: what follows is in lower case) between the number and its unit.
    if s:sub(q, q) == "\n" and s:match("^%l", skipSpaces(s, q + 1)) then gap, q = " ", skipSpaces(s, q + 1) end
    if num.words and gap == "" then return nil end
    local found = unitAt(s, q, num, gap)
    if not found then
        -- "2 level teaspoons", "one scant cup"
        local w, j = wordAt(s, q)
        local q2 = w and SPOON_WORDS[w] and skipSpaces(s, j)
        if q2 and q2 > j then
            found = unitAt(s, q2, num, " ")
            if found and not SPOONS[found.unit.id or ""] then found = nil end
        end
    end
    if not found then return nil end
    local barred = num.article and NOT_AFTER_A[found.unit.id] -- (unless a second part follows: "a stone and two pounds")
    -- "thanks a ton", "a ton of excuses": a ton after a bare "a" is a real one only as "a ton of coal"
    if num.article and TONS[found.unit.id] then
        local w, j = wordAt(s, skipSpaces(s, found.e))
        if not (w == "of" and TON_OF[wordAt(s, skipSpaces(s, j)) or ""]) then return nil end
    end
    local m = { unit = found.unit, lo = found.value or num.v, e = found.e - 1, kind = found.kind, echo = found.echo,
                article = num.article, words = num.words, bare_letter = found.bare_letter }
    if found.kind then return m end

    -- A second, smaller part: "5 ft 10 in", "five foot ten", "7 lb 3 oz", "six feet and two inches", "12 stone 7".
    local id = found.unit.id
    local pair = PAIRS[id]
    if pair and ((id ~= "ft" and id ~= "m") or found.plain) then
        local from, via_and = found.e, false
        from = from + #(s:match("^(%.?,?) ", from) or "") -- "5 ft. 10 in.", "5 feet, 10 inches", "7 lbs., 3 oz."
        local q2 = skipJoin(s, from) or (s:match("^%d", from) and from) -- "6ft2in"
        if q2 then
            local w, j = wordAt(s, q2)
            if w == "and" and skipSpaces(s, j) > j then q2, via_and = skipSpaces(s, j), true end
        end
        local second = q2 and numberAt(s, q2, false)
        if second and not second.article and second.v >= 0 then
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
            local want, per = pair[1], pair[2]
            if small and small.unit.id == want and not small.kind and second.v < per then
                m.lo, m.e, m.kind = num.v + second.v / per, small.e - 1, id .. "_" .. want
                m.echo = fmtIn(num.v) .. " " .. id .. " " .. fmtIn(second.v) .. " " .. want
            elseif not small and not via_and and (id == "ft" or id == "st" or id == "m") and second.v < per and second.v == math.floor(second.v)
                and not wordByteAt(s, second.e + 1) and not unitAt(s, q3, second, gap2) then
                -- "five foot ten", "6 ft 2", "twelve stone seven": the singular or the abbreviation, and nothing that
                -- reads as another unit. After "feet" only where the phrase ends or says "tall" ("six feet two",
                -- not "ten feet two men").
                local written = s:sub(q, found.e - 1):lower()
                local next_word = wordAt(s, skipSpaces(s, second.e + 1))
                local ends = not next_word or next_word == "tall"
                if written == "foot" or written == "ft" or ((written == "feet" or written == "stone") and ends)
                    or (id == "m" and second.v >= 10 and (written == "metre" or written == "meter" or written == "m") and ends) then
                    m.lo, m.e, m.kind = num.v + second.v / per, second.e, id .. "_" .. want
                    m.echo = fmtIn(num.v) .. " " .. id .. " " .. fmtIn(second.v) .. " " .. want
                end
            end
        end
    end
    if m.kind then
        m.article = nil
        return m
    end
    if barred then return nil end

    -- "a mile and a half", "two miles and a quarter"
    local part, part_end = andAPart(s, found.e)
    if part then
        m.lo, m.e, m.article = m.lo + (m.lo < 0 and -part or part), part_end - 1, nil
    elseif found.needs_cue and not cueAfter(s, found.e) then
        return nil
    end
    if found.unit.cat == "temperature" then
        if isChange(s, num.s, found.e) then
            m.change = true
        elseif toBase(found.unit, m.lo) < -273.15 - 1e-6 then
            return nil -- colder than absolute zero: a misprint or not a temperature
        end
    end
    return m
end

-- "between" just before p (for "between 5 and 10 km").
local function afterBetween(s, p)
    local before = s:sub(math.max(1, p - 12), p - 1):lower()
    return before:match("between%s+$") ~= nil
end

-- Two numbers before one unit: "5-10 km", "5 to 10 km", "between 5 and 10 km", "two or three miles", a degree
-- sign on both ("68 to 72 F" with both marked), a hanging hyphen ("a two- to three-mile walk").
local function rangeAfter(s, num)
    local q = num.e + 1
    local degree = false
    if DEGREE[s:sub(q, q + 1)] then
        q, degree = q + 2, true
    else
        local q0 = skipSpaces(s, q)
        local w, j = wordAt(s, q0)
        if q0 > q and (w == "degrees" or w == "degree") then q, degree = j, true end
    end
    local q1 = skipSpaces(s, q)
    local d = dashAt(s, q1)
    local second_at
    if d then
        local q2 = skipSpaces(s, q1 + d)
        local w, j = wordAt(s, q2)
        if q2 > q1 + d and (w == "to" or w == "or") and skipSpaces(s, j) > j then q2 = skipSpaces(s, j) end
        second_at = q2
    elseif q1 > q then
        local w, j = wordAt(s, q1)
        if (w == "to" or w == "or" or w == "through" or (w == "and" and afterBetween(s, num.s))) and skipSpaces(s, j) > j then
            second_at = skipSpaces(s, j)
        end
    end
    local second = second_at and numberAt(s, second_at, false)
    if not second or second.article or num.article then return nil end
    local m = measureAfter(s, second)
    if not m or m.kind then return nil end
    if degree and m.unit.cat ~= "temperature" then return nil end
    if m.bare_letter and (second.v < num.v or num.joined) then return nil end -- "747-8F", a score of 112-108
    m.hi, m.lo = m.lo, num.v
    m.words = num.words and second.words or nil
    return m
end

-- What stands between numbers that share one unit: " by ", "x" and the multiplication sign (the sides of a size),
-- "/" (the two pressures of a blood pressure), a comma, and the "and" or "or" before the last of a list.
local function separatorAt(s, p)
    local q = skipSpaces(s, p)
    if s:sub(q, q + 1) == TIMES then return "x", skipSpaces(s, q + 2) end
    if s:sub(q, q) == "/" and s:match("^%d", skipSpaces(s, q + 1)) then return "/", skipSpaces(s, q + 1) end
    local h = hyphenAt(s, p)
    if h and s:sub(p + h, p + h + 1):lower() == "by" and hyphenAt(s, p + h + 2) then -- 10-by-14-foot
        return "x", p + h + 2 + hyphenAt(s, p + h + 2)
    end
    local comma = s:sub(p, p) == ","
    if comma then q = skipSpaces(s, p + 1) end
    local w, j = wordAt(s, q)
    if not comma and w == "by" and q > p and skipSpaces(s, j) > j then return "x", skipSpaces(s, j) end
    if not comma and w == "x" and s:match("^%d", skipSpaces(s, j)) then return "x", skipSpaces(s, j) end
    if (w == "and" or w == "or") and q > p and skipSpaces(s, j) > j then return "and", skipSpaces(s, j) end
    if comma and q > p + 1 then return ",", q end
    return nil
end

-- Numbers that share one unit: the sides of something ("8 by 10 inches", "12 x 8 x 6 mm"), the two pressures of
-- a blood pressure ("120/80 mmHg"), a list ("9, 12 and 15 cm", "the 5 and 10 km races"). Returns the first,
-- with the others in `more`.
local function listAfter(s, num)
    local nums, kind, closed = { num }, nil, false
    local p = num.e + 1
    while #nums < 6 and not closed do
        local sep, at = separatorAt(s, p)
        if not sep then break end
        if sep == "and" then
            if kind and kind ~= "," then break end
            kind, closed = ",", true -- the last of a list
        elseif kind and sep ~= kind then
            break
        elseif sep == "/" and #nums > 1 then
            break
        else
            kind = sep
        end
        local nxt = numberAt(s, at, false)
        if not nxt or nxt.article then return nil end
        nums[#nums + 1] = nxt
        p = nxt.e + 1
    end
    if #nums < 2 or num.article then return nil end
    local last = measureAfter(s, nums[#nums])
    if not last or last.kind or last.hi or last.change then return nil end
    if kind == "/" then
        if last.unit.id ~= "mmHg" then return nil end
    elseif kind == "x" then
        if last.unit.cat ~= "length" then return nil end
    else
        -- A list ends in "and" or "or" ("9, 12 km" is a date or a clause), its numbers are of one size
        -- ("in 1990, 12 and 15 km" is not three distances) and it is not read for a bare letter.
        if not closed or last.bare_letter then return nil end
        local low, high = math.huge, 0
        for _i, n in ipairs(nums) do
            low, high = math.min(low, math.abs(n.v)), math.max(high, math.abs(n.v))
        end
        if low > 0 and high / low > 20 then return nil end
    end
    local list, tag = {}, { sep = kind } -- (the same `list` on each: they are written on one line)
    for i, n in ipairs(nums) do
        local a = fmtIn(n.v)
        list[i] = { unit = last.unit, lo = n.v, s = n.s, e = (i == #nums) and last.e or n.e, words = n.words,
                    echo = a .. " " .. labelOf(last.unit, a, true), list = tag }
    end
    local first = table.remove(list, 1)
    first.more = list
    return first
end

-- The measurement that begins at p, or nil.
local function measurementAt(s, p)
    local num = numberAt(s, p, true)
    if not num then return nil end
    local m = measureAfter(s, num) or rangeAfter(s, num)
    if not m then
        m = listAfter(s, num)
        if m then return m end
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

-- True when `a` and `b`, two measurements in the same unit, are the two ends of one range:
-- "from 2 m to 3 m", "5 ft 9 in to 6 ft 2 in" with a dash, "between 3 kg and 5 kg".
local function endsOfRange(text, a, b)
    if a.hi or b.hi or a.change or b.change or a.unit ~= b.unit or a.kind ~= b.kind then return false end
    local between = Units.trim((Units.trim(text:sub(a.e + 1, b.s - 1)):gsub("^%.", "")))
    local low = between:lower()
    if low == "to" or low == "through" then return true end
    if dashAt(between, 1) == #between and #between > 0 then return true end
    return low == "and" and afterBetween(text, a.s)
end

--- Every measurement in `text`, in order: { s, e (byte span), unit, lo, hi, echo, article, words, change }.
function Units.find(text)
    local out = {}
    if type(text) ~= "string" then return out end
    local p, n = 1, #text
    while p <= n do
        local b = text:byte(p)
        local m
        -- a number can begin at a digit, a point, a sign, a fraction sign or a letter
        if (b >= 48 and b <= 57) or b == 46 or b == 45 or b == 43 or b >= 0xC2 or (b >= 65 and b <= 90) or (b >= 97 and b <= 122) then
            local ok, got = pcall(measurementAt, text, p)
            -- (a fault in the reading must never stop a hold; the tests check that none was caught)
            if ok then m = got else Units.last_error = tostring(got) end
        end
        if m and m.e >= p then
            local last = m
            out[#out + 1] = m
            for _i, extra in ipairs(m.more or {}) do
                out[#out + 1] = extra
                last = extra
            end
            m.more = nil
            p = last.e + 1
        elseif b >= 0xC0 then
            p = p + 1
            while p <= n and text:byte(p) >= 0x80 and text:byte(p) < 0xC0 do p = p + 1 end
        elseif (b >= 65 and b <= 90) or (b >= 97 and b <= 122) then
            p = p + #text:match("^%a+", p) -- a word that is not a number: on to the next one
        else
            p = p + 1
        end
    end
    -- Two measurements that are the ends of one range become the range.
    local joined, i = {}, 1
    while i <= #out do
        local a, b = out[i], out[i + 1]
        if b and endsOfRange(text, a, b) then
            local echo
            if a.kind then
                echo = a.echo .. " to " .. b.echo
            else
                local hi = fmtIn(b.lo)
                echo = fmtIn(a.lo) .. " to " .. hi .. " " .. labelOf(a.unit, hi, true)
            end
            joined[#joined + 1] = { unit = a.unit, kind = a.kind, lo = a.lo, hi = b.lo, s = a.s, e = b.e, echo = echo,
                                    words = a.words and b.words or nil }
            i = i + 2
        else
            joined[#joined + 1] = a
            i = i + 1
        end
    end
    return joined
end

-- How many words of `text` are outside the spans of `found`.
local function strayWords(text, found)
    local count, p = 0, 1
    local function tally(piece)
        for token in piece:gmatch("[^%s]+") do
            if not (token:match("^'s%p*$") or token:match("^\226\128\153s%p*$")) then -- "a mile's walk"
                for i = 1, #token do
                    if wordByteAt(token, i) then count = count + 1 break end
                end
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

--- Lines for selected text: one per measurement, numbers that share a unit together on one (two lines at
-- most), or nil when the selection holds none or is mostly something else.
function Units.selectionLines(text)
    if type(text) ~= "string" then return nil end
    text = clean(text)
    local found = Units.find(text)
    if #found == 0 then return nil end
    if strayWords(text, found) > Units.MAX_STRAY_WORDS then return nil end
    local lines, covered, i = {}, {}, 1
    while i <= #found and #lines < Units.MAX_LINES do
        local m, line = found[i], nil
        local members = { m }
        if m.list then -- numbers that share a unit go on one line, so that none is left out
            while found[i + #members] and found[i + #members].list == m.list do members[#members + 1] = found[i + #members] end
            line = #members > 1 and Units.describeList(members) or nil
            if line then i = i + #members - 1 else members = { m } end
        end
        line = line or Units.describe(m)
        if line then
            lines[#lines + 1] = line
            for _j, member in ipairs(members) do covered[#covered + 1] = member end
        end
        i = i + 1
    end
    if #lines == 0 then return nil end
    return lines, found, covered -- (covered: the measurements the lines stand for)
end

--- Lines for a held word with the text before and after it: the measurement the word is part of, or nil.
-- A unit after a bare "a" or "an" is left to the dictionary ("a foot", "a stone").
function Units.heldLines(before, word, after)
    before, word, after = before or "", word or "", after or ""
    if word == "" then return nil end
    local text, map = clean(before .. word .. after)
    local from, to = map[#before + 1], map[#before + #word + 1] - 1
    if to < from then return nil end
    for _i, m in ipairs(Units.find(text)) do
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
