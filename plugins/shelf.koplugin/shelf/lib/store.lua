--[[--
Persistent state for shelf items: one LuaSettings file per item under settings/shelf/.

    local Store = require("shelf/lib/store")
    local saved = Store.load("chess")          -- table or nil
    Store.save("chess", { board = ..., stats = ... })
    Store.clear("chess")

Values must be plain Lua data (tables, strings, numbers, booleans): no functions, no cycles.
]]

local DataStorage = require("datastorage")
local LuaSettings = require("luasettings")
local lfs = require("libs/libkoreader-lfs")

local Store = {}

local function dir()
    local d = DataStorage:getSettingsDir() .. "/shelf"
    if lfs.attributes(d, "mode") ~= "directory" then lfs.mkdir(d) end
    return d
end

local function open(id)
    return LuaSettings:open(dir() .. "/" .. id .. ".lua")
end

function Store.load(id)
    local s = open(id)
    return s:readSetting("state")
end

function Store.save(id, state)
    local s = open(id)
    s:saveSetting("state", state)
    s:flush()
end

function Store.clear(id)
    os.remove(dir() .. "/" .. id .. ".lua")
end

return Store
