--[[--
Background jobs for CrossPlay: what runs on its own (Wi-Fi connecting) goes into a forked, low-priority
subprocess (KOReader's ffiutil.runInSubProcess: SCHED_BATCH, nice 5), so the screen and buttons stay free.
Nothing is shown while it runs; progress and results go to the device log, and the HOOPS and RSS screens
show "updating" in their title line.

    Bg.start(name, job, on_done, opts)   job(status) runs in the child; status{...} records progress.
                                         job returns a plain table (JSON); on_done(result | nil, err) runs
                                         in KOReader when the child ends.
    Bg.running(name), Bg.status(name)    in KOReader: is it running, and its last status{...}.

The child must not draw: News downloader's notices (Trapper:info) and questions (Trapper:confirm, answered
yes, as KOReader itself does with no UI) become log lines, and UIManager:show is a no-op there. Results come
back through a file in the cache folder, read when the child has exited. A child that outlives its time cap
is killed.

Exit (CrossPlay 0.4): KOReader empties its task queue when it quits, so nothing here would ever look at a running
child again. Bg.stopAll runs from patches/8-crossplay-exit.lua (KOReader's before-exit stage, before Device:exit):
a job gets GRACE_S to end, then its process group is killed and the child collected. A KOReader that crashed never
reaches that stage, so each job's process id and start time are also kept in a file, and Bg.reapStale at the next
start stops a worker an earlier start left behind (only when the start time still matches: a pid the system has
given to something else is left alone). Children are forked plainly (no double fork, no pipe), so the pid is
KOReader's own child and its process group (runInSubProcess calls setpgid) holds anything it started.
]]

local Bg = { jobs = {}, POLL_S = 2, GRACE_S = 1 }

local function paths(name)
    local dir = require("crossplay_tmp").dir() -- not <data>/cache itself: see crossplay_tmp.lua
    local base = dir .. "/crossplay-bg-" .. name
    return base .. ".json", base .. ".status.json", base .. ".pid"
end

--- A process's start time (/proc/<pid>/stat, field 22, in clock ticks since boot), or nil.
function Bg.procStart(pid)
    local fh = io.open("/proc/" .. tostring(pid) .. "/stat", "rb")
    if not fh then return nil end
    local s = fh:read("*a")
    fh:close()
    local rest = s and s:match("^%d+ %(.*%) (.*)$") -- the name may hold spaces and parentheses: up to the last ") "
    if not rest then return nil end
    local n = 2
    for field in rest:gmatch("%S+") do
        n = n + 1
        if n == 22 then return field end
    end
    return nil
end

local function kill(pid)
    local ffi = require("ffi")
    pcall(ffi.cdef, "int kill(int pid, int sig);")
    return ffi.C.kill(pid, 9) == 0
end
local function killGroup(pid) return kill(-pid) end

local function writeJSON(path, t)
    local ok, s = pcall(require("rapidjson").encode, t)
    if not ok then return false end
    local tmp = path .. ".tmp"
    local fh = io.open(tmp, "wb")
    if not fh then return false end
    fh:write(s)
    fh:close()
    return os.rename(tmp, path)
end

local function readJSON(path)
    local fh = io.open(path, "rb")
    if not fh then return nil end
    local s = fh:read("*a")
    fh:close()
    local ok, t = pcall(require("rapidjson").decode, s)
    return ok and type(t) == "table" and t or nil
end
Bg.readJSON = readJSON

--- In the child: no drawing; notices and questions go to the log.
function Bg.quietChild(tag)
    local logger = require("logger")
    local Trapper = require("ui/trapper")
    local last
    Trapper.info = function(_self, text)
        -- News downloader posts one per article ("Building EPUB…"): debug level, out of the device log.
        if text ~= last then logger.dbg("CrossPlay BG " .. tag .. " (notice):", text) end
        last = text
        return true
    end
    Trapper.confirm = function(_self, text) logger.info("CrossPlay BG " .. tag .. " (question, yes):", text) return true end
    Trapper.clear = function() end
    Trapper.reset = function() end
    local UIManager = require("ui/uimanager")
    UIManager.show = function(_self, w) logger.info("CrossPlay BG " .. tag .. " (window not shown):", w and w.text or "?") end
    UIManager.close = function() end
    UIManager.setDirty = function() end
    UIManager.forceRePaint = function() end
end

function Bg.running(name) return Bg.jobs[name] ~= nil end

--- The job's last status{...}, read at most once per poll.
function Bg.status(name)
    local j = Bg.jobs[name]
    return j and j.last_status or nil
end

function Bg.start(name, job, on_done, opts)
    opts = opts or {}
    if Bg.jobs[name] then return false, "already running" end
    local UIManager = require("ui/uimanager")
    if coroutine.running() then
        -- Forking inside a Trapper coroutine would leave the child running KOReader's loop after a yield.
        UIManager:nextTick(function() Bg.start(name, job, on_done, opts) end)
        return true
    end
    local ffiutil = require("ffi/util")
    local logger = require("logger")
    local result_path, status_path = paths(name)
    os.remove(result_path)
    os.remove(status_path)
    local pid, err = ffiutil.runInSubProcess(function()
        Bg.quietChild(name)
        local function status(t)
            t.at = os.time()
            writeJSON(status_path, t)
        end
        local ok, res = xpcall(job, debug.traceback, status)
        if ok then
            writeJSON(result_path, type(res) == "table" and res or { value = res })
        else
            logger.err("CrossPlay BG " .. name .. " failed:", res)
            writeJSON(result_path, { error = tostring(res):sub(1, 300) })
        end
    end)
    if not pid then
        logger.warn("CrossPlay BG " .. name .. ": could not start:", err)
        return false, err
    end
    local j = { pid = pid, started = os.time(), max_s = opts.max_s or 1200, on_done = on_done }
    Bg.jobs[name] = j
    logger.info("CrossPlay BG " .. name .. " started, pid " .. tostring(pid))
    local _r, _s, pid_path = paths(name)
    local fh = io.open(pid_path, "wb")
    if fh then
        fh:write(tostring(pid) .. " " .. tostring(Bg.procStart(pid) or "?") .. "\n")
        fh:close()
    end

    local function finish(res, why)
        Bg.jobs[name] = nil
        os.remove(result_path)
        os.remove(status_path)
        os.remove(pid_path)
        logger.info(string.format("CrossPlay BG %s ended after %d s%s", name, os.time() - j.started, why and (": " .. why) or ""))
        if on_done then
            local ok, e = pcall(on_done, res, why)
            if not ok then logger.err("CrossPlay BG " .. name .. " on_done failed:", e) end
        end
    end
    local function poll()
        if Bg.jobs[name] ~= j then return end
        if ffiutil.isSubProcessDone(pid) then
            local res = readJSON(result_path)
            if not res then return finish(nil, "no result (the process stopped early)") end
            if res.error then return finish(nil, res.error) end
            return finish(res)
        end
        if os.time() - j.started > j.max_s then
            ffiutil.terminateSubProcess(pid)
            ffiutil.isSubProcessDone(pid, true) -- collect it now, or it stays a zombie until KOReader exits
            return finish(readJSON(result_path), "stopped after " .. j.max_s .. " s")
        end
        local st = readJSON(status_path)
        if st and (not j.last_status or st.at ~= j.last_status.at or st.pos ~= j.last_status.pos) then
            j.last_status = st
            if opts.on_status then pcall(opts.on_status, st) end
        end
        UIManager:scheduleIn(Bg.POLL_S, poll)
    end
    UIManager:scheduleIn(Bg.POLL_S, poll)
    return true
end

--- Stops every job still running, as KOReader exits (patches/8-crossplay-exit.lua). Each gets GRACE_S to end by
-- itself; then its process group is killed (SIGKILL) and the child collected (a blocking waitpid, quick after the
-- kill). Its on_done does not run: KOReader is going, and the next start runs the job again when it is due.
-- Returns how many jobs there were.
function Bg.stopAll(why)
    local names = {}
    for name in pairs(Bg.jobs) do names[#names + 1] = name end
    if #names == 0 then return 0 end
    table.sort(names)
    local ffiutil = require("ffi/util")
    local logger = require("logger")
    local outcome = {}
    for _i = 1, math.max(1, math.floor(Bg.GRACE_S * 10)) do
        local left = 0
        for _, name in ipairs(names) do
            if not outcome[name] then
                if ffiutil.isSubProcessDone(Bg.jobs[name].pid) then outcome[name] = "ended by itself" else left = left + 1 end
            end
        end
        if left == 0 then break end
        ffiutil.usleep(100000)
    end
    for _, name in ipairs(names) do
        local j = Bg.jobs[name]
        if not outcome[name] then
            ffiutil.terminateSubProcess(j.pid) -- SIGKILL to its process group
            local gone = false
            for _i = 1, 20 do
                if ffiutil.isSubProcessDone(j.pid) then gone = true break end
                ffiutil.usleep(50000)
            end
            if not gone then
                -- Killed before it made its own group (the moment after the fork): the process itself, then wait.
                kill(j.pid)
                ffiutil.isSubProcessDone(j.pid, true)
            end
            outcome[name] = "stopped"
        end
        logger.info(string.format("CrossPlay BG %s %s at exit after %d s, pid %d (%s)", name, outcome[name],
            os.time() - j.started, j.pid, why or "KOReader is exiting"))
        Bg.jobs[name] = nil
        local result_path, status_path, pid_path = paths(name)
        os.remove(result_path)
        os.remove(status_path)
        os.remove(pid_path)
    end
    return #names
end

--- At start: stops any worker an earlier KOReader left running (it crashed or was killed, so its exit stage never
-- ran), so the same job never runs twice side by side. Only a process whose start time is the recorded one is
-- touched. Returns how many were stopped.
function Bg.reapStale()
    local ok, lfs = pcall(require, "libs/libkoreader-lfs")
    if not ok then return 0 end
    local dir = require("crossplay_tmp").dir()
    local logger = require("logger")
    local stopped = 0
    for entry in lfs.dir(dir) do
        local name = entry:match("^crossplay%-bg%-(.+)%.pid$")
        if name and not Bg.jobs[name] then
            local path = dir .. "/" .. entry
            local fh = io.open(path, "rb")
            local s = fh and fh:read("*a") or ""
            if fh then fh:close() end
            local pid, start = s:match("^(%d+) (%S+)")
            pid = tonumber(pid)
            if pid and pid > 1 and start ~= "?" and Bg.procStart(pid) == start then
                if killGroup(pid) then
                    stopped = stopped + 1
                    logger.info("CrossPlay BG " .. name .. ": stopped a worker an earlier start left running (pid " .. pid .. ")")
                end
            end
            os.remove(path)
        end
    end
    return stopped
end

return Bg
