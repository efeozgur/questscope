local addonName, QS = ...

local type, pairs, ipairs, pcall, tostring, tonumber = type, pairs, ipairs, pcall, tostring, tonumber
local floor, max, min = math.floor, math.max, math.min
local format, lower, find = string.format, string.lower, string.find
local sort, concat = table.sort, table.concat
local L, UI, Events, Geo = QS.L, QS.UI, QS.Events, QS.Geo
local Runner = QS.Runner

--[[
    NPC Arama (modül "NpcFinder").

    * QuestieAdapter'dan eğitmenleri, tüccarları ve hizmet NPC'lerini (tamirci, uçuş ustası, handan, bankacı,
      müzayedeci, ahır ustası, savaş ustası, ruh şifacısı) CoroutineRunner görevi olarak dizinler.
      Tüccarların sattığı eşyalar da dizinlenir ("eşya ara": o eşyayı hangi tüccar satıyor).
    * İsim, unvan (ör. "Mage Trainer") veya hizmet türüyle arama; sonuçlar oyuncuya uzaklığa göre sıralanır.
    * Seçilen NPC'ye WaypointArrow ile yönlendirme başlatılır.
    * Opsiyonel Syndicator entegrasyonu: yüklüyse eşyaların çantalardaki, bankadaki, postadaki, alt
      karakterlerdeki ve lonca bankasındaki sayıları gösterilir (Syndicator.API.GetInventoryInfoByItemID).
    * Dizin ilk kullanımda kurulur (tembel); ilerleme çubuğuyla gösterilir.
]]

local Finder = QS:RegisterModule("NpcFinder", {})
QS.NpcFinder = Finder

local EMPTY = QS.QuestieAdapter.EMPTY
local MAX_RESULTS = 80
local ENRICH = 40

local SERVICES = {
    { key = "trainer", flag = "TRAINER", label = L["Eğitmen"] },
    -- Türetilmiş hizmetler (bayrağı yok): eğitmenin unvanından ayrıştırılır
    { key = "classtrainer", label = L["Sınıf Eğitmeni"] },
    { key = "profession", label = L["Meslek"] },
    { key = "vendor", flag = "VENDOR", label = L["Tüccar"] },
    { key = "repair", flag = "REPAIR", label = L["Tamirci"] },
    { key = "flight", flag = "FLIGHT_MASTER", label = L["Uçuş ustası"] },
    { key = "inn", flag = "INNKEEPER", label = L["Handan"] },
    { key = "bank", flag = "BANKER", label = L["Bankacı"] },
    { key = "auction", flag = "AUCTIONEER", label = L["Müzayedeci"] },
    { key = "stable", flag = "STABLEMASTER", label = L["Ahır ustası"] },
    { key = "battle", flag = "BATTLEMASTER", label = L["Savaş ustası"] },
    { key = "spirit", flag = "SPIRIT_HEALER", label = L["Ruh şifacısı"] },
}
local SERVICE_BY_KEY = {}
for _, service in ipairs(SERVICES) do SERVICE_BY_KEY[service.key] = service end

local function cfg()
    return QS.db and QS.db.settings and QS.db.settings.npcFinder
end

local ticks = 0
local function step()
    ticks = ticks + 1
    if ticks >= 16 then
        ticks = 0
        Runner.Checkpoint()
    end
end

---------------------------------------------------------------------------
-- Syndicator (opsiyonel)
---------------------------------------------------------------------------
local Syn = {}

function Syn.Available()
    local root = rawget(_G, "Syndicator")
    local api = type(root) == "table" and root.API
    if type(api) ~= "table" or type(api.GetInventoryInfoByItemID) ~= "function" then return nil end
    if type(api.IsReady) == "function" then
        local ok, ready = pcall(api.IsReady)
        if ok and not ready then return nil end
    end
    return api
end

-- Dönüş: { mine = {bags, bank, mail, other}, alts = n, guild = n, total = n } veya nil
function Syn.Counts(itemID)
    local api = Syn.Available()
    if not api then return nil end
    local ok, info = pcall(api.GetInventoryInfoByItemID, itemID, true, false)
    if not ok or type(info) ~= "table" then return nil end

    local me = UnitName("player")
    local result = { bags = 0, bank = 0, mail = 0, other = 0, alts = 0, guild = 0, altList = {}, guildList = {} }
    for _, character in ipairs(info.characters or EMPTY) do
        local own = (character.bags or 0) + (character.bank or 0) + (character.mail or 0)
            + (character.equipped or 0) + (character.void or 0) + (character.auctions or 0)
        if character.character ~= me and own > 0 then
            result.altList[#result.altList + 1] = { name = character.character, count = own }
        end
        if character.character == me then
            result.bags = result.bags + (character.bags or 0)
            result.bank = result.bank + (character.bank or 0)
            result.mail = result.mail + (character.mail or 0)
            result.other = result.other + (character.equipped or 0) + (character.void or 0) + (character.auctions or 0)
        else
            result.alts = result.alts + own
        end
    end
    for _, guild in ipairs(info.guilds or EMPTY) do
        result.guild = result.guild + (guild.bank or 0)
        if (guild.bank or 0) > 0 then result.guildList[#result.guildList + 1] = { name = guild.guild, count = guild.bank } end
    end
    sort(result.altList, function(a, b) return a.count > b.count end)
    result.total = result.bags + result.bank + result.mail + result.other + result.alts + result.guild
    return result
end

function Syn.Format(counts)
    return format(L["Çanta %d  Banka %d  Posta %d  Altlar %d  Lonca %d"],
        counts.bags, counts.bank, counts.mail, counts.alts, counts.guild)
end

---------------------------------------------------------------------------
-- Dizin (CoroutineRunner görevi)
---------------------------------------------------------------------------
local index = { npcs = {}, items = {}, itemVendors = {}, npcItems = {}, ready = false, building = false, done = 0, total = 1 }
local buildTask

local function hasBit(value, bit)
    return type(value) == "number" and floor(value / bit) % 2 == 1
end

local function playerIsAlliance()
    return UnitFactionGroup("player") == "Alliance"
end

local function buildIndex()
    local adapter = QS.QuestieAdapter
    local bits = adapter:GetNpcFlagBits()
    local npcIDs = adapter:GetAllNpcIDs()
    if not bits or not npcIDs then return nil end
    local itemIDs = adapter:GetAllItemIDs() or EMPTY

    index.done, index.total = 0, max(1, #npcIDs + #itemIDs)

    local serviceBits = {}
    for _, service in ipairs(SERVICES) do
        if service.flag and bits[service.flag] then
            serviceBits[#serviceBits + 1] = { key = service.key, bit = bits[service.flag] }
        end
    end

    -- Sınıf eğitmeni ayrımı: unvanda bir sınıf adı (yerelleştirilmiş veya İngilizce kodu) geçer
    local classTokens = {}
    for classFile, localized in pairs(LOCALIZED_CLASS_NAMES_MALE or {}) do
        classTokens[#classTokens + 1] = lower(classFile)
        classTokens[#classTokens + 1] = lower(localized)
    end
    local function isClassTrainer(subTitle)
        for _, token in ipairs(classTokens) do
            if find(subTitle, token, 1, true) then return true end
        end
        return false
    end

    local npcs, byId = {}, {}
    for position = 1, #npcIDs do
        local summary = adapter:GetNpcSummary(npcIDs[position])
        if summary and summary.name and summary.flags then
            local services
            for _, entry in ipairs(serviceBits) do
                if hasBit(summary.flags, entry.bit) then
                    services = services or {}
                    services[#services + 1] = entry.key
                end
            end
            if services then
                for _, key in ipairs(services) do
                    if key == "trainer" then
                        local subTitle = summary.subName and lower(summary.subName) or ""
                        services[#services + 1] = isClassTrainer(subTitle) and "classtrainer" or "profession"
                        break
                    end
                end
                local record = {
                    id = summary.id, name = summary.name, sub = summary.subName, services = services,
                    uiMap = summary.zone and adapter:GetUiMapIdForArea(summary.zone) or nil, area = summary.zone,
                    faction = summary.faction,
                    lname = lower(summary.name), lsub = summary.subName and lower(summary.subName) or "",
                }
                npcs[#npcs + 1] = record
                byId[record.id] = record
            end
        end
        index.done = position
        step()
    end

    local items, itemVendors, npcItems = {}, {}, {}
    for position = 1, #itemIDs do
        local info = adapter:GetItemVendorInfo(itemIDs[position])
        if info and info.name and #info.vendors > 0 then
            items[#items + 1] = { id = info.id, name = info.name, lname = lower(info.name) }
            itemVendors[info.id] = info.vendors
            for _, npcID in ipairs(info.vendors) do
                local list = npcItems[npcID]
                if not list then
                    list = {}
                    npcItems[npcID] = list
                end
                list[#list + 1] = info.id
            end
        end
        index.done = #npcIDs + position
        step()
    end
    return npcs, byId, items, itemVendors, npcItems
end

function Finder:IsIndexReady()
    return index.ready
end

function Finder:GetProgress()
    return index.ready and 1 or (index.done / index.total)
end

function Finder:EnsureIndex()
    if index.ready or index.building then return end
    if not QS.QuestieAdapter:IsReady() then return end
    index.building = true
    buildTask = Runner:Enqueue(buildIndex, {
        name = "NpcFinder:Index",
        budget = 5,
        onDone = function(npcs, byId, items, itemVendors, npcItems)
            buildTask = nil
            index.building = false
            if not npcs then return end
            index.npcs, index.byId, index.items = npcs, byId, items
            index.itemVendors, index.npcItems = itemVendors, npcItems
            index.ready = true
            QS:Debug("NpcFinder: %d hizmet NPC'si, %d tüccar eşyası dizinlendi.", #npcs, #items)
            Events:Send("QS_NPCFINDER_READY", #npcs)
        end,
        onError = function(err)
            buildTask = nil
            index.building = false
            geterrorhandler()("QuestScope NpcFinder dizinleme başarısız: " .. tostring(err))
        end,
    })
end

---------------------------------------------------------------------------
-- Konum ve arama
---------------------------------------------------------------------------
-- NPC'nin oyuncuya en yakın konumu: { map, x, y, dist }
local function nearestSpawn(npcID)
    local adapter = QS.QuestieAdapter
    local info = adapter:GetNpcInfo(npcID)
    if not info or not info.known then return nil end
    local best
    for areaId, points in pairs(info.spawns) do
        local uiMap = adapter:GetUiMapIdForArea(areaId)
        if uiMap then
            for _, point in ipairs(points) do
                if type(point.x) == "number" and point.x >= 0 then
                    local x, y = point.x / 100, point.y / 100
                    local _, dist = Geo.Vector(uiMap, x, y)
                    if not best or (dist and (not best.dist or dist < best.dist)) then
                        best = { map = uiMap, x = x, y = y, dist = dist }
                    end
                end
            end
        end
    end
    return best
end

local function factionAllows(record)
    local faction = record.faction
    if not faction or faction == "AH" then return true end
    if faction == "A" then return playerIsAlliance() end
    if faction == "H" then return not playerIsAlliance() end
    return true
end

local function serviceLabels(record)
    local labels = {}
    for _, key in ipairs(record.services) do labels[#labels + 1] = SERVICE_BY_KEY[key].label end
    return concat(labels, ", ")
end

-- Sonuç satırı: { kind = "npc"|"item", id, name, sub, tags, map, x, y, dist, zone, itemID }
local function npcRow(record, spawn)
    return {
        kind = "npc", id = record.id, name = record.name, sub = record.sub, tags = serviceLabels(record),
        map = spawn and spawn.map or record.uiMap, x = spawn and spawn.x, y = spawn and spawn.y,
        dist = spawn and spawn.dist, zone = Geo.MapName(spawn and spawn.map or record.uiMap),
    }
end

local function sortByDistance(rows)
    sort(rows, function(a, b)
        if a.dist and b.dist and a.dist ~= b.dist then return a.dist < b.dist end
        if (a.dist ~= nil) ~= (b.dist ~= nil) then return a.dist ~= nil end
        return a.name < b.name
    end)
end

-- query: metin; service: "any" veya hizmet anahtarı; mode: "npc" | "item". onDone(rows) çağrılır.
function Finder:Search(query, service, mode, onDone)
    if not index.ready then
        self:EnsureIndex()
        return nil
    end
    if self.searchTask then Runner:Cancel(self.searchTask) end
    local text = lower(query or "")
    self.searchTask = Runner:Enqueue(function()
        local rows = {}
        local playerMap = Geo.ZoneMap(Geo.PlayerMap())

        if mode == "item" then
            if #text < 2 then return rows end
            local matches = {}
            for _, item in ipairs(index.items) do
                if find(item.lname, text, 1, true) then
                    matches[#matches + 1] = item
                    if #matches >= 30 then break end
                end
                step()
            end
            for _, item in ipairs(matches) do
                local best
                for position, npcID in ipairs(index.itemVendors[item.id]) do
                    if position > 12 then break end
                    local record = index.byId[npcID]
                    if record and factionAllows(record) then
                        local spawn = nearestSpawn(npcID)
                        if spawn and (not best or (spawn.dist and (not best.spawn.dist or spawn.dist < best.spawn.dist))) then
                            best = { record = record, spawn = spawn }
                        elseif spawn and not best then
                            best = { record = record, spawn = spawn }
                        end
                    end
                    step()
                end
                rows[#rows + 1] = {
                    kind = "item", id = item.id, itemID = item.id, name = item.name,
                    sub = best and best.record.name or nil, tags = L["Tüccar eşyası"],
                    map = best and best.spawn.map, x = best and best.spawn.x, y = best and best.spawn.y,
                    dist = best and best.spawn.dist, zone = best and Geo.MapName(best.spawn.map),
                    npcID = best and best.record.id,
                }
            end
            sortByDistance(rows)
            return rows
        end

        local serviceEntry = SERVICE_BY_KEY[service]
        local candidates = {}
        for _, record in ipairs(index.npcs) do
            local ok = factionAllows(record)
            if ok and serviceEntry then
                ok = false
                for _, key in ipairs(record.services) do
                    if key == serviceEntry.key then ok = true break end
                end
            end
            if ok and text ~= "" then
                ok = find(record.lname, text, 1, true) ~= nil or find(record.lsub, text, 1, true) ~= nil
            end
            if ok then candidates[#candidates + 1] = record end
            step()
        end

        -- Önce oyuncunun bölgesindekiler, sonra adı; ilk ENRICH kayıt için gerçek konum ve mesafe
        sort(candidates, function(a, b)
            local az, bz = a.uiMap == playerMap, b.uiMap == playerMap
            if az ~= bz then return az end
            return a.name < b.name
        end)
        for position = 1, min(#candidates, MAX_RESULTS) do
            local record = candidates[position]
            local spawn = position <= ENRICH and nearestSpawn(record.id) or nil
            rows[#rows + 1] = npcRow(record, spawn)
            step()
        end
        sortByDistance(rows)
        return rows
    end, {
        name = "NpcFinder:Search",
        onDone = function(rows)
            Finder.searchTask = nil
            if onDone then onDone(rows or {}) end
        end,
        onError = function(err)
            Finder.searchTask = nil
            geterrorhandler()("QuestScope NpcFinder araması başarısız: " .. tostring(err))
        end,
    })
    return self.searchTask
end

-- Satış listesi: NPC'nin sattığı eşyalar (en çok 8) ve Syndicator sayıları
function Finder:GetSoldItems(npcID)
    local list = index.npcItems[npcID]
    if not list then return {} end
    local result = {}
    for position = 1, min(#list, 8) do
        local itemID = list[position]
        local info = QS.QuestieAdapter:GetItemVendorInfo(itemID)
        result[#result + 1] = { id = itemID, name = info and info.name or tostring(itemID), counts = Syn.Counts(itemID) }
    end
    return result
end

function Finder:GetCounts(itemID)
    return Syn.Counts(itemID)
end

function Finder:IsSyndicatorAvailable()
    return Syn.Available() ~= nil
end

-- Bölge Atlası / NPC sayfası için dizin erişimi (dizin hazır değilse nil).
function Finder:GetRecords()
    return index.ready and index.npcs or nil
end

function Finder:GetRecord(npcID)
    return index.byId and index.byId[npcID] or nil
end

function Finder.NearestSpawn(npcID)
    return nearestSpawn(npcID)
end

function Finder.FactionAllows(record)
    return factionAllows(record)
end

function Finder.ServiceLabel(key)
    local service = SERVICE_BY_KEY[key]
    return service and service.label or key
end

function Finder.NpcRow(record, spawn)
    return npcRow(record, spawn)
end

-- Satırdaki hedefe yönlendirme oku başlatır.
function Finder:Navigate(row)
    if not (row and row.map and row.x) then
        QS:Print(L["Bu NPC için konum bulunamadı."])
        return false
    end
    local arrow = QS:GetModule("WaypointArrow")
    if not (arrow and arrow.enabled) then
        QS:Print(L["Yönlendirme oku kapalı. Açmak için /qs enable waypointarrow"])
        return false
    end
    local label = row.name
    if row.kind == "item" and row.sub then label = row.name .. " - " .. row.sub end
    return arrow:SetTarget({ mapID = row.map, x = row.x, y = row.y, label = label }, "manual")
end

---------------------------------------------------------------------------
-- Eşya arama (Syndicator sayıları için)
---------------------------------------------------------------------------
local function itemIcon(itemID)
    local icon = C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(itemID)
    if not icon and GetItemIcon then icon = GetItemIcon(itemID) end
    return icon or "Interface\\Icons\\INV_Misc_QuestionMark"
end

-- Kimlik veya ad; ad için önce tüccar eşya dizini (alt dize), ayrıca istemcinin bildiği tam ad/kimlik
function Finder:SearchItems(query, onDone)
    if self.itemTask then Runner:Cancel(self.itemTask) end
    local text = lower(query or "")
    self.itemTask = Runner:Enqueue(function()
        local results, seen = {}, {}
        local function add(itemID, name)
            if itemID and not seen[itemID] and #results < 40 then
                seen[itemID] = true
                results[#results + 1] = { id = itemID, name = name or tostring(itemID), icon = itemIcon(itemID) }
            end
        end
        if #text >= 2 then
            -- Tam kimlik/ad (istemci önbelleğinde varsa)
            if C_Item and C_Item.GetItemInfoInstant then
                local ok, itemID = pcall(C_Item.GetItemInfoInstant, query)
                if ok and type(itemID) == "number" then
                    local name = C_Item.GetItemNameByID and C_Item.GetItemNameByID(itemID)
                    add(itemID, name or query)
                end
            end
            for _, item in ipairs(index.items) do
                if find(item.lname, text, 1, true) then add(item.id, item.name) end
                step()
                if #results >= 40 then break end
            end
        end
        sort(results, function(a, b) return a.name < b.name end)
        return results
    end, {
        name = "NpcFinder:Items",
        onDone = function(results)
            Finder.itemTask = nil
            if onDone then onDone(results or {}) end
        end,
        onError = function(err)
            Finder.itemTask = nil
            geterrorhandler()("QuestScope NpcFinder eşya araması başarısız: " .. tostring(err))
        end,
    })
end

---------------------------------------------------------------------------
-- Pencere
---------------------------------------------------------------------------
local frame, pages, tabButtons
local npc = { rows = {}, buttons = {}, query = "", selected = nil }
local itm = { rows = {}, buttons = {}, query = "", selected = nil }
local searchPending, itemPending = false, false

local QUICK_FILTERS = {
    { key = "any", label = L["Tümü"] },
    { key = "classtrainer", label = L["Sınıf Eğitmeni"] },
    { key = "profession", label = L["Meslek"] },
    { key = "vendor", label = L["Tüccar"] },
    { key = "flight", label = L["Uçuş Noktası"] },
}

local COUNT_ICONS = {
    bags = "Interface\\Buttons\\Button-Backpack-Up",
    bank = "Interface\\Icons\\INV_Misc_Bag_10",
    alts = "Interface\\Icons\\INV_Misc_GroupLooking",
    mail = "Interface\\Icons\\INV_Misc_Note_01",
    guild = "Interface\\Icons\\INV_Shirt_GuildTabard_01",
    other = "Interface\\Icons\\INV_Misc_Gear_01",
}

local function iconText(path)
    return "|T" .. path .. ":14:14:0:0|t"
end

local function distanceText(row)
    if row.dist then
        if QS.db.settings.rpgMode == true then return "" end
        if row.dist >= 2000 then return format("%.1f km", row.dist * 0.9144 / 1000) end
        return format("%d yd", row.dist + 0.5)
    end
    return ""
end

-- Syndicator sayıları: ikonlu satırlar (Çanta, Banka, Alt Karakterler, Posta, Lonca Bankası)
local function countLines(counts)
    local lines = {
        iconText(COUNT_ICONS.bags) .. " " .. L["Çanta"] .. ": " .. counts.bags,
        iconText(COUNT_ICONS.bank) .. " " .. L["Banka"] .. ": " .. counts.bank,
        iconText(COUNT_ICONS.alts) .. " " .. L["Alt Karakterler"] .. ": " .. counts.alts,
        iconText(COUNT_ICONS.mail) .. " " .. L["Posta"] .. ": " .. counts.mail,
        iconText(COUNT_ICONS.guild) .. " " .. L["Lonca Bankası"] .. ": " .. counts.guild,
    }
    if counts.other > 0 then
        lines[#lines + 1] = iconText(COUNT_ICONS.other) .. " " .. L["Diğer (kuşanılmış/müzayede)"] .. ": " .. counts.other
    end
    for position = 1, min(#counts.altList, 4) do
        lines[#lines + 1] = "      |cff999999" .. counts.altList[position].name .. ": " .. counts.altList[position].count .. "|r"
    end
    for position = 1, min(#counts.guildList, 2) do
        lines[#lines + 1] = "      |cff999999" .. counts.guildList[position].name .. ": " .. counts.guildList[position].count .. "|r"
    end
    return lines
end

---------------------------------------------------------------------------
-- NPC sekmesi
---------------------------------------------------------------------------
local function showNpcDetail(row)
    local detailText = npc.detailText
    if not row then
        detailText:SetText("")
        return
    end
    local lines = {}
    local head = row.name .. (row.sub and (" <" .. row.sub .. ">") or "")
    lines[#lines + 1] = "|cffffd100" .. head .. "|r"
    if row.tags then lines[#lines + 1] = row.tags end
    if row.zone then lines[#lines + 1] = row.zone .. (distanceText(row) ~= "" and ("  -  " .. distanceText(row)) or "") end

    local sold = Finder:GetSoldItems(row.id)
    if #sold > 0 then
        lines[#lines + 1] = L["Sattığı eşyalar (örnek):"]
        for _, item in ipairs(sold) do
            local suffix = item.counts and ("  |cff88ccff" .. format("%d", item.counts.total) .. "|r") or ""
            lines[#lines + 1] = "  " .. item.name .. suffix
        end
    end
    detailText:SetText(table.concat(lines, "\n"))
end

local function selectNpc(position)
    npc.selected = position
    for buttonIndex, button in ipairs(npc.buttons) do button:SetSelected(buttonIndex == position) end
    local row = npc.rows[position]
    showNpcDetail(row)
    if row then Finder:Navigate(row) end -- satıra tıklayınca WaypointArrow yönlendirmesi başlar
end

local function renderNpcRows()
    local y = 0
    for position, row in ipairs(npc.rows) do
        local button = npc.buttons[position]
        if not button then
            button = CreateFrame("Button", nil, npc.content, "QuestScopeChoiceTemplate")
            button:SetHeight(40)
            button.Marker:SetAlpha(0)
            button.Label:ClearAllPoints()
            button.Label:SetPoint("TOPLEFT", button, "TOPLEFT", 8, -6)
            button.Label:SetPoint("TOPRIGHT", button, "TOPRIGHT", -80, -6)
            button.Label:SetWordWrap(false)
            button.Sub = button:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
            button.Sub:SetPoint("TOPLEFT", button.Label, "BOTTOMLEFT", 0, -4)
            button.Sub:SetPoint("TOPRIGHT", button, "TOPRIGHT", -8, -22)
            button.Sub:SetJustifyH("LEFT")
            button.Sub:SetWordWrap(false)
            UI:StyleText(button.Sub, "muted")
            button.Dist = button:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
            button.Dist:SetPoint("TOPRIGHT", button, "TOPRIGHT", -8, -7)
            button.Dist:SetJustifyH("RIGHT")
            UI:StyleText(button.Dist, "title")
            button.OnSelect = function(_, key) selectNpc(key) end
            npc.buttons[position] = button
        end
        button.qsKey = position
        button:SetLabel(row.name .. (row.sub and row.kind == "npc" and ("  <" .. row.sub .. ">") or ""))
        local detail = row.tags or ""
        if row.zone then detail = detail .. (detail ~= "" and "  -  " or "") .. row.zone end
        button.Sub:SetText(detail)
        button.Dist:SetText(distanceText(row))
        button:SetSelected(position == npc.selected)
        button:ClearAllPoints()
        button:SetPoint("TOPLEFT", npc.content, "TOPLEFT", 0, -y)
        button:SetPoint("TOPRIGHT", npc.content, "TOPRIGHT", 0, -y)
        button:Show()
        y = y + 42
    end
    for position = #npc.rows + 1, #npc.buttons do npc.buttons[position]:Hide() end
    npc.scroll:SetContentHeight(y)
end

local function runNpcSearch()
    searchPending = false
    if not (frame and frame:IsShown()) then return end
    if not index.ready then
        npc.status:SetText(QS.QuestieAdapter:IsReady() and L["Dizin kuruluyor..."] or L["QuestieDB hazır değil."])
        Finder:EnsureIndex()
        return
    end
    Finder:Search(npc.query, cfg().service or "any", "npc", function(result)
        npc.rows = result
        npc.selected = nil
        npc.status:SetText(format(L["%d sonuç"], #npc.rows))
        renderNpcRows()
        showNpcDetail(nil)
    end)
end

local function scheduleNpcSearch()
    if searchPending then return end
    searchPending = true
    C_Timer.After(0.25, runNpcSearch)
end

local function refreshFilterButtons()
    local current = cfg().service or "any"
    for _, button in ipairs(npc.filterButtons) do button:SetSelected(button.qsKey == current) end
end

---------------------------------------------------------------------------
-- Eşya sayımı sekmesi (Syndicator)
---------------------------------------------------------------------------
local function showItemDetail(row)
    if not row then
        itm.detailText:SetText("")
        return
    end
    local lines = { "|cffffd100" .. iconText(row.icon) .. " " .. row.name .. "|r" }
    local counts = Finder:GetCounts(row.id)
    if counts then
        lines[#lines + 1] = format(L["Sahip olunan: %d"], counts.total)
        for _, line in ipairs(countLines(counts)) do lines[#lines + 1] = line end
    else
        lines[#lines + 1] = L["Sahip olunan: 0"]
    end
    itm.detailText:SetText(table.concat(lines, "\n"))
end

local function selectItem(position)
    itm.selected = position
    for buttonIndex, button in ipairs(itm.buttons) do button:SetSelected(buttonIndex == position) end
    showItemDetail(itm.rows[position])
end

local function renderItemRows()
    local y = 0
    for position, row in ipairs(itm.rows) do
        local button = itm.buttons[position]
        if not button then
            button = CreateFrame("Button", nil, itm.content, "QuestScopeChoiceTemplate")
            button:SetHeight(30)
            button.Marker:SetAlpha(0)
            button.Icon = button:CreateTexture(nil, "ARTWORK")
            button.Icon:SetSize(22, 22)
            button.Icon:SetPoint("LEFT", button, "LEFT", 6, 0)
            button.Label:ClearAllPoints()
            button.Label:SetPoint("LEFT", button, "LEFT", 34, 0)
            button.Label:SetPoint("RIGHT", button, "RIGHT", -60, 0)
            button.Label:SetWordWrap(false)
            button.Total = button:CreateFontString(nil, "ARTWORK", "GameFontNormal")
            button.Total:SetPoint("RIGHT", button, "RIGHT", -8, 0)
            UI:StyleText(button.Total, "title")
            button.OnSelect = function(_, key) selectItem(key) end
            itm.buttons[position] = button
        end
        button.qsKey = position
        button.Icon:SetTexture(row.icon)
        button:SetLabel(row.name)
        local counts = Finder:GetCounts(row.id)
        button.Total:SetText(counts and tostring(counts.total) or "0")
        button:SetSelected(position == itm.selected)
        button:ClearAllPoints()
        button:SetPoint("TOPLEFT", itm.content, "TOPLEFT", 0, -y)
        button:SetPoint("TOPRIGHT", itm.content, "TOPRIGHT", 0, -y)
        button:Show()
        y = y + 32
    end
    for position = #itm.rows + 1, #itm.buttons do itm.buttons[position]:Hide() end
    itm.scroll:SetContentHeight(y)
end

local function runItemSearch()
    itemPending = false
    if not (frame and frame:IsShown()) then return end
    if not Finder:IsSyndicatorAvailable() then
        itm.status:SetText(L["Eşya sayıları için Syndicator eklentisi gerekir."])
        return
    end
    Finder:EnsureIndex()
    Finder:SearchItems(itm.query, function(result)
        itm.rows = result
        itm.selected = nil
        itm.status:SetText(index.ready and format(L["%d sonuç"], #itm.rows) or L["Dizin kuruluyor..."])
        renderItemRows()
        showItemDetail(nil)
    end)
end

local function scheduleItemSearch()
    if itemPending then return end
    itemPending = true
    C_Timer.After(0.3, runItemSearch)
end

---------------------------------------------------------------------------
-- Pencere kurulumu
---------------------------------------------------------------------------
local function savePosition(self)
    local c = cfg()
    local point, _, relPoint, x, y = self:GetPoint()
    if c and point then c.pos = { point = point, relPoint = relPoint, x = x, y = y } end
end

local currentPage = "npc"

local function showPage(key)
    currentPage = key
    for pageKey, page in pairs(pages) do
        page:SetShown(pageKey == key)
        tabButtons[pageKey]:SetSelected(pageKey == key)
    end
    if key == "items" then scheduleItemSearch() else scheduleNpcSearch() end
end

local function buildDetailCard(parent, height)
    local card = CreateFrame("Frame", nil, parent, "QuestScopeCardTemplate")
    card:SetPoint("BOTTOMLEFT", parent, "BOTTOMLEFT", 0, 0)
    card:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", 0, 0)
    card:SetHeight(height)
    local text = UI:CreateFontString(card, "", "body", "GameFontHighlightSmall")
    text:SetPoint("TOPLEFT", card, "TOPLEFT", 10, -8)
    text:SetPoint("BOTTOMRIGHT", card, "BOTTOMRIGHT", -10, 8)
    text:SetJustifyV("TOP")
    return card, text
end

local function buildNpcPage(parent)
    local page = CreateFrame("Frame", nil, parent)
    page:SetAllPoints()

    npc.search = UI.CreateSearchBox(page, L["Ad, unvan veya hizmet..."], function(text)
        npc.query = text or ""
        scheduleNpcSearch()
    end)
    npc.search:SetPoint("TOPLEFT", page, "TOPLEFT", 0, 0)
    npc.search:SetPoint("TOPRIGHT", page, "TOPRIGHT", -2, 0)

    -- Hızlı filtre düğmeleri
    npc.filterButtons = {}
    local previous
    for _, filter in ipairs(QUICK_FILTERS) do
        local button = CreateFrame("Button", nil, page, "QuestScopeChoiceTemplate")
        button:SetSize(92, 22)
        button.Marker:SetAlpha(0)
        button.Label:ClearAllPoints()
        button.Label:SetPoint("CENTER")
        button:SetLabel(filter.label)
        button.qsKey = filter.key
        button.OnSelect = function(_, key)
            cfg().service = key
            refreshFilterButtons()
            scheduleNpcSearch()
        end
        if previous then
            button:SetPoint("LEFT", previous, "RIGHT", 4, 0)
        else
            button:SetPoint("TOPLEFT", npc.search, "BOTTOMLEFT", 0, -6)
        end
        npc.filterButtons[#npc.filterButtons + 1] = button
        previous = button
    end

    npc.progress = UI.CreateAnimatedProgressBar(page, 100, 12, "CENTER")
    npc.progress:SetPoint("TOPLEFT", npc.filterButtons[1], "BOTTOMLEFT", 0, -6)
    npc.progress:SetPoint("RIGHT", page, "RIGHT", -2, 0)
    -- İlerleme çubuğunun kendi OnUpdate'i animasyona ayrılmıştır; ilerlemeyi ayrı bir sürücü çerçeve okur.
    local driver = CreateFrame("Frame", nil, npc.progress)
    driver:SetScript("OnUpdate", function(self)
        if index.ready then
            npc.progress:Hide()
            self:SetScript("OnUpdate", nil)
            return
        end
        npc.progress:SetProgress(Finder:GetProgress())
    end)

    npc.status = UI:CreateFontString(page, "", "muted", "GameFontDisableSmall")
    npc.status:SetPoint("TOPLEFT", npc.progress, "BOTTOMLEFT", 0, -3)

    local card, text = buildDetailCard(page, 150)
    npc.detailText = text
    npc.scroll = UI.CreateScrollArea(page)
    npc.scroll:SetPoint("TOPLEFT", npc.status, "BOTTOMLEFT", 0, -4)
    npc.scroll:SetPoint("BOTTOMRIGHT", card, "TOPRIGHT", 0, 6)
    npc.content = npc.scroll:GetContent()
    return page
end

local function buildItemPage(parent)
    local page = CreateFrame("Frame", nil, parent)
    page:SetAllPoints()

    itm.search = UI.CreateSearchBox(page, L["Eşya adı veya kimliği..."], function(text)
        itm.query = text or ""
        scheduleItemSearch()
    end)
    itm.search:SetPoint("TOPLEFT", page, "TOPLEFT", 0, 0)
    itm.search:SetPoint("TOPRIGHT", page, "TOPRIGHT", -2, 0)

    itm.status = UI:CreateFontString(page, "", "muted", "GameFontDisableSmall")
    itm.status:SetPoint("TOPLEFT", itm.search, "BOTTOMLEFT", 0, -6)
    itm.status:SetPoint("TOPRIGHT", itm.search, "BOTTOMRIGHT", 0, -6)
    itm.status:SetJustifyH("LEFT")

    local card, text = buildDetailCard(page, 190)
    itm.detailText = text
    itm.scroll = UI.CreateScrollArea(page)
    itm.scroll:SetPoint("TOPLEFT", itm.status, "BOTTOMLEFT", 0, -4)
    itm.scroll:SetPoint("BOTTOMRIGHT", card, "TOPRIGHT", 0, 6)
    itm.content = itm.scroll:GetContent()
    return page
end

local function build()
    local c = cfg()
    frame = UI.CreateThemedWindow("QuestScopeNpcFinderFrame", L["NPC Arama"], 520, 600,
        { minWidth = 460, minHeight = 460, gear = true })
    frame:SetFrameStrata("HIGH")
    frame.OnMoved = savePosition
    frame.OnResized = function()
        renderNpcRows()
        renderItemRows()
    end
    local pos = c.pos
    if type(pos) == "table" and pos.point then
        frame:SetPoint(pos.point, UIParent, pos.relPoint or pos.point, pos.x or 0, pos.y or 0)
    else
        frame:SetPoint("CENTER", UIParent, "CENTER", 120, 0)
    end
    table.insert(UISpecialFrames, "QuestScopeNpcFinderFrame")

    local body = frame:GetBody()

    -- İki sekme: NPC / hizmet ve (Syndicator ile) eşya sayımı
    tabButtons = {}
    local npcTab = CreateFrame("Button", nil, body, "QuestScopeTabTemplate")
    npcTab:SetLabel(L["NPC / hizmet"])
    npcTab:SetPoint("TOPLEFT", body, "TOPLEFT", 0, 0)
    npcTab:SetScript("OnClick", function() showPage("npc") end)
    local itemTab = CreateFrame("Button", nil, body, "QuestScopeTabTemplate")
    itemTab:SetLabel(L["Eşya Sayımı"])
    itemTab:SetPoint("LEFT", npcTab, "RIGHT", 4, 0)
    itemTab:SetScript("OnClick", function() showPage("items") end)
    tabButtons.npc, tabButtons.items = npcTab, itemTab

    local container = CreateFrame("Frame", nil, body)
    container:SetPoint("TOPLEFT", npcTab, "BOTTOMLEFT", 0, -6)
    container:SetPoint("BOTTOMRIGHT", body, "BOTTOMRIGHT", 0, 0)
    pages = { npc = buildNpcPage(container), items = buildItemPage(container) }

    frame:SetScript("OnShow", function()
        if not index.ready then
            npc.progress:Show()
            Finder:EnsureIndex()
        else
            npc.progress:Hide()
        end
        refreshFilterButtons()
        showPage(currentPage)
    end)
    frame:Hide()
end

function Finder:OnIndexReady()
    if frame and frame:IsShown() then
        scheduleNpcSearch()
        if currentPage == "items" then scheduleItemSearch() end
    end
end

function Finder:OnSettingChanged(_, key)
    if key == "rpgMode" and frame and frame:IsShown() then renderNpcRows() end
end

-- NPC dizini girişte kurulur ama zincir dizini bittikten SONRA: Runner kuyruğu FIFO olduğu için
-- önce kurulursa Zincirler sekmesi onun arkasında bekler.
function Finder:OnChainUpdated(_, kind)
    if kind == "evaluated" then self:EnsureIndex() end
end

function Finder:OnQuestieReady()
    C_Timer.After(45, function()
        if Finder.enabled then Finder:EnsureIndex() end -- zincir olayı gelmezse yine de kur
    end)
end

function Finder:OnEnable()
    Events:Subscribe("QS_QUESTIE_READY", self, "OnQuestieReady")
    Events:Subscribe("QS_CHAINDB_UPDATED", self, "OnChainUpdated")
    if QS.QuestieAdapter:IsReady() and QS.ChainDB and QS.ChainDB:IsEvaluated() then self:EnsureIndex() end
    Events:Subscribe("QS_NPCFINDER_READY", self, "OnIndexReady")
    Events:Subscribe("QS_SETTING_CHANGED", self, "OnSettingChanged")
end

function Finder:OnDisable()
    if buildTask then Runner:Cancel(buildTask) buildTask = nil index.building = false end
    if self.searchTask then Runner:Cancel(self.searchTask) self.searchTask = nil end
    if self.itemTask then Runner:Cancel(self.itemTask) self.itemTask = nil end
    if frame then frame:Hide() end
end

function Finder:Toggle(initialQuery)
    if not self.enabled then
        QS:Print(L["NpcFinder modülü kapalı. Açmak için /qs enable npcfinder"])
        return
    end
    if not frame then build() end
    if initialQuery and initialQuery ~= "" then
        npc.search:SetText(initialQuery)
        npc.query = initialQuery
        frame:Show()
        showPage("npc")
    elseif frame:IsShown() then
        frame:Hide()
    else
        frame:Show()
    end
end

QS.SlashCommands.npcfinder = function(rest) Finder:Toggle(rest) end
QS.SlashCommands.npc = QS.SlashCommands.npcfinder
