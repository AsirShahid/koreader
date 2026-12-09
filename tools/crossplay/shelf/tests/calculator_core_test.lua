-- Pure-logic tests for the Calculator. Ports host-tests/calculator/test_calculator.cpp (arithmetic, key
-- semantics, formatter, error states, pad geometry).
--   tools/crossplay/shelf/run_core_test.sh tools/crossplay/shelf/tests/calculator_core_test.lua
local Calc = require("shelf/items/calculator/core")
local T = require("testlib")

local e = Calc.Engine.new()

local function run(keys)
    e:press("ac")
    return e:type(keys)
end

local function same(got, want, name) T.eq(got, want, name .. " " .. tostring(want)) end

-- the arithmetic is decimal rather than binary
same(run("0.1+0.2="), "0.3", "0.1+0.2=")
same(run("0.1+0.2-0.3="), "0", "0.1+0.2-0.3=")
same(run("1.1x3="), "3.3", "1.1x3=")
same(run("1.1x3-3.3="), "0", "1.1x3-3.3=")
same(run("4.35x100="), "435", "4.35x100=")
same(run("0.7x10-7="), "0", "0.7x10-7=")
same(run("1.03-0.42="), "0.61", "1.03-0.42=")
same(run("1.5x1="), "1.5", "1.5x1=")
same(run("2.50+2.50="), "5", "2.50+2.50=")

-- guard digits: a third times three counts as one
same(run("1/3x3="), "1", "1/3x3=")
same(run("2/3x3="), "2", "2/3x3=")
same(run("1/7x7="), "1", "1/7x7=")
same(run("10/3x3="), "10", "10/3x3=")
same(run("1/3="), "0.3333333333", "1/3=")

-- ten significant digits
same(run("2/3="), "0.6666666667", "2/3=")
same(run("9999999999+1="), "10000000000", "9999999999+1=")
same(run("1/8="), "0.125", "1/8=")
same(run("9999999999x9999999999="), "9.999999998e+19", "9999999999x9999999999=")
same(run("1/9999999999="), "0.0000000001", "1/9999999999=")

-- the display formatter
local function fmt(digits, exponent, neg, budget, want)
    local coeff = {}
    for ch in digits:gmatch("%d") do coeff[#coeff + 1] = tonumber(ch) end
    local out = Calc.formatDecimal({ coeff = coeff, digits = #coeff, exponent = exponent, negative = neg }, budget)
    T.ok(out == want and #out <= budget,
        string.format("fmt %se%d b=%d -> %s (want %s)", digits, exponent, budget, tostring(out), want))
end
fmt("3", -1, false, 12, "0.3")
fmt("435", 0, false, 12, "435")
fmt("15", 2, false, 12, "1500")
fmt("546875", -3, false, 12, "546.875")
fmt("9999999999", 0, true, 12, "-9999999999")
fmt("1234567890", -9, true, 12, "-1.23456789")
fmt("43500", -2, false, 12, "435")
fmt("1500", -2, false, 12, "15")
fmt("0", 0, false, 12, "0")
fmt("0", -5, true, 12, "0")
fmt("1", 20, false, 12, "1e+20")
fmt("123456789", -13, false, 12, "1.2345679e-5")
fmt("123456789", 95, false, 12, "1.23457e+103")
fmt("999", 99, false, 12, "9.99e+101")
fmt("99999999", -99, true, 12, "-1e-91")
fmt("99999999999", -1, true, 12, "-1e+10")
fmt("999999999", 100, false, 12, "1e+109")
fmt("99999", -4, false, 6, "9.9999")
fmt("123456789", -4, false, 8, "12345.68")
fmt("123456789", -8, true, 8, "-1.23457")

-- the formatter can never exceed its budget (every length, pattern, exponent, sign)
do
    local over, scanned = 0, 0
    for n = 1, 12 do
        for pattern = 0, 3 do
            local coeff = {}
            for i = 1, n do
                local v
                if pattern == 0 then v = 9
                elseif pattern == 1 then v = (i == 1) and 1 or 0
                elseif pattern == 2 then v = (i - 1) % 10
                else v = (i == n) and 5 or 9 end
                coeff[i] = v
            end
            if coeff[1] == 0 then coeff[1] = 1 end
            for exponent = -120, 120 do
                for neg = 0, 1 do
                    for budget = 6, 16 do
                        local out = Calc.formatDecimal({ coeff = coeff, digits = n, exponent = exponent, negative = neg == 1 }, budget)
                        scanned = scanned + 1
                        if out == nil then
                            if budget >= Calc.MAX_DISPLAY_CHARS then over = over + 1 end
                        elseif #out > budget then
                            over = over + 1
                        end
                    end
                end
            end
        end
    end
    T.ok(over == 0, string.format("formatter never exceeds its budget (%d scanned, %d bad)", scanned, over))
end

-- typing
same(run("0"), "0", "type 0")
same(run("007"), "7", "leading zeros collapse")
same(run("1.5"), "1.5", "1.5")
same(run("1.5.5"), "1.55", "second point refused")
same(run(".5"), "0.5", "bare point")
same(run("5n"), "-5", "5n")
same(run("5n n"), "5", "5n n")
same(run("1234567890123"), "1234567890", "eleventh digit refused")
same(run("123<"), "12", "123<")
same(run("1<<"), "0", "1<<")
same(run("7E"), "0", "7 CE")

-- the four functions, immediate execution
same(run("2+3="), "5", "2+3=")
same(run("9-4="), "5", "9-4=")
same(run("6x7="), "42", "6x7=")
same(run("8/2="), "4", "8/2=")
same(run("2+3x4="), "20", "2+3x4=")

-- repeated equals
same(run("2+3="), "5", "2+3=")
e:type("=")
same(e:display(), "8", "= again")
e:type("=")
same(e:display(), "11", "= again again")
same(run("2x3=="), "18", "2x3==")

-- operator replacement
same(run("2+x3="), "6", "2+x3=")
same(run("10-/+5="), "15", "10-/+5=")

-- percent reads the pending operator
same(run("200+10%="), "220", "200+10%=")
same(run("200-10%="), "180", "200-10%=")
same(run("200x10%="), "20", "200x10%=")
same(run("200/10%="), "2000", "200/10%=")
same(run("50%"), "0.5", "50%")

-- negate applies to what is on screen
same(run("5+3n="), "2", "5+3n=")
same(run("2x3=n"), "-6", "2x3=n")

-- the sequences nobody means to press
same(run("+"), "0", "operator first")
same(run("+5="), "5", "+5=")
same(run("5+="), "10", "5+=")
same(run("="), "0", "= alone")
same(run("5="), "5", "5=")
same(run("..."), "0.", "...")
same(run("5..5"), "5.5", "5..5")
same(run("n"), "0", "n alone")
same(run("n5"), "5", "n5")
same(run("%"), "0", "% alone")
same(run("<"), "0", "< alone")
same(run("5+3=<"), "8", "backspace does not eat a result")
same(run("5+3=7"), "7", "digit after equals starts new")
same(run("5+3=+2="), "10", "operator after equals continues")
same(run("0n"), "0", "no negative zero")
same(run("0n5"), "-5", "sign is held")
same(run("0.0n"), "0.0", "0.0n")
same(run("0n+0="), "0", "0n+0=")
same(run("5-5=n"), "0", "5-5=n")
same(run("CCC"), "0", "CCC")
same(run("5+++3="), "8", "operators collapse")

-- what the cold review found
run("9999999999x9999999999=%%.n")
T.ok(#e:display() <= Calc.MAX_DISPLAY_CHARS, "percent, dot, sign stays within sixteen characters (" .. e:display() .. ")")
same(run("50%"), "0.5", "50%")
same(run("50%7"), "7", "50%7")
same(run("200+10%="), "220", "200+10%=")
same(run("200x10%="), "20", "200x10%=")
same(run("50%n"), "-0.5", "50%n")
same(run("5+3=7="), "10", "5+3=7=")
same(run("9-4=100="), "96", "9-4=100=")
same(run("5+3=="), "11", "5+3==")
same(run("9999999999x9999999999=x=x=x="), "OVERFLOW", "runs off the exponent range")
T.ok(e:hasError(), "overflow is an error")
same(run("1/0="), "DIVIDE BY 0", "1/0=")
run("5/0=")
e:type("E3=")
same(e:display(), "3", "CE after an error forgets the sum")
T.ok(not e:hasError(), "no error after CE")
same(run("5+3E"), "0", "5+3 CE shows zero")
same(run("5+3E="), "5", "5+3 CE =")
same(run("5+3E4="), "9", "5+3 CE 4 =")

-- an error is a wall
same(run("5/0="), "DIVIDE BY 0", "5/0=")
T.ok(e:hasError(), "error set")
e:type("7")
same(e:display(), "DIVIDE BY 0", "digit refused during error")
e:type("+1=")
same(e:display(), "DIVIDE BY 0", "operators refused during error")
e:type("C")
T.ok(not e:hasError(), "AC clears the error")
same(e:display(), "0", "display after AC")
same(run("0/0="), "BAD INPUT", "0/0=")
run("5/0=")
e:type("E")
T.ok(not e:hasError(), "CE clears the error too")

-- extra decimal checks (values compared against Python's decimal module offline)
same(run("123456789x987654321="), "1.219326311e+17", "big product")
same(run("1/6="), "0.1666666667", "1/6")
same(run("5/9="), "0.5555555556", "5/9")
same(run("0.0000000001x0.0000000001="), "1e-20", "tiny product")
same(run("100/3="), "33.33333333", "100/3")
same(run("12345.6789+0.0001="), "12345.679", "sum rounds to ten digits")
same(run("1-0.9999999999="), "0.0000000001", "difference of near values")
same(run("7n x 6="), "-42", "negative product")
same(run("7n/2="), "-3.5", "negative quotient")

-- the pad: twenty keys, every needed key present, hit-testing is geometry
do
    T.eq(#Calc.PAD, Calc.COLS * Calc.ROWS, "pad fills its grid")
    local seen = {}
    for _, k in ipairs(Calc.PAD) do seen[k.key] = true end
    for d = 0, 9 do T.ok(seen[tostring(d)], "pad has digit " .. d) end
    for _, k in ipairs({ "dot", "add", "sub", "mul", "div", "eq", "ac", "del", "neg", "pct" }) do
        T.ok(seen[k], "pad has " .. k)
    end
    for i, k in ipairs(Calc.PAD) do T.ok(k.label and k.label ~= "", "key " .. i .. " has a label") end

    local grid = { x = 24, y = 300, w = 1024, h = 900 }
    local gap = 14
    local bad, count = 0, 0
    for i = 1, #Calc.PAD do
        local r = Calc.keyRect(grid, gap, i)
        local probes = { { r.x + r.w / 2, r.y + r.h / 2 }, { r.x + 2, r.y + 2 }, { r.x + r.w - 3, r.y + 2 },
                         { r.x + 2, r.y + r.h - 3 }, { r.x + r.w - 3, r.y + r.h - 3 } }
        for _, p in ipairs(probes) do
            count = count + 1
            if Calc.keyAt(grid, gap, p[1], p[2]) ~= i then bad = bad + 1 end
        end
        -- one pixel past each edge belongs to something else
        for _, p in ipairs({ { r.x - 1, r.y + r.h / 2 }, { r.x + r.w, r.y + r.h / 2 }, { r.x + r.w / 2, r.y - 1 }, { r.x + r.w / 2, r.y + r.h } }) do
            count = count + 1
            if Calc.keyAt(grid, gap, p[1], p[2]) == i then bad = bad + 1 end
        end
        T.ok(r.w >= 90 and r.h >= 90, "key " .. i .. " is large enough to tap (" .. r.w .. "x" .. r.h .. ")")
        T.ok(r.x >= grid.x and r.x + r.w <= grid.x + grid.w and r.y >= grid.y and r.y + r.h <= grid.y + grid.h, "key " .. i .. " inside the grid")
    end
    T.ok(bad == 0, "every key answers over its whole face and nothing else (" .. count .. " probes)")
    local first = Calc.keyRect(grid, gap, 1)
    T.ok(Calc.keyAt(grid, gap, first.x + first.w + gap / 2, first.y + first.h / 2) == nil, "gaps answer nothing")
end

-- random key walk: the display is always a sensible string within budget, and errors only clear with AC/CE
do
    local keys = {}
    for _, k in ipairs(Calc.PAD) do keys[#keys + 1] = k.key end
    keys[#keys + 1] = "ce"
    math.randomseed(20260915)
    local w = Calc.Engine.new()
    local worst, bad = 0, 0
    local errors_seen = 0
    for step = 1, 60000 do
        local k = keys[math.random(#keys)]
        local was_error = w:hasError()
        w:press(k)
        local d, p = w:display(), w:pending()
        if #d > Calc.MAX_DISPLAY_CHARS and not w:hasError() then bad = bad + 1 end
        -- the pending line is a number (16 at most), a space and one operator glyph (up to 3 bytes of UTF-8)
        if #p > 0 and select(2, p:gsub("[^\128-\191]", "")) > Calc.MAX_DISPLAY_CHARS + 2 then bad = bad + 1 end
        if was_error and not w:hasError() and k ~= "ac" and k ~= "ce" then bad = bad + 1 end
        if w:hasError() then errors_seen = errors_seen + 1 end
        if not d:match("^[-0-9.e+]+$") and not w:hasError() then bad = bad + 1 end
        worst = math.max(worst, #d)
    end
    T.ok(bad == 0, string.format("60000 random key presses stay legal (widest %d chars, %d error states)", worst, errors_seen))
end

-- saving: a snapshot restores the exact state, and a broken one falls back to a fresh engine
do
    local a = Calc.Engine.new()
    a:type("8x6")
    local snap = a:snapshot()
    local b = Calc.Engine.restore(snap)
    T.eq(b:display(), "6", "restored display")
    T.eq(b:pending(), "8 " .. Calc.MUL, "restored pending line")
    b:type("=")
    T.eq(b:display(), "48", "restored engine keeps calculating")
    b:type("=")
    T.eq(b:display(), "288", "restored engine repeats equals")
    T.eq(Calc.Engine.restore(nil):display(), "0", "no saved state gives a fresh engine")
    T.eq(Calc.Engine.restore({ acc = { d = { 11 }, e = 0 }, display_ = "x", operand = {}, repeatOperand = {} }):display(), "0", "malformed state gives a fresh engine")
    local c = Calc.Engine.new()
    c:type("5/0=")
    local d = Calc.Engine.restore(c:snapshot())
    T.ok(d:hasError() and d:display() == "DIVIDE BY 0", "an error state restores as an error")
end

-- speed (this machine is about 5x faster than the Verta)
do
    local t0 = os.clock()
    local w = Calc.Engine.new()
    for _i = 1, 2000 do w:type("9999999999x9999999999=C1/3x3=") end
    print(string.format("TIME 2000 long sums: %.3fs (%.3f ms each)", os.clock() - t0, (os.clock() - t0) / 2000 * 1000))
end

T.done()
