local addonName, QS = ...

local type, pairs, ipairs, pcall, tostring = type, pairs, ipairs, pcall, tostring
local floor, max = math.floor, math.max
local lower, format = string.lower, string.format
local tinsert = table.insert
local L, UI = QS.L, QS.UI

--[[
    /qs ayar penceresi (modüler, soldaki dikey sekme listesiyle).

    Sekmeler:
      Özellikler (Features)  - her modül için AÇ/KAPAT anahtarlı öğretici (tutorial) kartı (CreateToggleCard)
      Görünüm & Stil          - Blizzard-like / Minimalist, takipçi ölçek ve şeffaflık, RPG Modu, rehberi tekrar oynat
      Takipçi & Savaş         - savaşta gizle/küçült, takipçi filtreleri ve davranışları
      Harita & Rota           - harita katmanları, yönlendirme oku, Chronicle rotası, zindan uyarı mesafesi
      Profil & Yardım         - dil, oyun kolu, ayarları sıfırla, komut listesi

    Değerler QuestScopeDB içinde saklanır: uiStyle (tema) ve settings.* (combatMode, rpgMode, tracker, mapCanvas,
    waypoint, chronicle, dungeonCheck, controller...). Her değişiklik "QS_SETTING_CHANGED" (anahtar) mesajıyla duyurulur.

    RPG Modu: sayısal ipuçlarını (seviye, koordinat, mesafe) gizleyen anlatımsal görünüm bayrağıdır;
    modüller QS.Settings:Get("rpgMode") değerini okur.
]]

local Settings = {}
QS.Settings = Settings

local FRAME_NAME = "QuestScopeSettingsFrame"
local TAB_WIDTH = 160
local ROW = 30

local VALID = {
    style = { blizzard = true, minimalist = true }, -- QuestScopeDB.uiStyle
    combatMode = { none = true, hide = true, collapse = true },
}

---------------------------------------------------------------------------
-- Modül öğretici metinleri (nasıl kullanılır)
---------------------------------------------------------------------------
local MODULE_INFO = {
    Tracker = {
        title = L["Objective Tracker"],
        text = L["Görevlerinizi bölgeye göre gruplar, hedefleri çubuklarla gösterir. Satıra tıklayınca haritada açılır, Shift+tık takibi bırakır, sağ tık menü açar. Başlıktaki ikonlar: kilit, filtre, ayarlar."],
    },
    MapCanvas = {
        title = L["Harita Katmanları"],
        text = L["Dünya haritasına ve mini haritaya görev verenleri (!), teslim noktalarını (?) ve hedef bölgelerini çizer. Haritadaki bir görev ikonuna sol tıklayınca ödülleri ve ilerlemesi olan bir bilgi kartı açılır."],
    },
    WaypointArrow = {
        title = L["Yönlendirme Oku"],
        text = L["Ekranda hedefe giden yönü, mesafeyi ve tahmini varış süresini gösterir. Bir kartta veya listede 'Okla Yönlendir' demeniz yeter; sürükleyerek taşıyın, sağ tıkla kapatın."],
    },
    Chronicle = {
        title = L["Chronicle Planlayıcı"],
        text = L["Bulunduğunuz bölgenin görevlerini seviye aralıklarına bölüp sıralı rota adımlarına çevirir. Bir adıma tıklayınca ok başlar; atlanan görevlerin nedeni pencerenin altında listelenir."],
    },
    Atlas = {
        title = L["The Atlas"],
        text = L["Görev zincirlerini düğüm kartları ve bağlantı çizgileriyle gösterir. Boş zeminden sürükleyerek gezin, Ctrl+tekerlekle yakınlaştırın. RPG Modu gelecek adımları ve spoiler'ları gizler."],
    },
    NpcFinder = {
        title = L["NPC Arama"],
        text = L["Eğitmen, tüccar ve hizmet NPC'lerini ada veya unvana göre arar, satıra tıklayınca oku başlatır. Syndicator yüklüyse eşyalarınızın çanta, banka, alt, posta ve lonca bankası adetlerini de listeler."],
    },
    DungeonCheck = {
        title = L["Zindan Kontrolü"],
        text = L["Bir zindan girişine yaklaşınca, almadığınız zindan görevlerini ekranın üstünde bir uyarıyla bildirir. Uyarıdan Atlas'ı veya haritayı açabilirsiniz."],
    },
}

---------------------------------------------------------------------------
-- Ayar erişimi
---------------------------------------------------------------------------
function Settings:Get(key)
    return QS.db and QS.db.settings and QS.db.settings[key]
end

function Settings:Set(key, value)
    if not QS.db then return false end
    local allowed = VALID[key]
    if allowed and not allowed[value] then return false end

    if key == "style" then
        UI:SetStyle(value)
    else
        QS.db.settings[key] = value
    end
    if key == "combatMode" then
        UI:RefreshCombatState()
    end
    QS.Events:Send("QS_SETTING_CHANGED", key, value)
    return true
end

-- Bir alt ayar tablosunda (tracker, mapCanvas, waypoint, chronicle, dungeonCheck, controller) değer yazar.
local function setIn(group, key, value)
    local tableRef = QS.db and QS.db.settings and QS.db.settings[group]
    if not tableRef then return end
    tableRef[key] = value
    QS.Events:Send("QS_SETTING_CHANGED", group, key)
end

local function getIn(group, key)
    local tableRef = QS.db and QS.db.settings and QS.db.settings[group]
    return tableRef and tableRef[key]
end

---------------------------------------------------------------------------
-- Sayfa kurucusu: kaydırılabilir sayfa + sıralı satırlar
---------------------------------------------------------------------------
local frame, tabs, pages
local refreshers = {}

local function newPage(parent)
    local scroll = UI.CreateScrollArea(parent)
    local page = { scroll = scroll, content = scroll:GetContent(), y = 4, refresh = {} }

    function page:space(amount)
        self.y = self.y + (amount or 8)
    end

    function page:heading(text)
        local fontString = UI:CreateFontString(self.content, text, "title", "GameFontNormal")
        fontString:SetPoint("TOPLEFT", self.content, "TOPLEFT", 2, -self.y)
        self.y = self.y + 24
        return fontString
    end

    function page:text(text)
        local fontString = UI:CreateFontString(self.content, text, "muted", "GameFontHighlightSmall")
        fontString:SetPoint("TOPLEFT", self.content, "TOPLEFT", 2, -self.y)
        fontString:SetPoint("TOPRIGHT", self.content, "TOPRIGHT", -20, -self.y)
        fontString:SetJustifyV("TOP")
        fontString:SetWordWrap(true)
        self.y = self.y + fontString:GetStringHeight() + 8
        return fontString
    end

    -- Etiket + AÇIK/KAPALI anahtarı
    function page:toggle(label, getter, setter)
        local fontString = UI:CreateFontString(self.content, label, "body", "GameFontHighlightSmall")
        fontString:SetPoint("TOPLEFT", self.content, "TOPLEFT", 4, -(self.y + 6))
        fontString:SetPoint("TOPRIGHT", self.content, "TOPRIGHT", -100, -(self.y + 6))
        local toggle = UI:CreateToggle(self.content, function(_, checked) setter(checked) end)
        toggle:SetPoint("TOPRIGHT", self.content, "TOPRIGHT", -22, -self.y)
        local function refresh() toggle:SetChecked(getter() and true or false) end
        refresh()
        self.refresh[#self.refresh + 1] = refresh
        self.y = self.y + ROW
        return toggle
    end

    function page:choice(options, getter, onSelect)
        local group = UI:CreateChoiceGroup(self.content, options, getter, onSelect, 260)
        group.frame:SetPoint("TOPLEFT", self.content, "TOPLEFT", 4, -self.y)
        self.refresh[#self.refresh + 1] = group.Refresh
        self.y = self.y + #options * 26 + 6
        return group
    end

    function page:slider(label, minValue, maxValue, step, getter, setter, display)
        local slider = UI.CreateSlider(self.content, label, minValue, maxValue, step, getter(), setter, display)
        slider:SetPoint("TOPLEFT", self.content, "TOPLEFT", 4, -self.y)
        slider:SetPoint("TOPRIGHT", self.content, "TOPRIGHT", -24, -self.y)
        self.refresh[#self.refresh + 1] = function() slider:SetValue(getter()) end
        self.y = self.y + 48
        return slider
    end

    function page:button(label, width, onClick)
        local button = CreateFrame("Button", nil, self.content, "QuestScopeChoiceTemplate")
        button:SetSize(width, 24)
        button:SetLabel(label)
        button:SetPoint("TOPLEFT", self.content, "TOPLEFT", 4, -self.y)
        button.OnSelect = onClick
        self.y = self.y + 32
        return button
    end

    function page:finish()
        self.scroll:SetContentHeight(self.y + 8)
    end

    return page
end

---------------------------------------------------------------------------
-- Sekmeler
---------------------------------------------------------------------------
local cards = {}

local function buildFeatures(page)
    page:text(L["Her modülü bağımsız olarak açıp kapatabilirsiniz. Kapalı modüller hiç çalışmaz ve kaynak harcamaz."])
    for _, name in ipairs(QS.MODULE_ORDER) do
        local info = MODULE_INFO[name]
        local card = UI.CreateToggleCard(page.content, info.title, info.text, QS:IsModuleEnabled(name), function(checked)
            QS:SetModuleEnabled(name, checked)
        end)
        card:SetHeight(104)
        card:SetPoint("TOPLEFT", page.content, "TOPLEFT", 0, -page.y)
        card:SetPoint("TOPRIGHT", page.content, "TOPRIGHT", -20, -page.y)
        card.Description:SetMaxLines(4)
        card.qsModule = name

        -- Kendi penceresi olan modüller için "Aç" düğmesi (/qs <modül> komutunu çalıştırır)
        local command = QS.SlashCommands[lower(name)]
        if command then
            local open = CreateFrame("Button", nil, card, "QuestScopeChoiceTemplate")
            open:SetSize(70, 20)
            open:SetLabel(L["Aç"])
            open:SetPoint("BOTTOMRIGHT", card, "BOTTOMRIGHT", -10, 8)
            open.OnSelect = function() command("") end
        end
        cards[#cards + 1] = card
        page.y = page.y + 110
    end
    page:finish()
end

local function trackerFrame()
    local tracker = QS:GetModule("Tracker")
    return tracker and tracker.GetFrame and tracker:GetFrame()
end

local function buildAppearance(page)
    page:heading(L["Görsel stil"])
    local options = {}
    for _, key in ipairs(UI.STYLE_ORDER) do
        options[#options + 1] = { key = key, label = L[UI.STYLES[key].label] }
    end
    page:choice(options, function() return UI:GetStyleName() end, function(key) Settings:Set("style", key) end)
    page:text(L["Blizzard-like: oyunun özgün çerçeve ve takipçi estetiği. Minimalist: az çerçeve sanatı, parlak arka planlarda okunaklı konturlu ve gölgeli metin."])

    -- Önizleme
    local preview = CreateFrame("Frame", nil, page.content, "QuestScopeCardTemplate")
    preview:SetPoint("TOPLEFT", page.content, "TOPLEFT", 4, -page.y)
    preview:SetPoint("TOPRIGHT", page.content, "TOPRIGHT", -24, -page.y)
    preview:SetHeight(86)
    local previewTitle = UI:CreateFontString(preview, L["Önizleme"] .. ": " .. L["Örnek görev: Kurtların Peşinde"], "title")
    previewTitle:SetPoint("TOPLEFT", preview, "TOPLEFT", 12, -10)
    local previewText = UI:CreateFontString(preview, L["- Vahşi kurt öldür: 5/8"], "body", "GameFontHighlightSmall")
    previewText:SetPoint("TOPLEFT", previewTitle, "BOTTOMLEFT", 0, -4)
    local previewBar = UI.CreateAnimatedProgressBar(preview, 100, 16, "RIGHT")
    previewBar:SetPoint("BOTTOMLEFT", preview, "BOTTOMLEFT", 12, 10)
    previewBar:SetPoint("BOTTOMRIGHT", preview, "BOTTOMRIGHT", -12, 10)
    page.scroll:HookScript("OnShow", function()
        previewBar:SetValues(0, 8, true)
        previewBar:SetValues(5, 8)
    end)
    page.y = page.y + 98

    page:heading(L["Takipçi görünümü"])
    page:slider(L["Ölçek (Scale)"], 0.7, 1.5, 0.05, function() return getIn("tracker", "scale") or 1 end, function(value)
        setIn("tracker", "scale", value)
    end, function(value) return format("%d%%", floor(value * 100 + 0.5)) end)
    page:slider(L["Şeffaflık (Alpha)"], 0.3, 1, 0.05, function() return getIn("tracker", "alpha") or 1 end, function(value)
        setIn("tracker", "alpha", value)
    end, function(value) return format("%d%%", floor(value * 100 + 0.5)) end)

    page:heading(L["RPG Modu"])
    page:text(L["Seviye, koordinat ve mesafe gibi sayısal ipuçlarını gizler; yönlendirmeler daha anlatımsal ve keşfe dayalı olur."])
    page:toggle(L["RPG Modu"], function() return Settings:Get("rpgMode") == true end,
        function(checked) Settings:Set("rpgMode", checked) end)
    page:space(6)

    page:heading(L["Başlangıç rehberi"])
    page:button(L["Rehberi tekrar oynat"], 200, function()
        if QS.Onboarding then QS.Onboarding:Start(true) end
    end)
    page:finish()
end

local function buildTracker(page)
    page:heading(L["Savaşta otomatik gizle/küçült"])
    page:choice({
        { key = "none", label = L["Kapalı (olduğu gibi kalsın)"] },
        { key = "hide", label = L["Savaşta gizle"] },
        { key = "collapse", label = L["Savaşta küçült (soluklaştır)"] },
    }, function() return Settings:Get("combatMode") or "none" end, function(key) Settings:Set("combatMode", key) end)
    page:text(L["Takipçi ve harita üstü öğeler gibi QuestScope çerçeveleri savaş başlayınca gizlenir veya küçülür; savaş bitince eski haline döner."])

    page:heading(L["Takipçi"])
    local function trackerToggle(label, key)
        page:toggle(label, function() return getIn("tracker", key) == true end, function(checked) setIn("tracker", key, checked) end)
    end
    trackerToggle(L["Bölgeye Göre Grupla"], "groupByZone")
    trackerToggle(L["Sadece Bu Bölgedekiler (hedefi veya teslimi dahil)"], "thisZoneOnly")
    trackerToggle(L["Tamamlananları Gizle"], "hideCompleted")
    trackerToggle(L["Yalnızca izlenen görevler"], "watchedOnly")
    trackerToggle(L["Kısayol satırını göster"], "showLegend")
    trackerToggle(L["Kilitle / kilidi aç (sürükleme ve boyutlandırma)"], "locked")
    page:toggle(L["Blizzard takipçisini gizle"], function() return getIn("tracker", "hideBlizzard") == true end, function(checked)
        local tracker = QS:GetModule("Tracker")
        if tracker then
            tracker:SetBlizzardHidden(checked)
        else
            setIn("tracker", "hideBlizzard", checked)
        end
    end)
    page:text(L["Açıkken oyunun varsayılan takipçisi gizlenir ve yerine QuestScope takipçisi kullanılır. Kapatınca Blizzard takipçisi hemen geri gelir (Tracker modülü kapalıysa zaten görünür)."])
    page:finish()
end

local function buildMap(page)
    page:heading(L["Harita Katmanları"])
    local function mapToggle(label, key)
        page:toggle(label, function() return getIn("mapCanvas", key) ~= false end, function(checked) setIn("mapCanvas", key, checked) end)
    end
    mapToggle(L["Dünya haritası katmanı"], "showWorld")
    mapToggle(L["Mini harita katmanı"], "showMinimap")
    mapToggle(L["Hedef alan kaplamaları"], "showAreas")
    mapToggle(L["Alınabilir görev pinleri"], "showStarters")

    page:heading(L["Yönlendirme Oku"])
    local function arrowToggle(label, key)
        page:toggle(label, function() return getIn("waypoint", key) ~= false end, function(checked) setIn("waypoint", key, checked) end)
    end
    arrowToggle(L["Oku göster"], "shown")
    arrowToggle(L["İzlenen görevi otomatik izle"], "follow")
    arrowToggle(L["Hedefe varınca temizle"], "autoClear")
    page:toggle(L["Oku kilitle (sürüklemeyi kapat)"], function() return getIn("waypoint", "locked") == true end,
        function(checked) setIn("waypoint", "locked", checked) end)
    page:choice({
        { key = "yd", label = L["yarda"] },
        { key = "m", label = L["metre"] },
    }, function() return getIn("waypoint", "units") or "yd" end, function(key) setIn("waypoint", "units", key) end)

    page:heading(L["Chronicle Planlayıcı"])
    page:toggle(L["Rota için Shortest Path Forever kullan (yüklüyse)"], function() return getIn("chronicle", "useSPF") ~= false end,
        function(checked) setIn("chronicle", "useSPF", checked) end)
    page:toggle(L["SPF yoksa yönlendirme okunu kullan"], function() return getIn("chronicle", "autoArrow") ~= false end,
        function(checked) setIn("chronicle", "autoArrow", checked) end)

    page:heading(L["Zindan Kontrolü"])
    page:slider(L["Giriş uyarı mesafesi"], 50, 400, 10, function() return getIn("dungeonCheck", "radius") or 150 end,
        function(value) setIn("dungeonCheck", "radius", value) end, function(value) return format("%d yd", value) end)
    page:finish()
end

local COMMANDS = {
    { "/qs", "ayar penceresini açar/kapatır" },
    { "/qs status", "modül durumlarını listeler" },
    { "/qs tracker", "görev takipçisini açar/kapatır, konumu sıfırlar, Blizzard takipçisini geri getirir" },
    { "/qs map", "harita katmanlarını açar/kapatır, görev kartı açar" },
    { "/qs arrow", "yönlendirme okunu yönetir" },
    { "/qs chronicle", "bölge planlayıcısını açar, yeniden planlar, SPF rotasını açar/kapatır" },
    { "/qs atlas", "görev zinciri tuvalini açar" },
    { "/qs npc", "NPC arama penceresini açar" },
    { "/qs dungeon", "zindan görev kontrolünü çalıştırır" },
    { "/qs controller", "oyun kolu desteğini ayarlar" },
    { "/qs guide", "başlangıç rehberini yeniden başlatır" },
    { "/qs locale en|tr", "arayüz dilini seçer" },
    { "/qs db", "veri katmanı durumu / zincir dizinini yeniden kurar" },
    { "/qs perf", "görev kuyruğu istatistikleri" },
}

local function buildProfile(page)
    page:heading(L["Dil"])
    page:choice({
        { key = "enUS", label = "English" },
        { key = "trTR", label = "Türkçe" },
    }, function() return QS.localeCode end, function(key)
        QS.db.settings.locale = key
        QS:Print(L["Dil kaydedildi: %s. Uygulamak için /reload yazın."], key)
    end)

    page:heading(L["Ana pencere"])
    page:toggle(L["Mini harita düğmesini göster"], function() return getIn("hub", "showMinimapButton") ~= false end,
        function(checked) setIn("hub", "showMinimapButton", checked) end)

    page:heading(L["Oyun kolu"])
    page:toggle(L["Oyun kolu desteği"], function() return getIn("controller", "enabled") ~= false end, function(checked)
        setIn("controller", "enabled", checked)
        if QS.Controller then QS.Controller:Refresh() end
    end)
    page:toggle(L["Pencere açıkken GamePad imleci"], function() return getIn("controller", "cursor") ~= false end, function(checked)
        setIn("controller", "cursor", checked)
        if QS.Controller then QS.Controller:Refresh() end
    end)

    page:heading(L["Profil"])
    page:button(L["Tüm ayarları sıfırla"], 200, function()
        QS:ResetDB()
        Settings:Refresh()
        QS:Print(L["Tüm ayarlar varsayılana döndürüldü."])
    end)

    page:heading(L["Komutlar (/qs veya /questscope):"])
    for _, entry in ipairs(COMMANDS) do
        page:text("|cffffd100" .. entry[1] .. "|r  " .. L[entry[2]])
    end
    page:space(4)
    page:text("QuestScope v" .. QS.version)
    page:finish()
end

local TAB_DEFS = {
    { key = "features", label = L["Özellikler (Features)"], build = buildFeatures },
    { key = "appearance", label = L["Görünüm & Stil"], build = buildAppearance },
    { key = "tracker", label = L["Takipçi & Savaş"], build = buildTracker },
    { key = "map", label = L["Harita & Rota"], build = buildMap },
    { key = "profile", label = L["Profil & Yardım"], build = buildProfile },
}

local function showTab(key)
    for tabKey, tab in pairs(tabs) do
        tab:SetSelected(tabKey == key)
        pages[tabKey].scroll:SetShown(tabKey == key)
    end
    if QS.db then QS.db.settings.lastTab = key end
end

local function savePosition(self)
    local point, _, relPoint, x, y = self:GetPoint()
    if QS.db and point then
        QS.db.settings.windowPos = { point = point, relPoint = relPoint, x = x, y = y }
    end
end

local function build()
    frame = UI.CreateThemedWindow(FRAME_NAME, "QuestScope - " .. L["Ayarlar"], 740, 580, { minWidth = 620, minHeight = 420 })
    frame.OnMoved = savePosition

    local pos = Settings:Get("windowPos")
    if type(pos) == "table" and pos.point then
        frame:SetPoint(pos.point, UIParent, pos.relPoint or pos.point, pos.x or 0, pos.y or 0)
    else
        frame:SetPoint("CENTER")
    end
    tinsert(UISpecialFrames, FRAME_NAME)

    local body = frame:GetBody()

    -- Sol: dikey sekme listesi
    tabs, pages = {}, {}
    local previous
    for _, def in ipairs(TAB_DEFS) do
        local tab = CreateFrame("Button", nil, body, "QuestScopeChoiceTemplate")
        tab:SetSize(TAB_WIDTH, 28)
        tab:SetLabel(def.label)
        tab.qsKey = def.key
        tab.OnSelect = function(_, key) showTab(key) end
        if previous then
            tab:SetPoint("TOPLEFT", previous, "BOTTOMLEFT", 0, -4)
        else
            tab:SetPoint("TOPLEFT", body, "TOPLEFT", 0, 0)
        end
        previous = tab
        tabs[def.key] = tab
    end

    local footer = UI:CreateFontString(body, "QuestScope v" .. QS.version .. "  -  /qs help", "muted", "GameFontDisableSmall")
    footer:SetPoint("BOTTOMLEFT", body, "BOTTOMLEFT", 2, 14)
    footer:SetWidth(TAB_WIDTH)
    local signature = UI:CreateFontString(body, (QS.Brand and QS.Brand:Badge() or "") .. " " .. L["OzgurX tarafından geliştirildi"], "muted", "GameFontDisableSmall")
    signature:SetPoint("BOTTOMLEFT", body, "BOTTOMLEFT", 2, 2)
    signature:SetWidth(TAB_WIDTH)

    -- Sağ: sayfalar
    for _, def in ipairs(TAB_DEFS) do
        local page = newPage(body)
        page.scroll:SetPoint("TOPLEFT", body, "TOPLEFT", TAB_WIDTH + 12, 0)
        page.scroll:SetPoint("BOTTOMRIGHT", body, "BOTTOMRIGHT", 0, 0)
        def.build(page)
        pages[def.key] = page
        refreshers[#refreshers + 1] = page
    end

    frame:SetScript("OnShow", function() Settings:Refresh() end)
    showTab(pages[Settings:Get("lastTab")] and Settings:Get("lastTab") or "features")
    frame:Hide()
end

function Settings:Refresh()
    if not frame then return end
    for _, card in ipairs(cards) do
        card.Toggle:SetChecked(QS:IsModuleEnabled(card.qsModule))
        card.Note:SetText(QS:GetModule(card.qsModule) and "" or L["Modül henüz yüklenmedi"])
    end
    for _, page in ipairs(refreshers) do
        for _, refresh in ipairs(page.refresh) do refresh() end
    end
end

function Settings:Open()
    if not QS.db then
        QS:Print(L["Veritabanı henüz hazır değil."])
        return
    end
    if not frame then build() end
    frame:Show()
    frame:Raise()
end

function Settings:Close()
    if frame then frame:Hide() end
end

function Settings:Toggle()
    if frame and frame:IsShown() then
        frame:Hide()
    else
        self:Open()
    end
end

function Settings:IsOpen()
    return frame ~= nil and frame:IsShown()
end

-- /qs enable|disable ile değişen modül durumlarını açık pencereye yansıtır.
function Settings:OnModuleToggled()
    if frame and frame:IsShown() then self:Refresh() end
end

QS.Events:Subscribe("QS_MODULE_TOGGLED", Settings, "OnModuleToggled")
