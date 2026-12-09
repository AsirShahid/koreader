-- Opens every shelf item (Games and Apps), checks it starts and paints without a Lua error, takes a
-- screenshot, closes it, and checks the screen comes back to the file browser.
--   KO_DISPLAY=:95 tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/all_items_smoke.lua <shots dir> 900
-- SHELF_ONLY=id1,id2 limits the run to some items.
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local UIManager = require("ui/uimanager")
local logger = require("logger")

local only
if os.getenv("SHELF_ONLY") and os.getenv("SHELF_ONLY") ~= "" then
    only = {}
    for id in os.getenv("SHELF_ONLY"):gmatch("[^,]+") do only[id] = true end
end

-- Count paint errors: GameScreen's Canvas logs "shelf: paintBody failed" through logger.err.
local errors = {}
local orig_err = logger.err
logger.err = function(...)
    local parts = {}
    for i = 1, select("#", ...) do parts[i] = tostring(select(i, ...)) end
    local line = table.concat(parts, " ")
    if line:find("shelf:") then table.insert(errors, line) end
    return orig_err(...)
end

local steps = {}
local function add(delay, fn) table.insert(steps, { delay, fn }) end

add(0.5, function()
    local shelf = H.shelf()
    H.check("shelf plugin loaded", shelf ~= nil)
    for _i, folder in ipairs({ "games", "apps" }) do
        local list = shelf:items(folder)
        H.say(folder .. ": " .. #list .. " items")
        shelf:showFolder(folder)
        H.shot("smoke-folder-" .. folder)
        H.closeDialogs()
    end
end)

local shelf_items
add(0.5, function()
    shelf_items = {}
    for _i, folder in ipairs({ "games", "apps" }) do
        for _j, desc in ipairs(H.shelf():items(folder)) do
            if not only or only[desc.id] then table.insert(shelf_items, desc) end
        end
    end
    H.say("testing " .. #shelf_items .. " items")
end)

-- One open/check/close cycle per item; the list is only known at run time, so walk it with an index.
local idx = 0
local function cycle()
    idx = idx + 1
    local desc = shelf_items[idx]
    if not desc then return end
    local before = #errors
    local fm = H.shelf().ui
    local ok, err = pcall(function() H.shelf():openItem(desc) end)
    H.current = H.top()
    UIManager:forceRePaint()
    -- Built-in items (Weather, News) may open a view or just change the file browser folder.
    local opened = ok and (desc.open ~= nil or (H.current ~= nil and H.current ~= fm))
    H.check(desc.id .. ": opens", opened, err)
    if opened and H.current.setup_error then
        H.check(desc.id .. ": setup ran", false, H.current.setup_error)
    end
    H.shot("smoke-" .. desc.folder .. "-" .. desc.id)
    H.check(desc.id .. ": paints without errors", #errors == before, errors[#errors])
    -- Close dialogs and the item.
    for _k = 1, 8 do
        local top = H.top()
        if not top or top == fm then break end
        if top.close and top.item_id then top:close() else UIManager:close(top) end
        UIManager:forceRePaint()
    end
    H.check(desc.id .. ": closes back to the file browser", H.top() == fm)
    return "wait"
end

add(0.5, function()
    if idx < #shelf_items then
        cycle()
        return "wait"
    end
end)

add(0.5, function()
    H.check("every item tested", idx >= #shelf_items, idx .. "/" .. #shelf_items)
    logger.err = orig_err
end)

H.run(steps)
