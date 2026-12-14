-- Background jobs at KOReader's exit (item 68), the KOReader side of tools/crossplay/bg/run_exit_e2e.sh.
--   BG_EXIT_MODE=keep     start a job that would run 5 minutes, then quit: patches/8-crossplay-exit.lua stops it
--   BG_EXIT_MODE=nopatch  the same with that patch file removed first (control: the worker outlives KOReader)
--   BG_EXIT_MODE=idle     start nothing and quit (the stale-worker check happens at the plugin's start)
local UIManager = require("ui/uimanager")
local mode = os.getenv("BG_EXIT_MODE") or "keep"
local out = os.getenv("KO_SHOTS") or "/tmp"
UIManager:scheduleIn(1.0, function()
    local Bg = require("crossplay_bg")
    if mode ~= "idle" then
        local ok = Bg.start("exittest", function()
            os.execute("sleep 300")
            return { done = true }
        end, function() io.stderr:write("BGEXIT on_done ran\n") end)
        local j = Bg.jobs.exittest
        io.stderr:write("BGEXIT started " .. tostring(ok) .. " pid " .. tostring(j and j.pid) .. "\n")
        local fh = io.open(out .. "/pid-" .. mode, "w")
        fh:write(tostring(j and j.pid))
        fh:close()
        if mode == "nopatch" then os.remove(require("datastorage"):getPatchesDir() .. "/8-crossplay-exit.lua") end
    end
    UIManager:scheduleIn(1.0, function() UIManager:quit() end)
end)
