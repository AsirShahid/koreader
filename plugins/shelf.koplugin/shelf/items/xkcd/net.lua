--[[--
HTTP for xkcd: small GETs (JSON, pictures) and resumable ranged downloads for the offline pack.
Everything returns data or nil plus a short reason. Never raises.

    local body, err = Net.get(url, { max_bytes = 8 * 1024 * 1024 })
    local ok, info = Net.range(url, dest_path, from, to)   -- appends bytes [from, to] to dest_path
        -- ok true: info = { got, total, complete }; ok nil: info = reason (string)
]]

local ltn12 = require("ltn12")
local socket = require("socket")
local http = require("socket.http")
local socketutil = require("socketutil")
local url_lib = require("socket.url")
local logger = require("logger")

local Net = {
    user_agent = "KOReader-Shelf-xkcd/1.0",
    BLOCK_TIMEOUT = 15,
    TOTAL_TIMEOUT = 60,
}

function Net.describe(code, status)
    if code == nil then return "no network connection" end
    if type(code) == "number" then
        if code == 404 then return "not found (404)" end
        if code == 429 then return "the server asked us to slow down (429)" end
        if code >= 500 then return "the server had a problem (" .. code .. ")" end
        return status or ("HTTP error " .. code)
    end
    return socketutil.describe_error(code, Net.BLOCK_TIMEOUT, Net.TOTAL_TIMEOUT) or tostring(code)
end

local plainGet

--- A small GET into memory, behind the CrossPlay download meter when run from GameScreen:think.
function Net.get(url, opts)
    opts = opts or {}
    return require("shelf/lib/netmeter").offload(function() return plainGet(url, opts) end, {
        tag = "XKCD", url = url, title = "xkcd", detail = url:match("^%a+://([^/]+)"),
    })
end

plainGet = function(url, opts)
    local parts, size = {}, 0
    local capped
    local function sink(chunk)
        if chunk == nil or chunk == "" then return 1 end
        size = size + #chunk
        if opts.max_bytes and size > opts.max_bytes then
            capped = true
            return nil, "over the size cap"
        end
        parts[#parts + 1] = chunk
        return 1
    end
    socketutil:set_timeout(opts.block_timeout or Net.BLOCK_TIMEOUT, opts.total_timeout or Net.TOTAL_TIMEOUT)
    local ok, code, headers, status = pcall(function()
        return socket.skip(1, http.request{
            url = url, method = "GET", sink = sink,
            headers = { ["User-Agent"] = Net.user_agent, ["Accept-Encoding"] = "identity" },
        })
    end)
    socketutil:reset_timeout()
    if not ok then return nil, "no network connection" end
    if capped then return nil, "that file is too big" end
    if headers == nil then
        logger.warn("xkcd net: request failed", url, code)
        return nil, Net.describe(code, status)
    end
    if code ~= 200 then
        logger.warn("xkcd net: bad status", url, code)
        return nil, Net.describe(code, status)
    end
    return table.concat(parts)
end

--[[--
One ranged GET, appended to `dest`. Redirects are followed by hand (GitHub sends assets to another host)
keeping the Range header. A server that ignores Range and answers 200 with the whole file is accepted only
when starting from byte 0.
]]
local plainRange

--- One chunk of the pack. The pack screen shows its own progress; this is logged (quietly when quick).
function Net.range(url, dest, from, to)
    return require("shelf/lib/netmeter").track("XKCD", url, function() return plainRange(url, dest, from, to) end,
        { quiet = true })
end

plainRange = function(url, dest, from, to)
    local current = url
    local code, headers, status, body
    for _hop = 0, 5 do
        local parts = {}
        socketutil:set_timeout(30, 240)
        local ok, c, h, s = pcall(function()
            return socket.skip(1, http.request{
                url = current, method = "GET", redirect = false,
                sink = socketutil.table_sink(parts),
                headers = { ["User-Agent"] = Net.user_agent, ["Accept-Encoding"] = "identity",
                    ["Range"] = string.format("bytes=%d-%d", from, to) },
            })
        end)
        socketutil:reset_timeout()
        if not ok then return nil, "no network connection" end
        code, headers, status, body = c, h, s, table.concat(parts)
        if (code == 301 or code == 302 or code == 303 or code == 307 or code == 308) and headers and headers.location then
            local nxt = url_lib.absolute(current, headers.location)
            if current:match("^https://") and not nxt:match("^https://") then return nil, "redirect to an insecure address refused" end
            current = nxt
        else
            break
        end
    end
    if headers == nil then return nil, Net.describe(code, status) end
    if code == 416 then
        -- Range not satisfiable: what is on disk already is everything.
        return true, { got = 0, total = from, complete = true }
    end
    if code ~= 206 and code ~= 200 then return nil, Net.describe(code, status) end
    local total
    local mode = "ab"
    if code == 206 then
        local first, last, t = require("shelf/items/xkcd/core").parseContentRange(headers["content-range"])
        if not first or first ~= from then return nil, "the server sent the wrong part of the file" end
        total = t
        if #body ~= last - first + 1 then return nil, "the download was cut short" end
    else
        if from ~= 0 then return nil, "the server cannot resume downloads" end
        total = #body
        mode = "wb"
    end
    local f, err = io.open(dest, mode)
    if not f then return nil, "cannot write " .. tostring(err) end
    local wrote = f:write(body)
    f:close()
    if not wrote then return nil, "the storage is full or cannot be written" end
    return true, { got = #body, total = total, complete = from + #body >= total }
end

return Net
