local addonName, QS = ...

local type, pairs, ipairs, pcall, tostring, tonumber = type, pairs, ipairs, pcall, tostring, tonumber
local floor, max, min = math.floor, math.max, math.min
local format, lower, find = string.format, string.lower, string.find
local sort = table.sort
local unpack = unpack
local L, UI, Events, Geo = QS.L, QS.UI, QS.Events, QS.Geo
local Runner = QS.Runner

--[[
    The Atlas - görev zinciri tuvali (modül "Atlas").

    * ChainDatabase (düğüm/kenar/derinlik/durum) ve QuestieAdapter (görev adları, özetler) verisiyle katmanlı
      topolojik yerleşim: düğümler derinliğe göre satırlara ayrılır, katman içi sıra barycenter süpürmeleriyle
      kenar çakışmalarını azaltır. Yerleşim ve çizim CoroutineRunner görevidir (kare başına 0.45 ms).
    * Pencere: UI.CreateThemedWindow (820x560). Üst araç çubuğu: bölge seçici menüsü, zincir arama kutusu,
      "Bana uygun" ve "RPG Modu" anahtarları, yakınlaştırma/uzaklaştırma/sıfırlama.
    * Tuval: ScrollFrame; arka plana basılı tutup sürükleyerek gezilir (pan), tekerlek dikey, Shift+tekerlek yatay,
      Ctrl+tekerlek yakınlaştırır.
    * Düğüm kartları (160x54): durum ikonu, seviye + ad, kısa durum metni, duruma göre renkli kenarlık.
      Önkoşul bağlantıları çizgilerdir: tamamlanmış yollar altın, kilitli yollar soluk gri.
    * RPG Modu (genel ayarla aynı): henüz ulaşılmamış gelecek adımlar "??? (Keşfedilmemiş Adım)" olarak maskelenir,
      özetleri ve konumları gizlenir.
    * Düğüme tıklayınca alttaki ayrıntı paneli açılır; "Haritada Göster" haritayı görevin bölgesinde açar.
]]

local Atlas = QS:RegisterModule("Atlas", {})
QS.Atlas = Atlas

local NODE_W, NODE_H = 160, 54
local GAP_X, GAP_Y, MARGIN = 22, 36, 24
local LIST_WIDTH = 200
local DETAIL_HEIGHT = 112
local ZOOM_MIN, ZOOM_MAX = 0.5, 1.6

local function cfg()
    return QS.db and QS.db.settings and QS.db.settings.atlas
end

local ticks = 0
local function step()
    ticks = ticks + 1
    if ticks >= 6 then
        ticks = 0
        Runner.Checkpoint()
    end
end

local STATE_COLOR = {
    completed = { 0.4, 0.9, 0.4 },
    active = { 0.4, 0.7, 1 },
    available = { 1, 0.82, 0 },
    levelLocked = { 1, 0.6, 0.2 },
    locked = { 0.55, 0.55, 0.55 },
    unavailable = { 0.9, 0.3, 0.3 },
}

local STATE_TEXT = {
    completed = L["Tamamlandı"],
    active = L["Görev günlüğünde"],
    available = L["Şu an alınabilir"],
    levelLocked = L["Seviye yetersiz"],
    locked = L["Önkoşul eksik"],
    unavailable = L["Karakterinize uygun değil"],
}

-- Durum ikonları: tik (tamamlandı), sarı ünlem (alınabilir), gri kilit (kilitli)
local STATE_ICON = {
    completed = "Interface\\RaidFrame\\ReadyCheck-Ready",
    active = "Interface\\GossipFrame\\ActiveQuestIcon",
    available = "Interface\\GossipFrame\\AvailableQuestIcon",
    levelLocked = "Interface\\LFGFrame\\UI-LFG-ICON-LOCK",
    locked = "Interface\\LFGFrame\\UI-LFG-ICON-LOCK",
    unavailable = "Interface\\RaidFrame\\ReadyCheck-NotReady",
}

local MASKED_NAME = L["??? (Keşfedilmemiş Adım)"]

local function questName(questID)
    return QS.QuestieAdapter:GetQuestName(questID) or (L["Görev"] .. " " .. questID)
end

local function isMasked(state, rpg)
    return rpg and (state == "locked" or state == "levelLocked")
end

---------------------------------------------------------------------------
-- Yerleşim motoru (CoroutineRunner görevi içinde çalışır)
---------------------------------------------------------------------------
-- Dönüş: { nodes = { {id, x, y, state, info, masked} }, edges = { {from, to} }, width, height, hidden, total }
local function computeLayout(chainID, opts)
    local chainDB = QS.ChainDB
    local chain = chainDB:GetChain(chainID)
    if not chain then return nil end

    local infos, visibleIds = {}, {}
    local hidden = 0
    for _, questID in ipairs(chain.members) do
        local info = chainDB:GetNodeInfo(questID)
        if info then
            infos[questID] = info
            if opts.playerOnly and info.state == "unavailable" then
                hidden = hidden + 1
            else
                visibleIds[#visibleIds + 1] = questID
            end
        end
        step()
    end

    -- Katmanlar: görünen düğümlerin derinlikleri art arda sıkıştırılır
    local depths, byDepth = {}, {}
    for _, questID in ipairs(visibleIds) do
        local depth = infos[questID].depth
        if not byDepth[depth] then
            byDepth[depth] = {}
            depths[#depths + 1] = depth
        end
        local list = byDepth[depth]
        list[#list + 1] = questID
    end
    sort(depths)
    local layers = {}
    for index, depth in ipairs(depths) do
        local list = byDepth[depth]
        sort(list)
        layers[index] = list
    end

    -- Kenarlar (yalnızca iki ucu da görünen)
    local visible = {}
    for _, questID in ipairs(visibleIds) do visible[questID] = true end
    local edges, preds, succs = {}, {}, {}
    for _, questID in ipairs(visibleIds) do
        for _, predID in ipairs(infos[questID].pred) do
            if visible[predID] then
                edges[#edges + 1] = { from = predID, to = questID }
                preds[questID] = preds[questID] or {}
                preds[questID][#preds[questID] + 1] = predID
                succs[predID] = succs[predID] or {}
                succs[predID][#succs[predID] + 1] = questID
            end
        end
        step()
    end

    -- Barycenter süpürmeleri: katman içi sırayı komşuların göreli konumuna göre düzenle
    local rank = {}
    local function refreshRank()
        for _, list in ipairs(layers) do
            for index, questID in ipairs(list) do rank[questID] = (index - 0.5) / #list end
        end
    end
    refreshRank()
    local function sweep(neighbors, first, last, direction)
        for layerIndex = first, last, direction do
            local list = layers[layerIndex]
            if list then
                local keys = {}
                for index, questID in ipairs(list) do
                    local sum, count = 0, 0
                    for _, other in ipairs(neighbors[questID] or {}) do
                        sum, count = sum + rank[other], count + 1
                    end
                    keys[questID] = (count > 0 and (sum / count) or rank[questID]) + index * 1e-6
                end
                sort(list, function(a, b) return keys[a] < keys[b] end)
                for index, questID in ipairs(list) do rank[questID] = (index - 0.5) / #list end
                step()
            end
        end
    end
    for _ = 1, 2 do
        sweep(preds, 2, #layers, 1)
        sweep(succs, #layers - 1, 1, -1)
    end

    -- Koordinatlar: katmanlar satır, satırlar en geniş katmana göre ortalanır (sarma yok; tuval kaydırılır)
    local widest = 0
    for _, list in ipairs(layers) do widest = max(widest, #list) end
    local canvasWidth = MARGIN * 2 + widest * NODE_W + max(0, widest - 1) * GAP_X
    local nodes, y = {}, MARGIN
    for _, list in ipairs(layers) do
        local rowWidth = #list * NODE_W + max(0, #list - 1) * GAP_X
        local x0 = (canvasWidth - rowWidth) / 2
        for slot, questID in ipairs(list) do
            nodes[#nodes + 1] = {
                id = questID, info = infos[questID], state = infos[questID].state,
                x = x0 + (slot - 1) * (NODE_W + GAP_X), y = y,
            }
        end
        y = y + NODE_H + GAP_Y
        step()
    end

    return {
        nodes = nodes, edges = edges, width = max(canvasWidth, 200), height = y - GAP_Y + MARGIN,
        hidden = hidden, total = #chain.members, chainID = chainID,
    }
end

---------------------------------------------------------------------------
-- Pencere durumu
---------------------------------------------------------------------------
local frame, viewport, canvas, listScroll, footer, rpgToggle, filterToggle, emptyLabel
local zoneButton, searchBox
local detail = {}
local nodePool, linePool, listRows = {}, {}, {}
local selectedChain, selectedQuest
local layoutTask
local layoutPending = false
local zoom = 1
local searchText = ""
local zoneCache = {}   -- chainID -> { map, name }

local function chainZone(chainID)
    local cached = zoneCache[chainID]
    if cached ~= nil then return cached or nil end
    local result = false
    local chain = QS.ChainDB:GetChain(chainID)
    local root = chain and chain.roots[1]
    if root then
        local adapter = QS.QuestieAdapter
        local area = adapter:GetQuestZone(root)
        local uiMap = area and adapter:GetUiMapIdForArea(area)
        local name = uiMap and Geo.MapName(uiMap)
        if name then result = { map = uiMap, name = name } end
    end
    zoneCache[chainID] = result
    return result or nil
end

local function chainLabel(summary)
    local chain = QS.ChainDB:GetChain(summary.chainID)
    local root = chain and chain.roots[1] or summary.chainID
    return format("%s  (%d/%d)", questName(root), summary.completed, summary.size)
end

---------------------------------------------------------------------------
-- Ayrıntı paneli
---------------------------------------------------------------------------
local function showOnMap(questID)
    local record = QS.QuestPoints:Get(questID)
    local point = record and (record.starters[1] or record.targets[1] or record.finishers[1])
    if not point then
        QS:Print(L["Bu görev için hedef bulunamadı."])
        return
    end
    if InCombatLockdown() then return end
    if OpenWorldMap then
        pcall(OpenWorldMap, point.uiMap)
    elseif _G.WorldMapFrame then
        pcall(ShowUIPanel, _G.WorldMapFrame)
        if _G.WorldMapFrame.SetMapID then pcall(_G.WorldMapFrame.SetMapID, _G.WorldMapFrame, point.uiMap) end
    end
end

local function refreshDetail()
    if not detail.panel then return end
    local rpg = QS.db.settings.rpgMode == true
    local info = selectedQuest and QS.ChainDB:GetNodeInfo(selectedQuest)
    if not info then
        detail.title:SetText(L["Bir düğüm seçin"])
        detail.status:SetText("")
        detail.text:SetText(L["Düğüme tıklayarak görev ayrıntılarını görün."])
        detail.mapButton:Hide()
        detail.cardButton:Hide()
        return
    end

    local masked = isMasked(info.state, rpg)
    local color = STATE_COLOR[info.state] or STATE_COLOR.locked
    detail.title:SetText(masked and MASKED_NAME or questName(info.id))
    detail.status:SetText(format("|cff%02x%02x%02x%s|r", floor(color[1] * 255), floor(color[2] * 255), floor(color[3] * 255), STATE_TEXT[info.state] or ""))

    local lines = {}
    if not masked then
        local details = QS.QuestieAdapter:GetQuestDetails(info.id)
        if details and #details.objectivesText > 0 then lines[#lines + 1] = table.concat(details.objectivesText, " ") end
        if not rpg and type(info.level) == "number" and info.level > 0 then
            lines[#lines + 1] = format(L["Gereken seviye %d"], info.level)
        end
        if not rpg then
            for _, requiredID in ipairs(info.preGroup) do
                local done = QS.ChainDB:IsQuestCompleted(requiredID)
                lines[#lines + 1] = (done and "|cff55ff55[x]|r " or "|cffff7070[ ]|r ") .. questName(requiredID)
            end
        end
    else
        lines[#lines + 1] = L["Bu adım henüz keşfedilmedi. RPG Modu'nda hikaye özeti gizlenir."]
    end
    detail.text:SetText(table.concat(lines, "\n"))

    detail.mapButton:SetShown(not masked)
    local mapCanvas = QS:GetModule("MapCanvas")
    detail.cardButton:SetShown(not masked and mapCanvas ~= nil and mapCanvas.enabled)
end

---------------------------------------------------------------------------
-- Düğümler ve kenarlar
---------------------------------------------------------------------------
local function selectQuest(questID)
    selectedQuest = questID
    for _, node in ipairs(nodePool) do
        if node:IsShown() then node:SetSelected(node.qsInfo and node.qsInfo.id == questID) end
    end
    refreshDetail()
end

local function acquireNode(index)
    local node = nodePool[index]
    if not node then
        node = CreateFrame("Button", nil, canvas, "QuestScopeChoiceTemplate")
        node:SetSize(NODE_W, NODE_H)
        node.Marker:SetAlpha(0)
        node.Icon = node:CreateTexture(nil, "ARTWORK")
        node.Icon:SetSize(26, 26)
        node.Icon:SetPoint("LEFT", node, "LEFT", 8, 0)
        node.Label:ClearAllPoints()
        node.Label:SetPoint("TOPLEFT", node, "TOPLEFT", 40, -11)
        node.Label:SetPoint("TOPRIGHT", node, "TOPRIGHT", -6, -11)
        node.Label:SetWordWrap(false)
        node.Status = node:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
        node.Status:SetPoint("TOPLEFT", node.Label, "BOTTOMLEFT", 0, -6)
        node.Status:SetPoint("TOPRIGHT", node.Label, "BOTTOMRIGHT", 0, -6)
        node.Status:SetJustifyH("LEFT")
        UI:StyleText(node.Status, "muted")
        node.OnSelect = function(selfNode)
            if selfNode.qsInfo then selectQuest(selfNode.qsInfo.id) end
        end
        nodePool[index] = node
    end
    return node
end

local function acquireLine(index)
    local line = linePool[index]
    if not line then
        line = canvas:CreateLine(nil, "ARTWORK")
        line:SetThickness(2)
        linePool[index] = line
    end
    return line
end

local function applyLayout(layout)
    local rpg = QS.db.settings.rpgMode == true
    local minimalist = UI:GetStyle().minimalist
    local positions = {}
    local masked = 0

    canvas:SetSize(layout.width, layout.height)

    for index, data in ipairs(layout.nodes) do
        local node = acquireNode(index)
        local info = data.info
        local hideInfo = isMasked(data.state, rpg)
        if hideInfo then masked = masked + 1 end
        node.qsInfo = info
        node:ClearAllPoints()
        node:SetPoint("TOPLEFT", canvas, "TOPLEFT", data.x, -data.y)

        -- Kart: ikon, "[seviye] ad" (tek satır, kısaltmalı), kısa durum metni
        local name = hideInfo and MASKED_NAME or questName(data.id)
        if not hideInfo and not rpg and type(info.level) == "number" and info.level > 0 then
            name = format("[%d] %s", info.level, name)
        end
        node:SetLabel(name)
        node.Status:SetText(STATE_TEXT[data.state] or "")
        node.Icon:SetTexture(STATE_ICON[hideInfo and "locked" or data.state] or STATE_ICON.locked)
        node.Icon:SetDesaturated(hideInfo or data.state == "locked" or data.state == "levelLocked")

        node:SetSelected(data.id == selectedQuest)
        local color = STATE_COLOR[data.state] or STATE_COLOR.locked
        if node.SetBackdropBorderColor and not minimalist then
            node:SetBackdropBorderColor(color[1], color[2], color[3], 0.9)
        end
        node.Label:SetTextColor(color[1] * 0.4 + 0.6, color[2] * 0.4 + 0.6, color[3] * 0.4 + 0.6)
        node:SetAlpha((data.state == "locked" or data.state == "levelLocked" or data.state == "unavailable") and 0.7 or 1)
        node:Show()
        positions[data.id] = data
        step()
    end
    for index = #layout.nodes + 1, #nodePool do nodePool[index]:Hide() end

    -- Bağlantılar: tamamlanmış/aktif yollar altın, kilitli yollar soluk gri
    for index, edge in ipairs(layout.edges) do
        local from, to = positions[edge.from], positions[edge.to]
        local line = acquireLine(index)
        if from and to then
            if from.state == "completed" then
                line:SetColorTexture(1, 0.82, 0, 0.95)
            elseif from.state == "active" or from.state == "available" then
                line:SetColorTexture(1, 0.82, 0, 0.45)
            else
                line:SetColorTexture(0.55, 0.55, 0.55, 0.3)
            end
            line:SetStartPoint("TOPLEFT", canvas, from.x + NODE_W / 2, -(from.y + NODE_H))
            line:SetEndPoint("TOPLEFT", canvas, to.x + NODE_W / 2, -to.y)
            line:Show()
        else
            line:Hide()
        end
        step()
    end
    for index = #layout.edges + 1, #linePool do linePool[index]:Hide() end

    emptyLabel:SetShown(#layout.nodes == 0)
    if #layout.nodes == 0 then emptyLabel:SetText(L["Bu zincirde gösterilecek adım yok (filtreleri değiştirin)."]) end

    local text = format(L["%d adım gösteriliyor"], #layout.nodes)
    if masked > 0 then text = text .. "  -  " .. format(L["%d adım keşfedilmeyi bekliyor"], masked) end
    if layout.hidden > 0 then text = text .. "  -  " .. format(L["%d adım gizli (filtre)"], layout.hidden) end
    footer:SetText(text)
    refreshDetail()
end

function Atlas:Relayout()
    if not (frame and frame:IsShown()) then return end
    if layoutTask then
        Runner:Cancel(layoutTask)
        layoutTask = nil
    end
    if not selectedChain then
        for _, node in ipairs(nodePool) do node:Hide() end
        for _, line in ipairs(linePool) do line:Hide() end
        canvas:SetSize(1, 1)
        emptyLabel:SetText(QS.ChainDB:IsEvaluated() and L["Soldan bir zincir seçin."] or L["Zincir dizini hazırlanıyor..."])
        emptyLabel:Show()
        footer:SetText("")
        refreshDetail()
        return
    end

    local opts = { playerOnly = cfg().playerOnly ~= false }
    local chainID = selectedChain
    layoutTask = Runner:Enqueue(function()
        local layout = computeLayout(chainID, opts)
        if layout then applyLayout(layout) end
    end, {
        name = "Atlas:Layout",
        onDone = function() layoutTask = nil end,
        onError = function(err)
            layoutTask = nil
            geterrorhandler()("QuestScope Atlas yerleşimi başarısız: " .. tostring(err))
        end,
    })
end

function Atlas:ScheduleRelayout()
    if layoutPending then return end
    layoutPending = true
    C_Timer.After(0.1, function()
        layoutPending = false
        Atlas:Relayout()
    end)
end

---------------------------------------------------------------------------
-- Zincir listesi, bölge seçici
---------------------------------------------------------------------------
function Atlas:SelectChain(chainID)
    selectedChain = chainID
    selectedQuest = nil
    if cfg() then cfg().lastChain = chainID end
    if viewport then
        viewport:SetHorizontalScroll(0)
        viewport:SetVerticalScroll(0)
    end
    self:RefreshList()
    self:Relayout()
end

function Atlas:RefreshList()
    if not (frame and listScroll) then return end
    local summaries = QS.ChainDB:IsEvaluated() and QS.ChainDB:GetAccessibleChains() or {}
    local zone = cfg().zone
    local content = listScroll:GetContent()
    local y, shown = 0, 0
    for _, summary in ipairs(summaries) do
        local label = chainLabel(summary)
        local info = chainZone(summary.chainID)
        local okZone = (zone == nil) or (info and info.map == zone)
        local okSearch = searchText == "" or find(lower(label), searchText, 1, true)
        if okZone and okSearch then
            shown = shown + 1
            local row = listRows[shown]
            if not row then
                row = CreateFrame("Button", nil, content, "QuestScopeChoiceTemplate")
                row:SetHeight(24)
                row.Label:SetWordWrap(false)
                row.OnSelect = function(_, chainID) Atlas:SelectChain(chainID) end
                listRows[shown] = row
            end
            row.qsKey = summary.chainID
            row:SetLabel(label)
            row:SetSelected(summary.chainID == selectedChain)
            row:ClearAllPoints()
            row:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -y)
            row:SetPoint("TOPRIGHT", content, "TOPRIGHT", 0, -y)
            row:Show()
            y = y + 26
        end
    end
    for index = shown + 1, #listRows do listRows[index]:Hide() end
    listScroll:SetContentHeight(y)
end

local function zoneLabel()
    local zone = cfg().zone
    if not zone then return L["Tüm Bölgeler"] end
    return Geo.MapName(zone) or tostring(zone)
end

local function showZoneMenu(owner)
    UI:ShowMenu(owner, function()
        -- Erişilebilir zincirlerin bölgeleri
        local zones, seen = {}, {}
        if QS.ChainDB:IsEvaluated() then
            for _, summary in ipairs(QS.ChainDB:GetAccessibleChains()) do
                local info = chainZone(summary.chainID)
                if info and not seen[info.map] then
                    seen[info.map] = true
                    zones[#zones + 1] = info
                end
            end
        end
        sort(zones, function(a, b) return a.name < b.name end)

        local entries = {
            { header = true, text = L["Bölge"] },
            { text = L["Tüm Bölgeler"], checked = cfg().zone == nil, onClick = function()
                cfg().zone = nil
                zoneButton:SetLabel(zoneLabel())
                Atlas:RefreshList()
            end },
        }
        for _, info in ipairs(zones) do
            entries[#entries + 1] = {
                text = info.name, checked = cfg().zone == info.map,
                onClick = function()
                    cfg().zone = info.map
                    zoneButton:SetLabel(zoneLabel())
                    Atlas:RefreshList()
                end,
            }
        end
        return entries
    end, 240)
end

---------------------------------------------------------------------------
-- Tuval: sürükleyerek gezinme ve yakınlaştırma
---------------------------------------------------------------------------
local function clamp(value, low, high)
    return max(low, min(high, value))
end

local function setZoom(value)
    zoom = clamp(value, ZOOM_MIN, ZOOM_MAX)
    canvas:SetScale(zoom)
    if cfg() then cfg().zoom = zoom end
end

local function panUpdate(self)
    local cx, cy = GetCursorPosition()
    local scale = self:GetEffectiveScale()
    local dx, dy = cx / scale - self.qsStartX, cy / scale - self.qsStartY
    self:SetHorizontalScroll(clamp(self.qsStartH - dx, 0, self:GetHorizontalScrollRange()))
    self:SetVerticalScroll(clamp(self.qsStartV + dy, 0, self:GetVerticalScrollRange()))
end

local function buildViewport(parent)
    viewport = CreateFrame("ScrollFrame", nil, parent)
    viewport:EnableMouse(true)
    viewport:EnableMouseWheel(true)
    local bg = viewport:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetColorTexture(0, 0, 0, 0.28)

    canvas = CreateFrame("Frame", nil, viewport)
    canvas:SetSize(1, 1)
    viewport:SetScrollChild(canvas)

    viewport:SetScript("OnMouseDown", function(self, button)
        if button ~= "LeftButton" then return end
        local cx, cy = GetCursorPosition()
        local scale = self:GetEffectiveScale()
        self.qsStartX, self.qsStartY = cx / scale, cy / scale
        self.qsStartH, self.qsStartV = self:GetHorizontalScroll(), self:GetVerticalScroll()
        self:SetScript("OnUpdate", panUpdate)
    end)
    viewport:SetScript("OnMouseUp", function(self)
        self:SetScript("OnUpdate", nil)
    end)
    viewport:SetScript("OnHide", function(self)
        self:SetScript("OnUpdate", nil)
    end)
    viewport:SetScript("OnMouseWheel", function(self, delta)
        if IsControlKeyDown() then
            setZoom(zoom + delta * 0.1)
        elseif IsShiftKeyDown() then
            self:SetHorizontalScroll(clamp(self:GetHorizontalScroll() - delta * 80, 0, self:GetHorizontalScrollRange()))
        else
            self:SetVerticalScroll(clamp(self:GetVerticalScroll() - delta * 80, 0, self:GetVerticalScrollRange()))
        end
    end)

    emptyLabel = UI:CreateFontString(viewport, "", "muted", "GameFontHighlight")
    emptyLabel:SetPoint("CENTER", viewport, "CENTER", 0, 0)
    emptyLabel:SetJustifyH("CENTER")
end

local function makeButton(parent, label, width, onClick)
    local button = CreateFrame("Button", nil, parent, "QuestScopeChoiceTemplate")
    button:SetSize(width, 22)
    button:SetLabel(label)
    button.OnSelect = onClick
    return button
end

local function savePosition(self)
    local c = cfg()
    local point, _, relPoint, x, y = self:GetPoint()
    if c and point then c.pos = { point = point, relPoint = relPoint, x = x, y = y } end
end

function Atlas:Build()
    local c = cfg()
    frame = UI.CreateThemedWindow("QuestScopeAtlasFrame", "The Atlas", 820, 560,
        { minWidth = 700, minHeight = 420, gear = true })
    frame:SetFrameStrata("HIGH")
    frame.OnMoved = savePosition
    frame.OnResized = function() Atlas:ScheduleRelayout() end
    local pos = c.pos
    if type(pos) == "table" and pos.point then
        frame:SetPoint(pos.point, UIParent, pos.relPoint or pos.point, pos.x or 0, pos.y or 0)
    else
        frame:SetPoint("CENTER")
    end
    table.insert(UISpecialFrames, "QuestScopeAtlasFrame")

    local body = frame:GetBody()

    -- Üst araç çubuğu: bölge seçici, arama, "Bana uygun", "RPG Modu", yakınlaştırma
    zoneButton = makeButton(body, zoneLabel(), 150, function(button) showZoneMenu(button) end)
    zoneButton:SetPoint("TOPLEFT", body, "TOPLEFT", 0, 0)

    searchBox = UI.CreateSearchBox(body, L["Zincir ara..."], function(text)
        searchText = lower(text or "")
        Atlas:RefreshList()
    end)
    searchBox:SetWidth(150)
    searchBox:SetPoint("LEFT", zoneButton, "RIGHT", 8, 0)

    local zoomReset = makeButton(body, "1:1", 36, function()
        setZoom(1)
        viewport:SetHorizontalScroll(0)
        viewport:SetVerticalScroll(0)
    end)
    zoomReset:SetPoint("TOPRIGHT", body, "TOPRIGHT", -2, 0)
    local zoomIn = makeButton(body, "+", 28, function() setZoom(zoom + 0.15) end)
    zoomIn:SetPoint("RIGHT", zoomReset, "LEFT", -4, 0)
    local zoomOut = makeButton(body, "-", 28, function() setZoom(zoom - 0.15) end)
    zoomOut:SetPoint("RIGHT", zoomIn, "LEFT", -4, 0)

    rpgToggle = UI:CreateToggle(body, function(_, checked) QS.Settings:Set("rpgMode", checked) end)
    rpgToggle:SetSize(60, 22)
    rpgToggle:SetPoint("RIGHT", zoomOut, "LEFT", -12, 0)
    local rpgLabel = UI:CreateFontString(body, L["RPG Modu"], "body", "GameFontHighlightSmall")
    rpgLabel:SetPoint("RIGHT", rpgToggle, "LEFT", -4, 0)

    filterToggle = UI:CreateToggle(body, function(_, checked)
        cfg().playerOnly = checked
        Atlas:Relayout()
    end)
    filterToggle:SetSize(60, 22)
    filterToggle:SetPoint("RIGHT", rpgLabel, "LEFT", -12, 0)
    local filterLabel = UI:CreateFontString(body, L["Bana uygun"], "body", "GameFontHighlightSmall")
    filterLabel:SetPoint("RIGHT", filterToggle, "LEFT", -4, 0)

    -- Sol: zincir listesi
    listScroll = UI.CreateScrollArea(body)
    listScroll:SetPoint("TOPLEFT", zoneButton, "BOTTOMLEFT", 0, -8)
    listScroll:SetPoint("BOTTOMLEFT", body, "BOTTOMLEFT", 0, 22)
    listScroll:SetWidth(LIST_WIDTH)

    -- Sağ: tuval ve altında ayrıntı paneli
    local detailPanel = CreateFrame("Frame", nil, body, "QuestScopeCardTemplate")
    detailPanel:SetPoint("BOTTOMLEFT", listScroll, "BOTTOMRIGHT", 10, 0)
    detailPanel:SetPoint("BOTTOMRIGHT", body, "BOTTOMRIGHT", 0, 22)
    detailPanel:SetHeight(DETAIL_HEIGHT)
    detail.panel = detailPanel
    detail.title = UI:CreateFontString(detailPanel, "", "title", "GameFontNormal")
    detail.title:SetPoint("TOPLEFT", detailPanel, "TOPLEFT", 10, -8)
    detail.title:SetPoint("TOPRIGHT", detailPanel, "TOPRIGHT", -170, -8)
    detail.title:SetWordWrap(false)
    detail.status = UI:CreateFontString(detailPanel, "", "body", "GameFontHighlightSmall")
    detail.status:SetPoint("TOPLEFT", detail.title, "BOTTOMLEFT", 0, -3)
    detail.text = UI:CreateFontString(detailPanel, "", "body", "GameFontHighlightSmall")
    detail.text:SetPoint("TOPLEFT", detail.status, "BOTTOMLEFT", 0, -4)
    detail.text:SetPoint("BOTTOMRIGHT", detailPanel, "BOTTOMRIGHT", -170, 8)
    detail.text:SetJustifyV("TOP")
    detail.mapButton = makeButton(detailPanel, L["Haritada Göster"], 150, function()
        if selectedQuest then showOnMap(selectedQuest) end
    end)
    detail.mapButton:SetPoint("TOPRIGHT", detailPanel, "TOPRIGHT", -10, -10)
    detail.cardButton = makeButton(detailPanel, L["Bilgi Kartı"], 150, function()
        local mapCanvas = QS:GetModule("MapCanvas")
        if selectedQuest and mapCanvas and mapCanvas.enabled then mapCanvas:OpenCard(selectedQuest) end
    end)
    detail.cardButton:SetPoint("TOP", detail.mapButton, "BOTTOM", 0, -6)

    buildViewport(body)
    viewport:SetPoint("TOPLEFT", listScroll, "TOPRIGHT", 10, 0)
    viewport:SetPoint("BOTTOMRIGHT", detailPanel, "TOPRIGHT", 0, 8)

    footer = UI:CreateFontString(body, "", "muted", "GameFontDisableSmall")
    footer:SetPoint("BOTTOMLEFT", body, "BOTTOMLEFT", 2, 4)

    setZoom(c.zoom or 1)

    frame:SetScript("OnShow", function()
        rpgToggle:SetChecked(QS.db.settings.rpgMode == true)
        filterToggle:SetChecked(cfg().playerOnly ~= false)
        zoneButton:SetLabel(zoneLabel())
        if not selectedChain then
            local last = cfg().lastChain
            if last and QS.ChainDB:GetChain(last) then selectedChain = last end
        end
        Atlas:RefreshList()
        Atlas:Relayout()
    end)
    frame:Hide()
end

---------------------------------------------------------------------------
-- Olaylar ve yaşam döngüsü
---------------------------------------------------------------------------
function Atlas:OnChainUpdated()
    if frame and frame:IsShown() then
        self:RefreshList()
        self:ScheduleRelayout()
    end
end

function Atlas:OnSettingChanged(_, key)
    if key ~= "rpgMode" or not (frame and frame:IsShown()) then return end
    rpgToggle:SetChecked(QS.db.settings.rpgMode == true)
    self:Relayout()
end

function Atlas:OnStyleChanged()
    if frame and frame:IsShown() then self:ScheduleRelayout() end
end

function Atlas:OnEnable()
    Events:Subscribe("QS_CHAINDB_UPDATED", self, "OnChainUpdated")
    Events:Subscribe("QS_CHAINDB_INDEXED", self, "OnChainUpdated")
    Events:Subscribe("QS_SETTING_CHANGED", self, "OnSettingChanged")
    Events:Subscribe("QS_STYLE_CHANGED", self, "OnStyleChanged")
end

function Atlas:OnDisable()
    if layoutTask then
        Runner:Cancel(layoutTask)
        layoutTask = nil
    end
    if frame then frame:Hide() end
end

-- Verilen görevin zincirini seçer, düğümünü işaretler ve pencereyi açar.
function Atlas:ShowQuest(questID)
    if not self.enabled then return false end
    local chainID = QS.ChainDB:GetChainID(questID)
    if not chainID then return false end
    if not frame then self:Build() end
    frame:Show()
    cfg().zone = nil
    zoneButton:SetLabel(zoneLabel())
    self:SelectChain(chainID)
    selectQuest(questID)
    return true
end

function Atlas:Toggle()
    if not self.enabled then
        QS:Print(L["Atlas modülü kapalı. Açmak için /qs enable atlas"])
        return
    end
    if not frame then self:Build() end
    if frame:IsShown() then frame:Hide() else frame:Show() end
end

QS.SlashCommands.atlas = function(rest)
    local command, argument = (rest or ""):match("^(%S*)%s*(.-)$")
    if lower(command or "") == "quest" and tonumber(argument) then
        if not Atlas:ShowQuest(tonumber(argument)) then
            QS:Print(L["Bu görev bir zincirde değil veya Atlas kapalı."])
        end
    else
        Atlas:Toggle()
    end
end

-- Pencereyi açar ve zincir arama kutusuna metni yazar (Hub aramasından çağrılır).
function Atlas:Search(text)
    if not self.enabled then
        QS:Print(L["Atlas modülü kapalı. Açmak için /qs enable atlas"])
        return
    end
    if not frame then self:Build() end
    frame:Show()
    searchBox:SetText(text or "")
end
