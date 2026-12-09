-- UI test for the Calculator in headless KOReader.
--   KO_DISPLAY=:118 tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/calculator_ui_test.lua <shots dir> 300
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local Calc = require("shelf/items/calculator/core")
local Store = require("shelf/lib/store")

Store.clear("calculator")
local S

-- Tap a run of keys by their on-screen position, like a finger would.
local function tap(keys)
    local w, h = S:bodySize()
    local L = S:layout(w, h)
    local names = { ["."] = "dot", ["+"] = "add", ["-"] = "sub", x = "mul", ["/"] = "div", ["="] = "eq", ["%"] = "pct",
                    n = "neg", C = "ac", ["<"] = "del" }
    for ch in keys:gmatch(".") do
        local key = ch:match("%d") and ch or names[ch]
        local index
        for i, k in ipairs(Calc.PAD) do if k.key == key then index = i end end
        local r = Calc.keyRect(L.grid, L.gap, index)
        H.tapBody(r.x + r.w / 2, r.y + r.h / 2)
    end
    return S.engine:display()
end

H.run({
    { 0.5, function()
        local shelf = H.shelf()
        H.check("shelf plugin loaded", shelf ~= nil)
        local apps = shelf:items("apps")
        local found
        for _i, d in ipairs(apps) do if d.id == "calculator" then found = d end end
        H.check("Calculator is listed under Apps", found ~= nil)
        shelf:showFolder("apps")
    end },
    { 1, function()
        H.shot("calc-00-apps-shelf")
        H.closeDialogs()
        S = H.open("calculator")
        H.check("screen opened", S and S.item_id == "calculator")
        H.check("starts at zero", S.engine:display() == "0")
        H.shot("calc-01-start")
    end },
    { 0.4, function()
        tap("12+34")
        H.check("typing 12 + 34 shows 34 and the pending sum", S.engine:display() == "34" and S.engine:pending() == "12 +",
            S.engine:display() .. " / " .. S.engine:pending())
        H.shot("calc-02-mid-sum")
        tap("=")
        H.check("12 + 34 = 46", S.engine:display() == "46", S.engine:display())
    end },
    { 0.4, function()
        tap("C0.1+0.2-0.3=")
        H.check("0.1 + 0.2 - 0.3 is exactly 0", S.engine:display() == "0", S.engine:display())
        tap("C200+10%=")
        H.check("200 + 10 % = 220", S.engine:display() == "220", S.engine:display())
        tap("C200x10%=")
        H.check("200 x 10 % = 20", S.engine:display() == "20", S.engine:display())
        tap("C2+3===")
        H.check("2 + 3 = = = repeats to 11", S.engine:display() == "11", S.engine:display())
        tap("C9.5x3n=")
        H.check("negative and decimal: 9.5 x -3 = -28.5", S.engine:display() == "-28.5", S.engine:display())
        tap("C123456<<")
        H.check("DEL removes digits", S.engine:display() == "1234", S.engine:display())
        tap("C1/3=")
        H.check("1 / 3 shows ten digits", S.engine:display() == "0.3333333333", S.engine:display())
        H.shot("calc-03-one-third")
    end },
    { 0.4, function()
        tap("C9999999999x9999999999=")
        H.check("big product goes to e notation", S.engine:display() == "9.999999998e+19", S.engine:display())
        H.shot("calc-04-exponent")
        tap("C5/0=")
        H.check("5 / 0 shows an error", S.engine:display() == "DIVIDE BY 0" and S.engine:hasError())
        H.shot("calc-05-error")
        tap("7+1=")
        H.check("an error ignores everything but AC", S.engine:display() == "DIVIDE BY 0")
        tap("C")
        H.check("AC clears the error", S.engine:display() == "0" and not S.engine:hasError())
    end },
    { 0.4, function()
        -- a tap in the gap between keys or on the display does nothing
        local w, h = S:bodySize()
        local L = S:layout(w, h)
        local r = Calc.keyRect(L.grid, L.gap, 1)
        local before = S.engine:display()
        H.tapBody(r.x + r.w + L.gap / 2, r.y + r.h / 2)
        H.tapBody(w / 2, L.top + 10)
        H.check("taps off the keys do nothing", S.engine:display() == before)
        -- leave a sum half done and close
        tap("C8x6")
        H.shot("calc-06-before-close")
        S:showMenu()
    end },
    { 0.8, function()
        H.shot("calc-07-menu")
        H.closeDialogs()
        S:showRules()
    end },
    { 0.8, function()
        H.shot("calc-08-how-to")
        H.closeDialogs()
        S:close()
    end },
    { 0.5, function()
        local saved = Store.load("calculator")
        H.check("state saved on close", saved ~= nil and saved.engine ~= nil)
        S = H.open("calculator")
        H.check("reopened calculator restores the display and pending sum",
            S.engine:display() == "6" and S.engine:pending() == "8 " .. Calc.MUL, S.engine:display() .. " / " .. S.engine:pending())
        H.shot("calc-09-reopened")
        tap("=")
        H.check("and carries on: 8 x 6 = 48", S.engine:display() == "48", S.engine:display())
        H.shot("calc-10-after-reopen")
    end },
})
