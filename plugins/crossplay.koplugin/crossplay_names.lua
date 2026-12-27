--[[--
A server's name is looked up once, and the address that answers is the one that is tried.

Small requests were slow for a reason that has nothing to do with their size (Asir, Dec 26, on "small requests
(found, not fixed)": "Fix this"). The Verta's log up to that day has 2178 requests; 817 are under 50 KB, and 82 of
those took 3 s or more (7.8 s for an 83-byte file that morning). For the ones the download meter split, 82% of the
time was "connect": what LuaSocket's http.open does before a byte of the request is sent. That is three things, and
the first two are where the time went:

  1. The name lookup. Every request asked the name server again, 15 or so times in one Sync everything for the same
     server, and glibc waits 5 s for an answer before it asks a second time. The connect times in the log pile up
     right there: 15 between 5.1 and 5.4 s, 6 more between 5.85 and 6.5 s (5 s and a usual connection), 2 just
     over 10 s, against 3 at 4 s. KOReader's PocketBook driver re-reads the resolver's settings at each connection
     itself (glibc bug 984), so the Verta runs glibc's own resolver with its defaults. The lookup happens inside
     LuaSocket's connect, below every timeout KOReader sets.
  2. The addresses. LuaSocket tries every address the lookup gives, in the order given, each for the whole timeout,
     and a network that hands out IPv6 puts those first. Where IPv6 goes nowhere, every request waits for it: 3.1 s
     for each IPv6 address on the test server (3.4 s for an 83-byte file whose IPv4 connection takes 3 ms; 6.2 s for
     xkcd.com, which has four).
  3. TCP and TLS to the address that works, which is the part that was never slow.

What this does, for every http and https request KOReader makes (CrossPlay's, Progress sync, News, the shelf apps),
by wrapping socket.http's open and the connect of LuaSocket's TCP class for the length of that open:

  * a name is looked up once, with the same call LuaSocket uses (so a failure reads as it did), and the addresses
    that then connected are kept for KEEP_S in a small file. A file, because each stage of a sync runs in its own
    subprocess. It is dropped at the start, when Wi-Fi comes up and when it goes down;
  * IPv4 addresses are tried first, then IPv6, and the one that connected goes to the front of what is kept. An
    address that gets no answer in the timeout ends the tries for its kind (IPv4 or IPv6), so a network that is
    down is reported after one timeout, as before. A network with IPv6 only loses nothing: IPv4 fails there at once;
  * a kept address that fails at once (the server moved) is forgotten and the name is asked for again, once. One
    that fails slowly is only forgotten: the request ends as it would have;
  * TLS is still given the name (LuaSec's own connect makes the call that is redirected), so the certificate is
    checked against the name exactly as before;
  * glibc's resolver is asked to repeat a question after RETRY_S instead of 5 s, TRIES times a server, one question
    at a time (RES_OPTIONS, the same in its state, and its "no reload" bit so a current glibc keeps them: see
    tuneResolver). What is in force goes in the log at the start and each time Wi-Fi comes up, and once more if a
    lookup is found to have undone it;
  * the download meter gets the split of its "connect" (crossplay_meter.lua), so the log says which of the three
    it was.

Nothing here knows a server: with `enabled` false every request goes as KOReader sends it.
]]

local Names = {
    KEEP_S = 600,         -- an address that connected is used this long before the name is asked for again
    SLOW_MS = 1000,       -- a lookup at least this long is logged; a kept address that failed faster is tried afresh
    MAX_KEPT = 8,         -- addresses kept for one name
    RETRY_S = 1,          -- the resolver repeats a question after this many seconds (glibc's own: 5)
    TRIES = 3,            -- ... this many times for each name server (glibc's own: 2)
    enabled = true,
    installed = nil,      -- true once the hooks are in; false when LuaSocket does not look as expected
    path = nil,           -- the file of kept addresses (tests give their own)
    current = nil,        -- the open in hand: its name, its addresses, what was tried
    lookups = 0,          -- names asked for since the start
}
Names.RES_OPTIONS = string.format("timeout:%d attempts:%d single-request", Names.RETRY_S, Names.TRIES)

local RES_SNGLKUP = 0x00200000  -- glibc's "single-request": the two questions of a lookup one after the other
local RES_NORELOAD = 0x02000000 -- glibc 2.26 and later: keep the state as set until res_init (older ones do anyway)

local function pack(...) return { n = select("#", ...), ... } end

--- Milliseconds, for how long things took.
function Names.clock()
    local ok, socket = pcall(require, "socket")
    if ok and type(socket) == "table" and socket.gettime then return socket.gettime() * 1000 end
    return os.time() * 1000
end

--- Seconds, for how old a kept address is.
function Names.now() return os.time() end

function Names.log(line)
    local ok, logger = pcall(require, "logger")
    if ok and logger and logger.info then logger.info(line) else print(line) end
end

--- "inet" or "inet6" for an address in numbers; nil for anything else (a name).
function Names.kindOf(addr)
    if type(addr) ~= "string" then return nil end
    if addr:match("^%d+%.%d+%.%d+%.%d+$") then return "inet" end
    if addr:find(":", 1, true) and addr:match("^[%x:.]+%%?[%w._-]*$") then return "inet6" end
    return nil
end

--- An address in numbers needs no lookup ("[::1]" as a URL writes it included).
function Names.isLiteral(host)
    return Names.kindOf((tostring(host):gsub("^%[(.*)%]$", "%1"))) ~= nil
end

--- IPv4 first, then IPv6, each kind in the order it came; no address twice, at most MAX_KEPT.
function Names.order(list)
    local out, seen = {}, {}
    for _i, kind in ipairs({ "inet", "inet6" }) do
        for _k, addr in ipairs(list or {}) do
            if not seen[addr] and Names.kindOf(addr) == kind and #out < Names.MAX_KEPT then
                seen[addr] = true
                out[#out + 1] = addr
            end
        end
    end
    return out
end

--- Every address of a name, as LuaSocket's own connect would get them (the same call, so the same errors).
function Names.resolve(host)
    local socket = require("socket")
    local res, err = socket.dns.getaddrinfo(host)
    if not res then return nil, err end
    local out = {}
    for _i, a in ipairs(res) do
        if type(a) == "table" and a.addr then out[#out + 1] = a.addr end
    end
    return out
end

-- The file -------------------------------------------------------------------------------------------------------

function Names.file()
    if Names.path then return Names.path end
    local ok, Tmp = pcall(require, "crossplay_tmp")
    if ok and type(Tmp) == "table" then
        local okp, p = pcall(Tmp.path, "names")
        if okp and type(p) == "string" then Names.path = p end
    end
    return Names.path
end

--- What is kept: name -> { at = when it was asked for, addrs = { "1.2.3.4", ... } }. Lines that are not ours are
-- left out; a file that is not there is nothing kept.
function Names.read()
    local out = {}
    local path = Names.file()
    local fh = path and io.open(path, "r")
    if not fh then return out end
    local text = fh:read("*a") or ""
    fh:close()
    for line in text:gmatch("[^\n]+") do
        local at, host, rest = line:match("^(%d+) (%S+) (.+)$")
        if at then
            local addrs = {}
            for a in rest:gmatch("%S+") do
                if Names.kindOf(a) and #addrs < Names.MAX_KEPT then addrs[#addrs + 1] = a end
            end
            if #addrs > 0 then out[host] = { at = tonumber(at), addrs = addrs } end
        end
    end
    return out
end

local function processTag()
    local ok, pid = pcall(function()
        local ffi = require("ffi")
        pcall(ffi.cdef, "int getpid(void);")
        return tonumber(ffi.C.getpid())
    end)
    return ok and pid and tostring(pid) or tostring(math.random(1, 2 ^ 30))
end

local function write(tbl)
    local path = Names.file()
    if not path then return false end
    local hosts = {}
    for h in pairs(tbl) do hosts[#hosts + 1] = h end
    if #hosts == 0 then
        os.remove(path)
        return true
    end
    table.sort(hosts)
    local lines = {}
    for _i, h in ipairs(hosts) do
        lines[#lines + 1] = string.format("%d %s %s", tbl[h].at, h, table.concat(tbl[h].addrs, " "))
    end
    -- Its own name for each process: two stages of a sync may keep an address at the same moment.
    local tmp = path .. "." .. processTag() .. ".tmp"
    local fh = io.open(tmp, "w")
    if not fh then return false end
    fh:write(table.concat(lines, "\n"), "\n")
    fh:close()
    if not os.rename(tmp, path) then
        os.remove(tmp)
        return false
    end
    return true
end

local function fresh(entry, now)
    return entry ~= nil and entry.at <= now and now - entry.at < Names.KEEP_S
end

--- The addresses kept for a name, the one that connected last first; nil when none are, or they are too old.
function Names.kept(host)
    local entry = Names.read()[host]
    if fresh(entry, Names.now()) then return entry.addrs end
    return nil
end

--- Keeps a name's addresses with `good`, the one that connected, in front. They stay KEEP_S from when the name was
-- asked for, not from when they were last used. Returns true when the file was written.
function Names.keep(host, addrs, good)
    local now = Names.now()
    local tbl = Names.read()
    for h, e in pairs(tbl) do
        if not fresh(e, now) then tbl[h] = nil end
    end
    local list = { good }
    for _i, a in ipairs(addrs or {}) do
        if a ~= good and #list < Names.MAX_KEPT then list[#list + 1] = a end
    end
    local old = tbl[host]
    if old and table.concat(old.addrs, " ") == table.concat(list, " ") then return false end
    tbl[host] = { at = old and old.at or now, addrs = list }
    return write(tbl)
end

function Names.forget(host)
    local tbl = Names.read()
    if tbl[host] == nil then return false end
    tbl[host] = nil
    return write(tbl)
end

function Names.forgetAll()
    local path = Names.file()
    if path then os.remove(path) end
end

-- The resolver ---------------------------------------------------------------------------------------------------

--- glibc's resolver as it stands: { retrans (seconds before a question is repeated), retry (times a server),
-- single (one question at a time), servers, glibc }; nil where there is no glibc resolver to look at.
function Names.resolver()
    local ok, r = pcall(function()
        local ffi = require("ffi")
        if ffi.os ~= "Linux" then return nil end
        pcall(ffi.cdef, "struct crossplay_res_state { int retrans; int retry; unsigned long options; int nscount; };")
        pcall(ffi.cdef, "void *__res_state(void);")
        pcall(ffi.cdef, "const char *gnu_get_libc_version(void);")
        local st = ffi.cast("struct crossplay_res_state *", ffi.C.__res_state())
        if st == nil then return nil end
        local okv, version = pcall(function() return ffi.string(ffi.C.gnu_get_libc_version()) end)
        return {
            retrans = tonumber(st.retrans), retry = tonumber(st.retry), servers = tonumber(st.nscount),
            single = require("bit").band(tonumber(st.options) % 2 ^ 32, RES_SNGLKUP) ~= 0,
            glibc = okv and version or "?", state = st,
        }
    end)
    return ok and r or nil
end

--- Asks glibc's resolver to repeat a question sooner. Three things, as no one of them holds on every glibc:
-- RES_OPTIONS (read whenever glibc reads its settings afresh), the same numbers in its state (what an old glibc
-- keeps across res_init), and its "no reload" bit: a current glibc otherwise swaps the state back, at the next
-- lookup, for the settings it read before RES_OPTIONS was set (seen in a running KOReader: 1 s at the start, 5 s
-- three seconds later). With that bit the settings are re-read at res_init only, which KOReader's PocketBook driver
-- and onNetwork below call at each connection, as an old glibc needs anyway.
-- A RES_OPTIONS somebody else set is left alone. Returns nil, or why nothing was done.
function Names.tuneResolver()
    local ok, why = pcall(function()
        local ffi = require("ffi")
        local bit = require("bit")
        if ffi.os ~= "Linux" then return "not Linux" end
        local set = os.getenv("RES_OPTIONS")
        if set ~= nil and set ~= Names.RES_OPTIONS then return "RES_OPTIONS is already " .. set end
        local r = Names.resolver()
        if not r then return "no glibc resolver" end
        pcall(ffi.cdef, "int setenv(const char *name, const char *value, int overwrite);")
        pcall(ffi.cdef, "int __res_init(void);")
        ffi.C.setenv("RES_OPTIONS", Names.RES_OPTIONS, 1)
        ffi.C.__res_init() -- the state is glibc's own from here: bits set in one it has not filled in are thrown away
        r.state.retrans = Names.RETRY_S
        r.state.retry = Names.TRIES
        local options = bit.bor(tonumber(r.state.options) % 2 ^ 32, RES_SNGLKUP, RES_NORELOAD)
        if options < 0 then options = options + 2 ^ 32 end
        r.state.options = options
        ffi.C.__res_init()
        Names.tuned = true
        return nil
    end)
    if not ok then return tostring(why):sub(1, 80) end
    return why
end

--- After a lookup of ours: is the resolver still as it was set? If not, the log says so (once a process) and it is
-- set again, so the Verta's log shows whether the setting holds on its glibc.
function Names.checkResolver()
    if not Names.tuned or not Names.enabled then return end
    local r = Names.resolver()
    if not r or (r.retrans == Names.RETRY_S and r.retry == Names.TRIES) then return end
    if not Names.drift_logged then
        Names.drift_logged = true
        Names.log(string.format("CrossPlay DNS: the resolver went back to %d s, %d time(s) after a lookup; set again",
            r.retrans, r.retry))
    end
    Names.tuneResolver()
end

--- The resolver in words, for the log.
function Names.describeResolver()
    local r = Names.resolver()
    if not r then return "the resolver cannot be looked at here" end
    return string.format("a name question is repeated after %d s, %d time(s) a server, %s, %d name server(s), glibc %s",
        r.retrans, r.retry, r.single and "one question at a time" or "both questions at once", r.servers, r.glibc)
end

-- One open -------------------------------------------------------------------------------------------------------

--- The connect of LuaSocket's TCP class. Outside an open of ours, or for another host than its own (a proxy), it
-- is LuaSocket's. Inside, the name is not looked up again: the addresses of the open are tried, IPv4 first.
function Names.connect(real, sock, host, port, ...)
    local cur = Names.current
    if not cur or cur.done or host ~= cur.host then return real(sock, host, port, ...) end
    cur.done = true
    -- The lookup failed: what LuaSocket's connect would have said, without asking a second time.
    if not cur.addrs then return nil, cur.err or "host or service not provided, or not known" end
    local t0 = Names.clock()
    local no_answer, last_err = {}, nil
    for _i, addr in ipairs(cur.addrs) do
        local kind = Names.kindOf(addr) or "?"
        if not no_answer[kind] then
            local t1 = Names.clock()
            local ok, err = real(sock, addr, port, ...)
            local ms = Names.clock() - t1
            if ok then
                cur.used, cur.tcp_ms = addr, Names.clock() - t0
                return ok, err
            end
            cur.failed[#cur.failed + 1] = string.format("%s did not connect in %d ms (%s)", addr, ms, tostring(err))
            last_err = err
            -- No answer at all: the others of its kind go the same way, and each would cost the whole timeout.
            if err == "timeout" then
                no_answer[kind] = true
                cur.timed_out = true
            end
        end
    end
    cur.tcp_ms = Names.clock() - t0
    return nil, cur.timed_out and "timeout" or last_err or "no address to connect to"
end

local function onePass(prev_open, host, port, create, asked_again)
    local t0 = Names.clock()
    local cur = { host = host, kept = false, failed = {} }
    if not asked_again then
        cur.addrs = Names.kept(host)
        cur.kept = cur.addrs ~= nil
    end
    if not cur.addrs then
        Names.lookups = Names.lookups + 1
        local list, err = Names.resolve(host)
        pcall(Names.checkResolver)
        list = list and Names.order(list) or nil
        if list and #list == 0 then list, err = nil, "host or service not provided, or not known" end
        cur.addrs, cur.err = list, err
    end
    cur.lookup_ms = Names.clock() - t0
    Names.current = cur
    local res = pack(pcall(prev_open, host, port, create))
    Names.current = nil
    cur.open_ms = Names.clock() - t0
    return res, cur
end

--- socket.http's open, with the name looked up here. `prev_open` is the open that was in place.
function Names.open(prev_open, host, port, create)
    local http = package.loaded["socket.http"]
    if not Names.enabled or type(host) ~= "string" or Names.isLiteral(host) or (http and http.PROXY) then
        return prev_open(host, port, create)
    end
    local res, cur = onePass(prev_open, host, port, create, false)
    local sum = { host = host, kept = cur.kept, lookup_ms = cur.lookup_ms, tcp_ms = cur.tcp_ms or 0, used = cur.used,
        err = cur.err, no_address = cur.addrs == nil, open_ms = cur.open_ms }
    local failed = cur.failed
    if not res[1] and cur.kept then
        -- A kept address did not serve. It goes; when it failed at once the server may have moved, so the name is
        -- asked for again, once. A slow failure is the network or the server, and the request ends as it would have.
        pcall(Names.forget, host)
        if cur.open_ms < Names.SLOW_MS then
            sum.again = true
            res, cur = onePass(prev_open, host, port, create, true)
            sum.lookup_ms, sum.tcp_ms = sum.lookup_ms + cur.lookup_ms, sum.tcp_ms + (cur.tcp_ms or 0)
            sum.open_ms = sum.open_ms + cur.open_ms
            sum.used, sum.err, sum.no_address = cur.used, cur.err, cur.addrs == nil
            for _i, f in ipairs(cur.failed) do failed[#failed + 1] = f end
        end
    end
    if res[1] and cur.used then pcall(Names.keep, host, cur.addrs, cur.used) end
    -- The log: only what was not as it should be.
    if sum.no_address then
        Names.log(string.format("CrossPlay DNS %s: no address after %d ms (%s)", host, sum.lookup_ms, tostring(sum.err)))
    elseif sum.lookup_ms >= Names.SLOW_MS then
        Names.log(string.format("CrossPlay DNS %s: the name took %d ms to look up", host, sum.lookup_ms))
    end
    if #failed > 0 then
        Names.log(string.format("CrossPlay DNS %s: %s; %s", host, table.concat(failed, "; "),
            sum.used and (sum.used .. " did" .. (sum.again and ", after the name was asked for again" or ""))
            or (sum.kept and "what was kept for it is dropped" or "no address connected")))
    end
    -- The download meter's request in hand gets the split of its connect. What is neither the name nor TCP is TLS
    -- (for https; next to nothing otherwise), measured here so it holds whichever of the two hooks is the outer one.
    sum.rest_ms = math.max(0, sum.open_ms - sum.lookup_ms - sum.tcp_ms)
    local Meter = package.loaded["crossplay_meter"]
    local tracker = Meter and Meter.active
    if tracker and type(tracker.noteNames) == "function" then pcall(tracker.noteNames, tracker, sum) end
    if not res[1] then error(res[2], 0) end -- LuaSocket's own error value, untouched: its protect() reads it
    return unpack(res, 2, res.n)
end

-- Putting it in place --------------------------------------------------------------------------------------------

--- Installs the two hooks, once a start, and tunes the resolver. Returns false when LuaSocket does not look as
-- expected (nothing is changed then).
function Names.install()
    if Names.installed ~= nil then return Names.installed end
    Names.installed = false
    local oks, socket = pcall(require, "socket")
    local okh, http = pcall(require, "socket.http")
    if not (oks and okh and type(socket) == "table" and type(http) == "table" and type(http.open) == "function"
            and type(socket.tcp) == "function" and type(socket.dns) == "table"
            and type(socket.dns.getaddrinfo) == "function") then
        Names.log("CrossPlay DNS: LuaSocket is not as expected; names are looked up as KOReader does it")
        return false
    end
    -- The class every new TCP socket has before it connects: http's own and the one LuaSec makes for https.
    local probe = socket.tcp()
    local mt = probe and getmetatable(probe)
    local idx = type(mt) == "table" and mt.__index or nil
    if probe then pcall(function() probe:close() end) end
    if type(idx) ~= "table" or type(idx.connect) ~= "function" then
        Names.log("CrossPlay DNS: LuaSocket's TCP class is not as expected; names are looked up as KOReader does it")
        return false
    end
    local real_connect = idx.connect
    idx.connect = function(sock, host, port, ...) return Names.connect(real_connect, sock, host, port, ...) end
    local prev_open = http.open
    http.open = function(host, port, create) return Names.open(prev_open, host, port, create) end
    Names.installed = true
    Names.forgetAll() -- what an earlier start left is from another network, or another day
    local why = Names.tuneResolver()
    Names.log(string.format("CrossPlay DNS: a server's name is looked up once and its address kept %d min, IPv4 first; %s%s",
        Names.KEEP_S / 60, Names.describeResolver(), why and (" (left as it was: " .. why .. ")") or ""))
    return true
end

--- Wi-Fi came up ("up") or went ("down"): what was kept belongs to the network that was.
function Names.onNetwork(what)
    if not Names.installed then return end
    Names.forgetAll()
    if what == "up" and Names.enabled then
        -- Once for a connection: with a book parked under the shelf two plugin instances hear of it.
        local now = Names.now()
        if Names.last_up and now >= Names.last_up and now - Names.last_up < 5 then return end
        Names.last_up = now
        -- KOReader's PocketBook driver has just re-read the resolver's settings for this network.
        local why = Names.tuneResolver()
        Names.log("CrossPlay DNS: Wi-Fi up; " .. Names.describeResolver() .. (why and (" (left as it was: " .. why .. ")") or ""))
    end
end

return Names
