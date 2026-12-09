local addonName, QS = ...

local pairs, ipairs, tostring = pairs, ipairs, tostring

--[[
    Bölge -> görev dizini (uiMapID bazlı).

    QuestieDB'deki her görevin bölgesini (zoneOrSort = AreaID) okuyup uiMapID'ye çevirir ve
    CoroutineRunner görevi olarak (kare başına 0.45 ms) bir dizin kurar. Planlayıcı ve Atlas kullanır.
    Hiçbir statik veri içermez; dizin her oturumda QuestieDB'den yeniden üretilir.

    Dahili mesajlar: QS_ZONEINDEX_READY (görev sayısı)
]]

local ZoneIndex = {}
QS.ZoneIndex = ZoneIndex

local EMPTY = QS.QuestieAdapter.EMPTY
local byMap = {}
local built = false
local task

local ticks = 0
local function step()
    ticks = ticks + 1
    if ticks >= 16 then
        ticks = 0
        QS.Runner.Checkpoint()
    end
end

function ZoneIndex:IsReady()
    return built
end

function ZoneIndex:IsBuilding()
    return task ~= nil
end

-- Haritadaki (bölge düzeyi) görev kimlikleri. DEĞİŞTİRMEYİN.
function ZoneIndex:GetQuests(uiMapID)
    return byMap[uiMapID] or EMPTY
end

-- Dizinde görevi olan tüm harita kimlikleri (artan sırada).
function ZoneIndex:GetMaps()
    local out = {}
    for uiMapID in pairs(byMap) do out[#out + 1] = uiMapID end
    table.sort(out)
    return out
end

function ZoneIndex:Build()
    local adapter = QS.QuestieAdapter
    if not adapter:IsReady() then return false end
    if task then QS.Runner:Cancel(task) end
    built = false

    task = QS.Runner:Enqueue(function()
        local ids = adapter:GetAllQuestIDs()
        if not ids then return nil, 0 end
        local map, total = {}, 0
        for index = 1, #ids do
            local questID = ids[index]
            local area = adapter:GetQuestZone(questID)
            if area then
                local uiMap = adapter:GetUiMapIdForArea(area)
                if uiMap then
                    local list = map[uiMap]
                    if not list then
                        list = {}
                        map[uiMap] = list
                    end
                    list[#list + 1] = questID
                    total = total + 1
                end
            end
            step()
        end
        return map, total
    end, {
        name = "ZoneIndex:Build",
        budget = 5, -- tek seferlik büyük dizin: açılışta hızlı bitsin
        onDone = function(map, total)
            task = nil
            if not map then return end
            byMap = map
            built = true
            QS:Debug("ZoneIndex: %d görev bölgelere dizinlendi.", total)
            QS.Events:Send("QS_ZONEINDEX_READY", total)
        end,
        onError = function(err)
            task = nil
            geterrorhandler()("QuestScope ZoneIndex dizinleme başarısız: " .. tostring(err))
        end,
    })
    return true
end

function ZoneIndex:OnQuestieReady()
    self:Build()
end

QS.Events:Subscribe("QS_QUESTIE_READY", ZoneIndex, "OnQuestieReady")
