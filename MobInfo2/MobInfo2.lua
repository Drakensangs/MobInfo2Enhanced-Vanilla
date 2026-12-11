--
-- MobInfo2.lua
--
-- Core of MobInfo2: the mob database (reading, writing, upgrading), the
-- item cross reference used by item tooltips, and the functions that record
-- what you learn about a mob (kills, damage, loot, location).
--
-- MobInfo2 is the continuation of "MobInfo" by Dizzarian combined with
-- "MobHealth2" by Wyv, maintained by Skeeve. Enhanced version by Drakensangs.
-- This version requires ClassicAPI.
--

miVersionNo = ' 3.4'

-- ClassicAPI is required. Without it every other file stops loading and the
-- player gets one clear chat message after login.
if not C_Item then
	local f = CreateFrame("Frame")
	f:RegisterEvent("PLAYER_LOGIN")
	f:SetScript("OnEvent", function()
		local locale = GetLocale()
		local msg
		if locale == "deDE" then
			msg = "|cffff2020MobInfo2:|r ClassicAPI ist nicht installiert. Das Addon funktioniert ohne es nicht. Bitte installiere ClassicAPI und starte das Spiel neu."
		elseif locale == "frFR" then
			msg = "|cffff2020MobInfo2:|r ClassicAPI n'est pas installé. L'addon ne peut pas fonctionner sans lui. Veuillez installer ClassicAPI et redémarrer le jeu."
		elseif locale == "zhTW" then
			msg = "|cffff2020MobInfo2:|r 未安裝 ClassicAPI。若無此附加元件，本插件將無法運作。請安裝 ClassicAPI 並重新啟動遊戲。"
		elseif locale == "zhCN" then
			msg = "|cffff2020MobInfo2:|r 未安装 ClassicAPI。没有它插件将无法运行。请安装 ClassicAPI 并重新启动游戏。"
		elseif locale == "esES" or locale == "esMX" then
			msg = "|cffff2020MobInfo2:|r ClassicAPI no está instalado. El addon no funcionará sin él. Por favor instala ClassicAPI y reinicia el juego."
		elseif locale == "koKR" then
			msg = "|cffff2020MobInfo2:|r ClassicAPI가 설치되지 않았습니다. 이 애드온은 ClassicAPI 없이는 작동하지 않습니다. ClassicAPI를 설치하고 게임을 다시 시작하십시오."
		else
			msg = "|cffff2020MobInfo2:|r ClassicAPI is not installed. The addon will not function without it. Please install ClassicAPI and restart the game."
		end
		DEFAULT_CHAT_FRAME:AddMessage(msg)
	end)
	return
end

-----------------------------------------------------------------------------
-- Database format
--
-- MobInfoDB["<creatureID>:<level>"] = {
--     bi = "loots/emptyLoots/copper/itemValue/clothCount/mobType/skinCount",
--     il = "itemID:amount/itemID/...",        loot items (amount 1 is omitted)
--     ml = "areaID/areaID/...",               zones the mob was seen in
--     mh = "points/percent",                  health estimate (MI2_Health.lua)
--     re = "ar,arHits/fi,fiHits/...",         resists and hits per spell school
--     c1 = "kills/minDmg/maxDmg/dps/xp",      one entry per character ("c<n>")
-- }
-- Level -1 means "level unknown" (skull mobs and world bosses).
-- MI2_CharTable maps "realm:character" to the short "c<n>" key.
-----------------------------------------------------------------------------
MI2_DB_VERSION = 15
MI2_DB_SV = 1
-- oldest database version that can still be imported
MI2_IMPORT_DB_VERSION = 9

local MI2_MAX_LEVEL = 63          -- highest creature level in the game
local MI2_CACHE_SIZE = 30         -- number of decoded mob records kept in memory

local MI2_MobCache = {}           -- [mobIndex] = decoded record, [1..30] = mobIndex (ring)
local MI2_MobCacheIdx = 1
local MI2_XRefItemTable = {}      -- [itemID] = { [mobIndex] = amount looted }
local MI2_RecentCorpses = {}      -- [corpse GUID] = { loot = true, skin = true }
local MI2_CorpseOrder = {}        -- the remembered corpse GUIDs, oldest first

-----------------------------------------------------------------------------
-- MI2_MobHpDB
--
-- Lets the health module read and write health estimates as if they were in
-- a flat table (MI2_MobHpDB[mobIndex]), while the value really lives in the
-- "mh" field of the mob record.
-----------------------------------------------------------------------------
MI2_MobHpDB = {}
setmetatable(MI2_MobHpDB, {
	__index = function(t, key)
		local mobInfo = MobInfoDB and MobInfoDB[key]
		if mobInfo then return mobInfo.mh end
		return nil
	end,
	__newindex = function(t, key, value)
		if not MobInfoDB then return end
		if value ~= nil and MI2_SkipCritter( key ) then return end
		local mobInfo = MobInfoDB[key]
		if not mobInfo then
			-- clearing a value must not create an empty record
			if value == nil then return end
			mobInfo = {}
			MobInfoDB[key] = mobInfo
		end
		mobInfo.mh = value
	end,
})

-- Skinning loot (item IDs): leather, hides, scales. A loot window whose
-- first item is one of these counts as a skinning loot.
-- "Shiny Fish Scales" (17057) is left out because it is also normal loot.
local miSkinLoot = { [2934]=1, [2318]=1, [2319]=1, [4234]=1, [4304]=1, [8170]=1,
					[15423]=1,[15417]=1,[15422]=1,[15419]=1,[17012]=1, [5082]=1, [25699]=1,
					[21887]=1,[25649]=1,[20499]=1,[20498]=1,[25700]=1,[25707]=1,
					  [783]=1, [4232]=1, [4235]=1, [8169]=1, [8171]=1, [7428]=1, [8368]=1,
					 [8154]=1, [7287]=1, [8167]=1, [7286]=1,[12607]=1,
					[15416]=1,[15415]=1,[15414]=1,[15412]=1, [8165]=1,[15408]=1,
					 [6470]=1, [6471]=1, [7392]=1,
					[23107]=1,[24189]=1,[21929]=1 }

-- Cloth loot: Linen, Wool, Silk, Mageweave, Felcloth, Runecloth, Mooncloth, Netherweave
local miClothLoot = { [2589]=1, [2592]=1, [4306]=1, [4338]=1, [14256]=1, [14047]=1, [14342]=1, [21877]=1 }

-- Meat found in clams. A loot window holding one of these belongs to a clam
-- that was opened from the bags, not to a mob.
local miClamLoot = { [5503]=1, [5504]=1, [7974]=1, [15924]=1 }

-- Near identical items (the "Green Hills of Stranglethorn" pages) that are
-- shown as one line in the mob tooltip. The value becomes the ID of the
-- first page seen, which then stands for all of them.
local MI2_ItemCollapseList = { [2725]=0, [2728]=0, [2730]=0, [2732]=0,
							   [2734]=0, [2735]=0, [2738]=0, [2740]=0, [2742]=0,
							   [2745]=0, [2748]=0, [2749]=0, [2750]=0, [2751]=0 }

-- text colours
mifontItemBlue = "|cff2060ff"
mifontLightBlue = "|cff00e0ff"
mifontGreen = "|cff00ff00"
mifontRed = "|cffff0000"
mifontLightRed = "|cffff8080"
mifontGold = "|cffffcc00"
mifontGray = "|cff888888"
mifontDiffGray   = "|cff808080"
mifontDiffGreen  = "|cff40bf40"
mifontDiffOrange = "|cffff8040"
mifontDiffRed	 = "|cffff1a1a"
mifontWhite = "|cffffffff"
mifontSubWhite = "|cffbbbbbb"
mifontMageta = "|cffe040ff"
mifontYellow  = "|cffffff00"
mifontOrange = "|cffff7000"
-- index = item quality + 1 (1 = Poor ... 6 = Legendary)
MI2_QualityColor = { [1]=mifontGray, [2]=mifontWhite, [3]=mifontGreen, [4]=mifontItemBlue, [5]=mifontMageta, [6]=mifontOrange, [7]=mifontRed }

-- colours of the spell schools in the resistance lines
MI2_SpellSchoolColors = {
	ar = "|cffff80ff",	-- Arcane
	fi = "|cffff4000",	-- Fire
	fr = "|cff4080ff",	-- Frost
	ho = "|cffffcc00",	-- Holy
	na = "|cff40ff40",	-- Nature
	sh = "|cff8040ff",	-- Shadow
}

-----------------------------------------------------------------------------
-- chattext()
--
-- Print a MobInfo2 message to the main chat frame.
-----------------------------------------------------------------------------
function chattext(txt)
	if DEFAULT_CHAT_FRAME then
		DEFAULT_CHAT_FRAME:AddMessage( mifontLightBlue.."<MI2> "..txt )
	end
end

-----------------------------------------------------------------------------
-- MI2_GetIndexComponents()
--
-- Split a mob index ("creatureID:level") into its two parts. The level is
-- returned as a number. Returns nil for an index that has no ":".
-----------------------------------------------------------------------------
function MI2_GetIndexComponents( mobIndex )
	local _, _, mobName, mobLevel = string.find( mobIndex, "(.+):(.+)$" )
	return mobName, tonumber(mobLevel)
end

-----------------------------------------------------------------------------
-- MI2_GetIndexCreatureID()
--
-- The creature ID of a mob index as a number, or nil for an old index that
-- still starts with the mob name.
-----------------------------------------------------------------------------
function MI2_GetIndexCreatureID( mobIndex )
	return tonumber( string.match( mobIndex, "^(%d+):" ) )
end

-----------------------------------------------------------------------------
-- MI2_GetMobName()
--
-- Name of a creature from the game's creature cache. Returns nil while the
-- creature is not cached (callers then show "#<id>"), "?" without an ID.
-----------------------------------------------------------------------------
function MI2_GetMobName( creatureID )
	if not creatureID then return "?" end
	local info = C_CreatureInfo.GetCreatureInfoByID( creatureID )
	return info and info.name
end

-----------------------------------------------------------------------------
-- MI2_RankToMobType()
--
-- Convert the creature rank of the game (0 normal, 1 elite, 2 rare elite,
-- 3 world boss, 4 rare) into the MobInfo mob type
-- (1 normal, 2 elite, 3 boss, 4 rare).
-----------------------------------------------------------------------------
function MI2_RankToMobType( rank )
	if rank == 0 then return 1 end
	if rank == 4 then return 4 end
	if rank == 3 then return 3 end
	return 2
end

-----------------------------------------------------------------------------
-- MI2_FindKnownLevel()
--
-- Highest real level (1..63) this creature has a database record for, as
-- "index, level". Returns nil if only a "-1" record or no record exists.
-----------------------------------------------------------------------------
function MI2_FindKnownLevel( creatureID )
	local prefix = creatureID..":"
	for lv = MI2_MAX_LEVEL, 1, -1 do
		local key = prefix..lv
		if MobInfoDB[key] then return key, lv end
	end
end

-----------------------------------------------------------------------------
-- MI2_IsKnownCreature()
--
-- True if the creature is in the game's creature cache or already has a
-- database record. A creature that is neither may be a short lived summon,
-- so nothing is recorded or shown for it until the game has loaded it.
-----------------------------------------------------------------------------
local MI2_KnownCreatures = {}

function MI2_IsKnownCreature( creatureID )
	if MI2_KnownCreatures[creatureID] then return true end
	if C_CreatureInfo.GetCreatureInfoByID( creatureID )
			or MobInfoDB[creatureID..":-1"] or MI2_FindKnownLevel( creatureID ) then
		MI2_KnownCreatures[creatureID] = true
		return true
	end
	return false
end

-----------------------------------------------------------------------------
-- MI2_MigrateMobEntry()
--
-- Databases written by old versions use "name:level" as the index. When a
-- mob is seen its ID and name are both known, so an old record is renamed to
-- "id:level" here.
--
-- For a mob of unknown level (-1) the function returns the index to use:
-- the record of the highest known real level, or "id:-1" if there is none.
-- For all other mobs it returns nothing.
-----------------------------------------------------------------------------
function MI2_MigrateMobEntry( creatureID, mobName, mobLevel )
	if mobName then
		local oldKey = mobName..":"..mobLevel
		local newKey = creatureID..":"..mobLevel
		if oldKey ~= newKey and MobInfoDB[oldKey] and not MobInfoDB[newKey] then
			MobInfoDB[newKey] = MobInfoDB[oldKey]
			MobInfoDB[oldKey] = nil
			MI2_MobCache[newKey] = MI2_MobCache[oldKey]
			MI2_MobCache[oldKey] = nil
		end
	end

	if mobLevel == -1 then
		return (MI2_ResolveMobIndex( creatureID, mobLevel ))
	end
end

-----------------------------------------------------------------------------
-- MI2_ResolveMobIndex()
--
-- The database index to use for a creature of a given level, returned as
-- "index, level". A skull mob (level -1) uses the record of its highest
-- known real level if there is one. World bosses always stay at level -1.
-----------------------------------------------------------------------------
function MI2_ResolveMobIndex( creatureID, mobLevel )
	if mobLevel == -1 then
		local info = C_CreatureInfo.GetCreatureInfoByID( creatureID )
		if not info or info.rank ~= 3 then
			local knownIndex, knownLevel = MI2_FindKnownLevel( creatureID )
			if knownIndex then return knownIndex, knownLevel end
		end
	end
	return creatureID..":"..mobLevel, mobLevel
end

-----------------------------------------------------------------------------
-- MI2_UpgradeBossLevelEntry()
--
-- A mob that was first met as a skull mob has a record at level -1. Once
-- its real level is known that record is merged into the record of the real
-- level and removed. World bosses keep their -1 record.
-----------------------------------------------------------------------------
function MI2_UpgradeBossLevelEntry( creatureID, mobLevel )
	if mobLevel == -1 then return end
	local oldKey = creatureID..":-1"
	local oldInfo = MobInfoDB[oldKey]
	if not oldInfo then return end
	local oldData = MI2_FetchMobData( oldKey )
	if oldData.mobType == 3 then return end

	local newKey = creatureID..":"..mobLevel
	local newInfo = MobInfoDB[newKey]
	if newInfo then
		-- merge everything, including items, character data and resists
		local newData = MI2_FetchMobData( newKey )
		MI2_AddTwoMobs( newData, oldData )
		MI2_StoreAllMobData( newData, nil, nil, MI2_PlayerName, newKey )
		if not newInfo.mh then newInfo.mh = oldInfo.mh end
	else
		MobInfoDB[newKey] = oldInfo
	end
	MobInfoDB[oldKey] = nil
	MI2_MobCache[oldKey] = nil
	if not newInfo then MI2_MobCache[newKey] = nil end
end

-----------------------------------------------------------------------------
-- MI2_GetMobDataFromMobInfo()
--
-- Decode a complete database record ("mobInfo") into a mob data table.
-----------------------------------------------------------------------------
function MI2_GetMobDataFromMobInfo( mobInfo, mobData )
	MI2_DecodeBasicMobData( mobInfo, mobData )
	MI2_DecodePlayerSpecificData( mobInfo, mobData, MI2_PlayerName )
	MI2_DecodeMobLocation( mobInfo, mobData )
	MI2_DecodeItemList( mobInfo, mobData )
	MI2_DecodeResists( mobInfo, mobData )
end

-----------------------------------------------------------------------------
-- MI2_GetUnitBasedMobData()
--
-- Add the values that come from a live unit (health, mana, class) and the
-- difficulty colour to a mob data table. Without a unit (database browser
-- and search tooltips) only the recorded maximum health is filled in.
-----------------------------------------------------------------------------
function MI2_GetUnitBasedMobData( mobIndex, mobData, unitId, mobLevel )
	local mobPPP = MobHealth_PPP( mobIndex )
	local knownMax = mobPPP > 0 and floor( mobPPP * 100 + 0.5 ) or nil

	mobData.class, mobData.healthCur, mobData.healthMax = nil, nil, knownMax
	mobData.manaCur, mobData.manaMax = nil, nil

	if unitId and UnitExists( unitId ) then
		mobData.class = UnitClass( unitId )
		local unitHpMax = UnitHealthMax( unitId )
		if unitHpMax == 100 then
			-- the server only sends health as a percentage
			if MobInfoConfig.SaveMobHp == 0 or not knownMax then
				mobData.healthCur = UnitHealth( unitId )
				mobData.healthMax = 100
			else
				mobData.healthCur = floor( mobPPP * UnitHealth( unitId ) + 0.5 )
			end
		else
			-- the server sends real health values
			mobData.healthCur = UnitHealth( unitId )
			mobData.healthMax = unitHpMax
		end
		mobData.manaCur = UnitMana( unitId )
		mobData.manaMax = UnitManaMax( unitId )
	elseif knownMax then
		-- 0 means "no live unit": the tooltip then shows the maximum only
		mobData.healthCur = 0
	end

	mobData.color = GetDifficultyColor( mobLevel )
end

-----------------------------------------------------------------------------
-- MI2_FetchMobData()
--
-- Return the decoded record of a mob. The last 30 records are kept in a
-- small cache. The returned table is shared: the recording functions change
-- it and write it back to the database, so callers that only want to read
-- must not modify it.
-----------------------------------------------------------------------------
function MI2_FetchMobData( mobIndex )
	local mobData = MI2_MobCache[mobIndex]
	if mobIndex and not mobData then
		local mobInfo = MobInfoDB[mobIndex]
		mobData = { mobType=1, resists={} }
		if mobInfo then
			MI2_GetMobDataFromMobInfo( mobInfo, mobData )
		end
		MI2_MobCache[mobIndex] = mobData

		-- reuse the oldest ring slot, dropping the record it pointed to
		local oldMob = MI2_MobCache[MI2_MobCacheIdx]
		if oldMob and oldMob ~= mobIndex then
			MI2_MobCache[oldMob] = nil
		end
		MI2_MobCache[MI2_MobCacheIdx] = mobIndex
		MI2_MobCacheIdx = MI2_MobCacheIdx + 1
		if MI2_MobCacheIdx > MI2_CACHE_SIZE then
			MI2_MobCacheIdx = 1
		end
	end
	return mobData
end

-----------------------------------------------------------------------------
-- MI2_UncacheMob()
--
-- Drop one mob (or with a creature ID: all levels of that creature) from
-- the record cache so the next read decodes the database record again.
-----------------------------------------------------------------------------
function MI2_UncacheMob( mobIndex, creatureID )
	if mobIndex then MI2_MobCache[mobIndex] = nil end
	if creatureID then
		local prefix = creatureID..":"
		local len = string.len( prefix )
		for key in pairs(MI2_MobCache) do
			if type(key) == "string" and string.sub( key, 1, len ) == prefix then
				MI2_MobCache[key] = nil
			end
		end
	end
end

-----------------------------------------------------------------------------
-- MI2_ClearMobCache()
-----------------------------------------------------------------------------
function MI2_ClearMobCache()
	MI2_MobCache = {}
	MI2_MobCacheIdx = 1
end

-----------------------------------------------------------------------------
-- MI2_DecodeBasicMobData()
--
-- Decode the "bi" field: loot counters, money, cloth and skinning counters
-- and the mob type. With a mobIndex the record is looked up first; an
-- unknown mob then gets "loots = 1" (it is being looted for the first time).
-----------------------------------------------------------------------------
function MI2_DecodeBasicMobData( mobInfo, mobData, mobIndex )
	if mobIndex then
		mobInfo = MobInfoDB[mobIndex]
		if not mobInfo then
			mobData.loots = 1
			return
		end
	end

	mobData.mobType = 1
	if mobInfo.bi then
		local _, _, lt, el, cp, iv, cc, mt, sc = string.find( mobInfo.bi, "(%d*)/(%d*)/(%d*)/(%d*)/(%d*)/(%d*)/(%d*)" )
		mobData.loots		= tonumber(lt)
		mobData.emptyLoots	= tonumber(el)
		mobData.copper		= tonumber(cp)
		mobData.itemValue	= tonumber(iv)
		mobData.clothCount	= tonumber(cc)
		mobData.mobType		= tonumber(mt) or 1
		mobData.skinCount	= tonumber(sc)
	end

	-- the tens digit of the stored type is the "low health action" (1 = runs away)
	if mobData.mobType > 10 then
		mobData.lowHpAction = floor( mobData.mobType / 10 )
		mobData.mobType = mobData.mobType - mobData.lowHpAction * 10
	end
end

-----------------------------------------------------------------------------
-- MI2_DecodeMobLocation()
--
-- Decode the "ml" field (zone IDs separated by "/") into
-- mobData.location = { zones = { [areaID] = true } }.
-----------------------------------------------------------------------------
function MI2_DecodeMobLocation( mobInfo, mobData, mobIndex )
	if mobIndex then
		mobInfo = MobInfoDB[mobIndex]
	end
	if not mobInfo or not mobInfo.ml then return end

	local zones = {}
	for id in string.gmatch( mobInfo.ml, "%d+" ) do
		local zid = tonumber(id)
		if zid and zid > 0 and zid < 100000 then      -- anything else is not an area ID
			zones[zid] = true
		end
	end
	if next(zones) then
		mobData.location = { zones = zones }
	end
end

-----------------------------------------------------------------------------
-- MI2_DecodePlayerSpecificData()
--
-- Decode the data of one character: kills, min/max damage, DPS and XP.
-- "playerName" is the short character key ("c1", "c2", ...).
-----------------------------------------------------------------------------
function MI2_DecodePlayerSpecificData( mobInfo, mobData, playerName, mobIndex )
	if mobIndex then
		mobInfo = MobInfoDB[mobIndex]
	end
	if not mobInfo or not playerName or not mobInfo[playerName] then return end

	local _, _, kl, mind, maxd, dps, xp = string.find( mobInfo[playerName], "(%d*)/(%d*)/(%d*)/(%d*)/*(%d*)" )
	mobData.kills		= tonumber(kl)
	mobData.minDamage	= tonumber(mind)
	mobData.maxDamage	= tonumber(maxd)
	mobData.dps			= tonumber(dps)
	mobData.xp			= tonumber(xp)
end

-----------------------------------------------------------------------------
-- MI2_DecodeResists()
--
-- Decode the "re" field. For each spell school (ar, fi, fr, ho, na, sh) it
-- holds the number of resisted spells (-1 = immune) and the number of hits.
-----------------------------------------------------------------------------
function MI2_DecodeResists( mobInfo, mobData, mobIndex )
	if mobIndex then
		mobInfo = MobInfoDB[mobIndex]
	end
	if not mobInfo or not mobInfo.re then return end

	local _, _, ar, arHits, fi, fiHits, fr, frHits, ho, hoHits, na, naHits, sh, shHits = string.find( mobInfo.re, "(%-?%d*),(%-?%d*)/(%-?%d*),(%-?%d*)/(%-?%d*),(%-?%d*)/(%-?%d*),(%-?%d*)/(%-?%d*),(%-?%d*)/(%-?%d*),(%-?%d*)" )
	mobData.resists = {
		ar = tonumber(ar), fi = tonumber(fi), fr = tonumber(fr),
		ho = tonumber(ho), na = tonumber(na), sh = tonumber(sh),
		arHits = tonumber(arHits), fiHits = tonumber(fiHits), frHits = tonumber(frHits),
		hoHits = tonumber(hoHits), naHits = tonumber(naHits), shHits = tonumber(shHits),
	}
end

-----------------------------------------------------------------------------
-- MI2_DecodeItemList()
--
-- Decode the "il" field into mobData.itemList = { [itemID] = amount }.
-----------------------------------------------------------------------------
function MI2_DecodeItemList( mobInfo, mobData, mobIndex )
	if mobIndex then
		mobInfo = MobInfoDB[mobIndex]
	end
	if type(mobInfo) ~= "table" or not mobInfo.il then return end

	local itemList
	for item, amount in string.gmatch( mobInfo.il, "(%d+):?(%d*)" ) do
		local itemID = tonumber(item)
		if itemID < 10000000 then              -- longer numbers are not item IDs
			itemList = itemList or {}
			itemList[itemID] = tonumber(amount) or 1
		end
	end
	mobData.itemList = itemList
end

-----------------------------------------------------------------------------
-- MI2_IsCritter() / MI2_SkipCritter()
--
-- MI2_IsCritter is true if the mob is a critter (creature type 8).
-- MI2_SkipCritter is true if it is one and critters are not being recorded.
-----------------------------------------------------------------------------
local MI2_CRITTER_TYPE = 8
local MI2_CritterCache = {}       -- [creatureID] = true / false, once the game knows the creature

function MI2_IsCritter( mobIndex )
	if not mobIndex then return false end
	local creatureID = MI2_GetIndexCreatureID( mobIndex )
	if creatureID then
		local known = MI2_CritterCache[creatureID]
		if known ~= nil then return known end
		local info = C_CreatureInfo.GetCreatureInfoByID( creatureID )
		if info then
			known = (info.type == MI2_CRITTER_TYPE)
			MI2_CritterCache[creatureID] = known
			return known
		end
	end
	-- not cached yet: ask the unit itself if it is the current target
	if MI2_Target and mobIndex == MI2_Target.mobIndex then
		return UnitCreatureTypeID( "target" ) == MI2_CRITTER_TYPE
	end
	return false
end

function MI2_SkipCritter( mobIndex )
	return (not MobInfoConfig or MobInfoConfig.SaveCritters ~= 1) and MI2_IsCritter( mobIndex )
end

-- database record of a mob that is about to be written, created on demand;
-- nil for a critter that must not be recorded
local function MI2_GetWritableRecord( mobIndex )
	if MI2_SkipCritter( mobIndex ) then return nil end
	local mobInfo = MobInfoDB[mobIndex]
	if not mobInfo then
		mobInfo = {}
		MobInfoDB[mobIndex] = mobInfo
	end
	return mobInfo
end

-----------------------------------------------------------------------------
-- MI2_StoreBasicInfo()
--
-- Write the basic info (the "bi" field) of a mob to the database.
-----------------------------------------------------------------------------
function MI2_StoreBasicInfo( mobIndex, mobData )
	local mobInfo = MI2_GetWritableRecord( mobIndex )
	if not mobInfo then return end

	local mobType = mobData.mobType or 1
	if mobData.lowHpAction then
		mobType = mobType + mobData.lowHpAction * 10
	end

	local basicInfo = (mobData.loots or "").."/"..(mobData.emptyLoots or "").."/"..(mobData.copper or "").."/"..(mobData.itemValue or "").."/"..(mobData.clothCount or "").."/"..mobType.."/"..(mobData.skinCount or "")
	mobInfo.bi = basicInfo
end

-----------------------------------------------------------------------------
-- MI2_StoreLocation()
--
-- Write the zones of a mob (the "ml" field) to the database.
-----------------------------------------------------------------------------
function MI2_StoreLocation( mobIndex, loc )
	if not loc or not loc.zones or not next(loc.zones) then return end
	local mobInfo = MI2_GetWritableRecord( mobIndex )
	if not mobInfo then return end

	local parts = {}
	for id in pairs(loc.zones) do
		table.insert( parts, id )
	end
	table.sort( parts )
	mobInfo.ml = table.concat( parts, "/" )
end

-----------------------------------------------------------------------------
-- MI2_StoreCharData()
--
-- Write the data of the current character (kills, damage, DPS, XP).
-----------------------------------------------------------------------------
function MI2_StoreCharData( mobIndex, mobData, playerName )
	local playerInfo = (mobData.kills or "").."/"..(mobData.minDamage or "").."/"..(mobData.maxDamage or "").."/"..(mobData.dps or "").."/"..(mobData.xp or "")
	if playerInfo == "////" then return end
	local mobInfo = MI2_GetWritableRecord( mobIndex )
	if mobInfo then
		mobInfo[playerName] = playerInfo
	end
end

-----------------------------------------------------------------------------
-- MI2_StoreLootItems()
--
-- Write the loot item list (the "il" field) of a mob to the database.
-----------------------------------------------------------------------------
function MI2_StoreLootItems( mobIndex, mobData )
	local mobInfo = MI2_GetWritableRecord( mobIndex )
	if not mobInfo then return end

	local parts = {}
	if mobData.itemList then
		for itemID, amount in pairs(mobData.itemList) do
			if amount > 1 then
				table.insert( parts, itemID..":"..amount )
			else
				table.insert( parts, itemID )
			end
		end
	end
	if parts[1] then
		mobInfo.il = table.concat( parts, "/" )
	else
		mobInfo.il = nil
	end
end

-----------------------------------------------------------------------------
-- MI2_StoreResistData()
--
-- Write the resist data (the "re" field) of a mob, if it has any. Without
-- a mobData table the cached record of the mob is written.
-----------------------------------------------------------------------------
function MI2_StoreResistData( mobIndex, mobData )
	local resData = (mobData or MI2_FetchMobData( mobIndex )).resists
	if not resData then return end
	local hasData
	for school in pairs(MI2_SpellSchoolColors) do
		if resData[school] or resData[school.."Hits"] then hasData = true break end
	end
	if not hasData then return end

	local mobInfo = MI2_GetWritableRecord( mobIndex )
	if not mobInfo then return end
	mobInfo.re =
			(resData.ar or "")..","..(resData.arHits or "").."/"..
			(resData.fi or "")..","..(resData.fiHits or "").."/"..
			(resData.fr or "")..","..(resData.frHits or "").."/"..
			(resData.ho or "")..","..(resData.hoHits or "").."/"..
			(resData.na or "")..","..(resData.naHits or "").."/"..
			(resData.sh or "")..","..(resData.shHits or "")
end

-----------------------------------------------------------------------------
-- MI2_StoreAllMobData()
--
-- Write everything that is enabled in the recording options. Either pass
-- the mobIndex or the mob name (creature ID) and level.
-----------------------------------------------------------------------------
function MI2_StoreAllMobData( mobData, mobName, mobLevel, playerName, mobIndex )
	if not mobIndex then
		mobIndex = mobName..":"..mobLevel
	end

	if MobInfoConfig.SaveBasicInfo == 1 then
		MI2_StoreBasicInfo( mobIndex, mobData )
	end
	if MobInfoConfig.SaveLocation == 1 and mobData.location then
		MI2_StoreLocation( mobIndex, mobData.location )
	end
	if MobInfoConfig.SaveCharData == 1 then
		MI2_StoreCharData( mobIndex, mobData, playerName or MI2_PlayerName )
	end
	if MobInfoConfig.SaveItems == 1 then
		MI2_StoreLootItems( mobIndex, mobData )
	end
	if MobInfoConfig.SaveResist == 1 then
		MI2_StoreResistData( mobIndex, mobData )
	end
end

-----------------------------------------------------------------------------
-- MI2_RemoveCharData()
--
-- Remove the data of all characters from one database record.
-----------------------------------------------------------------------------
function MI2_RemoveCharData( mobInfo )
	for entryName in pairs(mobInfo) do
		if entryName ~= "bi" and entryName ~= "il" and entryName ~= "ml" and entryName ~= "mh" and entryName ~= "re" and entryName ~= "ver" then
			mobInfo[entryName] = nil
		end
	end
end

-----------------------------------------------------------------------------
-- MI2_DeleteMobData()
--
-- Delete one mob from the database (and from the item cross reference).
-----------------------------------------------------------------------------
function MI2_DeleteMobData( mobIndex )
	if not mobIndex then return end
	local mobInfo = MobInfoDB[mobIndex]
	if type(mobInfo) == "table" and mobInfo.il then
		local mobData = {}
		MI2_DecodeItemList( mobInfo, mobData )
		for itemID in pairs(mobData.itemList or {}) do
			local mobs = MI2_XRefItemTable[itemID]
			if mobs then
				mobs[mobIndex] = nil
				if not next(mobs) then MI2_XRefItemTable[itemID] = nil end
			end
		end
	end
	MobInfoDB[mobIndex] = nil
	MI2_MobCache[mobIndex] = nil
	if mobIndex == MI2_Target.mobIndex then
		MI2_Target = {}
		MobHealth_Display()
	end
end

-----------------------------------------------------------------------------
-- MI2_SetPlayerName()
--
-- Find (or create) the short key under which the data of this character is
-- stored and remember it in MI2_PlayerName.
-----------------------------------------------------------------------------
function MI2_SetPlayerName()
	local charName = (GetCVar( "realmName" ) or "")..':'..(UnitName("player") or "")
	if not MI2_CharTable[charName] then
		MI2_CharTable.charCount = (MI2_CharTable.charCount or 0) + 1
		MI2_CharTable[charName] = "c"..MI2_CharTable.charCount
	end
	MI2_PlayerName = MI2_CharTable[charName]
end

-----------------------------------------------------------------------------
-- MI2_DeleteAllMobData() / MI2_InitializeAllMobData()
--
-- Start with an empty mob database / make sure all database tables exist.
-----------------------------------------------------------------------------
function MI2_DeleteAllMobData()
	MobInfoDB = { ["DatabaseVersion:0"] = { ver = MI2_DB_VERSION, sv = MI2_DB_SV } }
	MI2_CharTable = { charCount = 0 }
	MI2_XRefItemTable = {}
	MI2_KnownCreatures = {}
	MI2_SetPlayerName()
	MI2_ClearMobCache()
end

function MI2_InitializeAllMobData()
	if type(MobInfoDB) ~= "table" then
		MobInfoDB = { ["DatabaseVersion:0"] = { ver = MI2_DB_VERSION, sv = MI2_DB_SV } }
	end
	if type(MI2_CharTable) ~= "table" then MI2_CharTable = { charCount = 0 } end
	if type(MobHealthPlayerDB) ~= "table" then MobHealthPlayerDB = {} end
	MI2_SetPlayerName()
	MI2_ClearMobCache()
end

-----------------------------------------------------------------------------
-- MI2_InitOptions()
--
-- Make sure every option has a valid value. New options that were added in
-- later versions get their default, values of the wrong kind or outside
-- their range are corrected, options that no longer exist are removed.
-----------------------------------------------------------------------------
local MI2_OptionDefaults = {
	ShowBlankLines = 1, TooltipLines = 80, TargetFontSize = 10, DisableMobInfo = 0,
	ShowDamage = 1, ShowMana = 1, ShowEmpty = 0, CombinedMode = 0, KeypressMode = 0,
	TargetHealth = 1, TargetMana = 1, HealthPercent = 1, ManaPercent = 1,
	HealthPosX = 0, HealthPosY = 11, ManaPosX = 0, ManaPosY = 11, TargetFont = 2,
	SaveMobHp = 1, RecordPlayerHp = 1, SavePlayerHp = 0, CompactMode = 1,
	ShowItems = 1, SaveItems = 1, SaveCharData = 1, ItemsQuality = 2, SaveBasicInfo = 1,
	SaveCritters = 0, ItemTooltip = 1, ItemFilter = "", ShowLocation = 1, SaveLocation = 1,
	ShowClothSkin = 1, AbbrevHP = 0, ShowQuestLoot = 1,
	ShowQualPoor = 1, ShowQualCommon = 1, ShowQualUncommon = 1, ShowQualRare = 1,
	ShowQualEpic = 1, ShowQualLegendary = 1,
	ImportOnlyNew = 0, SaveResist = 1, ShowResists = 1, ShowLowHpAction = 1,
	ShowMinimapButton = 1,
	-- the tooltip "show" switches of the "Default" preset (MI2_SlashAction_Default)
	ShowClass = 1, ShowHealth = 1, ShowKills = 0, ShowLoots = 1, ShowXp = 1, ShowNo2lev = 1,
	ShowQuality = 1, ShowCloth = 1, ShowCoin = 0, ShowIV = 0, ShowTotal = 1,
}

-- options that hold a number instead of an on/off switch, with their range
MI2_NumberOptions = {
	TooltipLines = { 30, 80 },
	TargetFontSize = { 6, 20 }, HealthPosX = { -50, 50 }, HealthPosY = { -40, 80 },
	ManaPosX = { -50, 50 }, ManaPosY = { -40, 80 }, TargetFont = { 1, 3 }, ItemsQuality = { 1, 3 },
}

local MI2_RemovedOptions = { "LimitTooltipLines", "HealthOff", "DisableHealth", "ManaDistance", "ShowPercent", "CustomTracks",
	"SaveAllValues", "MobDbVersion", "ClearOnExit", "SaveGoodItems", "SaveQualityData", "OptStableMax" }

function MI2_InitOptions()
	if type(MobInfoConfig) ~= "table" or not MobInfoConfig.ShowLoots then
		-- first start: begin with the "Default" preset
		MobInfoConfig = {}
		MI2_SlashAction_Default()
	end
	if MobInfoConfig.TooltipLines == nil and MobInfoConfig.LimitTooltipLines == 1 then
		MobInfoConfig.TooltipLines = 30
	end
	for option, default in pairs(MI2_OptionDefaults) do
		local value = MobInfoConfig[option]
		local range = MI2_NumberOptions[option]
		if type(value) ~= type(default) then
			-- missing (a new option) or damaged
			value = default
		elseif range then
			value = max( range[1], min( range[2], floor( value + 0.5 ) ) )
		elseif type(default) == "number" and value ~= 0 and value ~= 1 then
			value = default
		end
		MobInfoConfig[option] = value
	end
	for _, option in ipairs(MI2_RemovedOptions) do
		MobInfoConfig[option] = nil
	end
end

-- Put every option back to its default (used by "Defaults" in the Options
-- window). The minimap button position and the import marker are kept.
function MI2_ResetOptions()
	for option, default in pairs(MI2_OptionDefaults) do
		MobInfoConfig[option] = default
	end
	MI2_SlashAction_Default()
end

-----------------------------------------------------------------------------
-- Minimap button
--
-- Left click opens the options, holding the right button drags the button
-- around the minimap. The angle is saved in MobInfoConfig.
-----------------------------------------------------------------------------
local MI2_MINIMAP_DEFAULT_ANGLE = 220
local MI2_MINIMAP_RADIUS = 80

local function MI2_PlaceMinimapButton( angle )
	local rad = math.rad( angle )
	MI2_MinimapButtonFrame:ClearAllPoints()
	MI2_MinimapButtonFrame:SetPoint( "CENTER", Minimap, "CENTER",
		math.cos( rad ) * MI2_MINIMAP_RADIUS, math.sin( rad ) * MI2_MINIMAP_RADIUS )
end

function MI2_UpdateMinimapButton()
	if not MI2_MinimapButtonFrame then return end
	if MobInfoConfig and MobInfoConfig.ShowMinimapButton == 1 then
		MI2_MinimapButtonFrame:Show()
		MI2_PlaceMinimapButton( MobInfoConfig.minimapButtonAngle or MI2_MINIMAP_DEFAULT_ANGLE )
	else
		MI2_MinimapButtonFrame:Hide()
	end
end

-- runs every frame while the button is being dragged
function MI2_MinimapButton_OnUpdate()
	local mx, my = Minimap:GetCenter()
	local scale = Minimap:GetEffectiveScale()
	local cx, cy = GetCursorPosition()
	local angle = math.deg( math.atan2( cy / scale - my, cx / scale - mx ) )
	MI2_PlaceMinimapButton( angle )
	MobInfoConfig.minimapButtonAngle = angle
end

function MI2_MinimapButton_OnMouseDown( button )
	if button == "RightButton" then
		MI2_MinimapButton:SetScript( "OnUpdate", MI2_MinimapButton_OnUpdate )
	end
end

function MI2_MinimapButton_OnMouseUp( button )
	if button == "RightButton" then
		MI2_MinimapButton:SetScript( "OnUpdate", nil )
		MI2_UpdateMinimapButton()
	elseif button == "LeftButton" then
		MI2_ToggleOptions()
	end
end

function MI2_MinimapButton_OnEnter()
	GameTooltip:SetOwner( MI2_MinimapButton, "ANCHOR_LEFT" )
	GameTooltip:SetText( "MobInfo2" )
	GameTooltip:AddLine( MI2_TXT_MINIMAP_TIP1, 1, 1, 1 )
	GameTooltip:AddLine( MI2_TXT_MINIMAP_TIP2, 1, 1, 1 )
	GameTooltip:Show()
end

function MI2_MinimapButton_OnLeave()
	GameTooltip:Hide()
end

-----------------------------------------------------------------------------
-- MI2_ResolvePfQuestNames()
--
-- Old databases use the mob name as index. If pfQuest is installed its
-- creature list is used to turn those names into creature IDs. Runs on
-- every login, so records get converted once pfQuest becomes available.
-- Names that belong to more than one creature are left alone.
-----------------------------------------------------------------------------
function MI2_ResolvePfQuestNames()
	if type(pfDB) ~= "table" or type(pfDB["units"]) ~= "table" then return end

	-- cheap check first: is there any record that still uses a name?
	local hasNameKeys = false
	for mobIndex, mobInfo in pairs(MobInfoDB) do
		if type(mobInfo) == "table" then
			local mobName = MI2_GetIndexComponents( mobIndex )
			if mobName and not tonumber(mobName) then
				hasNameKeys = true
				break
			end
		end
	end
	if not hasNameKeys then return end

	-- name -> creature ID (false if the name is used by several creatures)
	local nameToIDs = {}
	for _, unitTable in pairs(pfDB["units"]) do
		if type(unitTable) == "table" then
			for creatureID, unitName in pairs(unitTable) do
				if type(creatureID) == "number" and type(unitName) == "string" then
					local entry = nameToIDs[unitName]
					if entry == nil then nameToIDs[unitName] = creatureID
					elseif entry ~= creatureID then nameToIDs[unitName] = false end
				end
			end
		end
	end

	local toRename = {}
	local renamed, ambiguous, notFound = 0, 0, 0
	for mobIndex, mobInfo in pairs(MobInfoDB) do
		if type(mobInfo) == "table" then
			local mobName, mobLevel = MI2_GetIndexComponents( mobIndex )
			if mobName and mobLevel and not tonumber(mobName) then
				local idResult = nameToIDs[mobName]
				if idResult == false then ambiguous = ambiguous + 1
				elseif type(idResult) == "number" then
					local newKey = idResult..":"..mobLevel
					if newKey ~= mobIndex and not MobInfoDB[newKey] then toRename[mobIndex] = newKey end
				else notFound = notFound + 1 end
			end
		end
	end
	for oldKey, newKey in pairs(toRename) do
		-- two old names can map to the same new key; the first one wins
		if not MobInfoDB[newKey] then
			MobInfoDB[newKey] = MobInfoDB[oldKey]
			MobInfoDB[oldKey] = nil
			renamed = renamed + 1
		end
	end
	if renamed > 0 or ambiguous > 0 or notFound > 0 then
		local msg = mifontLightBlue.."<MI2> "..MI2_OPTIONS["MI2_MainOptionsFrameTab3"].text..":|r "..string.format( MI_TXT_PFQUEST_RESOLVED, renamed )
		if ambiguous > 0 then msg = msg..string.format( MI_TXT_PFQUEST_AMBIGUOUS, ambiguous ) end
		if notFound > 0  then msg = msg..string.format( MI_TXT_PFQUEST_NOTFOUND, notFound ) end
		DEFAULT_CHAT_FRAME:AddMessage( msg )
	end
	if renamed > 0 then
		MI2_ClearMobCache()
		MI2_ResolveRanks()
	end
end

-----------------------------------------------------------------------------
-- MI2_ResolveRanks()
--
-- Set the mob type (normal / elite / boss / rare) of every record from the
-- game's creature data. Creatures that are not cached yet are remembered in
-- MI2_RankMigrationSet and finished when their data arrives
-- (see MI2_FinishRankMigration).
-----------------------------------------------------------------------------
local MI2_RankMigrationSet
local MI2_RankMigrationTotal = 0
local MI2_RankMigrationDone  = 0

local function MI2_SetMobType( mobIndex, mobType )
	local mobData = MI2_FetchMobData( mobIndex )
	mobData.mobType = mobType
	MI2_StoreBasicInfo( mobIndex, mobData )
end

function MI2_ResolveRanks()
	if MobInfoConfig.SaveBasicInfo ~= 1 then return end
	local deferSet = {}
	local deferCount = 0
	local immediateCount = 0
	for mobIndex, mobInfo in pairs(MobInfoDB) do
		local creatureID = type(mobInfo) == "table" and MI2_GetIndexCreatureID( mobIndex )
		if creatureID then
			local info = C_CreatureInfo.GetCreatureInfoByID( creatureID )
			if info then
				MI2_SetMobType( mobIndex, MI2_RankToMobType( info.rank ) )
				immediateCount = immediateCount + 1
			else
				local list = deferSet[creatureID]
				if not list then
					list = {}
					deferSet[creatureID] = list
					deferCount = deferCount + 1
				end
				table.insert( list, mobIndex )
			end
		end
	end
	if deferCount > 0 then
		MI2_RankMigrationSet   = deferSet
		MI2_RankMigrationTotal = deferCount
		MI2_RankMigrationDone  = 0
	end
	local total = immediateCount + deferCount
	if total > 0 then
		if deferCount > 0 then
			DEFAULT_CHAT_FRAME:AddMessage( mifontLightBlue.."<MI2> "..MI2_OPTIONS["MI2_MainOptionsFrameTab3"].text..":|r "..string.format( MI_TXT_RANK_PENDING, total, deferCount ) )
		else
			DEFAULT_CHAT_FRAME:AddMessage( mifontLightBlue.."<MI2> "..MI2_OPTIONS["MI2_MainOptionsFrameTab3"].text..":|r "..string.format( MI_TXT_RANK_COMPLETE, total ) )
		end
	end
end

-- Called for every creature whose data finished loading (or failed to).
function MI2_FinishRankMigration( creatureID, success )
	local rankList = MI2_RankMigrationSet and MI2_RankMigrationSet[creatureID]
	if not rankList then return end
	MI2_RankMigrationSet[creatureID] = nil
	MI2_RankMigrationDone = MI2_RankMigrationDone + 1

	local info = success and C_CreatureInfo.GetCreatureInfoByID( creatureID )
	if info and MobInfoConfig.SaveBasicInfo == 1 then
		local mobType = MI2_RankToMobType( info.rank )
		for _, mobIndex in ipairs(rankList) do
			if type(MobInfoDB[mobIndex]) == "table" then
				MI2_SetMobType( mobIndex, mobType )
			end
		end
	end
	if MI2_RankMigrationDone >= MI2_RankMigrationTotal then
		MI2_RankMigrationSet = nil
		DEFAULT_CHAT_FRAME:AddMessage( mifontLightBlue.."<MI2> "..MI2_OPTIONS["MI2_MainOptionsFrameTab3"].text..":|r "..string.format( MI_TXT_RANK_COMPLETE, MI2_RankMigrationTotal ) )
	end
end

-----------------------------------------------------------------------------
-- MI2_MigrateFromLegacy()
--
-- Upgrade a database written by any version before 15:
--   1. build the "bi" field from the old separate fields and turn the
--      per character tables into strings
--   2. reduce old "x/y/.../zone" locations to the zone ID
--   3. + 4. move the old MobHealthDB values into the mob records ("mh")
--   5. drop all locations (the old zone IDs can not be trusted)
--   6. drop the player health data (it was indexed by name, now by GUID)
-- Name to ID conversion and mob types are handled afterwards by
-- MI2_ResolvePfQuestNames and when a mob is next seen.
-----------------------------------------------------------------------------
local function MI2_MigrateFromLegacy()
	-- 1. basic info and character data
	for mobIndex, mobInfo in pairs(MobInfoDB) do
		if (mobInfo.lt or mobInfo.el or mobInfo.cp or mobInfo.iv or mobInfo.cc) and not mobInfo.bi then
			-- counters that are zero (or not a number) are left out
			for _, field in ipairs({ "lt", "el", "cp", "iv", "cc" }) do
				local value = tonumber( mobInfo[field] )
				mobInfo[field] = (value and value > 0) and value or nil
			end
			mobInfo.bi = (mobInfo.lt or "").."/"..(mobInfo.el or "").."/"..(mobInfo.cp or "").."/"..(mobInfo.iv or "").."/"..(mobInfo.cc or "").."//"..(mobInfo.mt or "").."/"
		end
		local _, slashCount = string.gsub( (mobInfo.bi or ""), "/", "@" )
		if slashCount == 6 then mobInfo.bi = mobInfo.bi.."/"; slashCount = 7 end
		if mobInfo.bi == "////////" then mobInfo.bi = nil end
		-- old format has an unused sixth field: lt/el/cp/iv/cc//mt/sc
		if mobInfo.bi and slashCount == 7 then
			mobInfo.bi = string.gsub( mobInfo.bi, "^(.-/.-/.-/.-/.-)//(.-)$", "%1/%2" )
			_, slashCount = string.gsub( mobInfo.bi, "/", "@" )
		end
		if mobInfo.bi == "//////" then mobInfo.bi = nil end
		if mobInfo.bi and slashCount ~= 6 then mobInfo.bi = nil end

		mobInfo.qi = nil

		local oldXp = mobInfo.xp
		for entryName, entryData in pairs(mobInfo) do
			local isDataField = (entryName == "bi" or entryName == "il" or entryName == "ml" or entryName == "mh" or entryName == "re")
			if type(entryData) == "table" and not isDataField then
				-- per character table -> "kills/minDmg/maxDmg/dps/xp"
				local dd = entryData.dd
				if (entryData.dl or entryData.du) and not dd then dd = (entryData.dl or "").."/"..(entryData.du or "").."/"..0 end
				mobInfo[entryName] = (entryData.kl or "").."/"..(dd or "//").."/"..(oldXp or "")
			elseif type(entryData) == "string" then
				if entryData == "///" then mobInfo[entryName] = nil end
			else
				-- old separate fields (lt, el, cp, ...) and damaged values
				mobInfo[entryName] = nil
			end
		end
	end
	for mobIndex, mobInfo in pairs(MobInfoDB) do
		local renames
		for entryName, entryData in pairs(mobInfo) do
			-- "realm:character" entries move to the short "c<n>" key
			if type(entryData) == "string" and string.find( entryName, ":" ) and string.find( entryData, "/" ) then
				renames = renames or {}
				renames[entryName] = entryData
			end
		end
		if renames then
			for entryName, entryData in pairs(renames) do
				if not MI2_CharTable[entryName] then
					MI2_CharTable.charCount = (MI2_CharTable.charCount or 0) + 1
					MI2_CharTable[entryName] = "c"..MI2_CharTable.charCount
				end
				mobInfo[MI2_CharTable[entryName]] = entryData
				mobInfo[entryName] = nil
			end
		end
		if not next(mobInfo) then MobInfoDB[mobIndex] = nil end
	end

	-- 2. old coordinate locations
	for mobIndex, mobInfo in pairs(MobInfoDB) do
		if mobInfo.ml then
			local _, slashCount = string.gsub( mobInfo.ml, "/", "/" )
			if slashCount >= 4 then
				local z = tonumber( string.match( mobInfo.ml, "(%d+)%s*$" ) )
				if z and z >= 100 then mobInfo.ml = tostring(z) else mobInfo.ml = nil end
			end
		end
	end

	-- 3. + 4. old health database
	if type(MobHealthDB) == "table" then
		for nameKey, hpData in pairs(MobHealthDB) do
			local pts, pct
			if type(hpData) == "string" then
				_, _, pts, pct = string.find( hpData, "^(%d+)/(%d+)$" )
				pts = tonumber(pts); pct = tonumber(pct)
			end
			local mobInfo = MobInfoDB[nameKey]
			if pts and pct and pts > 0 and pct > 0 and type(mobInfo) == "table" and not mobInfo.mh then
				mobInfo.mh = floor( (pts / pct) * 75.0 ).."/75"
			end
		end
	end
	MobHealthDB = nil

	-- 5. locations
	for mobIndex, mobInfo in pairs(MobInfoDB) do
		mobInfo.ml = nil
	end

	-- 6. player health
	MobHealthPlayerDB = {}
end

-----------------------------------------------------------------------------
-- MI2_CleanupDatabases()
--
-- Runs once at login: creates missing tables, removes broken records and
-- upgrades databases of older versions.
-----------------------------------------------------------------------------
function MI2_CleanupDatabases()
	local dbVerInfo = type(MobInfoDB) == "table" and MobInfoDB["DatabaseVersion:0"]
	local version = type(dbVerInfo) == "table" and dbVerInfo.ver or 0

	MI2_InitializeAllMobData()

	MobInfoDB["DatabaseVersion:0"] = nil
	MobInfoDB.DatabaseVersion = nil

	-- remove records that are not tables or whose index is not "name:level"
	for mobIndex, mobInfo in pairs(MobInfoDB) do
		local mobName, mobLevel
		if type(mobIndex) == "string" then mobName, mobLevel = MI2_GetIndexComponents( mobIndex ) end
		if type(mobInfo) ~= "table" or not mobName or not mobLevel or mobName == "" then
			MobInfoDB[mobIndex] = nil
		end
	end

	if version < MI2_DB_VERSION then
		MI2_MigrateFromLegacy()
	end

	-- every field of a record is a text; anything else is damaged data
	-- (a hand edited file) and would break the tooltip, so it is removed
	for _, mobInfo in pairs(MobInfoDB) do
		for field, value in pairs(mobInfo) do
			if type(value) ~= "string" then mobInfo[field] = nil end
		end
	end
	MI2_ResolvePfQuestNames()

	MobInfoDB["DatabaseVersion:0"] = { ver = MI2_DB_VERSION, sv = MI2_DB_SV }
end

-----------------------------------------------------------------------------
-- MI2_PrepareForImport()
--
-- MI2_Import.lua (a database shipped with the addon) fills MobInfoDB while
-- the addon files load. Before the saved variables overwrite it, that data
-- is moved to MobInfoDB_Import and summarised in MI2_Import_Status /
-- MI2_Import_Signature for the "Import" section of the options.
-----------------------------------------------------------------------------
function MI2_PrepareForImport()
	if type(MobInfoDB) ~= "table" then return end

	local verInfo = MobInfoDB["DatabaseVersion:0"]
	local version = type(verInfo) == "table" and verInfo.ver
	if not version or version < MI2_IMPORT_DB_VERSION or version > MI2_DB_VERSION then
		MI2_Import_Status = "BADVER"
		return
	end
	MobInfoDB["DatabaseVersion:0"] = nil

	-- size and a simple checksum that tells if this data was imported before
	local mobDbSize, healthDbSize, levelSum, nameSum = 0, 0, 0, 0
	for index, mobInfo in pairs(MobInfoDB) do
		local mobName, mobLevel = MI2_GetIndexComponents( index )
		mobDbSize = mobDbSize + 1
		levelSum = levelSum + (mobLevel or 0)
		nameSum = nameSum + string.len( mobName or "" )
		if type(mobInfo) == "table" and mobInfo.mh then
			healthDbSize = healthDbSize + 1
		end
	end
	MI2_Import_Signature = (mobDbSize + 1).."_"..healthDbSize.."_0_"..levelSum.."_"..(nameSum + 15)

	MobInfoDB_Import = MobInfoDB
	if mobDbSize > 0 then
		MI2_Import_Status = string.format( MI_TXT_IMPORT_MOBS, version, mobDbSize )
	end
	if healthDbSize > 0 then
		MI2_Import_Status = (MI2_Import_Status and (MI2_Import_Status.." & ") or "")..string.format( MI_TXT_IMPORT_HEALTH, healthDbSize )
	end
end

-----------------------------------------------------------------------------
-- MI2_SetNewZone()
--
-- Remember the area ID of the zone the player is in (0 if unknown).
-----------------------------------------------------------------------------
function MI2_SetNewZone()
	MI2_CurZone = C_Map.GetBestMapForUnit( "player" ) or 0
end

-----------------------------------------------------------------------------
-- Item cross reference
--
-- MI2_XRefItemTable[itemID] = { [mobIndex] = amount } lists the mobs that
-- drop an item. It is what makes the "Dropped By" list in item tooltips
-- fast. It is built once at login and kept up to date while looting.
-----------------------------------------------------------------------------
function MI2_AddItemToXRefTable( mobIndex, itemID, itemAmount )
	local mobs = MI2_XRefItemTable[itemID]
	if not mobs then
		mobs = {}
		MI2_XRefItemTable[itemID] = mobs
	end
	mobs[mobIndex] = (mobs[mobIndex] or 0) + itemAmount
end

function MI2_BuildXRefItemTable()
	MI2_XRefItemTable = {}
	MI2_ResetCreatureItems()
	local mobData = {}
	for mobIndex, mobInfo in pairs(MobInfoDB) do
		mobData.itemList = nil
		MI2_DecodeItemList( mobInfo, mobData )
		if mobData.itemList then
			local creatureID = MI2_GetIndexCreatureID( mobIndex )
			for itemID, amount in pairs(mobData.itemList) do
				MI2_IndexCreatureItem( creatureID, itemID )
				MI2_AddItemToXRefTable( mobIndex, itemID, amount )
			end
		end
	end
end

-- the mobs that drop an item: { [mobIndex] = amount } or nil
function MI2_GetItemDrops( itemID )
	return MI2_XRefItemTable[itemID]
end

-- the whole cross reference table (read only, used by the item preloader)
function MI2_GetXRefItemTable()
	return MI2_XRefItemTable
end

-----------------------------------------------------------------------------
-- Creature name preload
--
-- Creature names come from the game's creature cache. After login every
-- creature of the database that is not cached yet is requested, a few at a
-- time (MI2_CREATURE_WINDOW requests in flight). Creatures that are needed
-- right now (see MI2_QueueCreatureLoad in MI2_IDLoader.lua) go first.
-----------------------------------------------------------------------------
local MI2_CreaturePreloadQueue             -- creature IDs still to request
MI2_CreaturePreloadWaiting = {}            -- [creature ID] = true while a request is in flight
local MI2_CreaturePreloadPending = 0       -- number of requests in flight
local MI2_CREATURE_WINDOW  = 8
local MI2_CreaturePreloadBusy = false

function MI2_CreaturePreload_Next()
	local queue = MI2_CreaturePreloadQueue or {}
	if MI2_CreaturePreloadBusy or MI2_HasPriorityItems() then return end
	MI2_CreaturePreloadBusy = true
	local n, examined = table.getn(queue), 0
	while MI2_CreaturePreloadPending < MI2_CREATURE_WINDOW and examined < MI2_CREATURE_WINDOW do
		local cid = MI2_TakeVisibleCreature()
		if not cid then
			if n == 0 then break end
			cid = queue[n]
			queue[n] = nil
			n = n - 1
		end
		examined = examined + 1
		if not MI2_CreaturePreloadWaiting[cid] and not C_CreatureInfo.GetCreatureInfoByID( cid ) then
			MI2_CreaturePreloadWaiting[cid] = true
			MI2_CreaturePreloadPending = MI2_CreaturePreloadPending + 1
			-- a cached creature answers at once (inside this call), a refused
			-- request never answers: both must not stay counted as pending
			if not C_CreatureInfo.RequestLoadCreatureByID( cid ) and MI2_CreaturePreloadWaiting[cid] then
				MI2_CreaturePreloadWaiting[cid] = nil
				MI2_CreaturePreloadPending = MI2_CreaturePreloadPending - 1
			end
		end
	end
	if n == 0 then MI2_CreaturePreloadQueue = nil end
	MI2_CreaturePreloadBusy = false
	if MI2_CreaturePreloadPending < MI2_CREATURE_WINDOW and (n > 0 or MI2_HasVisibleCreatures()) then
		MI2_ScheduleCreatureLoads()
	end
end

-- called for every creature load result
function MI2_CreaturePreload_Done( cid )
	if not MI2_CreaturePreloadWaiting[cid] then return end
	MI2_CreaturePreloadWaiting[cid] = nil
	MI2_CreaturePreloadPending = MI2_CreaturePreloadPending - 1
	MI2_ScheduleCreatureLoads()
end

function MI2_PreloadCreatureNames()
	local seen = {}
	local queue = {}
	for mobIndex in pairs(MobInfoDB) do
		local cid = MI2_GetIndexCreatureID( mobIndex )
		if cid and not seen[cid] then
			seen[cid] = true
			if not C_CreatureInfo.GetCreatureInfoByID( cid ) then
				table.insert( queue, cid )
			end
		end
	end
	if not queue[1] then return end
	MI2_CreaturePreloadQueue = queue
	MI2_CreaturePreload_Next()
end

-----------------------------------------------------------------------------
-- MI2_CombineLocations()
--
-- Add the zones of a second location to a mob. At most MI2_MAX_LOCATIONS
-- zones are kept per mob.
-----------------------------------------------------------------------------
local MI2_MAX_LOCATIONS = 4

local function MI2_CombineLocations( mobData, loc2 )
	if not loc2 or not loc2.zones then return end
	if not mobData.location or not mobData.location.zones then
		mobData.location = { zones = {} }
	end
	local zones = mobData.location.zones
	local count = 0
	for _ in pairs(zones) do count = count + 1 end
	for id in pairs(loc2.zones) do
		if not zones[id] and count < MI2_MAX_LOCATIONS then
			zones[id] = true
			count = count + 1
		end
	end
end

-----------------------------------------------------------------------------
-- MI2_RecordLocationAndType()
--
-- Record the player's zone as a location of the mob and store the mob type.
-- Called when a mob is targeted or hovered. Hovering the same mob again
-- does nothing.
-----------------------------------------------------------------------------
function MI2_RecordLocationAndType( mobIndex )
	if MI2_MouseoverIndex == mobIndex or MI2_SkipCritter( mobIndex ) then return end

	local creatureID = MI2_GetIndexCreatureID( mobIndex )
	if creatureID and not MI2_IsKnownCreature( creatureID ) then return end

	local mobData = MI2_FetchMobData( mobIndex )

	if MobInfoConfig.SaveLocation == 1 and MI2_CurZone and MI2_CurZone ~= 0 then
		local zones = mobData.location and mobData.location.zones
		if not zones or not zones[MI2_CurZone] then
			MI2_CombineLocations( mobData, { zones = { [MI2_CurZone] = true } } )
			MI2_StoreLocation( mobIndex, mobData.location )
		end
	end

	if MobInfoConfig.SaveBasicInfo == 1 and creatureID then
		local info = C_CreatureInfo.GetCreatureInfoByID( creatureID )
		if info then
			local mobType = MI2_RankToMobType( info.rank )
			if mobData.mobType ~= mobType or not MobInfoDB[mobIndex] or not MobInfoDB[mobIndex].bi then
				mobData.mobType = mobType
				MI2_StoreBasicInfo( mobIndex, mobData )
			end
		end
	end
end

-----------------------------------------------------------------------------
-- MI2_RecordLowHpAction()
--
-- Remember what a mob does when it is low on health (1 = it runs away).
-----------------------------------------------------------------------------
function MI2_RecordLowHpAction( mobIndex, action )
	if MobInfoConfig.SaveBasicInfo ~= 1 or not mobIndex or MI2_SkipCritter( mobIndex ) then return end
	local mobData = MI2_FetchMobData( mobIndex )
	if mobData.lowHpAction ~= action then
		mobData.lowHpAction = action
		MI2_StoreBasicInfo( mobIndex, mobData )
	end
end

-----------------------------------------------------------------------------
-- MI2_RecordKill()
--
-- Count a kill for this character and/or remember the XP the mob gave.
-----------------------------------------------------------------------------
function MI2_RecordKill( mobIndex, countKill, xp )
	if MobInfoConfig.SaveCharData ~= 1 or not mobIndex or MI2_SkipCritter( mobIndex ) then return end
	local mobData = MI2_FetchMobData( mobIndex )
	if countKill then
		mobData.kills = (mobData.kills or 0) + 1
	end
	if xp then
		mobData.xp = xp
	end
	MI2_StoreCharData( mobIndex, mobData, MI2_PlayerName )
end

-----------------------------------------------------------------------------
-- MI2_RecordDamage()
--
-- Update the smallest and largest hit this mob did to the player.
-----------------------------------------------------------------------------
function MI2_RecordDamage( mobIndex, damage )
	if MobInfoConfig.SaveCharData ~= 1 or not damage or damage <= 0 or MI2_SkipCritter( mobIndex ) then return end
	local mobData = MI2_FetchMobData( mobIndex )
	if not mobData.minDamage or mobData.minDamage <= 0 then
		mobData.minDamage, mobData.maxDamage = damage, damage
	elseif damage < mobData.minDamage then
		mobData.minDamage = damage
	elseif damage > (mobData.maxDamage or 0) then
		mobData.maxDamage = damage
	else
		return
	end
	MI2_StoreCharData( mobIndex, mobData, MI2_PlayerName )
end

-----------------------------------------------------------------------------
-- MI2_RecordDps()
--
-- Record your damage per second against a mob. Only fights longer than 4
-- seconds count. The stored value moves one third towards each new value.
-----------------------------------------------------------------------------
function MI2_RecordDps( mobIndex, deltaTime, damage )
	if MobInfoConfig.SaveCharData ~= 1 or deltaTime <= 4 or MI2_SkipCritter( mobIndex ) then return end
	local mobData = MI2_FetchMobData( mobIndex )
	local newDps = damage / deltaTime
	mobData.dps = floor( ((2.0 * (mobData.dps or newDps)) + newDps) / 3.0 )
	MI2_StoreCharData( mobIndex, mobData, MI2_PlayerName )
end

-----------------------------------------------------------------------------
-- MI2_RecordSpellResult()
--
-- Count one of your spells against a mob for the resistance statistics.
-- "school" is the short school key (ar, fi, fr, ho, na, sh), result is
-- "HIT", "RESIST" or "IMMUNE".
-----------------------------------------------------------------------------
function MI2_RecordSpellResult( mobIndex, school, result )
	if MobInfoConfig.SaveResist ~= 1 or not MI2_SpellSchoolColors[school] or MI2_SkipCritter( mobIndex ) then return end
	local resists = MI2_FetchMobData( mobIndex ).resists
	if result == "HIT" then
		resists[school.."Hits"] = (resists[school.."Hits"] or 0) + 1
	elseif result == "RESIST" then
		-- a resist after "immune" was recorded keeps the immune marker
		if (resists[school] or 0) >= 0 then
			resists[school] = (resists[school] or 0) + 1
		end
	elseif result == "IMMUNE" then
		resists[school] = -1
	end
	MI2_StoreResistData( mobIndex )
end

-----------------------------------------------------------------------------
-- MI2_AddTwoMobs()
--
-- Add the data of mobData2 to mobData1 (used to combine the different
-- levels of one creature and to merge imported data).
-----------------------------------------------------------------------------
function MI2_AddTwoMobs( mobData1, mobData2 )
	mobData1.loots = (mobData1.loots or 0) + (mobData2.loots or 0)
	mobData1.kills = (mobData1.kills or 0) + (mobData2.kills or 0)
	mobData1.emptyLoots = (mobData1.emptyLoots or 0) + (mobData2.emptyLoots or 0)
	mobData1.clothCount = (mobData1.clothCount or 0) + (mobData2.clothCount or 0)
	mobData1.copper = (mobData1.copper or 0) + (mobData2.copper or 0)
	mobData1.itemValue = (mobData1.itemValue or 0) + (mobData2.itemValue or 0)
	mobData1.skinCount = (mobData1.skinCount or 0) + (mobData2.skinCount or 0)
	if mobData2.mobType then mobData1.mobType = mobData2.mobType end
	if not mobData1.xp then mobData1.xp = mobData2.xp end
	if not mobData1.lowHpAction then mobData1.lowHpAction = mobData2.lowHpAction end

	MI2_CombineLocations( mobData1, mobData2.location )

	if not mobData1.dps then
		mobData1.dps = mobData2.dps
	elseif mobData2.dps then
		mobData1.dps = floor( ((2.0 * mobData1.dps) + mobData2.dps) / 3.0 )
	end

	-- resists: an "immune" marker (-1) on either side wins, counters add up
	local resdat1 = mobData1.resists or {}
	local resdat2 = mobData2.resists or {}
	for school in pairs(MI2_SpellSchoolColors) do
		local r1, r2 = resdat1[school], resdat2[school]
		if (r1 and r1 < 0) or (r2 and r2 < 0) then
			resdat1[school] = -1
		elseif r1 or r2 then
			resdat1[school] = (r1 or 0) + (r2 or 0)
		end
		local hits = (resdat1[school.."Hits"] or 0) + (resdat2[school.."Hits"] or 0)
		resdat1[school.."Hits"] = hits > 0 and hits or nil
	end
	mobData1.resists = resdat1

	if (mobData2.minDamage or 99999) < (mobData1.minDamage or 99999) then
		mobData1.minDamage = mobData2.minDamage
	end
	if (mobData2.maxDamage or 0) > (mobData1.maxDamage or 0) then
		mobData1.maxDamage = mobData2.maxDamage
	end

	if mobData2.itemList then
		if not mobData1.itemList then mobData1.itemList = {} end
		for itemID, amount in pairs(mobData2.itemList) do
			mobData1.itemList[itemID] = (mobData1.itemList[itemID] or 0) + amount
		end
	end

	if mobData1.loots == 0 then mobData1.loots = nil end
	if mobData1.kills == 0 then mobData1.kills = nil end
	if mobData1.emptyLoots == 0 then mobData1.emptyLoots = nil end
	if mobData1.clothCount == 0 then mobData1.clothCount = nil end
	if mobData1.copper == 0 then mobData1.copper = nil end
	if mobData1.itemValue == 0 then mobData1.itemValue = nil end
	if mobData1.skinCount == 0 then mobData1.skinCount = nil end
	if mobData1.dps == 0 then mobData1.dps = nil end
end

-----------------------------------------------------------------------------
-- copper2text()
--
-- Turn a copper amount into text with coin icons.
-----------------------------------------------------------------------------
function copper2text(copper)
	return mifontWhite..GetCoinTextureString(copper, 0)
end

-----------------------------------------------------------------------------
-- MI2_ParseCoinText()
--
-- Turn the text of a money loot slot ("1 Gold 3 Silver 40 Copper") into
-- copper. The coin names are the ones the game itself uses (GOLD, SILVER,
-- COPPER).
-----------------------------------------------------------------------------
local function MI2_FindCoins( text, coinName )
	if not coinName or coinName == "" then return nil end
	local escaped = string.gsub( strtrim(coinName), "([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1" )
	return tonumber( string.match( text, "(%d+)%s*"..escaped ) )
end

function MI2_ParseCoinText( text )
	if not text then return 0 end
	local g = MI2_FindCoins( text, GOLD ) or 0
	local s = MI2_FindCoins( text, SILVER ) or 0
	local c = MI2_FindCoins( text, COPPER ) or 0
	return g * COPPER_PER_GOLD + s * COPPER_PER_SILVER + c
end

-----------------------------------------------------------------------------
-- MI2_FindItemValue() / MI2_ComputeItemValue()
--
-- Vendor sell price of one item / of all recorded loot of a mob. Items
-- whose data the game has not loaded yet count as 0 and are requested, so
-- the value becomes complete a moment later.
-----------------------------------------------------------------------------
local MI2_ItemValueCache = {}      -- [itemID] = sell price, for items the game has loaded

function MI2_FindItemValue( itemID )
	local value = MI2_ItemValueCache[itemID]
	if value then return value end
	if not MI2_IsItemCached( itemID ) then return 0 end
	local _, _, _, _, _, _, _, _, _, _, sellPrice = C_Item.GetItemInfo( itemID )
	value = sellPrice or 0
	MI2_ItemValueCache[itemID] = value
	return value
end

function MI2_ComputeItemValue( mobData, mobIndex )
	if not mobData.itemList then
		MI2_DecodeItemList( nil, mobData, mobIndex or "" )
	end
	if not mobData.itemList then return nil end
	local total = 0
	for itemID, amount in pairs(mobData.itemList) do
		total = total + MI2_FindItemValue( itemID ) * amount
	end
	return total > 0 and total or nil
end

-----------------------------------------------------------------------------
-- MI2_RecordAllLootItems()
--
-- Record the content of the open loot window for a mob. Returns nothing.
--   * a window with clam meat belongs to a clam: nothing is recorded
--   * a window that starts with leather / hide / scales is skinning loot
--   * everything else is a normal loot (numItems 0 = empty corpse)
-- Items are recorded if their quality reaches the "ItemsQuality" option.
-- Counters and money belong to the basic info and are only changed while
-- "Record basic Mob info" is on; items only while item recording is on.
-----------------------------------------------------------------------------
local function MI2_RecordLootSlot( mobIndex, mobData, slotID, saveBasic )
	if LootSlotIsCoin( slotID ) then
		if saveBasic then
			local _, coinText = GetLootSlotInfo( slotID )
			mobData.copper = (mobData.copper or 0) + MI2_ParseCoinText( coinText )
		end
		return
	end

	local itemID = GetLootSlotItemID( slotID )
	if not itemID then return end       -- slot was already emptied
	local _, _, quantity, slotQuality = GetLootSlotInfo( slotID )
	quantity = (quantity and quantity > 0) and quantity or 1

	-- quality 0 (Poor) .. 5; the item cache knows best, the loot slot is the fallback
	local quality = C_Item.IsItemDataCachedByID( itemID ) and C_Item.GetItemQualityByID( itemID ) or slotQuality
	if MobInfoConfig.SaveItems == 1 and quality and (quality + 1) >= MobInfoConfig.ItemsQuality then
		if not mobData.itemList then mobData.itemList = {} end
		mobData.itemList[itemID] = (mobData.itemList[itemID] or 0) + quantity
		MI2_AddItemToXRefTable( mobIndex, itemID, quantity )
		MI2_IndexCreatureItem( MI2_GetIndexCreatureID( mobIndex ), itemID )
	end
	return itemID
end

function MI2_RecordAllLootItems( mobIndex, numItems )
	-- look before recording: a clam must not change anything, and the
	-- first item tells whether this is skinning loot
	local skinningLoot, firstItem = false, true
	for slotID = 1, numItems do
		local itemID = GetLootSlotItemID( slotID )
		if itemID then
			if miClamLoot[itemID] then return end
			if firstItem and miSkinLoot[itemID] then skinningLoot = true end
			firstItem = false
		end
	end
	if MI2_SkipCritter( mobIndex ) then return end
	-- each corpse is recorded once (see "Corpse memory")
	if not MI2_ClaimCorpseLoot( UnitGUID("target"), skinningLoot and "skin" or "loot" ) then return end

	local mobData = MI2_FetchMobData( mobIndex )
	local saveBasic = (MobInfoConfig.SaveBasicInfo == 1)
	local clothThisLoot = false
	for slotID = 1, numItems do
		local itemID = MI2_RecordLootSlot( mobIndex, mobData, slotID, saveBasic )
		if itemID and miClothLoot[itemID] then clothThisLoot = true end
	end

	if saveBasic then
		if skinningLoot then
			mobData.skinCount = (mobData.skinCount or 0) + 1
		else
			mobData.loots = (mobData.loots or 0) + 1
			if numItems < 1 then
				mobData.emptyLoots = (mobData.emptyLoots or 0) + 1
			end
			-- cloth is counted once per loot, not once per cloth stack
			if clothThisLoot then
				mobData.clothCount = (mobData.clothCount or 0) + 1
			end
		end
		MI2_StoreBasicInfo( mobIndex, mobData )
	end
	if MobInfoConfig.SaveItems == 1 then
		MI2_StoreLootItems( mobIndex, mobData )
	end
end

function MI2_IsSkinningItem( itemID ) return miSkinLoot[itemID] ~= nil end
function MI2_IsClothItem( itemID ) return miClothLoot[itemID] ~= nil end

-- Items that are shown as one tooltip line: returns the ID that stands for
-- the whole group, or nil for a normal item.
function MI2_GetCollapsedItem( itemID )
	local collapsed = MI2_ItemCollapseList[itemID]
	if not collapsed then return nil end
	if collapsed == 0 then
		for id in pairs(MI2_ItemCollapseList) do MI2_ItemCollapseList[id] = itemID end
		collapsed = itemID
	end
	return collapsed
end

-----------------------------------------------------------------------------
-- Corpse memory
--
-- A corpse must be counted only once, however often its loot window is
-- opened (items left behind, a group member looting in between, auto loot
-- on an already empty corpse). Every corpse has its own GUID, so the last
-- corpses are remembered by GUID together with what was recorded for them:
-- the normal loot, the skinning loot, or both.
-----------------------------------------------------------------------------
local MI2_CORPSE_MEMORY = 40

-- Returns true if this kind of loot ("loot" or "skin") still has to be
-- recorded for the corpse, and remembers that it now is.
function MI2_ClaimCorpseLoot( guid, kind )
	if not guid then return true end          -- no GUID: cannot tell, record it
	local corpse = MI2_RecentCorpses[guid]
	if not corpse then
		corpse = {}
		MI2_RecentCorpses[guid] = corpse
		table.insert( MI2_CorpseOrder, guid )
		if table.getn(MI2_CorpseOrder) > MI2_CORPSE_MEMORY then
			MI2_RecentCorpses[table.remove( MI2_CorpseOrder, 1 )] = nil
		end
	end
	if corpse[kind] then return false end
	corpse[kind] = true
	return true
end
