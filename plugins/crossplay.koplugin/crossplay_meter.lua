--[[--
The download meter, KOReader half. The X4 firmware's src/network/NetMeter.* is the other half; the log
lines read the same on both so one diagnosis covers both readers.

Every request the fork's plugins make can report here: each connection it opens, the answer, bytes as they
arrive and how it ended. Two things come of it.

  1. A screen waiting on a download can show how much has come and how fast, with a bar when the size is
     known (crossplay_meterui draws it; a Trapper subprocess reports through a small progress file).
  2. Each request leaves lines in KOReader's log (crash.log, which crossplay_devlog sends to the server)
     with what tells a slow link from a slow server from a busy reader: time to the answer and to the
     first byte, connect time, reconnects, gaps in the body, Wi-Fi signal at each end, free memory, and the
     time spent in the caller's own sink. Where crossplay_names.lua is in place, a line says what the
     connect time was: the name lookup (asked for, or kept), TCP to the address, and TLS.

It hooks LuaSocket's http module at the places every socket.http request (http and https) passes through:
http.open (once per connection) and the handle's receivestatusline, receiveheaders and receivebody. The
hooks do nothing unless a request is being tracked (Meter.track), so the rest of KOReader is untouched.

Plain Lua apart from those hooks; the clock, the /proc reader and the log can be swapped for tests.
]]

local Meter = {
    QUICK_MS = 3000,     -- a clean request faster than this logs one line
    STALLED_MS = 3000,   -- nothing for this long reads as "nothing arriving"
    PUBLISH_MS = 400,    -- the progress file is written at most this often
    LONG_GAP_MS = 2000,  -- gaps at least this long are counted
    active = nil,        -- the tracker of the request in hand, if any
    child = nil,         -- set inside a meter subprocess: { path = progress file, total = expected bytes }
    last_http_at = nil,  -- os.time() of the latest in-process socket.http activity (read by WifiSaver)
}

local gettime
do
    local ok, socket = pcall(require, "socket")
    if ok and type(socket) == "table" and type(socket.gettime) == "function" then gettime = socket.gettime end
end

--- Wall-clock milliseconds (shared by parent and subprocess, so the parent can age a child's numbers).
function Meter.clock()
    if gettime then return gettime() * 1000 end
    return os.time() * 1000
end

local function gettext(s)
    local ok, _ = pcall(require, "gettext")
    if ok and type(_) == "function" then return _(s) end
    if ok and type(_) == "table" and getmetatable(_) and getmetatable(_).__call then return _(s) end
    return s
end

function Meter.log(line)
    local ok, logger = pcall(require, "logger")
    if ok and logger and logger.info then
        logger.info(line)
    else
        print(line)
    end
end

function Meter.readFile(path)
    local fh = io.open(path, "r")
    if not fh then return nil end
    local text = fh:read("*a")
    fh:close()
    return text
end

-- Words and numbers -----------------------------------------------------------------------------------

function Meter.formatBytes(n)
    n = tonumber(n) or 0
    if n < 1024 then return string.format("%d B", n) end
    if n < 1024 * 1024 then return string.format("%d KB", math.floor(n / 1024 + 0.5)) end
    return string.format("%.1f MB", n / (1024 * 1024))
end

function Meter.formatRate(bps)
    bps = tonumber(bps) or 0
    if bps < 100 * 1024 then return string.format("%.1f KB/s", bps / 1024) end
    if bps < 1024 * 1024 then return string.format("%d KB/s", math.floor(bps / 1024 + 0.5)) end
    return string.format("%.1f MB/s", bps / (1024 * 1024))
end

function Meter.formatDuration(seconds)
    seconds = math.max(0, math.floor((tonumber(seconds) or 0) + 0.5))
    local h, m, s = math.floor(seconds / 3600), math.floor(seconds / 60) % 60, seconds % 60
    if h > 0 then return string.format("%d:%02d:%02d", h, m, s) end
    return string.format("%d:%02d", m, s)
end

function Meter.hostOf(url)
    return (tostring(url or "")):match("^%a[%w+.%-]*://([^/?#:@]+)") or ""
end

--- Host and path for the log: no scheme, login, query or fragment (a query can hold a token), at most 72.
function Meter.logName(url)
    local rest = tostring(url or ""):gsub("^%a[%w+.%-]*://", ""):gsub("^[^/@]*@", ""):gsub("[?#].*$", "")
    if #rest > 72 then rest = rest:sub(1, 34) .. "..." .. rest:sub(-35) end
    return rest
end

-- The link and the memory -----------------------------------------------------------------------------

--- The first interface in /proc/net/wireless: { iface, link, level (dBm) }, or nil.
function Meter.parseWireless(text)
    for line in tostring(text or ""):gmatch("[^\n]+") do
        local iface, rest = line:match("^%s*([%w_%-%.]+):%s*(.*)$")
        if iface then
            local link, level = rest:match("^%x+%s+([%-%d%.]+)%s+([%-%d%.]+)")
            if link then
                local lvl = tonumber((level:gsub("%.$", "")))
                local lnk = tonumber((link:gsub("%.$", "")))
                -- Some drivers report an unsigned byte (200 for -56 dBm).
                if lvl and lvl > 0 then lvl = lvl - 256 end
                -- The Verta's driver lists eth0 but leaves every field at 0: that is no reading, not 0 dBm.
                if lvl == 0 then lvl = nil end
                if lnk == 0 and lvl == nil then lnk = nil end
                return { iface = iface, link = lnk, level = lvl }
            end
        end
    end
    return nil
end

function Meter.wifi()
    local text = Meter.readFile("/proc/net/wireless")
    return text and Meter.parseWireless(text) or nil
end

function Meter.memAvailableKB()
    local text = Meter.readFile("/proc/meminfo")
    return text and tonumber(text:match("MemAvailable:%s*(%d+)")) or nil
end

--- One phrase for the log when Wi-Fi joins: "wlan0 signal -56 dBm, link 54".
function Meter.describeLink()
    local w = Meter.wifi()
    if not w then return "no wireless stats" end
    if not w.level and not w.link then return w.iface .. " signal unknown (driver gives no reading)" end
    return string.format("%s signal %s dBm, link %s", w.iface, w.level and tostring(w.level) or "?",
        w.link and tostring(w.link) or "?")
end

-- Speed over the last few seconds ---------------------------------------------------------------------

local Window = {}
Window.__index = Window

function Meter.window()
    return setmetatable({ samples = {} }, Window)
end

--- Notes the byte count at `ms`. Called on every look, arriving or not, so the speed falls in a stall.
function Window:note(ms, bytes)
    self.last_ms, self.last_bytes = ms, bytes
    local s = self.samples
    if #s == 0 or ms - s[#s].ms >= 500 then s[#s + 1] = { ms = ms, bytes = bytes } end
    while #s > 1 and ms - s[1].ms > 5000 do table.remove(s, 1) end
end

--- Bytes a second over the window, or nil before there is a second of it.
function Window:rate(ms)
    local oldest = self.samples[1]
    if not oldest then return nil end
    local span = ms - oldest.ms
    if span < 1000 then return nil end
    return math.max(0, (self.last_bytes or oldest.bytes) - oldest.bytes) * 1000 / span
end

-- The progress file a subprocess writes for the screen --------------------------------------------------

-- Line 1 is what the screen needs. Line 2 is the rest of the request's numbers, so that when the screen
-- ends a subprocess (Skip, Stop, Cancel, the budget) it can still write the log lines the subprocess never
-- got to (Meter.revive).
function Meter.encodeProgress(t)
    local function n(x) return x and string.format("%.0f", x) or "-" end
    return string.format("crossplay-meter 1 %d %d %d %s %.0f %.0f %.0f\n", t.bytes or 0, t.total or 0,
        t.reconnects or 0, t.phase or "starting", t.started or 0, t.first_byte or 0, t.last_byte or 0)
        .. string.format("stats %d %s %s %.0f %d %.0f %.0f %s %s %s %d %s %s\n", t.attempts or 0, n(t.connect_ms),
            n(t.answer_at), t.longest_gap or 0, t.long_gaps or 0, t.busy_ms or 0, t.busy_max or 0,
            n(t.status), n(t.rssi_start), n(t.mem_start), t.https and 1 or 0, t.tag or "HTTP",
            (t.name or ""):gsub("%s", "%%20"))
end

function Meter.decodeProgress(text)
    local bytes, total, reconnects, phase, started, first, last = tostring(text or ""):match(
        "^crossplay%-meter 1 (%d+) (%d+) (%d+) (%a+) (%d+) (%d+) (%d+)")
    if not bytes then return nil end
    local p = {
        bytes = tonumber(bytes), total = tonumber(total), reconnects = tonumber(reconnects), phase = phase,
        started = tonumber(started), first_byte = tonumber(first), last_byte = tonumber(last),
    }
    local a, c, ans, lg, lgs, bm, bx, st, rs, mem, https, tag, name = tostring(text):match(
        "\nstats (%d+) (%S+) (%S+) (%d+) (%d+) (%d+) (%d+) (%S+) (%S+) (%S+) (%d) (%S+) (%S*)")
    if a then
        p.stats = {
            attempts = tonumber(a), connect_ms = tonumber(c), answer_at = tonumber(ans), longest_gap = tonumber(lg),
            long_gaps = tonumber(lgs), busy_ms = tonumber(bm), busy_max = tonumber(bx), status = tonumber(st),
            rssi_start = tonumber(rs), mem_start = tonumber(mem), https = https == "1", tag = tag,
            name = name:gsub("%%20", " "),
        }
    end
    return p
end

function Meter.writeProgress(path, t)
    local tmp = path .. ".tmp"
    local fh = io.open(tmp, "w")
    if not fh then return end
    fh:write(Meter.encodeProgress(t))
    fh:close()
    os.rename(tmp, path)
end

function Meter.readProgress(path)
    local text = Meter.readFile(path)
    return text and Meter.decodeProgress(text) or nil
end

--- What the screen shows, from the latest progress (or nil) at `now`.
-- opts: started (ms, when the wait began), total (expected bytes, when the caller knows them).
function Meter.view(p, now, window, opts)
    opts = opts or {}
    local started = opts.started or now
    local v = { bytes = 0, total = opts.total or 0, reconnects = 0, phase = "starting", elapsed_ms = now - started,
        quiet_ms = now - started }
    if p then
        v.bytes, v.reconnects, v.phase = p.bytes, p.reconnects, p.phase
        if (p.total or 0) > 0 then v.total = p.total end
        v.quiet_ms = now - ((p.last_byte or 0) > 0 and p.last_byte or math.max(p.started or 0, started))
    end
    if window then
        window:note(now, v.bytes)
        v.rate = window:rate(now)
    end
    return v
end

--- The meter as words: one line, and the bar's fraction when the size is known (else nil).
function Meter.describe(v)
    local secs = math.floor((v.elapsed_ms or 0) / 1000)
    if (v.bytes or 0) == 0 then
        if v.phase == "waiting" then
            return string.format(gettext("Connected, waiting for the server, %d s"), secs), nil
        end
        return string.format(gettext("Connecting, %d s"), secs), nil
    end
    local parts = {}
    local total = v.total or 0
    if total > 0 then
        parts[#parts + 1] = string.format(gettext("%s of %s"), Meter.formatBytes(v.bytes), Meter.formatBytes(total))
    else
        parts[#parts + 1] = Meter.formatBytes(v.bytes)
    end
    if v.phase == "reconnecting" then
        parts[#parts + 1] = string.format(gettext("reconnecting (try %d)"), (v.reconnects or 0) + 1)
    elseif (v.quiet_ms or 0) >= Meter.STALLED_MS then
        parts[#parts + 1] = string.format(gettext("nothing arriving for %d s"), math.floor(v.quiet_ms / 1000))
    elseif v.rate == nil then
        parts[#parts + 1] = gettext("measuring speed")
    else
        parts[#parts + 1] = Meter.formatRate(v.rate)
        if total > v.bytes and v.rate > 0 then
            parts[#parts + 1] = string.format(gettext("about %s left"), Meter.formatDuration((total - v.bytes) / v.rate))
        end
    end
    if v.phase ~= "reconnecting" and (v.reconnects or 0) > 0 then
        parts[#parts + 1] = string.format(gettext("reconnected %d\u{00D7}"), v.reconnects)
    end
    local fraction = total > 0 and math.min(1, v.bytes / total) or nil
    return table.concat(parts, " \u{00B7} "), fraction
end

-- One request -----------------------------------------------------------------------------------------

local Tracker = {}
Tracker.__index = Tracker

function Meter.new(tag, url, opts)
    opts = opts or {}
    local w = Meter.wifi()
    return setmetatable({
        tag = tag or "HTTP", name = Meter.logName(url), host = Meter.hostOf(url),
        https = tostring(url or ""):match("^https:") ~= nil,
        started = Meter.clock(), bytes = 0, total = opts.total or 0, total_from_caller = (opts.total or 0) > 0,
        attempts = 0, reconnects = 0, phase = "starting", longest_gap = 0, long_gaps = 0, busy_ms = 0, busy_max = 0,
        rssi_start = w and w.level, mem_start = Meter.memAvailableKB(),
        progress_path = opts.progress_path, quiet = opts.quiet, last_publish = 0,
    }, Tracker)
end

function Tracker:publish(force, now)
    if not self.progress_path then return end
    now = now or Meter.clock()
    if not force and now - self.last_publish < Meter.PUBLISH_MS then return end
    self.last_publish = now
    Meter.writeProgress(self.progress_path, self)
end

--- A connection is about to be opened (the first, a reconnect, or a redirect hop).
function Tracker:attempt()
    self.attempts = self.attempts + 1
    -- After body bytes it is a reconnect; before them, the first connection or a redirect hop.
    if self.bytes > 0 then
        self.reconnects = self.reconnects + 1
        self.phase = "reconnecting"
    else
        self.phase = "connecting"
    end
    self:publish(true)
end

--- The connection is up (TCP, and TLS for https) after `ms`.
function Tracker:connected(ms)
    if not self.connect_ms then self.connect_ms = ms end
    if self.phase ~= "reconnecting" then self.phase = "waiting" end
    self:publish(true)
end

function Tracker:answered(code)
    self.status = code
    if not self.answer_at then self.answer_at = Meter.clock() end
end

--- What the first connection's "connect" was made of, from crossplay_names.lua: how long the name took and whether
-- it was asked for or kept, how long TCP took to the address that connected, and the rest of the open (TLS).
function Tracker:noteNames(s)
    if self.names or type(s) ~= "table" then return end
    self.names = s
end

--- Response headers: the size, for a 2xx answer, unless the caller already knew it.
function Tracker:sawHeaders(h)
    if type(h) ~= "table" or self.total_from_caller then return end
    if type(self.status) ~= "number" or self.status < 200 or self.status >= 300 then return end
    local length = tonumber(h["content-length"])
    if length and length > 0 then
        self.total = self.bytes + length
        self:publish(true)
    end
end

function Tracker:onBytes(n)
    local now = Meter.clock()
    if not self.first_byte then
        self.first_byte = now
    else
        local gap = now - self.last_byte
        if gap > self.longest_gap then self.longest_gap = gap end
        if gap >= Meter.LONG_GAP_MS then self.long_gaps = self.long_gaps + 1 end
    end
    self.phase = "receiving"
    self.last_byte = now
    self.bytes = self.bytes + n
    self:publish(false, now)
end

function Tracker:busy(ms)
    self.busy_ms = self.busy_ms + ms
    if ms > self.busy_max then self.busy_max = ms end
end

local function ms(x) return string.format("%d ms", math.floor(x + 0.5)) end

--- A request whose subprocess was ended from the screen, rebuilt from its last progress file so its log
-- lines can still be written (call :finish on it). nil when the file has no stats.
function Meter.revive(p)
    if not (p and p.stats) then return nil end
    local s = p.stats
    local t = setmetatable({
        tag = s.tag, name = s.name, host = "", https = s.https, started = p.started, bytes = p.bytes,
        total = p.total or 0, attempts = s.attempts, reconnects = p.reconnects or 0, phase = p.phase,
        first_byte = (p.first_byte or 0) > 0 and p.first_byte or nil, last_byte = (p.last_byte or 0) > 0 and p.last_byte or nil,
        connect_ms = s.connect_ms, answer_at = s.answer_at, longest_gap = s.longest_gap, long_gaps = s.long_gaps,
        busy_ms = s.busy_ms, busy_max = s.busy_max, status = s.status, rssi_start = s.rssi_start,
        mem_start = s.mem_start, last_publish = 0,
    }, Tracker)
    return t
end

--- Ends the request and writes its log lines. `outcome` is a few words ("complete", "cut short", ...).
function Tracker:finish(outcome, status)
    status = status or self.status
    local now = Meter.clock()
    local took = now - self.started
    self:publish(true, now)
    local rssi = self.rssi_start and tostring(self.rssi_start) or "?"
    local clean = outcome == "complete" and self.reconnects == 0
    local prefix = "CrossPlay NET " .. self.tag .. " " .. self.name .. ": "
    if clean and took < Meter.QUICK_MS then
        if not self.quiet then
            Meter.log(string.format("%scomplete, status %s, %d B in %s, rssi %s dBm", prefix, tostring(status or "?"),
                self.bytes, ms(took), rssi))
        end
        return
    end
    -- Bytes over the time the body was arriving: the speed of the link, without the connect in it.
    local body_ms = self.first_byte and (self.last_byte - self.first_byte) or 0
    local rate = body_ms > 0 and Meter.formatRate(self.bytes * 1000 / body_ms) or "no body speed"
    local size = self.total > 0 and (" of " .. self.total) or ""
    Meter.log(string.format("%s%s, status %s, %d%s B in %s, %s", prefix, outcome or "?", tostring(status or "?"),
        self.bytes, size, ms(took), rate))
    local w = Meter.wifi()
    local mem_end = Meter.memAvailableKB()
    Meter.log(string.format(
        "CrossPlay NET   answer %s, first byte %s, %d conn, connect %s%s, longest gap %s (%d over 2 s), rssi %s/%s dBm, mem %s/%s MB free",
        self.answer_at and ms(self.answer_at - self.started) or "never",
        self.first_byte and ms(self.first_byte - self.started) or "never",
        self.attempts, self.connect_ms and ms(self.connect_ms) or "never", self.https and " (tcp+tls)" or " (tcp)",
        ms(self.longest_gap), self.long_gaps, rssi, w and w.level and tostring(w.level) or "?",
        self.mem_start and tostring(math.floor(self.mem_start / 1024)) or "?",
        mem_end and tostring(math.floor(mem_end / 1024)) or "?"))
    -- What that connect was: the name (asked for, or kept from an earlier request), TCP, and for https TLS.
    local n = self.names
    if n then
        local how = n.no_address and "no address" or (n.again and "kept address failed, asked again") or (n.kept and "kept") or "asked"
        local line = string.format("CrossPlay NET   connect: name lookup %s (%s)", ms(n.lookup_ms or 0), how)
        if n.used then
            line = line .. string.format(", TCP %s to %s", ms(n.tcp_ms or 0), tostring(n.used))
            if self.https and n.rest_ms then line = line .. ", TLS " .. ms(n.rest_ms) end
        elseif not n.no_address then
            line = line .. string.format(", TCP %s, no address connected", ms(n.tcp_ms or 0))
        end
        Meter.log(line)
    end
    -- The rest of the time was the socket: the link, the TLS layer or the server.
    Meter.log(string.format("CrossPlay NET   reader busy %s in the sink (longest %s)", ms(self.busy_ms), ms(self.busy_max)))
end

--- The usual outcome from what the request function returned: (value) on success, (nil, why) on failure.
function Meter.outcomeOf(t, first, second)
    local why = type(second) == "string" and second ~= "" and (" (" .. second:sub(1, 60) .. ")") or ""
    if first then return "complete" end
    if t.total > 0 and t.bytes > 0 and t.bytes < t.total then return "cut short" .. why end
    if not t.status then return "no answer" .. why end
    return "failed" .. why
end

-- The hooks -------------------------------------------------------------------------------------------

--- A sink that counts the body and times the caller's own sink around it.
function Meter.countingSink(t, sink)
    if not sink then sink = require("ltn12").sink.null() end
    return function(chunk, err)
        if chunk ~= nil and #chunk > 0 then
            t:onBytes(#chunk)
            local t0 = Meter.clock()
            local a, b = sink(chunk, err)
            t:busy(Meter.clock() - t0)
            return a, b
        end
        return sink(chunk, err)
    end
end

local function patchHandleClass(h)
    local mt = getmetatable(h)
    local idx = mt and mt.__index
    if type(idx) ~= "table" or idx.__crossplay_meter then return end
    idx.__crossplay_meter = true
    local status_line, headers, body = idx.receivestatusline, idx.receiveheaders, idx.receivebody
    if type(status_line) == "function" then
        idx.receivestatusline = function(self, ...)
            local code, status = status_line(self, ...)
            if Meter.active then Meter.active:answered(code) end
            return code, status
        end
    end
    if type(headers) == "function" then
        idx.receiveheaders = function(self, ...)
            local h2 = headers(self, ...)
            if Meter.active then Meter.active:sawHeaders(h2) end
            return h2
        end
    end
    if type(body) == "function" then
        idx.receivebody = function(self, hdrs, sink, step)
            if Meter.active then sink = Meter.countingSink(Meter.active, sink) end
            return body(self, hdrs, sink, step)
        end
    end
end

--- Installs the hooks once. Returns false when socket.http does not look as expected (nothing is changed,
-- and requests are then only timed as a whole).
function Meter.instrument()
    if Meter.instrumented ~= nil then return Meter.instrumented end
    local ok, http = pcall(require, "socket.http")
    if not ok or type(http) ~= "table" or type(http.open) ~= "function" then
        Meter.instrumented = false
        return false
    end
    local real_open = http.open
    http.open = function(host, port, create)
        Meter.last_http_at = os.time()
        local t = Meter.active
        if not t then return real_open(host, port, create) end
        t:attempt()
        local t0 = Meter.clock()
        local h = real_open(host, port, create)
        t:connected(Meter.clock() - t0)
        patchHandleClass(h)
        return h
    end
    Meter.instrumented = true
    return true
end

--- Runs fn (which makes one request, following its redirects) as one tracked request, and logs it.
-- opts: total (expected bytes), quiet (no line for a quick clean request), outcome(t, ...) -> words.
-- A request started inside another counts toward the outer one. Returns fn's results; errors pass through.
function Meter.track(tag, url, fn, opts)
    if Meter.active then return fn() end
    opts = opts or {}
    Meter.instrument()
    local child = Meter.child
    local t = Meter.new(tag, url, {
        total = opts.total or (child and child.total),
        progress_path = child and child.path,
        quiet = opts.quiet,
    })
    Meter.active = t
    Meter.last_http_at = os.time()
    local res = table.pack(pcall(fn))
    Meter.active = nil
    Meter.last_http_at = os.time()
    if not res[1] then
        t:finish("error (" .. tostring(res[2]):sub(1, 60) .. ")")
        error(res[2], 0)
    end
    local outcome = opts.outcome and opts.outcome(t, unpack(res, 2, res.n)) or Meter.outcomeOf(t, res[2], res[3])
    t:finish(outcome)
    return unpack(res, 2, res.n)
end

return Meter
