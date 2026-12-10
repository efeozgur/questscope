local addonName, QS = ...

local type, pairs, ipairs, pcall, tostring, tonumber = type, pairs, ipairs, pcall, tostring, tonumber
local floor, max, min = math.floor, math.max, math.min
local format, lower, find, gsub = string.format, string.lower, string.find, string.gsub
local sort = table.sort
local wipe = wipe
local L, UI, Events, Geo = QS.L, QS.UI, QS.Events, QS.Geo

--[[
    Gelişmiş görev takipçisi (modül "Tracker").

    Üst çubuk : "QuestScope  14/40" başlığı (günlükteki görev / azami), sağda kilit, filtre menüsü ve dişli ikonları.
    Arama     : başlığın hemen altında kompakt arama kutusu (görev adı veya hedef metni).
    Gruplar   : bölge başlık şeritleri ([-]/[+]); oyuncunun bölgesi her zaman en üstte.
    Satırlar  : [seviye + etiket] zorluk renkli başlık, harita/odak ikonu, güvenli görev eşyası ikonu, hedefler
                (sayılabilirler için kırmızıdan yeşile animasyonlu çubuk), tamamlananlar için onay işareti ve teslim bilgisi.
    Fare      : üzerine gelince özet + ödüller + parti ilerlemesi; sol tık haritada göster/odakla; Shift+sol tık
                takibi bırak; sağ tık menü (Haritada Göster, Paylaş, Takibi Bırak, Atlas'ta Gör).
    Dövüş     : combatMode ayarına göre gizle veya yalnızca başlığa küçült. Alt satır: kontrolcü kısayol bandı.

    Blizzard ObjectiveTrackerFrame yalnızca Show/SetAlpha kancalarıyla (hooksecurefunc) gizlenir; savaş dışında
    Hide(), savaşta alfa 0. Çerçevenin betiğine, ebeveynine veya konumuna dokunulmaz. Ayardan tek tıkla geri açılır.
    Güvenli (secure) eşya düğmeleri savaşta değiştirilmez; değişiklikler savaş sonrası uygulanır.
]]

local Tracker = QS:RegisterModule("Tracker", {})

local issecret = issecretvalue or function() return false end
local function clean(value)
    if issecret(value) then return nil end
    return value
end

local PREFIX = "QSCOPE"
local LEGEND_HEIGHT = 16
local SEARCH_HEIGHT = 20
local MIN_WIDTH, MIN_HEIGHT = 250, 170

local function cfg()
    return QS.db and QS.db.settings and QS.db.settings.tracker
end

---------------------------------------------------------------------------
-- Blizzard ObjectiveTrackerFrame'i gizleme / geri açma
---------------------------------------------------------------------------
local blizzard = { wanted = false, hooked = false, busy = false, pendingShow = false }

local function blizzardFrame()
    return _G.ObjectiveTrackerFrame
end

-- EditMode tarafından yönetilen çerçevede Hide/Show savaşta korumalıdır: savaşta alfa 0, dışında gerçek Hide.
local function applyBlizzardHidden()
    local frame = blizzardFrame()
    if not frame then return end
    blizzard.busy = true
    if InCombatLockdown() then
        frame:SetAlpha(0)
    else
        frame:SetAlpha(1)
        frame:Hide()
    end
    blizzard.busy = false
end

local function installBlizzardHooks()
    if blizzard.hooked then return end
    local frame = blizzardFrame()
    if not frame then return end
    blizzard.hooked = true
    hooksecurefunc(frame, "Show", function()
        if blizzard.wanted and not blizzard.busy then applyBlizzardHidden() end
    end)
    hooksecurefunc(frame, "SetAlpha", function(self, alpha)
        if blizzard.wanted and not blizzard.busy and alpha ~= 0 and InCombatLockdown() then
            blizzard.busy = true
            self:SetAlpha(0)
            blizzard.busy = false
        end
    end)
end

local function restoreBlizzard()
    local frame = blizzardFrame()
    if not frame then return end
    blizzard.busy = true
    frame:SetAlpha(1)
    if InCombatLockdown() then
        blizzard.pendingShow = true
    else
        frame:Show()
        blizzard.pendingShow = false
    end
    blizzard.busy = false
end

local function setBlizzardWanted(wanted)
    if wanted then
        blizzard.wanted = true
        installBlizzardHooks()
        applyBlizzardHidden()
    elseif blizzard.wanted then
        blizzard.wanted = false
        restoreBlizzard()
    end
end

local function syncBlizzard()
    local c = cfg()
    setBlizzardWanted(Tracker.enabled and c and c.hideBlizzard and true or false)
end

-- Blizzard takipçisini gizler (true) veya geri açar (false); ayar kalıcıdır.
function Tracker:SetBlizzardHidden(hidden)
    local c = cfg()
    if not c then return end
    c.hideBlizzard = hidden and true or false
    syncBlizzard()
end

---------------------------------------------------------------------------
-- Görev verisi modeli
---------------------------------------------------------------------------
local model = { quests = {}, zoneText = nil, mapID = nil, count = 0, max = 25 }
local searchText = ""

-- Standart zorluk renkleri (gri, yeşil, sarı, turuncu, kırmızı)
local function difficultyColor(level)
    if type(level) ~= "number" or level <= 0 then return 1, 0.82, 0 end
    if GetQuestDifficultyColor then
        local ok, color = pcall(GetQuestDifficultyColor, level)
        if ok and type(color) == "table" and color.r then return color.r, color.g, color.b end
    end
    local diff = level - (UnitLevel("player") or level)
    if diff >= 5 then return 1, 0.1, 0.1 end
    if diff >= 3 then return 1, 0.5, 0.25 end
    if diff >= -2 then return 1, 1, 0 end
    if diff >= -(GetQuestGreenRange and GetQuestGreenRange() or 8) then return 0.25, 0.75, 0.25 end
    return 0.5, 0.5, 0.5
end

-- Etiket: "+" elit/grup, "D" zindan, "R" raid, "P" PvP
local function questTag(info, questID)
    local QL = C_QuestLog
    local QT = Enum and Enum.QuestTag
    local tagInfo = QL.GetQuestTagInfo and QL.GetQuestTagInfo(questID)
    local tagID = type(tagInfo) == "table" and tagInfo.tagID
    if QT and tagID then
        if tagID == QT.Dungeon then return "D" end
        if tagID == QT.Raid or tagID == QT.Raid10 or tagID == QT.Raid25 then return "R" end
        if tagID == QT.PvP then return "P" end
    end
    if (info.suggestedGroup or 0) > 0 then return "+" end
    return ""
end

local function buildObjectives(questID)
    local result = {}
    local raw = C_QuestLog.GetQuestObjectives and C_QuestLog.GetQuestObjectives(questID)
    if type(raw) ~= "table" then return result end
    for _, objective in ipairs(raw) do
        local text = clean(objective.text) or ""
        local required, fulfilled = objective.numRequired, objective.numFulfilled
        local finished = objective.finished and true or false
        local progress, current, total
        if objective.type == "progressbar" and GetQuestProgressBarPercent then
            local percent = GetQuestProgressBarPercent(questID)
            if type(percent) == "number" then
                progress = max(0, min(1, percent / 100))
                current, total = floor(percent + 0.5), 100
            end
        elseif type(required) == "number" and type(fulfilled) == "number" and required > 1 then
            progress = max(0, min(1, fulfilled / required))
            current, total = fulfilled, required
        end
        if finished and progress then progress, current = 1, total end
        if progress then
            text = gsub(text, ":?%s*%d+/%d+%s*$", "") -- sayı çubuğun içinde gösterilir
        end
        result[#result + 1] = { text = text, finished = finished, progress = progress, current = current, total = total, type = objective.type }
    end
    return result
end

-- Zincir zaman çizgisi verisi: { index, total, steps = { {id,name,state}... } } veya nil.
-- state: "done" | "current" | "open" | "locked" | "gap". Yalnızca bu görevin çevresi (2 önceki, 3 sonraki) gösterilir.
local BEFORE_SHOWN, AFTER_SHOWN = 2, 3

local function pickLink(list, seen, DB)
    local fallback
    for _, id in ipairs(list) do
        if not seen[id] then
            if DB:GetQuestState(id) == "completed" then return id end
            fallback = fallback or id
        end
    end
    return fallback
end

local function chainTimeline(questID)
    local DB = QS.ChainDB
    if not (DB and DB:IsReady() and DB.GetNodeInfo) then return nil end
    local node = DB:GetNodeInfo(questID)
    if not (node and node.chain) then return nil end

    local seen = { [questID] = true }
    local before, after = {}, {}
    local cursor = node
    for _ = 1, 40 do
        local id = pickLink(cursor.pred, seen, DB)
        if not id then break end
        seen[id] = true
        before[#before + 1] = id -- en yakından uzağa
        cursor = DB:GetNodeInfo(id)
        if not cursor then break end
    end
    cursor = node
    for _ = 1, 40 do
        local id = pickLink(cursor.succ, seen, DB)
        if not id then break end
        seen[id] = true
        after[#after + 1] = id
        cursor = DB:GetNodeInfo(id)
        if not cursor then break end
    end

    local total = #before + 1 + #after
    if total < 2 then return nil end

    local adapter = QS.QuestieAdapter
    local function step(id, state)
        local name = adapter and adapter:IsReady() and adapter:GetQuestName(id) or nil
        return { id = id, name = name or ("#" .. id), state = state }
    end
    local function stateOf(id)
        local s = DB:GetQuestState(id)
        if s == "completed" then return "done" end
        if s == "active" or s == "available" then return "open" end
        return "locked"
    end

    local steps = {}
    local hiddenBefore = max(0, #before - BEFORE_SHOWN)
    if hiddenBefore > 0 then steps[#steps + 1] = { state = "gap", count = hiddenBefore } end
    for i = min(#before, BEFORE_SHOWN), 1, -1 do steps[#steps + 1] = step(before[i], stateOf(before[i])) end
    steps[#steps + 1] = step(questID, "current")
    for i = 1, min(#after, AFTER_SHOWN) do steps[#steps + 1] = step(after[i], stateOf(after[i])) end
    local hiddenAfter = max(0, #after - AFTER_SHOWN)
    if hiddenAfter > 0 then steps[#steps + 1] = { state = "gap", count = hiddenAfter } end

    return { index = #before + 1, total = total, steps = steps }
end

local function safeTimeline(questID)
    local c = cfg()
    if c and c.chainTimeline == false then return nil end
    local ok, result = pcall(chainTimeline, questID)
    if ok and type(result) == "table" then return result end
    return nil
end

local function buildModel()
    local QL = C_QuestLog
    if not (QL and QL.GetNumQuestLogEntries and QL.GetInfo) then return nil end

    local watched = {}
    if QL.GetNumQuestWatches and QL.GetQuestIDForQuestWatchIndex then
        for index = 1, QL.GetNumQuestWatches() do
            local questID = QL.GetQuestIDForQuestWatchIndex(index)
            if questID then watched[questID] = true end
        end
    end

    local mapID = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
    local mapName = Geo.MapName(mapID)
    local zoneText = clean(GetRealZoneText and GetRealZoneText() or GetZoneText())

    -- Hedefi veya teslimi bu haritada olan görevler (başka bölgeden alınmış olsalar da)
    local onMap = {}
    if mapID and QL.GetQuestsOnMap then
        local list = QL.GetQuestsOnMap(mapID)
        if type(list) == "table" then
            for _, entry in ipairs(list) do
                if entry.questID then onMap[entry.questID] = true end
            end
        end
    end

    local superTracked = C_SuperTrack and C_SuperTrack.GetSuperTrackedQuestID and C_SuperTrack.GetSuperTrackedQuestID() or 0

    local quests, header = {}, L["Diğer"]
    local numEntries, numQuests = QL.GetNumQuestLogEntries()
    for index = 1, (numEntries or 0) do
        local info = QL.GetInfo(index)
        if info then
            if info.isHeader then
                header = clean(info.title) or header
            elseif info.questID and not info.isHidden and not info.isTask then
                local questID = info.questID
                local title = QL.GetTitleForLogIndex and QL.GetTitleForLogIndex(index) or info.title
                local ready
                if QL.ReadyForTurnIn then
                    ready = QL.ReadyForTurnIn(questID)
                elseif QL.IsComplete then
                    ready = QL.IsComplete(questID)
                end
                local isCurrentZone = header ~= nil and (header == zoneText or header == mapName)

                local itemLink, itemTex, itemShowDone
                if GetQuestLogSpecialItemInfo then
                    local link, tex, _, showDone = GetQuestLogSpecialItemInfo(index)
                    if link then itemLink, itemTex, itemShowDone = link, tex, showDone end
                end

                quests[#quests + 1] = {
                    id = questID,
                    logIndex = index,
                    title = clean(title) or "?",
                    level = info.level,
                    difficulty = (QL.GetQuestDifficultyLevel and QL.GetQuestDifficultyLevel(questID)) or info.difficultyLevel or info.level,
                    tag = questTag(info, questID),
                    zone = header,
                    current = isCurrentZone,
                    inZone = isCurrentZone or onMap[questID] or info.isOnMap or false,
                    watched = watched[questID] or false,
                    ready = ready and true or false,
                    super = (questID == superTracked),
                    objectives = buildObjectives(questID),
                    chain = safeTimeline(questID),
                    itemLink = itemLink, itemTex = itemTex, itemShowDone = itemShowDone and true or false,
                }
            end
        end
    end

    local maximum = QL.GetMaxNumQuestsCanAccept and QL.GetMaxNumQuestsCanAccept() or 25
    return { quests = quests, zoneText = zoneText, mapID = mapID, count = numQuests or #quests, max = maximum }
end

local function overallPercent(quest)
    if quest.ready then return 100 end
    local count = #quest.objectives
    if count == 0 then return 0 end
    local sum = 0
    for _, objective in ipairs(quest.objectives) do
        sum = sum + (objective.finished and 1 or (objective.progress or 0))
    end
    return floor(sum / count * 100 + 0.5)
end

---------------------------------------------------------------------------
-- Parti ilerlemesi (eklenti mesajı + IsUnitOnQuest)
---------------------------------------------------------------------------
local partyProgress = {}  -- kısaAd -> { [questID] = { pct, ready } }
local lastSent = {}       -- questID -> son gönderilen değer

local function shortName(name)
    name = clean(name)
    if type(name) ~= "string" then return nil end
    return name:match("^([^-]+)") or name
end

local function registerPrefix()
    if C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then
        pcall(C_ChatInfo.RegisterAddonMessagePrefix, PREFIX)
    end
end

local function broadcastProgress()
    if not (IsInGroup and IsInGroup()) or not (C_ChatInfo and C_ChatInfo.SendAddonMessage) then return end
    local sent = 0
    for _, quest in ipairs(model.quests) do
        if quest.watched then
            local percent = overallPercent(quest)
            local ready = quest.ready and 1 or 0
            local key = percent * 2 + ready
            if lastSent[quest.id] ~= key then
                if sent >= 8 then break end -- mesaj sayısını sınırla; kalanı sonraki güncellemede
                pcall(C_ChatInfo.SendAddonMessage, PREFIX, format("Q:%d:%d:%d", quest.id, percent, ready), "PARTY")
                lastSent[quest.id] = key
                sent = sent + 1
            end
        end
    end
end

local function prunePartyProgress()
    local present = {}
    for index = 1, 4 do
        local unit = "party" .. index
        if UnitExists(unit) then
            local name = shortName(UnitName(unit))
            if name then present[name] = true end
        end
    end
    for name in pairs(partyProgress) do
        if not present[name] then partyProgress[name] = nil end
    end
end

-- Parti üyeleri: { { name, pct, ready, known } ... } (günlüğünde görev olanlar)
local function partyMembers(questID)
    local result = {}
    if not (IsInGroup and IsInGroup()) then return result end
    for index = 1, 4 do
        local unit = "party" .. index
        if UnitExists(unit) then
            local name = shortName(UnitName(unit))
            if name then
                local shared = partyProgress[name] and partyProgress[name][questID]
                if shared then
                    result[#result + 1] = { name = name, pct = shared.pct, ready = shared.ready, known = true }
                elseif C_QuestLog.IsUnitOnQuest and C_QuestLog.IsUnitOnQuest(unit, questID) then
                    result[#result + 1] = { name = name, known = false }
                end
            end
        end
    end
    return result
end

local function partyLine(quest, rpg)
    local members = partyMembers(quest.id)
    if #members == 0 then return nil end
    local parts = {}
    for _, member in ipairs(members) do
        if member.known and member.ready then
            parts[#parts + 1] = member.name .. " (" .. L["hazır"] .. ")"
        elseif member.known and not rpg then
            parts[#parts + 1] = format("%s (%d%%)", member.name, member.pct)
        else
            parts[#parts + 1] = member.name
        end
    end
    return L["Parti:"] .. " " .. table.concat(parts, ", ")
end

---------------------------------------------------------------------------
-- Teslim NPC'si ve görev özeti (QuestieDB veri katmanından, önbellekli)
---------------------------------------------------------------------------
local turnInCache, summaryCache = {}, {}

-- { name, zone } veya nil
local function turnInInfo(questID)
    local cached = turnInCache[questID]
    if cached ~= nil then return cached or nil end
    local info = false
    local adapter = QS.QuestieAdapter
    if adapter and adapter:IsReady() then
        local record = QS.QuestPoints:Get(questID)
        local point = record and record.finishers[1]
        if point then info = { name = point.name, zone = Geo.MapName(point.uiMap) } end
    end
    turnInCache[questID] = info
    return info or nil
end

local function questSummary(questID)
    local cached = summaryCache[questID]
    if cached ~= nil then return cached or nil end
    local text = false
    local adapter = QS.QuestieAdapter
    if adapter and adapter:IsReady() then
        local details = adapter:GetQuestDetails(questID)
        if details and #details.objectivesText > 0 then text = table.concat(details.objectivesText, " ") end
    end
    summaryCache[questID] = text
    return text or nil
end

local function getRewards(questID)
    local rewards = { xp = 0, money = 0, items = {} }
    pcall(function()
        rewards.xp = GetQuestLogRewardXP and GetQuestLogRewardXP(questID) or 0
        rewards.money = GetQuestLogRewardMoney and GetQuestLogRewardMoney(questID) or 0
        if GetNumQuestLogRewards then
            for index = 1, GetNumQuestLogRewards(questID) do
                local name, _, count = GetQuestLogRewardInfo(index, questID)
                if name then rewards.items[#rewards.items + 1] = { name = name, count = count } end
            end
        end
        if GetNumQuestLogChoices then
            for index = 1, GetNumQuestLogChoices(questID) do
                local name, _, count = GetQuestLogChoiceInfo(index, questID)
                if name then rewards.items[#rewards.items + 1] = { name = name, count = count, choice = true } end
            end
        end
    end)
    return rewards
end

---------------------------------------------------------------------------
-- Eylemler
---------------------------------------------------------------------------
local function focusQuest(questID)
    if C_SuperTrack and C_SuperTrack.SetSuperTrackedQuestID then
        C_SuperTrack.SetSuperTrackedQuestID(questID)
    end
    -- Yön oku da hemen aktif göreve dönsün (olay gecikmesini beklemeden)
    local arrow = QS:GetModule("WaypointArrow")
    if arrow and arrow.enabled and arrow.TrackQuest then arrow:TrackQuest(questID, "quest") end
end

-- Haritayı görevin bölgesinde açar ve görevi odaklar.
local function showOnMap(questID)
    focusQuest(questID)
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

local function untrack(questID)
    if C_QuestLog.RemoveQuestWatch then C_QuestLog.RemoveQuestWatch(questID) end
    Tracker:ScheduleRefresh(0.05)
end

local function showQuestMenu(owner, quest)
    UI:ShowMenu(owner, function()
        local entries = {
            { text = L["Haritada Göster"], onClick = function() showOnMap(quest.id) end },
        }
        if IsInGroup() and C_QuestLog.IsPushableQuest and C_QuestLog.IsPushableQuest(quest.id) and not InCombatLockdown() then
            entries[#entries + 1] = { text = L["Paylaş"], onClick = function()
                if not InCombatLockdown() and QuestLogPushQuest then QuestLogPushQuest(quest.logIndex) end
            end }
        end
        entries[#entries + 1] = { text = L["Takibi Bırak"], onClick = function() untrack(quest.id) end }
        local atlas = QS:GetModule("Atlas")
        if atlas and atlas.enabled and QS.ChainDB and QS.ChainDB:GetChainID(quest.id) then
            entries[#entries + 1] = { text = L["Atlas'ta Gör"], onClick = function() atlas:ShowQuest(quest.id) end }
        end
        return entries
    end, 200)
end

---------------------------------------------------------------------------
-- Satır havuzları
---------------------------------------------------------------------------
local frame, scroll, content, searchBox, legend, legendBand, lockButton, filterButton, gearButton
local pools = { header = {}, title = {}, objective = {}, note = {}, step = {} }
local used = { header = 0, title = 0, objective = 0, note = 0, step = 0 }
local FONTS = {
    step = { "GameFontHighlightSmall", "body" },
    header = { "GameFontNormal", "title" },
    title = { "GameFontHighlight", "body" },
    objective = { "GameFontHighlightSmall", "body" },
    note = { "GameFontNormalSmall", "muted" },
}
local lastProgress = {} -- "questID:index" -> son çubuk değeri (animasyon için)

-- Aktif görevin açık zemini üzerinde yazılar koyulaştırılır (ters renk).
local activeBlock = false
local function tint(fontString, r, g, b)
    if activeBlock then r, g, b = r * 0.36, g * 0.32, b * 0.28 end
    fontString:SetTextColor(r, g, b)
end

-- Tek bir görevi katlar/açar (kalıcı)
local function toggleQuestFold(questID)
    local c = cfg()
    c.collapsedQuests = c.collapsedQuests or {}
    c.collapsedQuests[questID] = (not c.collapsedQuests[questID]) or nil
    Tracker:Render()
end

local function toggleCollapsed(zone)
    local c = cfg()
    c.collapsed[zone] = (not c.collapsed[zone]) or nil
    Tracker:Render()
end

local function onLineClick(line, button)
    local kind = line.qsKind
    if kind == "header" then
        if line.qsZone then toggleCollapsed(line.qsZone) end
        return
    end
    local quest = line.qsQuest
    if not quest then return end
    if button == "RightButton" then
        showQuestMenu(line, quest)
    elseif IsShiftKeyDown() then
        untrack(quest.id)
    else
        showOnMap(quest.id)
    end
end

-- Hover: "arananlar" afişi gibi görev hedefi kartı. Takipçinin yanına yapışan parşömen kart:
-- üstte hedef türü (TOPLA/ÖLDÜR...), hedef adı, solda eşya simgesi, sağda yaratık modeli, altta ad, görev adı ve sayaç.
-- Takipçi ekranın sağ yarısındaysa kart soluna, sol yarısındaysa sağına açılır.
local INK = { 0.227, 0.141, 0.063 }
local function hex(r, g, b)
    return format("|cff%02x%02x%02x", floor(r * 255 + 0.5), floor(g * 255 + 0.5), floor(b * 255 + 0.5))
end
local CARD_WIDTH, CARD_PAD = 180, 12
local panel
local visualCache = {}

local VERBS = {
    item = "TOPLA", monster = "ÖLDÜR", object = "ETKİLEŞ", event = "KEŞFET", reputation = "İTİBAR",
}
local FALLBACK_ICONS = {
    item = "Interface\\Icons\\INV_Misc_Bag_08",
    monster = "Interface\\Icons\\Ability_Creature_Cursed_02",
    object = "Interface\\Icons\\INV_Misc_Gear_01",
}

-- { icon, npcID, npcName } : QuestieDB'den, görev başına bir kez
local function objectiveVisual(quest)
    local cached = visualCache[quest.id]
    if cached then return cached end
    local visual = {}
    local adapter = QS.QuestieAdapter
    if adapter and adapter:IsReady() then
        local details = adapter:GetQuestDetails(quest.id)
        local o = details and details.objectives
        if o then
            local item = o.items and o.items[1]
            if item and item.id then
                local icon = C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(item.id) or (GetItemIcon and GetItemIcon(item.id))
                visual.icon = icon
            end
            local creature = o.creatures and o.creatures[1]
            if creature and creature.id then visual.npcID, visual.npcName = creature.id, creature.text end
        end
        if not visual.npcID then
            local record = QS.QuestPoints:Get(quest.id)
            for _, point in ipairs(record and record.targets or {}) do
                if point.npc and point.entityId and point.entityId > 0 then
                    visual.npcID, visual.npcName = point.entityId, point.name
                    break
                end
            end
        end
    end
    if adapter and adapter:IsReady() then visualCache[quest.id] = visual end -- veri hazır değilken önbelleğe alma
    return visual
end

-- Kart temaları (ayarlardan seçilir). paper: "parchment" dokusu ya da düz renk.
local THEMES = {
    parchment = { paper = "parchment", outer = { 0.3, 0.19, 0.07, 1 }, inner = { 0.75, 0.58, 0.25, 0.8 },
        verb = { 0.15, 0.32, 0.7 }, ink = { 0.227, 0.141, 0.063 }, quest = { 0.5, 0.33, 0.1 }, extra = { 0.4, 0.28, 0.12 },
        done = { 0.12, 0.5, 0.12 }, stage = { 0.08, 0.06, 0.04, 0.55 } },
    dark = { paper = { 0.09, 0.09, 0.11, 0.96 }, outer = { 0, 0, 0, 1 }, inner = { 0.8, 0.65, 0.25, 0.7 },
        verb = { 0.45, 0.7, 1 }, ink = { 0.95, 0.92, 0.85 }, quest = { 0.85, 0.72, 0.35 }, extra = { 0.75, 0.75, 0.75 },
        done = { 0.35, 0.85, 0.35 }, stage = { 0, 0, 0, 0.5 } },
    arcane = { paper = { 0.12, 0.09, 0.22, 0.96 }, outer = { 0.05, 0.03, 0.12, 1 }, inner = { 0.55, 0.49, 0.96, 0.8 },
        verb = { 0.7, 0.62, 1 }, ink = { 0.93, 0.9, 1 }, quest = { 0.75, 0.68, 1 }, extra = { 0.78, 0.74, 0.92 },
        done = { 0.45, 0.9, 0.55 }, stage = { 0.04, 0.02, 0.1, 0.55 } },
    forest = { paper = { 0.07, 0.15, 0.1, 0.96 }, outer = { 0.02, 0.07, 0.04, 1 }, inner = { 0.45, 0.75, 0.4, 0.8 },
        verb = { 0.6, 0.9, 0.5 }, ink = { 0.9, 0.96, 0.88 }, quest = { 0.65, 0.85, 0.5 }, extra = { 0.75, 0.85, 0.72 },
        done = { 0.5, 0.95, 0.5 }, stage = { 0.02, 0.06, 0.03, 0.55 } },
    crimson = { paper = { 0.17, 0.07, 0.07, 0.96 }, outer = { 0.08, 0.02, 0.02, 1 }, inner = { 0.85, 0.35, 0.3, 0.8 },
        verb = { 1, 0.55, 0.45 }, ink = { 0.98, 0.9, 0.88 }, quest = { 0.95, 0.65, 0.5 }, extra = { 0.88, 0.78, 0.75 },
        done = { 0.5, 0.9, 0.5 }, stage = { 0.08, 0.02, 0.02, 0.55 } },
}
Tracker.CardThemes = { "parchment", "dark", "arcane", "forest", "crimson" }

local function buildPanel()
    panel = CreateFrame("Frame", "QuestScopeObjectivePanel", UIParent)
    panel:SetFrameStrata("TOOLTIP")
    panel:SetClampedToScreen(true)
    panel:EnableMouse(false)
    panel:SetWidth(CARD_WIDTH)
    local paper = panel:CreateTexture(nil, "BACKGROUND")
    paper:SetAllPoints()
    panel.Paper = paper

    -- Çift çerçeve: dış koyu kahve, iç altın
    local function frameLines(inset)
        local list = {}
        local function line(point1, point2, w, h)
            local t = panel:CreateTexture(nil, "BORDER")
            list[#list + 1] = t
            t:SetPoint(point1, panel, point1, point1:find("RIGHT") and -inset or inset, point1:find("TOP") and -inset or inset)
            t:SetPoint(point2, panel, point2, point2:find("RIGHT") and -inset or inset, point2:find("TOP") and -inset or inset)
            if w then t:SetWidth(w) end
            if h then t:SetHeight(h) end
        end
        line("TOPLEFT", "TOPRIGHT", nil, 1)
        line("BOTTOMLEFT", "BOTTOMRIGHT", nil, 1)
        line("TOPLEFT", "BOTTOMLEFT", 1, nil)
        line("TOPRIGHT", "BOTTOMRIGHT", 1, nil)
        return list
    end
    panel.Outer = frameLines(0)
    panel.Inner = frameLines(3)

    panel.Verb = panel:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
    panel.Verb:SetPoint("TOP", panel, "TOP", 0, -CARD_PAD)
    panel.Verb:SetTextColor(0.15, 0.32, 0.7)
    panel.Name = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    panel.Name:SetWidth(CARD_WIDTH - CARD_PAD * 2)
    panel.Name:SetTextColor(INK[1], INK[2], INK[3])
    panel.Name:SetWordWrap(true)

    -- Görsel alanı: koyu zemin + model (yoksa büyük simge)
    panel.Stage = panel:CreateTexture(nil, "ARTWORK")
    panel.Stage:SetColorTexture(0.08, 0.06, 0.04, 0.55)
    panel.IconBack = panel:CreateTexture(nil, "ARTWORK", nil, 1)
    panel.IconBack:SetColorTexture(0.12, 0.08, 0.04, 1)
    panel.Icon = panel:CreateTexture(nil, "ARTWORK", nil, 2)
    panel.Icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    local ok, model = pcall(CreateFrame, "PlayerModel", nil, panel)
    if ok and model then
        panel.Model = model
        model:SetFrameLevel(panel:GetFrameLevel() + 2)
        -- Model yüklenince yüz portresine yakınlaştır (yüklenmeden önce çağrılan ayar kaybolabilir)
        model:SetScript("OnModelLoaded", function(self)
            if self.SetPortraitZoom then pcall(self.SetPortraitZoom, self, 0.8) end
            if self.SetCamera then pcall(self.SetCamera, self, 0) end
            if self.SetRotation then pcall(self.SetRotation, self, 0.35) end
        end)
    end

    panel.Target = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    panel.Target:SetWidth(CARD_WIDTH - CARD_PAD * 2)
    panel.Target:SetTextColor(INK[1], INK[2], INK[3])
    panel.Quest = panel:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
    panel.Quest:SetWidth(CARD_WIDTH - CARD_PAD * 2)
    panel.Quest:SetWordWrap(false)
    panel.Quest:SetTextColor(0.5, 0.33, 0.1)
    panel.Count = panel:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
    panel.Count:SetTextColor(INK[1], INK[2], INK[3])
    panel.Extra = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    panel.Extra:SetWidth(CARD_WIDTH - CARD_PAD * 2)
    panel.Extra:SetTextColor(0.4, 0.28, 0.12)
    panel.Extra:SetWordWrap(true)
    -- Portre / simge alanı tıklanabilir: yön oku bu göreve döner
    local click = CreateFrame("Button", nil, panel)
    click:SetFrameLevel(panel:GetFrameLevel() + 6)
    click:RegisterForClicks("LeftButtonUp")
    local glow = click:CreateTexture(nil, "OVERLAY")
    glow:SetAllPoints()
    glow:SetColorTexture(1, 1, 1, 0.14)
    glow:Hide()
    click.Glow = glow
    click:SetScript("OnEnter", function(self)
        self.Glow:Show()
        local cx = panel:GetCenter()
        local half = (UIParent:GetWidth() or 0) / 2
        GameTooltip:SetOwner(self, (cx and cx > half) and "ANCHOR_LEFT" or "ANCHOR_RIGHT")
        local quest = panel.qsQuest
        local title = quest and (quest.name or (QS.QuestieAdapter and QS.QuestieAdapter.GetQuestName and QS.QuestieAdapter:GetQuestName(quest.id)))
        if title then GameTooltip:AddLine(title, 1, 0.82, 0, true) end
        GameTooltip:AddLine(L["Yön okunu bu göreve çevir"], 0.8, 0.8, 0.8, true)
        GameTooltip:Show()
    end)
    click:SetScript("OnLeave", function(self)
        self.Glow:Hide()
        GameTooltip:Hide()
    end)
    click:SetScript("OnClick", function()
        local quest = panel.qsQuest
        if quest then focusQuest(quest.id) end
    end)
    click:Hide()
    panel.Click = click
    panel.BarBG = panel:CreateTexture(nil, "ARTWORK")
    panel.BarFill = panel:CreateTexture(nil, "ARTWORK", nil, 1)
    panel:Hide()
end

local function hideObjectivePanel()
    if panel then
        panel:Hide()
        if panel.Model then panel.Model:ClearModel() end
        panel.qsNpc = nil -- model boşaltıldı: sonraki gösterimde yeniden yüklenmeli
    end
end

local function stripCount(text)
    text = gsub(text or "", ":?%s*%d+/%d+%s*$", "")
    return text
end

local function applyTheme(name)
    local theme = THEMES[name] or THEMES.parchment
    local paper = theme.paper
    if paper == "parchment" then
        panel.Paper:SetTexture("Interface\\AddOns\\" .. addonName .. "\\Media\\parchment")
        panel.Paper:SetVertexColor(1, 1, 1, 1)
    else
        panel.Paper:SetColorTexture(paper[1], paper[2], paper[3], paper[4])
    end
    for _, t in ipairs(panel.Outer) do t:SetColorTexture(unpack(theme.outer)) end
    for _, t in ipairs(panel.Inner) do t:SetColorTexture(unpack(theme.inner)) end
    panel.Verb:SetTextColor(unpack(theme.verb))
    panel.Name:SetTextColor(unpack(theme.ink))
    panel.Target:SetTextColor(unpack(theme.ink))
    panel.Quest:SetTextColor(unpack(theme.quest))
    panel.Extra:SetTextColor(unpack(theme.extra))
    panel.Stage:SetColorTexture(unpack(theme.stage))
    panel.BarBG:SetColorTexture(unpack(theme.stage))
    panel.BarBG:SetAlpha(1)
    panel.BarFill:SetColorTexture(theme.verb[1], theme.verb[2], theme.verb[3], 1)
    return theme
end

local function setText(fontString, width, justify, wrap)
    fontString:ClearAllPoints()
    fontString:SetWidth(width)
    fontString:SetJustifyH(justify)
    fontString:SetWordWrap(wrap)
    fontString:Show()
end

-- Modeli verilen çerçeveye oturtur; yüklenirse true. Aynı yaratık için yeniden yüklemez (titreşimi önler).
local function placeModel(visual, c, anchor, x1, y1, x2, y2)
    local m = panel.Model
    if not (m and visual.npcID and not (c and c.cardModel == false)) then
        if m then m:Hide(); panel.qsNpc = nil end
        return false
    end
    m:ClearAllPoints()
    m:SetPoint("TOPLEFT", anchor, "TOPLEFT", x1, y1)
    m:SetPoint("BOTTOMRIGHT", anchor, "BOTTOMRIGHT", x2, y2)
    local ok = true
    if panel.qsNpc ~= visual.npcID then
        m:ClearModel()
        ok = pcall(m.SetCreature, m, visual.npcID)
        if ok then
            panel.qsNpc = visual.npcID
            if m.SetPortraitZoom then pcall(m.SetPortraitZoom, m, 0.8) end
        end
    end
    if ok then m:Show() else m:Hide(); panel.qsNpc = nil end
    return ok
end

local function placeIcon(texture, size, point, anchor, relPoint, x, y)
    panel.Icon:SetTexture(texture)
    panel.Icon:ClearAllPoints()
    panel.Icon:SetSize(size, size)
    panel.Icon:SetPoint(point, anchor, relPoint, x, y)
    panel.IconBack:ClearAllPoints()
    panel.IconBack:SetPoint("TOPLEFT", panel.Icon, "TOPLEFT", -2, 2)
    panel.IconBack:SetPoint("BOTTOMRIGHT", panel.Icon, "BOTTOMRIGHT", 2, -2)
    panel.Icon:Show()
    panel.IconBack:Show()
end

-- Tıklama alanını verilen bölgenin üstüne oturtur.
local function placeClick(region, grow)
    grow = grow or 0
    panel.Click:ClearAllPoints()
    panel.Click:SetPoint("TOPLEFT", region, "TOPLEFT", -grow, grow)
    panel.Click:SetPoint("BOTTOMRIGHT", region, "BOTTOMRIGHT", grow, -grow)
    panel.Click:Show()
end

local function placeBar(y, width, fraction)
    panel.BarBG:ClearAllPoints()
    panel.BarBG:SetPoint("TOPLEFT", panel, "TOPLEFT", CARD_PAD, -y)
    panel.BarBG:SetSize(width, 6)
    panel.BarBG:Show()
    panel.BarFill:ClearAllPoints()
    panel.BarFill:SetPoint("TOPLEFT", panel.BarBG, "TOPLEFT", 0, 0)
    panel.BarFill:SetSize(max(1, width * fraction), 6)
    panel.BarFill:SetShown(fraction > 0)
end

-- Ek hedef satırlarını (varsa) verilen yere koyar; kullanılan yüksekliği döndürür.
local function placeExtras(ctx, x, y, width, justify)
    if #ctx.extras == 0 then panel.Extra:Hide(); return 0 end
    setText(panel.Extra, width, justify, true)
    panel.Extra:SetPoint("TOPLEFT", panel, "TOPLEFT", x, -y)
    panel.Extra:SetText(table.concat(ctx.extras, "\n"))
    return panel.Extra:GetStringHeight() + 4
end

local LAYOUTS = {}

-- Dikey "aranıyor" afişi
LAYOUTS.poster = function(ctx)
    local width = 180
    local inner = width - CARD_PAD * 2
    panel:SetWidth(width)
    local y = CARD_PAD
    panel.Verb:SetPoint("TOP", panel, "TOP", 0, -y)
    panel.Verb:SetText(ctx.verb)
    panel.Verb:Show()
    y = y + panel.Verb:GetStringHeight() + 3
    setText(panel.Name, inner, "CENTER", true)
    panel.Name:SetPoint("TOP", panel, "TOP", 0, -y)
    panel.Name:SetText(ctx.name)
    y = y + panel.Name:GetStringHeight() + 8

    local stageH = ctx.stageHeight
    panel.Stage:ClearAllPoints()
    panel.Stage:SetPoint("TOPLEFT", panel, "TOPLEFT", CARD_PAD, -y)
    panel.Stage:SetSize(inner, stageH)
    panel.Stage:Show()
    if placeModel(ctx.visual, ctx.c, panel.Stage, 36, -2, -2, 2) then
        placeIcon(ctx.icon, 30, "TOPLEFT", panel.Stage, "TOPLEFT", 5, -5)
    else
        placeIcon(ctx.icon, 48, "CENTER", panel.Stage, "CENTER", 0, 0)
    end
    placeClick(panel.Stage)
    y = y + stageH + 6

    if ctx.visual.npcName then
        setText(panel.Target, inner, "CENTER", false)
        panel.Target:SetPoint("TOP", panel, "TOP", 0, -y)
        panel.Target:SetText(ctx.visual.npcName)
        y = y + panel.Target:GetStringHeight() + 2
    else
        panel.Target:Hide()
    end
    setText(panel.Quest, inner, "CENTER", false)
    panel.Quest:SetPoint("TOP", panel, "TOP", 0, -y)
    panel.Quest:SetText(ctx.quest.title)
    y = y + panel.Quest:GetStringHeight() + 4
    panel.Count:ClearAllPoints()
    panel.Count:SetPoint("TOP", panel, "TOP", 0, -y)
    panel.Count:Show()
    y = y + panel.Count:GetStringHeight() + 4
    y = y + placeExtras(ctx, CARD_PAD, y, inner, "CENTER")
    panel:SetHeight(y + CARD_PAD - 4)
end

-- Yatay geniş kart: solda model, sağda metinler
LAYOUTS.wide = function(ctx)
    local width, stageW = 300, 104
    panel:SetWidth(width)
    local stageH = max(76, ctx.stageHeight)
    panel.Stage:ClearAllPoints()
    panel.Stage:SetPoint("TOPLEFT", panel, "TOPLEFT", CARD_PAD, -CARD_PAD)
    panel.Stage:SetSize(stageW, stageH)
    panel.Stage:Show()
    if placeModel(ctx.visual, ctx.c, panel.Stage, 2, -2, -2, 2) then
        placeIcon(ctx.icon, 26, "TOPLEFT", panel.Stage, "TOPLEFT", 5, -5)
    else
        placeIcon(ctx.icon, 44, "CENTER", panel.Stage, "CENTER", 0, 0)
    end

    placeClick(panel.Stage)
    local x0 = CARD_PAD + stageW + 10
    local colW = width - x0 - CARD_PAD
    local y = CARD_PAD
    panel.Verb:SetPoint("TOPLEFT", panel, "TOPLEFT", x0, -y)
    panel.Verb:SetText(ctx.verb)
    panel.Verb:Show()
    y = y + panel.Verb:GetStringHeight() + 3
    setText(panel.Name, colW, "LEFT", true)
    panel.Name:SetPoint("TOPLEFT", panel, "TOPLEFT", x0, -y)
    panel.Name:SetText(ctx.name)
    y = y + panel.Name:GetStringHeight() + 6
    if ctx.visual.npcName then
        setText(panel.Target, colW, "LEFT", false)
        panel.Target:SetPoint("TOPLEFT", panel, "TOPLEFT", x0, -y)
        panel.Target:SetText(ctx.visual.npcName)
        y = y + panel.Target:GetStringHeight() + 2
    else
        panel.Target:Hide()
    end
    setText(panel.Quest, colW, "LEFT", false)
    panel.Quest:SetPoint("TOPLEFT", panel, "TOPLEFT", x0, -y)
    panel.Quest:SetText(ctx.quest.title)
    y = y + panel.Quest:GetStringHeight() + 4
    panel.Count:ClearAllPoints()
    panel.Count:SetPoint("TOPLEFT", panel, "TOPLEFT", x0, -y)
    panel.Count:Show()
    y = y + panel.Count:GetStringHeight()
    y = max(y, CARD_PAD + stageH) + 6
    y = y + placeExtras(ctx, CARD_PAD, y, width - CARD_PAD * 2, "LEFT")
    panel:SetHeight(y + CARD_PAD - 6)
end

-- Kompakt: simge + ad + sayaç + ilerleme çubuğu
LAYOUTS.compact = function(ctx)
    local width = 240
    panel:SetWidth(width)
    if panel.Model then panel.Model:Hide(); panel.qsNpc = nil end
    placeIcon(ctx.icon, 36, "TOPLEFT", panel, "TOPLEFT", CARD_PAD, -CARD_PAD)
    placeClick(panel.Icon, 2)
    local x0 = CARD_PAD + 36 + 8
    panel.Verb:SetPoint("TOPLEFT", panel, "TOPLEFT", x0, -CARD_PAD)
    panel.Verb:SetText(ctx.verb)
    panel.Verb:Show()
    panel.Count:ClearAllPoints()
    panel.Count:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -CARD_PAD, -CARD_PAD)
    panel.Count:Show()
    local nameW = width - x0 - CARD_PAD - panel.Count:GetStringWidth() - 6
    setText(panel.Name, nameW, "LEFT", false)
    panel.Name:SetPoint("TOPLEFT", panel.Verb, "BOTTOMLEFT", 0, -2)
    panel.Name:SetText(ctx.name)
    panel.Target:Hide()
    panel.Quest:Hide()
    local y = CARD_PAD + 36 + 8
    placeBar(y, width - CARD_PAD * 2, ctx.fraction)
    y = y + 6 + 6
    y = y + placeExtras(ctx, CARD_PAD, y, width - CARD_PAD * 2, "LEFT")
    panel:SetHeight(y + CARD_PAD - 6)
end

-- Minimal: tek satır ad + sayaç ve ince çubuk
LAYOUTS.minimal = function(ctx)
    local width = 210
    panel:SetWidth(width)
    if panel.Model then panel.Model:Hide(); panel.qsNpc = nil end
    panel.Verb:Hide()
    panel.Target:Hide()
    panel.Quest:Hide()
    placeClick(panel) -- minimal kartta tüm kart tıklanabilir
    panel.Count:ClearAllPoints()
    panel.Count:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -CARD_PAD, -CARD_PAD + 2)
    panel.Count:Show()
    setText(panel.Name, width - CARD_PAD * 2 - panel.Count:GetStringWidth() - 6, "LEFT", false)
    panel.Name:SetPoint("TOPLEFT", panel, "TOPLEFT", CARD_PAD, -CARD_PAD)
    panel.Name:SetText(ctx.name)
    local y = CARD_PAD + max(panel.Name:GetStringHeight(), panel.Count:GetStringHeight()) + 5
    placeBar(y, width - CARD_PAD * 2, ctx.fraction)
    y = y + 6 + 4
    y = y + placeExtras(ctx, CARD_PAD, y, width - CARD_PAD * 2, "LEFT")
    panel:SetHeight(y + CARD_PAD - 4)
end
Tracker.CardLayouts = { "poster", "wide", "compact", "minimal" }

local function showObjectivePanel(quest)
    if not panel then buildPanel() end
    local c = cfg()
    local theme = applyTheme(c and c.cardTheme)
    local rpg = QS.db.settings.rpgMode == true

    -- Öncelikli hedef: ilk bitmemiş, yoksa ilk
    local primary
    for _, objective in ipairs(quest.objectives) do
        if not objective.finished then primary = objective break end
    end
    primary = primary or quest.objectives[1]
    local visual = objectiveVisual(quest)
    local otype = primary and primary.type or "item"

    local name = primary and stripCount(primary.text) or quest.title
    if name == "" then name = quest.title end

    -- Sayaç metni ve rengi
    local countText, countColor = "", theme.ink
    if quest.ready then
        countText, countColor = L["Teslime hazır"], theme.done
    elseif primary and primary.total and not rpg then
        countText = format("%d/%d", primary.current, primary.total)
    elseif primary and primary.finished then
        countText, countColor = "1/1", theme.done
    elseif not rpg then
        countText = "0/1"
    end
    panel.Count:SetText(countText)
    panel.Count:SetTextColor(unpack(countColor))

    local fraction = 0
    if quest.ready or (primary and primary.finished) then
        fraction = 1
    elseif primary and primary.progress then
        fraction = primary.progress
    end

    local extras = {}
    if not quest.ready then
        for _, objective in ipairs(quest.objectives) do
            if objective ~= primary then
                local text = objective.text
                if objective.total and not rpg then text = format("%s %d/%d", text, objective.current, objective.total) end
                extras[#extras + 1] = (objective.finished and hex(theme.done[1], theme.done[2], theme.done[3]) or "") .. "- " .. text .. (objective.finished and "|r" or "")
            end
        end
    end

    -- Her yerleşim kullanacağı parçaları kendisi gösterir
    panel.qsQuest = quest
    panel.Stage:Hide(); panel.Icon:Hide(); panel.IconBack:Hide()
    panel.BarBG:Hide(); panel.BarFill:Hide(); panel.Click:Hide()
    for _, region in ipairs({ panel.Verb, panel.Name, panel.Target, panel.Quest, panel.Count, panel.Extra }) do
        region:ClearAllPoints()
    end

    local layout = LAYOUTS[c and c.cardLayout] or LAYOUTS.poster
    layout({
        quest = quest, primary = primary, visual = visual, theme = theme, c = c,
        verb = L[VERBS[otype] or "GÖREV"], name = name, fraction = fraction, extras = extras,
        icon = visual.icon or quest.itemTex or FALLBACK_ICONS[otype] or FALLBACK_ICONS.item,
        stageHeight = c and c.cardStage or 92,
    })

    -- Takipçiye yapışır: ekranın sağ yarısındaysa soluna, sol yarısındaysa sağına
    local ratio = frame:GetEffectiveScale() / UIParent:GetEffectiveScale()
    local centerX = (frame:GetCenter() or 0) * ratio
    panel:SetScale(frame:GetScale() * (c and c.cardScale or 1))
    panel:SetAlpha(frame:GetAlpha())
    panel:ClearAllPoints()
    local side = c and c.cardSide or "auto"
    if side == "auto" then side = (centerX > UIParent:GetWidth() / 2) and "left" or "right" end
    if side == "left" then
        panel:SetPoint("TOPRIGHT", frame, "TOPLEFT", -4, 0)
    else
        panel:SetPoint("TOPLEFT", frame, "TOPRIGHT", 4, 0)
    end
    panel:Show()
end

-- Aktif (süper-izlenen) görevin hedef kartını sabit olarak gösterir/gizler.
local function updateObjectiveCard()
    local active
    for _, quest in ipairs(model.quests) do
        if quest.super then active = quest break end
    end
    -- Oyun yeni açıldığında odaklanmış görev olmayabilir: izlenen ilk göreve (yoksa listedeki ilk göreve) dön
    if not active then
        for _, quest in ipairs(model.quests) do
            if quest.watched then active = quest break end
        end
        active = active or model.quests[1]
    end
    local c = cfg()
    if not (active and frame and Tracker.enabled and frame:IsShown() and not frame.qsSavedHeight
        and c and c.objectiveCard ~= false) then
        hideObjectivePanel()
        return
    end
    showObjectivePanel(active)
end

local function createPinButton(line)
    local pin = CreateFrame("Button", nil, line)
    pin:SetSize(16, 16)
    pin:SetNormalTexture("Interface\\Icons\\INV_Misc_Map_01")
    pin:GetNormalTexture():SetTexCoord(0.08, 0.92, 0.08, 0.92)
    pin:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
    pin:SetScript("OnClick", function(self)
        local quest = self:GetParent().qsQuest
        if quest then focusQuest(quest.id) end
    end)
    pin:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:SetText(L["Odakla (haritada işaretle)"])
        GameTooltip:Show()
    end)
    pin:SetScript("OnLeave", function() GameTooltip:Hide() end)
    return pin
end

-- Güvenli eşya düğmesi: savaş dışında oluşturulur ve değiştirilir.
local function createItemButton(line)
    local ok, button = pcall(CreateFrame, "Button", nil, line, "SecureActionButtonTemplate")
    if not (ok and button) then return nil end
    button:SetSize(18, 18)
    button:RegisterForClicks("AnyUp", "AnyDown")
    button.Icon = button:CreateTexture(nil, "ARTWORK")
    button.Icon:SetAllPoints()
    button.Icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    button:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
    button:SetScript("OnEnter", function(self)
        if self.qsLink then
            GameTooltip:SetOwner(self, "ANCHOR_LEFT")
            GameTooltip:SetHyperlink(self.qsLink)
            GameTooltip:Show()
        end
    end)
    button:SetScript("OnLeave", function() GameTooltip:Hide() end)
    return button
end

local function acquire(kind)
    used[kind] = used[kind] + 1
    local pool = pools[kind]
    local line = pool[used[kind]]
    if not line then
        line = CreateFrame("Button", nil, content)
        line:RegisterForClicks("LeftButtonUp", "RightButtonUp")
        local font = FONTS[kind]
        line.Text = line:CreateFontString(nil, "ARTWORK", font[1])
        line.Text:SetJustifyH("LEFT")
        line.Text:SetJustifyV("TOP")
        line.Text:SetWordWrap(true)
        UI:StyleText(line.Text, font[2])
        line.Bg = line:CreateTexture(nil, "BACKGROUND")
        line.Bg:SetAllPoints()
        line.Bg:SetColorTexture(1, 1, 1, 0.1)
        line.Bg:Hide()
        if kind == "header" then
            line.Strip = line:CreateTexture(nil, "BACKGROUND", nil, 1)
            line.Strip:SetAllPoints()
            line.Strip:SetTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight")
            line.Strip:SetBlendMode("ADD")
            line.Strip:SetVertexColor(1, 0.82, 0.25, 0.4)
        elseif kind == "step" then
            line.Rail = line:CreateTexture(nil, "BACKGROUND", nil, 2)
            line.Rail:SetColorTexture(1, 1, 1, 1)
            line.Dot = line:CreateTexture(nil, "ARTWORK")
        elseif kind == "title" then
            -- Aktif (odaklanılan) görev: ince çerçeveli kart + sol kenarda nabız gibi atan şerit
            line.Glow = line:CreateTexture(nil, "BACKGROUND", nil, -1)
            line.Glow:SetColorTexture(0.55, 0.49, 0.96, 0.07)
            if line.Glow.SetGradient and CreateColor then
                pcall(line.Glow.SetGradient, line.Glow, "HORIZONTAL", CreateColor(0.55, 0.49, 0.96, 0.16), CreateColor(0.55, 0.49, 0.96, 0))
            end
            line.EdgeT = line:CreateTexture(nil, "BACKGROUND", nil, 1)
            line.EdgeB = line:CreateTexture(nil, "BACKGROUND", nil, 1)
            line.EdgeR = line:CreateTexture(nil, "BACKGROUND", nil, 1)
            for _, edge in ipairs({ line.EdgeT, line.EdgeB, line.EdgeR }) do
                edge:SetColorTexture(0.55, 0.49, 0.96, 0.55)
            end
            line.EdgeT:SetHeight(1)
            line.EdgeB:SetHeight(1)
            line.EdgeR:SetWidth(1)
            line.Accent = line:CreateTexture(nil, "BACKGROUND", nil, 2)
            line.Accent:SetColorTexture(0.55, 0.49, 0.96, 0.85)
            line.Accent:SetWidth(2)
            local ok, group = pcall(line.Accent.CreateAnimationGroup, line.Accent)
            if ok and group then
                group:SetLooping("BOUNCE")
                local pulse = group:CreateAnimation("Alpha")
                pulse:SetFromAlpha(1)
                pulse:SetToAlpha(0.25)
                pulse:SetDuration(0.9)
                pulse:SetSmoothing("IN_OUT")
                line.AccentAnim = group
            end
            line.Sep = line:CreateTexture(nil, "BACKGROUND")
            -- Özel ayraç: ortada küçük elmas, iki yana doğru sönen altın çizgi
            line.SepR = line:CreateTexture(nil, "BACKGROUND")
            line.SepD = line:CreateTexture(nil, "BACKGROUND")
            local function fade(texture, leftToRight)
                texture:SetHeight(1)
                texture:SetColorTexture(1, 0.82, 0.3, 0.5)
                if texture.SetGradient and CreateColor then
                    local clear, gold = CreateColor(1, 0.82, 0.3, 0), CreateColor(1, 0.82, 0.3, 0.55)
                    pcall(texture.SetGradient, texture, "HORIZONTAL", leftToRight and clear or gold, leftToRight and gold or clear)
                end
            end
            fade(line.Sep, true)
            fade(line.SepR, false)
            line.SepD:SetSize(5, 5)
            line.SepD:SetColorTexture(1, 0.82, 0.3, 0.8)
            if line.SepD.SetRotation then line.SepD:SetRotation(math.rad(45)) end
            line.Pin = createPinButton(line)
            line.Fold = CreateFrame("Button", nil, line)
            line.Fold:SetSize(14, 14)
            line.Fold:SetHighlightTexture("Interface\\Buttons\\UI-PlusButton-Hilight", "ADD")
            line.Fold:SetScript("OnClick", function(self)
                local quest = self:GetParent().qsQuest
                if quest then toggleQuestFold(quest.id) end
            end)
            line.Fold:SetScript("OnEnter", function(self)
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                GameTooltip:SetText(self.qsFolded and L["Görevi aç"] or L["Görevi katla"])
                GameTooltip:Show()
            end)
            line.Fold:SetScript("OnLeave", function() GameTooltip:Hide() end)
            line.Check = line:CreateTexture(nil, "OVERLAY")
            line.Check:SetSize(14, 14)
            line.Check:SetTexture("Interface\\RaidFrame\\ReadyCheck-Ready")
        end
        line:SetScript("OnClick", onLineClick)
        pool[used[kind]] = line
    end
    line.qsKind, line.qsQuest, line.qsZone = kind, nil, nil
    line.Bg:Hide()
    if line.Bar then line.Bar:Hide() end
    if line.Check then line.Check:Hide() end
    if line.Sep then line.Sep:Hide(); line.SepR:Hide(); line.SepD:Hide(); line.Glow:Hide(); line.Accent:Hide(); line.EdgeT:Hide(); line.EdgeB:Hide(); line.EdgeR:Hide()
        if line.AccentAnim then line.AccentAnim:Stop() end
    end
    if line.Strip then line.Strip:SetShown(not UI:GetStyle().minimalist) end
    line:Show()
    return line
end

-- Satırı yerleştirir; metin yüksekliğini hesaplayıp satır yüksekliğini döndürür.
local function place(line, y, indent, textWidth, extra, reserve)
    line:ClearAllPoints()
    line:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -y)
    line:SetPoint("TOPRIGHT", content, "TOPRIGHT", 0, -y)
    line.Text:ClearAllPoints()
    line.Text:SetPoint("TOPLEFT", line, "TOPLEFT", indent, -2)
    line.Text:SetWidth(max(20, textWidth - indent - (reserve or 0)))
    local height = max(line.Text:GetStringHeight() + 4, 16) + (extra or 0)
    line:SetHeight(height)
    return height
end

local function matches(quest, search)
    if find(lower(quest.title), search, 1, true) then return true end
    for _, objective in ipairs(quest.objectives) do
        if find(lower(objective.text), search, 1, true) then return true end
    end
    return false
end

local function emptyMessage(c)
    if searchText ~= "" then return L["Eşleşen görev yok."] end
    if c.thisZoneOnly then return L["Bu bölgede görev yok."] end
    if c.watchedOnly then
        return L["İzlenen görev yok. Görev günlüğünden izlemeye alın veya filtre menüsünde 'Yalnızca izlenen görevler' seçeneğini kapatın."]
    end
    return L["Aktif görev yok."]
end

-- Çubuk rengi: kırmızı (0) -> sarı -> yeşil (1)
local function progressColor(fraction)
    if fraction < 0.5 then return 1, fraction * 2, 0 end
    return (1 - fraction) * 2, 1, 0
end

-- Başlık satırı: seviye/etiket + renkli başlık, harita/odak ikonu, eşya ikonu, onay işareti
local function renderTitle(quest, y, indent, textWidth, rpg, folded)
    local line = acquire("title")
    line.qsQuest = quest
    local tagText = ""
    if not rpg and type(quest.level) == "number" and quest.level > 0 then
        tagText = format("[%d%s] ", quest.level, quest.tag)
    elseif quest.tag ~= "" then
        tagText = format("[%s] ", quest.tag)
    end
    local marker = quest.super and "|TInterface\\ChatFrame\\ChatFrameExpandArrow:12:12:0:0|t " or ""
    local suffix = ""
    if folded then
        suffix = quest.ready and (" |cff40ff40" .. L["hazır"] .. "|r") or format(" |cffa0a0a0(%d%%)|r", overallPercent(quest))
    end
    line.Fold.qsFolded = folded and true or false
    line.Fold:SetNormalTexture(folded and "Interface\\Buttons\\UI-PlusButton-Up" or "Interface\\Buttons\\UI-MinusButton-Up")
    line.Fold:SetPushedTexture(folded and "Interface\\Buttons\\UI-PlusButton-Down" or "Interface\\Buttons\\UI-MinusButton-Down")
    line.Fold:ClearAllPoints()
    line.Fold:SetPoint("TOPLEFT", line, "TOPLEFT", indent - 3, -1)
    line.Text:SetText(marker .. tagText .. quest.title .. suffix)
    tint(line.Text, difficultyColor(quest.difficulty))
    line.Bg:Hide()

    -- Sağdaki simgeler (sağdan sola): odak ikonu, eşya, onay
    local right = 2
    line.Pin:ClearAllPoints()
    line.Pin:SetPoint("TOPRIGHT", line, "TOPRIGHT", -right, -1)
    line.Pin:Show()
    right = right + 18

    if not InCombatLockdown() then
        local wantItem = quest.itemLink and (not quest.ready or quest.itemShowDone)
        if wantItem then
            local button = line.Item or createItemButton(line)
            line.Item = button
            if button then
                button.Icon:SetTexture(quest.itemTex)
                button:SetAttribute("type", "item")
                button:SetAttribute("item", quest.itemLink)
                button.qsLink = quest.itemLink
                button:ClearAllPoints()
                button:SetPoint("TOPRIGHT", line, "TOPRIGHT", -right, 0)
                button:Show()
                right = right + 20
            end
        elseif line.Item then
            line.Item:Hide()
        end
    elseif line.Item and line.Item:IsShown() then
        right = right + 20
    end

    if quest.ready then
        line.Check:ClearAllPoints()
        line.Check:SetPoint("TOPRIGHT", line, "TOPRIGHT", -right, -2)
        line.Check:Show()
        right = right + 16
    end

    return place(line, y, indent + 14, textWidth, 0, right)
end

local function renderObjective(quest, index, objective, y, indent, textWidth)
    local row = acquire("objective")
    row.qsQuest = quest
    row.Text:SetText(objective.text)
    if objective.finished then
        tint(row.Text, 0.55, 0.8, 0.55)
    else
        tint(row.Text, 0.9, 0.9, 0.9)
    end

    local hasBar = objective.progress ~= nil and not objective.finished
    local height
    if hasBar then
        height = place(row, y, indent, textWidth, 16)
        local bar = row.Bar
        if not bar then
            bar = UI.CreateAnimatedProgressBar(row, 100, 12, "RIGHT")
            row.Bar = bar
        end
        bar:ClearAllPoints()
        bar:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", indent + 4, 2)
        bar:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", -6, 2)
        bar:SetHeight(12)
        bar:SetStatusBarColor(progressColor(objective.progress))
        bar:Show()
        local key = quest.id .. ":" .. index
        local previous = lastProgress[key]
        bar:SetValues(previous or objective.current, objective.total, true)
        if previous and previous ~= objective.current then bar:SetValues(objective.current, objective.total) end
        lastProgress[key] = objective.current
        if QS.db.settings.rpgMode == true then bar:SetLabel(" ") else bar:SetLabel(nil) end
    else
        height = place(row, y, indent, textWidth)
    end
    return height
end

-- Zincir zaman çizgisi: dikey ray + durum noktaları; bulunulan adım ok ikonuyla vurgulanır.
local DOT_TEXTURES = {
    done = "Interface\\COMMON\\Indicator-Green",
    open = "Interface\\COMMON\\Indicator-Yellow",
    locked = "Interface\\COMMON\\Indicator-Gray",
    gap = "Interface\\COMMON\\Indicator-Gray",
    current = "Interface\\ChatFrame\\ChatFrameExpandArrow",
}
local STEP_COLORS = {
    done = { 0.45, 0.72, 0.45 }, current = { 1, 0.82, 0 }, open = { 0.88, 0.88, 0.88 },
    locked = { 0.5, 0.5, 0.5 }, gap = { 0.45, 0.45, 0.45 },
}

local function renderStep(quest, entry, first, last, y, indent, textWidth)
    local line = acquire("step")
    local color = STEP_COLORS[entry.state]
    local current = entry.state == "current"
    if current then line.qsQuest = quest end

    if entry.state == "gap" then
        line.Text:SetText(format(L["… %d adım daha"], entry.count))
    else
        line.Text:SetText(entry.name)
    end
    tint(line.Text, color[1], color[2], color[3])

    local railX = indent + 6
    local height = place(line, y, indent + 18, textWidth)

    local size = current and 16 or 9
    line.Dot:ClearAllPoints()
    line.Dot:SetSize(size, size)
    line.Dot:SetPoint("CENTER", line, "TOPLEFT", railX, -9)
    line.Dot:SetTexture(DOT_TEXTURES[entry.state])
    if current then
        line.Dot:SetVertexColor(1, 0.82, 0)
    else
        line.Dot:SetVertexColor(1, 1, 1)
    end
    line.Dot:SetAlpha(entry.state == "gap" and 0.5 or 1)

    line.Rail:ClearAllPoints()
    line.Rail:SetWidth(2)
    line.Rail:SetPoint("TOPLEFT", line, "TOPLEFT", railX - 1, first and -9 or 0)
    line.Rail:SetPoint("BOTTOMLEFT", line, "BOTTOMLEFT", railX - 1, last and (height - 9) or 0)
    if entry.state == "done" then
        line.Rail:SetVertexColor(0.3, 0.6, 0.3, 0.9)
    else
        line.Rail:SetVertexColor(0.45, 0.45, 0.5, 0.7)
    end
    return height
end

local function renderTimeline(quest, y, indent, textWidth)
    local chain = quest.chain
    if not chain then return 0 end
    local start = y
    local head = acquire("note")
    head.qsQuest = quest
    head.Text:SetText(format(L["Zincir · adım %d/%d"], chain.index, chain.total))
    tint(head.Text, 0.62, 0.55, 0.96)
    y = y + place(head, y, indent, textWidth)
    for index, entry in ipairs(chain.steps) do
        y = y + renderStep(quest, entry, index == 1, index == #chain.steps, y, indent, textWidth)
    end
    return y - start
end

---------------------------------------------------------------------------
-- Çizim
---------------------------------------------------------------------------
function Tracker:Render()
    if not (frame and self.enabled and QS.db) then return end
    local c = cfg()
    local rpg = QS.db.settings.rpgMode == true

    for kind in pairs(used) do used[kind] = 0 end

    -- Başlık sayacı
    frame:SetTitle(format("QuestScope  |cffb0b0b0%d/%d|r", model.count, model.max))

    -- Filtre
    local visible = {}
    for _, quest in ipairs(model.quests) do
        local show
        if searchText ~= "" then
            show = matches(quest, searchText) -- arama tüm günlüğü kapsar
        else
            show = (not c.watchedOnly or quest.watched) and (not c.thisZoneOnly or quest.inZone)
        end
        if show and c.hideCompleted and quest.ready then show = false end
        if show then visible[#visible + 1] = quest end
    end

    -- Gruplama: oyuncunun bölgesi en üstte
    local groups = {}
    if c.groupByZone then
        local byName, ordered = {}, {}
        for _, quest in ipairs(visible) do
            local name = quest.zone or L["Diğer"]
            local group = byName[name]
            if not group then
                group = { name = name, quests = {}, current = false }
                byName[name] = group
                ordered[#ordered + 1] = group
            end
            group.quests[#group.quests + 1] = quest
            if quest.current then group.current = true end
        end
        for _, group in ipairs(ordered) do
            if group.current then groups[#groups + 1] = group end
        end
        for _, group in ipairs(ordered) do
            if not group.current then groups[#groups + 1] = group end
        end
    elseif #visible > 0 then
        groups[1] = { quests = visible }
    end

    local textWidth = scroll:GetWidth() - 22
    if textWidth < 60 then textWidth = frame:GetWidth() - 60 end

    local y = 0
    if #groups == 0 then
        local line = acquire("note")
        line.Text:SetText(emptyMessage(c))
        line.Text:SetTextColor(0.75, 0.75, 0.75)
        y = y + place(line, y, 4, textWidth)
    end

    for _, group in ipairs(groups) do
        local collapsed = group.name and c.collapsed[group.name]
        if group.name then
            local line = acquire("header")
            line.qsZone = group.name
            line.Text:SetText(format("%s %s (%d)", collapsed and "[+]" or "[-]", group.name, #group.quests))
            if group.current then
                line.Text:SetTextColor(1, 0.82, 0)
            else
                line.Text:SetTextColor(0.78, 0.7, 0.4)
            end
            y = y + place(line, y, 4, textWidth) + 2
        end

        if not collapsed then
            for questIndex, quest in ipairs(group.quests) do
                local indent = group.name and 10 or 2
                if questIndex > 1 then y = y + 9 end -- görevler arası boşluk + ayraç
                local titleY = y
                activeBlock = false -- koyu panelde yazılar normal renkte kalır
                local folded = c.collapsedQuests and c.collapsedQuests[quest.id] and true or false
                y = y + renderTitle(quest, y, indent, textWidth, rpg, folded)
                local title = pools.title[used.title]
                if questIndex > 1 then
                    local sepY = -(titleY - 5)
                    title.Sep:ClearAllPoints()
                    title.Sep:SetPoint("TOPLEFT", content, "TOPLEFT", 6, sepY)
                    title.Sep:SetPoint("TOPRIGHT", content, "TOP", -7, sepY)
                    title.SepR:ClearAllPoints()
                    title.SepR:SetPoint("TOPLEFT", content, "TOP", 7, sepY)
                    title.SepR:SetPoint("TOPRIGHT", content, "TOPRIGHT", -6, sepY)
                    title.SepD:ClearAllPoints()
                    title.SepD:SetPoint("CENTER", content, "TOP", 0, sepY - 0.5)
                    title.Sep:Show(); title.SepR:Show(); title.SepD:Show()
                end

                if not folded then
                    if quest.ready then
                        -- Tamamlandı: teslim NPC'si / bölgesi
                        local note = acquire("note")
                        note.qsQuest = quest
                        local turnIn = turnInInfo(quest.id)
                        local text = L["Teslim edin"]
                        if turnIn then
                            text = L["Teslim:"] .. " " .. (turnIn.name or "?") .. (turnIn.zone and (" (" .. turnIn.zone .. ")") or "")
                        end
                        note.Text:SetText(text)
                        tint(note.Text, 0.25, 1, 0.25)
                        y = y + place(note, y, indent + 10, textWidth)
                    else
                        for index, objective in ipairs(quest.objectives) do
                            y = y + renderObjective(quest, index, objective, y, indent + 10, textWidth)
                        end
                    end

                    local party = partyLine(quest, rpg)
                    if party then
                        local note = acquire("note")
                        note.qsQuest = quest
                        note.Text:SetText(party)
                        tint(note.Text, 0.55, 0.75, 1)
                        y = y + place(note, y, indent + 10, textWidth)
                    end
                    y = y + renderTimeline(quest, y, indent + 10, textWidth)
                end
                if quest.super then
                    -- Sakin vurgu: ince, sabit sol şerit + çok hafif sönen zemin
                    local top, bottom = -(titleY - 1), -(y + 1)
                    title.Glow:ClearAllPoints()
                    title.Glow:SetPoint("TOPLEFT", content, "TOPLEFT", 0, top)
                    title.Glow:SetPoint("BOTTOMRIGHT", content, "TOPRIGHT", 0, bottom)
                    title.Glow:Show()
                    title.Accent:ClearAllPoints()
                    title.Accent:SetPoint("TOPLEFT", content, "TOPLEFT", 0, top)
                    title.Accent:SetPoint("BOTTOMLEFT", content, "TOPLEFT", 0, bottom)
                    title.Accent:Show()
                end
                activeBlock = false
                y = y + 3
            end
            y = y + 4
        end
    end

    -- Kullanılmayan satırları gizle (güvenli eşya düğmeleri satırların çocuğudur; ebeveyn gizlenebilir)
    for kind, pool in pairs(pools) do
        for index = used[kind] + 1, #pool do
            pool[index]:Hide()
        end
    end
    scroll:SetContentHeight(y)
    updateObjectiveCard()
end

---------------------------------------------------------------------------
-- Yenileme (hata korumalı, debounce'lu)
---------------------------------------------------------------------------
local refreshPending, renderPending = false, false

function Tracker:Refresh()
    if not (frame and self.enabled) then return end
    local ok, result = pcall(buildModel)
    if ok and result then
        model = result
        broadcastProgress()
    elseif not ok then
        QS:Debug("Tracker modeli kurulamadı: %s", tostring(result))
    end
    self:Render()
end

function Tracker:ScheduleRefresh(delay)
    if refreshPending then return end
    refreshPending = true
    C_Timer.After(delay or 0.2, function()
        refreshPending = false
        Tracker:Refresh()
    end)
end

function Tracker:ScheduleRender()
    if renderPending then return end
    renderPending = true
    C_Timer.After(0.1, function()
        renderPending = false
        Tracker:Render()
    end)
end

---------------------------------------------------------------------------
-- Üst çubuk: kilit, filtre menüsü, dişli
---------------------------------------------------------------------------
local LOCK_LOCKED = "Interface\\Buttons\\LockButton-Locked-Up"
local LOCK_UNLOCKED = "Interface\\Buttons\\LockButton-Unlocked-Up"

local function applyLock()
    local locked = cfg().locked == true
    frame:SetDraggable(not locked)
    if frame.ResizeGrip then frame.ResizeGrip:SetShown(not locked) end
    local texture = locked and LOCK_LOCKED or LOCK_UNLOCKED
    lockButton:SetNormalTexture(texture)
    lockButton:SetPushedTexture(texture)
    lockButton:GetNormalTexture():SetTexCoord(0, 1, 0, 1)
    lockButton:GetPushedTexture():SetTexCoord(0, 1, 0, 1)
    UI.ApplyTheme(lockButton)
end

local function layoutBody()
    local c = cfg()
    local body = frame:GetBody()
    searchBox:ClearAllPoints()
    searchBox:SetPoint("TOPLEFT", body, "TOPLEFT", 0, 0)
    searchBox:SetPoint("TOPRIGHT", body, "TOPRIGHT", -2, 0)
    scroll:ClearAllPoints()
    scroll:SetPoint("TOPLEFT", searchBox, "BOTTOMLEFT", 0, -4)
    if c.showLegend then
        scroll:SetPoint("BOTTOMRIGHT", body, "BOTTOMRIGHT", 0, LEGEND_HEIGHT + 2)
        legendBand:Show()
        legend:Show()
    else
        scroll:SetPoint("BOTTOMRIGHT", body, "BOTTOMRIGHT", 0, 0)
        legendBand:Hide()
        legend:Hide()
    end
end

function Tracker:ShowFilterMenu(owner)
    UI:ShowMenu(owner, function()
        local c = cfg()
        return {
            { header = true, text = L["Filtreler"] },
            { text = L["Bölgeye Göre Grupla"], checked = c.groupByZone, keepOpen = true, onClick = function()
                c.groupByZone = not c.groupByZone
                Tracker:Render()
            end },
            { text = L["Sadece Bu Bölgedekiler (hedefi veya teslimi dahil)"], checked = c.thisZoneOnly, keepOpen = true, onClick = function()
                c.thisZoneOnly = not c.thisZoneOnly
                Tracker:Render()
            end },
            { text = L["Tamamlananları Gizle"], checked = c.hideCompleted, keepOpen = true, onClick = function()
                c.hideCompleted = not c.hideCompleted
                Tracker:Render()
            end },
            { text = L["Yalnızca izlenen görevler"], checked = c.watchedOnly, keepOpen = true, onClick = function()
                c.watchedOnly = not c.watchedOnly
                Tracker:Render()
            end },
            { header = true, text = L["Görünüm"] },
            { text = L["Kısayol satırını göster"], checked = c.showLegend, keepOpen = true, onClick = function()
                c.showLegend = not c.showLegend
                layoutBody()
                Tracker:Render()
            end },
            { text = L["Blizzard takipçisini gizle"], checked = c.hideBlizzard, keepOpen = true, onClick = function()
                Tracker:SetBlizzardHidden(not c.hideBlizzard)
            end },
        }
    end, 280)
end

local function makeIconButton(parent, texture, tooltip, onClick)
    local button = UI:CreateGearButton(parent, onClick)
    button:SetNormalTexture(texture)
    button:SetPushedTexture(texture)
    local normal = button:GetNormalTexture()
    normal:SetTexCoord(0, 1, 0, 1)
    button.tooltipText = tooltip
    UI.ApplyTheme(button)
    return button
end

---------------------------------------------------------------------------
-- Çerçeve
---------------------------------------------------------------------------
local function savePosition(self)
    local c = cfg()
    local point, _, relPoint, x, y = self:GetPoint()
    if c and point then c.pos = { point = point, relPoint = relPoint, x = x, y = y } end
end

local function saveSize()
    local c = cfg()
    if not c or frame.qsSavedHeight then return end -- savaşta küçültülmüşken boyut kaydedilmez
    c.width, c.height = floor(frame:GetWidth() + 0.5), floor(frame:GetHeight() + 0.5)
end

local function collapseHandler(target, collapsed)
    local body = target:GetBody()
    if collapsed then
        target.qsSavedHeight = target.qsSavedHeight or target:GetHeight()
        body:Hide()
        if target.ResizeGrip then target.ResizeGrip:Hide() end
        target:SetHeight(target.TitleBar:GetHeight() + 12)
    else
        body:Show()
        if target.ResizeGrip and not cfg().locked then target.ResizeGrip:Show() end
        if target.qsSavedHeight then
            target:SetHeight(target.qsSavedHeight)
            target.qsSavedHeight = nil
        end
    end
end

local function applyPosition()
    local c = cfg()
    frame:ClearAllPoints()
    local pos = c.pos
    if type(pos) == "table" and pos.point then
        frame:SetPoint(pos.point, UIParent, pos.relPoint or pos.point, pos.x or 0, pos.y or 0)
    else
        frame:SetPoint("TOPRIGHT", UIParent, "TOPRIGHT", -60, -220)
    end
end

-- Ölçek (Scale) ve şeffaflık (Alpha) ayarları; ölçek değişince konum ekranda sabit kalır.
local function applyAppearance()
    local c = cfg()
    local scale = c.scale or 1
    local old = frame:GetScale()
    if math.abs(scale - old) > 0.001 then
        local left, top = frame:GetLeft(), frame:GetTop()
        frame:SetScale(scale)
        if left and top then
            frame:ClearAllPoints()
            frame:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left * old / scale, top * old / scale)
            savePosition(frame)
        end
    end
    frame:SetAlpha(c.alpha or 1)
end

local function build()
    local c = cfg()
    frame = UI.CreateThemedWindow("QuestScopeTrackerFrame", "QuestScope", c.width, c.height,
        { resizable = true, minWidth = MIN_WIDTH, minHeight = MIN_HEIGHT })
    frame:SetFrameStrata("MEDIUM")
    frame.OnMoved = function(self)
        savePosition(self)
        updateObjectiveCard() -- sağ/sol yapışma tarafı yeni konuma göre güncellenir
    end
    frame.OnResized = function()
        saveSize()
        Tracker:Render()
    end
    applyPosition()
    frame:SetScale(c.scale or 1)
    frame:SetAlpha(c.alpha or 1)

    local bar = frame.TitleBar

    -- Kapat: takipçiyi gizler (geri getirmek için /qs tracker)
    bar.CloseButton:SetScript("OnClick", function()
        cfg().shown = false
        frame:Hide()
        QS:Print(L["Görev takipçisi gizlendi. Geri açmak için /qs tracker yazın."])
    end)

    -- Sağ üstte 3 kompakt ikon (soldan sağa): kilit, filtre menüsü, dişli
    gearButton = UI:CreateGearButton(bar)
    gearButton:SetPoint("RIGHT", bar.CloseButton, "LEFT", -4, 0)
    frame.GearButton = gearButton

    filterButton = makeIconButton(bar, "Interface\\Icons\\INV_Misc_Map_01", L["Filtreler"], function(button)
        Tracker:ShowFilterMenu(button)
    end)
    filterButton:GetNormalTexture():SetTexCoord(0.08, 0.92, 0.08, 0.92)
    filterButton:GetPushedTexture():SetTexCoord(0.08, 0.92, 0.08, 0.92)
    filterButton:SetPoint("RIGHT", gearButton, "LEFT", -4, 0)

    lockButton = makeIconButton(bar, LOCK_UNLOCKED, L["Kilitle / kilidi aç (sürükleme ve boyutlandırma)"], function()
        local current = cfg()
        current.locked = not current.locked
        applyLock()
    end)
    lockButton:SetPoint("RIGHT", filterButton, "LEFT", -4, 0)
    frame.LockButton, frame.FilterButton = lockButton, filterButton

    -- Gövde: arama kutusu, kaydırma alanı, kısayol bandı
    local body = frame:GetBody()
    searchBox = UI.CreateSearchBox(body, L["Ara..."], function(text)
        searchText = lower(text or "")
        Tracker:Render()
    end)
    searchBox:SetHeight(SEARCH_HEIGHT)

    scroll = UI.CreateScrollArea(body)
    content = scroll:GetContent()

    legendBand = body:CreateTexture(nil, "BACKGROUND")
    legendBand:SetColorTexture(0, 0, 0, 0.35)
    legendBand:SetPoint("BOTTOMLEFT", body, "BOTTOMLEFT", 0, 0)
    legendBand:SetPoint("BOTTOMRIGHT", body, "BOTTOMRIGHT", 0, 0)
    legendBand:SetHeight(LEGEND_HEIGHT)

    legend = UI:CreateFontString(body, L["[LB+RB+UP] Odakla | [X] Ayarlar | [Yön] Gezin"], "muted", "GameFontDisableSmall")
    legend:SetPoint("LEFT", legendBand, "LEFT", 4, 0)
    legend:SetPoint("RIGHT", legendBand, "RIGHT", -4, 0)
    legend:SetJustifyH("CENTER")
    legend:SetAlpha(0.65)

    layoutBody()
    applyLock()
    frame:HookScript("OnSizeChanged", function() Tracker:ScheduleRender() end)
    frame:HookScript("OnHide", hideObjectivePanel)
    frame:HookScript("OnShow", function() Tracker:ScheduleRender() end)
    frame:Hide()
end

---------------------------------------------------------------------------
-- Olaylar
---------------------------------------------------------------------------
-- QUEST_LOG_UPDATE, QUEST_WATCH_UPDATE ve diğer görev olayları: debounce'lu yenileme
function Tracker:OnQuestEvent()
    self:ScheduleRefresh(0.2)
end

function Tracker:OnZoneChanged()
    syncBlizzard() -- Blizzard takipçisi geç yüklendiyse burada yakalanır
    self:ScheduleRefresh(0.3)
end

function Tracker:OnCombatStart()
    if blizzard.wanted then applyBlizzardHidden() end
end

function Tracker:OnCombatEnd()
    if blizzard.wanted then
        applyBlizzardHidden()
    elseif blizzard.pendingShow then
        restoreBlizzard()
    end
    self:ScheduleRefresh(0.2) -- savaşta ertelenen güvenli düğme değişiklikleri burada uygulanır
end

function Tracker:OnGroupChanged()
    prunePartyProgress()
    wipe(lastSent)
    self:ScheduleRefresh(1)
end

function Tracker:OnAddonMessage(_, prefix, text, _, sender)
    if prefix ~= PREFIX or issecret(text) or type(text) ~= "string" then return end
    local name = shortName(sender)
    if not name or name == shortName(UnitName("player")) then return end
    local questID, percent, ready = text:match("^Q:(%d+):(%d+):([01])$")
    if not questID then return end
    local entries = partyProgress[name]
    if not entries then
        entries = {}
        partyProgress[name] = entries
    end
    entries[tonumber(questID)] = { pct = min(100, tonumber(percent)), ready = ready == "1" }
    self:ScheduleRender()
end

-- QS_SETTING_CHANGED (grup, anahtar): ayar penceresinden gelen takipçi değişiklikleri
function Tracker:OnVisualChanged(_, group)
    if group == "tracker" and frame then
        applyLock()
        applyAppearance()
        layoutBody()
        syncBlizzard()
    end
    self:ScheduleRender()
end

local QUEST_EVENTS = {
    "QUEST_LOG_UPDATE", "QUEST_WATCH_UPDATE", "QUEST_WATCH_LIST_CHANGED", "QUEST_ACCEPTED",
    "QUEST_REMOVED", "QUEST_TURNED_IN", "SUPER_TRACKING_CHANGED", "PLAYER_LEVEL_UP", "UNIT_QUEST_LOG_CHANGED",
}

---------------------------------------------------------------------------
-- Modül yaşam döngüsü
---------------------------------------------------------------------------
function Tracker:OnEnable()
    if not frame then build() end
    registerPrefix()
    UI:RegisterCombatFrame(frame, collapseHandler)

    for _, event in ipairs(QUEST_EVENTS) do
        Events:Subscribe(event, self, "OnQuestEvent")
    end
    Events:Subscribe("ZONE_CHANGED_NEW_AREA", self, "OnZoneChanged")
    Events:Subscribe("PLAYER_ENTERING_WORLD", self, "OnZoneChanged")
    Events:Subscribe("PLAYER_REGEN_DISABLED", self, "OnCombatStart")
    Events:Subscribe("PLAYER_REGEN_ENABLED", self, "OnCombatEnd")
    Events:Subscribe("GROUP_ROSTER_UPDATE", self, "OnGroupChanged")
    Events:Subscribe("CHAT_MSG_ADDON", self, "OnAddonMessage")
    Events:Subscribe("QS_CHAINDB_UPDATED", self, "OnQuestEvent")
    Events:Subscribe("QS_CHAINDB_INDEXED", self, "OnQuestEvent")
    Events:Subscribe("QS_STYLE_CHANGED", self, "OnVisualChanged")
    Events:Subscribe("QS_SETTING_CHANGED", self, "OnVisualChanged")

    syncBlizzard()
    applyLock()
    frame:SetShown(cfg().shown ~= false)
    self:Refresh()
end

function Tracker:OnDisable()
    if frame then
        UI:UnregisterCombatFrame(frame)
        if frame.qsCombatState == "collapsed" then collapseHandler(frame, false) end
        frame.qsCombatState = nil
        frame:SetAlpha(1)
        frame:Hide()
    end
    UI:HideMenu()
    setBlizzardWanted(false) -- modül kapanınca Blizzard takipçisi geri gelir
end

---------------------------------------------------------------------------
-- /qs tracker
---------------------------------------------------------------------------
QS.SlashCommands.tracker = function(rest)
    local c = cfg()
    if not c then return end
    if not Tracker.enabled then
        QS:Print(L["Tracker modülü kapalı. Açmak için /qs enable tracker"])
        return
    end
    rest = lower(rest or "")
    if rest == "reset" then
        c.pos, c.width, c.height = nil, 300, 420
        frame:SetSize(c.width, c.height)
        applyPosition()
        c.shown = true
        frame:Show()
        Tracker:Render()
        QS:Print(L["Takipçi konumu ve boyutu sıfırlandı."])
    elseif rest == "blizzard" then
        Tracker:SetBlizzardHidden(not c.hideBlizzard)
        QS:Print(c.hideBlizzard and L["Blizzard takipçisi gizlendi."] or L["Blizzard takipçisi geri açıldı."])
    elseif rest == "lock" then
        c.locked = not c.locked
        applyLock()
    else
        c.shown = not frame:IsShown()
        frame:SetShown(c.shown)
    end
end

---------------------------------------------------------------------------
-- Oyun kolu odağı (ControllerDriver): gezilebilir öğeler
---------------------------------------------------------------------------
-- [1] = dişli ikonu, devamı: bölge başlıkları ve görev satırları (yukarıdan aşağı).
-- Her öğe: { frame = çerçeve, activate = işlev }
function Tracker:GetFocusables()
    local list = {}
    if not (frame and frame:IsShown() and self.enabled) then return list end

    if frame.GearButton then
        list[1] = { frame = frame.GearButton, activate = function() QS.Settings:Toggle() end }
    end

    local lines = {}
    for _, kind in ipairs({ "header", "title" }) do
        for index = 1, used[kind] do
            local line = pools[kind][index]
            if line and line:IsShown() and line:GetTop() then lines[#lines + 1] = line end
        end
    end
    sort(lines, function(a, b) return a:GetTop() > b:GetTop() end)
    for _, line in ipairs(lines) do
        list[#list + 1] = { frame = line, activate = function() onLineClick(line, "LeftButton") end }
    end
    return list
end

-- Odaklanan satırın kaydırma alanında görünür olmasını sağlar.
function Tracker:EnsureVisible(target)
    if not (scroll and target and target.GetTop and content and content:GetTop() and target:GetTop()) then return end
    if target:GetParent() ~= content then return end
    local offset = content:GetTop() - target:GetTop()
    local bar = scroll.ScrollBar
    local viewHeight = scroll:GetHeight()
    local value = bar:GetValue()
    if offset < value then
        bar:SetValue(max(0, offset - 4))
    elseif offset + target:GetHeight() > value + viewHeight then
        bar:SetValue(offset + target:GetHeight() - viewHeight + 4)
    end
end

function Tracker:GetFrame()
    return frame
end
