--[[--
What Bookshelf's shelves are set to, in the device log.

Asir, Dec 19, with a photo of the Recent shelf: "How'd I mess up the ux this time?" The AMBOSS articles he had
opened stood in Recent as one row, a series with "8 books", its name at the far left and a fan of covers at the
right. Two settings of that shelf give that row (Series boxes on, and the AMBOSS folder no longer left out of it),
and neither could be read on the server: the log said nothing about the shelves, so when they changed, and whether
they changed together, could not be answered.

The next day, about the same photo: "the description and stuff for the book I was reading wasn't showing up
anymore and instead the description for the books in the shelf was showing up." That is a third setting, and not
one of a shelf: Bookshelf gives the top panel the height its COVER GRID leaves (columns and rows, one pair for
every shelf, lists and spines too). Six columns and two rows in landscape leave the panel its minimum, where the
title and the author fit and the description is dropped; the list then has the room, and its rows grow.

So, one line for that pair and one line a shelf:

    CrossPlay SHELVES layout: cover grid columns 6, rows 2; gestures off: full_screen_up
    CrossPlay SHELF 2/5 "Recent": source recent; list, rows 2, series boxes; sort last_opened desc; filters none; AMBOSS shown

  * at each start, once Bookshelf's shelves can be read;
  * before a log goes up, when anything differs from the lines last written (a change made in Bookshelf's shelf
    editor is then in the very log that follows it).

Read only. Nothing about a shelf is changed here: the shelves are his (the AMBOSS rule: "Respect any later changes
he makes to tabs"). "AMBOSS shown" / "AMBOSS left out" is for a shelf of books: is the AMBOSS folder, or a folder
it is in, among the folders that shelf leaves out? The lines carry shelf names, folder paths and setting names,
never a book's title.
]]

local logger = require("logger")

local M = {
    HOOK_ID = "bookshelf.shelf_log",
    last_sig = nil, -- the lines last written, as one string
}

local MUTANT = os.getenv("SHELFLOG_MUTANT") or ""

local function sortedKeys(t)
    local out = {}
    if type(t) == "table" then
        for k, v in pairs(t) do
            if v then out[#out + 1] = tostring(k) end
        end
    end
    table.sort(out)
    return out
end

--- true when `path` is `folder` or lies in it.
function M.under(path, folder)
    if type(path) ~= "string" or type(folder) ~= "string" or folder == "" then return false end
    path, folder = path:gsub("/+$", ""), folder:gsub("/+$", "")
    if folder == "" then return true end -- "/"
    return path == folder or path:sub(1, #folder + 1) == folder .. "/"
end

--- Does this shelf leave the AMBOSS folder out? nil when the question does not apply (the AMBOSS shelf itself, or
-- no AMBOSS folder is known).
function M.leavesOut(tab, amboss_dir)
    if type(amboss_dir) ~= "string" or amboss_dir == "" then return nil end
    local kind = type(tab.source) == "table" and tab.source.kind or nil
    if tab.id == "amboss" or kind == "amboss" then return nil end
    local folders = type(tab.filter) == "table" and tab.filter.folders or nil
    for _i, f in ipairs(sortedKeys(type(folders) == "table" and folders.exclude or nil)) do
        if M.under(amboss_dir, f) then return true end
    end
    return false
end

local function viewText(tab)
    local parts = {}
    local mode = tab.view_mode
    if mode == "auto" then
        parts[#parts + 1] = string.format("auto (top %s, inside %s)", tostring(tab.view_level1 or "covers"),
            tostring(tab.view_level2 or "list"))
    elseif mode == "list" or mode == "spines" or mode == "covers" then
        parts[#parts + 1] = mode
    else
        parts[#parts + 1] = "covers" -- unset is covers (lib/bookshelf_view_mode.lua)
    end
    if tab.list_rows ~= nil then parts[#parts + 1] = "rows " .. tostring(tab.list_rows) end
    if tab.list_columns ~= nil then parts[#parts + 1] = "columns " .. tostring(tab.list_columns) end
    if tab.series_boxes then
        parts[#parts + 1] = "series boxes" .. (type(tab.series_boxes) == "string" and (" (" .. tab.series_boxes .. ")") or "")
    end
    if tab.group_display ~= nil then parts[#parts + 1] = "tiles " .. tostring(tab.group_display) end
    return table.concat(parts, ", ")
end

local function sortText(tab)
    local parts = {}
    for _i, lv in ipairs(type(tab.sort_priority) == "table" and tab.sort_priority or {}) do
        if type(lv) == "table" and lv.key then
            parts[#parts + 1] = tostring(lv.key) .. (lv.reverse and " desc" or "")
        end
    end
    return #parts > 0 and table.concat(parts, ", ") or "default"
end

local function filterText(tab)
    local parts = {}
    local filter = type(tab.filter) == "table" and tab.filter or {}
    for _i, dim in ipairs(sortedKeys(filter)) do
        local v = filter[dim]
        if dim == "folders" and type(v) == "table" then
            local inc, exc = sortedKeys(v.include), sortedKeys(v.exclude)
            if #inc > 0 then parts[#parts + 1] = "only " .. table.concat(inc, " | ") end
            if #exc > 0 then parts[#parts + 1] = "leaves out " .. table.concat(exc, " | ") end
        elseif type(v) == "table" then
            local n = 0
            for _k, on in pairs(v) do
                if type(on) == "table" then
                    for _k2, on2 in pairs(on) do if on2 then n = n + 1 end end
                elseif on then
                    n = n + 1
                end
            end
            if n > 0 then parts[#parts + 1] = dim .. " (" .. n .. ")" end
        elseif v ~= nil and v ~= false and v ~= "" and v ~= "both" then
            parts[#parts + 1] = dim .. " " .. tostring(v)
        end
    end
    return #parts > 0 and table.concat(parts, "; ") or "none"
end

--- One shelf, as a line.
function M.describe(tab, i, n, amboss_dir)
    if type(tab) ~= "table" then return string.format("CrossPlay SHELF %d/%d: not a shelf", i or 0, n or 0) end
    local src = type(tab.source) == "table" and tab.source or {}
    local source = tostring(src.kind or tab.id or "?")
    if src.id ~= nil then source = source .. " " .. tostring(src.id) end
    local line = string.format("CrossPlay SHELF %d/%d \"%s\"%s: source %s; %s; sort %s; filters %s", i or 0, n or 0,
        tostring(tab.label or tab.id or "?"), tab.enabled == false and " (off)" or "", source, viewText(tab), sortText(tab),
        filterText(tab))
    local out = M.leavesOut(tab, amboss_dir)
    if out ~= nil and MUTANT ~= "noamboss" then
        line = line .. (out and "; AMBOSS left out" or "; AMBOSS shown")
    end
    return line
end

--- Every shelf, in the bar's order.
function M.lines(tabs, amboss_dir)
    local out = {}
    tabs = type(tabs) == "table" and tabs or {}
    for i, tab in ipairs(tabs) do
        local ok, line = pcall(M.describe, tab, i, #tabs, amboss_dir)
        out[#out + 1] = ok and line or string.format("CrossPlay SHELF %d/%d: could not be described (%s)", i, #tabs,
            tostring(line):sub(1, 80))
    end
    return out
end

local function ambossDir()
    local ok, Store = pcall(require, "amboss_store")
    if ok and type(Store) == "table" and type(Store.ambossDir) == "function" then
        local okd, dir = pcall(Store.ambossDir)
        if okd and type(dir) == "string" then return (dir:gsub("/+$", "")) end
    end
    return nil
end

--- The cover grid and what else decides the top panel's size, as one line; nil without a settings store.
-- store: Bookshelf's settings store (read). gestures: its gesture list ({ IDS = { id = key } }), for the ones
-- switched off (several of them change these numbers: a pinch, a swipe on the top panel).
function M.layout(store, gestures)
    if type(store) ~= "table" or type(store.read) ~= "function" or MUTANT == "nolayout" then return nil end
    local function rd(key)
        local ok, v = pcall(store.read, key)
        if ok then return v end
        return nil
    end
    local function num(key)
        local v = rd(key)
        return v ~= nil and tostring(v) or "auto"
    end
    local parts = { "cover grid columns " .. num("bookshelf_columns"), "rows " .. num("bookshelf_rows") }
    local taken = rd("top_panel_rows_taken")
    if taken ~= nil then parts[#parts + 1] = "rows taken by the top panel " .. tostring(taken) end
    if rd("home_expanded") == true then parts[#parts + 1] = "full screen shelves" end
    local line = "CrossPlay SHELVES layout: " .. table.concat(parts, ", ")
    local off = {}
    for id, key in pairs(type(gestures) == "table" and type(gestures.IDS) == "table" and gestures.IDS or {}) do
        if rd(key) == false then off[#off + 1] = tostring(id) end
    end
    table.sort(off)
    if #off > 0 then line = line .. "; gestures off: " .. table.concat(off, ", ") end
    return line
end

--- Writes the lines. why: "start" (always, once Bookshelf's shelves can be read) or "upload" (only when they
-- differ from the lines last written). opts.tabs / opts.amboss_dir / opts.store / opts.gestures stand in for
-- Bookshelf's and AMBOSS's (tests; with opts.tabs and no opts.store there is no layout line).
-- Returns how many shelves were written.
function M.log(why, opts)
    opts = opts or {}
    local tabs = opts.tabs
    local store, gestures = opts.store, opts.gestures
    if not tabs then
        local Hooks = require("crossplay_hooks")
        if not Hooks.inUse("bookshelf") then
            Hooks.note(M.HOOK_ID, "n/a", "Bookshelf is not loaded")
            return 0
        end
        local TabModel = Hooks.target(M.HOOK_ID)
        if not TabModel then return 0 end
        local ok, loaded = pcall(TabModel.load)
        if not ok or type(loaded) ~= "table" then
            Hooks.note(M.HOOK_ID, "skipped", "bookshelf_tab_model.load raised: " .. tostring(loaded):sub(1, 80))
            return 0
        end
        Hooks.confirm(M.HOOK_ID)
        tabs = loaded
        local oks, st = pcall(require, "lib/bookshelf_settings_store")
        local okg, ge = pcall(require, "lib/bookshelf_gestures")
        store, gestures = oks and st or nil, okg and ge or nil
    end
    local lines = M.lines(tabs, opts.amboss_dir or ambossDir())
    local shelves = #lines
    local okl, layout = pcall(M.layout, store, gestures)
    if okl and layout then table.insert(lines, 1, layout) end
    local sig = table.concat(lines, "\n")
    if why ~= "start" and sig == M.last_sig and MUTANT ~= "always" then return 0 end
    local changed = M.last_sig ~= nil and sig ~= M.last_sig
    M.last_sig = sig
    logger.info(string.format("CrossPlay SHELVES: %d shelf(s) in Bookshelf (%s)", shelves,
        why == "start" and "at this start" or (changed and "changed since the last lines" or "before this log goes up")))
    for _i, line in ipairs(lines) do logger.info(line) end
    return shelves
end

return M
