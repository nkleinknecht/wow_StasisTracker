-- StasisTracker.lua v2.0
-- Tracks spells cast during Preservation Evoker's Stasis buff

local ADDON_NAME = "StasisTracker"

local STASIS_RECORD_ID = 370537
local STASIS_ARMED_ID  = 370562
local MAX_SPELLS       = 3

local ALLOWED_SPELLS = {
    [361509] = true,  -- Living Flame
    [364343] = true,  -- Echo
    [360995] = true,  -- Verdant Embrace
    [366155] = true,  -- Reversion
    [1256581] = true, -- Merithras Blessing
    [355913] = true,  -- Emerald Blossom
    [374251] = true,  -- Cauterizing Flame
    [360823] = true,  -- Naturalize
    [373861] = true,  -- Temporal Anomaly
    -- Empower spells
    [355936] = true,  -- Dream Breath
}

-- Default settings
local DEFAULTS = {
    scale        = 1.0,
    showLabels   = true,
    padding      = 10,
    locked       = false,
    showTimer    = true,
    timerR       = 0.2,
    timerG       = 0.576,
    timerB       = 0.498,
    timerPos     = "bottom",  -- "top" or "bottom"
    labelPos     = "top",     -- "top" or "bottom"
    posX         = 0,
    posY         = 180,
    minimapPos   = 220,
    showMinimap  = true,
    labelFontSize = 12,
    timerFontSize = 12,
}

local DB   = {}
local stasisActive    = false
local testMode        = false
local trackedSpells   = {}
local pendingChannel  = nil  -- spellID of a channeled spell in progress
local armedExpiry     = nil  -- GetTime() when armed buff expires

-------------------------------------------------------------------------------
-- Helpers
-------------------------------------------------------------------------------

local function applyDefaults(t, defaults)
    for k, v in pairs(defaults) do
        if t[k] == nil then t[k] = v end
    end
end

-------------------------------------------------------------------------------
-- Forward declarations
-------------------------------------------------------------------------------

local UpdateMinimapPos
local icon
local LDB

-------------------------------------------------------------------------------
-- Main frame
-------------------------------------------------------------------------------

local frame = CreateFrame("Frame", "StasisTrackerFrame", UIParent, "BackdropTemplate")
frame:SetSize(220, 90)
frame:SetPoint("CENTER", UIParent, "CENTER", 0, 180)
frame:SetMovable(true)
frame:EnableMouse(true)
frame:RegisterForDrag("LeftButton")
frame:SetScript("OnDragStart", function(f)
    if DB.locked then return end
    f:StartMoving()
end)
frame:SetScript("OnDragStop", function(f)
    f:StopMovingOrSizing()
    if not DB.locked then
        local _, _, _, x, y = f:GetPoint()
        DB.posX = x
        DB.posY = y
    end
end)
frame:SetFrameStrata("MEDIUM")
frame:SetBackdrop({
    bgFile   = "Interface\\Buttons\\WHITE8X8",
    edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
    tile     = true, tileSize = 16, edgeSize = 14,
    insets   = { left = 4, right = 4, top = 4, bottom = 4 },
})
frame:Hide()

-------------------------------------------------------------------------------
-- Timer bar (shown during armed phase only)
-------------------------------------------------------------------------------

local timerBar = CreateFrame("Frame", nil, frame, "BackdropTemplate")
timerBar:SetHeight(14)
timerBar:SetBackdrop({
    bgFile   = "Interface\\Buttons\\WHITE8X8",
    edgeFile = "Interface\\Buttons\\WHITE8X8",
    edgeSize = 1,
})
timerBar:SetBackdropColor(0.08, 0.08, 0.14, 1)
timerBar:SetBackdropBorderColor(0.25, 0.25, 0.3, 1)
timerBar:Hide()

local timerFill = timerBar:CreateTexture(nil, "ARTWORK")
timerFill:SetPoint("TOPLEFT",    timerBar, "TOPLEFT",    1, -1)
timerFill:SetPoint("BOTTOMLEFT", timerBar, "BOTTOMLEFT", 1,  1)
timerFill:SetColorTexture(0.2, 0.576, 0.498, 0.9)

local timerText = timerBar:CreateFontString(nil, "OVERLAY")
timerText:SetFont("Fonts\\FRIZQT__.TTF", 8, "OUTLINE")
timerText:SetPoint("CENTER", timerBar, "CENTER", 0, 0)
timerText:SetTextColor(1, 1, 1, 1)

timerBar:SetScript("OnUpdate", function(self)
    if testMode then
        local barW = self:GetWidth() - 2
        timerFill:SetWidth(math.max(1, barW * 0.5))
        timerText:SetText("15.0s")
        return
    end
    if not armedExpiry then self:Hide(); return end
    local remaining = armedExpiry - GetTime()
    if remaining <= 0 then
        self:Hide()
        armedExpiry = nil
        return
    end
    local pct = remaining / 30
    local barW = self:GetWidth() - 2
    timerFill:SetWidth(math.max(1, barW * pct))
    timerText:SetText(string.format("%.1fs", remaining))
end)

-- Title

-- Spell slots
local slots = {}
local SLOT_SIZE    = 48
local SLOT_SPACING = 10

for i = 1, MAX_SPELLS do
    local slot = {}

    local container = CreateFrame("Frame", nil, frame, "BackdropTemplate")
    container:SetSize(SLOT_SIZE, SLOT_SIZE)
    container:SetBackdrop({
        bgFile   = "Interface\\Buttons\\WHITE8X8",
        edgeFile = "Interface\\Buttons\\WHITE8X8",
        edgeSize = 2,
    })
    container:SetBackdropColor(0.08, 0.08, 0.14, 1)
    container:SetBackdropBorderColor(0.25, 0.25, 0.3, 1)
    slot.container = container

    local icon = container:CreateTexture(nil, "ARTWORK")
    icon:SetPoint("TOPLEFT",     container, "TOPLEFT",     2, -2)
    icon:SetPoint("BOTTOMRIGHT", container, "BOTTOMRIGHT", -2, 2)
    icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
    icon:Hide()
    slot.icon = icon

    local dim = container:CreateTexture(nil, "BACKGROUND")
    dim:SetAllPoints()
    dim:SetColorTexture(0.05, 0.05, 0.1, 0.85)
    slot.dim = dim

    local numLabel = container:CreateFontString(nil, "OVERLAY")
    numLabel:SetFont("Fonts\\FRIZQT__.TTF", 16, "OUTLINE")
    numLabel:SetPoint("CENTER")
    numLabel:SetText(i)
    numLabel:SetTextColor(0.35, 0.35, 0.45, 1)
    slot.numLabel = numLabel

    local label = frame:CreateFontString(nil, "OVERLAY")
    label:SetFont("Fonts\\FRIZQT__.TTF", 8, "OUTLINE")
    label:SetJustifyH("CENTER")
    label:SetWidth(SLOT_SIZE + 6)
    label:SetText("")
    label:SetTextColor(0.92, 0.88, 1, 1)
    slot.label = label

    slots[i] = slot
end

-------------------------------------------------------------------------------
-- Layout
-------------------------------------------------------------------------------

local function ApplyLayout()
    local scale    = DB.scale or 1.0
    local iconSize = math.floor(SLOT_SIZE * scale)
    local spacing  = math.floor((DB.padding or SLOT_SPACING) * scale)
    local totalW   = (iconSize * MAX_SPELLS) + (spacing * (MAX_SPELLS - 1))
    local startX   = -(totalW / 2) + (iconSize / 2)
    -- Anchor to CENTER so icons are always vertically centered.
    local labelH  = DB.showLabels and math.floor(14 * scale) or 0
    local timerH  = math.floor(14 * scale)
    local padding = math.floor(4 * scale)
    local newW    = totalW
    local newH    = iconSize
    frame:SetSize(newW, newH)

    local gap = math.floor(2 * scale)
    local labelFontSize = math.max(6, DB.labelFontSize or 12)

    -- Position icons centered in frame
    for i, slot in ipairs(slots) do
        local xOff = startX + ((i - 1) * (iconSize + spacing))
        slot.container:SetSize(iconSize, iconSize)
        slot.container:ClearAllPoints()
        slot.container:SetPoint("CENTER", frame, "CENTER", xOff, 0)

        slot.label:SetFont("Fonts\\FRIZQT__.TTF", labelFontSize, "OUTLINE")
        slot.label:SetWidth(iconSize + 6)
        slot.label:ClearAllPoints()
        if DB.labelPos == "bottom" then
            slot.label:SetPoint("TOP", slot.container, "BOTTOM", 0, -gap)
        else
            slot.label:SetPoint("BOTTOM", slot.container, "TOP", 0, gap)
        end
        slot.label:SetShown(DB.showLabels)

        local numFontSize = math.max(8, math.floor(16 * scale))
        slot.numLabel:SetFont("Fonts\\FRIZQT__.TTF", numFontSize, "OUTLINE")
    end

    -- Timer bar positioning — stack with labels if on same side
    timerBar:ClearAllPoints()
    timerBar:SetWidth(totalW)
    timerBar:SetHeight(timerH)

    -- Anchor vertically to icon edge; stack above/below labels when on same side
    if DB.timerPos == "top" then
        if DB.showLabels and DB.labelPos == "top" then
            timerBar:SetPoint("BOTTOM", slots[2].label, "TOP", 0, math.floor(6 * scale))
        else
            timerBar:SetPoint("BOTTOM", slots[2].container, "TOP", 0, 0)
        end
    else
        if DB.showLabels and DB.labelPos == "bottom" then
            timerBar:SetPoint("TOP", slots[2].label, "BOTTOM", 0, -math.floor(6 * scale))
        else
            timerBar:SetPoint("TOP", slots[2].container, "BOTTOM", 0, 0)
        end
    end

    local timerFontSize = math.max(6, DB.timerFontSize or 12)
    timerText:SetFont("Fonts\\FRIZQT__.TTF", timerFontSize, "OUTLINE")
end

-------------------------------------------------------------------------------
-- Visuals
-------------------------------------------------------------------------------

local function ApplyVisuals()
    frame:SetBackdropColor(0, 0, 0, 0)
    frame:SetBackdropBorderColor(0, 0, 0, 0)
    timerFill:SetColorTexture(DB.timerR, DB.timerG, DB.timerB, 0.9)
end

-------------------------------------------------------------------------------
-- Display
-------------------------------------------------------------------------------

local function UpdateDisplay()
    for i = 1, MAX_SPELLS do
        local slot  = slots[i]
        local spell = trackedSpells[i]
        if spell then
            slot.icon:SetTexture(spell.texture)
            slot.icon:Show()
            slot.dim:Hide()
            slot.numLabel:Hide()
            slot.label:SetText(spell.name)
        else
            slot.icon:Hide()
            slot.dim:Show()
            slot.numLabel:Show()
            slot.label:SetText("")
        end
    end
end

local function ShowFrame()
    ApplyVisuals()
    ApplyLayout()
    UpdateDisplay()
    frame:Show()
end

local function HideFrame()
    frame:Hide()
    trackedSpells = {}
    stasisActive  = false
    armedExpiry   = nil
    timerBar:Hide()
end

-------------------------------------------------------------------------------
-- Settings panel
-------------------------------------------------------------------------------

local settingsPanel = CreateFrame("Frame", "StasisTrackerSettings", UIParent, "BackdropTemplate")
settingsPanel:SetSize(280, 564)
settingsPanel:SetPoint("CENTER")
settingsPanel:SetFrameStrata("DIALOG")
settingsPanel:SetMovable(true)
settingsPanel:EnableMouse(true)
settingsPanel:RegisterForDrag("LeftButton")
settingsPanel:SetScript("OnDragStart", settingsPanel.StartMoving)
settingsPanel:SetScript("OnDragStop",  settingsPanel.StopMovingOrSizing)
table.insert(UISpecialFrames, "StasisTrackerSettings")
settingsPanel:SetBackdrop({
    bgFile   = "Interface\\Buttons\\WHITE8X8",
    edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
    edgeSize = 14,
    insets   = { left = 4, right = 4, top = 4, bottom = 4 },
})
settingsPanel:SetBackdropColor(0.10, 0.07, 0.05, 0.97)
settingsPanel:SetBackdropBorderColor(0.75, 0.45, 0.15, 1)
settingsPanel:Hide()

local panelTitle = settingsPanel:CreateFontString(nil, "OVERLAY")
panelTitle:SetFont("Fonts\\FRIZQT__.TTF", 13, "OUTLINE")
panelTitle:SetPoint("TOP", settingsPanel, "TOP", 0, -12)
panelTitle:SetText("|cFFE8C87AStasis Tracker — Settings  ('|r|cFF40E8D0/stasis|r|cFFE8C87A')|r")

local closeBtn = CreateFrame("Button", nil, settingsPanel, "UIPanelCloseButton")
closeBtn:SetPoint("TOPRIGHT", settingsPanel, "TOPRIGHT", -2, -2)
closeBtn:SetScript("OnClick", function() settingsPanel:Hide() end)

local function MakeHeader(parent, text, yOff)
    local fs = parent:CreateFontString(nil, "OVERLAY")
    fs:SetFont("Fonts\\FRIZQT__.TTF", 10, "OUTLINE")
    fs:SetPoint("TOPLEFT", parent, "TOPLEFT", 16, yOff)
    fs:SetText("|cFFE8A040" .. text .. "|r")
    return fs
end

local function MakeSlider(parent, label, minVal, maxVal, step, yOff, onChange)
    local lbl = parent:CreateFontString(nil, "OVERLAY")
    lbl:SetFont("Fonts\\FRIZQT__.TTF", 9, "OUTLINE")
    lbl:SetPoint("TOPLEFT", parent, "TOPLEFT", 16, yOff)
    lbl:SetText(label)
    lbl:SetTextColor(0.95, 0.88, 0.75, 1)

    -- Build slider manually to avoid template version issues
    local slider = CreateFrame("Slider", nil, parent)
    slider:SetPoint("TOPLEFT", parent, "TOPLEFT", 16, yOff - 14)
    slider:SetSize(220, 16)
    slider:SetMinMaxValues(minVal, maxVal)
    slider:SetValueStep(step)
    slider:SetObeyStepOnDrag(true)
    slider:SetOrientation("HORIZONTAL")

    local bg = slider:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetColorTexture(0.15, 0.15, 0.2, 1)

    local fill = slider:CreateTexture(nil, "BORDER")
    fill:SetHeight(4)
    fill:SetPoint("LEFT", slider, "LEFT", 0, 0)
    fill:SetColorTexture(0.85, 0.55, 0.15, 1)
    slider.fill = fill

    local thumb = slider:CreateTexture(nil, "OVERLAY")
    thumb:SetSize(12, 20)
    thumb:SetColorTexture(0.95, 0.82, 0.45, 1)
    slider:SetThumbTexture(thumb)

    local valLabel = parent:CreateFontString(nil, "OVERLAY")
    valLabel:SetFont("Fonts\\FRIZQT__.TTF", 9, "OUTLINE")
    valLabel:SetPoint("LEFT", slider, "RIGHT", 6, 0)
    valLabel:SetTextColor(0.9, 0.9, 0.9, 1)

    slider:SetScript("OnValueChanged", function(self, val)
        val = math.floor(val / step + 0.5) * step
        valLabel:SetText(string.format("%.2f", val))
        local lo, hi = self:GetMinMaxValues()
        local pct = (hi == lo) and 0 or ((val - lo) / (hi - lo))
        fill:SetWidth(math.max(1, pct * self:GetWidth()))
        onChange(val)
    end)

    slider.valLabel = valLabel
    return slider
end

local function MakeCheckbox(parent, label, yOff, onChange)
    local cb = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
    cb:SetSize(24, 24)
    cb:SetPoint("TOPLEFT", parent, "TOPLEFT", 12, yOff)
    cb.text:SetText(label)
    cb.text:SetFont("Fonts\\FRIZQT__.TTF", 10, "OUTLINE")
    cb.text:SetTextColor(0.95, 0.88, 0.75, 1)
    cb:SetScript("OnClick", function(self) onChange(self:GetChecked()) end)
    return cb
end

local function MakeColorPicker(parent, label, yOff, getColor, onColorChange)
    local lbl = parent:CreateFontString(nil, "OVERLAY")
    lbl:SetFont("Fonts\\FRIZQT__.TTF", 9, "OUTLINE")
    lbl:SetPoint("TOPLEFT", parent, "TOPLEFT", 44, yOff - 7)
    lbl:SetText(label)
    lbl:SetTextColor(0.95, 0.88, 0.75, 1)

    local swatch = CreateFrame("Button", nil, parent, "BackdropTemplate")
    swatch:SetSize(24, 24)
    swatch:SetPoint("TOPLEFT", parent, "TOPLEFT", 16, yOff)
    swatch:SetBackdrop({
        bgFile   = "Interface\\Buttons\\WHITE8X8",
        edgeFile = "Interface\\Buttons\\WHITE8X8",
        edgeSize = 1,
    })

    local function refreshSwatch()
        local r, g, b = getColor()
        swatch:SetBackdropColor(r, g, b, 1)
        swatch:SetBackdropBorderColor(0, 0, 0, 1)
    end
    refreshSwatch()

    swatch:SetScript("OnClick", function()
        local r, g, b = getColor()
        ColorPickerFrame:SetupColorPickerAndShow({
            r = r, g = g, b = b,
            swatchFunc = function()
                local nr, ng, nb = ColorPickerFrame:GetColorRGB()
                onColorChange(nr, ng, nb)
                refreshSwatch()
            end,
            cancelFunc = function(prev)
                onColorChange(prev.r, prev.g, prev.b)
                refreshSwatch()
            end,
        })
    end)

    swatch.refresh = refreshSwatch
    return swatch
end

-- Built after DB is ready
local scaleSlider, showLabelsCB, timerSwatch

local function BuildSettingsPanel()
    MakeHeader(settingsPanel, "Appearance", -38)

    scaleSlider = MakeSlider(settingsPanel, "Scale", 0.5, 2.0, 0.05, -52, function(val)
        DB.scale = val
        if frame:IsShown() then ApplyLayout() end
    end)
    scaleSlider:SetValue(DB.scale)

    local paddingSlider = MakeSlider(settingsPanel, "Icon Padding", 0, 30, 1, -84, function(val)
        DB.padding = val
        if frame:IsShown() then ApplyLayout() end
    end)
    paddingSlider:SetValue(DB.padding)

    MakeHeader(settingsPanel, "Display", -138)

    showLabelsCB = MakeCheckbox(settingsPanel, "Show Spell Names", -156, function(checked)
        DB.showLabels = checked
        if frame:IsShown() then ApplyLayout() end
    end)
    showLabelsCB:SetChecked(DB.showLabels)

    -- Spell name position
    local labelPosLbl = settingsPanel:CreateFontString(nil, "OVERLAY")
    labelPosLbl:SetFont("Fonts\\FRIZQT__.TTF", 9, "OUTLINE")
    labelPosLbl:SetPoint("TOPLEFT", settingsPanel, "TOPLEFT", 16, -184)
    labelPosLbl:SetText("Spell Name Position:")
    labelPosLbl:SetTextColor(0.95, 0.88, 0.75, 1)

    local labelTopCB, labelBotCB

    labelTopCB = MakeCheckbox(settingsPanel, "Top", -202, function(checked)
        if checked then
            DB.labelPos = "top"
            labelBotCB:SetChecked(false)
            if frame:IsShown() then ApplyLayout() end
        else
            labelTopCB:SetChecked(true)
        end
    end)
    labelBotCB = MakeCheckbox(settingsPanel, "Bottom", -202, function(checked)
        if checked then
            DB.labelPos = "bottom"
            labelTopCB:SetChecked(false)
            if frame:IsShown() then ApplyLayout() end
        else
            labelBotCB:SetChecked(true)
        end
    end)
    labelTopCB:ClearAllPoints()
    labelTopCB:SetPoint("TOPLEFT", settingsPanel, "TOPLEFT", 12, -202)
    labelBotCB:ClearAllPoints()
    labelBotCB:SetPoint("TOPLEFT", settingsPanel, "TOPLEFT", 90, -202)
    labelTopCB:SetChecked(DB.labelPos ~= "bottom")
    labelBotCB:SetChecked(DB.labelPos == "bottom")

    local labelFontSlider
    labelFontSlider = MakeSlider(settingsPanel, "Spell Name Text Size", 6, 18, 1, -226, function(val)
        DB.labelFontSize = val
        if frame:IsShown() then ApplyLayout() end
    end)
    labelFontSlider:SetValue(DB.labelFontSize)

    local showTimerCB = MakeCheckbox(settingsPanel, "Toggle Duration Tracker", -280, function(checked)
        DB.showTimer = checked
        if not checked then
            timerBar:Hide()
        end
    end)
    showTimerCB:SetChecked(DB.showTimer)

    -- Timer position label
    local timerPosLbl = settingsPanel:CreateFontString(nil, "OVERLAY")
    timerPosLbl:SetFont("Fonts\\FRIZQT__.TTF", 9, "OUTLINE")
    timerPosLbl:SetPoint("TOPLEFT", settingsPanel, "TOPLEFT", 16, -308)
    timerPosLbl:SetText("Duration Bar Position:")
    timerPosLbl:SetTextColor(0.95, 0.88, 0.75, 1)

    local timerTopCB, timerBotCB

    timerTopCB = MakeCheckbox(settingsPanel, "Top", -324, function(checked)
        if checked then
            DB.timerPos = "top"
            timerBotCB:SetChecked(false)
            if frame:IsShown() then ApplyLayout() end
        else
            timerTopCB:SetChecked(true)
        end
    end)

    timerBotCB = MakeCheckbox(settingsPanel, "Bottom", -324, function(checked)
        if checked then
            DB.timerPos = "bottom"
            timerTopCB:SetChecked(false)
            if frame:IsShown() then ApplyLayout() end
        else
            timerBotCB:SetChecked(true)
        end
    end)

    timerTopCB:ClearAllPoints()
    timerTopCB:SetPoint("TOPLEFT", settingsPanel, "TOPLEFT", 12, -324)
    timerBotCB:ClearAllPoints()
    timerBotCB:SetPoint("TOPLEFT", settingsPanel, "TOPLEFT", 90, -324)

    timerTopCB:SetChecked(DB.timerPos == "top")
    timerBotCB:SetChecked(DB.timerPos ~= "top")

    timerSwatch = MakeColorPicker(
        settingsPanel, "Duration Bar Color", -352,
        function() return DB.timerR, DB.timerG, DB.timerB end,
        function(r, g, b)
            DB.timerR, DB.timerG, DB.timerB = r, g, b
            timerFill:SetColorTexture(r, g, b, 0.9)
        end
    )

    local timerFontSlider
    timerFontSlider = MakeSlider(settingsPanel, "Duration Bar Text Size", 6, 24, 1, -390, function(val)
        DB.timerFontSize = val
        if frame:IsShown() then ApplyLayout() end
    end)
    timerFontSlider:SetValue(DB.timerFontSize)

    MakeHeader(settingsPanel, "Actions", -438)

    -- Helper: small panel button
    local function MakePanelButton(label, xAnchor, xOff, yOff, onClick)
        local btn = CreateFrame("Button", nil, settingsPanel, "UIPanelButtonTemplate")
        btn:SetSize(78, 24)
        btn:SetPoint(xAnchor, settingsPanel, "TOPLEFT", xOff, yOff)
        btn:SetText(label)
        btn:SetScript("OnClick", onClick)
        return btn
    end

    -- Preview button
    MakePanelButton("Preview", "TOPLEFT", 16, -456, function()
        testMode     = true
        stasisActive = true
        trackedSpells = {}
        ShowFrame()
        if DB.showTimer then timerBar:Show() end
    end)

    -- Hide button
    MakePanelButton("Hide", "TOPLEFT", 101, -456, function()
        testMode = false
        timerBar:Hide()
        HideFrame()
    end)

    -- Reset Position button
    MakePanelButton("Reset Pos", "TOPLEFT", 186, -456, function()
        frame:ClearAllPoints()
        frame:SetPoint("CENTER", UIParent, "CENTER", 0, 180)
        DB.posX, DB.posY = 0, 180
        print("|cFFB388FFStasisTracker|r position reset.")
    end)

    -- Reset Defaults button
    local lockedCB = MakeCheckbox(settingsPanel, "Lock Position", -486, function(checked)
        DB.locked = checked
        frame:SetMovable(not checked)
    end)
    lockedCB:SetChecked(DB.locked)

    local showMinimapCB = MakeCheckbox(settingsPanel, "Minimap Button", -486, function(checked)
        DB.showMinimap = checked
        if icon then
            if checked then icon:Show("StasisTracker") else icon:Hide("StasisTracker") end
        end
    end)
    showMinimapCB:ClearAllPoints()
    showMinimapCB:SetPoint("TOPLEFT", settingsPanel, "TOPLEFT", 140, -486)
    showMinimapCB:SetChecked(DB.showMinimap)

    local resetBtn = CreateFrame("Button", nil, settingsPanel, "UIPanelButtonTemplate")
    resetBtn:SetSize(248, 24)
    resetBtn:SetPoint("TOPLEFT", settingsPanel, "TOPLEFT", 16, -512)
    resetBtn:SetText("Reset All Settings to Defaults")
    resetBtn:SetScript("OnClick", function()
        for k, v in pairs(DEFAULTS) do DB[k] = v end
        scaleSlider:SetValue(DB.scale)
        showLabelsCB:SetChecked(DB.showLabels)
        labelTopCB:SetChecked(DB.labelPos ~= "bottom")
        labelBotCB:SetChecked(DB.labelPos == "bottom")
        showTimerCB:SetChecked(DB.showTimer)
        timerTopCB:SetChecked(DB.timerPos == "top")
        timerBotCB:SetChecked(DB.timerPos ~= "top")
        timerFill:SetColorTexture(DB.timerR, DB.timerG, DB.timerB, 0.9)
        timerSwatch.refresh()
        lockedCB:SetChecked(DB.locked)
        labelFontSlider:SetValue(DB.labelFontSize)
        timerFontSlider:SetValue(DB.timerFontSize)
        showMinimapCB:SetChecked(DB.showMinimap)
        if icon then
            if DB.showMinimap then icon:Show("StasisTracker") else icon:Hide("StasisTracker") end
        end
        paddingSlider:SetValue(DB.padding)
        frame:ClearAllPoints()
        frame:SetPoint("CENTER", UIParent, "CENTER", DB.posX, DB.posY)
        ApplyVisuals()
        ApplyLayout()
        UpdateDisplay()
        print("|cFFB388FFStasisTracker|r settings reset to defaults.")
    end)
end

-------------------------------------------------------------------------------
-- Aura check
-------------------------------------------------------------------------------

local function CheckStasisAura()
    if not (C_UnitAuras and C_UnitAuras.GetPlayerAuraBySpellID) then return nil end
    if C_UnitAuras.GetPlayerAuraBySpellID(STASIS_RECORD_ID) then return "record" end
    if C_UnitAuras.GetPlayerAuraBySpellID(STASIS_ARMED_ID)  then return "armed"  end
    return nil
end

-------------------------------------------------------------------------------
-- Spell tracking
-------------------------------------------------------------------------------

local function GetSpellData(spellID)
    if C_Spell and C_Spell.GetSpellInfo then
        local info = C_Spell.GetSpellInfo(spellID)
        if info then return info.name, info.iconID end
    end
    local name, _, texture = GetSpellInfo(spellID)
    return name, texture
end

local lastAddedTime = {}  -- spellName -> GetTime(), deduplicates by name across variant IDs

local function TryAddSpell(spellID)
    if not stasisActive then return end
    if not ALLOWED_SPELLS[spellID] then return end
    if #trackedSpells >= MAX_SPELLS then return end
    local name, texture = GetSpellData(spellID)
    if not name then return end
    -- Deduplicate by name: catches cases where SUCCEEDED and EMPOWER_STOP
    -- fire with different spellIDs for the same spell (e.g. Dream Breath variants)
    local now = GetTime()
    if lastAddedTime[name] and (now - lastAddedTime[name]) < 1 then return end
    lastAddedTime[name] = now
    table.insert(trackedSpells, { id = spellID, name = name, texture = texture })
    UpdateDisplay()
end

-- Non-channeled spells: fires when cast bar completes
-- Dedup in TryAddSpell handles cases where EMPOWER_STOP also fires for the same spell
local function OnSpellCastSucceeded(unit, _, spellID)
    if unit ~= "player" then return end
    TryAddSpell(spellID)
end

-- Channeled spells: note the spell when channel begins
local function OnChannelStart(unit, _, spellID)
    if unit ~= "player" then return end
    if not stasisActive then return end
    if not ALLOWED_SPELLS[spellID] then return end
    pendingChannel = spellID
end

-- Channel finished naturally: now safe to track it
local function OnChannelStop(unit, _, spellID)
    if unit ~= "player" then return end
    if pendingChannel == spellID then
        TryAddSpell(spellID)
        pendingChannel = nil
    end
end

-- Cast was cancelled or interrupted: discard pending channel
local function OnCastInterrupted(unit, _, spellID)
    if unit ~= "player" then return end
    if pendingChannel == spellID then
        pendingChannel = nil
    end
end

-- Empowered spell stopped: track it if stasis is active
local function OnEmpowerStop(unit, _, spellID)
    if unit ~= "player" then return end
    TryAddSpell(spellID)
end

-------------------------------------------------------------------------------
-- Events
-------------------------------------------------------------------------------


-------------------------------------------------------------------------------
-- Minimap button (LibDataBroker + LibDBIcon)
-------------------------------------------------------------------------------

LDB = LibStub("LibDataBroker-1.1"):NewDataObject("StasisTracker", {
    type  = "launcher",
    label = "Stasis Tracker",
    icon  = "Interface\\AddOns\\StasisTracker\\StasisTracker",
    OnClick = function(self, btn)
        if btn == "LeftButton" then
            if settingsPanel:IsShown() then settingsPanel:Hide() else settingsPanel:Show() end
        end
    end,
    OnTooltipShow = function(tooltip)
        tooltip:AddLine("Stasis Tracker")
        tooltip:AddLine("|cFFAAAAAELeft-click:|r Toggle Settings", 1, 1, 1)
    end,
})

UpdateMinimapPos = function() end  -- position handled by LibDBIcon

icon = LibStub("LibDBIcon-1.0")

local eventFrame = CreateFrame("Frame")
eventFrame:RegisterEvent("ADDON_LOADED")
eventFrame:RegisterEvent("UNIT_AURA")
eventFrame:RegisterEvent("UNIT_SPELLCAST_START")
eventFrame:RegisterEvent("UNIT_SPELLCAST_SUCCEEDED")
eventFrame:RegisterEvent("UNIT_SPELLCAST_CHANNEL_START")
eventFrame:RegisterEvent("UNIT_SPELLCAST_CHANNEL_STOP")
eventFrame:RegisterEvent("UNIT_SPELLCAST_INTERRUPTED")
eventFrame:RegisterEvent("UNIT_SPELLCAST_FAILED")
eventFrame:RegisterEvent("UNIT_SPELLCAST_EMPOWER_STOP")
eventFrame:RegisterEvent("PLAYER_ENTERING_WORLD")

eventFrame:SetScript("OnEvent", function(self, event, arg1, arg2, arg3)
    if event == "ADDON_LOADED" and arg1 == ADDON_NAME then
        StasisTrackerDB = StasisTrackerDB or {}
        DB = StasisTrackerDB
        applyDefaults(DB, DEFAULTS)
        icon:Register("StasisTracker", LDB, DB)
        if not DB.showMinimap then icon:Hide("StasisTracker") end


        frame:ClearAllPoints()
        frame:SetPoint("CENTER", UIParent, "CENTER", DB.posX, DB.posY)

        BuildSettingsPanel()
        ApplyVisuals()
        ApplyLayout()

        print("|cFFB388FFStasisTracker|r loaded.  /stasis to open settings.")

    elseif event == "PLAYER_ENTERING_WORLD" then
        -- Reset all state cleanly on every zone/load
        testMode      = false
        stasisActive  = false
        armedExpiry   = nil
        lastAddedTime = {}
        trackedSpells = {}
        HideFrame()
        timerBar:Hide()

    elseif event == "UNIT_AURA" then
        if arg1 ~= "player" then return end
        if testMode then return end

        local phase = CheckStasisAura()

        if phase and not stasisActive then
            stasisActive = true
            if phase == "record" then trackedSpells = {} end
            ShowFrame()

        elseif phase == "armed" and stasisActive then
            -- Transition to armed phase: start the timer bar
            if not testMode and DB.showTimer then
                local aura = C_UnitAuras.GetPlayerAuraBySpellID(STASIS_ARMED_ID)
                if aura and aura.expirationTime then
                    armedExpiry = aura.expirationTime
                    timerBar:Show()
                end
            end

        elseif not phase and stasisActive then
            stasisActive = false
            armedExpiry  = nil
            lastAddedTime = {}
            timerBar:Hide()
            HideFrame()
        end

    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
        OnSpellCastSucceeded(arg1, arg2, arg3)
    elseif event == "UNIT_SPELLCAST_CHANNEL_START" then
        OnChannelStart(arg1, arg2, arg3)
    elseif event == "UNIT_SPELLCAST_CHANNEL_STOP" then
        OnChannelStop(arg1, arg2, arg3)
    elseif event == "UNIT_SPELLCAST_INTERRUPTED" or event == "UNIT_SPELLCAST_FAILED" then
        OnCastInterrupted(arg1, arg2, arg3)
    elseif event == "UNIT_SPELLCAST_EMPOWER_STOP" then
        OnEmpowerStop(arg1, arg2, arg3, arg4)

    end
end)
-------------------------------------------------------------------------------
-- Slash commands
-------------------------------------------------------------------------------

SLASH_STASISTRACKER1 = "/stasis"
SLASH_STASISTRACKERDEBUG1 = "/stasisdebug"
SlashCmdList["STASISTRACKERDEBUG"] = function()
    print("|cFFB388FFStasisTracker Debug:|r")
    print("  stasisActive = " .. tostring(stasisActive))
    print("  testMode     = " .. tostring(testMode))
    print("  trackedSpells count = " .. #trackedSpells)
    print("  armedExpiry  = " .. tostring(armedExpiry))
    local phase = CheckStasisAura()
    print("  CheckStasisAura() = " .. tostring(phase))
    local rec = C_UnitAuras.GetPlayerAuraBySpellID(STASIS_RECORD_ID)
    local arm = C_UnitAuras.GetPlayerAuraBySpellID(STASIS_ARMED_ID)
    print("  Record aura (370537) = " .. tostring(rec ~= nil))
    print("  Armed aura  (370562) = " .. tostring(arm ~= nil))
    print("  IsInGroup(0) = " .. tostring(IsInGroup(0)))
    print("  IsInGroup(1) = " .. tostring(IsInGroup(1)))
    print("  frame shown  = " .. tostring(frame:IsShown()))
end

SlashCmdList["STASISTRACKER"] = function()
    settingsPanel:SetShown(not settingsPanel:IsShown())
end
