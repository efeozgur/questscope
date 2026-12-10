local addonName, QS = ...

local type, pairs, ipairs, pcall, tostring, tonumber = type, pairs, ipairs, pcall, tostring, tonumber
local floor, min, max, abs, sqrt, sin, cos, atan2 =
    math.floor, math.min, math.max, math.abs, math.sqrt, math.sin, math.cos, math.atan2
local format, lower = string.format, string.lower
local sort = table.sort
local L, UI, Events, Geo = QS.L, QS.UI, QS.Events, QS.Geo
local Runner = QS.Runner

--[[
    Harita katmanları (modül "MapCanvas").

    * QuestieDB noktalarını (QuestPoints) WorldMapFrame üzerine ve mini haritaya çizer:
      görev verenler (!), teslim noktaları (?), hedef pinleri (nokta) ve hedef alan kaplamaları
      (dünya haritasında daire / dışbükey çokgen, mini haritada daire).
    * Gösterilen görevler: görev günlüğündekiler + ChainDatabase'e göre şu an alınabilir zincir görevleri.
    * Ağır hesaplar CoroutineRunner görevleridir (kare başına 0.45 ms).
    * Haritadaki bir görev ikonuna (kendi pinlerimiz veya Blizzard'ın görev simgeleri) tıklamak, sürüklenebilir
      ve konumunu hatırlayan "yüzer görev bilgi kartı"nı açar.
    * WorldMapFrame'e yalnızca hooksecurefunc/HookScript ile bağlanılır; kendi çerçevelerimiz tuvalin çocuğudur.
]]

local MapCanvas = QS:RegisterModule("MapCanvas", {})

local WHITE = "Interface\\Buttons\\WHITE8X8"
local CIRCLE_MASK = "Interface\\CharacterFrame\\TempPortraitAlphaMask"
local PIN_SIZE, TARGET_SIZE = 18, 13
local issecret = issecretvalue or function() return false end

local function cfg()
    return QS.db and QS.db.settings and QS.db.settings.mapCanvas
end

local ticks = 0
local function step()
    ticks = ticks + 1
    if ticks >= 8 then
        ticks = 0
        Runner.Checkpoint()
    end
end

local function titleFor(questID)
    local title = C_QuestLog.GetTitleForQuestID and C_QuestLog.GetTitleForQuestID(questID)
    if type(title) == "string" and title ~= "" and not issecret(title) then return title end
    return QS.QuestieAdapter:GetQuestName(questID) or (L["Görev"] .. " " .. questID)
end

local function difficultyColor(level)
    if type(level) == "number" and level > 0 and GetQuestDifficultyColor then
        local ok, color = pcall(GetQuestDifficultyColor, level)
        if ok and type(color) == "table" and color.r then return color.r, color.g, color.b end
    end
    return 1, 0.82, 0
end

---------------------------------------------------------------------------
-- Simgeler ve pinler
---------------------------------------------------------------------------
-- Blizzard'ın standart görev simgeleri: sarı ünlem (alınabilir), sarı soru işareti (teslim), hedef simgesi
local ICONS = {
    starter = "Interface\\GossipFrame\\AvailableQuestIcon",
    finisher = "Interface\\GossipFrame\\ActiveQuestIcon",
    target = "Interface\\Minimap\\Tracking\\Target",
}

local function createPin(parent, interactive)
    local pin = CreateFrame(interactive and "Button" or "Frame", nil, parent)
    pin:SetSize(PIN_SIZE, PIN_SIZE)
    pin.Icon = pin:CreateTexture(nil, "ARTWORK")
    pin.Icon:SetAllPoints()
    return pin
end

local function configurePin(pin, desc)
    pin.qsDesc = desc
    local size = desc.kind == "target" and TARGET_SIZE or PIN_SIZE
    pin:SetSize(size, size)
    pin.Icon:SetTexture(ICONS[desc.kind])
    pin.Icon:SetVertexColor(1, 1, 1)
    -- Teslime hazır olmayan görevin soru işareti soluk (gri) görünür
    pin.Icon:SetDesaturated(desc.kind == "finisher" and not desc.ready)
    if desc.kind == "target" then pin.Icon:SetVertexColor(1, 0.82, 0.2) end
end

local ROLE_TEXT = {
    starter = L["Görevi veren"],
    finisher = L["Teslim noktası"],
    target = L["Hedef"],
}

local liveObjectives -- aşağıda tanımlanır (kart bölümü)

-- Pin üzerine gelince: görev adı, pinin rolü ve hedef özeti (canlı hedefler veya veritabanı metni)
local function pinOnEnter(pin)
    local desc = pin.qsDesc
    if not desc then return end
    GameTooltip:SetOwner(pin, "ANCHOR_RIGHT")
    GameTooltip:SetText(titleFor(desc.questID), 1, 0.82, 0)
    local role = ROLE_TEXT[desc.kind]
    if desc.label then role = role .. ": " .. desc.label end
    GameTooltip:AddLine(role, 1, 1, 1)

    local inLog = C_QuestLog.GetLogIndexForQuestID and C_QuestLog.GetLogIndexForQuestID(desc.questID)
    local shown = false
    if inLog then
        local objectives = liveObjectives(desc.questID)
        for _, objective in ipairs(objectives) do
            if objective.text ~= "" then
                if not shown then
                    GameTooltip:AddLine(" ")
                    GameTooltip:AddLine(L["Hedefler"], 1, 0.82, 0)
                    shown = true
                end
                if objective.finished then
                    GameTooltip:AddLine("- " .. objective.text, 0.4, 0.9, 0.4)
                else
                    GameTooltip:AddLine("- " .. objective.text, 0.9, 0.9, 0.9)
                end
            end
        end
    else
        local details = QS.QuestieAdapter:GetQuestDetails(desc.questID)
        if details and #details.objectivesText > 0 then
            GameTooltip:AddLine(" ")
            GameTooltip:AddLine(table.concat(details.objectivesText, " "), 0.9, 0.9, 0.9, true)
        end
    end
    GameTooltip:AddLine(" ")
    GameTooltip:AddLine(L["Sol tık: görev bilgi kartı"], 0.6, 0.8, 1)
    GameTooltip:Show()
end

local function pinOnClick(pin)
    local desc = pin.qsDesc
    if desc then MapCanvas:OpenCard(desc.questID) end
end

---------------------------------------------------------------------------
-- Görev kümesi ve pin hesaplama (CoroutineRunner görevleri içinde çalışır)
---------------------------------------------------------------------------
local function relevantQuests()
    local list, seen = {}, {}
    local QL = C_QuestLog
    if QL and QL.GetNumQuestLogEntries and QL.GetInfo then
        for index = 1, (QL.GetNumQuestLogEntries()) do
            local info = QL.GetInfo(index)
            if info and not info.isHeader and info.questID and not info.isHidden then
                local ready = QL.ReadyForTurnIn and QL.ReadyForTurnIn(info.questID)
                list[#list + 1] = { id = info.questID, inLog = true, ready = ready and true or false }
                seen[info.questID] = true
            end
        end
    end
    local c = cfg()
    if c.showStarters and QS.ChainDB and QS.ChainDB:IsEvaluated() then
        local added = 0
        for _, summary in ipairs(QS.ChainDB:GetAccessibleChains()) do
            for _, questID in ipairs(summary.available) do
                if not seen[questID] and added < 200 then
                    seen[questID] = true
                    added = added + 1
                    list[#list + 1] = { id = questID, inLog = false, ready = false }
                end
            end
        end
    end
    return list
end

local function convexHull(points)
    local sorted = {}
    for index, point in ipairs(points) do sorted[index] = point end
    sort(sorted, function(a, b)
        if a[1] ~= b[1] then return a[1] < b[1] end
        return a[2] < b[2]
    end)
    local function cross(o, a, b)
        return (a[1] - o[1]) * (b[2] - o[2]) - (a[2] - o[2]) * (b[1] - o[1])
    end
    local lowerHull = {}
    for _, point in ipairs(sorted) do
        while #lowerHull >= 2 and cross(lowerHull[#lowerHull - 1], lowerHull[#lowerHull], point) <= 0 do
            lowerHull[#lowerHull] = nil
        end
        lowerHull[#lowerHull + 1] = point
    end
    local upperHull = {}
    for index = #sorted, 1, -1 do
        local point = sorted[index]
        while #upperHull >= 2 and cross(upperHull[#upperHull - 1], upperHull[#upperHull], point) <= 0 do
            upperHull[#upperHull] = nil
        end
        upperHull[#upperHull + 1] = point
    end
    lowerHull[#lowerHull] = nil
    upperHull[#upperHull] = nil
    for _, point in ipairs(upperHull) do lowerHull[#lowerHull + 1] = point end
    return lowerHull
end

local function buildArea(questID, points)
    if #points < 2 then return nil end
    local minX, maxX, minY, maxY = 1e9, -1e9, 1e9, -1e9
    local sx, sy = 0, 0
    for _, point in ipairs(points) do
        minX, maxX = min(minX, point[1]), max(maxX, point[1])
        minY, maxY = min(minY, point[2]), max(maxY, point[2])
        sx, sy = sx + point[1], sy + point[2]
    end
    if maxX - minX > 0.4 or maxY - minY > 0.4 then return nil end -- çok dağınık: yalnızca pinler

    local area = { questID = questID, points = points, cx = sx / #points, cy = sy / #points, kind = "circle" }
    if #points >= 4 then
        local hull = convexHull(points)
        if #hull >= 3 then
            area.kind = "poly"
            area.hull = hull
        end
    end
    return area
end

-- targetMap haritası için pin ve alan tanımlayıcıları üretir.
local function computePins(targetMap, limit, allowOutside)
    local c = cfg()
    local pins, groups, seen = {}, {}, {}

    for _, quest in ipairs(relevantQuests()) do
        local record = QS.QuestPoints:Get(quest.id)
        if record then
            local function add(list, kind)
                for _, point in ipairs(list) do
                    local nx, ny = Geo.Project(point.uiMap, point.x, point.y, targetMap, allowOutside)
                    if nx then
                        local key = quest.id .. kind .. floor(nx * 400) .. ":" .. floor(ny * 400)
                        if not seen[key] and #pins < limit then
                            seen[key] = true
                            pins[#pins + 1] = {
                                questID = quest.id, kind = kind, nx = nx, ny = ny,
                                label = point.name, ready = quest.ready,
                            }
                            if kind == "target" then
                                local group = groups[quest.id]
                                if not group then
                                    group = {}
                                    groups[quest.id] = group
                                end
                                group[#group + 1] = { nx, ny }
                            end
                        end
                    end
                    step()
                end
            end

            if not quest.inLog then
                add(record.starters, "starter")
            else
                add(record.finishers, "finisher")
                if not quest.ready then add(record.targets, "target") end
            end
        end
        step()
        if #pins >= limit then break end
    end

    local areas = {}
    if c.showAreas then
        for questID, points in pairs(groups) do
            local area = buildArea(questID, points)
            if area then areas[#areas + 1] = area end
            step()
        end
    end
    return pins, areas
end

---------------------------------------------------------------------------
-- Dünya haritası katmanı
---------------------------------------------------------------------------
local world = { overlay = nil, pins = {}, circles = {}, lines = {}, descs = {}, areas = {}, timer = 0, mapID = nil }
local worldTask

local function canvasScale()
    local map = _G.WorldMapFrame
    local container = map and map.ScrollContainer
    local scale = container and container.GetCanvasScale and container:GetCanvasScale()
    if type(scale) ~= "number" or scale <= 0 then return 1 end
    return scale
end

local function getCircle(index)
    local circle = world.circles[index]
    if not circle then
        circle = world.overlay:CreateTexture(nil, "ARTWORK")
        circle:SetTexture(WHITE)
        pcall(circle.SetMask, circle, CIRCLE_MASK)
        circle:SetVertexColor(1, 0.82, 0, 0.2)
        world.circles[index] = circle
    end
    return circle
end

local function getLine(index)
    local line = world.lines[index]
    if not line then
        line = world.overlay:CreateLine(nil, "ARTWORK")
        line:SetColorTexture(1, 0.82, 0, 0.85)
        world.lines[index] = line
    end
    return line
end

-- Chronicle'ın seçili adımı ve adımdaki görevlerin kimlikleri (yoksa nil)
local function chronicleStepInfo()
    local chronicle = QS.Chronicle
    local c = cfg()
    if not (chronicle and chronicle.enabled and chronicle.GetCurrentStep) or (c and c.showChronicle == false) then return nil end
    local current = chronicle:GetCurrentStep()
    if not (current and current.x and current.y and current.map) then return nil end
    local quests = {}
    for _, goal in ipairs(current.goals or {}) do
        if goal.questID then quests[goal.questID] = true end
    end
    return current, quests
end

local GOAL_VERB = { accept = L["Al"], ["do"] = L["Yap"], turnin = L["Teslim et"] }

-- Chronicle adım işareti: kırmızı elmas + adım numarası + hafif kırmızı hale (görev simgelerinden belirgin biçimde farklı)
local function getChronicleMarker()
    local marker = world.chronicle
    if marker then return marker end
    marker = CreateFrame("Button", nil, world.overlay)
    marker:SetSize(34, 34)
    marker:SetFrameLevel(world.overlay:GetFrameLevel() + 20)

    local halo = marker:CreateTexture(nil, "BACKGROUND")
    halo:SetTexture(WHITE)
    pcall(halo.SetMask, halo, CIRCLE_MASK)
    halo:SetPoint("CENTER")
    halo:SetSize(48, 48)
    halo:SetVertexColor(0.9, 0.15, 0.1, 0.28)

    local function diamond(size, layer, r, g, b)
        local t = marker:CreateTexture(nil, "ARTWORK", nil, layer)
        t:SetTexture(WHITE)
        t:SetSize(size, size)
        t:SetPoint("CENTER")
        t:SetVertexColor(r, g, b, 1)
        if t.SetRotation then t:SetRotation(math.rad(45)) end
        return t
    end
    diamond(24, 0, 1, 0.85, 0.35)
    diamond(19, 1, 0.6, 0.08, 0.08)

    marker.Text = marker:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    marker.Text:SetPoint("CENTER", marker, "CENTER", 0, 0)
    marker.Text:SetTextColor(1, 0.95, 0.8)

    marker:SetScript("OnEnter", function(self)
        local chronicle = QS.Chronicle
        local current = chronicle and chronicle:GetCurrentStep()
        if not current then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(format(L["Chronicle adımı %d/%d"], chronicle:GetCursor(), chronicle:GetStepCount()), 1, 0.82, 0)
        if current.label then GameTooltip:AddLine(current.label, 1, 1, 1) end
        for _, goal in ipairs(current.goals or {}) do
            GameTooltip:AddLine((GOAL_VERB[goal.kind] or goal.kind) .. ": " .. (goal.title or "?"), 0.9, 0.9, 0.9)
        end
        GameTooltip:Show()
    end)
    marker:SetScript("OnLeave", function() GameTooltip:Hide() end)
    world.chronicle = marker
    return marker
end

local function layoutWorld()
    local overlay = world.overlay
    if not overlay then return end
    local width, height = overlay:GetWidth(), overlay:GetHeight()
    if width <= 0 or height <= 0 then return end
    local scale = canvasScale()
    world.lastWidth, world.lastHeight, world.lastScale = width, height, scale

    local pinScale = max(0.3, min(6, 1 / scale))
    local chronicleStep, chronicleQuests = chronicleStepInfo()
    for index, desc in ipairs(world.descs) do
        local pin = world.pins[index]
        if pin then
            pin:SetScale(pinScale)
            pin:ClearAllPoints()
            pin:SetPoint("CENTER", overlay, "TOPLEFT", desc.nx * width / pinScale, -desc.ny * height / pinScale)
            pin:Show()
            -- Chronicle adımındaki görevlerin pinleri kırmızı halkayla vurgulanır
            if chronicleQuests and chronicleQuests[desc.questID] then
                if not pin.Ring then
                    pin.Ring = pin:CreateTexture(nil, "BACKGROUND")
                    pin.Ring:SetTexture(WHITE)
                    pcall(pin.Ring.SetMask, pin.Ring, CIRCLE_MASK)
                    pin.Ring:SetPoint("CENTER")
                    pin.Ring:SetSize(32, 32)
                    pin.Ring:SetVertexColor(0.9, 0.15, 0.1, 0.5)
                end
                pin.Ring:Show()
            elseif pin.Ring then
                pin.Ring:Hide()
            end
        end
    end
    for index = #world.descs + 1, #world.pins do
        world.pins[index]:Hide()
    end

    local circleCount, lineCount = 0, 0
    for _, area in ipairs(world.areas) do
        if area.kind == "circle" then
            local radius = 0
            for _, point in ipairs(area.points) do
                local dx, dy = (point[1] - area.cx) * width, (point[2] - area.cy) * height
                radius = max(radius, sqrt(dx * dx + dy * dy))
            end
            radius = radius + 14 / scale
            circleCount = circleCount + 1
            local circle = getCircle(circleCount)
            circle:ClearAllPoints()
            circle:SetPoint("CENTER", overlay, "TOPLEFT", area.cx * width, -area.cy * height)
            circle:SetSize(radius * 2, radius * 2)
            circle:Show()
        else
            local hull = area.hull
            for index = 1, #hull do
                local a, b = hull[index], hull[index % #hull + 1]
                lineCount = lineCount + 1
                local line = getLine(lineCount)
                line:SetThickness(2 / scale)
                line:SetStartPoint("TOPLEFT", overlay, a[1] * width, -a[2] * height)
                line:SetEndPoint("TOPLEFT", overlay, b[1] * width, -b[2] * height)
                line:Show()
            end
        end
    end
    for index = circleCount + 1, #world.circles do world.circles[index]:Hide() end
    for index = lineCount + 1, #world.lines do world.lines[index]:Hide() end

    -- Chronicle adım işareti
    local nx, ny
    if chronicleStep and world.mapID then
        nx, ny = Geo.Project(chronicleStep.map, chronicleStep.x, chronicleStep.y, world.mapID, false)
    end
    if nx then
        local marker = getChronicleMarker()
        marker:SetScale(pinScale)
        marker:ClearAllPoints()
        marker:SetPoint("CENTER", overlay, "TOPLEFT", nx * width / pinScale, -ny * height / pinScale)
        marker.Text:SetText(tostring(QS.Chronicle:GetCursor()))
        marker:Show()
    elseif world.chronicle then
        world.chronicle:Hide()
    end
end

local function worldTick(self, elapsed)
    world.timer = world.timer + elapsed
    if world.timer < 0.2 then return end
    world.timer = 0
    if not MapCanvas.enabled then return end
    local width, height, scale = self:GetWidth(), self:GetHeight(), canvasScale()
    if width ~= world.lastWidth or height ~= world.lastHeight or abs(scale - (world.lastScale or 0)) > 0.01 then
        layoutWorld()
    end
end

local function clearWorld()
    world.descs, world.areas = {}, {}
    if world.overlay then layoutWorld() end
end

local function applyWorld(mapID, pins, areas)
    world.mapID = mapID
    for index, desc in ipairs(pins) do
        local pin = world.pins[index]
        if not pin then
            pin = createPin(world.overlay, true)
            pin:SetScript("OnEnter", pinOnEnter)
            pin:SetScript("OnLeave", function() GameTooltip:Hide() end)
            pin:SetScript("OnClick", pinOnClick)
            world.pins[index] = pin
        end
        configurePin(pin, desc)
        step()
    end
    world.descs, world.areas = pins, areas
    layoutWorld()
end

local function ensureWorldMap()
    if world.overlay then return true end
    local map = _G.WorldMapFrame
    if not map then return false end
    local canvas = map.GetCanvas and map:GetCanvas() or (map.ScrollContainer and map.ScrollContainer.Child)
    if not canvas then return false end

    local overlay = CreateFrame("Frame", "QuestScopeMapOverlay", canvas)
    overlay:SetAllPoints(canvas)
    overlay:SetFrameLevel(canvas:GetFrameLevel() + 500)
    overlay:EnableMouse(false)
    overlay:SetScript("OnUpdate", worldTick)
    world.overlay = overlay

    if map.OnMapChanged then
        hooksecurefunc(map, "OnMapChanged", function() MapCanvas:ScheduleWorld() end)
    end
    map:HookScript("OnShow", function() MapCanvas:ScheduleWorld() end)
    return true
end

function MapCanvas:RebuildWorld()
    if not self.enabled or not ensureWorldMap() then return end
    local c = cfg()
    if worldTask then
        Runner:Cancel(worldTask)
        worldTask = nil
    end
    local map = _G.WorldMapFrame
    if not c.showWorld then
        world.overlay:Hide()
        return
    end
    world.overlay:Show()
    if not map:IsShown() then return end
    local mapID = map.GetMapID and map:GetMapID()
    if not mapID then return end

    worldTask = Runner:Enqueue(function()
        local pins, areas = computePins(mapID, 250, false)
        applyWorld(mapID, pins, areas)
    end, {
        name = "MapCanvas:World",
        onDone = function() worldTask = nil end,
        onError = function(err)
            worldTask = nil
            geterrorhandler()("QuestScope MapCanvas dünya katmanı: " .. tostring(err))
        end,
    })
end

---------------------------------------------------------------------------
-- Mini harita katmanı
---------------------------------------------------------------------------
local mini = { container = nil, pins = {}, circles = {}, descs = {}, areas = {}, mapID = nil, timer = 0 }
local miniTask

local function getMiniPin(index)
    local pin = mini.pins[index]
    if not pin then
        pin = createPin(mini.container, false)
        mini.pins[index] = pin
    end
    return pin
end

local function getMiniCircle(index)
    local circle = mini.circles[index]
    if not circle then
        circle = mini.container:CreateTexture(nil, "ARTWORK")
        circle:SetTexture(WHITE)
        pcall(circle.SetMask, circle, CIRCLE_MASK)
        circle:SetVertexColor(1, 0.82, 0, 0.18)
        mini.circles[index] = circle
    end
    return circle
end

local function hideMini()
    for _, pin in ipairs(mini.pins) do pin:Hide() end
    for _, circle in ipairs(mini.circles) do circle:Hide() end
end

local miniRebuildPending = false

local function miniTick(self, elapsed)
    mini.timer = mini.timer + elapsed
    if mini.timer < 0.1 then return end
    mini.timer = 0
    if not MapCanvas.enabled then return end

    if not cfg().showMinimap then
        hideMini()
        return
    end

    local playerMap, px, py = Geo.PlayerPosition()
    if not playerMap then
        hideMini()
        return
    end
    if playerMap ~= mini.mapID then
        hideMini()
        if not miniRebuildPending then
            miniRebuildPending = true
            MapCanvas:ScheduleMini()
        end
        return
    end

    local width, height = Geo.MapSize(playerMap)
    if not width then
        hideMini()
        return
    end
    local radius = C_Minimap and C_Minimap.GetViewRadius and C_Minimap.GetViewRadius() or 150
    if type(radius) ~= "number" or radius <= 0 then radius = 150 end

    local facing = 0
    if GetCVar("rotateMinimap") == "1" and GetPlayerFacing then
        local value = GetPlayerFacing()
        if type(value) == "number" and not issecret(value) then facing = value end
    end
    local half = Minimap:GetWidth() / 2
    local scale = half / radius

    local pinCount = 0
    for _, desc in ipairs(mini.descs) do
        if pinCount >= 60 then break end
        local east, south = (desc.nx - px) * width, (desc.ny - py) * height
        local dist = sqrt(east * east + south * south)
        if dist <= radius * 0.95 then
            local relative = atan2(east, -south) + facing
            pinCount = pinCount + 1
            local pin = getMiniPin(pinCount)
            if pin.qsDesc ~= desc then configurePin(pin, desc) end
            pin:ClearAllPoints()
            pin:SetPoint("CENTER", Minimap, "CENTER", dist * sin(relative) * scale, dist * cos(relative) * scale)
            pin:Show()
        end
    end
    for index = pinCount + 1, #mini.pins do mini.pins[index]:Hide() end

    local circleCount = 0
    if cfg().showAreas then
        for _, area in ipairs(mini.areas) do
            local east, south = (area.cx - px) * width, (area.cy - py) * height
            local dist = sqrt(east * east + south * south)
            if dist <= radius then
                local areaRadius = 0
                for _, point in ipairs(area.points) do
                    local dx, dy = (point[1] - area.cx) * width, (point[2] - area.cy) * height
                    areaRadius = max(areaRadius, sqrt(dx * dx + dy * dy))
                end
                areaRadius = min(areaRadius + 12, radius * 0.6)
                local relative = atan2(east, -south) + facing
                circleCount = circleCount + 1
                local circle = getMiniCircle(circleCount)
                circle:ClearAllPoints()
                circle:SetPoint("CENTER", Minimap, "CENTER", dist * sin(relative) * scale, dist * cos(relative) * scale)
                circle:SetSize(areaRadius * 2 * scale, areaRadius * 2 * scale)
                circle:Show()
            end
        end
    end
    for index = circleCount + 1, #mini.circles do mini.circles[index]:Hide() end
end

local function ensureMinimap()
    if mini.container or not _G.Minimap then return mini.container ~= nil end
    local container = CreateFrame("Frame", "QuestScopeMinimapLayer", Minimap)
    container:SetAllPoints(Minimap)
    container:SetFrameLevel(Minimap:GetFrameLevel() + 5)
    container:SetClipsChildren(true)
    container:EnableMouse(false)
    container:SetScript("OnUpdate", miniTick)
    mini.container = container
    return true
end

function MapCanvas:RebuildMini()
    miniRebuildPending = false
    if not self.enabled or not ensureMinimap() then return end
    if miniTask then
        Runner:Cancel(miniTask)
        miniTask = nil
    end
    local mapID = Geo.PlayerMap()
    if not mapID or not cfg().showMinimap then
        mini.descs, mini.areas, mini.mapID = {}, {}, mapID
        hideMini()
        return
    end
    miniTask = Runner:Enqueue(function()
        local pins, areas = computePins(mapID, 120, true)
        mini.descs, mini.areas, mini.mapID = pins, areas, mapID
    end, {
        name = "MapCanvas:Minimap",
        onDone = function() miniTask = nil end,
        onError = function(err)
            miniTask = nil
            geterrorhandler()("QuestScope MapCanvas mini harita: " .. tostring(err))
        end,
    })
end

---------------------------------------------------------------------------
-- Yüzer görev bilgi kartı
---------------------------------------------------------------------------
local CARD_WIDTH = 350
local card
local cardRefreshPending = false

local function saveCardPosition(self)
    local c = cfg()
    local point, _, relPoint, x, y = self:GetPoint()
    if c and point then c.cardPos = { point = point, relPoint = relPoint, x = x, y = y } end
end

local function getRewards(questID)
    local rewards = { xp = 0, money = 0, items = {}, choices = {} }
    pcall(function()
        rewards.xp = GetQuestLogRewardXP and GetQuestLogRewardXP(questID) or 0
        rewards.money = GetQuestLogRewardMoney and GetQuestLogRewardMoney(questID) or 0
        if GetNumQuestLogRewards then
            for index = 1, GetNumQuestLogRewards(questID) do
                local name, texture, count, quality, _, itemID = GetQuestLogRewardInfo(index, questID)
                rewards.items[#rewards.items + 1] = { name = name, texture = texture, count = count, itemID = itemID, index = index, kind = "reward" }
            end
        end
        if GetNumQuestLogChoices then
            for index = 1, GetNumQuestLogChoices(questID) do
                local name, texture, count, quality, _, itemID = GetQuestLogChoiceInfo(index, questID)
                rewards.choices[#rewards.choices + 1] = { name = name, texture = texture, count = count, itemID = itemID, index = index, kind = "choice" }
            end
        end
    end)
    return rewards
end

local function moneyText(copper)
    if GetCoinTextureString then return GetCoinTextureString(copper) end
    return format("%dg %ds %dc", floor(copper / 10000), floor(copper / 100) % 100, copper % 100)
end

liveObjectives = function(questID)
    local result, sum, count = {}, 0, 0
    local raw = C_QuestLog.GetQuestObjectives and C_QuestLog.GetQuestObjectives(questID)
    if type(raw) ~= "table" then return result, 0 end
    for _, objective in ipairs(raw) do
        local text = objective.text
        if issecret(text) or type(text) ~= "string" then text = "" end
        result[#result + 1] = { text = text, finished = objective.finished and true or false }
        count = count + 1
        if objective.finished then
            sum = sum + 1
        elseif type(objective.numRequired) == "number" and objective.numRequired > 0 and type(objective.numFulfilled) == "number" then
            sum = sum + min(1, objective.numFulfilled / objective.numRequired)
        end
    end
    return result, count > 0 and sum / count or 0
end

local STATE_TEXT = {
    completed = L["Zincirde tamamlandı"],
    active = L["Zincirde aktif"],
    available = L["Alınabilir"],
    levelLocked = L["Seviye yetersiz"],
    locked = L["Önkoşul eksik"],
    unavailable = L["Karakterinize uygun değil"],
}

-- Ödül eşyası ayrıntısı: GameTooltip:SetItemByID (kimlik yoksa görev günlüğü eşyası)
local function itemOnEnter(button)
    GameTooltip:SetOwner(button, "ANCHOR_RIGHT")
    if button.qsItemID then
        GameTooltip:SetItemByID(button.qsItemID)
    else
        local ok = pcall(GameTooltip.SetQuestLogItem, GameTooltip, button.qsKind, button.qsIndex, card.qsQuestID)
        if not ok then GameTooltip:SetText(button.qsName or "?") end
    end
    GameTooltip:Show()
end

-- Çubuk rengi: kırmızı (0) -> sarı -> yeşil (1)
local function progressColor(fraction)
    if fraction < 0.5 then return 1, fraction * 2, 0 end
    return (1 - fraction) * 2, 1, 0
end

local function buildCard()
    card = UI.CreateThemedWindow("QuestScopeQuestCard", L["Görev Bilgisi"], CARD_WIDTH, 320, { resizable = false })
    card:SetFrameStrata("HIGH")
    card.OnMoved = saveCardPosition
    -- Başlık çubuğunda seviye + renkli görev adı; uzun adlar kesilir
    card.TitleBar.Title:SetWidth(CARD_WIDTH - 70)
    card.TitleBar.Title:SetWordWrap(false)

    local pos = cfg().cardPos
    if type(pos) == "table" and pos.point then
        card:SetPoint(pos.point, UIParent, pos.relPoint or pos.point, pos.x or 0, pos.y or 0)
    else
        card:SetPoint("CENTER", UIParent, "CENTER", 260, 40)
    end

    local body = card:GetBody()
    card.heads, card.lines, card.items = {}, {}, {}
    card.Bar = UI.CreateAnimatedProgressBar(body, 100, 14, "CENTER")

    -- "Teslime Hazır" rozeti: yeşil zemin + metin
    card.Badge = CreateFrame("Frame", nil, body)
    card.Badge:SetHeight(22)
    card.Badge.Bg = card.Badge:CreateTexture(nil, "BACKGROUND")
    card.Badge.Bg:SetAllPoints()
    card.Badge.Bg:SetColorTexture(0.08, 0.5, 0.14, 0.95)
    card.Badge.Text = card.Badge:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    card.Badge.Text:SetPoint("LEFT", card.Badge, "LEFT", 8, 0)
    card.Badge.Text:SetPoint("RIGHT", card.Badge, "RIGHT", -8, 0)
    card.Badge.Text:SetJustifyH("LEFT")
    UI:StyleText(card.Badge.Text, "body")
    card.Badge:Hide()

    card.Track = CreateFrame("Button", nil, body, "QuestScopeChoiceTemplate")
    card.Track:SetLabel(L["Okla Yönlendir"])
    card.Track:SetSize(140, 22)
    card.Track.OnSelect = function()
        local arrow = QS:GetModule("WaypointArrow")
        if arrow and arrow.enabled and arrow:TrackQuest(card.qsQuestID) then
            QS:Print(L["Yönlendirme oku bu göreve ayarlandı."])
        else
            QS:Print(L["Ok açık değil veya bu görev için hedef bulunamadı."])
        end
    end
    card:Hide()
end

local function renderCard()
    if not (card and card:IsShown() and card.qsQuestID) then return end
    local questID = card.qsQuestID
    local adapter = QS.QuestieAdapter
    local details = adapter:GetQuestDetails(questID)
    local rpg = QS.db.settings.rpgMode == true
    local body = card:GetBody()
    local width = (body:GetWidth() > 50 and body:GetWidth() or CARD_WIDTH - 30) - 6

    local y = 0
    local used = { head = 0, line = 0, item = 0 }

    local function text(kind, content, r, g, b, indent)
        used[kind] = used[kind] + 1
        local pool = kind == "head" and card.heads or card.lines
        local fontString = pool[used[kind]]
        if not fontString then
            fontString = body:CreateFontString(nil, "ARTWORK", kind == "head" and "GameFontNormal" or "GameFontHighlightSmall")
            fontString:SetJustifyH("LEFT")
            fontString:SetJustifyV("TOP")
            fontString:SetWordWrap(true)
            UI:StyleText(fontString, kind == "head" and "title" or "body")
            pool[used[kind]] = fontString
        end
        indent = indent or 0
        fontString:ClearAllPoints()
        fontString:SetPoint("TOPLEFT", body, "TOPLEFT", indent, -y)
        fontString:SetWidth(width - indent)
        fontString:SetText(content)
        fontString:SetTextColor(r or 0.92, g or 0.92, b or 0.92)
        fontString:Show()
        y = y + fontString:GetStringHeight() + 3
        return fontString
    end
    local function heading(content)
        y = y + 5
        text("head", content, 1, 0.82, 0)
    end

    -- Üst: pencere başlığında seviye + renkli görev adı (ve kapatma X); gövdede "Okla Yönlendir" ve bölge
    local name = details and details.name or titleFor(questID)
    local r, g, b = difficultyColor(details and details.level)
    local levelText = ""
    if details and not rpg and type(details.level) == "number" and details.level > 0 then
        levelText = format("[%d] ", details.level)
    end
    card:SetTitle(format("|cff%02x%02x%02x%s%s|r", floor(r * 255), floor(g * 255), floor(b * 255), levelText, name))

    card.Track:ClearAllPoints()
    card.Track:SetPoint("TOPLEFT", body, "TOPLEFT", 0, 0)
    card.Track:Show()
    local subtitle
    if details and type(details.zoneOrSort) == "number" and details.zoneOrSort > 0 and C_Map and C_Map.GetAreaInfo then
        local area = C_Map.GetAreaInfo(details.zoneOrSort)
        if type(area) == "string" and not issecret(area) then subtitle = area end
    end
    if details and not rpg and type(details.requiredLevel) == "number" and details.requiredLevel > 0 then
        local requirement = format(L["Gereken seviye %d"], details.requiredLevel)
        subtitle = subtitle and (subtitle .. "  -  " .. requirement) or requirement
    end
    if subtitle then
        local line = text("line", subtitle, 0.7, 0.7, 0.7, 150)
        line:ClearAllPoints()
        line:SetPoint("LEFT", card.Track, "RIGHT", 8, 0)
        line:SetWidth(width - 152)
        line:SetJustifyH("LEFT")
    end
    y = 28

    -- Orta: canlı ilerleme çubuğu (kırmızıdan yeşile; tamamlanınca yeşil) ve "Teslime Hazır" rozeti
    local inLog = C_QuestLog.GetLogIndexForQuestID and C_QuestLog.GetLogIndexForQuestID(questID)
    local objectives, fraction = {}, 0
    local ready = false
    card.Bar:ClearAllPoints()
    card.Bar:SetPoint("TOPLEFT", body, "TOPLEFT", 0, -y)
    card.Bar:SetPoint("TOPRIGHT", body, "TOPRIGHT", -6, -y)
    card.Bar:SetHeight(14)
    if inLog then
        objectives, fraction = liveObjectives(questID)
        ready = C_QuestLog.ReadyForTurnIn and C_QuestLog.ReadyForTurnIn(questID) and true or false
        card.Bar:SetProgress(ready and 1 or fraction)
        card.Bar:SetStatusBarColor(progressColor(ready and 1 or fraction))
        card.Bar:SetLabel(ready and L["Teslime hazır"] or (rpg and L["Devam ediyor"] or nil))
        card.Bar:SetShowPercent(not (ready or rpg))
    else
        local completed = C_QuestLog.IsQuestFlaggedCompleted and C_QuestLog.IsQuestFlaggedCompleted(questID)
        card.Bar:SetProgress(completed and 1 or 0)
        card.Bar:SetStatusBarColor(progressColor(completed and 1 or 0))
        card.Bar:SetShowPercent(false)
        local chainState = QS.ChainDB and QS.ChainDB:GetQuestState(questID)
        card.Bar:SetLabel(completed and L["Tamamlandı"] or (chainState and STATE_TEXT[chainState]) or L["Görevde değil"])
    end
    y = y + 20

    if ready then
        local record = QS.QuestPoints:Get(questID)
        local finisher = record and record.finishers[1]
        card.Badge:ClearAllPoints()
        card.Badge:SetPoint("TOPLEFT", body, "TOPLEFT", 0, -y)
        card.Badge:SetPoint("TOPRIGHT", body, "TOPRIGHT", -6, -y)
        card.Badge.Text:SetText(L["Teslime Hazır"] .. (finisher and finisher.name and ("  -  " .. finisher.name) or ""))
        card.Badge:Show()
        y = y + 26
    else
        card.Badge:Hide()
    end

    -- Gereksinimler
    heading(L["Gereksinimler"])
    local any = false
    if details then
        if (details.requiredRaces or 0) > 0 or (details.requiredClasses or 0) > 0 then
            any = true
            if adapter:MatchesPlayer(details.requiredRaces, details.requiredClasses) then
                text("line", L["Irk/sınıf: karakterinize uygun"], 0.4, 1, 0.4, 6)
            else
                text("line", L["Irk/sınıf: karakterinize uygun değil"], 1, 0.4, 0.4, 6)
            end
        end
        local reputation = details.requirements.minReputation
        if reputation and GetFactionInfoByID then
            local factionName = GetFactionInfoByID(reputation[1])
            if type(factionName) == "string" then
                any = true
                text("line", format(L["İtibar: %s (%s)"], factionName, rpg and "-" or tostring(reputation[2])), 0.92, 0.92, 0.92, 6)
            end
        end
        if details.requirements.skill then
            any = true
            text("line", format(L["Meslek becerisi: %s"], rpg and "-" or tostring(details.requirements.skill[2])), 0.92, 0.92, 0.92, 6)
        end
    end
    local prerequisites = adapter:GetChainPrerequisites(questID)
    if prerequisites then
        local function listQuests(label, list)
            if #list == 0 then return end
            any = true
            text("line", label, 0.8, 0.8, 0.8, 6)
            for index = 1, min(#list, 5) do
                local done = C_QuestLog.IsQuestFlaggedCompleted and C_QuestLog.IsQuestFlaggedCompleted(list[index])
                local label2 = adapter:GetQuestName(list[index]) or tostring(list[index])
                if done then
                    text("line", "[x] " .. label2, 0.4, 1, 0.4, 14)
                else
                    text("line", "[ ] " .. label2, 1, 0.5, 0.5, 14)
                end
            end
            if #list > 5 then text("line", format(L["+%d daha"], #list - 5), 0.6, 0.6, 0.6, 14) end
        end
        listQuests(L["Önkoşul (hepsi):"], prerequisites.preQuestGroup)
        listQuests(L["Önkoşul (biri yeterli):"], prerequisites.preQuestSingle)
    end
    if not any then text("line", L["Özel gereksinim yok."], 0.7, 0.7, 0.7, 6) end

    -- Hedefler
    heading(L["Hedefler"])
    if inLog and #objectives > 0 then
        for _, objective in ipairs(objectives) do
            if objective.finished then
                text("line", objective.text, 0.55, 0.8, 0.55, 6)
            else
                text("line", objective.text, 0.92, 0.92, 0.92, 6)
            end
        end
    elseif details and #details.objectivesText > 0 then
        for _, line in ipairs(details.objectivesText) do text("line", line, 0.92, 0.92, 0.92, 6) end
    else
        text("line", L["Hedef bilgisi yok."], 0.7, 0.7, 0.7, 6)
    end

    -- Ödüller
    heading(L["Ödüller"])
    local rewards = getRewards(questID)
    local hasReward = false
    if rewards.xp > 0 then
        hasReward = true
        text("line", rpg and L["Deneyim"] or format(L["Deneyim: %d XP"], rewards.xp), 0.75, 0.6, 1, 6)
    end
    if rewards.money > 0 then
        hasReward = true
        text("line", L["Altın:"] .. " " .. moneyText(rewards.money), 1, 1, 1, 6)
    end
    if details then
        for _, pair in ipairs(details.rewards.reputation) do
            local factionName = GetFactionInfoByID and GetFactionInfoByID(pair[1])
            if type(factionName) == "string" then
                hasReward = true
                text("line", format(L["İtibar: %s"], factionName) .. (rpg and "" or format(" (%+d)", pair[2] or 0)), 0.6, 0.85, 1, 6)
            end
        end
    end
    local function itemRow(label, list)
        if #list == 0 then return end
        hasReward = true
        text("line", label, 0.8, 0.8, 0.8, 6)
        local x = 6
        for _, item in ipairs(list) do
            used.item = used.item + 1
            local button = card.items[used.item]
            if not button then
                button = CreateFrame("Button", nil, body)
                button:SetSize(32, 32)
                button.Icon = button:CreateTexture(nil, "ARTWORK")
                button.Icon:SetAllPoints()
                button.Count = button:CreateFontString(nil, "OVERLAY", "NumberFontNormal")
                button.Count:SetPoint("BOTTOMRIGHT", -2, 2)
                button:SetScript("OnEnter", itemOnEnter)
                button:SetScript("OnLeave", function() GameTooltip:Hide() end)
                card.items[used.item] = button
            end
            if x + 34 > width then
                x = 6
                y = y + 36
            end
            button.qsKind, button.qsIndex, button.qsItemID, button.qsName = item.kind, item.index, item.itemID, item.name
            button.Icon:SetTexture(item.texture)
            button.Count:SetText((item.count or 1) > 1 and item.count or "")
            button:ClearAllPoints()
            button:SetPoint("TOPLEFT", body, "TOPLEFT", x, -y)
            button:Show()
            x = x + 36
        end
        y = y + 36
    end
    itemRow(L["Kesin ödüller:"], rewards.items)
    itemRow(L["Seçilebilir ödüller:"], rewards.choices)
    if not hasReward then
        text("line", inLog and L["Ödül yok."] or L["Ödül bilgisi yalnızca görev günlüğündeyken görüntülenir."], 0.7, 0.7, 0.7, 6)
    end

    for index = used.head + 1, #card.heads do card.heads[index]:Hide() end
    for index = used.line + 1, #card.lines do card.lines[index]:Hide() end
    for index = used.item + 1, #card.items do card.items[index]:Hide() end

    y = y + 8
    card:SetHeight(max(170, card.TitleBar:GetHeight() + y + 36))
end

function MapCanvas:OpenCard(questID)
    if not self.enabled or type(questID) ~= "number" or questID <= 0 then return end
    if not card then buildCard() end
    card.qsQuestID = questID
    card:Show()
    card:Raise()
    renderCard()
end

function MapCanvas:ScheduleCardRefresh()
    if cardRefreshPending or not (card and card:IsShown()) then return end
    cardRefreshPending = true
    C_Timer.After(0.25, function()
        cardRefreshPending = false
        renderCard()
    end)
end

---------------------------------------------------------------------------
-- Blizzard harita simgelerine tıklama (kart açma)
---------------------------------------------------------------------------
local lastMouseUp = 0
local hooksInstalled = false

function MapCanvas:OnGlobalMouseUp()
    lastMouseUp = GetTime()
end

-- Blizzard bir görev simgesine tıklanınca C_QuestLog.SetSelectedQuest / SetSuperTrackedQuestID çağırır.
-- Yalnızca dünya haritası açık, imleç üstündeyse ve çağrı bir tıklamadan hemen sonra geldiyse kart açılır.
function MapCanvas:OnBlizzardQuestClick(questID)
    if not self.enabled or type(questID) ~= "number" or questID <= 0 then return end
    local map = _G.WorldMapFrame
    if not (map and map:IsShown() and map:IsMouseOver()) then return end
    if self.hasMouseEvent and GetTime() - lastMouseUp > 0.6 then return end
    self:OpenCard(questID)
end

local function installHooks()
    if hooksInstalled then return end
    hooksInstalled = true
    local function onClick(questID) MapCanvas:OnBlizzardQuestClick(questID) end
    if C_QuestLog and C_QuestLog.SetSelectedQuest then hooksecurefunc(C_QuestLog, "SetSelectedQuest", onClick) end
    if C_SuperTrack and C_SuperTrack.SetSuperTrackedQuestID then hooksecurefunc(C_SuperTrack, "SetSuperTrackedQuestID", onClick) end
end

---------------------------------------------------------------------------
-- Zamanlama ve olaylar
---------------------------------------------------------------------------
local worldPending, miniPending = false, false

function MapCanvas:ScheduleWorld()
    if worldPending then return end
    worldPending = true
    C_Timer.After(0.15, function()
        worldPending = false
        MapCanvas:RebuildWorld()
    end)
end

function MapCanvas:ScheduleMini()
    if miniPending then return end
    miniPending = true
    C_Timer.After(0.3, function()
        miniPending = false
        MapCanvas:RebuildMini()
    end)
end

function MapCanvas:OnMapEvent()
    self:ScheduleWorld()
    self:ScheduleMini()
end

function MapCanvas:OnQuestEvent()
    self:ScheduleWorld()
    self:ScheduleMini()
    self:ScheduleCardRefresh()
end

function MapCanvas:OnSettingChanged(_, group)
    if group == "mapCanvas" then
        self:ScheduleWorld()
        self:ScheduleMini()
    end
    self:ScheduleCardRefresh()
end

-- Chronicle'da seçili adım değişti: pinleri yeniden hesaplamadan işareti günceller
function MapCanvas:OnChronicle()
    if world.overlay and world.overlay:IsShown() then layoutWorld() end
end

function MapCanvas:OnAddonLoaded(_, loadedName)
    if loadedName == "Blizzard_WorldMap" then self:ScheduleWorld() end
end

---------------------------------------------------------------------------
-- Modül yaşam döngüsü
---------------------------------------------------------------------------
function MapCanvas:OnEnable()
    ensureWorldMap()
    ensureMinimap()
    installHooks()

    Events:Subscribe("ZONE_CHANGED_NEW_AREA", self, "OnMapEvent")
    Events:Subscribe("WORLD_MAP_UPDATE", self, "OnMapEvent") -- modern istemcide yoktur; varsa dinlenir
    Events:Subscribe("PLAYER_ENTERING_WORLD", self, "OnMapEvent")
    Events:Subscribe("QS_QUESTIE_READY", self, "OnMapEvent")
    Events:Subscribe("QS_CHAINDB_UPDATED", self, "OnMapEvent")
    for _, event in ipairs({ "QUEST_LOG_UPDATE", "QUEST_ACCEPTED", "QUEST_REMOVED", "QUEST_TURNED_IN", "SUPER_TRACKING_CHANGED" }) do
        Events:Subscribe(event, self, "OnQuestEvent")
    end
    Events:Subscribe("QS_SETTING_CHANGED", self, "OnSettingChanged")
    Events:Subscribe("QS_CHRONICLE_STEP", self, "OnChronicle")
    Events:Subscribe("QS_CHRONICLE_UPDATED", self, "OnChronicle")
    Events:Subscribe("QS_STYLE_CHANGED", self, "OnSettingChanged") -- çubuk renkleri tema değişince yeniden uygulanır
    Events:Subscribe("ADDON_LOADED", self, "OnAddonLoaded")
    self.hasMouseEvent = Events:Subscribe("GLOBAL_MOUSE_UP", self, "OnGlobalMouseUp")

    if world.overlay then world.overlay:Show() end
    if mini.container then mini.container:Show() end
    self:ScheduleWorld()
    self:ScheduleMini()
end

function MapCanvas:OnDisable()
    if worldTask then Runner:Cancel(worldTask) worldTask = nil end
    if miniTask then Runner:Cancel(miniTask) miniTask = nil end
    if world.overlay then world.overlay:Hide() end
    if mini.container then mini.container:Hide() end
    if card then card:Hide() end
end

---------------------------------------------------------------------------
-- /qs map
---------------------------------------------------------------------------
local TOGGLES = { world = "showWorld", minimap = "showMinimap", areas = "showAreas", starters = "showStarters" }

QS.SlashCommands.map = function(rest)
    local c = cfg()
    if not c then return end
    if not MapCanvas.enabled then
        QS:Print(L["MapCanvas modülü kapalı. Açmak için /qs enable mapcanvas"])
        return
    end
    local command, argument = (rest or ""):match("^(%S*)%s*(.-)$")
    command = lower(command or "")

    if command == "card" then
        local questID = tonumber(argument)
        if questID then MapCanvas:OpenCard(questID) end
    elseif TOGGLES[command] then
        local key = TOGGLES[command]
        c[key] = not c[key]
        QS:Print("%s: %s", command, c[key] and L["açık"] or L["kapalı"])
        MapCanvas:ScheduleWorld()
        MapCanvas:ScheduleMini()
    else
        QS:Print(L["Kullanım: /qs map world|minimap|areas|starters  veya  /qs map card <görevID>"])
    end
end
