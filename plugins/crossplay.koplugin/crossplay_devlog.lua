--[[--
Device log for the CrossPlay plugin: KOReader's own log (crash.log) goes up to the sync server, as
CrossPlay firmware 2.1.0-ble.28 does on the X4 Pro.

KOReader already writes every logger line to crash.log (the PocketBook launcher redirects stdout and
stderr there), so nothing new is captured here; this module sends what the server has not seen to
PUT <sync server>/inbox/log with the progress sync login.

The launcher keeps only the LAST 500 KB of crash.log at every start (`tail -c 500000`), cutting from the
front, so a byte offset alone goes stale across a restart. The cursor is therefore an offset plus the
64 bytes that end there; when those bytes are not where the offset says, they are searched for, and the
generation number bumps so the server's duplicate check (same generation, earlier offset) does not
mistake the relocated chunk for a resend.

The pure functions (relocate, nextChunk) take strings and tables only, so plain LuaJIT can test them.
`upload` does file and network I/O and is meant to run inside a Trapper subprocess: it returns the new
cursor and never writes settings.
]]

local DevLog = {}

DevLog.FINGERPRINT_BYTES = 64
DevLog.CHUNK_BYTES = 32 * 1024
-- One upload brings the server up to date with all the launcher keeps of crash.log over a start (500 KB). It was
-- 5 parts (160 KB) until 0.5.10: on Dec 21 2026 the Verta had not synced for two and a half days, and its two
-- uploads a minute apart (the sync's, and the one after the update's restart) ended at 09:39 of a log that ran
-- to 12:03, with the new version's start in the part that stayed on the reader. A part took half a second there.
DevLog.MAX_CHUNKS = 16
-- The server refuses bodies over 96 KiB; JSON escaping can grow text, so stay well under.
DevLog.MAX_BODY_BYTES = 90 * 1024
-- The first upload ever, or one after the place was lost, starts this far from the end.
DevLog.FIRST_TAIL_BYTES = 128 * 1024

--- Where the next unsent byte is in `content`, given the saved cursor.
-- @tparam string content the whole log file as it is now
-- @tparam table cursor { gen = n, offset = n, fp = string } or nil for a first upload
-- @treturn table { gen, offset, lost } where lost is true when the old place could not be found
function DevLog.relocate(content, cursor)
    local size = #content
    if not cursor or type(cursor.offset) ~= "number" then
        return { gen = 0, offset = math.max(0, size - DevLog.FIRST_TAIL_BYTES), lost = false }
    end
    local gen = tonumber(cursor.gen) or 0
    local offset = cursor.offset
    local fp = cursor.fp or ""
    if fp == "" then
        -- Nothing was ever sent from this file: an offset of 0 is still right if the file did not shrink.
        if offset <= size then return { gen = gen, offset = offset, lost = false } end
        return { gen = gen + 1, offset = math.max(0, size - DevLog.FIRST_TAIL_BYTES), lost = true }
    end
    if offset <= size and offset >= #fp and content:sub(offset - #fp + 1, offset) == fp then
        return { gen = gen, offset = offset, lost = false }
    end
    -- Trimmed from the front: the same bytes are now earlier. Search with a plain find; the LAST match
    -- is the right one if the fingerprint happens to repeat (a repeated line).
    local found, start = nil, 1
    while true do
        local s, e = content:find(fp, start, true)
        if not s then break end
        found = e
        start = s + 1
    end
    if found then
        return { gen = gen + 1, offset = found, lost = false }
    end
    return { gen = gen + 1, offset = math.max(0, size - DevLog.FIRST_TAIL_BYTES), lost = true }
end

--- The next chunk to send from `offset`: at most `limit` bytes, ending on a newline when one is in
-- the second half of the chunk (so a line is rarely split across two uploads).
-- @treturn string|nil chunk, or nil when there is nothing to send
function DevLog.nextChunk(content, offset, limit)
    limit = limit or DevLog.CHUNK_BYTES
    if offset >= #content then return nil end
    local chunk = content:sub(offset + 1, offset + limit)
    if #chunk == limit and offset + limit < #content then
        local last_nl = nil
        local pos = 1
        while true do
            local s = chunk:find("\n", pos, true)
            if not s then break end
            last_nl = s
            pos = s + 1
        end
        if last_nl and last_nl > limit / 2 then chunk = chunk:sub(1, last_nl) end
    end
    return chunk
end

--- The 64 bytes that end at offset (fewer near the start of the file).
function DevLog.fingerprint(content, offset)
    return content:sub(math.max(1, offset - DevLog.FINGERPRINT_BYTES + 1), offset)
end

--- The server's file name for this reader: letters, digits, dot, dash and underscore only.
function DevLog.deviceName(model)
    local m = tostring(model or "reader"):lower():gsub("[^a-z0-9]+", "-"):gsub("^-+", ""):gsub("-+$", "")
    if m == "" then m = "reader" end
    return ("koreader-" .. m):sub(1, 40)
end

--- The log file KOReader writes on this device, or nil.
function DevLog.findLog(data_dir)
    local candidates = { (data_dir or ".") .. "/crash.log", "./crash.log" }
    for _, p in ipairs(candidates) do
        local fh = io.open(p, "rb")
        if fh then
            fh:close()
            return p
        end
    end
    return nil
end

--- Sends what the server has not seen. Runs in a subprocess: file and network I/O, no settings writes.
-- @tparam table args { path, cursor, creds = {server, username, userkey}, dev, fw, boot }
-- @treturn table { ok, cursor, sent_bytes, chunks, lost, err }
function DevLog.upload(args)
    local Net = require("crossplay_net")
    local rapidjson = require("rapidjson")
    local fh, ferr = io.open(args.path, "rb")
    if not fh then return { ok = false, err = "cannot read the log: " .. tostring(ferr) } end
    local content = fh:read("*a") or ""
    fh:close()

    local place = DevLog.relocate(content, args.cursor)
    local gen, offset = place.gen, place.offset
    local url = args.creds.server .. "/inbox/log"
    local headers = { ["x-auth-user"] = args.creds.username, ["x-auth-key"] = args.creds.userkey }
    local sent, chunks = 0, 0
    while chunks < DevLog.MAX_CHUNKS do
        local limit = DevLog.CHUNK_BYTES
        local chunk = DevLog.nextChunk(content, offset, limit)
        if not chunk then break end
        local body
        while true do
            local text = chunk
            if place.lost and chunks == 0 then
                text = "[CROSSPLAY] the log was cut on the reader before this point; earlier lines were not sent\n" .. text
            end
            body = rapidjson.encode({
                dev = args.dev, fw = args.fw, boot = args.boot, gen = gen, from = offset,
                up_ms = args.up_ms, log = text,
            })
            if #body <= DevLog.MAX_BODY_BYTES or #chunk <= 1024 then break end
            limit = math.floor(limit / 2)
            chunk = DevLog.nextChunk(content, offset, limit)
        end
        local reply, err = Net.putJSON(url, body, headers, "LOG")
        if not reply then
            return { ok = false, err = err, sent_bytes = sent, chunks = chunks,
                     cursor = { gen = gen, offset = offset, fp = DevLog.fingerprint(content, offset) } }
        end
        if reply.ok ~= true then
            return { ok = false, err = "the server did not accept the log", sent_bytes = sent, chunks = chunks,
                     cursor = { gen = gen, offset = offset, fp = DevLog.fingerprint(content, offset) } }
        end
        offset = offset + #chunk
        sent = sent + #chunk
        chunks = chunks + 1
    end
    return {
        ok = true, sent_bytes = sent, chunks = chunks, lost = place.lost,
        remaining = #content - offset,
        cursor = { gen = gen, offset = offset, fp = DevLog.fingerprint(content, offset) },
    }
end

return DevLog
