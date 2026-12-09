local addonName, QS = ...

local type, pairs, ipairs, pcall, tostring, tonumber, rawget = type, pairs, ipairs, pcall, tostring, tonumber, rawget
local floor, max, min = math.floor, math.max, math.min
local sort = table.sort

--[[
    Bölge istatistikleri (Bölge Atlası verisi).

    ZoneIndex'teki her bölge (uiMapID, mapType "Zone") için oyuncuya uygun görevleri sınıflandırır:
      done        tamamlandı                    ready    günlükte, teslime hazır
      active      günlükte, sürüyor             available şu an alınabilir
      locked      şimdilik dışarıda; nedeni: exclusive | level | prereq | item | noStarter

    * Tüm bölgeler CoroutineRunner görevinde (kare başına 0.45 ms) arka planda hesaplanır; seçili bölge
      istenince eşzamanlı hesaplanır. Görev günlüğü / seviye / zincir değişince dizin bayatlar (generation).
    * Harita pinleri ve "Who has quests" kartları QuestPoints'ten arka planda kurulur.
    * Ödül anlık görüntüsü: Questie ödülleri saklamaz; günlükteki görevlerin ödülleri oyunun kendi görev günlüğü
      API'sinden bir kez okunur ve ayarlarda (settings.atlas.rewardLog) saklanır; teslim sonrası "Done" olur.
    * "New in Forever": QuestonForever yüklüyse NewInForever:IsNew ile; değilse bilgi verilmez (tahmin yok).

    Dahili mesaj: QS_ZONESTATS_CHANGED
]]

local Adapter, Geo, Events, Runner = QS.QuestieAdapter, QS.Geo, QS.Events, QS.Runner
local issecret = issecretvalue or function() return false end

local ZoneStats = {}
QS.ZoneStats = ZoneStats

local generation = 1
local zones = {}        -- uiMapID -> istatistik
local kindCache = {}    -- uiMapID -> { continentID, continentName } | false
local overview
local refreshTask
local pinCache = {}     -- uiMapID -> { gen, pins, npcs }
local pinTasks = {}
local changedPending = false

local REASON_ORDER = { "level", "prereq", "item", "exclusive", "noStarter" }
ZoneStats.REASON_ORDER = REASON_ORDER

---------------------------------------------------------------------------
-- Oyun durumu yardımcıları
---------------------------------------------------------------------------
local function completed(questID)
    return C_QuestLog.IsQuestFlaggedCompleted and C_QuestLog.IsQuestFlaggedCompleted(questID) or false
end

local function inLog(questID)
    return C_QuestLog.GetLogIndexForQuestID and C_QuestLog.GetLogIndexForQuestID(questID) ~= nil
end

local function readyToTurnIn(questID)
    if C_QuestLog.ReadyForTurnIn then return C_QuestLog.ReadyForTurnIn(questID) and true or false end
    return C_QuestLog.IsComplete and C_QuestLog.IsComplete(questID) and true or false
end

local function foreverApi()
    local root = rawget(_G, "QuestonForever")
    local api = type(root) == "table" and root.NewInForever
    if type(api) == "table" and type(api.IsNew) == "function" then return api end
    return nil
end
ZoneStats.ForeverApi = foreverApi

local function foreverHas(api, questID)
    if not (api and api.QuestExists) then return true end
    local ok, exists = pcall(api.QuestExists, api, questID)
    if ok and exists == false then return false end
    return true
end

local function foreverNew(api, questID)
    if not api then return false end
    local ok, isNew = pcall(api.IsNew, api, questID)
    return ok and isNew and true or false
end

---------------------------------------------------------------------------
-- Tahmini görev XP'si (Questie ödül XP'sini saklamaz). Günlükteki görevler için gerçek değer okunur.
---------------------------------------------------------------------------
local XP_ANCHORS = { { 1, 120 }, { 10, 750 }, { 20, 1800 }, { 30, 3500 }, { 40, 5500 }, { 50, 7500 }, { 60, 10000 } }

local function estimateXP(level)
    if type(level) ~= "number" or level < 1 then return 0 end
    for index = 2, #XP_ANCHORS do
        local a, b = XP_ANCHORS[index - 1], XP_ANCHORS[index]
        if level <= b[1] then
            return a[2] + (b[2] - a[2]) * (max(level, a[1]) - a[1]) / (b[1] - a[1])
        end
    end
    return XP_ANCHORS[#XP_ANCHORS][2]
end

local function questXP(questID, level, playerLevel, green)
    if inLog(questID) and GetQuestLogRewardXP then
        local ok, xp = pcall(GetQuestLogRewardXP, questID)
        if ok and type(xp) == "number" and xp > 0 then return xp end
    end
    local xp = estimateXP(level)
    if type(level) == "number" and level > 0 and level < playerLevel - green then xp = xp * 0.1 end
    return xp
end

-- Bir görevin tahmini XP'si (günlükteki görev için gerçek değer).
function ZoneStats:QuestXP(questID, level)
    return questXP(questID, level, UnitLevel("player") or 1, GetQuestGreenRange and GetQuestGreenRange() or 8)
end

-- Bir ödül kaydının (günlükte görülen) görev için eşya listesi; yoksa nil.
function ZoneStats:GetLoggedRewards(questID)
    local atlas = QS.db and QS.db.settings and QS.db.settings.atlas
    local record = atlas and atlas.rewardLog and atlas.rewardLog[questID]
    return record and record.items or nil
end

---------------------------------------------------------------------------
-- Bölge türü ve kıta
---------------------------------------------------------------------------
-- Dönüş: continentMapID, continentName; bölge haritası değilse false.
local function zoneKind(mapID)
    local cached = kindCache[mapID]
    if cached ~= nil then
        if cached then return cached[1], cached[2] end
        return false
    end
    local result = false
    local info = C_Map and C_Map.GetMapInfo and C_Map.GetMapInfo(mapID)
    local name = info and info.name
    if info and type(name) == "string" and not issecret(name) and (info.mapType == nil or info.mapType == 3) then
        local continentID, continentName = 0, nil
        local current = info
        for _ = 1, 5 do
            local parentID = current.parentMapID
            if not parentID or parentID == 0 then break end
            local parent = C_Map.GetMapInfo(parentID)
            if not parent then break end
            if parent.mapType == 2 then
                continentID, continentName = parentID, parent.name
                break
            end
            current = parent
        end
        result = { continentID, continentName }
    end
    kindCache[mapID] = result
    if result then return result[1], result[2] end
    return false
end

---------------------------------------------------------------------------
-- Görev sınıflandırma
---------------------------------------------------------------------------
-- Dönüş: "available" | "locked", neden, ayrıntı
local function lockState(questID, info, playerLevel)
    local pre = Adapter:GetChainPrerequisites(questID)
    if pre then
        for _, otherID in ipairs(pre.exclusiveTo) do
            if completed(otherID) or inLog(otherID) then return "locked", "exclusive" end
        end
    end
    local required = info.requiredLevel
    if type(required) == "number" and required > playerLevel then return "locked", "level", required end
    if pre then
        for _, requiredID in ipairs(pre.preQuestGroup) do
            if not completed(requiredID) then return "locked", "prereq" end
        end
        if #pre.preQuestSingle > 0 then
            local any = false
            for _, requiredID in ipairs(pre.preQuestSingle) do
                if completed(requiredID) then any = true break end
            end
            if not any then return "locked", "prereq" end
        end
    end
    local npcs, objects, items = Adapter:GetQuestStarters(questID)
    if npcs and (npcs + objects) == 0 then
        if items > 0 then return "locked", "item" end
        return "locked", "noStarter"
    end
    return "available"
end

local ticks = 0
local function pace()
    ticks = ticks + 1
    if ticks >= 24 then
        ticks = 0
        Runner.Checkpoint()
    end
end

local function percentile(list, fraction)
    local count = #list
    if count == 0 then return 0 end
    sort(list)
    return list[max(1, min(count, floor(count * fraction + 0.5)))]
end

local function computeZone(mapID)
    local continentID, continentName = zoneKind(mapID)
    local ids = QS.ZoneIndex:GetQuests(mapID)
    local playerLevel = UnitLevel("player") or 1
    local green = GetQuestGreenRange and GetQuestGreenRange() or 8
    local forever = foreverApi()

    local stats = {
        mapID = mapID, gen = generation, name = Geo.MapName(mapID) or tostring(mapID),
        continentID = continentID or 0, continentName = continentName,
        total = 0, done = 0, ready = 0, active = 0, available = 0, locked = 0,
        xp = 0, lo = 0, hi = 0, foreverCount = 0,
        quests = {}, reasons = {}, forever = {},
    }
    local levels = {}

    for index = 1, #ids do
        local questID = ids[index]
        local info = Adapter:GetQuestPlanInfo(questID)
        if info and not info.repeatable and Adapter:MatchesPlayer(info.races, info.classes) and foreverHas(forever, questID) then
            local state, reason, detail
            if completed(questID) then
                state = "done"
            elseif inLog(questID) then
                state = readyToTurnIn(questID) and "ready" or "active"
            elseif type(info.maxLevel) == "number" and info.maxLevel > 0 and playerLevel > info.maxLevel then
                state = nil -- fırsat kaçmış: toplama dahil değil
            else
                state, reason, detail = lockState(questID, info, playerLevel)
            end

            if state then
                stats.total = stats.total + 1
                stats[state] = stats[state] + 1
                local record = { id = questID, name = info.name or tostring(questID), level = info.level,
                                 required = info.requiredLevel, state = state, reason = reason }
                stats.quests[#stats.quests + 1] = record
                if type(info.level) == "number" and info.level > 0 then levels[#levels + 1] = info.level end
                if state ~= "done" then stats.xp = stats.xp + questXP(questID, info.level, playerLevel, green) end

                if reason then
                    local group = stats.reasons[reason]
                    if not group then
                        group = { key = reason, count = 0, minLevel = nil, quests = {} }
                        stats.reasons[reason] = group
                    end
                    group.count = group.count + 1
                    group.quests[#group.quests + 1] = record
                    if reason == "level" and detail and (not group.minLevel or detail < group.minLevel) then
                        group.minLevel = detail
                    end
                end
                if foreverNew(forever, questID) then
                    stats.foreverCount = stats.foreverCount + 1
                    stats.forever[#stats.forever + 1] = record
                end
            end
        end
        pace()
    end

    stats.lo, stats.hi = percentile(levels, 0.1), percentile(levels, 0.9)
    return stats
end

---------------------------------------------------------------------------
-- Genel API
---------------------------------------------------------------------------
function ZoneStats:Generation()
    return generation
end

-- Seçili bölge için istatistik (bayatsa eşzamanlı yeniden hesaplanır). Bölge haritası değilse nil.
function ZoneStats:Get(mapID)
    if not mapID or not QS.ZoneIndex:IsReady() or not zoneKind(mapID) then return nil end
    local stats = zones[mapID]
    if not stats or stats.gen ~= generation then
        stats = computeZone(mapID)
        zones[mapID] = stats
        overview = nil
    end
    return stats
end

local function sortZones(a, b)
    if a.lo ~= b.lo then return a.lo < b.lo end
    return a.name < b.name
end

-- { continents = { { id, name, done, total, zones = {istatistik...} } }, done, total, zonesDone, zoneCount, building }
function ZoneStats:GetOverview()
    if overview then return overview end
    local byContinent, list = {}, {}
    local result = { continents = list, done = 0, total = 0, zonesDone = 0, zoneCount = 0, building = refreshTask ~= nil }
    for _, stats in pairs(zones) do
        if stats.total > 0 then
            local continent = byContinent[stats.continentID]
            if not continent then
                continent = { id = stats.continentID, name = stats.continentName or QS.L["Diğer"], done = 0, total = 0, zones = {} }
                byContinent[stats.continentID] = continent
                list[#list + 1] = continent
            end
            continent.zones[#continent.zones + 1] = stats
            continent.done, continent.total = continent.done + stats.done, continent.total + stats.total
            result.done, result.total = result.done + stats.done, result.total + stats.total
            result.zoneCount = result.zoneCount + 1
            if stats.done >= stats.total then result.zonesDone = result.zonesDone + 1 end
        end
    end
    for _, continent in ipairs(list) do sort(continent.zones, sortZones) end
    sort(list, function(a, b) return a.name < b.name end)
    overview = result
    return result
end

local function notifyChanged()
    if changedPending then return end
    changedPending = true
    C_Timer.After(0.4, function()
        changedPending = false
        Events:Send("QS_ZONESTATS_CHANGED")
    end)
end

-- Bayat bölgeleri arka planda hesaplar (priorityMap önce). Bittiğinde QS_ZONESTATS_CHANGED gönderir.
function ZoneStats:Refresh(priorityMap)
    if refreshTask or not QS.ZoneIndex:IsReady() then return end
    local runGeneration = generation
    refreshTask = Runner:Enqueue(function()
        local maps = QS.ZoneIndex:GetMaps()
        if priorityMap then table.insert(maps, 1, priorityMap) end
        for _, mapID in ipairs(maps) do
            local cached = zones[mapID]
            if zoneKind(mapID) and (not cached or cached.gen ~= generation) then
                zones[mapID] = computeZone(mapID)
                overview = nil
            end
            Runner.Checkpoint()
        end
    end, {
        name = "ZoneStats:Refresh",
        onDone = function()
            refreshTask = nil
            overview = nil
            notifyChanged()
            if runGeneration ~= generation then ZoneStats:Refresh() end
        end,
        onError = function(err)
            refreshTask = nil
            geterrorhandler()("QuestScope ZoneStats başarısız: " .. tostring(err))
        end,
    })
end

function ZoneStats:IsBuilding()
    return refreshTask ~= nil
end

local debounce
function ZoneStats:Invalidate()
    generation = generation + 1
    if debounce then return end
    debounce = true
    C_Timer.After(1, function()
        debounce = false
        Events:Send("QS_ZONESTATS_STALE")
    end)
end

---------------------------------------------------------------------------
-- Harita pinleri ve görev veren NPC'ler
---------------------------------------------------------------------------
local MAX_PINS = 260

local function buildPins(mapID)
    local stats = ZoneStats:Get(mapID)
    local entry = { gen = generation, pins = {}, npcs = {}, mapID = mapID }
    if not stats then return entry end
    local points, npcIndex = QS.QuestPoints, {}

    local function project(point)
        return Geo.Project(point.uiMap, point.x, point.y, mapID, false)
    end

    -- Görev veren / teslim alan NPC kartı (avail = alınabilir görev, ready = teslime hazır görev)
    local function npcFor(point, x, y)
        local key = tostring(point.entityId or point.name)
        local npc = npcIndex[key]
        if not npc then
            npc = { id = point.entityId, name = point.name or "?", x = x, y = y, count = 0, avail = 0, ready = 0, quests = {} }
            npcIndex[key] = npc
            entry.npcs[#entry.npcs + 1] = npc
        end
        return npc
    end

    for _, quest in ipairs(stats.quests) do
        if #entry.pins >= MAX_PINS then break end
        local state = quest.state
        if state == "available" or state == "ready" or state == "active" then
            local record = points:Get(quest.id)
            if record then
                if state == "available" then
                    local taken = 0
                    for _, point in ipairs(record.starters) do
                        local x, y = project(point)
                        if x and taken < 3 then
                            taken = taken + 1
                            entry.pins[#entry.pins + 1] = { x = x, y = y, kind = "available", questID = quest.id, name = quest.name, npc = point.name }
                            local npc = npcFor(point, x, y)
                            npc.count = npc.count + 1
                            npc.avail = npc.avail + 1
                            npc.quests[#npc.quests + 1] = quest
                        end
                    end
                elseif state == "ready" then
                    for _, point in ipairs(record.finishers) do
                        local x, y = project(point)
                        if x then
                            entry.pins[#entry.pins + 1] = { x = x, y = y, kind = "ready", questID = quest.id, name = quest.name, npc = point.name }
                            local npc = npcFor(point, x, y)
                            npc.count = npc.count + 1
                            npc.ready = npc.ready + 1
                            npc.quests[#npc.quests + 1] = quest
                            break
                        end
                    end
                else
                    local taken = 0
                    for _, point in ipairs(record.targets) do
                        local x, y = project(point)
                        if x and taken < 6 then
                            taken = taken + 1
                            entry.pins[#entry.pins + 1] = { x = x, y = y, kind = "target", questID = quest.id, name = quest.name, npc = point.name }
                        end
                    end
                end
            end
        end
        pace()
    end
    sort(entry.npcs, function(a, b)
        if a.count ~= b.count then return a.count > b.count end
        return a.name < b.name
    end)
    return entry
end

-- Önbellekteki girdiyi (bayat olabilir) hemen döndürür; güncel değilse arka planda yeniler ve callback(entry) çağırır.
function ZoneStats:GetPins(mapID, callback)
    local entry = pinCache[mapID]
    if (not entry or entry.gen ~= generation) and not pinTasks[mapID] and QS.QuestPoints and Adapter:IsReady() then
        pinTasks[mapID] = Runner:Enqueue(function() return buildPins(mapID) end, {
            name = "ZoneStats:Pins",
            onDone = function(built)
                pinTasks[mapID] = nil
                if built then
                    pinCache[mapID] = built
                    if callback then callback(built) end
                end
            end,
            onError = function(err)
                pinTasks[mapID] = nil
                geterrorhandler()("QuestScope ZoneStats pinleri başarısız: " .. tostring(err))
            end,
        })
    end
    return entry
end

-- Bir görevin bu bölgedeki odak noktası: teslim hazırsa teslim, sürüyorsa hedef, değilse veren.
function ZoneStats:GetQuestPoint(mapID, questID)
    local record = QS.QuestPoints and QS.QuestPoints:Get(questID)
    if not record then return nil end
    local list
    if inLog(questID) then
        list = readyToTurnIn(questID) and record.finishers or record.targets
        if #list == 0 then list = record.finishers end
    else
        list = record.starters
    end
    for _, point in ipairs(list) do
        local x, y = Geo.Project(point.uiMap, point.x, point.y, mapID, false)
        if x then return x, y end
    end
    return nil
end

---------------------------------------------------------------------------
-- Sıradaki durak
---------------------------------------------------------------------------
-- { questID, name, state, fromPlan } veya nil
function ZoneStats:GetNextStop(mapID)
    local stats = self:Get(mapID)
    if not stats then return nil end
    local byID = {}
    for _, quest in ipairs(stats.quests) do byID[quest.id] = quest end

    local chronicle = QS.Chronicle
    if chronicle and chronicle.enabled then
        local plan = chronicle:GetPlan()
        local current = plan and plan.zoneMap == mapID and chronicle:GetCurrentStep()
        local goal = current and current.goals and current.goals[1]
        if goal then
            local quest = byID[goal.questID]
            return { questID = goal.questID, name = goal.title or (quest and quest.name) or tostring(goal.questID),
                     state = quest and quest.state or "available", fromPlan = true }
        end
    end

    local focused = C_SuperTrack and C_SuperTrack.GetSuperTrackedQuestID and C_SuperTrack.GetSuperTrackedQuestID()
    if focused and byID[focused] then
        local quest = byID[focused]
        return { questID = quest.id, name = quest.name, state = quest.state }
    end

    local best
    local rank = { ready = 1, active = 2, available = 3 }
    for _, quest in ipairs(stats.quests) do
        local r = rank[quest.state]
        if r then
            local better = not best
            if best then
                local br = rank[best.state]
                if r ~= br then
                    better = r < br
                else
                    local ql, bl = quest.required or 0, best.required or 0
                    better = ql < bl or (ql == bl and quest.id < best.id)
                end
            end
            if better then best = quest end
        end
    end
    if best then return { questID = best.id, name = best.name, state = best.state } end
    return nil
end

---------------------------------------------------------------------------
-- Zincirler (ChainDatabase)
---------------------------------------------------------------------------
-- { { chainID, name, size, completed, finished, rootID, sortLevel }... }, bitenSayısı. Zincir verisi hazır değilse nil.
function ZoneStats:GetChains(mapID)
    local chainDB = QS.ChainDB
    local stats = self:Get(mapID)
    if not (stats and chainDB and chainDB:IsReady()) then return nil end
    local seen, list, finished = {}, {}, 0
    for _, quest in ipairs(stats.quests) do
        local chainID = chainDB:GetChainID(quest.id)
        if chainID and not seen[chainID] then
            seen[chainID] = true
            local chain = chainDB:GetChain(chainID)
            local summary = chainDB:GetChainSummary(chainID)
            if chain then
                local rootID = chain.roots[1] or chain.members[1]
                local done = 0
                if summary then
                    done = summary.completed
                else
                    for _, memberID in ipairs(chain.members) do
                        if chainDB:IsQuestCompleted(memberID) then done = done + 1 end
                    end
                end
                local entry = {
                    chainID = chainID, rootID = rootID, size = chain.size, completed = done,
                    finished = done >= chain.size, sortLevel = chain.minLevel or 0,
                    name = Adapter:GetQuestName(rootID) or tostring(rootID),
                }
                if entry.finished then finished = finished + 1 end
                list[#list + 1] = entry
            end
        end
    end
    sort(list, function(a, b)
        local ra = a.finished and 3 or (a.completed > 0 and 1 or 2)
        local rb = b.finished and 3 or (b.completed > 0 and 1 or 2)
        if ra ~= rb then return ra < rb end
        if a.sortLevel ~= b.sortLevel then return a.sortLevel < b.sortLevel end
        return a.chainID < b.chainID
    end)
    return list, finished
end

---------------------------------------------------------------------------
-- Ödüller (görev günlüğünden bir kez okunur, ayarlarda saklanır)
---------------------------------------------------------------------------
local function rewardLog()
    local atlas = QS.db and QS.db.settings and QS.db.settings.atlas
    if not atlas then return nil end
    atlas.rewardLog = atlas.rewardLog or {}
    return atlas.rewardLog
end

local function itemIDFromLink(link)
    if type(link) ~= "string" then return nil end
    return tonumber(link:match("item:(%d+)"))
end

local function readRewards(questID)
    if InCombatLockdown() then return nil end
    local previous
    if C_QuestLog.GetSelectedQuest then
        previous = C_QuestLog.GetSelectedQuest()
    elseif GetQuestLogSelection then
        previous = GetQuestLogSelection()
    end

    local selected = false
    if C_QuestLog.SetSelectedQuest then
        selected = pcall(C_QuestLog.SetSelectedQuest, questID)
    elseif SelectQuestLogEntry and C_QuestLog.GetLogIndexForQuestID then
        local logIndex = C_QuestLog.GetLogIndexForQuestID(questID)
        selected = logIndex ~= nil and pcall(SelectQuestLogEntry, logIndex)
    end
    if not selected then return nil end

    local items = {}
    local function collect(countFunc, infoFunc, linkKind, choice)
        if not (countFunc and infoFunc) then return end
        local okCount, count = pcall(countFunc)
        if not okCount or type(count) ~= "number" then return end
        for index = 1, count do
            local ok, name, icon, amount, quality, usable, itemID = pcall(infoFunc, index)
            if ok and type(name) == "string" and not issecret(name) then
                if not itemID and GetQuestLogItemLink then
                    local okLink, link = pcall(GetQuestLogItemLink, linkKind, index)
                    if okLink then itemID = itemIDFromLink(link) end
                end
                items[#items + 1] = {
                    id = itemID, name = name, icon = icon, count = amount or 1,
                    quality = quality or 1, usable = usable ~= false, choice = choice,
                }
            end
        end
    end
    collect(GetNumQuestLogRewards, GetQuestLogRewardInfo, "reward", false)
    collect(GetNumQuestLogChoices, GetQuestLogChoiceInfo, "choice", true)

    if previous then
        if C_QuestLog.SetSelectedQuest and C_QuestLog.GetSelectedQuest then
            pcall(C_QuestLog.SetSelectedQuest, previous)
        elseif SelectQuestLogEntry then
            pcall(SelectQuestLogEntry, previous)
        end
    end
    return items
end

ZoneStats.suppressUntil = 0

-- Günlükteki henüz taranmamış görevlerin ödüllerini okur; yeni kayıt eklendiyse true.
function ZoneStats:ScanRewards(mapID)
    local log, stats = rewardLog(), self:Get(mapID)
    if not (log and stats) then return false end
    local added = false
    for _, quest in ipairs(stats.quests) do
        if (quest.state == "ready" or quest.state == "active") and not log[quest.id] then
            ZoneStats.suppressUntil = GetTime() + 0.6 -- seçim değişimi QUEST_LOG_UPDATE üretir; yok say
            local items = readRewards(quest.id)
            if items then
                log[quest.id] = { map = mapID, name = quest.name, items = items }
                added = true
            end
        end
    end
    return added
end

-- sekme: "upgrades" | "all" | "done". { { item, questID, questName, tag, done }... }
local SLOT_FOR = {
    INVTYPE_HEAD = { 1 }, INVTYPE_NECK = { 2 }, INVTYPE_SHOULDER = { 3 }, INVTYPE_BODY = { 4 },
    INVTYPE_CHEST = { 5 }, INVTYPE_ROBE = { 5 }, INVTYPE_WAIST = { 6 }, INVTYPE_LEGS = { 7 },
    INVTYPE_FEET = { 8 }, INVTYPE_WRIST = { 9 }, INVTYPE_HAND = { 10 }, INVTYPE_FINGER = { 11, 12 },
    INVTYPE_TRINKET = { 13, 14 }, INVTYPE_CLOAK = { 15 }, INVTYPE_WEAPON = { 16, 17 },
    INVTYPE_2HWEAPON = { 16 }, INVTYPE_WEAPONMAINHAND = { 16 }, INVTYPE_SHIELD = { 17 },
    INVTYPE_WEAPONOFFHAND = { 17 }, INVTYPE_HOLDABLE = { 17 }, INVTYPE_RANGED = { 18 },
    INVTYPE_RANGEDRIGHT = { 18 }, INVTYPE_THROWN = { 18 }, INVTYPE_RELIC = { 18 },
}

-- "empty" | { ilvlGain } | nil; ikinci dönüş: eşya bilgisi yüklü mü
local function upgradeInfo(itemID)
    if not itemID then return nil, false end
    local _, _, _, itemLevel, minLevel, _, _, _, equipLoc = GetItemInfo(itemID)
    if not itemLevel then
        if C_Item and C_Item.RequestLoadItemDataByID then C_Item.RequestLoadItemDataByID(itemID) end
        return nil, false
    end
    local slots = SLOT_FOR[equipLoc]
    if not slots then return nil, true end
    if type(minLevel) == "number" and minLevel > (UnitLevel("player") or 1) then return nil, true end

    local bestGain, empty = nil, false
    for _, slot in ipairs(slots) do
        local link = GetInventoryItemLink("player", slot)
        if not link then
            empty = true
        else
            local _, _, _, equippedLevel = GetItemInfo(link)
            if equippedLevel and itemLevel > equippedLevel then
                local gain = itemLevel - equippedLevel
                if not bestGain or gain > bestGain then bestGain = gain end
            end
        end
    end
    if empty then return "empty", true end
    return bestGain, true
end

function ZoneStats:GetRewards(mapID, tab)
    local log, stats = rewardLog(), self:Get(mapID)
    local out = {}
    if not (log and stats) then return out end
    for _, quest in ipairs(stats.quests) do
        local record = log[quest.id]
        if record then
            local done = quest.state == "done"
            if (tab == "done") == done or (tab == "all" and not done) then
                for _, item in ipairs(record.items) do
                    local gain, loaded = upgradeInfo(item.id)
                    local tag
                    if item.usable ~= false and gain == "empty" then
                        tag = "empty"
                    elseif item.usable ~= false and type(gain) == "number" then
                        tag = gain
                    end
                    if tab ~= "upgrades" or (tag and not done) then
                        out[#out + 1] = { item = item, questID = quest.id, questName = quest.name, tag = tag, done = done, loaded = loaded }
                    end
                end
            end
        end
    end
    sort(out, function(a, b)
        local ta, tb = a.tag and 0 or 1, b.tag and 0 or 1
        if ta ~= tb then return ta < tb end
        if a.item.quality ~= b.item.quality then return a.item.quality > b.item.quality end
        return a.item.name < b.item.name
    end)
    return out
end

---------------------------------------------------------------------------
-- Olaylar
---------------------------------------------------------------------------
function ZoneStats:OnQuestEvent()
    if GetTime() < ZoneStats.suppressUntil then return end
    self:Invalidate()
end

function ZoneStats:OnItemInfo()
    Events:Send("QS_ZONESTATS_ITEMS")
end

function ZoneStats:OnZoneIndexReady()
    self:Invalidate()
    self:Refresh()
end

Events:Subscribe("QUEST_LOG_UPDATE", ZoneStats, "OnQuestEvent")
Events:Subscribe("QUEST_TURNED_IN", ZoneStats, "OnQuestEvent")
Events:Subscribe("PLAYER_LEVEL_UP", ZoneStats, "OnQuestEvent")
Events:Subscribe("QS_CHAINDB_UPDATED", ZoneStats, "OnQuestEvent")
Events:Subscribe("GET_ITEM_INFO_RECEIVED", ZoneStats, "OnItemInfo")
Events:Subscribe("QS_ZONEINDEX_READY", ZoneStats, "OnZoneIndexReady")
