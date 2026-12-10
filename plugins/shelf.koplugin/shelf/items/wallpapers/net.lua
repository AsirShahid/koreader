--[[--
Wallpapers: the download. The pack is fetched in 128 KB ranges, one per tick of the UI, so the screen can
show a progress bar and the Stop button keeps working. A partial file (<pack>.part) is kept and the next
try carries on from where it stopped. GitHub answers with a redirect to a signed address; the final
address is remembered between ranges and looked up again if it stops working.

    local dl = Net.new(url, "/path/wallpapers.dat")
    repeat local state, err = dl:step() until state ~= "more"     -- "done" or nil, err
    dl.have, dl.total                                              -- progress in bytes
]]

local lfs = require("libs/libkoreader-lfs")
local socket = require("socket")
local http = require("socket.http")
local socketutil = require("socketutil")
local url_lib = require("socket.url")

local Net = {}
Net.__index = Net

Net.CHUNK = 128 * 1024
local USER_AGENT = "KOReader-CrossPlay-Wallpapers"

local function describe(code, status)
    local why = socketutil.describe_error(code, 15, 60)
    if why then return why end
    if code == 404 then return "The wallpapers are not on the server yet." end
    if type(code) == "number" then return "The server answered with error " .. code .. "." end
    return tostring(status or code or "No network connection.")
end

local rangedPlain

--- One ranged GET with redirects followed by hand. Returns body, headers, final_url or nil, reason.
-- Logged by the CrossPlay download meter (quietly when quick); the screen shows its own progress.
local function ranged(url, first, last)
    return require("shelf/lib/netmeter").track("WALLPAPER", url, function() return rangedPlain(url, first, last) end,
        { quiet = true })
end

rangedPlain = function(url, first, last)
    local current = url
    for _hop = 0, 5 do
        local sink = {}
        socketutil:set_timeout(15, 60)
        local code, headers, status = socket.skip(1, http.request{
            url = current,
            method = "GET",
            redirect = false,
            headers = {
                ["Range"] = string.format("bytes=%d-%d", first, last),
                ["Accept-Encoding"] = "identity",
                ["User-Agent"] = USER_AGENT,
            },
            sink = socketutil.table_sink(sink),
        })
        socketutil:reset_timeout()
        if (code == 301 or code == 302 or code == 303 or code == 307 or code == 308) and headers and headers.location then
            local nxt = url_lib.absolute(current, headers.location)
            if current:match("^https://") and not nxt:match("^https://") then
                return nil, "The server tried to send the download over an insecure link.", code
            end
            current = nxt
        elseif code == 200 or code == 206 then
            return table.concat(sink), headers, current, code
        else
            return nil, describe(code, status), code
        end
    end
    return nil, "Too many redirects."
end
Net._ranged = ranged

function Net.new(url, dest)
    local self = setmetatable({}, Net)
    self.url = url
    self.dest = dest
    self.part = dest .. ".part"
    self.final_url = nil
    self.total = nil
    self.have = lfs.attributes(self.part, "size") or 0
    return self
end

function Net:restart()
    os.remove(self.part)
    self.have = 0
    self.total = nil
end

--- Fetches the next range. Returns "more", "done", or nil plus a reason.
function Net:step()
    if self.total and self.have >= self.total then return self:finish() end
    local first = self.have
    local last = first + Net.CHUNK - 1
    if self.total then last = math.min(last, self.total - 1) end

    local body, headers, final, code = ranged(self.final_url or self.url, first, last)
    if not body and self.final_url and (code == 400 or code == 401 or code == 403) then
        -- the signed address expired: start again from the original one
        self.final_url = nil
        body, headers, final, code = ranged(self.url, first, last)
    end
    if not body then
        -- 416: the partial file is longer than the real one; start over once
        if code == 416 and first > 0 then
            self:restart()
            return "more"
        end
        return nil, headers
    end
    self.final_url = final

    local range = headers and headers["content-range"]
    local total = range and tonumber(range:match("/(%d+)%s*$"))
    if code == 200 then
        -- The server ignored the range and sent everything.
        total = #body
        local out = io.open(self.part, "wb")
        if not out then return nil, "The card would not take the file." end
        out:write(body)
        out:close()
        self.have, self.total = #body, total
        return self:finish()
    end
    if total then self.total = total end
    local out = io.open(self.part, first == 0 and "wb" or "ab")
    if not out then return nil, "The card would not take the file." end
    local ok = out:write(body)
    out:close()
    if not ok then return nil, "The card is full or would not take the file." end
    self.have = first + #body
    if #body == 0 then return nil, "The server sent nothing." end
    if self.total and self.have >= self.total then return self:finish() end
    return "more"
end

function Net:finish()
    local size = lfs.attributes(self.part, "size")
    if self.total and size ~= self.total then
        self:restart()
        return nil, "The download came out the wrong size. Try again."
    end
    os.remove(self.dest)
    local ok, err = os.rename(self.part, self.dest)
    if not ok then return nil, "Could not save the download: " .. tostring(err) end
    return "done"
end

return Net
