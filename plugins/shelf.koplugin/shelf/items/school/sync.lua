--[[--
School's side of the sync: answers both ways, then new packs and their pictures (reader-inbox's /inbox/school/...).

Sync.request(ids) is made on the UI side (it reads the answers), Sync.run(creds, request) does the network part and may
run in a subprocess, and Sync.apply(result) takes its plain values in, on the UI side again. Packs and pictures are
written by Sync.run itself, a file at a time, so a sync that is stopped goes on where it was.

Who calls it: Sync & update (crossplay_syncall.lua, stage "school"), the School shelf's swipe down, and the app itself
for the answers alone when Wi-Fi is on anyway (Sync.quiet): it never turns Wi-Fi on for that.
]]

local Data = require("shelf/items/school/data")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")

local Sync = { BATCH_FILES = 40, BATCH_BYTES = 2500000 }

function Sync.creds(ui)
    local ok, Store = pcall(require, "amboss_store")
    if not ok or type(Store) ~= "table" then return nil, "AMBOSS is not installed." end
    local creds, why = Store.getCredentials(ui)
    if not creds then return nil, why end
    return { server = creds.server, headers = Store.authHeaders(creds) }
end

--- The answers to send: of these exams, or of every one on this reader. `get`: an exam to bring whatever its day is.
function Sync.request(ids, get)
    if not ids then
        ids = {}
        for _i, p in ipairs(Data.manifest().packs) do if Data.have(p.id) then ids[#ids + 1] = p.id end end
    end
    local r = { ids = ids, body = {}, at = {}, get = get }
    for _i, id in ipairs(ids) do r.body[id], r.at[id] = Data.body(id) end
    return r
end

local function progress(creds, net, request, out)
    for _i, id in ipairs(request.ids) do
        local res, err = net.putJSON(creds.server .. "/inbox/school/progress/" .. id, request.body[id], creds.headers, "SCHOOL-ANS")
        if res and res.ok then out.progress[id] = res else out.err = out.err or tostring(err) end
    end
end

--- "<name> <bytes>\n<the bytes>" again and again, into files. Returns how many were written, or nil and why.
function Sync.unpack(path, dir, want)
    local f = io.open(path, "rb")
    if not f then return nil, "nothing came" end
    local n = 0
    while true do
        local line = f:read("*l")
        if not line then break end
        local name, size = line:match("^(%x+%.%a+) (%d+)$")
        size = tonumber(size)
        if not name or not want[name] or size ~= want[name].b then
            f:close()
            return nil, "the pictures did not come as listed"
        end
        local s = f:read(size)
        if not s or #s ~= size then
            f:close()
            return nil, "the pictures were cut short"
        end
        if not Data.writeFile(dir .. "/" .. name, s) then
            f:close()
            return nil, "no room for the pictures"
        end
        n = n + 1
    end
    f:close()
    return n
end

--- The pictures of a pack that are not here yet.
function Sync.missing(pack)
    local t = {}
    for name, v in pairs(pack.files or {}) do
        if lfs.attributes(Data.filesDir() .. "/" .. name, "size") ~= v.b then t[#t + 1] = name end
    end
    table.sort(t)
    return t
end

local function pictures(creds, net, pack, out)
    local todo = Sync.missing(pack)
    local i = 1
    while i <= #todo do
        local names, bytes = {}, 0
        while i <= #todo and #names < Sync.BATCH_FILES and (bytes == 0 or bytes + pack.files[todo[i]].b < Sync.BATCH_BYTES) do
            names[#names + 1] = todo[i]
            bytes = bytes + pack.files[todo[i]].b + #todo[i] + 2 + #tostring(pack.files[todo[i]].b)
            i = i + 1
        end
        local tmp = Data.dir() .. "/pictures.blob"
        local ok, err = net.download(creds.server .. "/inbox/school/files/" .. table.concat(names, ","), tmp, creds.headers, bytes, "SCHOOL-PIC")
        local n
        if ok then n, err = Sync.unpack(tmp, Data.filesDir(), pack.files) end
        os.remove(tmp)
        if not n then
            out.err = out.err or tostring(err)
            return false
        end
        out.pictures = out.pictures + n
    end
    return true
end

--- Pictures no pack here names any more.
function Sync.sweep(packs)
    local used, n = {}, 0
    for _i, p in ipairs(packs) do for name in pairs(p.files or {}) do used[name] = true end end
    local gone = {}
    for name in lfs.dir(Data.filesDir()) do
        if name:match("^%x+%.%a+$") and #name == 24 and not used[name] then gone[#gone + 1] = name end
    end
    for _i, name in ipairs(gone) do if os.remove(Data.filesDir() .. "/" .. name) then n = n + 1 end end
    return n
end

--- The network part. Returns { ok, err, progress = { [id] = merged }, at, packs = { id, ... } new ones, pictures = n }.
function Sync.run(creds, request, opts)
    local net = opts and opts.net or require("crossplay_net")
    local out = { progress = {}, at = request.at, packs = {}, pictures = 0 }
    progress(creds, net, request, out)
    if opts and opts.answers_only then
        out.ok = out.err == nil
        return out
    end
    Data.makeDirs()
    local m, err = net.getJSON(creds.server .. "/inbox/school/manifest", creds.headers, "SCHOOL-LIST")
    if not m or type(m.packs) ~= "table" then
        out.err = out.err or tostring(err or "no list of exams")
        return out
    end
    local old = {}
    for _i, p in ipairs(Data.manifest().packs) do old[p.id] = Data.have(p.id) and p.sha256 or nil end
    local all, whole = {}, true
    for _i, p in ipairs(m.packs) do
        if Data.wanted(p) or request.get == p.id then
            local have = old[p.id] == p.sha256
            if not have then
                local ok, derr = net.download(creds.server .. "/inbox/school/pack/" .. p.id, Data.packPath(p.id), creds.headers, p.bytes, "SCHOOL-PACK", p.sha256)
                if ok then out.packs[#out.packs + 1] = p.id else out.err, whole = out.err or tostring(derr), false end
                have = ok
            end
            if not have and old[p.id] then p.sha256 = old[p.id] end -- the old one is still what is here: ask again next time
            local pack = Data.have(p.id) and Data.readJSON(Data.packPath(p.id))
            if pack then
                all[#all + 1] = pack
                if not pictures(creds, net, pack, out) then whole = false end
            end
        end
    end
    -- After the packs, so a list is never ahead of what is here.
    Data.writeFile(Data.dir() .. "/manifest.json", require("rapidjson").encode({ schema = 1, packs = m.packs }))
    if whole then out.swept = Sync.sweep(all) end
    -- An exam that has just come: the answers given on the site.
    local fresh = { ids = {}, body = {}, at = {} }
    for _i, id in ipairs(out.packs) do
        if not out.progress[id] then
            fresh.ids[#fresh.ids + 1] = id
            fresh.body[id], fresh.at[id] = Data.body(id)
            out.at[id] = fresh.at[id]
        end
    end
    progress(creds, net, fresh, out)
    out.ok = out.err == nil
    return out
end

--- Takes what came. Returns { sent, came, packs, pictures }: answers the site took, answers new here.
function Sync.apply(res)
    local sum = { sent = 0, came = 0, packs = #(res.packs or {}), pictures = res.pictures or 0 }
    if not res.progress then return sum end
    if sum.packs > 0 then Data.forget() end
    for id, merged in pairs(res.progress) do
        local came = Data.applyMerged(id, merged, res.at[id] or 0)
        sum.came = sum.came + came
        sum.sent = sum.sent + (tonumber(merged.counts and merged.counts.answers) or 0)
    end
    Data.log(string.format("sync: %d answer(s) sent, %d came, %d pack(s), %d picture(s)%s", sum.sent, sum.came, sum.packs,
        sum.pictures, res.err and (", " .. res.err) or ""))
    return sum
end

local job

--- A request in the background: Wi-Fi is never turned on for it. `after(sum, res)` when it is through.
local function background(ui, request, opts, max_s, after)
    if job then return false end
    local NetworkMgr = require("ui/network/manager")
    if not NetworkMgr:isOnline() then return false end
    local creds = Sync.creds(ui)
    if not creds then return false end
    job = require("shelf/lib/bgrequest").start(function() return Sync.run(creds, request, opts) end, { max_s = max_s })
    if not job then return false end
    local UIManager = require("ui/uimanager")
    local function poll()
        if not job then return end
        if not job:poll() then return UIManager:scheduleIn(0.7, poll) end
        local res, err = job.results and job.results[1], job.err
        job = nil
        if not res then
            logger.warn("School: not synced:", err)
            return
        end
        local ok, sum = pcall(Sync.apply, res)
        if not ok then logger.err("School:", sum) elseif after then after(sum, res) end
    end
    UIManager:scheduleIn(0.7, poll)
    return true
end

--- The answers of one exam.
function Sync.quiet(ui, id, after) return background(ui, Sync.request({ id }), { answers_only = true }, 45, after) end

--- Everything (the School shelf's swipe down).
function Sync.all(ui, after) return background(ui, Sync.request(), nil, 900, after) end

return Sync
