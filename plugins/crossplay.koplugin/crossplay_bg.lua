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
]]

local Bg = { jobs = {}, POLL_S = 2 }

local function paths(name)
    local dir = require("crossplay_tmp").dir() -- not <data>/cache itself: see crossplay_tmp.lua
    return dir .. "/crossplay-bg-" .. name .. ".json", dir .. "/crossplay-bg-" .. name .. ".status.json"
end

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

    local function finish(res, why)
        Bg.jobs[name] = nil
        os.remove(result_path)
        os.remove(status_path)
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

return Bg
