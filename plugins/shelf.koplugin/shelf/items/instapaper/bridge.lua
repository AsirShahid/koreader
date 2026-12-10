--[[--
Instapaper: the device half of the read-later bridge (https://read.ma-r-s.com). Port of
InstapaperSync.cpp and the part of BridgeHttp.cpp it uses.

The route needs no secret in the client: the device pairs with a short code that the owner types (or
scans) on read.ma-r-s.com after signing in there, receives its own device token, and every later call
carries that token as a bearer. The Instapaper OAuth consumer key lives on the bridge server.

Every failure fills `message` with a sentence the screen shows as is. All calls block (callers show a
"working" screen first). Pure transport: no UI.
]]

local Core = require("shelf/items/instapaper/core")
local ltn12 = require("ltn12")
local rapidjson = require("rapidjson")
local socket = require("socket")
local http = require("socket.http")
local socketutil = require("socketutil")

local Bridge = {}
Bridge.__index = Bridge

Bridge.HOST = "read.ma-r-s.com"
Bridge.USER_AGENT = "KOReader-CrossPlay-Instapaper"

--- opts.base overrides the base URL (tests point it at a local fake bridge).
function Bridge.new(opts)
    opts = opts or {}
    return setmetatable({
        base = opts.base or os.getenv("READ_BRIDGE_URL") or ("https://" .. Bridge.HOST),
        unpaired = false,
    }, Bridge)
end

function Bridge:pairUrl(code)
    return "https://" .. Bridge.HOST .. "/pair#" .. code
end

local function decode(s)
    if type(s) ~= "string" or s == "" then return nil end
    local ok, v = pcall(rapidjson.decode, s)
    if ok and type(v) == "table" then return v end
    return nil
end

local function str(v) return type(v) == "string" and v or nil end
local function num(v, default) return type(v) == "number" and v or default end

--- One request. Returns the HTTP status (0 on a transport failure), the body, and a message.
function Bridge:request(method, path, token, body)
    return require("shelf/lib/netmeter").track("INSTAPAPER", self.base .. path, function()
        return self:plainRequest(method, path, token, body)
    end, { outcome = function(t, status)
        if status == 0 then return "no answer" end
        if type(status) == "number" and status >= 200 and status < 300 then return "complete" end
        return "failed (" .. tostring(status) .. ")"
    end })
end

function Bridge:plainRequest(method, path, token, body)
    local sink = {}
    local headers = { ["User-Agent"] = Bridge.USER_AGENT, ["Accept"] = "application/json" }
    if token and token ~= "" then headers["Authorization"] = "Bearer " .. token end
    local req = { url = self.base .. path, method = method, headers = headers, sink = ltn12.sink.table(sink) }
    if body then
        headers["Content-Type"] = "application/json"
        headers["Content-Length"] = tostring(#body)
        req.source = ltn12.source.string(body)
    elseif method == "POST" then
        headers["Content-Length"] = "0"
    end
    socketutil:set_timeout(15, 40)
    local code, _, status = socket.skip(1, http.request(req))
    socketutil:reset_timeout()
    if type(code) ~= "number" then
        return 0, "", "Could not reach the sync service. Check Wi-Fi and try again."
    end
    return code, table.concat(sink), nil
end

local function serverError(response)
    local d = decode(response)
    return d and str(d.error) or nil
end

local function refusedForToken(self, status)
    if status ~= 401 then return false end
    self.unpaired = true
    return true, "This reader was unpaired. Pair it again to keep reading."
end

-- Pairing --------------------------------------------------------------------

--- Returns { code, poll_token } or nil, message.
function Bridge:pairStart()
    local status, response, message = self:request("POST", "/api/pair/start", nil, nil)
    if status == 0 then return nil, message end
    if status ~= 200 then
        return nil, serverError(response) or "The service refused. Try again in a few minutes."
    end
    local d = decode(response)
    if not d or not str(d.code) then return nil, "The service answered something unexpected." end
    return { code = d.code, poll_token = str(d.pollToken) or "" }
end

--- 1 delivered (username, token), 0 still pending, -1 failed or expired (message).
function Bridge:pairPoll(poll_token)
    local status, response, message = self:request("GET", "/api/pair/poll?pollToken=" .. poll_token, nil, nil)
    if status == 0 then return -1, nil, nil, message end
    if status == 410 then
        return -1, nil, nil, serverError(response) or "That code expired. Start again for a fresh one."
    end
    local d = decode(response)
    if not d then return -1, nil, nil, "The service answered something unexpected." end
    if d.pending == true then return 0 end
    if not str(d.deviceToken) then return -1, nil, nil, "The service answered something unexpected." end
    return 1, str(d.username) or "", d.deviceToken
end

--- Best-effort hygiene: a poll token kills the pending code, a device token revokes a registration.
function Bridge:pairAbandon(poll_token, device_token)
    local parts = {}
    if poll_token and poll_token ~= "" then parts[#parts + 1] = '"pollToken":"' .. poll_token:gsub("[^%w%-_]", "") .. '"' end
    if device_token and device_token ~= "" then parts[#parts + 1] = '"deviceToken":"' .. device_token:gsub('[^%w%-_]', "") .. '"' end
    self:request("POST", "/api/pair/abandon", nil, "{" .. table.concat(parts, ",") .. "}")
end

-- Syncing --------------------------------------------------------------------

--- `have` = articles whose text is on the card, `archive` = ids to archive. Returns job id or nil, message.
function Bridge:syncStart(token, have, archive)
    self.unpaired = false
    local items = {}
    for _i, a in ipairs(have) do
        local e = string.format('{"id":%d,"hash":"%s"', a.id, Core.sanitizeToken(a.hash))
        -- Progress rides here or not at all: no timestamp means "no opinion".
        if a.progress > 0 and (a.progress_at or 0) > 0 then
            e = e .. string.format(',"progress":%.4f,"progressAt":%d', a.progress, a.progress_at)
        end
        items[#items + 1] = e .. "}"
    end
    local ids = {}
    for _i, id in ipairs(archive) do ids[#ids + 1] = string.format("%d", id) end
    local body = '{"have":[' .. table.concat(items, ",") .. '],"archive":[' .. table.concat(ids, ",") .. "]}"
    local status, response, message = self:request("POST", "/api/sync", token, body)
    if status == 0 then return nil, message end
    local refused, why = refusedForToken(self, status)
    if refused then return nil, why end
    if status ~= 200 then return nil, serverError(response) or "The service could not start a sync." end
    local d = decode(response)
    if not d or not str(d.job) then return nil, "The service answered something unexpected." end
    return d.job
end

--- Returns "running" | "queued" | "done" | "error" | "" (transport failure), summary (when done), message.
function Bridge:syncStatus(token, job)
    local status, response, message = self:request("GET", "/api/sync/status?job=" .. job, token, nil)
    if status == 0 then return "", nil, message end
    local refused, why = refusedForToken(self, status)
    if refused then return "error", nil, why end
    if status ~= 200 then
        return "error", nil, serverError(response) or "The service stopped answering about this sync."
    end
    local d = decode(response)
    if not d or not str(d.status) then return "error", nil, "The service answered something unexpected." end
    if d.status ~= "done" then return d.status, nil, str(d.message) or "" end

    local s = type(d.summary) == "table" and d.summary or {}
    local out = { articles = {}, delete_ids = {}, archived = {}, failed = 0, first_failure = "", withheld = 0 }
    for _i, item in ipairs(type(s.articles) == "table" and s.articles or {}) do
        local id = num(item.id, 0)
        if id ~= 0 then
            local raw_hash, raw_sha = str(item.hash) or "", str(item.sha) or ""
            local a = {
                id = math.floor(id),
                hash = Core.sanitizeToken(raw_hash),
                sha = Core.sanitizeToken(raw_sha),
                title = Core.sanitizeField(str(item.title) or ""),
                domain = Core.sanitizeField(str(item.domain) or ""),
                saved_at = math.floor(num(item.savedAt, 0)),
                words = math.floor(num(item.words, 0)),
                minutes = math.floor(num(item.minutes, 0)),
                progress = Core.clampProgress(item.progress),
                progress_at = math.floor(num(item.progressAt, 0)),
                renderable = item.renderable ~= false,
                -- Neither flag is the server's to set.
                progress_dirty = false,
                archive_pending = false,
            }
            out.articles[#out.articles + 1] = { article = a, bytes = math.floor(num(item.bytes, 0)) }
        end
    end
    for _i, id in ipairs(type(s.deleteIds) == "table" and s.deleteIds or {}) do
        if type(id) == "number" then out.delete_ids[#out.delete_ids + 1] = math.floor(id) end
    end
    for _i, id in ipairs(type(s.archived) == "table" and s.archived or {}) do
        if type(id) == "number" then out.archived[#out.archived + 1] = math.floor(id) end
    end
    for _i, item in ipairs(type(s.failed) == "table" and s.failed or {}) do
        out.failed = out.failed + 1
        if out.first_failure == "" and type(item) == "table" then out.first_failure = str(item.why) or "" end
    end
    out.withheld = math.floor(num(s.withheld, 0))
    return "done", out
end

--- The articles of a summary, as the merge wants them.
function Bridge.deliveredArticles(summary)
    local out = {}
    for _i, d in ipairs(summary.articles) do out[#out + 1] = d.article end
    return out
end

function Bridge.deliveredBytes(summary, id)
    for _i, d in ipairs(summary.articles) do
        if d.article.id == id then return d.bytes end
    end
    return 0
end

--- Downloads one article to `part_path`. The delivered byte count is the only proof a file arrived whole,
-- so a download with no size is refused. Returns true or false, message.
function Bridge:downloadToPart(token, article, expected_bytes, part_path)
    if (expected_bytes or 0) <= 0 then
        return false, "The service did not say how big that article is."
    end
    local path = string.format("/api/article/%d/%s", article.id, Core.sanitizeToken(article.hash))
    local fh = io.open(part_path, "wb")
    if not fh then return false, "Could not write to the card." end
    local headers = { ["User-Agent"] = Bridge.USER_AGENT, ["Authorization"] = "Bearer " .. token }
    socketutil:set_timeout(15, 60)
    local code = socket.skip(1, http.request{
        url = self.base .. path, method = "GET", headers = headers,
        sink = socketutil.file_sink(fh),
    })
    socketutil:reset_timeout()
    -- file_sink closes the handle itself.
    local f = io.open(part_path, "rb")
    local size = f and f:seek("end") or 0
    if f then f:close() end
    if code ~= 200 or size ~= expected_bytes then
        os.remove(part_path)
        return false, "An article did not arrive whole. Try syncing again."
    end
    return true
end

return Bridge
