--[[--
One piece of work (a request) in a subprocess, for a screen that keeps drawing and answering while it runs.

    local r = BgRequest.start(fn, { max_s = 120 })   fn runs in the child and returns plain values; nil when no process
                                                     could be started (the caller then runs fn in place)
    r:poll()                                         false while it runs; true once it ended: r.results is
                                                     table.pack(fn()), or nil with r.err saying why there are none
    r:kill()                                         ends it now; nothing of it is used

Asir, Dec 30: "Stop button in the wiki app isn't working". The Wikipedia copy asked for 2 MB at a time on the thread
that reads the touches, so Stop waited for the slice: 3 to 7 s on a good link, up to 19 s on one that dropped.
Trapper and the download meter have a subprocess too, but always with a box of their own over the screen.
]]

local BgRequest = { left = {} }

local function clock() return require("socket").gettime() end

--- Collects children that have ended, and empties the pipe of one still writing, so none stays a zombie.
function BgRequest.reap()
    local ffiutil = require("ffi/util")
    for i = #BgRequest.left, 1, -1 do
        local c = BgRequest.left[i]
        local done = ffiutil.isSubProcessDone(c.pid)
        if c.fd and (done or ffiutil.getNonBlockingReadSize(c.fd) ~= 0) then
            ffiutil.readAllFromFD(c.fd) -- closes it
            c.fd = nil
        end
        if done then table.remove(BgRequest.left, i) end
    end
    if #BgRequest.left > 0 and not BgRequest.timer then
        BgRequest.timer = true
        require("ui/uimanager"):scheduleIn(1, function()
            BgRequest.timer = nil
            BgRequest.reap()
        end)
    end
end

local Request = {}
Request.__index = Request

function BgRequest.start(fn, opts)
    local ok, ffiutil = pcall(require, "ffi/util")
    if not ok or not ffiutil.runInSubProcess then return nil end
    local buffer = require("string.buffer")
    local pid, fd = ffiutil.runInSubProcess(function(_pid, child_fd)
        local res = table.pack(pcall(fn))
        local okb, s = pcall(buffer.encode, res)
        ffiutil.writeToFD(child_fd, okb and s or buffer.encode({ false, "its answer could not be passed on", n = 2 }), true)
    end, true)
    if not pid then return nil end
    return setmetatable({ pid = pid, fd = fd, started = clock(), max_s = opts and opts.max_s or 120 }, Request)
end

function Request:poll()
    if self.ended then return true end
    local ffiutil = require("ffi/util")
    -- In this order: a child that is done has written all it will, so an empty pipe after that means no answer.
    local done = ffiutil.isSubProcessDone(self.pid)
    if ffiutil.getNonBlockingReadSize(self.fd) ~= 0 then
        local s = ffiutil.readAllFromFD(self.fd)
        self.ended = true
        if not done then
            BgRequest.left[#BgRequest.left + 1] = { pid = self.pid }
            BgRequest.reap()
        end
        local ok, res = pcall(require("string.buffer").decode, s)
        if ok and type(res) == "table" and res[1] == true then
            self.results = { n = res.n - 1, unpack(res, 2, res.n) }
        else
            self.err = ok and type(res) == "table" and tostring(res[2]) or "its answer was cut short"
        end
        return true
    end
    if done then
        ffiutil.readAllFromFD(self.fd)
        self.ended, self.err = true, "it ended without an answer"
        return true
    end
    if clock() - self.started > self.max_s then
        self:kill()
        self.err = "timeout"
        return true
    end
    return false
end

function Request:kill()
    if self.ended then return end
    self.ended = true
    require("ffi/util").terminateSubProcess(self.pid)
    BgRequest.left[#BgRequest.left + 1] = { pid = self.pid, fd = self.fd }
    BgRequest.reap()
end

return BgRequest
