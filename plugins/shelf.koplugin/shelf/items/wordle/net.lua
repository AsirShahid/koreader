--[[--
Small HTTP helpers for this item (copied per item so each item folder stands alone).
Plain GET to a string or to a file (via <dest>.part, renamed when whole). GitHub release assets
redirect to another host, so redirects are followed by hand (https to http is refused).
Everything returns `result` or `nil, message`, never raises.
]]

local ltn12 = require("ltn12")
local socket = require("socket")
local http = require("socket.http")
local socketutil = require("socketutil")
local url_lib = require("socket.url")

local Net = { user_agent = "KOReader-Shelf/1.0" }

local BLOCK_TIMEOUT = 15
local TOTAL_TIMEOUT = 120

local function describe(code, status, block, total)
    local why = socketutil.describe_error(code, block, total)
    if why then return why end
    if type(code) == "number" then
        if code == 404 then return "not found on the server (404)" end
        return status or ("HTTP " .. code)
    end
    return tostring(code or status or "no network connection")
end

--- One GET with manual redirects. `make_sink` returns a fresh ltn12 sink per hop.
-- @return code, status
local function request(target, make_sink, block, total)
    local current = target
    for _hop = 0, 5 do
        local code, headers, status = socket.skip(1, http.request{
            url = current,
            method = "GET",
            headers = { ["User-Agent"] = Net.user_agent, ["Accept-Encoding"] = "identity" },
            sink = make_sink(),
            redirect = false,
        })
        if (code == 301 or code == 302 or code == 303 or code == 307 or code == 308) and headers and headers.location then
            local nxt = headers.location:match("^https?://") and headers.location or url_lib.absolute(current, headers.location)
            if current:match("^https://") and not nxt:match("^https://") then
                return "redirect to an insecure address refused"
            end
            current = nxt
        else
            return code, status
        end
    end
    return "too many redirects"
end

--- GET a URL into a string, behind the CrossPlay download meter when run from GameScreen:think.
function Net.get(target, block, total)
    return require("shelf/lib/netmeter").offload(function() return Net.plainGet(target, block, total) end, {
        tag = "SHELF", url = target, title = require("gettext")("Downloading"), detail = target:match("^%a+://([^/]+)"),
    })
end

function Net.plainGet(target, block, total)
    block, total = block or BLOCK_TIMEOUT, total or TOTAL_TIMEOUT
    local chunks
    socketutil:set_timeout(block, total)
    local ok, code, status = pcall(request, target, function()
        chunks = {}
        return socketutil.table_sink(chunks)
    end)
    socketutil:reset_timeout()
    if not ok then return nil, "network error: " .. tostring(code) end
    if code ~= 200 then return nil, describe(code, status, block, total), code end
    return table.concat(chunks), nil, code
end

--- GET a URL into `dest` through dest .. ".part". `progress(bytes)` is called as data arrives when it runs
-- in place; behind the CrossPlay download meter (from GameScreen:think) the meter shows it instead.
-- @return bytes written, or nil and a message
function Net.download(target, dest, progress, block, total)
    return require("shelf/lib/netmeter").offload(function()
        return Net.plainDownload(target, dest, progress, block, total)
    end, { tag = "SHELF", url = target, title = require("gettext")("Downloading"), detail = target:match("^%a+://([^/]+)") })
end

function Net.plainDownload(target, dest, progress, block, total)
    block, total = block or 30, total or 900
    local part = dest .. ".part"
    os.remove(part)
    local written = 0
    local fh
    local function make_sink()
        if fh then fh:close() end
        written = 0
        local err
        fh, err = io.open(part, "wb")
        if not fh then return ltn12.sink.error(err) end
        return function(chunk, serr)
            if not chunk then return 1 end
            local ok, werr = fh:write(chunk)
            if not ok then return nil, werr end
            written = written + #chunk
            if progress then progress(written) end
            return 1
        end
    end
    socketutil:set_timeout(block, total)
    local ok, code, status = pcall(request, target, make_sink)
    socketutil:reset_timeout()
    if fh then fh:close() end
    if not ok then os.remove(part) return nil, "network error: " .. tostring(code) end
    if code ~= 200 then
        os.remove(part)
        return nil, describe(code, status, block, total)
    end
    os.remove(dest)
    if not os.rename(part, dest) then
        os.remove(part)
        return nil, "could not save the file"
    end
    return written
end

return Net
