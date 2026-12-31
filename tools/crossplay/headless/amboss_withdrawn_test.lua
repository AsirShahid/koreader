-- AMBOSS withdrawn copies (Asir, Dec 16: "We can put this on the next build and then cause the deletions on the
-- next update/sync"). The server lists copies it withdrew in plan.withdrawn (e.g. the 14 duplicate revisions
-- of Dec 16); Store.removeWithdrawnCopies, run at the end of every AMBOSS sync, deletes a listed file only when
-- it is exactly the withdrawn copy, not open, never opened (no sidecar) and not a current plan path.
-- Dec 31: an opened class cut gives way to its new edition; its place and finished mark move, highlights keep it.
-- Run: tools/crossplay/headless/run.sh tools/crossplay/headless/amboss_withdrawn_test.lua SHOTS 90
local UIManager = require("ui/uimanager")
local DataStorage = require("datastorage")
local DocSettings = require("docsettings")
local util = require("util")
local lfs = require("libs/libkoreader-lfs")

local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-76s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local function finish()
    io.stderr:write(failed == 0 and "AMBOSS WITHDRAWN PASS\n" or ("AMBOSS WITHDRAWN FAIL " .. failed .. "\n"))
    UIManager:quit()
end

local root = os.getenv("CROSSPLAY_ROOT") or "/home/ubuntu/projects/koreader"
for _i, dir in ipairs({ "amboss.koplugin", "crossplay.koplugin" }) do
    package.path = root .. "/plugins/" .. dir .. "/?.lua;" .. package.path
end
local Store = require("amboss_store")
local BookSync = require("crossplay_booksync")

local function exists(p) return lfs.attributes(p, "mode") == "file" end
local function write(p, data)
    util.makePath(p:match("^(.*)/[^/]+$"))
    local fh = assert(io.open(p, "wb"))
    fh:write(data)
    fh:close()
end

UIManager:scheduleIn(2, function()
    local ok_run, err = xpcall(function()
        local data = DataStorage:getDataDir()
        local books = data .. "/books"
        util.makePath(data .. "/amboss")
        util.makePath(books)
        G_reader_settings:saveSetting("crossplay", { books_dir = books })
        local U = "AMBOSS/PHD/Unit 1/"
        local files = {
            keep_original = U .. "Alpha--r1.epub",          -- the copy that was updated in place: not listed
            dup = U .. "Alpha--r2.epub",                    -- withdrawn, exact, never opened: removed
            opened = U .. "Beta--r2.epub",                  -- withdrawn, exact, has a sidecar: kept
            changed = U .. "Gamma--r2.epub",                -- withdrawn, a different file now: kept
            open = U .. "Delta--r2.epub",                   -- withdrawn, exact, the open book: kept
            current = U .. "Epsilon--r1.epub",              -- withdrawn but the plan lists it as current: kept
            review = "AMBOSS/Review/PHD Unit 1 High-Yield Review--2026-12-12--r1.epub", -- withdrawn: removed
            outside = "Some Author/Novel.epub",             -- listed with a path outside AMBOSS/: kept
        }
        local content = {}
        for k, rel in pairs(files) do
            content[k] = "epub bytes for " .. k .. string.rep("x", 64)
            write(books .. "/" .. rel, content[k])
        end
        local sha = {}
        for k, rel in pairs(files) do sha[k] = BookSync.fileSha256(books .. "/" .. rel) end
        check("test files hashed", sha.dup and #sha.dup == 64)

        -- Beta was opened once on the reader: KOReader wrote its sidecar.
        local ds = DocSettings:open(books .. "/" .. files.opened)
        ds:saveSetting("percent_finished", 0.12)
        ds:flush()
        check("sidecar exists for the opened copy", DocSettings:hasSidecarFile(books .. "/" .. files.opened))
        -- Gamma: the withdrawn sha is of an older file; the file now at that path is different (same size).
        local gamma_old_sha = string.rep("a", 64)

        local function w(k, over)
            local e = { book_id = "amboss-" .. k, path = files[k], sha256 = sha[k],
                        bytes = #content[k] }
            for kk, vv in pairs(over or {}) do e[kk] = vv end
            return e
        end
        local plan = {
            v = 1,
            articles = {
                AL = { relpath = files.keep_original }, EP = { relpath = files.current },
            },
            review_books = { { relpath = "AMBOSS/Review/PHD Unit 1 High-Yield Review--2026-12-16--r2.epub" } },
            withdrawn = {
                w("dup"), w("opened"), w("changed", { sha256 = gamma_old_sha }), w("open"), w("current"),
                w("review"), w("outside"),
                { book_id = "amboss-dotdot", path = "AMBOSS/../escape.epub", sha256 = sha.dup, bytes = 10 },
                { book_id = "amboss-gone", path = U .. "Zeta--r2.epub", sha256 = sha.dup, bytes = 10 },
                "not a table",
            },
        }

        local res = Store.removeWithdrawnCopies(plan, { open_file = books .. "/" .. files.open })
        local kept = {}
        for _i, k in ipairs(res.kept) do kept[k.book_id] = k.reason end
        check("exact never-opened duplicate removed", not exists(books .. "/" .. files.dup))
        check("withdrawn review edition removed", not exists(books .. "/" .. files.review))
        check("removed list names exactly those two", #res.removed == 2, table.concat(res.removed, ","))
        check("copy with a sidecar kept", exists(books .. "/" .. files.opened)
            and (kept["amboss-opened"] or ""):match("reading state") ~= nil, kept["amboss-opened"])
        check("its sidecar untouched", DocSettings:hasSidecarFile(books .. "/" .. files.opened))
        check("different file at the path kept", exists(books .. "/" .. files.changed)
            and (kept["amboss-changed"] or ""):match("different file") ~= nil, kept["amboss-changed"])
        check("open book kept", exists(books .. "/" .. files.open) and kept["amboss-open"] == "open")
        check("path the plan lists as current kept", exists(books .. "/" .. files.current)
            and (kept["amboss-current"] or ""):match("current") ~= nil, kept["amboss-current"])
        check("path outside AMBOSS/ kept", exists(books .. "/" .. files.outside)
            and (kept["amboss-outside"] or ""):match("not a valid") ~= nil)
        check("'..' path refused", (kept["amboss-dotdot"] or ""):match("not a valid") ~= nil)
        check("non-table entry refused, no crash", kept["?"] ~= nil)
        check("missing file counted as absent", res.absent == 1, "absent=" .. tostring(res.absent))
        check("the updated original untouched", exists(books .. "/" .. files.keep_original))

        -- Same size, different bytes: Gamma's size matches but the hash does not.
        local res_size = Store.removeWithdrawnCopies({ withdrawn = { w("changed", { sha256 = gamma_old_sha }) } },
            { open_file = false })
        check("size match alone never deletes", exists(books .. "/" .. files.changed) and #res_size.removed == 0)

        -- Second run: nothing more removed; the two gone copies are absent.
        local res2 = Store.removeWithdrawnCopies(plan, { open_file = books .. "/" .. files.open })
        check("second run removes nothing", #res2.removed == 0 and res2.absent == 3, "absent=" .. tostring(res2.absent))

        -- No withdrawn list (old server / normal plan): nothing happens.
        local res3 = Store.removeWithdrawnCopies({ articles = {} })
        check("plan without withdrawn: no-op", #res3.removed == 0 and #res3.kept == 0)

        -- Class cuts Asir opened (Dec 31).
        local C, B = "AMBOSS/PHD/Unit 1 class cut/", "AMBOSS/BMD/Unit 1 class cut/"
        local cplan = { articles = {}, withdrawn = {} }
        local function cut(eid, over)
            local o = over or {}
            local old, new = (o.old_dir or C) .. eid .. "--r1.epub", C .. eid .. "--r3.epub"
            write(books .. "/" .. old, "old cut " .. eid)
            if not o.no_new then write(books .. "/" .. new, "new cut " .. eid) end
            local d = DocSettings:open(books .. "/" .. old)
            d:saveSetting("percent_finished", o.pct or 0.33)
            d:saveSetting("last_xpointer", "/body/DocFragment[3]/body/p[2]/text().0")
            d:saveSetting("summary", { status = o.status or "reading" })
            if o.annotations then d:saveSetting("annotations", o.annotations) end
            d:flush()
            cplan.articles[eid .. "-cut"] = { relpath = new, class_cut_of = eid, book_id = "amboss-" .. eid .. "-cut-r3" }
            cplan.withdrawn[#cplan.withdrawn + 1] = { book_id = "amboss-" .. eid .. "-cut-r1", path = old,
                sha256 = o.sha or BookSync.fileSha256(books .. "/" .. old), bytes = 0 }
            return books .. "/" .. old, books .. "/" .. new
        end
        local r_old, r_new = cut("Read", { old_dir = B })
        local f_old, f_new = cut("-Fin", { status = "complete", pct = 1 })
        local h_old = cut("High", { annotations = { { text = "mine", page = 1 } } })
        local n_old = cut("Late", { no_new = true })
        local x_old = cut("Other", { sha = string.rep("b", 64) })
        local s_old, s_new = cut("Seen")
        local sd = DocSettings:open(s_new); sd:saveSetting("percent_finished", 0.8); sd:flush()
        local ReadHistory = require("readhistory")
        ReadHistory:addItem(r_old, os.time())
        local cres = Store.removeWithdrawnCopies(cplan, { open_file = false })
        local why = {}
        for _i, k in ipairs(cres.kept) do why[k.book_id] = k.reason end
        check("[cut] six opened cuts: three replaced, three kept", #cres.removed == 3 and #cres.kept == 3,
            #cres.removed .. "/" .. #cres.kept)
        check("[cut] opened cut and its sidecar gone", not exists(r_old) and not DocSettings:hasSidecarFile(r_old))
        local nd = DocSettings:open(r_new)
        check("[cut] its place is in the new edition, across folders", nd:readSetting("percent_finished") == 0.33
            and (nd:readSetting("last_xpointer") or ""):match("p%[2%]") ~= nil)
        check("[cut] a finished cut stays finished", not exists(f_old) and Store.inspectLocalBook(f_new).status == "finished")
        check("[cut] highlights keep the old copy", exists(h_old) and DocSettings:hasSidecarFile(h_old)
            and (why["amboss-High-cut-r1"] or ""):match("highlights") ~= nil, why["amboss-High-cut-r1"])
        check("[cut] kept until the new edition is here", exists(n_old) and (why["amboss-Late-cut-r1"] or ""):match("not on this reader") ~= nil)
        check("[cut] a different file at the path is kept", exists(x_old))
        check("[cut] a new edition already opened keeps its own place", not exists(s_old)
            and DocSettings:open(s_new):readSetting("percent_finished") == 0.8)
        Store.savePlan(cplan)
        Store.followReplacedCuts()
        check("[cut] history follows to the new edition", ReadHistory:getIndexByFile(r_new) ~= nil
            and ReadHistory:getIndexByFile(r_old) == nil)

        -- Through syncWithServer, as on the reader (the Delta book is no longer open).
        write(books .. "/" .. files.dup, content.dup)
        local net = {
            putJSON = function() return { ok = true } end,
            getJSON = function(url)
                if url:match("/inbox/amboss/plan$") then return plan end
                return nil, "unexpected " .. url
            end,
        }
        local sres = Store.syncWithServer({ server = "https://example.invalid", username = "u", userkey = "k" }, net)
        check("sync reports removed copies", sres.ok and sres.removed_withdrawn == 2,
            "removed=" .. tostring(sres.removed_withdrawn))
        check("sync reports kept copies (opened, changed, current, 3 invalid)", sres.kept_withdrawn == 6, "kept=" .. tostring(sres.kept_withdrawn))
        check("sync removed the re-created duplicate and the now-closed book",
            not exists(books .. "/" .. files.dup) and not exists(books .. "/" .. files.open))
        check("plan saved with the withdrawn list", type(Store.loadPlan().withdrawn) == "table")
        check("opened copy still kept after sync", exists(books .. "/" .. files.opened))
    end, debug.traceback)
    if not ok_run then check("test ran without a Lua error", false, tostring(err)) end
    finish()
end)
