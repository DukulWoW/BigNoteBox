-- BigNoteBox UI/ThemeSystem.lua
-- Themes for normal mode (ALL-647, Dukul 2026-11-10: "Normal mode gets a
-- dropdown like skin mode has for the different skins we make"). Skin mode
-- has colour presets; normal mode has themes: Default (the game's own window
-- art) and any theme registered here. Each theme lives in its own folder,
-- Themes/<Name>/, with its art in Themes/<Name>/Assets and its Lua beside it.
--
-- The theme is read once per load: a change asks for a reload, like the skin
-- mode switch. The saved key is never rewritten; a theme this client cannot
-- draw (Forever on the Forever client, a profile from Retail) or that is not
-- installed draws Default.
--
-- Public API:
--   BNB.RegisterTheme(key, def)   def = {
--       labelKey  = locale key of the dropdown label
--       available = function() -> bool, nil = every client
--       DressWindow(f, opts) = draw a ButtonFrameTemplate window in the
--                        theme; runs right after BNB.SeatChrome, after our
--                        close button exists and before any content.
--                        f.CloseButton may be replaced (the window sets its
--                        OnClick afterwards). opts.noGlow = no glow over the
--                        whole window (the window glows its own panes).
--       foreverLook = true: the theme draws the Forever client's look, so the
--                        Forever-only extras (pane glows, the main window's
--                        quest-log strip, Forever's snow spots) come with it
--       DressButton(b) = draw a template text button (BNB.PanelButtonTemplate
--                        or SharedButtonLargeTemplate) in the theme, right
--                        after it is made; the template keeps its label,
--                        fonts and scripts (S3)
--       (S4 adds scrollbars and sliders; a missing builder = the Default
--        look for that piece)
--   }
--   BNB.ActiveTheme()      -> def, key  (nil in skin mode or on Default)
--   BNB.ThemeList()        -> { key, ... } the themes this client can pick,
--                             "default" first
--   BNB.ThemeLabel(key)    -> label for the dropdown
--   BNB.DressWindow(f, opts) -> the active theme's DressWindow, pcall-wrapped
--   BNB.DressButton(b)     -> the active theme's DressButton, pcall-wrapped;
--                             returns b
--   BNB.ForeverLook()      -> true on the Forever client, or while a
--                             foreverLook theme draws the windows

local BNB = BigNoteBox
if not BNB then return end

local THEMES = {}
local ORDER  = { "default" }

function BNB.RegisterTheme(key, def)
    if type(key) ~= "string" or key == "default" or type(def) ~= "table" then return end
    if not THEMES[key] then ORDER[#ORDER + 1] = key end
    THEMES[key] = def
end

local function Available(key)
    if key == "default" then return true end
    local def = THEMES[key]
    if not def then return false end
    if def.available then
        local ok, on = pcall(def.available)
        return ok and on and true or false
    end
    return true
end

-- Decided once per load (the first window asks), as the skin mode switch is.
-- Not before login: a button made while the files load or at ADDON_LOADED
-- would otherwise fix the theme before the character's settings profile is
-- in place (it can switch at PLAYER_LOGIN, Core/Profiles.lua) (S3)
local _decided, _def, _key
function BNB.ActiveTheme()
    if not _decided and BigNoteBoxDB and IsLoggedIn() then
        _decided = true
        local db = BigNoteBoxDB
        local key = db and db.normalTheme or BNB.DEFAULTS.normalTheme
        if not (db and db.skinMode) and key ~= "default" and Available(key) then
            _def, _key = THEMES[key], key
        end
    end
    return _def, _key
end

function BNB.ThemeList()
    local out = {}
    for _, key in ipairs(ORDER) do
        if Available(key) then out[#out + 1] = key end
    end
    return out
end

function BNB.ThemeLabel(key)
    if key == "default" then return BNB.L["CFG_THEME_DEFAULT"] end
    local def = THEMES[key]
    if def and def.labelKey and BNB.HasL(def.labelKey) then return BNB.L[def.labelKey] end
    return key
end

function BNB.DressWindow(f, opts)
    local def = BNB.ActiveTheme()
    if def and def.DressWindow and f then pcall(def.DressWindow, f, opts or {}) end
end

function BNB.DressButton(b)
    local def = BNB.ActiveTheme()
    if def and def.DressButton and b then pcall(def.DressButton, b) end
    return b
end

-- The Forever client's look: the client itself, or a theme that draws it on
-- Retail / Classic (ALL-647 S2)
function BNB.ForeverLook()
    if BNB.IsForever then return true end
    local def = BNB.ActiveTheme()
    return (def and def.foreverLook) and true or false
end
