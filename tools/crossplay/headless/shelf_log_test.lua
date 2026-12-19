-- What Bookshelf's shelves are set to, in the device log (crossplay_shelflog.lua), headless with the pinned Kinda
-- and Bookshelf loaded (KO_EXTRA_PLUGINS, as hooks_health_test).
--   * a shelf as a line: the Recent shelf as Bookshelf ships it with the AMBOSS folder left out, and the shelf of
--     Asir's photo of Dec 19 (list, two rows, Series boxes, nothing left out: "AMBOSS shown");
--   * "AMBOSS left out" goes by the folders a shelf leaves out: the AMBOSS folder or one it is in, not a folder
--     beside it or inside it; the AMBOSS shelf itself is not asked;
--   * the lines are written at a start, not again before a log goes up while nothing changed, and again once
--     something did (with the new setting in them);
--   * with the real Bookshelf: its own shelves are read through its tab model, a change saved through that model
--     shows in the next lines, and nothing about the shelves is changed by reading them;
--   * CrossPlay's init wrote them at this start, and its log upload writes them when they changed.
-- SHELFLOG_MUTANT=always (written before every log, changed or not) and noamboss (no AMBOSS word): each must fail.
-- Run: KO_EXTRA_PLUGINS="$TP/kinda.koplugin $TP/bookshelf.koplugin" tools/crossplay/headless/run.sh \
--        tools/crossplay/headless/shelf_log_test.lua SHOTS 150
local UIManager = require("ui/uimanager")
local logger = require("logger")

local failed, total = 0, 0
local function check(name, ok, extra)
    total = total + 1
    io.stderr:write(string.format("CHECK %-92s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end

UIManager:scheduleIn(3, function()
    local ok_all, err_all = pcall(function()
        local ShelfLog = require("crossplay_shelflog")
        local Hooks = require("crossplay_hooks")
        local FM = require("apps/filemanager/filemanager")
        local cp = FM.instance and FM.instance.crossplay
        local CP = cp and getmetatable(cp).__index
        local AMB = "/mnt/ext1/Books/AMBOSS"

        -- 0. What init did at this start, before anything here touches it.
        local sig_at_start = ShelfLog.last_sig
        local state_at_start = Hooks.state[ShelfLog.HOOK_ID] and Hooks.state[ShelfLog.HOOK_ID].state
        check("[init] Bookshelf is loaded and its shelves were written at this start", Hooks.inUse("bookshelf") == true
            and type(sig_at_start) == "string" and sig_at_start:find("CrossPlay SHELF 1/", 1, true) == 1
            and CP ~= nil and CP.shelves_logged == true, tostring(state_at_start) .. " / " .. tostring(sig_at_start):sub(1, 60))
        check("[init] the hook reports ok", state_at_start == "ok", tostring(state_at_start))

        -- Every logger.info line from here on.
        local lines = {}
        local real_info = logger.info
        logger.info = function(...)
            local parts = {}
            for i = 1, select("#", ...) do parts[#parts + 1] = tostring((select(i, ...))) end
            lines[#lines + 1] = table.concat(parts, " ")
            return real_info(...)
        end
        local function shelfLines(from)
            local out = {}
            for i = from or 1, #lines do
                if lines[i]:find("^CrossPlay SHEL") then out[#out + 1] = lines[i] end
            end
            return out
        end

        -- 1. A shelf as a line.
        local function recent(extra)
            local t = { id = "recent", label = "Recent", source = { kind = "recent" }, enabled = true, view_mode = "list",
                filter = { folders = { exclude = { [AMB] = true } } }, sort_priority = { { key = "last_opened", reverse = true } } }
            for k, v in pairs(extra or {}) do t[k] = v end
            return t
        end
        local shipped = ShelfLog.describe(recent(), 2, 5, AMB)
        check("[line] Recent as Bookshelf ships it, with the AMBOSS folder left out", shipped
            == 'CrossPlay SHELF 2/5 "Recent": source recent; list; sort last_opened desc; filters leaves out ' .. AMB .. "; AMBOSS left out",
            shipped)
        local photo = ShelfLog.describe(recent({ filter = {}, list_rows = 2, series_boxes = true }), 2, 5, AMB)
        check("[line] the shelf of the photo: two rows, Series boxes, nothing left out", photo
            == 'CrossPlay SHELF 2/5 "Recent": source recent; list, rows 2, series boxes; sort last_opened desc; filters none; AMBOSS shown',
            photo)
        local function ends(tab, word)
            local l = ShelfLog.describe(tab, 1, 1, AMB)
            return l:sub(-#word) == word, l
        end
        check("[amboss] a folder the AMBOSS folder is in counts as left out", ends(recent({ filter = { folders = { exclude = { ["/mnt/ext1/Books"] = true } } } }), "; AMBOSS left out"))
        check("[amboss] ... with a slash at its end too", ends(recent({ filter = { folders = { exclude = { [AMB .. "/"] = true } } } }), "; AMBOSS left out"))
        check("[amboss] a folder beside it does not", ends(recent({ filter = { folders = { exclude = { [AMB .. "2"] = true } } } }), "; AMBOSS shown"))
        check("[amboss] a folder inside it does not", ends(recent({ filter = { folders = { exclude = { [AMB .. "/PHD"] = true } } } }), "; AMBOSS shown"))
        check("[amboss] a folder switched off in the list does not", ends(recent({ filter = { folders = { exclude = { [AMB] = false } } } }), "; AMBOSS shown"))
        local own = ShelfLog.describe({ id = "amboss", label = "AMBOSS", source = { kind = "amboss" }, filter = {}, enabled = true }, 5, 5, AMB)
        check("[amboss] the AMBOSS shelf itself is not asked", own == 'CrossPlay SHELF 5/5 "AMBOSS": source amboss; covers; sort default; filters none', own)
        check("[amboss] no AMBOSS folder known: nothing is said", ShelfLog.describe(recent(), 1, 1, nil):find("AMBOSS left out", 1, true) == nil
            and ShelfLog.describe(recent(), 1, 1, nil):find("AMBOSS shown", 1, true) == nil)
        local more = ShelfLog.describe({ id = "x", label = "School", enabled = false, source = { kind = "folder", id = "/mnt/ext1/Books/School" },
            view_mode = "auto", view_level2 = "spines", list_columns = 2, series_boxes = "plain", group_display = "collage",
            filter = { status = { reading = true, unread = true, finished = false }, series_membership = "in_series",
                folders = { include = { ["/mnt/ext1/Books/School"] = true } } },
            sort_priority = { { key = "author_surname" }, { key = "series_index", reverse = true } } }, 3, 4, AMB)
        check("[line] a shelf that is off, on Auto, with other filters and two sort levels", more
            == 'CrossPlay SHELF 3/4 "School" (off): source folder /mnt/ext1/Books/School; auto (top covers, inside spines), columns 2, '
            .. 'series boxes (plain), tiles collage; sort author_surname, series_index desc; filters only /mnt/ext1/Books/School; '
            .. 'series_membership in_series; status (2); AMBOSS shown', more)
        local odd = ShelfLog.lines({ "not a shelf", { id = "y", filter = 5, sort_priority = "x", source = 7 }, recent() }, AMB)
        check("[line] what is not a shelf, or is oddly filled in, still gets a line and raises nothing", #odd == 3
            and odd[1] == "CrossPlay SHELF 1/3: not a shelf" and odd[2] == 'CrossPlay SHELF 2/3 "y": source y; covers; sort default; filters none; AMBOSS shown'
            and odd[3]:find('^CrossPlay SHELF 3/3 "Recent"') ~= nil, table.concat(odd, " || "))

        -- 2. When the lines are written.
        local tabs = { { id = "all", label = "Home", source = { kind = "library" }, filter = {}, enabled = true }, recent() }
        ShelfLog.last_sig = nil
        local from = #lines + 1
        local n1 = ShelfLog.log("start", { tabs = tabs, amboss_dir = AMB })
        local got = shelfLines(from)
        check("[when] a start writes a heading and a line a shelf", n1 == 2 and #got == 3
            and got[1] == "CrossPlay SHELVES: 2 shelf(s) in Bookshelf (at this start)" and got[3]:find('"Recent": source recent; list;', 1, true) ~= nil,
            table.concat(got, " || "))
        from = #lines + 1
        local n2 = ShelfLog.log("upload", { tabs = tabs, amboss_dir = AMB })
        check("[when] before a log goes up with nothing changed: nothing is written", n2 == 0 and #shelfLines(from) == 0,
            n2 .. ", " .. #shelfLines(from))
        tabs[2].series_boxes = true
        tabs[2].filter = {}
        from = #lines + 1
        local n3 = ShelfLog.log("upload", { tabs = tabs, amboss_dir = AMB })
        got = shelfLines(from)
        check("[when] ... with a setting changed: all of them, saying so, with the new setting", n3 == 2 and #got == 3
            and got[1] == "CrossPlay SHELVES: 2 shelf(s) in Bookshelf (changed since the last lines)"
            and got[3]:find("series boxes; sort last_opened desc; filters none; AMBOSS shown", 1, true) ~= nil, table.concat(got, " || "))
        from = #lines + 1
        check("[when] ... and not a second time", ShelfLog.log("upload", { tabs = tabs, amboss_dir = AMB }) == 0 and #shelfLines(from) == 0)
        from = #lines + 1
        check("[when] the next start writes them whether or not anything changed", ShelfLog.log("start", { tabs = tabs, amboss_dir = AMB }) == 2
            and #shelfLines(from) == 3)

        -- 3. The real Bookshelf.
        local TabModel = require("lib/bookshelf_tab_model")
        local function dumpTabs() return require("dump")(TabModel.load()) end
        -- (what the shelves are set to, as the lines say it: saving through the model may add empty fields)
        local function settings() return table.concat(ShelfLog.lines(TabModel.load(), AMB), "\n") end
        local before, settings_before = dumpTabs(), settings()
        local real = TabModel.load()
        ShelfLog.last_sig = nil
        from = #lines + 1
        local n4 = ShelfLog.log("start")
        got = shelfLines(from)
        local recent_line
        for _i, l in ipairs(got) do if l:find('"Recent"', 1, true) then recent_line = l end end
        check("[bookshelf] its own shelves are read: a line each", n4 == #real and #real >= 4 and #got == #real + 1, n4 .. " of " .. #real)
        check("[bookshelf] Recent is the list Bookshelf ships, and says whether AMBOSS is left out", recent_line ~= nil
            and recent_line:find('"Recent": source recent; list', 1, true) ~= nil
            and (recent_line:find("; AMBOSS left out$") ~= nil or recent_line:find("; AMBOSS shown$") ~= nil), tostring(recent_line))
        check("[bookshelf] reading them changed nothing", dumpTabs() == before)
        check("[bookshelf] the hook reports ok", Hooks.state[ShelfLog.HOOK_ID].state == "ok", Hooks.state[ShelfLog.HOOK_ID].state)
        -- A change saved the way Bookshelf's shelf editor saves it.
        local edited = TabModel.load()
        for _i, t in ipairs(edited) do
            if t.id == "recent" then t.series_boxes = true; t.list_rows = 2 end
        end
        TabModel.save(edited)
        from = #lines + 1
        -- Through CrossPlay's own upload (no sync server is set here, so nothing goes up; the lines are written first).
        local oku, erru = pcall(function() cp:uploadLogBackground() end)
        got = shelfLines(from)
        recent_line = nil
        for _i, l in ipairs(got) do if l:find('"Recent"', 1, true) then recent_line = l end end
        check("[upload] CrossPlay's log upload writes them once a shelf setting changed", oku and #got == #real + 1
            and got[1]:find("changed since the last lines", 1, true) ~= nil and recent_line ~= nil
            and recent_line:find("list, rows 2, series boxes;", 1, true) ~= nil, tostring(erru or recent_line))
        from = #lines + 1
        pcall(function() cp:uploadLogBackground() end)
        check("[upload] ... and not again with the next one", #shelfLines(from) == 0, tostring(#shelfLines(from)))
        -- As it was.
        local back = TabModel.load()
        for _i, t in ipairs(back) do
            if t.id == "recent" then t.series_boxes = nil; t.list_rows = nil end
        end
        TabModel.save(back)
        check("[bookshelf] the shelves are set as they were", settings() == settings_before)
        local titles = false
        for _i, l in ipairs(shelfLines(1)) do
            if l:find("%.epub") then titles = true end
        end
        check("[lines] no book's file is named in any of them", not titles)
        logger.info = real_info
    end)
    if not ok_all then check("the test ran to its end", false, tostring(err_all)) end
    -- (the verdict line as release_gates.py reads it: capitals and PASS, nothing after)
    io.stderr:write(failed == 0 and total > 0 and "SHELFLOG PASS\n" or string.format("SHELFLOG FAIL %d of %d\n", failed, total))
    UIManager:quit()
end)
