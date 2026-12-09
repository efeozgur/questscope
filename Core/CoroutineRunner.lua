local addonName, QS = ...

local type, pcall, error, tostring, select, unpack = type, pcall, error, tostring, select, unpack
local format = string.format
local coCreate, coResume, coYield, coStatus, coRunning =
    coroutine.create, coroutine.resume, coroutine.yield, coroutine.status, coroutine.running
local debugprofilestop = debugprofilestop
local geterrorhandler = geterrorhandler

--[[
    FIFO coroutine görev kuyruğu.

    Kullanım:
        QS.Runner:Enqueue(function(a, b)
            for i = 1, 10000 do
                -- ... iş ...
                QS.Runner.Checkpoint()   -- bütçe dolduysa yield eder, sonraki karede devam eder
            end
            return sonuc
        end, { name = "ornek", onDone = function(sonuc) end, onError = function(err) end }, arg1, arg2)

    Kurallar:
      * Kare başına bütçe 0.45 ms'dir. Coroutine'ler zorla kesilemez; görev, bütçeyi
        denetlemek için düzenli aralıklarla Runner.Checkpoint() çağırmalıdır.
      * Sıra katı FIFO'dur: baştaki görev bitmeden sonrakine geçilmez. Bir görev yield
        ederse o karenin işi biter ve aynı görev sonraki karede kaldığı yerden sürer.
      * Checkpoint/Yield, görev içinde pcall/metamethod sınırı ARKASINDA çağrılmamalıdır
        (Lua 5.1 bu sınırlar boyunca yield edemez).
]]

local BUDGET_MS = 0.45

local Runner = { BUDGET_MS = BUDGET_MS }
QS.Runner = Runner

local queue = {}
local head, tail = 1, 0
local pending = 0
local current = nil      -- şu an resume edilen görev
local frameStart = 0     -- bu karedeki işin başlangıç zamanı (ms)

local stats = {
    completed = 0,
    failed = 0,
    cancelled = 0,
    frames = 0,
    totalMs = 0,
    maxFrameMs = 0,
    overruns = 0,
}

local frame = CreateFrame("Frame")
frame:Hide() -- gizli çerçevede OnUpdate çalışmaz; kuyruk boşken maliyet sıfırdır

---------------------------------------------------------------------------
-- Genel API
---------------------------------------------------------------------------

-- Görev kuyruğa eklenir ve görev tutamacı (tablo) döndürülür.
-- opts: { name = string, onDone = function(...), onError = function(err, task) }
-- Ek argümanlar göreve ilk çalıştırmada parametre olarak geçirilir.
function Runner:Enqueue(func, opts, ...)
    if type(func) ~= "function" then
        error("Kullanım: Runner:Enqueue(fonksiyon[, seçenekler[, ...]])", 2)
    end
    opts = opts or {}

    local task = {
        co = coCreate(func),
        name = opts.name or "görev",
        budget = tonumber(opts.budget), -- isteğe bağlı: bu görev için kare başına ms (varsayılan BUDGET_MS)
        onDone = opts.onDone,
        onError = opts.onError,
        args = { n = select("#", ...), ... },
        started = false,
        cancelled = false,
        done = false,
        resumes = 0,
        elapsedMs = 0,
    }

    tail = tail + 1
    queue[tail] = task
    pending = pending + 1
    frame:Show()
    return task
end

-- Bekleyen veya çalışan bir görevi iptal eder.
function Runner:Cancel(task)
    if type(task) ~= "table" or task.done or task.cancelled then
        return false
    end
    task.cancelled = true
    pending = pending - 1
    stats.cancelled = stats.cancelled + 1
    return true
end

-- Tüm görevleri iptal eder (kuyruk, sonraki karede temizlenir).
function Runner:Wipe()
    for i = head, tail do
        local task = queue[i]
        if task then
            self:Cancel(task)
        end
    end
end

-- Görev içinde çağrılır: kare bütçesi dolduysa yield eder, true döndürür.
function Runner.Checkpoint()
    if current and (debugprofilestop() - frameStart) >= (current.budget or BUDGET_MS) and coRunning() == current.co then
        coYield()
        return true
    end
    return false
end

-- Görev içinde çağrılır: bütçeye bakmadan karenin geri kalanını devreder.
function Runner.Yield()
    if current and coRunning() == current.co then
        coYield()
        return true
    end
    return false
end

function Runner:IsIdle()
    return pending == 0
end

function Runner:GetPendingCount()
    return pending
end

function Runner:GetStats()
    return {
        pending = pending,
        completed = stats.completed,
        failed = stats.failed,
        cancelled = stats.cancelled,
        frames = stats.frames,
        totalMs = stats.totalMs,
        maxFrameMs = stats.maxFrameMs,
        overruns = stats.overruns,
        lastFail = stats.lastFail,
    }
end

---------------------------------------------------------------------------
-- İç işleyiş
---------------------------------------------------------------------------
local function safeCall(func, ...)
    local ok, err = pcall(func, ...)
    if not ok then
        geterrorhandler()(err)
    end
end

-- resume sonucunu işler. Görev bittiyse (başarıyla veya hatayla) true döndürür.
local function settle(task, ok, ...)
    if not ok then
        task.done = true
        if not task.cancelled then
            pending = pending - 1
            stats.failed = stats.failed + 1
            local err = ...
            -- scriptErrors kapalıyken de görünsün: hata sohbete yazılır
            stats.lastFail = tostring(task.name) .. ": " .. tostring(err)
            if QS.Print then QS:Print("Görev '%s' başarısız: %s", tostring(task.name), tostring(err)) end
            if task.onError then
                safeCall(task.onError, err, task)
            else
                geterrorhandler()(format("QuestScope görevi '%s' başarısız oldu: %s", task.name, tostring(err)))
            end
        end
        return true
    end

    if coStatus(task.co) == "dead" then
        task.done = true
        if not task.cancelled then
            pending = pending - 1
            stats.completed = stats.completed + 1
            if task.onDone then
                safeCall(task.onDone, ...)
            end
        end
        return true
    end

    return false -- yield etti
end

local function resumeTask(task)
    task.resumes = task.resumes + 1
    if not task.started then
        task.started = true
        local args = task.args
        task.args = nil
        return coResume(task.co, unpack(args, 1, args.n))
    end
    return coResume(task.co)
end

local function pop()
    queue[head] = nil
    head = head + 1
    if head > tail then
        head, tail = 1, 0
    end
end

frame:SetScript("OnUpdate", function()
    frameStart = debugprofilestop()
    local resumedAny = false

    while head <= tail do
        local task = queue[head]

        if task.cancelled then
            pop()
        else
            -- İlk resume her zaman yapılır (ilerleme garantisi); sonrakiler bütçeye tabidir.
            if resumedAny and (debugprofilestop() - frameStart) >= (task.budget or BUDGET_MS) then
                break
            end
            resumedAny = true

            current = task
            local startedAt = debugprofilestop()
            local finished = settle(task, resumeTask(task))
            task.elapsedMs = task.elapsedMs + (debugprofilestop() - startedAt)
            current = nil

            if finished or task.cancelled then
                pop()
            else
                -- Görev yield etti: kare biter, aynı görev sonraki karede devam eder.
                break
            end
        end
    end

    local frameMs = debugprofilestop() - frameStart
    stats.frames = stats.frames + 1
    stats.totalMs = stats.totalMs + frameMs
    if frameMs > stats.maxFrameMs then
        stats.maxFrameMs = frameMs
    end
    if frameMs > (queue[head] and queue[head].budget or BUDGET_MS) + 1 then
        stats.overruns = stats.overruns + 1
    end

    if head > tail then
        frame:Hide()
    end
end)
