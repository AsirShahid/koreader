-- The limits of a JSON request, with real sockets (item 150; Asir, Dec 23, about the 10 s of the book list:
-- "Maybe increase it then?"), and the second try of the book list.
--   * a request without limits is as it was: 10 s for each wait;
--   * Net.SLOW_LIST (the book list and the lecture plan): 30 s for each wait once the connection is up, 90 s in
--     all, and still 10 s to get the connection, plain and behind TLS;
--   * a failure says how it failed (timeout, connected), and its text names the limit that ran out;
--   * LuaSocket's and LuaSec's constants and socket.http's open are as they were after every request;
--   * the book list is asked for once more when no answer came over a connection that was up, and only then.
-- Run: tools/crossplay/nettime/run_test.sh (it starts slow_server.py)
-- KOReader's real socketutil (the limits, the error texts) under bare LuaJIT: it asks the device only for its
-- model, for the User-Agent, and the real device module wants a running KOReader.
package.loaded["device"] = setmetatable({ model = "nettime-test" },
    { __index = function() return function() return false end end })
local socket = require("socket")
local http = require("socket.http")
local https = require("ssl.https")
local socketutil = require("socketutil")
local Net = require("crossplay_net")
local BookSync = require("crossplay_booksync")

local failed, passed = 0, 0
local function check(name, ok, extra)
    if ok then passed = passed + 1 else failed = failed + 1 end
    io.stderr:write(string.format("CHECK %-86s %s %s\n", name, ok and "PASS" or "FAIL", tostring(extra or "")))
end

local HTTP, TLS = os.getenv("NT_HTTP"), os.getenv("NT_TLS")
local HOLD, FULL = os.getenv("NT_HOLD"), os.getenv("NT_FULL")
-- This KOReader checks a server's certificate against the system's authorities and its name against the host:
-- the stand-in's own certificate (made by run_test.sh for localhost and 127.0.0.1) is the authority here.
require("ssl").set_system_ca(os.getenv("NT_CA"))

local function timed(fn)
    local t0 = socket.gettime()
    local a, b, c = fn()
    return socket.gettime() - t0, a, b, c
end
local function near(got, want, slack) return got >= want - 0.5 and got <= want + (slack or 2.5) end
local function fmt(s, err, why)
    return string.format("%.1f s; %s; timeout=%s connected=%s", s, tostring(err),
        tostring(type(why) == "table" and why.timeout), tostring(type(why) == "table" and why.connected))
end
local function hits(path)
    local t = Net.getJSONUntracked(HTTP .. "/hits")
    return type(t) == "table" and tonumber(t[path]) or 0
end

-- What a request must leave as it found it. The download meter puts its own open in place once, for good
-- (Meter.instrument), so that is done first.
require("crossplay_meter").instrument()
local open0, http_t0, https_t0 = http.open, http.TIMEOUT, https.TIMEOUT
local function untouched()
    return http.open == open0 and http.TIMEOUT == http_t0 and https.TIMEOUT == https_t0
end

check("Net.SLOW_LIST: 30 s a wait, 90 s in all, 10 s for the connection", type(Net.SLOW_LIST) == "table"
    and Net.SLOW_LIST.block == 30 and Net.SLOW_LIST.total == 90 and Net.SLOW_LIST.connect == 10)
check("KOReader's own limits for the other JSON requests are 10 s and 30 s",
    socketutil.LARGE_BLOCK_TIMEOUT == 10 and socketutil.LARGE_TOTAL_TIMEOUT == 30,
    tostring(socketutil.LARGE_BLOCK_TIMEOUT) .. " " .. tostring(socketutil.LARGE_TOTAL_TIMEOUT))

-- 1. Answers at once, plain and TLS, with and without limits.
for _i, case in ipairs({ { "plain", HTTP }, { "TLS", TLS } }) do
    local s, body, err = timed(function() return Net.getJSONUntracked(case[2] .. "/fast") end)
    check(case[1] .. ": an answer at once, no limits given", type(body) == "table" and body.ok == true and s < 3, fmt(s, err))
    s, body, err = timed(function() return Net.getJSONUntracked(case[2] .. "/fast", nil, Net.SLOW_LIST) end)
    check(case[1] .. ": an answer at once, with the list's limits", type(body) == "table" and body.ok == true and s < 3, fmt(s, err))
    check(case[1] .. ": ... and the constants and open are as they were", untouched())
end

-- 2. An answer after 12 s: lost without limits (10 s a wait, as every JSON request had), kept with the list's.
do
    local s, body, err, why = timed(function() return Net.getJSONUntracked(HTTP .. "/slow?s=12") end)
    check("no limits given: an answer after 12 s is given up on after 10 s (as before)",
        body == nil and near(s, 10) and type(why) == "table" and why.timeout == true, fmt(s, err, why))
    check("... the text names the 10 s", tostring(err):find("10", 1, true) ~= nil, tostring(err))
    s, body, err, why = timed(function() return Net.getJSONUntracked(HTTP .. "/slow?s=12", nil, Net.SLOW_LIST) end)
    check("the list's limits: the answer after 12 s is taken (plain)", type(body) == "table" and body.slow == true and near(s, 12),
        fmt(s, err, why))
    s, body, err, why = timed(function() return Net.getJSONUntracked(TLS .. "/slow?s=12", nil, Net.SLOW_LIST) end)
    check("the list's limits: the answer after 12 s is taken (TLS)", type(body) == "table" and body.slow == true and near(s, 12),
        fmt(s, err, why))
    check("... and the constants and open are as they were", untouched())
end

-- 3. Never an answer over a connection that is up: the wait's limit, and the failure says the connection was up.
local SHORT = { block = 3, total = 9, connect = 2 }
for _i, case in ipairs({ { "plain", HTTP }, { "TLS", TLS } }) do
    local s, body, err, why = timed(function() return Net.getJSONUntracked(case[2] .. "/never", nil, SHORT) end)
    check(case[1] .. ": no answer over a connection that is up: given up on after the wait's 3 s",
        body == nil and near(s, 3, 1.5), fmt(s, err, why))
    check(case[1] .. ": ... a timeout with the connection up", type(why) == "table" and why.timeout == true and why.connected == true,
        fmt(s, err, why))
    check(case[1] .. ": ... the text names the 3 s", tostring(err):find("3", 1, true) ~= nil, tostring(err))
    check(case[1] .. ": ... and the constants and open are as they were", untouched())
end

-- 4. No connection: the connection's own limit, not the wait's, so a network that is down is reported as fast
-- as before. A connect that gets no answer (plain and TLS), and a TLS handshake that never finishes.
local LONGWAIT = { block = 8, total = 20, connect = 2 }
for _i, case in ipairs({
    { "a connect that gets no answer (plain)", "http://" .. FULL .. "/fast" },
    { "a connect that gets no answer (TLS)", "https://" .. FULL .. "/fast" },
    { "a TLS handshake that never finishes", "https://" .. HOLD .. "/fast" },
}) do
    local s, body, err, why = timed(function() return Net.getJSONUntracked(case[2], nil, LONGWAIT) end)
    check(case[1] .. ": given up on after the connection's 2 s, not the wait's 8 s", body == nil and near(s, 2, 1.5),
        fmt(s, err, why))
    check("... a timeout with no connection", type(why) == "table" and why.timeout == true and why.connected == false,
        fmt(s, err, why))
    check("... the text names the 2 s", tostring(err):find("2", 1, true) ~= nil and tostring(err):find("8", 1, true) == nil,
        tostring(err))
    check("... and the constants and open are as they were", untouched())
end

-- 5. A refusal is no timeout.
do
    local s, body, err, why = timed(function() return Net.getJSONUntracked(HTTP .. "/nothing-here", nil, SHORT) end)
    check("a 404 is no timeout", body == nil and type(why) == "table" and why.timeout == false and why.connected == true and s < 2,
        fmt(s, err, why))
end

-- 6. The tracked request (the download meter around it) takes the limits too, and passes the third value on.
do
    local s, body, err, why = timed(function() return Net.getJSON(TLS .. "/never", nil, "MANIFEST", SHORT) end)
    check("through the download meter: the same limits and the same answer", body == nil and near(s, 3, 1.5)
        and type(why) == "table" and why.timeout == true and why.connected == true, fmt(s, err, why))
    check("... and the constants and open are as they were", untouched())
end

-- 7. The book list (BookSync.fetchManifest). Short limits in place of the list's own for the length of this part.
local keep = Net.SLOW_LIST
Net.SLOW_LIST = SHORT
local creds = { username = "u", userkey = "k" }
local function manifest(server)
    local real = Net.getJSON
    local asked = 0
    Net.getJSON = function(...) asked = asked + 1 return real(...) end
    creds.server = server
    local s, res = timed(function() return BookSync.fetchManifest(creds, {}) end)
    Net.getJSON = real
    return s, res, asked
end
do
    -- The server needed too long the first time (it hashes new files inside the request) and has the list ready
    -- the second time.
    local s, res, asked = manifest(TLS .. "/first-hang/a")
    check("the book list: no answer the first time, asked once more, and the list is there",
        type(res) == "table" and res.ok == true and asked == 2 and hits("/first-hang/a/inbox/manifest") == 2 and near(s, 3, 2),
        string.format("%.1f s; ok=%s err=%s asked=%d", s, tostring(res and res.ok), tostring(res and res.err), asked))
    s, res, asked = manifest(TLS .. "/never")
    check("the book list: never an answer: two tries and no third",
        type(res) == "table" and res.ok == false and asked == 2 and near(s, 6, 2.5),
        string.format("%.1f s; ok=%s err=%s asked=%d", s, tostring(res and res.ok), tostring(res and res.err), asked))
    s, res, asked = manifest("https://" .. FULL)
    check("the book list: no connection: one try, over after the connection's 2 s",
        type(res) == "table" and res.ok == false and asked == 1 and near(s, 2, 1.5),
        string.format("%.1f s; ok=%s err=%s asked=%d", s, tostring(res and res.ok), tostring(res and res.err), asked))
    s, res, asked = manifest(HTTP .. "/nothing-here")
    check("the book list: a refusal: one try", type(res) == "table" and res.ok == false and asked == 1 and s < 2,
        string.format("%.1f s; ok=%s err=%s asked=%d", s, tostring(res and res.ok), tostring(res and res.err), asked))
end
Net.SLOW_LIST = keep
check("after everything: the constants and open are as they were", untouched())

io.stderr:write(string.format("%d checks, %d failed\n", passed + failed, failed))
io.stderr:write(failed == 0 and "NETTIME PASS\n" or ("NETTIME FAIL " .. failed .. "\n"))
os.exit(failed == 0 and 0 or 1)
