if not C_Item then return end

--
-- MI2_Events.lua
--
-- Everything that reacts to the game: start-up, target changes, the combat
-- log, loot windows, cache results and the tooltip hooks.
--
-- Combat data comes from ClassicAPI's COMBAT_LOG_EVENT_UNFILTERED, which
-- names every unit by GUID. Damage, kills and resists are therefore credited
-- to the exact mob they belong to, in every game language.
--

MI2_Target = {}          -- what MobInfo knows about the current target
MI2_CurZone = 0          -- area ID of the player's zone
MI2_IsNonMobLoot = nil   -- true while a chest / herb / ore is being opened

local MI2_EventHandlers = {}
local MI2_EventFrame               -- the frame all game events arrive on
local MI2_LootFrameOpen = false
local MI2_PlayerGUID, MI2_PetGUID
local MI2_XpPattern, MI2_XpOrder, MI2_OpenLockPattern
local MI2_AltDown                  -- ALT state while a key event is handled (else nil)

-- combat log spell school (bit mask) -> MobInfo school key
local MI2_SchoolKeys = { [2] = "ho", [4] = "fi", [8] = "na", [16] = "fr", [32] = "sh", [64] = "ar" }

-----------------------------------------------------------------------------
-- Message scanning
--
-- Two things are still only available as chat text: the XP a kill gave and
-- "You perform <skill> on <object>" (opening chests, herbs, ore). The scan
-- patterns are built from the game's own format strings, so they match in
-- every language:
--   * "%s" / "%d" and the positional forms "%1$s" / "%2$d" become captures;
--     "order" tells which argument each capture holds, because a
--     translation may reorder them
--   * "|1a;b;" lets the game pick one of two word endings (Korean). The
--     ending is part of the text that follows a name, so it is remembered
--     in order.endings and cut off the captured name again
-----------------------------------------------------------------------------
function MI2_BuildScanPattern( formatString )
	local order, parts = { endings = {} }, {}
	local pos, len = 1, string.len( formatString )
	local lastWasText = false          -- true right after a "%s" capture
	while pos <= len do
		local _, last, position, kind = string.find( formatString, "^%%(%d*)%$?([sd])", pos )
		local _, endingLast, ending1, ending2 = string.find( formatString, "^|%d([^;]*);([^;]*);", pos )
		if last then
			table.insert( order, tonumber(position) or (table.getn(order) + 1) )
			table.insert( parts, kind == "d" and "(%d+)" or "(.+)" )
			lastWasText = (kind == "s")
			pos = last + 1
		elseif endingLast then
			if lastWasText then
				order.endings[table.getn(order)] = { ending1, ending2 }
			else
				table.insert( parts, ".-" )
			end
			lastWasText = false
			pos = endingLast + 1
		elseif string.sub( formatString, pos, pos + 1 ) == "%%" then
			table.insert( parts, "%%" )                 -- a literal percent sign
			lastWasText = false
			pos = pos + 2
		else
			local char = string.sub( formatString, pos, pos )
			if string.find( char, "^[%(%)%.%%%+%-%*%?%[%]%^%$]" ) then char = "%"..char end
			table.insert( parts, char )
			lastWasText = false
			pos = pos + 1
		end
	end
	return table.concat( parts ), order
end

-- returns the captured arguments in the order of the format string
function MI2_ScanMessage( message, pattern, order )
	local found = { string.find( message, pattern ) }
	if not found[1] then return nil end
	local args = {}
	for capture, position in ipairs(order) do
		local value = found[capture + 2]
		local endings = order.endings[capture]
		if endings and value then
			-- cut the word ending the game added to the name
			for _, ending in ipairs(endings) do
				local cut = string.len( value ) - string.len( ending )
				if ending ~= "" and cut > 0 and string.sub( value, cut + 1 ) == ending then
					value = string.sub( value, 1, cut )
					break
				end
			end
		end
		args[position] = value
	end
	return args[1], args[2], args[3], args[4]
end

-----------------------------------------------------------------------------
-- GUID -> mob index
--
-- The combat log identifies mobs by GUID. A GUID is also a valid unit
-- token, so the creature ID and level can be read from it while the mob is
-- in view. The result is remembered for the rest of the fight.
-----------------------------------------------------------------------------
local MI2_GuidIndex = {}
local MI2_GuidCount = 0
local MI2_GUID_CACHE_SIZE = 300

local function MI2_RememberGuid( guid, mobIndex )
	if MI2_GuidIndex[guid] == nil then
		if MI2_GuidCount >= MI2_GUID_CACHE_SIZE then
			MI2_GuidIndex = {}
			MI2_GuidCount = 0
		end
		MI2_GuidCount = MI2_GuidCount + 1
	end
	MI2_GuidIndex[guid] = mobIndex
end

-- Database index, creature ID and level of an attackable creature, given
-- its unit token or GUID. Returns nil for players, for friendly units and
-- for creatures the game does not know yet.
function MI2_GetUnitMobIndex( unit )
	if not UnitExists( unit ) or UnitIsPlayer( unit ) then return nil end
	local creatureID = UnitCreatureID( unit )
	local level = UnitLevel( unit )
	if not creatureID or not level or level == 0 then return nil end
	if not MI2_IsKnownCreature( creatureID ) then return nil, creatureID end
	MI2_MigrateMobEntry( creatureID, UnitName( unit ), level )
	local mobIndex = MI2_ResolveMobIndex( creatureID, level )
	return mobIndex, creatureID, level
end

local function MI2_GetGuidIndex( guid )
	if not guid then return nil end
	local mobIndex = MI2_GuidIndex[guid]
	if mobIndex == nil then
		mobIndex = MI2_GetUnitMobIndex( guid )
		if mobIndex then MI2_RememberGuid( guid, mobIndex ) end
	end
	return mobIndex
end

-- spell resists only say something about a mob that is not far above you
local function MI2_ResistsCount( mobIndex )
	local _, level = MI2_GetIndexComponents( mobIndex )
	return level and level > 0 and level < (UnitLevel("player") + 5)
end

-- stuns, roots, fears etc. can be "immune" without the whole school being immune
local function MI2_HasMechanic( spellId )
	if not spellId or not C_Spell or not C_Spell.GetSpellMechanicByID then return false end
	local mechanic = C_Spell.GetSpellMechanicByID( spellId )
	if mechanic and mechanic > 0 then return true end
	local effects = C_Spell.GetSpellEffectMechanics and C_Spell.GetSpellEffectMechanics( spellId )
	if effects then
		for i = 1, 3 do
			if (effects[i] or 0) > 0 then return true end
		end
	end
	return false
end

-----------------------------------------------------------------------------
-- Fights
--
-- One record per mob you (or your pet) are damaging:
--   MI2_Fights[guid] = { index, name, start, last, damage, spell, spellTime }
-- When the mob dies or you leave combat the damage per second is recorded.
-----------------------------------------------------------------------------
local MI2_Fights = {}
local MI2_FIGHT_TIMEOUT = 60

local function MI2_EndFight( guid )
	local fight = MI2_Fights[guid]
	if not fight then return end
	MI2_Fights[guid] = nil
	MI2_RecordDps( fight.index, fight.last - fight.start, fight.damage )
end

local function MI2_EndAllFights()
	for guid in pairs(MI2_Fights) do
		MI2_EndFight( guid )
	end
end

-- the fight record for a mob GUID, created on your first hit
local function MI2_GetFight( guid, name, timestamp )
	local fight = MI2_Fights[guid]
	if fight then
		if timestamp - fight.last <= MI2_FIGHT_TIMEOUT then return fight end
		MI2_EndFight( guid )      -- stale: the mob reset or was left alone
	end
	local mobIndex = MI2_GetGuidIndex( guid )
	if not mobIndex then return nil end
	-- like the first hit took one second, so a single hit never looks like
	-- endless damage per second
	fight = { index = mobIndex, name = name, start = timestamp - 1.0, last = timestamp, damage = 0 }
	MI2_Fights[guid] = fight
	return fight
end

-- Count one landed spell for the resist statistics. A spell that does
-- damage and also leaves a debuff reports twice; the second report within
-- half a second is ignored.
local function MI2_CountSpellHit( fight, spellName, school, timestamp )
	if not MI2_ResistsCount( fight.index ) then return end
	if fight.spell == spellName and timestamp - (fight.spellTime or 0) < 0.5 then return end
	fight.spell, fight.spellTime = spellName, timestamp
	local schoolKey = MI2_SchoolKeys[school]
	if schoolKey then
		MI2_RecordSpellResult( fight.index, schoolKey, "HIT" )
	end
end

-----------------------------------------------------------------------------
-- Kills
--
-- A kill is counted when the combat log reports that you or your pet
-- killed a mob (PARTY_KILL), or when you gain XP for a mob. Both usually
-- arrive for the same kill, in either order, so the last few kills are
-- remembered to count each mob only once and to attach the XP to it.
-----------------------------------------------------------------------------
local MI2_RecentKills = {}
local MI2_KILL_MEMORY = 8          -- kills remembered
local MI2_KILL_WINDOW = 5          -- seconds in which kill and XP belong together

local function MI2_AddRecentKill( kill )
	table.insert( MI2_RecentKills, 1, kill )
	MI2_RecentKills[MI2_KILL_MEMORY + 1] = nil
	return kill
end

local function MI2_OnMobKilled( guid, name )
	local now = GetTime()
	for _, kill in ipairs(MI2_RecentKills) do
		if kill.guid == guid then return end
		if not kill.guid and kill.name == name and now - kill.time <= MI2_KILL_WINDOW then
			kill.guid = guid       -- already counted when its XP arrived
			return
		end
	end
	local fight = MI2_Fights[guid]
	local mobIndex = (fight and fight.index) or MI2_GetGuidIndex( guid )
	if not mobIndex then return end
	MI2_AddRecentKill( { guid = guid, name = name, index = mobIndex, time = now } )
	MI2_RecordKill( mobIndex, true )
end

local function MI2_OnKillXp( name, xp )
	local now = GetTime()
	for _, kill in ipairs(MI2_RecentKills) do
		if kill.name == name and not kill.xp and now - kill.time <= MI2_KILL_WINDOW then
			kill.xp = xp
			MI2_RecordKill( kill.index, false, xp )
			return
		end
	end
	-- no kill report (yet): find the mob by name among the mobs being
	-- fought, then the current and the previous target
	local mobIndex
	for _, fight in pairs(MI2_Fights) do
		if fight.name == name then mobIndex = fight.index break end
	end
	if not mobIndex and MI2_Target.name == name then mobIndex = MI2_Target.mobIndex end
	if not mobIndex and MI2_LastTarget and MI2_LastTarget.name == name then mobIndex = MI2_LastTarget.mobIndex end
	if not mobIndex then return end
	MI2_AddRecentKill( { name = name, index = mobIndex, time = now, xp = xp } )
	MI2_RecordKill( mobIndex, true, xp )
end

-----------------------------------------------------------------------------
-- MI2_EventCombatLog()
--
-- Handler for COMBAT_LOG_EVENT_UNFILTERED. This event fires for every hit
-- near you, so the handler first looks at the kind of event (arg2) and only
-- reads the details for the few kinds it uses.
-----------------------------------------------------------------------------
local MI2_DamageEvents = {
	SWING_DAMAGE = "swing", RANGE_DAMAGE = "direct", SPELL_DAMAGE = "direct",
	SPELL_PERIODIC_DAMAGE = "periodic", DAMAGE_SHIELD = "periodic",
}

local function MI2_EventCombatLog()
	local subevent = arg2
	local kind = MI2_DamageEvents[subevent]

	if kind then
		local timestamp, _, _, sourceGUID, _, _, _, destGUID, destName, _, _, a12, a13, a14, a15, _, _, a18, _, _, a21 = CombatLogGetCurrentEventInfo()
		-- swing events have no spell prefix: amount is value 12, critical 18;
		-- all others carry spellId, spellName, spellSchool first
		local amount, critical, spellName, school
		if kind == "swing" then
			amount, critical = a12, a18
		else
			amount, critical, spellName, school = a15, a21, a13, a14
		end
		if type(amount) ~= "number" or amount <= 0 then return end

		if sourceGUID == MI2_PlayerGUID or (MI2_PetGUID and sourceGUID == MI2_PetGUID) then
			-- your damage (or your pet's) on a mob
			if destGUID == MI2_PlayerGUID then return end
			local fight = MI2_GetFight( destGUID, destName, timestamp )
			if fight then
				fight.last = timestamp
				fight.damage = fight.damage + amount
				if subevent == "SPELL_DAMAGE" and sourceGUID == MI2_PlayerGUID then
					MI2_CountSpellHit( fight, spellName, school, timestamp )
				end
			end
		elseif destGUID == MI2_PlayerGUID and kind ~= "periodic" and not critical then
			-- a mob's normal hit on you
			local mobIndex = MI2_GetGuidIndex( sourceGUID )
			if mobIndex then
				MI2_RecordDamage( mobIndex, amount )
			end
		end

	elseif subevent == "SPELL_MISSED" or subevent == "SPELL_PERIODIC_MISSED" then
		local _, _, _, sourceGUID, _, _, _, destGUID, _, _, _, spellId, _, school, missType = CombatLogGetCurrentEventInfo()
		if missType == "IMMUNE" and MI2_HasMechanic( spellId ) then return end
		if sourceGUID == MI2_PlayerGUID and (missType == "RESIST" or missType == "IMMUNE") then
			local mobIndex = MI2_GetGuidIndex( destGUID )
			local schoolKey = MI2_SchoolKeys[school]
			if mobIndex and schoolKey and MI2_ResistsCount( mobIndex ) then
				MI2_RecordSpellResult( mobIndex, schoolKey, missType )
			end
		end

	elseif subevent == "SPELL_AURA_APPLIED" then
		local timestamp, _, _, sourceGUID, _, _, _, destGUID, destName, _, _, _, spellName, school, auraType = CombatLogGetCurrentEventInfo()
		if sourceGUID == MI2_PlayerGUID and destGUID ~= MI2_PlayerGUID and auraType == "DEBUFF" then
			local fight = MI2_GetFight( destGUID, destName, timestamp )
			if fight then
				fight.last = timestamp
				MI2_CountSpellHit( fight, spellName, school, timestamp )
			end
		end

	elseif subevent == "PARTY_KILL" then
		local _, _, _, sourceGUID, _, _, _, destGUID, destName = CombatLogGetCurrentEventInfo()
		if sourceGUID == MI2_PlayerGUID or (MI2_PetGUID and sourceGUID == MI2_PetGUID) then
			MI2_OnMobKilled( destGUID, destName )
		end
		MI2_EndFight( destGUID )

	elseif subevent == "UNIT_DIED" or subevent == "UNIT_DESTROYED" then
		local _, _, _, _, _, _, _, destGUID = CombatLogGetCurrentEventInfo()
		MI2_EndFight( destGUID )
	end
end

-----------------------------------------------------------------------------
-- XP, pet, combat end
-----------------------------------------------------------------------------
-- "<mob> dies, you gain <n> experience."
local function MI2_EventXpGain()
	local creature, xp = MI2_ScanMessage( arg1, MI2_XpPattern, MI2_XpOrder )
	if creature and tonumber(xp) then
		MI2_OnKillXp( creature, tonumber(xp) )
	end
end

local function MI2_EventUnitPet()
	if arg1 == "player" then
		MI2_PetGUID = UnitGUID( "pet" )
	end
end

-- leaving combat ends every fight
local function MI2_EventCombatEnd()
	MI2_EndAllFights()
end

-----------------------------------------------------------------------------
-- MI2_EventMonsterEmote()
--
-- "<mob> attempts to run away in fear!" marks the mob as one that runs at
-- low health. The sender's GUID tells exactly which mob it was.
-----------------------------------------------------------------------------
local function MI2_EventMonsterEmote()
	if not string.find( arg1, MI2_CHATMSG_MONSTEREMOTE, 1, true ) then return end
	local mobIndex = MI2_GetGuidIndex( GetCurrentChatGUID() )
	if not mobIndex and MI2_Target.name == arg2 then
		mobIndex = MI2_Target.mobIndex
	end
	MI2_RecordLowHpAction( mobIndex, 1 )
end

-----------------------------------------------------------------------------
-- Loot
--
-- LOOT_OPENED : record the loot of the dead target
-- LOOT_CLOSED : with auto loot an empty corpse only sends this event
-- A loot window that follows "You perform ... on ..." (chest, herb, ore)
-- is not mob loot and is skipped. A corpse that is opened again is
-- recognised by MI2_RecordAllLootItems and not counted twice.
-----------------------------------------------------------------------------
local function MI2_EventLootOpened()
	local index = MI2_Target.mobIndex
	MI2_LootFrameOpen = true

	local nonMobLoot = MI2_IsNonMobLoot
	MI2_IsNonMobLoot = false
	if nonMobLoot or not index or not UnitIsDead( "target" ) then return end

	MI2_RecordAllLootItems( index, GetNumLootItems() )
end

local function MI2_EventLootClosed()
	local mobIndex = MI2_Target.mobIndex
	if mobIndex and not MI2_LootFrameOpen and UnitIsDead( "target" ) then
		MI2_RecordAllLootItems( mobIndex, 0 )
	end
	MI2_LootFrameOpen = false
end

-- "You perform <skill> on <object>": a chest, herb or ore is being opened
local function MI2_EventSelfBuff()
	if string.find( arg1, MI2_OpenLockPattern ) then
		MI2_IsNonMobLoot = true
	end
end

-----------------------------------------------------------------------------
-- Target health, mana and the live values in the mob tooltip
-----------------------------------------------------------------------------
-- UNIT_COMBAT: damage and healing on the target feed the health estimate
local function MI2_EventUnitCombat()
	if arg1 == "target" and MI2_Target.index and arg4 and arg4 > 0 then
		MI2_RecordTargetCombat( arg4, arg2 == "HEAL" )
	end
end

local function MI2_UpdateLiveTooltip( unit )
	if MI2_TooltipUnit and GameTooltip:IsShown() and UnitIsUnit( unit, MI2_TooltipUnit ) then
		MI2_UpdateTooltipHealthMana()
	end
end

local function MI2_EventUnitHealth()
	if arg1 == "target" then
		MI2_RecordTargetHealth( UnitHealth("target") )
	end
	MI2_UpdateLiveTooltip( arg1 )
end

-- UNIT_MANA / UNIT_RAGE / UNIT_ENERGY / UNIT_FOCUS
local function MI2_EventUnitPower()
	if arg1 == "target" then
		MobHealth_Display()
	end
	MI2_UpdateLiveTooltip( arg1 )
end

-----------------------------------------------------------------------------
-- MI2_OnTargetChanged()
--
-- Fill MI2_Target with what MobInfo needs to know about the new target and
-- save the health data of the previous one.
--   MI2_Target.mobIndex : database index (attackable mobs only)
--   MI2_Target.index    : health database key (mob index or player GUID)
--   MI2_Target.healthDB : MI2_MobHpDB or MobHealthPlayerDB
-----------------------------------------------------------------------------
function MI2_OnTargetChanged()
	MI2_PrioritizeCreatureItems( not UnitIsPlayer("target") and UnitCreatureID("target") or nil )
	MI2_IsNonMobLoot = false

	if MI2_Target.index then
		MI2_SaveTargetHealthData()
	end
	if MI2_Target.mobIndex then
		MI2_LastTarget = { name = MI2_Target.name, mobIndex = MI2_Target.mobIndex }
	end

	local name = UnitName("target")
	local level = UnitLevel("target")
	MI2_Target = {}

	if name and level and UnitIsPlayer("target") then
		-- players are keyed by GUID; move a record that an old version
		-- stored under the name
		local guid = UnitGUID("target")
		if guid and MobHealthPlayerDB[name] and not MobHealthPlayerDB[guid] then
			MobHealthPlayerDB[guid] = MobHealthPlayerDB[name]
			MobHealthPlayerDB[name] = nil
		end
		MI2_Target = { name = name, level = level, class = UnitClass("target"), guid = guid,
			index = guid or name, healthDB = MobHealthPlayerDB }

	elseif name and level and UnitCanAttack( "player", "target" ) then
		local mobIndex, creatureID = MI2_GetUnitMobIndex( "target" )
		if mobIndex then
			local guid = UnitGUID("target")
			MI2_Target = { name = name, level = level, class = UnitClass("target"), guid = guid,
				creatureID = creatureID, mobIndex = mobIndex, index = mobIndex, healthDB = MI2_MobHpDB }
			if guid then MI2_RememberGuid( guid, mobIndex ) end
			MI2_RecordLocationAndType( mobIndex )
		elseif creatureID then
			-- not known to the game yet (possibly a short lived summon):
			-- load it, MI2_MouseoverCreatureLoaded then calls this again
			MI2_RequestMouseoverCreature( creatureID )
		end
	end

	MI2_HpSetNewTarget()
	MI2_RefreshDatabasePage()
end

-----------------------------------------------------------------------------
-- Tooltip hooks
--
-- OnTooltipSetUnit / OnTooltipSetItem fire whenever the tooltip gets a unit
-- or an item. The handlers only add lines; anything that would rebuild the
-- tooltip is done later from a timer (see MI2_IDLoader.lua).
-----------------------------------------------------------------------------
local MI2_ItemTooltipShown = {}    -- [tooltip] = true once our lines are in

local function MI2_TooltipEnabled()
	if MobInfoConfig.DisableMobInfo ~= 0 then return false end
	if MobInfoConfig.KeypressMode == 0 then return true end
	-- while an ALT key event is handled its state comes from the event
	if MI2_AltDown ~= nil then return MI2_AltDown end
	return IsAltKeyDown() and true or false
end
MI2_IsTooltipEnabled = MI2_TooltipEnabled

local function MI2_OnTooltipSetUnit()
	MI2_HealthLine, MI2_ManaLine, MI2_TooltipUnit = nil, nil, nil
	if not MI2_TooltipEnabled() then return end

	local _, unit = this:GetUnit()
	if not unit or UnitIsPlayer( unit ) or not UnitCreatureType( unit ) or UnitIsFriend( "player", unit ) then return end

	local mobIndex, creatureID, level = MI2_GetUnitMobIndex( unit )
	if not mobIndex then
		if creatureID then
			-- unknown creature: load it and build the tooltip when it arrives
			MI2_WatchMobItems( creatureID, {}, unit )
			MI2_RequestMouseoverCreature( creatureID )
		end
		return
	end
	MI2_BuildMobInfoTooltip( creatureID, level, nil, unit )
	this:Show()
end

local function MI2_OnTooltipSetItem()
	local tooltip = this
	if MI2_ItemTooltipShown[tooltip] or not MI2_TooltipEnabled() then return end
	local _, link, itemID = tooltip:GetItem()
	if not itemID then return end

	if tooltip == GameTooltip then
		MI2_CurrentItemID = itemID
		MI2_WatchItemTooltip( itemID, link )
	end
	if MI2_BuildItemDataTooltip( itemID, tooltip ) then
		MI2_ItemTooltipShown[tooltip] = true
		tooltip:Show()
	end
end

-- true once the "Dropped By" lines are in the GameTooltip
function MI2_IsItemTooltipDone()
	return MI2_ItemTooltipShown[GameTooltip]
end
function MI2_SetItemTooltipDone()
	MI2_ItemTooltipShown[GameTooltip] = true
end

local function MI2_OnTooltipCleared()
	MI2_ItemTooltipShown[this] = nil
	if this == GameTooltip then
		MI2_ClearTooltipWatch()
		MI2_HealthLine, MI2_ManaLine, MI2_TooltipUnit = nil, nil, nil
		MI2_CurrentItemID = nil
	end
end

local function MI2_InstallTooltipHooks()
	GameTooltip:HookScript( "OnTooltipSetUnit", MI2_OnTooltipSetUnit )
	for _, tooltip in ipairs({ GameTooltip, ItemRefTooltip }) do
		tooltip:HookScript( "OnTooltipSetItem", MI2_OnTooltipSetItem )
		tooltip:HookScript( "OnTooltipCleared", MI2_OnTooltipCleared )
		tooltip:HookScript( "OnHide", MI2_OnTooltipCleared )
	end
end

-----------------------------------------------------------------------------
-- MI2_EventModifierChanged()
--
-- "Hold ALT Key for Mob Info": pressing or releasing ALT while a mob
-- tooltip is open sets the tooltip again, with or without the MobInfo lines.
-- The key state is taken from the event, because IsAltKeyDown() can still
-- report the old state while the event is being handled.
-----------------------------------------------------------------------------
local function MI2_EventModifierChanged()
	if arg1 ~= "LALT" and arg1 ~= "RALT" then return end
	if MobInfoConfig.DisableMobInfo == 1 or MobInfoConfig.KeypressMode == 0 then return end
	if not GameTooltip:IsVisible() then return end
	local _, unit = GameTooltip:GetUnit()
	if not unit or not UnitExists( unit ) then return end

	MI2_AltDown = (arg2 == 1)
	GameTooltip:SetUnit( unit )
	MI2_AltDown = nil

	-- SetUnit colours the name by default rules: restore the reaction colour
	local reaction = UnitReaction( "player", unit )
	local color = reaction and FACTION_BAR_COLORS and FACTION_BAR_COLORS[reaction]
	if color and GameTooltipTextLeft1 then
		GameTooltipTextLeft1:SetTextColor( color.r, color.g, color.b )
	end
end

-----------------------------------------------------------------------------
-- Creature and item data that arrived from the server
-----------------------------------------------------------------------------
local MI2_MouseoverRequested = {}

-- Load a creature the game does not know yet. The request is sent on the
-- next frame so it never runs while a tooltip is being built.
function MI2_RequestMouseoverCreature( creatureID )
	if MI2_MouseoverRequested[creatureID] then return end
	MI2_MouseoverRequested[creatureID] = true
	C_Timer.After( 0, function()
		MI2_QueueCreatureLoad( creatureID )
	end )
end

local function MI2_MouseoverCreatureLoaded( creatureID, success )
	if not MI2_MouseoverRequested[creatureID] then return end
	MI2_MouseoverRequested[creatureID] = nil
	if not success then return end
	if not MI2_Target.index and UnitCreatureID("target") == creatureID then
		MI2_OnTargetChanged()
	end
end

-- CREATURE_DATA_LOAD_RESULT: arg1 = creature ID, arg2 = success
local function MI2_EventCreatureDataLoaded()
	local creatureID, success = arg1, arg2
	if not creatureID then return end
	MI2_CreaturePreload_Done( creatureID )
	MI2_FinishRankMigration( creatureID, success )

	if not success then
		-- allow a new request the next time the creature is needed
		MI2_MouseoverRequested[creatureID] = nil
		MI2_CreatureRequested[creatureID] = nil
		return
	end

	-- the mob type of the current target can be stored now
	if MI2_Target.creatureID == creatureID and MI2_Target.mobIndex and MobInfoConfig.SaveBasicInfo == 1 then
		local info = C_CreatureInfo.GetCreatureInfoByID( creatureID )
		local mobData = MI2_FetchMobData( MI2_Target.mobIndex )
		if info and mobData.mobType ~= MI2_RankToMobType( info.rank ) then
			mobData.mobType = MI2_RankToMobType( info.rank )
			MI2_StoreBasicInfo( MI2_Target.mobIndex, mobData )
		end
	end

	MI2_MouseoverCreatureLoaded( creatureID, success )
	MI2_TooltipCreatureLoaded( creatureID )
	MI2_RefreshSearchNames()
end

-- GET_ITEM_INFO_RECEIVED / ITEM_DATA_LOAD_RESULT: arg1 = item ID, arg2 = success
local function MI2_EventItemInfoReceived()
	local itemID, success = arg1, arg2
	if not itemID then return end
	local cached = C_Item.IsItemDataCachedByID( itemID )
	if event == "ITEM_DATA_LOAD_RESULT" or cached then
		MI2_ItemLoadDone( itemID, cached or success == true )
	end
	if cached then
		MI2_TooltipItemLoaded( itemID )
	end
end

-----------------------------------------------------------------------------
-- Start-up
-----------------------------------------------------------------------------
local function MI2_EventZoneChanged()
	MI2_SetNewZone()
end

local function MI2_EventPlayerLogin()
	MI2_PlayerGUID = UnitGUID( "player" )
	MI2_PetGUID = UnitGUID( "pet" )
	MI2_SetNewZone()
	-- pick up a target that survived a /reload
	MI2_OnTargetChanged()
	-- warm the item and creature caches, a little at a time
	MI2_PreloadItems()
	C_Timer.After( 5, MI2_PreloadCreatureNames )
end

-- player health data is only kept between sessions if the option says so
local function MI2_EventPlayerLogout()
	MI2_EndAllFights()
	if MI2_Target.index then MI2_SaveTargetHealthData() end
	if MobInfoConfig.SavePlayerHp ~= 1 then
		MobHealthPlayerDB = {}
	end
end

-----------------------------------------------------------------------------
-- MI2_InitializeEventTable()
--
-- Register the events that the current recording options need and
-- unregister the others, so nothing is processed that would not be stored.
-----------------------------------------------------------------------------
function MI2_InitializeEventTable()
	if not MI2_EventFrame then return end
	for eventName, eventInfo in pairs(MI2_EventHandlers) do
		local enabled = eventInfo.always
				or MobInfoConfig.SaveBasicInfo == 1 and eventInfo.basic
				or MobInfoConfig.SaveCharData == 1 and eventInfo.char
				or MobInfoConfig.SaveItems == 1 and eventInfo.items
				or MobInfoConfig.SaveLocation == 1 and eventInfo.loc
				or MobInfoConfig.SaveResist == 1 and eventInfo.resist
		if enabled then
			MI2_EventFrame:RegisterEvent( eventName )
		else
			MI2_EventFrame:UnregisterEvent( eventName )
		end
	end
end

-----------------------------------------------------------------------------
-- MI2_VariablesLoaded()
--
-- The saved variables are available: set everything up.
-----------------------------------------------------------------------------
local function MI2_VariablesLoaded()
	MI2_InitOptions()
	MI2_UpdateMinimapButton()

	-- confirmation dialog used by the delete / import / trim actions
	StaticPopupDialogs["MOBINFO_CONFIRMATION"] = {
		button1 = OKAY,
		button2 = CANCEL,
		showAlert = 1,
		timeout = 0,
		exclusive = 1,
		whileDead = 1,
		interruptCinematic = 1,
	}

	MI2_CleanupDatabases()
	MI2_SlashInit()
	MI2_BuildXRefItemTable()

	-- the shipped import data is only needed until it has been imported
	if MI2_Import_Signature and MobInfoConfig.ImportSignature == MI2_Import_Signature then
		MobInfoDB_Import = nil
	end

	MI2_InitializeEventTable()
	MI2_InstallTooltipHooks()
	MI2_MobHealth_SetPos()
	MI2_RegisterOptions()
end

-----------------------------------------------------------------------------
-- MI2_OnEvent() / MI2_OnLoad()
--
-- MI2_OnLoad runs when the addon's frame is created (before the saved
-- variables are loaded); MI2_OnEvent passes each event to its handler.
-- In the handler table "always" events are always registered, the other
-- flags tie an event to a recording option (see MI2_InitializeEventTable).
-----------------------------------------------------------------------------
function MI2_OnEvent( event )
	local handler = MI2_EventHandlers[event]
	if handler then handler.f() end
end

function MI2_OnLoad( frame )
	MI2_EventFrame = frame
	MI2_EventHandlers = {
		VARIABLES_LOADED = { f = MI2_VariablesLoaded, always = 1 },
		PLAYER_LOGIN = { f = MI2_EventPlayerLogin, always = 1 },
		PLAYER_LOGOUT = { f = MI2_EventPlayerLogout, always = 1 },
		PLAYER_TARGET_CHANGED = { f = MI2_OnTargetChanged, always = 1 },
		UNIT_COMBAT = { f = MI2_EventUnitCombat, always = 1 },
		UNIT_HEALTH = { f = MI2_EventUnitHealth, always = 1 },
		UNIT_MANA = { f = MI2_EventUnitPower, always = 1 },
		UNIT_RAGE = { f = MI2_EventUnitPower, always = 1 },
		UNIT_ENERGY = { f = MI2_EventUnitPower, always = 1 },
		UNIT_FOCUS = { f = MI2_EventUnitPower, always = 1 },
		UNIT_PET = { f = MI2_EventUnitPet, always = 1 },
		MODIFIER_STATE_CHANGED = { f = MI2_EventModifierChanged, always = 1 },
		CREATURE_DATA_LOAD_RESULT = { f = MI2_EventCreatureDataLoaded, always = 1 },
		GET_ITEM_INFO_RECEIVED = { f = MI2_EventItemInfoReceived, always = 1 },
		ITEM_DATA_LOAD_RESULT = { f = MI2_EventItemInfoReceived, always = 1 },

		LOOT_OPENED = { f = MI2_EventLootOpened, basic = 1, items = 1 },
		LOOT_CLOSED = { f = MI2_EventLootClosed, basic = 1, items = 1 },
		CHAT_MSG_SPELL_SELF_BUFF = { f = MI2_EventSelfBuff, basic = 1, items = 1 },
		CHAT_MSG_MONSTER_EMOTE = { f = MI2_EventMonsterEmote, basic = 1 },
		ZONE_CHANGED_NEW_AREA = { f = MI2_EventZoneChanged, loc = 1 },
		ZONE_CHANGED_INDOORS = { f = MI2_EventZoneChanged, loc = 1 },

		COMBAT_LOG_EVENT_UNFILTERED = { f = MI2_EventCombatLog, char = 1, resist = 1 },
		CHAT_MSG_COMBAT_XP_GAIN = { f = MI2_EventXpGain, char = 1 },
		PLAYER_REGEN_ENABLED = { f = MI2_EventCombatEnd, char = 1 },
	}

	MI2_XpPattern, MI2_XpOrder = MI2_BuildScanPattern( COMBATLOG_XPGAIN_FIRSTPERSON )
	MI2_OpenLockPattern = MI2_BuildScanPattern( OPEN_LOCK_SELF )

	-- only these are needed before the saved variables are loaded
	frame:RegisterEvent( "VARIABLES_LOADED" )
	frame:RegisterEvent( "CREATURE_DATA_LOAD_RESULT" )
	frame:RegisterEvent( "GET_ITEM_INFO_RECEIVED" )
	frame:RegisterEvent( "ITEM_DATA_LOAD_RESULT" )

	-- MI2_Import.lua has just filled MobInfoDB with the shipped database:
	-- set it aside and start empty, the saved variables load next
	MI2_PrepareForImport()
	MobInfoDB = { ["DatabaseVersion:0"] = { ver = MI2_DB_VERSION, sv = MI2_DB_SV } }
	MI2_CharTable = { charCount = 0 }
	MobHealthPlayerDB = {}

	-- other addons look for these to detect a MobHealth compatible addon
	if not MobHealth_OnEvent then
		MobHealthFrame = frame
		MobHealth_OnEvent = MI2_OnEvent
	end
end
