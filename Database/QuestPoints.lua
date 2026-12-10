local addonName, QS = ...

local type, pairs, ipairs = type, pairs, ipairs

--[[
    Görev koordinatlarının harita (uiMapID) tabanlı önbelleği.

    QuestieAdapter:GetQuestSpawns çıktısını (AreaID + yüzde koordinat) uiMapID + normalize (0..1)
    noktalarına çevirir. MapCanvas ve WaypointArrow ortak kullanır; hiçbir statik veri içermez.

    Kayıt: { questID, starters = {nokta...}, finishers = {nokta...}, targets = {nokta...} }
    Nokta: { uiMap, x, y, kind = "starter"|"finisher"|"target", name, entityId }
]]

local QuestPoints = {}
QS.QuestPoints = QuestPoints

local MAX_POINTS_PER_ENTITY = 40

local cache = {}

local function collect(entities, kind, out, isNpc)
    local adapter = QS.QuestieAdapter
    for _, entity in ipairs(entities) do
        local count = 0
        for areaId, points in pairs(entity.spawns) do
            local uiMap = adapter:GetUiMapIdForArea(areaId)
            if uiMap then
                for _, point in ipairs(points) do
                    if count >= MAX_POINTS_PER_ENTITY then break end
                    if type(point.x) == "number" and type(point.y) == "number" and point.x >= 0 and point.y >= 0 then
                        count = count + 1
                        out[#out + 1] = {
                            uiMap = uiMap, x = point.x / 100, y = point.y / 100,
                            kind = kind, name = entity.name, entityId = entity.id, npc = isNpc or nil,
                        }
                    end
                end
            end
        end
    end
end

local function build(questID)
    local adapter = QS.QuestieAdapter
    if not adapter or not adapter:IsReady() then return nil end
    local spawns = adapter:GetQuestSpawns(questID)
    if not spawns then return nil end

    local record = { questID = questID, starters = {}, finishers = {}, targets = {} }
    collect(spawns.starters.npcs, "starter", record.starters, true)
    collect(spawns.starters.objects, "starter", record.starters)
    collect(spawns.finishers.npcs, "finisher", record.finishers, true)
    collect(spawns.finishers.objects, "finisher", record.finishers)
    collect(spawns.targets.npcs, "target", record.targets, true)
    collect(spawns.targets.objects, "target", record.targets)

    if spawns.trigger then
        collect({ { id = 0, name = spawns.trigger.text, spawns = spawns.trigger.spawns } }, "target", record.targets)
    end
    return record
end

-- Kaydı döndürür (önbellekli). Veri katmanı hazır değilse veya görev bilinmiyorsa nil.
function QuestPoints:Get(questID)
    local cached = cache[questID]
    if cached ~= nil then return cached or nil end
    local record = build(questID)
    if QS.QuestieAdapter:IsReady() then
        cache[questID] = record or false
    end
    return record
end

-- Birçok görevi CoroutineRunner ile (kare başına 0.45 ms) önbelleğe alır.
function QuestPoints:PrecomputeAsync(questIDs, onDone)
    return QS.Runner:Enqueue(function()
        for index = 1, #questIDs do
            QuestPoints:Get(questIDs[index])
            QS.Runner.Checkpoint()
        end
        return #questIDs
    end, { name = "QuestPoints:Precompute", onDone = onDone })
end

function QuestPoints:Invalidate()
    for questID in pairs(cache) do cache[questID] = nil end
end

-- Bir kaydın tüm noktalarını (kind filtresiyle) tek listede verir.
function QuestPoints:Collect(record, ...)
    local out = {}
    for index = 1, select("#", ...) do
        local list = record[select(index, ...)]
        if list then
            for _, point in ipairs(list) do out[#out + 1] = point end
        end
    end
    return out
end

function QuestPoints:OnQuestieReady()
    self:Invalidate()
end

QS.Events:Subscribe("QS_QUESTIE_READY", QuestPoints, "OnQuestieReady")
