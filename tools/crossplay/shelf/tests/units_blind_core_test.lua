-- The blind test cases for reading measurements (units_blind_cases_*.lua): every case a second model wrote
-- without seeing the code is run through units.lua the way reader.lua runs a selection and a held word.
--   tools/crossplay/shelf/run_core_test.sh tools/crossplay/shelf/tests/units_blind_core_test.lua
-- A case marked `known` is a failure that is left as it is: it is counted and listed, and does not fail the test.
-- A case passes when what is shown is what the tester expected (or `ours`, where the reader differs on purpose):
-- nothing for nothing; else the same number of measurements (those the lines on the screen stand for), each of the same kind, the same size within 0.2 %
-- (compared in the kind's base unit, so "6 feet 2" and "74 inches" agree), a range where a range was expected
-- and a change where a temperature difference was.
local Units = require("shelf/items/calculator/units")
local T = require("testlib")

local TIME = { s = 1, min = 60, h = 3600 }
local function base(u, x) if u.to then return u.to(x) end return x * u.k end
local function unitOf(id)
    local u = Units.get(id)
    if u then return u end
    local len, t = tostring(id):match("^(.-)/(%a+)$") -- a length per second, minute or hour: "ft/min"
    local lu = len and Units.get(len)
    if lu and lu.cat == "length" and TIME[t] then return { cat = "speed", k = lu.k / TIME[t] } end
    return nil
end
local function expected(parts)
    local sum, cat = 0, nil
    for _i, p in ipairs(parts) do
        local u = unitOf(p[2])
        if not u then return nil, "unknown unit " .. tostring(p[2]) end
        if cat and u.cat ~= cat then return nil, "mixed kinds" end
        cat = u.cat
        sum = sum + base(u, p[1])
    end
    return sum, cat
end
local function close(a, b)
    return math.abs(a - b) <= math.max(1e-9, 0.002 * math.max(math.abs(a), math.abs(b)))
end
local function hasSpace(text)
    return text:find("%s") ~= nil or text:find("\194\160", 1, true) ~= nil or text:find("\226\128\137", 1, true) ~= nil
        or text:find("\226\128\175", 1, true) ~= nil
end

-- What reader.lua shows for a case: the lines and the measurements they are for.
local function shown(c)
    local lines, found, covered
    local text = Units.trim(c.text or c.word or "")
    if text == "" then return {}, nil end
    if hasSpace(text) then
        lines, found, covered = Units.selectionLines(text)
    else
        lines, found = Units.heldLines(c.before, c.text or c.word, c.after)
        covered = found
    end
    return lines and covered or {}, lines
end

-- nil when `got` is what `want` asks for, else what is wrong.
local function differs(want, got)
    if #want == 0 then return #got > 0 and "something is shown" or nil end
    if #got == 0 then return "nothing is shown" end
    -- The testers were told that two measurements at most are shown, and listed the first two of a longer list
    -- ("12 x 8 x 6 mm"). Numbers that share a unit are now on one line, all of them: the rest of that list is no fault.
    if #got > #want and got[#want].list then
        local same = true
        for j = #want + 1, #got do same = same and got[j].list == got[#want].list end
        if same then
            local first = {}
            for j = 1, #want do first[j] = got[j] end
            got = first
        end
    end
    if #got ~= #want then return #got .. " shown, " .. #want .. " expected" end
    for j, e in ipairs(want) do
        local m = got[j]
        local lo, cat = expected(e.lo)
        local hi = e.hi and expected(e.hi) or nil
        if not lo then return "the case is malformed: " .. tostring(cat) end
        if cat ~= m.unit.cat then return "read as " .. tostring(m.unit.cat) .. ", expected " .. tostring(cat) end
        if (e.change and true or false) ~= (m.change and true or false) then return e.change and "read as a reading, not a change" or "read as a change" end
        if not close(lo, base(m.unit, m.lo)) then return string.format("value %.6g, expected %.6g (base units)", base(m.unit, m.lo), lo) end
        if (hi ~= nil) ~= (m.hi ~= nil) then return hi and "a range was expected" or "read as a range" end
        if hi and not close(hi, base(m.unit, m.hi)) then return string.format("upper value %.6g, expected %.6g", base(m.unit, m.hi), hi) end
    end
    return nil
end

local total, own, known = 0, 0, 0
for round = 1, 9 do
    local ok, cases = pcall(require, "units_blind_cases_" .. round)
    if not ok then break end
    local seen = {}
    for _i, c in ipairs(cases) do
        total = total + 1
        local got, lines = shown(c)
        local problem = differs(c.ours or c.expect, got)
        if c.ours then own = own + 1 end
        if seen[c.id] then problem = "the id is used twice" end
        seen[c.id] = true
        local text = c.text or ((c.before or "") .. "[" .. (c.word or "") .. "]" .. (c.after or ""))
        if c.known then
            known = known + 1
            print(string.format("KNOWN round %d %s %s  (%s%s)", round, c.id, text:gsub("\n", "\\n"), c.known,
                problem and "" or "; it passes now: take the mark off"))
        else
            T.ok(problem == nil, string.format("round %d %s %s%s", round, c.id, text:gsub("\n", "\\n"),
                problem and ("  (" .. problem .. "; shown: " .. (lines and table.concat(lines, " | ") or "nothing") .. ")") or ""))
        end
    end
end
T.ok(total >= 2216, total .. " blind cases were run (" .. own .. " held to the reader's own answer, each with its reason in the file; "
    .. known .. " known failures left as they are)")
T.eq(Units.last_error, nil, "no fault was caught while reading any of them")
T.done()
