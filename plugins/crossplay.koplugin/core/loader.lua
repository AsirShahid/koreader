--[[--
CrossPlay core fixes: which of the fork's fixed KOReader core files take the place of KOReader's own.

Run by patches/1-crossplay-core.lua (KOReader's user patches, stage "early": before the device driver, UIManager
or any plugin is loaded). For each line of fixes.txt:

  * KOReader's own file (where `require` would find it) is read and hashed;
  * when it is byte for byte the file the fix was made from, the fork's copy (core/<path>) is registered in
    package.preload, so every `require` of that module gets the fixed file;
  * otherwise KOReader's own file is kept, and the reason is logged: KOReader was updated and that file
    changed (the fix has to be redone on the new file, in a new CrossPlay release), the fix is already in
    KOReader's file, or the copy is missing or broken.

Nothing in KOReader's folders is written. Deleting the patch file, or switching patches off in KOReader's
Patch management, gives KOReader's own files back at the next start.

No KOReader module is needed to load this file (tests run it under plain LuaJIT).
]]

local Loader = {}

local function readAll(path)
    local fh = io.open(path, "rb")
    if not fh then return nil end
    local data = fh:read("*a")
    fh:close()
    return data
end

--- fixes.txt as a list of { module, path, base }.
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

--- Registers the fixed files that apply.
-- @string dir the plugin's core folder (fixes.txt, loader.lua, frontend/...)
-- @tparam[opt] table opts for tests: sha256(bytes), searchpath(module), preload, loaded
-- @treturn table { dir, order = { module, ... }, active = { [module] = fixed path }, skipped = { [module] = reason } }
function Loader.apply(dir, opts)
    opts = opts or {}
    local sha256 = opts.sha256 or require("ffi/sha2").sha256
    local searchpath = opts.searchpath or function(module) return package.searchpath(module, package.path) end
    local preload = opts.preload or package.preload
    local loaded = opts.loaded or package.loaded
    local state = { dir = dir, order = {}, active = {}, skipped = {} }
    local text = readAll(dir .. "/fixes.txt")
    if not text then
        state.error = "no fixes.txt in " .. tostring(dir)
        return state
    end
    for _, fix in ipairs(Loader.parse(text)) do
        table.insert(state.order, fix.module)
        local fixed = dir .. "/" .. fix.path
        local reason
        if loaded[fix.module] ~= nil then
            reason = "KOReader had already loaded its own file"
        else
            local stock = searchpath(fix.module)
            local stock_data = stock and readAll(stock)
            local fixed_data = readAll(fixed)
            if not stock_data then
                reason = "KOReader's own file was not found"
            elseif not fixed_data then
                reason = "the fixed file is missing"
            elseif stock_data == fixed_data then
                reason = "KOReader's own file already has this fix"
            elseif sha256(stock_data):lower() ~= fix.base then
                reason = "KOReader's own file is not the one this fix was made from (KOReader was updated)"
            else
                local chunk, err = loadfile(fixed)
                if chunk then
                    preload[fix.module] = chunk
                    state.active[fix.module] = fixed
                else
                    reason = "the fixed file does not parse: " .. tostring(err)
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
            lines[#lines + 1] = "CrossPlay CORE " .. module .. ": the fixed file is in use"
        else
            lines[#lines + 1] = "CrossPlay CORE " .. module .. ": KOReader's own file is in use: " .. tostring(state.skipped[module])
        end
    end
    return lines
end

return Loader
