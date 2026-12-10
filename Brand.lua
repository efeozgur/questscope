-- The author's mark: every OzgurX addon carries the same violet "OX" sign and name, so players
-- recognise them. Copied from QuestLineage's Brand.lua (adapted to QuestScope's QS.L table);
-- nothing is shared between addons at run time.
--
--   QS.Brand.name / color / hex / icon   the mark's name, violet colour and 64x64 "OX" disc
--   QS.Brand.Tag()                       "[OX]" in the brand colour (chat, lists)
--   QS.Brand.Signed()                    "by OzgurX" (localised), the name in the brand colour
--   QS.Brand.Badge(parent)               a small button: the disc only, own tooltip ("by OzgurX" is in the tooltip)
local ADDON, QS = ...
QS = QS or {}

local B = {
	name = "OzgurX",
	color = { 0.545, 0.486, 0.965 }, -- #8B7CF6
	hex = "8b7cf6",
	icon = "Interface\\AddOns\\" .. (ADDON or "questscope") .. "\\Media\\ozgurx",
}
QS.Brand = B

local function L(s) return QS.L and QS.L[s] or s end

function B.Tag()
	return "|cff" .. B.hex .. "[OX]|r"
end

function B.Signed()
	return (L("by %s"):gsub("%%s", "|cff" .. B.hex .. B.name .. "|r"))
end

function B.Badge(parent)
	local b = CreateFrame("Button", nil, parent)
	b:SetSize(20, 20)
	local icon = b:CreateTexture(nil, "ARTWORK")
	icon:SetTexture(B.icon)
	icon:SetSize(20, 20)
	icon:SetPoint("LEFT")
	b.icon = icon
	b:SetScript("OnEnter", function(self)
		self.icon:SetAlpha(1)
		GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
		GameTooltip:AddLine(B.name, B.color[1], B.color[2], B.color[3])
		GameTooltip:AddLine(L("Made by OzgurX. Look for the [OX] mark in your AddOns list."), 0.8, 0.8, 0.85, true)
		GameTooltip:Show()
	end)
	b:SetScript("OnLeave", function(self)
		self.icon:SetAlpha(0.85)
		GameTooltip:Hide()
	end)
	icon:SetAlpha(0.85)
	return b
end
