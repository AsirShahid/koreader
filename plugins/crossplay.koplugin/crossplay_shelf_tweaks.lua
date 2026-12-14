--[[--
Bookshelf's start menu opened and closed in two or three pieces on the Verta.

Bookshelf paints that menu with a "reveal" animation: `lib/bookshelf_page_wipe.lua` sends the panel in a
strip of refreshes at a time (`start_menu_animation`, "fast" by default), which on this panel reads as two
or three laggy steps taking a good part of a second (Asir, Dec 13: "the hamburger menu on the bookshelf home
screen opens and closes in like 2-3 weird laggy parts"). The same setting drives the close wipe, so both are
affected. Off, the menu appears and goes in one refresh.

Written through Bookshelf's own settings store (`lib/bookshelf_settings_store.lua`), and only when that key has
never been set: Bookshelf's own Settings > Start menu animation still lists it, and choosing a speed there
afterwards wins.

Revision 1 (0.3.22) wrote the settings FILE behind Bookshelf's back. Bookshelf had already read that file into
memory when CrossPlay started, so the animation stayed on, and its own next save (a second later, at start)
wrote the file back without the key. The revision was recorded anyway, so the Verta kept the animation
(measured headless with the real start order, Dec 14). Revision 2 goes through the store, which changes the
running value and the file together, and runs again where revision 1 was recorded.
]]

local logger = require("logger")

local ShelfTweaks = {}

ShelfTweaks.REV = 2

--- Bookshelf's settings store, or nil when Bookshelf is not installed.
function ShelfTweaks.store()
    local S = package.loaded["lib/bookshelf_settings_store"]
    if not S then
        local ok, m = pcall(require, "lib/bookshelf_settings_store")
        S = ok and m or nil
    end
    if type(S) == "table" and type(S.read) == "function" and type(S.save) == "function" then return S end
    return nil
end

function ShelfTweaks.applies(Device)
    return Device ~= nil and Device.model == "PB635"
end

--- Turns the start menu's reveal animation off, once. Returns true when it wrote the setting.
-- `store` is for tests: a stand-in store, or false for "Bookshelf is not installed".
function ShelfTweaks.install(Device, store)
    if not ShelfTweaks.applies(Device) then return false end
    if (tonumber(G_reader_settings:readSetting("crossplay_shelf_tweaks_rev")) or 0) >= ShelfTweaks.REV then
        return false
    end
    local Store = store
    if Store == nil then Store = ShelfTweaks.store() end
    if not Store then
        -- No Bookshelf: nothing to set, and the revision stays open for a start where it is there.
        return false
    end
    G_reader_settings:saveSetting("crossplay_shelf_tweaks_rev", ShelfTweaks.REV)
    local chosen = Store.read("start_menu_animation")
    if chosen ~= nil then
        logger.info("CrossPlay SHELF tweaks: start menu animation already " .. tostring(chosen) .. ", left alone")
        return false
    end
    local ok, err = pcall(Store.save, "start_menu_animation", "off")
    if not ok then
        logger.warn("CrossPlay SHELF tweaks: could not save through Bookshelf:", err)
        G_reader_settings:saveSetting("crossplay_shelf_tweaks_rev", 0)
        return false
    end
    logger.info("CrossPlay SHELF tweaks: start menu animation off through Bookshelf's settings (it opened in 2-3 laggy steps)")
    return true
end

return ShelfTweaks
