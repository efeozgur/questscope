local addonName, QS = ...

local type, pairs, ipairs, pcall, tostring = type, pairs, ipairs, pcall, tostring
local floor, max, min = math.floor, math.max, math.min
local format, lower = string.format, string.lower
local sort = table.sort
local L, UI, Events, Geo = QS.L, QS.UI, QS.Events, QS.Geo
local Runner = QS.Runner

--[[
    Zindan Kontrolü (modül "DungeonCheck").

    * Oyuncu bir zindan girişine (QuestieDB zindan giriş koordinatları) yaklaşınca, o zindanın görevlerini
      (QuestieAdapter + ZoneIndex) görev günlüğüyle karşılaştırır.
    * Alınabilir (ırk/sınıf/seviye/önkoşul uygun) ama günlükte olmayan ve tamamlanmamış zindan görevleri
      için uyarı penceresi açar; başlatan NPC ve bölge gösterilir, "Yönlendir" okla ilk eksik göreve gider.
    * Aynı zindan için uyarı aralığı vardır (varsayılan 10 dk); zindanın içindeyken ve savaşta uyarmaz.
    * Hesap CoroutineRunner görevidir (kare başına 0.45 ms).
]]

local Dungeon = QS:RegisterModule("DungeonCheck", {})
QS.DungeonCheck = Dungeon

local TICK_SECONDS = 1.5
local MAX_LISTED = 7

local function cfg()
    return QS.db and QS.db.settings and QS.db.settings.dungeonCheck
end

local issecret = issecretvalue or function() return false end

local function isCompleted(questID)
    return C_QuestLog.IsQuestFlaggedCompleted and C_QuestLog.IsQuestFlaggedCompleted(questID) or false
end

local function inLog(questID)
    return C_QuestLog.GetLogIndexForQuestID and C_QuestLog.GetLogIndexForQuestID(questID) ~= nil
end

---------------------------------------------------------------------------
-- Giriş verisi (QuestieDB destek verisinden, tembel)
---------------------------------------------------------------------------
local entrances -- { { areaId, name, alternatives, points = { {uiMap, x, y} } } }

local function loadEntrances()
    if entrances then return entrances end
    local adapter = QS.QuestieAdapter
    if not adapter:IsReady() then return nil end
    entrances = {}
    for _, dungeon in ipairs(adapter:GetDungeonEntrances()) do
        local points = {}
        for _, location in ipairs(dungeon.locations) do
            local uiMap = adapter:GetUiMapIdForArea(location[1])
            if uiMap and type(location[2]) == "number" and type(location[3]) == "number" then
                points[#points + 1] = { uiMap = uiMap, x = location[2] / 100, y = location[3] / 100 }
            end
        end
        if #points > 0 then
            entrances[#entrances + 1] = {
                areaId = dungeon.areaId, name = dungeon.name or tostring(dungeon.areaId),
                alternatives = dungeon.alternatives, points = points,
            }
        end
    end
    return entrances
end

-- Oyuncuya yarıçap içindeki en yakın giriş: dungeon, mesafe
local function nearestEntrance(radius)
    local list = loadEntrances()
    if not list then return nil end
    local best, bestDistance
    for _, dungeon in ipairs(list) do
        for _, point in ipairs(dungeon.points) do
            local _, dist = Geo.Vector(point.uiMap, point.x, point.y)
            if dist and dist <= radius and (not bestDistance or dist < bestDistance) then
                best, bestDistance = dungeon, dist
            end
        end
    end
    return best, bestDistance
end

---------------------------------------------------------------------------
-- Karşılaştırma (CoroutineRunner görevi)
---------------------------------------------------------------------------
local ticks = 0
local function step()
    ticks = ticks + 1
    if ticks >= 8 then
        ticks = 0
        Runner.Checkpoint()
    end
end

local function dungeonQuestIDs(dungeon)
    local adapter = QS.QuestieAdapter
    local maps, seenMap = {}, {}
    local function addArea(areaId)
        local uiMap = adapter:GetUiMapIdForArea(areaId)
        if uiMap and not seenMap[uiMap] then
            seenMap[uiMap] = true
            maps[#maps + 1] = uiMap
        end
    end
    addArea(dungeon.areaId)
    for _, areaId in ipairs(dungeon.alternatives) do addArea(areaId) end

    local ids, seen = {}, {}
    for _, uiMap in ipairs(maps) do
        for _, questID in ipairs(QS.ZoneIndex:GetQuests(uiMap)) do
            if not seen[questID] then
                seen[questID] = true
                ids[#ids + 1] = questID
            end
        end
    end
    return ids
end

-- Dönüş: { missing = { {id, name, level, requiredLevel, npc, zone, map, x, y} }, logged = n, total = n }
local function compare(dungeon)
    local adapter, points = QS.QuestieAdapter, QS.QuestPoints
    local playerLevel = UnitLevel("player") or 1
    local missing, logged, total = {}, 0, 0

    for _, questID in ipairs(dungeonQuestIDs(dungeon)) do
        if not isCompleted(questID) then
            local info = adapter:GetQuestPlanInfo(questID)
            if info and not info.repeatable
                and adapter:MatchesPlayer(info.races, info.classes)
                and not (type(info.maxLevel) == "number" and info.maxLevel > 0 and playerLevel > info.maxLevel) then
                total = total + 1
                if inLog(questID) then
                    logged = logged + 1
                else
                    local state = QS.ChainDB:GetQuestState(questID)
                    local requiredLevel = max(1, info.requiredLevel or 1)
                    local pickable = (state == nil or state == "available") and requiredLevel <= playerLevel + 1
                    if pickable then
                        local record = points:Get(questID)
                        local starter = record and record.starters[1]
                        missing[#missing + 1] = {
                            id = questID, name = info.name or tostring(questID), level = info.level,
                            requiredLevel = requiredLevel,
                            npc = starter and starter.name, map = starter and starter.uiMap,
                            x = starter and starter.x, y = starter and starter.y,
                            zone = starter and Geo.MapName(starter.uiMap),
                        }
                    end
                end
            end
        end
        step()
    end
    sort(missing, function(a, b)
        if a.requiredLevel ~= b.requiredLevel then return a.requiredLevel < b.requiredLevel end
        return a.id < b.id
    end)
    return { missing = missing, logged = logged, total = total }
end

---------------------------------------------------------------------------
-- Uyarı banner'ı: ekranın üst-orta kısmı, altın kenarlıklı, kapanabilir
---------------------------------------------------------------------------
local alert, alertLines, alertTitle, alertCount, alertMore, alertShowButton, alertArrowButton
local alertGeneration = 0
local lastResult, lastDungeon

local BANNER_BACKDROP = {
    bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background-Dark",
    edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Gold-Border",
    tile = true, tileSize = 32, edgeSize = 32,
    insets = { left = 11, right = 12, top = 12, bottom = 11 },
}

-- İlk eksik görevi Atlas'ta (zincirdeyse) veya haritada gösterir
local function showFirstMissing()
    local first = lastResult and lastResult.missing[1]
    if not first then return end

    local atlas = QS:GetModule("Atlas")
    if atlas and atlas.enabled and QS.ChainDB and QS.ChainDB:GetChainID(first.id) and atlas:ShowQuest(first.id) then
        return
    end
    if not first.map then
        QS:Print(L["Bu görev için hedef bulunamadı."])
        return
    end
    if InCombatLockdown() then return end
    if OpenWorldMap then
        pcall(OpenWorldMap, first.map)
    elseif _G.WorldMapFrame then
        pcall(ShowUIPanel, _G.WorldMapFrame)
        if _G.WorldMapFrame.SetMapID then pcall(_G.WorldMapFrame.SetMapID, _G.WorldMapFrame, first.map) end
    end
end

local function buildAlert()
    alert = CreateFrame("Frame", "QuestScopeDungeonAlert", UIParent)
    alert:SetSize(480, 160)
    alert:SetPoint("TOP", UIParent, "TOP", 0, -90)
    alert:SetFrameStrata("FULLSCREEN_DIALOG")
    alert:SetClampedToScreen(true)
    alert:EnableMouse(true)
    UI.SetBackdrop(alert, { backdrop = BANNER_BACKDROP, bg = { 1, 1, 1, 1 }, border = { 1, 1, 1, 1 } })

    -- Kapat (X): Blizzard düğmesi, yoksa şablon düğmesi
    local ok, close = pcall(CreateFrame, "Button", nil, alert, "UIPanelCloseButton")
    if not (ok and close) then close = CreateFrame("Button", nil, alert, "QuestScopeCloseButtonTemplate") end
    close:SetPoint("TOPRIGHT", alert, "TOPRIGHT", -6, -6)
    close:SetScript("OnClick", function() alert:Hide() end)

    -- Zindan adı ve eksik görev sayısı
    alertTitle = UI:CreateFontString(alert, "", "title", "GameFontNormalLarge")
    alertTitle:SetPoint("TOPLEFT", alert, "TOPLEFT", 24, -20)
    alertTitle:SetPoint("TOPRIGHT", alert, "TOPRIGHT", -44, -20)
    alertTitle:SetWordWrap(false)
    alertCount = UI:CreateFontString(alert, "", "body", "GameFontHighlight")
    alertCount:SetPoint("TOPLEFT", alertTitle, "BOTTOMLEFT", 0, -4)
    alertCount:SetTextColor(1, 0.5, 0.35)

    alertLines = {}

    alertShowButton = CreateFrame("Button", nil, alert, "QuestScopeChoiceTemplate")
    alertShowButton:SetSize(210, 24)
    alertShowButton:SetLabel(L["Atlas'ta / Haritada Göster"])
    alertShowButton:SetPoint("BOTTOMLEFT", alert, "BOTTOMLEFT", 24, 18)
    alertShowButton.OnSelect = showFirstMissing

    alertArrowButton = CreateFrame("Button", nil, alert, "QuestScopeChoiceTemplate")
    alertArrowButton:SetSize(120, 24)
    alertArrowButton:SetLabel(L["Yönlendir"])
    alertArrowButton:SetPoint("LEFT", alertShowButton, "RIGHT", 8, 0)
    alertArrowButton.OnSelect = function()
        local first = lastResult and lastResult.missing[1]
        local arrow = QS:GetModule("WaypointArrow")
        if first and first.map and arrow and arrow.enabled then
            arrow:SetTarget({ mapID = first.map, x = first.x, y = first.y, label = first.name, questID = first.id }, "manual")
        else
            QS:Print(L["Bu görev için hedef bulunamadı."])
        end
    end
    alert:Hide()
end

local function showAlert(dungeon, result)
    if not alert then buildAlert() end
    lastResult, lastDungeon = result, dungeon
    local rpg = QS.db.settings.rpgMode == true

    alertTitle:SetText(dungeon.name)
    alertCount:SetText(format(L["Eksik zindan görevi: %d"], #result.missing))

    -- Eksik görevlerin başlıkları (seviye + ad + başlatan NPC)
    local y = 60
    local shown = min(#result.missing, MAX_LISTED)
    for index = 1, shown do
        local quest = result.missing[index]
        local line = alertLines[index]
        if not line then
            line = UI:CreateFontString(alert, "", "body", "GameFontHighlightSmall")
            line:SetWordWrap(false)
            alertLines[index] = line
        end
        local text = quest.name
        if not rpg and quest.level and quest.level > 0 then text = format("[%d] %s", quest.level, text) end
        if quest.npc then text = text .. "  |cff999999- " .. quest.npc .. (quest.zone and (", " .. quest.zone) or "") .. "|r" end
        line:ClearAllPoints()
        line:SetPoint("TOPLEFT", alert, "TOPLEFT", 28, -y)
        line:SetPoint("TOPRIGHT", alert, "TOPRIGHT", -28, -y)
        line:SetText(text)
        line:Show()
        y = y + 16
    end
    for index = shown + 1, #alertLines do alertLines[index]:Hide() end
    if #result.missing > shown then
        if not alertMore then alertMore = UI:CreateFontString(alert, "", "muted", "GameFontDisableSmall") end
        alertMore:ClearAllPoints()
        alertMore:SetPoint("TOPLEFT", alert, "TOPLEFT", 28, -y)
        alertMore:SetText(format(L["+%d daha"], #result.missing - shown))
        alertMore:Show()
        y = y + 16
    elseif alertMore then
        alertMore:Hide()
    end

    alert:SetHeight(y + 64)
    alert:Show()

    alertGeneration = alertGeneration + 1
    local generation = alertGeneration
    C_Timer.After(40, function()
        if generation == alertGeneration and alert and alert:IsShown() then alert:Hide() end
    end)
end

---------------------------------------------------------------------------
-- Tetikleme
---------------------------------------------------------------------------
local alerted = {}   -- areaId -> son uyarı zamanı
local checking = false
local tickFrame, elapsedSince = nil, 0

local function runCheck(dungeon, force)
    if checking then return end
    checking = true
    Runner:Enqueue(function()
        return compare(dungeon)
    end, {
        name = "DungeonCheck:Compare",
        onDone = function(result)
            checking = false
            if not Dungeon.enabled or not result then return end
            if #result.missing == 0 then
                if force then
                    QS:Print(L["%s: eksik görev yok (günlükte %d/%d)."], dungeon.name, result.logged, result.total)
                end
                return
            end
            alerted[dungeon.areaId] = GetTime()
            QS:Print(L["%s yakınında %d eksik zindan görevi var."], dungeon.name, #result.missing)
            showAlert(dungeon, result)
        end,
        onError = function(err)
            checking = false
            geterrorhandler()("QuestScope DungeonCheck başarısız: " .. tostring(err))
        end,
    })
end

local function onTick()
    if checking or InCombatLockdown() then return end
    if IsInInstance and IsInInstance() then return end
    if UnitIsDeadOrGhost and UnitIsDeadOrGhost("player") then return end
    if not (QS.QuestieAdapter:IsReady() and QS.ZoneIndex:IsReady()) then return end

    local c = cfg()
    local dungeon = nearestEntrance(c.radius or 150)
    if not dungeon then return end
    local last = alerted[dungeon.areaId]
    if last and GetTime() - last < (c.cooldown or 600) then return end
    runCheck(dungeon, false)
end

function Dungeon:OnEnable()
    tickFrame = tickFrame or CreateFrame("Frame")
    elapsedSince = 0
    tickFrame:SetScript("OnUpdate", function(_, elapsed)
        elapsedSince = elapsedSince + elapsed
        if elapsedSince < TICK_SECONDS then return end
        elapsedSince = 0
        onTick()
    end)
end

function Dungeon:OnDisable()
    if tickFrame then tickFrame:SetScript("OnUpdate", nil) end
    if alert then alert:Hide() end
end

QS.SlashCommands.dungeoncheck = function(rest)
    rest = lower(rest or "")
    if not Dungeon.enabled then
        QS:Print(L["DungeonCheck modülü kapalı. Açmak için /qs enable dungeoncheck"])
        return
    end
    if rest == "reset" then
        for areaId in pairs(alerted) do alerted[areaId] = nil end
        QS:Print(L["Zindan uyarı bekleme süreleri sıfırlandı."])
        return
    end
    if not (QS.QuestieAdapter:IsReady() and QS.ZoneIndex:IsReady()) then
        QS:Print(L["QuestieDB / bölge dizini hazır değil."])
        return
    end
    local dungeon = nearestEntrance(max(cfg().radius or 150, 400))
    if not dungeon then
        QS:Print(L["Yakında zindan girişi yok."])
        return
    end
    runCheck(dungeon, true)
end
QS.SlashCommands.dungeon = QS.SlashCommands.dungeoncheck
