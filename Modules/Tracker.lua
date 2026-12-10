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
        result[#result + 1] = { text = text, finished = finished, progress = progress, current = current, total = total }
    end
    return result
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
local frame, scroll, content, searchBox, legend, legendBand, legendLine, lockButton, filterButton, gearButton
local pools = { header = {}, title = {}, objective = {}, note = {} }
local used = { header = 0, title = 0, objective = 0, note = 0 }
local FONTS = {
    header = { "GameFontNormal", "title" },
    title = { "GameFontNormal", "body" },
    objective = { "GameFontHighlightSmall", "body" },
    note = { "GameFontNormalSmall", "muted" },
}
local lastProgress = {} -- "questID:index" -> son çubuk değeri (animasyon için)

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

-- Hover: özet, hedefler, ödüller ve parti üyelerinin ilerlemesi
local function onTitleEnter(line)
    local quest = line.qsQuest
    if not quest then return end
    local rpg = QS.db.settings.rpgMode == true
    GameTooltip:SetOwner(line, "ANCHOR_LEFT")
    GameTooltip:SetText(quest.title, difficultyColor(quest.difficulty))
    if quest.zone then GameTooltip:AddLine(quest.zone, 0.75, 0.75, 0.75) end

    local summary = questSummary(quest.id)
    if summary then GameTooltip:AddLine(summary, 1, 1, 1, true) end

    for _, objective in ipairs(quest.objectives) do
        local text = objective.text
        if objective.total and not rpg then text = format("%s %d/%d", text, objective.current, objective.total) end
        if objective.finished then
            GameTooltip:AddLine("- " .. text, 0.4, 0.9, 0.4)
        else
            GameTooltip:AddLine("- " .. text, 0.9, 0.9, 0.9)
        end
    end
    if quest.ready then GameTooltip:AddLine(L["Teslime hazır"], 0.25, 1, 0.25) end

    local rewards = getRewards(quest.id)
    if rewards.xp > 0 or rewards.money > 0 or #rewards.items > 0 then
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine(L["Ödüller:"], 1, 0.82, 0)
        if rewards.xp > 0 and not rpg then GameTooltip:AddLine(format(L["Deneyim: %d XP"], rewards.xp), 0.75, 0.6, 1) end
        if rewards.money > 0 and GetCoinTextureString then
            GameTooltip:AddLine(L["Altın:"] .. " " .. GetCoinTextureString(rewards.money), 1, 1, 1)
        end
        for _, item in ipairs(rewards.items) do
            GameTooltip:AddLine((item.count and item.count > 1) and format("%s x%d", item.name, item.count) or item.name, 1, 1, 1)
        end
    end

    local members = partyMembers(quest.id)
    if #members > 0 then
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine(L["Parti ilerlemesi:"], 0.55, 0.75, 1)
        for _, member in ipairs(members) do
            local status = member.known and (member.ready and L["hazır"] or (rpg and "" or (member.pct .. "%"))) or ""
            GameTooltip:AddDoubleLine(member.name, status, 1, 1, 1, 0.55, 0.75, 1)
        end
    end

    GameTooltip:AddLine(" ")
    GameTooltip:AddLine(L["Sol tık: haritada göster"], 0.6, 0.8, 1)
    GameTooltip:AddLine(L["Shift+Tık: takibi bırak"], 0.6, 0.8, 1)
    GameTooltip:AddLine(L["Sağ tık: menü"], 0.6, 0.8, 1)
    GameTooltip:Show()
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
            line.Toggle = line:CreateTexture(nil, "OVERLAY")
            line.Toggle:SetSize(14, 14)
            line.Toggle:SetPoint("TOPLEFT", line, "TOPLEFT", 4, -2)
            line.Right = line:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
            line.Right:SetJustifyH("RIGHT")
            line.Right:SetPoint("TOPRIGHT", line, "TOPRIGHT", -4, -3)
            UI:StyleText(line.Right, "muted")
            line.MeterBg = line:CreateTexture(nil, "ARTWORK")
            line.MeterBg:SetColorTexture(1, 1, 1, 0.12)
            line.MeterBg:SetHeight(2)
            line.MeterBg:SetPoint("BOTTOMLEFT", line, "BOTTOMLEFT", 4, 1)
            line.MeterBg:SetPoint("BOTTOMRIGHT", line, "BOTTOMRIGHT", -4, 1)
            line.Meter = line:CreateTexture(nil, "OVERLAY")
            line.Meter:SetColorTexture(0.25, 1, 0.25, 0.9)
            line.Meter:SetHeight(2)
            line.Meter:SetPoint("BOTTOMLEFT", line, "BOTTOMLEFT", 4, 1)
        elseif kind == "title" then
            line.Pin = createPinButton(line)
            line.Check = line:CreateTexture(nil, "OVERLAY")
            line.Check:SetSize(14, 14)
            line.Check:SetTexture("Interface\\RaidFrame\\ReadyCheck-Ready")
            line.Percent = line:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
            line.Percent:SetJustifyH("RIGHT")
            line.Percent:SetWidth(28)
            line.Accent = line:CreateTexture(nil, "ARTWORK")
            line.Accent:SetColorTexture(1, 0.82, 0, 0.9)
            line.Accent:SetWidth(2)
            line.Accent:SetPoint("TOPLEFT", line, "TOPLEFT", 0, -1)
            line.Accent:SetPoint("BOTTOMLEFT", line, "BOTTOMLEFT", 0, 1)
            line.Sep = line:CreateTexture(nil, "ARTWORK")
            line.Sep:SetColorTexture(1, 1, 1, 0.08)
            line.Sep:SetHeight(1)
            line.QBg = line:CreateTexture(nil, "ARTWORK")
            line.QBg:SetColorTexture(1, 1, 1, 0.12)
            line.QBg:SetHeight(2)
            line.QFill = line:CreateTexture(nil, "OVERLAY")
            line.QFill:SetHeight(2)
        elseif kind == "objective" then
            line.Mark = line:CreateTexture(nil, "ARTWORK")
            line.Mark:SetSize(4, 4)
            line.Mark:SetColorTexture(0.95, 0.8, 0.3, 0.9)
            line.MarkCheck = line:CreateTexture(nil, "ARTWORK")
            line.MarkCheck:SetSize(11, 11)
            line.MarkCheck:SetTexture("Interface\\RaidFrame\\ReadyCheck-Ready")
        end
        if kind == "header" or kind == "title" then
            -- Klasik görev günlüğü vurgusu: fare üzerindeyken altın parlama
            line:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestLogTitleHighlight", "ADD")
            local highlight = line:GetHighlightTexture()
            if highlight then highlight:SetVertexColor(1, 0.82, 0.3, kind == "header" and 0.45 or 0.3) end
        end
        line:SetScript("OnClick", onLineClick)
        if kind == "title" then
            line:SetScript("OnEnter", onTitleEnter)
            line:SetScript("OnLeave", function() GameTooltip:Hide() end)
        end
        pool[used[kind]] = line
    end
    line.qsKind, line.qsQuest, line.qsZone = kind, nil, nil
    line.Bg:Hide()
    if line.Bar then line.Bar:Hide() end
    if line.Check then line.Check:Hide() end
    for _, key in ipairs({ "Toggle", "Right", "MeterBg", "Meter", "Percent", "Accent", "Sep", "QBg", "QFill", "Mark", "MarkCheck" }) do
        if line[key] then line[key]:Hide() end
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

local rewardCache = {}

-- Ödül özeti: XP, altın ve ilk iki eşya (veri gelene kadar önbelleğe alınmaz)
local function rewardLine(questID, rpg)
    local rewards = rewardCache[questID]
    if not rewards then
        rewards = getRewards(questID)
        if rewards.xp > 0 or rewards.money > 0 or #rewards.items > 0 then rewardCache[questID] = rewards end
    end
    local parts = {}
    if rewards.xp > 0 and not rpg then parts[#parts + 1] = format("|cffbf99ff%d XP|r", rewards.xp) end
    if rewards.money > 0 and GetCoinTextureString then parts[#parts + 1] = GetCoinTextureString(rewards.money) end
    for index = 1, min(2, #rewards.items) do
        local item = rewards.items[index]
        parts[#parts + 1] = (item.count and item.count > 1) and format("%s x%d", item.name, item.count) or item.name
    end
    if #rewards.items > 2 then parts[#parts + 1] = format("+%d", #rewards.items - 2) end
    if #parts == 0 then return nil end
    return table.concat(parts, "  |cff808080•|r  ")
end

-- Başlık satırı: seviye/etiket + renkli başlık, harita/odak ikonu, eşya ikonu, onay işareti,
-- yüzde, görev ilerleme şeridi, odak vurgusu ve görevler arası ayraç
local function renderTitle(quest, y, indent, textWidth, rpg, first, details)
    local line = acquire("title")
    line.qsQuest = quest
    local tagText = ""
    if not rpg and type(quest.level) == "number" and quest.level > 0 then
        tagText = format("[%d%s] ", quest.level, quest.tag)
    elseif quest.tag ~= "" then
        tagText = format("[%s] ", quest.tag)
    end
    line.Text:SetText(tagText .. quest.title)
    line.Text:SetTextColor(difficultyColor(quest.difficulty))
    line.Bg:SetShown(quest.super)

    -- Sağdaki simgeler (sağdan sola): odak ikonu, eşya, onay
    local right = 2
    -- Harita simgesi satırdan kaldırıldı: satıra tıklamak zaten haritada gösterir
    line.Pin:Hide()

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

    line.Accent:SetShown(quest.super)
    if not first then
        line.Sep:ClearAllPoints()
        line.Sep:SetPoint("TOPLEFT", line, "TOPLEFT", max(0, indent - 6), 0)
        line.Sep:SetPoint("TOPRIGHT", line, "TOPRIGHT", -4, 0)
        line.Sep:Show()
    end

    local extra = 0
    if details and not quest.ready and #quest.objectives > 0 then
        local percent = overallPercent(quest)
        local r, g, b = progressColor(percent / 100)
        if not rpg then
            line.Percent:ClearAllPoints()
            line.Percent:SetPoint("TOPRIGHT", line, "TOPRIGHT", -right, -3)
            line.Percent:SetText(percent .. "%")
            line.Percent:SetTextColor(r, g, b)
            line.Percent:Show()
            right = right + 30
        end
        extra = 5
        line.QBg:ClearAllPoints()
        line.QBg:SetPoint("BOTTOMLEFT", line, "BOTTOMLEFT", indent, 1)
        line.QBg:SetPoint("BOTTOMRIGHT", line, "BOTTOMRIGHT", -4, 1)
        line.QBg:Show()
        if percent > 0 then
            line.QFill:ClearAllPoints()
            line.QFill:SetPoint("BOTTOMLEFT", line, "BOTTOMLEFT", indent, 1)
            line.QFill:SetWidth(max(1, (textWidth - indent - 4) * percent / 100))
            line.QFill:SetColorTexture(r, g, b, 0.9)
            line.QFill:Show()
        end
    end

    return place(line, y, indent, textWidth, extra, right)
end

local function renderObjective(quest, index, objective, y, indent, textWidth)
    local row = acquire("objective")
    row.qsQuest = quest
    row.Text:SetText(objective.text)
    if objective.finished then
        row.Text:SetTextColor(0.55, 0.8, 0.55)
    else
        row.Text:SetTextColor(0.9, 0.9, 0.9)
    end
    local mark = objective.finished and row.MarkCheck or row.Mark
    mark:ClearAllPoints()
    if objective.finished then
        mark:SetPoint("TOPLEFT", row, "TOPLEFT", indent - 12, -3)
    else
        mark:SetPoint("TOPLEFT", row, "TOPLEFT", indent - 9, -6)
    end
    mark:Show()

    local hasBar = objective.progress ~= nil and not objective.finished
    local height
    if hasBar then
        height = place(row, y, indent, textWidth, 16)
        local bar = row.Bar
        if not bar then
            bar = UI.CreateAnimatedProgressBar(row, 100, 12, "RIGHT")
            row.Bar = bar
            -- Klasik Blizzard ince kenarlık
            local border = CreateFrame("Frame", nil, bar)
            border:SetAllPoints()
            border:SetFrameLevel(bar:GetFrameLevel() + 2)
            UI.SetBackdrop(border, {
                backdrop = {
                    edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 8,
                    insets = { left = 2, right = 2, top = 2, bottom = 2 },
                },
                bg = { 0, 0, 0, 0 },
                border = { 0.7, 0.6, 0.35, 1 },
            })
            bar.Border = border
        end
        bar.Border:SetShown(not UI:GetStyle().minimalist)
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

---------------------------------------------------------------------------
-- Çizim
---------------------------------------------------------------------------
function Tracker:Render()
    if not (frame and self.enabled and QS.db) then return end
    local c = cfg()
    local rpg = QS.db.settings.rpgMode == true

    for kind in pairs(used) do used[kind] = 0 end

    -- Başlık sayacı
    local full = model.max > 0 and model.count / model.max >= 0.9
    frame:SetTitle(format("QuestScope  |cff%s%d/%d|r", full and "ff5050" or "ffd100", model.count, model.max))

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

    -- Ayrıntılar (yüzde, ilerleme şeridi, sayaçlar, teslim NPC'si, ödüller) varsayılan olarak kapalı
    local details = c.showDetails == true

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
            line.Toggle:SetTexture(collapsed and "Interface\\Buttons\\UI-PlusButton-Up" or "Interface\\Buttons\\UI-MinusButton-Up")
            line.Toggle:Show()
            line.Text:SetText(format("%s |cff9d9d9d(%d)|r", group.name, #group.quests))
            if group.current then
                line.Text:SetTextColor(1, 0.82, 0)
            else
                line.Text:SetTextColor(0.78, 0.7, 0.4)
            end
            -- Sağda hazır/toplam sayacı, altta tamamlanma oranı şeridi
            local readyCount = 0
            for _, quest in ipairs(group.quests) do
                if quest.ready then readyCount = readyCount + 1 end
            end
            if details then
                line.Right:SetText(format("%d/%d", readyCount, #group.quests))
                if readyCount > 0 then line.Right:SetTextColor(0.25, 1, 0.25) else line.Right:SetTextColor(0.6, 0.6, 0.6) end
                line.Right:Show()
                line.MeterBg:Show()
                if readyCount > 0 then
                    line.Meter:SetWidth(max(1, (textWidth - 8) * readyCount / #group.quests))
                    line.Meter:Show()
                end
            end
            y = y + place(line, y, 22, textWidth, details and 3 or 0, details and 36 or 0) + 2
        end

        if not collapsed then
            for questIndex, quest in ipairs(group.quests) do
                local indent = group.name and 10 or 2
                y = y + renderTitle(quest, y, indent, textWidth, rpg, questIndex == 1, details)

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
                    note.Text:SetTextColor(0.25, 1, 0.25)
                    y = y + place(note, y, indent + 10, textWidth)
                else
                    for index, objective in ipairs(quest.objectives) do
                        y = y + renderObjective(quest, index, objective, y, indent + 10, textWidth)
                    end
                    -- Ayrıntı: teslim edilecek NPC ve bölge (soluk)
                    local turnIn = details and turnInInfo(quest.id)
                    if turnIn and turnIn.name then
                        local note = acquire("note")
                        note.qsQuest = quest
                        note.Text:SetText(L["Teslim:"] .. " " .. turnIn.name .. (turnIn.zone and (" (" .. turnIn.zone .. ")") or ""))
                        note.Text:SetTextColor(0.6, 0.6, 0.6)
                        y = y + place(note, y, indent + 10, textWidth)
                    end
                end

                -- Ayrıntı: ödül özeti (XP, altın, eşyalar)
                local rewardText = details and rewardLine(quest.id, rpg)
                if rewardText then
                    local note = acquire("note")
                    note.qsQuest = quest
                    note.Text:SetText(rewardText)
                    note.Text:SetTextColor(0.75, 0.75, 0.75)
                    y = y + place(note, y, indent + 10, textWidth)
                end

                local party = partyLine(quest, rpg)
                if party then
                    local note = acquire("note")
                    note.qsQuest = quest
                    note.Text:SetText(party)
                    note.Text:SetTextColor(0.55, 0.75, 1)
                    y = y + place(note, y, indent + 10, textWidth)
                end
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
    -- Kısayol bandı yalnızca oyun kolu bağlıyken anlamlı; klavye/fare oyuncusuna gösterilmez
    local padActive = false
    if C_GamePad and C_GamePad.IsEnabled then
        local ok, enabled = pcall(C_GamePad.IsEnabled)
        padActive = ok and enabled and true or false
    end
    if c.showLegend and padActive then
        scroll:SetPoint("BOTTOMRIGHT", body, "BOTTOMRIGHT", 0, LEGEND_HEIGHT + 2)
        legendBand:Show()
        legendLine:Show()
        legend:Show()
    else
        scroll:SetPoint("BOTTOMRIGHT", body, "BOTTOMRIGHT", 0, 0)
        legendBand:Hide()
        legendLine:Hide()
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
            { text = L["Ayrıntıları göster (yüzde, teslim NPC'si, ödüller)"], checked = c.showDetails == true, keepOpen = true, onClick = function()
                c.showDetails = not (c.showDetails == true)
                Tracker:Render()
            end },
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
    -- Klasik görev takipçisi: kalın iletişim kutusu yerine ince altın tooltip çerçevesi
    frame.qsMetrics = { titleInset = 6, titleHeight = 24, bodyInset = 2, framePad = 8 }
    frame.qsWindowSpec = function()
        return {
            backdrop = {
                bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
                edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
                tile = true, tileSize = 16, edgeSize = 14,
                insets = { left = 3, right = 3, top = 3, bottom = 3 },
            },
            bg = { 0.06, 0.045, 0.03, 0.92 },
            border = { 0.85, 0.7, 0.35, 1 },
        }
    end
    UI.ApplyTheme(frame)
    frame.OnMoved = savePosition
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
    legendBand:SetColorTexture(0.12, 0.08, 0.02, 0.55)
    legendBand:SetPoint("BOTTOMLEFT", body, "BOTTOMLEFT", 0, 0)
    legendBand:SetPoint("BOTTOMRIGHT", body, "BOTTOMRIGHT", 0, 0)
    legendBand:SetHeight(LEGEND_HEIGHT)

    legendLine = body:CreateTexture(nil, "ARTWORK")
    legendLine:SetColorTexture(1, 0.82, 0.25, 0.35)
    legendLine:SetHeight(1)
    legendLine:SetPoint("BOTTOMLEFT", legendBand, "TOPLEFT", 0, 0)
    legendLine:SetPoint("BOTTOMRIGHT", legendBand, "TOPRIGHT", 0, 0)

    legend = UI:CreateFontString(body, L["[LB+RB+UP] Odakla | [X] Ayarlar | [Yön] Gezin"], "muted", "GameFontDisableSmall")
    legend:SetPoint("LEFT", legendBand, "LEFT", 4, 0)
    legend:SetPoint("RIGHT", legendBand, "RIGHT", -4, 0)
    legend:SetJustifyH("CENTER")
    legend:SetAlpha(0.65)

    layoutBody()
    applyLock()
    frame:HookScript("OnSizeChanged", function() Tracker:ScheduleRender() end)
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
