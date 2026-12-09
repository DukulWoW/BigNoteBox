-- BigNoteBox UI/DangerZone.lua
--
-- Standalone "Danger Zone" window containing all destructive reset operations.
-- Opened from the Advanced tab in Settings via a single "Danger Zone!" button.
-- Always uses a red-tinted skin regardless of normal/skin mode setting.
--
-- PUBLIC API:
--   BNB.DangerZone.Open()
--   BNB.DangerZone.Close()
--
-- WINDOW:
--   420x440px (matches Migration window size)
--   Scrollable content area, fixed Close button at the bottom
--   Red backdrop skin hardcoded — bypasses preset system
--   PixelGlow around the frame border (settings at top of file)
--   ESC closes it (OnKeyDown handler, not UISpecialFrames)
--
-- CONTENTS:
--   1. Reset Settings         — wipes BigNoteBoxDB, reloads
--   2. Empty Trash            — hard-deletes all trashed notes
--   3. Clear All History      — wipes all auto-snapshots from every note
--   4. Clear Manual Restore Points — removes note.manualSnapshot from all notes
--   5. Reset Sticky Layouts   — wipes db.postits (per-note sticky config)
--   6. Clear Migration History — resets migrationDone/migrationDeclined
--   7. Remove All Characters  — clears db.knownChars
--   8. Delete All Notes       — wipes BigNoteBoxNotesDB.notes
--   9. Factory Reset          — wipes everything, reloads

local BNB = BigNoteBox
local L = BNB.L
BNB.DangerZone = BNB.DangerZone or {}
local DZ = BNB.DangerZone

-- ── Glow constants (edit here to tune) ───────────────────────────────────────
local GLOW_KEY   = "bnb_dangerzone"
local GLOW_COLOR = { 0.9, 0.15, 0.15, 1.0 }  -- red
local GLOW_LINES = 30
local GLOW_FREQ  = 0.05
local GLOW_LEN   = 20

-- ── Layout constants ──────────────────────────────────────────────────────────
local WIN_W    = 420
local WIN_H    = 440
local PAD      = 16
local CW       = WIN_W - PAD * 2 - 20   -- content width (accounts for scrollbar)
local TITLE_H  = 28
local CLOSE_H  = 36                      -- fixed close button area height
local SEC_GAP  = 14                      -- gap between sections

-- ── Red skin colors ───────────────────────────────────────────────────────────
local RED_BG_R,  RED_BG_G,  RED_BG_B,  RED_BG_A  = 0.14, 0.03, 0.03, 0.97
local RED_BD_R,  RED_BD_G,  RED_BD_B,  RED_BD_A  = 0.65, 0.10, 0.10, 1.00
local RED_STRIP_R, RED_STRIP_G, RED_STRIP_B       = 0.20, 0.04, 0.04

-- ── Module state ──────────────────────────────────────────────────────────────
local _frame   = nil
local _overlay = nil

local function StartGlow(f)
    BNB.StartPixelGlow(f, GLOW_KEY, GLOW_COLOR, GLOW_LINES, GLOW_FREQ, GLOW_LEN)
end

local function StopGlow(f)
    BNB.StopPixelGlow(f, GLOW_KEY)
end

-- ── Overlay ───────────────────────────────────────────────────────────────────
-- The overlay and the window sit one strata above every other window
-- (DIALOG): a frame level cannot do it, since another window's children (the
-- Tag Manager's template parts, scroll rows) sit at higher levels than the
-- window itself and drew over the overlay (2026-10-03)
local STRATA = "FULLSCREEN_DIALOG"

local function GetOverlay()
    if _overlay then return _overlay end
    local ov = CreateFrame("Frame", nil, UIParent)
    ov:SetAllPoints()
    ov:SetFrameStrata(STRATA)
    ov:SetFrameLevel(1)
    ov:EnableMouse(false)
    local tex = ov:CreateTexture(nil, "BACKGROUND")
    tex:SetAllPoints()
    tex:SetColorTexture(0.4, 0.0, 0.0, 0.55)
    ov:Hide()
    _overlay = ov
    return ov
end

local function ShowOverlay() GetOverlay():Show() end
local function HideOverlay() if _overlay then _overlay:Hide() end end

-- ── Red button factory ────────────────────────────────────────────────────────
-- Skin mode: a skin button that follows the preset, like every other skin
-- window (ALL-79, Dukul 2026-09-26). Normal mode: red, bypassing CreateButton.
-- ALL-43: SharedButtonTemplate is red on every client, so normal mode uses it;
-- the backdrop button below is only the fallback for a client without it.
local RED_BTN_R,  RED_BTN_G,  RED_BTN_B  = 0.28, 0.05, 0.05   -- base fill
local RED_BTN_BR, RED_BTN_BG, RED_BTN_BB = 0.65, 0.10, 0.10   -- border

local function MakeRedButton(parent, text, w, h)
    if BigNoteBoxDB and BigNoteBoxDB.skinMode then
        return BNB.CreateSkinButton(nil, parent, text, w or 80, h or 24)
    end
    if BNB.PanelButtonTemplate() == "SharedButtonTemplate" then
        local btn = CreateFrame("Button", nil, parent, "SharedButtonTemplate")
        btn:SetSize(w or 80, h or 24)
        btn:SetText(text or "")
        BNB.DressButton(btn)            -- normal-mode theme (ALL-647 S3)
        return BNB.AutoFitButton(btn)   -- long translations (ALL-651)
    end

    local btn = CreateFrame("Button", nil, parent, "BackdropTemplate")
    btn:SetSize(w or 80, h or 24)
    BNB.SetBackdrop(btn,
        RED_BTN_R, RED_BTN_G, RED_BTN_B, 0.95,
        RED_BTN_BR, RED_BTN_BG, RED_BTN_BB, 1)

    local hl = btn:CreateTexture(nil, "HIGHLIGHT")
    hl:SetPoint("TOPLEFT",     btn, "TOPLEFT",     2, -2)
    hl:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", -2,  2)
    hl:SetColorTexture(1, 1, 1, 0.08)

    btn:SetScript("OnMouseDown", function(self)
        if self.SetBackdropColor then
            self:SetBackdropColor(RED_BTN_R * 0.65, RED_BTN_G * 0.65, RED_BTN_B * 0.65, 0.98)
        end
    end)
    btn:SetScript("OnMouseUp", function(self)
        if self.SetBackdropColor then
            self:SetBackdropColor(RED_BTN_R, RED_BTN_G, RED_BTN_B, 0.95)
        end
    end)

    local lbl = btn:CreateFontString(nil, "OVERLAY", "BNBFontNormal")
    lbl:SetAllPoints()
    lbl:SetJustifyH("CENTER")
    lbl:SetJustifyV("MIDDLE")
    lbl:SetTextColor(1, 0.65, 0.65)
    lbl:SetText(text or "")

    function btn:SetText(t) lbl:SetText(t or "") end
    function btn:GetText()  return lbl:GetText() end
    function btn:GetFontString() return lbl end

    btn._fitSkin = true   -- a plain label: the fit sets its font (ALL-651)
    return BNB.AutoFitButton(btn)
end

-- ── Double-confirm helper ─────────────────────────────────────────────────────
-- Identical to the pattern used in the old BuildResetContent.
-- Button text counts down then auto-hides after AUTO_HIDE_SECS.
local function ArmConfirm(confirmBtn, onConfirm)
    local LOCK_SECS      = 5
    local AUTO_HIDE_SECS = 5
    local originalText   = confirmBtn:GetText() or "CONFIRM"

    confirmBtn:SetEnabled(false)
    confirmBtn:SetAlpha(0.55)
    confirmBtn:Show()

    local remaining = LOCK_SECS
    local tickTimer = nil

    local function UpdateLabel()
        if remaining > 0 then
            confirmBtn:SetText(originalText .. " (" .. remaining .. ")")
        else
            confirmBtn:SetText(originalText)
        end
    end
    UpdateLabel()

    local function Tick()
        remaining = remaining - 1
        UpdateLabel()
        if remaining <= 0 then
            if tickTimer then tickTimer:Cancel(); tickTimer = nil end
            confirmBtn:SetEnabled(true)
            confirmBtn:SetAlpha(1.0)
            local hideTimer = C_Timer.NewTimer(AUTO_HIDE_SECS, function()
                confirmBtn:Hide()
                confirmBtn:SetEnabled(false)
                confirmBtn:SetAlpha(0.55)
                confirmBtn:SetText(originalText)
            end)
            confirmBtn:SetScript("OnClick", function()
                hideTimer:Cancel()
                confirmBtn:Hide()
                confirmBtn:SetEnabled(false)
                confirmBtn:SetAlpha(0.55)
                confirmBtn:SetText(originalText)
                onConfirm()
            end)
        end
    end
    tickTimer = C_Timer.NewTicker(1, Tick, LOCK_SECS)
    confirmBtn:SetScript("OnClick", function() end)
end

-- ── Content builder helpers ───────────────────────────────────────────────────
local function MakeHeader(ct, y, text)
    local lbl = ct:CreateFontString(nil, "OVERLAY", "BNBFontNormalLarge")
    lbl:SetPoint("TOPLEFT", ct, "TOPLEFT", 0, y)
    lbl:SetTextColor(1, 0.35, 0.35)
    lbl:SetText(text)
    return y - 22
end

local function MakeDesc(ct, y, text)
    local lbl = ct:CreateFontString(nil, "OVERLAY", "BNBFontNormalSmall")
    lbl:SetPoint("TOPLEFT", ct, "TOPLEFT", 0, y)
    lbl:SetWidth(CW); lbl:SetJustifyH("LEFT"); lbl:SetWordWrap(true)
    lbl:SetTextColor(0.75, 0.60, 0.60)
    lbl:SetText(text)
    lbl:SetHeight(lbl:GetStringHeight() + 4)
    local h = lbl:GetStringHeight() + 4
    lbl:SetHeight(h)
    return y - h - 4
end

local function MakeRule(ct, y)
    local t = ct:CreateTexture(nil, "ARTWORK")
    t:SetHeight(1)
    t:SetColorTexture(0.45, 0.10, 0.10, 1)
    t:SetPoint("TOPLEFT",  ct, "TOPLEFT",  0, y)
    t:SetPoint("TOPRIGHT", ct, "TOPRIGHT", 0, y)
    return y - 10
end

-- The armed confirm button names how much it changes: "Delete all 312 notes"
-- (ALL-186). countFn() -> n, read when the first button is clicked.
local function CountLabel(countFn, oneKey, fmtKey)
    return function()
        local n = countFn()
        local text = (n == 1) and L[oneKey] or string.format(L[fmtKey], n)
        return "|cffff4444" .. text .. "|r"
    end
end
local function CountOf(t)
    local n = 0
    for _ in pairs(t or {}) do n = n + 1 end
    return n
end
local function NotesWith(field)
    return function()
        local n, ndb = 0, BNB.NotesDB()
        for _, note in pairs(ndb and ndb.notes or {}) do
            if note[field] then n = n + 1 end
        end
        return n
    end
end

-- labelFn (optional): the confirm button's text, built when it is armed
local function MakeActionRow(ct, y, btnLabel, btnW, confirmLabel, confirmW, onConfirm, labelFn)
    local btn = MakeRedButton(ct, btnLabel, btnW, 24)
    btn:SetPoint("TOPLEFT", ct, "TOPLEFT", 0, y)

    -- The confirm button fills the rest of the row and never past it: a fixed
    -- 220 beside a 160 button ran 20 px under the scrollbar and hid the
    -- countdown "(5)" (ALL-177)
    local confirmBtn = MakeRedButton(ct, confirmLabel, CW - btnW - 8, 24)
    confirmBtn:SetPoint("LEFT", btn, "RIGHT", 8, 0)
    confirmBtn:Hide()

    btn:SetScript("OnClick", function()
        if labelFn then confirmBtn:SetText(labelFn()) end
        ArmConfirm(confirmBtn, onConfirm)
    end)

    return y - 32, btn, confirmBtn
end

-- ── Populate scroll content ───────────────────────────────────────────────────
local function PopulateContent(ct, sf)
    local y = -PAD

    -- ── 0. Run Setup Again ───────────────────────────────────────────────────
    -- Safe action — resets only the setup completion flag, not notes or settings.
    y = MakeHeader(ct, y, L["DZ_SETUP_HDR"])
    y = MakeDesc(ct, y, L["DZ_SETUP_DESC"])
    local runSetupBtn = BNB.CreateButton(nil, ct, L["DZ_SETUP_BTN"], 180, 26)
    runSetupBtn:SetPoint("TOPLEFT", ct, "TOPLEFT", 0, y)
    runSetupBtn:SetScript("OnClick", function()
        StaticPopup_Show("BNB_RUN_SETUP_AGAIN")
    end)

    if not StaticPopupDialogs["BNB_RUN_SETUP_AGAIN"] then
        StaticPopupDialogs["BNB_RUN_SETUP_AGAIN"] = {
            preferredIndex = 3,
            text    = L["DZ_SETUP_POPUP_TEXT"],
            button1 = L["DZ_POPUP_RELOAD"],
            button2 = L["DZ_POPUP_LATER"],
            timeout = 0, whileDead = true, hideOnEscape = true,
            -- A Blizzard popup is DIALOG strata, under the overlay: lifted
            -- while it shows, put back for the next popup that uses the frame
            OnShow = function(self)
                self._bnbStrata = self:GetFrameStrata()
                self:SetFrameStrata(STRATA)
            end,
            OnHide = function(self)
                if self._bnbStrata then self:SetFrameStrata(self._bnbStrata); self._bnbStrata = nil end
            end,
            OnAccept = function()
                local db = BigNoteBoxDB
                if db then
                    db.setupComplete = false
                    db.setupPage     = nil
                    db.setupUsage    = nil
                end
                C_UI.Reload()
            end,
        }
    end
    y = y - 34
    y = y - SEC_GAP

    -- ── 1. Reset Settings ────────────────────────────────────────────────────
    y = MakeHeader(ct, y, L["DZ_RESETSET_HDR"])
    -- Two buttons since settings profiles (ALL-496, Dukul 2026-10-18): the
    -- profile in use (back to defaults at the load, Core/Profiles.lua), or
    -- the whole settings file with every profile, as before
    y = MakeDesc(ct, y, L["DZ_RESETSET_DESC"])
    y = MakeActionRow(ct, y,
        L["DZ_RESETSET_BTN"], 160,
        L["DZ_CONFIRM_RESET"], 160,
        function()
            BNB.Profiles.ResetActive()
            C_UI.Reload()
        end)
    y = MakeDesc(ct, y, L["DZ_RESETALL_DESC"])
    y = MakeActionRow(ct, y,
        L["DZ_RESETALL_BTN"], 160,
        L["DZ_CONFIRM_RESET"], 160,
        function()
            BigNoteBoxDB = nil
            C_UI.Reload()
        end)
    y = y - SEC_GAP

    -- ── 1b. Reset Key Bindings (BigNoteBox's own actions only) ──────────────
    y = MakeRule(ct, y); y = y - 8
    y = MakeHeader(ct, y, L["DZ_KEYS_HDR"])
    y = MakeDesc(ct, y, L["DZ_KEYS_DESC"])
    y = MakeActionRow(ct, y,
        L["DZ_KEYS_BTN"], 160,
        L["DZ_CONFIRM_RESET"], 160,
        function()
            local ok, skipped = BNB.ResetKeyBindings()
            if not ok then BNB:Print(L["DZ_MSG_KEYS_COMBAT"]); return end
            BNB:Print(L["DZ_MSG_KEYS_RESET"])
            if #skipped > 0 then
                BNB:Print(string.format(L["DZ_MSG_KEYS_SKIPPED_FMT"], table.concat(skipped, ", ")))
            end
        end)
    y = y - SEC_GAP

    -- ── 2. Empty Trash ───────────────────────────────────────────────────────
    y = MakeRule(ct, y); y = y - 8
    y = MakeHeader(ct, y, L["DZ_EMPTYTRASH_HDR"])
    y = MakeDesc(ct, y, L["DZ_EMPTYTRASH_DESC"])
    y = MakeActionRow(ct, y,
        L["DZ_EMPTYTRASH_BTN"], 130,
        L["DZ_CONFIRM_EMPTY"], 160,
        function()
            if BNB.EmptyTrash then BNB.EmptyTrash() end
            BNB:Print(L["DZ_MSG_TRASH_EMPTIED"])
        end,
        CountLabel(function() local ndb = BNB.NotesDB(); return CountOf(ndb and ndb.trash) end,
            "DZ_COUNT_TRASH_ONE", "DZ_COUNT_TRASH_FMT"))
    y = y - SEC_GAP

    -- ── 3. Clear All Session History ─────────────────────────────────────────
    y = MakeRule(ct, y); y = y - 8
    y = MakeHeader(ct, y, L["DZ_CLEARHIST_HDR"])
    y = MakeDesc(ct, y, L["DZ_CLEARHIST_DESC"])
    y = MakeActionRow(ct, y,
        L["DZ_CLEARHIST_BTN"], 140,
        L["DZ_CONFIRM_CLEAR"], 160,
        function()
            -- Through NoteHistory, which owns where the snapshots live (ALL-466)
            local count = BNB.HistoryClearAllAuto and BNB.HistoryClearAllAuto() or 0
            BNB:Print(string.format(L["DZ_MSG_HISTORY_CLEARED_FMT"], count))
            if BNB.RefreshHistoryWindow    then BNB.RefreshHistoryWindow()    end
            if BNB.RefreshNoteHistoryPanel then BNB.RefreshNoteHistoryPanel() end
            if BNB.SyncHistoryBtnState     then BNB.SyncHistoryBtnState()     end
        end,
        -- Every note with history in the history file: trashed ones too (ALL-466)
        CountLabel(BNB.HistoryAutoNoteCount, "DZ_COUNT_HISTORY_ONE", "DZ_COUNT_HISTORY_FMT"))
    y = y - SEC_GAP

    -- ── 4. Clear Manual Restore Points ───────────────────────────────────────
    y = MakeRule(ct, y); y = y - 8
    y = MakeHeader(ct, y, L["DZ_CLEARRESTORE_HDR"])
    y = MakeDesc(ct, y, L["DZ_CLEARRESTORE_DESC"])
    y = MakeActionRow(ct, y,
        L["DZ_CLEARRESTORE_BTN"], 170,
        L["DZ_CONFIRM_CLEAR"], 160,
        function()
            local ndb = BNB.NotesDB()
            if ndb and ndb.notes then
                local count = 0
                for _, note in pairs(ndb.notes) do
                    if note.manualSnapshot then
                        note.manualSnapshot = nil
                        count = count + 1
                    end
                end
                BNB:Print(string.format(L["DZ_MSG_RESTORE_CLEARED_FMT"], count))
            end
            if BNB.SyncHistoryBtnState     then BNB.SyncHistoryBtnState()     end
            if BNB.SyncHistoryNoteBtnState then BNB.SyncHistoryNoteBtnState() end
            if BNB.RefreshHistoryWindow    then BNB.RefreshHistoryWindow()    end
            if BNB.RefreshNoteHistoryPanel then BNB.RefreshNoteHistoryPanel() end
        end,
        CountLabel(NotesWith("manualSnapshot"), "DZ_COUNT_RESTORE_ONE", "DZ_COUNT_RESTORE_FMT"))
    y = y - SEC_GAP

    -- ── 5. Reset Sticky Note Layouts ─────────────────────────────────────────
    y = MakeRule(ct, y); y = y - 8
    y = MakeHeader(ct, y, L["DZ_RESETSTICKY_HDR"])
    y = MakeDesc(ct, y, L["DZ_RESETSTICKY_DESC"])
    y = MakeActionRow(ct, y,
        L["DZ_RESETSTICKY_BTN"], 170,
        L["DZ_CONFIRM_RESET"], 160,
        function()
            if BigNoteBoxDB then
                BigNoteBoxDB.postits = {}
            end
            BNB:Print(L["DZ_MSG_STICKY_RESET"])
            -- Close any open sticky notes so they rebuild cleanly
            if BNB._stickyFrames then
                for _, f in pairs(BNB._stickyFrames) do
                    if f and f:IsShown() then f:Hide() end
                end
            end
        end,
        CountLabel(function() return CountOf(BigNoteBoxDB and BigNoteBoxDB.postits) end,
            "DZ_COUNT_STICKY_ONE", "DZ_COUNT_STICKY_FMT"))
    y = y - SEC_GAP

    -- ── 6. Clear Migration History ───────────────────────────────────────────
    y = MakeRule(ct, y); y = y - 8
    y = MakeHeader(ct, y, L["DZ_CLEARMIG_HDR"])
    y = MakeDesc(ct, y, L["DZ_CLEARMIG_DESC"])
    y = MakeActionRow(ct, y,
        L["DZ_CLEARMIG_BTN"], 200,
        L["DZ_CONFIRM_CLEAR"], 160,
        function()
            local db = BigNoteBoxDB
            if db then
                db.migrationDone     = {}
                db.migrationDeclined = {}
            end
            -- Where migrationDone lives since NOTES v7 (SV-06)
            local ndb = BNB.NotesDB()
            if ndb then ndb.migrationDone = {} end
            BNB:Print(L["DZ_MSG_MIGRATION_CLEARED"])
            -- Reload is protected: it needs the click's hardware event, so
            -- never from a timer (ADDON_ACTION_BLOCKED, 2026-10-03)
            C_UI.Reload()
        end)
    y = y - SEC_GAP

    -- ── 7. Remove All Characters ─────────────────────────────────────────────
    y = MakeRule(ct, y); y = y - 8
    y = MakeHeader(ct, y, L["DZ_REMOVECHARS_HDR"])
    y = MakeDesc(ct, y, L["DZ_REMOVECHARS_DESC"])
    y = MakeActionRow(ct, y,
        L["DZ_REMOVECHARS_BTN"], 170,
        L["DZ_CONFIRM_REMOVE"], 160,
        function()
            local db = BigNoteBoxDB
            if db and db.knownChars then
                db.knownChars = {}
                if BNB.currentChar then
                    local name  = UnitName("player") or L["HW_TIME_UNKNOWN"]
                    local realm = GetNormalizedRealmName() or L["HW_TIME_UNKNOWN"]
                    local _, cls = UnitClass("player")
                    db.knownChars[BNB.currentChar] = {
                        name = name, realm = realm,
                        class = cls or "WARRIOR", lastSeen = time(),
                    }
                end
            end
            BNB:Print(L["DZ_MSG_CHARS_CLEARED"])
        end,
        -- The character playing now is kept
        CountLabel(function()
            local db = BigNoteBoxDB
            local n = CountOf(db and db.knownChars)
            if BNB.currentChar and db and db.knownChars and db.knownChars[BNB.currentChar] then n = n - 1 end
            return math.max(0, n)
        end, "DZ_COUNT_CHARS_ONE", "DZ_COUNT_CHARS_FMT"))
    y = y - SEC_GAP

    -- ── 7b. Delete All Dictionary Words (ALL-578) ───────────────────────────
    y = MakeRule(ct, y); y = y - 8
    y = MakeHeader(ct, y, L["DZ_SPELLWORDS_HDR"])
    y = MakeDesc(ct, y, L["DZ_SPELLWORDS_DESC"])
    y = MakeActionRow(ct, y,
        L["DZ_SPELLWORDS_BTN"], 170,
        L["DZ_CONFIRM_DELETE"], 160,
        function()
            local n = BNB.Spell and BNB.Spell.ClearWords and BNB.Spell.ClearWords() or 0
            BNB:Print(string.format(L["DZ_MSG_SPELLWORDS_FMT"], n))
        end,
        CountLabel(function()
            return BNB.Spell and BNB.Spell.WordList and #BNB.Spell.WordList() or 0
        end, "DZ_COUNT_SPELLWORDS_ONE", "DZ_COUNT_SPELLWORDS_FMT"))
    y = y - SEC_GAP

    -- ── 7c. Delete All Text Shortcuts (ALL-578) ─────────────────────────────
    y = MakeRule(ct, y); y = y - 8
    y = MakeHeader(ct, y, L["DZ_SHORTCUTS_HDR"])
    y = MakeDesc(ct, y, L["DZ_SHORTCUTS_DESC"])
    y = MakeActionRow(ct, y,
        L["DZ_SHORTCUTS_BTN"], 170,
        L["DZ_CONFIRM_DELETE"], 160,
        function()
            local TS = BNB.TextShortcuts
            local n = TS and TS.DeleteAll and TS.DeleteAll() or 0
            BNB:Print(string.format(L["DZ_MSG_SHORTCUTS_FMT"], n))
        end,
        CountLabel(function()
            return BNB.TextShortcuts and #BNB.TextShortcuts.List() or 0
        end, "DZ_COUNT_SHORTCUTS_ONE", "DZ_COUNT_SHORTCUTS_FMT"))
    y = y - SEC_GAP

    -- ── 8. Delete All Notes ──────────────────────────────────────────────────
    y = MakeRule(ct, y); y = y - 8
    y = MakeHeader(ct, y, L["DZ_DELETEALL_HDR"])
    y = MakeDesc(ct, y, L["DZ_DELETEALL_DESC"])
    y = MakeActionRow(ct, y,
        L["DZ_DELETEALL_BTN"], 160,
        L["DZ_CONFIRM_DELETE_ALL"], 220,
        function()
            -- Close open stickies first, while their notes still exist: Close
            -- saves an inline edit and dismisses an alarm through the note
            local open = {}
            for id in pairs(BNB._stickyFrames or {}) do open[#open + 1] = id end
            for _, id in ipairs(open) do pcall(BNB.Sticky.Close, id) end
            local gone = {}
            for id in pairs(BNB.NotesDB().notes) do gone[#gone + 1] = id end
            -- Their automatic history goes too (ALL-466, Dukul's pick)
            for _, id in ipairs(gone) do BNB.HistoryForget(id) end
            BNB.NotesDB().notes     = {}
            BNB.NotesDB().noteOrder = {}
            -- Derived state that still pointed at the deleted notes (BUG-23)
            BNB.TagIndexRebuild()
            BNB._contextMatches = {}
            BNB.Editor.SetCurrent(nil)
            if BigNoteBoxDB then BigNoteBoxDB.selectedNoteID = nil end
            if BNB.LoadNoteInEditor then BNB.LoadNoteInEditor(nil) end
            BNB.SendMessage("NoteDeleted", gone, true)   -- the list follows
            BNB:Print(L["DZ_MSG_ALL_NOTES_DELETED"])
        end,
        CountLabel(function() local ndb = BNB.NotesDB(); return CountOf(ndb and ndb.notes) end,
            "DZ_COUNT_NOTES_ONE", "DZ_COUNT_NOTES_FMT"))
    y = y - SEC_GAP

    -- ── 9. Factory Reset ─────────────────────────────────────────────────────
    y = MakeRule(ct, y); y = y - 8
    y = MakeHeader(ct, y, L["DZ_FACTORY_HDR"])
    y = MakeDesc(ct, y, L["DZ_FACTORY_DESC"])
    y = MakeActionRow(ct, y,
        L["DZ_FACTORY_BTN"], 140,
        L["DZ_CONFIRM_FACTORY"], 220,
        function()
            -- An empty set with its tables, so the UI still open behind the
            -- popup reads no notes instead of erroring (ALL-284); the load
            -- after the reload fills in the rest (InitNotesDB)
            BNB.SetNotesDB({ notes = {}, noteOrder = {}, trash = {} })
            -- The history file's part for this notes set: automatic history
            -- and kept undo (ALL-466); in dev mode the real notes' stay
            BNB.HistoryWipeSet()
            if BNB.UndoKeepReset then BNB.UndoKeepReset(true) end
            BNB._contextMatches = {}
            BNB.Editor.SetCurrent(nil)
            if BNB.LoadNoteInEditor then pcall(BNB.LoadNoteInEditor, nil) end
            BigNoteBoxDB      = {}
            -- The reload is the popup's own click: straight from this confirm
            -- click it was blocked (ADDON_ACTION_BLOCKED, ALL-284, as ALL-252)
            StaticPopup_Show("BNB_FACTORY_RESET_DONE")
        end)
    if not StaticPopupDialogs["BNB_FACTORY_RESET_DONE"] then
        StaticPopupDialogs["BNB_FACTORY_RESET_DONE"] = {
            preferredIndex = 3,
            text    = L["DZ_FACTORY_RELOAD_TEXT"],
            button1 = L["CFG_RELOAD_NOW_BTN"],
            timeout = 0, whileDead = true, hideOnEscape = false,
            OnShow = function(self)
                self._bnbStrata = self:GetFrameStrata()
                self:SetFrameStrata(STRATA)
            end,
            OnHide = function(self)
                if self._bnbStrata then self:SetFrameStrata(self._bnbStrata); self._bnbStrata = nil end
            end,
            OnAccept = function() C_UI.Reload() end,
        }
    end
    y = y - PAD

    -- Finalise scroll child height
    local contentH = math.abs(y)
    ct:SetHeight(math.max(contentH, sf:GetHeight()))

    -- Show/hide scrollbar
    local bar = sf.ScrollBar
    C_Timer.After(0.05, function()
        local sfH = sf:GetHeight()
        ct:SetHeight(math.max(contentH, sfH))
        if bar then
            bar:SetAlpha(contentH > sfH + 2 and 1 or 0)
        end
    end)
end

-- ── Build the window (lazily, once) ──────────────────────────────────────────
local function BuildWindow()
    if _frame then return _frame end

    local f = BNB.CreateBackdropFrame("Frame", "BigNoteBoxDangerZoneFrame", UIParent)
    BNB.SetBackdrop(f,
        RED_BG_R, RED_BG_G, RED_BG_B, RED_BG_A,
        RED_BD_R, RED_BD_G, RED_BD_B, RED_BD_A)
    f:SetFrameStrata(STRATA)
    f:SetToplevel(true)
    f:SetSize(WIN_W, WIN_H)
    f:SetPoint("CENTER")
    f:SetMovable(true)
    f:SetClampedToScreen(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", function(self) self:StartMoving() end)
    f:SetScript("OnDragStop",  function(self) self:StopMovingOrSizing() end)

    -- Title bar strip
    local titleBar = CreateFrame("Frame", nil, f)
    titleBar:SetPoint("TOPLEFT",  f, "TOPLEFT",  4, -4)
    titleBar:SetPoint("TOPRIGHT", f, "TOPRIGHT", -4, -4)
    titleBar:SetHeight(TITLE_H)
    titleBar:EnableMouse(true)
    titleBar:RegisterForDrag("LeftButton")
    titleBar:SetScript("OnDragStart", function() f:StartMoving() end)
    titleBar:SetScript("OnDragStop",  function() f:StopMovingOrSizing() end)
    BNB.SetMoveCursor(titleBar)   -- ALL-95

    local titleTex = titleBar:CreateTexture(nil, "BACKGROUND")
    titleTex:SetAllPoints()
    titleTex:SetColorTexture(RED_STRIP_R, RED_STRIP_G, RED_STRIP_B, 1)

    local titleLbl = titleBar:CreateFontString(nil, "OVERLAY", "BNBFontNormalLarge")
    titleLbl:SetPoint("CENTER", titleBar, "CENTER", 0, 0)
    titleLbl:SetTextColor(1, 0.30, 0.30)
    titleLbl:SetText(L["DZ_WINDOW_TITLE"])

    -- X close button in title bar
    local xBtn = BNB.CreateIconButton(titleBar, 22, "close", { skin = false,
        onClick = function() DZ.Close() end })   -- ALL-314
    xBtn:SetPoint("RIGHT", titleBar, "RIGHT", -4, 0)

    -- Scroll area between title bar and close button
    local sf = BNB.CreateScrollFrame(nil, f)
    sf:SetPoint("TOPLEFT",     f, "TOPLEFT",   PAD, -(4 + TITLE_H + 8))
    sf:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -(PAD + 20), CLOSE_H + PAD)

    local bar = sf.ScrollBar
    if bar then bar:SetAlpha(0) end

    local ct = CreateFrame("Frame", nil, sf)
    ct:SetWidth(CW)
    ct:SetHeight(1)
    sf:SetScrollChild(ct)

    -- Fixed close button anchored to the bottom of the window
    local closeBtn = MakeRedButton(f, L["CLOSE"], WIN_W - PAD * 2, 26)
    closeBtn:SetPoint("BOTTOM", f, "BOTTOM", 0, PAD - 2)
    closeBtn:SetScript("OnClick", function() DZ.Close() end)

    -- ESC: handle via OnKeyDown so DZ.Close() runs (cleans up overlay + glow).
    -- Do NOT use UISpecialFrames — it calls Hide() directly, bypassing DZ.Close().
    BNB.AttachEscClose(f, function() DZ.Close() end)

    f._sf = sf
    f._ct = ct

    PopulateContent(ct, sf)

    f:Hide()
    _frame = f
    return f
end

-- ── Public: Open ─────────────────────────────────────────────────────────────
function DZ.Open()
    local f = BuildWindow()
    ShowOverlay()
    f:Show()
    f:Raise()
    StartGlow(f)
end

-- ── Public: Close ─────────────────────────────────────────────────────────────
function DZ.Close()
    HideOverlay()
    if _frame then
        StopGlow(_frame)
        _frame:Hide()
    end
end
