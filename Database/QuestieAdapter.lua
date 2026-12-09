local addonName, QS = ...

local type, pcall, pairs, ipairs, next, setmetatable, tostring, error =
    type, pcall, pairs, ipairs, next, setmetatable, tostring, error
local floor = math.floor
local _G = _G
local L = QS.L

--[[
    QuestieDB (LibQuestieDB) için salt-okunur sarmalayıcı katmanı.

    * Eklenti içine hiçbir statik görev verisi gömülmez; her şey çalışma anında QuestieDB'den okunur.
    * Dönen tablolar çağırana aittir (kopyadır); QuestieDB'nin iç tabloları dışarı sızdırılmaz.
      Boş listeler yerine paylaşılan, değiştirilemez `Adapter.EMPTY` tablosu döner.
    * Tüm çağrılar pcall ile korunur; veri tabanı hatası eklentinin geri kalanını bozmaz.

    Dahili mesajlar (QS.Events):
        QS_QUESTIE_READY (adapter)   QuestieDB bulundu ve sözleşme doğrulandı.
]]

local Adapter = {}
QS.QuestieAdapter = Adapter

local REQUIRED_CONTRACT = 4
local QUESTIE_ADDON = "QuestieDB"

Adapter.REQUIRED_CONTRACT = REQUIRED_CONTRACT
Adapter.state = "unknown" -- unknown | missing | incompatible | ready

local EMPTY = setmetatable({}, {
    __newindex = function()
        error("QuestScope: salt-okunur tablo değiştirilemez", 2)
    end,
    __metatable = false,
})
Adapter.EMPTY = EMPTY

local lib, Quest, Npc, Object
local warnedIncompatible = false
local warnedMissing = false

---------------------------------------------------------------------------
-- Algılama ve sözleşme doğrulama
---------------------------------------------------------------------------
local function isQuestieLoaded()
    local check = (C_AddOns and C_AddOns.IsAddOnLoaded) or IsAddOnLoaded
    if type(check) ~= "function" then return false end
    local ok, loaded = pcall(check, QUESTIE_ADDON)
    return ok and loaded and true or false
end

local function markIncompatible(text, ...)
    Adapter.state = "incompatible"
    if not warnedIncompatible then
        warnedIncompatible = true
        QS:Print("|cffff4040" .. text .. "|r", ...)
    end
end

function Adapter:Detect()
    if self.state == "ready" or self.state == "incompatible" then
        return self.state == "ready"
    end

    local candidate = _G.LibQuestieDB
    if not isQuestieLoaded() or type(candidate) ~= "table" then
        self.state = "missing"
        return false
    end

    if type(candidate.RequireContract) ~= "function" then
        markIncompatible(L["QuestieDB uyumsuz: RequireContract işlevi bulunamadı. Veri katmanı devre dışı; QuestieDB'yi güncelleyin."])
        return false
    end

    local ok, compatible, message = pcall(candidate.RequireContract, REQUIRED_CONTRACT)
    if not ok then
        markIncompatible(L["QuestieDB sözleşme denetimi hata verdi: %s"], tostring(compatible))
        return false
    end
    if not compatible then
        markIncompatible(
            L["QuestieDB sözleşme sürümü uyumsuz: QuestScope sürüm %d gerektiriyor, yüklü QuestieDB sürüm %s sağlıyor (desteklenen en eski sürüm: %s). Veri katmanı devre dışı; QuestieDB'yi veya QuestScope'u güncelleyin. Ayrıntı: %s"],
            REQUIRED_CONTRACT, tostring(candidate.contractVersion), tostring(candidate.minSupportedContract), tostring(message))
        return false
    end

    local quest = candidate.Quest or _G.QuestDB
    local npc = candidate.Npc or _G.NpcDB
    if type(quest) ~= "table" or type(npc) ~= "table" then
        markIncompatible(L["QuestieDB uyumsuz: QuestDB/NpcDB varlıkları bulunamadı. Veri katmanı devre dışı."])
        return false
    end

    lib, Quest, Npc = candidate, quest, npc
    Object = candidate.Object or _G.ObjectDB
    self.state = "ready"
    QS:Debug("QuestieDB hazır (sözleşme %s, mod %s).", tostring(candidate.contractVersion), tostring(candidate.readMode))
    QS.Events:Send("QS_QUESTIE_READY", self)
    return true
end

function Adapter:IsReady()
    return self.state == "ready"
end

function Adapter:OnAddonLoaded(_, loadedName)
    if loadedName ~= QUESTIE_ADDON and loadedName ~= addonName then return end
    if self:Detect() or self.state == "incompatible" then
        QS.Events:Unsubscribe("ADDON_LOADED", self)
    end
end

function Adapter:OnQSReady()
    if self.state ~= "ready" and self.state ~= "incompatible" then
        self:Detect()
    end
    if self.state == "missing" and not warnedMissing then
        warnedMissing = true
        QS:Print(L["QuestieDB bulunamadı veya yüklenmedi; görev veritabanı özellikleri devre dışı."])
    end
end

QS.Events:Subscribe("ADDON_LOADED", Adapter, "OnAddonLoaded")
QS.Events:Subscribe("QS_READY", Adapter, "OnQSReady")

---------------------------------------------------------------------------
-- Dahili okuma yardımcıları
---------------------------------------------------------------------------
-- Birden çok alanı tek çağrıda okur. Dönen paket keys[i] -> paket[i] eşlemesine sahiptir.
local function fetch(entity, id, keys)
    if type(entity) ~= "table" or type(id) ~= "number" then return nil end

    local getAll = entity.GetAll
    if type(getAll) == "function" then
        local ok, packed = pcall(getAll, id, keys)
        if not ok then
            QS:Debug("QuestieDB.GetAll(%s) hata verdi: %s", tostring(id), tostring(packed))
            return nil
        end
        if type(packed) == "table" then return packed end
        return nil
    end

    local exists, get = entity.Exists, entity.Get
    if type(exists) ~= "function" or type(get) ~= "function" then return nil end
    local okExists, present = pcall(exists, id)
    if not okExists or not present then return nil end
    local packed = { n = #keys }
    for i = 1, #keys do
        local ok, value = pcall(get, id, keys[i])
        if ok then packed[i] = value end
    end
    return packed
end

local function copyList(list)
    if type(list) ~= "table" or #list == 0 then return EMPTY end
    local out = {}
    for i = 1, #list do
        out[i] = list[i]
    end
    return out
end

local function positiveId(value)
    if type(value) == "number" and value > 0 then return value end
    return nil
end

local function copyPair(pair)
    if type(pair) ~= "table" then return nil end
    return { pair[1], pair[2] }
end

local function copyPairList(list)
    if type(list) ~= "table" or #list == 0 then return EMPTY end
    local out = {}
    for i = 1, #list do
        local pair = list[i]
        if type(pair) == "table" then
            out[#out + 1] = { pair[1], pair[2] }
        end
    end
    return out
end

-- Koordinat listelerini {x, y, phase} kayıtlarına kopyalar: spawns[areaId] = { {x=, y=, phase=}, ... }
local function copySpawns(spawns)
    if type(spawns) ~= "table" or next(spawns) == nil then return EMPTY end
    local out = {}
    for areaId, points in pairs(spawns) do
        local list = {}
        if type(points) == "table" then
            for i = 1, #points do
                local point = points[i]
                if type(point) == "table" then
                    list[#list + 1] = { x = point[1], y = point[2], phase = point[3] }
                end
            end
        end
        out[areaId] = list
    end
    return out
end

-- Hedef listeleri: Questie'de her kayıt {id, metin, ham alan 3 (ikon)} biçimindedir.
local function copyTargetList(list)
    if type(list) ~= "table" or #list == 0 then return EMPTY end
    local out = {}
    for i = 1, #list do
        local entry = list[i]
        if type(entry) == "table" then
            out[#out + 1] = { id = entry[1], text = entry[2], icon = entry[3] }
        end
    end
    return out
end

local function copyKillCredits(list)
    if type(list) ~= "table" or #list == 0 then return EMPTY end
    local out = {}
    for i = 1, #list do
        local entry = list[i]
        if type(entry) == "table" then
            out[#out + 1] = { ids = copyList(entry[1]), baseId = entry[2], text = entry[3], icon = entry[4] }
        end
    end
    return out
end

local function copySpellObjectives(list)
    if type(list) ~= "table" or #list == 0 then return EMPTY end
    local out = {}
    for i = 1, #list do
        local entry = list[i]
        if type(entry) == "table" then
            out[#out + 1] = { spellId = entry[1], text = entry[2], itemId = entry[3] }
        end
    end
    return out
end

local function copyObjectives(objectives)
    local out = {
        creatures = EMPTY,
        objects = EMPTY,
        items = EMPTY,
        reputation = nil,
        killCredits = EMPTY,
        spells = EMPTY,
    }
    if type(objectives) ~= "table" then return out end
    out.creatures = copyTargetList(objectives[1])
    out.objects = copyTargetList(objectives[2])
    out.items = copyTargetList(objectives[3])
    out.reputation = copyPair(objectives[4])
    out.killCredits = copyKillCredits(objectives[5])
    out.spells = copySpellObjectives(objectives[6])
    return out
end

---------------------------------------------------------------------------
-- Alan anahtarları (QuestieDB Types/*.t.lua ile eşleşir)
---------------------------------------------------------------------------
local DETAIL_KEYS = {
    "name", "questLevel", "requiredLevel", "requiredMaxLevel", "requiredRaces", "requiredClasses",
    "zoneOrSort", "objectivesText", "objectives", "questFlags", "specialFlags", "requiredSkill",
    "requiredMinRep", "requiredMaxRep", "reputationReward", "sourceItemId", "requiredSourceItems",
}

local REQUIREMENT_KEYS = { "name", "requiredLevel", "requiredMaxLevel", "requiredRaces", "requiredClasses" }

local SPAWN_KEYS = { "startedBy", "finishedBy", "objectives", "triggerEnd" }

local CHAIN_KEYS = {
    "preQuestGroup", "preQuestSingle", "parentQuest", "nextQuestInChain", "childQuests",
    "breadcrumbForQuestId", "breadcrumbs", "exclusiveTo", "inGroupWith",
}

local NPC_KEYS = { "name", "subName", "minLevel", "maxLevel", "zoneID", "spawns", "npcFlags", "friendlyToFaction" }

local OBJECT_KEYS = { "name", "zoneID", "spawns", "factionID" }

---------------------------------------------------------------------------
-- Genel salt-okunur API
---------------------------------------------------------------------------

-- Tüm görev kimliklerinin listesi (QuestieDB'nin paylaşılan listesi; DEĞİŞTİRMEYİN).
function Adapter:GetAllQuestIDs()
    if self.state ~= "ready" or type(Quest.GetAllIds) ~= "function" then return nil end
    local ok, ids = pcall(Quest.GetAllIds)
    if ok and type(ids) == "table" then return ids end
    return nil
end

function Adapter:QuestExists(questID)
    if self.state ~= "ready" or type(Quest.Exists) ~= "function" then return false end
    local ok, exists = pcall(Quest.Exists, questID)
    return ok and exists and true or false
end

-- Görev adı, seviye, gereken seviye, ırk/sınıf maskeleri, hedefler ve ödüller.
-- Bilinmeyen görev veya hazır olmayan veritabanı için nil döner.
function Adapter:GetQuestDetails(questID)
    if self.state ~= "ready" then return nil end
    local v = fetch(Quest, questID, DETAIL_KEYS)
    if not v then return nil end

    return {
        id = questID,
        name = v[1],
        level = v[2],
        requiredLevel = v[3],
        requiredMaxLevel = v[4],
        requiredRaces = v[5],     -- ırk bit maskesi (nil/0: kısıt yok)
        requiredClasses = v[6],   -- sınıf bit maskesi (nil/0: kısıt yok)
        zoneOrSort = v[7],        -- pozitif: bölge (AreaID), negatif: görev sınıflandırması
        objectivesText = copyList(v[8]),
        objectives = copyObjectives(v[9]),
        flags = { quest = v[10], special = v[11] },
        requirements = {
            skill = copyPair(v[12]),
            minReputation = copyPair(v[13]),
            maxReputation = copyPair(v[14]),
            sourceItems = copyList(v[17]),
        },
        -- QuestieDB yalnızca itibar ödülünü ve başlangıç eşyasını saklar; eşya/altın ödülleri veritabanında yoktur.
        rewards = {
            reputation = copyPairList(v[15]),
            sourceItemId = v[16],
        },
    }
end

-- Zincir indeksleyicisi için hafif gereksinim kaydı.
function Adapter:GetQuestRequirements(questID)
    if self.state ~= "ready" then return nil end
    local v = fetch(Quest, questID, REQUIREMENT_KEYS)
    if not v then return nil end
    return {
        id = questID,
        name = v[1],
        requiredLevel = v[2],
        requiredMaxLevel = v[3],
        requiredRaces = v[4],
        requiredClasses = v[5],
    }
end

function Adapter:GetQuestName(questID)
    if self.state ~= "ready" or type(Quest.name) ~= "function" then return nil end
    local ok, name = pcall(Quest.name, questID)
    if ok then return name end
    return nil
end

local function describeNpc(id)
    local v = fetch(Npc, id, NPC_KEYS)
    if not v then return { id = id, known = false, spawns = EMPTY } end
    return {
        id = id,
        known = true,
        name = v[1],
        subName = v[2],
        minLevel = v[3],
        maxLevel = v[4],
        zoneID = v[5],
        spawns = copySpawns(v[6]),
        npcFlags = v[7],
        friendlyToFaction = v[8],
    }
end

local function describeObject(id)
    local v = fetch(Object, id, OBJECT_KEYS)
    if not v then return { id = id, known = false, spawns = EMPTY } end
    return {
        id = id,
        known = true,
        name = v[1],
        zoneID = v[2],
        spawns = copySpawns(v[3]),
        factionID = v[4],
    }
end

function Adapter:GetNpcInfo(npcID)
    if self.state ~= "ready" then return nil end
    return describeNpc(npcID)
end

function Adapter:GetObjectInfo(objectID)
    if self.state ~= "ready" or not Object then return nil end
    return describeObject(objectID)
end

local function collectEntities(ids, describe, seen)
    if type(ids) ~= "table" or #ids == 0 then return EMPTY end
    local out = {}
    for i = 1, #ids do
        local id = ids[i]
        if type(id) == "number" and not seen[id] then
            seen[id] = true
            out[#out + 1] = describe(id)
        end
    end
    if #out == 0 then return EMPTY end
    return out
end

-- Görevi başlatan/bitiren NPC ve objeler ile hedef NPC/objelerin konumları.
-- Konumlar: spawns[areaId] = { {x=, y=, phase=}, ... } (QuestieDB'nin bölge yüzdesi koordinatları).
function Adapter:GetQuestSpawns(questID)
    if self.state ~= "ready" then return nil end
    local v = fetch(Quest, questID, SPAWN_KEYS)
    if not v then return nil end

    local startedBy, finishedBy, objectives, trigger = v[1], v[2], v[3], v[4]
    local result = {
        questID = questID,
        starters = { npcs = EMPTY, objects = EMPTY, items = EMPTY },
        finishers = { npcs = EMPTY, objects = EMPTY },
        targets = { npcs = EMPTY, objects = EMPTY },
        trigger = nil,
    }

    local seenNpc, seenObject = {}, {}
    if type(startedBy) == "table" then
        result.starters.npcs = collectEntities(startedBy[1], describeNpc, seenNpc)
        result.starters.objects = Object and collectEntities(startedBy[2], describeObject, seenObject) or EMPTY
        result.starters.items = copyList(startedBy[3])
    end

    seenNpc, seenObject = {}, {}
    if type(finishedBy) == "table" then
        result.finishers.npcs = collectEntities(finishedBy[1], describeNpc, seenNpc)
        result.finishers.objects = Object and collectEntities(finishedBy[2], describeObject, seenObject) or EMPTY
    end

    if type(objectives) == "table" then
        local npcIds, objectIds = {}, {}
        local creatures, objects, killCredits = objectives[1], objectives[2], objectives[5]
        if type(creatures) == "table" then
            for i = 1, #creatures do
                local entry = creatures[i]
                if type(entry) == "table" then npcIds[#npcIds + 1] = entry[1] end
            end
        end
        if type(killCredits) == "table" then
            for i = 1, #killCredits do
                local entry = killCredits[i]
                if type(entry) == "table" then
                    npcIds[#npcIds + 1] = entry[2]
                    if type(entry[1]) == "table" then
                        for j = 1, #entry[1] do npcIds[#npcIds + 1] = entry[1][j] end
                    end
                end
            end
        end
        if type(objects) == "table" then
            for i = 1, #objects do
                local entry = objects[i]
                if type(entry) == "table" then objectIds[#objectIds + 1] = entry[1] end
            end
        end
        seenNpc, seenObject = {}, {}
        result.targets.npcs = collectEntities(npcIds, describeNpc, seenNpc)
        result.targets.objects = Object and collectEntities(objectIds, describeObject, seenObject) or EMPTY
    end

    if type(trigger) == "table" then
        result.trigger = { text = trigger[1], spawns = copySpawns(trigger[2]) }
    end

    return result
end

-- Önkoşul ve zincir bağlantıları. Listeler görev kimliği dizileridir.
--   preQuestGroup: hepsi tamamlanmış olmalı      preQuestSingle: herhangi biri yeterli
--   parentQuest: üst görev                       nextQuestInChain / childQuests: sonraki zincir görevleri
-- `hasLinks`: görevin zincir bağlantısı (önkoşul/üst/sonraki/alt) var mı.
function Adapter:GetChainPrerequisites(questID)
    if self.state ~= "ready" then return nil end
    local v = fetch(Quest, questID, CHAIN_KEYS)
    if not v then return nil end

    local group, single = copyList(v[1]), copyList(v[2])
    local parent, nextQuest = positiveId(v[3]), positiveId(v[4])
    local children = copyList(v[5])

    return {
        questID = questID,
        preQuestGroup = group,
        preQuestSingle = single,
        parentQuest = parent,
        nextQuestInChain = nextQuest,
        childQuests = children,
        breadcrumbFor = positiveId(v[6]),
        breadcrumbs = copyList(v[7]),
        exclusiveTo = copyList(v[8]),
        inGroupWith = copyList(v[9]),
        hasLinks = (group ~= EMPTY) or (single ~= EMPTY) or (parent ~= nil) or (nextQuest ~= nil) or (children ~= EMPTY),
    }
end

---------------------------------------------------------------------------
-- Oyuncu uygunluğu (ırk/sınıf maskeleri)
---------------------------------------------------------------------------
-- Lua 5.1'de 32 bit üstü bit işlemi yoktur; maskeler (2^34'e kadar) double aritmetiğiyle ayrıştırılır.
local function decompose(mask)
    local bits = {}
    if type(mask) ~= "number" or mask <= 0 then return bits end
    local bit = 1
    while bit <= mask do
        if floor(mask / bit) % 2 == 1 then
            bits[#bits + 1] = bit
        end
        bit = bit * 2
    end
    return bits
end

local playerCache

local function getPlayerEligibility()
    if playerCache then return playerCache end
    if not lib or type(lib.Enum) ~= "table" then return nil end

    local enum = lib.Enum
    local _, _, raceID = UnitRace("player")
    local _, classFile = UnitClass("player")
    local faction = UnitFactionGroup("player")

    local raceBits = {}
    local raceMask = raceID and enum.raceMaskById and enum.raceMaskById[raceID]
    if raceMask then
        raceBits = decompose(raceMask)
        if raceID == 24 and faction then -- tarafsız Pandaren: seçilen taraf maskesi de geçerlidir
            local sideMask = enum.raceMaskById[faction == "Alliance" and 25 or 26]
            for _, bit in ipairs(decompose(sideMask)) do raceBits[#raceBits + 1] = bit end
        end
    elseif faction and enum.factionRaceMasks then
        raceBits = decompose(enum.factionRaceMasks[faction])
    end

    local classBit = classFile and enum.classKeys and enum.classKeys[classFile]
    local cache = { raceBits = raceBits, classBit = classBit }
    if raceID and classFile then
        playerCache = cache -- oyuncu verisi hazır değilse önbelleğe alma
    end
    return cache
end

-- Görevin ırk/sınıf kısıtları mevcut oyuncuya uyuyor mu? (nil/0: kısıt yok)
function Adapter:MatchesPlayer(requiredRaces, requiredClasses)
    local player = getPlayerEligibility()
    if not player then return true end

    if type(requiredRaces) == "number" and requiredRaces > 0 and #player.raceBits > 0 then
        local matched = false
        for i = 1, #player.raceBits do
            if floor(requiredRaces / player.raceBits[i]) % 2 == 1 then
                matched = true
                break
            end
        end
        if not matched then return false end
    end

    local classBit = player.classBit
    if type(requiredClasses) == "number" and requiredClasses > 0 and classBit and classBit > 0 then
        if floor(requiredClasses / classBit) % 2 ~= 1 then return false end
    end
    return true
end

---------------------------------------------------------------------------
-- AreaID -> uiMapID eşlemesi (QuestieDB destek verisi)
---------------------------------------------------------------------------
local areaToMap

local function decodeSource(source)
    if type(source) == "table" then return source end
    if type(source) ~= "string" then return nil end
    local chunk = loadstring(source)
    if not chunk then return nil end
    local ok, result = pcall(chunk)
    if ok and type(result) == "table" then return result end
    return nil
end

local function loadAreaMap()
    areaToMap = {}
    local support = lib and lib.Support
    local zoneModule = support and type(support.Get) == "function" and support.Get("ZoneDB")
    local private = zoneModule and zoneModule.private
    if type(private) ~= "table" then return end
    -- Önce temel tablo, sonra geçersiz kılmalar (Questie ile aynı sıra).
    for _, key in ipairs({ "areaIdToUiMapId", "areaIdToUiMapIdOverride" }) do
        local decoded = decodeSource(private[key])
        if decoded then
            for areaId, uiMapId in pairs(decoded) do
                areaToMap[areaId] = uiMapId
            end
        end
    end
end

-- QuestieDB koordinatları AreaID içindir (yüzde 0-100); bu işlev gösterilecek uiMapID'yi verir.
-- Haritada gösterilmeyen alanlar (0) ve bilinmeyenler için nil döner.
function Adapter:GetUiMapIdForArea(areaId)
    if self.state ~= "ready" then return nil end
    if not areaToMap then loadAreaMap() end
    local uiMapId = areaToMap[areaId]
    if type(uiMapId) == "number" and uiMapId > 0 then return uiMapId end
    return nil
end

---------------------------------------------------------------------------
-- Planlayıcı için yardımcılar
---------------------------------------------------------------------------
local PLAN_KEYS = {
    "name", "questLevel", "requiredLevel", "requiredMaxLevel", "requiredRaces", "requiredClasses",
    "zoneOrSort", "specialFlags",
}

-- Görevin bölge (AreaID), seviye ve kısıt bilgileri. repeatable: tekrarlanabilir görev (Questie özel bayrak bit 1).
function Adapter:GetQuestPlanInfo(questID)
    if self.state ~= "ready" then return nil end
    local v = fetch(Quest, questID, PLAN_KEYS)
    if not v then return nil end
    local special = v[8]
    return {
        id = questID,
        name = v[1],
        level = v[2],
        requiredLevel = v[3],
        maxLevel = v[4],
        races = v[5],
        classes = v[6],
        zone = v[7],
        repeatable = type(special) == "number" and floor(special) % 2 == 1,
    }
end

-- Yalnızca bölge (AreaID): dizin kurulumu için hafif okuma.
local ZONE_KEYS = { "zoneOrSort" }

function Adapter:GetQuestZone(questID)
    if self.state ~= "ready" then return nil end
    local v = fetch(Quest, questID, ZONE_KEYS)
    local zone = v and v[1]
    if type(zone) == "number" and zone > 0 then return zone end
    return nil
end

-- Görevi başlatan varlıkların sayıları: NPC, nesne, eşya. Konum okumaz (hafif); okunamazsa nil.
local STARTER_KEYS = { "startedBy" }

function Adapter:GetQuestStarters(questID)
    if self.state ~= "ready" then return nil end
    local v = fetch(Quest, questID, STARTER_KEYS)
    local startedBy = v and v[1]
    if type(startedBy) ~= "table" then return 0, 0, 0 end
    local function count(list) return type(list) == "table" and #list or 0 end
    return count(startedBy[1]), count(startedBy[2]), count(startedBy[3])
end

local function maskNames(mask, entries, resolve)
    local names = {}
    if type(mask) ~= "number" or mask <= 0 then return names end
    for _, entry in ipairs(entries) do
        if floor(mask / entry.bit) % 2 == 1 then
            names[#names + 1] = resolve(entry)
        end
    end
    return names
end

-- Irk maskesini yerelleştirilmiş ırk adları listesine çevirir.
function Adapter:DescribeRaceMask(mask)
    if self.state ~= "ready" or not lib.Enum or not lib.Enum.raceMaskById then return {} end
    local entries = {}
    for raceID, bit in pairs(lib.Enum.raceMaskById) do
        entries[#entries + 1] = { raceID = raceID, bit = bit }
    end
    table.sort(entries, function(a, b) return a.bit < b.bit end)
    return maskNames(mask, entries, function(entry)
        local info = C_CreatureInfo and C_CreatureInfo.GetRaceInfo and C_CreatureInfo.GetRaceInfo(entry.raceID)
        return info and info.raceName or ("#" .. entry.raceID)
    end)
end

-- Sınıf maskesini yerelleştirilmiş sınıf adları listesine çevirir.
function Adapter:DescribeClassMask(mask)
    if self.state ~= "ready" or not lib.Enum or not lib.Enum.classKeys then return {} end
    local entries = {}
    for classFile, bit in pairs(lib.Enum.classKeys) do
        if classFile ~= "NONE" and classFile ~= "ALL_CLASSES" and bit > 0 then
            entries[#entries + 1] = { classFile = classFile, bit = bit }
        end
    end
    table.sort(entries, function(a, b) return a.bit < b.bit end)
    return maskNames(mask, entries, function(entry)
        return (LOCALIZED_CLASS_NAMES_MALE and LOCALIZED_CLASS_NAMES_MALE[entry.classFile]) or entry.classFile
    end)
end

---------------------------------------------------------------------------
-- NPC / eşya dizinleri ve zindan girişleri (NpcFinder, DungeonCheck)
---------------------------------------------------------------------------
local NPC_SUMMARY_KEYS = { "name", "subName", "npcFlags", "zoneID", "friendlyToFaction" }
local ITEM_VENDOR_KEYS = { "name", "vendors" }

-- Etkin sürümün NPC bayrak bitleri (ör. VENDOR, TRAINER). QuestieDB'nin paylaşılan tablosu; DEĞİŞTİRMEYİN.
function Adapter:GetNpcFlagBits()
    if self.state ~= "ready" or not lib.Enum then return nil end
    return lib.Enum.npcFlags
end

function Adapter:GetAllNpcIDs()
    if self.state ~= "ready" or type(Npc.GetAllIds) ~= "function" then return nil end
    local ok, ids = pcall(Npc.GetAllIds)
    if ok and type(ids) == "table" then return ids end
    return nil
end

function Adapter:GetNpcSummary(npcID)
    if self.state ~= "ready" then return nil end
    local v = fetch(Npc, npcID, NPC_SUMMARY_KEYS)
    if not v then return nil end
    return { id = npcID, name = v[1], subName = v[2], flags = v[3], zone = v[4], faction = v[5] }
end

local function itemEntity()
    return lib and (lib.Item or _G.ItemDB) or nil
end

function Adapter:GetAllItemIDs()
    local item = itemEntity()
    if self.state ~= "ready" or not item or type(item.GetAllIds) ~= "function" then return nil end
    local ok, ids = pcall(item.GetAllIds)
    if ok and type(ids) == "table" then return ids end
    return nil
end

-- Eşyayı satan NPC'ler: { id, name, vendors = {npcID...} }
function Adapter:GetItemVendorInfo(itemID)
    local item = itemEntity()
    if self.state ~= "ready" or not item then return nil end
    local v = fetch(item, itemID, ITEM_VENDOR_KEYS)
    if not v then return nil end
    return { id = itemID, name = v[1], vendors = copyList(v[2]) }
end

-- Zindan girişleri: { areaId, name, alternatives = {areaId...}, locations = { {areaId, x, y} ... } }
-- (konumlar QuestieDB yüzde koordinatlarıdır; uiMapID için GetUiMapIdForArea kullanın)
function Adapter:GetDungeonEntrances()
    if self.state ~= "ready" then return {} end
    local support = lib.Support
    local zoneModule = support and type(support.Get) == "function" and support.Get("ZoneDB")
    local private = zoneModule and zoneModule.private
    local dungeons = private and decodeSource(private.dungeons)
    local result = {}
    if type(dungeons) ~= "table" then return result end
    for areaId, entry in pairs(dungeons) do
        if type(entry) == "table" and type(entry[4]) == "table" then
            local locations = {}
            for _, location in ipairs(entry[4]) do
                if type(location) == "table" and type(location[1]) == "number" then
                    locations[#locations + 1] = { location[1], location[2], location[3] }
                end
            end
            result[#result + 1] = {
                areaId = areaId, name = entry[1], alternatives = copyList(entry[2]), locations = locations,
            }
        end
    end
    return result
end
