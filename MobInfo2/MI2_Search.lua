if not C_Item then return end

--
-- MI2_Search.lua
--
-- The database search of the "Search" options page: finds the mobs (or
-- items) that match the search options, ranks them and hands the result to
-- the page for display.
--

-- current search settings (not saved between sessions)
MI2_SearchOptions = {
	MinLevel = 1, MaxLevel = 65,
	Normal = 1, Rare = 0, Elite = 0, Boss = 0,     -- mob types to include
	MinLoots = 0,
	Name = "",                                     -- the Mob/Item Name box
	MobName = "", ItemName = "",
	ListMode = "Mobs",                             -- "Mobs" or "Items"
	SortMode = "profit",                           -- "profit" or "item"
}

-- The result list. Mob entries: { idx = mobIndex, val = value text,
-- rank = sort value, type = mob type, levelRange, indexes }.
-- Item entries: { itemID, idx = item name, col = colour, val = "" }.
local MI2_SearchResultList = {}
-- items that match the item name filter; nil when no item filter is set
local MI2_ItemsFound = nil
MI2_NumMobsFound = 0

function MI2_GetSearchResults()
	return MI2_SearchResultList
end

-----------------------------------------------------------------------------
-- MI2_SearchForItems()
--
-- Find all recorded items whose name contains the item name filter ("*"
-- matches every item). With enterItemsIntoList the items themselves become
-- the result list (the "Items List" tab).
-----------------------------------------------------------------------------
local function MI2_SearchForItems( itemName, enterItemsIntoList )
	MI2_ItemsFound = nil
	if enterItemsIntoList then
		MI2_SearchResultList = {}
		MI2_NumMobsFound = 0
	end
	if itemName == "" and not enterItemsIntoList then return end

	local filter = string.lower( itemName )
	local matchAll = (itemName == "" or itemName == "*")
	MI2_ItemsFound = {}
	for itemID in pairs(MI2_GetXRefItemTable()) do
		local itemText, itemColor = MI2_GetLootItemString( itemID )
		if matchAll or string.find( string.lower(itemText), filter, 1, true ) then
			MI2_ItemsFound[itemID] = true
			if enterItemsIntoList then
				MI2_NumMobsFound = MI2_NumMobsFound + 1
				MI2_SearchResultList[MI2_NumMobsFound] = { idx = itemText, itemID = itemID, val = "", col = itemColor }
			end
		end
	end
	if itemName == "" then MI2_ItemsFound = nil end

	if enterItemsIntoList then
		table.sort( MI2_SearchResultList, function(a, b)
			if a.idx ~= b.idx then return a.idx < b.idx end
			return a.itemID < b.itemID
		end )
	end
end

-----------------------------------------------------------------------------
-- MI2_CalculateRank()
--
-- Returns "rank, value text" of a mob. Sort mode "profit": average coin
-- plus item value per loot. Sort mode "item": how many of the searched
-- items (or of all items, without an item filter) the mob has dropped.
-----------------------------------------------------------------------------
local function MI2_CalculateRank( mobData, sortMode, mobIndex )
	local rank, value = 0, 0

	if sortMode == "profit" then
		if mobData.loots > 0 then
			local total = (mobData.copper or 0) + (MI2_ComputeItemValue( mobData, mobIndex ) or 0)
			rank = ceil( total / mobData.loots )
			value = copper2text( rank )
		end
	elseif sortMode == "item" then
		for itemID, amount in pairs(mobData.itemList or {}) do
			if not MI2_ItemsFound or MI2_ItemsFound[itemID] then
				rank = rank + amount
			end
		end
		value = rank.."  "
	end
	return rank, value
end

-----------------------------------------------------------------------------
-- MI2_CheckMob()
--
-- Returns the decoded data of a mob if it matches the search options,
-- else nil. Mobs of unknown level (-1) always pass the level check.
-----------------------------------------------------------------------------
local function MI2_CheckMob( mobInfo, mobName, mobLevel )
	if MI2_SearchOptions.MobName ~= "" then
		local displayName = MI2_GetMobName( tonumber(mobName) ) or ("#"..mobName)
		if not string.find( string.lower(displayName), string.lower(MI2_SearchOptions.MobName), 1, true ) then
			return nil
		end
	end
	if mobLevel ~= -1 and (mobLevel < MI2_SearchOptions.MinLevel or mobLevel > MI2_SearchOptions.MaxLevel) then
		return nil
	end

	local mobData = {}
	MI2_DecodeBasicMobData( mobInfo, mobData )
	mobData.loots = mobData.loots or 0
	if mobData.loots < MI2_SearchOptions.MinLoots then return nil end
	local mobType = mobData.mobType
	if not ((MI2_SearchOptions.Normal == 1 and mobType == 1) or (MI2_SearchOptions.Elite == 1 and mobType == 2)
			or (MI2_SearchOptions.Boss == 1 and mobType == 3) or (MI2_SearchOptions.Rare == 1 and mobType == 4)) then
		return nil
	end

	if MI2_ItemsFound then
		-- item filter: the mob must drop at least one of the found items
		MI2_DecodeItemList( mobInfo, mobData )
		local dropsOne = false
		for itemID in pairs(mobData.itemList or {}) do
			if MI2_ItemsFound[itemID] then dropsOne = true break end
		end
		if not dropsOne then return nil end
	elseif MI2_SearchOptions.SortMode == "item" then
		MI2_DecodeItemList( mobInfo, mobData )
	end
	return mobData
end

-----------------------------------------------------------------------------
-- MI2_SearchAndSort()
--
-- Build the list of all mobs that match the search options, best rank first.
-----------------------------------------------------------------------------
function MI2_SearchAndSort()
	MI2_SearchResultList = {}
	MI2_NumMobsFound = 0

	for mobIndex, mobInfo in pairs(MobInfoDB) do
		local mobName, mobLevel = MI2_GetIndexComponents( mobIndex )
		local mobData = mobName and mobLevel and mobIndex ~= "DatabaseVersion:0" and MI2_CheckMob( mobInfo, mobName, mobLevel )
		if mobData then
			local rank, value = MI2_CalculateRank( mobData, MI2_SearchOptions.SortMode, mobIndex )
			MI2_NumMobsFound = MI2_NumMobsFound + 1
			MI2_SearchResultList[MI2_NumMobsFound] = { idx = mobIndex, val = value, rank = rank,
				type = (mobData.mobType ~= 1) and mobData.mobType or nil,
				copper = (mobData.copper or 0), loots = mobData.loots, level = mobLevel }
		end
	end
end

-- best rank first; equal ranks in a fixed order so the list does not jump
local function MI2_SortResults()
	table.sort( MI2_SearchResultList, function(a, b)
		if a.rank ~= b.rank then return a.rank > b.rank end
		return a.idx < b.idx
	end )
end

-----------------------------------------------------------------------------
-- MI2_CombineSearchResultsByID()
--
-- With "Combine Same Mobs" the levels of one creature become one entry
-- that shows the level range. In profit mode value and rank are the
-- average over all its levels.
-----------------------------------------------------------------------------
local function MI2_CombineSearchResultsByID()
	local byID, order = {}, {}

	for _, entry in ipairs(MI2_SearchResultList) do
		local creatureID = MI2_GetIndexComponents( entry.idx )
		local level = entry.level or 0
		local itemValue = 0
		if MI2_SearchOptions.SortMode == "profit" then
			itemValue = MI2_ComputeItemValue( {}, entry.idx ) or 0
		end
		local combined = byID[creatureID]
		if combined then
			if level < combined.minLevel then combined.minLevel = level end
			if level > combined.maxLevel then combined.maxLevel = level end
			if (entry.type or 1) > (combined.type or 1) then combined.type = entry.type end
			combined.totalCopper = combined.totalCopper + entry.copper + itemValue
			combined.totalLoots = combined.totalLoots + entry.loots
			if MI2_SearchOptions.SortMode == "item" then
				combined.rank = combined.rank + entry.rank
				combined.val = combined.rank.."  "
			end
			table.insert( combined.indexes, entry.idx )
		else
			combined = { idx = entry.idx, val = entry.val, rank = entry.rank, type = entry.type,
				minLevel = level, maxLevel = level, indexes = { entry.idx },
				totalCopper = entry.copper + itemValue, totalLoots = entry.loots }
			byID[creatureID] = combined
			table.insert( order, combined )
		end
	end

	for _, e in ipairs(order) do
		e.levelRange = (e.minLevel == e.maxLevel) and tostring( e.minLevel ) or (e.minLevel.."-"..e.maxLevel)
		if MI2_SearchOptions.SortMode == "profit" and e.totalLoots > 0 then
			e.rank = ceil( e.totalCopper / e.totalLoots )
			e.val = copper2text( e.rank )
		end
	end
	MI2_SearchResultList = order
	MI2_NumMobsFound = table.getn( order )
end

-----------------------------------------------------------------------------
-- MI2_UpdateSearchResultList()
--
-- Run the search with the current options and show the result.
-----------------------------------------------------------------------------
function MI2_UpdateSearchResultList()
	local itemsMode = (MI2_SearchOptions.ListMode == "Items")
	-- the name box searches items in the Items List and when sorting by
	-- item count, otherwise it searches mob names
	local searchItems = itemsMode or MI2_SearchOptions.SortMode == "item"
	MI2_SearchOptions.MobName = searchItems and "" or MI2_SearchOptions.Name
	MI2_SearchOptions.ItemName = searchItems and MI2_SearchOptions.Name or ""
	MI2_SearchForItems( MI2_SearchOptions.ItemName, itemsMode )

	if not itemsMode then
		MI2_SearchAndSort()
		if MobInfoConfig.CombinedMode == 1 then
			MI2_CombineSearchResultsByID()
		end
		MI2_SortResults()
	end
	MI2_DisplaySearchResult( MI2_SearchOptions.ListMode )
end

-- Typing in a search box would otherwise search the whole database on
-- every key press. The search is delayed a little instead, so a burst of
-- key presses causes one search.
local MI2_SearchScheduled = false
function MI2_RequestSearchUpdate()
	if MI2_SearchScheduled then return end
	MI2_SearchScheduled = true
	C_Timer.After( 0.2, function()
		MI2_SearchScheduled = false
		MI2_UpdateSearchResultList()
	end )
end

-----------------------------------------------------------------------------
-- MI2_SetSearchOption()
--
-- Store a new value of one search option (from the controls of the Search
-- page) and search again. Levels below 1 are raised to 1.
-----------------------------------------------------------------------------
function MI2_SetSearchOption( optionName, value )
	local old = MI2_SearchOptions[optionName]
	if type(old) == "number" then
		value = tonumber(value) or 0
		if (optionName == "MinLevel" or optionName == "MaxLevel") and value < 1 then value = 1 end
	end
	if old == value then return end
	MI2_SearchOptions[optionName] = value
	if optionName == "Name" then
		MI2_RequestSearchUpdate()
	else
		MI2_UpdateSearchResultList()
	end
end

-----------------------------------------------------------------------------
-- MI2_GetSearchResultText()
--
-- The name column of one result line. Mobs show their name, level (or
-- level range) and type: "+" elite, "(R)" rare, "++" boss.
-----------------------------------------------------------------------------
function MI2_GetSearchResultText( entry )
	if entry.itemID then
		-- read again: name and colour may have arrived since the search
		local name, color = MI2_GetLootItemString( entry.itemID )
		return color..name
	end
	local resultID, resultLevel = MI2_GetIndexComponents( entry.idx )
	local name = MI2_GetMobName( tonumber(resultID) ) or ("#"..resultID)
	local levelStr = entry.levelRange or resultLevel
	if entry.type == 3 then
		return name.." ++"
	elseif entry.type == 2 then
		return name.." "..levelStr.."+"
	elseif entry.type == 4 then
		return name.." "..levelStr.." ("..MI_TXT_COMPACT_RARE..")"
	end
	return name.." "..levelStr
end

-----------------------------------------------------------------------------
-- MI2_ShowSearchResultTooltip()
--
-- Show the tooltip of a result line: the full MobInfo tooltip of a mob
-- (name coloured by difficulty) or the item tooltip.
-----------------------------------------------------------------------------
function MI2_ShowSearchResultTooltip( entry )
	if not entry then return end
	GameTooltip_SetDefaultAnchor( GameTooltip, UIParent )

	if entry.itemID then
		GameTooltip:SetHyperlink( "item:"..entry.itemID )
	else
		local mobID, mobLevel = MI2_GetIndexComponents( entry.idx )
		local name = MI2_GetMobName( tonumber(mobID) ) or ("#"..mobID)
		local levelStr = entry.levelRange or mobLevel

		local nameColor
		if entry.type == 3 or mobLevel == -1 then
			nameColor = mifontDiffRed      -- boss or unknown (skull) level
		else
			local diff = (UnitLevel("player") or 1) - mobLevel
			if diff >= 6 then
				nameColor = mifontDiffGray
			elseif diff >= 3 then
				nameColor = mifontDiffGreen
			elseif diff > -3 then
				nameColor = mifontYellow
			elseif diff > -5 then
				nameColor = mifontDiffOrange
			else
				nameColor = mifontDiffRed
			end
		end

		local caption = nameColor..name.."|r  "
		if entry.type == 3 then
			caption = caption.."++"
		elseif entry.type == 2 then
			caption = caption..levelStr.."+"
		elseif entry.type == 4 then
			caption = caption..levelStr.." ("..MI_TXT_COMPACT_RARE..")"
		else
			caption = caption..levelStr
		end
		GameTooltip:SetText( caption )
		MI2_BuildMobInfoTooltip( tonumber(mobID) or mobID, mobLevel, true )
	end
	GameTooltip:Show()
end

-----------------------------------------------------------------------------
-- MI2_DeleteSearchResultMobs()
--
-- Delete every mob of the result list from the database (the confirmed
-- "DELETE" button). A combined entry deletes all its levels.
-----------------------------------------------------------------------------
function MI2_DeleteSearchResultMobs()
	if MI2_SearchOptions.ListMode ~= "Mobs" then return end
	local deleted = 0
	for _, entry in ipairs(MI2_SearchResultList) do
		for _, mobIndex in ipairs(entry.indexes or { entry.idx }) do
			MI2_DeleteMobData( mobIndex )
			deleted = deleted + 1
		end
	end
	chattext( string.format( MI_TXT_SEARCH_DELETED, deleted ) )
	MI2_UpdateSearchResultList()
	MI2_RefreshDatabasePage()
end