local addonName, QS = ...

local type, pairs, pcall, error, tostring = type, pairs, pcall, error, tostring
local tremove = table.remove
local strsub = string.sub
local geterrorhandler = geterrorhandler

--[[
    Merkezi olay yöneticisi.

    Blizzard olayları:
        QS.Events:Subscribe("QUEST_LOG_UPDATE", owner, handler)
    Dahili mesajlar ("QS_" ile başlar, çerçeveye kaydedilmez):
        QS.Events:Subscribe("QS_READY", owner, handler)
        QS.Events:Send("QS_READY", ...)

    handler: fonksiyon, `owner` üzerindeki yöntem adı (string) veya nil
    (nil ise owner[event] yöntemi kullanılır). Çağrı biçimi:
        handler(owner, event, ...)
]]

local Events = {}
QS.Events = Events

local MESSAGE_PREFIX = "QS_"

-- registry[event] = { n = girdi sayısı, live = canlı abone sayısı, depth = iç içe dağıtım derinliği,
--                     dirty = silinmiş girdi var mı, [1..n] = { owner, handler, dead } }
local registry = {}

local stats = { dispatched = 0, errors = 0 }

local frame = CreateFrame("Frame")

local function isMessage(event)
    return strsub(event, 1, #MESSAGE_PREFIX) == MESSAGE_PREFIX
end

local function reportError(err)
    stats.errors = stats.errors + 1
    geterrorhandler()(err)
end

local function compact(list)
    local write = 0
    local n = list.n
    for read = 1, n do
        local entry = list[read]
        if not entry.dead then
            write = write + 1
            list[write] = entry
        end
    end
    for i = write + 1, n do
        list[i] = nil
    end
    list.n = write
    list.dirty = false
end

local function dispatch(event, ...)
    local list = registry[event]
    if not list or list.live == 0 then return end

    stats.dispatched = stats.dispatched + 1

    local count = list.n -- dağıtım sırasında eklenen aboneler bu turda çağrılmaz
    list.depth = list.depth + 1
    for i = 1, count do
        local entry = list[i]
        if not entry.dead then
            local owner = entry.owner
            local handler = entry.handler
            if type(handler) == "string" then
                handler = owner[handler]
            end
            if type(handler) == "function" then
                local ok, err = pcall(handler, owner, event, ...)
                if not ok then reportError(err) end
            end
        end
    end
    list.depth = list.depth - 1

    if list.depth == 0 and list.dirty then
        compact(list)
    end
end

frame:SetScript("OnEvent", function(_, event, ...)
    dispatch(event, ...)
end)

local function findEntry(list, owner)
    for i = 1, list.n do
        local entry = list[i]
        if entry.owner == owner then
            return entry
        end
    end
    return nil
end

-- Abone olur. Başarılıysa true, olay istemci tarafından tanınmıyorsa false döner.
function Events:Subscribe(event, owner, handler)
    if type(event) ~= "string" or owner == nil then
        error("Kullanım: Events:Subscribe(olay, sahip[, yöntem])", 2)
    end
    if handler == nil then
        handler = event
    end
    if type(handler) == "string" then
        if type(owner) ~= "table" or type(owner[handler]) ~= "function" then
            error(("Events:Subscribe: '%s' için sahip üzerinde '%s' yöntemi bulunamadı"):format(event, handler), 2)
        end
    elseif type(handler) ~= "function" then
        error("Events:Subscribe: yöntem bir fonksiyon veya yöntem adı olmalıdır", 2)
    end

    local list = registry[event]
    if not list then
        list = { n = 0, live = 0, depth = 0, dirty = false }
        registry[event] = list
    end

    local entry = findEntry(list, owner)
    if entry then
        entry.handler = handler
        if entry.dead then
            entry.dead = false
            list.live = list.live + 1
        end
        return true
    end

    if list.live == 0 and not isMessage(event) then
        local ok = pcall(frame.RegisterEvent, frame, event)
        if not ok then
            return false
        end
    end

    list.n = list.n + 1
    list[list.n] = { owner = owner, handler = handler, dead = false }
    list.live = list.live + 1
    return true
end

function Events:Unsubscribe(event, owner)
    local list = registry[event]
    if not list then return false end

    for i = 1, list.n do
        local entry = list[i]
        if entry.owner == owner and not entry.dead then
            list.live = list.live - 1
            if list.depth > 0 then
                entry.dead = true
                list.dirty = true
            else
                tremove(list, i)
                list.n = list.n - 1
            end
            if list.live == 0 and not isMessage(event) then
                frame:UnregisterEvent(event)
            end
            return true
        end
    end
    return false
end

-- Bir sahibin tüm aboneliklerini kaldırır; kaldırılan abonelik sayısını döndürür.
function Events:UnsubscribeAll(owner)
    local removed = 0
    for event in pairs(registry) do
        if self:Unsubscribe(event, owner) then
            removed = removed + 1
        end
    end
    return removed
end

function Events:IsSubscribed(event, owner)
    local list = registry[event]
    if not list then return false end
    local entry = findEntry(list, owner)
    return entry ~= nil and not entry.dead
end

function Events:HasSubscribers(event)
    local list = registry[event]
    return list ~= nil and list.live > 0
end

-- Dahili mesaj gönderir. Blizzard olaylarının taklit edilmemesi için "QS_" öneki zorunludur.
function Events:Send(message, ...)
    if type(message) ~= "string" or not isMessage(message) then
        error(("Events:Send: mesaj adı '%s' ile başlamalıdır"):format(MESSAGE_PREFIX), 2)
    end
    dispatch(message, ...)
end

function Events:GetStats()
    local subscribed = 0
    for _, list in pairs(registry) do
        subscribed = subscribed + list.live
    end
    return { dispatched = stats.dispatched, errors = stats.errors, subscriptions = subscribed }
end
