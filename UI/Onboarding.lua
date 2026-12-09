local addonName, QS = ...

local type, ipairs, pcall = type, ipairs, pcall
local format = string.format
local L, UI, Events = QS.L, QS.UI, QS.Events

--[[
    İlk giriş başlangıç rehberi.

    * Metinler Locales/*.lua içindeki QS.GuideTexts tablolarındadır (enUS, ptBR, trTR). İstemci dili Portekizce
      (ptBR/ptPT) ise Portekizce, Türkçe ise Türkçe, aksi halde İngilizce gösterilir; QuestScopeDB.settings.locale
      seçimi (en/tr) önceliklidir.
    * Ses kancası: QS:RegisterGuideAudio(locale, adım, kaynak) ile adım başına SoundKit kimliği (sayı) veya
      ses dosyası yolu (metin) kaydedilir; adım gösterilirken çalınır. Kayıt yoksa sessiz kalır.
    * İlk giriş bayrağı: QuestScopeDB.settings.onboarding = { done, step }. /qs guide rehberi yeniden başlatır.
]]

local Onboarding = {}
QS.Onboarding = Onboarding

local frame, titleText, bodyText, progress, backButton, nextButton, skipButton, tryButton
local stepIndex = 1
local activeCode

local function cfg()
    return QS.db and QS.db.settings and QS.db.settings.onboarding
end

local function pickLocale()
    local forced = QS.db and QS.db.settings and QS.db.settings.locale
    if forced == "trTR" or forced == "enUS" then return forced end
    local client = QS.clientLocale or "enUS"
    if client == "ptBR" or client == "ptPT" then return "ptBR" end
    if client == "trTR" then return "trTR" end
    return "enUS"
end

local function texts()
    activeCode = pickLocale()
    return QS.GuideTexts[activeCode] or QS.GuideTexts.enUS
end

local function playStepAudio(step)
    local bank = QS.GuideAudio[activeCode]
    local source = bank and bank[step]
    if source == nil then return end
    if type(source) == "number" then
        pcall(PlaySound, source, "Master")
    elseif type(source) == "string" then
        pcall(PlaySoundFile, source, "Dialog")
    end
end

local function render()
    local set = texts()
    local steps = set.steps
    stepIndex = math.max(1, math.min(stepIndex, #steps))
    local step = steps[stepIndex]
    local ui = set.ui

    titleText:SetText(step.title)
    bodyText:SetText(step.body)
    progress:SetProgress(stepIndex / #steps)
    progress:SetLabel(format("%d / %d", stepIndex, #steps))

    backButton:SetLabel(ui.back)
    skipButton:SetLabel(ui.skip)
    nextButton:SetLabel(stepIndex == #steps and ui.finish or ui.next)
    backButton:SetShown(stepIndex > 1)

    if step.command then
        tryButton:SetLabel(ui.try)
        tryButton:Show()
    else
        tryButton:Hide()
    end
    frame.TitleBar.Title:SetText(ui.title)

    if cfg() then cfg().step = stepIndex end
    playStepAudio(stepIndex)
end

local function finish()
    if cfg() then
        cfg().done = true
        cfg().step = 1
    end
    if frame then frame:Hide() end
end

local function build()
    frame = UI:CreatePanel("QuestScopeGuideFrame", UIParent, 460, 270, "QuestScope")
    frame:SetDraggable(true)
    frame:SetFrameStrata("DIALOG")
    frame:SetPoint("TOP", UIParent, "TOP", 0, -120)
    frame.TitleBar.CloseButton:SetScript("OnClick", finish)

    local body = frame:GetBody()
    titleText = UI:CreateFontString(body, "", "title", "GameFontNormalLarge")
    titleText:SetPoint("TOPLEFT", body, "TOPLEFT", 4, -4)
    titleText:SetPoint("TOPRIGHT", body, "TOPRIGHT", -4, -4)

    bodyText = UI:CreateFontString(body, "", "body", "GameFontHighlight")
    bodyText:SetPoint("TOPLEFT", titleText, "BOTTOMLEFT", 0, -8)
    bodyText:SetPoint("TOPRIGHT", titleText, "BOTTOMRIGHT", 0, -8)
    bodyText:SetJustifyV("TOP")
    bodyText:SetHeight(110)

    progress = UI:CreateProgressBar(body, 100, 12)
    progress:SetPoint("BOTTOMLEFT", body, "BOTTOMLEFT", 4, 32)
    progress:SetPoint("BOTTOMRIGHT", body, "BOTTOMRIGHT", -4, 32)

    local function button(width)
        local b = CreateFrame("Button", nil, body, "QuestScopeChoiceTemplate")
        b:SetSize(width, 22)
        return b
    end
    backButton = button(80)
    backButton:SetPoint("BOTTOMLEFT", body, "BOTTOMLEFT", 4, 4)
    backButton.OnSelect = function()
        stepIndex = stepIndex - 1
        render()
    end
    skipButton = button(80)
    skipButton:SetPoint("LEFT", backButton, "RIGHT", 6, 0)
    skipButton.OnSelect = finish
    tryButton = button(110)
    tryButton:SetPoint("LEFT", skipButton, "RIGHT", 6, 0)
    tryButton.OnSelect = function()
        local step = texts().steps[stepIndex]
        if step and step.command then QS:HandleSlash(step.command) end
    end
    nextButton = button(100)
    nextButton:SetPoint("BOTTOMRIGHT", body, "BOTTOMRIGHT", -4, 4)
    nextButton.OnSelect = function()
        local steps = texts().steps
        if stepIndex >= #steps then
            finish()
        else
            stepIndex = stepIndex + 1
            render()
        end
    end
    frame:Hide()
end

-- restart: true ise baştan başlatır (/qs guide).
function Onboarding:Start(restart)
    if not QS.db then return end
    if InCombatLockdown() then
        QS.Events:Subscribe("PLAYER_REGEN_ENABLED", self, "OnCombatEnd")
        return
    end
    if not frame then build() end
    stepIndex = restart and 1 or (cfg().step or 1)
    frame:Show()
    render()
end

function Onboarding:OnCombatEnd()
    QS.Events:Unsubscribe("PLAYER_REGEN_ENABLED", self)
    self:Start(false)
end

function Onboarding:OnReady()
    local c = cfg()
    if c and not c.done then
        C_Timer.After(5, function()
            local current = cfg()
            if current and not current.done then Onboarding:Start(false) end
        end)
    end
end

Events:Subscribe("QS_READY", Onboarding, "OnReady")
