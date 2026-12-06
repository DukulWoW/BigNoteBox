-- BigNoteBox UI/FocusEditor.lua
-- Focus Mode: a stripped-down window showing only the current note's
-- title, timestamps, body, and Save button.
--
-- Fixed size: width matches ConfigWindow (480px), height matches MainWindow
-- default (640px). Not resizable — clean focused writing surface.
--
-- Opening: appears centred on the main window; main fades out, focus fades in.
-- Closing: main reappears exactly where focus is; focus fades out.

local BNB = BigNoteBox
local L   = BNB.L

local FOCUS_W   = 480   -- matches ConfigWindow width (CFG_W = 480)
local FOCUS_H   = 640   -- matches MainWindow DEFAULT_H
local PAD       = 8
local TSTAMP_H  = 16
local TOOLBAR_H = 36
-- The toolbar plus the status bar under it: the dates and counts moved from
-- under the title to the bottom, as in the editor and the Explorer view
-- (Dukul, 2026-10-28: "move the status bar to the bottom in focus mode too")
local FOOT_H    = TOOLBAR_H + BNB.STATUS_H
-- Content top under the ButtonFrameTemplate title bar (~22): 54 left an empty
-- band over the note's title (Dukul, 2026-10-30: more room for the note)
local TITLE_H   = 30
local FADE_TIME = 0.18  -- seconds for cross-fade

-- Fixed pixel offset for body scroll top anchor (relative to content top):
--   36px titleBg + 1px gap + 1px underline + 2px gap + 1px top row + 4px gap
-- (the top row is where the timestamp strip was, now 1 px: the bars hang off it)
local BODY_TOP_OFFSET = -(36 + 1 + 1 + 2 + 1 + 4)
local FOCUS_MARKUP_H = 28  -- height of the rich note markup toolbar in focus mode (= WYSIWYG_H)

-- Module-level refs (all set inside BuildFocusFrame)
local focusFrame
local focusTitleEb
local focusTitleBg
local focusTitleUl
local focusLangBadge    -- language shield at the right end of the title row
local focusTsStrip      -- created / edited, left in the status bar
local focusStatsStrip   -- char / word count, right in the status bar
local focusStatusBar    -- the status bar at the bottom (BNB.CreateStatusBar)
local focusTopRow       -- 1 px row under the title rule: the bars hang off it
local focusBodyScroll
local focusBodyEb
local focusSaveBtn
local focusSpinBtn      -- orbit toggle button (set in both builders)
local focusDirty = false
local focusMarkupBar    -- rich note markup toolbar
local focusWyBar        -- formatting toolbar, writing tools only (ALL-163)
local focusNoteID       -- the note loaded here (NoteDeleted closes without saving)

-- FadeTo and the skin-tinted overlay colour check are shared with WhatsNew/
-- FeatureList/SetupWizard/DangerZone in UI/GlowOverlay.lua (ALL-65.4).
local FadeTo = BNB.FadeTo

-- Dark overlay behind the focus frame (created once, lives on WorldFrame)
local focusOverlay

local _overlayColor = BNB.OverlayColor

local function GetFocusOverlay()
    if focusOverlay then return focusOverlay end
    local ov = CreateFrame("Frame", nil, WorldFrame)
    ov:SetAllPoints(UIParent)
    ov:SetFrameStrata("BACKGROUND")
    ov:SetFrameLevel(1)
    local tex = ov:CreateTexture(nil, "BACKGROUND")
    tex:SetAllPoints()
    tex:SetColorTexture(0, 0, 0, 1)
    ov._tex = tex
    ov:SetAlpha(0)
    ov:Hide()
    -- World event snow over the dark fill (ALL-585, UI/WorldEvents.lua):
    -- three times the flakes of the Reference Box, half as big again
    if BNB.AddFallingSnow then BNB.AddFallingSnow(ov, 3, 1.5) end
    -- Hide immediately on combat start
    local ef = CreateFrame("Frame")
    ef:RegisterEvent("PLAYER_REGEN_DISABLED")
    ef:SetScript("OnEvent", function()
        if ov:IsShown() then BNB.StopFade(ov); ov:Hide() end
    end)
    -- Register for skin color refresh
    if BNB.RegisterSkinBackdrop then
        BNB.RegisterSkinBackdrop(function()
            if ov:IsShown() then
                local r, g, b = _overlayColor()
                local db = BigNoteBoxDB
                local alpha = (db and db.focusOverlayAlpha) or BNB.DEFAULTS.focusOverlayAlpha
                ov._tex:SetColorTexture(r, g, b, alpha)
            end
        end)
    end
    focusOverlay = ov
    return ov
end

local function ShowFocusOverlay()
    local db    = BigNoteBoxDB
    local alpha = (db and db.focusOverlayAlpha) or BNB.DEFAULTS.focusOverlayAlpha
    if alpha <= 0 then return end
    local ov  = GetFocusOverlay()
    local r, g, b = _overlayColor()
    ov._tex:SetColorTexture(r, g, b, alpha)
    ov:Show()
    FadeTo(ov, 0, 1, 0.6)  -- fade the frame alpha in over 0.6s
end

--------------------------------------------------------------------------------
-- AFK OVERLAY
-- A second full-screen overlay that appears ON TOP of the focus overlay and
-- the focus frame when the player goes AFK during focus mode.
-- Protects OLED screens. 90% opacity black (or skin-tinted like focus overlay).
-- Triggered by PLAYER_FLAGS_CHANGED / UnitIsAFK("player").
--------------------------------------------------------------------------------
local _afkOverlay = nil
local HideAfkOverlay  -- forward declaration (defined below)

local function GetAfkOverlay()
    if _afkOverlay then return _afkOverlay end
    -- On WorldFrame like the focus overlay: a child of UIParent is invisible
    -- while "hide UI" has hidden it, which is when this overlay matters (BUG-10)
    local ov = CreateFrame("Frame", nil, WorldFrame)
    ov:SetAllPoints(UIParent)
    ov:SetFrameStrata("FULLSCREEN_DIALOG")
    ov:SetFrameLevel(200)
    local tex = ov:CreateTexture(nil, "BACKGROUND")
    tex:SetAllPoints()
    ov._tex = tex
    ov:Hide()

    -- Dismiss on mouse movement (uses frame fields so ShowAfkOverlay can reset them)
    ov:SetScript("OnUpdate", function(self)
        local x, y = GetCursorPosition()
        if self._lastX == nil then
            self._lastX, self._lastY = x, y
        elseif x ~= self._lastX or y ~= self._lastY then
            self._lastX, self._lastY = x, y
            HideAfkOverlay()
        end
    end)

    -- Dismiss on any keypress (ESC stays as overlay-only dismiss, propagates nothing)
    BNB.RegisterKeyboardFrame(ov)
    ov:EnableKeyboard(true)
    BNB.SetPropagate(ov, false)
    ov:SetScript("OnKeyDown", function(self, key)
        -- ESC: dismiss overlay only, do not close focus mode.
        -- Any other key: dismiss overlay and let the key through
        BNB.SetPropagate(self, key ~= "ESCAPE")
        HideAfkOverlay()
    end)

    _afkOverlay = ov
    return ov
end

local function ShowAfkOverlay()
    if not focusFrame or not focusFrame:IsShown() then return end
    local ov = GetAfkOverlay()
    local r, g, b = _overlayColor()
    ov._tex:SetColorTexture(r, g, b, 0.90)
    ov:SetAlpha(0)
    -- Reset cursor tracking so a stationary mouse doesn't dismiss immediately
    ov._lastX, ov._lastY = nil, nil
    ov:Show()
    FadeTo(ov, 0, 1, 3.0)
end

HideAfkOverlay = function()
    if not _afkOverlay or not _afkOverlay:IsShown() then return end
    FadeTo(_afkOverlay, _afkOverlay:GetAlpha(), 0, 0.5, function()
        if _afkOverlay then _afkOverlay:Hide() end
    end)
end

-- Hook PLAYER_FLAGS_CHANGED to show/hide the AFK overlay
local _afkEvt = CreateFrame("Frame")
_afkEvt:RegisterEvent("PLAYER_FLAGS_CHANGED")
_afkEvt:SetScript("OnEvent", function(_, event, unit)
    if event == "PLAYER_FLAGS_CHANGED" and unit == "player" then
        if not focusFrame or not focusFrame:IsShown() then return end
        if UnitIsAFK("player") then
            ShowAfkOverlay()
        else
            HideAfkOverlay()
        end
    end
end)

-- Public: gradual fade-out (called by FocusOrbit on movement start)
function BNB.FadeOutFocusOverlay(duration)
    if not focusOverlay or not focusOverlay:IsShown() then return end
    FadeTo(focusOverlay, focusOverlay:GetAlpha(), 0, duration or 1.0, function()
        if focusOverlay then focusOverlay:Hide() end
    end)
end

-- Public: gradual fade-in (called by FocusOrbit resume timer)
function BNB.FadeInFocusOverlay(duration)
    local db    = BigNoteBoxDB
    local alpha = (db and db.focusOverlayAlpha) or BNB.DEFAULTS.focusOverlayAlpha
    if alpha <= 0 then return end
    local ov  = GetFocusOverlay()
    local r, g, b = _overlayColor()
    ov._tex:SetColorTexture(r, g, b, alpha)
    ov:Show()
    FadeTo(ov, ov:GetAlpha(), 1, duration or 1.5)
end

--------------------------------------------------------------------------------


--------------------------------------------------------------------------------
-- TIMESTAMP FORMATTER
--------------------------------------------------------------------------------
-- One implementation, in UI/NoteEditor.lua (was a hardcoded duplicate, ALL-28)
--------------------------------------------------------------------------------
-- HELPERS
--------------------------------------------------------------------------------
local function UpdateFocusStats(text)
    if not focusStatsStrip then return end
    if not text then
        text = (focusBodyEb and not focusBodyEb._showingPlaceholder)
            and focusBodyEb:GetText() or ""
    end
    local chars = #text
    -- word count: split on whitespace sequences
    local words = 0
    for _ in text:gmatch("%S+") do words = words + 1 end
    focusStatsStrip:SetText(string.format(L["NE_STATS_FMT"], chars, words))
end

local SaveFocusNote   -- below; the autosave in UpdateFocusSaveBtn calls it

-- Runs after every Focus edit and save. The Save button follows the save mode
-- like the editor's action bar (ALL-226): shown only with "manual". In
-- automatic mode an edit schedules a save after the editor's idle delay, as
-- the main editor does: Focus mode saved only on Save or close before, and
-- the logout save reads the main editor, not this one.
-- The Reference Box and Tasks buttons, as on the editor's action bar (Dukul,
-- 2026-10-18): the box opens beside the Focus window (ALL-506). Packed from
-- the left after Save (which automatic saving hides); a button whose module
-- is off is hidden and closes its slot, as on the editor's bar.
local focusRefBtn, focusTaskBtn, focusBarPad
local function LayoutFocusBar()
    if not focusRefBtn then return end
    local x = focusBarPad + 6
    if focusSaveBtn and focusSaveBtn:IsShown() then x = x + 32 end
    local db = BigNoteBoxDB
    local shown = {
        { focusRefBtn,  not (db and db.referenceBoxEnabled == false) },
        { focusTaskBtn, BNB.TasksEnabled == nil or BNB.TasksEnabled() },
    }
    for _, e in ipairs(shown) do
        local b, on = e[1], e[2]
        b:SetShown(on)
        if on then
            b:ClearAllPoints()
            b:SetPoint("LEFT", b:GetParent(), "LEFT", x, 0)
            x = x + 32
        end
    end
end

local function FocusBarBtn(toolbar, icon, tip, onClick)
    local b = CreateFrame("Button", nil, toolbar)
    b:SetSize(26, 26)
    local tx = b:CreateTexture(nil, "ARTWORK"); tx:SetAllPoints()
    tx:SetTexture("Interface\\AddOns\\BigNoteBox\\Assets\\" .. BNB.AbIcon(icon))
    BNB.TintAbIcon(tx)
    local hi = b:CreateTexture(nil, "HIGHLIGHT"); hi:SetAllPoints()
    hi:SetColorTexture(1, 1, 1, 0.25)   -- as the Save button beside it
    b:SetScript("OnClick", onClick)
    b:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine(tip(), 1, 1, 1)
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    return b
end

local function BuildFocusBarBtns(toolbar, pad)
    focusRefBtn = FocusBarBtn(toolbar, "refbox", function() return L["NE_TOGGLE_REFBOX_TIP"] end, function()
        if BNB.ToggleReferenceBox then BNB.ToggleReferenceBox() end
    end)
    -- Adds a task and types it in the Reference Box; with the box module off
    -- it opens / closes the tasks view on a note with tasks (as the editor's)
    focusTaskBtn = FocusBarBtn(toolbar, "tasks", function()
        local id = BNB._currentNoteID
        local rbOff = BigNoteBoxDB and BigNoteBoxDB.referenceBoxEnabled == false
        if rbOff and id and BNB.Task and BNB.Task.HasTasks(id) then return L["NE_TOGGLE_TASKS_TIP"] end
        return L["NE_ADD_TASK_TIP"]
    end, function()
        if focusDirty then SaveFocusNote() end
        if BNB.OnTasksBarButton then BNB.OnTasksBarButton(BNB._currentNoteID) end
    end)
    focusBarPad = pad
    LayoutFocusBar()
end

local function UpdateFocusSaveBtn()
    if not focusSaveBtn then return end
    local auto = BNB.IsAutoSave()
    local en = focusDirty == true
    focusSaveBtn:SetShown(not auto)
    LayoutFocusBar()
    focusSaveBtn:SetEnabled(en)
    focusSaveBtn:SetAlpha(en and 1.0 or 0.4)
    if auto and en then
        local idle = (BigNoteBoxDB and BigNoteBoxDB.undoIdleDelay) or 0.8
        BNB.Debounce("focusAutoSave", idle, function()
            if focusDirty and BNB.IsFocusModeOpen and BNB.IsFocusModeOpen() then SaveFocusNote() end
        end)
    end
end

SaveFocusNote = function()
    local id = BNB._currentNoteID
    if not id then return end
    local title = (focusTitleEb and not focusTitleEb._showingPlaceholder)
        and focusTitleEb:GetText() or ""
    local body  = (focusBodyEb and not focusBodyEb._showingPlaceholder)
        and focusBodyEb:GetText() or ""
    BNB.UpdateNote(id, { title = title, body = body })
    if BNB._editorTitle then BNB._editorTitle:SetRealText(title) end
    if BNB._editorBody  then BNB._editorBody:SetRealText(body)   end
    focusDirty = false
    BNB.Editor.SetDirty(false)
    UpdateFocusSaveBtn()
    if BNB.UpdateSaveButtonState then BNB.UpdateSaveButtonState() end
    if BNB.RichPreviewFocus then BNB.RichPreviewFocus.Refresh() end
end

--------------------------------------------------------------------------------
-- FONT AND BARS
--------------------------------------------------------------------------------
-- Body and title font: the note's own font and size when set (Note Settings,
-- or the formatting toolbar since ALL-163; the main editor already used the
-- note's size), else the global ones
local function ApplyFocusFont(note)
    if not note then return end
    -- Body: the note's font and size through a font family (Korean / Chinese
    -- draw, changes show, ALL-619); Focus mode has never taken the outline
    -- or alignment. Title: the card's bold file.
    if focusBodyEb then BNB.ApplyNoteFont(focusBodyEb, note, false) end
    if focusTitleEb then
        local bold = BNB.ResolveFontDef(note.fontOverride).bold
        pcall(function() focusTitleEb:SetFont(bold, BNB.FontPx(bold, 20), "") end)
    end
end

-- Under the title rule: the formatting toolbar (Settings > Notes,
-- focusWysiwygBar, ALL-163), then the rich markup bar, then the body
local function LayoutFocusBars(note)
    local isRich = note and BNB.AdvancedMode and BNB.AdvancedMode.IsRich(note)
    local wy = note and focusWyBar and not (BigNoteBoxDB and BigNoteBoxDB.focusWysiwygBar == false)
    if focusWyBar then
        if wy then focusWyBar:Show() else focusWyBar:Hide() end
        -- No top line: the title's rule is right above it since the dates
        -- moved to the status bar (ALL-611), as in the editor's UpdateBodyTopAnchor
        if focusWyBar._sepT then focusWyBar._sepT:Hide() end
    end
    local off = BODY_TOP_OFFSET
    if wy then off = off - focusWyBar:GetHeight() - 2 end
    if focusMarkupBar then
        local above = wy and focusWyBar or focusTopRow
        focusMarkupBar:ClearAllPoints()
        focusMarkupBar:SetPoint("TOPLEFT",  above, "BOTTOMLEFT",  0, -2)
        focusMarkupBar:SetPoint("TOPRIGHT", above, "BOTTOMRIGHT", 0, -2)
        if isRich then
            focusMarkupBar:Show()
            off = off - FOCUS_MARKUP_H - 2
        else
            focusMarkupBar:Hide()
        end
    end
    -- Find and replace (ALL-582): a row of its own under the bars while open
    local frow = BNB.FindReplace and BNB.FindReplace.RowOf("focus")
    if frow and frow:IsShown() then
        local above = (isRich and focusMarkupBar) or (wy and focusWyBar) or focusTopRow
        frow:ClearAllPoints()
        frow:SetPoint("TOPLEFT",  above, "BOTTOMLEFT",  0, -2)
        frow:SetPoint("TOPRIGHT", above, "BOTTOMRIGHT", 0, -2)
        off = off - frow:GetHeight() - 2
    end
    if focusBodyScroll then
        local pt, rel, rp, xo = focusBodyScroll:GetPoint(1)
        if pt and rel then focusBodyScroll:SetPoint(pt, rel, rp, xo, off) end
    end
end

-- Settings > Notes > "Show formatting toolbar in focus mode editor"
function BNB.ApplyFocusWysiwygBar()
    if focusFrame and focusFrame:IsShown() then
        LayoutFocusBars(BNB._currentNoteID and BNB.GetNote(BNB._currentNoteID))
    end
end

--------------------------------------------------------------------------------
-- LOAD NOTE INTO FOCUS FRAME
-- Defers SetText one tick so ScrollFrame OnSizeChanged has fired and
-- eb:SetWidth is non-zero before GrowToContent runs.
--------------------------------------------------------------------------------
local function LoadNoteInFocus(id)
    local note = id and BNB.GetNote(id)
    focusNoteID = note and id or nil

    if not note then
        if focusTitleBg    then focusTitleBg:Hide()    end
        if focusTitleUl    then focusTitleUl:Hide()    end
        if focusTsStrip    then focusTsStrip:Hide()    end
        if focusStatsStrip then focusStatsStrip:Hide() end
        if focusStatusBar  then focusStatusBar:Hide()  end
        if focusBodyScroll then focusBodyScroll:Hide() end
        if focusMarkupBar  then focusMarkupBar:Hide()  end
        if focusWyBar      then focusWyBar:Hide()      end
        focusDirty = false
        UpdateFocusSaveBtn()
        return
    end

    if focusTitleBg    then focusTitleBg:Show()    end
    if focusTitleUl    then focusTitleUl:Show()    end
    if focusTsStrip    then focusTsStrip:Show()    end
    if focusStatsStrip then focusStatsStrip:Show() end
    if focusStatusBar  then focusStatusBar:Show()  end
    if focusBodyScroll then focusBodyScroll:Show() end

    -- Formatting toolbar, markup bar and body offset; then the note's font
    LayoutFocusBars(note)
    ApplyFocusFont(note)
    if BNB._refreshWysiwygFont then BNB._refreshWysiwygFont() end
    if BNB._refreshUndoButtons then BNB._refreshUndoButtons() end

    -- Timestamps can be set immediately
    if focusTsStrip then
        local cr = note.created and string.format(L["NE_CREATED_FMT"], BNB.FmtTime(note.created)) or ""
        local up = note.updated and string.format(L["NE_TS_SEP_EDITED_FMT"], BNB.FmtTime(note.updated)) or ""
        focusTsStrip:SetText(cr .. up)
    end

    -- Defer text by one tick: ScrollFrame needs OnSizeChanged to fire so
    -- eb:SetWidth is valid before SetText triggers GrowToContent.
    C_Timer.After(0, function()
        if not focusFrame or not focusFrame:IsShown() then return end
        if focusTitleEb then
            focusTitleEb:SetRealColor(note.titleColor)   -- ALL-260
            focusTitleEb:SetRealText(note.title or "")
        end
        if focusBodyEb  then
            focusBodyEb:SetRealText(note.body or "")
            if focusBodyScroll then
                focusBodyScroll:SetVerticalScroll(0)
                if focusBodyScroll.UpdateScrollbar then
                    focusBodyScroll:UpdateScrollbar()
                end
            end
        end
        UpdateFocusStats(note.body or "")
        focusDirty = false
        UpdateFocusSaveBtn()
    end)
end

--------------------------------------------------------------------------------
-- PUBLIC: refresh font when global setting changes
--------------------------------------------------------------------------------
function BNB.RefreshFocusFont()
    if not focusFrame or not focusFrame:IsShown() then return end
    local id = BNB._currentNoteID
    ApplyFocusFont(id and BNB.GetNote(id))
end

--------------------------------------------------------------------------------
-- PUBLIC: refresh spin button texture when orbit state changes externally
--------------------------------------------------------------------------------
function BNB.UpdateFocusSpinBtn(enabled)
    if not focusSpinBtn then return end
    focusSpinBtn:SetSymbol(enabled and "spinon" or "spinoff")
end

-- Spin (orbit) toggle, an icon button left of the close X in both builders
-- (the Restore button there went with ALL-353: X and ESC already return to
-- the main window). skin: true in the skin builder, false in the normal one.
local function MakeFocusSpinBtn(parent, closeBtn, skin)
    local db   = BigNoteBoxDB
    local isOn = db and db.focusOrbitEnabled ~= false
    local sb = BNB.CreateIconButton(parent, 18, isOn and "spinon" or "spinoff", { skin = skin,
        tip = function()
            local d = BigNoteBoxDB
            return (d and d.focusOrbitEnabled ~= false)
                and L["CFG_FOCUS_ORBIT_TIP_OFF"] or L["CFG_FOCUS_ORBIT_TIP_ON"]
        end,
        onClick = function() if BNB.FocusOrbit then BNB.FocusOrbit.Toggle() end end })
    sb:SetPoint("RIGHT", closeBtn, "LEFT", -4, 0)
    focusSpinBtn = sb
    return sb
end

--------------------------------------------------------------------------------
-- FOCUS MARKUP BAR  (shared by normal and skin builders)
-- Targets focusBodyEb for tag insertion. Shows only for rich notes.
--------------------------------------------------------------------------------
local function FocusInsertTagPair(open, close)
    local eb = focusBodyEb
    if not eb then return end
    eb:SetFocus()
    local before = eb:GetText() or ""
    eb:Insert("")
    local after  = eb:GetText() or ""
    local curStart = eb:GetCursorPosition() or 0
    if #after < #before then
        local selected = before:sub(curStart + 1, curStart + (#before - #after))
        eb:Insert(open .. selected .. close)
        eb:SetCursorPosition(curStart + #open + #selected + #close)
    else
        eb:Insert(open .. close)
        eb:SetCursorPosition(curStart + #open)
    end
    focusDirty = true; BNB.Editor.SetDirty(true); UpdateFocusSaveBtn()
end

local function FocusInsertTag(tag)
    local eb = focusBodyEb
    if not eb then return end
    eb:SetFocus()
    eb:Insert("")
    local cursor = eb:GetCursorPosition() or 0
    eb:Insert(tag)
    eb:SetCursorPosition(cursor + #tag)
    focusDirty = true; BNB.Editor.SetDirty(true); UpdateFocusSaveBtn()
end

--------------------------------------------------------------------------------
-- FORMATTING TOOLBAR AND RIGHT-CLICK MENU (ALL-163)
--------------------------------------------------------------------------------
-- The main editor's toolbar builder (UI/WysiwygBar.lua) on this body:
-- writing tools only (Dukul), pickers on BNB.ContextMenu (UIParent is hidden)
local FOCUS_WY_CTX = {
    body      = function() return focusBodyEb end,
    timers    = function()
        BNB._focusUndoTimers = BNB._focusUndoTimers or {}
        BNB._focusUndoForced = BNB._focusUndoForced or {}
        return BNB._focusUndoTimers, BNB._focusUndoForced
    end,
    markDirty = function()
        focusDirty = true; BNB.Editor.SetDirty(true); UpdateFocusSaveBtn()
        UpdateFocusStats()
        if BNB.RichPreviewFocus and BNB.RichPreviewFocus.ScheduleRefresh then
            BNB.RichPreviewFocus.ScheduleRefresh()
        end
    end,
    applyFont   = function(note) ApplyFocusFont(note) end,
    writingOnly = true,
    ownMenus    = true,
    twoRows     = true,   -- font, size and bullet list on a second row (2026-10-30)
}

local function BuildFocusWysiwygBar(parent, anchorBelow)
    if not BNB._BuildWysiwygBar then return end
    focusWyBar = BNB._BuildWysiwygBar(parent, anchorBelow, FOCUS_WY_CTX)
    focusWyBar:Hide()   -- LayoutFocusBars shows it
end

-- Right-click in the body: the note list's menu for this note, then Close
-- Focus Mode under a divider. Owned by the Focus window, so closing it
-- closes the menu.
local function OpenFocusMenu()
    local id = BNB._currentNoteID
    if not (id and focusFrame and BNB.ShowNoteContextMenu) then return end
    BNB.ShowNoteContextMenu(focusFrame, id, nil, nil, function(root)
        root:CreateButton(L["FE_CTX_CLOSE_FOCUS"], function() BNB.CloseFocusMode() end,
            { icon = "focus-mode" })
    end)
end

local function WireFocusMenu(eb, sf)
    local function Up(_, btn) if btn == "RightButton" then OpenFocusMenu() end end
    eb:HookScript("OnMouseUp", Up)
    sf:HookScript("OnMouseUp", Up)
end

-- The note in Focus mode deleted (its menu can do that): close without
-- saving, or the save would land on whatever note is current by then
BNB.RegisterMessage("FocusEditor", "NoteDeleted", function(_, ids)
    if not (focusNoteID and focusFrame and focusFrame:IsShown()) then return end
    for _, id in ipairs(ids or {}) do
        if id == focusNoteID then
            focusDirty = false
            BNB.CloseFocusMode()
            return
        end
    end
end)

local function BuildFocusMarkupBar(parent, anchorBelow)
    local bar = CreateFrame("Frame", nil, parent)
    bar:SetPoint("TOPLEFT",  anchorBelow, "BOTTOMLEFT",  0, -2)
    bar:SetPoint("TOPRIGHT", anchorBelow, "BOTTOMRIGHT", 0, -2)
    bar:SetHeight(FOCUS_MARKUP_H)

    -- The editor's one rule (ALL-246 / ALL-262): grey, skin-tinted in skin mode
    local sep = BNB.CreateNoteRule(bar)
    sep:SetPoint("BOTTOMLEFT",  bar, "BOTTOMLEFT",  0, 0)
    sep:SetPoint("BOTTOMRIGHT", bar, "BOTTOMRIGHT", 0, 0)

    local MkBtn, Divider = BNB.MakeToolbarFactory(bar, 4)

    -- Icons: Dukul's tb-rich-* art (ALL-487): the pilcrow = {p}, "pl" = {p:l}
    MkBtn("h1", L["FE_MK_H1"], function() FocusInsertTagPair("{h1}", "{/h1}") end)
    MkBtn("h2", L["FE_MK_H2"], function() FocusInsertTagPair("{h2}", "{/h2}") end)
    MkBtn("h3", L["FE_MK_H3"], function() FocusInsertTagPair("{h3}", "{/h3}") end)
    Divider()
    MkBtn("tb-underline", L["FE_MK_U"], function() FocusInsertTagPair("{u}", "{/u}") end)
    MkBtn("tb-strike",    L["FE_MK_S"], function() FocusInsertTagPair("{s}", "{/s}") end)
    Divider()
    MkBtn("p",  L["FE_MK_P"],  function() FocusInsertTagPair("{p}", "{/p}") end)
    MkBtn("pl", L["FE_MK_PL"], function() FocusInsertTagPair("{p:l}", "{/p}") end)
    MkBtn("pc", L["FE_MK_PC"], function() FocusInsertTagPair("{p:c}", "{/p}") end)
    MkBtn("pr", L["FE_MK_PR"], function() FocusInsertTagPair("{p:r}", "{/p}") end)
    MkBtn("br", L["FE_MK_BR"], function() FocusInsertTag("{br}") end)
    Divider()
    -- Color picker state for Col button
    local _fColActive = false
    local _fColCancelled = false
    local _fColR, _fColG, _fColB = 1, 1, 1
    local _fColHooked = false
    local _fColSeat              -- ColorPickerFrame's parent / strata / scale before Col

    MkBtn("color", L["FE_MK_COL"],  function()
        if not focusBodyEb then return end
        _fColActive = true
        _fColCancelled = false
        _fColR, _fColG, _fColB = 1, 1, 1
        if ColorPickerFrame.SetupColorPickerAndShow then
            ColorPickerFrame:SetupColorPickerAndShow({
                swatchFunc = function()
                    _fColR, _fColG, _fColB = ColorPickerFrame:GetColorRGB()
                end,
                cancelFunc = function() _fColCancelled = true end,
                hasOpacity = false, r = 1, g = 1, b = 1,
            })
            -- Over the Focus window, on WorldFrame while "hide UI" hides
            -- UIParent; put back as it was when it closes (ALL-251)
            _fColSeat = { ColorPickerFrame:GetParent(), ColorPickerFrame:GetFrameStrata(),
                ColorPickerFrame:GetScale() }
            BNB.SeatWindow(ColorPickerFrame, _fColSeat[2])
            ColorPickerFrame:Raise()
            if not _fColHooked then
                _fColHooked = true
                ColorPickerFrame:HookScript("OnHide", function(self)
                    if not _fColActive then return end
                    _fColActive = false
                    if _fColSeat then
                        self:SetParent(_fColSeat[1])
                        self:SetFrameStrata(_fColSeat[2])
                        self:SetScale(_fColSeat[3])
                        _fColSeat = nil
                    end
                    if _fColCancelled then return end
                    local hex = string.format("%02x%02x%02x",
                        math.floor(_fColR * 255 + 0.5),
                        math.floor(_fColG * 255 + 0.5),
                        math.floor(_fColB * 255 + 0.5))
                    FocusInsertTagPair("{col:" .. hex .. "}", "{/col}")
                end)
            end
        end
    end)
    MkBtn("link", L["FE_MK_LNK"], function() BNB.OpenLnkDialog(FocusInsertTag, BNB.PeekSelection(focusBodyEb, true)) end)
    MkBtn("ico", L["FE_MK_ICO"],  function() BNB.OpenIcoDialog(FocusInsertTag) end)
    MkBtn("img", L["FE_MK_IMG"],  function() BNB.OpenImgDialog(FocusInsertTag) end)
    MkBtn("tb-rich-divider", L["NE_INSERT_DIVIDER_TIP"], function(self)
        BNB.ToggleDividerMenu(self, function() return focusBodyEb end, FocusInsertTag)
    end)

    -- Live Preview toggle, as on the main markup bar (ALL-487)
    local previewBtn = BNB.CreatePreviewButton(bar, "markupPreviewFocus", 4)
    previewBtn:SetScript("OnClick", function()
        if BNB.RichPreviewFocus then
            BNB.RichPreviewFocus.Toggle(focusFrame)
        end
    end)
    BNB._focusMarkupPreviewBtn = previewBtn

    bar:Hide()
    focusMarkupBar = bar
    return bar
end

-- The status bar at the bottom of the window, the editor's (UI/NoteEditor.lua):
-- created / edited on the left, the counts on the right, the full dates and
-- zone on hover. Both builders call it; returns the 1 px row under the title
-- rule that the formatting and markup bars hang off.
local function BuildFocusStatus(f, pad, content, underline)
    local topRow = CreateFrame("Frame", nil, content)
    topRow:SetPoint("TOPLEFT",  underline, "BOTTOMLEFT",  2, -2)
    topRow:SetPoint("TOPRIGHT", underline, "BOTTOMRIGHT", -2, -2)
    topRow:SetHeight(1)
    focusTopRow = topRow

    -- Focus mode is not resizable: no grip room at the right end
    local status = BNB.CreateStatusBar(f, pad)
    focusStatusBar = status

    local tsStrip = status:CreateFontString(nil, "OVERLAY", "BNBFontNormalSmall")
    tsStrip:SetPoint("LEFT",  status, "LEFT",  pad, 0)
    tsStrip:SetPoint("RIGHT", status, "RIGHT", -pad, 0)
    tsStrip:SetHeight(TSTAMP_H)
    tsStrip:SetJustifyH("LEFT")
    tsStrip:SetWordWrap(false)
    tsStrip:SetText("")
    BNB.SetTextWhite(tsStrip, 0.75)
    focusTsStrip = tsStrip

    local statsStrip = status:CreateFontString(nil, "OVERLAY", "BNBFontNormalSmall")
    statsStrip:SetPoint("LEFT",  status, "LEFT",  pad, 0)
    statsStrip:SetPoint("RIGHT", status, "RIGHT", -pad, 0)
    statsStrip:SetHeight(TSTAMP_H)
    statsStrip:SetJustifyH("RIGHT")
    statsStrip:SetWordWrap(false)
    statsStrip:SetText("")
    BNB.SetTextWhite(statsStrip, 0.75)
    focusStatsStrip = statsStrip

    local hover = CreateFrame("Frame", nil, status)
    hover:SetAllPoints(status)
    hover:EnableMouse(true)
    hover:SetScript("OnEnter", BNB.ShowNoteStatusTip)
    hover:SetScript("OnLeave", function() GameTooltip:Hide() end)
    return topRow
end

--------------------------------------------------------------------------------
-- BUILD FOCUS FRAME  (NORMAL VERSION -- ButtonFrameTemplate)
--------------------------------------------------------------------------------
-- The language shield at the right end of the title row (Dukul, 2026-10-30,
-- as the main editor's): Korean / Chinese / Japanese text. Built by both
-- frame builders; shown by BNB.RefreshFocusLangBadge (ApplyNoteFont)
local FOCUS_LANG_SIZE = 22
local FOCUS_LANG_SHIELD = { ko = "shield-ko", cn = "shield-cn", ja = "shield-ja", ua = "shield-ua", gr = "shield-gr" }
local FOCUS_LANG_KEY = { ko = "NE_LANG_BADGE_KOREAN", cn = "NE_LANG_BADGE_CHINESE", ja = "NE_LANG_BADGE_JAPANESE",
    ua = "NE_LANG_BADGE_CYRILLIC", gr = "NE_LANG_BADGE_GREEK" }
local function BuildFocusLangBadge(titleBg, titleEb)
    local b = CreateFrame("Frame", nil, titleBg)
    b:SetSize(FOCUS_LANG_SIZE, FOCUS_LANG_SIZE)
    b:SetPoint("RIGHT", titleBg, "RIGHT", -6, 0)
    b:SetFrameLevel(titleEb:GetFrameLevel() + 1)
    b._tx = b:CreateTexture(nil, "ARTWORK")
    b._tx:SetAllPoints()
    b._titleEb, b._titleBg = titleEb, titleBg
    b:EnableMouse(true)
    b:SetScript("OnEnter", function(self)
        local spell = self._code and self._code:match("^spell:(.+)")
        if spell and BNB.Spell then   -- the spelling shield (main editor's)
            GameTooltip:SetOwner(self, "ANCHOR_BOTTOMLEFT")
            GameTooltip:AddLine(string.format(L["NT_SPELL_LANG_FMT"], BNB.Spell.LangName(spell)), 1, 1, 1)
            GameTooltip:AddLine(L["NE_SPELL_BADGE_TIP"], 0.7, 0.7, 0.7, true)
            GameTooltip:Show()
            return
        end
        local key = FOCUS_LANG_KEY[self._code]
        if not key then return end
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOMLEFT")
        GameTooltip:AddLine(L[key], 1, 1, 1)
        GameTooltip:AddLine(L["NE_LANG_BADGE_TIP"], 0.7, 0.7, 0.7, true)
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    b:Hide()
    focusLangBadge = b
end

-- text = what the body holds (typing) or the saved body
function BNB.RefreshFocusLangBadge(text)
    local b = focusLangBadge
    if not b then return end
    local code = BNB.TextShield and BNB.TextShield(text)
    local file = code and FOCUS_LANG_SHIELD[code]
    -- No script shield: the spelling one (BNB.RefreshEditorLangBadge)
    if not code and BNB.Spell and BNB.Spell.TitleShield then
        local sl, sf = BNB.Spell.TitleShield(BNB._currentNoteID)
        if sl then code, file = "spell:" .. sl, sf end
    end
    if code == b._code and b:IsShown() == (code ~= nil) then return end
    b._code = code
    if code then
        b._tx:SetTexture("Interface\\AddOns\\BigNoteBox\\Assets\\Flags\\" .. file)
    end
    b:SetShown(code ~= nil)
    -- The title's right edge moves clear of the shield
    b._titleEb:SetPoint("BOTTOMRIGHT", b._titleBg, "BOTTOMRIGHT",
        code and -(FOCUS_LANG_SIZE + 12) or -6, 0)
end

local function BuildFocusFrame()
    if focusFrame then return end

    local f = CreateFrame("Frame", "BigNoteBoxFocusFrame", WorldFrame, "ButtonFrameTemplate")
    f:SetSize(FOCUS_W, FOCUS_H)
    f:SetPoint("CENTER")
    f:SetToplevel(true)
    f:SetFrameStrata("FULLSCREEN_DIALOG")
    f:EnableMouse(true)
    f:SetMovable(true)
    f:SetResizable(false)
    f:SetClampedToScreen(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", function(self) self:StartMoving() end)
    f:SetScript("OnDragStop",  function(self) self:StopMovingOrSizing() end)

    ButtonFrameTemplate_HidePortrait(f)
    ButtonFrameTemplate_HideButtonBar(f)
    if f.Inset then f.Inset:Hide() end
    BNB.SeatChrome(f)   -- FOR-05: Forever border offset (UI/Chrome.lua)
    BNB.DressWindow(f)  -- normal-mode theme (ALL-647 S2); may replace f.CloseButton
    f._forGlow = BNB.AddForeverGlow(f, f.Bg)   -- Forever: glow over the wood grain
    f:SetAlpha(0.95)
    f:SetTitle(L["FOCUS_MODE_TITLE"])

    if f.CloseButton then
        f.CloseButton:SetScript("OnClick", function() BNB.CloseFocusMode() end)   -- ALL-96: same as ESC
        f.CloseButton._tip = L["FOCUS_RESTORE_TIP"]   -- ALL-314: our icon button shows it on hover
    end

    -- Spin (orbit) toggle button, left of the close X
    do
        local sb = MakeFocusSpinBtn(f, f.CloseButton, false)
        sb:SetFrameLevel(f.CloseButton:GetFrameLevel())
    end

    local content = CreateFrame("Frame", nil, f)
    content:SetPoint("TOPLEFT",     f, "TOPLEFT",     PAD, -TITLE_H)
    content:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -PAD, FOOT_H)

    local titleBg = BNB.CreateBackdropFrame("Frame", nil, content)
    titleBg:SetPoint("TOPLEFT",  content, "TOPLEFT",  0, 0)
    titleBg:SetPoint("TOPRIGHT", content, "TOPRIGHT", 0, 0)
    titleBg:SetHeight(36)
    BNB.SetBackdrop(titleBg, 0.06, 0.06, 0.09, 0, 0.30, 0.30, 0.32, 0)
    focusTitleBg = titleBg

    local titleEb = CreateFrame("EditBox", nil, titleBg)
    titleEb:SetPoint("TOPLEFT",     titleBg, "TOPLEFT",     6, 0)
    titleEb:SetPoint("BOTTOMRIGHT", titleBg, "BOTTOMRIGHT", -6, 0)
    local boldPath = BNB.GetBoldFont and BNB.GetBoldFont()
    if boldPath then
        pcall(function() titleEb:SetFont(boldPath, BNB.FontPx(boldPath, 20), "") end)
    else
        local font, _, flags = GameFontNormalHuge:GetFont()
        if font then titleEb:SetFont(font, 20, flags or "")
        else titleEb:SetFontObject("BNBFontNormalLarge") end
    end
    titleEb:SetAutoFocus(false)
    titleEb:SetMaxLetters(200)
    titleEb:SetTextInsets(2, 2, 2, 2)
    titleEb:SetScript("OnEditFocusGained", function()
        if titleBg.SetBackdropColor then
            titleBg:SetBackdropColor(0.06, 0.06, 0.09, 0.85)
            titleBg:SetBackdropBorderColor(0.35, 0.35, 0.38, 1)
        end
    end)
    titleEb:SetScript("OnEditFocusLost", function()
        if titleBg.SetBackdropColor then
            titleBg:SetBackdropColor(0.06, 0.06, 0.09, 0)
            titleBg:SetBackdropBorderColor(0.30, 0.30, 0.32, 0)
        end
    end)
    BNB.AddPlaceholder(titleEb, L["NOTE_TITLE_HINT"], 0.35, 0.35, 0.35)
    titleEb:SetScript("OnEscapePressed", function(self)
        self:ClearFocus(); BNB.CloseFocusMode()
    end)
    titleEb:SetScript("OnEnterPressed", function(self)
        self:ClearFocus()
        if focusBodyEb then focusBodyEb:SetFocus() end
    end)
    titleEb:SetScript("OnTextChanged", function(self, userInput)
        if userInput and not self._showingPlaceholder then
            focusDirty = true; BNB.Editor.SetDirty(true); UpdateFocusSaveBtn()
        end
    end)
    focusTitleEb = titleEb
    BuildFocusLangBadge(titleBg, titleEb)

    local underline = BNB.CreateNoteRule(content)   -- as the editor's (ALL-262)
    underline:SetPoint("TOPLEFT",  titleBg, "BOTTOMLEFT",  0, -1)
    underline:SetPoint("TOPRIGHT", titleBg, "BOTTOMRIGHT", 0, -1)
    focusTitleUl = underline

    -- Status bar at the bottom; the formatting toolbar (ALL-163) and the
    -- markup bar for rich notes hang under the title rule, LayoutFocusBars
    -- stacks them per note
    local topRow = BuildFocusStatus(f, PAD, content, underline)
    BuildFocusWysiwygBar(content, topRow)
    BuildFocusMarkupBar(content, topRow)

    local bodyPath, bodySize
    if BNB.GetBodyFont then bodyPath, bodySize = BNB.GetBodyFont() end
    bodySize = bodySize or (BigNoteBoxDB and BigNoteBoxDB.fontSize) or BNB.DEFAULTS.fontSize

    local sf, eb = BNB.CreateScrolledEditBox("BigNoteBoxFocusBodyScroll", content, bodySize)
    if bodyPath then pcall(function() eb:SetFont(bodyPath, BNB.FontPx(bodyPath, bodySize), "") end) end

    sf:SetPoint("TOPLEFT",     content, "TOPLEFT",     0, BODY_TOP_OFFSET)
    sf:SetPoint("BOTTOMRIGHT", content, "BOTTOMRIGHT", -20, 0)

    BNB.AddPlaceholder(eb, L["NOTE_BODY_HINT"], 0.35, 0.35, 0.35)
    eb:SetScript("OnEscapePressed", function(self)
        self:ClearFocus(); BNB.CloseFocusMode()
    end)
    eb:SetScript("OnTextChanged", function(self, userInput)
        if userInput and not self._showingPlaceholder then
            focusDirty = true; BNB.Editor.SetDirty(true); UpdateFocusSaveBtn()
            if sf.UpdateScrollbar then sf:UpdateScrollbar() end
            UpdateFocusStats(self:GetText())
            -- Notify focus live preview
            if BNB.RichPreviewFocus and BNB.RichPreviewFocus.ScheduleRefresh then
                BNB.RichPreviewFocus.ScheduleRefresh()
            end
            local id = BNB._currentNoteID
            if id and not BNB._undoActive then
                local idleDelay = (BigNoteBoxDB and BigNoteBoxDB.undoIdleDelay)     or 0.8
                local forcedInt = (BigNoteBoxDB and BigNoteBoxDB.undoForcedInterval) or BNB.DEFAULTS.undoForcedInterval
                if not BNB._focusUndoTimers  then BNB._focusUndoTimers  = {} end
                if not BNB._focusUndoForced  then BNB._focusUndoForced  = {} end
                local ft = BNB._focusUndoTimers
                local ff = BNB._focusUndoForced
                if not BNB._undoSnap[id] or BNB._undoStack[id] == nil then
                    BNB.UndoPush(id, self:GetText() or "", self:GetCursorPosition() or 0)
                    if BNB._refreshUndoButtons then BNB._refreshUndoButtons() end
                else
                    if ft[id] then ft[id]:Cancel(); ft[id] = nil end
                    ft[id] = C_Timer.NewTimer(idleDelay, function()
                        ft[id] = nil
                        if ff[id] then ff[id]:Cancel(); ff[id] = nil end
                        if not BNB._undoActive then
                            BNB.UndoPush(id, self:GetText() or "", self:GetCursorPosition() or 0)
                            if BNB._refreshUndoButtons then BNB._refreshUndoButtons() end
                        end
                    end)
                    if not ff[id] then
                        ff[id] = C_Timer.NewTimer(forcedInt, function()
                            ff[id] = nil
                            if ft[id] then ft[id]:Cancel(); ft[id] = nil end
                            if not BNB._undoActive then
                                BNB.UndoPush(id, self:GetText() or "", self:GetCursorPosition() or 0)
                                if BNB._refreshUndoButtons then BNB._refreshUndoButtons() end
                            end
                        end)
                    end
                end
            end
        end
    end)
    -- {{date}} and the other snapshot tokens expand as typed (ALL-481)
    if BNB.Tokens then BNB.Tokens.WireExpand(eb, function() return BNB._currentNoteID end, function() return BNB.Tokens.NotePlain(BNB._currentNoteID) end) end

    eb:SetScript("OnKeyDown", function(self, key)
        local ctrl  = IsControlKeyDown()
        local shift = IsShiftKeyDown()
        if ctrl and key == "Z" and not shift then
            BNB.SetPropagate(self, false)
            local id = BNB._currentNoteID
            if id and BNB.UndoCanUndo(id) then
                local ft = BNB._focusUndoTimers
                local ff = BNB._focusUndoForced
                if ft and ft[id] then ft[id]:Cancel(); ft[id] = nil end
                if ff and ff[id] then ff[id]:Cancel(); ff[id] = nil end
                BNB._undoActive = true
                local text, cursor = BNB.UndoStep(id)
                if text then
                    self:SetText(text)
                    C_Timer.After(0, function() self:SetCursorPosition(cursor or 0) end)
                    focusDirty = true; BNB.Editor.SetDirty(true); UpdateFocusSaveBtn()
                end
                BNB._undoActive = false
                if BNB._refreshUndoButtons then BNB._refreshUndoButtons() end
            end
        elseif ctrl and ((key == "Z" and shift) or key == "Y") then
            BNB.SetPropagate(self, false)
            local id = BNB._currentNoteID
            if id and BNB.UndoCanRedo(id) then
                local ft = BNB._focusUndoTimers
                local ff = BNB._focusUndoForced
                if ft and ft[id] then ft[id]:Cancel(); ft[id] = nil end
                if ff and ff[id] then ff[id]:Cancel(); ff[id] = nil end
                BNB._undoActive = true
                local text, cursor = BNB.RedoStep(id)
                if text then
                    self:SetText(text)
                    C_Timer.After(0, function() self:SetCursorPosition(cursor or 0) end)
                    focusDirty = true; BNB.Editor.SetDirty(true); UpdateFocusSaveBtn()
                end
                BNB._undoActive = false
                if BNB._refreshUndoButtons then BNB._refreshUndoButtons() end
            end
        end
    end)
    -- Typing {{ lists the tokens (ALL-481 S4), after the key scripts above
    if BNB.Tokens then
        BNB.Tokens.WireAutocomplete(eb, function() return BNB._currentNoteID end,
            function() FOCUS_WY_CTX.markDirty() end)
    end

    focusBodyScroll = sf
    focusBodyEb     = eb
    BNB._focusEditorBody = eb
    WireFocusMenu(eb, sf)

    if BNB.WireDropTarget       then BNB.WireDropTarget(eb, nil, function() return focusNoteID end) end
    if BNB.WireInsertInfoTarget  then BNB.WireInsertInfoTarget(eb) end
    -- The spellchecker (ALL-559 S3): after the box's last SetScript (it hooks)
    if BNB.Spell then
        BNB.Spell.AttachEditor(eb, sf, function() return BNB._currentNoteID end, { kind = "focus" })
    end
    -- No {u} / {s} lines here: the tags show while editing, the lines only
    -- in View mode and the previews (Dukul, 2026-10-25; UI/TextLines.lua)

    local hintLbl = f:CreateFontString(nil, "OVERLAY", "BNBFontNormalSmall")
    hintLbl:SetPoint("BOTTOMLEFT",  f, "BOTTOMLEFT",  PAD, FOOT_H + 4)
    hintLbl:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -PAD, FOOT_H + 4)
    hintLbl:SetJustifyH("CENTER")
    hintLbl:SetTextColor(0.30, 0.30, 0.30, 1)
    hintLbl:SetText(L["FE_UNDO_REDO_HINT"])

    -- The toolbar sits on the status bar
    local toolbar = CreateFrame("Frame", nil, f)
    toolbar:SetPoint("BOTTOMLEFT",  f, "BOTTOMLEFT",  0, BNB.STATUS_H)
    toolbar:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", 0, BNB.STATUS_H)
    toolbar:SetHeight(TOOLBAR_H)

    local toolSep = BNB.CreateDivider(f, "HORIZONTAL", 0.28, 0.28, 0.30, 1)
    toolSep:SetPoint("BOTTOMLEFT",  f, "BOTTOMLEFT",  PAD, FOOT_H)
    toolSep:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -PAD, FOOT_H)

    local ASSETS = "Interface\\AddOns\\BigNoteBox\\Assets\\"
    local sBtn = CreateFrame("Button", nil, toolbar)
    sBtn:SetSize(26, 26)
    sBtn:SetPoint("LEFT", toolbar, "LEFT", PAD + 6, 0)
    local sTx = sBtn:CreateTexture(nil, "ARTWORK"); sTx:SetAllPoints()
    sTx:SetTexture(ASSETS .. BNB.AbIcon("save")); BNB.TintAbIcon(sTx)
    local sHi = sBtn:CreateTexture(nil, "HIGHLIGHT"); sHi:SetAllPoints()
    sHi:SetColorTexture(1, 1, 1, 0.25)
    sBtn:SetEnabled(false); sBtn:SetAlpha(0.4)
    sBtn:SetScript("OnClick", function() SaveFocusNote() end)
    sBtn:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine(L["BTN_SAVE_NOTE"], 1, 1, 1)
        GameTooltip:Show()
    end)
    sBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)
    focusSaveBtn = sBtn
    BuildFocusBarBtns(toolbar, PAD)

    BNB.AttachEscClose(f, function()
        -- If AFK overlay is up, ESC only dismisses it — focus mode stays open
        if _afkOverlay and _afkOverlay:IsShown() then
            HideAfkOverlay()
            return
        end
        BNB.CloseFocusMode()
    end)

    f:SetScript("OnShow", function()
        if BNB.ApplyMainWindowSkin then BNB.ApplyMainWindowSkin() end
    end)

    f:SetScript("OnHide", function()
        if focusDirty then SaveFocusNote() end
    end)

    focusFrame = f
    -- World event art on the title bar, as the big windows (ALL-584)
    if BNB.DecorateToolWindow then BNB.DecorateToolWindow(f, "BigNoteBoxFocusFrame") end
    f:Hide()
end
-- Matches the look of MainWindowSkin. Called when BigNoteBoxDB.skinMode == true.
-- Uses SkinSystem.lua public API — BNB.CreateSkinFrame, BNB.CreateSkinStrip,
-- BNB.RegisterSkinTarget — so ApplyMainWindowSkin recolours it on preset change.
--------------------------------------------------------------------------------
local SK_FOCUS_TITLE_H = 28
local SK_FOCUS_PAD     = PAD

local function BuildFocusFrameSkin()
    if focusFrame then return end

    local f = BNB.CreateSkinFrame(WorldFrame, false, "BigNoteBoxFocusFrame", false)
    f:SetFrameStrata("FULLSCREEN_DIALOG")
    f:SetSize(FOCUS_W, FOCUS_H)
    f:SetPoint("CENTER")
    f:SetToplevel(true)
    f:EnableMouse(true)
    f:SetMovable(true)
    f:SetResizable(false)
    f:SetClampedToScreen(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", function(self) self:StartMoving() end)
    f:SetScript("OnDragStop",  function(self) self:StopMovingOrSizing() end)
    f:SetAlpha(BNB.WindowAlpha(f))

    -- ── Title bar strip ───────────────────────────────────────────────────────
    local titleBar = BNB.CreateSkinStrip(f, true, false)
    titleBar:SetPoint("TOPLEFT",  f, "TOPLEFT",  0, 0)
    titleBar:SetPoint("TOPRIGHT", f, "TOPRIGHT", 0, 0)
    titleBar:SetHeight(SK_FOCUS_TITLE_H)
    titleBar:EnableMouse(true)
    titleBar:RegisterForDrag("LeftButton")
    titleBar:SetScript("OnDragStart", function() f:StartMoving() end)
    titleBar:SetScript("OnDragStop",  function() f:StopMovingOrSizing() end)

    local titleLbl = titleBar:CreateFontString(nil, "OVERLAY", "BNBFontNormal")
    titleLbl:SetPoint("CENTER", titleBar, "CENTER", -40, 0)
    BNB.SetHeaderColor(titleLbl)
    titleLbl:SetText(L["FOCUS_MODE_TITLE"])

    -- Close (X) button
    local closeBtn = BNB.CreateSkinCloseButton(titleBar, function() BNB.CloseFocusMode() end)   -- ALL-96: same as ESC
    closeBtn:SetPoint("RIGHT", titleBar, "RIGHT", -3, 0)
    closeBtn:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
        GameTooltip:AddLine(L["FOCUS_RESTORE_TIP"], 1, 1, 1)
        GameTooltip:Show()
    end)
    closeBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)

    -- Spin (orbit) toggle button, left of the close X
    do
        MakeFocusSpinBtn(titleBar, closeBtn, true)
    end

    -- ── Content area ──────────────────────────────────────────────────────────
    local content = CreateFrame("Frame", nil, f)
    content:SetPoint("TOPLEFT",     f, "TOPLEFT",     SK_FOCUS_PAD, -SK_FOCUS_TITLE_H)
    content:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -SK_FOCUS_PAD, FOOT_H)

    -- Title background (same as normal version)
    local titleBg = BNB.CreateBackdropFrame("Frame", nil, content)
    titleBg:SetPoint("TOPLEFT",  content, "TOPLEFT",  0, 0)
    titleBg:SetPoint("TOPRIGHT", content, "TOPRIGHT", 0, 0)
    titleBg:SetHeight(36)
    BNB.SetBackdrop(titleBg, 0.06, 0.06, 0.09, 0, 0.30, 0.30, 0.32, 0)
    focusTitleBg = titleBg

    local titleEb = CreateFrame("EditBox", nil, titleBg)
    titleEb:SetPoint("TOPLEFT",     titleBg, "TOPLEFT",     6, 0)
    titleEb:SetPoint("BOTTOMRIGHT", titleBg, "BOTTOMRIGHT", -6, 0)
    local boldPath = BNB.GetBoldFont and BNB.GetBoldFont()
    if boldPath then
        pcall(function() titleEb:SetFont(boldPath, BNB.FontPx(boldPath, 20), "") end)
    else
        local font, _, flags = GameFontNormalHuge:GetFont()
        if font then titleEb:SetFont(font, 20, flags or "")
        else titleEb:SetFontObject("BNBFontNormalLarge") end
    end
    titleEb:SetAutoFocus(false)
    titleEb:SetMaxLetters(200)
    titleEb:SetTextInsets(2, 2, 2, 2)
    titleEb:SetScript("OnEditFocusGained", function()
        if titleBg.SetBackdropColor then
            titleBg:SetBackdropColor(0.06, 0.06, 0.09, 0.85)
            titleBg:SetBackdropBorderColor(0.35, 0.35, 0.38, 1)
        end
    end)
    titleEb:SetScript("OnEditFocusLost", function()
        if titleBg.SetBackdropColor then
            titleBg:SetBackdropColor(0.06, 0.06, 0.09, 0)
            titleBg:SetBackdropBorderColor(0.30, 0.30, 0.32, 0)
        end
    end)
    BNB.AddPlaceholder(titleEb, L["NOTE_TITLE_HINT"], 0.35, 0.35, 0.35)
    titleEb:SetScript("OnEscapePressed", function(self)
        self:ClearFocus(); BNB.CloseFocusMode()
    end)
    titleEb:SetScript("OnEnterPressed", function(self)
        self:ClearFocus()
        if focusBodyEb then focusBodyEb:SetFocus() end
    end)
    titleEb:SetScript("OnTextChanged", function(self, userInput)
        if userInput and not self._showingPlaceholder then
            focusDirty = true; BNB.Editor.SetDirty(true); UpdateFocusSaveBtn()
        end
    end)
    focusTitleEb = titleEb
    BuildFocusLangBadge(titleBg, titleEb)

    local underline = BNB.CreateNoteRule(content)   -- as the editor's (ALL-262)
    underline:SetPoint("TOPLEFT",  titleBg, "BOTTOMLEFT",  0, -1)
    underline:SetPoint("TOPRIGHT", titleBg, "BOTTOMRIGHT", 0, -1)
    focusTitleUl = underline

    -- Status bar at the bottom; the formatting toolbar (ALL-163) and the
    -- markup bar for rich notes hang under the title rule, LayoutFocusBars
    -- stacks them per note
    local topRow = BuildFocusStatus(f, SK_FOCUS_PAD, content, underline)
    BuildFocusWysiwygBar(content, topRow)
    BuildFocusMarkupBar(content, topRow)

    -- Body scroll (identical to normal version)
    local bodyPath, bodySize
    if BNB.GetBodyFont then bodyPath, bodySize = BNB.GetBodyFont() end
    bodySize = bodySize or (BigNoteBoxDB and BigNoteBoxDB.fontSize) or BNB.DEFAULTS.fontSize

    local sf, eb = BNB.CreateScrolledEditBox("BigNoteBoxFocusBodyScroll", content, bodySize)
    if bodyPath then pcall(function() eb:SetFont(bodyPath, BNB.FontPx(bodyPath, bodySize), "") end) end

    sf:SetPoint("TOPLEFT",     content, "TOPLEFT",     0, BODY_TOP_OFFSET)
    sf:SetPoint("BOTTOMRIGHT", content, "BOTTOMRIGHT", -20, 0)

    BNB.AddPlaceholder(eb, L["NOTE_BODY_HINT"], 0.35, 0.35, 0.35)
    eb:SetScript("OnEscapePressed", function(self)
        self:ClearFocus(); BNB.CloseFocusMode()
    end)
    eb:SetScript("OnTextChanged", function(self, userInput)
        if userInput and not self._showingPlaceholder then
            focusDirty = true; BNB.Editor.SetDirty(true); UpdateFocusSaveBtn()
            if sf.UpdateScrollbar then sf:UpdateScrollbar() end
            UpdateFocusStats(self:GetText())
            -- Notify focus live preview
            if BNB.RichPreviewFocus and BNB.RichPreviewFocus.ScheduleRefresh then
                BNB.RichPreviewFocus.ScheduleRefresh()
            end
            local id = BNB._currentNoteID
            if id and not BNB._undoActive then
                local idleDelay = (BigNoteBoxDB and BigNoteBoxDB.undoIdleDelay)     or 0.8
                local forcedInt = (BigNoteBoxDB and BigNoteBoxDB.undoForcedInterval) or BNB.DEFAULTS.undoForcedInterval
                if not BNB._focusUndoTimers then BNB._focusUndoTimers = {} end
                if not BNB._focusUndoForced then BNB._focusUndoForced = {} end
                local ft = BNB._focusUndoTimers
                local ff = BNB._focusUndoForced
                if not BNB._undoSnap[id] or BNB._undoStack[id] == nil then
                    BNB.UndoPush(id, self:GetText() or "", self:GetCursorPosition() or 0)
                    if BNB._refreshUndoButtons then BNB._refreshUndoButtons() end
                else
                    if ft[id] then ft[id]:Cancel(); ft[id] = nil end
                    ft[id] = C_Timer.NewTimer(idleDelay, function()
                        ft[id] = nil
                        if ff[id] then ff[id]:Cancel(); ff[id] = nil end
                        if not BNB._undoActive then
                            BNB.UndoPush(id, self:GetText() or "", self:GetCursorPosition() or 0)
                            if BNB._refreshUndoButtons then BNB._refreshUndoButtons() end
                        end
                    end)
                    if not ff[id] then
                        ff[id] = C_Timer.NewTimer(forcedInt, function()
                            ff[id] = nil
                            if ft[id] then ft[id]:Cancel(); ft[id] = nil end
                            if not BNB._undoActive then
                                BNB.UndoPush(id, self:GetText() or "", self:GetCursorPosition() or 0)
                                if BNB._refreshUndoButtons then BNB._refreshUndoButtons() end
                            end
                        end)
                    end
                end
            end
        end
    end)
    -- {{date}} and the other snapshot tokens expand as typed (ALL-481)
    if BNB.Tokens then BNB.Tokens.WireExpand(eb, function() return BNB._currentNoteID end, function() return BNB.Tokens.NotePlain(BNB._currentNoteID) end) end

    eb:SetScript("OnKeyDown", function(self, key)
        local ctrl  = IsControlKeyDown()
        local shift = IsShiftKeyDown()
        if ctrl and key == "Z" and not shift then
            BNB.SetPropagate(self, false)
            local id = BNB._currentNoteID
            if id and BNB.UndoCanUndo(id) then
                local ft = BNB._focusUndoTimers
                local ff = BNB._focusUndoForced
                if ft and ft[id] then ft[id]:Cancel(); ft[id] = nil end
                if ff and ff[id] then ff[id]:Cancel(); ff[id] = nil end
                BNB._undoActive = true
                local text, cursor = BNB.UndoStep(id)
                if text then
                    self:SetText(text)
                    C_Timer.After(0, function() self:SetCursorPosition(cursor or 0) end)
                    focusDirty = true; BNB.Editor.SetDirty(true); UpdateFocusSaveBtn()
                end
                BNB._undoActive = false
                if BNB._refreshUndoButtons then BNB._refreshUndoButtons() end
            end
        elseif ctrl and ((key == "Z" and shift) or key == "Y") then
            BNB.SetPropagate(self, false)
            local id = BNB._currentNoteID
            if id and BNB.UndoCanRedo(id) then
                local ft = BNB._focusUndoTimers
                local ff = BNB._focusUndoForced
                if ft and ft[id] then ft[id]:Cancel(); ft[id] = nil end
                if ff and ff[id] then ff[id]:Cancel(); ff[id] = nil end
                BNB._undoActive = true
                local text, cursor = BNB.RedoStep(id)
                if text then
                    self:SetText(text)
                    C_Timer.After(0, function() self:SetCursorPosition(cursor or 0) end)
                    focusDirty = true; BNB.Editor.SetDirty(true); UpdateFocusSaveBtn()
                end
                BNB._undoActive = false
                if BNB._refreshUndoButtons then BNB._refreshUndoButtons() end
            end
        end
    end)
    -- Typing {{ lists the tokens (ALL-481 S4), after the key scripts above
    if BNB.Tokens then
        BNB.Tokens.WireAutocomplete(eb, function() return BNB._currentNoteID end,
            function() FOCUS_WY_CTX.markDirty() end)
    end

    focusBodyScroll = sf
    focusBodyEb     = eb
    BNB._focusEditorBody = eb
    WireFocusMenu(eb, sf)

    if BNB.WireDropTarget      then BNB.WireDropTarget(eb, nil, function() return focusNoteID end) end
    if BNB.WireInsertInfoTarget then BNB.WireInsertInfoTarget(eb) end
    -- The spellchecker (ALL-559 S3): after the box's last SetScript (it hooks)
    if BNB.Spell then
        BNB.Spell.AttachEditor(eb, sf, function() return BNB._currentNoteID end, { kind = "focus" })
    end
    -- No {u} / {s} lines here: the tags show while editing, the lines only
    -- in View mode and the previews (Dukul, 2026-10-25; UI/TextLines.lua)

    local hintLbl = f:CreateFontString(nil, "OVERLAY", "BNBFontNormalSmall")
    hintLbl:SetPoint("BOTTOMLEFT",  f, "BOTTOMLEFT",  SK_FOCUS_PAD, FOOT_H + 4)
    hintLbl:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -SK_FOCUS_PAD, FOOT_H + 4)
    hintLbl:SetJustifyH("CENTER")
    hintLbl:SetTextColor(0.30, 0.30, 0.30, 1)
    hintLbl:SetText(L["FE_UNDO_REDO_HINT"])

    -- ── Bottom toolbar strip (on the status bar) ──────────────────────────────
    local toolbar = BNB.CreateSkinStrip(f, false, false)
    toolbar:SetPoint("BOTTOMLEFT",  f, "BOTTOMLEFT",  0, BNB.STATUS_H)
    toolbar:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", 0, BNB.STATUS_H)
    toolbar:SetHeight(TOOLBAR_H)

    -- Separator (host frame avoids backdrop overdraw)
    local toolSepHost = CreateFrame("Frame", nil, f)
    toolSepHost:SetHeight(1)
    toolSepHost:SetPoint("BOTTOMLEFT",  f, "BOTTOMLEFT",  SK_FOCUS_PAD, FOOT_H)
    toolSepHost:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -SK_FOCUS_PAD, FOOT_H)
    local toolSep = BNB.CreateDivider(toolSepHost, "HORIZONTAL", 0.28, 0.28, 0.30, 1)
    toolSep:SetPoint("TOPLEFT",  toolSepHost, "TOPLEFT",  0, 0)
    toolSep:SetPoint("TOPRIGHT", toolSepHost, "TOPRIGHT", 0, 0)

    local ASSETS = "Interface\\AddOns\\BigNoteBox\\Assets\\"
    local sBtn = CreateFrame("Button", nil, toolbar)
    sBtn:SetSize(26, 26)
    sBtn:SetPoint("LEFT", toolbar, "LEFT", SK_FOCUS_PAD + 6, 0)
    local sTx = sBtn:CreateTexture(nil, "ARTWORK"); sTx:SetAllPoints()
    sTx:SetTexture(ASSETS .. BNB.AbIcon("save")); BNB.TintAbIcon(sTx)
    local sHi = sBtn:CreateTexture(nil, "HIGHLIGHT"); sHi:SetAllPoints()
    sHi:SetColorTexture(1, 1, 1, 0.25)
    sBtn:SetEnabled(false); sBtn:SetAlpha(0.4)
    sBtn:SetScript("OnClick", function() SaveFocusNote() end)
    sBtn:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine(L["BTN_SAVE_NOTE"], 1, 1, 1)
        GameTooltip:Show()
    end)
    sBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)
    focusSaveBtn = sBtn
    BuildFocusBarBtns(toolbar, SK_FOCUS_PAD)

    BNB.AttachEscClose(f, function()
        -- If AFK overlay is up, ESC only dismisses it — focus mode stays open
        if _afkOverlay and _afkOverlay:IsShown() then
            HideAfkOverlay()
            return
        end
        BNB.CloseFocusMode()
    end)

    focusFrame = f
    -- World event art on the title bar, as the big windows (ALL-584)
    if BNB.DecorateToolWindow then BNB.DecorateToolWindow(f, "BigNoteBoxFocusFrame") end
    f:Hide()
end

--------------------------------------------------------------------------------
-- TOOLTIPS WHILE THE UI IS HIDDEN
-- GameTooltip is a child of UIParent, so with "hide UI" no tooltip showed in
-- Focus mode (Dukul, 2026-10-28). While UIParent is hidden it sits on
-- WorldFrame at the UI scale, as BNB.SeatWindow does for windows, and goes
-- back when Focus mode closes. A tooltip whose owner is not visible (the
-- game's unit tooltip on mouseover, owned by the hidden UIParent) is hidden
-- at once, so the world shows none while you write.
--------------------------------------------------------------------------------
local _tipSeat      -- { parent, scale } before the move; nil = not moved
local _tipHooked = false
local function SeatTooltip()
    if _tipSeat or UIParent:IsShown() then return end
    _tipSeat = { GameTooltip:GetParent(), GameTooltip:GetScale() }
    GameTooltip:SetParent(WorldFrame)
    GameTooltip:SetScale(_tipSeat[2] * UIParent:GetScale())
    GameTooltip:SetFrameStrata("TOOLTIP")
    if not _tipHooked then
        _tipHooked = true
        GameTooltip:HookScript("OnShow", function(self)
            if not _tipSeat then return end
            local owner = self:GetOwner()
            if not (owner and owner:IsVisible()) then self:Hide() end
        end)
    end
end
local function UnseatTooltip()
    if not _tipSeat then return end
    local parent, scale = _tipSeat[1], _tipSeat[2]
    _tipSeat = nil
    GameTooltip:Hide()
    GameTooltip:SetParent(parent or UIParent)
    GameTooltip:SetScale(scale or 1)
    GameTooltip:SetFrameStrata("TOOLTIP")
end

--------------------------------------------------------------------------------
-- PUBLIC: OPEN FOCUS MODE
--------------------------------------------------------------------------------
-- The Focus Mode module switch (Settings > Modules > Focus Mode, ALL-343).
-- Off hides every way in (title-bar button, right-click Open > Focus mode,
-- the double-click choice, the Oracle's f prefix) and OpenFocusMode refuses.
function BNB.FocusEnabled()
    return not BigNoteBoxDB or BigNoteBoxDB.focusEnabled ~= false
end

function BNB.ApplyFocusModule(on)
    if not on and BNB.IsFocusModeOpen() then BNB.CloseFocusMode() end
    if BNB.ApplyFocusTitleBtn then BNB.ApplyFocusTitleBtn() end
end

function BNB.OpenFocusMode()
    if not BNB.FocusEnabled() then return end
    if InCombatLockdown() then BNB:Print(L["COMBAT_BLOCKED"]); return end
    -- Focus mode does not honour the note lock, so a locked note stays out
    -- (the title-bar button is greyed; this covers Oracle and anything else)
    if BNB._editorLocked then BNB:Print(L["FOCUS_LOCKED"]); return end
    if BNB._dirty then BNB.SaveCurrentNote() end
    BNB.StampOpened(BNB._currentNoteID)

    if not focusFrame then
        if BigNoteBoxDB and BigNoteBoxDB.skinMode then
            BuildFocusFrameSkin()
        else
            BuildFocusFrame()
        end
    end
    if BNB.FocusOrbit and BNB.FocusOrbit.SetFocusOpen then BNB.FocusOrbit.SetFocusOpen(true) end

    -- Snapshot which companion windows are open, then close them all.
    -- CloseFocusMode will reopen exactly what was open.
    -- The windows come from the registry in UI/MainWindow.lua (`focus` entries).
    local noteID = BNB._currentNoteID
    local snap = {}
    snap.windows      = BNB.SnapshotWindows()
    snap.noteID       = noteID  -- needed to reopen note-specific windows
    -- Snapshot rich preview state before companion windows are closed
    snap.richPreview  = BNB.RichPreview and BNB.RichPreview.IsOpen()

    -- Close everything (HistoryCompare just closes, never restores)
    BNB.CloseCompanionWindows()
    if BNB.CloseReferenceBox then BNB.CloseReferenceBox() end

    -- Hide all open sticky notes
    local SN = BNB.Sticky
    if SN and SN.HideAll then
        snap.hadVisibleStickies = true
        SN.HideAll()
    end
    BNB._focusHiddenWindows = snap

    -- FOR-19: focus is its own window, always opened at screen centre. It used
    -- to be centred over the main window, which pushed it off-screen when the
    -- main window sat near an edge.
    focusFrame:ClearAllPoints()
    focusFrame:SetPoint("CENTER", UIParent, "CENTER", 0, 0)

    focusFrame._closing = nil
    focusFrame:SetAlpha(0)
    focusFrame:Show()
    focusFrame:Raise()
    -- Suppress Narcissus AFK screensaver while focus mode is active
    if Narci then Narci.isActive = true end

    -- Open focus preview: always if setting is on; otherwise only if main preview was open
    local db2 = BigNoteBoxDB
    local alwaysShowPreview = db2 == nil or db2.focusPreviewAlwaysShow ~= false
    if (alwaysShowPreview or snap.richPreview) and BNB.RichPreviewFocus then
        BNB.RichPreviewFocus.Open(focusFrame, true)
    end

    LoadNoteInFocus(BNB._currentNoteID)
    LayoutFocusBar()   -- the Reference Box module may have changed since

    -- Cross-fade: main out, focus in
    if BNB.mainFrame and BNB.mainFrame:IsShown() then
        local prevAlpha = BNB.mainFrame:GetAlpha()
        FadeTo(BNB.mainFrame, prevAlpha, 0, FADE_TIME, function()
            if BNB.mainFrame then
                BNB.mainFrame._focusHide = true
                BNB.mainFrame:Hide()
                BNB.mainFrame._focusHide = false
                BNB.mainFrame:SetAlpha(BNB.WindowAlpha(BNB.mainFrame))
            end
        end)
    end
    FadeTo(focusFrame, 0, BNB.WindowAlpha(focusFrame), FADE_TIME)

    ShowFocusOverlay()

    -- If already AFK when focus mode opens, show the AFK overlay immediately
    if UnitIsAFK("player") then ShowAfkOverlay() end

    -- Hide entire WoW UI if setting is enabled
    if BigNoteBoxDB and BigNoteBoxDB.focusHideUI then
        C_Timer.After(FADE_TIME, function()
            -- UIParent:Hide() is blocked in combat, and combat can start inside the fade
            if InCombatLockdown() then return end
            if focusFrame and focusFrame:IsShown() then
                UIParent:Hide()
                SeatTooltip()
            end
        end)
    end

    C_Timer.After(FADE_TIME + 0.05, function()
        if focusBodyEb and BNB._currentNoteID
           and focusFrame and focusFrame:IsShown() then
            focusBodyEb:SetFocus()
        end
        if BNB.FocusOrbit then BNB.FocusOrbit.Start() end
    end)
end

--------------------------------------------------------------------------------
-- PUBLIC: CLOSE FOCUS MODE
--------------------------------------------------------------------------------
-- The Esc that closed Focus mode is still down (or repeating) when the main
-- window is back: the main window ignores Esc until it is let go, or the
-- explorer view took it as "back" and left the open note (ALL-531)
local function HoldEscUntilReleased()
    if not IsKeyDown("ESCAPE") then return end
    BNB._focusEscHold = true
    local n, t = 0, nil
    t = C_Timer.NewTicker(0.05, function()
        n = n + 1
        if not IsKeyDown("ESCAPE") or n >= 40 then BNB._focusEscHold = nil; t:Cancel() end
    end)
end

function BNB.CloseFocusMode()
    if not focusFrame or not focusFrame:IsShown() then return end
    -- Still fading out: a repeated Esc must not run the close again
    if focusFrame._closing then return end
    focusFrame._closing = true
    HoldEscUntilReleased()
    if focusDirty then SaveFocusNote() end

    if BNB.FocusOrbit then
        BNB.FocusOrbit.Stop()
        if BNB.FocusOrbit.SetFocusOpen then BNB.FocusOrbit.SetFocusOpen(false) end
    end
    HideAfkOverlay()
    BNB.FadeOutFocusOverlay(0.5)
    -- Close focus preview window
    if BNB.RichPreviewFocus then BNB.RichPreviewFocus.Close() end
    -- Restore Narcissus guard flag (only if Narcissus isn't actually open)
    if Narci and not Narci.isAFK then Narci.isActive = false end

    -- Show the main window at its own saved position (FOR-19: focus is a
    -- separate window and no longer hands its position over).
    if BNB.mainFrame then
        BNB.mainFrame:SetAlpha(0)
        BNB.mainFrame._focusHide = true
        BNB.mainFrame:Show()
        BNB.mainFrame._focusHide = false
        if BNB._currentNoteID and BNB.LoadNoteInEditor then
            BNB.LoadNoteInEditor(BNB._currentNoteID)
        end
    end

    -- Always restore UIParent in case full-UI-hide was active
    UIParent:Show()
    UnseatTooltip()
    -- A Reference Box opened over Focus mode goes back beside the main window
    if BNB.RefBoxLeaveFocus then BNB.RefBoxLeaveFocus() end

    -- Cross-fade: focus out, main in
    local fa = focusFrame:GetAlpha()
    FadeTo(focusFrame, fa, 0, FADE_TIME, function()
        if focusFrame then focusFrame._closing = nil; focusFrame:Hide() end
    end)
    if BNB.mainFrame then
        FadeTo(BNB.mainFrame, 0, BNB.WindowAlpha(BNB.mainFrame), FADE_TIME)
    end

    -- Restore companion windows and stickies that were open when focus mode was entered.
    local snap = BNB._focusHiddenWindows
    BNB._focusHiddenWindows = nil
    if snap then
        local id = snap.noteID
        -- Restore sticky notes
        if snap.hadVisibleStickies and BNB.Sticky and BNB.Sticky.ShowAll then
            BNB.Sticky.ShowAll()
        end
        C_Timer.After(FADE_TIME + 0.05, function()
            -- A quick ESC can close the main window inside this delay, or
            -- Focus mode can be open again: then nothing comes back (the
            -- main window's preview reopened on its own and stuck, ALL-251)
            if not (BNB.mainFrame and BNB.mainFrame:IsShown()) or BNB._focusHiddenWindows then return end
            BNB.ReopenWindows(snap.windows, id)
            if snap.richPreview and BNB.RichPreview          then BNB.RichPreview.Open()       end
        end)
    end
end

--------------------------------------------------------------------------------
-- PUBLIC: IS FOCUS MODE OPEN?
--------------------------------------------------------------------------------
function BNB.IsFocusModeOpen()
    return focusFrame and focusFrame:IsShown()
end

-- The Focus window (nil before it is built): the Reference Box sits beside it
function BNB.GetFocusFrame()
    return focusFrame
end
