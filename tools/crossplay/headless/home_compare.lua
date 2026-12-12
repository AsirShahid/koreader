-- Home-screen plugins on the Verta's KOReader, headless: what Asir would see at start.
-- HOME_PHASE=seed: open the books in HOME_READ ("|"-separated paths) one after another (history, statistics),
--                  set KOReader's home folder, then the start screen (HOME_START), and quit.
-- HOME_PHASE=boot: KOReader has just started (as after a restart); screenshot what is on top, check that
--                  CrossPlay's plugins are still loaded and nothing was disabled, and quit.
-- Driven by tools/crossplay/home/compare.sh.
local UIManager = require("ui/uimanager")
local ReaderUI = require("apps/reader/readerui")
local InfoMessage = require("ui/widget/infomessage")
local shots = os.getenv("KO_SHOTS")
local phase = os.getenv("HOME_PHASE")
local function say(...) io.stderr:write("HOME " .. table.concat({ ... }, " ") .. "\n") end
local function closeInfo()
    for k = #UIManager._window_stack, 1, -1 do
        local w = UIManager._window_stack[k].widget
        if getmetatable(w) == InfoMessage then UIManager:close(w) end
    end
end
local function stack()
    local names = {}
    for i = #UIManager._window_stack, 1, -1 do
        local w = UIManager._window_stack[i].widget
        names[#names + 1] = tostring(w.name or (w == ReaderUI.instance and "reader") or "?")
    end
    return table.concat(names, " > ")
end
local function shot(name)
    closeInfo()
    UIManager:setDirty("all", "full")
    UIManager:forceRePaint()
    require("device").screen:shot(shots .. "/" .. name .. ".png")
    say("shot", name, "stack:", stack())
end

if phase == "seed" then
    G_reader_settings:saveSetting("home_dir", os.getenv("HOME_BOOKS"))
    local books = {}
    for f in (os.getenv("HOME_READ") or ""):gmatch("[^|]+") do books[#books + 1] = f end
    local i = 0
    local function nextBook()
        i = i + 1
        if i > #books then
            UIManager:scheduleIn(3, function()
                shot("seed-after-last-close")
                if os.getenv("HOME_START") ~= "" then G_reader_settings:saveSetting("start_with", os.getenv("HOME_START")) end
                if os.getenv("HOME_SUI_DONE") == "1" then
                    -- SimpleUI: as if its Welcome Screen had been finished with the default layout.
                    local ok, err = pcall(function()
                        local S = require("infra/sui_store")
                        S:set("simpleui_onboarding_done", true)
                        S:flush()
                    end)
                    say("simpleui onboarding marked done", tostring(ok), tostring(err or ""))
                end
                say("start_with", tostring(G_reader_settings:readSetting("start_with")))
                G_reader_settings:flush()
                UIManager:quit()
            end)
            return
        end
        ReaderUI:showReader(books[i])
        UIManager:scheduleIn(5, function()
            if ReaderUI.instance then
                -- Turn a few pages so the book has some progress.
                for _k = 1, 6 do ReaderUI.instance:handleEvent(require("ui/event"):new("GotoViewRel", 1)) end
                ReaderUI.instance:onClose()
            end
            UIManager:scheduleIn(3, nextBook)
        end)
    end
    nextBook()
else
    UIManager:scheduleIn(tonumber(os.getenv("HOME_WAIT") or "8"), function()
        shot("home")
        local FM = require("apps/filemanager/filemanager")
        local fm = FM.instance
        local loaded = {}
        for _i, p in ipairs({ "crossplay", "shelf", "buttonshortcuts", "coverbrowser" }) do
            loaded[#loaded + 1] = p .. "=" .. tostring(fm and fm[p] ~= nil)
        end
        say("plugins", table.concat(loaded, " "))
        local dis = G_reader_settings:readSetting("plugins_disabled") or {}
        local d = {}
        for k, v in pairs(dis) do if v then d[#d + 1] = k end end
        say("disabled", #d > 0 and table.concat(d, ",") or "none")
        say("start_with", tostring(G_reader_settings:readSetting("start_with")))
        UIManager:quit()
    end)
end
