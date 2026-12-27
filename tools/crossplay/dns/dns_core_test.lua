-- A server's name is looked up once, and the address that answers is the one that is tried (crossplay_names.lua;
-- Asir, Dec 26, on small requests taking 4 to 12 s: "Fix this"). Real sockets, against standin.py:
--   * a name with an IPv6 address that goes nowhere and an IPv4 one that works: IPv4 first, so no wait, plain and
--     behind TLS, and TLS still checks the certificate against the name;
--   * the name is asked for once however many requests follow, also from another process (the file);
--   * the address that connected goes first; in the order the addresses come (the control) the wait is there;
--   * a lookup that fails is reported as LuaSocket reports it, once, with no second lookup;
--   * a kept address that fails at once is forgotten and the name asked for again; one that gets no answer ends the
--     request after one timeout, as before;
--   * Wi-Fi up or down, and ten minutes, drop what was kept; switched off, everything is KOReader's own;
--   * glibc's resolver repeats a question after 1 s, and the download meter's lines carry the split of "connect".
-- Run: tools/crossplay/dns/run_test.sh (it starts standin.py). DNS_MUTANT=order: the timing checks must fail.
package.loaded["device"] = setmetatable({ model = "dns-test" },
    { __index = function() return function() return false end end })
local socket = require("socket")
local http = require("socket.http")
local https = require("ssl.https")
local Names = require("crossplay_names")

local failed, passed = 0, 0
local function check(name, ok, extra)
    if ok then passed = passed + 1 else failed = failed + 1 end
    io.stderr:write(string.format("CHECK %-92s %s %s\n", name, ok and "PASS" or "FAIL", tostring(extra or "")))
end

local P_HTTP, P_TLS = os.getenv("DNS_HTTP"), os.getenv("DNS_TLS")
local P_FULL4, P_HOLD = os.getenv("DNS_FULL4"), os.getenv("DNS_HOLD")
Names.path = os.getenv("DNS_FILE")
local logged = {}
Names.log = function(line) logged[#logged + 1] = line end
local function saw(text, from)
    for k = #logged, from or 1, -1 do if logged[k]:find(text, 1, true) then return logged[k] end end
    return nil
end

-- 0. Plain rules -------------------------------------------------------------------------------------------------
check("kinds: 1.2.3.4 is IPv4, 2606:4700::1 and fe80::1%eth0 are IPv6, a name is neither",
    Names.kindOf("1.2.3.4") == "inet" and Names.kindOf("2606:4700::1") == "inet6" and Names.kindOf("fe80::1%eth0") == "inet6"
    and Names.kindOf("crosspoint.asir.dev") == nil and Names.kindOf("dead.beef") == nil and Names.kindOf(nil) == nil)
check("an address in numbers needs no lookup, a name does", Names.isLiteral("127.0.0.1") and Names.isLiteral("::1")
    and Names.isLiteral("[::1]") and not Names.isLiteral("localhost") and not Names.isLiteral("crosspoint.asir.dev"))
do
    local o = Names.order({ "2606:4700::1", "2606:4700::2", "104.21.2.163", "2606:4700::1", "172.67.129.99", "junk" })
    check("order: IPv4 first, then IPv6, each as they came, none twice, nothing that is no address",
        table.concat(o, " ") == "104.21.2.163 172.67.129.99 2606:4700::1 2606:4700::2", table.concat(o, " "))
    local many = {}
    for k = 1, 20 do many[k] = "10.0.0." .. k end
    check("order: at most " .. Names.MAX_KEPT .. " addresses", #Names.order(many) == Names.MAX_KEPT, #Names.order(many))
end
do
    local real_now = Names.now
    local t = 1000000
    Names.now = function() return t end
    Names.forgetAll()
    check("nothing kept to begin with", next(Names.read()) == nil and Names.kept("a.test") == nil)
    check("keep writes the file", Names.keep("a.test", { "::1", "10.0.0.1", "10.0.0.2" }, "10.0.0.2") == true)
    check("... the address that connected first, the others after it",
        table.concat(Names.kept("a.test") or {}, " ") == "10.0.0.2 ::1 10.0.0.1", table.concat(Names.kept("a.test") or {}, " "))
    check("... kept the same way again: nothing to write", Names.keep("a.test", { "::1", "10.0.0.1", "10.0.0.2" }, "10.0.0.2") == false)
    t = t + 300
    Names.keep("b.test", { "10.0.0.9" }, "10.0.0.9")
    Names.keep("a.test", { "10.0.0.2", "::1", "10.0.0.1" }, "10.0.0.1")
    check("another address connected: it goes first, and the name's time is still when it was asked for",
        table.concat(Names.kept("a.test") or {}, " ") == "10.0.0.1 10.0.0.2 ::1" and Names.read()["a.test"].at == 1000000,
        table.concat(Names.kept("a.test") or {}, " ") .. " at " .. tostring(Names.read()["a.test"] and Names.read()["a.test"].at))
    t = 1000000 + Names.KEEP_S - 1
    check("a second before " .. Names.KEEP_S .. " s it is still kept", Names.kept("a.test") ~= nil)
    t = 1000000 + Names.KEEP_S
    check("at " .. Names.KEEP_S .. " s it is not, and the younger one is", Names.kept("a.test") == nil and Names.kept("b.test") ~= nil)
    Names.keep("c.test", { "10.0.0.3" }, "10.0.0.3")
    check("... and the old one leaves the file with the next write", Names.read()["a.test"] == nil and Names.read()["c.test"] ~= nil)
    t = 999000
    check("a time from the future is not trusted", Names.kept("b.test") == nil)
    t = 1000000 + Names.KEEP_S
    check("forget drops one name", Names.forget("b.test") == true and Names.kept("b.test") == nil and Names.kept("c.test") ~= nil)
    local fh = io.open(Names.path, "w")
    fh:write("garbage\n12 x.test not-an-address\n\n" .. t .. " d.test 10.0.0.4 nonsense 10.0.0.5\n")
    fh:close()
    check("a file with lines that are not ours: those are left out", Names.kept("x.test") == nil
        and table.concat(Names.kept("d.test") or {}, " ") == "10.0.0.4 10.0.0.5", table.concat(Names.kept("d.test") or {}, " "))
    Names.forgetAll()
    check("forgetAll removes the file", io.open(Names.path, "r") == nil)
    Names.now = real_now
end

-- The names of this test, and how often each was asked for.
local asked = {}
local answers = {
    ["dual.test"] = { "::1", "127.0.0.1" },   -- as a network with IPv6 gives them: IPv6 first
    ["tls.test"] = { "::1", "127.0.0.1" },
    ["other.test"] = { "127.0.0.1" },          -- not in the stand-in's certificate
    ["moved.test"] = { "127.0.0.1" },
    ["gone.test"] = { "127.0.0.1" },
    ["hold.test"] = { "127.0.0.1" },
    ["localhost"] = { "127.0.0.1" },
    ["slow.test"] = function() socket.sleep(3.2) return { "127.0.0.1" } end,
    ["nowhere.test"] = function() return nil, "temporary failure in name resolution" end,
}
Names.resolve = function(host)
    asked[#asked + 1] = host
    local a = answers[host]
    if type(a) == "function" then return a() end
    if a then
        local copy = {}
        for k, v in ipairs(a) do copy[k] = v end
        return copy
    end
    return nil, "host or service not provided, or not known"
end
local function askedFor(host)
    local n = 0
    for _i, h in ipairs(asked) do if h == host then n = n + 1 end end
    return n
end

-- 1. In place, once ----------------------------------------------------------------------------------------------
-- A running KOReader has used the resolver before CrossPlay starts, and a current glibc then holds on to the
-- settings it read: what is set afterwards has to hold all the same.
socket.dns.getaddrinfo("localhost")
local open_before = http.open
check("install: the hooks go in", Names.install() == true and Names.installed == true and http.open ~= open_before)
local open_ours = http.open
check("... once: a second call changes nothing", Names.install() == true and http.open == open_ours)
check("... and says so in the log", saw("CrossPlay DNS: a server's name is looked up once and its address kept 10 min, IPv4 first") ~= nil,
    tostring(logged[#logged]))
do
    local r = Names.resolver()
    if r then
        check("glibc's resolver repeats a question after 1 s, 3 times a server, one question at a time (it was 5 s, 2 times)",
            r.retrans == 1 and r.retry == 3 and r.single == true and os.getenv("RES_OPTIONS") == Names.RES_OPTIONS,
            string.format("retrans %s retry %s single %s RES_OPTIONS %s glibc %s", tostring(r.retrans), tostring(r.retry),
                tostring(r.single), tostring(os.getenv("RES_OPTIONS")), tostring(r.glibc)))
        socket.dns.getaddrinfo("localhost") -- a real lookup: a current glibc re-reads its settings here
        r = Names.resolver()
        check("... and still after a real lookup", r.retrans == 1 and r.retry == 3 and r.single == true,
            string.format("retrans %s retry %s single %s", tostring(r.retrans), tostring(r.retry), tostring(r.single)))
        check("... in words for the log", Names.describeResolver():find("repeated after 1 s, 3 time(s) a server, one question at a time", 1, true) ~= nil,
            Names.describeResolver())
    else
        check("no glibc resolver to look at here: nothing is tuned, and nothing fails", Names.tuneResolver() ~= nil)
    end
end

-- KOReader's socketutil (the limits) and CrossPlay's requests, as nettime_core_test.lua loads them.
local socketutil = require("socketutil")
local Net = require("crossplay_net")
local Meter = require("crossplay_meter")
require("ssl").set_system_ca(os.getenv("DNS_CA"))
local http_t0, https_t0 = http.TIMEOUT, https.TIMEOUT
local LIMITS = { block = 3, total = 9, connect = 3 }
if os.getenv("DNS_MUTANT") == "order" then Names.order = function(list) return list end end

local function timed(fn)
    local t0 = socket.gettime()
    local a, b, c = fn()
    return socket.gettime() - t0, a, b, c
end
local function get(url, limits) return timed(function() return Net.getJSONUntracked(url, nil, limits or LIMITS) end) end
local function fmt(s, body, err) return string.format("%.2f s; %s", s, body and "ok" or tostring(err)) end
local function plain(host, port) return "http://" .. host .. ":" .. (port or P_HTTP) .. "/fast" end
local function tls(host, port) return "https://" .. host .. ":" .. (port or P_TLS) .. "/fast" end

-- 2. An IPv6 address that goes nowhere beside an IPv4 one that works ---------------------------------------------
do
    local s, body, err = get(plain("127.0.0.1"))
    check("the stand-in answers at its address", type(body) == "table" and body.ok == true and s < 1, fmt(s, body, err))
    check("... and an address in numbers is never looked up", #asked == 0, table.concat(asked, " "))
    s, body, err = get(plain("dual.test"))
    check("a name with an IPv6 address that goes nowhere: answered at once over IPv4 (no 3 s wait)",
        type(body) == "table" and body.ok == true and s < 1.5, fmt(s, body, err))
    check("... the server was asked by name, not by address", type(body) == "table" and body.host == "dual.test:" .. P_HTTP,
        tostring(type(body) == "table" and body.host))
    check("... the name was asked for once", askedFor("dual.test") == 1, askedFor("dual.test"))
    check("... and its addresses are kept, the one that connected first",
        table.concat(Names.kept("dual.test") or {}, " ") == "127.0.0.1 ::1", table.concat(Names.kept("dual.test") or {}, " "))
    local worst = 0
    for _k = 1, 4 do
        s, body, err = get(plain("dual.test"))
        if type(body) ~= "table" then worst = 99 end
        if s > worst then worst = s end
    end
    check("four more requests: all answered at once", worst < 1, string.format("slowest %.2f s", worst))
    check("... and the name is still asked for once in all", askedFor("dual.test") == 1 and Names.lookups == 1,
        askedFor("dual.test") .. " asked, " .. Names.lookups .. " lookups")
end

-- 3. Behind TLS: the address is ours, the name is still what the certificate is checked against -------------------
do
    local s, body, err = get(tls("tls.test"))
    check("TLS, a name with an IPv6 address that goes nowhere: answered at once", type(body) == "table" and body.ok == true and s < 1.5,
        fmt(s, body, err))
    check("... the name was asked for once and is kept", askedFor("tls.test") == 1
        and table.concat(Names.kept("tls.test") or {}, " ") == "127.0.0.1 ::1", table.concat(Names.kept("tls.test") or {}, " "))
    s, body, err = get(tls("tls.test"))
    check("TLS again: at once, no second lookup", type(body) == "table" and s < 1 and askedFor("tls.test") == 1, fmt(s, body, err))
    s, body, err = get(tls("other.test"))
    check("TLS to a name the certificate is not for: refused, as before (the name is what is checked)",
        body == nil and tostring(err):lower():find("certificate", 1, true) ~= nil, fmt(s, body, err))
    check("... and nothing is kept for it", Names.kept("other.test") == nil)
    s, body, err = get(tls("localhost"))
    check("TLS to localhost: answered", type(body) == "table" and body.ok == true and s < 1.5, fmt(s, body, err))
end

-- 4. The control: the addresses in the order they come (IPv6 first), as LuaSocket tries them ----------------------
do
    local keep_order = Names.order
    Names.order = function(list) return list end
    Names.forgetAll()
    local before = askedFor("dual.test")
    local s, body, err = get(plain("dual.test"))
    check("control, IPv6 first: the address that goes nowhere is waited for (the 3 s of the timeout), then IPv4 answers",
        type(body) == "table" and body.ok == true and s >= 2.5 and s < 5, fmt(s, body, err))
    check("... the log names the address that did not connect and the one that did",
        saw("CrossPlay DNS dual.test: ::1 did not connect in 3") ~= nil and saw("(timeout); 127.0.0.1 did") ~= nil, tostring(logged[#logged]))
    check("... and the one that did is kept in front, whatever the order was",
        table.concat(Names.kept("dual.test") or {}, " ") == "127.0.0.1 ::1", table.concat(Names.kept("dual.test") or {}, " "))
    s, body, err = get(plain("dual.test"))
    check("... so the next request is answered at once, with no lookup", type(body) == "table" and s < 1
        and askedFor("dual.test") == before + 1, fmt(s, body, err))
    Names.order = keep_order
end

-- 5. A lookup that fails -----------------------------------------------------------------------------------------
do
    local from = #logged + 1
    local s, body, err, why = get(plain("nowhere.test"))
    check("a lookup that fails: the request fails with the resolver's own words", body == nil
        and tostring(err):find("temporary failure in name resolution", 1, true) ~= nil and s < 1, fmt(s, body, err))
    check("... no timeout, no connection", type(why) == "table" and why.timeout == false and why.connected == false,
        type(why) == "table" and (tostring(why.timeout) .. " " .. tostring(why.connected)))
    check("... the name was asked for once, not twice", askedFor("nowhere.test") == 1, askedFor("nowhere.test"))
    check("... nothing is kept, and the log says so", Names.kept("nowhere.test") == nil
        and saw("CrossPlay DNS nowhere.test: no address after", from) ~= nil, tostring(logged[#logged]))
    s, body, err = get(plain("no-such.test"))
    check("a name that does not exist: LuaSocket's own words", body == nil
        and tostring(err):find("host or service not provided, or not known", 1, true) ~= nil, fmt(s, body, err))
end

-- 6. A kept address that fails at once: the server moved ---------------------------------------------------------
do
    Names.keep("moved.test", { "127.0.0.9" }, "127.0.0.9") -- nothing listens there: refused at once
    local from = #logged + 1
    local s, body, err = get(plain("moved.test"))
    check("a kept address that refuses: the name is asked for again and the request is answered",
        type(body) == "table" and body.ok == true and s < 1.5, fmt(s, body, err))
    check("... asked for once", askedFor("moved.test") == 1, askedFor("moved.test"))
    check("... the new address is what is kept", table.concat(Names.kept("moved.test") or {}, " ") == "127.0.0.1",
        table.concat(Names.kept("moved.test") or {}, " "))
    check("... and the log says what happened",
        saw("CrossPlay DNS moved.test: 127.0.0.9 did not connect in", from) ~= nil
        and saw("127.0.0.1 did, after the name was asked for again", from) ~= nil, tostring(logged[#logged]))
end

-- 7. A kept address that gets no answer: one timeout, as before --------------------------------------------------
local LONGWAIT = { block = 8, total = 20, connect = 2 }
do
    Names.keep("gone.test", { "127.0.0.1" }, "127.0.0.1")
    local s, body, err, why = get(plain("gone.test", P_FULL4), LONGWAIT)
    check("a kept address that gets no answer: given up on after the connection's 2 s, once (not twice, not the wait's 8 s)",
        body == nil and s >= 1.5 and s < 3.5, fmt(s, body, err))
    check("... a timeout with no connection", type(why) == "table" and why.timeout == true and why.connected == false,
        type(why) == "table" and (tostring(why.timeout) .. " " .. tostring(why.connected)))
    check("... the address is forgotten and the name was not asked for", Names.kept("gone.test") == nil and askedFor("gone.test") == 0,
        askedFor("gone.test"))
    s, body, err, why = get(plain("gone.test", P_FULL4), LONGWAIT)
    check("the same with nothing kept: one lookup, the same 2 s", body == nil and s >= 1.5 and s < 3.5 and askedFor("gone.test") == 1,
        fmt(s, body, err))
    Names.keep("hold.test", { "127.0.0.1" }, "127.0.0.1")
    s, body, err, why = get(tls("hold.test", P_HOLD), LONGWAIT)
    check("a TLS handshake that never finishes, over a kept address: 2 s, once", body == nil and s >= 1.5 and s < 3.5, fmt(s, body, err))
    check("... a timeout with no connection, the address forgotten, no lookup",
        type(why) == "table" and why.timeout == true and why.connected == false and Names.kept("hold.test") == nil
        and askedFor("hold.test") == 0, askedFor("hold.test"))
end

-- 8. Wi-Fi up, Wi-Fi down, ten minutes ---------------------------------------------------------------------------
do
    get(plain("dual.test"))
    local before = askedFor("dual.test")
    check("before Wi-Fi goes: the name is kept", Names.kept("dual.test") ~= nil)
    Names.onNetwork("down")
    check("Wi-Fi down: nothing is kept", next(Names.read()) == nil)
    local s, body, err = get(plain("dual.test"))
    check("... the next request asks for the name again", type(body) == "table" and askedFor("dual.test") == before + 1, fmt(s, body, err))
    local from = #logged + 1
    Names.onNetwork("up")
    check("Wi-Fi up: nothing is kept, and the resolver's state goes in the log", next(Names.read()) == nil
        and saw("CrossPlay DNS: Wi-Fi up; ", from) ~= nil, tostring(logged[#logged]))
    get(plain("dual.test"))
    check("... asked for again", askedFor("dual.test") == before + 2, askedFor("dual.test"))
    local real_now = Names.now
    Names.now = function() return real_now() + Names.KEEP_S + 1 end
    get(plain("dual.test"))
    check("ten minutes on: asked for again", askedFor("dual.test") == before + 3, askedFor("dual.test"))
    Names.now = real_now
end

-- 9. The download meter's lines ----------------------------------------------------------------------------------
do
    local lines = {}
    local real_log = Meter.log
    Meter.log = function(line) lines[#lines + 1] = line end
    local from = #logged + 1
    local body = Net.getJSON(plain("slow.test"), nil, "TEST")
    check("a name that takes 3.2 s to look up: the request is answered", type(body) == "table" and body.ok == true)
    local split
    for _i, l in ipairs(lines) do if l:find("CrossPlay NET   connect: ", 1, true) then split = l end end
    check("... its lines in the log have the split of connect: the lookup, asked, and TCP to the address",
        #lines == 4 and split ~= nil and split:find("name lookup 3%d%d%d ms %(asked%), TCP %d+ ms to 127%.0%.0%.1") ~= nil,
        #lines .. " lines; " .. tostring(split))
    check("... and the slow lookup has a line of its own", saw("CrossPlay DNS slow.test: the name took 3", from) ~= nil, tostring(logged[#logged]))
    lines = {}
    body = Net.getJSON(plain("slow.test"), nil, "TEST")
    check("the same name again: kept, answered at once, one line", type(body) == "table" and #lines == 1 and askedFor("slow.test") == 1,
        #lines .. " lines, asked " .. askedFor("slow.test"))
    lines = {}
    body = Net.getJSON(plain("nowhere.test"), nil, "TEST")
    split = nil
    for _i, l in ipairs(lines) do if l:find("CrossPlay NET   connect: ", 1, true) then split = l end end
    check("a tracked request whose lookup fails: the lines say there was no address",
        body == nil and split ~= nil and split:find("(no address)", 1, true) ~= nil, tostring(split))
    Meter.log = real_log
end

-- 10. Switched off: KOReader's own ---------------------------------------------------------------------------------
do
    Names.enabled = false
    local before = #asked
    local s, body, err = get(plain("127.0.0.1"))
    check("switched off: an address still answers", type(body) == "table" and body.ok == true, fmt(s, body, err))
    s, body, err = get(plain("dual.test"))
    check("switched off: a made-up name is left to the real resolver, and the stand-in is not reached", body == nil, fmt(s, body, err))
    check("... and nothing was asked of ours", #asked == before, #asked - before)
    Names.enabled = true
    s, body, err = get(plain("dual.test"))
    check("switched on again: answered", type(body) == "table" and body.ok == true and s < 1.5, fmt(s, body, err))
end

check("after everything: no open is left in hand, and LuaSocket's and LuaSec's timeouts are as they were",
    Names.current == nil and http.TIMEOUT == http_t0 and https.TIMEOUT == https_t0)

io.stderr:write(string.format("%d checks, %d failed\n", passed + failed, failed))
io.stderr:write(failed == 0 and "DNS PASS\n" or ("DNS FAIL " .. failed .. "\n"))
os.exit(failed == 0 and 0 or 1)
