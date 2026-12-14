--[[--
Small HTTP helpers for the CrossPlay plugin.

Everything here is safe to call inside a Trapper subprocess: no UI, no settings writes.
]]

local http = require("socket.http")
local lfs = require("libs/libkoreader-lfs")
local ltn12 = require("ltn12")
local rapidjson = require("rapidjson")
local sha2 = require("ffi/sha2")
local socket = require("socket")
local socketutil = require("socketutil")
local url = require("socket.url")

local Meter = require("crossplay_meter")
local VERSION = require("crossplay_version")

local Net = {
    user_agent = "KOReader-CrossPlay/" .. VERSION,
}

--- Resolves a possibly relative URL against a base URL.
function Net.absolute(base, ref)
    if ref:match("^https?://") then return ref end
    return url.absolute(base, ref)
end

--- A short, readable reason for a failed request.
function Net.describe(code, status, block_timeout, total_timeout)
    local why = socketutil.describe_error(code, block_timeout, total_timeout)
    if why then return why end
    if type(code) == "number" then
        if code == 401 or code == 403 then return "the server refused the login (" .. code .. ")" end
        if code == 404 then return "not found on the server (404)" end
        return status or ("HTTP " .. code)
    end
    return tostring(code or status or "network unreachable")
end

--- One request with manual redirect handling (GitHub assets redirect across hosts).
-- @treturn number|string code, table headers, string status
local function request(req, max_redirects)
    max_redirects = max_redirects or 5
    local current = req.url
    for _ = 0, max_redirects do
        req.url = current
        req.redirect = false
        local code, headers, status = socket.skip(1, http.request(req))
        if (code == 301 or code == 302 or code == 303 or code == 307 or code == 308) and headers and headers.location then
            local nxt = Net.absolute(current, headers.location)
            if current:match("^https://") and not nxt:match("^https://") then
                return "redirect to an insecure address refused", headers, status
            end
            current = nxt
            -- A file sink was consumed by the redirect body; callers that stream to a file
            -- pass a sink factory so every hop gets a fresh one.
            if req.sink_factory then req.sink = req.sink_factory() end
        else
            return code, headers, status
        end
    end
    return "too many redirects", nil, nil
end

--- GET a URL and decode its JSON body. Tracked by the download meter (crossplay_meter) as `tag`.
-- @treturn table|nil decoded body, or nil plus an error string
function Net.getJSON(target, headers, tag)
    return Meter.track(tag or "JSON", target, function() return Net.getJSONUntracked(target, headers) end)
end

function Net.getJSONUntracked(target, headers)
    local sink = {}
    local h = { ["User-Agent"] = Net.user_agent, ["Accept"] = "application/json" }
    for k, v in pairs(headers or {}) do h[k] = v end
    local block_timeout, total_timeout = socketutil:set_timeout(socketutil.LARGE_BLOCK_TIMEOUT, socketutil.LARGE_TOTAL_TIMEOUT)
    local code, _, status = request({
        url = target,
        method = "GET",
        headers = h,
        sink = socketutil.table_sink(sink),
        sink_factory = function() sink = {} return socketutil.table_sink(sink) end,
    })
    socketutil:reset_timeout()
    if code ~= 200 then
        return nil, Net.describe(code, status, block_timeout, total_timeout)
    end
    local body = table.concat(sink)
    local ok, decoded = pcall(rapidjson.decode, body)
    if not ok or type(decoded) ~= "table" then
        return nil, "the server sent something that is not JSON"
    end
    return decoded
end

--- PUT a JSON body (already encoded) and decode the JSON answer. Short timeouts: this runs after a
-- sync, and a slow server must not hold the reader up.
-- @treturn table|nil decoded body, or nil plus an error string
function Net.putJSON(target, body, headers, tag)
    return Meter.track(tag or "PUT", target, function() return Net.putJSONUntracked(target, body, headers) end)
end

function Net.putJSONUntracked(target, body, headers)
    return Net.sendJSONUntracked("PUT", target, body, headers)
end

--- POST a JSON body (already encoded) and decode the JSON answer. On an HTTP error the status code comes third,
-- so a caller can tell a refusal of one item (409, 413) from a server that is down.
-- @treturn table|nil decoded body, or nil plus an error string and the HTTP code
function Net.postJSON(target, body, headers, tag)
    return Meter.track(tag or "POST", target, function() return Net.postJSONUntracked(target, body, headers) end)
end

function Net.postJSONUntracked(target, body, headers)
    return Net.sendJSONUntracked("POST", target, body, headers)
end

function Net.sendJSONUntracked(method, target, body, headers)
    local sink = {}
    local h = {
        ["User-Agent"] = Net.user_agent,
        ["Accept"] = "application/json",
        ["Content-Type"] = "application/json",
        ["Content-Length"] = tostring(#body),
    }
    for k, v in pairs(headers or {}) do h[k] = v end
    local block_timeout, total_timeout = socketutil:set_timeout(10, 30)
    local code, _, status = socket.skip(1, http.request({
        url = target,
        method = method,
        headers = h,
        source = ltn12.source.string(body),
        sink = socketutil.table_sink(sink),
    }))
    socketutil:reset_timeout()
    if code ~= 200 then
        return nil, Net.describe(code, status, block_timeout, total_timeout), tonumber(code)
    end
    local ok, decoded = pcall(rapidjson.decode, table.concat(sink))
    if not ok or type(decoded) ~= "table" then
        return nil, "the server sent something that is not JSON"
    end
    return decoded
end

--- Stream a URL to a file through <dest>.part, then rename. Checks the size (and sha256 when given)
-- before replacing dest. Tracked by the download meter as `tag`, with the expected size for its bar.
-- @treturn boolean ok, string|nil error, string|nil actual_sha256
function Net.download(target, dest, headers, expected_bytes, tag, expected_sha256)
    local total = (expected_bytes and expected_bytes > 0) and expected_bytes or nil
    return Meter.track(tag or "FILE", target, function()
        return Net.downloadUntracked(target, dest, headers, expected_bytes, expected_sha256)
    end, { total = total })
end

function Net.downloadUntracked(target, dest, headers, expected_bytes, expected_sha256)
    local part = dest .. ".part"
    os.remove(part)
    local want_sha
    if type(expected_sha256) == "string" and #expected_sha256 == 64 and expected_sha256:match("^%x+$") then
        want_sha = expected_sha256:lower()
    end
    local h = { ["User-Agent"] = Net.user_agent, ["Accept-Encoding"] = "identity" }
    for k, v in pairs(headers or {}) do h[k] = v end
    local hasher
    local function sink_factory()
        local fh, err = io.open(part, "wb")
        if not fh then return ltn12.sink.error(err) end
        local file_sink = socketutil.file_sink(fh)
        if not want_sha then return file_sink end
        hasher = sha2.sha256()
        return function(chunk, sink_err)
            if chunk then hasher(chunk) end
            return file_sink(chunk, sink_err)
        end
    end
    -- Books can be tens of MiB: allow a slow link up to 30 minutes per file.
    local block_timeout, total_timeout = socketutil:set_timeout(30, 1800)
    local code, _, status = request({
        url = target,
        method = "GET",
        headers = h,
        sink = sink_factory(),
        sink_factory = sink_factory,
    })
    socketutil:reset_timeout()
    if code ~= 200 then
        os.remove(part)
        return false, Net.describe(code, status, block_timeout, total_timeout)
    end
    local size = lfs.attributes(part, "size")
    if not size then
        return false, "nothing was written"
    end
    if expected_bytes and expected_bytes > 0 and size ~= expected_bytes then
        os.remove(part)
        return false, string.format("incomplete download (%d of %d bytes)", size, expected_bytes)
    end
    local actual_sha
    if want_sha then
        actual_sha = hasher and hasher() or nil
        if actual_sha ~= want_sha then
            os.remove(part)
            return false, "checksum mismatch (file changed or download corrupted)"
        end
    end
    local ok, err = os.rename(part, dest)
    if not ok then
        os.remove(part)
        return false, "could not save the file: " .. tostring(err)
    end
    return true, nil, actual_sha
end

return Net
