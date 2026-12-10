local addonName, QS = ...

local type, pairs, ipairs, pcall, tostring, tonumber = type, pairs, ipairs, pcall, tostring, tonumber
local floor, min, max, abs, pi = math.floor, math.min, math.max, math.abs, math.pi
local format, lower = string.format, string.lower
local L, UI, Events, Geo = QS.L, QS.UI, QS.Events, QS.Geo

--[[
    Yönlendirme oku (modül "WaypointArrow").

    * Hareket ettirilebilir ok çerçevesi; sol tık sürükler, sağ tık hedefi temizler.
    * Her 0.1 sn'de Geo.Vector ile (C_Map.GetPlayerMapPosition + CreateVector2D dönüşümleri) hedefe olan kuzeyden
      saat yönündeki açı ve yarda mesafe hesaplanır; her karede oyuncunun yönüne (GetPlayerFacing) göre
      ok dokusu akıcı biçimde döndürülür.
    * Hedef kaynakları: elle/kart ("manual"), süper-izlenen görev ("quest"), harita işareti ("waypoint").
      Görev hedefi önce C_QuestLog.GetNextWaypoint'ten, yoksa QuestieDB noktalarından (en yakın) seçilir.

    API: Arrow:SetTarget{ mapID, x, y, label, questID }, Arrow:TrackQuest(questID), Arrow:ClearTarget()
]]

local Arrow = QS:RegisterModule("WaypointArrow", {})

local ARROW_TEXTURE = "Interface\\Minimap\\MinimapArrow"
local YARD_TO_METER = 0.9144
local DEFAULT_SPEED = 7 -- yarda/sn (yürüme/koşma); hız okunamazsa varsayım
local TWO_PI = 2 * pi
local ARRIVAL_YARDS = 10
local RETARGET_INTERVAL = 5

local issecret = issecretvalue or function() return false end

local function cfg()
    return QS.db and QS.db.settings and QS.db.settings.waypoint
end

local frame
local target = nil          -- { mapID, x, y, label, questID, source }
local bearing, distance     -- son hesap (rad, yarda)
local currentRotation = 0   -- yumuşatılmış göreli açı (saat yönü, rad)
local lastFacing = 0
local vectorTimer, retargetTimer = 0, 0
local arrived = false
local lastSuperQuest = nil     -- son görülen aktif (süper-izlenen) görev

---------------------------------------------------------------------------
-- Hedef seçimi
---------------------------------------------------------------------------
local function questTitle(questID)
    local title = C_QuestLog.GetTitleForQuestID and C_QuestLog.GetTitleForQuestID(questID)
    if type(title) == "string" and not issecret(title) then return title end
    return L["Görev"] .. " " .. questID
end

-- Görev için hedef noktayı seçer: Blizzard yol noktası, yoksa QuestieDB noktalarının en yakını.
local function pickQuestTarget(questID)
    if C_QuestLog.GetNextWaypoint then
        local ok, mapID, x, y = pcall(C_QuestLog.GetNextWaypoint, questID)
        if ok and type(mapID) == "number" and type(x) == "number" and type(y) == "number" then
            return { mapID = mapID, x = x, y = y, label = questTitle(questID), questID = questID }
        end
    end

    local record = QS.QuestPoints:Get(questID)
    if not record then return nil end

    local inLog = C_QuestLog.GetLogIndexForQuestID and C_QuestLog.GetLogIndexForQuestID(questID) ~= nil
    local ready = inLog and C_QuestLog.ReadyForTurnIn and C_QuestLog.ReadyForTurnIn(questID)
    local list
    if not inLog then
        list = record.starters
    elseif ready then
        list = record.finishers
    else
        list = #record.targets > 0 and record.targets or record.finishers
    end
    if #list == 0 then list = QS.QuestPoints:Collect(record, "targets", "finishers", "starters") end

    local best, bestDistance
    for _, point in ipairs(list) do
        local _, dist = Geo.Vector(point.uiMap, point.x, point.y)
        if dist and (not bestDistance or dist < bestDistance) then
            best, bestDistance = point, dist
        end
    end
    best = best or list[1]
    if not best then return nil end

    local label = questTitle(questID)
    if best.name then label = label .. " - " .. best.name end
    return { mapID = best.uiMap, x = best.x, y = best.y, label = label, questID = questID }
end

---------------------------------------------------------------------------
-- Ok çerçevesi
---------------------------------------------------------------------------
local function savePosition(self)
    local c = cfg()
    local point, _, relPoint, x, y = self:GetPoint()
    if c and point then c.pos = { point = point, relPoint = relPoint, x = x, y = y } end
end

local function applyPosition()
    local c = cfg()
    frame:ClearAllPoints()
    local pos = c.pos
    if type(pos) == "table" and pos.point then
        frame:SetPoint(pos.point, UIParent, pos.relPoint or pos.point, pos.x or 0, pos.y or 0)
    else
        frame:SetPoint("TOP", UIParent, "TOP", 0, -160)
    end
    frame:SetScale(c.scale or 1)
end

-- Mesafe: yarda (varsayılan) veya metre (waypoint.units = "m")
local function formatDistance(yards, rpg)
    if rpg then
        if yards < 15 then return L["Çok yakın"] end
        if yards < 60 then return L["Yakın"] end
        if yards < 250 then return L["Uzak"] end
        return L["Çok uzak"]
    end
    if cfg().units == "m" then
        local meters = yards * YARD_TO_METER
        if meters >= 2000 then return format("%.1f km", meters / 1000) end
        return format("%d m", meters + 0.5)
    end
    if yards >= 2000 then return format("%.1f km", yards * YARD_TO_METER / 1000) end
    return format("%d yd", yards + 0.5)
end

-- Tahmini varış süresi: mesafe / yumuşatılmış oyuncu hızı
local speedEstimate = DEFAULT_SPEED

local function updateSpeed()
    if not GetUnitSpeed then return end
    local current, run = GetUnitSpeed("player")
    if issecret(current) or type(current) ~= "number" then return end
    local sample = current > 0 and current or ((type(run) == "number" and not issecret(run) and run > 0) and run or DEFAULT_SPEED)
    speedEstimate = speedEstimate * 0.8 + sample * 0.2
end

local function formatEta(yards)
    local seconds = yards / max(speedEstimate, 1)
    if seconds < 90 then return format(L["~%d sn"], max(1, floor(seconds + 0.5))) end
    return format(L["~%d dk"], floor(seconds / 60 + 0.5))
end

local ARRIVAL_COLOR = { 0.3, 1, 0.35 }

local function updateVector()
    if not target then return end
    local newBearing, newDistance = Geo.Vector(target.mapID, target.x, target.y)
    bearing, distance = newBearing, newDistance
    updateSpeed()

    local rpg = QS.db and QS.db.settings.rpgMode == true
    if not distance then
        frame.Distance:SetText("-")
        frame.Hint:SetText("")
        frame.Arrow:SetAlpha(0.35)
        return
    end
    frame.Arrow:SetAlpha(1)

    if distance <= ARRIVAL_YARDS then
        -- Hedefe ulaşıldı: yeşil ok, bildirim ve sağ tıkla kapatma ipucu
        frame.Distance:SetText(L["Hedefe Ulaşıldı"])
        frame.Distance:SetTextColor(ARRIVAL_COLOR[1], ARRIVAL_COLOR[2], ARRIVAL_COLOR[3])
        frame.Hint:SetText(L["Sağ tık: oku kapat"])
        if not arrived then
            arrived = true
            if UIErrorsFrame and UIErrorsFrame.AddMessage then
                UIErrorsFrame:AddMessage(L["Hedefe Ulaşıldı"], ARRIVAL_COLOR[1], ARRIVAL_COLOR[2], ARRIVAL_COLOR[3])
            end
            QS:Print("%s: %s", L["Hedefe Ulaşıldı"], target.label ~= "" and target.label or "")
            local c = cfg()
            if c.autoClear and target.source ~= "quest" and not target.questID then
                Arrow:ClearTarget()
            end
        end
    else
        arrived = false
        frame.Distance:SetTextColor(1, 0.82, 0)
        local text = formatDistance(distance, rpg)
        if not rpg then text = text .. "  -  " .. formatEta(distance) end
        frame.Distance:SetText(text)
        frame.Hint:SetText("")
    end
end

local function onUpdate(self, elapsed)
    if not target then return end

    vectorTimer = vectorTimer + elapsed
    if vectorTimer >= 0.1 then
        vectorTimer = 0
        updateVector()
        if not target then return end
    end

    retargetTimer = retargetTimer + elapsed
    if retargetTimer >= RETARGET_INTERVAL then
        retargetTimer = 0
        if target.questID then Arrow:RefreshQuestTarget() end
    end

    if not bearing then return end

    local facing = GetPlayerFacing and GetPlayerFacing() or nil
    if type(facing) == "number" and not issecret(facing) then lastFacing = facing end

    -- Göreli saat yönü açısı: hedef yönü + oyuncu yönü (GetPlayerFacing saat yönünün tersine artar).
    local relative = bearing + lastFacing
    local diff = ((relative - currentRotation + pi) % TWO_PI) - pi
    currentRotation = currentRotation + diff * min(1, elapsed * 14)
    self.Arrow:SetRotation(-currentRotation) -- SetRotation saat yönünün tersine döner

    if arrived or abs(diff) < 0.25 then
        self.Arrow:SetVertexColor(0.45, 1, 0.45)
    else
        self.Arrow:SetVertexColor(1, 1, 1)
    end
end

local function build()
    local c = cfg()
    frame = CreateFrame("Button", "QuestScopeArrowFrame", UIParent)
    frame:SetSize(210, 128)
    frame:SetFrameStrata("DIALOG") -- Hub penceresi (HIGH) açıkken de ok üstte görünsün
    frame:SetClampedToScreen(true)
    frame:SetMovable(true)
    frame:RegisterForDrag("LeftButton")
    frame:RegisterForClicks("RightButtonUp")

    -- Merkezde dönen belirgin ok (MinimapArrow)
    frame.Arrow = frame:CreateTexture(nil, "ARTWORK")
    frame.Arrow:SetSize(64, 64)
    frame.Arrow:SetPoint("TOP", frame, "TOP", 0, 0)
    frame.Arrow:SetTexture(ARROW_TEXTURE)

    -- Metinler tema bağımsız olarak her zaman konturlu ve gölgelidir (her zeminde okunur)
    local function shadowedText(template, size, r, g, b)
        local fontString = frame:CreateFontString(nil, "OVERLAY", template)
        fontString:SetFont(STANDARD_TEXT_FONT, size, "OUTLINE")
        fontString:SetShadowOffset(1, -1)
        fontString:SetShadowColor(0, 0, 0, 1)
        fontString:SetTextColor(r, g, b)
        fontString:SetJustifyH("CENTER")
        fontString:SetWidth(206)
        return fontString
    end

    -- Hedefin adı, altında mesafe + tahmini varış süresi, ulaşılınca ipucu
    frame.Label = shadowedText("GameFontNormal", 13, 1, 1, 1)
    frame.Label:SetPoint("TOP", frame.Arrow, "BOTTOM", 0, -2)
    frame.Label:SetMaxLines(2)

    frame.Distance = shadowedText("GameFontNormal", 12, 1, 0.82, 0)
    frame.Distance:SetPoint("TOP", frame.Label, "BOTTOM", 0, -2)

    frame.Hint = shadowedText("GameFontNormalSmall", 10, 0.75, 0.75, 0.75)
    frame.Hint:SetPoint("TOP", frame.Distance, "BOTTOM", 0, -1)

    frame:SetScript("OnDragStart", function(self)
        if not cfg().locked then self:StartMoving() end
    end)
    frame:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        savePosition(self)
    end)
    frame:SetScript("OnClick", function() Arrow:ClearTarget() end)
    frame:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
        GameTooltip:SetText(target and target.label or "QuestScope", 1, 0.82, 0)
        GameTooltip:AddLine(L["Sürükle: taşı"], 1, 1, 1)
        GameTooltip:AddLine(L["Sağ tık: hedefi temizle"], 1, 1, 1)
        GameTooltip:Show()
    end)
    frame:SetScript("OnLeave", function() GameTooltip:Hide() end)
    frame:SetScript("OnUpdate", onUpdate)

    applyPosition()
    frame:Hide()
end

local function refreshVisibility()
    if not frame then return end
    local c = cfg()
    frame:SetShown(target ~= nil and c.shown ~= false)
end

---------------------------------------------------------------------------
-- Genel API
---------------------------------------------------------------------------
-- t = { mapID, x, y, label, questID }. source: "manual" (varsayılan), "quest", "waypoint".
function Arrow:SetTarget(t, source)
    if type(t) ~= "table" or type(t.mapID) ~= "number" or type(t.x) ~= "number" or type(t.y) ~= "number" then
        return false
    end
    target = {
        mapID = t.mapID, x = t.x, y = t.y, label = t.label or "",
        questID = t.questID, source = source or "manual",
    }
    arrived = false
    bearing, distance = nil, nil
    vectorTimer, retargetTimer = 1, 0
    if frame then
        frame.Label:SetText(target.label)
        refreshVisibility()
        updateVector()
    end
    Events:Send("QS_WAYPOINT_CHANGED", target)
    return true
end

function Arrow:TrackQuest(questID, source)
    if type(questID) ~= "number" then return false end
    local picked = pickQuestTarget(questID)
    if not picked then return false end
    return self:SetTarget(picked, source or "manual")
end

function Arrow:ClearTarget()
    target, bearing, distance = nil, nil, nil
    refreshVisibility()
    Events:Send("QS_WAYPOINT_CHANGED", nil)
end

function Arrow:GetTarget()
    return target
end

-- Görev hedefinin en yakın noktasını yeniden seçer (oyuncu hareket ettikçe değişir).
function Arrow:RefreshQuestTarget()
    if not (target and target.questID) then return end
    local picked = pickQuestTarget(target.questID)
    if picked then
        target.mapID, target.x, target.y, target.label = picked.mapID, picked.x, picked.y, picked.label
        frame.Label:SetText(target.label)
    end
end

-- Süper-izlenen göreve veya harita işaretine otomatik geçiş.
function Arrow:Retarget()
    local c = cfg()

    local questID = c.follow and C_SuperTrack and C_SuperTrack.GetSuperTrackedQuestID and C_SuperTrack.GetSuperTrackedQuestID()
    -- Aktif görev değiştiyse (ör. takipçide tıklandı) elle kurulmuş hedef bile aktif göreve devredilir.
    local superChanged = type(questID) == "number" and questID > 0 and questID ~= lastSuperQuest
    lastSuperQuest = (type(questID) == "number" and questID > 0) and questID or nil
    if target and target.source == "manual" and not superChanged then return end

    if type(questID) == "number" and questID > 0 then
        if not (target and target.source == "quest" and target.questID == questID) then
            local picked = pickQuestTarget(questID)
            if picked then
                self:SetTarget(picked, "quest")
                return
            end
        else
            return
        end
    end

    if C_Map and C_Map.GetUserWaypoint then
        local waypoint = C_Map.GetUserWaypoint()
        if waypoint and waypoint.uiMapID and waypoint.position then
            local pos = waypoint.position
            local x, y
            if type(pos.GetXY) == "function" then
                x, y = pos:GetXY()
            else
                x, y = pos.x, pos.y
            end
            if not (x and y) then return end
            if not (target and target.source == "waypoint" and target.mapID == waypoint.uiMapID
                and target.x == x and target.y == y) then
                self:SetTarget({ mapID = waypoint.uiMapID, x = x, y = y, label = L["Harita işareti"] }, "waypoint")
            end
            return
        end
    end

    if target and (target.source == "quest" or target.source == "waypoint") then
        self:ClearTarget()
    end
end

---------------------------------------------------------------------------
-- Olaylar ve yaşam döngüsü
---------------------------------------------------------------------------
local retargetPending = false

function Arrow:OnTargetEvent()
    if retargetPending then return end
    retargetPending = true
    C_Timer.After(0.2, function()
        retargetPending = false
        if Arrow.enabled then Arrow:Retarget() end
    end)
end

function Arrow:OnQuestieReady()
    QS.QuestPoints:Invalidate()
    self:OnTargetEvent()
end

function Arrow:OnSettingChanged(_, group)
    if not frame then return end
    if group == "waypoint" then
        refreshVisibility()
        if cfg().follow then self:Retarget() end
    end
    updateVector()
end

function Arrow:OnEnable()
    if not frame then build() end
    UI:RegisterCombatFrame(frame)
    Events:Subscribe("SUPER_TRACKING_CHANGED", self, "OnTargetEvent")
    Events:Subscribe("QUEST_LOG_UPDATE", self, "OnTargetEvent")
    Events:Subscribe("QUEST_REMOVED", self, "OnTargetEvent")
    Events:Subscribe("USER_WAYPOINT_UPDATED", self, "OnTargetEvent")
    Events:Subscribe("PLAYER_ENTERING_WORLD", self, "OnTargetEvent")
    Events:Subscribe("QS_QUESTIE_READY", self, "OnQuestieReady")
    Events:Subscribe("QS_SETTING_CHANGED", self, "OnSettingChanged")
    refreshVisibility()
    self:Retarget()
end

function Arrow:OnDisable()
    if frame then
        UI:UnregisterCombatFrame(frame)
        frame.qsCombatState = nil
        frame:SetAlpha(1)
        frame:Hide()
    end
    target, bearing, distance = nil, nil, nil
end

---------------------------------------------------------------------------
-- /qs arrow
---------------------------------------------------------------------------
QS.SlashCommands.arrow = function(rest)
    local c = cfg()
    if not c then return end
    if not Arrow.enabled then
        QS:Print(L["WaypointArrow modülü kapalı. Açmak için /qs enable waypointarrow"])
        return
    end
    local command, argument = (rest or ""):match("^(%S*)%s*(.-)$")
    command = lower(command or "")

    if command == "clear" then
        Arrow:ClearTarget()
    elseif command == "lock" then
        c.locked = not c.locked
        QS:Print(c.locked and L["Ok kilitlendi."] or L["Ok kilidi açıldı."])
    elseif command == "reset" then
        c.pos, c.scale = nil, 1
        applyPosition()
        QS:Print(L["Ok konumu sıfırlandı."])
    elseif command == "units" then
        c.units = (c.units == "m") and "yd" or "m"
        QS:Print(L["Mesafe birimi: %s"], c.units == "m" and L["metre"] or L["yarda"])
    elseif command == "follow" then
        c.follow = not c.follow
        QS:Print(c.follow and L["Ok, izlenen görevi otomatik izliyor."] or L["Otomatik görev takibi kapalı."])
        if c.follow then Arrow:Retarget() end
    elseif command == "to" then
        local questID = tonumber(argument)
        if not (questID and Arrow:TrackQuest(questID)) then
            QS:Print(L["Bu görev için hedef bulunamadı."])
        end
    else
        c.shown = not (c.shown ~= false)
        refreshVisibility()
    end
end
