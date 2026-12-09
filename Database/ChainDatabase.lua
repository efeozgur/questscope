local addonName, QS = ...

local type, pairs, ipairs, pcall, next, tostring = type, pairs, ipairs, pcall, next, tostring
local sort, wipe = table.sort, wipe
local GetTime = GetTime
local UnitLevel = UnitLevel

local Adapter = QS.QuestieAdapter
local Runner = QS.Runner
local Events = QS.Events
local EMPTY = Adapter.EMPTY

--[[
    Görev zinciri dizini ve erişilebilirlik önbelleği.

    Yapı (QuestieAdapter'dan çalışma anında kurulur, hiçbir statik veri yoktur):
      nodes[questID]  = { id, preGroup, preSingle, parent, nextQuest, children, exclusive, nextFrom,
                          pred, succ, depth, level, maxLevel, races, classes, chain, state }
      chains[chainID] = { id, members (derinlik, kimlik sırasıyla), roots, size, minLevel, maxLevel }
      chainOf[questID] = chainID

    Zincir = önkoşul / sonraki / üst-alt bağlantılarıyla birbirine bağlı en az 2 görevlik bileşen.

    Tüm ağır döngüler CoroutineRunner görevleridir (kare başına 0.45 ms). Görev durumları:
      completed    tamamlandı                  active       görev günlüğünde
      available    şu an alınabilir            levelLocked  önkoşullar tamam, seviye yetersiz
      locked       önkoşul eksik               unavailable  ırk/sınıf/azami seviye/özel (exclusive) nedeniyle erişilemez

    Dahili mesajlar:
      QS_CHAINDB_INDEXED (stats)   yapı dizini kuruldu
      QS_CHAINDB_UPDATED           erişilebilirlik önbelleği güncellendi
]]

local ChainDB = {}
QS.ChainDB = ChainDB

local CHECK_EVERY = 16

local state = {
    nodes = nil,
    chains = nil,
    chainOf = nil,
    exclusiveOf = nil,   -- görev -> onu "exclusive" sayan düğümler
    tracked = nil,       -- tamamlanma durumu izlenen tüm görev kimlikleri
    indexed = false,
    evaluated = false,
    completed = {},
    active = {},
    activeKnown = false,
    level = 0,
    summaries = {},
    dirty = {},
    flushPending = false,
    accessibleList = nil,
    stats = { scanned = 0, nodes = 0, chains = 0, buildMs = 0, buildFrames = 0, builtAt = 0 },
}

local buildTask, evalTask, flushTask

local checkpoint = Runner.Checkpoint
local ticks = 0
local function step()
    ticks = ticks + 1
    if ticks >= CHECK_EVERY then
        ticks = 0
        checkpoint()
    end
end

---------------------------------------------------------------------------
-- Yapı dizini (coroutine görevi)
---------------------------------------------------------------------------
local function find(uf, x)
    local root = x
    while uf[root] ~= root do
        root = uf[root]
    end
    while uf[x] ~= root do
        local nextX = uf[x]
        uf[x] = root
        x = nextX
    end
    return root
end

-- Veritabanında düğümü olmayan (var olmayan) görev kimliklerini listeden ayıklar.
local function filterKnown(list, nodes)
    if list == EMPTY then return EMPTY end
    local kept
    for i = 1, #list do
        if nodes[list[i]] then
            if kept then kept[#kept + 1] = list[i] end
        elseif not kept then
            kept = {}
            for j = 1, i - 1 do kept[j] = list[j] end
        end
    end
    if not kept then return list end
    if #kept == 0 then return EMPTY end
    return kept
end

local function buildIndex()
    local ids = Adapter:GetAllQuestIDs()
    if not ids then return nil end

    local nodes, uf = {}, {}
    local refSeen, tracked = {}, {}
    local total = #ids

    local function reference(id)
        if type(id) == "number" and not refSeen[id] then
            refSeen[id] = true
            tracked[#tracked + 1] = id
        end
    end
    local function referenceAll(list)
        for i = 1, #list do reference(list[i]) end
    end

    -- Aşama 1: bağlantısı olan görevleri tara.
    for i = 1, total do
        local id = ids[i]
        local pre = Adapter:GetChainPrerequisites(id)
        if pre and pre.hasLinks then
            nodes[id] = {
                id = id,
                preGroup = pre.preQuestGroup,
                preSingle = pre.preQuestSingle,
                parent = pre.parentQuest,
                nextQuest = pre.nextQuestInChain,
                children = pre.childQuests,
                exclusive = pre.exclusiveTo,
            }
            reference(id)
            referenceAll(pre.preQuestGroup)
            referenceAll(pre.preQuestSingle)
            referenceAll(pre.childQuests)
            referenceAll(pre.exclusiveTo)
            reference(pre.parentQuest)
            reference(pre.nextQuestInChain)
        end
        step()
    end

    -- Aşama 2: yalnızca başkalarınca anılan (kendi bağlantısı olmayan) görevler için düğüm oluştur.
    for i = 1, #tracked do
        local id = tracked[i]
        if not nodes[id] and Adapter:QuestExists(id) then
            nodes[id] = { id = id, preGroup = EMPTY, preSingle = EMPTY, children = EMPTY, exclusive = EMPTY }
        end
        step()
    end

    -- Aşama 3: gereksinimler ve kenarlar.
    local exclusiveOf = {}
    local function link(from, to)
        local a, b = nodes[from], nodes[to]
        if not a or not b or from == to then return end
        uf[from] = uf[from] or from
        uf[to] = uf[to] or to

        local succ = a.succ
        if not succ then
            succ = {}
            a.succ = succ
        end
        for i = 1, #succ do
            if succ[i] == to then return end
        end
        succ[#succ + 1] = to

        local pred = b.pred
        if not pred then
            pred = {}
            b.pred = pred
        end
        pred[#pred + 1] = from

        local ra, rb = find(uf, from), find(uf, to)
        if ra ~= rb then uf[ra] = rb end
    end

    for id, node in pairs(nodes) do
        local req = Adapter:GetQuestRequirements(id)
        if req then
            node.level = req.requiredLevel
            node.maxLevel = req.requiredMaxLevel
            node.races = req.requiredRaces
            node.classes = req.requiredClasses
        end

        node.preGroup = filterKnown(node.preGroup, nodes)
        node.preSingle = filterKnown(node.preSingle, nodes)
        if node.parent and not nodes[node.parent] then node.parent = nil end

        for i = 1, #node.preGroup do link(node.preGroup[i], id) end
        for i = 1, #node.preSingle do link(node.preSingle[i], id) end
        if node.parent then link(node.parent, id) end
        for i = 1, #node.children do link(id, node.children[i]) end

        local nextNode = node.nextQuest and nodes[node.nextQuest]
        if nextNode then
            link(id, node.nextQuest)
            local from = nextNode.nextFrom
            if not from then
                from = {}
                nextNode.nextFrom = from
            end
            from[#from + 1] = id
        end

        local exclusive = node.exclusive
        for i = 1, #exclusive do
            local other = exclusive[i]
            local reverse = exclusiveOf[other]
            if not reverse then
                reverse = {}
                exclusiveOf[other] = reverse
            end
            reverse[#reverse + 1] = id
        end
        step()
    end

    -- Aşama 4: derinlik (Kahn algoritması; döngüdeki düğümler derinlik 0'da kalır).
    local indegree, queue, queueSize = {}, {}, 0
    for id, node in pairs(nodes) do
        local count = node.pred and #node.pred or 0
        indegree[id] = count
        node.depth = 0
        if count == 0 then
            queueSize = queueSize + 1
            queue[queueSize] = id
        end
        step()
    end
    local head = 1
    while head <= queueSize do
        local node = nodes[queue[head]]
        head = head + 1
        local succ = node.succ
        if succ then
            for i = 1, #succ do
                local sid = succ[i]
                local snode = nodes[sid]
                if node.depth + 1 > snode.depth then snode.depth = node.depth + 1 end
                indegree[sid] = indegree[sid] - 1
                if indegree[sid] == 0 then
                    queueSize = queueSize + 1
                    queue[queueSize] = sid
                end
            end
        end
        step()
    end

    -- Aşama 5: bileşenleri zincirlere dönüştür.
    local groups = {}
    for id in pairs(nodes) do
        -- Hiçbir bağlantısı olmayan düğüm birleşim kümesinde yoktur (uf[id] == nil): zincir olamaz, atlanır.
        local root = uf[id] and find(uf, id)
        if root then
            local group = groups[root]
            if not group then
                group = {}
                groups[root] = group
            end
            group[#group + 1] = id
        end
        step()
    end

    local function byDepth(a, b)
        local da, db = nodes[a].depth, nodes[b].depth
        if da ~= db then return da < db end
        return a < b
    end

    local chains, chainOf, chainCount = {}, {}, 0
    for _, members in pairs(groups) do
        if #members >= 2 then
            sort(members, byDepth)
            local chainID, roots = members[1], {}
            local minLevel, maxLevel
            for i = 1, #members do
                local mid = members[i]
                local node = nodes[mid]
                if mid < chainID then chainID = mid end
                if not node.pred then roots[#roots + 1] = mid end
                local level = node.level
                if type(level) == "number" and level > 0 then
                    if not minLevel or level < minLevel then minLevel = level end
                    if not maxLevel or level > maxLevel then maxLevel = level end
                end
            end
            chains[chainID] = { id = chainID, members = members, roots = roots, size = #members, minLevel = minLevel, maxLevel = maxLevel }
            for i = 1, #members do
                nodes[members[i]].chain = chainID
                chainOf[members[i]] = chainID
            end
            chainCount = chainCount + 1
        else
            nodes[members[1]] = nil -- tek başına kalan düğüm zincir değildir
        end
        step()
    end

    return nodes, chains, chainOf, exclusiveOf, tracked, total, chainCount
end

---------------------------------------------------------------------------
-- Oyuncu durumu
---------------------------------------------------------------------------
local function getCompletedFlagFn()
    if C_QuestLog and type(C_QuestLog.IsQuestFlaggedCompleted) == "function" then
        return C_QuestLog.IsQuestFlaggedCompleted
    end
    if type(IsQuestFlaggedCompleted) == "function" then
        return IsQuestFlaggedCompleted
    end
    return nil
end

local function refreshActive()
    local active = state.active
    wipe(active)
    state.activeKnown = false

    if C_QuestLog and type(C_QuestLog.GetNumQuestLogEntries) == "function" and type(C_QuestLog.GetInfo) == "function" then
        local ok = pcall(function()
            for i = 1, C_QuestLog.GetNumQuestLogEntries() do
                local info = C_QuestLog.GetInfo(i)
                if info and not info.isHeader and info.questID then
                    active[info.questID] = true
                end
            end
        end)
        if ok then
            state.activeKnown = true
            return
        end
        wipe(active)
    end

    if type(GetNumQuestLogEntries) == "function" and type(GetQuestLogTitle) == "function" then
        local ok = pcall(function()
            for i = 1, (GetNumQuestLogEntries()) do
                local _, _, _, isHeader, _, _, _, questID = GetQuestLogTitle(i)
                if not isHeader and questID then
                    active[questID] = true
                end
            end
        end)
        if ok then
            state.activeKnown = true
        else
            wipe(active)
        end
    end
end

---------------------------------------------------------------------------
-- Erişilebilirlik değerlendirmesi
---------------------------------------------------------------------------
local function allCompleted(list, completed)
    for i = 1, #list do
        if not completed[list[i]] then return false end
    end
    return true
end

local function anyCompleted(list, completed)
    for i = 1, #list do
        if completed[list[i]] then return true end
    end
    return false
end

local function memberState(node)
    local id = node.id
    local completed, active = state.completed, state.active

    if completed[id] then return "completed" end
    if active[id] then return "active" end

    if not Adapter:MatchesPlayer(node.races, node.classes) then return "unavailable" end
    local level = state.level
    if node.maxLevel and node.maxLevel > 0 and level > node.maxLevel then return "unavailable" end

    local exclusive = node.exclusive
    for i = 1, #exclusive do
        local other = exclusive[i]
        if completed[other] or active[other] then return "unavailable" end
    end

    local group, single = node.preGroup, node.preSingle
    if #group > 0 and not allCompleted(group, completed) then return "locked" end
    if #single > 0 and not anyCompleted(single, completed) then return "locked" end
    if #group == 0 and #single == 0 and node.nextFrom and not anyCompleted(node.nextFrom, completed) then
        return "locked"
    end

    local parent = node.parent
    if parent and state.activeKnown and not (completed[parent] or active[parent]) then return "locked" end

    if type(node.level) == "number" and node.level > level then return "levelLocked" end
    return "available"
end

local function evaluateChain(chainID)
    local chain = state.chains[chainID]
    if not chain then return end

    local nodes = state.nodes
    local summary = {
        chainID = chainID,
        size = chain.size,
        completed = 0,
        locked = 0,
        unavailable = 0,
        available = {},
        active = {},
        levelLocked = {},
    }

    local sortLevel
    for _, id in ipairs(chain.members) do
        local node = nodes[id]
        local result = memberState(node)
        node.state = result
        if result == "completed" then
            summary.completed = summary.completed + 1
        elseif result == "locked" then
            summary.locked = summary.locked + 1
        elseif result == "unavailable" then
            summary.unavailable = summary.unavailable + 1
        else
            local bucket = summary[result]
            bucket[#bucket + 1] = id
            if result ~= "levelLocked" and type(node.level) == "number" and (not sortLevel or node.level < sortLevel) then
                sortLevel = node.level
            end
        end
    end

    summary.accessible = (#summary.available > 0) or (#summary.active > 0)
    summary.finished = summary.completed > 0 and (summary.completed + summary.unavailable == chain.size)
    summary.sortLevel = sortLevel or 0

    state.summaries[chainID] = summary
    state.accessibleList = nil
end

local function evaluateAll()
    refreshActive()
    state.level = UnitLevel("player") or 0

    local flagged = getCompletedFlagFn()
    local tracked, completed = state.tracked, state.completed
    if flagged then
        for i = 1, #tracked do
            local id = tracked[i]
            if not completed[id] then
                local ok, done = pcall(flagged, id)
                if ok and done then completed[id] = true end
            end
            step()
        end
    end

    for chainID in pairs(state.chains) do
        evaluateChain(chainID)
        step()
    end
    state.evaluated = true
end

local function flushDirty()
    local dirty = state.dirty
    while next(dirty) do
        local list = {}
        for chainID in pairs(dirty) do list[#list + 1] = chainID end
        wipe(dirty)
        for i = 1, #list do
            evaluateChain(list[i])
            step()
        end
    end
    state.flushPending = false
end

---------------------------------------------------------------------------
-- Görev yönetimi
---------------------------------------------------------------------------
local function cancelTasks()
    if buildTask then Runner:Cancel(buildTask) buildTask = nil end
    if evalTask then Runner:Cancel(evalTask) evalTask = nil end
    if flushTask then Runner:Cancel(flushTask) flushTask = nil end
    state.flushPending = false
end

local function startEvaluation()
    if not state.indexed or not QS.loggedIn or state.evaluated or evalTask then return end
    evalTask = Runner:Enqueue(evaluateAll, {
        name = "ChainDB:Evaluate",
        budget = 5,
        onDone = function()
            evalTask = nil
            Events:Send("QS_CHAINDB_UPDATED", "evaluated")
        end,
        onError = function(err)
            evalTask = nil
            geterrorhandler()("QuestScope ChainDB değerlendirmesi başarısız: " .. tostring(err))
        end,
    })
end

local function scheduleFlush()
    if state.flushPending or not state.evaluated then return end
    state.flushPending = true
    flushTask = Runner:Enqueue(flushDirty, {
        name = "ChainDB:Flush",
        budget = 3,
        onDone = function()
            flushTask = nil
            Events:Send("QS_CHAINDB_UPDATED", "changed")
        end,
        onError = function(err)
            flushTask = nil
            state.flushPending = false
            geterrorhandler()("QuestScope ChainDB güncellemesi başarısız: " .. tostring(err))
        end,
    })
end

local function markQuest(questID)
    local nodes = state.nodes
    if not nodes then return end
    local node = nodes[questID]
    if node and node.chain then state.dirty[node.chain] = true end
    local reverse = state.exclusiveOf and state.exclusiveOf[questID]
    if reverse then
        for i = 1, #reverse do
            local other = nodes[reverse[i]]
            if other and other.chain then state.dirty[other.chain] = true end
        end
    end
end

local function markAll()
    if not state.chains then return end
    for chainID in pairs(state.chains) do
        state.dirty[chainID] = true
    end
end

-- Dizini sıfırdan kurar (QuestieDB düzeltmeleri sonradan değiştiyse de kullanılabilir).
function ChainDB:Rebuild()
    if not Adapter:IsReady() then return false end
    cancelTasks()

    state.indexed = false
    state.evaluated = false
    state.nodes, state.chains, state.chainOf, state.exclusiveOf, state.tracked = nil, nil, nil, nil, nil
    wipe(state.summaries)
    wipe(state.dirty)
    state.accessibleList = nil

    buildTask = Runner:Enqueue(buildIndex, {
        name = "ChainDB:Build",
        budget = 5,
        onDone = function(nodes, chains, chainOf, exclusiveOf, tracked, scanned, chainCount)
            local task = buildTask
            buildTask = nil
            if not nodes then
                QS:Debug("ChainDB: görev kimlik listesi okunamadı.")
                return
            end
            state.nodes, state.chains, state.chainOf = nodes, chains, chainOf
            state.exclusiveOf, state.tracked = exclusiveOf, tracked
            state.indexed = true

            local nodeCount = 0
            for _ in pairs(nodes) do nodeCount = nodeCount + 1 end
            local stats = state.stats
            stats.scanned = scanned
            stats.nodes = nodeCount
            stats.chains = chainCount
            stats.buildMs = task and task.elapsedMs or 0
            stats.buildFrames = task and task.resumes or 0
            stats.builtAt = GetTime()

            QS:Debug("ChainDB: %d görev tarandı, %d düğüm, %d zincir (%.1f ms, %d kare).",
                scanned, nodeCount, chainCount, stats.buildMs, stats.buildFrames)
            Events:Send("QS_CHAINDB_INDEXED", ChainDB:GetStats())
            startEvaluation()
        end,
        onError = function(err)
            buildTask = nil
            geterrorhandler()("QuestScope ChainDB dizinleme başarısız: " .. tostring(err))
        end,
    })
    return true
end

---------------------------------------------------------------------------
-- Olay işleyicileri
---------------------------------------------------------------------------
function ChainDB:OnQuestieReady()
    self:Rebuild()
end

function ChainDB:OnQSReady()
    startEvaluation()
end

function ChainDB:OnQuestTurnedIn(_, questID)
    if type(questID) ~= "number" then return end
    state.completed[questID] = true
    state.active[questID] = nil
    markQuest(questID)
    scheduleFlush()
end

function ChainDB:OnQuestAccepted(_, first, second)
    local questID = second or first -- eski istemci: (günlükIndeksi, görevID), yeni: (görevID)
    if type(questID) ~= "number" then return end
    state.active[questID] = true
    markQuest(questID)
    scheduleFlush()
end

function ChainDB:OnQuestRemoved(_, questID)
    if type(questID) ~= "number" then return end
    state.active[questID] = nil
    markQuest(questID)
    scheduleFlush()
end

function ChainDB:OnLevelUp(_, newLevel)
    if type(newLevel) == "number" then state.level = newLevel end
    markAll()
    scheduleFlush()
end

function ChainDB:OnCompletedQuestsQueried()
    if not state.indexed then return end
    state.evaluated = false
    startEvaluation()
end

Events:Subscribe("QS_QUESTIE_READY", ChainDB, "OnQuestieReady")
Events:Subscribe("QS_READY", ChainDB, "OnQSReady")
Events:Subscribe("QUEST_TURNED_IN", ChainDB, "OnQuestTurnedIn")
Events:Subscribe("QUEST_ACCEPTED", ChainDB, "OnQuestAccepted")
Events:Subscribe("QUEST_REMOVED", ChainDB, "OnQuestRemoved")
Events:Subscribe("PLAYER_LEVEL_UP", ChainDB, "OnLevelUp")
Events:Subscribe("QUEST_QUERY_COMPLETE", ChainDB, "OnCompletedQuestsQueried") -- yalnızca eski istemcilerde var

---------------------------------------------------------------------------
-- Genel salt-okunur API (kopya döndürür)
---------------------------------------------------------------------------
local function copyArray(list)
    local out = {}
    for i = 1, #list do out[i] = list[i] end
    return out
end

local function copySummary(summary)
    return {
        chainID = summary.chainID,
        size = summary.size,
        completed = summary.completed,
        locked = summary.locked,
        unavailable = summary.unavailable,
        available = copyArray(summary.available),
        active = copyArray(summary.active),
        levelLocked = copyArray(summary.levelLocked),
        accessible = summary.accessible,
        finished = summary.finished,
        sortLevel = summary.sortLevel,
    }
end

function ChainDB:IsReady()
    return state.indexed
end

function ChainDB:IsEvaluated()
    return state.evaluated
end

function ChainDB:IsBusy()
    return buildTask ~= nil or evalTask ~= nil or flushTask ~= nil
end

-- Değerlendirilmiş tüm zincir özetlerini fn(summary) ile gezer. Özetler DAHİLİ tablolardır: DEĞİŞTİRMEYİN.
function ChainDB:ForEachSummary(fn)
    if not state.evaluated then return end
    for _, summary in pairs(state.summaries) do fn(summary) end
end

function ChainDB:GetChainID(questID)
    return state.chainOf and state.chainOf[questID] or nil
end

-- { id, size, members, roots, minLevel, maxLevel } veya nil
function ChainDB:GetChain(chainID)
    local chain = state.chains and state.chains[chainID]
    if not chain then return nil end
    return {
        id = chain.id,
        size = chain.size,
        members = copyArray(chain.members),
        roots = copyArray(chain.roots),
        minLevel = chain.minLevel,
        maxLevel = chain.maxLevel,
    }
end

-- Dönüş: durum ("completed"|"active"|"available"|"levelLocked"|"locked"|"unavailable"), zincir kimliği
function ChainDB:GetQuestState(questID)
    local node = state.nodes and state.nodes[questID]
    if not node then return nil end
    return node.state, node.chain
end

function ChainDB:GetChainSummary(chainID)
    local summary = state.summaries[chainID]
    return summary and copySummary(summary) or nil
end

-- Şu an alınabilir veya günlükte görevi olan zincirler (düşük seviyeden yükseğe sıralı).
function ChainDB:GetAccessibleChains()
    if not state.evaluated then return {} end
    local list = state.accessibleList
    if not list then
        list = {}
        for _, summary in pairs(state.summaries) do
            if summary.accessible then list[#list + 1] = summary end
        end
        sort(list, function(a, b)
            if a.sortLevel ~= b.sortLevel then return a.sortLevel < b.sortLevel end
            return a.chainID < b.chainID
        end)
        state.accessibleList = list
    end
    local out = {}
    for i = 1, #list do out[i] = copySummary(list[i]) end
    return out
end

function ChainDB:GetStats()
    local accessible = 0
    for _, summary in pairs(state.summaries) do
        if summary.accessible then accessible = accessible + 1 end
    end
    local stats = state.stats
    return {
        indexed = state.indexed,
        evaluated = state.evaluated,
        busy = self:IsBusy(),
        scanned = stats.scanned,
        nodes = stats.nodes,
        chains = stats.chains,
        accessible = accessible,
        buildMs = stats.buildMs,
        buildFrames = stats.buildFrames,
    }
end

-- Bir görevin zincir düğümü bilgisi (kopya): derinlik, ön/art bağlantılar, durum ve gereksinimler.
function ChainDB:GetNodeInfo(questID)
    local node = state.nodes and state.nodes[questID]
    if not node then return nil end
    return {
        id = node.id,
        chain = node.chain,
        depth = node.depth or 0,
        state = node.state,
        level = node.level,
        maxLevel = node.maxLevel,
        races = node.races,
        classes = node.classes,
        pred = copyArray(node.pred or EMPTY),
        succ = copyArray(node.succ or EMPTY),
        preGroup = copyArray(node.preGroup),
        preSingle = copyArray(node.preSingle),
        exclusive = copyArray(node.exclusive),
    }
end

function ChainDB:IsQuestCompleted(questID)
    return state.completed[questID] == true
end
