--[[--
CrossPlay core fixes: the fork's fixes to a few KOReader core files, applied to KOReader's own file as it loads.

Run by patches/1-crossplay-core.lua (KOReader's user patches, stage "early": before the device driver, UIManager
or any plugin is loaded). Each line of fixes.txt names a module and its file; the fix itself is diffs/<path>.diff,
the fork's change as a unified diff against upstream (tools/crossplay/core/update_fixes.sh writes it from git).
For each fix:

  * KOReader's own file (where `require` would find it) is read;
  * every block of the fix (a hunk: its context and removed lines) must be in that file exactly once. Then each
    is replaced by the hunk's context and added lines, and the result is registered in package.preload under
    KOReader's own file name, so every `require` of that module gets the fixed code;
  * otherwise KOReader's own file is kept, and the reason is logged: KOReader was updated and changed the code
    where the fix goes (the fix has to be redone, in a new CrossPlay release), the fix is already in KOReader's
    file, or the fix is missing or broken.

A fix is never applied to code it was not made for (each block is matched in full, context included), but an
upstream edit elsewhere in the same file leaves it working: a whole-file fix switched itself off at any change.

Nothing in KOReader's folders is written. Deleting the patch file, or switching patches off in KOReader's
Patch management, gives KOReader's own files back at the next start.

No KOReader module is needed to load this file (tests and tools/crossplay/core/blocks.lua run it under plain LuaJIT).
]]

local Loader = {}

local function readAll(path)
    local fh = io.open(path, "rb")
    if not fh then return nil end
    local data = fh:read("*a")
    fh:close()
    return data
end
Loader.readAll = readAll

--- fixes.txt as a list of { module, path, base }; base is the sha256 of upstream's file the diff was made from.
function Loader.parse(text)
    local list = {}
    for line in (text or ""):gmatch("[^\r\n]+") do
        if not line:match("^%s*#") then
            local module, path, base = line:match("^%s*([%w_/%.%-]+)%s+([%w_/%.%-]+)%s+(%x+)%s*$")
            if module and #base == 64 and not path:find("..", 1, true) then
                list[#list + 1] = { module = module, path = path, base = base:lower() }
            end
        end
    end
    return list
end

--- Where a fix's diff is, inside the plugin's core folder.
function Loader.diffPath(dir, path)
    return dir .. "/diffs/" .. path .. ".diff"
end

--- A unified diff as blocks { old = text, new = text, at = old start line }: each hunk's context and removed
-- lines, and its context and added lines. The hunk header's line counts say where a hunk ends; lines outside
-- hunks (git's headers) are skipped. Returns nil and why for a broken diff.
function Loader.parseDiff(text)
    if type(text) ~= "string" then return nil, "no diff" end
    if text:sub(-1) ~= "\n" then text = text .. "\n" end
    local blocks = {}
    local cur, old_left, new_left, last
    local function close()
        if cur then
            if old_left ~= 0 or new_left ~= 0 then return false end
            blocks[#blocks + 1] = { old = table.concat(cur.old), new = table.concat(cur.new), at = cur.at }
            cur = nil
        end
        return true
    end
    for line in text:gmatch("([^\n]*)\n") do
        local a, ob, nb = line:match("^@@ %-(%d+),?(%d*) %+%d+,?(%d*) @@")
        if a then
            if not close() then return nil, "a hunk is shorter than its header says" end
            cur = { old = {}, new = {}, at = tonumber(a) }
            old_left, new_left = ob == "" and 1 or tonumber(ob), nb == "" and 1 or tonumber(nb)
            last = nil
        elseif cur and line:sub(1, 1) == "\\" then
            -- "\ No newline at end of file": the line before it has no newline.
            local function chop(t) t[#t] = t[#t] and t[#t]:gsub("\n$", "") end
            if last == " " or last == "-" then chop(cur.old) end
            if last == " " or last == "+" then chop(cur.new) end
        elseif cur and (old_left > 0 or new_left > 0) then
            local tag, rest = line:sub(1, 1), line:sub(2)
            if line == "" then tag, rest = " ", "" end -- an empty context line whose space was trimmed
            if tag == " " then
                table.insert(cur.old, rest .. "\n"); table.insert(cur.new, rest .. "\n")
                old_left, new_left = old_left - 1, new_left - 1
            elseif tag == "-" then
                table.insert(cur.old, rest .. "\n"); old_left = old_left - 1
            elseif tag == "+" then
                table.insert(cur.new, rest .. "\n"); new_left = new_left - 1
            else
                return nil, "unexpected line in a hunk: " .. line:sub(1, 40)
            end
            if old_left < 0 or new_left < 0 then return nil, "a hunk is longer than its header says" end
            last = tag
        elseif cur then
            if not close() then return nil, "a hunk is shorter than its header says" end
        end
    end
    if not close() then return nil, "the diff ends inside a hunk" end
    if #blocks == 0 then return nil, "the diff has no hunks" end
    return blocks
end

local function countUpTo2(text, s)
    local at = text:find(s, 1, true)
    if not at then return 0 end
    return text:find(s, at + 1, true) and 2 or 1, at
end

--- Puts each block's new text where its old text is. Every old text must be in `text` exactly once and the
-- blocks must not overlap. Returns the new text, or nil and "changed" (a block is not there), "twice" (a block
-- is there more than once: ambiguous) or "already" (none of the old texts is there, each new text is, once).
function Loader.applyBlocks(text, blocks)
    if type(blocks) ~= "table" or #blocks == 0 then return nil, "empty" end
    local spots, missing = {}, false
    for i, b in ipairs(blocks) do
        if b.old == "" then return nil, "twice" end
        local n, at = countUpTo2(text, b.old)
        if n == 2 then return nil, "twice" end
        if n == 0 then missing = true else spots[#spots + 1] = { at = at, b = b } end
    end
    if missing then
        for _, b in ipairs(blocks) do
            if b.new == "" or countUpTo2(text, b.new) ~= 1 or countUpTo2(text, b.old) ~= 0 then return nil, "changed" end
        end
        return nil, "already"
    end
    table.sort(spots, function(x, y) return x.at < y.at end)
    local out, pos = {}, 1
    for _, s in ipairs(spots) do
        if s.at < pos then return nil, "changed" end -- two blocks overlap: not what the diff was made from
        out[#out + 1] = text:sub(pos, s.at - 1)
        out[#out + 1] = s.b.new
        pos = s.at + #s.b.old
    end
    out[#out + 1] = text:sub(pos)
    return table.concat(out)
end

local WHY = {
    changed = "KOReader's own file changed where this fix goes (KOReader was updated)",
    twice = "a block of this fix is in KOReader's own file more than once",
    already = "KOReader's own file already has this fix",
    empty = "the fix has no blocks",
}

--- Registers the fixes that apply.
-- @string dir the plugin's core folder (fixes.txt, loader.lua, diffs/...)
-- @tparam[opt] table opts for tests: sha256(bytes), searchpath(module), preload, loaded
-- @treturn table { dir, order = { module, ... }, active = { [module] = KOReader's file }, blocks = { [module] = n },
--                  newer = { [module] = true when KOReader's file is not the one the diff was made from },
--                  skipped = { [module] = reason } }
function Loader.apply(dir, opts)
    opts = opts or {}
    local sha256 = opts.sha256 or function(s) return require("ffi/sha2").sha256(s) end
    local searchpath = opts.searchpath or function(module) return package.searchpath(module, package.path) end
    local preload = opts.preload or package.preload
    local loaded = opts.loaded or package.loaded
    local state = { dir = dir, order = {}, active = {}, blocks = {}, newer = {}, skipped = {} }
    local text = readAll(dir .. "/fixes.txt")
    if not text then
        state.error = "no fixes.txt in " .. tostring(dir)
        return state
    end
    for _, fix in ipairs(Loader.parse(text)) do
        table.insert(state.order, fix.module)
        local reason
        if loaded[fix.module] ~= nil then
            reason = "KOReader had already loaded its own file"
        else
            local stock = searchpath(fix.module)
            local stock_data = stock and readAll(stock)
            local diff = readAll(Loader.diffPath(dir, fix.path))
            local blocks, perr
            if diff then blocks, perr = Loader.parseDiff(diff) end
            if not stock_data then
                reason = "KOReader's own file was not found"
            elseif not diff then
                reason = "the fix is missing (no diffs/" .. fix.path .. ".diff)"
            elseif not blocks then
                reason = "the fix is broken: " .. tostring(perr)
            else
                local fixed, why = Loader.applyBlocks(stock_data, blocks)
                if not fixed then
                    reason = WHY[why] or tostring(why)
                else
                    local chunk, err = loadstring(fixed, "@" .. stock)
                    if chunk then
                        preload[fix.module] = chunk
                        state.active[fix.module] = stock
                        state.blocks[fix.module] = #blocks
                        local ok, sum = pcall(sha256, stock_data)
                        state.newer[fix.module] = not (ok and tostring(sum):lower() == fix.base) or nil
                    else
                        reason = "the fixed file does not parse: " .. tostring(err)
                    end
                end
            end
        end
        if reason then state.skipped[fix.module] = reason end
    end
    return state
end

--- One line per fix, for the device log.
function Loader.lines(state)
    local lines = {}
    if not state then return lines end
    if state.error then lines[#lines + 1] = "CrossPlay CORE off: " .. state.error end
    for _, module in ipairs(state.order or {}) do
        if state.active[module] then
            local n = state.blocks and state.blocks[module]
            lines[#lines + 1] = "CrossPlay CORE " .. module .. ": the fixed file is in use" .. (n and string.format(" (%d block%s%s)",
                n, n == 1 and "" or "s", state.newer and state.newer[module] and ", on a newer KOReader file than the fix was made on" or "") or "")
        else
            lines[#lines + 1] = "CrossPlay CORE " .. module .. ": KOReader's own file is in use: " .. tostring(state.skipped[module])
        end
    end
    return lines
end

return Loader
