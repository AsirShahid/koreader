--[[--
HTTP for Hacker News: one GET with timeouts, redirects, an optional size cap and an optional streaming
callback. Returns data or nil plus a short, readable reason. Never raises.

    local Net = require("shelf/items/hackernews/net")
    local body, err = Net.get(url)
    local body, err, info = Net.get(url, { max_bytes = 96 * 1024 })   -- info.truncated when cut at the cap
    local ok, err = Net.get(url, { on_chunk = function(chunk) return true end })  -- streaming; return false to stop
]]

local ltn12 = require("ltn12")
local socket = require("socket")
local http = require("socket.http")
local socketutil = require("socketutil")
local logger = require("logger")

local Net = {
    user_agent = "KOReader-Shelf-HackerNews/1.0",
    BLOCK_TIMEOUT = 10,
    TOTAL_TIMEOUT = 40,
}

--- A short reason for a failed request, in plain English.
function Net.describe(code, status)
    if code == nil then return "no network connection" end
    if type(code) == "number" then
        if code == 429 then return "the server asked us to slow down (429), try again in a minute" end
        if code == 404 then return "not found (404)" end
        if code >= 500 then return "the server had a problem (" .. code .. ")" end
        return status or ("HTTP error " .. code)
    end
    local why = socketutil.describe_error(code, Net.BLOCK_TIMEOUT, Net.TOTAL_TIMEOUT)
    return why or tostring(code)
end

local plainGet

--- One GET. Behind the CrossPlay download meter when run from GameScreen:think; streaming (on_chunk)
-- stays in place, since its callback has to run here.
function Net.get(url, opts)
    opts = opts or {}
    return require("shelf/lib/netmeter").offload(function() return plainGet(url, opts) end, {
        tag = "HN", url = url, title = require("gettext")("Hacker News"), detail = url:match("^%a+://([^/]+)"),
        in_place = opts.on_chunk ~= nil,
    })
end

plainGet = function(url, opts)
    local parts, size = {}, 0
    local stopped
    local function sink(chunk)
        if chunk == nil or chunk == "" then return 1 end
        size = size + #chunk
        if opts.max_bytes and size > opts.max_bytes then
            stopped = "cap"
            return nil, "over the size cap"
        end
        if opts.on_chunk then
            if opts.on_chunk(chunk) == false then
                stopped = "stopped"
                return nil, "stopped"
            end
        else
            parts[#parts + 1] = chunk
        end
        return 1
    end
    socketutil:set_timeout(opts.block_timeout or Net.BLOCK_TIMEOUT, opts.total_timeout or Net.TOTAL_TIMEOUT)
    local ok, code, headers, status = pcall(function()
        return socket.skip(1, http.request{
            url = url,
            method = "GET",
            headers = { ["User-Agent"] = Net.user_agent, ["Accept-Encoding"] = "identity" },
            sink = sink,
        })
    end)
    socketutil:reset_timeout()
    if not ok then
        logger.warn("HN net: request raised", url, code)
        return nil, "no network connection"
    end
    if stopped == "cap" then
        -- Bounded on purpose: an over-long article is cut, not failed (as in the C++).
        if opts.on_chunk then return true, nil, { truncated = true } end
        return table.concat(parts), nil, { truncated = true }
    end
    if stopped == "stopped" then return nil, "stopped" end
    if headers == nil then
        logger.warn("HN net: request failed", url, code, status)
        return nil, Net.describe(code, status)
    end
    if code ~= 200 then
        logger.warn("HN net: bad status", url, code)
        return nil, Net.describe(code, status)
    end
    if opts.on_chunk then return true, nil, {} end
    return table.concat(parts), nil, {}
end

return Net
