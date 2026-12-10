local addonName, QS = ...

local type, pairs, ipairs, pcall, tostring, select = type, pairs, ipairs, pcall, tostring, select
local floor, max, min = math.floor, math.max, math.min
local format, upper, lower, find = string.format, string.upper, string.lower, string.find
local sort = table.sort
local L, UI, Events, Geo = QS.L, QS.UI, QS.Events, QS.Geo
local Hub, Stats = QS.Hub, QS.ZoneStats

--[[
    Bölge Atlası sayfası (Hub "atlas" sekmesi): parşömen temalı 3 sütunlu görünüm.

    Sol    (~%24): bölge arama kutusu, "Every zone" özeti, kıta başlıkları ve kaydırılabilir bölge listesi.
    Orta   (~%38): bölge şeridi, flama rozeti + ilerleme, durum sayaçları, gömülü harita (C_Map dokuları + görev
                   pinleri), "Now" (sıradaki durak) ve "Who has quests" kartları.
    Sağ    (~%38): tek kaydırma alanında katlanabilir Plan / Rewards / New in Forever / Quest Chains bölümleri.

    Veri: QS.ZoneStats (QuestieAdapter, ChainDatabase, QuestPoints, C_QuestLog tabanlı). Yer tutucu veri yoktur;
    kaynağı olmayan bilgi (ör. QuestonForever yokken "yeni" görevler) gösterilmez, nedeni yazılır.
]]

---------------------------------------------------------------------------
-- Görünüm sabitleri
---------------------------------------------------------------------------
local WHITE = "Interface\\Buttons\\WHITE8X8"
local INK = { 0.227, 0.141, 0.063 }      -- #3A2410
local INK2 = { 0.431, 0.314, 0.204 }     -- #6E5034
local RED = { 0.62, 0.1, 0.1 }
local GREEN = { 0.1, 0.5, 0.15 }
local GOLD = { 0.7, 0.5, 0.05 }
local PARCH_TOP = { 0.918, 0.847, 0.694 } -- #EAD8B1
local PARCH_BOT = { 0.875, 0.788, 0.608 } -- #DFC99B

local ICON_AVAILABLE = "Interface\\GossipFrame\\AvailableQuestIcon"
local ICON_ACTIVE = "Interface\\GossipFrame\\ActiveQuestIcon"
local ICON_CHECK = "Interface\\RaidFrame\\ReadyCheck-Ready"
local ICON_LOCK = "Interface\\Buttons\\LockButton-Locked-Up"
local ICON_CHAIN = "Interface\\Icons\\Spell_Frost_ChainsOfIce"
local ICON_FOREVER_FALLBACK = "Interface\\Icons\\INV_Misc_Rune_01"
local ICON_TARGET = "Interface\\Minimap\\Tracking\\Target"

local PAD, GAP = 8, 8
local LIST_ROW, HEAD_ROW = 22, 24

local function fontName(...)
    for index = 1, select("#", ...) do
        local name = select(index, ...)
        if _G[name] then return name end
    end
    return "GameFontNormal"
end
local FONT_TITLE = fontName("QuestTitleFont", "GameFontBlackMedium", "GameFontNormalLarge")
local FONT_BODY = fontName("GameFontBlackSmall", "QuestFontNormalSmall", "GameFontNormalSmall")
local FONT_BOLD = fontName("GameFontBlack", "QuestFont", "GameFontNormal")

local function cfg()
    return QS.db and QS.db.settings and QS.db.settings.atlas
end

---------------------------------------------------------------------------
-- Küçük çizim yardımcıları
---------------------------------------------------------------------------
local function text(parent, template, color, size, justify)
    local fs = parent:CreateFontString(nil, "OVERLAY", template or FONT_BODY)
    if size then
        local path, _, flags = fs:GetFont()
        if path then fs:SetFont(path, size, flags) end
    end
    fs:SetTextColor(color[1], color[2], color[3], color[4] or 1)
    fs:SetJustifyH(justify or "LEFT")
    fs:SetShadowOffset(0, 0)
    return fs
end

-- Yazı tipi nesnesini değiştirir ve boyutu korur (şablon boyutları parşömen satırları için büyük).
local function setFont(fs, template, size)
    fs:SetFontObject(template)
    local path, _, flags = fs:GetFont()
    if path and size then fs:SetFont(path, size, flags) end
end

local function solid(parent, layer, r, g, b, a)
    local texture = parent:CreateTexture(nil, layer or "BACKGROUND")
    texture:SetColorTexture(r, g, b, a or 1)
    return texture
end

-- Dikey parşömen degradesi (yeni ve eski SetGradient imzalarını dener; olmazsa düz renk).
local function paint(texture, top, bottom)
    texture:SetColorTexture((top[1] + bottom[1]) / 2, (top[2] + bottom[2]) / 2, (top[3] + bottom[3]) / 2, 1)
    local ok = pcall(function()
        texture:SetGradient("VERTICAL", CreateColor(bottom[1], bottom[2], bottom[3], 1), CreateColor(top[1], top[2], top[3], 1))
    end)
    if not ok then
        pcall(function() texture:SetGradient("VERTICAL", bottom[1], bottom[2], bottom[3], top[1], top[2], top[3]) end)
    end
end

local function newPool(parent, create)
    local pool = { used = 0, items = {} }
    function pool:reset()
        for index = 1, self.used do self.items[index]:Hide() end
        self.used = 0
    end
    function pool:acquire()
        self.used = self.used + 1
        local item = self.items[self.used]
        if not item then
            item = create(parent, self.used)
            self.items[self.used] = item
        end
        item:Show()
        return item
    end
    return pool
end

local function setTip(frame, title, ...)
    local lines = { ... }
    frame:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(title, 1, 0.82, 0)
        for _, line in ipairs(lines) do GameTooltip:AddLine(line, 1, 1, 1, true) end
        GameTooltip:Show()
    end)
    frame:SetScript("OnLeave", function() GameTooltip:Hide() end)
end

-- Büyük harf: string.upper UTF-8 harfleri çevirmez, Türkçe harfler elle eşlenir.
local CAPS = { ["ç"] = "Ç", ["ğ"] = "Ğ", ["ö"] = "Ö", ["ü"] = "Ü", ["ş"] = "Ş", ["ı"] = "I", ["İ"] = "İ" }
local function caps(value)
    value = upper(value or "")
    return (value:gsub("[\195-\196][\128-\191]", function(char) return CAPS[char] or char end))
end

-- Kenar solması (vignette): alfa 'from' -> 'to' (yatay ise soldan sağa, değilse yukarıdan aşağıya).
local function fade(texture, horizontal, r, g, b, from, to)
    texture:SetColorTexture(r, g, b, (from + to) / 2)
    local ok = pcall(function()
        texture:SetGradient(horizontal and "HORIZONTAL" or "VERTICAL",
            CreateColor(r, g, b, horizontal and from or to), CreateColor(r, g, b, horizontal and to or from))
    end)
    if not ok then
        pcall(function() texture:SetGradientAlpha(horizontal and "HORIZONTAL" or "VERTICAL", r, g, b, horizontal and from or to, r, g, b, horizontal and to or from) end)
    end
end

-- Altın halka: MiniMap-TrackingBorder dokusunun dairesi dokunun (0.292, 0.274) noktasında ortalanır.
local function placeRing(frame, size, cx, cy, layer)
    local ring = frame:CreateTexture(nil, layer or "OVERLAY")
    ring:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
    ring:SetSize(size, size)
    ring:SetPoint("TOPLEFT", frame, "TOPLEFT", cx - size * 0.292, cy + size * 0.274)
    return ring
end

-- Küçük kare kahverengi [+]/[-] kutusu (satırın sağında)
local function makeBox(parent, size)
    local box = {}
    box.border = solid(parent, "BORDER", 0.3, 0.19, 0.09, 1)
    box.fill = solid(parent, "ARTWORK", 0.82, 0.7, 0.48, 1)
    box.glyph = text(parent, FONT_BOLD, INK, 12, "CENTER")
    box.size = size or 14
    function box:place(anchorFrame, point, x, y)
        self.border:ClearAllPoints()
        self.border:SetSize(self.size, self.size)
        self.border:SetPoint(point, anchorFrame, point, x, y)
        self.fill:ClearAllPoints()
        self.fill:SetPoint("TOPLEFT", self.border, "TOPLEFT", 1, -1)
        self.fill:SetPoint("BOTTOMRIGHT", self.border, "BOTTOMRIGHT", -1, 1)
        self.glyph:ClearAllPoints()
        self.glyph:SetPoint("CENTER", self.border, "CENTER", 0, 1)
    end
    function box:set(open)
        self.glyph:SetText(open and "-" or "+")
    end
    function box:show(on)
        self.border:SetShown(on)
        self.fill:SetShown(on)
        self.glyph:SetShown(on)
    end
    return box
end

local function foreverIcon()
    local api = Stats.ForeverApi()
    if api and api.TEXTURE then return api.TEXTURE, 0, 1, 0.25, 0.75 end
    return ICON_FOREVER_FALLBACK, 0.08, 0.92, 0.08, 0.92
end

---------------------------------------------------------------------------
-- Durum
---------------------------------------------------------------------------
local V = {
    mapID = nil,
    filter = "",
    expanded = {},
    rewardTab = "upgrades",
    pinMode = 1,
    initialized = false,
}

local REASON_TEXT = {
    level = L["Şimdilik çok yüksek"],
    prereq = L["Başka bir görevi bekle"],
    item = L["Düşen bir eşyayla başla"],
    exclusive = L["Başka bir yol seçildi"],
    noStarter = L["Bilinen başlangıç noktası yok"],
}

local STATE_ICON = {
    done = ICON_CHECK, ready = ICON_ACTIVE, active = ICON_ACTIVE, available = ICON_AVAILABLE, locked = ICON_LOCK,
}

local function openQuest(questID)
    local atlas = QS.Atlas
    if atlas and atlas.enabled and QS.ChainDB:GetChainID(questID) and atlas:ShowQuest(questID) then return end
    local canvas = QS:GetModule("MapCanvas")
    if canvas and canvas.enabled and canvas.OpenCard then
        canvas:OpenCard(questID)
        return
    end
    Hub.ShowQuestOnMap(questID)
end

---------------------------------------------------------------------------
-- Gömülü harita
---------------------------------------------------------------------------
local Map = { zoom = 1, cx = 0.5, cy = 0.5, layerW = 1002, layerH = 668, tileW = 256, tileH = 256, tiles = {}, entry = nil }
local MIN_ZOOM, MAX_ZOOM = 1, 8
local PIN_STYLE = {
    available = { ICON_AVAILABLE, 16 },
    ready = { ICON_ACTIVE, 16 },
    target = { ICON_TARGET, 13 },
}
local PIN_MODES = { "all", "available", "log" }

local function pinModeLabel()
    local mode = PIN_MODES[V.pinMode]
    if mode == "available" then return L["Alınabilir"] end
    if mode == "log" then return L["Günlük"] end
    return L["Tümü"]
end

local function pinVisible(kind)
    local mode = PIN_MODES[V.pinMode]
    if mode == "available" then return kind == "available" end
    if mode == "log" then return kind ~= "available" end
    return true
end

function Map:Layout()
    local view = self.view
    local vw, vh = view:GetWidth(), view:GetHeight()
    if not vw or vw < 2 or vh < 2 then return end
    local aspect = self.layerW / self.layerH
    local baseW = max(vw, vh * aspect)
    local baseH = baseW / aspect
    local cw, ch = baseW * self.zoom, baseH * self.zoom

    local halfX, halfY = vw / 2 / cw, vh / 2 / ch
    self.cx = halfX >= 0.5 and 0.5 or max(halfX, min(1 - halfX, self.cx))
    self.cy = halfY >= 0.5 and 0.5 or max(halfY, min(1 - halfY, self.cy))
    self.cw, self.ch = cw, ch

    self.canvas:ClearAllPoints()
    self.canvas:SetPoint("TOPLEFT", view, "TOPLEFT", vw / 2 - self.cx * cw, -(vh / 2 - self.cy * ch))
    self.canvas:SetSize(cw, ch)

    local scale = cw / self.layerW
    local columns = max(1, math.ceil(self.layerW / self.tileW))
    for index, tile in ipairs(self.tiles) do
        local col, row = (index - 1) % columns, floor((index - 1) / columns)
        tile:ClearAllPoints()
        tile:SetPoint("TOPLEFT", self.canvas, "TOPLEFT", col * self.tileW * scale, -row * self.tileH * scale)
        tile:SetSize(self.tileW * scale + 0.5, self.tileH * scale + 0.5)
    end

    for index = 1, self.pinPool.used do
        local pin = self.pinPool.items[index]
        pin:ClearAllPoints()
        pin:SetPoint("CENTER", self.canvas, "TOPLEFT", pin.qsX * cw, -pin.qsY * ch)
    end
    self:UpdatePlayer()
end

function Map:UpdatePlayer()
    local marker = self.player
    marker:Hide()
    if not (self.mapID and self.cw) then return end
    local mapID, x, y = Geo.PlayerPosition()
    if not mapID then return end
    local px, py = Geo.Project(mapID, x, y, self.mapID, false)
    if not px then return end
    marker:ClearAllPoints()
    marker:SetPoint("CENTER", self.canvas, "TOPLEFT", px * self.cw, -py * self.ch)
    marker:Show()
end

function Map:SetView(zoom, cx, cy)
    self.zoom = max(MIN_ZOOM, min(MAX_ZOOM, zoom or self.zoom))
    self.cx, self.cy = cx or self.cx, cy or self.cy
    self:Layout()
end

function Map:Reset()
    self:SetView(1, 0.5, 0.5)
end

function Map:SetArt(mapID)
    self.mapID = mapID
    for _, tile in ipairs(self.tiles) do tile:Hide() end

    local layer, textures
    if C_Map and C_Map.GetMapArtLayers and C_Map.GetMapArtLayerTextures then
        local okLayers, layers = pcall(C_Map.GetMapArtLayers, mapID)
        layer = okLayers and type(layers) == "table" and layers[1] or nil
        if layer then
            local okTextures, list = pcall(C_Map.GetMapArtLayerTextures, mapID, 1)
            textures = okTextures and type(list) == "table" and list or nil
        end
    end

    if layer and textures and #textures > 0 and (layer.layerWidth or 0) > 0 then
        self.layerW, self.layerH = layer.layerWidth, layer.layerHeight
        self.tileW, self.tileH = layer.tileWidth, layer.tileHeight
        for index, fileID in ipairs(textures) do
            local tile = self.tiles[index]
            if not tile then
                tile = self.canvas:CreateTexture(nil, "BACKGROUND")
                self.tiles[index] = tile
            end
            tile:SetTexture(fileID)
            tile:Show()
        end
        self.message:Hide()
    else
        self.layerW, self.layerH = 1002, 668
        self.message:SetText(L["Bu bölge için harita dokusu yok"])
        self.message:Show()
    end
    self:Reset()
end

local function pinTooltip(pin)
    local desc = pin.qsDesc
    GameTooltip:SetOwner(pin, "ANCHOR_RIGHT")
    GameTooltip:SetText(desc.name or "?", 1, 0.82, 0)
    local role = desc.kind == "available" and L["Görevi veren"] or (desc.kind == "ready" and L["Teslim noktası"] or L["Hedef"])
    if desc.npc then role = role .. ": " .. desc.npc end
    GameTooltip:AddLine(role, 1, 1, 1)
    GameTooltip:AddLine(L["Sol tık: görev bilgi kartı"], 0.6, 0.8, 1)
    GameTooltip:Show()
end

function Map:SetPins(entry)
    self.entry = entry
    self.pinPool:reset()
    if entry then
        for _, desc in ipairs(entry.pins) do
            if pinVisible(desc.kind) then
                local pin = self.pinPool:acquire()
                local style = PIN_STYLE[desc.kind]
                pin:SetSize(style[2], style[2])
                pin.icon:SetTexture(style[1])
                if desc.kind == "target" then pin.icon:SetVertexColor(1, 0.82, 0.2) else pin.icon:SetVertexColor(1, 1, 1) end
                pin.qsDesc, pin.qsX, pin.qsY = desc, desc.x, desc.y
            end
        end
    end
    self:Layout()
end

local function buildMap(parent)
    -- Dış kutu: üstte bölge adı + 4 düğme (haritanın dışında), altta harita çerçevesi
    local box = CreateFrame("Frame", nil, parent)
    Map.zoneLabel = text(box, FONT_TITLE, INK, 13)
    Map.zoneLabel:SetPoint("TOPLEFT", box, "TOPLEFT", 2, -4)
    Map.zoneLabel:SetPoint("TOPRIGHT", box, "TOPRIGHT", -140, -4)
    Map.zoneLabel:SetWordWrap(false)
    local holder = CreateFrame("Frame", nil, box)
    holder:SetPoint("TOPLEFT", box, "TOPLEFT", 0, -26)
    holder:SetPoint("BOTTOMRIGHT", box, "BOTTOMRIGHT", 0, 0)
    UI.SetBackdrop(holder, {
        backdrop = {
            bgFile = WHITE, edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", tile = false, edgeSize = 14,
            insets = { left = 3, right = 3, top = 3, bottom = 3 },
        },
        bg = { 0.09, 0.065, 0.04, 1 }, border = { 0.5, 0.36, 0.17, 1 },
    })
    Map.holder = holder

    local view = CreateFrame("Frame", nil, holder)
    view:SetPoint("TOPLEFT", holder, "TOPLEFT", 4, -4)
    view:SetPoint("BOTTOMRIGHT", holder, "BOTTOMRIGHT", -4, 4)
    if view.SetClipsChildren then view:SetClipsChildren(true) end
    view:EnableMouse(true)
    view:EnableMouseWheel(true)
    Map.view = view

    Map.canvas = CreateFrame("Frame", nil, view)
    Map.canvas:SetSize(1, 1)

    Map.message = text(view, FONT_BODY, { 0.8, 0.7, 0.5 }, 12, "CENTER")
    Map.message:SetPoint("CENTER", view, "CENTER", 0, 0)
    Map.message:Hide()

    Map.player = Map.canvas:CreateTexture(nil, "OVERLAY")
    Map.player:SetTexture("Interface\\Minimap\\MinimapArrow")
    Map.player:SetSize(18, 18)
    Map.player:Hide()

    -- Harita kenarlarında parşömen geçişi (pinlerin altında, dokuların üstünde kalır)
    local vignette = CreateFrame("Frame", nil, holder)
    vignette:SetAllPoints(view)
    vignette:SetFrameLevel(view:GetFrameLevel() + 3)
    vignette:EnableMouse(false)
    local edge = 18
    local top = vignette:CreateTexture(nil, "OVERLAY")
    top:SetPoint("TOPLEFT") top:SetPoint("TOPRIGHT") top:SetHeight(edge)
    fade(top, false, 0.62, 0.48, 0.28, 0.75, 0)
    local bottom = vignette:CreateTexture(nil, "OVERLAY")
    bottom:SetPoint("BOTTOMLEFT") bottom:SetPoint("BOTTOMRIGHT") bottom:SetHeight(edge)
    fade(bottom, false, 0.62, 0.48, 0.28, 0, 0.75)
    local leftEdge = vignette:CreateTexture(nil, "OVERLAY")
    leftEdge:SetPoint("TOPLEFT") leftEdge:SetPoint("BOTTOMLEFT") leftEdge:SetWidth(edge)
    fade(leftEdge, true, 0.62, 0.48, 0.28, 0.75, 0)
    local rightEdge = vignette:CreateTexture(nil, "OVERLAY")
    rightEdge:SetPoint("TOPRIGHT") rightEdge:SetPoint("BOTTOMRIGHT") rightEdge:SetWidth(edge)
    fade(rightEdge, true, 0.62, 0.48, 0.28, 0, 0.75)

    Map.pinPool = newPool(Map.canvas, function(canvasFrame)
        local pin = CreateFrame("Button", nil, canvasFrame)
        pin:SetFrameLevel(canvasFrame:GetFrameLevel() + 5)
        pin.icon = pin:CreateTexture(nil, "ARTWORK")
        pin.icon:SetAllPoints()
        pin:SetScript("OnEnter", pinTooltip)
        pin:SetScript("OnLeave", function() GameTooltip:Hide() end)
        pin:SetScript("OnClick", function(self)
            if self.qsDesc then openQuest(self.qsDesc.questID) end
        end)
        return pin
    end)

    -- Sürükleyerek gezinme ve tekerlekle yakınlaştırma
    local drag
    view:SetScript("OnMouseDown", function(self, button)
        if button ~= "LeftButton" then return end
        local x, y = GetCursorPosition()
        drag = { x = x, y = y, cx = Map.cx, cy = Map.cy }
        self:SetScript("OnUpdate", function(frame)
            if not (drag and Map.cw) then return end
            local cursorX, cursorY = GetCursorPosition()
            local scale = frame:GetEffectiveScale()
            Map.cx = drag.cx - (cursorX - drag.x) / scale / Map.cw
            Map.cy = drag.cy + (cursorY - drag.y) / scale / Map.ch
            Map:Layout()
        end)
    end)
    view:SetScript("OnMouseUp", function(self)
        drag = nil
        self:SetScript("OnUpdate", nil)
    end)
    view:SetScript("OnHide", function(self)
        drag = nil
        self:SetScript("OnUpdate", nil)
    end)
    view:SetScript("OnMouseWheel", function(_, delta)
        Map:SetView(Map.zoom * (delta > 0 and 1.25 or 0.8))
    end)
    view:SetScript("OnSizeChanged", function() Map:Layout() end)

    -- Sağ üst köşede 5 küçük koyu kare düğme
    local function toolButton(index, icon, tipTitle, tipLine, onClick)
        local button = CreateFrame("Button", nil, box)
        button:SetSize(23, 23)
        button:SetPoint("TOPRIGHT", box, "TOPRIGHT", -(index - 1) * 27, -1)
        UI.SetBackdrop(button, {
            backdrop = {
                bgFile = WHITE, edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", tile = false, edgeSize = 10,
                insets = { left = 2, right = 2, top = 2, bottom = 2 },
            },
            bg = { 0.12, 0.08, 0.04, 0.95 }, border = { 0.72, 0.53, 0.16, 1 },
        })
        local texture = button:CreateTexture(nil, "ARTWORK")
        texture:SetPoint("TOPLEFT", 4, -4)
        texture:SetPoint("BOTTOMRIGHT", -4, 4)
        texture:SetTexture(icon)
        button:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
        button:SetScript("OnClick", onClick)
        button:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
            GameTooltip:SetText(type(tipTitle) == "function" and tipTitle() or tipTitle, 1, 0.82, 0)
            if tipLine then GameTooltip:AddLine(tipLine, 1, 1, 1, true) end
            GameTooltip:Show()
        end)
        button:SetScript("OnLeave", function() GameTooltip:Hide() end)
        return button
    end
    toolButton(1, "Interface\\Buttons\\UI-PlusButton-Up", L["Yakınlaştır"], L["Sürükle: kaydır · Tekerlek: yakınlaştır"],
        function() Map:SetView(Map.zoom * 1.5) end)
    toolButton(2, "Interface\\Buttons\\UI-MinusButton-Up", L["Uzaklaştır"], nil,
        function() Map:SetView(Map.zoom / 1.5) end)
    toolButton(3, "Interface\\Buttons\\UI-RefreshButton", L["Sıfırla"], nil, function() Map:Reset() end)
    toolButton(4, "Interface\\Icons\\INV_Misc_Map_01", function() return format(L["Katmanlar: %s"], pinModeLabel()) end,
        L["Tümü / Alınabilir / Günlük arasında geçiş yapar."], function(self)
            V.pinMode = V.pinMode % #PIN_MODES + 1
            Map:SetPins(Map.entry)
            if self:IsMouseOver() then self:GetScript("OnEnter")(self) end
        end)
    toolButton(5, ICON_TARGET, L["Odakla"], L["Sıradaki durağa veya bulunduğunuz yere odaklanır."], function()
        local x, y
        if V.nextStop and V.mapID then x, y = Stats:GetQuestPoint(V.mapID, V.nextStop.questID) end
        if not x then
            local mapID, px, py = Geo.PlayerPosition()
            if mapID then x, y = Geo.Project(mapID, px, py, V.mapID, false) end
        end
        if x then Map:SetView(max(Map.zoom, 3), x, y) else Map:Reset() end
    end)
    return box
end

---------------------------------------------------------------------------
-- Genel satır (sağ sütun)
---------------------------------------------------------------------------
local function createRow(parent)
    local row = CreateFrame("Button", nil, parent)
    row:SetHeight(20)
    row.bg = solid(row, "BACKGROUND", 0.45, 0.3, 0.15, 0.2)
    row.bg:SetAllPoints()
    local highlight = solid(row, "HIGHLIGHT", 0.35, 0.22, 0.1, 0.12)
    highlight:SetAllPoints()
    row.rbox = makeBox(row, 14)
    row.line = solid(row, "ARTWORK", 0.3, 0.19, 0.09, 0.55)
    row.line:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 0, 0)
    row.line:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", 0, 0)
    row.line:SetHeight(1)
    row.accent = solid(row, "OVERLAY", RED[1], RED[2], RED[3], 1)
    row.accent:SetHeight(2)
    row.chainDisc = row:CreateTexture(nil, "ARTWORK")
    row.chainDisc:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
    row.chainDisc:SetVertexColor(0.2, 0.12, 0.06, 1)
    row.chain = row:CreateTexture(nil, "OVERLAY")
    row.chain:SetTexture(ICON_CHAIN)
    row.chain:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    row.chain:SetSize(14, 14)
    row.chainRing = row:CreateTexture(nil, "OVERLAY")
    row.chainRing:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
    row.mark = row:CreateTexture(nil, "ARTWORK")
    row.item = row:CreateTexture(nil, "ARTWORK")
    row.itemBorder = solid(row, "BORDER", 0.3, 0.2, 0.1, 1)
    row.title = text(row, FONT_BODY, INK, 11)
    row.title:SetWordWrap(false)
    row.sub = text(row, FONT_BODY, INK2, 10)
    row.sub:SetWordWrap(false)
    row.right = text(row, FONT_BOLD, INK, 11, "RIGHT")
    row.tabs = {}
    row:SetScript("OnClick", function(self)
        local spec = self.spec
        if spec and spec.onClick then spec.onClick(self) end
    end)
    row:SetScript("OnEnter", function(self)
        local spec = self.spec
        if not spec then return end
        if spec.itemID then
            GameTooltip:SetOwner(self, "ANCHOR_LEFT")
            local ok = pcall(GameTooltip.SetItemByID, GameTooltip, spec.itemID)
            if not ok then pcall(GameTooltip.SetHyperlink, GameTooltip, "item:" .. spec.itemID) end
            GameTooltip:Show()
        elseif spec.tip then
            GameTooltip:SetOwner(self, "ANCHOR_LEFT")
            spec.tip(GameTooltip)
            GameTooltip:Show()
        end
    end)
    row:SetScript("OnLeave", function() GameTooltip:Hide() end)
    return row
end

local function ensureTabs(row)
    if row.tabs[1] then return end
    for index, key in ipairs({ "upgrades", "all", "done" }) do
        local button = CreateFrame("Button", nil, row)
        button:SetHeight(18)
        button.label = text(button, FONT_BOLD, INK, 11, "CENTER")
        button.label:SetAllPoints()
        button.line = solid(button, "ARTWORK", GOLD[1], GOLD[2], GOLD[3], 1)
        button.line:SetPoint("BOTTOMLEFT", 0, 0)
        button.line:SetPoint("BOTTOMRIGHT", 0, 0)
        button.line:SetHeight(2)
        button.qsKey = key
        button:SetScript("OnClick", function(self)
            V.rewardTab = self.qsKey
            V.refreshRight()
        end)
        row.tabs[index] = button
    end
end

local function applyRow(row, spec)
    row.spec = spec
    row:SetHeight(spec.height or 20)
    row.bg:SetShown(spec.strip and true or false)
    row.rbox:show(false)
    row.line:SetShown(spec.line and true or false)
    row.accent:Hide()
    row.chain:Hide()
    row.chainDisc:Hide()
    row.chainRing:Hide()
    row.mark:Hide()
    row.item:Hide()
    row.itemBorder:Hide()
    row.sub:Hide()
    for _, tab in ipairs(row.tabs) do tab:Hide() end

    if spec.kind == "tabs" then
        ensureTabs(row)
        row.title:SetText("")
        row.right:SetText("")
        local labels = { upgrades = L["Yükseltmeler"], all = L["Tümü"], done = L["Bitti"] }
        local x = 8
        for _, tab in ipairs(row.tabs) do
            tab.label:SetText(labels[tab.qsKey])
            tab:SetWidth(tab.label:GetStringWidth() + 18)
            tab:ClearAllPoints()
            tab:SetPoint("LEFT", row, "LEFT", x, 0)
            x = x + tab:GetWidth() + 4
            local active = V.rewardTab == tab.qsKey
            tab.line:SetShown(active)
            tab.label:SetTextColor(active and INK[1] or INK2[1], active and INK[2] or INK2[2], active and INK[3] or INK2[3])
            tab:Show()
        end
        return
    end

    local x = (spec.indent or 0) + 4
    if spec.chain or spec.chainSlot then
        if spec.chain then
            -- zincir simgesi: koyu zemin üstünde altın halka
            local size = 26
            row.chainDisc:ClearAllPoints()
            row.chainDisc:SetSize(size - 8, size - 8)
            row.chainDisc:SetPoint("CENTER", row, "LEFT", x + size / 2, 0)
            row.chainDisc:Show()
            row.chain:ClearAllPoints()
            row.chain:SetPoint("CENTER", row.chainDisc, "CENTER", 0, 0)
            row.chain:Show()
            row.chainRing:ClearAllPoints()
            row.chainRing:SetSize(size * 1.4, size * 1.4)
            row.chainRing:SetPoint("TOPLEFT", row.chainDisc, "CENTER", -size * 1.4 * 0.292, size * 1.4 * 0.274)
            row.chainRing:Show()
        end
        x = x + 30
    end
    if spec.item then
        row.item:SetTexture(spec.item)
        row.item:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        row.item:SetSize(24, 24)
        row.item:ClearAllPoints()
        row.item:SetPoint("LEFT", row, "LEFT", x + (spec.icon and 18 or 2), 0)
        row.item:Show()
        local color = spec.itemColor or INK2
        row.itemBorder:SetColorTexture(color[1], color[2], color[3], 1)
        row.itemBorder:ClearAllPoints()
        row.itemBorder:SetPoint("TOPLEFT", row.item, "TOPLEFT", -2, 2)
        row.itemBorder:SetPoint("BOTTOMRIGHT", row.item, "BOTTOMRIGHT", 2, -2)
        row.itemBorder:Show()
        if spec.icon then
            row.mark:SetTexture(spec.icon)
            row.mark:SetTexCoord(0, 1, 0, 1)
            row.mark:SetSize(14, 14)
            row.mark:ClearAllPoints()
            row.mark:SetPoint("LEFT", row, "LEFT", x, 0)
            row.mark:Show()
        end
        x = x + (spec.icon and 50 or 34)
    elseif spec.icon then
        row.mark:SetTexture(spec.icon)
        local c = spec.coords
        if c then row.mark:SetTexCoord(c[1], c[2], c[3], c[4]) else row.mark:SetTexCoord(0, 1, 0, 1) end
        row.mark:SetDesaturated(spec.desaturate and true or false)
        local size = spec.iconSize or 14
        row.mark:SetSize(size, size)
        row.mark:ClearAllPoints()
        row.mark:SetPoint("LEFT", row, "LEFT", x, 0)
        row.mark:Show()
        x = x + size + 4
    end

    local reserve = 6
    if spec.expandable ~= nil then
        row.rbox:place(row, "RIGHT", -6, 0)
        row.rbox:set(spec.expandable)
        row.rbox:show(true)
        reserve = 28
    end
    row.right:ClearAllPoints()
    row.right:SetPoint("RIGHT", row, "RIGHT", -reserve, spec.sub and 0 or 0)
    row.right:SetText(spec.right or "")
    local rc = spec.rightColor or INK
    row.right:SetTextColor(rc[1], rc[2], rc[3])
    local rightWidth = spec.right and (row.right:GetStringWidth() + 8) or 0

    local tc = spec.titleColor or INK
    row.title:SetTextColor(tc[1], tc[2], tc[3])
    row.title:SetText(spec.title or "")
    row.title:ClearAllPoints()
    if spec.sub then
        row.title:SetPoint("TOPLEFT", row, "TOPLEFT", x, -3)
        row.title:SetPoint("TOPRIGHT", row, "TOPRIGHT", -(reserve + rightWidth), -3)
        row.sub:SetText(spec.sub)
        row.sub:ClearAllPoints()
        row.sub:SetPoint("TOPLEFT", row, "TOPLEFT", x, -16)
        row.sub:SetPoint("TOPRIGHT", row, "TOPRIGHT", -(reserve + rightWidth), -16)
        row.sub:Show()
    else
        row.title:SetPoint("LEFT", row, "LEFT", x, 0)
        row.title:SetPoint("RIGHT", row, "RIGHT", -(reserve + rightWidth), 0)
    end
    if spec.kind == "header" then setFont(row.title, FONT_TITLE, 15) else setFont(row.title, FONT_BODY, 11) end
    row.title:SetTextColor(tc[1], tc[2], tc[3])
    if spec.kind == "header" then
        row.accent:ClearAllPoints()
        row.accent:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 0, 0)
        row.accent:SetWidth(max(24, row.title:GetStringWidth() + 4))
        row.accent:Show()
    end
end

---------------------------------------------------------------------------
-- Sayfa
---------------------------------------------------------------------------
local widgets = {}

local function makeCounter(parent, icon, color, tipTitle)
    local counter = CreateFrame("Frame", nil, parent)
    counter:SetSize(48, 18)
    counter:EnableMouse(true)
    counter.icon = counter:CreateTexture(nil, "ARTWORK")
    counter.icon:SetSize(14, 14)
    counter.icon:SetPoint("LEFT", counter, "LEFT", 0, 0)
    counter.icon:SetTexture(icon)
    counter.value = text(counter, FONT_BOLD, color, 12)
    counter.value:SetPoint("LEFT", counter.icon, "RIGHT", 3, 0)
    counter.qsTitle = tipTitle
    counter:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:SetText(self.qsTitle, 1, 0.82, 0)
        GameTooltip:Show()
    end)
    counter:SetScript("OnLeave", function() GameTooltip:Hide() end)
    return counter
end

-- Açık parşömen tonlu, ince kahverengi çerçeveli, solunda büyüteç olan arama kutusu
local function makeSearch(parent, placeholder, onChange)
    local holder = CreateFrame("Frame", nil, parent)
    holder:SetHeight(24)
    local underline = solid(holder, "ARTWORK", 0.3, 0.19, 0.09, 0.7)
    underline:SetPoint("BOTTOMLEFT", holder, "BOTTOMLEFT", 0, 0)
    underline:SetPoint("BOTTOMRIGHT", holder, "BOTTOMRIGHT", 0, 0)
    underline:SetHeight(1)
    local icon = holder:CreateTexture(nil, "OVERLAY")
    icon:SetTexture("Interface\\Common\\UI-Searchbox-Icon")
    icon:SetSize(13, 13)
    icon:SetPoint("LEFT", holder, "LEFT", 7, -1)
    icon:SetVertexColor(0.36, 0.24, 0.12)
    local edit = CreateFrame("EditBox", nil, holder)
    edit:SetAutoFocus(false)
    edit:SetFontObject(FONT_BODY)
    edit:SetTextColor(INK[1], INK[2], INK[3])
    edit:SetMaxLetters(40)
    edit:SetPoint("TOPLEFT", holder, "TOPLEFT", 25, -3)
    edit:SetPoint("BOTTOMRIGHT", holder, "BOTTOMRIGHT", -22, 3)
    local hint = text(holder, FONT_BODY, INK2, 11)
    hint:SetPoint("LEFT", holder, "LEFT", 26, 0)
    hint:SetText(placeholder or "")
    local clear = CreateFrame("Button", nil, holder)
    clear:SetSize(14, 14)
    clear:SetPoint("RIGHT", holder, "RIGHT", -5, 0)
    clear:SetNormalTexture("Interface\\FriendsFrame\\ClearBroadcastIcon")
    clear:SetHighlightTexture("Interface\\FriendsFrame\\ClearBroadcastIcon", "ADD")
    clear:Hide()
    local function refresh()
        local empty = edit:GetText() == ""
        hint:SetShown(empty and not edit:HasFocus())
        clear:SetShown(not empty)
    end
    clear:SetScript("OnClick", function()
        edit:SetText("")
        edit:ClearFocus()
    end)
    edit:SetScript("OnTextChanged", function()
        refresh()
        if onChange then onChange(edit:GetText()) end
    end)
    edit:SetScript("OnEditFocusGained", refresh)
    edit:SetScript("OnEditFocusLost", refresh)
    edit:SetScript("OnEscapePressed", function(self) self:SetText("") self:ClearFocus() end)
    edit:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
    holder.edit = edit
    return holder
end

local function buildLeft(page)
    local left = CreateFrame("Frame", nil, page)
    widgets.left = left

    local search = makeSearch(left, L["Bu bölgede ara"], function(value)
        V.filter = lower(value or "")
        V.refreshList()
    end)
    search:SetPoint("TOPLEFT", left, "TOPLEFT", 0, 0)
    search:SetPoint("TOPRIGHT", left, "TOPRIGHT", 0, 0)
    search:SetHeight(22)
    widgets.search = search

    -- "Every zone" özeti
    local summary = CreateFrame("Frame", nil, left)
    summary:SetPoint("TOPLEFT", search, "BOTTOMLEFT", 0, -6)
    summary:SetPoint("TOPRIGHT", search, "BOTTOMRIGHT", 0, -6)
    summary:SetHeight(52)
    local sumLine = solid(summary, "ARTWORK", 0.3, 0.19, 0.09, 0.7)
    sumLine:SetPoint("BOTTOMLEFT", summary, "BOTTOMLEFT", 0, 0)
    sumLine:SetPoint("BOTTOMRIGHT", summary, "BOTTOMRIGHT", 0, 0)
    sumLine:SetHeight(1)
    widgets.summaryTitle = text(summary, FONT_TITLE, INK, 13)
    widgets.summaryTitle:SetPoint("TOPLEFT", summary, "TOPLEFT", 6, -5)
    widgets.summaryTitle:SetText(caps(L["Tüm bölgeler"]))
    widgets.summaryPct = text(summary, FONT_TITLE, RED, 20, "RIGHT")
    widgets.summaryPct:SetPoint("TOPRIGHT", summary, "TOPRIGHT", -6, -4)
    local questIcon = summary:CreateTexture(nil, "ARTWORK")
    questIcon:SetSize(14, 14)
    questIcon:SetPoint("BOTTOMLEFT", summary, "BOTTOMLEFT", 6, 5)
    questIcon:SetTexture(ICON_AVAILABLE)
    widgets.summaryQuests = text(summary, FONT_BOLD, INK, 11)
    widgets.summaryQuests:SetPoint("LEFT", questIcon, "RIGHT", 3, 0)
    widgets.summaryZones = text(summary, FONT_BOLD, INK, 11, "RIGHT")
    widgets.summaryZones:SetPoint("BOTTOMRIGHT", summary, "BOTTOMRIGHT", -6, 6)
    local tick = summary:CreateTexture(nil, "ARTWORK")
    tick:SetSize(14, 14)
    tick:SetPoint("RIGHT", widgets.summaryZones, "LEFT", -3, 0)
    tick:SetTexture(ICON_CHECK)

    -- Kaydırılabilir kıta/bölge listesi
    local scroll = UI.CreateScrollArea(left)
    scroll:SetPoint("TOPLEFT", summary, "BOTTOMLEFT", 0, -6)
    scroll:SetPoint("BOTTOMRIGHT", left, "BOTTOMRIGHT", -2, 0)
    widgets.listScroll = scroll
    widgets.listPool = newPool(scroll:GetContent(), function(content)
        local row = CreateFrame("Button", nil, content)
        row.bg = solid(row, "BACKGROUND", 0.35, 0.22, 0.1, 0.32)
        row.bg:SetAllPoints()
        local highlight = solid(row, "HIGHLIGHT", 0.35, 0.22, 0.1, 0.14)
        highlight:SetAllPoints()
        row.name = text(row, FONT_BODY, INK, 11)
        row.name:SetWordWrap(false)
        row.count = text(row, FONT_BODY, INK2, 11, "RIGHT")
        row.forever = row:CreateTexture(nil, "ARTWORK")
        row.forever:SetSize(13, 13)
        row.box = makeBox(row, 14)
        row.line = solid(row, "ARTWORK", 0.3, 0.19, 0.09, 0.5)
        row.line:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 0, 0)
        row.line:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", 0, 0)
        row.line:SetHeight(1)
        row:SetScript("OnClick", function(self)
            if self.qsContinent then
                local collapsed = cfg().continents
                collapsed[self.qsContinent] = not collapsed[self.qsContinent] or nil
                V.refreshList()
            elseif self.qsMap then
                V.selectZone(self.qsMap)
            end
        end)
        return row
    end)
    return left
end

local ROUND_BACKDROP = {
    bgFile = WHITE, edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", tile = false, edgeSize = 10,
    insets = { left = 2, right = 2, top = 2, bottom = 2 },
}

-- Bölüm başlığı: büyük harf serif + altında ince kahverengi çizgi
local function sectionTitle(parent, label)
    local title = text(parent, FONT_TITLE, INK, 12)
    title:SetPoint("TOPLEFT", parent, "TOPLEFT", 2, 0)
    title:SetText(caps(label))
    local line = solid(parent, "ARTWORK", 0.3, 0.19, 0.09, 0.55)
    line:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -16)
    line:SetPoint("TOPRIGHT", parent, "TOPRIGHT", 0, -16)
    line:SetHeight(1)
    return title
end

-- V-kesimli (kırlangıç kuyruklu) koyu kırmızı flama; içinde çift altın halkalı madalyon ve bölge seviyesi.
local function buildBanner(parent)
    local COLS, WIDTH, BODY, NOTCH = 23, 46, 66, 15
    local banner = CreateFrame("Frame", nil, parent)
    banner:SetSize(WIDTH, BODY)
    for index = 0, COLS - 1 do
        local middle = (COLS - 1) / 2
        local dist = math.abs(index - middle) / middle -- 0 ortada, 1 kenarda
        local height = BODY - NOTCH * (1 - dist)
        local column = solid(banner, "BACKGROUND", 0.47, 0.05, 0.07, 1)
        column:SetPoint("TOPLEFT", banner, "TOPLEFT", index * 2, 0)
        column:SetSize(2, height)
        local trim = solid(banner, "BORDER", 0.86, 0.66, 0.2, 1)
        trim:SetPoint("TOPLEFT", banner, "TOPLEFT", index * 2, -(height - 2))
        trim:SetSize(2, 2)
    end
    local top = solid(banner, "BORDER", 0.86, 0.66, 0.2, 1)
    top:SetPoint("TOPLEFT", banner, "TOPLEFT", 0, 0)
    top:SetSize(WIDTH, 2)
    local sideL = solid(banner, "BORDER", 0.86, 0.66, 0.2, 1)
    sideL:SetPoint("TOPLEFT", banner, "TOPLEFT", 0, 0)
    sideL:SetSize(2, BODY)
    local sideR = solid(banner, "BORDER", 0.86, 0.66, 0.2, 1)
    sideR:SetPoint("TOPRIGHT", banner, "TOPRIGHT", 0, 0)
    sideR:SetSize(2, BODY)

    local disc = banner:CreateTexture(nil, "ARTWORK")
    disc:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
    disc:SetVertexColor(0.28, 0.03, 0.05, 1)
    disc:SetSize(26, 26)
    disc:SetPoint("CENTER", banner, "TOP", 0, -27)
    placeRing(banner, 42, WIDTH / 2, -27, "OVERLAY")
    placeRing(banner, 32, WIDTH / 2, -27, "OVERLAY")
    widgets.bannerLevel = text(banner, FONT_TITLE, { 1, 0.87, 0.4 }, 16, "CENTER")
    widgets.bannerLevel:SetDrawLayer("OVERLAY", 2)
    widgets.bannerLevel:SetPoint("CENTER", banner, "TOP", 0, -27)
    return banner
end

local function buildMiddle(page)
    local outer = CreateFrame("Frame", nil, page)
    widgets.mid = outer

    local card = CreateFrame("Frame", nil, outer)
    card:SetAllPoints()
    local mid = CreateFrame("Frame", nil, outer)
    mid:SetPoint("TOPLEFT", outer, "TOPLEFT", 6, 0)
    mid:SetPoint("BOTTOMRIGHT", outer, "BOTTOMRIGHT", -6, 0)
    mid:SetFrameLevel(card:GetFrameLevel() + 1)

    -- Üst blok: başlık şeridi, flama + ilerleme, sayaçlar
    local top = CreateFrame("Frame", nil, mid)
    top:SetPoint("TOPLEFT", mid, "TOPLEFT", 0, 0)
    top:SetPoint("TOPRIGHT", mid, "TOPRIGHT", 0, 0)
    top:SetHeight(134)

    local stripShadow = solid(top, "BACKGROUND", 0.2, 0.12, 0.04, 0.3)
    stripShadow:SetPoint("TOPLEFT", top, "TOPLEFT", 1, -3)
    stripShadow:SetPoint("TOPRIGHT", top, "TOPRIGHT", -1, -3)
    stripShadow:SetHeight(34)
    local strip = CreateFrame("Frame", nil, top)
    strip:SetPoint("TOPLEFT", top, "TOPLEFT", 0, 0)
    strip:SetPoint("TOPRIGHT", top, "TOPRIGHT", 0, 0)
    strip:SetHeight(34)
    UI.SetBackdrop(strip, { backdrop = ROUND_BACKDROP, bg = { 0.9, 0.8, 0.6, 1 }, border = { 0.4, 0.27, 0.13, 1 } })
    local bang = strip:CreateTexture(nil, "ARTWORK")
    bang:SetSize(24, 24)
    bang:SetPoint("LEFT", strip, "LEFT", 8, 0)
    bang:SetTexture(ICON_AVAILABLE)
    widgets.zoneName = text(strip, FONT_TITLE, { 0.1, 0.06, 0.03 }, 20)
    widgets.zoneName:SetPoint("LEFT", bang, "RIGHT", 6, 0)
    widgets.zoneName:SetPoint("RIGHT", strip, "RIGHT", -8, 0)
    widgets.zoneName:SetWordWrap(false)

    local banner = buildBanner(top)
    banner:SetPoint("TOPLEFT", top, "TOPLEFT", 2, -42)

    local info = CreateFrame("Frame", nil, top)
    info:SetPoint("TOPLEFT", top, "TOPLEFT", 58, -42)
    info:SetPoint("TOPRIGHT", top, "TOPRIGHT", 0, -42)
    info:SetHeight(66)
    widgets.zoneSub = text(info, FONT_BODY, INK2, 11)
    widgets.zoneSub:SetPoint("TOPLEFT", info, "TOPLEFT", 0, -2)
    widgets.zoneSub:SetPoint("TOPRIGHT", info, "TOPRIGHT", 0, -2)
    widgets.zoneSub:SetWordWrap(false)
    widgets.zonePct = text(info, FONT_TITLE, RED, 28)
    widgets.zonePct:SetPoint("TOPLEFT", widgets.zoneSub, "BOTTOMLEFT", 0, -3)
    widgets.zoneQuests = text(info, FONT_BODY, INK2, 11)
    widgets.zoneQuests:SetPoint("LEFT", widgets.zonePct, "RIGHT", 10, -4)

    local barBox = CreateFrame("Frame", nil, info)
    barBox:SetPoint("BOTTOMLEFT", info, "BOTTOMLEFT", 0, 0)
    barBox:SetPoint("BOTTOMRIGHT", info, "BOTTOMRIGHT", 0, 0)
    barBox:SetHeight(11)
    UI.SetBackdrop(barBox, {
        backdrop = { bgFile = WHITE, edgeFile = WHITE, edgeSize = 1, insets = { left = 1, right = 1, top = 1, bottom = 1 } },
        bg = { 0.8, 0.7, 0.5, 1 }, border = { 0.3, 0.19, 0.09, 1 },
    })
    local bar = CreateFrame("StatusBar", nil, barBox)
    bar:SetStatusBarTexture(WHITE)
    bar:SetStatusBarColor(RED[1], RED[2], RED[3], 1)
    bar:SetPoint("TOPLEFT", barBox, "TOPLEFT", 2, -2)
    bar:SetPoint("BOTTOMRIGHT", barBox, "BOTTOMRIGHT", -2, 2)
    widgets.zoneBar = bar

    -- Durum sayaçları
    local counters = CreateFrame("Frame", nil, top)
    counters:SetPoint("TOPLEFT", top, "TOPLEFT", 0, -114)
    counters:SetPoint("TOPRIGHT", top, "TOPRIGHT", 0, -114)
    counters:SetHeight(18)
    widgets.cDone = makeCounter(counters, ICON_CHECK, GREEN, L["Tamamlanan"])
    widgets.cLog = makeCounter(counters, ICON_ACTIVE, GOLD, L["Günlükte"])
    widgets.cAvail = makeCounter(counters, ICON_AVAILABLE, GOLD, L["Alınabilir"])
    widgets.cLocked = makeCounter(counters, ICON_LOCK, INK2, L["Kilitli"])
    local x = 0
    for _, counter in ipairs({ widgets.cDone, widgets.cLog, widgets.cAvail, widgets.cLocked }) do
        counter:SetPoint("LEFT", counters, "LEFT", x, 0)
        x = x + 52
    end
    local xp = CreateFrame("Frame", nil, counters)
    xp:SetPoint("RIGHT", counters, "RIGHT", 0, 0)
    xp:SetSize(110, 18)
    xp:EnableMouse(true)
    widgets.xp = text(xp, FONT_BOLD, GREEN, 11, "RIGHT")
    widgets.xp:SetAllPoints()
    xp:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:SetText(L["Kalan deneyim"], 1, 0.82, 0)
        GameTooltip:AddLine(L["Bu bölgede kalan görevlerin tahmini XP'si, mevcut seviyenin XP çubuğuna oranlanır. Günlükteki görevler için gerçek değer, diğerleri için seviye bazlı tahmin kullanılır."], 1, 1, 1, true)
        GameTooltip:Show()
    end)
    xp:SetScript("OnLeave", function() GameTooltip:Hide() end)

    -- Alt bölümler: "Who has quests" (kare NPC portreleri) ve "Now"
    local who = CreateFrame("Frame", nil, mid)
    who:SetPoint("BOTTOMLEFT", mid, "BOTTOMLEFT", 0, 0)
    who:SetPoint("BOTTOMRIGHT", mid, "BOTTOMRIGHT", 0, 0)
    who:SetHeight(100)
    widgets.who = who
    sectionTitle(who, L["Görev verenler"])
    widgets.whoCount = text(who, FONT_BOLD, INK, 12, "RIGHT")
    widgets.whoCount:SetPoint("TOPRIGHT", who, "TOPRIGHT", -2, 0)
    widgets.whoEmpty = text(who, FONT_BODY, INK2, 11)
    widgets.whoEmpty:SetPoint("TOPLEFT", who, "TOPLEFT", 2, -26)
    widgets.whoEmpty:SetText(L["Şu an görev veren yok"])
    widgets.whoPool = newPool(who, function(parent)
        local card = CreateFrame("Button", nil, parent)
        card:SetSize(52, 52)
        UI.SetBackdrop(card, { backdrop = ROUND_BACKDROP, bg = { 0.78, 0.66, 0.44, 1 }, border = { 0.4, 0.27, 0.13, 1 } })
        -- Model yoksa/yüklenmezse görünen büyük ünlem
        card.bang = card:CreateTexture(nil, "ARTWORK")
        card.bang:SetSize(30, 30)
        card.bang:SetPoint("CENTER", card, "CENTER", 0, 0)
        card.bang:SetTexture(ICON_AVAILABLE)
        card.model = CreateFrame("PlayerModel", nil, card)
        card.model:SetPoint("TOPLEFT", card, "TOPLEFT", 3, -3)
        card.model:SetPoint("BOTTOMRIGHT", card, "BOTTOMRIGHT", -3, 3)
        card.model:EnableMouse(false)
        -- Sayılar karenin dışında, hemen altında: "? 2   ! 1"
        card.readyIcon = card:CreateTexture(nil, "ARTWORK")
        card.readyIcon:SetSize(12, 12)
        card.readyIcon:SetTexture(ICON_ACTIVE)
        card.readyIcon:SetPoint("TOPLEFT", card, "BOTTOMLEFT", 4, -3)
        card.readyText = text(card, FONT_BOLD, INK, 11)
        card.readyText:SetPoint("LEFT", card.readyIcon, "RIGHT", 2, 0)
        card.availIcon = card:CreateTexture(nil, "ARTWORK")
        card.availIcon:SetSize(12, 12)
        card.availIcon:SetTexture(ICON_AVAILABLE)
        card.availIcon:SetPoint("TOPLEFT", card, "BOTTOMLEFT", 30, -3)
        card.availText = text(card, FONT_BOLD, INK, 11)
        card.availText:SetPoint("LEFT", card.availIcon, "RIGHT", 2, 0)
        card:SetScript("OnClick", function(self)
            if self.qsNpc and V.mapID then Map:SetView(max(Map.zoom, 3.5), self.qsNpc.x, self.qsNpc.y) end
        end)
        card:SetScript("OnEnter", function(self)
            local npc = self.qsNpc
            if not npc then return end
            GameTooltip:SetOwner(self, "ANCHOR_TOP")
            GameTooltip:SetText(npc.name, 1, 0.82, 0)
            for index, quest in ipairs(npc.quests) do
                if index > 8 then
                    GameTooltip:AddLine(format(L["ve %d tane daha"], #npc.quests - 8), 0.7, 0.7, 0.7)
                    break
                end
                GameTooltip:AddLine(quest.name, 1, 1, 1)
            end
            GameTooltip:Show()
        end)
        card:SetScript("OnLeave", function() GameTooltip:Hide() end)
        return card
    end)

    local now = CreateFrame("Frame", nil, mid)
    now:SetPoint("BOTTOMLEFT", who, "TOPLEFT", 0, 6)
    now:SetPoint("BOTTOMRIGHT", who, "TOPRIGHT", 0, 6)
    now:SetHeight(64)
    sectionTitle(now, L["Şimdi"])
    widgets.nowIcon = now:CreateTexture(nil, "ARTWORK")
    widgets.nowIcon:SetSize(28, 28)
    widgets.nowIcon:SetPoint("CENTER", now, "TOPLEFT", 16, -40)
    local nowText = CreateFrame("Frame", nil, now)
    nowText:SetPoint("TOPLEFT", now, "TOPLEFT", 38, -26)
    nowText:SetPoint("BOTTOMRIGHT", now, "BOTTOMRIGHT", -108, 0)
    widgets.nowName = text(nowText, FONT_BOLD, GREEN, 12)
    widgets.nowName:SetPoint("TOPLEFT", nowText, "TOPLEFT", 0, -2)
    widgets.nowName:SetPoint("TOPRIGHT", nowText, "TOPRIGHT", 0, -2)
    widgets.nowName:SetWordWrap(false)
    widgets.nowSub = text(nowText, FONT_BODY, INK2, 10)
    widgets.nowSub:SetPoint("TOPLEFT", widgets.nowName, "BOTTOMLEFT", 0, -2)
    widgets.nowSub:SetPoint("TOPRIGHT", widgets.nowName, "BOTTOMRIGHT", 0, -2)
    widgets.nowSub:SetWordWrap(false)
    widgets.nowButtons = {}
    local pill = CreateFrame("Frame", nil, now)
    pill:SetSize(98, 30)
    pill:SetPoint("RIGHT", now, "RIGHT", 0, -12)
    UI.SetBackdrop(pill, { backdrop = ROUND_BACKDROP, bg = { 0.9, 0.8, 0.6, 1 }, border = { 0.4, 0.27, 0.13, 1 } })
    local function nowButton(index, icon, title, handler)
        local button = CreateFrame("Button", nil, pill)
        button:SetSize(24, 24)
        button:SetPoint("LEFT", pill, "LEFT", 5 + (index - 1) * 30, 0)
        local texture = button:CreateTexture(nil, "ARTWORK")
        texture:SetAllPoints()
        texture:SetTexture(icon)
        texture:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        button.texture = texture
        button:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
        button:SetScript("OnClick", function()
            if V.nextStop then handler(V.nextStop.questID) end
        end)
        setTip(button, title)
        widgets.nowButtons[index] = button
    end
    nowButton(1, "Interface\\Icons\\INV_Misc_Note_01", L["Ayrıntı"], openQuest)
    nowButton(2, "Interface\\Icons\\Ability_Tracking", L["Yönlendir"], function(questID) Hub.GoToQuest(questID) end)
    nowButton(3, "Interface\\Icons\\INV_Misc_Map_01", L["Haritada Göster"], function(questID) Hub.ShowQuestOnMap(questID) end)

    local map = buildMap(mid)
    map:SetPoint("TOPLEFT", top, "BOTTOMLEFT", 0, -6)
    map:SetPoint("BOTTOMRIGHT", now, "TOPRIGHT", 0, 6)
    return outer
end

local function buildRight(page)
    local right = CreateFrame("Frame", nil, page)
    widgets.right = right
    local scroll = UI.CreateScrollArea(right)
    scroll:SetPoint("TOPLEFT", right, "TOPLEFT", 0, 0)
    scroll:SetPoint("BOTTOMRIGHT", right, "BOTTOMRIGHT", -2, 0)
    widgets.rightScroll = scroll
    widgets.rowPool = newPool(scroll:GetContent(), createRow)
    return right
end

---------------------------------------------------------------------------
-- Yenileme: sol sütun
---------------------------------------------------------------------------
local function zoneMatches(stats, filter)
    if filter == "" then return true end
    if find(lower(stats.name), filter, 1, true) then return true end
    for _, quest in ipairs(stats.quests) do
        if find(lower(quest.name), filter, 1, true) then return true end
    end
    return false
end

local function percentText(done, total)
    if total <= 0 then return "0%" end
    return format("%d%%", floor(done / total * 100))
end

function V.refreshList()
    if not widgets.listPool then return end
    local overview = Stats:GetOverview()
    widgets.summaryPct:SetText(percentText(overview.done, overview.total))
    local complete = overview.total > 0 and overview.done >= overview.total
    local pctColor = complete and GREEN or RED
    widgets.summaryPct:SetTextColor(pctColor[1], pctColor[2], pctColor[3])
    widgets.summaryQuests:SetText(format("%d / %d", overview.done, overview.total))
    widgets.summaryZones:SetText(format("%d / %d", overview.zonesDone, overview.zoneCount))

    local pool, content = widgets.listPool, widgets.listScroll:GetContent()
    pool:reset()
    local y = 0
    local filtering = V.filter ~= ""
    local collapsed = cfg() and cfg().continents or {}
    local foreverTexture, f1, f2, f3, f4 = foreverIcon()
    local api = Stats.ForeverApi()

    for _, continent in ipairs(overview.continents) do
        local shown = {}
        for _, stats in ipairs(continent.zones) do
            if zoneMatches(stats, V.filter) then shown[#shown + 1] = stats end
        end
        if #shown > 0 then
            local head = pool:acquire()
            head:SetHeight(HEAD_ROW)
            head:ClearAllPoints()
            head:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -y)
            head:SetPoint("TOPRIGHT", content, "TOPRIGHT", 0, -y)
            head.qsContinent, head.qsMap = continent.id, nil
            head.bg:SetColorTexture(0.35, 0.22, 0.1, 0)
            head.bg:Show()
            head.line:Show()
            head.forever:Hide()
            setFont(head.name, FONT_TITLE, 12)
            head.name:SetTextColor(INK[1], INK[2], INK[3])
            head.name:SetText(caps(continent.name))
            head.box:place(head, "RIGHT", -4, 0)
            head.box:set(not (collapsed[continent.id] and not filtering))
            head.box:show(true)
            setFont(head.count, FONT_BOLD, 11)
            head.count:ClearAllPoints()
            head.count:SetPoint("RIGHT", head, "RIGHT", -24, 0)
            head.count:SetText(format("%d / %d", continent.done, continent.total))
            head.count:SetTextColor(INK2[1], INK2[2], INK2[3])
            head.name:ClearAllPoints()
            head.name:SetPoint("LEFT", head, "LEFT", 6, 0)
            head.name:SetPoint("RIGHT", head.count, "LEFT", -4, 0)
            y = y + HEAD_ROW

            if filtering or not collapsed[continent.id] then
                for _, stats in ipairs(shown) do
                    local row = pool:acquire()
                    row:SetHeight(LIST_ROW)
                    row:ClearAllPoints()
                    row:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -y)
                    row:SetPoint("TOPRIGHT", content, "TOPRIGHT", 0, -y)
                    row.qsContinent, row.qsMap = nil, stats.mapID
                    row.bg:SetColorTexture(0.35, 0.22, 0.1, 0.34)
                    row.bg:SetShown(stats.mapID == V.mapID)
                    row.box:show(false)
                    row.line:Hide()
                    setFont(row.name, FONT_BODY, 11)
                    setFont(row.count, FONT_BODY, 11)
                    local done = stats.done >= stats.total
                    row.name:SetTextColor(INK[1], INK[2], INK[3])
                    row.name:SetText(stats.name)
                    row.count:ClearAllPoints()
                    row.count:SetPoint("RIGHT", row, "RIGHT", -6, 0)
                    row.count:SetText(format("%d / %d", stats.done, stats.total))
                    local cc = done and GREEN or INK2
                    row.count:SetTextColor(cc[1], cc[2], cc[3])
                    local reserve = 76
                    if api and stats.foreverCount > 0 then
                        row.forever:SetTexture(foreverTexture)
                        row.forever:SetTexCoord(f1, f2, f3, f4)
                        row.forever:ClearAllPoints()
                        row.forever:SetPoint("RIGHT", row.count, "LEFT", -4, 0)
                        row.forever:Show()
                        reserve = 94
                    else
                        row.forever:Hide()
                    end
                    row.name:ClearAllPoints()
                    row.name:SetPoint("LEFT", row, "LEFT", 14, 0)
                    row.name:SetPoint("RIGHT", row, "RIGHT", -reserve, 0)
                    y = y + LIST_ROW
                end
            end
        end
    end
    widgets.listScroll:SetContentHeight(y + 4)
end

---------------------------------------------------------------------------
-- Yenileme: orta sütun
---------------------------------------------------------------------------
local function applyPins(entry)
    if entry and entry.mapID ~= V.mapID then return end
    Map:SetPins(entry)
    widgets.whoPool:reset()
    local count = 0
    local npcs = entry and entry.npcs or {}
    for _, npc in ipairs(npcs) do
        if count >= 5 then break end
        count = count + 1
        local card = widgets.whoPool:acquire()
        card:ClearAllPoints()
        card:SetPoint("TOPLEFT", widgets.who, "TOPLEFT", 2 + (count - 1) * 62, -24)
        card.qsNpc = npc
        -- NPC portresi: üç boyutlu model; kimlik/model yoksa büyük "!" simgesi kalır
        local shown = false
        if type(npc.id) == "number" and card.model.SetCreature then
            card.model:ClearModel()
            shown = pcall(card.model.SetCreature, card.model, npc.id)
            if shown and card.model.SetPortraitZoom then pcall(card.model.SetPortraitZoom, card.model, 1) end
        end
        card.model:SetShown(shown)
        card.bang:SetShown(not shown)
        card.readyIcon:SetShown(npc.ready > 0)
        card.readyText:SetShown(npc.ready > 0)
        card.readyText:SetText(tostring(npc.ready))
        card.availIcon:SetShown(npc.avail > 0)
        card.availText:SetShown(npc.avail > 0)
        card.availText:SetText(tostring(npc.avail))
    end
    widgets.whoCount:SetText(entry and #npcs > 0 and tostring(#npcs) or "")
    widgets.whoEmpty:SetShown(entry ~= nil and count == 0)
end

function V.refreshNow()
    local stop = V.mapID and Stats:GetNextStop(V.mapID) or nil
    V.nextStop = stop
    if stop then
        widgets.nowIcon:SetTexture(STATE_ICON[stop.state] or ICON_AVAILABLE)
        widgets.nowName:SetText(stop.name)
        widgets.nowName:SetTextColor(GREEN[1], GREEN[2], GREEN[3])
        local sub
        if stop.fromPlan then
            sub = L["Planınızın sıradaki durağı"]
        elseif stop.state == "ready" then
            sub = L["Teslime hazır"]
        elseif stop.state == "active" then
            sub = L["Sürüyor"]
        else
            sub = L["Şu an alınabilir"]
        end
        widgets.nowSub:SetText(sub)
    else
        widgets.nowIcon:SetTexture(ICON_CHECK)
        widgets.nowName:SetText(L["Bu bölgede sıradaki görev yok"])
        widgets.nowName:SetTextColor(INK2[1], INK2[2], INK2[3])
        widgets.nowSub:SetText("")
    end
    for _, button in ipairs(widgets.nowButtons) do
        button:SetEnabled(stop ~= nil)
        button.texture:SetDesaturated(stop == nil)
    end
end

function V.refreshMiddle()
    local stats = V.mapID and Stats:Get(V.mapID)
    V.stats = stats
    widgets.mid:SetShown(stats ~= nil)
    widgets.right:SetShown(stats ~= nil)
    if not stats then return end

    widgets.zoneName:SetText(stats.name)
    Map.zoneLabel:SetText(stats.name)
    widgets.bannerLevel:SetText(stats.lo > 0 and tostring(stats.lo) or "-")
    local range
    if stats.lo > 0 and stats.hi > stats.lo then
        range = format(L["Seviye %d-%d"], stats.lo, stats.hi)
    elseif stats.lo > 0 then
        range = format(L["Seviye %d"], stats.lo)
    end
    local parts = {}
    if stats.continentName then parts[#parts + 1] = stats.continentName end
    if range then parts[#parts + 1] = range end
    widgets.zoneSub:SetText(table.concat(parts, " · "))

    widgets.zonePct:SetText(percentText(stats.done, stats.total))
    local pctColor = (stats.total > 0 and stats.done >= stats.total) and GREEN or RED
    widgets.zonePct:SetTextColor(pctColor[1], pctColor[2], pctColor[3])
    widgets.zoneQuests:SetText(format(L["%d / %d görev"], stats.done, stats.total))
    widgets.zoneBar:SetMinMaxValues(0, max(1, stats.total))
    widgets.zoneBar:SetValue(stats.done)
    widgets.zoneBar:SetStatusBarColor(pctColor[1], pctColor[2], pctColor[3], 1)

    widgets.cDone.value:SetText(tostring(stats.done))
    widgets.cLog.value:SetText(tostring(stats.ready + stats.active))
    widgets.cAvail.value:SetText(tostring(stats.available))
    widgets.cLocked.value:SetText(tostring(stats.locked))

    local xpMax = UnitXPMax and UnitXPMax("player") or 0
    if xpMax and xpMax > 0 and stats.xp > 0 then
        widgets.xp:SetText(format(L["Kalan +%.1f sv"], stats.xp / xpMax))
    else
        widgets.xp:SetText("")
    end

    if Map.mapID ~= V.mapID then Map:SetArt(V.mapID) end
    applyPins(Stats:GetPins(V.mapID, applyPins))
    V.refreshNow()
end

---------------------------------------------------------------------------
-- Yenileme: sağ sütun (Plan / Rewards / New in Forever / Quest Chains)
---------------------------------------------------------------------------
local function sectionOpen(key)
    return not (cfg() and cfg().sections and cfg().sections[key] == false)
end

local function toggleSection(key)
    local sections = cfg().sections
    sections[key] = not sectionOpen(key) and true or false
    V.refreshRight()
end

local function toggleExpanded(key)
    V.expanded[key] = not V.expanded[key]
    V.refreshRight()
end

local function sortQuests(list)
    local copy = {}
    for index, quest in ipairs(list) do copy[index] = quest end
    sort(copy, function(a, b)
        local ra, rb = a.required or 0, b.required or 0
        if ra ~= rb then return ra < rb end
        return a.name < b.name
    end)
    return copy
end

local function questTip(quest)
    return function(tooltip)
        tooltip:SetText(quest.name, 1, 0.82, 0)
        if quest.level and quest.level > 0 then tooltip:AddLine(format(L["Seviye %d"], quest.level), 1, 1, 1) end
        tooltip:AddLine(L["Tık: zincir / bilgi kartı"], 0.6, 0.8, 1)
    end
end

function V.refreshRight()
    if not widgets.rowPool then return end
    local stats = V.stats
    if not stats then return end
    local pool, content = widgets.rowPool, widgets.rightScroll:GetContent()
    pool:reset()
    local y = 0
    local function add(spec)
        local row = pool:acquire()
        applyRow(row, spec)
        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -y)
        row:SetPoint("TOPRIGHT", content, "TOPRIGHT", 0, -y)
        y = y + (spec.height or 20) + (spec.gap or 0)
    end
    local function message(textValue)
        add({ title = textValue, titleColor = INK2, height = 22, indent = 6 })
    end

    -- Plan
    local planOpen = sectionOpen("plan")
    add({ kind = "header", line = true, height = 28, expandable = planOpen, title = caps(L["Plan"]),
          onClick = function() toggleSection("plan") end })
    if planOpen then
        add({ title = L["Şimdilik dışarıda"], titleColor = INK2, right = tostring(stats.locked), rightColor = INK2, height = 22, indent = 2 })
        local any = false
        for _, key in ipairs(Stats.REASON_ORDER) do
            local group = stats.reasons[key]
            if group then
                any = true
                local open = V.expanded["plan:" .. key] and true or false
                local sub
                if key == "level" and group.minLevel then sub = format(L["Seviye %d"], group.minLevel) end
                add({ icon = ICON_LOCK, title = REASON_TEXT[key], sub = sub, height = sub and 30 or 22, indent = 6,
                      right = tostring(group.count), expandable = open,
                      onClick = function() toggleExpanded("plan:" .. key) end })
                if open then
                    local list = sortQuests(group.quests)
                    for index, quest in ipairs(list) do
                        if index > 12 then
                            message(format(L["ve %d tane daha"], #list - 12))
                            break
                        end
                        add({ title = quest.name, indent = 22, height = 18, right = quest.required and quest.required > 1 and tostring(quest.required) or nil,
                              rightColor = INK2, tip = questTip(quest), onClick = function() openQuest(quest.id) end })
                    end
                end
            end
        end
        if not any then message(L["Hiçbir görev dışarıda değil"]) end
    end

    -- Rewards
    local rewardsOpen = sectionOpen("rewards")
    local rewards
    if rewardsOpen then
        if V.rewardsScanned ~= Stats:Generation() then
            V.rewardsScanned = Stats:Generation()
            Stats:ScanRewards(V.mapID)
        end
        rewards = Stats:GetRewards(V.mapID, V.rewardTab)
    end
    local allRewards = Stats:GetRewards(V.mapID, "all")
    add({ kind = "header", line = true, height = 28, expandable = rewardsOpen, title = caps(L["Ödüller"]), gap = 0,
          right = tostring(#allRewards), onClick = function() toggleSection("rewards") end })
    if rewardsOpen then
        add({ kind = "tabs", height = 22 })
        if #rewards == 0 then
            message(V.rewardTab == "done" and L["Teslim edilen görevlerin kayıtlı ödülü yok."] or L["Günlüğünüzdeki görevlerin ödülleri burada listelenir."])
        end
        for _, reward in ipairs(rewards) do
            local item = reward.item
            local color = ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[item.quality]
            local tag
            if reward.tag == "empty" then
                tag = L["boş yuva"]
            elseif type(reward.tag) == "number" then
                tag = format(L["+%d eşya seviyesi"], reward.tag)
            end
            add({
                chainSlot = true, chain = QS.ChainDB:GetChainID(reward.questID) and true or nil,
                icon = reward.done and ICON_CHECK or nil, item = item.icon or "Interface\\Icons\\INV_Misc_QuestionMark",
                itemColor = color and { color.r, color.g, color.b } or INK2,
                title = (item.count and item.count > 1) and format("%s x%d", item.name, item.count) or item.name,
                titleColor = color and { color.r * 0.7, color.g * 0.7, color.b * 0.7 } or INK,
                sub = reward.questName, right = tag, rightColor = GREEN, height = 38, itemID = item.id,
                onClick = function() openQuest(reward.questID) end,
            })
        end
    end

    -- New in Forever
    local foreverOpen = sectionOpen("forever")
    local api = Stats.ForeverApi()
    local fTexture, f1, f2, f3, f4 = foreverIcon()
    add({ kind = "header", line = true, height = 28, expandable = foreverOpen, title = caps(L["Forever'da Yeni"]),
          icon = fTexture, coords = { f1, f2, f3, f4 }, iconSize = 16, right = api and tostring(stats.foreverCount) or "-",
          onClick = function() toggleSection("forever") end })
    if foreverOpen then
        if not api then
            message(L["Hangi görevlerin yeni olduğunu söylemek için Queston Forever gerekir."])
        elseif stats.foreverCount == 0 then
            message(L["Bu bölgede Forever'a özel görev yok."])
        else
            local expanded = V.expanded.forever and true or false
            local list = sortQuests(stats.forever)
            local limit = expanded and #list or min(5, #list)
            for index = 1, limit do
                local quest = list[index]
                add({ chain = QS.ChainDB:GetChainID(quest.id) and true or nil, chainSlot = true, icon = STATE_ICON[quest.state],
                      desaturate = quest.state == "active", title = quest.name, indent = 6, height = 26,
                      tip = questTip(quest), onClick = function() openQuest(quest.id) end })
            end
            if #list > 5 then
                add({ title = expanded and L["Daha az göster"] or format(L["ve %d tane daha"], #list - 5), titleColor = INK2,
                      indent = 6, height = 20, expandable = expanded, onClick = function() toggleExpanded("forever") end })
            end
        end
    end

    -- Quest Chains
    local chainsOpen = sectionOpen("chains")
    local chains, finished = Stats:GetChains(V.mapID)
    add({ kind = "header", line = true, height = 28, expandable = chainsOpen, title = caps(L["Görev Zincirleri"]),
          right = chains and format("%d / %d", finished, #chains) or "-", onClick = function() toggleSection("chains") end })
    if chainsOpen then
        if not chains then
            message(L["Zincir verisi hazırlanıyor…"])
        elseif #chains == 0 then
            message(L["Bu bölgede zincir yok."])
        else
            local expanded = V.expanded.chains and true or false
            local limit = expanded and #chains or min(8, #chains)
            for index = 1, limit do
                local chain = chains[index]
                add({ icon = ICON_CHAIN, title = chain.name, indent = 6, height = 22,
                      right = format("%d / %d", chain.completed, chain.size), rightColor = chain.finished and GREEN or INK2,
                      tip = function(tooltip)
                          tooltip:SetText(chain.name, 1, 0.82, 0)
                          tooltip:AddLine(L["Tık: zincir görünümünü aç"], 0.6, 0.8, 1)
                      end,
                      onClick = function()
                          local atlas = QS.Atlas
                          if not (atlas and atlas.enabled and atlas:ShowQuest(chain.rootID)) then
                              QS:Print(L["Atlas modülü kapalı. Açmak için /qs enable atlas"])
                          end
                      end })
            end
            if #chains > 8 then
                add({ title = expanded and L["Daha az göster"] or format(L["ve %d tane daha"], #chains - 8), titleColor = INK2,
                      indent = 6, height = 20, expandable = expanded, onClick = function() toggleExpanded("chains") end })
            end
        end
    end

    widgets.rightScroll:SetContentHeight(y + 6)
end

---------------------------------------------------------------------------
-- Seçim ve yaşam döngüsü
---------------------------------------------------------------------------
function V.refreshAll()
    if not (V.page and V.page:IsVisible()) then return end
    local overview = Stats:GetOverview()
    local ready = QS.ZoneIndex:IsReady() and overview.zoneCount > 0
    widgets.status:SetShown(not ready)
    widgets.left:SetShown(ready)
    if not ready then
        widgets.mid:Hide()
        widgets.right:Hide()
        if not QS.QuestieAdapter:IsReady() then
            widgets.status:SetText(L["QuestieDB bulunamadı veya yüklenmedi; görev veritabanı özellikleri devre dışı."])
        else
            widgets.status:SetText(L["Görev veritabanı hazırlanıyor…"])
        end
        return
    end
    if not (V.mapID and Stats:Get(V.mapID)) then V.mapID = V.defaultZone(overview) end
    V.refreshMiddle()
    V.refreshList()
    V.refreshRight()
end

function V.defaultZone(overview)
    local saved = cfg() and cfg().hubZone
    if not V.initialized then
        local playerMap = Geo.PlayerMap()
        local zoneMap = playerMap and Geo.ZoneMap(playerMap)
        if zoneMap and Stats:Get(zoneMap) and Stats:Get(zoneMap).total > 0 then return zoneMap end
    end
    if saved and saved > 0 and Stats:Get(saved) and Stats:Get(saved).total > 0 then return saved end
    local first = overview.continents[1] and overview.continents[1].zones[1]
    return first and first.mapID or nil
end

function V.selectZone(mapID)
    V.mapID = mapID
    if cfg() then cfg().hubZone = mapID end
    V.refreshAll()
end

local function buildPage(parent)
    local page = CreateFrame("Frame", nil, parent)
    page:SetAllPoints()
    V.page = page

    local body = CreateFrame("Frame", nil, page)
    body:SetPoint("TOPLEFT", page, "TOPLEFT", PAD, -PAD)
    body:SetPoint("BOTTOMRIGHT", page, "BOTTOMRIGHT", -PAD, PAD)

    widgets.status = text(page, FONT_BOLD, INK2, 13, "CENTER")
    widgets.status:SetPoint("CENTER", page, "CENTER", 0, 0)
    widgets.status:SetWidth(520)
    widgets.status:Hide()

    local left, mid, right = buildLeft(body), buildMiddle(body), buildRight(body)
    left:SetPoint("TOPLEFT", body, "TOPLEFT", 0, 0)
    left:SetPoint("BOTTOMLEFT", body, "BOTTOMLEFT", 0, 0)
    right:SetPoint("TOPRIGHT", body, "TOPRIGHT", 0, 0)
    right:SetPoint("BOTTOMRIGHT", body, "BOTTOMRIGHT", 0, 0)
    mid:SetPoint("TOPLEFT", left, "TOPRIGHT", GAP, 0)
    mid:SetPoint("BOTTOMLEFT", left, "BOTTOMRIGHT", GAP, 0)
    mid:SetPoint("TOPRIGHT", right, "TOPLEFT", -GAP, 0)
    mid:SetPoint("BOTTOMRIGHT", right, "BOTTOMLEFT", -GAP, 0)

    -- Sütunlar arasında yumuşak gölgeli dikey ayırıcılar
    local function separator(anchorFrame, onRight)
        local dx = onRight and GAP / 2 or -GAP / 2
        local line = solid(body, "BORDER", 0.3, 0.19, 0.09, 0.55)
        line:SetPoint("TOP", anchorFrame, onRight and "TOPRIGHT" or "TOPLEFT", dx, 0)
        line:SetPoint("BOTTOM", anchorFrame, onRight and "BOTTOMRIGHT" or "BOTTOMLEFT", dx, 0)
        line:SetWidth(1)
        local soft = body:CreateTexture(nil, "BORDER")
        soft:SetPoint("TOPLEFT", line, "TOPRIGHT", 0, 0)
        soft:SetPoint("BOTTOMLEFT", line, "BOTTOMRIGHT", 0, 0)
        soft:SetWidth(3)
        fade(soft, true, 0.25, 0.15, 0.05, 0.28, 0)
    end
    separator(left, true)
    separator(right, false)

    local function sizeColumns(width)
        local usable = (width or body:GetWidth() or 0) - 2 * GAP
        if usable < 100 then return end
        left:SetWidth(floor(usable * 0.24))
        right:SetWidth(floor(usable * 0.38))
    end
    body:SetScript("OnSizeChanged", function(_, width) sizeColumns(width) end)
    sizeColumns((body:GetWidth() or 0) > 100 and body:GetWidth() or 1004 - 2 * PAD)

    -- Sol ve sağ sütun genişlikleri yerleştikten sonra harita yerleşimi güncellenir
    page:SetScript("OnShow", function() Map:Layout() end)
    return page
end

local function onShow()
    if not V.page then return end
    Stats:Refresh(V.mapID)
    V.refreshAll()
    V.initialized = true
end

function V.OnStatsChanged()
    if V.page and V.page:IsVisible() then V.refreshAll() end
end

function V.OnStale()
    if V.page and V.page:IsVisible() then
        Stats:Refresh(V.mapID)
        V.refreshAll()
    end
end

local itemPending = false
function V.OnItems()
    if itemPending or not (V.page and V.page:IsVisible()) then return end
    itemPending = true
    C_Timer.After(0.5, function()
        itemPending = false
        if V.page and V.page:IsVisible() then V.refreshRight() end
    end)
end

function V.OnFocus()
    if V.page and V.page:IsVisible() and V.stats then V.refreshNow() end
end

local listener = {}
function listener:OnStatsChanged() V.OnStatsChanged() end
function listener:OnStale() V.OnStale() end
function listener:OnItems() V.OnItems() end
function listener:OnFocus() V.OnFocus() end
Events:Subscribe("QS_ZONESTATS_CHANGED", listener, "OnStatsChanged")
Events:Subscribe("QS_ZONESTATS_STALE", listener, "OnStale")
Events:Subscribe("QS_ZONESTATS_ITEMS", listener, "OnItems")
Events:Subscribe("SUPER_TRACKING_CHANGED", listener, "OnFocus")
Events:Subscribe("QS_CHRONICLE_UPDATED", listener, "OnFocus")

-- Parşömen çizim yardımcıları (Zincirler sayfası da kullanır)
UI.Ink = {
    text = text, solid = solid, paint = paint, newPool = newPool, setFont = setFont,
    FONT_TITLE = FONT_TITLE, FONT_BODY = FONT_BODY, FONT_BOLD = FONT_BOLD,
    INK = INK, INK2 = INK2, RED = RED, GREEN = GREEN, GOLD = GOLD, PARCH_TOP = PARCH_TOP, PARCH_BOT = PARCH_BOT,
    openQuest = openQuest,
}

Hub:RegisterPage("atlas", {
    build = buildPage,
    onShow = onShow,
    hideSearch = true,
    hideFooter = true,
    parchment = true,
    infoTitle = L["Bölge Atlası"],
    info = {
        L["Her bölgedeki görevlerinizi QuestieDB verisiyle sınıflandırır: tamamlanan, günlükteki, şu an alınabilir ve şimdilik kilitli."],
        L["Sol listeden bölge seçin; harita, sıradaki durak, görev verenler, plan, ödüller ve zincirler o bölgeye göre güncellenir."],
        L["XP ve eşya yükseltmeleri tahmindir; Questie ödülleri saklamadığı için ödüller yalnızca günlüğünüzdeki görevlerden okunur."],
    },
})
