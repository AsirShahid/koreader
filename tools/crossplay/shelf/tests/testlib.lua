-- Tiny assertion library for pure-logic tests (no KOReader modules).
local T = { passed = 0, failed = 0 }

local function show(v)
    if type(v) == "table" then
        local parts = {}
        for i, x in ipairs(v) do parts[i] = tostring(x) end
        return "{" .. table.concat(parts, ",") .. "}"
    end
    return tostring(v)
end

function T.ok(cond, name)
    if cond then
        T.passed = T.passed + 1
        print("PASS " .. name)
    else
        T.failed = T.failed + 1
        print("FAIL " .. name)
    end
end

function T.eq(got, want, name)
    local same = got == want
    if not same and type(got) == "table" and type(want) == "table" then
        same = show(got) == show(want)
    end
    T.ok(same, name .. (same and "" or ("  (got " .. show(got) .. ", want " .. show(want) .. ")")))
end

function T.done()
    print(string.format("RESULT %d passed, %d failed", T.passed, T.failed))
    os.exit(T.failed == 0 and 0 or 1)
end

return T
