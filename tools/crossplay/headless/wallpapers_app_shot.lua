-- The Wallpapers app with the shipped Pokémon set in it: a real screenshot of the grid.
--   KO_SHOTS=/tmp/shots tools/crossplay/headless/run.sh tools/crossplay/headless/wallpapers_app_shot.lua 90
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local Screen = require("device").screen
local shots = os.getenv("KO_SHOTS") or "/tmp/shots"

local root = (os.getenv("KO_HOME") or "/tmp") .. "/wallpapers-card"
os.execute("rm -rf '" .. root .. "' && mkdir -p '" .. root .. "'")

UIManager:scheduleIn(1.5, function()
    local Wallpapers = require("shelf/items/wallpapers/screen")
    Wallpapers.TEST_ROOT = root
    local app = Wallpapers:new{}
    UIManager:show(app)
    UIManager:forceRePaint()
    UIManager:scheduleIn(0.4, function()
        UIManager:setDirty("all", "full")
        UIManager:forceRePaint()
        local done, err = pcall(function() Screen:shot(shots .. "/wallpapers-grid.png") end)
        io.stderr:write("SHOT " .. tostring(done) .. " " .. tostring(err) .. "\n")
        -- Tap the first Pokemon cell, the way a reader would.
        local cell
        for slot = 1, 6 do
            local c = app:cellContent(slot)
            if c and c.name and c.name:match("Bulbasaur") then cell = slot end
        end
        local w, h = app.body_dimen.w, app.body_dimen.h
        local rects = app:cellRects(w, h)
        local r = cell and rects[cell]
        if r then
            app:onBodyTap(r.cell.x + r.cell.w / 2, r.cell.y + r.cell.h / 2, w, h)
        else
            io.stderr:write("TAP no bulbasaur cell\n")
        end
        local Sleep = require("shelf/items/wallpapers/sleep")
        local paths = Sleep.paths(root)
        local lit = require("libs/libkoreader-lfs")
        io.stderr:write("AFTER chosen=" .. table.concat(app.chosen, ",") .. "\n")
        io.stderr:write("AFTER sleepfile=" .. tostring(lit.attributes(paths.sleep .. "/Pokemon 1 Bulbasaur.png", "size")) .. "\n")
        io.stderr:write("AFTER screensaver_dir=" .. tostring(G_reader_settings:readSetting("screensaver_dir")) .. "\n")
        -- Refresh sees a picture dropped into the folder by hand.
        local f = io.open(paths.library .. "/Dropped by hand.png", "wb"); f:write("not really a png"); f:close()
        app:rescanAll()
        io.stderr:write("AFTER refresh names=" .. tostring(#app.names) .. " flash=" .. tostring(app.flash) .. "\n")
        -- the app's own state
        io.stderr:write("STATUS shipped=" .. tostring(app.shipped) .. " names=" .. tostring(#(app.names or {}))
            .. " pages=" .. tostring(app:pageCount()) .. "\n")
        for _i, n in ipairs(app.names or {}) do io.stderr:write("NAME " .. n .. "\n") end
        UIManager:quit()
    end, function() UIManager:quit() end)
end, function() UIManager:quit() end)
