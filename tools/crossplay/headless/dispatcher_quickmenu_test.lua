-- Item 66: picking a QuickMenu position crashed KOReader (Verta, Dec 13 11:14: util.lua:251 via dispatcher.lua:1304).
-- KOReader's Dispatcher:addSubMenu built the position rows with `local actions = location[settings]` taken when
-- the menu was built: for a gesture or button with no action yet that is nil, and after the first action was
-- added every row threw; after "Nothing" replaced the table, a row wrote to the old one and the choice was lost.
-- The fork reads location[settings] when a row is used; CrossPlay's core-fix loader applies it to KOReader's own
-- file at start (core/diffs/frontend/dispatcher.lua.diff).
--
-- Here, in a real start with the patch file in place: the fixed Dispatcher (what `require` gives) passes every
-- check, and KOReader's own file, loaded on the side, still fails them (so the checks test the bug).
-- Run: KO_DISPLAY=:N tools/crossplay/headless/run.sh tools/crossplay/headless/dispatcher_quickmenu_test.lua SHOTS 90
local UIManager = require("ui/uimanager")
local failed, checks = 0, 0
local function check(name, ok, extra)
    checks = checks + 1
    if not ok then failed = failed + 1 end
    io.stderr:write(string.format("CHECK %-74s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
end

--- The crash scenarios against one Dispatcher; returns { [name] = true or why }.
local function scenarios(D)
    local r = {}
    local function posMenu(menu)
        for _, item in ipairs(menu) do
            if item.sub_item_table and item.text_func and tostring(item.text_func()):find("QuickMenu position", 1, true) then return item end
        end
    end
    local function rows(menu)
        local pos = posMenu(menu)
        local by = {}
        for _, sub in ipairs(pos and pos.sub_item_table or {}) do by[sub.text] = sub end
        return pos, by
    end
    local function tap(row)
        local ok, err = pcall(row.callback)
        return ok, err
    end
    local function action(order)
        return { reading_progress = true, settings = { order = { "reading_progress" }, show_as_quickmenu = true, quickmenu_position = order } }
    end

    -- 1. The first action, added while the menu of an empty gesture is open: every position row.
    do
        local caller, location, menu = { updated = false }, {}, {}
        D:addSubMenu(caller, menu, location, "k")
        location.k = action()
        local pos, by = rows(menu)
        local want = { top = { y = 0 }, bottom = { y = 1 }, left = { x = 0 }, right = { x = 1 } }
        local errs, wrong = {}, {}
        for _, name in ipairs({ "top", "bottom", "left", "right" }) do
            local row = by[name]
            if not row then errs[#errs + 1] = name .. " missing"
            else
                local ok, err = tap(row)
                if not ok then errs[#errs + 1] = name .. ": " .. tostring(err):match("[^\n]*")
                else
                    local p = location.k.settings and location.k.settings.quickmenu_position or {}
                    for axis, v in pairs(want[name]) do if p[axis] ~= v then wrong[#wrong + 1] = name end end
                    local okc, checked = pcall(row.checked_func)
                    if not (okc and checked) then wrong[#wrong + 1] = name .. " not ticked" end
                end
            end
        end
        local center_ok = true
        for _, row in ipairs(pos and pos.sub_item_table or {}) do
            if row.text == "center" then
                local ok, err = tap(row)
                if not ok then center_ok = false errs[#errs + 1] = "center: " .. tostring(err):match("[^\n]*") end
            end
        end
        r.first_action = (pos and pos.enabled_func() and #errs == 0 and #wrong == 0 and center_ok) or table.concat(errs, "; ") .. " " .. table.concat(wrong, ",")
        r.center_clears = (location.k.settings.quickmenu_position == nil) or "a position is left after both centers"
    end

    -- 2. "Nothing" replaces the gesture's table; an action is added again; a position is picked: it must be saved.
    do
        local caller, location, menu = { updated = false }, { k = action() }, {}
        D:addSubMenu(caller, menu, location, "k")
        location.k = {}                -- what "Nothing" does (dispatcher.lua, do_remove)
        location.k = action()          -- and what setValue does for the next action: a new table
        local _pos, by = rows(menu)
        local ok, err = by.bottom and tap(by.bottom)
        local p = location.k.settings.quickmenu_position
        r.after_nothing = (ok and p and p.y == 1) or (ok and "the choice went to the old table and was lost") or tostring(err)
    end

    -- 3. "gesture position" (gestures only), then a position again: one excludes the other.
    do
        local caller, location, menu = { updated = false }, {}, {}
        D:addSubMenu(caller, menu, location, "k")
        location.k = action()
        local _pos, by = rows(menu)
        local g = by["gesture position"]
        local ok1 = g and pcall(g.callback)
        local anchored = location.k.settings.anchor_quickmenu == true
        local ok2, err2 = by.top and tap(by.top)
        r.gesture_position = (ok1 and anchored and ok2 and location.k.settings.anchor_quickmenu == nil
            and location.k.settings.quickmenu_position and location.k.settings.quickmenu_position.y == 0) or tostring(err2 or "anchor or position wrong")
    end
    return r
end

UIManager:scheduleIn(1.0, function()
    local state = package.loaded["crossplay/core_state"]
    check("the patch file ran at start", type(state) == "table", state and "" or "no core state")
    check("the dispatcher fix is in use", state and state.active.dispatcher ~= nil, state and tostring(state.skipped.dispatcher or state.error))
    local fixed = require("dispatcher")
    local loader = package.preload["dispatcher"]
    local src = type(loader) == "function" and debug.getinfo(loader, "S").source or ""
    check("require(\"dispatcher\") is answered by the fix, under KOReader's own file name", src:find("frontend/dispatcher.lua", 1, true) ~= nil, src)

    local rf = scenarios(fixed)
    check("fixed: first action on an empty gesture, every position row works and is saved", rf.first_action == true, tostring(rf.first_action))
    check("fixed: center clears the position", rf.center_clears == true, tostring(rf.center_clears))
    check("fixed: after Nothing and a new action, the position is saved", rf.after_nothing == true, tostring(rf.after_nothing))
    check("fixed: gesture position, then a position", rf.gesture_position == true, tostring(rf.gesture_position))

    -- KOReader's own file, loaded on the side (not through the preload).
    local stock_path = package.searchpath("dispatcher", package.path)
    local chunk = stock_path and loadfile(stock_path)
    local okS, stock = pcall(chunk)
    check("KOReader's own dispatcher.lua loads on the side", okS and type(stock) == "table", tostring(stock_path))
    if okS and type(stock) == "table" then
        local rs = scenarios(stock)
        check("stock: first action on an empty gesture throws (the Verta crash)", rs.first_action ~= true
            and tostring(rs.first_action):find("attempt to index", 1, true) ~= nil, tostring(rs.first_action):sub(1, 120))
        check("stock: after Nothing and a new action, the choice is lost", rs.after_nothing ~= true, tostring(rs.after_nothing))
    end
    io.stderr:write(string.format("DISPATCHER QM %s: %d checks, %d failed\n", failed == 0 and "PASS" or "FAIL", checks, failed))
    UIManager:quit()
end)
