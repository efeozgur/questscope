local addonName, QS = ...

local type, pcall = type, pcall
local sqrt, atan2, pi = math.sqrt, math.atan2, math.pi

--[[
    Coğrafi yardımcılar (C_Map / C_Vector2D tabanlı).

    Koordinatlar: bir uiMapID içinde normalize (0..1), x doğuya, y güneye artar.
    Açı: kuzeyden saat yönünde radyan (0..2pi). Mesafe: yarda.

    Harita boyutları (C_Map.GetMapWorldSize) ve Dünya konumları (GetWorldPosFromMapPos) kullanılır; böylece
    farklı haritalar arası (bölge <-> kıta) dönüşüm ve mesafe hesapları aynı yoldan yapılır.
]]

local Geo = {}
QS.Geo = Geo

local issecret = issecretvalue or function() return false end
local sizeCache = {}

local function number(value)
    if type(value) == "number" and not issecret(value) then return value end
    return nil
end

-- Oyuncunun bulunduğu en iyi harita.
function Geo.PlayerMap()
    if not (C_Map and C_Map.GetBestMapForUnit) then return nil end
    local ok, mapID = pcall(C_Map.GetBestMapForUnit, "player")
    if ok then return number(mapID) end
    return nil
end

-- mapID, x, y. Konum okunamıyorsa (örn. bazı zindanlar) nil döner.
function Geo.PlayerPosition()
    local mapID = Geo.PlayerMap()
    if not mapID then return nil end

    local x, y
    if C_Map.GetPlayerMapPosition then
        local ok, position = pcall(C_Map.GetPlayerMapPosition, mapID, "player")
        if ok and position then x, y = position:GetXY() end
    elseif GetPlayerMapPosition then
        x, y = GetPlayerMapPosition("player")
    end
    x, y = number(x), number(y)
    if not x or not y or (x == 0 and y == 0) then return nil end
    return mapID, x, y
end

-- Haritanın yarda cinsinden genişlik ve yüksekliği.
function Geo.MapSize(mapID)
    local cached = sizeCache[mapID]
    if cached then return cached[1], cached[2] end
    if C_Map and C_Map.GetMapWorldSize then
        local ok, width, height = pcall(C_Map.GetMapWorldSize, mapID)
        if ok and number(width) and number(height) and width > 0 and height > 0 then
            sizeCache[mapID] = { width, height }
            return width, height
        end
    end
    return nil
end

-- fromMap üzerindeki (x, y) noktasını toMap koordinatlarına çevirir.
-- allowOutside false ise toMap sınırları dışında kalan noktalar için nil döner.
function Geo.Project(fromMap, x, y, toMap, allowOutside)
    if fromMap == toMap then return x, y end
    if not (C_Map and C_Map.GetWorldPosFromMapPos and C_Map.GetMapPosFromWorldPos and CreateVector2D) then return nil end

    local ok, instance, world = pcall(C_Map.GetWorldPosFromMapPos, fromMap, CreateVector2D(x, y))
    if not ok or not instance or not world then return nil end
    local ok2, _, position = pcall(C_Map.GetMapPosFromWorldPos, instance, world, toMap)
    if not ok2 or not position then return nil end

    local nx, ny = position:GetXY()
    if not number(nx) or not number(ny) then return nil end
    if not allowOutside and (nx < 0 or nx > 1 or ny < 0 or ny > 1) then return nil end
    return nx, ny
end

-- Oyuncudan (mapID, x, y) noktasına: kuzeyden saat yönünde açı (rad) ve yarda cinsinden mesafe.
function Geo.Vector(mapID, x, y)
    local playerMap, px, py = Geo.PlayerPosition()
    if not playerMap then return nil end

    local tx, ty = x, y
    if mapID ~= playerMap then
        tx, ty = Geo.Project(mapID, x, y, playerMap, true)
        if not tx then return nil end
    end

    local width, height = Geo.MapSize(playerMap)
    if not width then return nil end

    local east, south = (tx - px) * width, (ty - py) * height
    local bearing = atan2(east, -south) -- kuzey = (-güney) yönü
    if bearing < 0 then bearing = bearing + 2 * pi end
    return bearing, sqrt(east * east + south * south)
end

-- İki normalize nokta arası (aynı harita) yarda mesafesi.
function Geo.Distance(mapID, x1, y1, x2, y2)
    local width, height = Geo.MapSize(mapID)
    if not width then return nil end
    local dx, dy = (x2 - x1) * width, (y2 - y1) * height
    return sqrt(dx * dx + dy * dy)
end

-- Haritayı "Bölge" düzeyine yükseltir (zindan/mikro haritalardan üst haritaya çıkar).
function Geo.ZoneMap(mapID)
    if not (mapID and C_Map and C_Map.GetMapInfo) then return mapID end
    local current = mapID
    for _ = 1, 6 do
        local info = C_Map.GetMapInfo(current)
        if not info then return mapID end
        local mapType = info.mapType
        if type(mapType) == "number" and mapType <= 3 then return current end
        if not info.parentMapID or info.parentMapID == 0 then return current end
        current = info.parentMapID
    end
    return mapID
end

-- Harita adı.
function Geo.MapName(mapID)
    local info = mapID and C_Map and C_Map.GetMapInfo and C_Map.GetMapInfo(mapID)
    local name = info and info.name
    if type(name) == "string" and not issecret(name) then return name end
    return nil
end
