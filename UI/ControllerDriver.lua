local addonName, QS = ...

local type, pairs, ipairs, pcall, next = type, pairs, ipairs, pcall, next
local lower = string.lower
local L, UI, Events = QS.L, QS.UI, QS.Events

--[[
    Oyun kolu sürücüsü.

    * GAME_PAD_CONNECTED / DISCONNECTED / ACTIVE_CHANGED ile kol durumunu izler.
    * QuestScope pencereleri (UI:CreatePanel ile oluşturulanlar) açıkken Blizzard'ın GamePad imleç kontrolünü
      (SetGamePadCursorControl) açar, hepsi kapanınca eski haline getirir: ayar penceresi, The Atlas, Chronicle,
      NPC Arama, görev kartı ve tüm menüler sol çubukla imleç, A/Çarpı ile tıklama, sağ çubukla kaydırmayla
      fare olmadan kullanılır.
    * Görev takipçisi odağı: LB+RB+Yukarı (PADLSHOULDER+PADRSHOULDER+PADDUP) takipçiye odaklanır.
      Odaktayken: yön tuşları dişli ikonu ve görev satırları arasında gezer, PAD1 (A/Çarpı) etkinleştirir
      (görevi izler / bölgeyi daraltır / ayarları açar), PAD3 (X/Kare) /qs ayarlarını açar, PAD2 (B/Daire) odaktan çıkar.
    * Kol girdisi, savaş dışında SetPropagateKeyboardInput ile yalnızca tüketilen tuşlar için engellenir;
      savaşta hiçbir şey tüketilmez ve odak sona erer.

    Not: bu istemcide "SetGamePadCursorForFocus" adlı bir API'nin varlığı doğrulanamadı; işlev varsa kullanılır,
    yoksa yukarıdaki imleç kontrolü yolu geçerlidir.
]]

local Controller = {}
QS.Controller = Controller

local held = {}                -- basılı kol düğmeleri
local openWindows = {}         -- açık QuestScope pencereleri (çerçeve -> true)
local connected = false
local focusActive = false
local focusIndex = 1
local cursorOwned = false      -- imleç kontrolünü biz açtık
local cursorPrevious = false

local listener = CreateFrame("Frame", "QuestScopeControllerListener", UIParent)
listener:SetSize(1, 1)
listener:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 0, 0)

local ring = CreateFrame("Frame", "QuestScopeControllerRing", UIParent)
ring:SetFrameStrata("FULLSCREEN_DIALOG")
ring:Hide()
ring.Fill = ring:CreateTexture(nil, "OVERLAY")
ring.Fill:SetAllPoints()
ring.Fill:SetColorTexture(1, 0.82, 0, 0.22)
ring.Edges = {}
for index = 1, 4 do
    local edge = ring:CreateTexture(nil, "OVERLAY")
    edge:SetColorTexture(1, 0.82, 0, 0.95)
    ring.Edges[index] = edge
end
ring.Edges[1]:SetPoint("TOPLEFT"); ring.Edges[1]:SetPoint("TOPRIGHT"); ring.Edges[1]:SetHeight(2)
ring.Edges[2]:SetPoint("BOTTOMLEFT"); ring.Edges[2]:SetPoint("BOTTOMRIGHT"); ring.Edges[2]:SetHeight(2)
ring.Edges[3]:SetPoint("TOPLEFT"); ring.Edges[3]:SetPoint("BOTTOMLEFT"); ring.Edges[3]:SetWidth(2)
ring.Edges[4]:SetPoint("TOPRIGHT"); ring.Edges[4]:SetPoint("BOTTOMRIGHT"); ring.Edges[4]:SetWidth(2)

local function cfg()
    return QS.db and QS.db.settings and QS.db.settings.controller
end

---------------------------------------------------------------------------
-- Kol durumu
---------------------------------------------------------------------------
local function padPresent()
    if not (C_GamePad and C_GamePad.IsEnabled) then return false end
    local ok, enabled = pcall(C_GamePad.IsEnabled)
    if not ok or not enabled then return false end
    if C_GamePad.GetAllDeviceIDs then
        local okIds, ids = pcall(C_GamePad.GetAllDeviceIDs)
        if okIds and type(ids) == "table" then return #ids > 0 end
    end
    return true
end

function Controller:IsConnected()
    return connected
end

---------------------------------------------------------------------------
-- Blizzard GamePad imleç kontrolü
---------------------------------------------------------------------------
local function cursorEnabled()
    if C_GamePad and C_GamePad.IsGamePadCursorControlEnabled then
        local ok, value = pcall(C_GamePad.IsGamePadCursorControlEnabled)
        return ok and value and true or false
    end
    return false
end

local function setCursor(enabled)
    local can = _G.CanAutoSetGamePadCursorControl
    if enabled and type(can) == "function" then
        local ok, allowed = pcall(can, true)
        if ok and not allowed then return false end
    end
    local setter = (C_GamePad and C_GamePad.SetGamePadCursorControl) or _G.SetGamePadCursorControl
    if type(setter) ~= "function" then return false end
    return pcall(setter, enabled and true or false)
end

function Controller:UpdateCursor()
    local c = cfg()
    local want = connected and c and c.enabled and c.cursor and next(openWindows) ~= nil
    if want and not cursorOwned then
        cursorPrevious = cursorEnabled()
        if not cursorPrevious and setCursor(true) then cursorOwned = true end
    elseif not want and cursorOwned then
        cursorOwned = false
        setCursor(cursorPrevious)
    end
end

---------------------------------------------------------------------------
-- Pencere takibi
---------------------------------------------------------------------------
UI:OnPanelCreated(function(panel)
    local name = panel:GetName()
    if name == "QuestScopeTrackerFrame" then return end -- takipçi her zaman açıktır; imleç kontrolü istemez
    panel:HookScript("OnShow", function(self)
        openWindows[self] = true
        Controller:UpdateCursor()
    end)
    panel:HookScript("OnHide", function(self)
        openWindows[self] = nil
        Controller:UpdateCursor()
    end)
end)

---------------------------------------------------------------------------
-- Takipçi odağı
---------------------------------------------------------------------------
local function focusables()
    local tracker = QS:GetModule("Tracker")
    if not (tracker and tracker.enabled and tracker.GetFocusables) then return {} end
    return tracker:GetFocusables()
end

local function showRing(item)
    if not (item and item.frame) then
        ring:Hide()
        return
    end
    ring:ClearAllPoints()
    ring:SetAllPoints(item.frame)
    ring:SetFrameLevel(item.frame:GetFrameLevel() + 20)
    ring:Show()
    local tracker = QS:GetModule("Tracker")
    if tracker and tracker.EnsureVisible then tracker:EnsureVisible(item.frame) end
    if type(_G.SetGamePadCursorForFocus) == "function" then pcall(_G.SetGamePadCursorForFocus, item.frame) end
end

function Controller:EnterFocus()
    local list = focusables()
    if #list == 0 then
        QS:Print(L["Görev takipçisi açık değil; odaklanılamadı."])
        return false
    end
    focusActive = true
    focusIndex = list[2] and 2 or 1
    showRing(list[focusIndex])
    return true
end

function Controller:ExitFocus()
    focusActive = false
    ring:Hide()
end

local function move(delta)
    local list = focusables()
    if #list == 0 then
        Controller:ExitFocus()
        return
    end
    focusIndex = ((focusIndex - 1 + delta) % #list) + 1
    showRing(list[focusIndex])
end

-- Odaktayken gelen düğmeyi işler; tüketildiyse true döner.
local function handleFocusButton(button)
    if button == "PADDUP" or button == "PADDLEFT" then
        move(-1)
        return true
    elseif button == "PADDDOWN" or button == "PADDRIGHT" then
        move(1)
        return true
    elseif button == "PAD1" then
        local list = focusables()
        local item = list[focusIndex]
        if item and item.activate then item.activate() end
        -- görev satırları yeniden çizilebilir: halkayı güncel listeye uydur
        local refreshed = focusables()
        if #refreshed > 0 then
            focusIndex = math.min(focusIndex, #refreshed)
            showRing(refreshed[focusIndex])
        else
            Controller:ExitFocus()
        end
        return true
    elseif button == "PAD3" then
        Controller:ExitFocus()
        QS.Settings:Open()
        return true
    elseif button == "PAD2" then
        Controller:ExitFocus()
        return true
    end
    return false
end

---------------------------------------------------------------------------
-- Düğme olayları
---------------------------------------------------------------------------
local function onButtonDown(self, button)
    held[button] = true
    if InCombatLockdown() then return end -- savaşta hiçbir şey tüketilmez

    local consume = false
    if focusActive then
        consume = handleFocusButton(button)
    elseif button == "PADDUP" and held.PADLSHOULDER and held.PADRSHOULDER then
        consume = Controller:EnterFocus()
    end
    self:SetPropagateKeyboardInput(not consume)
end

local function onButtonUp(self, button)
    held[button] = nil
    if not InCombatLockdown() then self:SetPropagateKeyboardInput(true) end
end

function Controller:Refresh()
    local c = cfg()
    connected = padPresent()
    local active = connected and c and c.enabled
    if active then
        listener:SetScript("OnGamePadButtonDown", onButtonDown)
        listener:SetScript("OnGamePadButtonUp", onButtonUp)
        listener:EnableGamePadButton(true)
        if not InCombatLockdown() then listener:SetPropagateKeyboardInput(true) end
    else
        listener:SetScript("OnGamePadButtonDown", nil)
        listener:SetScript("OnGamePadButtonUp", nil)
        listener:EnableGamePadButton(false)
        for button in pairs(held) do held[button] = nil end
        self:ExitFocus()
    end
    self:UpdateCursor()
    Events:Send("QS_CONTROLLER_CHANGED", connected)
end

function Controller:OnPadEvent()
    self:Refresh()
end

function Controller:OnCombatStart()
    if focusActive then self:ExitFocus() end
end

Events:Subscribe("GAME_PAD_CONNECTED", Controller, "OnPadEvent")
Events:Subscribe("GAME_PAD_DISCONNECTED", Controller, "OnPadEvent")
Events:Subscribe("GAME_PAD_ACTIVE_CHANGED", Controller, "OnPadEvent")
Events:Subscribe("QS_READY", Controller, "OnPadEvent")
Events:Subscribe("PLAYER_REGEN_DISABLED", Controller, "OnCombatStart")

---------------------------------------------------------------------------
-- /qs controller
---------------------------------------------------------------------------
QS.SlashCommands.controller = function(rest)
    local c = cfg()
    if not c then return end
    rest = lower(rest or "")
    if rest == "on" then
        c.enabled = true
    elseif rest == "off" then
        c.enabled = false
    elseif rest == "cursor" then
        c.cursor = not c.cursor
    end
    Controller:Refresh()
    QS:Print(L["Oyun kolu: %s, imleç kontrolü: %s, kol bağlı: %s"],
        c.enabled and L["açık"] or L["kapalı"], c.cursor and L["açık"] or L["kapalı"], connected and L["evet"] or L["hayır"])
end
