-- BigNoteBox Themes/Forever/Theme.lua
-- The Forever theme (ALL-647): the WoW Forever client's window art on Retail
-- and Classic (Dukul, 2026-11-10: "Retail and Classic only"; the Forever
-- client's Default already draws it). Art: Themes/Forever/Assets, made by
-- _work/tools/forever-art.py; tuned in the dev test window /bnbforever
-- (BigNoteBox_Dev/ForeverThemeTest.lua), whose numbers these are.
--
-- S3 (2026-12-08): text buttons (BNB.CreateButton and the direct template
-- buttons) get the red bronze-edged button through BNB.DressButton.
-- S2 (2026-12-06): the main window, Focus mode and the rich preview too; the
-- main window keeps its pane glows (opts.noGlow) and, with foreverLook, gets
-- the Forever client's quest-log strip and snow spots.
-- S1 (2026-11-10): tool windows (BNB.CreateToolWindow in normal mode). The
-- window stays a ButtonFrameTemplate, so its title, close button handle and
-- content anchors work as tuned; only the template's border art is hidden
-- and the metal frame drawn in its place.

local BNB = BigNoteBox
if not (BNB and BNB.RegisterTheme) then return end

local ART  = "Interface\\AddOns\\BigNoteBox\\Themes\\Forever\\Assets\\"
local BG   = "Interface\\AddOns\\BigNoteBox\\Assets\\UI\\ui-bg-forever"
local GLOW = "Interface\\AddOns\\BigNoteBox\\Assets\\UI\\ui-bg-sp-highlight"

-- Frame scale: the art's -2x size is 0.5; 0.40 fixed (Dukul, 2026-11-01: the
-- X then matches the Retail main window's; 2026-11-10: not a setting)
local S = 0.4

-- The metal frame's outer line is column 23 on the left, 187 of 190 on the
-- right, row 24 at the top and 190 of 200 at the bottom: those go on the
-- window's edges. The top band's dark title strip is rows 24-83, its middle
-- row 53.5. Corners 190 x 190 (bottom 190 x 200), side edges 190 x 256, top
-- and bottom bands 256 wide; edges tile.
-- Inside the window at 0.40 (measured 2026-11-10): ~5 px on the sides, ~7 px
-- at the bottom, the band ~24 px: close to ButtonFrameTemplate's own border.
local ML, MR, MT, MB, MBAND = 23, 3, 24, 10, 53.5
local CORNER, TILE = 190, 256
local BG_INSET = 10   -- art px in from the outer line, where every bevel is opaque

local function Tex(host, sub, file, hw, vw)
    local t = host:CreateTexture(nil, "BORDER", nil, sub)
    if hw then t:SetTexture(ART .. file, hw, vw) else t:SetTexture(ART .. file) end
    return t
end

-- The frame on its own child frame: its OnSizeChanged is ours alone, so a
-- window that sets its own size script cannot drop the tiling
local function BuildFrame(f)
    local c = CreateFrame("Frame", nil, f)
    c:SetAllPoints(f)
    c:SetFrameLevel(f:GetFrameLevel() + 1)
    local C = CORNER * S
    local tl = Tex(c, 3, "Frame\\metal-corner-topleft")
    local tr = Tex(c, 3, "Frame\\metal-corner-topright")
    local bl = Tex(c, 3, "Frame\\metal-corner-bottomleft")
    local br = Tex(c, 3, "Frame\\metal-corner-bottomright")
    tl:SetSize(C, C); tr:SetSize(C, C)
    bl:SetSize(C, 200 * S); br:SetSize(C, 200 * S)
    tl:SetPoint("TOPLEFT", c, "TOPLEFT", -ML * S, MT * S)
    tr:SetPoint("TOPRIGHT", c, "TOPRIGHT", MR * S, MT * S)
    bl:SetPoint("BOTTOMLEFT", c, "BOTTOMLEFT", -ML * S, -MB * S)
    br:SetPoint("BOTTOMRIGHT", c, "BOTTOMRIGHT", MR * S, -MB * S)
    local top    = Tex(c, 2, "Frame\\metal-edge-top", "REPEAT", "CLAMP")
    local bottom = Tex(c, 2, "Frame\\metal-edge-bottom", "REPEAT", "CLAMP")
    local left   = Tex(c, 1, "Frame\\metal-edge-left", "CLAMP", "REPEAT")
    local right  = Tex(c, 1, "Frame\\metal-edge-right", "CLAMP", "REPEAT")
    top:SetPoint("TOPLEFT", tl, "TOPRIGHT");     top:SetPoint("BOTTOMRIGHT", tr, "BOTTOMLEFT")
    bottom:SetPoint("TOPLEFT", bl, "TOPRIGHT");  bottom:SetPoint("BOTTOMRIGHT", br, "BOTTOMLEFT")
    left:SetPoint("TOPLEFT", tl, "BOTTOMLEFT");  left:SetPoint("BOTTOMRIGHT", bl, "TOPRIGHT")
    right:SetPoint("TOPLEFT", tr, "BOTTOMLEFT"); right:SetPoint("BOTTOMRIGHT", br, "TOPRIGHT")
    local function Layout()
        local w, h = c:GetWidth(), c:GetHeight()
        if not (w and h) or w <= 0 then return end
        local span  = math.max(1, w + (ML + MR) * S - 2 * C)
        local vspan = math.max(1, h + (MT + MB) * S - CORNER * S - 200 * S)
        top:SetTexCoord(0, span / (TILE * S), 0, 1)
        bottom:SetTexCoord(0, span / (TILE * S), 0, 1)
        left:SetTexCoord(0, 1, 0, vspan / (TILE * S))
        right:SetTexCoord(0, 1, 0, vspan / (TILE * S))
    end
    c:SetScript("OnSizeChanged", Layout)
    c:SetScript("OnShow", Layout)
    Layout()
    return c
end

-- Wood grain with the soft orange glow (the Forever look the Forever client's
-- normal mode has, UI/Chrome.lua), kept inside the frame. noGlow: the window
-- glows its own panes instead (main window, History compare), as on Forever
local function DressBg(f, noGlow)
    local bg = f.Bg or f:CreateTexture(nil, "BACKGROUND")
    f.Bg = bg
    bg:SetTexture(BG, "REPEAT", "REPEAT")
    bg:SetHorizTile(true); bg:SetVertTile(true)
    bg:SetVertexColor(1, 1, 1, 1)
    bg:ClearAllPoints()
    local i = BG_INSET * S
    bg:SetPoint("TOPLEFT", f, "TOPLEFT", i, -i)
    bg:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -i, i)
    bg:Show()
    if noGlow then return end
    local glow = f:CreateTexture(nil, "BACKGROUND", nil, 7)
    glow:SetAllPoints(bg)
    glow:SetTexture(GLOW)
    f._themeGlow = glow
end

-- The red title-bar X, over the right border and the band's top and bottom
-- (Dukul, 2026-11-01). Takes over f.CloseButton (the window sets its OnClick
-- next); a tooltip is f.CloseButton._tip, as on our own close button.
local function DressClose(f, level, cy)
    local old = f.CloseButton
    local size = math.floor(56 * S + 0.5)
    local b = CreateFrame("Button", nil, f)
    b:SetSize(size, size)
    b:SetNormalTexture(ART .. "Buttons\\small-exit")
    b:SetPushedTexture(ART .. "Buttons\\small-exit-pressed")
    b:SetDisabledTexture(ART .. "Buttons\\small-exit-disabled")
    b:SetHighlightTexture(ART .. "Buttons\\small-highlight", "ADD")
    b:SetPoint("RIGHT", f, "TOPRIGHT", 4 * S, cy)
    b:SetFrameLevel(level)
    b._bnbClose = true
    b:SetScript("OnClick", function() f:Hide() end)
    b:SetScript("OnEnter", function(self)
        if not self._tip then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine(self._tip, 1, 1, 1, true)
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    if old then old:Hide() end
    f.CloseButton = b
end

local function DressWindow(f, opts)
    if f._bnbThemed then return end
    f._bnbThemed = "forever"
    local tc = f.TitleContainer
    local tt = (tc and tc.TitleText) or f.TitleText

    -- Hide the template's own art: everything on the window now except the
    -- background, the title and the close button (NineSlice, tile streaks;
    -- portrait, button bar and inset are hidden already)
    local keep, list = {}, { f.Bg, tc, tt, f.CloseButton }   -- any may be nil
    for i = 1, 4 do if list[i] then keep[list[i]] = true end end
    for _, r in ipairs({ f:GetRegions() }) do
        if not keep[r] then r:Hide() end
    end
    for _, ch in ipairs({ f:GetChildren() }) do
        if not keep[ch] then ch:Hide() end
    end

    DressBg(f, opts and opts.noGlow)
    local chrome = BuildFrame(f)
    f._themeChrome = chrome
    local lvl = chrome:GetFrameLevel()
    local cy = (MT - MBAND) * S   -- the title strip's middle, from the top

    -- Title centred in the strip, clear of the X
    if tc then tc:SetFrameLevel(lvl + 1) end
    if tt then
        tt:ClearAllPoints()
        tt:SetPoint("LEFT", f, "TOPLEFT", 30, cy)
        tt:SetPoint("RIGHT", f, "TOPRIGHT", -30, cy)
        tt:SetJustifyH("CENTER")
        tt:SetWordWrap(false)
    end
    DressClose(f, lvl + 2, cy)
end

-- ── Text buttons (S3) ────────────────────────────────────────────────────────
-- The Forever client's red three-part button (its SharedButtonTemplate art,
-- bronze edges): left cap 114, centre 64 (tiled), right cap 292, all 128
-- high, drawn at the button's height as in the test window's TextButton. A
-- button narrower than both caps cuts them from the inside, as the game's own
-- three-slice buttons do: the right cap first (it is mostly plain red), then
-- both to half the width each.
-- The template stays: label, font objects (hover / disabled colours), pushed
-- text offset, AutoFit and every caller's script work as before. Its own art
-- goes to alpha 0, so its state updates (SetAtlas on press / enable) cannot
-- bring it back.
local BTN_L, BTN_C, BTN_R, BTN_H = 114, 64, 292, 128
local BTN_HL_ALPHA = 0.22   -- hover = the normal art added, as in the test window

local function DressButton(b)
    if not b or b._bnbThemed then return end
    b._bnbThemed = "forever"
    local label = b.GetFontString and b:GetFontString()
    for _, rg in ipairs({ b:GetRegions() }) do
        if rg ~= label and rg:IsObjectType("Texture") then rg:SetAlpha(0) end
    end

    local l = b:CreateTexture(nil, "BACKGROUND")
    local r = b:CreateTexture(nil, "BACKGROUND")
    local c = b:CreateTexture(nil, "BACKGROUND")
    l:SetPoint("TOPLEFT");  l:SetPoint("BOTTOMLEFT")
    r:SetPoint("TOPRIGHT"); r:SetPoint("BOTTOMRIGHT")
    c:SetPoint("TOPLEFT", l, "TOPRIGHT"); c:SetPoint("BOTTOMRIGHT", r, "BOTTOMLEFT")
    local parts, hl = { l, c, r }, {}
    local FILES = { "left", "center", "right" }
    for i, src in ipairs(parts) do
        local h = b:CreateTexture(nil, "HIGHLIGHT")
        h:SetAllPoints(src); h:SetBlendMode("ADD"); h:SetAlpha(BTN_HL_ALPHA)
        if i == 2 then
            h:SetTexture(ART .. "Buttons\\redbutton-center", "REPEAT", "CLAMP")
        else
            h:SetTexture(ART .. "Buttons\\redbutton-" .. FILES[i])
        end
        hl[i] = h
    end

    local function Layout()
        local w, h = b:GetWidth(), b:GetHeight()
        if not (w and h) or w <= 0 or h <= 0 then return end
        local k = h / BTN_H
        local fullL, fullR = BTN_L * k, BTN_R * k
        local lw, rw = fullL, fullR
        if lw + rw > w then
            if lw <= w / 2 then rw = w - lw else lw, rw = w / 2, w / 2 end
        end
        l:SetWidth(math.max(lw, 0.01)); r:SetWidth(math.max(rw, 0.01))
        local l1 = lw / fullL
        local r0 = 1 - rw / fullR
        local cx = math.max(w - lw - rw, 0.01) / (BTN_C * k)
        l:SetTexCoord(0, l1, 0, 1); hl[1]:SetTexCoord(0, l1, 0, 1)
        c:SetTexCoord(0, cx, 0, 1); hl[2]:SetTexCoord(0, cx, 0, 1)
        r:SetTexCoord(r0, 1, 0, 1); hl[3]:SetTexCoord(r0, 1, 0, 1)
    end

    local painted
    local function Paint(state)
        if state == nil then
            if not b:IsEnabled() then state = "-disabled"
            elseif b:GetButtonState() == "PUSHED" then state = "-pressed"
            else state = "" end
        end
        if state ~= painted then
            painted = state
            l:SetTexture(ART .. "Buttons\\redbutton-left" .. state)
            c:SetTexture(ART .. "Buttons\\redbutton-center" .. state, "REPEAT", "CLAMP")
            r:SetTexture(ART .. "Buttons\\redbutton-right" .. state)
        end
        Layout()
    end

    -- Size from a child of our own (a caller's OnSizeChanged cannot drop it);
    -- enabled state from method hooks (they outlive any SetScript). Pressed:
    -- painted on mouse down, then watched until the game un-pushes the
    -- button (release, or the cursor leaving), so a caller's OnMouseUp is
    -- not needed
    local watch = CreateFrame("Frame", nil, b)
    watch:SetAllPoints(b)
    watch:SetScript("OnSizeChanged", Layout)
    local function Unpress()
        if b:GetButtonState() ~= "PUSHED" then
            watch:SetScript("OnUpdate", nil)
            Paint()
        end
    end
    b:HookScript("OnMouseDown", function(self)
        if not self:IsEnabled() then return end
        Paint("-pressed")
        watch:SetScript("OnUpdate", Unpress)
    end)
    b:HookScript("OnShow", function() Paint() end)
    hooksecurefunc(b, "SetEnabled", function() Paint() end)
    hooksecurefunc(b, "Enable", function() Paint() end)
    hooksecurefunc(b, "Disable", function() Paint() end)
    Paint()
end

BNB.RegisterTheme("forever", {
    labelKey  = "CFG_THEME_FOREVER",
    available = function() return not BNB.IsForever end,
    DressWindow = DressWindow,
    DressButton = DressButton,
    foreverLook = true,
})
