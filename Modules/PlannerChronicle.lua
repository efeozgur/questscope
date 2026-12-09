local addonName, QS = ...

local type, pairs, ipairs, pcall, tostring, tonumber, next = type, pairs, ipairs, pcall, tostring, tonumber, next
local floor, ceil, max, min, sqrt = math.floor, math.ceil, math.max, math.min, math.sqrt
local format, lower = string.format, string.lower
local sort, concat = table.sort, table.concat
local wipe = wipe
local L, UI, Events, Geo = QS.L, QS.UI, QS.Events, QS.Geo
local Runner = QS.Runner

--[[
    Chronicle planlayıcı (modül "Chronicle").

    * Bulunulan bölgenin görevlerini (ZoneIndex) seviye aralıklarına (band) böler; her aralıkta
      "al -> yap -> teslim et" görevlerini önkoşul sırasına uyarak, en yakın komşu sezgisiyle (konuma göre) dizer.
      Yakın görevler tek adımda birleştirilir (Zygor tarzı adım + hedef listesi).
    * Oyuncu görev aldıkça/teslim ettikçe adımlar otomatik ilerler; teslim, seviye atlama ve bölge değişiminde
      plan yeniden hesaplanır.
    * Irk, sınıf, azami seviye, özel (exclusive) görev, eksik önkoşul, gri görev ve konumsuz görevler
      gerekçesiyle "Hariç tutulanlar" listesinde gösterilir.
    * ShortestPathForever yüklüyse (ShortestPathForever.API) güncel adım ve sonraki iki adım NavigateRoute ile
      yürüyüş/uçuş/tekne rotası olarak verilir; adım "held" durağıdır, tamamlanmayı Chronicle belirler.
    * Ağır döngüler CoroutineRunner görevidir (kare başına 0.45 ms).

    Uyumluluk API'si (Zygor tarzı adım kaynağı): QS.Chronicle / _G.QuestScopeAPI.Chronicle
        GetCurrentStep(), GetStep(i), GetStepCount(), NextStep(), PrevStep(), SkipStep(), RegisterCallback(fn)
    Dahili mesaj: QS_CHRONICLE_UPDATED, QS_CHRONICLE_STEP (adım)
]]

local Chronicle = QS:RegisterModule("Chronicle", {})
QS.Chronicle = Chronicle

local EMPTY = QS.QuestieAdapter.EMPTY
local MERGE_YARDS = 45
local MAX_POINTS = 8
local issecret = issecretvalue or function() return false end

local function cfg()
    return QS.db and QS.db.settings and QS.db.settings.chronicle
end

local ticks = 0
local function step()
    ticks = ticks + 1
    if ticks >= 8 then
        ticks = 0
        Runner.Checkpoint()
    end
end

local function isCompleted(questID)
    return C_QuestLog.IsQuestFlaggedCompleted and C_QuestLog.IsQuestFlaggedCompleted(questID) or false
end

local function inLog(questID)
    return C_QuestLog.GetLogIndexForQuestID and C_QuestLog.GetLogIndexForQuestID(questID) ~= nil
end

local function isReady(questID)
    if C_QuestLog.ReadyForTurnIn then return C_QuestLog.ReadyForTurnIn(questID) and true or false end
    return C_QuestLog.IsComplete and C_QuestLog.IsComplete(questID) and true or false
end

---------------------------------------------------------------------------
-- ShortestPathForever köprüsü (yalnızca açık API: ShortestPathForever.API)
---------------------------------------------------------------------------
local SPF = { OWNER = "QuestScopeChronicle", sentKey = nil, live = false, owed = nil }

function SPF:API()
    local root = rawget(_G, "ShortestPathForever")
    local api = type(root) == "table" and root.API
    if type(api) ~= "table" or (api.version ~= 1 and api.version ~= 2) or type(api.Cancel) ~= "function" then return nil end
    if type(api.NavigateRoute) ~= "function" then return nil end
    return api
end

function SPF:Available()
    return self:API() ~= nil
end

local STOP_KIND = { accept = "pickup", turnin = "turnin", ["do"] = "objective" }

-- steps: [1] = güncel adım ("held" durak), devamı sonraki adımlar. Savaşta çağrılmaz; savaş sonrasına bırakılır.
function SPF:Send(steps)
    local api = self:API()
    if not api or #steps == 0 then return false end
    local stops, keyParts = {}, {}
    for index, stepData in ipairs(steps) do
        local kind = stepData.goals[1] and STOP_KIND[stepData.goals[1].kind] or "objective"
        stops[index] = {
            map = stepData.map, x = stepData.x, y = stepData.y,
            title = stepData.title, kind = kind, hold = (index == 1) or nil,
            questID = stepData.goals[1] and stepData.goals[1].questID or nil,
        }
        keyParts[index] = format("%d:%.4f:%.4f", stepData.map, stepData.x, stepData.y)
    end
    local key = concat(keyParts, "|")
    if key == self.sentKey then return true end
    if InCombatLockdown() then
        self.owed = steps
        return false
    end
    self.owed = nil
    local ok, started = pcall(api.NavigateRoute, self.OWNER, stops)
    if ok and started == true then
        self.sentKey, self.live = key, true
        return true
    end
    return false
end

function SPF:Cancel()
    local api = self:API()
    self.owed, self.sentKey = nil, nil
    if self.live and api and not InCombatLockdown() then pcall(api.Cancel, self.OWNER) end
    self.live = false
end

---------------------------------------------------------------------------
-- Plan durumu
---------------------------------------------------------------------------
local plan = nil          -- { zoneMap, zoneName, bands, steps, excluded, stats }
local cursor = 1          -- şu anki adım dizini
local skipped = {}        -- adım anahtarı -> true
local planTask
local planPending = false
local listeners = {}

local function stepKey(stepData)
    return stepData.band .. ":" .. stepData.index
end

local function notify()
    for _, callback in ipairs(listeners) do pcall(callback, Chronicle:GetCurrentStep()) end
    Events:Send("QS_CHRONICLE_UPDATED", plan)
end

---------------------------------------------------------------------------
-- Planlayıcı (CoroutineRunner görevi içinde çalışır)
---------------------------------------------------------------------------
local function tooMany(names)
    if #names <= 4 then return concat(names, ", ") end
    return concat(names, ", ", 1, 4) .. format(" (+%d)", #names - 4)
end

local function projectPoints(points, zoneMap)
    local result = {}
    for _, point in ipairs(points) do
        if #result >= MAX_POINTS then break end
        local x, y = Geo.Project(point.uiMap, point.x, point.y, zoneMap, false)
        if x then result[#result + 1] = { x = x, y = y, name = point.name } end
    end
    return result
end

-- Hedef noktalarını 150 yarda ızgarasında kümeleyip en kalabalık kümenin merkezini döndürür.
local function targetCenter(points, zoneW, zoneH)
    if #points == 0 then return nil end
    local cells, best = {}, nil
    for _, point in ipairs(points) do
        local key = floor(point.x * zoneW / 150) .. ":" .. floor(point.y * zoneH / 150)
        local cell = cells[key]
        if not cell then
            cell = { sx = 0, sy = 0, n = 0, name = point.name }
            cells[key] = cell
        end
        cell.sx, cell.sy, cell.n = cell.sx + point.x, cell.sy + point.y, cell.n + 1
        if not best or cell.n > best.n then best = cell end
    end
    return { x = best.sx / best.n, y = best.sy / best.n, name = best.name }
end

local function planZone(zoneMap)
    local adapter, points = QS.QuestieAdapter, QS.QuestPoints
    local c = cfg()
    local playerLevel = UnitLevel("player") or 1
    local bandSize = max(1, c.bandSize or 3)
    local zoneW, zoneH = Geo.MapSize(zoneMap)
    if not zoneW then return nil end

    local excluded, completedCount = {}, 0
    local candidates = {}
    local ids = QS.ZoneIndex:GetQuests(zoneMap)
    local greenRange = GetQuestGreenRange and GetQuestGreenRange() or 8

    -- 1) Ön eleme: tamamlanmış, ırk, sınıf, azami seviye, özel görev
    for index = 1, #ids do
        local questID = ids[index]
        if isCompleted(questID) then
            completedCount = completedCount + 1
        else
            local info = adapter:GetQuestPlanInfo(questID)
            if info and not info.repeatable then
                local key, detail
                if not adapter:MatchesPlayer(info.races, 0) then
                    key, detail = "race", tooMany(adapter:DescribeRaceMask(info.races))
                elseif not adapter:MatchesPlayer(0, info.classes) then
                    key, detail = "class", tooMany(adapter:DescribeClassMask(info.classes))
                elseif type(info.maxLevel) == "number" and info.maxLevel > 0 and playerLevel > info.maxLevel then
                    key, detail = "maxLevel", tostring(info.maxLevel)
                end
                if key then
                    excluded[#excluded + 1] = { questID = questID, name = info.name, key = key, detail = detail }
                else
                    candidates[#candidates + 1] = { id = questID, info = info, pre = adapter:GetChainPrerequisites(questID) }
                end
            end
        end
        step()
    end

    -- 2) Özel (exclusive) görevler
    local eligible = {}
    for _, candidate in ipairs(candidates) do
        local blocker
        for _, otherID in ipairs(candidate.pre and candidate.pre.exclusiveTo or EMPTY) do
            if isCompleted(otherID) or inLog(otherID) then
                blocker = otherID
                break
            end
        end
        if blocker then
            excluded[#excluded + 1] = {
                questID = candidate.id, name = candidate.info.name, key = "exclusive",
                detail = adapter:GetQuestName(blocker) or tostring(blocker),
            }
        else
            eligible[candidate.id] = candidate
        end
        step()
    end

    -- 3) Önkoşul tutarlılığı: önkoşul tamamlanmış, günlükte veya planda olmalı (sabit noktaya kadar)
    local function satisfied(questID)
        return eligible[questID] ~= nil or isCompleted(questID) or inLog(questID)
    end
    local changed = true
    while changed do
        changed = false
        for questID, candidate in pairs(eligible) do
            local pre = candidate.pre
            local missing
            if pre then
                for _, requiredID in ipairs(pre.preQuestGroup) do
                    if not satisfied(requiredID) then missing = requiredID break end
                end
                if not missing and #pre.preQuestSingle > 0 then
                    local any = false
                    for _, requiredID in ipairs(pre.preQuestSingle) do
                        if satisfied(requiredID) then any = true break end
                    end
                    if not any then missing = pre.preQuestSingle[1] end
                end
            end
            if missing then
                eligible[questID] = nil
                excluded[#excluded + 1] = {
                    questID = questID, name = candidate.info.name, key = "prereq",
                    detail = adapter:GetQuestName(missing) or tostring(missing),
                }
                changed = true
            end
            step()
        end
    end

    -- 4) Gri görevler, konumsuz görevler ve görev kayıtları
    local quests = {}
    for questID, candidate in pairs(eligible) do
        local info = candidate.info
        local logged = inLog(questID)
        local level = info.level
        local record = points:Get(questID)
        local starters = record and projectPoints(record.starters, zoneMap) or {}
        local finishers = record and projectPoints(record.finishers, zoneMap) or {}
        local targets = record and projectPoints(record.targets, zoneMap) or {}

        if not logged and type(level) == "number" and level > 0 and level - playerLevel < -greenRange then
            excluded[#excluded + 1] = { questID = questID, name = info.name, key = "trivial", detail = tostring(level) }
        elseif not logged and #starters == 0 then
            excluded[#excluded + 1] = { questID = questID, name = info.name, key = "noStarter" }
        else
            quests[#quests + 1] = {
                id = questID, name = info.name or tostring(questID), level = level,
                requiredLevel = max(1, info.requiredLevel or 1),
                inLog = logged, ready = logged and isReady(questID),
                starters = starters, finishers = finishers,
                targetCenter = targetCenter(targets, zoneW, zoneH),
                pre = candidate.pre,
            }
        end
        step()
    end

    -- 5) Seviye aralıkları
    local bands, bandOf = {}, {}
    sort(quests, function(a, b)
        if a.requiredLevel ~= b.requiredLevel then return a.requiredLevel < b.requiredLevel end
        return a.id < b.id
    end)
    for _, quest in ipairs(quests) do
        local lo = floor((quest.requiredLevel - 1) / bandSize) * bandSize + 1
        local band = bandOf[lo]
        if not band then
            band = { lo = lo, hi = lo + bandSize - 1, quests = {} }
            bandOf[lo] = band
            bands[#bands + 1] = band
        end
        band.quests[#band.quests + 1] = quest
    end
    sort(bands, function(a, b) return a.lo < b.lo end)

    -- 6) Band içi sıralama: önkoşullara uyan en yakın komşu
    local _, px, py = Geo.PlayerPosition()
    local playerMap = Geo.PlayerMap()
    if playerMap and playerMap ~= zoneMap and px then
        px, py = Geo.Project(playerMap, px, py, zoneMap, true)
    end
    local posX, posY = px, py

    local turned = {}  -- teslim edilmiş (plan içinde veya önceden)
    local accepted = {}
    -- Önkoşul: planda teslim edilmiş, tamamlanmış veya başka bölgeden alınıp günlükte bekliyor
    local function planned(questID)
        return turned[questID] or isCompleted(questID) or (inLog(questID) and not eligible[questID])
    end

    local function distanceTo(x, y)
        if not posX or not x then return 0 end
        local dx, dy = (x - posX) * zoneW, (y - posY) * zoneH
        return sqrt(dx * dx + dy * dy)
    end
    local function nearest(list)
        local best, bestDistance
        for _, point in ipairs(list) do
            local d = distanceTo(point.x, point.y)
            if not bestDistance or d < bestDistance then best, bestDistance = point, d end
        end
        return best, bestDistance
    end

    local allSteps = {}
    for bandIndex, band in ipairs(bands) do
        local tasks = {}
        for _, quest in ipairs(band.quests) do
            if not quest.inLog then tasks[#tasks + 1] = { kind = "accept", quest = quest } end
            if not quest.ready and quest.targetCenter then tasks[#tasks + 1] = { kind = "do", quest = quest } end
            tasks[#tasks + 1] = { kind = "turnin", quest = quest }
            if quest.inLog then accepted[quest.id] = true end
        end

        local function taskReady(task)
            local quest = task.quest
            if task.kind == "accept" then
                local pre = quest.pre
                if not pre then return true end
                for _, requiredID in ipairs(pre.preQuestGroup) do
                    if not planned(requiredID) then return false end
                end
                if #pre.preQuestSingle > 0 then
                    for _, requiredID in ipairs(pre.preQuestSingle) do
                        if planned(requiredID) then return true end
                    end
                    return false
                end
                return true
            elseif task.kind == "do" then
                return accepted[quest.id] == true
            end
            -- Teslim: önce alınmış, "yap" görevi varsa o da bitmiş olmalı
            if not accepted[quest.id] then return false end
            if quest.hasDoTask and not quest.didTask then return false end
            return true
        end
        for _, task in ipairs(tasks) do
            if task.kind == "do" then task.quest.hasDoTask = true end
        end

        local remaining = #tasks
        local ordered = {}
        while remaining > 0 do
            local best, bestDistance, bestPoint
            for _, task in ipairs(tasks) do
                if not task.done and taskReady(task) then
                    local point, d
                    if task.kind == "accept" then
                        point, d = nearest(task.quest.starters)
                    elseif task.kind == "do" then
                        point = task.quest.targetCenter
                        d = distanceTo(point.x, point.y)
                    else
                        if #task.quest.finishers > 0 then
                            point, d = nearest(task.quest.finishers)
                        else
                            point, d = nil, 0
                        end
                    end
                    if d and (not bestDistance or d < bestDistance) then
                        best, bestDistance, bestPoint = task, d, point
                    end
                end
            end
            step()
            if not best then break end -- kalan görevler bu bantta ulaşılamaz

            best.done = true
            remaining = remaining - 1
            if best.kind == "accept" then
                accepted[best.quest.id] = true
            elseif best.kind == "do" then
                best.quest.didTask = true
            else
                turned[best.quest.id] = true
            end
            if bestPoint then posX, posY = bestPoint.x, bestPoint.y end
            ordered[#ordered + 1] = { kind = best.kind, quest = best.quest, point = bestPoint }
        end

        -- Bu bantta bağlanamayan görevler (döngüsel veya eksik bağımlılık) gerekçeyle hariç tutulur
        for _, task in ipairs(tasks) do
            if not task.done and task.kind == "accept" then
                excluded[#excluded + 1] = { questID = task.quest.id, name = task.quest.name, key = "unreachable" }
            end
        end

        -- Yakın görevleri tek adımda birleştir (Zygor tarzı)
        local steps = {}
        local current
        for _, item in ipairs(ordered) do
            local point = item.point
            local goal = { kind = item.kind, questID = item.quest.id, title = item.quest.name }
            local joins = false
            if current and point and current.x then
                local dx, dy = (point.x - current.x) * zoneW, (point.y - current.y) * zoneH
                joins = sqrt(dx * dx + dy * dy) <= MERGE_YARDS
            elseif current and not point then
                joins = true
            end
            if joins then
                current.goals[#current.goals + 1] = goal
            else
                current = {
                    band = bandIndex, index = #steps + 1, map = zoneMap,
                    x = point and point.x or (current and current.x) or posX,
                    y = point and point.y or (current and current.y) or posY,
                    label = point and point.name or nil, goals = { goal },
                    requiredLevel = item.quest.requiredLevel,
                }
                steps[#steps + 1] = current
            end
            step()
        end
        for _, stepData in ipairs(steps) do
            local first = stepData.goals[1]
            stepData.title = (stepData.label or L["Bölge"]) .. " - " .. first.title
            if #stepData.goals > 1 then stepData.title = stepData.title .. format(" (+%d)", #stepData.goals - 1) end
            allSteps[#allSteps + 1] = stepData
        end
        band.steps = steps
    end

    local resultBands = {}
    for index, band in ipairs(bands) do
        resultBands[index] = { lo = band.lo, hi = band.hi, steps = band.steps or {}, questCount = #band.quests }
    end
    sort(excluded, function(a, b)
        if a.key ~= b.key then return a.key < b.key end
        return (a.name or "") < (b.name or "")
    end)

    return {
        zoneMap = zoneMap,
        zoneName = Geo.MapName(zoneMap) or tostring(zoneMap),
        bands = resultBands,
        steps = allSteps,
        excluded = excluded,
        stats = { completed = completedCount, planned = #quests, excluded = #excluded, level = playerLevel },
    }
end

---------------------------------------------------------------------------
-- Adım durumu ve gezinme
---------------------------------------------------------------------------
local function goalDone(goal)
    if isCompleted(goal.questID) then return true end
    if goal.kind == "accept" then return inLog(goal.questID) end
    if goal.kind == "do" then return inLog(goal.questID) and isReady(goal.questID) end
    return false
end

local function stepDone(stepData)
    for _, goal in ipairs(stepData.goals) do
        if not goalDone(goal) then return false end
    end
    return true
end

function Chronicle:IsStepDone(stepData)
    return stepData ~= nil and stepDone(stepData)
end

function Chronicle:GetPlan()
    return plan
end

function Chronicle:GetStepCount()
    return plan and #plan.steps or 0
end

function Chronicle:GetStep(index)
    return plan and plan.steps[index] or nil
end

function Chronicle:GetCursor()
    return cursor
end

-- Otomatik ilerleme: imleç tamamlanmış/atlanmış adımdaysa ilk bekleyen adıma gider.
local function advanceCursor()
    if not plan then return end
    local steps = plan.steps
    local target = cursor
    while steps[target] and (stepDone(steps[target]) or skipped[stepKey(steps[target])]) do
        target = target + 1
    end
    cursor = min(target, max(1, #steps))
    if #steps > 0 and steps[cursor] and (stepDone(steps[cursor]) or skipped[stepKey(steps[cursor])]) then
        cursor = #steps
    end
end

function Chronicle:GetCurrentStep()
    if not plan then return nil end
    return plan.steps[cursor]
end

local function navigateToCurrent()
    local c = cfg()
    local current = plan and plan.steps[cursor]
    if not current then
        SPF:Cancel()
        return
    end
    Events:Send("QS_CHRONICLE_STEP", current)

    if c.useSPF and SPF:Available() then
        local batch = {}
        for index = cursor, min(cursor + 2, #plan.steps) do batch[#batch + 1] = plan.steps[index] end
        if SPF:Send(batch) then return end
    else
        SPF:Cancel()
    end

    local arrow = QS:GetModule("WaypointArrow")
    if c.autoArrow and arrow and arrow.enabled then
        arrow:SetTarget({ mapID = current.map, x = current.x, y = current.y, label = current.title }, "manual")
    end
end

function Chronicle:RefreshStates()
    advanceCursor()
    navigateToCurrent()
    notify()
end

function Chronicle:NextStep()
    if not plan then return end
    cursor = min(#plan.steps, cursor + 1)
    navigateToCurrent()
    notify()
end

function Chronicle:PrevStep()
    if not plan then return end
    cursor = max(1, cursor - 1)
    navigateToCurrent()
    notify()
end

function Chronicle:SkipStep()
    local current = plan and plan.steps[cursor]
    if not current then return end
    skipped[stepKey(current)] = true
    advanceCursor()
    navigateToCurrent()
    notify()
end

function Chronicle:RegisterCallback(callback)
    if type(callback) == "function" then listeners[#listeners + 1] = callback end
end

---------------------------------------------------------------------------
-- Planlama zamanlaması
---------------------------------------------------------------------------
function Chronicle:Replan()
    if not self.enabled then return false end
    if not (QS.QuestieAdapter:IsReady() and QS.ZoneIndex:IsReady()) then return false end
    local playerMap = Geo.PlayerMap()
    if not playerMap then return false end
    local zoneMap = Geo.ZoneMap(playerMap)

    if planTask then Runner:Cancel(planTask) end
    planTask = Runner:Enqueue(function()
        return planZone(zoneMap)
    end, {
        name = "Chronicle:Plan",
        onDone = function(result)
            planTask = nil
            if not result then return end
            if plan and plan.zoneMap ~= result.zoneMap then
                cursor = 1
                wipe(skipped)
            end
            plan = result
            cursor = max(1, min(cursor, max(1, #plan.steps)))
            Chronicle:RefreshStates()
        end,
        onError = function(err)
            planTask = nil
            geterrorhandler()("QuestScope Chronicle planlaması başarısız: " .. tostring(err))
        end,
    })
    return true
end

function Chronicle:ScheduleReplan(delay)
    if planPending then return end
    planPending = true
    C_Timer.After(delay or 1.0, function()
        planPending = false
        Chronicle:Replan()
    end)
end

function Chronicle:IsPlanning()
    return planTask ~= nil
end

---------------------------------------------------------------------------
-- Olaylar
---------------------------------------------------------------------------
local statePending = false

function Chronicle:OnProgressEvent()
    if statePending or not plan then return end
    statePending = true
    C_Timer.After(0.3, function()
        statePending = false
        if Chronicle.enabled then Chronicle:RefreshStates() end
    end)
end

function Chronicle:OnReplanEvent()
    self:ScheduleReplan(1.5)
end

function Chronicle:OnDataReady()
    self:ScheduleReplan(0.5)
end

function Chronicle:OnCombatEnd()
    if SPF.owed then
        local owed = SPF.owed
        SPF.owed = nil
        SPF:Send(owed)
    end
end

function Chronicle:OnSettingChanged(_, key)
    if key == "rpgMode" then
        self:RefreshStates()
    elseif key == "chronicle" then
        SPF.sentKey = nil
        navigateToCurrent()
    end
end

function Chronicle:OnEnable()
    Events:Subscribe("QUEST_ACCEPTED", self, "OnProgressEvent")
    Events:Subscribe("QUEST_REMOVED", self, "OnProgressEvent")
    Events:Subscribe("QUEST_LOG_UPDATE", self, "OnProgressEvent")
    Events:Subscribe("QUEST_TURNED_IN", self, "OnReplanEvent")
    Events:Subscribe("PLAYER_LEVEL_UP", self, "OnReplanEvent")
    Events:Subscribe("ZONE_CHANGED_NEW_AREA", self, "OnReplanEvent")
    Events:Subscribe("PLAYER_ENTERING_WORLD", self, "OnReplanEvent")
    Events:Subscribe("QS_ZONEINDEX_READY", self, "OnDataReady")
    Events:Subscribe("QS_CHRONICLE_UPDATED", self, "OnUpdated")
    Events:Subscribe("PLAYER_REGEN_ENABLED", self, "OnCombatEnd")
    Events:Subscribe("QS_SETTING_CHANGED", self, "OnSettingChanged")
    self:ScheduleReplan(0.5)
end

function Chronicle:OnDisable()
    if planTask then Runner:Cancel(planTask) planTask = nil end
    SPF:Cancel()
    if Chronicle.Window then Chronicle.Window:Hide() end
end

Chronicle.SPF = SPF

---------------------------------------------------------------------------
-- Dış eklentiler için uyumluluk cephesi (Zygor tarzı adım kaynağı)
---------------------------------------------------------------------------
_G.QuestScopeAPI = _G.QuestScopeAPI or {}
_G.QuestScopeAPI.Chronicle = {
    GetCurrentStep = function() return Chronicle:GetCurrentStep() end,
    GetStep = function(index) return Chronicle:GetStep(index) end,
    GetStepCount = function() return Chronicle:GetStepCount() end,
    NextStep = function() Chronicle:NextStep() end,
    PrevStep = function() Chronicle:PrevStep() end,
    SkipStep = function() Chronicle:SkipStep() end,
    RegisterCallback = function(callback) Chronicle:RegisterCallback(callback) end,
}


---------------------------------------------------------------------------
-- Pencere
---------------------------------------------------------------------------
local frame, scroll, content
local summaryZone, summaryBar, summaryNote, excludedTab, excludedPanel, excludedScroll, excludedContent, footerNote
local actionAnchor -- adım düğmeleri satırının sol düğmesi (kaydırma alanı bunun altına bağlanır)
local stepCards, bandHeads, excludedRows = {}, {}, {}
local excludedOpen = false
local EXCLUDED_HEIGHT = 170
local TAB_HEIGHT = 24
local embedded = false -- Hub'ın Rehber sayfasına gömülüyse true: parşömen renkleri kullanılır
local INK, INK2 = { 0.227, 0.141, 0.063 }, { 0.431, 0.314, 0.204 }
local PARCH_BACKDROP = {
    bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", tile = false, edgeSize = 10,
    insets = { left = 2, right = 2, top = 2, bottom = 2 },
}

local function parchmentBox(frame, selected, light)
    UI.SetBackdrop(frame, {
        backdrop = PARCH_BACKDROP,
        bg = selected and { 0.86, 0.72, 0.46, 1 } or (light and { 0.96, 0.91, 0.78, 1 } or { 0.92, 0.84, 0.66, 1 }),
        border = selected and { 0.62, 0.1, 0.1, 1 } or { 0.45, 0.3, 0.15, 1 },
    })
end

local GOAL_TEXT = { accept = L["Al"], ["do"] = L["Yap"], turnin = L["Teslim et"] }
local GOLD = { 1, 0.82, 0, 1 }

-- Hariç tutma gerekçesi: kırmızı etiket metni (ör. "Sadece Savaşçı", "Önkoşul Eksik: X")
local function reasonTag(entry)
    local key, detail = entry.key, entry.detail or "?"
    if key == "race" or key == "class" then return format(L["Sadece %s"], detail) end
    if key == "maxLevel" then return format(L["Seviye Aşıldı (%s)"], detail) end
    if key == "exclusive" then return format(L["Özel Görev: %s"], detail) end
    if key == "prereq" then return format(L["Önkoşul Eksik: %s"], detail) end
    if key == "trivial" then return format(L["Çok Düşük Seviye (%s)"], detail) end
    if key == "noStarter" then return L["Başlatan Konumu Yok"] end
    return L["Sıraya Bağlanamadı"]
end

local function getBandHead(index)
    local head = bandHeads[index]
    if not head then
        head = content:CreateFontString(nil, "ARTWORK", "GameFontNormal")
        head:SetJustifyH("LEFT")
        UI:StyleText(head, "title")
        bandHeads[index] = head
    end
    return head
end

-- Numaralı durak kartı: seçenek düğmesi şablonu üzerinde çok satırlı metin; etkin adım altın kenarlıklı
local function getStepCard(index)
    local card = stepCards[index]
    if not card then
        card = CreateFrame("Button", nil, content, "QuestScopeChoiceTemplate")
        card.Marker:SetAlpha(0)
        card.Label:ClearAllPoints()
        card.Label:SetPoint("TOPLEFT", card, "TOPLEFT", 8, -6)
        card.Label:SetPoint("TOPRIGHT", card, "TOPRIGHT", -8, -6)
        card.Label:SetJustifyV("TOP")
        card.Label:SetWordWrap(true)
        card.OnSelect = function(selfCard)
            local target = selfCard.qsStep
            if not (plan and target) then return end
            for position, candidate in ipairs(plan.steps) do
                if candidate == target then
                    cursor = position
                    break
                end
            end
            navigateToCurrent() -- WaypointArrow veya (yüklüyse) ShortestPathForever yönlendirmesi
            notify()
        end
        stepCards[index] = card
    end
    return card
end

local function stepText(stepData, number, isCurrent, rpg, level)
    local lines = {}
    local done = stepDone(stepData)
    for position, goal in ipairs(stepData.goals) do
        local mark = goalDone(goal) and (embedded and "|cff2a7a2a[x]|r " or "|cff55ff55[x]|r ") or ""
        local kind = GOAL_TEXT[goal.kind] or goal.kind
        local title = goal.title
        if position == 1 then
            local label = stepData.label and ((embedded and "  |cff6e5034- " or "  |cff999999- ") .. stepData.label .. "|r") or ""
            local head = format("%d. [%s] %s", number, kind, title)
            if isCurrent then head = (embedded and "|cff9a1c1c" or "|cffffd100") .. head .. "|r" elseif done then head = (embedded and "|cff3f6b3f" or "|cff88aa88") .. head .. "|r" end
            local levelNote = ""
            if not rpg and stepData.requiredLevel and stepData.requiredLevel > level then
                levelNote = (embedded and "  |cff8a3a10" or "  |cffff8040") .. format(L["Seviye %d gerekli"], stepData.requiredLevel) .. "|r"
            end
            lines[#lines + 1] = mark .. head .. label .. levelNote
        else
            lines[#lines + 1] = format("    %s[%s] %s", mark, kind, title)
        end
    end
    return table.concat(lines, "\n")
end

local function layoutBody()
    local body = frame:GetBody()
    excludedTab:ClearAllPoints()
    excludedTab:SetPoint("BOTTOMLEFT", body, "BOTTOMLEFT", 0, 0)
    excludedTab:SetPoint("BOTTOMRIGHT", body, "BOTTOMRIGHT", 0, 0)
    excludedPanel:ClearAllPoints()
    excludedPanel:SetPoint("BOTTOMLEFT", excludedTab, "TOPLEFT", 0, 2)
    excludedPanel:SetPoint("BOTTOMRIGHT", excludedTab, "TOPRIGHT", 0, 2)
    excludedPanel:SetHeight(EXCLUDED_HEIGHT)
    excludedPanel:SetShown(excludedOpen)
    scroll:ClearAllPoints()
    scroll:SetPoint("TOPLEFT", actionAnchor, "BOTTOMLEFT", 0, -6)
    scroll:SetPoint("BOTTOMRIGHT", excludedOpen and excludedPanel or excludedTab, "TOPRIGHT", 0, 4)
end

local function renderExcluded(width)
    local y = 0
    local entries = plan and plan.excluded or {}
    for index, entry in ipairs(entries) do
        local row = excludedRows[index]
        if not row then
            row = excludedContent:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
            row:SetJustifyH("LEFT")
            row:SetJustifyV("TOP")
            row:SetWordWrap(true)
            UI:StyleText(row, "body")
            excludedRows[index] = row
        end
        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", excludedContent, "TOPLEFT", 4, -y)
        row:SetWidth(max(40, width - 8))
        row:SetText((entry.name or tostring(entry.questID)) .. (embedded and "  |cff9a1c1c[" or "  |cffff5050[") .. reasonTag(entry) .. "]|r")
        if embedded then row:SetTextColor(INK[1], INK[2], INK[3]) else row:SetTextColor(0.85, 0.85, 0.85) end
        row:Show()
        y = y + row:GetStringHeight() + 4
    end
    for index = #entries + 1, #excludedRows do excludedRows[index]:Hide() end
    excludedScroll:SetContentHeight(y)
end

local function render()
    if not (frame and frame:IsShown()) then return end
    local rpg = QS.db.settings.rpgMode == true

    for _, card in ipairs(stepCards) do card:Hide() end
    for _, head in ipairs(bandHeads) do head:Hide() end

    if not plan then
        summaryZone:SetText(Chronicle:IsPlanning() and L["Plan hesaplanıyor..."] or L["Plan henüz hazır değil (QuestieDB / bölge dizini bekleniyor)."])
        summaryBar:SetProgress(0, true)
        summaryBar:SetLabel(" ")
        summaryNote:SetText("")
        excludedTab:SetLabel(format(L["Atlanan Görevler (%d)"], 0))
        scroll:SetContentHeight(1)
        renderExcluded(200)
        return
    end

    local stats = plan.stats
    local total = stats.completed + stats.planned
    local fraction = total > 0 and stats.completed / total or 0
    summaryZone:SetText(rpg and plan.zoneName or format(L["%s  -  Seviye %d"], plan.zoneName, stats.level))
    summaryBar:SetProgress(fraction)
    summaryBar:SetLabel(format(L["Bölge tamamlanma: %d%%"], floor(fraction * 100 + 0.5)))
    summaryNote:SetText(format(L["%d görev planda, %d tamamlandı, %d atlandı"], stats.planned, stats.completed, stats.excluded))
    excludedTab:SetLabel((excludedOpen and "[-] " or "[+] ") .. format(L["Atlanan Görevler (%d)"], #plan.excluded))

    local width = scroll:GetWidth() - 22
    if width < 80 then width = frame:GetWidth() - 60 end

    local numbers = {}
    for position, stepData in ipairs(plan.steps) do numbers[stepData] = position end
    local current = plan.steps[cursor]

    local y, cardIndex = 0, 0
    for bandIndex, band in ipairs(plan.bands) do
        if #band.steps > 0 then
            local head = getBandHead(bandIndex)
            if embedded then head:SetTextColor(INK[1], INK[2], INK[3]) end
            head:ClearAllPoints()
            head:SetPoint("TOPLEFT", content, "TOPLEFT", 2, -y)
            head:SetText(rpg and format(L["Aralık %d/%d"], bandIndex, #plan.bands)
                or format(L["Seviye %d-%d  (%d adım)"], band.lo, band.hi, #band.steps))
            head:Show()
            y = y + 22

            for _, stepData in ipairs(band.steps) do
                cardIndex = cardIndex + 1
                local card = getStepCard(cardIndex)
                local isCurrent = (stepData == current)
                card.qsStep = stepData
                card:ClearAllPoints()
                card:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -y)
                card:SetPoint("TOPRIGHT", content, "TOPRIGHT", -4, -y)
                card.Label:SetText(stepText(stepData, numbers[stepData], isCurrent, rpg, stats.level))
                card:SetSelected(isCurrent)
                if isCurrent and card.SetBackdropBorderColor and not UI:GetStyle().minimalist then
                    card:SetBackdropBorderColor(GOLD[1], GOLD[2], GOLD[3], GOLD[4]) -- etkin adım: altın kenarlık
                end
                if embedded then
                    parchmentBox(card, isCurrent, true)
                    card.Label:SetTextColor(INK[1], INK[2], INK[3])
                end
                card:SetAlpha(stepDone(stepData) and 0.7 or 1)
                local height = card.Label:GetStringHeight() + 14
                card:SetHeight(height)
                card:Show()
                card.qsTop, card.qsHeight = y, height
                y = y + height + 4
            end
            y = y + 4
        end
    end
    scroll:SetContentHeight(y)

    -- Etkin adımı görünür kıl
    local activeCard
    for _, card in ipairs(stepCards) do
        if card:IsShown() and card.qsStep == current then activeCard = card end
    end
    if activeCard then
        local bar = scroll.ScrollBar
        local viewHeight = scroll:GetHeight()
        local value = bar:GetValue()
        if activeCard.qsTop < value then
            bar:SetValue(max(0, activeCard.qsTop - 22))
        elseif activeCard.qsTop + activeCard.qsHeight > value + viewHeight then
            bar:SetValue(activeCard.qsTop + activeCard.qsHeight - viewHeight + 4)
        end
    end

    if excludedOpen then renderExcluded(excludedScroll:GetWidth() - 22) end
end

local function savePosition(self)
    local c = cfg()
    local point, _, relPoint, x, y = self:GetPoint()
    if c and point then c.pos = { point = point, relPoint = relPoint, x = x, y = y } end
end

local function makeButton(parent, label, width, onClick)
    local button = CreateFrame("Button", nil, parent, "QuestScopeChoiceTemplate")
    button:SetSize(width, 22)
    button:SetLabel(label)
    button.OnSelect = onClick
    if embedded then
        parchmentBox(button, false)
        button.Label:SetTextColor(INK[1], INK[2], INK[3])
    end
    return button
end

local function buildWindow(host)
    local c = cfg()
    if host then
        -- Hub'ın Rehber sayfasına gömülü: ayrı pencere, sürükleme ve kapatma yok
        embedded = true
        frame = host
        frame.GetBody = function(self) return self end
        frame:SetScript("OnSizeChanged", function() render() end)
    else
        frame = UI.CreateThemedWindow("QuestScopeChronicleFrame", "Chronicle", 460, 600,
            { minWidth = 380, minHeight = 440, gear = true })
        frame:SetFrameStrata("HIGH")
        frame.OnMoved = savePosition
        frame.OnResized = function() render() end
        local pos = c.pos
        if type(pos) == "table" and pos.point then
            frame:SetPoint(pos.point, UIParent, pos.relPoint or pos.point, pos.x or 0, pos.y or 0)
        else
            frame:SetPoint("CENTER", UIParent, "CENTER", -300, 0)
        end
        table.insert(UISpecialFrames, "QuestScopeChronicleFrame")
    end

    local body = frame:GetBody()

    -- Üst özet çubuğu: bölge adı, seviye ve tahmini bölge tamamlanma yüzdesi
    summaryZone = UI:CreateFontString(body, "", "title", "GameFontNormalLarge")
    summaryZone:SetPoint("TOPLEFT", body, "TOPLEFT", 2, -2)
    summaryZone:SetPoint("TOPRIGHT", body, "TOPRIGHT", -2, -2)
    summaryBar = UI.CreateAnimatedProgressBar(body, 100, 16, "CENTER")
    summaryBar:SetPoint("TOPLEFT", summaryZone, "BOTTOMLEFT", 0, -6)
    summaryBar:SetPoint("TOPRIGHT", summaryZone, "BOTTOMRIGHT", 0, -6)
    summaryNote = UI:CreateFontString(body, "", "muted", "GameFontDisableSmall")
    summaryNote:SetPoint("TOPLEFT", summaryBar, "BOTTOMLEFT", 0, -4)
    summaryNote:SetPoint("TOPRIGHT", summaryBar, "BOTTOMRIGHT", 0, -4)

    -- Adım gezinme düğmeleri (özet çubuğunun sağında, sağ alta hizalı)
    local forward = makeButton(body, L["İleri"], 56, function() Chronicle:NextStep() end)
    forward:SetPoint("TOPRIGHT", summaryNote, "BOTTOMRIGHT", 0, -4)
    local skip = makeButton(body, L["Atla"], 56, function() Chronicle:SkipStep() end)
    skip:SetPoint("RIGHT", forward, "LEFT", -4, 0)
    local back = makeButton(body, L["Geri"], 56, function() Chronicle:PrevStep() end)
    back:SetPoint("RIGHT", skip, "LEFT", -4, 0)
    local replan = makeButton(body, L["Yeniden planla"], 110, function() Chronicle:Replan() end)
    replan:SetPoint("TOPLEFT", summaryNote, "BOTTOMLEFT", 0, -4)
    actionAnchor = replan

    scroll = UI.CreateScrollArea(body)
    content = scroll:GetContent()

    -- Atlanan görevler: altta açılır/kapanır sekme ve panel
    excludedTab = makeButton(body, "", 100, function()
        excludedOpen = not excludedOpen
        layoutBody()
        render()
    end)
    excludedTab:SetHeight(TAB_HEIGHT)
    excludedTab.Label:SetJustifyH("LEFT")
    excludedPanel = CreateFrame("Frame", nil, body, "QuestScopeCardTemplate")
    excludedScroll = UI.CreateScrollArea(excludedPanel)
    excludedScroll:SetPoint("TOPLEFT", excludedPanel, "TOPLEFT", 4, -4)
    excludedScroll:SetPoint("BOTTOMRIGHT", excludedPanel, "BOTTOMRIGHT", -4, 4)
    excludedContent = excludedScroll:GetContent()
    footerNote = UI:CreateFontString(body, "", "muted", "GameFontDisableSmall")
    footerNote:SetPoint("RIGHT", excludedTab, "RIGHT", -8, 0)

    summaryNote:SetHeight(14)
    if embedded then
        summaryZone:SetTextColor(INK[1], INK[2], INK[3])
        summaryNote:SetTextColor(INK2[1], INK2[2], INK2[3])
        footerNote:SetTextColor(INK2[1], INK2[2], INK2[3])
        parchmentBox(excludedPanel, false, true)
    end
    layoutBody()

    frame:SetScript("OnShow", function()
        footerNote:SetText(SPF:Available() and (cfg().useSPF and L["Rota: Shortest Path Forever"] or L["Rota: yönlendirme oku"])
            or L["Rota: yönlendirme oku (Shortest Path Forever yüklü değil)"])
        render()
    end)
    Chronicle.Window = frame
    if not host then frame:Hide() end
end

-- Hub'ın "Rehber" sekmesi için gömülü sayfa
function Chronicle:BuildPage(parent)
    local host = CreateFrame("Frame", nil, parent)
    host:SetAllPoints()
    buildWindow(host)
    return host
end

function Chronicle:OnUpdated()
    render()
end

function Chronicle:Toggle()
    if not self.enabled then
        QS:Print(L["Chronicle modülü kapalı. Açmak için /qs enable chronicle"])
        return
    end
    local hub = QS.Hub
    if hub and hub.Open then
        -- Chronicle artık Hub'ın Rehber sekmesinde: açıksa kapat, değilse oraya git
        if hub:IsOpen() and hub:GetActiveTab() == "guide" then
            hub:Close()
        else
            hub:Open("guide")
        end
        if not plan then self:Replan() end
        return
    end
    if not frame then buildWindow() end
    if frame:IsShown() then
        frame:Hide()
    else
        frame:Show()
        if not plan then self:Replan() end
    end
end

QS.SlashCommands.chronicle = function(rest)
    rest = lower(rest or "")
    if rest == "replan" then
        if Chronicle.enabled then
            Chronicle:Replan()
            QS:Print(L["Chronicle yeniden planlanıyor..."])
        end
    elseif rest == "spf" then
        local c = cfg()
        c.useSPF = not c.useSPF
        SPF.sentKey = nil
        QS:Print(c.useSPF and L["Shortest Path Forever rotası açık."] or L["Shortest Path Forever rotası kapalı."])
        navigateToCurrent()
    else
        Chronicle:Toggle()
    end
end

-- Hub "Rehber" sekmesine yerleşir (parşömen zeminli)
if QS.Hub and QS.Hub.RegisterPage then
    QS.Hub:RegisterPage("guide", {
        build = function(parent) return Chronicle:BuildPage(parent) end,
        onShow = function()
            if Chronicle.enabled and not plan then Chronicle:Replan() end
        end,
        parchment = true,
        hideSearch = true,
        infoTitle = L["Rehber & Adımlar"],
        info = {
            L["Bulunduğunuz bölgenin görevlerini seviye aralıklarına bölüp sıralı rota adımlarına çevirir. Bir adıma tıklayınca ok başlar; atlanan görevlerin nedeni pencerenin altında listelenir."],
        },
    })
end
