if not C_Item then return end

--
-- MI2_Tooltip.lua
--
-- Builds the extra tooltip content: the MobInfo lines of a mob tooltip and
-- the "Dropped By" list of an item tooltip. The tooltip hooks that call
-- these functions are in MI2_Events.lua.
--

-- tooltip line numbers of the health / mana line (for live updates), and
-- the unit they belong to
MI2_HealthLine, MI2_ManaLine, MI2_TooltipUnit = nil, nil, nil

MI2_QUEST_ICON = "|TInterface\\GossipFrame\\AvailableQuestIcon:0|t"
local MI2_CLASS_QUEST = 12            -- item class of quest items
local MI2_MAX_DROP_LINES = 8          -- mobs listed in an item tooltip

-----------------------------------------------------------------------------
-- MI2_GetLootItemString()
--
-- Returns "name, colour code, quality" of an item. An item the game has not
-- loaded yet shows as its ID in light red and has no quality.
-----------------------------------------------------------------------------
function MI2_GetLootItemString( itemID )
	local itemString, quality
	if MI2_IsItemCached( itemID ) then
		itemString = C_Item.GetItemNameByID( itemID )
		quality = C_Item.GetItemQualityByID( itemID )
	end
	local color = quality and MI2_QualityColor[quality + 1]
	return itemString or tostring(itemID), (color or mifontLightRed), quality
end

-----------------------------------------------------------------------------
-- Tooltip height limit
--
-- The loot item list is the only part of the mob tooltip that can become
-- very long. Item lines are therefore collected first. Then the number of
-- lines that still fit on the screen is worked out from the height of the
-- lines already in the tooltip, and the items that do not fit are summed up
-- in one "... N more items" line.
-----------------------------------------------------------------------------
local MI2_TOOLTIP_LINE_SPACING  = 2   -- gap between tooltip lines
local MI2_TOOLTIP_PADDING       = 20  -- tooltip border (10 top + 10 bottom)
local MI2_TOOLTIP_SCREEN_MARGIN = 24  -- space kept free above and below
local MI2_PendingItemLines = {}

-- lines that can still be added before the tooltip is taller than the
-- screen; nil if that can not be worked out
local function MI2_GetFreeTooltipLines()
	local tooltipScale = GameTooltip:GetEffectiveScale()
	local uiScale = UIParent:GetEffectiveScale()
	local screenHeight = GetScreenHeight()
	if not tooltipScale or tooltipScale <= 0 or not uiScale or not screenHeight or screenHeight <= 0 then
		return nil
	end
	-- screen height in the tooltip's own units
	screenHeight = screenHeight * uiScale / tooltipScale

	local usedHeight = MI2_TOOLTIP_PADDING
	local lineHeight
	for i = 1, GameTooltip:NumLines() do
		local fontString = _G["GameTooltipTextLeft"..i]
		local h = fontString and (fontString:GetStringHeight() or fontString:GetHeight()) or 0
		usedHeight = usedHeight + h
		if i > 1 then usedHeight = usedHeight + MI2_TOOLTIP_LINE_SPACING end
	end
	local sample = _G["GameTooltipTextLeft2"]
	if sample then
		local _, fontHeight = sample:GetFont()
		lineHeight = fontHeight
	end
	if not lineHeight or lineHeight <= 0 then lineHeight = 12 end

	local freeHeight = screenHeight - MI2_TOOLTIP_SCREEN_MARGIN - usedHeight
	if freeHeight <= 0 then return 0 end
	return floor( freeHeight / (lineHeight + MI2_TOOLTIP_LINE_SPACING) )
end

-- add the collected item lines, as many as fit
local function MI2_FlushPendingItemLines()
	local total = table.getn( MI2_PendingItemLines )
	if total == 0 then return end

	local room = MI2_GetFreeTooltipLines()
	local roomToLimit = max( (MobInfoConfig.TooltipLines or 80) - GameTooltip:NumLines(), 0 )
	if not room or room > roomToLimit then room = roomToLimit end
	if not room or room >= total then
		room = total
	end

	local shown = room
	if room < total and room > 0 then
		shown = room - 1      -- keep one line for the "more items" summary
	end
	for i = 1, shown do
		GameTooltip:AddLine( MI2_PendingItemLines[i] )
	end
	if shown < total and room > 0 then
		GameTooltip:AddLine( mifontGray..string.format( MI_TXT_MORE_ITEMS, total - shown ) )
	end
	MI2_PendingItemLines = {}

	-- keep the tooltip fully on the screen
	if not GameTooltip:IsClampedToScreen() then
		GameTooltip:SetClampedToScreen( true )
	end
end

-----------------------------------------------------------------------------
-- MI2_AddOneItemToTooltip()
--
-- Queue one loot item line: "name: amount (chance%)". Skinning items use
-- the skinned counter for the chance, all others the looted counter.
-- Normal items honour the "Loot Item Filter"; the other groups get a prefix.
-----------------------------------------------------------------------------
local function MI2_AddOneItemToTooltip( mobData, itemID, amount, useFilter, prefix )
	local itemText, itemColor = MI2_GetLootItemString( itemID )

	if useFilter then
		local filter = MobInfoConfig.ItemFilter
		if filter ~= "" and not string.find( string.lower(itemText), string.lower(filter), 1, true ) then
			return
		end
	else
		itemColor = (prefix or "* ")..itemColor
	end

	if string.len(itemText) > 35 then
		itemText = string.sub( itemText, 1, 35 ).."..."
	end
	itemText = itemText..": "..amount

	local totalAmount = MI2_IsSkinningItem( itemID ) and mobData.skinCount or mobData.loots
	if totalAmount and totalAmount > 0 then
		itemText = itemText.." ("..ceil( amount / totalAmount * 100 ).."%)"
	end
	table.insert( MI2_PendingItemLines, itemColor..itemText )
end

-- { [itemID] = amount } as a list sorted by quality, then by amount
local function MI2_SortItems( list, qualityFilter )
	local sorted = {}
	for itemID, amount in pairs(list) do
		local _, _, quality = MI2_GetLootItemString( itemID )
		local configKey = qualityFilter and qualityFilter[quality]
		if not configKey or MobInfoConfig[configKey] == 1 then
			table.insert( sorted, { id = itemID, amount = amount, quality = quality or -1 } )
		end
	end
	table.sort( sorted, function(a, b)
		if a.quality ~= b.quality then return a.quality > b.quality end
		if a.amount ~= b.amount then return a.amount > b.amount end
		return a.id < b.id
	end )
	return sorted
end

-- item quality (0 = Poor) -> the option that shows items of that quality
local MI2_QualShowConfig = {
	[0] = "ShowQualPoor", [1] = "ShowQualCommon", [2] = "ShowQualUncommon",
	[3] = "ShowQualRare", [4] = "ShowQualEpic", [5] = "ShowQualLegendary",
}

-----------------------------------------------------------------------------
-- MI2_AddItemsToTooltip()
--
-- Add the loot items of a mob in four groups: normal items (filtered by the
-- quality options), skinning loot, cloth, and quest items. Quest items that
-- start a quest get two quest markers.
-----------------------------------------------------------------------------
local function MI2_AddItemsToTooltip( mobData )
	MI2_PendingItemLines = {}
	local normalList, skinList, clothList, questList = {}, {}, {}, {}

	for itemID, amount in pairs(mobData.itemList) do
		local _, _, _, _, _, classID = C_Item.GetItemInfoInstant( itemID )
		local collapsed = MI2_GetCollapsedItem( itemID )
		if classID == MI2_CLASS_QUEST then
			questList[itemID] = amount
		elseif MI2_IsSkinningItem( itemID ) then
			skinList[itemID] = amount
		elseif MI2_IsClothItem( itemID ) then
			clothList[itemID] = amount
		elseif collapsed then
			normalList[collapsed] = (normalList[collapsed] or 0) + amount
		else
			normalList[itemID] = (normalList[itemID] or 0) + amount
		end
	end

	if MobInfoConfig.ShowItems == 1 then
		for _, entry in ipairs(MI2_SortItems( normalList, MI2_QualShowConfig )) do
			MI2_AddOneItemToTooltip( mobData, entry.id, entry.amount, true )
		end
	end
	if MobInfoConfig.ShowClothSkin == 1 then
		for _, entry in ipairs(MI2_SortItems( skinList )) do
			MI2_AddOneItemToTooltip( mobData, entry.id, entry.amount, false )
		end
		for _, entry in ipairs(MI2_SortItems( clothList )) do
			MI2_AddOneItemToTooltip( mobData, entry.id, entry.amount, false )
		end
	end
	if MobInfoConfig.ShowQuestLoot == 1 then
		for _, entry in ipairs(MI2_SortItems( questList )) do
			local itemData = C_Item.GetItemDataByID( entry.id )
			local prefix = MI2_QUEST_ICON.." "..mifontWhite
			if itemData and itemData.startQuest and itemData.startQuest ~= 0 then
				prefix = MI2_QUEST_ICON..prefix
			end
			MI2_AddOneItemToTooltip( mobData, entry.id, entry.amount, false, prefix )
		end
	end

	MI2_FlushPendingItemLines()
end

-- "Location: zone, zone" line
local function MI2_AddLocationToTooltip( location )
	if not location.zones then return end
	local zoneNames = {}
	for id in pairs(location.zones) do
		local name = C_Map.GetAreaInfo( id )
		if name then
			table.insert( zoneNames, name )
		end
	end
	if zoneNames[1] then
		table.sort( zoneNames )
		GameTooltip:AddLine( mifontGold..MI_TXT_LOCATION..mifontWhite..table.concat( zoneNames, ", " ) )
	end
end

-----------------------------------------------------------------------------
-- MI2_AddResistToTooltip()
--
-- Add the "Resist" and "Immune" lines. Per school the tooltip shows the
-- localized abbreviation; a resist value is the share of your
-- spells of that school that were resisted.
-----------------------------------------------------------------------------
local MI2_SchoolOrder = { "ar", "fi", "fr", "ho", "na", "sh" }

local MI2_SchoolNames
local function MI2_GetSchoolNames()
	MI2_SchoolNames = {
		ho = MI_TXT_SCHOOL_HOLY, fi = MI_TXT_SCHOOL_FIRE, na = MI_TXT_SCHOOL_NATURE,
		fr = MI_TXT_SCHOOL_FROST, sh = MI_TXT_SCHOOL_SHADOW, ar = MI_TXT_SCHOOL_ARCANE,
	}
	return MI2_SchoolNames
end

local function MI2_AddResistToTooltip( resistData, compact )
	local resistParts, immuneParts = {}, {}
	local schoolNames = MI2_SchoolNames or MI2_GetSchoolNames()

	for _, school in ipairs(MI2_SchoolOrder) do
		local value = resistData[school]
		local schoolName = schoolNames[school]
		if value and value ~= 0 then
			local hits = resistData[school.."Hits"] or 0
			local color = MI2_SpellSchoolColors[school]
			local abbrev = schoolName
			if value < 0 then
				if hits < 1 then
					table.insert( immuneParts, color..abbrev )
				else
					table.insert( immuneParts, color..abbrev.." ("..MI_TXT_PARTIAL..")" )
				end
			else
				table.insert( resistParts, color..abbrev..": "..ceil( value / (value + hits) * 100 ).."%" )
			end
		end
	end

	local resistText = resistParts[1] and table.concat( resistParts, mifontGold..", " )
	local immuneText = immuneParts[1] and table.concat( immuneParts, mifontGold..", " )
	if compact then
		if resistText then GameTooltip:AddLine( mifontGold..MI_TXT_COMPACT_RESIST.."       "..mifontWhite..resistText ) end
		if immuneText then GameTooltip:AddLine( mifontGold..MI_TXT_COMPACT_IMMUNE.."       "..mifontWhite..immuneText ) end
	else
		if resistText then GameTooltip:AddDoubleLine( mifontGold..MI_TXT_RESIST, resistText ) end
		if immuneText then GameTooltip:AddDoubleLine( mifontGold..MI_TXT_IMMUNE, immuneText ) end
	end
end

-- number as text, abbreviated if the "Abbreviate Values" option is on
local function MI2_FormatValue( value )
	if MobInfoConfig.AbbrevHP == 1 then return MI2_AbbrevNumber( value ) end
	return tostring( value )
end

-- "current / max" health text; current 0 means there is no live unit
local function MI2_HealthText( mobData )
	if mobData.healthCur == 0 then
		return MI2_FormatValue( mobData.healthMax )
	end
	return MI2_FormatValue( mobData.healthCur ).." / "..MI2_FormatValue( mobData.healthMax )
end

-- true if the mob still gives XP (its difficulty colour is not grey)
local function MI2_MobGivesXp( mobData )
	local c = mobData.color
	return not (c.r == 0.5 and c.g == 0.5 and c.b == 0.5)
end

-----------------------------------------------------------------------------
-- MI2_CreateNormalTooltip()
--
-- The normal layout: one value per line. A value is only added if it
-- exists and its "show" option is on.
-----------------------------------------------------------------------------
local function MI2_CreateNormalTooltip( mobData, mobIndex )
	local copperAvg, itemValueAvg
	local addEmptyLine = 0
	local function blankLine()
		if addEmptyLine == 1 then GameTooltip:AddLine( "\n" ) addEmptyLine = 0 end
	end

	if mobData.lowHpAction == 1 and MobInfoConfig.ShowLowHpAction == 1 then
		GameTooltip:AddLine( mifontLightRed..">>  "..MI2_CHATMSG_MONSTEREMOTE.."  <<" )
	end

	if mobData.class and MobInfoConfig.ShowClass == 1 then
		GameTooltip:AddDoubleLine( mifontGold..MI_TXT_CLASS, mifontWhite..mobData.class )
	end

	if mobData.healthCur and MobInfoConfig.ShowHealth == 1 then
		GameTooltip:AddDoubleLine( mifontGold..MI_TXT_HEALTH, mifontWhite..MI2_HealthText( mobData ) )
		MI2_HealthLine = GameTooltip:NumLines()
	end

	if mobData.manaMax and mobData.manaMax > 0 and MobInfoConfig.ShowMana == 1 then
		GameTooltip:AddDoubleLine( mifontGold..MI_TXT_MANA, mifontWhite..MI2_FormatValue( mobData.manaCur ).." / "..MI2_FormatValue( mobData.manaMax ) )
		MI2_ManaLine = GameTooltip:NumLines()
	end

	if mobData.xp and MI2_MobGivesXp( mobData ) then
		if MobInfoConfig.ShowXp == 1 then
			GameTooltip:AddDoubleLine( mifontGold..MI_TXT_XP, mifontWhite..mobData.xp )
		end
		if MobInfoConfig.ShowNo2lev == 1 then
			GameTooltip:AddDoubleLine( mifontGold..MI_TXT_TO_LEVEL, mifontWhite..mobData.mob2Level )
		end
	end

	if (mobData.minDamage or mobData.dps) and MobInfoConfig.ShowDamage == 1 then
		GameTooltip:AddDoubleLine( mifontGold..MI_TXT_DAMAGE, mifontWhite..(mobData.minDamage or 0).."-"..(mobData.maxDamage or 0).."  ["..(mobData.dps or 0).."]" )
	end

	addEmptyLine = MobInfoConfig.ShowBlankLines

	if mobData.kills and MobInfoConfig.ShowKills == 1 then
		blankLine()
		GameTooltip:AddDoubleLine( mifontGold..MI_TXT_KILLS, mifontWhite..mobData.kills )
	end

	if mobData.loots and MobInfoConfig.ShowLoots == 1 then
		blankLine()
		GameTooltip:AddDoubleLine( mifontGold..MI_TXT_TIMES_LOOTED, mifontWhite..mobData.loots )
	end

	if mobData.emptyLoots and MobInfoConfig.ShowEmpty == 1 then
		local emptyLootsStr = mifontWhite..mobData.emptyLoots
		if mobData.loots then
			emptyLootsStr = emptyLootsStr.." ("..ceil( (mobData.emptyLoots / mobData.loots) * 100 ).."%) "
		end
		blankLine()
		GameTooltip:AddDoubleLine( mifontGold..MI_TXT_EMPTY_LOOTS, emptyLootsStr )
	end

	if mobData.clothCount and MobInfoConfig.ShowCloth == 1 then
		local clothStr = mifontWhite..mobData.clothCount
		if mobData.loots then
			clothStr = clothStr.." ("..ceil( (mobData.clothCount / mobData.loots) * 100 ).."%) "
		end
		blankLine()
		GameTooltip:AddDoubleLine( mifontGold..MI_TXT_CLOTH_DROP, clothStr )
	end

	if mobData.copper and mobData.loots then
		copperAvg = ceil( mobData.copper / mobData.loots )
		if MobInfoConfig.ShowCoin == 1 then
			blankLine()
			GameTooltip:AddDoubleLine( mifontGold..MI_TXT_COIN_DROP, mifontWhite..copper2text( copperAvg ) )
		end
	end

	local computedItemValue = MI2_ComputeItemValue( mobData, mobIndex )
	if computedItemValue and mobData.loots then
		itemValueAvg = ceil( computedItemValue / mobData.loots )
		if MobInfoConfig.ShowIV == 1 then
			blankLine()
			GameTooltip:AddDoubleLine( mifontGold..MI_TEXT_ITEM_VALUE, mifontWhite..copper2text( itemValueAvg ) )
		end
	end

	local totalValue = (copperAvg or 0) + (itemValueAvg or 0)
	if totalValue > 0 and MobInfoConfig.ShowTotal == 1 then
		blankLine()
		GameTooltip:AddDoubleLine( mifontGold..MI_TXT_MOB_VALUE, mifontWhite..copper2text( totalValue ) )
	end

	if mobData.qualityStr ~= "" and MobInfoConfig.ShowQuality == 1 then
		blankLine()
		GameTooltip:AddDoubleLine( mifontGold..MI_TXT_QUALITY, mobData.qualityStr )
	end

	if mobData.resists and MobInfoConfig.ShowResists == 1 then
		MI2_AddResistToTooltip( mobData.resists )
	end

	if mobData.location and MobInfoConfig.ShowLocation == 1 then
		blankLine()
		MI2_AddLocationToTooltip( mobData.location )
	end

	addEmptyLine = MobInfoConfig.ShowBlankLines

	if mobData.itemList and (MobInfoConfig.ShowItems == 1 or MobInfoConfig.ShowClothSkin == 1 or MobInfoConfig.ShowQuestLoot == 1) then
		blankLine()
		MI2_AddItemsToTooltip( mobData )
	end
end

-----------------------------------------------------------------------------
-- MI2_CreateCompactTooltip()
--
-- The compact layout: two values per line with short labels. A line shows
-- if at least one of its two options is on.
-----------------------------------------------------------------------------
local function MI2_CreateCompactTooltip( mobData, mobIndex )
	if mobData.lowHpAction == 1 and MobInfoConfig.ShowLowHpAction == 1 then
		GameTooltip:AddLine( mifontLightRed..">>  "..MI2_CHATMSG_MONSTEREMOTE.."  <<" )
	end

	if mobData.class and MobInfoConfig.ShowClass == 1 then
		GameTooltip:AddDoubleLine( mifontGold..MI_TXT_CLASS, mifontWhite..mobData.class )
	end

	local hasMana = mobData.manaMax and mobData.manaMax > 0
	if (mobData.healthCur or hasMana) and (MobInfoConfig.ShowHealth == 1 or MobInfoConfig.ShowMana == 1) then
		local healthText = mobData.healthCur and MI2_HealthText( mobData ) or "0 / 0"
		local manaText = MI2_FormatValue( mobData.manaCur or 0 ).." / "..MI2_FormatValue( mobData.manaMax or 0 )
		GameTooltip:AddDoubleLine( mifontGold..MI_TXT_COMPACT_HEALTH.."    "..mifontWhite..healthText, mifontWhite..manaText..mifontGold.." "..MI_TXT_COMPACT_MANA )
		MI2_HealthLine = GameTooltip:NumLines()
		if hasMana then
			MI2_ManaLine = MI2_HealthLine
		end
	end

	if mobData.xp and MI2_MobGivesXp( mobData ) and (MobInfoConfig.ShowXp == 1 or MobInfoConfig.ShowNo2lev == 1) then
		GameTooltip:AddDoubleLine( mifontGold..MI_TXT_COMPACT_XP.."    "..mifontWhite..mobData.xp, mifontWhite..mobData.mob2Level..mifontGold.." "..MI_TXT_COMPACT_TO_LEVEL.."    " )
	end

	if (mobData.minDamage or mobData.dps) and MobInfoConfig.ShowDamage == 1 then
		GameTooltip:AddDoubleLine( mifontGold..MI_TXT_COMPACT_DAMAGE.." "..mifontWhite..(mobData.minDamage or 0).."-"..(mobData.maxDamage or 0), mifontWhite..(mobData.dps or 0)..mifontGold.." "..MI_TXT_COMPACT_DPS.."   " )
	end

	if (mobData.kills or mobData.loots) and (MobInfoConfig.ShowKills == 1 or MobInfoConfig.ShowLoots == 1) then
		GameTooltip:AddDoubleLine( mifontGold..MI_TXT_COMPACT_KILLS.."  "..mifontWhite..(mobData.kills or 0), mifontWhite..(mobData.loots or 0)..mifontGold.." "..MI_TXT_COMPACT_LOOTS )
	end

	if (mobData.emptyLoots or mobData.clothCount) and (MobInfoConfig.ShowCloth == 1 or MobInfoConfig.ShowEmpty == 1) then
		local emptyLootsStr = mifontWhite..(mobData.emptyLoots or 0)
		local clothStr = mifontWhite..(mobData.clothCount or 0)
		if mobData.loots then
			emptyLootsStr = emptyLootsStr.." ("..ceil( ((mobData.emptyLoots or 0) / mobData.loots) * 100 ).."%) "
			clothStr = clothStr.." ("..ceil( ((mobData.clothCount or 0) / mobData.loots) * 100 ).."%) "
		end
		GameTooltip:AddDoubleLine( mifontGold..MI_TXT_COMPACT_CLOTH.."     "..clothStr, emptyLootsStr..mifontGold.." "..MI_TXT_COMPACT_EMPTY.."      " )
	end

	local computedIV = MI2_ComputeItemValue( mobData, mobIndex )
	if (mobData.copper or computedIV) and mobData.loots and MobInfoConfig.ShowTotal == 1 then
		local copperAvg = ceil( (mobData.copper or 0) / mobData.loots )
		local itemValueAvg = computedIV and ceil( computedIV / mobData.loots ) or 0
		local totalValue = copperAvg + itemValueAvg
		if totalValue > 0 then
			GameTooltip:AddDoubleLine( mifontGold..MI_TXT_COMPACT_VALUE.."    "..mifontWhite..copper2text( totalValue ), mifontWhite..copper2text( copperAvg )..mifontGold.." "..MI_TXT_COMPACT_COINS )
		end
	end

	if mobData.qualityStr ~= "" and MobInfoConfig.ShowQuality == 1 then
		GameTooltip:AddLine( mifontGold..MI_TXT_COMPACT_QUALITY.."      "..mifontWhite..mobData.qualityStr )
	end

	if mobData.resists and MobInfoConfig.ShowResists == 1 then
		MI2_AddResistToTooltip( mobData.resists, true )
	end

	if mobData.location and MobInfoConfig.ShowLocation == 1 then
		MI2_AddLocationToTooltip( mobData.location )
	end

	if mobData.itemList and (MobInfoConfig.ShowItems == 1 or MobInfoConfig.ShowClothSkin == 1 or MobInfoConfig.ShowQuestLoot == 1) then
		MI2_AddItemsToTooltip( mobData )
	end
end

-----------------------------------------------------------------------------
-- MI2_BuildQualityString()
--
-- Build the loot quality overview: per quality the number of items looted
-- and the chance per loot, e.g. "4(40%) 14(100%)" in the quality colours.
-----------------------------------------------------------------------------
local function MI2_BuildQualityString( mobData, mobIndex )
	local loots = mobData.loots or 1
	if not mobData.itemList then
		MI2_DecodeItemList( nil, mobData, mobIndex or "" )
	end

	local counts = {}
	if mobData.itemList then
		for itemID, amount in pairs(mobData.itemList) do
			local quality = MI2_IsItemCached( itemID ) and C_Item.GetItemQualityByID( itemID )
			if quality then
				counts[quality + 1] = (counts[quality + 1] or 0) + amount
			end
		end
	end

	local parts = {}
	for idx = 1, 6 do
		local count = counts[idx]
		if count and count > 0 then
			local chance = min( ceil( count / loots * 100.0 ), 100 )
			table.insert( parts, MI2_QualityColor[idx]..count.."("..chance.."%) " )
		end
	end
	mobData.qualityStr = table.concat( parts )
end

-----------------------------------------------------------------------------
-- MI2_BuildMobInfoTooltip()
--
-- Add the MobInfo lines for a mob to the GameTooltip.
--   creatureID, mobLevel : the mob (level -1 = unknown level)
--   isDatabaseView       : true for tooltips of the search list and the
--                          database browser. Nothing is recorded then and
--                          there is no live unit.
--   unit                 : unit token the tooltip shows (default "mouseover")
-----------------------------------------------------------------------------
function MI2_BuildMobInfoTooltip( creatureID, mobLevel, isDatabaseView, unit )
	if creatureID == nil or mobLevel == nil then return end
	if not isDatabaseView then
		unit = unit or "mouseover"
		if UnitIsPlayer( unit ) then return end
	else
		unit = nil
	end

	-- a creature the game does not know (yet) may be a short lived summon
	if type(creatureID) == "number" and not MI2_IsKnownCreature( creatureID ) then return end

	local mobIndex = creatureID..":"..mobLevel
	if not isDatabaseView then
		-- a skull mob uses the record of its real level if one exists
		mobIndex, mobLevel = MI2_ResolveMobIndex( creatureID, mobLevel )
		MI2_UpgradeBossLevelEntry( creatureID, mobLevel )
		MI2_RecordLocationAndType( mobIndex )
		MI2_MouseoverIndex = mobIndex
	end

	local mobData = MI2_FetchMobData( mobIndex )

	-- "Combine Same Mobs": add up the records of the levels around this one
	if MobInfoConfig.CombinedMode == 1 and mobLevel > 0 then
		local combined = {}
		MI2_AddTwoMobs( combined, mobData )
		for levelToCombine = mobLevel - 4, mobLevel + 4 do
			local otherIndex = creatureID..":"..levelToCombine
			if levelToCombine ~= mobLevel and MobInfoDB[otherIndex] then
				MI2_AddTwoMobs( combined, MI2_FetchMobData( otherIndex ) )
			end
		end
		mobData = combined
	else
		-- work on a copy so tooltip-only values never end up in the cache
		local copy = {}
		for k, v in pairs(mobData) do copy[k] = v end
		mobData = copy
	end

	MI2_GetUnitBasedMobData( mobIndex, mobData, unit, mobLevel )
	if not mobData.color then mobData.color = { r = 1.0, g = 1.0, b = 1.0 } end
	if mobData.xp and mobData.xp > 0 then
		-- kills needed to reach the next level, counting this one
		local xpToLevel = UnitXPMax("player") - (UnitXP("player") + mobData.xp)
		mobData.mob2Level = ceil( abs( xpToLevel / mobData.xp ) ) + 1
	else
		mobData.xp = nil
	end

	if not isDatabaseView then
		MI2_TooltipUnit = unit
		MI2_WatchMobItems( creatureID, mobData, unit )
	end

	MI2_BuildQualityString( mobData, mobIndex )
	if MobInfoConfig.CompactMode == 1 then
		MI2_CreateCompactTooltip( mobData, mobIndex )
	else
		MI2_CreateNormalTooltip( mobData, mobIndex )
	end
end

-----------------------------------------------------------------------------
-- MI2_BuildItemDataTooltip()
--
-- Add the "Dropped By" list to an item tooltip: up to 8 mobs that drop the
-- item, best drop chance first. All levels of one creature count as one
-- mob. Returns true if lines were added.
-- Creatures whose name is not loaded yet show as "#<id>"; for the
-- GameTooltip their line numbers are remembered so the name can be filled
-- in when it arrives (MI2_UpdateItemTooltipMobName).
-----------------------------------------------------------------------------
MI2_ItemTooltipNameLines = {}
MI2_CreatureRequested = {}

function MI2_BuildItemDataTooltip( itemID, tooltip )
	if MobInfoConfig.ItemTooltip ~= 1 then return end
	local drops = itemID and MI2_GetItemDrops( itemID )
	if not drops then return end
	tooltip = tooltip or GameTooltip

	-- one entry per creature, summed over its levels
	local numMobs = 0
	local byCreature, sortList = {}, {}
	local mobData = {}
	for mobIndex, itemAmount in pairs(drops) do
		mobData.loots = nil
		MI2_DecodeBasicMobData( nil, mobData, mobIndex )

		local mobName = MI2_GetIndexComponents( mobIndex )
		local itemData = byCreature[mobName]
		if not itemData then
			numMobs = numMobs + 1
			itemData = { name = mobName, loots = 0, count = 0 }
			byCreature[mobName] = itemData
			sortList[numMobs] = itemData
		end
		itemData.loots = itemData.loots + (mobData.loots or 0)
		itemData.count = itemData.count + itemAmount
	end
	if numMobs == 0 then return end

	-- mobs looted at least 6 times rank by drop chance; below that, mobs
	-- that were looted more often come first
	for _, itemData in ipairs(sortList) do
		if itemData.loots > 0 then
			itemData.chance = floor( 100.0 * itemData.count / itemData.loots + 0.5 )
			itemData.rating = itemData.chance + min( itemData.loots, 6 ) * 1000
		else
			itemData.chance = itemData.count
			itemData.rating = itemData.chance
		end
	end
	table.sort( sortList, function(a, b)
		if a.rating ~= b.rating then return a.rating > b.rating end
		return a.name < b.name
	end )

	if numMobs == 1 then
		tooltip:AddLine( mifontLightBlue..MI_TXT_DROPPED_BY )
	else
		tooltip:AddLine( mifontLightBlue..string.format( MI_TXT_DROPPED_BY_MANY, numMobs ) )
	end

	local trackNames = (tooltip == GameTooltip)
	if trackNames then MI2_ItemTooltipNameLines = {} end
	local uncachedIDs
	for idx = 1, min( numMobs, MI2_MAX_DROP_LINES ) do
		local data = sortList[idx]
		local creatureID = tonumber( data.name )
		local displayName = MI2_GetMobName( creatureID ) or ("#"..data.name)
		local uncached = creatureID and not C_CreatureInfo.GetCreatureInfoByID( creatureID )
		if uncached and not MI2_CreatureRequested[creatureID] then
			-- request each missing creature only once per session
			MI2_CreatureRequested[creatureID] = true
			uncachedIDs = uncachedIDs or {}
			table.insert( uncachedIDs, creatureID )
		end
		if data.loots > 0 then
			tooltip:AddDoubleLine( mifontLightBlue.."  "..displayName, mifontWhite..data.chance.."% ("..data.count.."/"..data.loots..")" )
		else
			tooltip:AddDoubleLine( mifontLightBlue.."  "..displayName, mifontWhite..data.chance )
		end
		if uncached and trackNames then
			MI2_ItemTooltipNameLines[creatureID] = tooltip:NumLines()
		end
	end

	-- Ask for missing names on the next frame. A cached creature answers at
	-- once, and that answer must not arrive while the tooltip is being built.
	if uncachedIDs then
		C_Timer.After( 0, function()
			for _, creatureID in ipairs(uncachedIDs) do
				MI2_QueueCreatureLoad( creatureID )
			end
		end )
	end
	return true
end

-----------------------------------------------------------------------------
-- MI2_UpdateItemTooltipMobName()
--
-- Replace a "#<id>" placeholder in the open item tooltip with the creature
-- name once it is loaded. The line is edited in place: rebuilding the
-- tooltip would make other addons (e.g. item comparison) rebuild theirs.
-- Returns true if a line was changed.
-----------------------------------------------------------------------------
function MI2_UpdateItemTooltipMobName( creatureID, deferShow )
	local line = MI2_ItemTooltipNameLines[creatureID]
	if not line then return end

	local _, _, itemID = GameTooltip:GetItem()
	if not GameTooltip:IsVisible() or not itemID or itemID ~= MI2_CurrentItemID then return end

	local name = MI2_GetMobName( creatureID )
	if not name then return end
	MI2_ItemTooltipNameLines[creatureID] = nil
	local textLine = _G["GameTooltipTextLeft"..line]
	if textLine and textLine:GetText() == mifontLightBlue.."  #"..creatureID then
		textLine:SetText( mifontLightBlue.."  "..name )
		if not deferShow then GameTooltip:Show() end
		return true
	end
end

-----------------------------------------------------------------------------
-- MI2_UpdateTooltipHealthMana()
--
-- Refresh the health and mana values of the mob tooltip that is open, so
-- they follow the unit while you fight it.
-----------------------------------------------------------------------------
function MI2_UpdateTooltipHealthMana()
	local unit = MI2_TooltipUnit
	if not unit or not (MI2_HealthLine or MI2_ManaLine) or not UnitExists( unit ) then return end
	local compact = MobInfoConfig.CompactMode == 1

	if MI2_HealthLine then
		local mobData = {}
		MI2_GetUnitBasedMobData( MI2_MouseoverIndex, mobData, unit, UnitLevel( unit ) )
		if mobData.healthCur then
			local healthText = MI2_HealthText( mobData )
			if compact then
				_G["GameTooltipTextLeft"..MI2_HealthLine]:SetText( mifontGold..MI_TXT_COMPACT_HEALTH.."    "..mifontWhite..healthText )
			else
				_G["GameTooltipTextRight"..MI2_HealthLine]:SetText( mifontWhite..healthText )
			end
		end
	end

	if MI2_ManaLine then
		local manaText = mifontWhite..MI2_FormatValue( UnitMana( unit ) ).." / "..MI2_FormatValue( UnitManaMax( unit ) )
		if compact then manaText = manaText..mifontGold.." "..MI_TXT_COMPACT_MANA end
		_G["GameTooltipTextRight"..MI2_ManaLine]:SetText( manaText )
	end
end
