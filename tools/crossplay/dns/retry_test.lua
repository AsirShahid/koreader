-- A name question that gets lost on the way (crossplay_names.lua, the resolver's part). glibc as it comes asks
-- again after 5 s, which is where the Verta's small requests sat (15 of its connections took 5.1 to 5.4 s); set by
-- CrossPlay it asks again after 1 s. Real lookups through glibc's own resolver, pointed at lostdns.py, a name
-- server on 127.0.0.1 that loses the first question for each name.
-- Run: tools/crossplay/dns/run_test.sh (it starts lostdns.py and runs this after dns_core_test.lua).
package.loaded["device"] = setmetatable({ model = "dns-test" },
    { __index = function() return function() return false end end })
local ffi = require("ffi")
local socket = require("socket")
local Names = require("crossplay_names")
Names.log = function() end

local failed, passed = 0, 0
local function check(name, ok, extra)
    if ok then passed = passed + 1 else failed = failed + 1 end
    io.stderr:write(string.format("CHECK %-92s %s %s\n", name, ok and "PASS" or "FAIL", tostring(extra or "")))
end

-- The start of glibc's resolver state, as resolv.h has had it since the 1990s: the name servers follow the count.
ffi.cdef [[
struct retry_ns { unsigned short family; unsigned char port[2]; unsigned char addr[4]; unsigned char zero[8]; };
struct retry_res_state { int retrans; int retry; unsigned long options; int nscount; struct retry_ns ns[3]; };
]]
pcall(ffi.cdef, "void *__res_state(void);")
pcall(ffi.cdef, "int __res_init(void);")
local PORT = tonumber(os.getenv("DNS_LOST"))

--- The one name server is the stand-in. To be done again after anything that makes glibc read its settings.
local function standIn()
    local st = ffi.cast("struct retry_res_state *", ffi.C.__res_state())
    st.nscount = 1
    ffi.fill(st.ns, ffi.sizeof("struct retry_ns") * 3)
    st.ns[0].family = 2 -- AF_INET
    st.ns[0].port[0], st.ns[0].port[1] = math.floor(PORT / 256), PORT % 256
    st.ns[0].addr[0], st.ns[0].addr[1], st.ns[0].addr[2], st.ns[0].addr[3] = 127, 0, 0, 1
    return st
end
local function lookup(name)
    local t0 = socket.gettime()
    local res, err = socket.dns.getaddrinfo(name)
    return socket.gettime() - t0, res and res[1] and res[1].addr, err
end
local function fmt(s, addr, err) return string.format("%.2f s; %s", s, addr or tostring(err)) end

ffi.C.__res_init()
local st = standIn()
check("glibc as it comes: a question is repeated after 5 s, 2 times a server", st.retrans == 5 and st.retry == 2,
    st.retrans .. " s, " .. st.retry .. " times")
local s, addr, err = lookup("plain.test")
check("... a name whose first question is lost takes those 5 s (the answer is the stand-in's, so it was asked)",
    addr == "127.0.0.1" and s >= 4.5 and s < 8, fmt(s, addr, err))
s, addr, err = lookup("plain.test")
check("... the same name with nothing lost: at once", addr == "127.0.0.1" and s < 0.5, fmt(s, addr, err))

check("set by CrossPlay", Names.tuneResolver() == nil)
st = standIn()
check("... a question is repeated after 1 s, 3 times a server", st.retrans == Names.RETRY_S and st.retry == Names.TRIES,
    st.retrans .. " s, " .. st.retry .. " times")
s, addr, err = lookup("tuned.test")
check("... a name whose first question is lost takes 1 s, not 5", addr == "127.0.0.1" and s >= 0.8 and s < 2.5, fmt(s, addr, err))
check("... and the setting is still there after that lookup", st.retrans == Names.RETRY_S and st.retry == Names.TRIES,
    st.retrans .. " s, " .. st.retry .. " times")
s, addr, err = lookup("tuned.test")
check("... the same name with nothing lost: at once", addr == "127.0.0.1" and s < 0.5, fmt(s, addr, err))

io.stderr:write(string.format("%d checks, %d failed\n", passed + failed, failed))
io.stderr:write(failed == 0 and "DNS RETRY PASS\n" or ("DNS RETRY FAIL " .. failed .. "\n"))
os.exit(failed == 0 and 0 or 1)
