--[[--
The Kobo set up as Asir's Verta is, once (Asir, Dec 30: "the default view should be bookshelf+kinda and the correct
bookshelf", "Hamburger menu and apps menu thingy are swapped", "Auto rotate is also on, turn off in case I wanna read
in bed").

The setup file a USB install carries (crossplay_setup.lua) holds logins and KOReader's own settings, not Bookshelf's,
so the Kobo came up with Bookshelf's defaults: Kinda's home, a shelf of spines, an automatic grid, the start menu on the
left. What is written here is what the Verta's log says it has (crossplay_shelflog.lua, Dec 30 10:25): the home screen,
four shelves, a grid of 6 by 2, the start menu on the right; and the accelerometer off. Once per revision
(crossplay_kobosetup_rev), so whatever is changed on the Kobo afterwards stays.

Bookshelf's part waits for AMBOSS's own one-time shelf setup (amboss_bookshelf.lua), which adds the AMBOSS and Rads
shelves and leaves AMBOSS out of all the others.
]]

local logger = require("logger")
local Caps = require("crossplay_device")

local KoboSetup = { REV = 1, SETTING = "crossplay_kobosetup_rev" }

KoboSetup.GRID = { bookshelf_columns = 6, bookshelf_rows = 2, start_menu_position = "right" }

-- By Bookshelf's shelf id. amboss: whether the AMBOSS folder is among the shelf's books.
KoboSetup.SHELVES = {
    all = { amboss = false, set = { view_mode = "covers",
        sort_priority = { { key = "author_surname" }, { key = "series_name" }, { key = "series_index" } } } },
    recent = { amboss = true, set = { view_mode = "covers", list_rows = 2, series_boxes = true, group_display = "stack",
        sort_priority = { { key = "last_opened", reverse = true } } } },
    series = { amboss = false, set = { group_display = "collage",
        sort_priority = { { key = "last_opened", reverse = true }, { key = "series_index", reverse = false } } } },
    genres = { amboss = false, set = { group_display = "ribbon", sort_priority = { { key = "book_count", reverse = true } } } },
}

KoboSetup.ARTICLES = "crossplay_kobo_articles_rev"

--- AMBOSS and Rads articles, once: left-aligned and hyphenated. Kinda's first start on the Kobo made every book justified
--- with hyphenation off and wide margins (kinda/layout.lua, apply_defaults); with long drug names at a large size that
--- left two words to a line and a hole between them (Asir, Dec 30, a photo of Atopic dermatitis: "Is the spacing on these
--- amboss articles actually different on the libra or is that in my head?"). Written into the layout the articles share
--- (amboss.koplugin main.lua), and only what he has not chosen there himself. Other books are left as they are.
function KoboSetup.articles(Device)
    if not (Device and Caps.has("verta_twin", Device)) then return false end
    if (tonumber(G_reader_settings:readSetting(KoboSetup.ARTICLES)) or 0) >= 1 then return false end
    local layout = G_reader_settings:readSetting("amboss_article_layout_v1")
    if type(layout) ~= "table" then layout = {} end
    if layout.hyphenation == nil then layout.hyphenation = true end
    if type(layout.alignment) ~= "table" or next(layout.alignment) == nil then
        layout.alignment = { text_align_most_left = true, text_align_most_justify = false }
    end
    G_reader_settings:saveSetting("amboss_article_layout_v1", layout)
    G_reader_settings:saveSetting(KoboSetup.ARTICLES, 1)
    G_reader_settings:flush()
    logger.info("CrossPlay KOBO setup: AMBOSS and Rads articles are left-aligned and hyphenated")
    return true
end

KoboSetup.SCREEN = "crossplay_kobo_screen_rev"

--- Fewer refreshes on the colour panel, once, each only where he has not chosen it himself (Asir, Dec 30: "The screen is
--- like kinda more flickery and finnicky than my verta"). A Kaleido refresh is slower and easier to see than the Verta's,
--- and KOReader notes that a tapped button's highlight flickers on MediaTek Kobos because of the colour processing
--- (ffi/framebuffer_mxcfb.lua). Counted headless as a Libra, Contact dermatitis, 30 page turns: 23 full-screen flashes,
--- 18 of them the colour one, because every page with a figure, and the page after it, flashes; 1 with this. Four shelf
--- page turns: 25 refreshes, because each is wiped in strips; 5 with this. The full refresh every 20 pages stays, and
--- clears what the quieter refreshes leave behind.
--- `store`: Bookshelf's settings (tests hand in their own).
function KoboSetup.screen(Device, store)
    if not (Device and Caps.has("verta_twin", Device)) then return false end
    if (tonumber(G_reader_settings:readSetting(KoboSetup.SCREEN)) or 0) >= 1 then return false end
    store = store or require("crossplay_shelf_tweaks").store()
    if not store then return false end -- Bookshelf is not there yet: at a later start
    local set = {}
    for _i, d in ipairs({ { "refresh_on_pages_with_images", false }, { "flash_ui", false }, { "avoid_flashing_ui", true } }) do
        if G_reader_settings:readSetting(d[1]) == nil then
            G_reader_settings:saveSetting(d[1], d[2])
            set[#set + 1] = d[1]
        end
    end
    for _i, key in ipairs({ "shelf_page_animation", "full_screen_animation" }) do
        if store.read(key) == nil then
            store.save(key, "off")
            set[#set + 1] = key
        end
    end
    G_reader_settings:saveSetting(KoboSetup.SCREEN, 1)
    G_reader_settings:flush()
    logger.info("CrossPlay KOBO setup: fewer refreshes on the colour panel: " .. (#set > 0 and table.concat(set, ", ") or "all chosen already"))
    return true
end

function KoboSetup.applies(Device)
    return Device ~= nil and Caps.has("verta_twin", Device)
        and (tonumber(G_reader_settings:readSetting(KoboSetup.SETTING)) or 0) < KoboSetup.REV
end

--- The shelves as on the Verta, in place. amboss_dir: the AMBOSS folder, or nil.
function KoboSetup.shelves(tabs, amboss_dir)
    local n = 0
    for _i, tab in ipairs(tabs) do
        local want = KoboSetup.SHELVES[tab.id]
        if want then
            for k, v in pairs(want.set) do tab[k] = type(v) == "table" and require("util").tableDeepCopy(v) or v end
            if amboss_dir then
                tab.filter = type(tab.filter) == "table" and tab.filter or {}
                local f = type(tab.filter.folders) == "table" and tab.filter.folders or {}
                f.exclude = type(f.exclude) == "table" and f.exclude or {}
                f.exclude[amboss_dir] = (not want.amboss) and true or nil
                tab.filter.folders = (next(f.exclude) or (type(f.include) == "table" and next(f.include))) and f or nil
            end
            n = n + 1
        end
    end
    return n
end

--- The accelerometer off: the screen turns only when it is told to (a held page button, the rotation menu).
function KoboSetup.stillScreen(Device)
    if not (Device.hasGSensor and Device:hasGSensor()) then return end
    G_reader_settings:makeTrue("input_ignore_gsensor")
    Device:toggleGSensor(false)
end

--- Everything, once. dir: the plugins folder. Returns true when done, and whether KOReader must restart for it.
function KoboSetup.run(Device, dir)
    if not KoboSetup.applies(Device) then return false end
    local Home = require("crossplay_home")
    local amboss = Home.installed(dir, "amboss")
    if amboss and not G_reader_settings:readSetting("amboss_bookshelf_setup_v1") and Home.installed(dir, "bookshelf")
            and Home.current(dir):find("^bookshelf") then
        return false -- AMBOSS adds its shelves a few seconds into a start; the next look finds them
    end
    KoboSetup.stillScreen(Device)
    local restart = false
    if Home.installed(dir, "bookshelf") and Home.installed(dir, "kinda") and Home.current(dir) ~= "bookshelf_kinda" then
        Home.set("bookshelf_kinda", dir)
        logger.info("CrossPlay KOBO setup: the home screen is Bookshelf with Kinda's reading menus from the next start")
        restart = true
        -- Bookshelf has not run yet, or not as the home screen: its shelves are set at that start.
        if amboss and not G_reader_settings:readSetting("amboss_bookshelf_setup_v1") then return false, true end
    end
    local okt, TabModel = pcall(require, "lib/bookshelf_tab_model")
    local oks, Store = pcall(require, "lib/bookshelf_settings_store")
    if not (okt and oks and type(TabModel) == "table" and type(Store) == "table") then return false, restart end
    local amboss_dir
    local oka, AStore = pcall(require, "amboss_store")
    if oka and type(AStore) == "table" and AStore.ambossDir then amboss_dir = AStore.ambossDir():gsub("/+$", "") end
    local tabs = TabModel.load()
    local n = KoboSetup.shelves(tabs, amboss_dir)
    for k, v in pairs(KoboSetup.GRID) do Store.save(k, v) end
    TabModel.save(tabs)
    G_reader_settings:saveSetting(KoboSetup.SETTING, KoboSetup.REV)
    G_reader_settings:flush()
    logger.info(string.format("CrossPlay KOBO setup: %d shelves, a grid of 6 by 2 and the start menu on the right, as on the Verta; auto-rotate off", n))
    local bw = package.loaded["lib/bookshelf_widget"]
    local live = type(bw) == "table" and bw.live or nil
    if type(live) == "table" and not live._closed and live._rebuild then
        pcall(live._rebuild, live)
        require("ui/uimanager"):setDirty(live, "ui")
    end
    return true, restart
end

return KoboSetup
