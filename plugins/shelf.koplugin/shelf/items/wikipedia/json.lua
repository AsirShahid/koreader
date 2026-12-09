--[[--
Tolerant JSON for the machine-written Wikipedia files (manifest.json, state.json, languages.json,
copied.json). Pure Lua. Port of the small reader in WikipediaCore.cpp, plus an encoder.

    local J = require("shelf/items/wikipedia/json")
    local v = J.decode(text)        -- table / string / number / boolean, or nil, "reason"
    local s = J.encode(v)           -- arrays are tables with n or a 1..n sequence, objects the rest

JSON null decodes to J.null (a unique sentinel) inside tables and to nil at top level.
]]

local J = {}

J.null = setmetatable({}, { __tostring = function() return "null" end })

local ESC = { ['"'] = '"', ["\\"] = "\\", ["/"] = "/", n = "\n", t = "\t", r = "\r", b = "", f = "" }

local function utf8char(cp)
    if cp < 0x80 then return string.char(cp) end
    if cp < 0x800 then return string.char(0xC0 + math.floor(cp / 64), 0x80 + cp % 64) end
    if cp < 0x10000 then
        return string.char(0xE0 + math.floor(cp / 4096), 0x80 + math.floor(cp / 64) % 64, 0x80 + cp % 64)
    end
    return string.char(0xF0 + math.floor(cp / 262144), 0x80 + math.floor(cp / 4096) % 64,
        0x80 + math.floor(cp / 64) % 64, 0x80 + cp % 64)
end

local MAX_DEPTH = 16

function J.decode(text)
    if type(text) ~= "string" then return nil, "not text" end
    local pos = 1
    local len = #text

    local function skip()
        pos = text:find("[^ \n\r\t]", pos) or (len + 1)
    end

    local value

    local function str()
        -- text[pos] == '"'
        pos = pos + 1
        local out = {}
        while true do
            local s, e = text:find('[\\"]', pos)
            if not s then error("unterminated string") end
            out[#out + 1] = text:sub(pos, s - 1)
            if text:sub(s, s) == '"' then
                pos = e + 1
                return table.concat(out)
            end
            local c = text:sub(s + 1, s + 1)
            if c == "u" then
                local hex = text:sub(s + 2, s + 5)
                if not hex:match("^%x%x%x%x$") then error("bad escape") end
                local cp = tonumber(hex, 16)
                -- A surrogate pair is two escapes; combine them when both are there.
                if cp >= 0xD800 and cp < 0xDC00 and text:sub(s + 6, s + 7) == "\\u" then
                    local lo = tonumber(text:sub(s + 8, s + 11), 16)
                    if lo and lo >= 0xDC00 and lo < 0xE000 then
                        cp = 0x10000 + (cp - 0xD800) * 1024 + (lo - 0xDC00)
                        out[#out + 1] = utf8char(cp)
                        pos = s + 12
                        goto continue
                    end
                end
                out[#out + 1] = utf8char(cp)
                pos = s + 6
            else
                local mapped = ESC[c]
                if mapped == nil then error("bad escape") end
                out[#out + 1] = mapped
                pos = s + 2
            end
            ::continue::
        end
    end

    function value(depth)
        if depth > MAX_DEPTH then error("too deep") end
        skip()
        local c = text:sub(pos, pos)
        if c == "{" then
            pos = pos + 1
            local obj = {}
            skip()
            if text:sub(pos, pos) == "}" then pos = pos + 1 return obj end
            while true do
                skip()
                if text:sub(pos, pos) ~= '"' then error("expected key") end
                local key = str()
                skip()
                if text:sub(pos, pos) ~= ":" then error("expected colon") end
                pos = pos + 1
                obj[key] = value(depth + 1)
                skip()
                local d = text:sub(pos, pos)
                pos = pos + 1
                if d == "}" then return obj end
                if d ~= "," then error("expected comma") end
            end
        elseif c == "[" then
            pos = pos + 1
            local arr = {}
            skip()
            if text:sub(pos, pos) == "]" then pos = pos + 1 return arr end
            while true do
                arr[#arr + 1] = value(depth + 1)
                skip()
                local d = text:sub(pos, pos)
                pos = pos + 1
                if d == "]" then return arr end
                if d ~= "," then error("expected comma") end
            end
        elseif c == '"' then
            return str()
        elseif text:sub(pos, pos + 3) == "true" then
            pos = pos + 4
            return true
        elseif text:sub(pos, pos + 4) == "false" then
            pos = pos + 5
            return false
        elseif text:sub(pos, pos + 3) == "null" then
            pos = pos + 4
            return J.null
        else
            local num = text:match("^-?%d+%.?%d*[eE]?[+-]?%d*", pos)
            if not num or num == "" then error("unexpected character") end
            pos = pos + #num
            return tonumber(num) or error("bad number")
        end
    end

    local ok, res = pcall(function()
        local v = value(0)
        skip()
        if pos <= len then error("trailing text") end
        return v
    end)
    if not ok then return nil, tostring(res) end
    if res == J.null then return nil end
    return res
end

local function escape(s)
    return (s:gsub('[%c"\\]', function(c)
        if c == '"' then return '\\"' end
        if c == "\\" then return "\\\\" end
        if c == "\n" then return "\\n" end
        return " "
    end))
end

--- Encodes plain data. A table is an array when it has no string keys and a 1..n sequence.
function J.encode(v)
    local t = type(v)
    if v == J.null or v == nil then return "null" end
    if t == "string" then return '"' .. escape(v) .. '"' end
    if t == "number" then
        if v == math.floor(v) and math.abs(v) < 2 ^ 53 then return string.format("%d", v) end
        return string.format("%.14g", v)
    end
    if t == "boolean" then return v and "true" or "false" end
    if t == "table" then
        local n = #v
        local count = 0
        for _k in pairs(v) do count = count + 1 end
        if count == n then
            local parts = {}
            for i = 1, n do parts[i] = J.encode(v[i]) end
            return "[" .. table.concat(parts, ",") .. "]"
        end
        local keys = {}
        for k in pairs(v) do keys[#keys + 1] = tostring(k) end
        table.sort(keys)
        local parts = {}
        for _i, k in ipairs(keys) do parts[#parts + 1] = '"' .. escape(k) .. '":' .. J.encode(v[k]) end
        return "{" .. table.concat(parts, ",") .. "}"
    end
    return "null"
end

return J
