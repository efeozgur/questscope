local addonName, QS = ...

local type, pairs, ipairs, pcall, tostring, tonumber = type, pairs, ipairs, pcall, tostring, tonumber
local floor, max, min, ceil, abs = math.floor, math.max, math.min, math.ceil, math.abs
local lower, format = string.lower, string.format
local tinsert = table.insert
local L, UI = QS.L, QS.UI

--[[
    /qs ayar penceresi. Görünüm ve düzen QuestonForever'ın kontrol merkezinden uyarlandı (kod bize ait):
    Blizzard'ın SettingsFrameTemplate çerçevesi, solda gruplu/kapanır kategori listesi, üstte arama kutusu,
    sağda başlık + açıklama + şeritli satırlar (onay kutusu, oklu açılır liste, kaydırıcı, düğme).

    Sayfalar kendi içeriğini aşağıdaki sayfa API'siyle tarif eder (heading/text/toggle/choice/slider/button/custom);
    satırlar sayfa ilk açıldığında kurulur. Arama, tarif edilen satırları (etiketlerine göre) yeniden kurup listeler.

    Değerler QuestScopeDB içinde saklanır: uiStyle (tema) ve settings.* (combatMode, rpgMode, tracker, mapCanvas,
    waypoint, chronicle, dungeonCheck, controller...). Her değişiklik "QS_SETTING_CHANGED" mesajıyla duyurulur.
    RPG Modu: sayısal ipuçlarını gizleyen anlatımsal görünüm bayrağıdır; modüller QS.Settings:Get("rpgMode") okur.
]]

local Settings = {}
QS.Settings = Settings

local FRAME_NAME = "QuestScopeSettingsFrame"

-- Pencere geometrisi (Blizzard SettingsPanel'in ölçüleri; Options_InnerFrame sanatı bununla hizalanır)
local WINDOW_WIDTH, WINDOW_HEIGHT = 920, 724
local NAV_LEFT, NAV_WIDTH = 18, 199
local CONTENT_LEFT = NAV_LEFT + NAV_WIDTH + 16
local CONTENT_RIGHT, CONTENT_TOP, CONTENT_BOTTOM = 22, 76, 14
local NATIVE_CONTENT_BOTTOM = 45
local ROW_HEIGHT = 34
local SECTION_HEIGHT = 46

local VALID = {
    style = { blizzard = true, minimalist = true }, -- QuestScopeDB.uiStyle
    combatMode = { none = true, hide = true, collapse = true },
}

---------------------------------------------------------------------------
-- Modül öğretici metinleri (nasıl kullanılır)
---------------------------------------------------------------------------
local MODULE_INFO = {
    Tracker = {
        title = L["Objective Tracker"],
        text = L["Görevlerinizi bölgeye göre gruplar, hedefleri çubuklarla gösterir. Satıra tıklayınca haritada açılır, Shift+tık takibi bırakır, sağ tık menü açar. Başlıktaki ikonlar: kilit, filtre, ayarlar."],
    },
    MapCanvas = {
        title = L["Harita Katmanları"],
        text = L["Dünya haritasına ve mini haritaya görev verenleri (!), teslim noktalarını (?) ve hedef bölgelerini çizer. Haritadaki bir görev ikonuna sol tıklayınca ödülleri ve ilerlemesi olan bir bilgi kartı açılır."],
    },
    WaypointArrow = {
        title = L["Yönlendirme Oku"],
        text = L["Ekranda hedefe giden yönü, mesafeyi ve tahmini varış süresini gösterir. Bir kartta veya listede 'Okla Yönlendir' demeniz yeter; sürükleyerek taşıyın, sağ tıkla kapatın."],
    },
    Chronicle = {
        title = L["Chronicle Planlayıcı"],
        text = L["Bulunduğunuz bölgenin görevlerini seviye aralıklarına bölüp sıralı rota adımlarına çevirir. Bir adıma tıklayınca ok başlar; atlanan görevlerin nedeni pencerenin altında listelenir."],
    },
    Atlas = {
        title = L["The Atlas"],
        text = L["Görev zincirlerini düğüm kartları ve bağlantı çizgileriyle gösterir. Boş zeminden sürükleyerek gezin, Ctrl+tekerlekle yakınlaştırın. RPG Modu gelecek adımları ve spoiler'ları gizler."],
    },
    NpcFinder = {
        title = L["NPC Arama"],
        text = L["Eğitmen, tüccar ve hizmet NPC'lerini ada veya unvana göre arar, satıra tıklayınca oku başlatır. Syndicator yüklüyse eşyalarınızın çanta, banka, alt, posta ve lonca bankası adetlerini de listeler."],
    },
    DungeonCheck = {
        title = L["Zindan Kontrolü"],
        text = L["Bir zindan girişine yaklaşınca, almadığınız zindan görevlerini ekranın üstünde bir uyarıyla bildirir. Uyarıdan Atlas'ı veya haritayı açabilirsiniz."],
    },
}

---------------------------------------------------------------------------
-- Ayar erişimi
---------------------------------------------------------------------------
function Settings:Get(key)
    return QS.db and QS.db.settings and QS.db.settings[key]
end

function Settings:Set(key, value)
    if not QS.db then return false end
    local allowed = VALID[key]
    if allowed and not allowed[value] then return false end

    if key == "style" then
        UI:SetStyle(value)
    else
        QS.db.settings[key] = value
    end
    if key == "combatMode" then
        UI:RefreshCombatState()
    end
    QS.Events:Send("QS_SETTING_CHANGED", key, value)
    return true
end

-- Bir alt ayar tablosunda (tracker, mapCanvas, waypoint, chronicle, dungeonCheck, controller) değer yazar.
local function setIn(group, key, value)
    local tableRef = QS.db and QS.db.settings and QS.db.settings[group]
    if not tableRef then return end
    tableRef[key] = value
    QS.Events:Send("QS_SETTING_CHANGED", group, key)
end

local function getIn(group, key)
    local tableRef = QS.db and QS.db.settings and QS.db.settings[group]
    return tableRef and tableRef[key]
end

---------------------------------------------------------------------------
-- Küçük yardımcılar
---------------------------------------------------------------------------
local GOLD = { 1, 0.82, 0 }

local function Atlas(texture, atlas, useAtlasSize, fallbackTexture, fallbackColor)
    if texture and type(texture.SetAtlas) == "function" then
        local available = true
        if C_Texture and type(C_Texture.GetAtlasInfo) == "function" then
            local ok, info = pcall(C_Texture.GetAtlasInfo, atlas)
            available = ok and info ~= nil
        end
        if available then
            local ok, loaded = pcall(texture.SetAtlas, texture, atlas, useAtlasSize == true)
            if ok and loaded ~= false then return true end
        end
    end
    if fallbackTexture then
        texture:SetTexture(fallbackTexture)
    elseif fallbackColor then
        texture:SetColorTexture(fallbackColor[1], fallbackColor[2], fallbackColor[3], fallbackColor[4] or 1)
    end
    return false
end

local function TryCreateFrame(frameType, name, parent, template)
    if template then
        local ok, created = pcall(CreateFrame, frameType, name, parent, template)
        if ok and created then return created, true end
    end
    return CreateFrame(frameType, name, parent), false
end

local function FontString(parent, fontObject, justify)
    local text = parent:CreateFontString(nil, "OVERLAY", fontObject)
    text:SetJustifyH(justify or "LEFT")
    return text
end

local function Button(parent, text, width, height)
    local button = TryCreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    button:SetSize(width or 120, height or 24)
    button:SetText(text)
    return button
end

local function ShowTooltip(owner, title, body)
    if not title or title == "" then return end
    GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
    GameTooltip:SetText(title, 1, 1, 1)
    if body and body ~= "" then GameTooltip:AddLine(body, GOLD[1], GOLD[2], GOLD[3], true) end
    GameTooltip:Show()
end

local function HideTooltip()
    GameTooltip:Hide()
end

local function ControlX(width)
    return floor(width * 0.52)
end

---------------------------------------------------------------------------
-- Kontroller
---------------------------------------------------------------------------
local function CreateCheckbox(parent)
    local check = CreateFrame("CheckButton", nil, parent)
    check:SetSize(30, 29)
    local normal = check:CreateTexture(nil, "ARTWORK")
    normal:SetAllPoints()
    Atlas(normal, "checkbox-minimal", false, "Interface\\Buttons\\UI-CheckBox-Up")
    check:SetNormalTexture(normal)
    local checked = check:CreateTexture(nil, "OVERLAY")
    checked:SetAllPoints()
    Atlas(checked, "checkmark-minimal", false, "Interface\\Buttons\\UI-CheckBox-Check")
    check:SetCheckedTexture(checked)
    local highlight = check:CreateTexture(nil, "HIGHLIGHT")
    highlight:SetAllPoints()
    Atlas(highlight, "checkbox-minimal", false, "Interface\\Buttons\\UI-CheckBox-Highlight")
    highlight:SetBlendMode("ADD")
    highlight:SetAlpha(0.35)
    check:SetHighlightTexture(highlight)
    return check
end

local function CreateStepper(parent, direction)
    local button = CreateFrame("Button", nil, parent)
    button:SetSize(20, 20)
    button.icon = button:CreateTexture(nil, "ARTWORK")
    button.icon:SetPoint("CENTER")
    local atlas = direction < 0 and "common-dropdown-icon-back" or "common-dropdown-icon-next"
    if not Atlas(button.icon, atlas, true) then
        button.icon:SetTexture(direction < 0 and "Interface\\Buttons\\UI-SpellbookIcon-PrevPage-Up"
            or "Interface\\Buttons\\UI-SpellbookIcon-NextPage-Up")
        button.icon:SetSize(22, 22)
    end
    button.highlight = button:CreateTexture(nil, "HIGHLIGHT")
    button.highlight:SetAllPoints(button.icon)
    Atlas(button.highlight, atlas, false, nil, { 1, 1, 1, 0.15 })
    button.highlight:SetBlendMode("ADD")
    button.highlight:SetAlpha(0.4)
    button:SetScript("OnMouseDown", function(self) self.icon:SetPoint("CENTER", 1, -1) end)
    button:SetScript("OnMouseUp", function(self) self.icon:SetPoint("CENTER", 0, 0) end)
    return button
end

-- "◀ [ değer ▾ ] ▶"
local function CreateDropdown(parent, width)
    local holder = CreateFrame("Frame", nil, parent)
    holder:SetSize(width or 240, 28)
    holder.back = CreateStepper(holder, -1)
    holder.back:SetPoint("LEFT", holder, "LEFT", 0, 0)
    holder.next = CreateStepper(holder, 1)
    holder.next:SetPoint("RIGHT", holder, "RIGHT", 0, 0)
    local button = CreateFrame("Button", nil, holder)
    button:SetPoint("LEFT", holder.back, "RIGHT", 4, 0)
    button:SetPoint("RIGHT", holder.next, "LEFT", -4, 0)
    button:SetHeight(26)
    button.background = button:CreateTexture(nil, "BACKGROUND")
    button.background:SetAllPoints()
    Atlas(button.background, "common-dropdown-textholder", false, nil, { 0.08, 0.07, 0.05, 0.92 })
    button.arrow = button:CreateTexture(nil, "ARTWORK")
    button.arrow:SetPoint("RIGHT", button, "RIGHT", -4, 0)
    if not Atlas(button.arrow, "common-dropdown-a-button", true) then
        button.arrow:SetTexture("Interface\\ChatFrame\\ChatFrameExpandArrow")
        button.arrow:SetSize(14, 14)
    end
    button.highlight = button:CreateTexture(nil, "HIGHLIGHT")
    button.highlight:SetAllPoints(button.background)
    button.highlight:SetColorTexture(1, 1, 1, 0.06)
    button.text = FontString(button, "GameFontHighlight", "CENTER")
    button.text:SetPoint("LEFT", button, "LEFT", 8, 0)
    button.text:SetPoint("RIGHT", button.arrow, "LEFT", -2, 0)
    if button.text.SetWordWrap then button.text:SetWordWrap(false) end
    holder.button = button
    return holder
end

-- "◀ ━━━●━━ ▶  değer"
local function CreateSlider(parent, width)
    local holder = CreateFrame("Frame", nil, parent)
    holder:SetSize(width or 240, 28)
    holder.back = CreateStepper(holder, -1)
    holder.back:SetPoint("LEFT", holder, "LEFT", 0, 0)
    holder.value = FontString(holder, "GameFontHighlightSmall", "RIGHT")
    holder.value:SetPoint("RIGHT", holder, "RIGHT", 0, 0)
    holder.value:SetWidth(52)
    holder.next = CreateStepper(holder, 1)
    holder.next:SetPoint("RIGHT", holder.value, "LEFT", -4, 0)
    local slider = CreateFrame("Slider", nil, holder)
    slider:SetOrientation("HORIZONTAL")
    slider:SetPoint("LEFT", holder.back, "RIGHT", 6, 0)
    slider:SetPoint("RIGHT", holder.next, "LEFT", -6, 0)
    slider:SetHeight(16)
    slider:SetObeyStepOnDrag(true)
    slider:EnableMouse(true)
    slider:EnableMouseWheel(false)
    slider.left = slider:CreateTexture(nil, "BACKGROUND")
    slider.left:SetPoint("LEFT", slider, "LEFT", 0, 0)
    slider.right = slider:CreateTexture(nil, "BACKGROUND")
    slider.right:SetPoint("RIGHT", slider, "RIGHT", 0, 0)
    slider.middle = slider:CreateTexture(nil, "BACKGROUND")
    local hasArt = Atlas(slider.left, "Minimal_SliderBar_Left", true)
        and Atlas(slider.right, "Minimal_SliderBar_Right", true)
        and Atlas(slider.middle, "_Minimal_SliderBar_Middle", true)
    if hasArt then
        slider.middle:SetPoint("LEFT", slider.left, "RIGHT", 0, 0)
        slider.middle:SetPoint("RIGHT", slider.right, "LEFT", 0, 0)
    else
        slider.middle:SetPoint("LEFT", slider, "LEFT", 0, 0)
        slider.middle:SetPoint("RIGHT", slider, "RIGHT", 0, 0)
        slider.middle:SetHeight(4)
        slider.middle:SetColorTexture(0.35, 0.30, 0.20, 1)
    end
    slider.thumb = slider:CreateTexture(nil, "ARTWORK")
    if not Atlas(slider.thumb, "Minimal_SliderBar_Button", true) then
        slider.thumb:SetTexture("Interface\\Buttons\\UI-SliderBar-Button-Horizontal")
        slider.thumb:SetSize(26, 26)
    end
    slider:SetThumbTexture(slider.thumb)
    holder.slider = slider
    return holder
end

-- Açılır liste menüsü: kontrolün altında, dışarı tıklayınca kapanır.
local menu
local function CloseMenu()
    if menu then menu:Hide() end
end

local function OpenMenu(owner, values, current, onSelect)
    if not menu then
        menu = CreateFrame("Frame", nil, UIParent)
        menu:SetFrameStrata("FULLSCREEN_DIALOG")
        menu:SetFrameLevel(50)
        menu:SetClampedToScreen(true)
        menu:EnableMouse(true)
        menu.border = menu:CreateTexture(nil, "BACKGROUND", nil, -1)
        menu.border:SetPoint("TOPLEFT", menu, "TOPLEFT", -1, 1)
        menu.border:SetPoint("BOTTOMRIGHT", menu, "BOTTOMRIGHT", 1, -1)
        menu.border:SetColorTexture(0.55, 0.47, 0.30, 1)
        menu.bg = menu:CreateTexture(nil, "BACKGROUND")
        menu.bg:SetAllPoints()
        menu.bg:SetColorTexture(0.04, 0.04, 0.05, 0.96)
        menu.catcher = CreateFrame("Button", nil, UIParent)
        menu.catcher:SetAllPoints(UIParent)
        menu.catcher:SetFrameStrata("FULLSCREEN_DIALOG")
        menu.catcher:SetFrameLevel(10)
        menu.catcher:SetScript("OnClick", CloseMenu)
        menu.catcher:Hide()
        menu:SetScript("OnShow", function(self) self.catcher:Show() end)
        menu:SetScript("OnHide", function(self) self.catcher:Hide() end)
        menu.items = {}
        menu:Hide()
    end
    local width = max(120, owner:GetWidth() or 120)
    for index, entry in ipairs(values) do
        local item = menu.items[index]
        if not item then
            item = CreateFrame("Button", nil, menu)
            item:SetHeight(22)
            item.highlight = item:CreateTexture(nil, "HIGHLIGHT")
            item.highlight:SetAllPoints()
            item.highlight:SetColorTexture(1, 1, 1, 0.1)
            item.text = FontString(item, "GameFontHighlight")
            item.text:SetPoint("LEFT", item, "LEFT", 10, 0)
            menu.items[index] = item
        end
        item:ClearAllPoints()
        item:SetPoint("TOPLEFT", menu, "TOPLEFT", 4, -4 - (index - 1) * 22)
        item:SetPoint("TOPRIGHT", menu, "TOPRIGHT", -4, -4 - (index - 1) * 22)
        item.text:SetText(entry[2])
        if entry[1] == current then
            item.text:SetTextColor(GOLD[1], GOLD[2], GOLD[3])
        else
            item.text:SetTextColor(1, 1, 1)
        end
        item:SetScript("OnClick", function()
            CloseMenu()
            onSelect(entry[1])
        end)
        item:Show()
    end
    for index = #values + 1, #menu.items do menu.items[index]:Hide() end
    menu:SetSize(width, #values * 22 + 8)
    menu:ClearAllPoints()
    menu:SetPoint("TOPLEFT", owner, "BOTTOMLEFT", 0, -2)
    menu:Show()
end

-- İstemcinin arama kutusu (SearchBoxTemplate); yoksa düz alan.
local function SearchBox(parent, placeholder, onChange)
    local box = TryCreateFrame("EditBox", nil, parent, "SearchBoxTemplate")
    if not rawget(box, "Instructions") then
        box = TryCreateFrame("EditBox", nil, parent, "InputBoxTemplate")
    end
    box:SetAutoFocus(false)
    if rawget(box, "Instructions") then box.Instructions:SetText(placeholder) end
    box:HookScript("OnTextChanged", function(self) onChange(self) end)
    box:SetScript("OnEscapePressed", function(self)
        self:SetText("")
        self:ClearFocus()
    end)
    return box
end

-- Kaydırma alanı: tekerlek + ince özel çubuk. scroll.child içine içerik konur.
local function CreateScroll(parent)
    local scroll = CreateFrame("ScrollFrame", nil, parent)
    scroll:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, 0)
    scroll:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", -20, 0)
    local child = CreateFrame("Frame", nil, scroll)
    child:SetSize(1, 1)
    scroll:SetScrollChild(child)
    scroll.child = child

    local bar = CreateFrame("Slider", nil, parent)
    bar:SetOrientation("VERTICAL")
    bar:SetWidth(8)
    bar:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -4, -2)
    bar:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", -4, 2)
    bar.track = bar:CreateTexture(nil, "BACKGROUND")
    bar.track:SetAllPoints()
    bar.track:SetColorTexture(1, 1, 1, 0.05)
    bar.thumb = bar:CreateTexture(nil, "ARTWORK")
    bar.thumb:SetSize(8, 44)
    bar.thumb:SetColorTexture(GOLD[1], GOLD[2], GOLD[3], 0.35)
    bar:SetThumbTexture(bar.thumb)
    bar:SetMinMaxValues(0, 0)
    bar:SetValueStep(1)
    bar:SetValue(0)
    bar:Hide()
    scroll.bar = bar

    local syncing = false
    local function Scroll(value)
        local viewport = scroll:GetHeight() or 0
        local maximum = max(0, (child:GetHeight() or 0) - viewport)
        value = max(0, min(maximum, value or 0))
        scroll:SetVerticalScroll(value)
        syncing = true
        bar:SetMinMaxValues(0, maximum)
        bar:SetValue(value)
        syncing = false
        bar:SetShown(maximum > 0)
    end
    bar:SetScript("OnValueChanged", function(_, value)
        if not syncing then Scroll(value) end
    end)
    scroll:SetScript("OnSizeChanged", function() Scroll(scroll:GetVerticalScroll() or 0) end)
    scroll:EnableMouseWheel(true)
    scroll:SetScript("OnMouseWheel", function(self, delta) Scroll((self:GetVerticalScroll() or 0) - delta * 48) end)
    function scroll:Update() Scroll(self:GetVerticalScroll() or 0) end
    function scroll:ScrollTo(value) Scroll(value) end
    return scroll
end

---------------------------------------------------------------------------
-- Satırlar ve başlıklar
---------------------------------------------------------------------------
local allRows = {} -- Refresh edilecek her satır (sayfalarda ve aramada kurulanlar)

local function RowHover(row, hovered)
    row.hover:SetShown(hovered == true)
end

local function AttachRowTooltip(row, region, spec)
    region:HookScript("OnEnter", function()
        RowHover(row, true)
        ShowTooltip(region, spec.label, spec.tooltip)
    end)
    region:HookScript("OnLeave", function()
        RowHover(row, false)
        HideTooltip()
    end)
end

-- Bir ayar satırı. crumb: arama sonuçlarında "Sayfa > Bölüm" yazısı.
local function CreateRow(parent, spec, width, crumb)
    local height = (spec.kind == "slider" and ROW_HEIGHT + 2 or ROW_HEIGHT) + (crumb and 14 or 0)
    local row = CreateFrame("Frame", nil, parent)
    row:SetSize(width, height)
    row:EnableMouse(true)
    row.spec = spec
    row.hover = row:CreateTexture(nil, "BACKGROUND")
    row.hover:SetPoint("TOPLEFT", row, "TOPLEFT", 10, 0)
    row.hover:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", -6, 0)
    row.hover:SetColorTexture(1, 1, 1, 0.08)
    row.hover:Hide()
    row.stripe = row:CreateTexture(nil, "BACKGROUND", nil, -1)
    row.stripe:SetPoint("TOPLEFT", row, "TOPLEFT", 10, 0)
    row.stripe:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", -6, 0)
    row.stripe:SetColorTexture(1, 1, 1, 0.025)
    row.stripe:Hide()
    row.striped = true

    local labelTop = 0
    if crumb then
        row.crumb = FontString(row, "GameFontDisableSmall")
        row.crumb:SetPoint("TOPLEFT", row, "TOPLEFT", 30, -3)
        row.crumb:SetText(crumb)
        labelTop = 7
    end
    local controlLeft = ControlX(width)
    local controlWidth = min(300, width - controlLeft - 20)
    if spec.kind ~= "button" then
        row.label = FontString(row, "GameFontHighlight")
        row.label:SetPoint("LEFT", row, "LEFT", 30, -labelTop)
        row.label:SetWidth(controlLeft - 40)
        row.label:SetText(spec.label or "")
        if row.label.SetWordWrap then row.label:SetWordWrap(true) end
        -- Sarılan etiket satırını büyütür
        local labelHeight = tonumber(row.label:GetStringHeight()) or 0
        if labelHeight + 14 + labelTop > height then
            height = ceil(labelHeight + 14 + labelTop)
            row:SetHeight(height)
        end
    end
    row:SetScript("OnEnter", function(self)
        RowHover(self, true)
        ShowTooltip(self, spec.label, spec.tooltip)
    end)
    row:SetScript("OnLeave", function(self)
        RowHover(self, false)
        HideTooltip()
    end)

    if spec.kind == "toggle" then
        local check = CreateCheckbox(row)
        check:SetPoint("LEFT", row, "LEFT", controlLeft, -labelTop)
        check:SetScript("OnClick", function(self) spec.setter(self:GetChecked() == true) end)
        AttachRowTooltip(row, check, spec)
        row.control = check
        function row:Refresh() check:SetChecked(spec.getter() and true or false) end
    elseif spec.kind == "dropdown" then
        local dropdown = CreateDropdown(row, controlWidth)
        dropdown:SetPoint("LEFT", row, "LEFT", controlLeft, -labelTop)
        local function Step(delta)
            local values, current = spec.values, spec.getter()
            local index = 1
            for i = 1, #values do if values[i][1] == current then index = i break end end
            index = ((index - 1 + delta) % #values) + 1
            spec.setter(values[index][1])
        end
        dropdown.back:SetScript("OnClick", function() Step(-1) end)
        dropdown.next:SetScript("OnClick", function() Step(1) end)
        dropdown.button:SetScript("OnClick", function(self)
            OpenMenu(self, spec.values, spec.getter(), function(value) spec.setter(value) end)
        end)
        AttachRowTooltip(row, dropdown.button, spec)
        row.control = dropdown
        function row:Refresh()
            local current, text = spec.getter(), ""
            for _, entry in ipairs(spec.values) do
                if entry[1] == current then text = entry[2] break end
            end
            dropdown.button.text:SetText(text)
        end
    elseif spec.kind == "slider" then
        local holder = CreateSlider(row, controlWidth)
        holder:SetPoint("LEFT", row, "LEFT", controlLeft, -labelTop)
        local slider = holder.slider
        slider:SetMinMaxValues(spec.minimum, spec.maximum)
        slider:SetValueStep(spec.step)
        -- Sürüklemek adım ızgarasına oturur; oklar mevcut değerden tam bir adım oynatır.
        local function Commit(value, exact)
            if not exact then
                value = floor((value - spec.minimum) / spec.step + 0.5) * spec.step + spec.minimum
            end
            value = max(spec.minimum, min(spec.maximum, value))
            if abs((tonumber(spec.getter()) or 0) - value) > 1e-6 then spec.setter(value) end
        end
        slider:SetScript("OnValueChanged", function(self, value)
            if self.qsSyncing then return end
            holder.value:SetText(spec.formatter(value))
            Commit(value)
        end)
        holder.back:SetScript("OnClick", function() Commit((tonumber(spec.getter()) or 0) - spec.step, true) end)
        holder.next:SetScript("OnClick", function() Commit((tonumber(spec.getter()) or 0) + spec.step, true) end)
        AttachRowTooltip(row, slider, spec)
        row.control = holder
        function row:Refresh()
            local value = tonumber(spec.getter()) or spec.minimum
            slider.qsSyncing = true
            slider:SetValue(value)
            slider.qsSyncing = false
            holder.value:SetText(spec.formatter(value))
        end
    elseif spec.kind == "button" then
        local button = Button(row, spec.label, spec.width or 200, 24)
        button:SetPoint("LEFT", row, "LEFT", 30, -labelTop)
        button:SetScript("OnClick", function(self) spec.func(self) end)
        AttachRowTooltip(row, button, spec)
        row.control = button
        function row:Refresh() end
    else
        function row:Refresh() end
    end
    if spec.decorate then spec.decorate(row, controlLeft, labelTop) end
    row:Refresh()
    allRows[#allRows + 1] = row
    return row
end

-- Satırların arasına giren açıklama metni (aralarında şerit yok).
local function CreateTextRow(parent, text, width)
    local row = CreateFrame("Frame", nil, parent)
    local fontString = FontString(row, "GameFontHighlightSmall")
    fontString:SetPoint("TOPLEFT", row, "TOPLEFT", 30, -4)
    fontString:SetWidth(width - 60)
    fontString:SetJustifyV("TOP")
    fontString:SetTextColor(0.75, 0.75, 0.75)
    if fontString.SetWordWrap then fontString:SetWordWrap(true) end
    fontString:SetText(text)
    row:SetSize(width, max(18, ceil((tonumber(fontString:GetStringHeight()) or 12) + 12)))
    return row
end

local function CreateSectionHeader(parent, title, width, first)
    local header = CreateFrame("Frame", nil, parent)
    header:SetSize(width, first and SECTION_HEIGHT - 12 or SECTION_HEIGHT)
    header.title = FontString(header, "GameFontHighlightLarge")
    header.title:SetPoint("BOTTOMLEFT", header, "BOTTOMLEFT", 12, 10)
    header.title:SetText(title)
    header.divider = header:CreateTexture(nil, "ARTWORK")
    header.divider:SetPoint("BOTTOMLEFT", header, "BOTTOMLEFT", 8, 0)
    header.divider:SetPoint("BOTTOMRIGHT", header, "BOTTOMRIGHT", -8, 0)
    header.divider:SetHeight(2)
    Atlas(header.divider, "Options_HorizontalDivider", false, nil, { GOLD[1], GOLD[2], GOLD[3], 0.25 })
    return header
end

-- Çerçeveleri dikey dizer; şeritli satırlar bir bölüm başlığında sayımı yeniden başlatarak ardışık aralıklı bantlanır.
local function Stack(parent, frames, top)
    local y, stripe = top or 0, false
    for _, frame in ipairs(frames) do
        frame:ClearAllPoints()
        frame:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -y)
        frame:Show()
        y = y + frame:GetHeight()
        if rawget(frame, "striped") then
            frame.stripe:SetShown(stripe)
            stripe = not stripe
        else
            stripe = false
        end
    end
    return y
end

---------------------------------------------------------------------------
-- Sayfa API'si: sayfalar kendini tarif eder (spec listesi); satırlar sayfa açılınca kurulur
---------------------------------------------------------------------------
local view = { panels = {}, pageDefs = {}, groups = nil }

local function NewPage(def)
    local page = { key = def.key, title = def.label, specs = {} }

    local function add(spec)
        spec.section = page.section
        spec.pageKey = def.key
        page.specs[#page.specs + 1] = spec
        return spec
    end

    function page:heading(text)
        self.section = text
        return add({ kind = "section", title = text })
    end

    function page:text(text)
        return add({ kind = "text", text = text })
    end

    function page:space() end

    function page:toggle(label, getter, setter, tooltip)
        return add({ kind = "toggle", label = label, getter = getter, setter = setter, tooltip = tooltip })
    end

    -- options: { { key = , label = } ... }
    function page:choice(options, getter, onSelect, label)
        local values = {}
        for _, option in ipairs(options) do values[#values + 1] = { option.key, option.label } end
        return add({ kind = "dropdown", label = label or self.section or "", values = values, getter = getter, setter = onSelect })
    end

    function page:slider(label, minimum, maximum, step, getter, setter, display)
        return add({
            kind = "slider", label = label, minimum = minimum, maximum = maximum, step = step,
            getter = getter, setter = setter,
            formatter = display or function(value) return tostring(value) end,
        })
    end

    function page:button(label, width, onClick)
        return add({ kind = "button", label = label, width = width, func = onClick })
    end

    -- Serbest içerik: builder(parent, width) bir çerçeve döndürür; height bu çerçevenin kapladığı yer.
    function page:custom(height, builder)
        return add({ kind = "custom", height = height, build = builder })
    end

    function page:finish() end
    return page
end

---------------------------------------------------------------------------
-- Sayfa içerikleri
---------------------------------------------------------------------------
local function buildFeatures(page)
    for _, name in ipairs(QS.MODULE_ORDER) do
        local info = MODULE_INFO[name]
        local spec = page:toggle(info.title, function() return QS:IsModuleEnabled(name) end, function(checked)
            QS:SetModuleEnabled(name, checked)
        end, info.text)
        -- Kendi penceresi olan modüller için "Aç" düğmesi (/qs <modül> komutunu çalıştırır)
        local command = QS.SlashCommands[lower(name)]
        if command then
            spec.decorate = function(row, controlLeft, labelTop)
                local open = Button(row, L["Aç"], 70, 22)
                open:SetPoint("LEFT", row, "LEFT", controlLeft + 50, -labelTop)
                open:SetScript("OnClick", function() command("") end)
            end
        end
        page:text(info.text)
    end
end

local function percent(value) return format("%d%%", floor(value * 100 + 0.5)) end

local function buildAppearance(page)
    page:heading(L["Görsel stil"])
    local options = {}
    for _, key in ipairs(UI.STYLE_ORDER) do
        options[#options + 1] = { key = key, label = L[UI.STYLES[key].label] }
    end
    page:choice(options, function() return UI:GetStyleName() end, function(key) Settings:Set("style", key) end, L["Görsel stil"])
    page:text(L["Blizzard-like: oyunun özgün çerçeve ve takipçi estetiği. Minimalist: az çerçeve sanatı, parlak arka planlarda okunaklı konturlu ve gölgeli metin."])

    -- Önizleme
    page:custom(98, function(parent, width)
        local preview = CreateFrame("Frame", nil, parent, "QuestScopeCardTemplate")
        preview:SetSize(width - 44, 86)
        local previewTitle = UI:CreateFontString(preview, L["Önizleme"] .. ": " .. L["Örnek görev: Kurtların Peşinde"], "title")
        previewTitle:SetPoint("TOPLEFT", preview, "TOPLEFT", 12, -10)
        local previewText = UI:CreateFontString(preview, L["- Vahşi kurt öldür: 5/8"], "body", "GameFontHighlightSmall")
        previewText:SetPoint("TOPLEFT", previewTitle, "BOTTOMLEFT", 0, -4)
        local previewBar = UI.CreateAnimatedProgressBar(preview, 100, 16, "RIGHT")
        previewBar:SetPoint("BOTTOMLEFT", preview, "BOTTOMLEFT", 12, 10)
        previewBar:SetPoint("BOTTOMRIGHT", preview, "BOTTOMRIGHT", -12, 10)
        preview:SetScript("OnShow", function()
            previewBar:SetValues(0, 8, true)
            previewBar:SetValues(5, 8)
        end)
        return preview, 30
    end)

    page:heading(L["Takipçi görünümü"])
    page:slider(L["Ölçek (Scale)"], 0.7, 1.5, 0.05, function() return getIn("tracker", "scale") or 1 end, function(value)
        setIn("tracker", "scale", value)
    end, percent)
    page:slider(L["Şeffaflık (Alpha)"], 0.3, 1, 0.05, function() return getIn("tracker", "alpha") or 1 end, function(value)
        setIn("tracker", "alpha", value)
    end, percent)

    page:heading(L["Hedef kartı"])
    page:toggle(L["Aktif görevin hedef kartı"], function() return getIn("tracker", "objectiveCard") ~= false end,
        function(checked) setIn("tracker", "objectiveCard", checked) end)
    page:toggle(L["3B portreyi göster"], function() return getIn("tracker", "cardModel") ~= false end,
        function(checked) setIn("tracker", "cardModel", checked) end)
    page:choice({
        { key = "poster", label = L["Afiş (dikey, portreli)"] },
        { key = "wide", label = L["Geniş (yatay, portreli)"] },
        { key = "compact", label = L["Kompakt (simge + çubuk)"] },
        { key = "minimal", label = L["Minimal (tek satır + çubuk)"] },
    }, function() return getIn("tracker", "cardLayout") or "poster" end, function(key) setIn("tracker", "cardLayout", key) end,
        L["Kart tipi"])
    page:choice({
        { key = "parchment", label = L["Parşömen"] },
        { key = "dark", label = L["Koyu"] },
        { key = "arcane", label = L["Gizemli (mor)"] },
        { key = "forest", label = L["Orman (yeşil)"] },
        { key = "crimson", label = L["Kızıl"] },
    }, function() return getIn("tracker", "cardTheme") or "parchment" end, function(key) setIn("tracker", "cardTheme", key) end,
        L["Kart teması"])
    page:slider(L["Kart boyutu"], 0.7, 1.6, 0.05, function() return getIn("tracker", "cardScale") or 1 end, function(value)
        setIn("tracker", "cardScale", value)
    end, percent)
    page:slider(L["Portre yüksekliği"], 60, 160, 4, function() return getIn("tracker", "cardStage") or 92 end, function(value)
        setIn("tracker", "cardStage", value)
    end)
    page:choice({
        { key = "auto", label = L["Otomatik (ekran konumuna göre)"] },
        { key = "left", label = L["Takipçinin solunda"] },
        { key = "right", label = L["Takipçinin sağında"] },
    }, function() return getIn("tracker", "cardSide") or "auto" end, function(key) setIn("tracker", "cardSide", key) end,
        L["Kart konumu"])

    page:heading(L["RPG Modu"])
    page:toggle(L["RPG Modu"], function() return Settings:Get("rpgMode") == true end,
        function(checked) Settings:Set("rpgMode", checked) end,
        L["Seviye, koordinat ve mesafe gibi sayısal ipuçlarını gizler; yönlendirmeler daha anlatımsal ve keşfe dayalı olur."])
    page:text(L["Seviye, koordinat ve mesafe gibi sayısal ipuçlarını gizler; yönlendirmeler daha anlatımsal ve keşfe dayalı olur."])

    page:heading(L["Başlangıç rehberi"])
    page:button(L["Rehberi tekrar oynat"], 200, function()
        if QS.Onboarding then QS.Onboarding:Start(true) end
    end)
end

local function buildTracker(page)
    page:heading(L["Savaşta otomatik gizle/küçült"])
    page:choice({
        { key = "none", label = L["Kapalı (olduğu gibi kalsın)"] },
        { key = "hide", label = L["Savaşta gizle"] },
        { key = "collapse", label = L["Savaşta küçült (soluklaştır)"] },
    }, function() return Settings:Get("combatMode") or "none" end, function(key) Settings:Set("combatMode", key) end,
        L["Savaşta otomatik gizle/küçült"])
    page:text(L["Takipçi ve harita üstü öğeler gibi QuestScope çerçeveleri savaş başlayınca gizlenir veya küçülür; savaş bitince eski haline döner."])

    page:heading(L["Takipçi"])
    local function trackerToggle(label, key)
        page:toggle(label, function() return getIn("tracker", key) == true end, function(checked) setIn("tracker", key, checked) end)
    end
    trackerToggle(L["Bölgeye Göre Grupla"], "groupByZone")
    trackerToggle(L["Sadece Bu Bölgedekiler (hedefi veya teslimi dahil)"], "thisZoneOnly")
    trackerToggle(L["Tamamlananları Gizle"], "hideCompleted")
    trackerToggle(L["Yalnızca izlenen görevler"], "watchedOnly")
    trackerToggle(L["Kısayol satırını göster"], "showLegend")
    page:toggle(L["Zincir görevlerinde zaman çizgisi"], function() return getIn("tracker", "chainTimeline") ~= false end,
        function(checked) setIn("tracker", "chainTimeline", checked) end)
    trackerToggle(L["Kilitle / kilidi aç (sürükleme ve boyutlandırma)"], "locked")
    page:toggle(L["Blizzard takipçisini gizle"], function() return getIn("tracker", "hideBlizzard") == true end, function(checked)
        local tracker = QS:GetModule("Tracker")
        if tracker then
            tracker:SetBlizzardHidden(checked)
        else
            setIn("tracker", "hideBlizzard", checked)
        end
    end, L["Açıkken oyunun varsayılan takipçisi gizlenir ve yerine QuestScope takipçisi kullanılır. Kapatınca Blizzard takipçisi hemen geri gelir (Tracker modülü kapalıysa zaten görünür)."])
    page:text(L["Açıkken oyunun varsayılan takipçisi gizlenir ve yerine QuestScope takipçisi kullanılır. Kapatınca Blizzard takipçisi hemen geri gelir (Tracker modülü kapalıysa zaten görünür)."])
end

local function buildMap(page)
    page:heading(L["Harita Katmanları"])
    local function mapToggle(label, key)
        page:toggle(label, function() return getIn("mapCanvas", key) ~= false end, function(checked) setIn("mapCanvas", key, checked) end)
    end
    mapToggle(L["Dünya haritası katmanı"], "showWorld")
    mapToggle(L["Chronicle adım işareti (dünya haritası)"], "showChronicle")
    mapToggle(L["Mini harita katmanı"], "showMinimap")
    mapToggle(L["Hedef alan kaplamaları"], "showAreas")
    mapToggle(L["Alınabilir görev pinleri"], "showStarters")

    page:heading(L["Yönlendirme Oku"])
    local function arrowToggle(label, key)
        page:toggle(label, function() return getIn("waypoint", key) ~= false end, function(checked) setIn("waypoint", key, checked) end)
    end
    arrowToggle(L["Oku göster"], "shown")
    arrowToggle(L["İzlenen görevi otomatik izle"], "follow")
    arrowToggle(L["Hedefe varınca temizle"], "autoClear")
    page:toggle(L["Oku kilitle (sürüklemeyi kapat)"], function() return getIn("waypoint", "locked") == true end,
        function(checked) setIn("waypoint", "locked", checked) end)
    page:choice({
        { key = "yd", label = L["yarda"] },
        { key = "m", label = L["metre"] },
    }, function() return getIn("waypoint", "units") or "yd" end, function(key) setIn("waypoint", "units", key) end,
        L["Mesafe birimi"])

    page:heading(L["Chronicle Planlayıcı"])
    page:toggle(L["Rota için Shortest Path Forever kullan (yüklüyse)"], function() return getIn("chronicle", "useSPF") ~= false end,
        function(checked) setIn("chronicle", "useSPF", checked) end)
    page:toggle(L["SPF yoksa yönlendirme okunu kullan"], function() return getIn("chronicle", "autoArrow") ~= false end,
        function(checked) setIn("chronicle", "autoArrow", checked) end)

    page:heading(L["Zindan Kontrolü"])
    page:slider(L["Giriş uyarı mesafesi"], 50, 400, 10, function() return getIn("dungeonCheck", "radius") or 150 end,
        function(value) setIn("dungeonCheck", "radius", value) end, function(value) return format("%d yd", value) end)
end

local COMMANDS = {
    { "/qs", "ayar penceresini açar/kapatır" },
    { "/qs status", "modül durumlarını listeler" },
    { "/qs tracker", "görev takipçisini açar/kapatır, konumu sıfırlar, Blizzard takipçisini geri getirir" },
    { "/qs map", "harita katmanlarını açar/kapatır, görev kartı açar" },
    { "/qs arrow", "yönlendirme okunu yönetir" },
    { "/qs chronicle", "bölge planlayıcısını açar, yeniden planlar, SPF rotasını açar/kapatır" },
    { "/qs atlas", "görev zinciri tuvalini açar" },
    { "/qs npc", "NPC arama penceresini açar" },
    { "/qs dungeon", "zindan görev kontrolünü çalıştırır" },
    { "/qs controller", "oyun kolu desteğini ayarlar" },
    { "/qs guide", "başlangıç rehberini yeniden başlatır" },
    { "/qs locale en|tr", "arayüz dilini seçer" },
    { "/qs db", "veri katmanı durumu / zincir dizinini yeniden kurar" },
    { "/qs perf", "görev kuyruğu istatistikleri" },
}

local function buildProfile(page)
    page:heading(L["Dil"])
    page:choice({
        { key = "enUS", label = "English" },
        { key = "trTR", label = "Türkçe" },
    }, function() return QS.localeCode end, function(key)
        QS.db.settings.locale = key
        QS:Print(L["Dil kaydedildi: %s. Uygulamak için /reload yazın."], key)
    end, L["Dil"])

    page:heading(L["Oyun kolu"])
    page:toggle(L["Oyun kolu desteği"], function() return getIn("controller", "enabled") ~= false end, function(checked)
        setIn("controller", "enabled", checked)
        if QS.Controller then QS.Controller:Refresh() end
    end)
    page:toggle(L["Pencere açıkken GamePad imleci"], function() return getIn("controller", "cursor") ~= false end, function(checked)
        setIn("controller", "cursor", checked)
        if QS.Controller then QS.Controller:Refresh() end
    end)

    page:heading(L["Ana pencere"])
    page:toggle(L["Mini harita düğmesini göster"], function() return getIn("hub", "showMinimapButton") ~= false end,
        function(checked) setIn("hub", "showMinimapButton", checked) end)

    page:heading(L["Profil"])
    page:button(L["Tüm ayarları sıfırla"], 200, function()
        QS:ResetDB()
        Settings:Refresh()
        QS:Print(L["Tüm ayarlar varsayılana döndürüldü."])
    end)

    page:heading(L["Komutlar (/qs veya /questscope):"])
    for _, entry in ipairs(COMMANDS) do
        page:text("|cffffd100" .. entry[1] .. "|r  " .. L[entry[2]])
    end
    page:text("QuestScope v" .. QS.version)
end

-- Sol listenin grupları ve sayfaları
local GROUP_DEFS = {
    {
        id = "modules", title = L["Modüller"], pages = {
            { key = "features", label = L["Özellikler (Features)"], desc = L["Her modülü bağımsız olarak açıp kapatabilirsiniz. Kapalı modüller hiç çalışmaz ve kaynak harcamaz."], build = buildFeatures },
        },
    },
    {
        id = "settings", title = L["Ayarlar"], pages = {
            { key = "appearance", label = L["Görünüm & Stil"], desc = L["Pencere stili, takipçi ölçeği ve RPG modu."], build = buildAppearance },
            { key = "tracker", label = L["Takipçi & Savaş"], desc = L["Savaş davranışı ve takipçi seçenekleri."], build = buildTracker },
            { key = "map", label = L["Harita & Rota"], desc = L["Harita katmanları, yönlendirme oku, Chronicle ve zindan uyarısı."], build = buildMap },
        },
    },
    {
        id = "help", title = L["Yardım"], pages = {
            { key = "profile", label = L["Profil & Yardım"], desc = L["Dil, oyun kolu, sıfırlama ve komutlar."], build = buildProfile },
        },
    },
}

---------------------------------------------------------------------------
-- Pencere
---------------------------------------------------------------------------
local frame
local navButtons, navGroups = {}, {}
local currentPage, searchActive, lastPage
local pageList = {}

local function contentWidth()
    return WINDOW_WIDTH - CONTENT_LEFT - CONTENT_RIGHT - 8 - 20 - 4
end

local function collapsedGroups()
    local settings = QS.db and QS.db.settings
    if not settings then return {} end
    if type(settings.collapsedGroups) ~= "table" then settings.collapsedGroups = {} end
    return settings.collapsedGroups
end

local function layoutNavigation()
    local nav = frame.nav
    local child, y = nav.scroll.child, 0
    for _, entry in ipairs(navGroups) do
        local collapsed = collapsedGroups()[entry.id] == true
        local header = entry.header
        header:ClearAllPoints()
        header:SetPoint("TOPLEFT", child, "TOPLEFT", 0, -y)
        if not Atlas(header.toggle, collapsed and "common-button-list-plus" or "common-button-list-minus", true) then
            header.toggle:SetTexture(collapsed and "Interface\\Buttons\\UI-PlusButton-Up" or "Interface\\Buttons\\UI-MinusButton-Up")
            header.toggle:SetSize(14, 14)
        end
        local top = y
        y = y + 32
        local bottom = top + 30
        for _, button in ipairs(entry.buttons) do
            button:ClearAllPoints()
            if collapsed then
                button:Hide()
            else
                button:SetPoint("TOPLEFT", child, "TOPLEFT", 0, -y)
                button:Show()
                bottom = y + 21
                y = y + 22
            end
        end
        header.highlight:SetSize(NAV_WIDTH, max(1, bottom - top))
        y = y + 6
    end
    child:SetHeight(max(1, y))
    nav.scroll:Update()
end

local function updateNavigation()
    for pageKey, button in pairs(navButtons) do
        local active = pageKey == currentPage and not searchActive
        if active then
            if not Atlas(button.texture, "Options_List_Active", true) then
                button.texture:SetAllPoints()
                button.texture:SetColorTexture(GOLD[1], GOLD[2], GOLD[3], 0.18)
            end
            button.texture:Show()
            button.label:SetTextColor(1, 1, 1)
        else
            button.texture:Hide()
            button.label:SetTextColor(GOLD[1], GOLD[2], GOLD[3])
        end
    end
end

-- Bir sayfanın paneli: ilk açılışta spec'lerden satırları kurar ve dizer.
local function getPanel(pageKey)
    local panel = view.panels[pageKey]
    if panel then return panel end
    panel = CreateFrame("Frame", nil, frame.content.body)
    panel:SetAllPoints()
    panel:Hide()
    panel.scroll = CreateScroll(panel)
    local width = contentWidth()
    panel.scroll.child:SetWidth(width)
    local page = view.pageDefs[pageKey]
    local frames, first = {}, true
    for _, spec in ipairs(page.specs) do
        if spec.kind == "section" then
            frames[#frames + 1] = CreateSectionHeader(panel.scroll.child, spec.title, width, first)
        elseif spec.kind == "text" then
            frames[#frames + 1] = CreateTextRow(panel.scroll.child, spec.text, width)
        elseif spec.kind == "custom" then
            local holder = CreateFrame("Frame", nil, panel.scroll.child)
            holder:SetSize(width, spec.height)
            local built, left = spec.build(holder, width)
            if built then built:SetPoint("TOPLEFT", holder, "TOPLEFT", left or 30, -6) end
            frames[#frames + 1] = holder
        else
            frames[#frames + 1] = CreateRow(panel.scroll.child, spec, width, nil)
        end
        first = false
    end
    local y = Stack(panel.scroll.child, frames, 0)
    panel.scroll.child:SetHeight(max(1, y + 16))
    panel.scroll:Update()
    view.panels[pageKey] = panel
    return panel
end

local function showPage(pageKey)
    local page = view.pageDefs[pageKey]
    if not page then return end
    searchActive = false
    CloseMenu()
    for _, panel in pairs(view.panels) do panel:Hide() end
    if view.searchPanel then view.searchPanel:Hide() end
    currentPage, lastPage = pageKey, pageKey
    local panel = getPanel(pageKey)
    panel:Show()
    panel.scroll:ScrollTo(0)
    frame.content.title:SetText(page.title)
    frame.content.description:SetText(page.desc or "")
    updateNavigation()
    if QS.db then QS.db.settings.lastTab = pageKey end
end

-- Arama: etiketi eşleşen satırları (toggle/liste/kaydırıcı/düğme) sayfalar yerine listeler.
local function showSearch(text)
    searchActive = true
    CloseMenu()
    for _, panel in pairs(view.panels) do panel:Hide() end
    if not view.searchPanel then
        local panel = CreateFrame("Frame", nil, frame.content.body)
        panel:SetAllPoints()
        panel.scroll = CreateScroll(panel)
        panel.scroll.child:SetWidth(contentWidth())
        panel.empty = FontString(panel, "GameFontDisable")
        panel.empty:SetPoint("TOPLEFT", panel, "TOPLEFT", 30, -20)
        panel.empty:SetText(L["Eşleşen ayar yok."])
        panel.cache = {}
        view.searchPanel = panel
    end
    local panel = view.searchPanel
    local needle = lower(text)
    local width = contentWidth()
    for _, row in pairs(panel.cache) do row:Hide() end
    local frames = {}
    for _, group in ipairs(GROUP_DEFS) do
        for _, def in ipairs(group.pages) do
            local page = view.pageDefs[def.key]
            for _, spec in ipairs(page.specs) do
                if (spec.kind == "toggle" or spec.kind == "dropdown" or spec.kind == "slider" or spec.kind == "button")
                    and spec.label and spec.label ~= "" and lower(spec.label):find(needle, 1, true) then
                    local row = panel.cache[spec]
                    if not row then
                        local crumb = page.title .. (spec.section and ("  |cff9d9d9d>|r  " .. spec.section) or "")
                        row = CreateRow(panel.scroll.child, spec, width, crumb)
                        panel.cache[spec] = row
                    end
                    frames[#frames + 1] = row
                end
            end
        end
    end
    local y = Stack(panel.scroll.child, frames, 0)
    panel.scroll.child:SetHeight(max(1, y + 16))
    panel.empty:SetShown(#frames == 0)
    panel:Show()
    panel.scroll:ScrollTo(0)
    frame.content.title:SetText(L["Arama sonuçları"])
    frame.content.description:SetText("")
    updateNavigation()
end

local function savePosition(self)
    local point, _, relPoint, x, y = self:GetPoint()
    if QS.db and point then
        QS.db.settings.windowPos = { point = point, relPoint = relPoint, x = x, y = y }
    end
end

local function buildBrand(parent)
    local brand = CreateFrame("Frame", nil, parent)
    brand:SetSize(NAV_WIDTH, 44)
    brand:SetPoint("TOPLEFT", parent, "TOPLEFT", NAV_LEFT, -20)
    brand.plaque = brand:CreateTexture(nil, "BORDER")
    brand.plaque:SetAllPoints()
    if not Atlas(brand.plaque, "Options_CategoryHeader_1", false) then
        brand.plaque:SetColorTexture(0.25, 0.18, 0.06, 0.8)
    end
    brand.name = FontString(brand, "GameFontNormalHuge", "CENTER")
    brand.name:SetPoint("CENTER", brand, "CENTER", -6, 1)
    brand.name:SetText("QuestScope")
    if QS.Brand then
        local badge = QS.Brand.Badge(brand)
        badge:SetPoint("RIGHT", brand, "RIGHT", -8, 0)
    end
    return brand
end

local function buildNavigation()
    local nav = frame.nav
    local scroll = CreateScroll(nav)
    scroll:SetScript("OnMouseWheel", function(self, delta) self:ScrollTo((self:GetVerticalScroll() or 0) - delta * 44) end)
    scroll:SetPoint("BOTTOMRIGHT", nav, "BOTTOMRIGHT", 0, 0)
    scroll.child:SetWidth(NAV_WIDTH)
    nav.scroll = scroll
    local child = scroll.child
    for groupIndex, group in ipairs(GROUP_DEFS) do
        local header = CreateFrame("Button", nil, child)
        header:SetSize(NAV_WIDTH, 30)
        header.background = header:CreateTexture(nil, "ARTWORK")
        header.background:SetPoint("TOPLEFT")
        if not Atlas(header.background, "Options_CategoryHeader_" .. ((groupIndex - 1) % 3 + 1), true) then
            header.background:SetAllPoints()
            header.background:SetColorTexture(0.25, 0.18, 0.06, 0.8)
        end
        header.toggle = header:CreateTexture(nil, "OVERLAY")
        header.toggle:SetPoint("RIGHT", header, "RIGHT", -12, -1)
        header.label = FontString(header, "GameFontHighlightMedium")
        header.label:SetPoint("LEFT", header, "LEFT", 20, -1)
        header.label:SetPoint("RIGHT", header, "RIGHT", -34, -1)
        if header.label.SetWordWrap then header.label:SetWordWrap(false) end
        header.label:SetText(group.title)
        header.highlight = header:CreateTexture(nil, "HIGHLIGHT")
        header.highlight:SetPoint("TOPLEFT", header, "TOPLEFT", 0, 0)
        header.highlight:SetSize(NAV_WIDTH, 30)
        header.highlight:SetColorTexture(1, 0.9, 0.6, 0.06)
        header:SetScript("OnClick", function()
            local groups = collapsedGroups()
            groups[group.id] = (not groups[group.id]) or nil
            layoutNavigation()
        end)
        local entry = { id = group.id, header = header, buttons = {} }
        for _, def in ipairs(group.pages) do
            local button = CreateFrame("Button", nil, child)
            button:SetSize(NAV_WIDTH, 21)
            button.texture = button:CreateTexture(nil, "BACKGROUND")
            button.texture:SetPoint("CENTER")
            button.texture:Hide()
            button.label = FontString(button, "GameFontNormal")
            button.label:SetPoint("LEFT", button, "LEFT", 36, 1)
            button.label:SetText(def.label)
            button.pageKey = def.key
            button:SetScript("OnClick", function() showPage(def.key) end)
            button:SetScript("OnEnter", function(self)
                if currentPage ~= self.pageKey or searchActive then
                    if not Atlas(self.texture, "Options_List_Hover", true) then
                        self.texture:SetAllPoints()
                        self.texture:SetColorTexture(1, 1, 1, 0.08)
                    end
                    self.texture:Show()
                end
            end)
            button:SetScript("OnLeave", function(self)
                if currentPage ~= self.pageKey or searchActive then self.texture:Hide() end
            end)
            navButtons[def.key] = button
            entry.buttons[#entry.buttons + 1] = button
        end
        navGroups[#navGroups + 1] = entry
    end
    layoutNavigation()
end

local function build()
    -- Sayfa tarifleri (satırlar sayfa açılınca kurulur)
    for _, group in ipairs(GROUP_DEFS) do
        for _, def in ipairs(group.pages) do
            local page = NewPage(def)
            page.desc = def.desc
            def.build(page)
            view.pageDefs[def.key] = page
            pageList[#pageList + 1] = def.key
        end
    end

    local native
    frame, native = TryCreateFrame("Frame", FRAME_NAME, UIParent, "SettingsFrameTemplate")
    if not native then
        frame = TryCreateFrame("Frame", FRAME_NAME, UIParent, "BasicFrameTemplateWithInset")
    end
    frame:SetSize(WINDOW_WIDTH, WINDOW_HEIGHT)
    frame:SetFrameStrata("HIGH")
    frame:SetToplevel(true)
    frame:SetMovable(true)
    frame:SetClampedToScreen(true)
    frame:EnableMouse(true)
    frame:Hide()

    local pos = Settings:Get("windowPos")
    frame:ClearAllPoints()
    if type(pos) == "table" and pos.point then
        frame:SetPoint(pos.point, UIParent, pos.relPoint or pos.point, pos.x or 0, pos.y or 0)
    else
        frame:SetPoint("CENTER")
    end
    tinsert(UISpecialFrames, FRAME_NAME)

    -- Şeffaf şablon zemininin altında opak dolgu: dünyadaki isimler ve efektler görünmesin.
    local backdropHost = rawget(frame, "Bg") or frame
    frame.solidFill = backdropHost:CreateTexture(nil, "BACKGROUND", nil, -8)
    if backdropHost == frame then
        frame.solidFill:SetPoint("TOPLEFT", frame, "TOPLEFT", 7, -18)
        frame.solidFill:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -3, 3)
    else
        frame.solidFill:SetAllPoints(backdropHost)
    end
    frame.solidFill:SetColorTexture(0.045, 0.04, 0.035, 1)

    local nineSlice = rawget(frame, "NineSlice")
    local titleRegion = type(nineSlice) == "table" and rawget(nineSlice, "Text") or rawget(frame, "TitleText")
    if not titleRegion then
        titleRegion = FontString(frame, "GameFontNormal", "CENTER")
        titleRegion:SetPoint("TOP", frame, "TOP", 0, -5)
    end
    titleRegion:SetText("QuestScope - " .. L["Ayarlar"] .. "  |cff9d9d9dv" .. tostring(QS.version or "dev") .. "|r")
    frame.titleText = titleRegion
    if not rawget(frame, "ClosePanelButton") and not rawget(frame, "CloseButton") then
        local close = TryCreateFrame("Button", nil, frame, "UIPanelCloseButton")
        close:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
        close:SetScript("OnClick", function() frame:Hide() end)
    end

    local dragger = CreateFrame("Frame", nil, frame)
    dragger:SetPoint("TOPLEFT", frame, "TOPLEFT", 40, 0)
    dragger:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -40, 0)
    dragger:SetHeight(22)
    dragger:EnableMouse(true)
    dragger:RegisterForDrag("LeftButton")
    dragger:SetScript("OnDragStart", function() frame:StartMoving() end)
    dragger:SetScript("OnDragStop", function()
        frame:StopMovingOrSizing()
        savePosition(frame)
    end)

    buildBrand(frame)

    local search = SearchBox(frame, L["Ayarlarda ara"], function(self)
        local text = tostring(self:GetText() or "")
        if text:match("%S") then
            showSearch(text)
        elseif searchActive then
            showPage(lastPage or pageList[1])
        end
    end)
    search:SetSize(WINDOW_WIDTH - CONTENT_LEFT - CONTENT_RIGHT - 20, 26)
    search:SetPoint("TOPLEFT", frame, "TOPLEFT", CONTENT_LEFT + 10, -34)
    frame.search = search

    local nav = CreateFrame("Frame", nil, frame)
    nav:SetPoint("TOPLEFT", frame, "TOPLEFT", NAV_LEFT, -CONTENT_TOP)
    nav:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", NAV_LEFT, CONTENT_BOTTOM + 1)
    nav:SetWidth(NAV_WIDTH)
    frame.nav = nav

    local content = CreateFrame("Frame", nil, frame)
    content:SetPoint("TOPLEFT", frame, "TOPLEFT", CONTENT_LEFT, -CONTENT_TOP)
    content:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -CONTENT_RIGHT, CONTENT_BOTTOM)
    -- Liste/içerik ayırıcısını çizen iç çerçeve sanatı (yoksa düz koyu zemin)
    frame.innerFrame = frame:CreateTexture(nil, "OVERLAY", nil, 2)
    frame.innerFrame:SetPoint("TOPLEFT", frame, "TOPLEFT", 17, -64)
    if not Atlas(frame.innerFrame, "Options_InnerFrame", true) then
        frame.innerFrame:Hide()
        content.inner = content:CreateTexture(nil, "BACKGROUND")
        content.inner:SetAllPoints()
        content.inner:SetColorTexture(0, 0, 0, 0.25)
    else
        local artHeight = tonumber(frame.innerFrame:GetHeight()) or 0
        if artHeight > 0 then frame.innerFrame:SetHeight(artHeight + NATIVE_CONTENT_BOTTOM - CONTENT_BOTTOM) end
    end
    frame.content = content

    content.title = FontString(content, "GameFontHighlightHuge")
    content.title:SetPoint("TOPLEFT", content, "TOPLEFT", 20, -14)
    content.description = FontString(content, "GameFontHighlightSmall")
    content.description:SetPoint("TOPLEFT", content.title, "BOTTOMLEFT", 0, -6)
    content.description:SetWidth(WINDOW_WIDTH - CONTENT_LEFT - CONTENT_RIGHT - 60)
    content.description:SetTextColor(0.75, 0.75, 0.75)
    content.body = CreateFrame("Frame", nil, content)
    content.body:SetPoint("TOPLEFT", content, "TOPLEFT", 4, -62)
    content.body:SetPoint("BOTTOMRIGHT", content, "BOTTOMRIGHT", -4, 6)

    frame:SetScript("OnShow", function() Settings:Refresh() end)
    frame:SetScript("OnHide", function() CloseMenu() end)

    buildNavigation()
    local wanted = Settings:Get("lastTab")
    showPage(view.pageDefs[wanted] and wanted or pageList[1])
    UI.RegisterWindow(frame)
end

function Settings:Refresh()
    if not frame then return end
    for _, row in ipairs(allRows) do row:Refresh() end
end

function Settings:Open()
    if not QS.db then
        QS:Print(L["Veritabanı henüz hazır değil."])
        return
    end
    if not frame then build() end
    frame:Show()
    frame:Raise()
end

function Settings:Close()
    if frame then frame:Hide() end
end

function Settings:Toggle()
    if frame and frame:IsShown() then
        frame:Hide()
    else
        self:Open()
    end
end

function Settings:IsOpen()
    return frame ~= nil and frame:IsShown()
end

-- /qs enable|disable ile değişen modül durumlarını açık pencereye yansıtır.
function Settings:OnModuleToggled()
    if frame and frame:IsShown() then self:Refresh() end
end

QS.Events:Subscribe("QS_MODULE_TOGGLED", Settings, "OnModuleToggled")
