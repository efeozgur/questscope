local addonName, QS = ...

local type, pairs, ipairs, pcall, tostring = type, pairs, ipairs, pcall, tostring
local max = math.max
local floor, rad, deg, cos, sin, atan2 = math.floor, math.rad, math.deg, math.cos, math.sin, math.atan2
local format = string.format
local tinsert = table.insert
local L, UI, Events, Geo = QS.L, QS.UI, QS.Events, QS.Geo

--[[
    QuestScope ana Hub penceresi (Adventure Guide tarzı), ~960x600.

    * Blizzard'ın klasik koyu arka planı + UI-DialogBox-Gold-Border kenarlığı (tema ayarından bağımsız) ve
      koyu kırmızı UIPanelButtonTemplate düğmeleri.
    * Üst çubuk: ortada "<Bölge>  Seviye N", sağda aktif sekmeye göre yer tutucusu değişen arama kutusu ve kırmızı X.
    * Sağ dış kenarda 8 kare ikon sekmesi (Guide, Chains, Dungeons, Items, Roadmap, NPCs, Settings);
      aktif sekmenin kenarlığı parlak sarı (1, 0.82, 0).
    * Kalıcı alt bilgi şeridi: odaklanılan görev (süper-izlenen) + rehber durumu; "Haritada Gör" ve "Oraya Git".
    * /qs ve mini harita düğmesiyle açılır (düğme sürükleyerek mini harita çevresinde konumlandırılır).

    Sayfa kaydı: QS.Hub:RegisterPage(anahtar, { build = işlev(ebeveyn) -> çerçeve, onShow = işlev, onSearch = işlev(metin),
    placeholder = metin }). Kayıtsız sekmeler, ilgili mevcut pencereyi açan başlatıcı sayfa gösterir.
]]

local Hub = {}
QS.Hub = Hub

local WIDTH, HEIGHT = 1040, 690
local RAIL_BUTTON, RAIL_GAP = 34, 6   -- sağ dış kenardaki dikey ikon rayı
local CONTENT_TOP = 50                  -- tek şeritli başlığın altı
local HEADER_HEIGHT = 34
local FOOTER_HEIGHT = 44
local GOLD = { 1, 0.82, 0, 1 }

local FRAME_BACKDROP = {
    bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
    edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Gold-Border",
    tile = true, tileSize = 32, edgeSize = 32,
    insets = { left = 11, right = 12, top = 12, bottom = 11 },
}

local RAIL_BACKDROP = {
    bgFile = "Interface\\Buttons\\WHITE8X8",
    edgeFile = "Interface\\Buttons\\WHITE8X8",
    edgeSize = 2,
    insets = { left = 2, right = 2, top = 2, bottom = 2 },
}

local TABS = {
    { key = "guide", main = true, icon = "Interface\\Icons\\INV_Misc_Book_09", name = L["Rehber"], hint = L["Rehber & Adımlar"], placeholder = L["Ara"] },
    { key = "atlas", main = true, icon = "Interface\\Icons\\INV_Misc_Map02", name = L["Bölge"], hint = L["Bölge Atlası & İlerleme"], placeholder = L["Ara"] },
    { key = "chains", main = true, icon = "Interface\\Icons\\Spell_Frost_ChainsOfIce", name = L["Zincirler"], hint = L["Görev Zincirleri"], placeholder = L["Zincir ara"] },
    { key = "dungeons", main = true, icon = "Interface\\Icons\\Spell_Arcane_PortalIronForge", name = L["Zindanlar"], hint = L["Zindan & Raidler"], placeholder = L["Ara"] },
    { key = "items", main = true, icon = "Interface\\Icons\\INV_Misc_Bag_08", name = L["Eşyalar"], hint = L["Eşya & Çanta"], placeholder = L["Ara"] },
    { key = "roadmap", tool = true, icon = "Interface\\Icons\\INV_Misc_Map_01", name = L["Yol Haritası"], hint = L["Bölge Seviye Yol Haritası"], placeholder = L["Ara"] },
    { key = "npcs", main = true, icon = "Interface\\Icons\\INV_Misc_GroupLooking", name = L["NPC'ler"], hint = L["NPC & Hizmetler"], placeholder = L["NPC ara"] },
    { key = "settings", tool = true, icon = "Interface\\Icons\\INV_Feather_05", name = L["Ayarlar"], hint = L["Ayarlar & Modüller"], placeholder = L["Ara"] },
}

local function cfg()
    return QS.db and QS.db.settings and QS.db.settings.hub
end

---------------------------------------------------------------------------
-- Durum
---------------------------------------------------------------------------
local frame, content, titleText, searchBox, closeButton, infoButton, strip, header
local darkLayer, paperLayer, medalFrame, applyMode, headerBand, headerLine
local railButtons = {}
local pageDefs, pageFrames = {}, {}
local activeTab
local footer = {}
local minimapButton

---------------------------------------------------------------------------
-- Eylemler (modül pencerelerini açan yardımcılar)
---------------------------------------------------------------------------
local function openModuleWindow(commandName, argument)
    local command = QS.SlashCommands[commandName]
    if command then command(argument or "") end
end

local function showQuestOnMap(questID)
    if C_SuperTrack and C_SuperTrack.SetSuperTrackedQuestID then C_SuperTrack.SetSuperTrackedQuestID(questID) end
    if InCombatLockdown() then return end
    local mapID = GetQuestUiMapID and GetQuestUiMapID(questID)
    if type(mapID) ~= "number" or mapID <= 0 then mapID = Geo.PlayerMap() end
    if OpenWorldMap then
        pcall(OpenWorldMap, mapID)
    elseif _G.WorldMapFrame then
        pcall(ShowUIPanel, _G.WorldMapFrame)
        if mapID and _G.WorldMapFrame.SetMapID then pcall(_G.WorldMapFrame.SetMapID, _G.WorldMapFrame, mapID) end
    end
end

local function goToQuest(questID)
    local arrow = QS:GetModule("WaypointArrow")
    if arrow and arrow.enabled and arrow:TrackQuest(questID) then
        QS:Print(L["Yönlendirme oku bu göreve ayarlandı."])
    else
        QS:Print(L["Ok açık değil veya bu görev için hedef bulunamadı."])
    end
end

-- Sayfaların (ör. Bölge Atlası) kullandığı ortak eylemler
Hub.ShowQuestOnMap = showQuestOnMap
Hub.GoToQuest = goToQuest

---------------------------------------------------------------------------
-- Başlatıcı sayfalar (varsayılan; modüller RegisterPage ile kendi sayfalarını verebilir)
---------------------------------------------------------------------------
local LAUNCHERS = {
    guide = {
        title = L["Rehber & Adımlar"],
        text = L["Bulunduğunuz bölgenin görevlerini seviye aralıklarına bölüp sıralı rota adımlarına çevirir. Bir adıma tıklayınca ok başlar; atlanan görevlerin nedeni pencerenin altında listelenir."],
        actions = { { L["Chronicle'ı aç"], function() openModuleWindow("chronicle") end } },
    },
    chains = {
        title = L["Görev Zincirleri"],
        text = L["Görev zincirlerini düğüm kartları ve bağlantı çizgileriyle gösterir. Boş zeminden sürükleyerek gezin, Ctrl+tekerlekle yakınlaştırın. RPG Modu gelecek adımları ve spoiler'ları gizler."],
        actions = { { L["The Atlas'ı aç"], function() openModuleWindow("atlas") end } },
    },
    dungeons = {
        title = L["Zindan & Raidler"],
        text = L["Bir zindan girişine yaklaşınca, almadığınız zindan görevlerini ekranın üstünde bir uyarıyla bildirir. Uyarıdan Atlas'ı veya haritayı açabilirsiniz."],
        actions = { { L["Zindan kontrolünü çalıştır"], function() openModuleWindow("dungeon") end } },
    },
    items = {
        title = L["Eşya & Çanta"],
        text = L["Eğitmen, tüccar ve hizmet NPC'lerini ada veya unvana göre arar, satıra tıklayınca oku başlatır. Syndicator yüklüyse eşyalarınızın çanta, banka, alt, posta ve lonca bankası adetlerini de listeler."],
        actions = { { L["Eşya sayımını aç"], function() openModuleWindow("npc") end } },
    },
    roadmap = {
        title = L["Bölge Seviye Yol Haritası"],
        text = L["Bölgenizin görevleri seviye aralıklarına bölünmüş olarak Chronicle penceresinde listelenir; üstteki çubuk bölge tamamlanma yüzdesini gösterir."],
        actions = { { L["Chronicle'ı aç"], function() openModuleWindow("chronicle") end } },
    },
    npcs = {
        title = L["NPC & Hizmetler"],
        text = L["Eğitmen, tüccar ve hizmet NPC'lerini ada veya unvana göre arar, satıra tıklayınca oku başlatır. Syndicator yüklüyse eşyalarınızın çanta, banka, alt, posta ve lonca bankası adetlerini de listeler."],
        actions = { { L["NPC aramasını aç"], function() openModuleWindow("npc") end } },
    },
    settings = {
        title = L["Ayarlar & Modüller"],
        text = L["Her modülü bağımsız olarak açıp kapatabilirsiniz. Kapalı modüller hiç çalışmaz ve kaynak harcamaz."],
        actions = { { L["Ayarları aç"], function() QS.Settings:Open() end } },
    },
}

local function buildLauncher(def)
    return function(parent)
        local page = CreateFrame("Frame", nil, parent)
        page:SetAllPoints()
        local title = UI:CreateFontString(page, def.title, "title", "GameFontNormalHuge")
        title:SetPoint("TOPLEFT", page, "TOPLEFT", 18, -16)
        local text = UI:CreateFontString(page, def.text, "body", "GameFontHighlight")
        text:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -12)
        text:SetWidth(620)
        text:SetJustifyV("TOP")
        text:SetWordWrap(true)
        local previous = text
        for _, action in ipairs(def.actions) do
            local button = UI.CreateRedButton(page, action[1], 220, action[2])
            button:SetPoint("TOPLEFT", previous, "BOTTOMLEFT", 0, -16)
            previous = button
        end
        return page
    end
end

for key, def in pairs(LAUNCHERS) do
    pageDefs[key] = { build = buildLauncher(def) }
end

-- Bir sekme için özel sayfa kaydeder (varsayılan başlatıcı sayfanın yerine geçer).
function Hub:RegisterPage(key, def)
    if type(def) ~= "table" or type(def.build) ~= "function" then return false end
    pageDefs[key] = def
    if pageFrames[key] then
        pageFrames[key]:Hide()
        pageFrames[key] = nil
    end
    return true
end

---------------------------------------------------------------------------
-- Başlık ve alt bilgi güncelleme
---------------------------------------------------------------------------
local function zoneName()
    local map = Geo.PlayerMap()
    local name = map and Geo.MapName(Geo.ZoneMap(map))
    if name then return name end
    local text = GetRealZoneText and GetRealZoneText() or ""
    if type(text) ~= "string" or (issecretvalue and issecretvalue(text)) then return "" end
    return text
end

function Hub:UpdateTitle()
    if not frame then return end
    local level = UnitLevel("player") or 0
    titleText:SetText(format("%s   %s", zoneName(), format(L["Seviye %d"], level)))
end

function Hub:UpdateFooter()
    if not frame then return end
    local questID = C_SuperTrack and C_SuperTrack.GetSuperTrackedQuestID and C_SuperTrack.GetSuperTrackedQuestID()
    if type(questID) == "number" and questID > 0 then
        local title = C_QuestLog.GetTitleForQuestID and C_QuestLog.GetTitleForQuestID(questID)
        if type(title) ~= "string" or (issecretvalue and issecretvalue(title)) then title = L["Görev"] .. " " .. questID end
        footer.name:SetText(title)

        -- Rehber durumu: odaklanılan görev Chronicle'ın güncel adımındaysa
        local chronicle = QS.Chronicle
        local stepData = chronicle and chronicle.enabled and chronicle:GetCurrentStep()
        local inGuide = false
        if stepData then
            for _, goal in ipairs(stepData.goals) do
                if goal.questID == questID then inGuide = true break end
            end
        end
        if inGuide then
            footer.sub:SetText(format(L["Rehber adımı %d · odaklanılan göreviniz"], chronicle:GetCursor()))
        else
            footer.sub:SetText(L["Rehber yok · odaklanılan göreviniz"])
        end
        footer.icon:SetDesaturated(false)
        footer.mapButton:Enable()
        footer.goButton:Enable()
        footer.questID = questID
    else
        footer.name:SetText(L["Odaklanılmış görev yok"])
        footer.sub:SetText(L["Takipçiden bir görevi odaklayın"])
        footer.icon:SetDesaturated(true)
        footer.mapButton:Disable()
        footer.goButton:Disable()
        footer.questID = nil
    end
end

---------------------------------------------------------------------------
-- Sekmeler
---------------------------------------------------------------------------
local function setTabState(button, active)
    if button.qsTool then
        UI.SetBackdrop(button, {
            backdrop = RAIL_BACKDROP, bg = { 0.05, 0.05, 0.07, 0.95 },
            border = active and GOLD or { 0.35, 0.35, 0.38, 1 },
        })
        button.Icon:SetAlpha(active and 1 or 0.75)
        return
    end
    UI.SetBackdrop(button, {
        backdrop = RAIL_BACKDROP, bg = active and { 0.16, 0.12, 0.04, 0.95 } or { 0.07, 0.07, 0.09, 0.95 },
        border = active and GOLD or { 0.3, 0.3, 0.33, 1 }, -- aktif sekme altın kenarlık ve altın metin
    })
    if active then button.Label:SetTextColor(1, 0.82, 0) else button.Label:SetTextColor(0.75, 0.75, 0.78) end
end

function Hub:SelectTab(key)
    local def = pageDefs[key]
    local tabDef
    for _, candidate in ipairs(TABS) do
        if candidate.key == key then tabDef = candidate end
    end
    if not (frame and def and tabDef) then return end

    for tabKey, page in pairs(pageFrames) do
        if tabKey ~= key then page:Hide() end
    end
    local page = pageFrames[key]
    if not page then
        page = def.build(content)
        pageFrames[key] = page
    end
    page:Show()
    if def.onShow then def.onShow(page) end

    activeTab = key
    for _, button in ipairs(railButtons) do setTabState(button, button.qsKey == key) end
    searchBox.Placeholder:SetText(def.placeholder or tabDef.placeholder or "")
    searchBox:SetText("")
    searchBox:SetShown(not def.hideSearch)
    -- Alt bilgi şeridi: sayfa tüm yüksekliği isterse (ör. Bölge) gizlenir
    strip:SetShown(not def.hideFooter)
    applyMode(def.parchment and true or false)
    infoButton.qsTitle = def.infoTitle or tabDef.name
    infoButton.qsLines = def.info or { tabDef.hint }
    if cfg() then cfg().lastTab = key end
end

local function onSearchEnter(text)
    local def = pageDefs[activeTab]
    if def and def.onSearch then
        def.onSearch(text)
    elseif activeTab == "npcs" and QS.NpcFinder then
        QS.NpcFinder:Toggle(text)
    elseif activeTab == "chains" and QS.Atlas and QS.Atlas.Search then
        QS.Atlas:Search(text)
    end
end

local savePosition

-- Sağ dış kenarda dikey ikon rayı: tüm sekmeler + pencere konumunu sıfırlama
local function buildRail()
    local list = {}
    for _, tab in ipairs(TABS) do list[#list + 1] = tab end
    list[#list + 1] = { key = false, icon = "Interface\\Icons\\INV_Misc_Gear_01", name = L["Konumu sıfırla"], hint = L["Pencereyi ekranın ortasına alır."] }
    local previous
    for _, tab in ipairs(list) do
        local button = CreateFrame("Button", nil, frame)
        button:SetSize(RAIL_BUTTON, RAIL_BUTTON)
        if previous then
            button:SetPoint("TOPLEFT", previous, "BOTTOMLEFT", 0, -RAIL_GAP)
        else
            button:SetPoint("TOPLEFT", frame, "TOPRIGHT", -6, -(HEADER_HEIGHT + 22))
        end
        button.qsKey, button.qsName, button.qsHint, button.qsTool = tab.key, tab.name, tab.hint, true
        button.Icon = button:CreateTexture(nil, "ARTWORK")
        button.Icon:SetPoint("TOPLEFT", button, "TOPLEFT", 3, -3)
        button.Icon:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", -3, 3)
        button.Icon:SetTexture(tab.icon)
        button.Icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        button:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
        button:SetScript("OnClick", function(self)
            if self.qsKey then
                Hub:SelectTab(self.qsKey)
            else
                frame:ClearAllPoints()
                frame:SetPoint("CENTER", UIParent, "CENTER", -20, 0)
                savePosition(frame)
            end
        end)
        button:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetText(self.qsName, 1, 0.82, 0)
            GameTooltip:AddLine(self.qsHint, 1, 1, 1)
            GameTooltip:Show()
        end)
        button:SetScript("OnLeave", function() GameTooltip:Hide() end)
        setTabState(button, false)
        railButtons[#railButtons + 1] = button
        previous = button
    end
end

---------------------------------------------------------------------------
-- Pencere
---------------------------------------------------------------------------
savePosition = function(self)
    local point, _, relPoint, x, y = self:GetPoint()
    if cfg() and point then cfg().pos = { point = point, relPoint = relPoint, x = x, y = y } end
end

-- Zemin kipi: paper = yırtık parşömen penceresi (içerik kenarlardan içeride), değilse koyu çerçeve
applyMode = function(paper)
    darkLayer:SetShown(not paper)
    paperLayer:SetShown(paper)
    -- Parşömende başlık şeridi yok: yazı doğrudan kâğıda, koyu mürekkeple yazılır
    headerBand:SetShown(not paper)
    headerLine:SetShown(not paper)
    if paper then titleText:SetTextColor(0.227, 0.141, 0.063) else titleText:SetTextColor(1, 0.82, 0) end
    local inset, drop = paper and 26 or 11, paper and 18 or 11
    header:ClearAllPoints()
    header:SetPoint("TOPLEFT", frame, "TOPLEFT", inset, -drop)
    header:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -(inset + 1), -drop)
    medalFrame:ClearAllPoints()
    medalFrame:SetPoint("TOPLEFT", frame, "TOPLEFT", paper and -10 or 2, paper and 6 or -1)
    strip:ClearAllPoints()
    strip:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", paper and 34 or 14, paper and 26 or 12)
    strip:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", paper and -34 or -14, paper and 26 or 12)
    content:ClearAllPoints()
    local left, top = paper and 34 or 18, paper and CONTENT_TOP + 8 or CONTENT_TOP
    content:SetPoint("TOPLEFT", frame, "TOPLEFT", left, -top)
    if strip:IsShown() then
        content:SetPoint("BOTTOMRIGHT", strip, "TOPRIGHT", -4, 8)
    else
        content:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", paper and -34 or -18, paper and 30 or 16)
    end
end

local function build()
    local c = cfg()
    frame = CreateFrame("Frame", "QuestScopeMainHub", UIParent)
    frame:SetSize(WIDTH, HEIGHT)
    frame:SetFrameStrata("HIGH")
    frame:SetToplevel(true)
    frame:SetMovable(true)
    frame:SetClampedToScreen(true)
    frame:EnableMouse(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", function(self) self:StartMoving() end)
    frame:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        savePosition(self)
    end)
    -- İki zemin: koyu Blizzard çerçevesi (varsayılan) ve yırtık kenarlı parşömen (Bölge sayfası)
    darkLayer = CreateFrame("Frame", nil, frame)
    darkLayer:SetAllPoints()
    UI.SetBackdrop(darkLayer, { backdrop = FRAME_BACKDROP, bg = { 1, 1, 1, 1 }, border = { 1, 1, 1, 1 } })
    paperLayer = frame:CreateTexture(nil, "BACKGROUND")
    paperLayer:SetAllPoints()
    paperLayer:SetTexture("Interface\\AddOns\\" .. addonName .. "\\Media\\parchment")
    paperLayer:Hide()

    local pos = c.pos
    if type(pos) == "table" and pos.point then
        frame:SetPoint(pos.point, UIParent, pos.relPoint or pos.point, pos.x or 0, pos.y or 0)
    else
        frame:SetPoint("CENTER", UIParent, "CENTER", -20, 0)
    end
    tinsert(UISpecialFrames, "QuestScopeMainHub")

    -- Üst başlık: tek ince şerit; solda portre madalyonu, ortada "Bölge  Seviye N", sağda (i) ve X
    header = CreateFrame("Frame", nil, frame)
    header:SetHeight(HEADER_HEIGHT - 8)
    local band = header:CreateTexture(nil, "BACKGROUND")
    headerBand = band
    band:SetAllPoints()
    band:SetColorTexture(0.13, 0.08, 0.04, 0.95)
    local bandLine = header:CreateTexture(nil, "BORDER")
    headerLine = bandLine
    bandLine:SetPoint("BOTTOMLEFT", header, "BOTTOMLEFT", 0, 0)
    bandLine:SetPoint("BOTTOMRIGHT", header, "BOTTOMRIGHT", 0, 0)
    bandLine:SetHeight(1)
    bandLine:SetColorTexture(0.78, 0.6, 0.2, 0.9)

    -- Portre madalyonu: yuvarlak kırpılmış simge + altın halka (mini harita düğmesindeki halkanın geometrisi)
    local medal = CreateFrame("Frame", nil, frame)
    medalFrame = medal
    medal:SetSize(66, 66)
    medal:SetFrameLevel(frame:GetFrameLevel() + 6)
    local portrait = medal:CreateTexture(nil, "ARTWORK")
    portrait:SetSize(34, 34)
    portrait:SetPoint("CENTER", medal, "TOPLEFT", 66 * 0.292, -66 * 0.274)
    if SetPortraitToTexture then
        pcall(SetPortraitToTexture, portrait, "Interface\Icons\INV_Misc_Book_09")
    else
        portrait:SetTexture("Interface\Icons\INV_Misc_Book_09")
    end
    local ring = medal:CreateTexture(nil, "OVERLAY")
    ring:SetAllPoints()
    ring:SetTexture("Interface\Minimap\MiniMap-TrackingBorder")

    titleText = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    titleText:SetPoint("CENTER", header, "CENTER", 0, 0)
    titleText:SetTextColor(1, 0.82, 0)

    -- OzgurX imza rozeti (başlık şeridinin solunda, madalyonun sağında)
    if QS.Brand then
        local badge = QS.Brand.Badge(frame)
        badge:SetPoint("LEFT", header, "LEFT", 72, 0)
        badge:SetFrameLevel(frame:GetFrameLevel() + 7)
    end

    local ok, close = pcall(CreateFrame, "Button", nil, frame, "UIPanelCloseButton")
    if not (ok and close) then close = CreateFrame("Button", nil, frame, "QuestScopeCloseButtonTemplate") end
    close:SetSize(26, 26)
    close:SetPoint("RIGHT", header, "RIGHT", 2, 0)
    close:SetScript("OnClick", function() frame:Hide() end)
    closeButton = close

    -- Bilgi (i) ikonu: açık sekmenin ne yaptığını anlatan ipucu (X'in solunda)
    infoButton = CreateFrame("Button", nil, frame)
    infoButton:SetSize(20, 20)
    infoButton:SetPoint("RIGHT", close, "LEFT", -4, 0)
    infoButton:SetNormalTexture("Interface\Common\help-i")
    infoButton:SetHighlightTexture("Interface\Common\help-i", "ADD")
    infoButton:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
        GameTooltip:SetText(self.qsTitle or "", 1, 0.82, 0)
        for _, line in ipairs(self.qsLines or {}) do GameTooltip:AddLine(line, 1, 1, 1, true) end
        GameTooltip:Show()
    end)
    infoButton:SetScript("OnLeave", function() GameTooltip:Hide() end)

    searchBox = UI.CreateSearchBox(frame, L["Ara"], nil)
    searchBox:SetSize(190, 22)
    searchBox:SetPoint("RIGHT", infoButton, "LEFT", -10, 0)
    searchBox.onEnter = onSearchEnter
    searchBox.onChanged = function(value)
        local def = pageDefs[activeTab]
        if def and def.onSearchChanged then def.onSearchChanged(value) end
    end

    -- Alt bilgi şeridi (Bölge gibi tam yükseklik isteyen sayfalarda gizlenir)
    strip = CreateFrame("Frame", nil, frame)
    strip:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 14, 12)
    strip:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -14, 12)
    strip:SetHeight(FOOTER_HEIGHT)
    local band = strip:CreateTexture(nil, "BACKGROUND")
    band:SetAllPoints()
    band:SetColorTexture(0, 0, 0, 0.5)
    local line = strip:CreateTexture(nil, "BORDER")
    line:SetPoint("TOPLEFT", strip, "TOPLEFT", 0, 0)
    line:SetPoint("TOPRIGHT", strip, "TOPRIGHT", 0, 0)
    line:SetHeight(1)
    line:SetColorTexture(1, 0.82, 0, 0.6)

    footer.icon = strip:CreateTexture(nil, "ARTWORK")
    footer.icon:SetSize(26, 26)
    footer.icon:SetPoint("LEFT", strip, "LEFT", 10, 0)
    footer.icon:SetTexture("Interface\\GossipFrame\\AvailableQuestIcon")
    footer.name = strip:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    footer.name:SetPoint("TOPLEFT", footer.icon, "TOPRIGHT", 8, 1)
    footer.name:SetJustifyH("LEFT")
    footer.name:SetWidth(420)
    footer.name:SetWordWrap(false)
    footer.sub = strip:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    footer.sub:SetPoint("TOPLEFT", footer.name, "BOTTOMLEFT", 0, -2)
    footer.sub:SetJustifyH("LEFT")
    footer.sub:SetTextColor(0.62, 0.62, 0.62)

    footer.goButton = UI.CreateRedButton(strip, L["Oraya Git"], 120, function()
        if footer.questID then goToQuest(footer.questID) end
    end)
    footer.goButton:SetPoint("RIGHT", strip, "RIGHT", -10, 0)
    footer.mapButton = UI.CreateRedButton(strip, L["Haritada Gör"], 140, function()
        if footer.questID then showQuestOnMap(footer.questID) end
    end)
    footer.mapButton:SetPoint("RIGHT", footer.goButton, "LEFT", -8, 0)

    -- Sayfa alanı
    content = CreateFrame("Frame", nil, frame)
    content:SetPoint("TOPLEFT", frame, "TOPLEFT", 18, -CONTENT_TOP)
    content:SetPoint("BOTTOMRIGHT", strip, "TOPRIGHT", -4, 8)

    buildRail()
    applyMode(false)

    frame:SetScript("OnShow", function()
        Hub:UpdateTitle()
        Hub:UpdateFooter()
    end)
    frame:Hide()
    UI.RegisterWindow(frame)
end

function Hub:Open(key)
    if not QS.db then
        QS:Print(L["Veritabanı henüz hazır değil."])
        return
    end
    if not frame then build() end
    frame:Show()
    frame:Raise()
    self:SelectTab(key or (cfg() and cfg().lastTab) or "guide")
end

function Hub:Close()
    if frame then frame:Hide() end
end

function Hub:Toggle()
    if frame and frame:IsShown() then
        frame:Hide()
    else
        self:Open()
    end
end

function Hub:GetActiveTab()
    return activeTab
end

function Hub:IsOpen()
    return frame ~= nil and frame:IsShown()
end

---------------------------------------------------------------------------
-- Mini harita düğmesi
---------------------------------------------------------------------------
local function positionMinimapButton()
    local angle = rad(cfg().minimapAngle or 220)
    local radius = Minimap:GetWidth() / 2 + 5
    minimapButton:ClearAllPoints()
    minimapButton:SetPoint("CENTER", Minimap, "CENTER", cos(angle) * radius, sin(angle) * radius)
end

local function dragMinimapButton()
    local centerX, centerY = Minimap:GetCenter()
    local cursorX, cursorY = GetCursorPosition()
    local scale = Minimap:GetEffectiveScale()
    cursorX, cursorY = cursorX / scale, cursorY / scale
    cfg().minimapAngle = deg(atan2(cursorY - centerY, cursorX - centerX)) % 360
    positionMinimapButton()
end

local function buildMinimapButton()
    if minimapButton or not _G.Minimap then return end
    minimapButton = CreateFrame("Button", "QuestScopeMinimapButton", Minimap)
    minimapButton:SetSize(31, 31)
    minimapButton:SetFrameStrata("MEDIUM")
    minimapButton:SetFrameLevel(8)
    minimapButton:RegisterForClicks("LeftButtonUp")
    minimapButton:RegisterForDrag("LeftButton")

    local background = minimapButton:CreateTexture(nil, "BACKGROUND")
    background:SetSize(20, 20)
    background:SetPoint("TOPLEFT", minimapButton, "TOPLEFT", 6, -5)
    background:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
    local icon = minimapButton:CreateTexture(nil, "ARTWORK")
    icon:SetSize(17, 17)
    icon:SetPoint("TOPLEFT", minimapButton, "TOPLEFT", 7, -6)
    icon:SetTexture("Interface\\Icons\\INV_Misc_Book_09")
    icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    local border = minimapButton:CreateTexture(nil, "OVERLAY")
    border:SetSize(53, 53)
    border:SetPoint("TOPLEFT", minimapButton, "TOPLEFT", 0, 0)
    border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
    minimapButton:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

    minimapButton:SetScript("OnClick", function() Hub:Toggle() end)
    minimapButton:SetScript("OnDragStart", function(self) self:SetScript("OnUpdate", dragMinimapButton) end)
    minimapButton:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)
    minimapButton:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:SetText("QuestScope", 1, 0.82, 0)
        GameTooltip:AddLine(L["Tık: ana pencereyi aç/kapat"], 1, 1, 1)
        GameTooltip:AddLine(L["Sürükle: düğmeyi taşı"], 1, 1, 1)
        GameTooltip:Show()
    end)
    minimapButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
    positionMinimapButton()
end

local function updateMinimapButton()
    if not (QS.db and cfg()) then return end
    buildMinimapButton()
    if minimapButton then
        minimapButton:SetShown(cfg().showMinimapButton ~= false)
        positionMinimapButton()
    end
end

---------------------------------------------------------------------------
-- Olaylar
---------------------------------------------------------------------------
local footerPending = false

function Hub:OnLocationChanged()
    if frame and frame:IsShown() then self:UpdateTitle() end
end

function Hub:OnFocusChanged()
    if footerPending or not (frame and frame:IsShown()) then return end
    footerPending = true
    C_Timer.After(0.3, function()
        footerPending = false
        Hub:UpdateFooter()
    end)
end

function Hub:OnReady()
    updateMinimapButton()
end

function Hub:OnSettingChanged(_, group)
    if group == "hub" then updateMinimapButton() end
end

Events:Subscribe("QS_READY", Hub, "OnReady")
Events:Subscribe("QS_SETTING_CHANGED", Hub, "OnSettingChanged")
Events:Subscribe("ZONE_CHANGED_NEW_AREA", Hub, "OnLocationChanged")
Events:Subscribe("PLAYER_ENTERING_WORLD", Hub, "OnLocationChanged")
Events:Subscribe("PLAYER_LEVEL_UP", Hub, "OnLocationChanged")
Events:Subscribe("SUPER_TRACKING_CHANGED", Hub, "OnFocusChanged")
Events:Subscribe("QUEST_LOG_UPDATE", Hub, "OnFocusChanged")
Events:Subscribe("QS_CHRONICLE_UPDATED", Hub, "OnFocusChanged")

QS.SlashCommands.hub = function(rest)
    local key = (rest or ""):match("^(%S+)")
    Hub:Open(key and key ~= "" and key or nil)
end
