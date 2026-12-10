local addonName, QS = ...

-- OzgurX marka bilgisi: başlık rozeti ve ayarlar imzası buradan okunur.
local Brand = {
    name = "OzgurX",
    tag = "[OX]",
    color = "8b7cf6",
    r = 0x8b / 255, g = 0x7c / 255, b = 0xf6 / 255,
}
QS.Brand = Brand

function Brand:Badge()
    return "|cff" .. self.color .. self.tag .. "|r"
end

function Brand:Signature()
    return "|cff" .. self.color .. self.name .. "|r"
end
