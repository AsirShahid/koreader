-- Not a gate: paints School on the real packs, for a look. SCHOOL_PACKS=<folder of school_pack.py>
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local Data
local time = require("ui/time")
local function timed(name, fn) local t = time.now(); fn(); require("ui/uimanager"):forceRePaint(); H.say(name, time.to_ms(time.now() - t), "ms") end
local function top() return H.screen():top() end
H.run({
    { 1, function()
        H.dismissInfo()
        local shelf = H.shelf()
        shelf:discover()
        Data = require("shelf/items/school/data")
        Data.root = os.getenv("SCHOOL_PACKS")
        H.open("school"); H.shot("01-home")
    end },
    { 0.5, function() timed("open exam", function() H.screen():openExam("phd1") end); H.shot("02-exam") end },
    { 0.5, function() timed("open section", function() H.screen():openSection(Data.pack("phd1"), 4) end); H.shot("03-section") end },
    { 0.5, function() timed("guide", function() H.screen():openGuide(Data.pack("phd1"), 4) end); H.say("guide pages", top().f.pages); H.shot("04-guide1"); H.key("LPgFwd"); H.shot("05-guide2"); H.key("LPgFwd"); H.shot("06-guide3") end },
    { 0.5, function() top().page = top().f.pages - 1; H.screen():refreshBody(); H.shot("07-guide-end") end },
    { 0.5, function() H.screen():close(); H.screen():openCards(Data.pack("phd1"), 4); H.shot("08-card-hidden"); H.press("Show answer"); H.shot("09-card-shown") end },
    { 0.5, function() local c = top(); for i, it in ipairs(c.list) do if it.table then c:jump(i); break end end; H.shot("10-card-table") end },
    { 0.5, function() H.screen():close(); timed("question", function() H.screen():openSet(Data.pack("phd1"), { sec = 4, bank = "phd1-uworld" }) end); H.shot("11-q") end },
    { 0.5, function()
        local q = top(); local page, l
        for pg = 1, q.qf.pages do for _, x in ipairs(q.qf:links(pg)) do if x.uri == "c:B" then page, l = pg, x end end end
        while q.page < page do H.key("LPgFwd") end
        H.tapBody(q:pad() + 200, l.y0 + 10); H.shot("12-q-picked")
        H.holdBody(q:pad() + 200, l.y1 + 30); H.shot("13-q-crossed")
        H.say("key", q.q.key, "pick", q.pick)
        H.press("Check answer"); H.shot("14-expl1"); H.key("LPgFwd"); H.shot("15-expl2"); H.key("LPgBack"); H.key("LPgBack"); H.shot("16-q-done")
    end },
    { 0.5, function()
        local p = Data.pack("phd1"); local seen = {}
        for _, q in ipairs(p.questions) do if q.rows and not seen[q.mode] then seen[q.mode] = true; H.say("grid", q.mode, q.id); H.screen():openSet(p, { ids = { q.id } }); H.shot("17-grid-" .. q.mode)
            local v = top(); require("ui/uimanager"):forceRePaint(); H.say("pages", v:pages())
            for _, r in ipairs(q.rows) do v.pick[r.id] = q.choices[1].l end
            v:check(); H.shot("18-grid-" .. q.mode .. "-expl"); v.page = v:qpages(); H.screen():refreshBody(); H.shot("19-grid-" .. q.mode .. "-done"); H.screen():close() end end
        local n = 0
        for _, q in ipairs(p.questions) do if (q.stem:find("data%-f") or q.stem:find("<table")) and n < 4 then n = n + 1; H.screen():openSet(p, { ids = { q.id } }); H.shot("20-fig" .. n); H.say("fig", q.id, top():pages()); H.screen():close() end end
    end },
    { 0.5, function() for _, id in ipairs({ "phd2", "bmd1" }) do H.screen():openExam(id); H.shot("30-" .. id); H.screen():openGuide(Data.pack(id), Data.pack(id).sections[3].n); H.shot("31-" .. id .. "-guide"); H.say(id, "guide pages", top().f.pages); H.key("LPgFwd"); H.shot("32-" .. id .. "-guide2"); H.screen():close(); H.screen():close() end end },
})
