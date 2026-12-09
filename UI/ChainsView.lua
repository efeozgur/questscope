local addonName, QS = ...

local type, pairs, ipairs, pcall, tostring = type, pairs, ipairs, pcall, tostring
local floor, max, min = math.floor, math.max, math.min
local format, upper, lower, find = string.format, string.upper, string.lower, string.find
local sort, concat = table.sort, table.concat
local L, UI, Events, Geo = QS.L, QS.UI, QS.Events, QS.Geo
local Hub, Stats, ChainDB, Adapter = QS.Hub, QS.ZoneStats, QS.ChainDB, QS.QuestieAdapter
local I = UI.Ink

--[[
    Görev Zincirleri sayfası (Hub "chains" sekmesi): koyu sol zincir listesi + parşömen sağ zaman çizelgesi.

    Sol  (~%42): "Under way / Missed / Start here" süzgeçleri, "Every zone" bağlantısı, zincir kartları.
    Sağ  (~%58): seçili zincirin özeti, "Go there / Show on the map / Show the quest chain" düğmeleri,
                 numaralı dikey zaman çizelgesi (tamamlananlar daraltılmış, aktif adım canlı hedeflerle) ve "At The End".

    Veri: ChainDatabase (özetler, düğüm durumları), QuestieAdapter (adlar, hedef metinleri), QuestPoints (NPC adları),
    C_QuestLog (canlı hedefler) ve ZoneStats (tahmini XP, günlükte görülen ödüller). "Go there" WaypointArrow'u başlatır.
]]

local INK, INK2, RED, GREEN, GOLD = I.INK, I.INK2, I.RED, I.GREEN, I.GOLD
local text, solid, paint, setFont = I.text, I.solid, I.paint, I.setFont
local FONT_TITLE, FONT_BODY, FONT_BOLD = I.FONT_TITLE, I.FONT_BODY, I.FONT_BOLD

local BRIGHT_GOLD = { 0.227, 0.141, 0.063 } -- parşömen üstünde koyu mürekkep
local GRAY = { 0.43, 0.31, 0.2 }
local BLUE = { 0.1, 0.35, 0.6 }
local ACCENT = { 0.62, 0.1, 0.1 }
local WHITE = "Interface\\Buttons\\WHITE8X8"
local ICON_AVAILABLE = "Interface\\GossipFrame\\AvailableQuestIcon"
local ICON_ACTIVE = "Interface\\GossipFrame\\ActiveQuestIcon"
local ICON_LOCK = "Interface\\Buttons\\LockButton-Locked-Up"
local ICON_CHECK = "Interface\\RaidFrame\\ReadyCheck-Ready"
local ICON_CHAIN = "Interface\\Icons\\Spell_Frost_ChainsOfIce"
local ICON_DOT = "Interface\\COMMON\\Indicator-Green"
local ICON_PIN = "Interface\\Minimap\\Tracking\\Target"
local CARD_HEIGHT = 58
local HEADER_HEIGHT = 206

local V = { tab = "under", everyZone = false, filter = "", selected = nil, expandDone = false, widgets = {} }
local W = V.widgets
local meta = {}      -- chainID -> { rootID, name, zone, minLevel, maxLevel, eligible }
local lists = { under = {}, missed = {}, start = {} }

local function cfg()
    return QS.db and QS.db.settings and QS.db.settings.hub
end

---------------------------------------------------------------------------
-- Veri
---------------------------------------------------------------------------
local function chainMeta(chainID)
    local cached = meta[chainID]
    if cached ~= nil then return cached or nil end
    local result = false
    local chain = ChainDB:GetChain(chainID)
    local rootID = chain and (chain.roots[1] or chain.members[1])
    if rootID then
        local node = ChainDB:GetNodeInfo(rootID)
        local area = Adapter:GetQuestZone(rootID)
        local uiMap = area and Adapter:GetUiMapIdForArea(area)
        result = {
            rootID = rootID, name = Adapter:GetQuestName(rootID) or tostring(rootID),
            zone = uiMap and Geo.ZoneMap(uiMap) or nil,
            minLevel = chain.minLevel or 0, maxLevel = chain.maxLevel or 0,
            eligible = not node or Adapter:MatchesPlayer(node.races, node.classes),
        }
    end
    meta[chainID] = result
    return result or nil
end

local function category(summary)
    if summary.finished then return "done" end
    if summary.unavailable > 0 and #summary.available == 0 and #summary.active == 0 and #summary.levelLocked == 0 then
        return "missed"
    end
    if summary.completed > 0 or #summary.active > 0 then return "under" end
    if #summary.available > 0 or #summary.levelLocked > 0 then return "start" end
    return nil
end

local function currentZone()
    local mapID = Geo.PlayerMap()
    return mapID and Geo.ZoneMap(mapID) or nil
end

local function buildLists()
    lists = { under = {}, missed = {}, start = {} }
    local zone = (not V.everyZone) and currentZone() or nil
    ChainDB:ForEachSummary(function(summary)
        local kind = category(summary)
        if not kind or kind == "done" then return end
        local info = chainMeta(summary.chainID)
        if not info or not info.eligible then return end
        if zone and info.zone ~= zone then return end
        if V.filter ~= "" and not find(lower(info.name), V.filter, 1, true) then return end
        local list = lists[kind]
        list[#list + 1] = summary
    end)
    for _, list in pairs(lists) do
        sort(list, function(a, b)
            local ma, mb = chainMeta(a.chainID), chainMeta(b.chainID)
            if ma.minLevel ~= mb.minLevel then return ma.minLevel < mb.minLevel end
            if ma.name ~= mb.name then return ma.name < mb.name end
            return a.chainID < b.chainID
        end)
    end
end

-- Zincirin sıradaki görevi: günlükteki, sonra alınabilir, sonra seviye kilitli, sonra kilitli.
local function nextQuest(chainID)
    local chain = ChainDB:GetChain(chainID)
    if not chain then return nil end
    local rank = { active = 1, available = 2, levelLocked = 3, locked = 4 }
    local best, bestRank
    for _, id in ipairs(chain.members) do
        local r = rank[ChainDB:GetQuestState(id) or ""]
        if r and (not bestRank or r < bestRank) then best, bestRank = id, r end
    end
    return best, best and ChainDB:GetQuestState(best)
end

local function xpFraction(questIDs)
    local xpMax = UnitXPMax and UnitXPMax("player") or 0
    if not xpMax or xpMax <= 0 then return nil end
    local total = 0
    for _, id in ipairs(questIDs) do
        local node = ChainDB:GetNodeInfo(id)
        total = total + Stats:QuestXP(id, node and node.level)
    end
    return total / xpMax
end

local function remainingXP(chainID)
    local chain = ChainDB:GetChain(chainID)
    if not chain then return nil end
    local pending = {}
    for _, id in ipairs(chain.members) do
        local state = ChainDB:GetQuestState(id)
        if state and state ~= "completed" and state ~= "unavailable" then pending[#pending + 1] = id end
    end
    return xpFraction(pending)
end

local function featuredReward(chainID)
    local chain = ChainDB:GetChain(chainID)
    if not chain then return nil end
    local best
    for _, id in ipairs(chain.members) do
        for _, item in ipairs(Stats:GetLoggedRewards(id) or {}) do
            if item.id and (item.quality or 1) >= 2 and (not best or item.quality > best.quality) then best = item end
        end
    end
    return best
end

local function openQuestDetails(questID)
    I.openQuest(questID)
end

---------------------------------------------------------------------------
-- Düğmeler
---------------------------------------------------------------------------
local function makeButton(parent, label, width, kind, icon)
    local button = CreateFrame("Button", nil, parent)
    button:SetSize(width, 24)
    local red = kind == "red"
    UI.SetBackdrop(button, {
        backdrop = { bgFile = WHITE, edgeFile = WHITE, edgeSize = 1, insets = { left = 1, right = 1, top = 1, bottom = 1 } },
        bg = red and { 0.45, 0.07, 0.07, 1 } or { 0.88, 0.8, 0.62, 1 },
        border = red and { 0.85, 0.65, 0.2, 1 } or { 0.45, 0.32, 0.17, 1 },
    })
    button:SetHighlightTexture(WHITE, "ADD")
    button:GetHighlightTexture():SetVertexColor(1, 1, 1, 0.12)
    local x = 8
    if icon then
        button.icon = button:CreateTexture(nil, "ARTWORK")
        button.icon:SetSize(16, 16)
        button.icon:SetPoint("LEFT", button, "LEFT", 8, 0)
        button.icon:SetTexture(icon)
        x = 28
    end
    local color = red and { 1, 0.93, 0.75 } or INK
    button.label = text(button, FONT_BOLD, color, 11, "CENTER")
    button.label:SetPoint("LEFT", button, "LEFT", x, 0)
    button.label:SetPoint("RIGHT", button, "RIGHT", -8, 0)
    button.label:SetText(label)
    return button
end

I.makeButton = makeButton

---------------------------------------------------------------------------
-- Sol sütun
---------------------------------------------------------------------------
local function statusIcon(summary, kind)
    if kind == "missed" then return ICON_LOCK, true end
    if #summary.active > 0 or #summary.available > 0 then return ICON_AVAILABLE, false end
    return ICON_LOCK, false
end

local function createCard(parent)
    local card = CreateFrame("Button", nil, parent)
    card:SetHeight(CARD_HEIGHT)
    card.icon = card:CreateTexture(nil, "ARTWORK")
    card.icon:SetSize(22, 22)
    card.icon:SetPoint("LEFT", card, "LEFT", 10, 0)
    card.name = text(card, FONT_BOLD, BRIGHT_GOLD, 12)
    card.name:SetWordWrap(false)
    card.sub = text(card, FONT_BODY, GRAY, 10)
    card.sub:SetWordWrap(false)
    card.ratio = text(card, FONT_BOLD, INK, 12, "RIGHT")
    card.ratio:SetPoint("TOPRIGHT", card, "TOPRIGHT", -10, -9)
    card.dot = card:CreateTexture(nil, "ARTWORK")
    card.dot:SetSize(10, 10)
    card.xp = text(card, FONT_BODY, { 0.1, 0.45, 0.15 }, 10, "RIGHT")
    card.xp:SetPoint("BOTTOMRIGHT", card, "BOTTOMRIGHT", -10, 9)
    card.dot:SetPoint("RIGHT", card.xp, "LEFT", -3, 0)
    card.rewardBorder = solid(card, "BORDER", 0.3, 0.19, 0.09, 1)
    card.reward = card:CreateTexture(nil, "ARTWORK")
    card.reward:SetSize(20, 20)
    card.reward:SetPoint("TOPRIGHT", card, "TOPRIGHT", -52, -8)
    card.rewardBorder:SetPoint("TOPLEFT", card.reward, "TOPLEFT", -1, 1)
    card.rewardBorder:SetPoint("BOTTOMRIGHT", card.reward, "BOTTOMRIGHT", 1, -1)
    card.rewardHit = CreateFrame("Frame", nil, card)
    card.rewardHit:SetAllPoints(card.reward)
    card.rewardHit:EnableMouse(true)
    card.rewardHit:SetScript("OnEnter", function(self)
        if not self.itemID then return end
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        local ok = pcall(GameTooltip.SetItemByID, GameTooltip, self.itemID)
        if not ok then pcall(GameTooltip.SetHyperlink, GameTooltip, "item:" .. self.itemID) end
        GameTooltip:Show()
    end)
    card.rewardHit:SetScript("OnLeave", function() GameTooltip:Hide() end)
    card:SetHighlightTexture(WHITE, "ADD")
    card:GetHighlightTexture():SetVertexColor(1, 0.9, 0.6, 0.06)
    card:SetScript("OnClick", function(self)
        if self.qsChain then
            V.selected = self.qsChain
            if cfg() then cfg().chain = self.qsChain end
            V.refreshAll()
        end
    end)
    return card
end

local function fillCard(card, summary, kind, y)
    local info = chainMeta(summary.chainID)
    local selected = summary.chainID == V.selected
    UI.SetBackdrop(card, {
        backdrop = {
            bgFile = WHITE, edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", tile = false, edgeSize = 12,
            insets = { left = 3, right = 3, top = 3, bottom = 3 },
        },
        bg = selected and { 0.86, 0.72, 0.46, 1 } or { 0.94, 0.87, 0.7, 1 },
        border = selected and { 0.62, 0.1, 0.1, 1 } or { 0.45, 0.3, 0.15, 1 },
    })
    card.qsChain = summary.chainID
    card:ClearAllPoints()
    card:SetPoint("TOPLEFT", card:GetParent(), "TOPLEFT", 0, -y)
    card:SetPoint("TOPRIGHT", card:GetParent(), "TOPRIGHT", 0, -y)

    local icon, desaturate = statusIcon(summary, kind)
    card.icon:SetTexture(icon)
    card.icon:SetDesaturated(desaturate)
    card.name:ClearAllPoints()
    card.name:SetPoint("TOPLEFT", card, "TOPLEFT", 40, -10)
    card.name:SetPoint("TOPRIGHT", card, "TOPRIGHT", -84, -10)
    card.name:SetText(info.name)
    card.sub:ClearAllPoints()
    card.sub:SetPoint("TOPLEFT", card, "TOPLEFT", 40, -29)
    card.sub:SetPoint("TOPRIGHT", card, "TOPRIGHT", -84, -29)

    local levels
    if info.maxLevel > info.minLevel then
        levels = format(L["Seviyeler %d-%d"], info.minLevel, info.maxLevel)
    else
        levels = format(L["Seviye %d"], info.minLevel)
    end
    local nextID, nextState = nextQuest(summary.chainID)
    local action
    if kind == "missed" then
        action = L["artık tamamlanamıyor"]
    elseif nextState == "levelLocked" then
        local requirement = nextID and Adapter:GetQuestRequirements(nextID)
        action = format(L["Seviye %d gerekli"], requirement and requirement.requiredLevel or info.minLevel)
    elseif nextID then
        local name = Adapter:GetQuestName(nextID) or tostring(nextID)
        action = format(nextState == "active" and L["yap: %s"] or L["başla: %s"], name)
    end
    card.sub:SetText(action and (levels .. " · " .. action) or levels)

    card.ratio:SetText(format("%d/%d", summary.completed, summary.size))

    local reward = featuredReward(summary.chainID)
    card.reward:SetShown(reward ~= nil)
    card.rewardBorder:SetShown(reward ~= nil)
    card.rewardHit:SetShown(reward ~= nil)
    if reward then
        card.reward:SetTexture(reward.icon or "Interface\\Icons\\INV_Misc_QuestionMark")
        card.reward:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        card.rewardHit.itemID = reward.id
    end

    local fraction = remainingXP(summary.chainID)
    card.dot:SetShown(fraction ~= nil)
    card.dot:SetTexture(ICON_DOT)
    card.xp:SetText(fraction and format("+%.2f lv", fraction) or "")
end

function V.refreshLeft()
    if not W.cardPool then return end
    buildLists()
    -- Seçili zincir hiçbir listede yoksa (ör. süzgeç) ilk uygun zincire geç
    local active = lists[V.tab]
    if not V.selected or not ChainDB:GetChain(V.selected) then
        V.selected = (active[1] or lists.under[1] or lists.start[1] or lists.missed[1] or {}).chainID
    end

    local counts = { under = #lists.under, missed = #lists.missed, start = #lists.start }
    for _, tab in ipairs(W.tabs) do
        local selected = V.tab == tab.qsKey
        tab.label:SetText(format("%s %d", tab.qsText, counts[tab.qsKey]))
        if selected then tab.label:SetTextColor(INK[1], INK[2], INK[3]) else tab.label:SetTextColor(GRAY[1], GRAY[2], GRAY[3]) end
        tab.line:SetShown(selected)
    end
    W.zoneLink.label:SetText(V.everyZone and L["Bu bölge"] or L["Tüm bölgeler"])

    local pool, content = W.cardPool, W.scroll:GetContent()
    pool:reset()
    local y, shown = 0, 0
    for _, summary in ipairs(active) do
        shown = shown + 1
        if shown > 150 then break end
        local card = pool:acquire()
        fillCard(card, summary, V.tab, y)
        y = y + CARD_HEIGHT + 6
    end
    W.empty:SetShown(shown == 0)
    if shown == 0 then
        if not ChainDB:IsEvaluated() then
            W.empty:SetText(L["Zincir verisi hazırlanıyor…"])
        else
            W.empty:SetText(L["Bu süzgeçte zincir yok."])
        end
    end
    W.scroll:SetContentHeight(y + 4)
end

---------------------------------------------------------------------------
-- Sağ sütun: zaman çizelgesi
---------------------------------------------------------------------------
local function makeCircle(parent, size)
    local circle = CreateFrame("Frame", nil, parent)
    circle:SetSize(size, size)
    circle.fill = circle:CreateTexture(nil, "ARTWORK")
    circle.fill:SetAllPoints()
    circle.fill:SetColorTexture(0.25, 0.15, 0.07, 1)
    local ok, mask = pcall(circle.CreateMaskTexture, circle)
    if ok and mask then
        mask:SetTexture("Interface\\CharacterFrame\\TempPortraitAlphaMask")
        mask:SetAllPoints()
        circle.fill:AddMaskTexture(mask)
    end
    circle.number = text(circle, FONT_BOLD, { 1, 1, 1 }, 12, "CENTER")
    circle.number:SetPoint("CENTER", circle, "CENTER", 0, 0)
    return circle
end

local function createStep(parent)
    local row = CreateFrame("Frame", nil, parent)
    row.band = solid(row, "BACKGROUND", 0.84, 0.75, 0.58, 1)
    row.band:SetAllPoints()
    row.circle = makeCircle(row, 24)
    row.circle:SetPoint("TOPLEFT", row, "TOPLEFT", 2, -4)
    row.title = text(row, FONT_BOLD, INK, 13)
    row.title:SetWordWrap(false)
    row.sub = text(row, FONT_BODY, INK2, 11)
    row.sub:SetWordWrap(false)
    row.dot = row:CreateTexture(nil, "ARTWORK")
    row.dot:SetSize(10, 10)
    row.right = text(row, FONT_BOLD, GREEN, 11, "RIGHT")
    row.right:SetPoint("TOPRIGHT", row, "TOPRIGHT", -6, -8)
    row.dot:SetPoint("RIGHT", row.right, "LEFT", -3, 0)
    row.dot:SetTexture(ICON_DOT)
    row.objectives = text(row, FONT_BODY, INK, 11)
    row.objectives:SetJustifyV("TOP")
    row.objectives:SetWordWrap(true)
    row.details = makeButton(row, L["Görev ayrıntılarını gör"], 160, "parch")
    row.toggle = text(row, FONT_BOLD, INK2, 11, "RIGHT")
    row.toggle:SetPoint("TOPRIGHT", row, "TOPRIGHT", -6, -9)
    row.hit = CreateFrame("Button", nil, row)
    row.hit:SetPoint("TOPLEFT", row, "TOPLEFT", 0, 0)
    row.hit:SetPoint("TOPRIGHT", row, "TOPRIGHT", 0, 0)
    row.hit:SetHeight(30)
    row.hit:SetScript("OnClick", function(self)
        local spec = self:GetParent().spec
        if spec and spec.onClick then spec.onClick() end
    end)
    return row
end

local function npcName(questID, state)
    local record = QS.QuestPoints:Get(questID)
    if not record then return nil end
    local list
    if C_QuestLog.GetLogIndexForQuestID(questID) then
        local ready = C_QuestLog.ReadyForTurnIn and C_QuestLog.ReadyForTurnIn(questID)
        list = ready and record.finishers or (#record.targets > 0 and record.targets or record.finishers)
    else
        list = record.starters
    end
    return list[1] and list[1].name or nil
end

local function liveObjectives(questID)
    local lines = {}
    if C_QuestLog.GetLogIndexForQuestID(questID) and C_QuestLog.GetQuestObjectives then
        local ok, objectives = pcall(C_QuestLog.GetQuestObjectives, questID)
        if ok and type(objectives) == "table" then
            for _, objective in ipairs(objectives) do
                if type(objective.text) == "string" and objective.text ~= "" then
                    local line = "- " .. objective.text
                    if objective.finished then line = "|cff2f7d32" .. line .. "|r" end
                    lines[#lines + 1] = line
                end
            end
        end
    else
        local details = Adapter:GetQuestDetails(questID)
        if details and #details.objectivesText > 0 then lines[1] = concat(details.objectivesText, " ") end
    end
    return lines
end

local function applyStep(row, spec, width)
    row.spec = spec
    row.hit:SetEnabled(spec.onClick ~= nil)
    row.band:SetShown(spec.kind == "active")
    row.details:Hide()
    row.objectives:Hide()
    row.sub:Hide()
    row.toggle:SetText(spec.toggle or "")
    row.dot:Hide()
    row.right:SetText("")

    local circle = row.circle
    circle.number:SetText(tostring(spec.number))
    if spec.kind == "active" then
        circle.fill:SetColorTexture(0.45, 0.05, 0.1, 1)
        circle.number:SetTextColor(1, 1, 1)
    elseif spec.kind == "next" then
        circle.fill:SetColorTexture(0.93, 0.88, 0.72, 1)
        circle.number:SetTextColor(INK[1], INK[2], INK[3])
    else
        circle.fill:SetColorTexture(0.25, 0.15, 0.07, 1)
        circle.number:SetTextColor(1, 1, 1)
    end

    row.title:ClearAllPoints()
    row.title:SetPoint("TOPLEFT", row, "TOPLEFT", 36, -8)
    row.title:SetPoint("TOPRIGHT", row, "TOPRIGHT", -(spec.rightReserve or 100), -8)
    row.title:SetText(spec.title)
    if spec.kind == "active" then row.title:SetTextColor(0.5, 0.08, 0.12) else row.title:SetTextColor(INK[1], INK[2], INK[3]) end
    if spec.kind == "done" then row.title:SetTextColor(INK2[1], INK2[2], INK2[3]) end

    if spec.right then
        row.right:SetText(spec.right)
        row.dot:Show()
    end

    local height = spec.height or 32
    if spec.kind == "active" then
        row.sub:ClearAllPoints()
        row.sub:SetPoint("TOPLEFT", row, "TOPLEFT", 36, -26)
        row.sub:SetPoint("TOPRIGHT", row, "TOPRIGHT", -8, -26)
        row.sub:SetText(spec.sub or "")
        row.sub:SetTextColor(INK[1], INK[2], INK[3])
        row.sub:Show()
        local y = 44
        if spec.objectives and #spec.objectives > 0 then
            row.objectives:ClearAllPoints()
            row.objectives:SetPoint("TOPLEFT", row, "TOPLEFT", 36, -y)
            row.objectives:SetWidth(max(80, width - 50))
            row.objectives:SetText(concat(spec.objectives, "\n"))
            row.objectives:Show()
            y = y + row.objectives:GetStringHeight() + 6
        end
        row.details:ClearAllPoints()
        row.details:SetPoint("TOPLEFT", row, "TOPLEFT", 36, -y)
        row.details:SetScript("OnClick", spec.onDetails)
        row.details:Show()
        height = y + 32
    elseif spec.sub then
        row.sub:ClearAllPoints()
        row.sub:SetPoint("TOPLEFT", row, "TOPLEFT", 36, -23)
        row.sub:SetPoint("TOPRIGHT", row, "TOPRIGHT", -8, -23)
        row.sub:SetText(spec.sub)
        row.sub:SetTextColor(INK2[1], INK2[2], INK2[3])
        row.sub:Show()
    end
    row:SetHeight(height)
    return height
end

local function stepRight(questID)
    local node = ChainDB:GetNodeInfo(questID)
    local fraction = xpFraction({ questID })
    local level = node and node.level
    local parts = {}
    if fraction then parts[#parts + 1] = format("+%.2f lv", fraction) end
    if type(level) == "number" and level > 0 then parts[#parts + 1] = format(L["Sv %d"], level) end
    return #parts > 0 and concat(parts, "  ") or nil
end

local function chainStatusText(summary)
    local kind = category(summary)
    if kind == "done" then return L["Tamamlandı"] end
    if kind == "missed" then return L["Kaçırıldı"] end
    if kind == "start" then return L["Buradan başla"] end
    return L["Devam ediyor"]
end

function V.refreshDetail()
    if not W.detailPool then return end
    local chainID = V.selected
    local chain = chainID and ChainDB:GetChain(chainID)
    local summary = chainID and ChainDB:GetChainSummary(chainID)
    W.detailRoot:SetShown(chain ~= nil and summary ~= nil)
    W.detailEmpty:SetShown(not (chain and summary))
    if not (chain and summary) then
        W.detailEmpty:SetText(ChainDB:IsEvaluated() and L["Soldan bir zincir seçin."] or L["Zincir verisi hazırlanıyor…"])
        return
    end
    local info = chainMeta(chainID)
    local width = W.detailScroll:GetWidth() - 30

    -- Özet
    if info.maxLevel > info.minLevel then
        W.levels:SetText(format(L["Seviyeler %d-%d"], info.minLevel, info.maxLevel))
    else
        W.levels:SetText(format(L["Seviye %d"], info.minLevel))
    end
    W.status:SetText(chainStatusText(summary))
    W.title:SetText(info.name)
    W.progress:SetText(format(L["%d / %d görev tamamlandı"], summary.completed, summary.size))
    local fraction = remainingXP(chainID)
    W.xp:SetText(fraction and format("+%.2f lv", fraction) or "")
    W.xpDot:SetShown(fraction ~= nil)
    W.bar:SetMinMaxValues(0, max(1, summary.size))
    W.bar:SetValue(summary.completed)
    W.finished:SetShown(summary.finished and true or false)

    local nextID = nextQuest(chainID)
    V.nextID = nextID
    for _, button in ipairs({ W.goButton, W.mapButton }) do
        button:SetEnabled(nextID ~= nil)
        button:SetAlpha(nextID and 1 or 0.5)
    end

    -- Adımlar
    local done, pending = {}, {}
    for _, id in ipairs(chain.members) do
        local state = ChainDB:GetQuestState(id)
        if state == "completed" then
            done[#done + 1] = id
        elseif state and state ~= "unavailable" then
            pending[#pending + 1] = { id = id, state = state }
        end
    end
    sort(pending, function(a, b)
        local ra, rb = a.state == "active" and 0 or 1, b.state == "active" and 0 or 1
        return ra < rb
    end)

    local pool = W.detailPool
    pool:reset()
    local y = HEADER_HEIGHT
    local content = W.detailScroll:GetContent()
    local function add(spec)
        local row = pool:acquire()
        local height = applyStep(row, spec, width)
        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", content, "TOPLEFT", 8, -y)
        row:SetPoint("TOPRIGHT", content, "TOPRIGHT", -8, -y)
        y = y + height + 4
    end

    local number = 0
    if #done > 0 then
        number = #done
        add({ kind = "done", number = #done, title = format(L["%d tamamlandı"], #done), toggle = V.expandDone and "[-]" or "[+]",
              onClick = function() V.expandDone = not V.expandDone; V.refreshDetail() end, height = 32 })
        if V.expandDone then
            for _, id in ipairs(done) do
                add({ kind = "done", number = "-", title = Adapter:GetQuestName(id) or tostring(id), height = 26,
                      onClick = function() openQuestDetails(id) end })
            end
        end
    end
    for index, entry in ipairs(pending) do
        if index > 14 then
            add({ kind = "next", number = "+", title = format(L["ve %d tane daha"], #pending - 14), height = 28 })
            break
        end
        number = number + 1
        local name = Adapter:GetQuestName(entry.id) or tostring(entry.id)
        local npc = npcName(entry.id, entry.state)
        if index == 1 then
            add({
                kind = "active", number = number, title = npc or name, sub = name, right = stepRight(entry.id),
                objectives = liveObjectives(entry.id), onDetails = function() openQuestDetails(entry.id) end, rightReserve = 150,
            })
        else
            add({ kind = "next", number = number, title = npc or name, sub = npc and name or nil, right = stepRight(entry.id),
                  rightReserve = 150, height = npc and 40 or 32, onClick = function() openQuestDetails(entry.id) end })
        end
    end

    -- Dikey bağlantı çizgisi
    W.line:ClearAllPoints()
    W.line:SetPoint("TOPLEFT", content, "TOPLEFT", 21, -(HEADER_HEIGHT + 14))
    W.line:SetPoint("BOTTOMLEFT", content, "TOPLEFT", 21, -(y - 14))
    W.line:SetWidth(2)

    -- At The End
    local open = not (cfg() and cfg().chainEndClosed)
    W.endHeader:ClearAllPoints()
    W.endHeader:SetPoint("TOPLEFT", content, "TOPLEFT", 8, -(y + 8))
    W.endHeader:SetPoint("TOPRIGHT", content, "TOPRIGHT", -8, -(y + 8))
    W.endToggle:SetText(open and "[-]" or "[+]")
    y = y + 8 + 26
    W.endBody:SetShown(open)
    if open then
        local lastID = chain.members[#chain.members]
        local npc = lastID and npcName(lastID, "available")
        local record = lastID and QS.QuestPoints:Get(lastID)
        local finisher = record and record.finishers[1] and record.finishers[1].name
        local lines = {}
        lines[#lines + 1] = format(L["Son görev: %s"], Adapter:GetQuestName(lastID) or "?")
        local who = finisher or npc
        if who then lines[#lines + 1] = format(L["Son NPC: %s"], who) end
        local items = Stats:GetLoggedRewards(lastID)
        if items and #items > 0 then
            local names = {}
            for _, item in ipairs(items) do names[#names + 1] = item.name end
            lines[#lines + 1] = format(L["Ödül: %s"], concat(names, ", "))
        else
            lines[#lines + 1] = L["Final ödülü, görev günlüğünüze girdiğinde okunur."]
        end
        W.endBody:ClearAllPoints()
        W.endBody:SetPoint("TOPLEFT", content, "TOPLEFT", 36, -(y + 4))
        W.endBody:SetWidth(max(80, width - 40))
        W.endBody:SetText(concat(lines, "\n"))
        y = y + 4 + W.endBody:GetStringHeight() + 12
    end
    W.detailScroll:SetContentHeight(y + 10)
end

function V.refreshAll()
    if not (V.page and V.page:IsVisible()) then return end
    V.refreshLeft()
    V.refreshDetail()
end

---------------------------------------------------------------------------
-- Sayfa
---------------------------------------------------------------------------
local function buildLeft(page)
    local left = CreateFrame("Frame", nil, page)

    W.tabs = {}
    local previous
    for _, tab in ipairs({ { "under", L["Devam ediyor"] }, { "missed", L["Kaçırılan"] }, { "start", L["Buradan başla"] } }) do
        local button = CreateFrame("Button", nil, left)
        button:SetHeight(26)
        button.qsKey, button.qsText = tab[1], tab[2]
        button.label = text(button, FONT_BOLD, GRAY, 12, "CENTER")
        button.label:SetPoint("CENTER", button, "CENTER", 0, 0)
        button.label:SetText(tab[2] .. " 00")
        button:SetWidth(button.label:GetStringWidth() + 24)
        button.line = solid(button, "ARTWORK", ACCENT[1], ACCENT[2], ACCENT[3], 1)
        button.line:SetPoint("BOTTOMLEFT", 0, 0)
        button.line:SetPoint("BOTTOMRIGHT", 0, 0)
        button.line:SetHeight(3)
        if previous then button:SetPoint("LEFT", previous, "RIGHT", 6, 0) else button:SetPoint("TOPLEFT", left, "TOPLEFT", 6, -4) end
        button:SetScript("OnClick", function(self)
            V.tab = self.qsKey
            V.selected = nil
            V.refreshAll()
        end)
        W.tabs[#W.tabs + 1] = button
        previous = button
    end

    local link = CreateFrame("Button", nil, left)
    link:SetSize(120, 18)
    link:SetPoint("TOPRIGHT", left, "TOPRIGHT", -10, -34)
    link.label = text(link, FONT_BOLD, BLUE, 11, "RIGHT")
    link.label:SetAllPoints()
    link:SetScript("OnClick", function()
        V.everyZone = not V.everyZone
        V.selected = nil
        V.refreshAll()
    end)
    W.zoneLink = link

    local scroll = UI.CreateScrollArea(left)
    scroll:SetPoint("TOPLEFT", left, "TOPLEFT", 6, -56)
    scroll:SetPoint("BOTTOMRIGHT", left, "BOTTOMRIGHT", -6, 4)
    W.scroll = scroll
    W.cardPool = I.newPool(scroll:GetContent(), createCard)
    W.empty = text(left, FONT_BODY, GRAY, 12, "CENTER")
    W.empty:SetPoint("CENTER", left, "CENTER", 0, 0)
    W.empty:SetWidth(220)
    return left
end

local function buildRight(page)
    local right = CreateFrame("Frame", nil, page)
    -- Pencere zemini parşömen: panel kendi zeminini çizmez; solda ince ayırıcı çizgi
    local divider = solid(right, "ARTWORK", 0.3, 0.19, 0.09, 0.55)
    divider:SetPoint("TOPLEFT", right, "TOPLEFT", -3, 0)
    divider:SetPoint("BOTTOMLEFT", right, "BOTTOMLEFT", -3, 0)
    divider:SetWidth(1)

    local scroll = UI.CreateScrollArea(right)
    scroll:SetPoint("TOPLEFT", right, "TOPLEFT", 4, -4)
    scroll:SetPoint("BOTTOMRIGHT", right, "BOTTOMRIGHT", -4, 4)
    W.detailScroll = scroll
    local content = scroll:GetContent()
    W.detailPool = I.newPool(content, createStep)

    W.detailEmpty = text(right, FONT_BOLD, INK2, 13, "CENTER")
    W.detailEmpty:SetPoint("CENTER", right, "CENTER", 0, 0)
    W.detailEmpty:SetWidth(300)

    local root = CreateFrame("Frame", nil, content)
    root:SetPoint("TOPLEFT", content, "TOPLEFT", 0, 0)
    root:SetPoint("TOPRIGHT", content, "TOPRIGHT", 0, 0)
    root:SetHeight(HEADER_HEIGHT)
    W.detailRoot = root

    W.line = content:CreateTexture(nil, "BORDER")
    W.line:SetColorTexture(0.43, 0.31, 0.2, 0.8)

    W.levels = text(root, FONT_BODY, INK2, 12)
    W.levels:SetPoint("TOPLEFT", root, "TOPLEFT", 12, -10)
    W.status = text(root, FONT_BOLD, { 0.62, 0.22, 0.1 }, 12, "RIGHT")
    W.status:SetPoint("TOPRIGHT", root, "TOPRIGHT", -12, -10)
    W.title = text(root, FONT_TITLE, INK, 22)
    W.title:SetPoint("TOPLEFT", root, "TOPLEFT", 12, -30)
    W.title:SetPoint("TOPRIGHT", root, "TOPRIGHT", -12, -30)
    W.title:SetWordWrap(false)
    W.progress = text(root, FONT_BOLD, INK, 12)
    W.progress:SetPoint("TOPLEFT", root, "TOPLEFT", 12, -66)
    W.xp = text(root, FONT_BOLD, GREEN, 12, "RIGHT")
    W.xp:SetPoint("TOPRIGHT", root, "TOPRIGHT", -12, -66)
    W.xpDot = root:CreateTexture(nil, "ARTWORK")
    W.xpDot:SetSize(10, 10)
    W.xpDot:SetTexture(ICON_DOT)
    W.xpDot:SetPoint("RIGHT", W.xp, "LEFT", -4, 0)

    local bar = CreateFrame("StatusBar", nil, root)
    bar:SetStatusBarTexture(WHITE)
    bar:SetStatusBarColor(RED[1], RED[2], RED[3], 1)
    bar:SetHeight(7)
    bar:SetPoint("TOPLEFT", root, "TOPLEFT", 12, -88)
    bar:SetPoint("TOPRIGHT", root, "TOPRIGHT", -12, -88)
    solid(bar, "BACKGROUND", 0.35, 0.22, 0.1, 0.35):SetAllPoints()
    local marker = bar:CreateTexture(nil, "OVERLAY")
    marker:SetSize(4, 13)
    marker:SetColorTexture(INK[1], INK[2], INK[3], 1)
    marker:SetPoint("CENTER", bar:GetStatusBarTexture(), "RIGHT", 0, 0)
    W.bar = bar

    W.goButton = makeButton(root, L["Oraya git"], 130, "red", ICON_PIN)
    W.goButton:SetPoint("TOPLEFT", root, "TOPLEFT", 12, -112)
    W.goButton:SetScript("OnClick", function()
        if V.nextID then Hub.GoToQuest(V.nextID) end
    end)
    W.mapButton = makeButton(root, L["Haritada göster"], 150, "parch")
    W.mapButton:SetPoint("LEFT", W.goButton, "RIGHT", 8, 0)
    W.mapButton:SetScript("OnClick", function()
        if V.nextID then Hub.ShowQuestOnMap(V.nextID) end
    end)
    W.chainButton = makeButton(root, L["Görev zincirini göster"], 210, "parch", ICON_CHAIN)
    W.chainButton:SetPoint("TOPLEFT", root, "TOPLEFT", 12, -144)
    W.chainButton:SetScript("OnClick", function()
        local atlas = QS.Atlas
        local target = V.nextID or (V.selected and chainMeta(V.selected) and chainMeta(V.selected).rootID)
        if not (target and atlas and atlas.enabled and atlas:ShowQuest(target)) then
            QS:Print(L["Atlas modülü kapalı. Açmak için /qs enable atlas"])
        end
    end)
    W.finished = root:CreateTexture(nil, "ARTWORK")
    W.finished:SetSize(22, 22)
    W.finished:SetTexture(ICON_CHECK)
    W.finished:SetPoint("LEFT", W.chainButton, "RIGHT", 10, 0)

    -- At The End
    local header = CreateFrame("Button", nil, content)
    header:SetHeight(26)
    solid(header, "BACKGROUND", 0.45, 0.3, 0.15, 0.2):SetAllPoints()
    W.endTitle = text(header, FONT_TITLE, INK, 15)
    W.endTitle:SetPoint("LEFT", header, "LEFT", 8, 0)
    W.endTitle:SetText(L["Sonunda"])
    W.endToggle = text(header, FONT_BOLD, INK2, 11, "RIGHT")
    W.endToggle:SetPoint("RIGHT", header, "RIGHT", -8, 0)
    header:SetScript("OnClick", function()
        cfg().chainEndClosed = not cfg().chainEndClosed
        V.refreshDetail()
    end)
    W.endHeader = header
    W.endBody = text(content, FONT_BODY, INK, 12)
    W.endBody:SetJustifyV("TOP")
    W.endBody:SetWordWrap(true)
    return right
end

local function buildPage(parent)
    local page = CreateFrame("Frame", nil, parent)
    page:SetAllPoints()
    V.page = page
    local left, right = buildLeft(page), buildRight(page)
    left:SetPoint("TOPLEFT", page, "TOPLEFT", 0, 0)
    left:SetPoint("BOTTOMLEFT", page, "BOTTOMLEFT", 0, 0)
    right:SetPoint("TOPLEFT", left, "TOPRIGHT", 6, 0)
    right:SetPoint("BOTTOMRIGHT", page, "BOTTOMRIGHT", 0, 0)
    local function sizeColumns(width)
        if width and width > 200 then left:SetWidth(floor(width * 0.42)) end
    end
    page:SetScript("OnSizeChanged", function(_, width) sizeColumns(width) end)
    sizeColumns((page:GetWidth() or 0) > 200 and page:GetWidth() or 1004)
    return page
end

local function onShow()
    if not V.selected and cfg() then V.selected = cfg().chain end
    V.refreshAll()
end

local pending = false
local function schedule()
    if pending or not (V.page and V.page:IsVisible()) then return end
    pending = true
    C_Timer.After(0.5, function()
        pending = false
        V.refreshAll()
    end)
end

local listener = {}
function listener:OnChanged() schedule() end
Events:Subscribe("QS_CHAINDB_UPDATED", listener, "OnChanged")
Events:Subscribe("QS_CHAINDB_INDEXED", listener, "OnChanged")
Events:Subscribe("QUEST_LOG_UPDATE", listener, "OnChanged")

Hub:RegisterPage("chains", {
    build = buildPage,
    onShow = onShow,
    parchment = true,
    hideFooter = true,
    placeholder = L["Zincir ara"],
    onSearchChanged = function(value)
        V.filter = lower(value or "")
        if V.page and V.page:IsVisible() then V.refreshAll() end
    end,
    onSearch = function(value)
        V.filter = lower(value or "")
        if V.page and V.page:IsVisible() then V.refreshAll() end
    end,
    infoTitle = L["Görev Zincirleri"],
    info = {
        L["Devam ettiğiniz, kaçırdığınız ve başlayabileceğiniz görev zincirlerini listeler. Varsayılan olarak yalnızca bulunduğunuz bölge gösterilir."],
        L["Sağda seçili zincirin adımları dikey zaman çizelgesinde yer alır; aktif adımın hedefleri canlı okunur."],
        L["XP değerleri tahmindir: günlükteki görevlerde gerçek değer, diğerlerinde seviye bazlı yaklaşık değer kullanılır."],
    },
})
