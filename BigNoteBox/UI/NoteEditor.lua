-- BigNoteBox UI/NoteEditor.lua — Right pane note editor

local BNB = BigNoteBox
local L   = BNB.L

BNB._coordWaypoint = nil  -- TomTom UID of the current BNB coord waypoint, or nil

local TOOLBAR_H   = 36 + BNB.STATUS_H   -- the action bar + the status bar under it (set in BuildToolbar)
local MARKUP_H    = 28   -- height of the rich note markup toolbar (= WYSIWYG_H, Dukul 2026-10-17)
local PAD         = 8
local TSTAMP_H    = 16   -- height of the timestamp strip below title
local CHIP_ROW_H  = 22   -- height of one row of tag chips
local TAG_STRIP_H = CHIP_ROW_H  -- kept for legacy references; strip grows dynamically

-- The pane's foot: everything at the bottom of a note (action bar, tag strip,
-- the body's bottom edge) hangs off it at TOOLBAR_H. It sits on the pane's
-- bottom edge, and STATUS_H lower while the status bar is hidden (a rich
-- note's Note view, the welcome page), so the action bar and its rule take
-- the status bar's room instead of leaving a gap (Dukul, 2026-10-26). It
-- follows the status bar's own Show / Hide (hooks in BuildTitleField)
-- Editor objects (ALL-547 S1, Core/NoteManager.lua): every function here
-- works on one editor, ed; the public ones take it as an optional last
-- argument (nil = the active editor, Editor.Of). Its widgets and state are
-- ed.<field>, written through Put so the BNB._editor* globals that the rest
-- of the addon reads follow the active editor. Never read those globals in
-- this file: a second editor would get the first one's widgets.
local Editor = BNB.Editor
local Put    = Editor.Put
local function Ed(ed) return Editor.Of(ed) end
local function IsEd(ed) return type(ed) == "table" and ed._editor == true end
-- Calls fn(ed) for every editor (a setting or a message that concerns them all)
local function EachEditor(fn, ...)
    for _, ed in ipairs(Editor.All()) do fn(ed, ...) end
end

local function Foot(ed, parent)
    local foot = ed.foot
    if not foot then
        foot = CreateFrame("Frame", nil, parent)
        foot:SetHeight(1)
        foot:SetPoint("BOTTOMLEFT",  parent, "BOTTOMLEFT",  0, 0)
        foot:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", 0, 0)
        Put(ed, "foot", foot)
    end
    return foot
end
local function SetFootDown(ed, down)
    local foot = ed.foot
    if not foot or foot._down == down then return end
    foot._down = down
    local parent = foot:GetParent()
    local y = down and -BNB.STATUS_H or 0
    foot:ClearAllPoints()
    foot:SetPoint("BOTTOMLEFT",  parent, "BOTTOMLEFT",  0, y)
    foot:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", 0, y)
end

-- Each editor keeps its own undo snapshot timers, keyed by noteID:
-- ed.undoTimers (idle debounce) and ed.undoForced (forced interval). The
-- formatting toolbar reaches them through its context (UI/WysiwygBar.lua).
-- Both tables keep their identity: clear entries, never reassign them.

--------------------------------------------------------------------------------
-- LOCK HELPERS
-- A note is locked when:
--   note.locked == true                  (explicit per-note lock)
--   note.locked == nil AND db.lockNotes  (follows global setting)
-- It is explicitly unlocked when:
--   note.locked == false                 (explicit per-note override)
--------------------------------------------------------------------------------
local function NoteIsLocked(note)
    if not note then return false end
    if note.locked == true  then return true  end
    if note.locked == false then return false end
    return BigNoteBoxDB.lockNotes == true
end

-- Whether the editor treats note id as locked right now. Oracle search
-- (ALL-69) asks before putting the cursor in a note.
function BNB.IsNoteLockedInEditor(id)
    return NoteIsLocked(id and BNB.GetNote(id))
end

--------------------------------------------------------------------------------
-- SAVE BUTTON STATE
--------------------------------------------------------------------------------
-- Focus mode button: off with no note selected, and off while the note is
-- locked, since Focus mode does not honour the lock (Dukul, 2026-09-27)
-- The note the title-bar Focus mode button opens (ALL-569): the note in the
-- editor, or in the explorer grid the one note picked there; nil = none.
-- In the grid the editor's last note is not open, so it does not count
-- (Dukul, 2026-10-25: Focus opened the previous note from the explorer)
function BNB.FocusModeTarget()
    local EX = BNB.Explorer
    if EX and EX.Mode and EX.Mode() == "grid" then
        local K = BNB._ExplorerKit
        local ids = K and K.Picked and K.Picked()
        if ids and #ids == 1 then return ids[1], true end
        return nil
    end
    return BNB._currentNoteID, false
end

local function RefreshFocusButton()
    local btn = BNB._focusModeBtn
    if not btn then return end
    local id, picked = BNB.FocusModeTarget()
    local ok
    if picked then ok = not NoteIsLocked(BNB.GetNote(id))
    else ok = id ~= nil and not BNB._editorLocked end
    btn:SetEnabled(ok)   -- the icon button draws its own disabled look
end
BNB.RefreshFocusButton = RefreshFocusButton

function BNB.UpdateSaveButtonState(ed)
    ed = Ed(ed)
    local saveBtn = ed and ed.saveBtn
    if not saveBtn then return end
    local enabled = ed.dirty == true
    saveBtn._showsDirty = enabled   -- MarkDirty skips the update while true
    saveBtn:SetEnabled(enabled)
    saveBtn:SetAlpha(enabled and 1.0 or BNB.DimAlpha(0.4))
    if saveBtn._tx then saveBtn._tx:SetDesaturated(not enabled) end
    -- Keep focus button in sync: disabled with no note or a locked note
    local hasNote = ed.noteID ~= nil
    RefreshFocusButton()
    -- Share button: enabled whenever a note is selected
    if ed.wyShareBtn then
        ed.wyShareBtn:SetIconEnabled(hasNote)
    end
end

-- ed = the editor that changed (nil = the active one)
BNB.MarkDirty = function(ed)
    ed = Ed(ed)
    BNB.Editor.SetDirty(true, ed)
    -- Runs on every keystroke: the buttons only change when the Save button
    -- does not show the note as changed yet (PERF-04)
    if not (ed and ed.saveBtn and ed.saveBtn._showsDirty) then BNB.UpdateSaveButtonState(ed) end
    if BNB.ScheduleAutoSave then BNB.ScheduleAutoSave(ed) end   -- ALL-52
    BNB.SendMessage("EditorDirty")   -- the rich preview follows (RichPreview.lua)
end

-- Automatic save mode hides the Save button and closes its gap: the buttons
-- after it are anchored at fixed x offsets, so each moves left by one slot.
-- The Reference Box button does the same when that module is off (Dukul,
-- 2026-09-28; it used to stay, greyed), and so does the Tasks button when
-- Tasks is off (ALL-102). _baseX is recorded once, when the toolbar is built.
-- Called on save-mode, Reference Box and Tasks toggles.
-- The ab-forever action bar art is more detailed, so its icons (and slots) are
-- drawn AB_GROW px larger wherever it is used (Dukul, 2026-09-27; BNB.AbDetailed,
-- Init.lua). Set by BuildToolbar, once the settings are loaded.
local AB_GROW     = 0
local SAVE_SLOT_W = 32
local function ApplySaveModeTo(ed)
    local bar, saveBtn = ed.toolbar, ed.saveBtn
    if not (bar and saveBtn) then return end
    local auto = BNB.IsAutoSave and BNB.IsAutoSave()
    saveBtn:SetShown(not auto)
    local hidden = {}   -- module buttons switched off, each closing its slot
    local rb    = ed.refBoxBtn
    local rbOff = BigNoteBoxDB and BigNoteBoxDB.referenceBoxEnabled == false
    if rb then rb:SetShown(not rbOff); if rbOff then hidden[#hidden + 1] = rb end end
    local tb    = ed.tasksBtn
    local tbOff = BNB.TasksEnabled and not BNB.TasksEnabled()
    if tb then tb:SetShown(not tbOff); if tbOff then hidden[#hidden + 1] = tb end end
    local pb    = ed.pinBtn   -- Sticky Notes module off (ALL-343, ALL-458)
    local pbOff = not BNB.StickiesEnabled()
    if pb then pb:SetShown(not pbOff); if pbOff then hidden[#hidden + 1] = pb end end
    local sb    = ed.sitBtn   -- Situations module off (ALL-538)
    local sbOff = BNB.SituationsEnabled and not BNB.SituationsEnabled()
    if sb then sb:SetShown(not sbOff); if sbOff then hidden[#hidden + 1] = sb end end
    for _, c in ipairs({ bar:GetChildren() }) do
        if c._baseX then
            local shift = auto and SAVE_SLOT_W or 0
            for _, h in ipairs(hidden) do
                if h._baseX and c._baseX > h._baseX then shift = shift + SAVE_SLOT_W end
            end
            c:ClearAllPoints()
            c:SetPoint("LEFT", bar, "LEFT", c._baseX - shift, 0)
        end
    end
end
-- A setting or module switch: every editor's action bar (ed = only that one)
function BNB.ApplySaveMode(ed)
    if IsEd(ed) then ApplySaveModeTo(ed) else EachEditor(ApplySaveModeTo) end
end

--------------------------------------------------------------------------------
-- TIMESTAMP FORMATTING
-- Respects BigNoteBoxDB.dateFormat and BigNoteBoxDB.use24Hour.
-- Relative format uses coarse buckets (< 1m, < 1h, < 1d, < 7d, < 30d, etc.)
--------------------------------------------------------------------------------
local function FmtDatePart(ts, fmt)
    if fmt == "DD-MM-YYYY" then
        return BNB.Date("%d-%m-%Y", ts)
    elseif fmt == "MM-DD-YYYY" then
        return BNB.Date("%m-%d-%Y", ts)
    end
    return BNB.Date("%Y-%m-%d", ts)  -- YYYY-MM-DD (default)
end

local function FmtClockPart(ts, use24)
    if use24 then return BNB.Date("%H:%M", ts) end
    local h = tonumber(BNB.Date("%H", ts))
    local m = BNB.Date("%M", ts)
    local ampm = h >= 12 and "pm" or "am"
    h = h % 12; if h == 0 then h = 12 end
    return h .. ":" .. m .. " " .. ampm
end

-- "3 weeks ago" / "1 week ago": REL_<unit>_AGO_FMT, REL_<unit>_AGO_ONE for one
local function Ago(n, unit)
    if n == 1 then return L["REL_" .. unit .. "_AGO_ONE"] end
    return string.format(L["REL_" .. unit .. "_AGO_FMT"], n)
end

local FitStatsRow   -- the row under the title on a narrow window, defined by UpdateStatsStrip

local function FmtTime(ts)
    if not ts or ts == 0 then return "" end
    local db       = BigNoteBoxDB
    local fmt      = db and db.dateFormat or BNB.DEFAULTS.dateFormat
    local use24    = db == nil or db.use24Hour ~= false

    if fmt == "relative" then
        local diff = time() - ts
        if diff < 60         then return L["REL_JUST_NOW"]
        elseif diff < 3600   then return string.format(L["REL_MIN_AGO_FMT"],    math.floor(diff/60))
        elseif diff < 86400  then return string.format(L["REL_HOUR_AGO_FMT"],   math.floor(diff/3600))
        elseif diff < 604800 then return string.format(L["REL_DAY_AGO_FMT"],    math.floor(diff/86400))
        -- Weeks, months, years are words: one of them has its own key (ALL-488)
        elseif diff < 2592000 then return Ago(math.floor(diff/604800), "WEEK")
        elseif diff < 31536000 then return Ago(math.floor(diff/2592000), "MONTH")
        else return Ago(math.floor(diff/31536000), "YEAR") end
    end

    return FmtDatePart(ts, fmt) .. " " .. FmtClockPart(ts, use24)
end
-- Shared with UI/FocusEditor.lua (called at runtime, so load order does not matter)
BNB.FmtTime = FmtTime

-- Absolute date / clock in the Appearance format, for text inserted into a
-- note (ALL-66). The Relative setting has no fixed date, so it gives YYYY-MM-DD.
function BNB.FmtDate(ts)
    local db = BigNoteBoxDB
    return FmtDatePart(ts or time(), db and db.dateFormat)
end
function BNB.FmtClock(ts)
    local db = BigNoteBoxDB
    return FmtClockPart(ts or time(), db == nil or db.use24Hour ~= false)
end

-- Fixed "YYYY-MM-DD  H:MM" stamp for history rows, whatever the date setting
-- (a list of versions reads best in one sortable form). Moved here from
-- Widgets.lua so all four formatters share the date and clock parts (CMP-05).
function BNB.FmtTs(ts)
    if not ts or ts == 0 then return L["TS_UNKNOWN"] end
    local db = BigNoteBoxDB
    return FmtDatePart(ts) .. "  " .. FmtClockPart(ts, db == nil or db.use24Hour ~= false)
end

--------------------------------------------------------------------------------
-- TITLE FIELD
-- AddPlaceholder called ONCE at build time.
--------------------------------------------------------------------------------
local RICH_BADGE_SIZE = 22
local TITLE_H, TLDR_LINE_H = 36, 18  -- the title box; what the tl;dr line above it adds (ALL-372)
-- Per editor: ed.titleTop = where the title sits in its box (under the tl;dr
-- line while that shows), ed.titleLeft = how far the title and tl;dr move
-- right for the note icon (explorer view only)

-- The title, the rich badge and the language shield, under the tl;dr line
-- when it shows. The shield sits left of the rich badge (ALL-619)
local function PlaceTitle(ed, rich)
    local eb, badge, lang = ed.title, ed.richBadge, ed.langBadge
    if not eb then return end
    local titleTop, titleLeft = ed.titleTop, ed.titleLeft
    local bg = eb:GetParent()
    if rich == nil then rich = badge and badge:IsShown() end
    local langShown = lang and lang:IsShown()
    local right = -6
    if rich then right = right - RICH_BADGE_SIZE - 6 end
    if langShown then right = right - RICH_BADGE_SIZE - 6 end
    eb:ClearAllPoints()
    eb:SetPoint("TOPLEFT",  bg, "TOPLEFT",  6 + titleLeft, titleTop)
    eb:SetPoint("TOPRIGHT", bg, "TOPRIGHT", right, titleTop)
    if bg._focusBox then bg._focusBox:SetPoint("TOPLEFT", bg, "TOPLEFT", titleLeft, titleTop) end
    local line = ed.tldr
    if line then
        line:SetPoint("TOPLEFT", bg, "TOPLEFT", 8 + titleLeft, -1)
        if line._combo then line._combo:SetPoint("TOPLEFT", bg, "TOPLEFT", 4 + titleLeft, 0) end
    end
    if badge then
        badge:ClearAllPoints()
        badge:SetPoint("RIGHT", bg, "TOPRIGHT", -6, titleTop - TITLE_H / 2)
    end
    if lang then
        lang:ClearAllPoints()
        lang:SetPoint("RIGHT", bg, "TOPRIGHT", rich and -(RICH_BADGE_SIZE + 12) or -6,
            titleTop - TITLE_H / 2)
    end
end

-- The language shield on the title row (Dukul, 2026-10-30): Dukul's
-- Assets/Flags shield for a note with Korean, Chinese or Japanese text.
-- text = what the body box holds (typing, via ApplyNoteFont) or the saved body
local LANG_SHIELD = { ko = "shield-ko", cn = "shield-cn", ja = "shield-ja", ua = "shield-ua", gr = "shield-gr" }
-- No script shield: the note's spelling language when it is not the
-- game's own (BNB.Spell.TitleShield, Dukul 2026-11-01); code "spell:frFR"
function BNB.RefreshEditorLangBadge(text, ed)
    ed = Ed(ed)
    local lang = ed and ed.langBadge
    if not lang then return end
    local code = BNB.TextShield and BNB.TextShield(text)
    local file = code and LANG_SHIELD[code]
    if not code and BNB.Spell and BNB.Spell.TitleShield then
        local sl, sf = BNB.Spell.TitleShield(ed.noteID)
        if sl then code, file = "spell:" .. sl, sf end
    end
    local was = lang._code
    lang._code = code
    if code then
        lang._tx:SetTexture("Interface\\AddOns\\BigNoteBox\\Assets\\Flags\\" .. file)
    end
    lang:SetShown(code ~= nil)
    if was ~= code then PlaceTitle(ed) end
end

-- Shows the rich badge for a rich note and moves the title's right edge
-- clear of it. Run by LoadNoteInEditor, which every rich/plain switch calls.
local function RefreshRichBadge(ed, note)
    local badge, eb = ed.richBadge, ed.title
    if not (badge and eb) then return end
    local rich = BNB.AdvancedMode.IsRich(note)   -- false while Rich Notes is off (ALL-343)
    badge:SetShown(rich)
    BNB.RefreshEditorLangBadge(note and note.body, ed)
    -- The title's own right edge (TOPRIGHT): a BOTTOMRIGHT point added on top
    -- of it left the title box over the badge, so a hover or click went to
    -- the title, never the badge's tooltip (ALL-452)
    PlaceTitle(ed, rich)
end

-- The status bar's hover tooltip: the open note's full dates, zone and
-- coords. One for the editor and Focus mode, set as an OnEnter script:
-- owner = the hover frame. id = the note (an editor passes its own; Focus
-- mode sets this as the script itself, so its second argument is OnEnter's
-- motion flag: anything not a string = BNB._currentNoteID, Focus mode's note).
function BNB.ShowNoteStatusTip(owner, id)
    if type(id) ~= "string" then id = BNB._currentNoteID end
    local note = id and BNB.GetNote(id)
    if not note then return end
    local db    = BigNoteBoxDB
    local use24 = db == nil or db.use24Hour ~= false
    local function AbsTime(ts)
        if not ts or ts == 0 then return nil end
        local d = BNB.Date("%Y-%m-%d", ts)
        local t
        if use24 then
            t = BNB.Date("%H:%M", ts)
        else
            local h = tonumber(BNB.Date("%H", ts))
            local ampm = h >= 12 and "pm" or "am"
            h = h % 12; if h == 0 then h = 12 end
            t = h .. ":" .. BNB.Date("%M", ts) .. " " .. ampm
        end
        return d .. " " .. t
    end
    local created = note.created and AbsTime(note.created)
    local updated = note.updated and AbsTime(note.updated)
    if not created and not updated then return end
    GameTooltip:SetOwner(owner, "ANCHOR_TOP")
    if created then GameTooltip:AddLine(string.format(L["NE_CREATED_FMT"], created), 0.7, 0.7, 0.7) end
    if updated then GameTooltip:AddLine(string.format(L["NE_EDITED_FMT"], updated), 0.7, 0.7, 0.7) end
    local zone = note.coordZone or L["CFG_EXPORT_UNKNOWN_AUTHOR"]
    GameTooltip:AddLine(string.format(L["NE_ZONE_FMT"], zone), 0.7, 0.7, 0.7)
    if note.coordX and note.coordY then
        GameTooltip:AddLine(string.format(L["NE_COORDS_FMT"], note.coordX, note.coordY), 0.7, 0.7, 0.7)
    end
    GameTooltip:Show()
end

-- The title row's pieces, built by BuildTitleField below (split out of it
-- under the long-function rule, ALL-547 S1). Each takes the editor it
-- belongs to; bg = the title box, eb = the title edit box.

-- The rich badge and the language shield at the title's right end
local function BuildTitleBadges(ed, bg, eb)
    -- Rich-note badge at the right end of the title, the icon Oracle search
    -- shows on rich results (Dukul, 2026-09-27). Shown by RefreshRichBadge.
    local richBadge = CreateFrame("Frame", nil, bg)
    richBadge:SetSize(RICH_BADGE_SIZE, RICH_BADGE_SIZE)
    -- At the box's right end (not the title's, which moves clear of it), one
    -- level over the title so the mouse reaches it (ALL-452)
    richBadge:SetPoint("RIGHT", bg, "TOPRIGHT", -6, -TITLE_H / 2)
    richBadge:SetFrameLevel(eb:GetFrameLevel() + 1)
    local richTx = richBadge:CreateTexture(nil, "ARTWORK")
    richTx:SetAllPoints()
    -- Skin mode: Dukul's white s-icon-skin-rich in the skin's accent colour
    -- (2026-10-08; the Oracle keeps s-icon-rich until its skin set is done)
    if BigNoteBoxDB and BigNoteBoxDB.skinMode then
        richTx:SetTexture("Interface\\AddOns\\BigNoteBox\\Assets\\Search\\s-icon-skin-rich")
        BNB.RegisterSkinAccentTex(richTx)
    else
        richTx:SetTexture("Interface\\AddOns\\BigNoteBox\\Assets\\Search\\s-icon-rich")
    end
    richBadge:EnableMouse(true)
    richBadge:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOMLEFT")
        GameTooltip:AddLine(L["ORACLE_BADGE_RICH"], 1, 1, 1)
        GameTooltip:AddLine(L["NE_RICH_BADGE_TIP"], 0.7, 0.7, 0.7, true)
        GameTooltip:Show()
    end)
    richBadge:SetScript("OnLeave", function() GameTooltip:Hide() end)
    richBadge:Hide()
    Put(ed, "richBadge", richBadge)

    -- Language shield, left of the rich badge (placed by PlaceTitle, shown
    -- by BNB.RefreshEditorLangBadge)
    local langBadge = CreateFrame("Frame", nil, bg)
    langBadge:SetSize(RICH_BADGE_SIZE, RICH_BADGE_SIZE)
    langBadge:SetFrameLevel(eb:GetFrameLevel() + 1)
    langBadge._tx = langBadge:CreateTexture(nil, "ARTWORK")
    langBadge._tx:SetAllPoints()
    langBadge:EnableMouse(true)
    langBadge:SetScript("OnEnter", function(self)
        local spell = self._code and self._code:match("^spell:(.+)")
        if spell and BNB.Spell then
            GameTooltip:SetOwner(self, "ANCHOR_BOTTOMLEFT")
            GameTooltip:AddLine(string.format(L["NT_SPELL_LANG_FMT"], BNB.Spell.LangName(spell)), 1, 1, 1)
            GameTooltip:AddLine(L["NE_SPELL_BADGE_TIP"], 0.7, 0.7, 0.7, true)
            GameTooltip:Show()
            return
        end
        local key = ({ ko = "NE_LANG_BADGE_KOREAN", cn = "NE_LANG_BADGE_CHINESE",
            ja = "NE_LANG_BADGE_JAPANESE", ua = "NE_LANG_BADGE_CYRILLIC",
            gr = "NE_LANG_BADGE_GREEK" })[self._code]
        if not key then return end
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOMLEFT")
        GameTooltip:AddLine(L[key], 1, 1, 1)
        GameTooltip:AddLine(L["NE_LANG_BADGE_TIP"], 0.7, 0.7, 0.7, true)
        GameTooltip:Show()
    end)
    langBadge:SetScript("OnLeave", function() GameTooltip:Hide() end)
    langBadge:Hide()
    Put(ed, "langBadge", langBadge)
end

-- The tl;dr line above the title -> the line
local function BuildTldrLine(ed, bg, eb)
    -- tl;dr line above the title (ALL-372): "tl;dr - <text>" with Dukul's
    -- edit icon, or a faint "Add a tl;dr" with the add icon; the same size
    -- as the dates row and lighter (Dukul, 2026-10-17: under the title at
    -- 8 pt it was hard to see). A click edits it in place. Filled by
    -- RefreshEditorTldr; bg grows by the line and the title moves down
    local ASSETS = "Interface\\AddOns\\BigNoteBox\\Assets\\UI\\"
    local skin = BigNoteBoxDB and BigNoteBoxDB.skinMode and BNB.GetSkinPreset
    local line = CreateFrame("Button", nil, bg)
    line:SetPoint("TOPLEFT", bg, "TOPLEFT", 8, -1)
    line:SetHeight(TLDR_LINE_H)
    line:SetFrameLevel(eb:GetFrameLevel() + 1)
    local tldr = line:CreateFontString(nil, "OVERLAY", "BNBFontNormalSmall")
    tldr:SetPoint("LEFT", line, "LEFT", 0, 0)
    tldr:SetJustifyH("LEFT")
    tldr:SetWordWrap(false)
    if skin then
        local br, bg_, bb = BNB.SkinBorderOf(BNB.GetSkinPreset())
        tldr:SetTextColor(br * 1.3, bg_ * 1.3, bb * 1.3)
        BNB.RegisterSkinLabel(tldr, 1.3)
    else
        tldr:SetTextColor(0.82, 0.82, 0.82)
    end
    local icon = line:CreateTexture(nil, "OVERLAY")
    icon:SetSize(12, 12)
    icon:SetPoint("LEFT", tldr, "RIGHT", 4, 0)
    if skin then BNB.RegisterSkinAccentTex(icon) else icon:SetVertexColor(0.82, 0.82, 0.82) end
    line._fs, line._icon, line._assets = tldr, icon, ASSETS
    line:SetScript("OnEnter", function(self)
        icon:SetAlpha(1); tldr:SetAlpha(1)
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOMLEFT")
        GameTooltip:AddLine(L[self._has and "NE_TLDR_EDIT_TIP" or "NE_TLDR_ADD"], 1, 1, 1)
        GameTooltip:AddLine(string.format(L["NE_TLDR_CLICK_TIP_FMT"], BNB.TLDR_MAX), 0.78, 0.78, 0.78, true)
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine(L["TLDR_TOKENS_TIP"], 0.78, 0.78, 0.78, true)
        GameTooltip:Show()
    end)
    line:SetScript("OnLeave", function(self)
        GameTooltip:Hide()
        if not self._has then tldr:SetAlpha(0.6) end
        icon:SetAlpha(0.8)
    end)
    line:SetScript("OnClick", function() if ed.editTldr then ed.editTldr() end end)
    line:Hide()
    Put(ed, "tldr", line)
    return line
end

-- The note icon left of the tl;dr and title (explorer view)
local function BuildNoteIconHost(ed, bg, eb)
    -- The note's icon left of the tl;dr and title, in the explorer view only
    -- (Dukul, 2026-10-22: no list beside the open note shows it). Painted
    -- with the list's own BNB.PaintNoteIcon (icon frame or border included)
    -- by BNB._SyncEditorNoteIcon. A click opens Note Settings on its
    -- Appearance tab (Dukul, 2026-10-22); not on system notes (read-only)
    local iconHost = CreateFrame("Frame", nil, bg)
    iconHost:SetFrameLevel(eb:GetFrameLevel() + 1)
    iconHost:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOMRIGHT")
        GameTooltip:AddLine(L["NE_NOTE_ICON_TIP"], 1, 1, 1)
        GameTooltip:Show()
    end)
    iconHost:SetScript("OnLeave", function() GameTooltip:Hide() end)
    iconHost:SetScript("OnMouseUp", function(self, button)
        if button ~= "LeftButton" or not self:IsMouseOver() then return end
        local id = ed.noteID
        if id and BNB.OpenNoteConfig then BNB.OpenNoteConfig(id, "appearance") end
    end)
    local noteIcon = iconHost:CreateTexture(nil, "ARTWORK")
    noteIcon:SetAllPoints()
    iconHost._icon = noteIcon
    iconHost:Hide()
    Put(ed, "noteIcon", iconHost)
end

-- The tl;dr's in-place edit box over the line: ed.editTldr() opens it,
-- ed.cancelTldr() closes it unsaved
local function BuildTldrEditor(ed, bg, line)
    -- The in-place edit box: the same combo as the Situations tab (snippets
    -- on the arrow). Enter or clicking away saves, Esc cancels; it closes
    -- once neither the box nor its snippet menu is in use
    local editID, cancel, combo
    local function Finish()
        if not combo:IsShown() or combo.eb:HasFocus() then return end
        local dd = combo.eb:GetParent()
        if dd.IsMenuOpen and dd:IsMenuOpen() then return end
        combo:Hide(); editID = nil; line._editing = nil
        BNB.RefreshEditorTldr(ed)
    end
    combo = BNB.CreateTextCombo(bg, 100, TLDR_LINE_H + 2, {
        values = BNB.TldrSnippets, maxLetters = BNB.TLDR_MAX, placeholder = L["SIT_TLDR_HINT"],
        onCommit = function(text)
            local id = editID
            local note = id and not cancel and BNB.GetNote(id)
            if note then
                local t = BNB.CleanTldr(text)
                if t ~= note.tldr then
                    if t then BNB.UpdateNote(id, { tldr = t })
                    else BNB.UpdateNote(id, { _clear = { "tldr" } }) end
                end
            end
            C_Timer.After(0, Finish)
        end,
    })
    combo:ClearAllPoints()
    combo:SetPoint("TOPLEFT",  bg, "TOPLEFT",  4, 0)
    combo:SetPoint("TOPRIGHT", bg, "TOPRIGHT", -6, 0)
    combo:SetFrameLevel(line:GetFrameLevel() + 1)
    line._combo = combo   -- PlaceTitle moves its left edge clear of the note icon
    combo.eb:SetScript("OnEscapePressed", function(self) cancel = true; self:ClearFocus() end)
    -- {{date}} and the other snapshot tokens fill as typed (ALL-481); no undo here
    if BNB.Tokens then BNB.Tokens.WireExpand(combo.eb); BNB.Tokens.WireAutocomplete(combo.eb) end
    do
        local dd = combo.eb:GetParent()
        if dd.OnMenuClosed then
            hooksecurefunc(dd, "OnMenuClosed", function() C_Timer.After(0, Finish) end)
        end
    end
    combo:Hide()
    function ed.editTldr()
        local id = ed.noteID
        local note = id and BNB.GetNote(id)
        if not note or ed.locked then return end
        editID, cancel, line._editing = id, false, true
        GameTooltip:Hide()
        line:Hide()
        combo:SetText(note.tldr or "")
        combo:Show()
        combo.eb:SetFocus()
        combo.eb:HighlightText()
    end
    function ed.cancelTldr()
        if not combo:IsShown() then return end
        cancel = true
        combo.eb:ClearFocus()
        combo:Hide(); editID = nil; line._editing = nil
    end
    -- A FontString, not SimpleHTML: safe to fit inside OnSizeChanged
    bg:HookScript("OnSizeChanged", function() BNB._FitEditorTldr(ed) end)
end

-- The status bar at the pane's bottom: dates / coords, their hover box, the
-- counts and the markup warning -> tsStrip, statsStrip
local function BuildStatusRow(ed, parent)
    -- The status bar at the bottom of the pane, the Explorer view's look
    -- (Dukul, 2026-10-25: "move the created edited character counter etc.
    -- (status) to the bottom of the window like we do in explorer mode"):
    -- dates and coords on the left, the counts on the right
    local status = BNB.CreateStatusBar(parent, PAD)
    Put(ed, "statusBar", status)
    Foot(ed, parent)
    local function SyncFoot() SetFootDown(ed, not status:IsShown()) end
    hooksecurefunc(status, "Show", SyncFoot)
    hooksecurefunc(status, "Hide", SyncFoot)
    hooksecurefunc(status, "SetShown", SyncFoot)
    local tsStrip = status:CreateFontString(nil, "OVERLAY", "BNBFontNormalSmall")
    tsStrip:SetPoint("LEFT",  status, "LEFT",  PAD, 0)
    tsStrip:SetPoint("RIGHT", status, "RIGHT", -(PAD + BNB.STATUS_GRIP_W), 0)
    tsStrip:SetHeight(TSTAMP_H)
    tsStrip:SetJustifyH("LEFT")
    tsStrip:SetWordWrap(false)
    tsStrip:SetText("")
    BNB.SetTextWhite(tsStrip, 0.75)

    -- Invisible hover frame over the timestamp strip.
    -- Always shows full detail tooltip: absolute dates, zone, and coords.
    local tsHover = CreateFrame("Frame", nil, status)
    tsHover:SetAllPoints(status)
    tsHover:EnableMouse(true)
    tsHover:SetScript("OnEnter", function(self) BNB.ShowNoteStatusTip(self, ed.noteID) end)
    tsHover:SetScript("OnLeave", function() GameTooltip:Hide() end)
    Put(ed, "tsHover", tsHover)   -- hidden with the strip in a rich note's Note view (ALL-286)
    -- Narrow window: the row gives way on the next frame (FitStatsRow, ALL-487)
    local fitKey = Editor.Key(ed, "editorStatsFit")
    local function Fit() FitStatsRow(ed) end
    local function FitLater() BNB.Debounce(fitKey, 0, Fit) end
    parent:HookScript("OnSizeChanged", FitLater)

    -- Word/char count label (M) — right-aligned in the same strip
    local statsStrip = status:CreateFontString(nil, "OVERLAY", "BNBFontNormalSmall")
    statsStrip:SetPoint("LEFT",  status, "LEFT",  PAD, 0)
    statsStrip:SetPoint("RIGHT", status, "RIGHT", -(PAD + BNB.STATUS_GRIP_W), 0)
    statsStrip:SetHeight(TSTAMP_H)
    statsStrip:SetJustifyH("RIGHT")
    statsStrip:SetWordWrap(false)
    statsStrip:SetText("")
    BNB.SetTextWhite(statsStrip, 0.75)

    -- Markup to fix (ALL-264): left of the counts, over the timestamp hover,
    -- in a rich note's Markup view. Placed and filled by RefreshMarkupWarn.
    local warn = CreateFrame("Frame", nil, parent)
    warn:SetFrameLevel(tsHover:GetFrameLevel() + 2)
    warn:SetHeight(TSTAMP_H + 2)
    warn:EnableMouse(true)
    local warnTx = warn:CreateFontString(nil, "OVERLAY", "BNBFontNormalSmall")
    warnTx:SetPoint("RIGHT")
    warnTx:SetTextColor(1, 0.6, 0.2)
    warn._text = warnTx
    warn:SetScript("OnEnter", function(self)
        local list = self._repairs
        if not list then return end
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine(L["NE_MARKUP_WARN_TITLE"], 1, 0.6, 0.2)
        local MAX = 10
        for i = 1, math.min(#list, MAX) do
            GameTooltip:AddLine(BNB.AdvancedMode.DescribeRepair(list[i]), 1, 1, 1, true)
        end
        if #list > MAX then
            GameTooltip:AddLine(string.format(L["NE_MARKUP_WARN_MORE_FMT"], #list - MAX), 0.7, 0.7, 0.7)
        end
        GameTooltip:AddLine(L["NE_MARKUP_WARN_DESC"], 0.7, 0.7, 0.7, true)
        GameTooltip:Show()
    end)
    warn:SetScript("OnLeave", function() GameTooltip:Hide() end)
    warn:Hide()
    Put(ed, "markupWarn", warn)
    return tsStrip, statsStrip
end

-- The title box's focus look, placeholder, keys and typing; a new note left
-- untitled offers to discard it
local function WireTitleBox(ed, eb, fb)
    local phFocusGained, phFocusLost

    eb:SetScript("OnEditFocusGained", function(self)
        if fb.SetBackdropColor then
            fb:SetBackdropColor(0.06, 0.06, 0.09, 0.85)
            fb:SetBackdropBorderColor(0.35, 0.35, 0.38, 1)
        end
        if phFocusGained then phFocusGained(self) end
    end)
    eb:SetScript("OnEditFocusLost", function(self)
        if fb.SetBackdropColor then
            fb:SetBackdropColor(0.06, 0.06, 0.09, 0)
            fb:SetBackdropBorderColor(0.30, 0.30, 0.32, 0)
        end
        if phFocusLost then phFocusLost(self) end
    end)

    BNB.AddPlaceholder(eb, L["NOTE_TITLE_HINT"], 0.35, 0.35, 0.35)

    phFocusGained = eb:GetScript("OnEditFocusGained")
    phFocusLost   = eb:GetScript("OnEditFocusLost")
    eb:SetScript("OnEditFocusGained", function(self)
        if fb.SetBackdropColor then
            fb:SetBackdropColor(0.06, 0.06, 0.09, 0.85)
            fb:SetBackdropBorderColor(0.35, 0.35, 0.38, 1)
        end
        if phFocusGained then phFocusGained(self) end
    end)
    -- Cancel an unsaved new note: if the title is empty when focus leaves the
    -- title box, check whether this is a "pending new note" (_pendingNewNoteID).
    -- If it is pending AND focus didn't move to the body or NoteConfig, show a
    -- discard confirmation popup. If the title has text, clear the pending flag
    -- (note is now named — clicking away just saves normally).
    -- Discard: the new, still untitled note goes (ALL-572 S3: was the popup's OnAccept)
    local function DiscardNewNote()
        local id = BNB._pendingNewNoteID
        BNB._pendingNewNoteID = nil
        if not id then return end
        BNB.Editor.SetCurrent(nil, ed)
        if BNB.PurgeNote        then BNB.PurgeNote(id) end
        if BNB.LoadNoteInEditor then BNB.LoadNoteInEditor(nil, ed) end
        -- Close NoteConfig if it was open for this note
        local nc = _G["BigNoteBoxNoteConfigFrame"]
        if nc and nc:IsShown() then nc:Hide() end
    end

    local function MaybeCancelNewNote()
        local id = ed.noteID
        if not id then return end
        local note = BNB.GetNote(id)
        if not note then return end
        local liveTitle = eb._showingPlaceholder and "" or (eb:GetText() or "")

        -- If title now has text, this note is no longer "pending" — nothing to do.
        if liveTitle ~= "" then
            if BNB._pendingNewNoteID == id then BNB._pendingNewNoteID = nil end
            return
        end

        -- Only act on pending new notes (notes created via CreateNewNote with no title yet).
        if BNB._pendingNewNoteID ~= id then return end

        -- Check where focus went. If it went to the body or to NoteConfig, leave
        -- the note alive — the user is still working on it.
        -- (GetCurrentKeyboardFocus does not exist on any client, so this
        -- check never fired before batch 11: ask the box itself.)
        if ed.body and ed.body:HasFocus() then return end
        local nc = _G["BigNoteBoxNoteConfigFrame"]
        if nc and nc:IsShown() then return end

        -- Focus went elsewhere — show the discard popup.
        BNB.Dialog.Confirm({   -- ALL-572 S3
            text = L["NE_DISCARD_POPUP_TEXT"], okLabel = L["NE_DISCARD_BTN"],
            cancelLabel = L["NE_KEEP_EDITING_BTN"], host = ed.host, key = "discardNew",
            onAccept = DiscardNewNote,
            -- "Keep Editing" (or Esc): back to the title field
            onCancel = function()
                C_Timer.After(0.05, function()
                    if ed.title then ed.title:SetFocus() end
                end)
            end,
        })
    end


    eb:SetScript("OnEditFocusLost", function(self)
        if fb.SetBackdropColor then
            fb:SetBackdropColor(0.06, 0.06, 0.09, 0)
            fb:SetBackdropBorderColor(0.30, 0.30, 0.32, 0)
        end
        if phFocusLost then phFocusLost(self) end
        -- Defer so a click on the body editbox or NoteConfig registers first
        C_Timer.After(0.1, MaybeCancelNewNote)
    end)

    eb:SetScript("OnEscapePressed", function(self)
        self:ClearFocus()
        MaybeCancelNewNote()
    end)
    eb:SetScript("OnEnterPressed",  function(self)
        self:ClearFocus()
        if ed.body then ed.body:SetFocus() end
    end)
    eb:SetScript("OnTextChanged", function(self, userInput)
        if userInput and not self._showingPlaceholder then
            BNB.MarkDirty(ed)
            -- Once the user has typed a title, the note is no longer "pending"
            local liveTitle = self._showingPlaceholder and "" or (self:GetText() or "")
            if liveTitle ~= "" and BNB._pendingNewNoteID == ed.noteID then
                BNB._pendingNewNoteID = nil
            end
            -- Live-sync NoteConfig title bar as the user types
            if BNB._syncNoteConfigTitle then BNB._syncNoteConfigTitle() end
        end
    end)
end

-- The title row: the box with its badges, tl;dr line and note icon, the
-- rule under it and the status bar at the pane's bottom
local function BuildTitleField(ed, parent)
    local bg = BNB.CreateBackdropFrame("Frame", nil, parent)
    bg:SetPoint("TOPLEFT",  parent, "TOPLEFT",  PAD,  -PAD)
    bg:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -PAD, -PAD)
    bg:SetHeight(TITLE_H)
    BNB.SetBackdrop(bg, 0.06, 0.06, 0.09, 0, 0.30, 0.30, 0.32, 0)
    -- The frame drawn while the title is edited: the title's own part of bg,
    -- under the tl;dr line (it framed the tl;dr too, 2026-10-18). PlaceTitle
    -- moves its top with the title.
    local fb = BNB.CreateBackdropFrame("Frame", nil, bg)
    fb:SetPoint("TOPLEFT", bg, "TOPLEFT", 0, 0)
    fb:SetPoint("BOTTOMRIGHT", bg, "BOTTOMRIGHT", 0, 0)
    BNB.SetBackdrop(fb, 0.06, 0.06, 0.09, 0, 0.30, 0.30, 0.32, 0)
    bg._focusBox = fb

    -- The box keeps the title's height; the tl;dr line makes bg taller above it
    local eb = CreateFrame("EditBox", nil, bg)
    eb:SetFrameLevel(fb:GetFrameLevel() + 1)
    eb:SetPoint("TOPLEFT",  bg, "TOPLEFT",  6, 0)
    eb:SetPoint("TOPRIGHT", bg, "TOPRIGHT", -6, 0)
    eb:SetHeight(TITLE_H)
    local boldPath = BNB.GetBoldFont and BNB.GetBoldFont()
    if boldPath then
        pcall(function() eb:SetFont(boldPath, BNB.FontPx(boldPath, 20), "") end)
    else
        local font, _, flags = GameFontNormalHuge:GetFont()
        if font then eb:SetFont(font, 20, flags or "")
        else eb:SetFontObject("BNBFontNormalLarge") end
    end
    eb:SetAutoFocus(false)
    eb:SetMaxLetters(200)
    eb:SetTextInsets(2, 2, 2, 2)

    BuildTitleBadges(ed, bg, eb)
    local line = BuildTldrLine(ed, bg, eb)
    BuildNoteIconHost(ed, bg, eb)
    BuildTldrEditor(ed, bg, line)

    -- Underline (always visible)
    local underline = BNB.CreateNoteRule(parent)
    underline:SetPoint("TOPLEFT",  bg, "BOTTOMLEFT",  0, -1)
    underline:SetPoint("TOPRIGHT", bg, "BOTTOMRIGHT", 0, -1)

    -- What sits under the title rule (the formatting bar, the body): where
    -- the timestamp row was, now with no height (the row moved to the status
    -- bar, Dukul 2026-10-25)
    local topRow = CreateFrame("Frame", nil, parent)
    topRow:SetPoint("TOPLEFT",  underline, "BOTTOMLEFT",  2, -2)
    topRow:SetPoint("TOPRIGHT", underline, "BOTTOMRIGHT", -2, -2)
    topRow:SetHeight(1)
    Put(ed, "topRow", topRow)

    local tsStrip, statsStrip = BuildStatusRow(ed, parent)
    WireTitleBox(ed, eb, fb)

    return bg, eb, underline, tsStrip, statsStrip
end

--------------------------------------------------------------------------------
-- STATS STRIP (M) — "1,234 chars  •  187 words"
-- Right-aligned FontString in the timestamp strip row.
-- Updated on every body OnTextChanged and on note load.
--------------------------------------------------------------------------------
-- The markup warning (ALL-264): shown with the counts in a rich note's Markup
-- view (an unlocked one: a locked note is never repaired, ALL-277) while the
-- text has repairs, just left of the count text. Runs with every count update
-- and every view change (UpdateBodyTopAnchor).
local function RefreshMarkupWarn(ed)
    local warn, strip, eb = ed.markupWarn, ed.statsStrip, ed.body
    if not (warn and strip and eb) then return end
    local note = ed.noteID and BNB.GetNote(ed.noteID)
    local list
    if strip:IsShown() and not ed.inViewMode and not ed.locked
       and BNB.AdvancedMode.IsRich(note) then
        list = BNB.AdvancedMode.MarkupRepairs(eb._showingPlaceholder and "" or (eb:GetText() or ""))
    end
    if not (list and #list > 0) then
        warn._repairs = nil
        warn:Hide()
        return
    end
    warn._repairs = list
    warn._text:SetText(string.format(L["NE_MARKUP_WARN_FMT"], #list))
    warn:SetWidth(warn._text:GetStringWidth() + 4)
    warn:ClearAllPoints()
    warn:SetPoint("RIGHT", strip, "RIGHT", -(strip:GetStringWidth() + 12), 0)
    warn:Show()
    if GameTooltip:IsOwned(warn) then warn:GetScript("OnEnter")(warn) end
end

-- The row under the title on a narrow window (ALL-487, Dukul 2026-10-17):
-- the dates / coords on the left and the counts on the right ran into each
-- other. In order, until both fit: the coords go (they are in the hover box),
-- the dates go short ("C: ... - E: ..."), the counts become words only, the
-- counts go. Each strip keeps its texts (tsStrip._parts, statsStrip._full /
-- _short); runs after every text change and, on the next frame, after a
-- size change of the pane, never inside OnSizeChanged.
FitStatsRow = function(ed)
    local ts, st, warn = ed.timestamp, ed.statsStrip, ed.markupWarn
    if not (ts and st and st._full) then return end
    local W = ts:GetWidth() or 0
    if W <= 0 then return end
    local p = ts._parts
    local left  = p and { p.full, p.noCoords, p.short } or {}
    local right = { st._full, st._short, "" }
    local steps = { { 1, 1 }, { 2, 1 }, { 3, 1 }, { 3, 2 }, { 3, 3 } }
    local warnW = (warn and warn:IsShown()) and (warn:GetWidth() + 12) or 0
    -- The text's own width, not the part the strip has room for
    local function TW(fs) return fs.GetUnboundedStringWidth and fs:GetUnboundedStringWidth() or fs:GetStringWidth() end
    for i, s in ipairs(steps) do
        if left[s[1]] then ts:SetText(left[s[1]]) end
        st:SetText(right[s[2]])
        local lw = p and TW(ts) or 0
        if lw + TW(st) + warnW + 16 <= W or i == #steps then break end
    end
    if warn and warn:IsShown() then
        warn:ClearAllPoints()
        warn:SetPoint("RIGHT", st, "RIGHT", -(st:GetStringWidth() + 12), 0)
    end
end

local function UpdateStatsStrip(ed, text)
    local strip = ed.statsStrip
    if not strip then return end
    local fmt = BreakUpLargeNumbers or tostring
    if not text or text == "" then
        strip._full  = L["NE_STATS_EMPTY"]
        strip._short = string.format(L["NE_STATS_WORDS_FMT"], "0")
    else
        local chars = #text
        local words = 0
        for _ in text:gmatch("%S+") do words = words + 1 end
        strip._full  = string.format(L["NE_STATS_FMT"], fmt(chars), fmt(words))
        strip._short = string.format(L["NE_STATS_WORDS_FMT"], fmt(words))
    end
    strip:SetText(strip._full)
    RefreshMarkupWarn(ed)
    FitStatsRow(ed)
end

-- Typing updates the strip once the keys pause (PERF-04): the word count
-- walks the whole body, too much per keystroke in a long note. The body
-- builder makes one such function per editor (BNB.Debounce wants a function
-- built once).
local STATS_DELAY = 0.15
local function UpdateStatsFromEditor(ed)
    local eb = ed.body
    if eb then UpdateStatsStrip(ed, eb.GetRealText and eb:GetRealText() or eb:GetText()) end
end

--------------------------------------------------------------------------------
-- BODY SCROLL EDITBOX
-- AddPlaceholder called ONCE at build time.
-- topAnchor: the frame to anchor TOPLEFT to (WYSIWYG bar, or tsStrip if bar
-- is hidden). BNB.UpdateBodyTopAnchor() re-anchors live on bar toggle.
--------------------------------------------------------------------------------
local function BuildBodyField(ed, parent, topAnchor)
    local bodyPath, bodySize
    if BNB.GetBodyFont then
        bodyPath, bodySize = BNB.GetBodyFont()
    end
    bodySize = bodySize or (BigNoteBoxDB and BigNoteBoxDB.fontSize) or BNB.DEFAULTS.fontSize

    local sf, eb = BNB.CreateScrolledEditBox(Editor.Key(ed, "BigNoteBoxBodyScroll"), parent, bodySize)
    if bodyPath then
        pcall(function() eb:SetFont(bodyPath, BNB.FontPx(bodyPath, bodySize), "") end)
    end

    sf:SetPoint("TOPLEFT",     topAnchor, "BOTTOMLEFT",  PAD, -4)
    sf:SetPoint("BOTTOMRIGHT", Foot(ed, parent), "BOTTOMRIGHT", -22,  TOOLBAR_H + TAG_STRIP_H + PAD)

    BNB.AddPlaceholder(eb, L["NOTE_BODY_HINT"], 0.35, 0.35, 0.35)

    -- Drag-and-drop + Insert Info right-click menu
    if BNB.WireDropTarget       then BNB.WireDropTarget(eb)       end
    if BNB.WireInsertInfoTarget  then BNB.WireInsertInfoTarget(eb) end

    local _undoTimers, _undoForced = ed.undoTimers, ed.undoForced
    local statsKey = Editor.Key(ed, "editorStats")
    local function Stats() UpdateStatsFromEditor(ed) end
    local function NoteID() return ed.noteID end
    eb:SetScript("OnTextChanged", function(self, userInput)
        if not self._showingPlaceholder then
            if userInput then
                -- MarkDirty also schedules the live preview: RichPreview.lua
                -- hooks it (loads after this file, so the hook wraps this
                -- override). Calling ScheduleRender here too ran it twice.
                BNB.MarkDirty(ed)
                if ed.bodyScroll and ed.bodyScroll.UpdateScrollbar then
                    ed.bodyScroll:UpdateScrollbar()
                end
                -- Undo snapshot — hybrid debounce + forced interval.
                -- Both timings are user-configurable in Config > Editor.
                local id = ed.noteID
                if id and not BNB._undoActive then
                    local idleDelay = (BigNoteBoxDB and BigNoteBoxDB.undoIdleDelay)    or 0.8
                    local forcedInt = (BigNoteBoxDB and BigNoteBoxDB.undoForcedInterval) or BNB.DEFAULTS.undoForcedInterval
                    -- First snapshot for this note: push immediately so Undo
                    -- always has a "before" state to return to.
                    if not BNB._undoSnap[id] or BNB._undoStack[id] == nil then
                        BNB.UndoPush(id, self:GetText() or "", self:GetCursorPosition() or 0)
                        if BNB._refreshUndoButtons then BNB._refreshUndoButtons() end
                    else
                        -- Reset idle debounce
                        if _undoTimers[id] then
                            _undoTimers[id]:Cancel()
                            _undoTimers[id] = nil
                        end
                        _undoTimers[id] = C_Timer.NewTimer(idleDelay, function()
                            _undoTimers[id] = nil
                            -- Also cancel any forced-interval timer -- idle won
                            if _undoForced and _undoForced[id] then
                                _undoForced[id]:Cancel()
                                _undoForced[id] = nil
                            end
                            if not BNB._undoActive then
                                BNB.UndoPush(id, self:GetText() or "", self:GetCursorPosition() or 0)
                                if BNB._refreshUndoButtons then BNB._refreshUndoButtons() end
                            end
                        end)
                        -- Start forced-interval timer only if not already running
                        if not _undoForced[id] then
                            _undoForced[id] = C_Timer.NewTimer(forcedInt, function()
                                _undoForced[id] = nil
                                -- Cancel the idle debounce -- forced wins
                                if _undoTimers[id] then
                                    _undoTimers[id]:Cancel()
                                    _undoTimers[id] = nil
                                end
                                if not BNB._undoActive then
                                    BNB.UndoPush(id, self:GetText() or "", self:GetCursorPosition() or 0)
                                    if BNB._refreshUndoButtons then BNB._refreshUndoButtons() end
                                end
                            end)
                        end
                    end
                end
            end
            BNB.Debounce(statsKey, STATS_DELAY, Stats)
        end
    end)
    -- {{date}} and the other snapshot tokens expand as typed (ALL-481)
    if BNB.Tokens then BNB.Tokens.WireExpand(eb, NoteID, function() return BNB.Tokens.NotePlain(ed.noteID) end) end

    -- Ctrl+Z = undo, Ctrl+Shift+Z or Ctrl+Y = redo.
    -- We only call SetPropagateKeyboardInput(false) for keys we consume.
    -- EditBox absorbs all other input natively — no else branch needed.
    eb:SetScript("OnKeyDown", function(self, key)
        local ctrl  = IsControlKeyDown()
        local shift = IsShiftKeyDown()

        if ctrl and key == "Z" and not shift then
            -- Undo
            BNB.SetPropagate(self, false)
            local id = ed.noteID
            if id and BNB.UndoCanUndo(id) and not ed.locked then
                -- Cancel pending debounce and forced-interval timer
                if _undoTimers[id] then _undoTimers[id]:Cancel(); _undoTimers[id] = nil end
                if _undoForced[id]  then _undoForced[id]:Cancel();  _undoForced[id]  = nil end
                BNB._undoActive = true
                local text, cursor = BNB.UndoStep(id)
                if text then
                    self:SetText(text)
                    C_Timer.After(0, function() self:SetCursorPosition(cursor or 0) end)
                    BNB.MarkDirty(ed)
                end
                BNB._undoActive = false
                if BNB._refreshUndoButtons then BNB._refreshUndoButtons() end
            end

        elseif ctrl and ((key == "Z" and shift) or key == "Y") then
            -- Redo
            BNB.SetPropagate(self, false)
            local id = ed.noteID
            if id and BNB.UndoCanRedo(id) and not ed.locked then
                if _undoTimers[id] then _undoTimers[id]:Cancel(); _undoTimers[id] = nil end
                if _undoForced[id]  then _undoForced[id]:Cancel();  _undoForced[id]  = nil end
                BNB._undoActive = true
                local text, cursor = BNB.RedoStep(id)
                if text then
                    self:SetText(text)
                    C_Timer.After(0, function() self:SetCursorPosition(cursor or 0) end)
                    BNB.MarkDirty(ed)
                end
                BNB._undoActive = false
                if BNB._refreshUndoButtons then BNB._refreshUndoButtons() end
            end
        end
    end)
    -- Typing {{ lists the tokens (ALL-481 S4); after the box's own key
    -- scripts, which a later SetScript would wipe
    if BNB.Tokens then
        BNB.Tokens.WireAutocomplete(eb, NoteID, function() BNB.MarkDirty(ed) end)
    end
    -- No {u} / {s} lines here: the tags show while editing, the lines only
    -- in View mode and the previews (Dukul, 2026-10-25; UI/TextLines.lua)
    -- Spelling mistakes (ALL-559, Features/Spellcheck.lua), every note
    if BNB.Spell then
        BNB.Spell.AttachEditor(eb, sf, NoteID)
    end

    return sf, eb
end

--------------------------------------------------------------------------------
-- PUBLIC: re-anchor body scroll top when wysiwyg bar is shown/hidden.
-- Also handles markup bar (rich notes) and render frame (view mode).
-- Called by ToggleWysiwygBar and rich mode enter/exit.
--------------------------------------------------------------------------------
function BNB.UpdateBodyTopAnchor(ed)
    ed = Ed(ed)
    if not ed then return end
    local sf   = ed.bodyScroll
    local rsf  = ed.renderScroll
    local bar  = ed.wysiwygBar
    local mbar = ed.markupBar
    local ts   = ed.timestamp
    if not ts then return end

    -- A rich note's Note view shows only the title, its rule and the note: no
    -- timestamp / stats row and no formatting toolbar (Dukul, ALL-286). Back
    -- in Markup view they return, the toolbar per its setting. Every mode
    -- change and note load ends here, so this is the one place that decides.
    local ul   = ed.titleUnderline
    local note = ed.noteID and BNB.GetNote(ed.noteID)
    local bare = BNB.AdvancedMode.IsRich(note) and ed.inViewMode == true and ul
    if note then
        local stats, tsHover = ed.statsStrip, ed.tsHover
        local status = ed.statusBar
        if bare then
            ts:Hide()
            if stats   then stats:Hide()   end
            if tsHover then tsHover:Hide() end
            if status  then status:Hide()  end
            if bar     then bar:Hide()     end
        else
            ts:Show()
            if stats   then stats:Show()   end
            if tsHover then tsHover:Show() end
            if status  then status:Show()  end
            if bar then
                if BigNoteBoxDB and BigNoteBoxDB.wysiwygBarVisible == false then bar:Hide() else bar:Show() end
            end
        end
    end

    -- Build anchor chain: tsStrip -> wysiwygBar (if shown) -> markupBar (if shown)
    local topAnchor = bare and ul or (ed.topRow or ts)
    if bar  and bar:IsShown()  then topAnchor = bar  end
    if mbar and mbar:IsShown() then topAnchor = mbar end
    -- The first bar under the title has no top line: the title's underline
    -- is a few px above it (two lines since the timestamp row moved to the
    -- status bar, Dukul 2026-10-26); the formatting bar's bottom line parts
    -- the two bars
    if mbar and mbar._sepT then mbar._sepT:Hide() end
    if bar and bar._sepT then bar._sepT:Hide() end
    -- Find and replace (ALL-582): a row of its own under the bars while open.
    -- Its "main" row is the main window's editor (instance 1)
    local frow = ed.index == 1 and BNB.FindReplace and BNB.FindReplace.RowOf("main")
    if frow and frow:IsShown() then
        if bare then
            BNB.FindReplace.Close()
        else
            frow:ClearAllPoints()
            frow:SetPoint("TOPLEFT",  topAnchor, "BOTTOMLEFT",  0, 0)
            frow:SetPoint("TOPRIGHT", topAnchor, "BOTTOMRIGHT", 0, 0)
            topAnchor = frow
        end
    end

    local bottomOffset = TOOLBAR_H
        + (ed.tagStrip and ed.tagStrip:GetHeight() or TAG_STRIP_H)
        + PAD
    -- The rule starts 2 px left of the strip (BuildTitleField): same text edge
    local topX, topY = PAD, -4
    if topAnchor == ul then topX, topY = PAD + 2, -6 end

    if sf then
        sf:ClearAllPoints()
        sf:SetPoint("TOPLEFT",     topAnchor,      "BOTTOMLEFT",  topX, topY)
        sf:SetPoint("BOTTOMRIGHT", Foot(ed, ed.pane), "BOTTOMRIGHT", -22, bottomOffset)
    end
    if rsf then
        rsf:ClearAllPoints()
        rsf:SetPoint("TOPLEFT",     topAnchor,      "BOTTOMLEFT",  topX, topY)
        rsf:SetPoint("BOTTOMRIGHT", Foot(ed, ed.pane), "BOTTOMRIGHT", -22, bottomOffset)
    end
    RefreshMarkupWarn(ed)   -- shown in Markup view only (ALL-264)
end

--------------------------------------------------------------------------------
-- PUBLIC: toggle WYSIWYG bar visibility (called from Config checkbox). The
-- setting is shared, so every editor follows; shown nil = flip the active
-- editor's bar
--------------------------------------------------------------------------------
function BNB.ToggleWysiwygBar(shown)
    local cur = Ed()
    local bar = cur and cur.wysiwygBar
    if not bar then return end
    local db = BigNoteBoxDB
    if shown == nil then
        shown = not bar:IsShown()
    end
    if db then db.wysiwygBarVisible = shown end
    EachEditor(function(ed)
        if not ed.wysiwygBar then return end
        if shown then ed.wysiwygBar:Show() else ed.wysiwygBar:Hide() end
        BNB.UpdateBodyTopAnchor(ed)
    end)
end

--------------------------------------------------------------------------------
-- TOOLBAR
-- Layout (left -> right): Save | Delete | Duplicate | Edit(locked) | Pin
-- Right side: Send | [tag chips + add-tag input]
--------------------------------------------------------------------------------
-- The Sticky Notes module switch: every editor's sticky button (BuildToolbar
-- runs it once for its own)
function BNB.ApplyEditorStickyBtn()
    EachEditor(function(ed)
        if ed.pinBtn then ed.pinBtn:SetShown(BNB.StickiesEnabled()) end
    end)
    if BNB.ApplySaveMode then BNB.ApplySaveMode() end
end

local function BuildToolbar(ed, parent)
    AB_GROW     = BNB.AbDetailed() and 6 or 0
    SAVE_SLOT_W = 32 + AB_GROW
    -- The larger icons left 2 px above and below them on Retail / Classic normal
    -- mode, where the window's bottom edge sits closer than Forever's chrome
    -- (Dukul, 2026-10-08): the bar grows there. Built before anything else reads it
    local abH = (AB_GROW > 0 and not BNB.IsForever) and (36 + 10) or 36
    -- TOOLBAR_H = all under the tag strip: this bar plus the status bar under
    -- it (2026-10-25), so the offsets from the pane's bottom stay as they were
    TOOLBAR_H = abH + BNB.STATUS_H
    local bar = CreateFrame("Frame", nil, parent)
    bar:SetPoint("BOTTOMLEFT",  Foot(ed, parent), "BOTTOMLEFT",  0, BNB.STATUS_H)
    bar:SetPoint("BOTTOMRIGHT", Foot(ed, parent), "BOTTOMRIGHT", 0, BNB.STATUS_H)
    bar:SetHeight(abH)

    local sep = BNB.CreateNoteRule(parent)
    sep:SetPoint("BOTTOMLEFT",  Foot(ed, parent), "BOTTOMLEFT",  0, TOOLBAR_H)
    sep:SetPoint("BOTTOMRIGHT", Foot(ed, parent), "BOTTOMRIGHT", -1, TOOLBAR_H)

    -- Icon button helper — 26×26, texture from Assets/
    -- Returns btn, tx. Calling btn:SetIconEnabled(bool) sets alpha + desaturation.
    -- Hover: the ui-hover-64 glow behind the icon (gold in normal mode, the skin
    -- accent in skin mode, BNB.TintUIIcon) instead of growing the button
    -- (Dukul, 2026-10-08). Shown only while the button is enabled.
    local ASSETS = "Interface\\AddOns\\BigNoteBox\\Assets\\"
    local BTN_NORMAL = 26 + AB_GROW
    local function AddHoverBg(btn)
        local hv = btn:CreateTexture(nil, "BACKGROUND")
        hv:SetAllPoints()
        hv:SetTexture(BNB.UI_HOVER_TEX)
        BNB.TintUIIcon(hv)
        hv:Hide()
        btn._hoverBg = hv
        return hv
    end
    local function HoverOn(btn)  if btn:IsEnabled() then btn._hoverBg:Show() end end
    local function HoverOff(btn) btn._hoverBg:Hide() end
    local function SlotX(i) return 6 + i * SAVE_SLOT_W end   -- left edge of slot i
    local function MakeIconBtn(parent, texName, tip, w, h)
        local btn = CreateFrame("Button", nil, parent)
        local bw = w or BTN_NORMAL
        local bh = h or BTN_NORMAL
        btn:SetSize(bw, bh)
        local tx = btn:CreateTexture(nil, "ARTWORK")
        tx:SetAllPoints()
        tx:SetTexture(ASSETS .. texName)
        BNB.TintAbIcon(tx)
        AddHoverBg(btn)
        btn:SetScript("OnEnter", function(self)
            HoverOn(self)
            GameTooltip:SetOwner(self, "ANCHOR_TOP")
            GameTooltip:AddLine(type(tip) == "function" and tip() or tip, 1, 1, 1)
            GameTooltip:Show()
        end)
        btn:SetScript("OnLeave", function(self)
            HoverOff(self)
            GameTooltip:Hide()
        end)
        btn:HookScript("OnDisable", HoverOff)
        btn._tx = tx
        -- Helper: set enabled + visual state (alpha + desaturation)
        btn.SetIconEnabled = function(self, enabled)
            self:SetEnabled(enabled)
            self:SetAlpha(enabled and 1.0 or BNB.DimAlpha(0.4))
            pcall(function() tx:SetDesaturated(not enabled) end)
        end
        return btn, tx
    end

    -- Save
    local saveBtn = MakeIconBtn(bar, BNB.AbIcon("save"), L["BTN_SAVE_NOTE"])
    ed.saveBtn = saveBtn
    saveBtn:SetPoint("LEFT", bar, "LEFT", SlotX(0), 0)
    saveBtn:SetEnabled(false)
    saveBtn:SetAlpha(0.4)
    pcall(function() saveBtn._tx:SetDesaturated(true) end)
    saveBtn:SetScript("OnClick", function()
        BNB.SaveCurrentNote(ed)
        BNB.UpdateSaveButtonState(ed)
    end)

    -- Reference Box toggle
    do
        local refboxBtn, _ = MakeIconBtn(bar, BNB.AbIcon("refbox"), L["NE_TOGGLE_REFBOX_TIP"])
        refboxBtn:SetPoint("LEFT", bar, "LEFT", SlotX(1), 0)
        refboxBtn:SetScript("OnClick", function()
            if BNB.ToggleReferenceBox then BNB.ToggleReferenceBox() end
        end)
        Put(ed, "refBoxBtn", refboxBtn)
    end

    -- Tasks button: adds a task to the current note (same as + button in RefBox).
    -- With the Reference Box off it opens/closes the tasks-only window on a note
    -- that has tasks (BNB.OnTasksBarButton, ALL-102); hidden while Tasks is off.
    do
        local function TasksTip()
            local id = ed.noteID
            local rbOff = BigNoteBoxDB and BigNoteBoxDB.referenceBoxEnabled == false
            if rbOff and id and BNB.Task and BNB.Task.HasTasks(id) then
                return L["NE_TOGGLE_TASKS_TIP"]
            end
            return L["NE_ADD_TASK_TIP"]
        end
        local tasksBtn, _ = MakeIconBtn(bar, BNB.AbIcon("tasks"), TasksTip)
        tasksBtn:SetPoint("LEFT", bar, "LEFT", SlotX(2), 0)
        tasksBtn:SetScript("OnClick", function()
            if BNB.OnTasksBarButton then BNB.OnTasksBarButton(ed.noteID) end
        end)
        Put(ed, "tasksBtn", tasksBtn)
    end

    -- Situation: Note Settings on its Situation tab (ALL-538, Dukul 2026-10-21:
    -- the explorer view has no list to right-click); hidden while Situations
    -- is off
    do
        local function SitTip()
            local note = ed.noteID and BNB.GetNote(ed.noteID)
            local has = note and BNB.HasSituation and BNB.HasSituation(note, true)
            return L[has and "NL_CM_EDIT_SITUATION" or "NL_CM_CREATE_SITUATION"]
        end
        local sitBtn = MakeIconBtn(bar, BNB.AbIcon("situation"), SitTip)
        sitBtn:SetPoint("LEFT", bar, "LEFT", SlotX(3), 0)
        sitBtn:SetScript("OnClick", function()
            local id = ed.noteID
            if id and BNB.OpenNoteConfig then BNB.OpenNoteConfig(id, "situation") end
        end)
        Put(ed, "sitBtn", sitBtn)
    end

    -- Delete
    local delBtn = MakeIconBtn(bar, BNB.AbIcon("delete"), L["BTN_DELETE_NOTE"])
    delBtn:SetPoint("LEFT", bar, "LEFT", SlotX(4), 0)
    delBtn:SetScript("OnClick", function()
        -- To the trash while it is on, else gone; the confirm follows "Warn
        -- before delete" (UI/NoteList.lua)
        local id = ed.noteID; if not id then return end
        BNB.ConfirmDeleteNote(id, false)
    end)

    -- Duplicate
    local dupBtn = MakeIconBtn(bar, BNB.AbIcon("duplicate"), L["NE_DUPLICATE_NOTE_TIP"])
    dupBtn:SetPoint("LEFT", bar, "LEFT", SlotX(5), 0)
    dupBtn:SetScript("OnClick", function()
        local id = ed.noteID; if not id then return end
        local src = BNB.GetNote(id);   if not src then return end
        BNB.SaveCurrentNote(ed)
        -- Full copy (rich mode, tasks, attachments...): see BNB.CopyNote
        local newID = BNB.CopyNote(id, {
            title = src.title ~= "" and (src.title .. " (copy)") or "" })
        if not newID then return end
        if BNB.SelectNote      then BNB.SelectNote(newID) end
    end)

    -- Copy to clipboard — copies title + body silently via editbox trick
    local copyBtn = MakeIconBtn(bar, BNB.AbIcon("copy"), L["BTN_COPY_NOTE"])
    copyBtn:SetPoint("LEFT", bar, "LEFT", SlotX(6), 0)
    copyBtn:SetScript("OnClick", function()
        local id = ed.noteID; if not id then return end
        local note = BNB.GetNote(id);  if not note then return end
        BNB.SaveCurrentNote(ed)
        local content = (note.title ~= "" and (note.title .. "\n") or "")
                     .. (note.body or "")
        -- Always use the hint path — C_System.SetClipboard is restricted in
        -- modern WoW and cannot write to the OS clipboard from addon code.
        BNB:Print(L["BTN_COPY_NOTE_CLASSIC"])
        if BNB.ShowClipboardHint then BNB.ShowClipboardHint(content) end
    end)

    -- Lock / Unlock icon button — always visible in the toolbar.
    -- lock.tga   = note is locked (shows current state); click unlocks it.
    -- unlock.tga = note is unlocked; click locks it.
    local lockBtn, lockTx = MakeIconBtn(bar, BNB.AbIcon("unlock"), "")   -- tip set dynamically below
    lockBtn:SetPoint("LEFT", bar, "LEFT", SlotX(8) - 2, 0)
    lockBtn:Hide()
    lockBtn:SetScript("OnClick", function()
        local id = ed.noteID; if not id then return end
        local note = BNB.GetNote(id); if not note then return end
        if note.system then BNB:Print(L["SYS_NOTE_READONLY"]); return end   -- ALL-511
        local isLocked = NoteIsLocked(note)
        if isLocked then
            -- Unlock persistently (same as right-click "Unlock note")
            BNB.UpdateNote(id, { locked = false })
        else
            -- Lock persistently (same as right-click "Lock note")
            BNB.UpdateNote(id, { locked = true })
        end
        if BNB.Sticky and BNB.Sticky.RefreshLockIcons then BNB.Sticky.RefreshLockIcons(id) end
        BNB.LoadNoteInEditor(id, ed)
    end)
    -- OnEnter/OnLeave include the hover glow (HoverOn / HoverOff) and also show
    -- the dynamic tooltip. We re-set both scripts here so they
    -- replace the static-tip ones set inside MakeIconBtn.
    lockBtn:SetScript("OnEnter", function(self)
        HoverOn(self)
        local id   = ed.noteID
        local note = id and BNB.GetNote(id)
        local isLocked = note and NoteIsLocked(note)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        if note and note.system then   -- ALL-511
            GameTooltip:AddLine(L["SYS_NOTE_READONLY"], 1, 1, 1, true)
        else
            GameTooltip:AddLine(isLocked and L["NE_CLICK_UNLOCK_TIP"]
                                          or L["NE_CLICK_LOCK_TIP"], 1, 1, 1)
        end
        GameTooltip:Show()
    end)
    lockBtn:SetScript("OnLeave", function(self)
        HoverOff(self)
        GameTooltip:Hide()
    end)
    bar._lockBtn = lockBtn
    bar._lockTx  = lockTx

    -- Sticky Note pin button — offset 132, always visible
    local pinBtn = CreateFrame("Button", nil, bar)
    pinBtn:SetSize(24 + AB_GROW, 24 + AB_GROW)
    pinBtn:SetPoint("LEFT", bar, "LEFT", SlotX(7), 0)
    local pinTx = pinBtn:CreateTexture(nil, "ARTWORK")
    pinTx:SetAllPoints()
    pinTx:SetTexture("Interface\\AddOns\\BigNoteBox\\Assets\\" .. BNB.AbIcon("stickynote"))
    BNB.TintAbIcon(pinTx)
    AddHoverBg(pinBtn)
    pinBtn:SetScript("OnClick", function()
        local id = ed.noteID; if not id then return end
        if InCombatLockdown() then BNB:Print(L["STICKY_COMBAT"]); return end
        if BNB.Sticky then BNB.Sticky.Toggle(id) end
        C_Timer.After(0, function()
            if pinBtn:IsMouseOver() then
                GameTooltip:ClearLines()
                local open = BNB.Sticky and BNB.Sticky.IsOpen(id)
                GameTooltip:AddLine(open and L["STICKY_UNPIN_TIP"] or L["STICKY_PIN_TIP"], 1, 1, 1)
                GameTooltip:Show()
            end
        end)
    end)
    pinBtn:SetScript("OnEnter", function(self)
        HoverOn(self)
        local id   = ed.noteID
        local open = id and BNB.Sticky and BNB.Sticky.IsOpen(id)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine(open and L["STICKY_UNPIN_TIP"] or L["STICKY_PIN_TIP"], 1, 1, 1)
        GameTooltip:Show()
    end)
    pinBtn:SetScript("OnLeave", function(self)
        HoverOff(self)
        GameTooltip:Hide()
    end)
    -- Hidden while the Sticky Notes module is off (ALL-343); the buttons to
    -- its right close up (BNB.ApplySaveMode, ALL-458), as for Tasks
    Put(ed, "pinBtn", pinBtn)
    BNB.ApplyEditorStickyBtn()
    -- Send to Chat button (right side) — icon-only using send.tga
    local sendBtn, _ = MakeIconBtn(bar, BNB.AbIcon("send"), L["SEND_TITLE"], 28 + AB_GROW, 28 + AB_GROW)
    Put(ed, "sendBtn", sendBtn)   -- off for a system note (ALL-511)
    -- -26 keeps it clear of the main window's 16 px resize grip (BOTTOMRIGHT -2, 2)
    sendBtn:SetPoint("RIGHT", bar, "RIGHT", -26, 0)
    -- Override OnEnter to add the sub-line tooltip
    sendBtn:SetScript("OnEnter", function(self)
        HoverOn(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine(L["SEND_TITLE"], 1, 1, 1)
        GameTooltip:AddLine(L["NE_SEND_TIP_BODY"], 0.78, 0.78, 0.78)
        GameTooltip:Show()
    end)
    sendBtn:SetScript("OnLeave", function(self)
        HoverOff(self)
        GameTooltip:Hide()
    end)
    sendBtn:SetScript("OnClick", function()
        local id = ed.noteID; if not id then return end
        if BNB.OpenSendToChat then BNB.OpenSendToChat(id) end
    end)
    bar._saveBtn = saveBtn
    bar._delBtn  = delBtn

    -- Record the left-anchored buttons after Save for BNB.ApplySaveMode
    for _, c in ipairs({ bar:GetChildren() }) do
        local p, rel, _, x = c:GetPoint(1)
        if c ~= saveBtn and p == "LEFT" and rel == bar and x then c._baseX = x end
    end
    return bar
end

--------------------------------------------------------------------------------
-- INLINE TAG EDITOR
-- Displayed as a second strip just above the toolbar.
-- Shows existing tags as removable chips + an "Add tag..." input.
-- Height: 22px. Anchored above the toolbar divider.
-- MAX_TAGS = 24, MAX_TAG_LEN = 20
--------------------------------------------------------------------------------
local MAX_TAGS     = 24
local MAX_TAG_LEN  = 20

-- Per editor: ed.tagChips = the chip frames shown, ed.tagStrip = the strip,
-- ed.tagStripCollapsed = drawn on one row
local ASSETS_TAG      = "Interface\\AddOns\\BigNoteBox\\Assets\\"

local function RebuildTagChips(ed, strip, tags)
    for _, c in ipairs(ed.tagChips) do c:Hide(); c:SetParent(nil) end
    ed.tagChips = {}

    local stripW   = strip:GetWidth()
    if not stripW or stripW <= 0 then stripW = 400 end
    local CHIP_PAD = 3
    local ROW_PAD  = 3
    local x        = 4
    local row      = 1

    for _, tag in ipairs(tags or {}) do
        local chip = BNB.CreateBackdropFrame("Frame", nil, strip)
        -- 18: at 16 the border corners overlapped (Dukul, 2026-10-17)
        chip:SetHeight(18)
        -- Chip backdrop: the tag's colour (ALL-106), else skin lifted colour +
        -- border when in skin mode, dark otherwise
        local TC = BNB.TagColors
        local tinted = TC and TC.PaintChip(chip, tag)
        if not tinted then
            if BigNoteBoxDB and BigNoteBoxDB.skinMode and BNB.GetSkinPreset then
                local p = BNB.GetSkinPreset()
                local r, g, b = BNB.SkinButtonOf(p)
                local br, bg_, bb, ba = BNB.SkinBorderOf(p)
                BNB.SetBackdrop(chip, r, g, b, 0.92, br, bg_, bb, ba)
            else
                BNB.SetBackdrop(chip, 0.15, 0.15, 0.20, 1, 0.35, 0.35, 0.40, 1)
            end
        end

        local lblBtn = CreateFrame("Button", nil, chip)
        lblBtn:SetHeight(18)
        local lbl = lblBtn:CreateFontString(nil, "OVERLAY", "BNBFontNormalSmall")
        -- 7 px in from the edge (Dukul, 2026-10-17: "a little more space")
        lbl:SetPoint("LEFT",  lblBtn, "LEFT",  7, 0)
        lbl:SetPoint("RIGHT", lblBtn, "RIGHT", 0, 0)
        -- White text in skin mode and on a coloured chip, gold otherwise
        local function RestColour()
            if tinted or (BigNoteBoxDB and BigNoteBoxDB.skinMode) then
                BNB.SetTextWhite(lbl)
            else
                BNB.SetHeaderColor(lbl)
            end
        end
        RestColour()
        lbl:SetText(tag)
        lbl:SetWordWrap(false)
        local capturedTag = tag
        -- The x shows only while the pointer is on the chip (Dukul,
        -- 2026-10-17); its room stays, so nothing moves. A leave can come
        -- while IsMouseOver still says yes (the edge, the chip's own margin,
        -- which takes no mouse), so a watcher runs while the x shows and
        -- hides it once the pointer is off the chip ("The X in the chips stick")
        local closeChip
        local function Watch(self)
            if not self:IsMouseOver() then
                closeChip:SetAlpha(0)
                self:SetScript("OnUpdate", nil)
            end
        end
        local function XOn()
            closeChip:SetAlpha(1)
            chip:SetScript("OnUpdate", Watch)
        end
        lblBtn:SetScript("OnEnter", function(self)
            XOn()
            lbl:SetTextColor(1, 1, 0.4)
            GameTooltip:SetOwner(self, "ANCHOR_TOP")
            GameTooltip:AddLine(string.format(L["NE_FILTER_BY_TAG_FMT"], capturedTag), 1, 1, 1)
            GameTooltip:AddLine(L["NE_CLICK_CLEAR_FILTER_TIP"], 0.6, 0.6, 0.6)
            GameTooltip:AddLine(L["NE_TAG_RCLICK_TIP"], 0.6, 0.6, 0.6)
            GameTooltip:Show()
        end)
        lblBtn:SetScript("OnLeave", function()
            RestColour()
            GameTooltip:Hide()
        end)
        -- Right-click: this tag on this note, its colour, Edit tags (UI/NoteTags.lua)
        lblBtn:RegisterForClicks("LeftButtonUp", "RightButtonUp")
        lblBtn:SetScript("OnClick", function(self, button)
            if button == "RightButton" then
                GameTooltip:Hide()
                local id = ed.noteID
                if id and BNB.NoteTagMenu then
                    BNB.ContextMenu.Open(self, function(root)
                        BNB.NoteTagMenu(root, id, capturedTag, { filter = true, edit = true })
                    end)
                end
                return
            end
            if BNB.FilterByTag then BNB.FilterByTag(capturedTag) end
        end)

        closeChip = CreateFrame("Button", nil, chip)
        closeChip:SetSize(14, 14)
        closeChip:SetPoint("LEFT", lblBtn, "RIGHT", 2, 0)
        closeChip:SetAlpha(0)
        local closeLbl = closeChip:CreateFontString(nil, "OVERLAY", "BNBFontNormalSmall")
        closeLbl:SetAllPoints(); closeLbl:SetText("x"); closeLbl:SetTextColor(0.65, 0.65, 0.65)
        closeChip:SetScript("OnEnter", function() XOn(); closeLbl:SetTextColor(1, 0.3, 0.3) end)
        closeChip:SetScript("OnLeave", function() closeLbl:SetTextColor(0.65, 0.65, 0.65) end)
        closeChip:SetScript("OnClick", function()
            local id = ed.noteID; if not id then return end
            local note = BNB.GetNote(id);   if not note then return end
            local newTags = {}
            for _, t in ipairs(note.tags or {}) do
                if t ~= capturedTag then newTags[#newTags + 1] = t end
            end
            BNB.UpdateNote(id, { tags = newTags })
        end)

        -- GetStringWidth() can return 0 before layout — use string length as floor
        local strW = math.max(lbl:GetStringWidth(), #tag * 6)
        local chipW = strW + 14 + 21
        chip:SetWidth(chipW)
        lblBtn:SetWidth(strW + 7)
        lblBtn:SetPoint("LEFT", chip, "LEFT", 0, 0)

        -- On row 1, reserve 54px on the right for the collapse-toggle button and
        -- its hidden-count badge so chips can never overlap them.
        local rowLimit = (row == 1) and (stripW - 54) or (stripW - 4)
        if x + chipW > rowLimit and x > 4 then
            x   = 4
            row = row + 1
        end

        local rowY = (row - 1) * CHIP_ROW_H
        chip:SetPoint("LEFT",   strip, "LEFT",   x, 0)
        chip:SetPoint("BOTTOM", strip, "BOTTOM", 0, ROW_PAD + rowY)
        chip._row = row   -- store so ToggleTagStrip can hide/show by row
        chip:Show()
        ed.tagChips[#ed.tagChips + 1] = chip
        x = x + chipW + CHIP_PAD
    end

    local numRows = math.max(1, row)
    local newH    = numRows * CHIP_ROW_H
    strip:SetHeight(newH)
    strip._numRows   = numRows  -- total rows, used by ToggleTagStrip
    strip._inputRow  = nil      -- cleared; set below if input is placed

    if strip._addInput then
        if #(tags or {}) >= MAX_TAGS then
            strip._addInput:Hide()
        else
            local inputMinW = 60
            if x + inputMinW > stripW - 4 and x > 4 then
                row  = row + 1
                x    = 4
                newH = row * CHIP_ROW_H
                strip:SetHeight(newH)
            end
            strip._numRows  = math.max(1, row)
            strip._inputRow = row   -- remember which row the input is on
            local rowY = (row - 1) * CHIP_ROW_H
            strip._addInput:ClearAllPoints()
            strip._addInput:SetPoint("LEFT",   strip, "LEFT",   x,  0)
            strip._addInput:SetPoint("RIGHT",  strip, "RIGHT",  -4, 0)
            strip._addInput:SetPoint("BOTTOM", strip, "BOTTOM", 0,  ROW_PAD + rowY)
            strip._addInput:Show()
        end
    end

    -- Show the collapse toggle only when chips span more than one row.
    -- Hides itself when everything fits on one line; reappears when the window
    -- is resized narrow enough to wrap chips onto a second row.
    if strip._toggleBtn then
        if (strip._numRows or 1) > 1 then
            strip._toggleBtn:Show()
        else
            strip._toggleBtn:Hide()
            -- Also clear the badge and reset collapsed state so a single-row
            -- strip never gets stuck in a visually collapsed state.
            if strip._hiddenLbl then strip._hiddenLbl:Hide() end
            if ed.tagStripCollapsed then
                ed.tagStripCollapsed = false
                if strip._toggleTx then
                    strip._toggleTx:SetTexture(ASSETS_TAG .. "UI\\ui-tags-open")
                end
                -- Ensure all chips visible and strip at full height
                for _, chip in ipairs(ed.tagChips) do chip:Show() end
                strip:SetHeight((strip._numRows or 1) * CHIP_ROW_H)
            end
        end
    end
end

local function BuildTagStrip(ed, parent, toolbarFrame)
    local strip = CreateFrame("Frame", nil, parent)
    strip:SetHeight(TAG_STRIP_H)
    strip:SetPoint("BOTTOMLEFT",  Foot(ed, parent), "BOTTOMLEFT",  0, TOOLBAR_H)
    strip:SetPoint("BOTTOMRIGHT", Foot(ed, parent), "BOTTOMRIGHT", -1, TOOLBAR_H)

    -- Sep anchors to the strip's top so it moves up as the strip grows
    local sep = BNB.CreateNoteRule(parent)
    sep:SetPoint("BOTTOMLEFT",  strip, "TOPLEFT",  0, 0)
    sep:SetPoint("BOTTOMRIGHT", strip, "TOPRIGHT", 0, 0)

    -- OnSizeChanged fires for both width and height changes.
    -- When WIDTH changes (window resize), re-wrap chips so they don't overflow.
    -- When HEIGHT changes (rows added/removed), reanchor the body scroll.
    -- Debounce width-driven rebuilds so we don't rebuild every pixel of a drag.
    local _lastStripW = 0
    local _resizeTimer = nil
    strip:SetScript("OnSizeChanged", function(self, w, h)
        -- Always reanchor body scroll to match current strip height
        local bs = ed.bodyScroll
        if bs then
            bs:SetPoint("BOTTOMRIGHT", Foot(ed, parent), "BOTTOMRIGHT", -22,
                TOOLBAR_H + self:GetHeight() + PAD)
        end
        -- If width changed, debounce a chip rebuild
        if w and math.abs(w - _lastStripW) > 2 then
            _lastStripW = w
            if _resizeTimer then _resizeTimer:Cancel() end
            _resizeTimer = C_Timer.NewTimer(0.05, function()
                _resizeTimer = nil
                if BNB.RefreshTagStrip then BNB.RefreshTagStrip(ed) end
            end)
        end
    end)

    -- Add-tag EditBox
    local addEb = CreateFrame("EditBox", nil, strip)
    addEb:SetPoint("LEFT",  strip, "LEFT", 4, 0)
    addEb:SetPoint("RIGHT", strip, "RIGHT", -4, 0)
    addEb:SetPoint("BOTTOM", strip, "BOTTOM", 0, 3)
    addEb:SetHeight(16)
    addEb:SetFontObject("BNBFontNormalSmall")
    addEb:SetAutoFocus(false)
    addEb:SetMaxLetters(MAX_TAG_LEN)
    -- Brighter than the other hints: at 0.35 players missed the field (ALL-61)
    BNB.AddPlaceholder(addEb, L["TAG_ADD_HINT"], 0.55, 0.55, 0.55)

    addEb:SetScript("OnEnterPressed", function(self)
        local id = ed.noteID; if not id then return end
        local note = BNB.GetNote(id);   if not note then return end
        local text = self._showingPlaceholder and "" or (self:GetText():match("^%s*(.-)%s*$") or "")
        if text == "" then self:ClearFocus(); return end
        if #text > MAX_TAG_LEN then
            BNB:Print(L["TAG_TOO_LONG"]); return
        end
        text = BNB.NormalizeTag and BNB.NormalizeTag(text) or text
        local tags = note.tags or {}
        if #tags >= MAX_TAGS then BNB:Print(L["TAG_MAX"]); return end
        -- Deduplicate (case-insensitive — normalized form is canonical)
        for _, t in ipairs(tags) do
            if t:lower() == text:lower() then
                self:SetRealText(""); self:ClearFocus(); return
            end
        end
        tags[#tags + 1] = text
        BNB.UpdateNote(id, { tags = tags })
        -- Reset to placeholder without re-calling AddPlaceholder (which would
        -- overwrite the OnEditFocusLost hook set by AttachTagAutocomplete)
        self:SetRealText("")
        -- Re-open autocomplete showing updated tag list
        if BNB._tagAC then BNB._tagAC:ShowFor(self, "") end
    end)
    addEb:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    -- Attach tag autocomplete (suggests existing tags as the user types)
    if BNB.AttachTagAutocomplete then BNB.AttachTagAutocomplete(addEb) end
    strip._addInput = addEb

    -- ── Collapse toggle ───────────────────────────────────────────────────────
    -- TGA icon button on the right edge of the tag bar.
    -- tags-open.tga  = tags are visible  (click to collapse to one row)
    -- tags-close.tga = tags are collapsed (click to expand)
    -- A small "+N" badge to the left of the button shows how many chips are
    -- hidden when collapsed.
    local ASSETS = "Interface\\AddOns\\BigNoteBox\\Assets\\"
    local toggleBtn = CreateFrame("Button", nil, parent)
    toggleBtn:SetSize(18, 18)
    toggleBtn:SetPoint("BOTTOMRIGHT", Foot(ed, parent), "BOTTOMRIGHT", -24, TOOLBAR_H + 2)

    local toggleTx = toggleBtn:CreateTexture(nil, "ARTWORK")
    toggleTx:SetAllPoints()
    toggleTx:SetTexture(ASSETS .. "UI\\ui-tags-open")
    toggleBtn._tx = toggleTx

    local hiTx = toggleBtn:CreateTexture(nil, "HIGHLIGHT")
    hiTx:SetAllPoints()
    hiTx:SetColorTexture(1, 1, 1, 0.25)

    -- Hidden-count badge: "+N" label that appears to the left of the toggle button
    local hiddenLbl = parent:CreateFontString(nil, "OVERLAY", "BNBFontNormalSmall")
    hiddenLbl:SetPoint("RIGHT", toggleBtn, "LEFT", -2, 0)
    hiddenLbl:SetTextColor(0.60, 0.60, 0.65)
    hiddenLbl:Hide()
    strip._hiddenLbl = hiddenLbl

    toggleBtn:SetScript("OnEnter", function()
        GameTooltip:SetOwner(toggleBtn, "ANCHOR_TOP")
        GameTooltip:AddLine(ed.tagStripCollapsed and L["NE_EXPAND_TAGS_TIP"] or L["NE_COLLAPSE_TAGS_TIP"], 1, 1, 1)
        GameTooltip:Show()
    end)
    toggleBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)
    toggleBtn:SetScript("OnClick", function()
        if BNB.ToggleTagStrip then BNB.ToggleTagStrip(ed) end
    end)
    strip._toggleBtn = toggleBtn
    strip._toggleTx  = toggleTx

    Put(ed, "tagStrip", strip)

    -- Register chip rebuild as a skin backdrop callback so chips recolour
    -- immediately when the user changes preset or brightness in config.
    if BigNoteBoxDB and BigNoteBoxDB.skinMode and BNB.RegisterSkinBackdrop then
        BNB.RegisterSkinBackdrop(function()
            if BNB.RefreshTagStrip then BNB.RefreshTagStrip(ed) end
        end)
    end

    return strip, sep
end

-- Public: toggle tag strip between full height and one-row-collapsed height.
-- Collapsed = first row only remains visible; chips on rows 2+ are hidden.
-- The toggle TGA swaps between open/close icons.
local function ApplyTagStripCollapse(ed, strip, collapsed)
    if not strip then return end
    if collapsed then
        -- Hide all chips on row 2+ and count them
        local hiddenCount = 0
        for _, chip in ipairs(ed.tagChips) do
            if chip._row and chip._row > 1 then
                chip:Hide()
                hiddenCount = hiddenCount + 1
            else
                chip:Show()
            end
        end
        -- Hide add-input if it landed on row 2+
        if strip._addInput then
            if (strip._inputRow or 1) > 1 then
                strip._addInput:Hide()
            end
        end
        strip:SetHeight(CHIP_ROW_H)
        -- Show badge if any chips are hidden
        if strip._hiddenLbl then
            if hiddenCount > 0 then
                strip._hiddenLbl:SetText("+" .. hiddenCount)
                strip._hiddenLbl:Show()
            else
                strip._hiddenLbl:Hide()
            end
        end
    else
        -- Show everything
        for _, chip in ipairs(ed.tagChips) do chip:Show() end
        if strip._addInput and (strip._numRows or 1) < (MAX_TAGS) then
            strip._addInput:Show()
        end
        strip:SetHeight((strip._numRows or 1) * CHIP_ROW_H)
        -- Hide badge when expanded
        if strip._hiddenLbl then strip._hiddenLbl:Hide() end
    end
end

function BNB.ToggleTagStrip(ed)
    ed = Ed(ed)
    local strip = ed and ed.tagStrip
    if not strip then return end
    ed.tagStripCollapsed = not ed.tagStripCollapsed
    local sep = ed.tagStripSep

    ApplyTagStripCollapse(ed, strip, ed.tagStripCollapsed)

    if sep then sep:Show() end
    local bs = ed.bodyScroll
    if bs then
        bs:SetPoint("BOTTOMRIGHT", ed.pane, "BOTTOMRIGHT", -22,
            TOOLBAR_H + strip:GetHeight() + PAD)
    end
    if strip._toggleTx then
        strip._toggleTx:SetTexture(ASSETS_TAG ..
            (ed.tagStripCollapsed and "UI\\ui-tags-close" or "UI\\ui-tags-open"))
    end
end

-- The open note's chips follow its tag changes, wherever they come from (the
-- strip itself, the Tag Manager, a history restore; ARCH-02). Once per frame.
-- Whether a NoteChanged fields table sets or clears field key
local function Touched(fields, key)
    if fields[key] ~= nil then return true end
    for _, k in ipairs(fields._clear or {}) do
        if k == key then return true end
    end
    return false
end
-- ed's chips redrawn on the next frame (one debounce key and function per editor)
local function RefreshTagsLater(ed)
    if not ed._refreshTags then
        ed._refreshTags = function() BNB.RefreshTagStrip(ed) end
    end
    BNB.Debounce(Editor.Key(ed, "editorTagStrip"), 0, ed._refreshTags)
end

BNB.RegisterMessage("NoteEditor", "NoteChanged", function(_, id, fields)
    if not fields or not Touched(fields, "tags") then return end
    EachEditor(function(ed) if ed.noteID == id then RefreshTagsLater(ed) end end)
end)
-- A tag's colour changed (ALL-106, Core/TagColors.lua): the chips repaint
BNB.RegisterMessage("NoteEditor", "TagColorChanged", function()
    EachEditor(RefreshTagsLater)
end)

-- The open note's title colour changed (Note Settings, New note): the editor
-- title follows it (ALL-260)
BNB.RegisterMessage("NoteEditorTitleColor", "NoteChanged", function(_, id, fields)
    if not fields or not Touched(fields, "titleColor") then return end
    local note = BNB.GetNote(id)
    EachEditor(function(ed)
        if ed.noteID == id and ed.title then ed.title:SetRealColor(note and note.titleColor) end
    end)
end)

-- The tl;dr line above the title (ALL-372): shown while the tl;dr module
-- and its "Above the note title" box are on: the note's tl;dr with the edit
-- icon, or a faint "Add a tl;dr" with the add icon (no icon, no click on a
-- locked note). The title box grows by the line, the title moves down
function BNB._FitEditorTldr(ed)
    ed = Ed(ed)
    local line, bg = ed and ed.tldr, ed and ed.titleBg
    if not (line and bg) then return end
    local fs = line._fs
    local iconW = line._icon:IsShown() and 16 or 0
    local room = math.max(20, (bg:GetWidth() or 0) - 16 - iconW - ed.titleLeft)
    local w = math.min(fs:GetUnboundedStringWidth() + 2, room)
    fs:SetWidth(w)
    line:SetWidth(math.max(1, w + iconW))
end

function BNB.RefreshEditorTldr(ed)
    ed = Ed(ed)
    local line, bg = ed and ed.tldr, ed and ed.titleBg
    if not line or not bg then return end
    local note = ed.noteID and BNB.GetNote(ed.noteID)
    local on = note and BNB.TldrShows("tldrUnderTitle")
    if on then
        local t = BNB.NoteTldr(note)
        local canEdit = not ed.locked
        line._has = t ~= nil
        if t then
            line._fs:SetText(string.format(L["NE_TLDR_FMT"], t))
            line._fs:SetAlpha(1)
            line._icon:SetTexture(line._assets .. "ui-tldr-edit")
        else
            line._fs:SetText("")
            if canEdit then line._fs:SetText(L["NE_TLDR_ADD"]) end
            line._fs:SetAlpha(0.6)
            line._icon:SetTexture(line._assets .. "ui-tldr-add")
        end
        line._icon:SetShown(canEdit)
        line._icon:SetAlpha(0.8)
        line:EnableMouse(canEdit)
        -- Hidden under the open edit box (a save while editing refreshes too)
        line:SetShown(not line._editing)
        BNB._FitEditorTldr(ed)
    else
        line:Hide()
        if ed.cancelTldr then ed.cancelTldr() end
    end
    ed.titleTop = on and -TLDR_LINE_H or 0
    bg:SetHeight(on and TITLE_H + TLDR_LINE_H or TITLE_H)
    -- The note icon is sized by the block's height, so it follows the tl;dr
    -- line; it places the title (PlaceTitle) itself
    BNB._SyncEditorNoteIcon(ed)
end

-- The note icon left of the tl;dr and title (explorer view, a note open):
-- a square the height of the title block less EDITOR_ICON_PAD above and
-- below; the title, tl;dr line and edit frame move right by it. Run on every
-- tl;dr refresh (note load, lock), from ApplySplit (view switches) and when
-- the open note changes
local EDITOR_ICON_PAD = 4
function BNB._SyncEditorNoteIcon(ed)
    ed = Ed(ed)
    local host, bg = ed and ed.noteIcon, ed and ed.titleBg
    if not (host and bg) then return end
    local note = ed.noteID and BNB.GetNote(ed.noteID)
    -- The main window shows it in the explorer view only
    local on = note and BNB.Explorer and BNB.Explorer.Mode() == "note"
    if on then
        local size = math.max(16, bg:GetHeight() - EDITOR_ICON_PAD * 2)
        host:ClearAllPoints()
        host:SetPoint("TOPLEFT", bg, "TOPLEFT", EDITOR_ICON_PAD + 2, -EDITOR_ICON_PAD)
        host:SetSize(size, size)
        host:EnableMouse(not note.system)   -- system notes have no Note Settings
        host:Show()
        BNB.PaintNoteIcon(host, host._icon, note, size)
        ed.titleLeft = size + EDITOR_ICON_PAD + 6
    else
        host:Hide()
        ed.titleLeft = 0
    end
    PlaceTitle(ed)
    BNB._FitEditorTldr(ed)
end

-- The open note's icon, frame or border changed: repaint it
BNB.RegisterMessage("NoteEditorIcon", "NoteChanged", function(_, id)
    EachEditor(function(ed)
        if id == ed.noteID and ed.noteIcon and ed.noteIcon:IsShown() then
            BNB._SyncEditorNoteIcon(ed)
        end
    end)
end)

BNB.RegisterMessage("NoteEditorTldr", "NoteChanged", function(_, id, fields)
    if not fields or not Touched(fields, "tldr") then return end
    EachEditor(function(ed) if ed.noteID == id then BNB.RefreshEditorTldr(ed) end end)
end)
BNB.RegisterMessage("NoteEditorTldrSettings", "TldrSettings", function() EachEditor(BNB.RefreshEditorTldr) end)
-- A token in the tl;dr ({{gold}}, {{item:id}} loading) changed (ALL-481)
BNB.RegisterMessage("NoteEditorTldrTokens", "TokensChanged", function() EachEditor(BNB.RefreshEditorTldr) end)
-- The line's width follows the font (BNBFontNormalSmall follows the UI font)
BNB.RegisterMessage("NoteEditorTldrFont", "UIFontChanged", function()
    C_Timer.After(0, function() EachEditor(BNB._FitEditorTldr) end)
end)

-- Public: rebuild chips for the editor's note (ed nil = the active editor)
function BNB.RefreshTagStrip(ed)
    ed = Ed(ed)
    local strip = ed and ed.tagStrip
    if not strip then return end
    local id   = ed.noteID
    local note = id and BNB.GetNote(id)
    RebuildTagChips(ed, strip, note and note.tags or {})
    -- Reapply collapsed state so chips on rows 2+ stay hidden if toggled
    if ed.tagStripCollapsed then
        ApplyTagStripCollapse(ed, strip, true)
        local bs = ed.bodyScroll
        if bs then
            bs:SetPoint("BOTTOMRIGHT", ed.pane, "BOTTOMRIGHT", -22,
                TOOLBAR_H + CHIP_ROW_H + PAD)
        end
    else
        local bs = ed.bodyScroll
        if bs then
            bs:SetPoint("BOTTOMRIGHT", ed.pane, "BOTTOMRIGHT", -22,
                TOOLBAR_H + strip:GetHeight() + PAD)
        end
    end
end

--------------------------------------------------------------------------------
-- SET EDITOR LOCKED STATE
-- locked = true  → editboxes disabled, Edit button shown, Save hidden
-- locked = false → editboxes enabled,  Edit button hidden, Save shown
--------------------------------------------------------------------------------
-- Hover cursor kind for the editor's text frames (BNB.SetHoverCursor): the
-- lock while the open note is locked (ALL-95, ALL-239)
-- Each editor's frames get their own (ed.lockKind)
local function LockKindOf(ed)
    if not ed.lockKind then
        ed.lockKind = function() if ed.locked then return "lock" end end
    end
    return ed.lockKind
end

-- A system note (ALL-511) is read only: the buttons that would change it,
-- stick it, give it attachments or tasks, share or send it are off. Duplicate
-- and Copy stay (a copy is a normal note). The formatting toolbar's right
-- side is set again on every load (LoadNoteInEditor, before this runs); the
-- action bar buttons are put back here.
local function ApplySystemNote(ed)
    local id   = ed.noteID
    local note = id and BNB.GetNote(id)
    local sys  = note ~= nil and note.system ~= nil
    for _, b in ipairs({ ed.pinBtn, ed.refBoxBtn, ed.tasksBtn, ed.sendBtn,
                         ed.sitBtn }) do
        if sys then
            b:SetEnabled(false); b:SetAlpha(0.35); b._sysOff = true
        elseif b._sysOff then
            b:SetEnabled(true); b:SetAlpha(1); b._sysOff = nil
        end
    end
    if sys then
        for _, b in ipairs({ ed.wyShareBtn, ed.wyCopyMoveBtn, ed.wyAlarmBtn,
                             ed.wyHistoryBtn, ed.wyRestoreBtn, ed.wyNoteSetBtn }) do
            b:SetIconEnabled(false)
        end
    end
    -- Share, Copy/Move, Alarm, History and Restore are set again by their own
    -- refreshes on every note load; Note settings has none, so it is turned
    -- back on here (ALL-549: it stayed grey after a system note until /reload).
    local ns = ed.wyNoteSetBtn
    if ns then
        if sys then ns._sysOff = true
        elseif ns._sysOff then ns:SetIconEnabled(true); ns._sysOff = nil end
    end
end

local function SetEditorLocked(ed, locked)
    Put(ed, "locked", locked)

    if ed.title then
        ed.title:SetEnabled(not locked)
    end
    if ed.body then
        ed.body:SetEnabled(not locked)
        local a = locked and 0.55 or 1
        pcall(function() ed.body:SetAlpha(a) end)
    end

    local toolbar = ed.toolbar
    if toolbar then
        -- Lock button: always visible.
        -- lock.tga   = note is locked (current state)
        -- unlock.tga = note is unlocked (current state)
        local id2      = ed.noteID
        local note2    = id2 and BNB.GetNote(id2)
        local noteLocked = note2 and NoteIsLocked(note2)
        if toolbar._lockBtn then
            toolbar._lockBtn:SetShown(true)
            if toolbar._lockTx then
                local ASSETS = "Interface\\AddOns\\BigNoteBox\\Assets\\"
                toolbar._lockTx:SetTexture(ASSETS .. (noteLocked and BNB.AbIcon("lock") or BNB.AbIcon("unlock")))
            end
        end
        -- Pin button: always visible (lock state does not hide it)
        -- (no change needed — pinBtn has no SetShown call here)

        -- Only save and delete are greyed when locked
        local saveBtn = ed.saveBtn
        if toolbar._saveBtn then
            saveBtn._showsDirty = (not locked and ed.dirty == true)
            saveBtn:SetEnabled(not locked and ed.dirty == true)
            saveBtn:SetAlpha((not locked and ed.dirty == true) and 1.0 or BNB.DimAlpha(0.4))
            pcall(function() saveBtn._tx:SetDesaturated(locked or not ed.dirty) end)
        end
        if toolbar._delBtn then toolbar._delBtn:SetIconEnabled(not locked) end
        -- dup, copy, pin, send -- always active regardless of lock state
    end
    -- Undo/redo buttons must also dim when the note is locked
    if BNB._refreshUndoButtons then BNB._refreshUndoButtons() end
    RefreshFocusButton()
    RefreshMarkupWarn(ed)   -- a locked note is never repaired (ALL-277)
    -- tl;dr line: no add / edit icon on a locked note, an open edit box closes
    if locked and ed.cancelTldr then ed.cancelTldr() end
    BNB.RefreshEditorTldr(ed)
    ApplySystemNote(ed)
end

--------------------------------------------------------------------------------
-- LOAD NOTE IN EDITOR
-- ed = the editor to load it into (nil = the active one). It does not make
-- id the editor's note: the caller does that (SelectNote, Editor.SetCurrent)
--------------------------------------------------------------------------------
-- No note: the empty page, every note part hidden
local function ShowEmptyEditor(ed)
    if ed.emptyState     then ed.emptyState:Show()     end
    if ed.titleBg        then ed.titleBg:Hide()        end
    if ed.titleUnderline then ed.titleUnderline:Hide() end
    if ed.timestamp      then ed.timestamp:Hide()      end
    if ed.statusBar      then ed.statusBar:Hide()      end

    if ed.statsStrip   then ed.statsStrip:Hide()   end
    if ed.markupWarn   then ed.markupWarn:Hide()   end
    if ed.bodyScroll   then ed.bodyScroll:Hide()   end
    if ed.renderScroll then ed.renderScroll:Hide() end
    if ed.renderFrame  then ed.renderFrame:Hide()  end
    if ed.markupBar    then ed.markupBar:Hide()    end
    if ed.richTabs     then ed.richTabs:Hide()     end
    Put(ed, "inViewMode", false)
    ed.viewModeGen = ed.viewModeGen + 1
    if ed.tagStrip    then ed.tagStrip:Hide()    end
    if ed.tagStripSep then ed.tagStripSep:Hide() end
    if ed.tagStrip and ed.tagStrip._toggleBtn then
        ed.tagStrip._toggleBtn:Hide()
        if ed.tagStrip._hiddenLbl then
            ed.tagStrip._hiddenLbl:Hide()
        end
    end
    if ed.toolbar    then ed.toolbar:Hide()    end
    if ed.wysiwygBar then ed.wysiwygBar:Hide() end
    BNB.Editor.SetCurrent(nil, ed)
    BNB.Editor.SetDirty(false, ed)
    BNB.UpdateSaveButtonState(ed)
    if BNB.RichPreview then BNB.RichPreview.OnNoteCleared() end
end

function BNB.LoadNoteInEditor(id, ed)
    ed = Ed(ed)
    if not ed then return end
    local note       = id and BNB.GetNote(id)
    RefreshRichBadge(ed, note)
    local titleEb    = ed.title
    local bodyEb     = ed.body
    local toolbar    = ed.toolbar
    local tsStrip    = ed.timestamp

    if not note then ShowEmptyEditor(ed); return end

    if ed.emptyState     then ed.emptyState:Hide()     end
    if ed.titleBg        then ed.titleBg:Show()        end
    if ed.titleUnderline then ed.titleUnderline:Show() end
    if ed.bodyScroll  then ed.bodyScroll:Show()  end
    -- Respect collapsed state; always show the toggle button
    if ed.tagStrip then
        if ed.tagStripCollapsed then
            ed.tagStrip:Hide()
            if ed.tagStripSep then ed.tagStripSep:Hide() end
        else
            ed.tagStrip:Show()
            if ed.tagStripSep then ed.tagStripSep:Show() end
        end
        if ed.tagStrip._toggleBtn then
            ed.tagStrip._toggleBtn:Show()
        end
    end
    if toolbar    then toolbar:Show()    end

    -- Show/hide wysiwyg bar per persisted setting
    local wyBar = ed.wysiwygBar
    if wyBar then
        local db2 = BigNoteBoxDB
        if db2 and db2.wysiwygBarVisible ~= false then
            wyBar:Show()
        else
            wyBar:Hide()
        end
    end

    BNB.Editor.SetDirty(false, ed)

    -- Cancel any pending snapshot timers for the previous note before resetting.
    local prevID = ed.noteID  -- still the old ID at this point in LoadNoteInEditor
    local _undoTimers, _undoForced = ed.undoTimers, ed.undoForced
    if prevID then
        if _undoTimers[prevID] then _undoTimers[prevID]:Cancel(); _undoTimers[prevID] = nil end
        if _undoForced[prevID] then _undoForced[prevID]:Cancel(); _undoForced[prevID] = nil end
    end

    -- The newly loaded note's undo/redo: its session history is kept
    -- (ALL-451); the body seeds a note with none, or becomes one step when
    -- it was changed outside the editor.
    BNB.UndoReset(id, note.body or "")
    if BNB._refreshUndoButtons    then BNB._refreshUndoButtons()    end
    if BNB._refreshWysiwygFont    then BNB._refreshWysiwygFont()    end
    if BNB.SyncHistoryNoteBtnState then BNB.SyncHistoryNoteBtnState() end
    if ed.wyRestoreBtn  then ed.wyRestoreBtn:SetIconEnabled(true)  end
    if ed.wyCopyMoveBtn then ed.wyCopyMoveBtn:SetIconEnabled(true) end

    -- Timestamps + creation coordinates
    if tsStrip then
        local db  = BigNoteBoxDB
        local fmt = db and db.dateFormat or BNB.DEFAULTS.dateFormat
        local isRelative = (fmt == "relative")

        local createdStr, updatedStr
        if isRelative then
            createdStr = note.created and (string.format(L["NE_CREATED_FMT"], FmtTime(note.created))) or ""
            updatedStr = note.updated and (string.format(L["NE_TS_SEP_EDITED_FMT"], FmtTime(note.updated))) or ""
        else
            createdStr = note.created and (string.format(L["NE_TS_CREATED_SHORT_FMT"], FmtTime(note.created))) or ""
            updatedStr = note.updated and (string.format(L["NE_TS_SEP_EDITED_SHORT_FMT"], FmtTime(note.updated))) or ""
        end

        local coords
        if note.coordX and note.coordY then
            coords = string.format(L["NE_TS_SEP_COORDS_FMT"], note.coordX, note.coordY)
        else
            coords = L["NE_TS_SEP_UNKNOWN"]
        end
        -- The shorter forms for a narrow window (FitStatsRow, ALL-487)
        local short = (note.created and string.format(L["NE_TS_CREATED_SHORT_FMT"], FmtTime(note.created)) or "")
            .. (note.updated and string.format(L["NE_TS_SEP_EDITED_SHORT_FMT"], FmtTime(note.updated)) or "")
        tsStrip._parts = { full = createdStr .. updatedStr .. coords, noCoords = createdStr .. updatedStr,
                           short = short }
        tsStrip:SetText(createdStr .. updatedStr .. coords)
        tsStrip:Show()
        if ed.statusBar then ed.statusBar:Show() end
        FitStatsRow(ed)
    end
    -- Enable map button only when the note has coord data
    if ed.wyMapBtn then
        ed.wyMapBtn:SetIconEnabled(note.coordX ~= nil and note.coordMapID ~= nil)
    end
    if ed.statsStrip then ed.statsStrip:Show() end

    -- The note's font, size, outline and alignment (BNB.ApplyEditorFonts:
    -- through a font family, so Korean / Chinese draw and changes show, ALL-619)
    BNB.ApplyEditorFonts(ed)

    if titleEb then
        titleEb:SetRealColor(note.titleColor)   -- the note's title colour (ALL-260)
        titleEb:SetRealText(note.title or "")
    end
    BNB.RefreshEditorTldr(ed)
    if bodyEb  then
        bodyEb:SetRealText(note.body or "")
        if ed.bodyScroll then
            ed.bodyScroll:SetVerticalScroll(0)
            if ed.bodyScroll.UpdateScrollbar then
                ed.bodyScroll:UpdateScrollbar()
            end
        end
        UpdateStatsStrip(ed, bodyEb:GetRealText())
    end

    if toolbar then BNB.RefreshTagStrip(ed) end

    BNB.Editor.SetDirty(false, ed)
    BNB.UpdateSaveButtonState(ed)

    -- Apply lock state
    SetEditorLocked(ed, NoteIsLocked(note))
    -- Sync note list lock icon and RefBox desaturation whenever editor state changes
    if BNB.RefreshNoteList     then BNB.RefreshNoteList()     end
    if BNB.RefreshReferenceBox then BNB.RefreshReferenceBox() end

    -- Rich note: default to View mode unless config says otherwise.
    -- New notes (just created this session) always open in Editor so the user
    -- can start typing immediately.
    local isRich = BNB.AdvancedMode and BNB.AdvancedMode.IsRich(note)
    if isRich then
        local openInEditor = BNB._justCreatedNoteID == id
            or (BigNoteBoxDB and BigNoteBoxDB.richOpenInEditor)
        BNB._justCreatedNoteID = nil

        if openInEditor then
            if ed.markupBar then ed.markupBar:Show() end
            if ed.renderScroll then ed.renderScroll:Hide() end
            if ed.renderFrame  then ed.renderFrame:Hide()  end
            if ed.bodyScroll   then ed.bodyScroll:Show()   end
            Put(ed, "inViewMode", false)
            BNB.AM_RefreshTabs(ed)
            BNB.UpdateBodyTopAnchor(ed)
        else
            if ed.markupBar then ed.markupBar:Hide() end
            BNB.AM_RefreshTabs(ed)
            BNB.UpdateBodyTopAnchor(ed)
            BNB.AM_EnterViewMode(id, ed)
        end
    else
        if ed.markupBar    then ed.markupBar:Hide()    end
        if ed.renderScroll then ed.renderScroll:Hide() end
        if ed.renderFrame  then ed.renderFrame:Hide()  end
        if ed.bodyScroll   then ed.bodyScroll:Show()   end
        BNB.AM_RefreshTabs(ed)
        BNB.UpdateBodyTopAnchor(ed)
    end

    -- Notify live preview of note selection (rich or not)
    if BNB.RichPreview then
        BNB.RichPreview.OnNoteSelected(note)
    end
end

--------------------------------------------------------------------------------
-- PUBLIC: refresh lock state for current note (called when global lock changes)
--------------------------------------------------------------------------------
-- Every editor (the global lock is shared); ed = only that one
function BNB.RefreshEditorLock(ed)
    local any
    for _, e in ipairs(IsEd(ed) and { ed } or Editor.All()) do
        local note = e.noteID and BNB.GetNote(e.noteID)
        if note then SetEditorLocked(e, NoteIsLocked(note)); any = true end
    end
    if not any then return end
    if BNB.RefreshNoteList     then BNB.RefreshNoteList()     end
    if BNB.RefreshReferenceBox then BNB.RefreshReferenceBox() end
end

--------------------------------------------------------------------------------
-- MARKUP BAR (rich notes only)
-- Sits between WYSIWYG bar and body. Shown only when a rich note is loaded.
-- Buttons insert rich-note markup tag pairs at the cursor position.
--------------------------------------------------------------------------------
local function InsertTagPair(ed, open, close)
    local eb = ed.body
    if not eb then return end
    eb:SetFocus()

    local fullText = eb:GetText() or ""

    -- Detect selection: Insert("") collapses it and deletes selected text.
    -- Compare text before/after to find what was selected.
    local before = fullText
    eb:Insert("")
    local after  = eb:GetText() or ""
    local curStart = eb:GetCursorPosition() or 0

    if #after < #before then
        -- Text was selected: selected = before[curStart+1 .. curStart+(#before-#after)]
        local selected = before:sub(curStart + 1, curStart + (#before - #after))
        eb:Insert(open .. selected .. close)
        -- Place cursor after the close tag
        eb:SetCursorPosition(curStart + #open + #selected + #close)
    else
        -- No selection: insert pair and place cursor between tags
        eb:Insert(open .. close)
        eb:SetCursorPosition(curStart + #open)
    end

    BNB.MarkDirty(ed)
end

local function InsertTagInto(ed, tag)
    local eb = ed.body
    if not eb then return end
    eb:SetFocus()

    -- If text is selected, replace it; otherwise insert at cursor
    eb:Insert("")
    local cursor = eb:GetCursorPosition() or 0

    eb:Insert(tag)
    eb:SetCursorPosition(cursor + #tag)
    BNB.MarkDirty(ed)
end

local function BuildMarkupBar(ed, parent, wysiwygBar)
    -- The insert functions handed to the dialogs take only the tag
    local function InsertTag(tag) InsertTagInto(ed, tag) end
    local function Pair(open, close) return function() InsertTagPair(ed, open, close) end end
    local bar = CreateFrame("Frame", nil, parent)
    bar:SetPoint("TOPLEFT",  wysiwygBar, "BOTTOMLEFT",  0, 0)
    bar:SetPoint("TOPRIGHT", wysiwygBar, "BOTTOMRIGHT", 0, 0)
    bar:SetHeight(MARKUP_H)

    -- Top separator: drawn only while the WYSIWYG bar is hidden, whose bottom
    -- line sits right above it (together they drew one 2px line);
    -- BNB.UpdateBodyTopAnchor shows / hides it
    local sep = BNB.CreateNoteRule(bar)
    sep:SetPoint("TOPLEFT",  bar, "TOPLEFT",  0, 0)
    sep:SetPoint("TOPRIGHT", bar, "TOPRIGHT", 0, 0)
    bar._sepT = sep

    -- Bottom separator (between markup bar and note body)
    local sepB = BNB.CreateNoteRule(bar)
    sepB:SetPoint("BOTTOMLEFT",  bar, "BOTTOMLEFT",  0, 0)
    sepB:SetPoint("BOTTOMRIGHT", bar, "BOTTOMRIGHT", 0, 0)

    -- Button helper
    local MkBtn, Divider = BNB.MakeToolbarFactory(bar, PAD)

    -- Icons: Dukul's tb-rich-* art (ALL-487): the pilcrow = {p}, "pl" = {p:l}
    MkBtn("h1", L["NE_MU_H1_TIP"], Pair("{h1}", "{/h1}"))
    MkBtn("h2", L["NE_MU_H2_TIP"], Pair("{h2}", "{/h2}"))
    MkBtn("h3", L["NE_MU_H3_TIP"], Pair("{h3}", "{/h3}"))
    Divider()
    -- Underline / strikethrough between the headers and the paragraphs
    -- (Dukul, 2026-10-25; rich notes only, lines by UI/TextLines.lua)
    MkBtn("tb-underline", L["NE_MU_U_TIP"], Pair("{u}", "{/u}"))
    MkBtn("tb-strike", L["NE_MU_S_TIP"], Pair("{s}", "{/s}"))
    Divider()
    MkBtn("p",  L["NE_MU_P_TIP"],  Pair("{p}", "{/p}"))
    MkBtn("pl", L["NE_MU_PL_TIP"], Pair("{p:l}", "{/p}"))
    MkBtn("pc", L["NE_MU_PC_TIP"], Pair("{p:c}", "{/p}"))
    MkBtn("pr", L["NE_MU_PR_TIP"], Pair("{p:r}", "{/p}"))
    MkBtn("br", L["NE_MU_BR_TIP"],
        function() InsertTag("{br}") end)
    Divider()
    -- Color picker state for Col button (shared across clicks)
    local _colPickerActive = false
    local _colPickerCancelled = false
    local _colPickerR, _colPickerG, _colPickerB = 1, 1, 1
    local _colPickerHooked = false

    MkBtn("color", L["NE_MU_COL_TIP"],
        function()
            local eb = ed.body
            if not eb then return end
            _colPickerActive = true
            _colPickerCancelled = false
            _colPickerR, _colPickerG, _colPickerB = 1, 1, 1
            if ColorPickerFrame.SetupColorPickerAndShow then
                ColorPickerFrame:SetupColorPickerAndShow({
                    swatchFunc = function()
                        _colPickerR, _colPickerG, _colPickerB = ColorPickerFrame:GetColorRGB()
                    end,
                    cancelFunc = function() _colPickerCancelled = true end,
                    hasOpacity = false, r = 1, g = 1, b = 1,
                })
                if not _colPickerHooked then
                    _colPickerHooked = true
                    ColorPickerFrame:HookScript("OnHide", function()
                        if not _colPickerActive then return end
                        _colPickerActive = false
                        if _colPickerCancelled then return end
                        local hex = string.format("%02x%02x%02x",
                            math.floor(_colPickerR * 255 + 0.5),
                            math.floor(_colPickerG * 255 + 0.5),
                            math.floor(_colPickerB * 255 + 0.5))
                        InsertTagPair(ed, "{col:" .. hex .. "}", "{/col}")
                    end)
                end
            end
        end)
    MkBtn("link", L["NE_INSERT_LINK_TIP"],
        function() BNB.OpenLnkDialog(InsertTag, BNB.PeekSelection(ed.body, true)) end)
    MkBtn("ico", L["NE_INSERT_ICON_TIP"],
        function() BNB.OpenIcoDialog(InsertTag) end)
    MkBtn("img", L["NE_INSERT_IMAGE_TIP"],
        function() BNB.OpenImgDialog(InsertTag) end)
    -- Dividers (Dukul, 2026-10-27): a menu of the Assets\Dividers pictures
    MkBtn("tb-rich-divider", L["NE_INSERT_DIVIDER_TIP"], function(self)
        BNB.ToggleDividerMenu(self, function() return ed.body end, InsertTag)
    end)

    -- Live Preview toggle: the preview-on / -off icon at the right end, does
    -- not advance btnX (ALL-487; a text button until 2026-10-17)
    local previewBtn = BNB.CreatePreviewButton(bar, Editor.Key(ed, "markupPreviewMain"), PAD)
    previewBtn:SetScript("OnClick", function()
        if BNB.RichPreview then BNB.RichPreview.Toggle() end
    end)
    Put(ed, "markupPreviewBtn", previewBtn)

    bar:Hide()
    return bar
end

--------------------------------------------------------------------------------
-- RICH NOTE: Editor/View tab strip
-- Children of mainFrame, anchored below the editorPane right half.
-- Only visible when a rich note is loaded.
--------------------------------------------------------------------------------
local TAB_H        = 32   -- height of the Editor/View icon button strip
-- Per editor: ed.richTabs = its strip, hung under its window (ed.host)

-- Text tabs (both clients) cut from the game's own UIFrameTabsPaperdollInfo sheet
-- (64x512, file id 4200159; not shipped with the addon). Blue (Source) is the black tab with the blue
-- overlay on top; yellow (View) is the gold tab. The inactive tab is dimmed with
-- vertex colour, never alpha (Dukul, 2026-09-27). Pieces are {x0, x1, y0, y1} px.
local FTAB_TEX   = "Interface\\PaperDollInfoFrame\\UIFrameTabsPaperdollInfo"
local FTAB_H     = 32     -- drawn height, incl. ~5 px of shadow under the border
local FTAB_CAP   = 16     -- width of the left and right end pieces
local FTAB_MIN_W = 96
local FTAB_X, FTAB_Y, FTAB_GAP = 6, 2, 2   -- first tab's offset in the strip, gap between tabs
local FTAB_DIM   = 0.45   -- vertex colour of the inactive tab and its text
local FTAB_PIECES = {
    -- gold tab with its top 7 rows cropped, so it matches the black tab's height
    yellow = { l = { 0, 16, 139, 171 }, m = { 16, 48,   7,  39 }, r = { 45, 61, 100, 132 } },
    black  = { l = { 0, 16, 203, 235 }, m = { 16, 48,  39,  71 }, r = { 40, 56, 171, 203 } },
    -- overlay, drawn over the black tab: top 3 rows cropped, inset to sit inside its border
    blue   = { l = { 0, 16, 260, 279 }, m = { 16, 48,  74,  93 }, r = { 35, 51, 238, 257 } },
}
local FTAB_BLUE_L, FTAB_BLUE_R, FTAB_BLUE_Y = 4, 3, 8
-- The icon-button symbol beside the label (both clients, Dukul 2026-10-03): the glyph sits
-- in about 14..54 x 17..48 of the 64 px canvas, so a square around it is cut out.
local FTAB_SYM     = "Interface\\AddOns\\BigNoteBox\\Assets\\Buttons\\Symbols\\bt-"
local FTAB_ICON    = 18
local FTAB_ICON_TC = { 13 / 64, 55 / 64, 12 / 64, 54 / 64 }
local FTAB_ICON_GAP = 3

-- Three textures (left cap, stretched middle, right cap) for one piece set, filling
-- `frame` between the given insets. Returns them for vertex colouring.
local function AddForeverTabPieces(frame, set, layer, sub, li, ri, top)
    local P, out = FTAB_PIECES[set], {}
    local function Tex(p)
        local t = frame:CreateTexture(nil, layer, nil, sub)
        t:SetTexture(FTAB_TEX)
        -- Half a texel in from top and bottom: the pieces are packed edge to edge, and
        -- filtering pulled the next piece's opaque top row in as a black line under each tab.
        t:SetTexCoord(p[1] / 64, p[2] / 64, (p[3] + 0.5) / 512, (p[4] - 0.5) / 512)
        t:SetHeight(p[4] - p[3])
        out[#out + 1] = t
        return t
    end
    local l, m, r = Tex(P.l), Tex(P.m), Tex(P.r)
    l:SetWidth(FTAB_CAP); r:SetWidth(FTAB_CAP)
    l:SetPoint("TOPLEFT",  frame, "TOPLEFT",  li,  -top)
    r:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -ri, -top)
    m:SetPoint("TOPLEFT", l, "TOPRIGHT"); m:SetPoint("TOPRIGHT", r, "TOPLEFT")
    return out
end

-- The icon-button symbol left of a text label, centred as one group on the tab
-- (yOff from its centre). Sets the tab's width; returns the icon and label.
local function AddTabFace(btn, symbol, label, yOff)
    local fs = btn:CreateFontString(nil, "OVERLAY", "BNBFontHighlightSmall")
    fs:SetText(label)
    local icon = btn:CreateTexture(nil, "ARTWORK", nil, 2)
    icon:SetTexture(FTAB_SYM .. symbol .. "-normal")
    icon:SetTexCoord(unpack(FTAB_ICON_TC))
    icon:SetSize(FTAB_ICON, FTAB_ICON)
    local groupW = FTAB_ICON + FTAB_ICON_GAP + math.ceil(fs:GetStringWidth())
    icon:SetPoint("LEFT", btn, "CENTER", -groupW / 2, yOff)
    fs:SetPoint("LEFT", icon, "RIGHT", FTAB_ICON_GAP, 0)
    btn:SetWidth(math.max(FTAB_MIN_W, groupW + 2 * FTAB_CAP))
    return icon, fs
end

-- Skin mode: the skin icon buttons' box (preset colours, tooltip border) with no
-- top border, tucked SKTAB_TUCK px up under the main window, which hides its top
-- end behind the window's own border (Dukul, 2026-10-03). The strip is put in the
-- strata below the window by AM_RefreshTabs. The inactive tab is darkened.
local SKTAB_H, SKTAB_TUCK = 37, 8   -- frame height; visible height = SKTAB_H - SKTAB_TUCK
local SKTAB_BOX = { bgFile = "Interface\\Buttons\\White8x8",
    edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 14,
    insets = { left = 3, right = 3, top = 3, bottom = 3 } }
local STRATA_BELOW = { MEDIUM = "LOW", HIGH = "MEDIUM", DIALOG = "HIGH",
    FULLSCREEN = "DIALOG", FULLSCREEN_DIALOG = "FULLSCREEN", TOOLTIP = "FULLSCREEN_DIALOG" }

local function MakeSkinTab(parent, symbol, label, tip)
    local btn = CreateFrame("Button", nil, parent, "BackdropTemplate")
    btn:SetHeight(SKTAB_H)
    -- Centred in the visible part: half the tuck down, less 3 for the glyphs
    -- drawing low in their boxes (measured 4 px low on screen, ALL-453)
    local icon, fs = AddTabFace(btn, symbol, label, -SKTAB_TUCK / 2 + 3)
    btn:SetBackdrop(SKTAB_BOX)   -- once: Paint only sets colours, a new SetBackdrop rebuilds the pieces
    -- No top border: drop the top edge and corners, run the side edges up to the top
    for _, k in ipairs({ "TopEdge", "TopLeftCorner", "TopRightCorner" }) do
        if btn[k] then btn[k]:Hide() end
    end
    if btn.LeftEdge and btn.RightEdge then
        btn.LeftEdge:SetPoint("TOPLEFT", btn, "TOPLEFT")
        btn.RightEdge:SetPoint("TOPRIGHT", btn, "TOPRIGHT")
    end
    local hl = btn:CreateTexture(nil, "ARTWORK", nil, 1)
    hl:SetPoint("TOPLEFT", 3, -3); hl:SetPoint("BOTTOMRIGHT", -3, 3)
    hl:SetColorTexture(1, 1, 1, 0.10)
    hl:Hide()

    local active, hover = true, false
    local function Paint()
        local p = BNB.GetSkinPreset()
        local br, bg_, bb, ba = BNB.SkinBorderOf(p)
        -- Follows the skin brightness at half strength (ALL-453)
        local m = (active and 1 or 0.6) * BNB.SkinTabLift(p)
        local fr, fg, fb = BNB.SkinButtonOf(p)
        btn:SetBackdropColor(math.min(1, fr * m), math.min(1, fg * m), math.min(1, fb * m), 0.97)
        btn:SetBackdropBorderColor(br, bg_, bb, ba)
        hl:SetShown(hover and not active)
        -- Icon in the accent, as the top bar and toolbar icons (Dukul,
        -- 2026-10-08). The bt- symbol is gold art, darker than the white
        -- icons once desaturated, so it is lifted by one factor capped where
        -- the brightest channel hits 1. Active = white label; inactive = icon
        -- and label in the accent at half its saturation
        local ar, ag, ab = BNB.SkinAccentOf(p)
        if not active then
            local lum = 0.299 * ar + 0.587 * ag + 0.114 * ab
            ar, ag, ab = (ar + lum) / 2, (ag + lum) / 2, (ab + lum) / 2
        end
        local k = math.min(1.7, 1 / math.max(ar, ag, ab, 0.001))
        icon:SetDesaturated(true)
        -- Inactive icon and label at 0.7 opacity (Dukul, 2026-10-08)
        icon:SetVertexColor(ar * k, ag * k, ab * k, active and 1 or 0.7)
        if active then fs:SetTextColor(BNB.TextWhite()) else fs:SetTextColor(ar, ag, ab, 0.7) end
    end
    function btn:SetActive(on) active = on and true or false; Paint() end
    btn:SetScript("OnEnter", function(self)
        hover = true; Paint()
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine(tip, 1, 1, 1)
        GameTooltip:Show()
    end)
    btn:SetScript("OnLeave", function()
        hover = false; Paint()
        GameTooltip:Hide()
    end)
    BNB.RegisterSkinButton(Paint, btn)
    Paint()
    return btn
end

-- A bottom tab in the Forever look: "blue" or "yellow" art, the icon-button symbol
-- left of a text label, a tooltip. tab:SetActive(bool) brightens or dims all of it.
local function MakeForeverTab(parent, color, symbol, label, tip)
    local btn = CreateFrame("Button", nil, parent)
    btn:SetHeight(FTAB_H)
    local texs
    if color == "blue" then
        texs = AddForeverTabPieces(btn, "black", "BACKGROUND", 0, 0, 0, 0)
        for _, t in ipairs(AddForeverTabPieces(btn, "blue", "BACKGROUND", 1,
                FTAB_BLUE_L, FTAB_BLUE_R, FTAB_BLUE_Y)) do texs[#texs + 1] = t end
    else
        texs = AddForeverTabPieces(btn, "yellow", "BACKGROUND", 0, 0, 0, 0)
    end
    local icon, fs = AddTabFace(btn, symbol, label, 2)   -- above the shadow

    local active, hover = true, false
    local function Paint()
        local v = active and 1 or (hover and 0.7 or FTAB_DIM)
        for _, t in ipairs(texs) do t:SetVertexColor(v, v, v) end
        icon:SetVertexColor(v, v, v)
        fs:SetTextColor(v, v, v)
    end
    function btn:SetActive(on) active = on and true or false; Paint() end
    btn:SetScript("OnEnter", function(self)
        hover = true; Paint()
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine(tip, 1, 1, 1)
        GameTooltip:Show()
    end)
    btn:SetScript("OnLeave", function()
        hover = false; Paint()
        GameTooltip:Hide()
    end)
    Paint()
    return btn
end

-- The same bottom tabs for the help book's Documentation / Features (ALL-554):
-- the builders and their numbers, handed over as a kit (file-level locals stay here)
BNB._BottomTabKit = {
    Skin = MakeSkinTab, Forever = MakeForeverTab,
    HasSheet = function()
        return not (C_UIFileAsset and C_UIFileAsset.IsKnownFile) or C_UIFileAsset.IsKnownFile(FTAB_TEX)
    end,
    SKIN_TUCK = SKTAB_TUCK, STRATA_BELOW = STRATA_BELOW,
    X = FTAB_X, Y = FTAB_Y, GAP = FTAB_GAP, H = FTAB_H, SKIN_H = SKTAB_H,
}

local function BuildRichTabStrip(ed)
    if ed.richTabs then return ed.richTabs end
    local mf = ed.host
    if not mf then return nil end

    local strip = CreateFrame("Frame", nil, mf)
    strip:SetHeight(TAB_H)
    -- Anchored below editorPane right portion; left edge at list/editor split
    -- The explorer view has no list: the editor starts 6 px in from the left
    -- (ApplySplit, UI/MainWindow.lua), and the tabs with it (ALL-537)
    local function ReAnchor()
        local ex = BNB.Explorer and BNB.Explorer.Mode()
        local x = ex and 6 or (BNB._listPaneW or 256) + 1
        strip:ClearAllPoints()
        strip:SetPoint("TOPLEFT",    mf, "BOTTOMLEFT",  x, 0)
        strip:SetPoint("TOPRIGHT",   mf, "BOTTOMRIGHT", 0, 0)
    end
    ReAnchor()
    mf:HookScript("OnSizeChanged", function() ReAnchor() end)
    -- The main window's split moves it (ApplySplit, UI/MainWindow.lua)
    if ed.index == 1 then BNB._reanchorRichTabs = ReAnchor end

    -- Fallback tab buttons: icon buttons for the Editor/View toggle (UI/IconButton.lua).
    -- The current mode is drawn at full alpha, the other dimmed (AM_RefreshTabs).
    local function MakeRichBtn(symbol, tip, xOff)
        local btn = BNB.CreateIconButton(strip, 32, symbol, { tip = tip, tipAnchor = "ANCHOR_TOP" })
        btn:SetPoint("TOPLEFT", strip, "TOPLEFT", xOff, -(TAB_H - 32) / 2)
        return btn
    end

    -- The Forever text tabs on both clients (Dukul, 2026-10-03). The sheet is game art,
    -- not shipped: should a client ever lack it, fall back to the icon buttons rather
    -- than draw green squares.
    local editorTab, viewTab
    local hasSheet = not (C_UIFileAsset and C_UIFileAsset.IsKnownFile)
        or C_UIFileAsset.IsKnownFile(FTAB_TEX)
    if BigNoteBoxDB and BigNoteBoxDB.skinMode then
        editorTab = MakeSkinTab(strip, "editor", L["NE_RICH_TAB_MARKUP"], L["NE_RICH_EDITOR_MODE_TIP"])
        viewTab   = MakeSkinTab(strip, "view",   L["NE_RICH_TAB_NOTE"],   L["NE_RICH_VIEW_MODE_TIP"])
        local w = math.max(editorTab:GetWidth(), viewTab:GetWidth())
        editorTab:SetWidth(w); viewTab:SetWidth(w)
        editorTab:SetPoint("TOPLEFT", strip, "TOPLEFT", FTAB_X, SKTAB_TUCK)
        viewTab:SetPoint("LEFT", editorTab, "RIGHT", FTAB_GAP, 0)
        strip._under = true
    elseif hasSheet then
        editorTab = MakeForeverTab(strip, "blue",   "editor", L["NE_RICH_TAB_MARKUP"], L["NE_RICH_EDITOR_MODE_TIP"])
        viewTab   = MakeForeverTab(strip, "yellow", "view",   L["NE_RICH_TAB_NOTE"],   L["NE_RICH_VIEW_MODE_TIP"])
        local w = math.max(editorTab:GetWidth(), viewTab:GetWidth())   -- same width, the wider label's
        editorTab:SetWidth(w); viewTab:SetWidth(w)
        editorTab:SetPoint("TOPLEFT", strip, "TOPLEFT", FTAB_X, FTAB_Y)
        viewTab:SetPoint("LEFT", editorTab, "RIGHT", FTAB_GAP, 0)
    else
        editorTab = MakeRichBtn("editor", L["NE_RICH_EDITOR_MODE_TIP"], 0)
        viewTab   = MakeRichBtn("view",   L["NE_RICH_VIEW_MODE_TIP"],   36)
    end

    strip._editorTab = editorTab
    strip._viewTab   = viewTab
    strip:Hide()

    editorTab:SetScript("OnClick", function()
        if BNB.AM_EnterEditMode then BNB.AM_EnterEditMode(ed) end
    end)
    viewTab:SetScript("OnClick", function()
        -- Save unsaved changes so View mode renders the latest content
        if ed.dirty and BNB.SaveCurrentNote then BNB.SaveCurrentNote(ed) end
        if BNB.AM_EnterViewMode then BNB.AM_EnterViewMode(ed.noteID, ed) end
    end)

    Put(ed, "richTabs", strip)
    return strip
end

--------------------------------------------------------------------------------
-- PUBLIC: Rich mode enter/exit (ed = the editor, nil = the active one)
--------------------------------------------------------------------------------
function BNB.AM_RefreshTabs(ed)
    ed = Ed(ed)
    local strip = ed and ed.richTabs
    if not strip then return end
    local note  = ed.noteID and BNB.GetNote(ed.noteID)
    -- The explorer's grid hides the editor but the note stays current: the
    -- strip hangs on the main window, so it hides itself (Dukul, 2026-10-22)
    local grid = ed.index == 1 and BNB.Explorer and BNB.Explorer.Mode() == "grid"
    if grid or not BNB.AdvancedMode.IsRich(note) then
        strip:Hide()
        return
    end
    local host = ed.host
    if strip._under and host then   -- skin tabs hang under the window (a child's level cannot)
        strip:SetFrameStrata(STRATA_BELOW[host:GetFrameStrata()] or "LOW")
    end
    strip:Show()
    -- Active button: full alpha. Inactive: dimmed (transparency only, per design).
    local inView = ed.inViewMode == true
    if strip._editorTab and strip._editorTab.SetActive then   -- text tabs: dim, not fade
        strip._editorTab:SetActive(not inView)
        strip._viewTab:SetActive(inView)
        return
    end
    local ACTIVE_ALPHA   = 1.0
    local INACTIVE_ALPHA = 0.40
    if strip._editorTab then strip._editorTab:SetAlpha(inView and INACTIVE_ALPHA or ACTIVE_ALPHA) end
    if strip._viewTab   then strip._viewTab:SetAlpha(inView and ACTIVE_ALPHA or INACTIVE_ALPHA)   end
end

function BNB.AM_EnterViewMode(id, ed)
    ed = Ed(ed)
    if not ed then return end
    Put(ed, "inViewMode", true)
    local note = id and BNB.GetNote(id)
    if not note then BNB.SendMessage("EditorViewMode", id); return end

    -- Build render scroll frame + render frame lazily
    if not ed.renderScroll then
        local rsf = BNB.CreateScrollFrame(Editor.Key(ed, "BigNoteBoxRenderScroll"), ed.pane)
        Put(ed, "renderScroll", rsf)

        local scrollBar = rsf.ScrollBar
        if scrollBar then
            scrollBar:SetAlpha(0)
            rsf:HookScript("OnScrollRangeChanged", function(_, _, yRange)
                scrollBar:SetAlpha((yRange or 0) > 1 and 1.0 or 0)
            end)
        end

        local rf = BNB.AdvancedMode.CreateRenderFrame(
            Editor.Key(ed, "BigNoteBoxRenderFrame"), rsf)
        Put(ed, "renderFrame", rf)
        rf:SetWidth(rsf:GetWidth() > 0 and rsf:GetWidth() or 400)
        rf:SetHeight(1)
        rsf:SetScrollChild(rf)

        -- Keep render frame width in sync with scroll frame.
        -- Also re-renders on resize (window drag) so content reflows at new width.
        -- FOR-30: never inside OnSizeChanged. It fires in the client's layout
        -- pass; a SetText there frees the SimpleHTML's lines while that pass is
        -- still walking them (Forever ACCESS_VIOLATION on a freed FontString,
        -- 2026-10-07: rich note -> click a plain note). Reflow on the next frame.
        -- tokensOnly (TokensChanged): only while shown, and only when the
        -- filled text reads differently from what the frame shows (rf._bnbHTML)
        local function Reflow(tokensOnly)
            local w = rsf:GetWidth()
            if not w or w <= 0 then return end
            if tokensOnly and not rsf:IsVisible() then return end
            rf:SetWidth(w)
            -- Re-render if view mode is currently active on a rich note
            if ed.inViewMode and ed.noteID then
                local rn = BNB.GetNote(ed.noteID)
                if rn and BNB.AdvancedMode.IsRich(rn) then
                    local bs = rn.fontSize or (BigNoteBoxDB and BigNoteBoxDB.fontSize) or BNB.DEFAULTS.fontSize
                    local html = BNB.AdvancedMode.ToHTML(rn.body or "", bs, w)
                    if tokensOnly and html == rf._bnbHTML then return end
                    BNB.AdvancedMode.ApplyFontsToRenderFrame(rf, bs, rn)   -- note's font, outline / shadow (ALL-627)
                    local rawST = getmetatable(rf).__index.SetText
                    rawST(rf, html)
                    rf._bnbHTML = html
                    rf:SetHeight(rf:GetContentHeight())
                end
            end
        end
        local reflowKey, tokensKey = Editor.Key(ed, "editorRichReflow"), Editor.Key(ed, "editorRichTokens")
        local function ReflowTokens() Reflow(true) end
        rsf:SetScript("OnSizeChanged", function()
            BNB.Debounce(reflowKey, 0, Reflow)
        end)
        -- Note Settings changed the font, size or outline: draw again on the
        -- next frame, keeping the scroll (Reflow does nothing outside view mode)
        Put(ed, "richRedraw", function()
            BNB.Debounce(reflowKey, 0, Reflow)
        end)
        -- A note token's data arrived or its value changed (ALL-481 S2 / S3):
        -- draw again. Its own debounce key: a size change must still reflow
        BNB.RegisterMessage(Editor.Key(ed, "EditorRichTokens"), "TokensChanged", function()
            BNB.Debounce(tokensKey, 0, ReflowTokens)
        end)

        -- Double-click the rendered text (or the empty area below it) opens the
        -- editor, unless the note is locked (ALL-93). Neither frame type has
        -- OnDoubleClick: two presses within 0.35s, as the sticky inline edit.
        local lastPress = 0
        local function OnPress(_, btn)
            if btn ~= "LeftButton" then return end
            local now = GetTime()
            if now - lastPress > 0.35 then lastPress = now; return end
            lastPress = 0
            if not ed.inViewMode or ed.locked then return end
            BNB.AM_EnterEditMode(ed)
            C_Timer.After(0, function()
                if ed.body and not ed.inViewMode then ed.body:SetFocus() end
            end)
        end
        rsf:EnableMouse(true); rsf:HookScript("OnMouseDown", OnPress)
        rf:EnableMouse(true);  rf:HookScript("OnMouseDown", OnPress)
        -- Lock cursor over the rendered text too (ALL-239)
        BNB.SetHoverCursor(rsf, LockKindOf(ed))
        BNB.SetHoverCursor(rf, LockKindOf(ed))

        rsf:Hide()
    end

    if ed.bodyScroll then ed.bodyScroll:Hide() end
    if ed.markupBar  then ed.markupBar:Hide()  end

    local rsf = ed.renderScroll
    local rf  = ed.renderFrame
    BNB.UpdateBodyTopAnchor(ed)
    rf:Show()
    rsf:Show()
    rsf:SetVerticalScroll(0)

    -- Generation counter: stale deferred ticks from previous note switches
    -- must not overwrite the current note's content.
    ed.viewModeGen = ed.viewModeGen + 1
    local gen = ed.viewModeGen

    -- Defer content rendering by one frame so the layout engine resolves
    -- editorPane width. On the same tick the window is first shown, GetWidth()
    -- returns 0, which leaves the SimpleHTML with no reflow width -> blank.
    C_Timer.After(0, function()
        -- Stale tick from a previous note switch or mode change
        if ed.viewModeGen ~= gen then return end
        if not ed.inViewMode then return end
        if not rsf:IsShown() then return end

        -- The scroll frame's own width, as Reflow uses: it starts at the title
        -- rule, further in than PAD, so the pane width minus PAD - 22 made the
        -- text wider than its window and cut the right edge until a resize
        -- reflowed it (Dukul, 2026-10-10). The pane maths is only the fallback.
        local w = rsf:GetWidth()
        if not w or w <= 0 then
            local paneW = ed.pane:GetWidth()
            w = (paneW and paneW > 0) and (paneW - PAD - 22) or nil
        end
        if w then rf:SetWidth(w) end

        -- Re-read note in case it was saved between the call and the tick
        local freshNote = id and BNB.GetNote(id)
        if not freshNote then return end

        local bodySize = freshNote.fontSize or (BigNoteBoxDB and BigNoteBoxDB.fontSize) or BNB.DEFAULTS.fontSize
        BNB.AdvancedMode.ApplyFontsToRenderFrame(rf, bodySize, freshNote)   -- note's font, outline / shadow (ALL-627)

        local html = BNB.AdvancedMode.ToHTML(freshNote.body or "", bodySize, rf:GetWidth())
        local rawST = getmetatable(rf).__index.SetText
        rawST(rf, html)
        rf._bnbHTML = html
        rf:SetHeight(rf:GetContentHeight())

        -- Scroll to top
        rsf:SetVerticalScroll(0)
    end)

    BNB.AM_RefreshTabs(ed)
    BNB.SendMessage("EditorViewMode", id)   -- the rich preview closes (RichPreview.lua)
end

function BNB.AM_EnterEditMode(ed)
    ed = Ed(ed)
    if not ed then return end
    Put(ed, "inViewMode", false)
    ed.viewModeGen = ed.viewModeGen + 1  -- invalidate pending deferred ticks
    if ed.renderScroll then ed.renderScroll:Hide() end
    if ed.renderFrame  then ed.renderFrame:Hide()  end
    if ed.bodyScroll   then ed.bodyScroll:Show()   end

    local note = ed.noteID and BNB.GetNote(ed.noteID)
    if BNB.AdvancedMode.IsRich(note) and ed.markupBar then
        ed.markupBar:Show()
    end

    BNB.UpdateBodyTopAnchor(ed)
    BNB.AM_RefreshTabs(ed)
    BNB.SendMessage("EditorEditMode")
end

-- Toggle between view and editor mode for the currently loaded rich note.
-- No-op if no note is selected or the selected note is not a rich note.
-- Called by the keybind (BNB_KeybindToggleRichView) and can also be used
-- by other systems that want to flip modes programmatically.
function BNB.ToggleRichViewEdit(ed)
    ed = Ed(ed)
    if not ed then return end
    local note = ed.noteID and BNB.GetNote(ed.noteID)
    if not BNB.AdvancedMode.IsRich(note) then return end
    if ed.inViewMode then
        if BNB.AM_EnterEditMode then BNB.AM_EnterEditMode(ed) end
    else
        if BNB.AM_EnterViewMode then BNB.AM_EnterViewMode(ed.noteID, ed) end
    end
end

--------------------------------------------------------------------------------
-- BUILD NOTE EDITOR
--------------------------------------------------------------------------------
-- Builds every part of editor ed in its pane. The main window's editor is
-- instance 1 (BNB.BuildNoteEditor below); a note window (ALL-547 S2) makes
-- its own object with Editor.New and builds it the same way.
local function BuildEditor(ed)
    local pane = ed.pane

    local emptyState = BNB._BuildEditorEmptyState(pane)
    Put(ed, "emptyState", emptyState)

    local titleBg, titleEb, titleUl, tsStrip, statsStrip = BuildTitleField(ed, pane)
    Put(ed, "titleBg",        titleBg)
    Put(ed, "title",          titleEb)
    Put(ed, "titleUnderline", titleUl)
    Put(ed, "timestamp",      tsStrip)
    Put(ed, "statsStrip",     statsStrip)

    -- Invisible button overlaid on the right half of the timestamp strip.
    -- Becomes clickable only when the current note has coord data.
    local toolbar = BuildToolbar(ed, pane)
    Put(ed, "toolbar", toolbar)
    -- World event art on the main window (ALL-584, UI/WorldEvents.lua)
    if ed.index == 1 and BNB.DecorateMainWindow and ed.host then BNB.DecorateMainWindow(ed.host) end
    BNB.ApplySaveMode(ed)

    -- Tag strip sits between body and toolbar — build after toolbar so we know TOOLBAR_H
    local tagStrip, tagStripSep = BuildTagStrip(ed, pane, toolbar)
    Put(ed, "tagStrip",    tagStrip)
    Put(ed, "tagStripSep", tagStripSep)

    -- WYSIWYG bar sits between timestamp strip and body.
    -- topAnchor is the bar when visible, tsStrip when hidden.
    local wysiwygBar = BNB._BuildWysiwygBar(pane, ed.topRow, ed)
    Put(ed, "wysiwygBar", wysiwygBar)

    -- Markup bar sits between WYSIWYG bar and body (rich notes only).
    local markupBar = BuildMarkupBar(ed, pane, wysiwygBar)
    Put(ed, "markupBar", markupBar)

    local topAnchor  = (BigNoteBoxDB and BigNoteBoxDB.wysiwygBarVisible ~= false)
                       and wysiwygBar or ed.topRow
    local bodyScroll, bodyEb = BuildBodyField(ed, pane, topAnchor)
    Put(ed, "bodyScroll", bodyScroll)
    Put(ed, "body",       bodyEb)
    -- ALL-95: the lock cursor over a locked note's text. The scroll frame too,
    -- always: a short plain note leaves most of the area to it (ALL-239). The
    -- rich view frames get it where they are built (AM_EnterViewMode)
    BNB.SetHoverCursor(bodyEb, LockKindOf(ed))
    BNB.SetHoverCursor(bodyScroll, LockKindOf(ed))

    -- When focus enters the body, the user is still working on the new note —
    -- dismiss any open discard popup so it doesn't fire while they type.
    bodyEb:HookScript("OnEditFocusGained", function()
        if BNB._pendingNewNoteID == ed.noteID then
            StaticPopup_Hide("BNB_DISCARD_NEW_NOTE")
        end
    end)

    titleBg:Hide()
    titleUl:Hide()
    tsStrip:Hide()
    statsStrip:Hide()
    ed.statusBar:Hide()
    bodyScroll:Hide()
    tagStrip:Hide()
    tagStripSep:Hide()
    if tagStrip._toggleBtn then tagStrip._toggleBtn:Hide() end
    if tagStrip._hiddenLbl then tagStrip._hiddenLbl:Hide() end
    toolbar:Hide()
    wysiwygBar:Hide()
    markupBar:Hide()
    emptyState:Show()

    -- Build rich tab strip (deferred one tick so its window exists and is sized)
    C_Timer.After(0, function() BuildRichTabStrip(ed) end)
end

-- The main window's editor: instance 1, in BNB.editorPane (UI/MainWindow.lua)
function BNB.BuildNoteEditor()
    local pane = BNB.editorPane
    if not pane or Editor.Main() then return end
    BuildEditor(Editor.New(pane, BNB.mainFrame))
end

