local addonName, QS = ...

local type, pairs, ipairs, select, tostring, pcall = type, pairs, ipairs, select, tostring, pcall
local format, lower = string.format, string.lower
local wipe = wipe
local geterrorhandler = geterrorhandler

---------------------------------------------------------------------------
-- Temel bilgiler
---------------------------------------------------------------------------
local getMetadata = (C_AddOns and C_AddOns.GetAddOnMetadata) or GetAddOnMetadata

QS.addonName = addonName
QS.version = (getMetadata and getMetadata(addonName, "Version")) or "0.0.0"
QS.loggedIn = false
QS.db = nil

---------------------------------------------------------------------------
-- Yerelleştirme
---------------------------------------------------------------------------
-- Anahtarlar kaynak (Türkçe) metinlerdir. Locales/*.lua dosyaları QS:RegisterLocale ile çeviri tabloları kaydeder;
-- etkin dilde karşılığı olmayan anahtar kendi metniyle döner. SavedVariables dosya yüklenmeden önce hazır
-- olduğundan kullanıcı seçimi (settings.locale) burada okunabilir. Değişiklik için /reload gerekir.
QS.locales = {}
QS.GuideTexts = {}
QS.GuideAudio = {}
QS.clientLocale = GetLocale and GetLocale() or "enUS"

local function resolveLocaleCode()
    local saved = type(QuestScopeDB) == "table" and type(QuestScopeDB.settings) == "table" and QuestScopeDB.settings.locale
    if saved == "enUS" or saved == "trTR" then return saved end
    if QS.clientLocale == "trTR" then return "trTR" end
    return "enUS"
end
QS.localeCode = resolveLocaleCode()

local activeLocale
QS.L = setmetatable({}, {
    __index = function(_, key)
        local value = activeLocale and activeLocale[key]
        if value ~= nil then return value end
        return key
    end,
})
local L = QS.L

function QS:RegisterLocale(code, strings)
    self.locales[code] = strings
    if code == self.localeCode then activeLocale = strings end
end

-- Başlangıç rehberi için sesli anlatım kancası: source = SoundKit kimliği (sayı) veya ses dosyası yolu (metin).
function QS:RegisterGuideAudio(locale, step, source)
    self.GuideAudio[locale] = self.GuideAudio[locale] or {}
    self.GuideAudio[locale][step] = source
end

---------------------------------------------------------------------------
-- Varsayılan ayarlar
---------------------------------------------------------------------------
QS.DB_VERSION = 1

-- Modüllerin sırası (etkinleştirme ve listeleme sırası)
QS.MODULE_ORDER = {
    "Tracker",
    "Chronicle",
    "Atlas",
    "MapCanvas",
    "WaypointArrow",
    "NpcFinder",
    "DungeonCheck",
}
local MODULE_ORDER = QS.MODULE_ORDER

QS.DEFAULTS = {
    dbVersion = QS.DB_VERSION,
    debug = false,
    uiStyle = "blizzard",       -- "blizzard" (varsayılan) | "minimalist"
    modules = {
        Tracker = true,
        Chronicle = true,
        Atlas = true,
        MapCanvas = true,
        WaypointArrow = true,
        NpcFinder = true,
        DungeonCheck = true,
    },
    settings = {
        -- (görsel stil artık QuestScopeDB.uiStyle: "blizzard" | "minimalist")
        combatMode = "none",   -- "none" | "hide" | "collapse"
        rpgMode = false,
        lastTab = "features",
        tracker = {
            shown = true,
            hideBlizzard = true,    -- Blizzard ObjectiveTrackerFrame gizli mi
            groupByZone = true,
            scale = 1,              -- takipçi ölçeği
            alpha = 1,              -- takipçi şeffaflığı
            locked = false,         -- sürükleme ve boyutlandırma kilidi
            hideCompleted = false,  -- teslime hazır görevleri gizle
            thisZoneOnly = false,   -- "In This Zone" filtresi
            watchedOnly = true,     -- yalnızca izlenen görevler
            showLegend = true,      -- oyun kolu kısayol satırı
            chainTimeline = true,   -- zincir görevlerinde zaman çizgisi
            objectiveCard = true,   -- aktif görevin hedef kartı (takipçinin yanında)
            cardModel = true,       -- kartta 3B yaratık portresi
            cardScale = 1,          -- kart boyutu çarpanı
            cardStage = 92,         -- portre alanı yüksekliği
            cardLayout = "poster",  -- "poster" | "wide" | "compact" | "minimal"
            cardTheme = "parchment", -- "parchment" | "dark" | "arcane" | "forest" | "crimson"
            cardSide = "auto",      -- "auto" | "left" | "right"
            width = 300,
            height = 420,
            collapsed = {},         -- daraltılmış bölge başlıkları
            collapsedQuests = {},   -- katlanmış tekil görevler (questID -> true)
        },
        mapCanvas = {
            showWorld = true,       -- dünya haritası katmanı
            showMinimap = true,     -- mini harita katmanı
            showAreas = true,       -- hedef alan kaplamaları
            showStarters = true,    -- alınabilir görevlerin başlatıcıları
            showChronicle = true,   -- Chronicle'ın seçili adımı dünya haritasında işaretlenir
        },
        onboarding = { done = false, step = 1 },
        hub = {
            lastTab = "guide",
            showMinimapButton = true,
            minimapAngle = 220,     -- mini harita düğmesinin çevre açısı (derece)
        },
        controller = {
            enabled = true,         -- oyun kolu desteği
            cursor = true,          -- pencere açıkken Blizzard GamePad imlecini aç
        },
        npcFinder = {
            service = "any",
            favorites = {},         -- npcID -> true (NPC sayfası favorileri)
            recent = {},            -- son bakılan npcID listesi (en yeni başta)
        },
        dungeonCheck = {
            radius = 150,           -- giriş uyarısı mesafesi (yarda)
            cooldown = 600,         -- aynı zindan için uyarı aralığı (sn)
        },
        chronicle = {
            bandSize = 3,           -- seviye aralığı genişliği
            useSPF = true,          -- Shortest Path Forever yüklüyse rotayı ona ver
            autoArrow = true,       -- SPF yoksa yönlendirme okunu kullan
        },
        atlas = {
            playerOnly = true,      -- ırk/sınıf/özel görev nedeniyle erişilemeyenleri gizle
            hubZone = 0,            -- Hub Bölge Atlası: son seçilen bölge (uiMapID)
            sections = {},          -- Hub Bölge Atlası: kapatılan sağ sütun bölümleri (anahtar -> false)
            continents = {},        -- Hub Bölge Atlası: daraltılan kıtalar (uiMapID -> true)
            rewardLog = {},         -- günlükte görülen görev ödülleri (questID -> { map, name, items })
        },
        waypoint = {
            shown = true,
            locked = false,
            units = "yd",           -- mesafe birimi: "yd" (yarda) | "m" (metre)
            follow = true,          -- süper-izlenen görevi otomatik izle
            autoClear = true,       -- elle/harita hedeflerine varınca temizle
            scale = 1,
        },
    },
}

-- Modüllerin /qs altına kendi alt komutlarını eklemesi için: QS.SlashCommands.ad = function(rest) ... end
QS.SlashCommands = {}

---------------------------------------------------------------------------
-- Yardımcılar
---------------------------------------------------------------------------
local PREFIX = "|cff33ccffQuestScope|r: "

function QS:Print(text, ...)
    local message
    if select("#", ...) > 0 then
        message = format(text, ...)
    else
        message = tostring(text)
    end
    DEFAULT_CHAT_FRAME:AddMessage(PREFIX .. message)
end

function QS:Debug(text, ...)
    if not (self.db and self.db.debug) then return end
    local message
    if select("#", ...) > 0 then
        message = format(text, ...)
    else
        message = tostring(text)
    end
    DEFAULT_CHAT_FRAME:AddMessage("|cff888888QuestScope[debug]|r: " .. message)
end

-- Eksik anahtarları varsayılanlarla doldurur, tipi uyuşmayanları düzeltir.
local function CopyDefaults(source, target)
    for key, default in pairs(source) do
        local current = target[key]
        if type(default) == "table" then
            if type(current) ~= "table" then
                current = {}
                target[key] = current
            end
            CopyDefaults(default, current)
        elseif type(current) ~= type(default) then
            target[key] = default
        end
    end
    return target
end

local function ReportError(err)
    geterrorhandler()(err)
end

---------------------------------------------------------------------------
-- Veritabanı
---------------------------------------------------------------------------
function QS:InitializeDB()
    if type(QuestScopeDB) ~= "table" then
        QuestScopeDB = {}
    end
    CopyDefaults(self.DEFAULTS, QuestScopeDB)
    QuestScopeDB.dbVersion = self.DB_VERSION
    self.db = QuestScopeDB
end

-- Kayıtlı değişkenler tablosunu (aynı referansı koruyarak) varsayılanlara döndürür.
function QS:ResetDB()
    if not self.db then return end
    for key in pairs(self.db) do
        self.db[key] = nil
    end
    CopyDefaults(self.DEFAULTS, self.db)
    for _, name in ipairs(MODULE_ORDER) do
        self:SetModuleEnabled(name, self.db.modules[name])
    end
end

---------------------------------------------------------------------------
-- Modül yönetimi
---------------------------------------------------------------------------
local modules = {}
QS.modules = modules

local validModule = {}
for _, key in ipairs(MODULE_ORDER) do
    validModule[key] = true
end

local function ActivateModule(module)
    if module.enabled then return end
    module.enabled = true
    if type(module.OnEnable) == "function" then
        local ok, err = pcall(module.OnEnable, module)
        if not ok then
            module.enabled = false
            if QS.Events then QS.Events:UnsubscribeAll(module) end
            ReportError(err)
        end
    end
end

local function DeactivateModule(module)
    if not module.enabled then return end
    if type(module.OnDisable) == "function" then
        local ok, err = pcall(module.OnDisable, module)
        if not ok then ReportError(err) end
    end
    module.enabled = false
    if QS.Events then QS.Events:UnsubscribeAll(module) end
end

-- Bir modülü kaydeder. `module` verilmezse boş bir tablo oluşturulur.
-- Modül OnEnable(self) / OnDisable(self) yöntemlerini tanımlayabilir.
function QS:RegisterModule(name, module)
    if not validModule[name] then
        error(format("QuestScope: bilinmeyen modül '%s'", tostring(name)), 2)
    end
    if modules[name] then
        error(format("QuestScope: '%s' modülü zaten kayıtlı", name), 2)
    end
    module = module or {}
    module.name = name
    module.enabled = false
    modules[name] = module

    if self.loggedIn and self.db and self.db.modules[name] then
        ActivateModule(module)
    end
    return module
end

function QS:GetModule(name)
    return modules[name]
end

function QS:IsModuleEnabled(name)
    return (self.db and self.db.modules[name]) == true
end

-- Kullanıcı girdisini (büyük/küçük harf duyarsız) modül adına çevirir.
function QS:FindModuleName(input)
    if type(input) ~= "string" or input == "" then return nil end
    local wanted = lower(input)
    for _, name in ipairs(MODULE_ORDER) do
        if lower(name) == wanted then return name end
    end
    return nil
end

function QS:SetModuleEnabled(name, state)
    if not validModule[name] or not self.db then return false end
    state = state and true or false
    self.db.modules[name] = state

    local module = modules[name]
    if module and self.loggedIn then
        if state then
            ActivateModule(module)
        else
            DeactivateModule(module)
        end
    end
    if self.Events then
        self.Events:Send("QS_MODULE_TOGGLED", name, state)
    end
    return true
end

---------------------------------------------------------------------------
-- Sohbet komutu: /qs
---------------------------------------------------------------------------
local function PrintHelp()
    QS:Print(L["Komutlar (/qs veya /questscope):"])
    DEFAULT_CHAT_FRAME:AddMessage("  |cffffd100/qs|r - " .. L["ana pencereyi açar/kapatır"])
    DEFAULT_CHAT_FRAME:AddMessage("  |cffffd100/qs settings|r - " .. L["ayar penceresini açar/kapatır"])
    DEFAULT_CHAT_FRAME:AddMessage("  |cffffd100/qs status|r - " .. L["modül durumlarını listeler"])
    DEFAULT_CHAT_FRAME:AddMessage("  |cffffd100/qs enable <modül>|r - " .. L["modülü açar"])
    DEFAULT_CHAT_FRAME:AddMessage("  |cffffd100/qs disable <modül>|r - " .. L["modülü kapatır"])
    DEFAULT_CHAT_FRAME:AddMessage("  |cffffd100/qs toggle <modül>|r - " .. L["modülü açıp kapatır"])
    DEFAULT_CHAT_FRAME:AddMessage("  |cffffd100/qs perf|r - " .. L["görev kuyruğu istatistikleri"])
    DEFAULT_CHAT_FRAME:AddMessage("  |cffffd100/qs tracker [reset|blizzard]|r - " .. L["görev takipçisini açar/kapatır, konumu sıfırlar, Blizzard takipçisini geri getirir"])
    DEFAULT_CHAT_FRAME:AddMessage("  |cffffd100/qs npc [ad]|r - " .. L["NPC arama penceresini açar"])
    DEFAULT_CHAT_FRAME:AddMessage("  |cffffd100/qs dungeon [check|reset]|r - " .. L["zindan görev kontrolünü çalıştırır"])
    DEFAULT_CHAT_FRAME:AddMessage("  |cffffd100/qs controller [on|off|cursor]|r - " .. L["oyun kolu desteğini ayarlar"])
    DEFAULT_CHAT_FRAME:AddMessage("  |cffffd100/qs guide|r - " .. L["başlangıç rehberini yeniden başlatır"])
    DEFAULT_CHAT_FRAME:AddMessage("  |cffffd100/qs locale en|tr|r - " .. L["arayüz dilini seçer"])
    DEFAULT_CHAT_FRAME:AddMessage("  |cffffd100/qs chronicle [replan|spf]|r - " .. L["bölge planlayıcısını açar, yeniden planlar, SPF rotasını açar/kapatır"])
    DEFAULT_CHAT_FRAME:AddMessage("  |cffffd100/qs atlas [quest <id>]|r - " .. L["görev zinciri tuvalini açar"])
    DEFAULT_CHAT_FRAME:AddMessage("  |cffffd100/qs map world|minimap|areas|starters|card <id>|r - " .. L["harita katmanlarını açar/kapatır, görev kartı açar"])
    DEFAULT_CHAT_FRAME:AddMessage("  |cffffd100/qs arrow [clear|lock|reset|follow|to <id>]|r - " .. L["yönlendirme okunu yönetir"])
    DEFAULT_CHAT_FRAME:AddMessage("  |cffffd100/qs db [rebuild]|r - ".. L["veri katmanı durumu / zincir dizinini yeniden kurar"])
    DEFAULT_CHAT_FRAME:AddMessage("  |cffffd100/qs debug|r - " .. L["hata ayıklama çıktısını açar/kapatır"])
    DEFAULT_CHAT_FRAME:AddMessage("  |cffffd100/qs reset|r - " .. L["tüm ayarları varsayılana döndürür"])
end

local function PrintStatus()
    QS:Print(L["Modül durumları:"])
    for _, name in ipairs(MODULE_ORDER) do
        local enabled = QS:IsModuleEnabled(name)
        local loaded = modules[name] ~= nil
        local stateText = enabled and ("|cff00ff00" .. L["açık"] .. "|r") or ("|cffff4040" .. L["kapalı"] .. "|r")
        local loadText = loaded and "" or (" |cff888888(" .. L["henüz yüklenmedi"] .. ")|r")
        DEFAULT_CHAT_FRAME:AddMessage(format("  %s: %s%s", name, stateText, loadText))
    end
end

local function PrintPerf()
    local runner = QS.Runner
    if not runner then
        QS:Print(L["Görev kuyruğu yüklü değil."])
        return
    end
    local s = runner:GetStats()
    local average = s.frames > 0 and (s.totalMs / s.frames) or 0
    QS:Print(L["Görev kuyruğu: bütçe %.2f ms/kare, bekleyen %d, tamamlanan %d, hatalı %d, iptal %d"],
        runner.BUDGET_MS, s.pending, s.completed, s.failed, s.cancelled)
    DEFAULT_CHAT_FRAME:AddMessage(format("  %s: %d, %s: %.3f ms, %s: %.3f ms, %s: %d",
        L["kare"], s.frames, L["ortalama"], average, L["azami"], s.maxFrameMs, L["bütçe aşımı"], s.overruns))
    if s.lastFail then DEFAULT_CHAT_FRAME:AddMessage("  son hata: " .. s.lastFail) end
end

local function PrintDataLayer(action)
    local adapter, chains = QS.QuestieAdapter, QS.ChainDB
    if not adapter or not chains then
        QS:Print(L["Veri katmanı yüklü değil."])
        return
    end
    if action == "rebuild" then
        if chains:Rebuild() then
            QS:Print(L["Zincir dizini yeniden kuruluyor..."])
        else
            QS:Print(L["QuestieDB hazır değil; dizin kurulamadı (durum: %s)."], adapter.state)
        end
        return
    end
    local s = chains:GetStats()
    QS:Print(L["QuestieDB: %s. Zincir dizini: %s, değerlendirme: %s%s"], adapter.state,
        s.indexed and L["hazır"] or L["yok"], s.evaluated and L["hazır"] or L["yok"],
        s.busy and (" (" .. L["çalışıyor"] .. ")") or "")
    DEFAULT_CHAT_FRAME:AddMessage(format("  %s: %d, %s: %d, %s: %d, %s: %d, %s: %.1f ms / %d %s",
        L["taranan görev"], s.scanned, L["düğüm"], s.nodes, L["zincir"], s.chains,
        L["erişilebilir zincir"], s.accessible, L["kurulum"], s.buildMs, s.buildFrames, L["kare"]))
end

function QS:HandleSlash(input)
    local command, rest = (input or ""):match("^%s*(%S*)%s*(.-)%s*$")
    command = lower(command or "")

    if not self.db then
        self:Print(L["Veritabanı henüz hazır değil."])
        return
    end

    if command == "" then
        -- /qs: ana Hub penceresi
        if QS.Hub then
            QS.Hub:Toggle()
        elseif QS.Settings then
            QS.Settings:Toggle()
        else
            PrintHelp()
        end
    elseif command == "config" or command == "settings" or command == "options" then
        if QS.Settings then
            QS.Settings:Toggle()
        else
            PrintHelp()
        end
    elseif command == "help" or command == "?" then
        PrintHelp()
    elseif command == "status" or command == "list" then
        PrintStatus()
    elseif command == "enable" or command == "on" or command == "disable" or command == "off" or command == "toggle" then
        local name = self:FindModuleName(rest)
        if not name then
            self:Print(L["Bilinmeyen modül: '%s'. Geçerli modüller: %s"], rest, table.concat(MODULE_ORDER, ", "))
            return
        end
        local state
        if command == "toggle" then
            state = not self:IsModuleEnabled(name)
        else
            state = (command == "enable" or command == "on")
        end
        self:SetModuleEnabled(name, state)
        self:Print(L["%s modülü %s."], name, state and L["açıldı"] or L["kapatıldı"])
    elseif command == "perf" then
        PrintPerf()
    elseif command == "locale" then
        local code = lower(rest)
        if code == "en" or code == "enus" then
            self.db.settings.locale = "enUS"
        elseif code == "tr" or code == "trtr" then
            self.db.settings.locale = "trTR"
        else
            self:Print(L["Kullanım: /qs locale en|tr (değişiklik için /reload gerekir)"])
            return
        end
        self:Print(L["Dil kaydedildi: %s. Uygulamak için /reload yazın."], self.db.settings.locale)
    elseif command == "guide" then
        if QS.Onboarding then QS.Onboarding:Start(true) end
    elseif command == "db" then
        PrintDataLayer(lower(rest))
    elseif command == "debug" then
        self.db.debug = not self.db.debug
        self:Print(L["Hata ayıklama: %s"], self.db.debug and L["açık"] or L["kapalı"])
    elseif command == "reset" then
        self:ResetDB()
        self:Print(L["Tüm ayarlar varsayılana döndürüldü."])
    elseif QS.SlashCommands[command] then
        QS.SlashCommands[command](rest)
    else
        self:Print(L["Bilinmeyen komut: '%s'. Yardım için /qs help"], command)
    end
end

SLASH_QUESTSCOPE1 = "/qs"
SLASH_QUESTSCOPE2 = "/questscope"
SlashCmdList["QUESTSCOPE"] = function(input)
    QS:HandleSlash(input)
end

---------------------------------------------------------------------------
-- Önyükleme (tüm Core dosyaları yüklendikten sonra çalışır)
---------------------------------------------------------------------------
local function EnableAllModules()
    QS.loggedIn = true
    for _, name in ipairs(MODULE_ORDER) do
        local module = modules[name]
        if module and QS.db.modules[name] then
            ActivateModule(module)
        end
    end
    QS.Events:Send("QS_READY")
end

local bootFrame = CreateFrame("Frame")
bootFrame:RegisterEvent("ADDON_LOADED")
bootFrame:RegisterEvent("PLAYER_LOGIN")
bootFrame:SetScript("OnEvent", function(self, event, loadedName)
    if event == "ADDON_LOADED" then
        if loadedName ~= addonName then return end
        self:UnregisterEvent("ADDON_LOADED")
        QS:InitializeDB()
        QS.Events:Send("QS_DB_READY", QS.db)
        if IsLoggedIn() then
            self:UnregisterEvent("PLAYER_LOGIN")
            EnableAllModules()
        end
    elseif event == "PLAYER_LOGIN" then
        self:UnregisterEvent("PLAYER_LOGIN")
        if QS.db and not QS.loggedIn then
            EnableAllModules()
        end
    end
end)
