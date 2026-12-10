local addonName, QS = ...

local type, pairs, ipairs, pcall, setmetatable, tostring = type, pairs, ipairs, pcall, setmetatable, tostring
local max, min, abs, floor, tonumber = math.max, math.min, math.abs, math.floor, tonumber
local format = string.format
local tinsert = table.insert
local L = QS.L

--[[
    Görsel altyapı ve tema motoru.

    Tema (QuestScopeDB.uiStyle):
      "blizzard"   (varsayılan) Blizzard'ın klasik BackdropTemplate dokuları: UI-DialogBox-Background-Dark +
                   UI-DialogBox-Gold-Border (pencereler), UI-Tooltip-Border (kartlar), altın başlık (GameFontNormal),
                   UI-QuestTitleHighlight başlık şeridi, klasik kapatma ve dişli düğmeleri.
      "minimalist" Kenarlık ve çerçeve sanatı yok; yalnızca fare üzerindeyken (OnEnter/OnLeave + fare konumu
                   yoklaması) hafif yarı saydam siyah zemin. Tüm metinler OUTLINE + SetShadowOffset(1,-1) +
                   SetShadowColor(0,0,0,1) ile parlak zeminde okunur.

    Genel API (nokta çağrısı): ApplyTheme(frame[, stil]), CreateThemedWindow, CreateScrollArea,
    CreateAnimatedProgressBar, CreateSearchBox, CreateToggleCard. Eski iki nokta (UI:Yöntem) çağrıları
    (CreatePanel, CreateScrollFrame, CreateProgressBar, CreateToggle...) uyumluluk için korunur.

    XML şablonları (UI/Frames.xml) QuestScopeUI.* işlevlerini çağırır; bu, XML için gereken tek küresel isimdir.

    Dahili mesajlar: QS_STYLE_CHANGED (stil adı)
]]

local UI = {}
QS.UI = UI
_G.QuestScopeUI = UI

local WHITE = "Interface\\Buttons\\WHITE8X8"
local BAR_TEXTURE = "Interface\\TargetingFrame\\UI-StatusBar"

-- UI:Yöntem ve UI.Yöntem çağrılarının ikisini de kabul etmek için ilk argümanı ayıklar.
local function unself(first, ...)
    if first == UI then return ... end
    return first, ...
end

---------------------------------------------------------------------------
-- Tema tanımları
---------------------------------------------------------------------------
local SMALL_BACKDROP = {
    bgFile = WHITE,
    edgeFile = WHITE,
    edgeSize = 1,
    insets = { left = 1, right = 1, top = 1, bottom = 1 },
}

local THEMES = {
    blizzard = {
        label = "Blizzard-like",
        minimalist = false,
        outlined = false,
        titleInset = 10,
        titleHeight = 26,
        bodyInset = 6,
        framePad = 14,
        titleBg = { 0, 0, 0, 0.3 },
        strip = { 1, 0.82, 0.25, 0.55 },
        window = {
            backdrop = {
                bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background-Dark",
                edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Gold-Border",
                tile = true, tileSize = 32, edgeSize = 32,
                insets = { left = 11, right = 12, top = 12, bottom = 11 },
            },
            bg = { 1, 1, 1, 1 },
            border = { 1, 1, 1, 1 },
        },
        card = {
            backdrop = {
                bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
                edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
                tile = true, tileSize = 16, edgeSize = 14,
                insets = { left = 3, right = 3, top = 3, bottom = 3 },
            },
            bg = { 0.08, 0.08, 0.1, 0.9 },
            border = { 0.75, 0.65, 0.4, 1 },
        },
        smallBorder = { 0.6, 0.5, 0.25, 1 },
        switchOn = { 0.12, 0.5, 0.18, 1 },
        switchOff = { 0.28, 0.28, 0.3, 1 },
        switchKnob = { 0.95, 0.95, 0.95, 1 },
        stateOn = { 0.35, 1, 0.45 },
        stateOff = { 0.62, 0.62, 0.62 },
        choiceBg = { 0.1, 0.1, 0.12, 0.9 },
        choiceSelected = { 0.25, 0.2, 0.06, 0.95 },
        marker = { 1, 0.82, 0, 1 },
        tabNormal = { 0.4, 0.4, 0.4, 1 },
        tabSelected = { 1, 0.82, 0, 1 },
        barFill = { 0.1, 0.55, 0.15, 1 },
        barBg = { 0, 0, 0, 0.6 },
        scrollTrack = { 0, 0, 0, 0.4 },
        scrollThumb = { 0.6, 0.5, 0.25, 0.9 },
        iconAlpha = 1,
        text = { title = { 1, 0.82, 0 }, body = { 0.95, 0.95, 0.95 }, muted = { 0.62, 0.62, 0.62 } },
    },
    minimalist = {
        label = "Minimalist",
        minimalist = true,
        outlined = true,
        titleInset = 2,
        titleHeight = 24,
        bodyInset = 4,
        framePad = 8,
        titleBg = { 0, 0, 0, 0 },
        strip = nil,
        window = {},
        card = {},
        hoverAlpha = 0.55,
        smallBorder = { 1, 1, 1, 0.18 },
        switchOn = { 0.2, 0.6, 0.3, 0.8 },
        switchOff = { 0.4, 0.4, 0.42, 0.6 },
        switchKnob = { 1, 1, 1, 1 },
        stateOn = { 0.4, 1, 0.5 },
        stateOff = { 0.72, 0.72, 0.72 },
        choiceBg = { 1, 1, 1, 0.05 },
        choiceSelected = { 1, 1, 1, 0.16 },
        marker = { 1, 1, 1, 1 },
        tabNormal = { 0.6, 0.6, 0.6, 1 },
        tabSelected = { 1, 1, 1, 1 },
        barFill = { 0.25, 0.75, 0.4, 1 },
        barBg = { 0, 0, 0, 0.5 },
        scrollTrack = { 1, 1, 1, 0.05 },
        scrollThumb = { 1, 1, 1, 0.3 },
        iconAlpha = 0.75,
        text = { title = { 1, 1, 1 }, body = { 0.95, 0.95, 0.95 }, muted = { 0.72, 0.72, 0.72 } },
    },
}

UI.STYLES = THEMES
UI.STYLE_ORDER = { "blizzard", "minimalist" }
local DEFAULT_STYLE = "blizzard"

local function normalizeStyle(name)
    if name == "minimal" then return "minimalist" end -- eski ayar adı
    if THEMES[name] then return name end
    return nil
end

-- QuestScopeDB.uiStyle; veritabanı hazır olmadan önce SavedVariables tablosundan okunur.
function UI:GetStyleName()
    local db = QS.db or _G.QuestScopeDB
    return normalizeStyle(type(db) == "table" and db.uiStyle) or DEFAULT_STYLE
end

function UI:GetStyle()
    return THEMES[self:GetStyleName()]
end

---------------------------------------------------------------------------
-- Düşük seviyeli yardımcılar
---------------------------------------------------------------------------
local function setColor(texture, color)
    local r, g, b, a = color[1], color[2], color[3], color[4] or 1
    if texture.SetColorTexture then
        texture:SetColorTexture(r, g, b, a)
    else
        texture:SetTexture(WHITE)
        texture:SetVertexColor(r, g, b, a)
    end
end

local function ensureBackdrop(frame)
    if frame.SetBackdrop then return true end
    local mixin = _G.BackdropTemplateMixin
    if not mixin then return false end
    for key, value in pairs(mixin) do
        frame[key] = value
    end
    if frame.OnBackdropLoaded then frame:OnBackdropLoaded() end
    if frame.OnBackdropSizeChanged then frame:HookScript("OnSizeChanged", frame.OnBackdropSizeChanged) end
    return true
end

-- spec: { backdrop = {...}|nil, bg = {r,g,b,a}, border = {r,g,b,a} }. backdrop yoksa kenarlık/zemin kaldırılır.
local function applyBackdrop(frame, spec)
    local hasBackdrop = spec.backdrop ~= nil
    if not ensureBackdrop(frame) then
        local fallback = frame.qsFallbackBg
        if hasBackdrop and not fallback then
            fallback = frame:CreateTexture(nil, "BACKGROUND")
            fallback:SetAllPoints()
            frame.qsFallbackBg = fallback
        end
        if fallback then
            if hasBackdrop then
                setColor(fallback, spec.bg)
                fallback:Show()
            else
                fallback:Hide()
            end
        end
        return
    end
    if hasBackdrop then
        frame:SetBackdrop(spec.backdrop)
        frame:SetBackdropColor(spec.bg[1], spec.bg[2], spec.bg[3], spec.bg[4] or 1)
        frame:SetBackdropBorderColor(spec.border[1], spec.border[2], spec.border[3], spec.border[4] or 1)
    else
        frame:SetBackdrop(nil)
    end
end

local function attach(frame, methods)
    for name, method in pairs(methods) do
        frame[name] = method
    end
end

local function applyTextStyle(fontString, kind, theme)
    local base = fontString.qsBase
    if base[1] then
        if theme.outlined then
            fontString:SetFont(STANDARD_TEXT_FONT or base[1], base[2], "OUTLINE")
            fontString:SetShadowOffset(1, -1)
            fontString:SetShadowColor(0, 0, 0, 1)
        else
            fontString:SetFont(base[1], base[2], base[3] or "")
            fontString:SetShadowOffset(base[4] or 0, base[5] or 0)
            fontString:SetShadowColor(base[6] or 0, base[7] or 0, base[8] or 0, base[9] or 0)
        end
    end
    local color = theme.text[kind] or theme.text.body
    fontString:SetTextColor(color[1], color[2], color[3])
end

---------------------------------------------------------------------------
-- Fare üzerinde beliren zemin (minimalist)
---------------------------------------------------------------------------
local hoverFrames = setmetatable({}, { __mode = "k" }) -- çerçeve -> true
local hoverDriver = CreateFrame("Frame")
hoverDriver:Hide()
hoverDriver.accum = 0

local function hoverTexture(frame)
    local texture = frame.HoverBg
    if not texture then
        texture = frame:CreateTexture(nil, "BACKGROUND", nil, -8)
        texture:SetAllPoints()
        texture:SetColorTexture(0, 0, 0, 1)
        texture:SetAlpha(0)
        frame.HoverBg = texture
        frame.qsHoverAlpha = 0
    end
    return texture
end

local function hoverTarget(frame, theme)
    if frame.qsAlwaysBg then return theme.hoverAlpha or 0.55 end
    if frame.qsHoverOver or (frame.IsMouseOver and frame:IsMouseOver()) then return theme.hoverAlpha or 0.55 end
    return 0
end

hoverDriver:SetScript("OnUpdate", function(self, elapsed)
    self.accum = self.accum + elapsed
    if self.accum < 0.03 then return end
    local dt = self.accum
    self.accum = 0
    local theme = UI:GetStyle()
    local any = false
    for frame in pairs(hoverFrames) do
        any = true
        if frame:IsVisible() then
            local texture = hoverTexture(frame)
            local current = frame.qsHoverAlpha or 0
            local target = hoverTarget(frame, theme)
            if abs(target - current) > 0.01 then
                current = current + (target - current) * min(1, dt * 14)
            else
                current = target
            end
            frame.qsHoverAlpha = current
            texture:SetAlpha(current)
        end
    end
    if not any then self:Hide() end
end)

-- enabled: minimalist hover zemini bu çerçevede etkin mi.
local function setHover(frame, enabled)
    if enabled then
        hoverTexture(frame):Show()
        hoverFrames[frame] = true
        hoverDriver:Show()
    else
        hoverFrames[frame] = nil
        if frame.HoverBg then
            frame.HoverBg:SetAlpha(0)
            frame.HoverBg:Hide()
        end
        frame.qsHoverAlpha = 0
    end
end

local function hookHover(frame)
    if frame.qsHoverHooked then return end
    frame.qsHoverHooked = true
    frame:HookScript("OnEnter", function(self) self.qsHoverOver = true end)
    frame:HookScript("OnLeave", function(self) self.qsHoverOver = false end)
end

---------------------------------------------------------------------------
-- Kayıt defteri ve tema uygulama
---------------------------------------------------------------------------
local frameRegistry = setmetatable({}, { __mode = "k" }) -- çerçeve -> rol
local textRegistry = setmetatable({}, { __mode = "k" })  -- metin -> tür
local ROLE_APPLY = {}

-- Bir çerçeveye (kayıtlı rolüne göre) temayı uygular. style: tema adı ("blizzard"|"minimalist");
-- verilmezse etkin tema kullanılır.
function UI.ApplyTheme(frame, style)
    local name = normalizeStyle(style) or UI:GetStyleName()
    local role = frameRegistry[frame]
    local apply = role and ROLE_APPLY[role]
    if apply then apply(frame, THEMES[name]) end
    frame.qsThemeName = name
end

function UI:ApplyStyle(frame)
    UI.ApplyTheme(frame)
end

function UI:Register(frame, role)
    frameRegistry[frame] = role
    UI.ApplyTheme(frame)
end

-- Metni tema sistemine kaydeder. kind: "title" | "body" | "muted"
function UI:StyleText(fontString, kind)
    if not fontString then return end
    if not fontString.qsBase then
        local font, size, flags = fontString:GetFont()
        local ox, oy = fontString:GetShadowOffset()
        local sr, sg, sb, sa = fontString:GetShadowColor()
        fontString.qsBase = { font, size, flags, ox, oy, sr, sg, sb, sa }
    end
    textRegistry[fontString] = kind or "body"
    applyTextStyle(fontString, kind or "body", self:GetStyle())
end

function UI:RestyleAll()
    local theme = self:GetStyle()
    -- Önce metinler, sonra çerçeveler: sekme gibi rollerin kendi metin rengi son sözü söyler.
    for fontString, kind in pairs(textRegistry) do
        applyTextStyle(fontString, kind, theme)
    end
    for frame, role in pairs(frameRegistry) do
        local apply = ROLE_APPLY[role]
        if apply then apply(frame, theme) end
    end
end

function UI:SetStyle(name)
    name = normalizeStyle(name)
    if not name then return false end
    if QS.db then QS.db.uiStyle = name end
    self:RestyleAll()
    QS.Events:Send("QS_STYLE_CHANGED", name)
    return true
end

-- Veritabanı hazır: eski settings.style değerini uiStyle'a taşır.
function UI:OnDBReady()
    local db = QS.db
    if db and db.settings then
        local legacy = db.settings.style
        if legacy ~= nil then
            if legacy == "minimal" or legacy == "minimalist" then db.uiStyle = "minimalist" end
            db.settings.style = nil
        end
    end
    self:RestyleAll()
end

QS.Events:Subscribe("QS_DB_READY", UI, "OnDBReady")

---------------------------------------------------------------------------
-- Rol uygulayıcıları
---------------------------------------------------------------------------
-- Pencere başına (yalnızca blizzard temasında) çerçeve ve ölçü geçersiz kılma:
-- frame.qsWindowSpec(theme) -> { backdrop, bg, border }; frame.qsMetrics = { titleInset, titleHeight, bodyInset, framePad }
ROLE_APPLY.panel = function(frame, theme)
    local custom = not theme.minimalist
    local metrics = custom and frame.qsMetrics or nil
    local function metric(key)
        return metrics and metrics[key] or theme[key]
    end

    if theme.minimalist then
        applyBackdrop(frame, {})
        setHover(frame, true)
    else
        local spec = frame.qsWindowSpec and frame.qsWindowSpec(theme) or theme.window
        applyBackdrop(frame, spec)
        setHover(frame, false)
    end

    local bar = frame.TitleBar
    if bar then
        bar:ClearAllPoints()
        bar:SetPoint("TOPLEFT", frame, "TOPLEFT", metric("titleInset"), -metric("titleInset"))
        bar:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -metric("titleInset"), -metric("titleInset"))
        bar:SetHeight(metric("titleHeight"))
    end
    local body = frame.Body
    if body and bar then
        body:ClearAllPoints()
        body:SetPoint("TOPLEFT", bar, "BOTTOMLEFT", metric("bodyInset"), -6)
        body:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -(metric("framePad") + 2), metric("framePad"))
    end
    if frame.ResizeGrip then frame.ResizeGrip:SetAlpha(theme.minimalist and 0.5 or 1) end
end

ROLE_APPLY.titlebar = function(bar, theme)
    setColor(bar.Bg, theme.titleBg)
    if theme.strip then
        bar.Strip:SetVertexColor(theme.strip[1], theme.strip[2], theme.strip[3], theme.strip[4])
        bar.Strip:Show()
    else
        bar.Strip:Hide()
    end
end

ROLE_APPLY.card = function(frame, theme)
    if theme.minimalist then
        applyBackdrop(frame, {})
        setHover(frame, true)
    else
        applyBackdrop(frame, theme.card)
        setHover(frame, false)
    end
end

ROLE_APPLY.close = function(button, theme)
    local normal = button:GetNormalTexture()
    if normal then
        normal:SetDesaturated(theme.outlined)
        normal:SetAlpha(theme.iconAlpha)
    end
end

ROLE_APPLY.nativeclose = function(button, theme)
    button:SetAlpha(theme.minimalist and 0.7 or 1)
    local normal = button:GetNormalTexture()
    if normal then normal:SetDesaturated(theme.minimalist) end
end

ROLE_APPLY.gear = function(button, theme)
    local normal = button:GetNormalTexture()
    if normal then normal:SetAlpha(theme.iconAlpha) end
end

ROLE_APPLY.toggle = function(button, theme)
    local checked = button.qsChecked
    applyBackdrop(button, {
        backdrop = SMALL_BACKDROP,
        bg = { 0, 0, 0, 0 },
        border = theme.smallBorder,
    })
    setColor(button.Track, checked and theme.switchOn or theme.switchOff)
    setColor(button.Knob, theme.switchKnob)
    local color = checked and theme.stateOn or theme.stateOff
    button.Label:SetTextColor(color[1], color[2], color[3])

    -- Düğme açıkken sağda, kapalıyken solda; durum metni karşı tarafta
    local size = max(8, button:GetHeight() - 8)
    button.Knob:SetSize(size, size)
    button.Knob:ClearAllPoints()
    button.Label:ClearAllPoints()
    if checked then
        button.Knob:SetPoint("RIGHT", button, "RIGHT", -4, 0)
        button.Label:SetPoint("RIGHT", button.Knob, "LEFT", -4, 0)
        button.Label:SetPoint("LEFT", button, "LEFT", 4, 0)
    else
        button.Knob:SetPoint("LEFT", button, "LEFT", 4, 0)
        button.Label:SetPoint("LEFT", button.Knob, "RIGHT", 4, 0)
        button.Label:SetPoint("RIGHT", button, "RIGHT", -4, 0)
    end
end

ROLE_APPLY.choice = function(button, theme)
    applyBackdrop(button, {
        backdrop = SMALL_BACKDROP,
        bg = button.qsSelected and theme.choiceSelected or theme.choiceBg,
        border = theme.smallBorder,
    })
    setColor(button.Marker, theme.marker)
    button.Marker:SetShown(button.qsSelected and true or false)
end

ROLE_APPLY.tab = function(button, theme)
    local color = button.qsSelected and theme.tabSelected or theme.tabNormal
    setColor(button.Underline, color)
    button.Underline:SetShown(button.qsSelected and true or false)
    button.Label:SetTextColor(color[1], color[2], color[3])
end

ROLE_APPLY.bar = function(bar, theme)
    setColor(bar.Background, theme.barBg)
    bar:SetStatusBarColor(theme.barFill[1], theme.barFill[2], theme.barFill[3], theme.barFill[4])
end

ROLE_APPLY.scroll = function(scroll, theme)
    local bar = scroll.ScrollBar
    if not bar then return end
    if bar.Track then
        setColor(bar.Track, theme.scrollTrack)
        local thumb = bar:GetThumbTexture()
        if thumb then setColor(thumb, theme.scrollThumb) end
    else
        bar:SetAlpha(theme.minimalist and 0.6 or 1) -- Blizzard kaydırma çubuğu: yalnızca saydamlık
    end
end

ROLE_APPLY.edit = function(box, theme)
    applyBackdrop(box, { backdrop = SMALL_BACKDROP, bg = theme.choiceBg, border = theme.smallBorder })
    if box.Icon then box.Icon:SetAlpha(theme.minimalist and 0.7 or 0.9) end
end

---------------------------------------------------------------------------
-- Kapatma ve dişli düğmeleri
---------------------------------------------------------------------------
function UI.CloseButton_OnLoad(self)
    self:SetNormalTexture("Interface\\Buttons\\UI-Panel-MinimizeButton-Up")
    self:SetPushedTexture("Interface\\Buttons\\UI-Panel-MinimizeButton-Down")
    self:SetHighlightTexture("Interface\\Buttons\\UI-Panel-MinimizeButton-Highlight", "ADD")
    UI:Register(self, "close")
end

function UI.CloseButton_OnClick(self)
    local target = self.closeTarget or self:GetParent()
    if target and target.Hide then target:Hide() end
end

-- Dişli düğmesi simgesi: Interface\Buttons\UI-OptionsButton
function UI.GearButton_OnLoad(self)
    self:SetNormalTexture("Interface\\Buttons\\UI-OptionsButton")
    self:SetPushedTexture("Interface\\Buttons\\UI-OptionsButton")
    local pushed = self:GetPushedTexture()
    if pushed then pushed:SetVertexColor(0.7, 0.7, 0.7) end
    self:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
    UI:Register(self, "gear")
end

function UI.GearButton_OnClick(self)
    if self.onClick then
        self.onClick(self)
    elseif QS.Settings then
        QS.Settings:Toggle()
    end
end

function UI.GearButton_OnEnter(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:SetText("QuestScope")
    GameTooltip:AddLine(self.tooltipText or L["Ayarları aç (/qs)"], 1, 1, 1)
    GameTooltip:Show()
end

function UI.GearButton_OnLeave()
    GameTooltip:Hide()
end

-- Dişli şablonlu bir düğmenin simgesini (kırpılmış simge dokusu) değiştirir.
function UI:SetIconButtonTexture(button, path)
    button:SetNormalTexture(path)
    button:GetNormalTexture():SetTexCoord(0.08, 0.92, 0.08, 0.92)
    button:SetPushedTexture(path)
    local pushed = button:GetPushedTexture()
    pushed:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    pushed:SetVertexColor(0.65, 0.65, 0.65)
    UI.ApplyTheme(button)
end

---------------------------------------------------------------------------
-- Başlık çubuğu ve pencere
---------------------------------------------------------------------------
function UI.TitleBar_OnLoad(self)
    UI:Register(self, "titlebar")
    UI:StyleText(self.Title, "title")
    self:RegisterForDrag("LeftButton")
    self:SetScript("OnDragStart", function(bar)
        local panel = bar:GetParent()
        if panel.qsDraggable then panel:StartMoving() end
    end)
    self:SetScript("OnDragStop", function(bar)
        local panel = bar:GetParent()
        panel:StopMovingOrSizing()
        if panel.OnMoved then panel:OnMoved() end
    end)
end

local PanelMethods = {}

function PanelMethods:SetTitle(text)
    self.TitleBar.Title:SetText(text)
end

function PanelMethods:SetDraggable(enabled)
    self.qsDraggable = enabled and true or false
    self:SetMovable(self.qsDraggable)
    self:SetClampedToScreen(true)
    if self.qsDraggable then
        self:RegisterForDrag("LeftButton")
    end
end

function PanelMethods:GetBody()
    return self.Body
end

function UI.Panel_OnLoad(self)
    attach(self, PanelMethods)
    self:SetScript("OnDragStart", function(panel)
        if panel.qsDraggable then panel:StartMoving() end
    end)
    self:SetScript("OnDragStop", function(panel)
        panel:StopMovingOrSizing()
        if panel.OnMoved then panel:OnMoved() end
    end)
    hookHover(self)
    self.TitleBar.CloseButton.closeTarget = self
    UI:Register(self, "panel")
end

local panelHooks = {}

-- Oluşturulan her pencere için çağrılacak işlev kaydeder (ör. ControllerDriver açılış takibi).
function UI:OnPanelCreated(callback)
    panelHooks[#panelHooks + 1] = callback
end

-- Blizzard UIPanelCloseButton varsa onunla değiştirir; yoksa şablonun kendi düğmesi kalır.
local function installNativeClose(panel)
    local bar = panel.TitleBar
    local ok, native = pcall(CreateFrame, "Button", nil, bar, "UIPanelCloseButton")
    if not (ok and native) then return end
    bar.CloseButton:Hide()
    bar.CloseButton = native
    native:SetSize(24, 24)
    native:ClearAllPoints()
    native:SetPoint("RIGHT", bar, "RIGHT", 2, 0)
    native.closeTarget = panel
    -- Şablonun OnClick'i ebeveyni (başlık çubuğunu) gizlerdi; pencerenin kendisini gizle.
    native:SetScript("OnClick", function(self)
        (self.closeTarget or panel):Hide()
    end)
    UI:Register(native, "nativeclose")
end

local function addResizeGrip(panel, options)
    panel:SetResizable(true)
    local minWidth, minHeight = options.minWidth or 260, options.minHeight or 180
    local maxWidth, maxHeight = options.maxWidth or 1400, options.maxHeight or 1000
    if panel.SetResizeBounds then
        panel:SetResizeBounds(minWidth, minHeight, maxWidth, maxHeight)
    elseif panel.SetMinResize then
        panel:SetMinResize(minWidth, minHeight)
    end

    local grip = CreateFrame("Button", nil, panel)
    grip:SetSize(16, 16)
    grip:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", -5, 5)
    grip:SetFrameLevel(panel:GetFrameLevel() + 20)
    grip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
    grip:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
    grip:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
    grip:SetScript("OnMouseDown", function() panel:StartSizing("BOTTOMRIGHT") end)
    grip:SetScript("OnMouseUp", function()
        panel:StopMovingOrSizing()
        if panel.OnResized then panel:OnResized(panel:GetWidth(), panel:GetHeight()) end
    end)
    panel.ResizeGrip = grip
end

-- Sürüklenebilir, ekran dışına taşmayan, kapatma düğmeli (isteğe bağlı dişli ve yeniden boyutlandırma
-- tutamaklı) tema destekli pencere fabrikası.
-- options: { parent, gear = true|işlev, resizable = true, minWidth, minHeight, maxWidth, maxHeight }
-- Dönüş: pencere; pencere:GetBody() içerik alanı, pencere.TitleBar, pencere.OnMoved/OnResized geri çağrıları.
function UI.CreateThemedWindow(name, title, width, height, options)
    options = options or {}
    local panel = CreateFrame("Frame", name, options.parent or UIParent, "QuestScopePanelTemplate")
    panel:SetSize(width, height)
    panel:SetTitle(title or "")
    panel:SetDraggable(true)
    panel:SetClampedToScreen(true)
    installNativeClose(panel)

    if options.gear then
        local onClick = type(options.gear) == "function" and options.gear or nil
        local gear = UI:CreateGearButton(panel.TitleBar, onClick)
        gear:SetPoint("RIGHT", panel.TitleBar.CloseButton, "LEFT", -4, 0)
        panel.GearButton = gear
    end

    if options.resizable ~= false then addResizeGrip(panel, options) end
    UI.ApplyTheme(panel)

    for _, callback in ipairs(panelHooks) do callback(panel) end
    return panel
end

-- Eski API: yeniden boyutlandırma tutamağı olmayan pencere.
function UI:CreatePanel(name, parent, width, height, title)
    return UI.CreateThemedWindow(name, title, width, height, { parent = parent, resizable = false })
end

---------------------------------------------------------------------------
-- Animasyonlu ilerleme çubuğu
---------------------------------------------------------------------------
local ProgressMethods = {}

local function progressRefreshText(bar)
    if bar.qsLabel then
        bar.Text:SetText(bar.qsLabel)
    elseif bar.qsShowCount then
        bar.Text:SetFormattedText("%d/%d", floor(bar.qsTarget + 0.5), floor(bar.qsMax + 0.5))
    elseif bar.qsShowPercent then
        bar.Text:SetFormattedText("%d%%", floor(bar.qsCurrent / bar.qsMax * 100 + 0.5))
    else
        bar.Text:SetText("")
    end
end

local function progressOnUpdate(bar, elapsed)
    local current, target = bar.qsCurrent, bar.qsTarget
    current = current + (target - current) * min(1, elapsed * 8)
    if abs(target - current) < 0.002 * bar.qsMax then
        current = target
        bar:SetScript("OnUpdate", nil)
    end
    bar.qsCurrent = current
    bar:SetValue(current)
    progressRefreshText(bar)
end

-- current/maximum (ör. 3, 8): değer değiştikçe yumuşak geçiş (lerp) yapılır, metin "3/8" gösterir.
function ProgressMethods:SetValues(current, maximum, instant)
    maximum = max(tonumber(maximum) or 1, 0.0001)
    current = max(0, min(tonumber(current) or 0, maximum))
    self.qsMax = maximum
    self:SetMinMaxValues(0, maximum)
    self.qsTarget = current
    self.qsShowCount = true
    if self.qsCurrent > maximum then self.qsCurrent = maximum end
    if instant or not self:IsVisible() then
        self.qsCurrent = current
        self:SetValue(current)
        self:SetScript("OnUpdate", nil)
        progressRefreshText(self)
    else
        self:SetScript("OnUpdate", progressOnUpdate)
    end
end

-- Oran (0..1) ile; sayısal değer yerine isteğe bağlı yüzde gösterilir (eski API).
function ProgressMethods:SetProgress(value, instant)
    self:SetValues(max(0, min(1, value or 0)), 1, instant)
    self.qsShowCount = false
    progressRefreshText(self)
end

function ProgressMethods:GetProgress()
    return self.qsTarget / self.qsMax
end

function ProgressMethods:GetValues()
    return self.qsTarget, self.qsMax
end

-- Sabit metin verir; nil verilirse sayı/yüzde gösterimine döner.
function ProgressMethods:SetLabel(text)
    self.qsLabel = text
    progressRefreshText(self)
end

function ProgressMethods:SetShowPercent(show)
    self.qsShowPercent = show and true or false
    progressRefreshText(self)
end

function ProgressMethods:SetShowCount(show)
    self.qsShowCount = show and true or false
    progressRefreshText(self)
end

-- align: "CENTER" (varsayılan) veya "RIGHT"
function ProgressMethods:SetTextAlign(align)
    self.Text:ClearAllPoints()
    if align == "RIGHT" then
        self.Text:SetPoint("RIGHT", self, "RIGHT", -4, 0)
    else
        self.Text:SetPoint("CENTER", self, "CENTER", 0, 0)
    end
end

function UI.ProgressBar_OnLoad(self)
    attach(self, ProgressMethods)
    self.qsCurrent, self.qsTarget, self.qsMax = 0, 0, 1
    self.qsShowPercent, self.qsShowCount = false, false
    self:SetStatusBarTexture(BAR_TEXTURE)
    self:SetMinMaxValues(0, 1)
    self:SetValue(0)
    UI:StyleText(self.Text, "body")
    UI:Register(self, "bar")
end

-- StatusBar tabanlı yumuşak geçişli ilerleme çubuğu (UI-StatusBar dokusu, sağa/ortaya hizalı sayısal değer).
function UI.CreateAnimatedProgressBar(parent, width, height, align)
    local bar = CreateFrame("StatusBar", nil, parent, "QuestScopeProgressBarTemplate")
    bar:SetSize(width or 200, height or 14)
    bar:SetTextAlign(align)
    return bar
end

function UI:CreateProgressBar(parent, width, height)
    return UI.CreateAnimatedProgressBar(parent, width, height)
end

---------------------------------------------------------------------------
-- Kaydırma alanı
---------------------------------------------------------------------------
local SCROLL_STEP = 42
local SCROLLBAR_GUTTER = 18

local ScrollMethods = {}

function ScrollMethods:SetContentHeight(height)
    self.Content:SetHeight(max(1, height))
end

function ScrollMethods:GetContent()
    return self.Content
end

local function scrollSetup(scroll)
    attach(scroll, ScrollMethods)
    scroll:EnableMouseWheel(true)
    scroll.ScrollBar:SetMinMaxValues(0, 0)
    scroll.ScrollBar:SetValue(0)
    scroll.ScrollBar:Hide()
end

function UI.ScrollFrame_OnLoad(self)
    scrollSetup(self)
    UI:Register(self, "scroll")
end

function UI.ScrollFrame_OnSizeChanged(self)
    self.Content:SetWidth(max(1, self:GetWidth() - SCROLLBAR_GUTTER))
end

-- İçerik görünür alandan uzunsa kaydırma çubuğu görünür, kısaysa gizlenir.
function UI.ScrollFrame_OnScrollRangeChanged(self, _, yrange)
    yrange = yrange or 0
    local bar = self.ScrollBar
    bar:SetMinMaxValues(0, yrange)
    bar:SetShown(yrange > 0)
    if bar:GetValue() > yrange then bar:SetValue(yrange) end
end

function UI.ScrollFrame_OnMouseWheel(self, delta)
    local bar = self.ScrollBar
    local _, maxValue = bar:GetMinMaxValues()
    bar:SetValue(max(0, min(maxValue, bar:GetValue() - delta * SCROLL_STEP)))
end

function UI.ScrollBar_OnValueChanged(self, value)
    self:GetParent():SetVerticalScroll(value or 0)
end

-- UIPanelScrollFrameTemplate tabanlı kaydırma alanı; içerik için scroll:GetContent() / SetContentHeight(h).
-- Şablon yoksa özel yedek şablon (QuestScopeScrollFrameTemplate) kullanılır.
function UI.CreateScrollArea(parent)
    local ok, scroll = pcall(CreateFrame, "ScrollFrame", nil, parent, "UIPanelScrollFrameTemplate")
    if not (ok and scroll and scroll.ScrollBar) then
        local fallback = CreateFrame("ScrollFrame", nil, parent, "QuestScopeScrollFrameTemplate")
        fallback:EnableMouseWheel(true)
        return fallback
    end

    attach(scroll, ScrollMethods)
    local content = CreateFrame("Frame", nil, scroll)
    content:SetSize(1, 1)
    scroll:SetScrollChild(content)
    scroll.Content = content
    scroll:EnableMouseWheel(true)

    -- Çubuğu kaydırma alanının içine al; davranış (değer, aralık, tekerlek) bizim betiklerimizdedir
    local bar = scroll.ScrollBar
    bar:ClearAllPoints()
    bar:SetPoint("TOPRIGHT", scroll, "TOPRIGHT", -2, -16)
    bar:SetPoint("BOTTOMRIGHT", scroll, "BOTTOMRIGHT", -2, 16)
    bar:SetMinMaxValues(0, 0)
    bar:SetValue(0)
    bar:SetScript("OnValueChanged", function(self, value)
        scroll:SetVerticalScroll(value or 0)
    end)
    bar:Hide()

    scroll:SetScript("OnScrollRangeChanged", UI.ScrollFrame_OnScrollRangeChanged)
    scroll:SetScript("OnMouseWheel", UI.ScrollFrame_OnMouseWheel)
    scroll:HookScript("OnSizeChanged", UI.ScrollFrame_OnSizeChanged)
    UI:Register(scroll, "scroll")
    return scroll
end

function UI:CreateScrollFrame(parent)
    return UI.CreateScrollArea(parent)
end

---------------------------------------------------------------------------
-- Anahtar, seçenek, sekme, kart
---------------------------------------------------------------------------
local ToggleMethods = {}

-- Yalnızca görünümü günceller; OnToggle çağrılmaz (kullanıcı tıklaması Toggle_OnClick'tedir).
function ToggleMethods:SetChecked(checked)
    self.qsChecked = checked and true or false
    self.Label:SetText(self.qsChecked and L["AÇIK"] or L["KAPALI"])
    UI.ApplyTheme(self)
end

function ToggleMethods:GetChecked()
    return self.qsChecked
end

function UI.Toggle_OnLoad(self)
    attach(self, ToggleMethods)
    self.qsChecked = false
    UI:StyleText(self.Label, "body")
    self:SetHighlightTexture(WHITE, "ADD")
    self:GetHighlightTexture():SetAlpha(0.1)
    UI:Register(self, "toggle")
    self:SetChecked(false)
end

function UI.Toggle_OnClick(self)
    self:SetChecked(not self.qsChecked)
    if self.OnToggle then self:OnToggle(self.qsChecked) end
end

local ChoiceMethods = {}

function ChoiceMethods:SetSelected(selected)
    self.qsSelected = selected and true or false
    UI.ApplyTheme(self)
end

function ChoiceMethods:SetLabel(text)
    self.Label:SetText(text)
end

function UI.Choice_OnLoad(self)
    attach(self, ChoiceMethods)
    self.qsSelected = false
    UI:StyleText(self.Label, "body")
    self:SetHighlightTexture(WHITE, "ADD")
    self:GetHighlightTexture():SetAlpha(0.1)
    UI:Register(self, "choice")
end

function UI.Choice_OnClick(self)
    if self.OnSelect then self:OnSelect(self.qsKey) end
end

local TabMethods = {}

function TabMethods:SetSelected(selected)
    self.qsSelected = selected and true or false
    UI.ApplyTheme(self)
end

function TabMethods:SetLabel(text)
    self.Label:SetText(text)
end

function UI.Tab_OnLoad(self)
    attach(self, TabMethods)
    self.qsSelected = false
    UI:StyleText(self.Label, "title")
    UI:Register(self, "tab")
end

function UI.Card_OnLoad(self)
    hookHover(self)
    UI:Register(self, "card")
    if self.Title then UI:StyleText(self.Title, "title") end
    if self.Description then UI:StyleText(self.Description, "muted") end
    if self.Note then UI:StyleText(self.Note, "muted") end
end

-- Ayarlar sekmesi kartı: solda modül başlığı + gri öğretici açıklama, sağda AÇIK (yeşil) / KAPALI (gri) anahtar.
-- onToggle(yeniDurum, kart) kullanıcı tıklamasında çağrılır.
function UI.CreateToggleCard(parent, title, description, initialState, onToggle)
    local card = CreateFrame("Frame", nil, parent, "QuestScopeToggleCardTemplate")
    card.Title:SetText(title or "")
    card.Description:SetText(description or "")
    card.Toggle:SetChecked(initialState)
    card.Toggle.OnToggle = function(_, checked)
        if onToggle then onToggle(checked, card) end
    end
    return card
end

function UI:CreateToggle(parent, onToggle)
    local toggle = CreateFrame("Button", nil, parent, "QuestScopeToggleTemplate")
    toggle.OnToggle = onToggle
    return toggle
end

function UI:CreateGearButton(parent, onClick)
    local button = CreateFrame("Button", nil, parent, "QuestScopeGearButtonTemplate")
    button.onClick = onClick
    return button
end

function UI:CreateFontString(parent, text, kind, template)
    local fontString = parent:CreateFontString(nil, "ARTWORK", template or "GameFontNormal")
    fontString:SetJustifyH("LEFT")
    fontString:SetText(text or "")
    self:StyleText(fontString, kind or "body")
    return fontString
end

-- options: { { key = "...", label = "..." }, ... }. getValue(): geçerli anahtar. onSelect(key).
-- Dönen tablo: { frame = konteyner, Refresh = işlev }
function UI:CreateChoiceGroup(parent, options, getValue, onSelect, width)
    local ROW = 26
    local container = CreateFrame("Frame", nil, parent)
    container:SetSize(width or 220, #options * ROW)

    local buttons = {}
    local group = { frame = container }

    function group.Refresh()
        local current = getValue()
        for _, button in ipairs(buttons) do
            button:SetSelected(button.qsKey == current)
        end
    end

    for index, option in ipairs(options) do
        local button = CreateFrame("Button", nil, container, "QuestScopeChoiceTemplate")
        button:SetSize(width or 220, ROW - 2)
        button:SetPoint("TOPLEFT", container, "TOPLEFT", 0, -(index - 1) * ROW)
        button.qsKey = option.key
        button:SetLabel(option.label)
        button.OnSelect = function(_, key)
            onSelect(key)
            group.Refresh()
        end
        buttons[index] = button
    end

    group.Refresh()
    return group
end

---------------------------------------------------------------------------
-- Arama kutusu
---------------------------------------------------------------------------
-- Büyüteç simgeli (UI-Searchbox-Icon), yer tutuculu, temizleme (X) düğmeli arama kutusu.
-- box.onChanged(metin) her değişiklikte çağrılır; üçüncü argüman olarak da verilebilir.
-- Escape: önce metni temizler, boşsa odağı bırakır.
function UI.CreateSearchBox(...)
    local parent, placeholder, onChanged = unself(...)
    local box = CreateFrame("EditBox", nil, parent)
    box:SetAutoFocus(false)
    box:SetFontObject("GameFontHighlightSmall")
    box:SetTextInsets(20, 20, 0, 0)
    box:SetMaxLetters(40)
    box:SetHeight(20)
    box.onChanged = onChanged

    box.Icon = box:CreateTexture(nil, "OVERLAY")
    box.Icon:SetTexture("Interface\\Common\\UI-Searchbox-Icon")
    box.Icon:SetSize(12, 12)
    box.Icon:SetPoint("LEFT", box, "LEFT", 5, -1)

    local hint = box:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
    hint:SetPoint("LEFT", box, "LEFT", 20, 0)
    hint:SetText(placeholder or "")
    UI:StyleText(hint, "muted")
    box.Placeholder = hint

    local clear = CreateFrame("Button", nil, box)
    clear:SetSize(14, 14)
    clear:SetPoint("RIGHT", box, "RIGHT", -4, 0)
    clear:SetNormalTexture("Interface\\FriendsFrame\\ClearBroadcastIcon")
    clear:SetHighlightTexture("Interface\\FriendsFrame\\ClearBroadcastIcon", "ADD")
    clear:Hide()
    box.ClearButton = clear

    local function refresh()
        local empty = box:GetText() == ""
        hint:SetShown(empty and not box:HasFocus())
        clear:SetShown(not empty)
    end

    clear:SetScript("OnClick", function()
        box:SetText("")
        box:ClearFocus()
    end)
    box:SetScript("OnTextChanged", function()
        refresh()
        if box.onChanged then box.onChanged(box:GetText()) end
    end)
    box:SetScript("OnEditFocusGained", refresh)
    box:SetScript("OnEditFocusLost", refresh)
    box:SetScript("OnEnterPressed", function()
        box:ClearFocus()
        if box.onEnter then box.onEnter(box:GetText()) end -- Enter: isteğe bağlı "ara" işlevi
    end)
    box:SetScript("OnEscapePressed", function()
        if box:GetText() ~= "" then
            box:SetText("")
        else
            box:ClearFocus()
        end
    end)

    UI:Register(box, "edit")
    refresh()
    return box
end

---------------------------------------------------------------------------
-- Açılır menü
---------------------------------------------------------------------------
local menu = {}

function UI:HideMenu()
    if menu.frame then menu.frame:Hide() end
end

-- entries: giriş listesi veya listeyi üreten işlev. Giriş: { text, checked, onClick, keepOpen, header }.
-- keepOpen verilirse tıklamadan sonra menü yeniden üretilir (işaretler güncellenir).
function UI:ShowMenu(owner, entries, width)
    width = width or 240
    local ROW = 24

    if not menu.frame then
        local catcher = CreateFrame("Button", "QuestScopeMenuCatcher", UIParent)
        catcher:SetAllPoints(UIParent)
        catcher:SetFrameStrata("FULLSCREEN_DIALOG")
        catcher:RegisterForClicks("AnyUp")
        catcher:SetScript("OnClick", function() UI:HideMenu() end)
        catcher:Hide()

        local frame = CreateFrame("Frame", "QuestScopeMenuFrame", UIParent, "QuestScopeCardTemplate")
        frame.qsAlwaysBg = true -- minimalist temada da menü zemini her zaman görünür
        frame:SetFrameStrata("FULLSCREEN_DIALOG")
        frame:SetFrameLevel(catcher:GetFrameLevel() + 5)
        frame:SetClampedToScreen(true)
        frame:EnableMouse(true)
        frame:SetScript("OnHide", function() catcher:Hide() end)
        frame:Hide()
        tinsert(UISpecialFrames, "QuestScopeMenuFrame")

        menu.catcher, menu.frame, menu.buttons = catcher, frame, {}
    end

    local function populate()
        local list = type(entries) == "function" and entries() or entries
        local theme = UI:GetStyle()
        for index, entry in ipairs(list) do
            local button = menu.buttons[index]
            if not button then
                button = CreateFrame("Button", nil, menu.frame, "QuestScopeChoiceTemplate")
                menu.buttons[index] = button
            end
            button:ClearAllPoints()
            button:SetPoint("TOPLEFT", menu.frame, "TOPLEFT", 6, -6 - (index - 1) * ROW)
            button:SetSize(width - 12, ROW - 2)
            button:SetLabel(entry.text)
            button.qsEntry = entry
            if entry.header then
                button:Disable()
                button:SetSelected(false)
                button.Label:SetTextColor(theme.text.title[1], theme.text.title[2], theme.text.title[3])
            else
                button:Enable()
                button:SetSelected(entry.checked)
                button.Label:SetTextColor(theme.text.body[1], theme.text.body[2], theme.text.body[3])
            end
            button.OnSelect = function(selfButton)
                local clicked = selfButton.qsEntry
                if clicked.onClick then clicked.onClick() end
                if clicked.keepOpen then populate() else UI:HideMenu() end
            end
            button:Show()
        end
        for index = #list + 1, #menu.buttons do
            menu.buttons[index]:Hide()
        end
        menu.frame:SetSize(width, #list * ROW + 12)
    end

    populate()
    menu.frame:ClearAllPoints()
    menu.frame:SetPoint("TOPRIGHT", owner, "BOTTOMRIGHT", 0, -2)
    menu.catcher:Show()
    menu.frame:Show()
end

---------------------------------------------------------------------------
-- Savaş sırasında otomatik gizle/küçült
---------------------------------------------------------------------------
local combatFrames = setmetatable({}, { __mode = "k" }) -- çerçeve -> collapseFn | true

-- collapseFn(frame, collapsed) verilmezse küçültme, saydamlaştırma (alfa 0.35) olarak uygulanır.
function UI:RegisterCombatFrame(frame, collapseFn)
    combatFrames[frame] = collapseFn or true
    if InCombatLockdown() then self:RefreshCombatState() end
end

function UI:UnregisterCombatFrame(frame)
    combatFrames[frame] = nil
end

local function setCollapsed(frame, handler, collapsed)
    if type(handler) == "function" then
        handler(frame, collapsed)
    else
        frame:SetAlpha(collapsed and 0.35 or 1)
    end
end

local function applyCombatState(inCombat)
    local mode = QS.db and QS.db.settings and QS.db.settings.combatMode or "none"
    local wanted
    if inCombat then
        if mode == "hide" then
            wanted = "hidden"
        elseif mode == "collapse" then
            wanted = "collapsed"
        end
    end

    for frame, handler in pairs(combatFrames) do
        local current = frame.qsCombatState
        if current ~= wanted then
            if current == "hidden" then
                if frame.qsCombatWasShown then frame:Show() end
                frame.qsCombatWasShown = nil
            elseif current == "collapsed" then
                setCollapsed(frame, handler, false)
            end

            if wanted == "hidden" then
                frame.qsCombatWasShown = frame:IsShown()
                frame:Hide()
            elseif wanted == "collapsed" then
                setCollapsed(frame, handler, true)
            end
            frame.qsCombatState = wanted
        end
    end
end

function UI:RefreshCombatState()
    applyCombatState(InCombatLockdown() and true or false)
end

function UI:OnCombatStart()
    applyCombatState(true)
end

function UI:OnCombatEnd()
    applyCombatState(false)
end

QS.Events:Subscribe("PLAYER_REGEN_DISABLED", UI, "OnCombatStart")
QS.Events:Subscribe("PLAYER_REGEN_ENABLED", UI, "OnCombatEnd")

---------------------------------------------------------------------------
-- Kaydırıcı (slider) ve genel arka plan
---------------------------------------------------------------------------
ROLE_APPLY.slider = function(holder, theme)
    setColor(holder.Track, theme.scrollTrack)
    holder.Track:SetAlpha(1)
end

-- Bir çerçeveye BackdropTemplate tabanlı arka plan uygular. spec: { backdrop, bg = {r,g,b,a}, border = {r,g,b,a} }
function UI.SetBackdrop(frame, spec)
    applyBackdrop(frame, spec)
end

-- Yatay kaydırıcı: etiket (sol), değer metni (sağ), iz ve tutamaç.
-- onChange(değer) yalnızca kullanıcı sürüklemesinde çağrılır; holder.SetValue(v) çağrı üretmez.
-- display(değer) -> metin (verilmezse sayı).
function UI.CreateSlider(parent, label, minValue, maxValue, step, value, onChange, display)
    local holder = CreateFrame("Frame", nil, parent)
    holder:SetHeight(42)

    holder.Label = holder:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    holder.Label:SetPoint("TOPLEFT", holder, "TOPLEFT", 0, 0)
    holder.Label:SetText(label or "")
    UI:StyleText(holder.Label, "body")

    holder.Value = holder:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
    holder.Value:SetPoint("TOPRIGHT", holder, "TOPRIGHT", 0, 0)
    UI:StyleText(holder.Value, "title")

    local slider = CreateFrame("Slider", nil, holder)
    slider:SetOrientation("HORIZONTAL")
    slider:SetHeight(16)
    slider:SetPoint("BOTTOMLEFT", holder, "BOTTOMLEFT", 0, 2)
    slider:SetPoint("BOTTOMRIGHT", holder, "BOTTOMRIGHT", 0, 2)
    slider:SetMinMaxValues(minValue, maxValue)
    slider:SetValueStep(step)
    if slider.SetObeyStepOnDrag then slider:SetObeyStepOnDrag(true) end
    slider:SetThumbTexture("Interface\\Buttons\\UI-SliderBar-Button-Horizontal")
    local thumb = slider:GetThumbTexture()
    if thumb then thumb:SetSize(16, 24) end

    holder.Track = slider:CreateTexture(nil, "BACKGROUND")
    holder.Track:SetPoint("LEFT", slider, "LEFT", 0, 0)
    holder.Track:SetPoint("RIGHT", slider, "RIGHT", 0, 0)
    holder.Track:SetHeight(4)
    holder.Slider = slider

    local function show(current)
        holder.Value:SetText(display and display(current) or tostring(current))
    end

    local silent = false
    slider:SetScript("OnValueChanged", function(_, current, userInput)
        current = floor(current / step + 0.5) * step
        show(current)
        if userInput and not silent and onChange then onChange(current) end
    end)

    function holder.SetValue(_, current)
        silent = true
        slider:SetValue(current)
        show(current)
        silent = false
    end

    UI:Register(holder, "slider")
    holder:SetValue(value)
    return holder
end

---------------------------------------------------------------------------
-- Klasik kırmızı düğme ve harici pencere kaydı
---------------------------------------------------------------------------
-- Blizzard'ın koyu kırmızı UIPanelButtonTemplate düğmesi; şablon yoksa seçenek düğmesi şablonuna düşer.
-- Dönen düğmede button:SetLabel(metin) ve button.OnSelect/OnClick kullanılabilir.
function UI.CreateRedButton(parent, label, width, onClick)
    local ok, button = pcall(CreateFrame, "Button", nil, parent, "UIPanelButtonTemplate")
    if ok and button then
        button:SetSize(width or 120, 24)
        button:SetText(label or "")
        button.SetLabel = function(self, text) self:SetText(text) end
        button:SetScript("OnClick", function(self)
            if onClick then onClick(self) end
        end)
        return button
    end
    button = CreateFrame("Button", nil, parent, "QuestScopeChoiceTemplate")
    button:SetSize(width or 120, 24)
    button:SetLabel(label or "")
    button.OnSelect = function(self) if onClick then onClick(self) end end
    return button
end

-- UI.CreateThemedWindow dışında oluşturulan bir pencereyi pencere kancalarına (ör. ControllerDriver) bildirir.
function UI.RegisterWindow(window)
    for _, callback in ipairs(panelHooks) do callback(window) end
end
