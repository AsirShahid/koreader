--[[--
Colemak keyboard plugin.

Registers a "colemak" layout with KOReader's virtual keyboard without editing any upstream file:
  * the layout module is preloaded as "ui/data/keyboardlayouts/en_colemak_keyboard"
  * VirtualKeyboard.lang_to_keyboard_layout gets colemak = "en_colemak_keyboard"
    (this table drives the keyboard layout settings list, the globe key popup and the layout dialog)
  * Language.language_names gets a readable name for the list

The layout id "colemak" is not a language code, so it cannot clash with a real language.
To make it the default, see the settings keys in README.md.
]]

local Language = require("ui/language")
local VirtualKeyboard = require("ui/widget/virtualkeyboard")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local logger = require("logger")
local _ = require("gettext")

local LAYOUT_ID = "colemak"
local LAYOUT_MODULE = "en_colemak_keyboard"
local LAYOUT_PKG = "ui/data/keyboardlayouts/" .. LAYOUT_MODULE

-- Directory this file lives in, so the layout can sit next to it.
local plugin_dir = debug.getinfo(1, "S").source:match("^@(.*)/[^/]*$") or "."

local function register()
    if not package.loaded[LAYOUT_PKG] then
        -- The layout file dofile()s en_popup.lua with a path relative to the KOReader directory,
        -- which is the working directory when KOReader runs (same as en_keyboard.lua).
        local ok, layout = pcall(dofile, plugin_dir .. "/colemak_layout.lua")
        if not ok then
            logger.err("colemak: could not load layout:", layout)
            return false
        end
        package.loaded[LAYOUT_PKG] = layout
    end
    VirtualKeyboard.lang_to_keyboard_layout[LAYOUT_ID] = LAYOUT_MODULE
    Language.language_names[LAYOUT_ID] = _("Colemak (English)")
    return true
end

-- Register as soon as the plugin file loads, before any keyboard is built.
local registered = register()

local Colemak = WidgetContainer:extend{
    name = "colemak",
    is_doc_only = false,
}

function Colemak:init()
    if not registered or VirtualKeyboard.lang_to_keyboard_layout[LAYOUT_ID] ~= LAYOUT_MODULE then
        registered = register()
    end
end

return Colemak
