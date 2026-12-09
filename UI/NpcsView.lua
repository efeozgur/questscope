local addonName, QS = ...

local type, pairs, ipairs, pcall, tostring, tonumber = type, pairs, ipairs, pcall, tostring, tonumber
local floor, max, min = math.floor, math.max, math.min
local format, lower, find = string.format, string.lower, string.find
local sort, concat = table.sort, table.concat
local L, UI, Events, Geo = QS.L, QS.UI, QS.Events, QS.Geo
local Hub, Stats, Adapter, Runner = QS.Hub, QS.ZoneStats, QS.QuestieAdapter, QS.Runner
local I = UI.Ink

--[[
    NPC & Hizmet sayfası (Hub "npcs" sekmesi): koyu sol hizmet kartları + parşömen sağ NPC detay paneli.

    Sol  (~%42): "Services here" (Han, Tamir, Tüccarlar, Ahır, Sınıfınız, Meslekler, Uçuş, Banka, Müzayede, Diğerleri) kartları;
                 görev veren NPC'ler (!), favoriler ve son bakılanlar süzgeçleri; Hub aramasıyla anlık NPC araması.
    Sağ  (~%58): seçili NPC'nin bölge/koordinatı, adı, unvanı, hizmet etiketleri, 3D portresi, düğmeleri ve görev özeti.

    Veri: NpcFinder dizini (QuestieAdapter NpcDB bayrakları), C_Map koordinatları ve alt bölge adları, QuestPoints, WaypointArrow.
    Yürüyüş süresi = mesafe / 7 yd/sn (koşu hızı) tahminidir; mesafe okunamıyorsa "-" gösterilir.
]]

local INK, INK2, GREEN = I.INK, I.INK2, I.GREEN
local text, solid, paint, setFont = I.text, I.solid, I.paint, I.setFont
local FONT_TITLE, FONT_BODY, FONT_BOLD = I.FONT_TITLE, I.FONT_BODY, I.FONT_BOLD

local BRIGHT_GOLD = { 0.227, 0.141, 0.063 } -- parşömen üstünde koyu mürekkep
local GRAY = { 0.43, 0.31, 0.2 }
local BLUE = { 0.1, 0.35, 0.6 }
local ACCENT = { 0.62, 0.1, 0.1 }
local WHITE = "Interface\\Buttons\\WHITE8X8"
local ICON_AVAILABLE = "Interface\\GossipFrame\\AvailableQuestIcon"
local ICON_STAR = "Interface\\TargetingFrame\\UI-RaidTargetingIcon_1"
local ICON_CLOCK = "Interface\\Icons\\INV_Misc_PocketWatch_01"
local ICON_FOOT = "Interface\\Icons\\INV_Boots_Cloth_02"
local ICON_PIN = "Interface\\Minimap\\Tracking\\Target"
local CARD_HEIGHT = 56
local WALK_SPEED = 7 -- yarda/sn
local MAX_LIST = 60

local DEFS = {
    { key = "inn", services = { "inn" }, title = L["Han"], icon = "Interface\\Icons\\INV_Misc_Rune_01" },
    { key = "repair", services = { "repair" }, title = L["Tamir"], icon = "Interface\\Icons\\Trade_BlackSmithing" },
    { key = "vendor", services = { "vendor" }, title = L["Tüccarlar"], icon = "Interface\\Icons\\INV_Misc_Coin_01" },
    { key = "stable", services = { "stable" }, title = L["Ahır"], icon = "Interface\\Icons\\Ability_Mount_RidingHorse" },
    { key = "class", services = { "classtrainer" }, classOnly = true, title = L["Sınıfınız"], icon = "Interface\\Icons\\INV_Misc_Book_11" },
    { key = "profession", services = { "profession" }, title = L["Meslekler"], icon = "Interface\\Icons\\INV_Misc_Note_01" },
    { key = "flight", services = { "flight" }, title = L["Uçuş"], icon = "Interface\\Icons\\Ability_Druid_FlightForm" },
    { key = "bank", services = { "bank" }, title = L["Banka"], icon = "Interface\\Icons\\INV_Misc_Bag_10" },
    { key = "auction", services = { "auction" }, title = L["Müzayede"], icon = "Interface\\Icons\\INV_Hammer_20" },
    { key = "other", services = { "battle", "spirit" }, title = L["Diğerleri"], icon = "Interface\\Icons\\INV_Misc_QuestionMark" },
}

local TAGS = { inn = L["Konaklama"], vendor = L["Eşya satar"], repair = L["Tamir eder"] }

local V = {
    mode = "services", query = "", cards = {}, selected = nil, widgets = {}, summaries = {},
}
local W = V.widgets
local zoneOf = {}

local function finder()
    local module = QS.NpcFinder
    if module and module.enabled then return module end
    return nil
end

local function cfg()
    return QS.db and QS.db.settings and QS.db.settings.npcFinder
end

---------------------------------------------------------------------------
-- Yardımcılar
---------------------------------------------------------------------------
local function playerZone()
    local mapID = Geo.PlayerMap()
    return mapID and Geo.ZoneMap(mapID) or nil
end

local function recordZone(record)
    local cached = zoneOf[record.id]
    if cached == nil then
        cached = record.uiMap and Geo.ZoneMap(record.uiMap) or false
        zoneOf[record.id] = cached
    end
    return cached or nil
end

local function areaName(record, fallbackMap)
    if record and record.area and C_Map and C_Map.GetAreaInfo then
        local ok, name = pcall(C_Map.GetAreaInfo, record.area)
        if ok and type(name) == "string" and name ~= "" then return name end
    end
    return Geo.MapName(fallbackMap)
end

local function walkText(dist)
    if not dist then return "-" end
    local seconds = floor(dist / WALK_SPEED + 0.5)
    return format("%d:%02d", floor(seconds / 60), seconds % 60)
end

local function isPlayerClassTrainer(record)
    local sub = record.lsub or ""
    local localized, classFile = UnitClass("player")
    if localized and find(sub, lower(localized), 1, true) then return true end
    return classFile ~= nil and find(sub, lower(classFile), 1, true) ~= nil
end

local function matchesDef(record, def)
    local has = false
    for _, key in ipairs(record.services) do
        for _, wanted in ipairs(def.services) do
            if key == wanted then has = true end
        end
    end
    if not has then return false end
    if def.classOnly and not isPlayerClassTrainer(record) then return false end
    return true
end

local function tagsFor(npcID)
    local module = finder()
    local record = module and module:GetRecord(npcID)
    if not record then return nil end
    local tags = {}
    for _, key in ipairs(record.services) do
        local tag = TAGS[key] or module.ServiceLabel(key)
        local present = false
        for _, existing in ipairs(tags) do if existing == tag then present = true end end
        if not present then tags[#tags + 1] = tag end
    end
    return concat(tags, " · "), record
end

local function favorites()
    local c = cfg()
    return c and c.favorites or {}
end

local function favoriteCount()
    local count = 0
    for _ in pairs(favorites()) do count = count + 1 end
    return count
end

local function pushRecent(npcID)
    local recent = cfg() and cfg().recent
    if not (recent and npcID) then return end
    for position = #recent, 1, -1 do
        if recent[position] == npcID then table.remove(recent, position) end
    end
    table.insert(recent, 1, npcID)
    while #recent > 12 do table.remove(recent) end
end

---------------------------------------------------------------------------
-- Kart verisi
---------------------------------------------------------------------------
-- Genel NPC kartı. spawn: { map, x, y, dist } (nil olabilir).
local function npcCard(npcID, name, subTitle, spawn, title, icon, only)
    local module = finder()
    local record = module and module:GetRecord(npcID)
    local map = spawn and spawn.map or (record and record.uiMap)
    local zoneName = Geo.MapName(map and Geo.ZoneMap(map) or nil)
    local area = areaName(record, map)
    local sub = name
    if title then
        sub = name .. " · " .. (only and format(L["yalnızca %s"], zoneName or "?") or (area or zoneName or "?"))
    elseif subTitle and subTitle ~= "" then
        sub = subTitle .. " · " .. (area or zoneName or "?")
    else
        sub = area or zoneName or ""
    end
    local currentZone = playerZone()
    local other = spawn and spawn.map and currentZone and Geo.ZoneMap(spawn.map) ~= currentZone or false
    return {
        id = npcID, title = title or name, sub = sub, name = name, role = subTitle,
        map = map, x = spawn and spawn.x, y = spawn and spawn.y, dist = spawn and spawn.dist,
        zoneName = zoneName, area = area, icon = icon or "Interface\\Icons\\INV_Misc_QuestionMark", other = other or only,
        row = { kind = "npc", id = npcID, name = name, map = map, x = spawn and spawn.x, y = spawn and spawn.y },
    }
end

local function computeServices(done)
    local module = finder()
    if not (module and module:GetRecords()) then return nil end
    return Runner:Enqueue(function()
        local records = module:GetRecords()
        local zone = playerZone()
        local cards = {}
        for _, def in ipairs(DEFS) do
            local inZone, anywhere = {}, {}
            for _, record in ipairs(records) do
                if matchesDef(record, def) and module.FactionAllows(record) then
                    anywhere[#anywhere + 1] = record
                    if zone and recordZone(record) == zone then inZone[#inZone + 1] = record end
                end
                Runner.Checkpoint()
            end
            local pool = #inZone > 0 and inZone or anywhere
            local best, bestSpawn, bestDist
            for position = 1, min(#pool, 40) do
                local spawn = module.NearestSpawn(pool[position].id)
                if spawn then
                    local d = spawn.dist or 1e9
                    if not best or d < bestDist then best, bestSpawn, bestDist = pool[position], spawn, d end
                end
                Runner.Checkpoint()
            end
            if best then
                cards[#cards + 1] = npcCard(best.id, best.name, best.sub, bestSpawn, def.title, def.icon, #inZone == 0)
            end
        end
        return cards
    end, {
        name = "NpcsView:Services",
        onDone = function(cards) done(cards or {}) end,
        onError = function(err) geterrorhandler()("QuestScope NPC kartları başarısız: " .. tostring(err)) end,
    })
end

local function cardsFromIds(ids)
    local module = finder()
    local cards = {}
    for _, npcID in ipairs(ids) do
        local info = Adapter:GetNpcInfo(npcID)
        if info and info.known then
            local spawn = module and module.NearestSpawn(npcID)
            cards[#cards + 1] = npcCard(npcID, info.name, info.subName, spawn, nil, ICON_STAR)
        end
    end
    return cards
end

local function questNpcCards(entry)
    local module = finder()
    local cards = {}
    local zone = V.zone
    for _, npc in ipairs(entry and entry.npcs or {}) do
        local card = npcCard(npc.id or 0, npc.name, nil, { map = zone, x = npc.x, y = npc.y }, nil, ICON_AVAILABLE)
        card.sub = format(L["%d görev"], npc.count) .. " · " .. (Geo.MapName(zone) or "")
        card.other = false
        card.dist = module and select(2, Geo.Vector(zone, npc.x, npc.y)) or nil
        cards[#cards + 1] = card
    end
    return cards
end

---------------------------------------------------------------------------
-- Sol sütun
---------------------------------------------------------------------------
local function createCard(parent)
    local card = CreateFrame("Button", nil, parent)
    card:SetHeight(CARD_HEIGHT)
    card.iconBorder = solid(card, "BORDER", 0.3, 0.19, 0.09, 1)
    card.icon = card:CreateTexture(nil, "ARTWORK")
    card.icon:SetSize(32, 32)
    card.icon:SetPoint("LEFT", card, "LEFT", 10, 0)
    card.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    card.iconBorder:SetPoint("TOPLEFT", card.icon, "TOPLEFT", -1, 1)
    card.iconBorder:SetPoint("BOTTOMRIGHT", card.icon, "BOTTOMRIGHT", 1, -1)
    card.title = text(card, FONT_BOLD, BRIGHT_GOLD, 13)
    card.title:SetWordWrap(false)
    card.sub = text(card, FONT_BODY, GRAY, 10)
    card.sub:SetWordWrap(false)
    card.arrow = text(card, FONT_BOLD, GRAY, 14, "RIGHT")
    card.arrow:SetPoint("RIGHT", card, "RIGHT", -9, 0)
    card.arrow:SetText(">")
    card.go = CreateFrame("Button", nil, card)
    card.go:SetSize(22, 22)
    card.go:SetPoint("RIGHT", card.arrow, "LEFT", -8, 0)
    UI.SetBackdrop(card.go, {
        backdrop = { bgFile = WHITE, edgeFile = WHITE, edgeSize = 1, insets = { left = 1, right = 1, top = 1, bottom = 1 } },
        bg = { 0.9, 0.8, 0.6, 1 }, border = { 0.4, 0.27, 0.13, 1 },
    })
    local pin = card.go:CreateTexture(nil, "ARTWORK")
    pin:SetPoint("TOPLEFT", 3, -3)
    pin:SetPoint("BOTTOMRIGHT", -3, 3)
    pin:SetTexture(ICON_PIN)
    card.go:SetHighlightTexture(WHITE, "ADD")
    card.go:GetHighlightTexture():SetVertexColor(1, 1, 1, 0.15)
    card.go:SetScript("OnClick", function(self)
        local data = self:GetParent().data
        local module = finder()
        if data and module then module:Navigate(data.row) end
    end)
    card.go:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:SetText(L["Oraya git"], 1, 0.82, 0)
        GameTooltip:Show()
    end)
    card.go:SetScript("OnLeave", function() GameTooltip:Hide() end)
    card.time = text(card, FONT_BOLD, GRAY, 11, "RIGHT")
    card.time:SetPoint("RIGHT", card.go, "LEFT", -8, 0)
    card.foot = card:CreateTexture(nil, "ARTWORK")
    card.foot:SetSize(12, 12)
    card.foot:SetPoint("RIGHT", card.time, "LEFT", -3, 0)
    card.foot:SetTexture(ICON_FOOT)
    card:SetHighlightTexture(WHITE, "ADD")
    card:GetHighlightTexture():SetVertexColor(1, 0.9, 0.6, 0.06)
    card:SetScript("OnClick", function(self)
        V.selected = self.data
        V.refreshAll()
    end)
    return card
end

local function sameCard(a, b)
    return a and b and a.id == b.id and a.title == b.title
end

local function fillCard(card, data, y)
    local selected = sameCard(data, V.selected)
    UI.SetBackdrop(card, {
        backdrop = {
            bgFile = WHITE, edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", tile = false, edgeSize = 12,
            insets = { left = 3, right = 3, top = 3, bottom = 3 },
        },
        bg = selected and { 0.86, 0.72, 0.46, 1 } or { 0.94, 0.87, 0.7, 1 },
        border = selected and { 0.62, 0.1, 0.1, 1 } or { 0.45, 0.3, 0.15, 1 },
    })
    card.data = data
    card:ClearAllPoints()
    card:SetPoint("TOPLEFT", card:GetParent(), "TOPLEFT", 0, -y)
    card:SetPoint("TOPRIGHT", card:GetParent(), "TOPRIGHT", 0, -y)
    card.icon:SetTexture(data.icon)
    card.title:ClearAllPoints()
    card.title:SetPoint("TOPLEFT", card, "TOPLEFT", 54, -11)
    card.title:SetPoint("TOPRIGHT", card, "TOPRIGHT", -112, -11)
    card.title:SetText(data.title)
    card.sub:ClearAllPoints()
    card.sub:SetPoint("TOPLEFT", card, "TOPLEFT", 54, -30)
    card.sub:SetPoint("TOPRIGHT", card, "TOPRIGHT", -112, -30)
    card.sub:SetText(data.sub or "")
    card.time:SetText(walkText(data.dist))
    local color = data.other and BLUE or GRAY
    card.time:SetTextColor(color[1], color[2], color[3])
    card.go:SetEnabled(data.x ~= nil)
    card.go:SetAlpha(data.x and 1 or 0.4)
end

local function currentCards()
    return V.cards
end

function V.refreshLeft()
    if not W.pool then return end
    local module = finder()

    -- süzgeç düğmeleri
    local counts = { quest = V.questEntry and #V.questEntry.npcs or 0, fav = favoriteCount(), recent = cfg() and #cfg().recent or 0 }
    for _, button in ipairs(W.filters) do
        button.count:SetText(tostring(counts[button.qsKey]))
        button.line:SetShown(V.mode == button.qsKey)
    end
    W.servicesTab.line:SetShown(V.mode == "services")
    W.servicesTab.label:SetTextColor(V.mode == "services" and 1 or 0.7, V.mode == "services" and 0.82 or 0.7, V.mode == "services" and 0 or 0.72)

    local pool, content = W.pool, W.scroll:GetContent()
    pool:reset()
    local y, shown = 0, 0
    for _, data in ipairs(currentCards()) do
        shown = shown + 1
        if shown > MAX_LIST then break end
        fillCard(pool:acquire(), data, y)
        y = y + CARD_HEIGHT + 6
    end
    W.scroll:SetContentHeight(y + 4)

    local message
    if not module then
        message = L["NpcFinder modülü kapalı. Açmak için /qs enable npcfinder"]
    elseif not module:IsIndexReady() then
        message = format(L["NPC verisi hazırlanıyor… %d%%"], floor(module:GetProgress() * 100))
    elseif shown == 0 then
        message = V.loading and L["Aranıyor…"] or L["Burada eşleşen NPC yok."]
    end
    W.empty:SetText(message or "")
    W.empty:SetShown(message ~= nil)
end

---------------------------------------------------------------------------
-- Sağ sütun
---------------------------------------------------------------------------
local function questSummaryFor(npcID, zone)
    local cached = V.summaries[zone]
    if cached and cached.gen == Stats:Generation() then return cached.by[npcID], true end
    if V.summaryTask or not zone then return nil, false end
    local gen = Stats:Generation()
    V.summaryTask = Runner:Enqueue(function()
        local by = {}
        local stats = Stats:Get(zone)
        for _, quest in ipairs(stats and stats.quests or {}) do
            local record = QS.QuestPoints:Get(quest.id)
            if record then
                local seen = {}
                for _, list in ipairs({ record.starters, record.finishers }) do
                    for _, point in ipairs(list) do
                        local id = point.entityId
                        if id and not seen[id] then
                            seen[id] = true
                            local entry = by[id]
                            if not entry then
                                entry = { done = 0, available = 0, active = 0, locked = 0, names = {} }
                                by[id] = entry
                            end
                            local state = quest.state == "ready" and "active" or quest.state
                            entry[state] = (entry[state] or 0) + 1
                            if state == "available" or state == "active" then entry.names[#entry.names + 1] = quest.name end
                        end
                    end
                end
            end
            Runner.Checkpoint()
        end
        return by
    end, {
        name = "NpcsView:Quests",
        onDone = function(by)
            V.summaryTask = nil
            V.summaries[zone] = { gen = gen, by = by or {} }
            V.refreshDetail()
        end,
        onError = function(err)
            V.summaryTask = nil
            geterrorhandler()("QuestScope NPC görev özeti başarısız: " .. tostring(err))
        end,
    })
    return nil, false
end

local function openOnMap(data)
    if not (data and data.map) then return end
    if OpenWorldMap then
        pcall(OpenWorldMap, data.map)
    elseif _G.WorldMapFrame then
        pcall(ShowUIPanel, _G.WorldMapFrame)
        if _G.WorldMapFrame.SetMapID then pcall(_G.WorldMapFrame.SetMapID, _G.WorldMapFrame, data.map) end
    end
    if data.x and C_Map and C_Map.SetUserWaypoint and UiMapPoint and UiMapPoint.CreateFromCoordinates then
        pcall(function() C_Map.SetUserWaypoint(UiMapPoint.CreateFromCoordinates(data.map, data.x, data.y)) end)
    end
end

function V.refreshDetail()
    if not W.root then return end
    local data = V.selected
    W.root:SetShown(data ~= nil)
    W.detailEmpty:SetShown(data == nil)
    if not data then
        W.detailEmpty:SetText(L["Soldan bir NPC seçin."])
        return
    end

    local tags, record = tagsFor(data.id)
    W.zone:SetText(data.area and data.zoneName and data.area ~= data.zoneName and (data.zoneName .. " · " .. data.area) or (data.zoneName or ""))
    W.coords:SetText(data.x and format("%.1f, %.1f", data.x * 100, data.y * 100) or "")
    W.name:SetText(data.name)
    W.role:SetText(data.role or (record and record.sub) or "")
    W.tags:SetText(tags or data.title or "")
    W.serviceIcon:SetTexture(data.icon)

    W.model:ClearModel()
    if data.id and data.id > 0 then
        pcall(W.model.SetCreature, W.model, data.id)
        pcall(W.model.SetPortraitZoom, W.model, 0.85)
        pcall(W.model.SetRotation, W.model, 0)
    end

    local isFavorite = favorites()[data.id] == true
    W.favorite.label:SetText(isFavorite and L["Favoriden çıkar"] or L["Favori"])
    local hasPosition = data.x ~= nil
    for _, button in ipairs({ W.go, W.map }) do
        button:SetEnabled(hasPosition)
        button:SetAlpha(hasPosition and 1 or 0.5)
    end

    -- Görev özeti
    local zone = data.map and Geo.ZoneMap(data.map) or nil
    local summary, ready = questSummaryFor(data.id, zone)
    local lines = {}
    if not zone then
        lines[1] = L["Bu NPC'nin bölgesi bilinmiyor."]
    elseif not ready then
        lines[1] = L["Görev özeti hazırlanıyor…"]
    elseif not summary then
        lines[1] = L["Bu NPC ile ilişkili görev yok."]
    else
        lines[#lines + 1] = format(L["Tamamlanan: %d"], summary.done)
        if summary.available > 0 then lines[#lines + 1] = format(L["Alınabilir: %d"], summary.available) end
        if summary.active > 0 then lines[#lines + 1] = format(L["Günlükte: %d"], summary.active) end
        if summary.locked > 0 then lines[#lines + 1] = format(L["Kilitli: %d"], summary.locked) end
        for position, name in ipairs(summary.names) do
            if position > 6 then break end
            lines[#lines + 1] = "   - " .. name
        end
    end
    W.summary:SetText(concat(lines, "\n"))
    W.scrollDetail:SetContentHeight(260 + W.summary:GetStringHeight() + 20)
end

function V.refreshAll()
    if not (V.page and V.page:IsVisible()) then return end
    if not V.selected then V.selected = currentCards()[1] end
    V.refreshLeft()
    V.refreshDetail()
end

---------------------------------------------------------------------------
-- Veri akışı (mod -> kart listesi)
---------------------------------------------------------------------------
function V.loadCards()
    local module = finder()
    V.zone = playerZone()
    if module and not module:IsIndexReady() then module:EnsureIndex() end

    if V.query ~= "" and #V.query >= 2 and module and module:IsIndexReady() then
        V.mode = "search"
        V.loading = true
        module:Search(V.query, "any", "npc", function(rows)
            V.loading = false
            local cards = {}
            for _, row in ipairs(rows) do
                local spawn = row.x and { map = row.map, x = row.x, y = row.y, dist = row.dist } or nil
                local card = npcCard(row.id, row.name, row.sub, spawn, nil, ICON_STAR)
                card.icon = DEFS[3].icon
                cards[#cards + 1] = card
            end
            V.cards = cards
            V.selected = cards[1]
            V.refreshAll()
        end)
        return
    end
    if V.mode == "search" then V.mode = "services" end

    if V.mode == "services" then
        V.loading = true
        if V.serviceTask then Runner:Cancel(V.serviceTask) end
        V.serviceTask = computeServices(function(cards)
            V.serviceTask = nil
            V.loading = false
            V.serviceCards = cards
            if V.mode == "services" then
                V.cards = cards
                if not V.selected or not V.selected.title then V.selected = cards[1] end
                V.refreshAll()
            end
        end)
        if V.serviceCards then V.cards = V.serviceCards end
    elseif V.mode == "quest" then
        V.cards = questNpcCards(V.questEntry)
    elseif V.mode == "fav" then
        local ids = {}
        for npcID in pairs(favorites()) do ids[#ids + 1] = npcID end
        sort(ids)
        V.cards = cardsFromIds(ids)
    elseif V.mode == "recent" then
        V.cards = cardsFromIds(cfg() and cfg().recent or {})
    end
    if V.zone then
        V.questEntry = Stats:GetPins(V.zone, function(entry)
            V.questEntry = entry
            if V.mode == "quest" then V.cards = questNpcCards(entry) end
            V.refreshAll()
        end) or V.questEntry
    end
    V.refreshAll()
end

local function setMode(mode)
    V.mode = (V.mode == mode and mode ~= "services") and "services" or mode
    V.query = ""
    if W.hubSearch then W.hubSearch = nil end
    V.selected = nil
    V.loadCards()
end

---------------------------------------------------------------------------
-- Sayfa
---------------------------------------------------------------------------
local function buildLeft(page)
    local left = CreateFrame("Frame", nil, page)

    local tab = CreateFrame("Button", nil, left)
    tab:SetHeight(26)
    tab.label = text(tab, FONT_BOLD, BRIGHT_GOLD, 12, "CENTER")
    tab.label:SetPoint("CENTER", tab, "CENTER", 0, 0)
    tab.label:SetText(L["Buradaki hizmetler"])
    tab:SetWidth(tab.label:GetStringWidth() + 24)
    tab:SetPoint("TOPLEFT", left, "TOPLEFT", 6, -4)
    tab.line = solid(tab, "ARTWORK", ACCENT[1], ACCENT[2], ACCENT[3], 1)
    tab.line:SetPoint("BOTTOMLEFT", 0, 0)
    tab.line:SetPoint("BOTTOMRIGHT", 0, 0)
    tab.line:SetHeight(3)
    tab:SetScript("OnClick", function()
        V.mode = "services"
        V.query = ""
        V.selected = nil
        V.loadCards()
    end)
    W.servicesTab = tab

    W.filters = {}
    local previous
    for _, spec in ipairs({
        { "quest", ICON_AVAILABLE, L["Görev veren NPC'ler"] },
        { "fav", ICON_STAR, L["Favoriler"] },
        { "recent", ICON_CLOCK, L["Son bakılanlar"] },
    }) do
        local button = CreateFrame("Button", nil, left)
        button:SetSize(46, 26)
        button.qsKey = spec[1]
        button.icon = button:CreateTexture(nil, "ARTWORK")
        button.icon:SetSize(16, 16)
        button.icon:SetPoint("LEFT", button, "LEFT", 4, 0)
        button.icon:SetTexture(spec[2])
        button.count = text(button, FONT_BOLD, GRAY, 11)
        button.count:SetPoint("LEFT", button.icon, "RIGHT", 4, 0)
        button.line = solid(button, "ARTWORK", ACCENT[1], ACCENT[2], ACCENT[3], 1)
        button.line:SetPoint("BOTTOMLEFT", 0, 0)
        button.line:SetPoint("BOTTOMRIGHT", 0, 0)
        button.line:SetHeight(3)
        if previous then button:SetPoint("LEFT", previous, "RIGHT", 4, 0) else button:SetPoint("LEFT", tab, "RIGHT", 10, 0) end
        button:SetScript("OnClick", function(self) setMode(self.qsKey) end)
        button:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
            GameTooltip:SetText(spec[3], 1, 0.82, 0)
            GameTooltip:Show()
        end)
        button:SetScript("OnLeave", function() GameTooltip:Hide() end)
        W.filters[#W.filters + 1] = button
        previous = button
    end

    local scroll = UI.CreateScrollArea(left)
    scroll:SetPoint("TOPLEFT", left, "TOPLEFT", 6, -36)
    scroll:SetPoint("BOTTOMRIGHT", left, "BOTTOMRIGHT", -6, 4)
    W.scroll = scroll
    W.pool = I.newPool(scroll:GetContent(), createCard)
    W.empty = text(left, FONT_BODY, GRAY, 12, "CENTER")
    W.empty:SetPoint("CENTER", left, "CENTER", 0, 0)
    W.empty:SetWidth(240)
    return left
end

local function buildRight(page)
    local right = CreateFrame("Frame", nil, page)
    -- Pencere zemini parşömen olduğu için panel kendi zeminini çizmez; solda ince ayırıcı çizgi
    local divider = solid(right, "ARTWORK", 0.3, 0.19, 0.09, 0.55)
    divider:SetPoint("TOPLEFT", right, "TOPLEFT", -3, 0)
    divider:SetPoint("BOTTOMLEFT", right, "BOTTOMLEFT", -3, 0)
    divider:SetWidth(1)

    local scroll = UI.CreateScrollArea(right)
    scroll:SetPoint("TOPLEFT", right, "TOPLEFT", 4, -4)
    scroll:SetPoint("BOTTOMRIGHT", right, "BOTTOMRIGHT", -4, 4)
    W.scrollDetail = scroll
    local content = scroll:GetContent()

    W.detailEmpty = text(right, FONT_BOLD, INK2, 13, "CENTER")
    W.detailEmpty:SetPoint("CENTER", right, "CENTER", 0, 0)
    W.detailEmpty:SetWidth(300)

    local root = CreateFrame("Frame", nil, content)
    root:SetPoint("TOPLEFT", content, "TOPLEFT", 0, 0)
    root:SetPoint("TOPRIGHT", content, "TOPRIGHT", 0, 0)
    root:SetHeight(520)
    W.root = root

    W.zone = text(root, FONT_BODY, INK2, 12)
    W.zone:SetPoint("TOPLEFT", root, "TOPLEFT", 12, -10)
    W.coords = text(root, FONT_BOLD, INK2, 12, "RIGHT")
    W.coords:SetPoint("TOPRIGHT", root, "TOPRIGHT", -12, -10)

    -- 3D portre kutusu
    local box = CreateFrame("Frame", nil, root)
    box:SetSize(132, 150)
    box:SetPoint("TOPRIGHT", root, "TOPRIGHT", -12, -34)
    UI.SetBackdrop(box, {
        backdrop = { bgFile = WHITE, edgeFile = WHITE, edgeSize = 2, insets = { left = 2, right = 2, top = 2, bottom = 2 } },
        bg = { 0.12, 0.09, 0.06, 1 }, border = { 0.72, 0.52, 0.18, 1 },
    })
    W.model = CreateFrame("PlayerModel", nil, box)
    W.model:SetPoint("TOPLEFT", box, "TOPLEFT", 4, -4)
    W.model:SetPoint("BOTTOMRIGHT", box, "BOTTOMRIGHT", -4, 4)

    W.name = text(root, FONT_TITLE, INK, 24)
    W.name:SetPoint("TOPLEFT", root, "TOPLEFT", 12, -38)
    W.name:SetPoint("TOPRIGHT", box, "TOPLEFT", -10, 0)
    W.name:SetWordWrap(false)
    W.role = text(root, FONT_BODY, INK2, 13)
    W.role:SetPoint("TOPLEFT", W.name, "BOTTOMLEFT", 0, -6)
    W.role:SetPoint("TOPRIGHT", box, "TOPLEFT", -10, 0)
    W.role:SetWordWrap(false)
    W.serviceIcon = root:CreateTexture(nil, "ARTWORK")
    W.serviceIcon:SetSize(20, 20)
    W.serviceIcon:SetPoint("TOPLEFT", W.role, "BOTTOMLEFT", 0, -10)
    W.serviceIcon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    W.tags = text(root, FONT_BOLD, INK, 12)
    W.tags:SetPoint("LEFT", W.serviceIcon, "RIGHT", 6, 0)
    W.tags:SetPoint("RIGHT", box, "LEFT", -10, 0)
    W.tags:SetWordWrap(false)

    W.go = I.makeButton(root, L["Oraya git"], 120, "red", ICON_PIN)
    W.go:SetPoint("TOPLEFT", root, "TOPLEFT", 12, -200)
    W.go:SetScript("OnClick", function()
        local module = finder()
        if V.selected and module then
            module:Navigate(V.selected.row)
            pushRecent(V.selected.id)
        end
    end)
    W.map = I.makeButton(root, L["Haritada göster"], 140, "parch")
    W.map:SetPoint("LEFT", W.go, "RIGHT", 8, 0)
    W.map:SetScript("OnClick", function() openOnMap(V.selected) end)
    W.favorite = I.makeButton(root, L["Favori"], 110, "parch", ICON_STAR)
    W.favorite:SetPoint("LEFT", W.map, "RIGHT", 8, 0)
    W.favorite:SetScript("OnClick", function()
        local data = V.selected
        if not (data and data.id and cfg()) then return end
        local list = favorites()
        list[data.id] = (not list[data.id]) and true or nil
        V.refreshAll()
    end)
    W.details = I.makeButton(root, L["Ayrıntıları gör"], 140, "parch")
    W.details:SetPoint("TOPLEFT", W.go, "BOTTOMLEFT", 0, -8)
    W.details:SetScript("OnClick", function()
        local module = finder()
        if V.selected and module then
            pushRecent(V.selected.id)
            module:Toggle(V.selected.name)
        end
    end)

    local header = text(root, FONT_TITLE, INK, 16)
    header:SetPoint("TOPLEFT", root, "TOPLEFT", 12, -262)
    header:SetText(L["Görevler"])
    W.summary = text(root, FONT_BODY, INK, 12)
    W.summary:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 0, -8)
    W.summary:SetWidth(420)
    W.summary:SetJustifyV("TOP")
    W.summary:SetWordWrap(true)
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
        if width and width > 200 then
            left:SetWidth(floor(width * 0.42))
            W.summary:SetWidth(max(160, floor(width * 0.58) - 50))
        end
    end
    page:SetScript("OnSizeChanged", function(_, width) sizeColumns(width) end)
    sizeColumns((page:GetWidth() or 0) > 200 and page:GetWidth() or 1004)
    return page
end

local function onShow()
    V.loadCards()
end

local searchToken = 0
local function onSearchChanged(value)
    V.query = lower(value or "")
    searchToken = searchToken + 1
    local token = searchToken
    C_Timer.After(0.25, function()
        if token == searchToken and V.page and V.page:IsVisible() then
            if V.query == "" and V.mode == "search" then V.mode = "services" end
            V.selected = nil
            V.loadCards()
        end
    end)
end

local listener = {}
function listener:OnData()
    if V.page and V.page:IsVisible() then V.loadCards() end
end
function listener:OnQuests()
    if V.page and V.page:IsVisible() then V.refreshDetail() end
end
Events:Subscribe("QS_NPCFINDER_READY", listener, "OnData")
Events:Subscribe("ZONE_CHANGED_NEW_AREA", listener, "OnData")
Events:Subscribe("QS_ZONESTATS_CHANGED", listener, "OnQuests")

Hub:RegisterPage("npcs", {
    build = buildPage,
    onShow = onShow,
    parchment = true,
    hideFooter = true,
    placeholder = L["NPC ara"],
    onSearchChanged = onSearchChanged,
    onSearch = onSearchChanged,
    infoTitle = L["NPC & Hizmetler"],
    info = {
        L["Bulunduğunuz bölgedeki hizmetleri (han, tamir, tüccar, ahır, uçuş...) en yakın NPC ile listeler."],
        L["Arama kutusu NPC adı, unvanı veya hizmet türüne göre anlık süzer. Yürüyüş süresi 7 yd/sn hıza göre tahmindir."],
        L["Mavi süre, hizmetin başka bir bölgede olduğunu gösterir."],
    },
})
