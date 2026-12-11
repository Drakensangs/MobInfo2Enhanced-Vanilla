if not C_Item then return end

--
-- MI2_Slash.lua
--
-- The /mi2 command, changing options, and the actions
-- behind the buttons of the options pages: tooltip presets, deleting,
-- trimming and importing database content.
--

-- options that hold a text
local MI2_TextOptions = { ItemFilter = true }

local MI2_DeleteMode = ""

-----------------------------------------------------------------------------
-- Tooltip presets
--
-- The four buttons at the top of the Tooltip page switch a whole set of
-- "show" options at once.
-----------------------------------------------------------------------------
local MI2_ShowOptions = { "ShowClass", "ShowHealth", "ShowMana", "ShowKills", "ShowDamage", "ShowXp",
	"ShowNo2lev", "ShowLoots", "ShowEmpty", "ShowCoin", "ShowIV", "ShowTotal", "ShowQuality", "ShowCloth",
	"ShowItems", "ShowLocation", "ShowClothSkin", "ShowQuestLoot", "ShowResists" }
local MI2_QualityOptions = { "ShowQualPoor", "ShowQualCommon", "ShowQualUncommon", "ShowQualRare",
	"ShowQualEpic", "ShowQualLegendary" }

-- set all "show" options to off, then switch the listed ones on
local function MI2_ApplyPreset( enabled )
	for _, option in ipairs(MI2_ShowOptions) do
		MobInfoConfig[option] = 0
	end
	for _, option in ipairs(enabled) do
		MobInfoConfig[option] = 1
	end
end

function MI2_SlashAction_Default()
	MI2_ApplyPreset( { "ShowClass", "ShowHealth", "ShowDamage", "ShowLoots", "ShowXp", "ShowNo2lev", "ShowQuality",
		"ShowCloth", "ShowTotal", "ShowItems", "ShowLocation", "ShowClothSkin", "ShowQuestLoot", "ShowResists" } )
end

function MI2_SlashAction_Minimal()
	MI2_ApplyPreset( { "ShowClass", "ShowHealth", "ShowNo2lev", "ShowTotal" } )
end

function MI2_SlashAction_AllOn()
	MI2_ApplyPreset( MI2_ShowOptions )
	MobInfoConfig.AbbrevHP = 1
	for _, option in ipairs(MI2_QualityOptions) do MobInfoConfig[option] = 1 end
end

function MI2_SlashAction_AllOff()
	MI2_ApplyPreset( {} )
	MobInfoConfig.AbbrevHP = 0
	for _, option in ipairs(MI2_QualityOptions) do MobInfoConfig[option] = 0 end
end

-----------------------------------------------------------------------------
-- Deleting data
-----------------------------------------------------------------------------
-- ask "Do you really want to ...?" and run onAccept if confirmed
local function MI2_Confirm( text, onAccept )
	StaticPopupDialogs["MOBINFO_CONFIRMATION"].text = text
	StaticPopupDialogs["MOBINFO_CONFIRMATION"].OnAccept = onAccept
	StaticPopup_Show( "MOBINFO_CONFIRMATION" )
end

-- delete the mob data and the health value of the current target
function MI2_SlashAction_ClearTarget()
	local index = MI2_Target.mobIndex
	if not index then return end
	MI2_MobHealth_ClearTargetData()
	MI2_DeleteMobData( index )
	MI2_Target = {}
	MI2_OnTargetChanged()
	chattext( string.format( MI_TXT_TARGET_DELETED, mifontGreen..index..mifontWhite ) )
end

-- the confirmed delete of a whole database
function MI2_Slash_ClearAllConfirmed()
	if MI2_DeleteMode == "MobDb" then
		MI2_DeleteAllMobData()
		MobInfoConfig.ImportSignature = ""
	elseif MI2_DeleteMode == "HealthDb" then
		MI2_MobHealth_Reset()
	elseif MI2_DeleteMode == "PlayerDb" then
		MobHealthPlayerDB = {}
	end
	local databaseNames = { MobDb = MI_TXT_DB_MOBS, HealthDb = MI_TXT_DB_HEALTH, PlayerDb = MI_TXT_DB_PLAYERS }
	chattext( string.format( MI_TXT_DATABASE_DELETED, databaseNames[MI2_DeleteMode] or MI2_DeleteMode ) )
	MI2_Target = {}
	MI2_OnTargetChanged()
	MI2_RefreshSearchPage()
end

local function MI2_ConfirmClear( mode, optionName )
	MI2_DeleteMode = mode
	MI2_Confirm( MI_TXT_CLR_ALL_CONFIRM.."'"..MI2_OPTIONS[optionName].help.."' ?", MI2_Slash_ClearAllConfirmed )
end

function MI2_SlashAction_ClearMobDb()    MI2_ConfirmClear( "MobDb", "MI2_OptClearMobDb" ) end
function MI2_SlashAction_ClearHealthDb() MI2_ConfirmClear( "HealthDb", "MI2_OptClearHealthDb" ) end
function MI2_SlashAction_ClearPlayerDb() MI2_ConfirmClear( "PlayerDb", "MI2_OptClearPlayerDb" ) end

function MI2_SlashAction_DeleteSearch()
	MI2_Confirm( string.format( MI_TXT_DEL_SEARCH_CONFIRM, MI2_NumMobsFound ), MI2_DeleteSearchResultMobs )
end

-----------------------------------------------------------------------------
-- MI2_Slash_TrimDownConfirmed()
--
-- "Minimize Mob Database Size": remove everything that the recording
-- options no longer record, critters if they are not recorded, loot items
-- below the recorded quality, and records that end up empty.
-----------------------------------------------------------------------------
function MI2_Slash_TrimDownConfirmed()
	local minQuality = (MobInfoConfig.ItemsQuality or 1) - 1
	for idx, mobInfo in pairs(MobInfoDB) do
		local isMob = (idx ~= "DatabaseVersion:0")
		if isMob and MI2_SkipCritter( idx ) then
			MobInfoDB[idx] = nil
		elseif isMob then
			if MobInfoConfig.SaveBasicInfo == 0 then mobInfo.bi = nil end
			if MobInfoConfig.SaveLocation == 0 then mobInfo.ml = nil end
			if MobInfoConfig.SaveResist == 0 then mobInfo.re = nil end
			if MobInfoConfig.SaveCharData == 0 then MI2_RemoveCharData( mobInfo ) end
			if MobInfoConfig.SaveItems == 0 then
				mobInfo.il = nil
			elseif mobInfo.il and minQuality > 0 then
				local mobData = {}
				MI2_DecodeItemList( mobInfo, mobData )
				local changed = false
				for itemID in pairs(mobData.itemList or {}) do
					local quality = MI2_IsItemCached( itemID ) and C_Item.GetItemQualityByID( itemID )
					if quality and quality < minQuality then
						mobData.itemList[itemID] = nil
						changed = true
					end
				end
				if changed then
					MI2_StoreLootItems( idx, mobData )
				end
			end
			if not next(mobInfo) then MobInfoDB[idx] = nil end
		end
	end

	if MobInfoConfig.SaveCharData == 0 then
		MI2_CharTable = { charCount = 0 }
		MI2_SetPlayerName()
	end

	MI2_ClearMobCache()
	MI2_BuildXRefItemTable()
	MI2_RefreshSearchPage()
	MI2_RefreshDatabasePage()
end

function MI2_SlashAction_TrimDownMobData()
	MI2_Confirm( MI_TXT_TRIM_DOWN_CONFIRM, MI2_Slash_TrimDownConfirmed )
end

-----------------------------------------------------------------------------
-- Import
--
-- "Start the Import" adds the database that ships with the addon
-- (MobInfoDB_Import, see MI2_PrepareForImport) to your own database.
-- Character specific data is never imported. A mob you already know is
-- merged, unless "Import only unknown Mobs" is on.
-----------------------------------------------------------------------------
local function MI2_UpdateMob( mobIndex, newMobInfo )
	local existingMobInfo = MobInfoDB[mobIndex]
	local existingMobData, newMobData = { resists = {} }, { resists = {} }
	MI2_GetMobDataFromMobInfo( existingMobInfo, existingMobData )
	MI2_GetMobDataFromMobInfo( newMobInfo, newMobData )
	MI2_AddTwoMobs( existingMobData, newMobData )
	MI2_StoreAllMobData( existingMobData, nil, nil, MI2_PlayerName, mobIndex )
	MI2_UncacheMob( mobIndex )

	-- health: keep the more exact of the two values
	if newMobInfo.mh then
		if not existingMobInfo.mh then
			existingMobInfo.mh = newMobInfo.mh
		else
			local _, oldPct = MI2_HpDecode( existingMobInfo.mh )
			local _, newPct = MI2_HpDecode( newMobInfo.mh )
			if newPct and oldPct and newPct > 90 and newPct > oldPct then
				existingMobInfo.mh = newMobInfo.mh
			end
		end
	end
end

function MI2_SlashAction_ImportMobData()
	if type(MobInfoDB_Import) ~= "table" then return end
	local newMobs, knownMobs = 0, 0

	chattext( MI_TXT_IMPORT_START )
	for mobIndex, mobInfo in pairs(MobInfoDB_Import) do
		MI2_RemoveCharData( mobInfo )
		if MobInfoDB[mobIndex] then
			knownMobs = knownMobs + 1
			if MobInfoConfig.ImportOnlyNew == 0 then
				MI2_UpdateMob( mobIndex, mobInfo )
			end
		elseif not MI2_SkipCritter( mobIndex ) then
			MobInfoDB[mobIndex] = mobInfo
			newMobs = newMobs + 1
		end
	end

	chattext( string.format( MI_TXT_IMPORT_NEW, newMobs ) )
	if MobInfoConfig.ImportOnlyNew == 0 then
		chattext( string.format( MI_TXT_IMPORT_UPDATED, knownMobs ) )
	else
		chattext( string.format( MI_TXT_IMPORT_SKIPPED, knownMobs ) )
	end

	-- the import data is used up: remember that and free its memory
	MobInfoConfig.ImportSignature = MI2_Import_Signature
	MobInfoDB_Import = nil

	MI2_BuildXRefItemTable()
	MI2_PreloadItems()
	MI2_PreloadCreatureNames()
	MI2_RefreshSearchPage()
	MI2_RefreshDatabasePage()
end

-----------------------------------------------------------------------------
-- MI2_SetOption()
--
-- Change one option and apply it. "optionName" is the name without the
-- "MI2_Opt" prefix, e.g. "ShowHealth". The kind of option decides what
-- "value" means:
--   switch : value is ignored, the option toggles between on and off
--   number : value is the new number (kept inside the allowed range)
--   text   : value is the new text
--   action : the function MI2_SlashAction_<optionName> runs
-- Returns the new value, or nil for an unknown option.
-----------------------------------------------------------------------------
function MI2_SetOption( optionName, value )
	local newValue
	if MI2_NumberOptions[optionName] then
		local range = MI2_NumberOptions[optionName]
		if not tonumber(value) then return nil end
		newValue = floor( tonumber(value) + 0.5 )
		newValue = max( range[1], min( range[2], newValue ) )
		MobInfoConfig[optionName] = newValue

	elseif MI2_TextOptions[optionName] then
		newValue = tostring( value or "" )
		MobInfoConfig[optionName] = newValue

	elseif type(MobInfoConfig[optionName]) == "number" then
		newValue = (MobInfoConfig[optionName] == 0) and 1 or 0
		MobInfoConfig[optionName] = newValue
		if optionName == "ShowMinimapButton" then MI2_UpdateMinimapButton() end
		-- recording options decide which game events are needed
		MI2_InitializeEventTable()

	else
		local actionHandler = _G["MI2_SlashAction_"..optionName]
		if type(actionHandler) ~= "function" then return nil end
		actionHandler()
		newValue = true
	end

	MI2_MobHealth_SetPos()
	MI2_RefreshOptionPages()
	return newValue
end

-----------------------------------------------------------------------------
-- /mi2 opens or closes the options
-----------------------------------------------------------------------------
function MI2_SlashInit()
	SlashCmdList["MOBINFO"] = MI2_ToggleOptions
	SLASH_MOBINFO1 = "/mi2"
end
