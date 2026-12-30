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

local Net = {}

--- The User-Agent CrossPlay sends. A colour screen adds " (screen=color)" (0.5.27, for the Kobo Libra Colour):
-- reader-inbox then serves the colour editions of the AMBOSS books. A grayscale reader such as the Verta sends
-- exactly what it sent before. Reads the device KOReader has already loaded and never loads one itself.
-- @param device optional device table (tests); default package.loaded["device"]
function Net.userAgent(device)
    if device == nil then device = package.loaded["device"] end
    local colour = false
    if type(device) == "table" and type(device.hasColorScreen) == "function" then
        local ok, has = pcall(device.hasColorScreen, device)
        colour = ok and has == true
    end
    return "KOReader-CrossPlay/" .. VERSION .. (colour and " (screen=color)" or "")
end

Net.user_agent = Net.userAgent()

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
-- `limits` (optional): { block = s, total = s, connect = s } in place of KOReader's 10 s per wait and 30 s in
-- all; see Net.SLOW_LIST. On a failure the third value says how it failed: { timeout = bool, connected = bool }
-- (`connected` only with `limits`: whether a connection came up before the request failed).
-- @treturn table|nil decoded body, or nil plus an error string and that table
function Net.getJSON(target, headers, tag, limits)
    return Meter.track(tag or "JSON", target, function() return Net.getJSONUntracked(target, headers, limits) end)
end

--- Limits for the two lists a sync cannot do without, whose answer the server may need a while for (the book
-- list: it hashes new files inside the request; the lecture plan: 300 KB over a weak link). 30 s for each wait
-- once the connection is up and 90 s in all, where every other JSON request has 10 s and 30 s. Getting the
-- connection keeps its 10 s, so a network that is down is reported as fast as before (Asir, Dec 23, about the
-- 10 s: "Maybe increase it then?").
Net.SLOW_LIST = { block = 30, total = 90, connect = 10 }

local function timedOut(code)
    return code == socketutil.TIMEOUT_CODE or code == socketutil.SSL_WANTREAD_CODE
        or code == socketutil.SSL_WANTWRITE_CODE or code == socketutil.SINK_TIMEOUT_CODE
end

local function pack(...) return { n = select("#", ...), ... } end

--- For the length of one request: socket.http's open gets `connect` seconds for the connection (TCP, and TLS
-- for https), and the connection it returns goes on with `block` for every later wait. LuaSocket reads one
-- constant for both (http.TIMEOUT, in open; LuaSec's https.TIMEOUT for the handshake), so the constant is
-- changed while open runs and put back before open returns. `state.connected` becomes true once a connection
-- is up. Wraps whatever open is in place (the download meter's), and returns the function that puts it back.
local function limitConnect(connect, block, state)
    local prev_open = http.open
    local okh, https = pcall(require, "ssl.https")
    if not okh or type(https) ~= "table" then https = nil end
    http.open = function(host, port, create)
        local keep_http, keep_https = http.TIMEOUT, https and https.TIMEOUT
        http.TIMEOUT = connect
        if https then https.TIMEOUT = connect end
        local res = pack(pcall(prev_open, host, port, create))
        http.TIMEOUT = keep_http
        if https then https.TIMEOUT = keep_https end
        -- LuaSocket's own error value, passed on untouched: its protect() around the request reads it.
        if not res[1] then error(res[2], 0) end
        state.connected = true
        local handle = res[2]
        if type(handle) == "table" and handle.c then
            pcall(function() handle.c:settimeout(block) end)
        end
        return unpack(res, 2, res.n)
    end
    return function() http.open = prev_open end
end

function Net.getJSONUntracked(target, headers, limits)
    local sink = {}
    local h = { ["User-Agent"] = Net.user_agent, ["Accept"] = "application/json" }
    for k, v in pairs(headers or {}) do h[k] = v end
    limits = type(limits) == "table" and limits or nil
    local block_timeout, total_timeout = socketutil:set_timeout(
        limits and tonumber(limits.block) or socketutil.LARGE_BLOCK_TIMEOUT,
        limits and tonumber(limits.total) or socketutil.LARGE_TOTAL_TIMEOUT)
    local connect_timeout = limits and tonumber(limits.connect) or nil
    local state = {}
    local restore = connect_timeout and limitConnect(connect_timeout, block_timeout, state) or nil
    local ok, code, _, status = pcall(request, {
        url = target,
        method = "GET",
        headers = h,
        sink = socketutil.table_sink(sink),
        sink_factory = function() sink = {} return socketutil.table_sink(sink) end,
    })
    if restore then restore() end
    socketutil:reset_timeout()
    if not ok then error(code, 0) end
    -- Whether a connection came up; only known when the connection had a limit of its own.
    local connected = nil
    if restore then connected = state.connected and true or false end
    if code ~= 200 then
        -- The limit named in the text is the one that ran out: the connection's, when none came up.
        local waited = (connected == false) and connect_timeout or block_timeout
        return nil, Net.describe(code, status, waited, total_timeout), { timeout = timedOut(code), connected = connected }
    end
    local body = table.concat(sink)
    local ok_json, decoded = pcall(rapidjson.decode, body)
    if not ok_json or type(decoded) ~= "table" then
        return nil, "the server sent something that is not JSON", { timeout = false, connected = connected }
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
