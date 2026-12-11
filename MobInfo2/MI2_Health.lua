if not C_Item then return end

--
-- MI2_Health.lua
--
-- Works out the real health of mobs and players and shows health and mana
-- as numbers on the target frame.
--
-- Most servers only tell the client the health of a unit outside your group
-- as a percentage. The maximum health is then calculated from the damage
-- the unit takes (UNIT_COMBAT) and how far its percentage drops
-- (UNIT_HEALTH): damage / percent lost * 100. When the server does send
-- real values (the maximum is not 100) they are used directly.
--
-- A stored value is "points/percent". The percent part also tells how good
-- the value is:
--   200 : exact (read from real health values)          quality 3
--   100 : calculated from a fight that started at 100%   quality 2
--   else: a rough estimate                               quality 1
--

-- font and size that are currently set on the target frame texts
local lOldFontId = 0
local lOldFontSize = 0

-- state of the calculation for the current target
local MI2_HpPctList = {}    -- { percent, number of damage samples at that time }
local MI2_HpDmg = {}        -- running damage totals, one per damage event
local MI2_HpData = { totalDmg = 0, newQuality = 0 }

-----------------------------------------------------------------------------
-- MI2_HpDecode()
--
-- Split a stored "points/percent" value into its two numbers.
-----------------------------------------------------------------------------
function MI2_HpDecode( hpData )
	local _, _, pts, pct = string.find( hpData, "^(%d+)/(%d+)$" )
	return tonumber( pts ), tonumber( pct )
end

-----------------------------------------------------------------------------
-- Functions for macros and other addons (the MobHealth interface)
--
-- MobHealth_GetTargetCurHP() : current health of the target, or nil
-- MobHealth_GetTargetMaxHP() : maximum health of the target, or nil
-- MobHealth_PPP( index )     : health points per percent of a mob, 0 if
--                              unknown. The index is "creatureID:level".
--   local ppp = MobHealth_PPP( UnitCreatureID("target")..":"..UnitLevel("target") )
--   local curHealth = floor( UnitHealth("target") * ppp + 0.5 )
--   local maxHealth = floor( 100 * ppp + 0.5 )
-----------------------------------------------------------------------------
function MobHealth_GetTargetCurHP()
	return MI2_Target.curHealth
end

function MobHealth_GetTargetMaxHP()
	return MI2_Target.maxHealth
end

function MobHealth_PPP( index )
	local hpData = index and MI2_MobHpDB[index]
	if hpData then
		local pts, pct = MI2_HpDecode( hpData )
		if pts and pct and pct ~= 0 then
			return pts / pct
		end
	end
	return 0
end

-- read "maximum health, quality" from a health database (nil, 0 if unknown)
local function MI2_HpGet( database, index )
	local hpData = database[index]
	if not hpData then return nil, 0 end

	local pts, pct = MI2_HpDecode( hpData )
	if not pts or not pct or pct == 0 then return nil, 0 end
	if pct == 200 then
		return pts / 2, 3
	elseif pct == 100 then
		return pts, 2
	end
	return floor( pts * 100 / pct + 0.5 ), 1
end

-- write a maximum health value with its quality to a health database
local function MI2_HpSet( database, index, hpMax, quality )
	hpMax = floor( hpMax + 0.51 )
	if quality == 3 then
		database[index] = (hpMax * 2).."/200"
	elseif quality == 2 then
		database[index] = hpMax.."/100"
	else
		database[index] = floor( hpMax / 2 + 0.51 ).."/50"
	end
end

-----------------------------------------------------------------------------
-- MI2_HpSetNewTarget()
--
-- Start the health calculation for a new target and show its health.
-----------------------------------------------------------------------------
function MI2_HpSetNewTarget()
	local unitHealth = UnitHealth("target")

	MI2_HpData = { totalDmg = 0, newQuality = 0 }
	MI2_HpDmg = {}
	MI2_HpPctList = {}
	if unitHealth > 0 and MI2_Target.healthDB then
		MI2_HpData.dbMax, MI2_HpData.dbQuality = MI2_HpGet( MI2_Target.healthDB, MI2_Target.index )

		MI2_Target.showHealth = 1
		if unitHealth == 100 then
			-- a fight that starts at full health gives the better value
			tinsert( MI2_HpPctList, { 100, 0 } )
			MI2_HpData.newQuality = 2
		else
			MI2_HpData.newQuality = 1
		end
		MI2_RecordTargetHealth( unitHealth )
	else
		MobHealth_Display()
	end
end

-----------------------------------------------------------------------------
-- MI2_AbbrevNumber()
--
-- Shorten a number: 4250 -> "4.25k", 1200000 -> "1.20m".
-----------------------------------------------------------------------------
function MI2_AbbrevNumber( n )
	if n >= 1000000 then
		return string.format( "%.2fm", n / 1000000 )
	elseif n >= 1000 then
		return string.format( "%.2fk", n / 1000 )
	end
	return tostring( n )
end

-----------------------------------------------------------------------------
-- MobHealth_Display()
--
-- Show health and mana of the target as text on the target frame, as
-- value, as percentage or both, depending on the options.
-----------------------------------------------------------------------------
function MobHealth_Display()
	local healthText, manaText

	if MI2_Target.showHealth then
		if MobInfoConfig.TargetHealth == 1 and MI2_Target.maxHealth and MI2_Target.curHealth then
			if MobInfoConfig.AbbrevHP == 1 then
				healthText = MI2_AbbrevNumber( MI2_Target.curHealth )
			else
				healthText = string.format( "%d", MI2_Target.curHealth )
			end
		end
		if MobInfoConfig.HealthPercent == 1 and MI2_Target.unitHealth then
			if healthText then
				healthText = healthText..string.format( " (%d%%)", MI2_Target.unitHealth )
			else
				healthText = string.format( "%d%%", MI2_Target.unitHealth )
			end
		end
	end

	local maxmana = UnitManaMax("target")
	if maxmana and maxmana > 0 then
		local mana = UnitMana("target")
		if MobInfoConfig.TargetMana == 1 then
			if MobInfoConfig.AbbrevHP == 1 then
				manaText = MI2_AbbrevNumber( mana )
			else
				manaText = string.format( "%d", mana )
			end
		end
		if MobInfoConfig.ManaPercent == 1 then
			if manaText then
				manaText = manaText..string.format( " (%d%%)", floor( 100.0 * mana / maxmana ) )
			else
				manaText = string.format( "%d%%", floor( 100.0 * mana / maxmana ) )
			end
		end
	end

	MI2_MobHealthText:SetText( healthText or "" )
	MI2_MobManaText:SetText( manaText or "" )
end

-- set the font of the health / mana texts (1 = number font, 2 = game font,
-- 3 = quest text font); does nothing if font and size did not change
local function MI2_MobHealth_SetFont( fontId, fontSize )
	if fontId == lOldFontId and fontSize == lOldFontSize then return end
	lOldFontId = fontId
	lOldFontSize = fontSize

	local fontName
	if fontId == 1 then
		fontName = "Fonts\\ARIALN.TTF"
	elseif fontId == 2 then
		fontName = "Fonts\\FRIZQT__.TTF"
	else
		fontName = "Fonts\\MORPHEUS.TTF"
	end
	MI2_MobHealthText:SetFont( fontName, fontSize, "OUTLINE" )
	MI2_MobManaText:SetFont( fontName, fontSize, "OUTLINE" )
end

-----------------------------------------------------------------------------
-- MI2_MobHealth_SetPos()
--
-- Apply the position, font and size options to the target frame texts.
-----------------------------------------------------------------------------
function MI2_MobHealth_SetPos()
	MI2_MobHealthText:SetPoint( "TOP", "TargetFrameHealthBar", "BOTTOM", MobInfoConfig.HealthPosX, MobInfoConfig.HealthPosY )
	MI2_MobManaText:SetPoint( "TOP", "TargetFrameManaBar", "BOTTOM", MobInfoConfig.ManaPosX, MobInfoConfig.ManaPosY )
	MI2_MobHealth_SetFont( MobInfoConfig.TargetFont, MobInfoConfig.TargetFontSize )
	MobHealth_Display()
end

-----------------------------------------------------------------------------
-- MI2_MobHealth_Reset()
--
-- Delete all health data: the mob values and the player values.
-----------------------------------------------------------------------------
function MI2_MobHealth_Reset()
	MI2_MobHealth_ClearTargetData()
	for _, mobInfo in pairs(MobInfoDB) do
		if type(mobInfo) == "table" then
			mobInfo.mh = nil
		end
	end
	MobHealthPlayerDB = {}
end

-----------------------------------------------------------------------------
-- MI2_SaveTargetHealthData()
--
-- Store the health value calculated for the current target. A new value of
-- the same quality as the stored one is blended with it; a rough value
-- (less than 10% of the health seen) never counts as more than quality 1.
-----------------------------------------------------------------------------
function MI2_SaveTargetHealthData()
	if not MI2_Target.index or not MI2_Target.healthDB or not MI2_HpData.newMax then return end

	local isMobHp = (MI2_Target.healthDB == MI2_MobHpDB)
	if isMobHp and MobInfoConfig.SaveMobHp == 0 then return end
	if not isMobHp and MobInfoConfig.RecordPlayerHp == 0 then return end

	local newHpMax = MI2_HpData.newMax
	local newQuality = MI2_HpData.newQuality
	if MI2_HpData.pct and MI2_HpData.pct < 10 then newQuality = 1 end
	if newQuality == MI2_HpData.dbQuality and MI2_HpData.dbMax then
		local delta = newHpMax / 100 + 1
		if MI2_HpData.dbQuality == 1 or abs( MI2_HpData.dbMax - newHpMax ) > delta then
			newHpMax = (MI2_HpData.dbMax + newHpMax) / 2
		else
			newHpMax = max( MI2_HpData.dbMax, newHpMax )
		end
	elseif newQuality < (MI2_HpData.dbQuality or 0) then
		-- never replace a better value with a worse one
		return
	end
	MI2_HpSet( MI2_Target.healthDB, MI2_Target.index, newHpMax, newQuality )
end

-----------------------------------------------------------------------------
-- MI2_MobHealth_ClearTargetData()
--
-- Delete the health value of the current target.
-----------------------------------------------------------------------------
function MI2_MobHealth_ClearTargetData()
	if MI2_Target.index and MI2_Target.healthDB then
		MI2_Target.healthDB[MI2_Target.index] = nil
		MI2_Target = {}
		MI2_HpData = { totalDmg = 0, newQuality = 0 }
		MobHealth_Display()
	end
end

-----------------------------------------------------------------------------
-- MI2_CalculateHp()
--
-- Calculate the maximum health from the samples of this fight.
-- Every sample (percent, damage so far) gives a candidate
-- "damage * 100 / percent lost". The two candidates from the newest
-- percentage (damage before and after the hit that caused it) are compared
-- with the candidates of all earlier samples, and the one that most earlier
-- samples agree with (within 2%) wins.
-----------------------------------------------------------------------------
local function MI2_CalculateHp()
	local numDmg = getn( MI2_HpDmg )
	local numPct = getn( MI2_HpPctList )
	if numPct < 2 or numDmg < 2 then return end

	local firstPct = MI2_HpPctList[1][1]
	local lastPct = MI2_HpPctList[numPct][1]
	local deltaPct = firstPct - lastPct
	local dmg1 = MI2_HpDmg[MI2_HpPctList[numPct][2]]
	if not dmg1 or deltaPct <= 0 then return end
	local dmg2 = (MI2_HpDmg[MI2_HpPctList[numPct][2] + 1] or dmg1)
	local hpm1 = dmg1 * 100 / deltaPct
	local hpm2 = dmg2 * 100 / deltaPct
	MI2_HpData.pct = deltaPct

	local hpm1Count = 0
	local hpm2Count = 0
	local hpm1Delta = (hpm1 / 50) + 1
	local hpm2Delta = (hpm2 / 50) + 1
	for i = 2, (numPct - 1) do
		local dmg = MI2_HpDmg[MI2_HpPctList[i][2]]
		local pctLost = firstPct - MI2_HpPctList[i][1]
		if dmg and pctLost > 0 then
			local hpm = dmg * 100 / pctLost
			if abs( hpm - hpm1 ) < hpm1Delta then hpm1Count = hpm1Count + 1 end
			if abs( hpm - hpm2 ) < hpm2Delta then hpm2Count = hpm2Count + 1 end
		end
	end

	local hpm, hpmCount, hpmDelta
	if hpm2Count > hpm1Count then
		hpm, hpmCount, hpmDelta = hpm2, hpm2Count, hpm2Delta
	else
		hpm, hpmCount, hpmDelta = hpm1, hpm1Count, hpm1Delta
	end

	if not MI2_HpData.maxCount or hpmCount >= MI2_HpData.maxCount then
		MI2_HpData.maxCount = hpmCount
		if MI2_HpData.newMax and abs( hpm - MI2_HpData.newMax ) < hpmDelta then
			MI2_HpData.newMax = max( hpm, MI2_HpData.newMax )
		else
			MI2_HpData.newMax = hpm
		end
	end
end

-----------------------------------------------------------------------------
-- MI2_RecordTargetCombat()
--
-- The target took damage (or was healed): add it to the running total.
-----------------------------------------------------------------------------
function MI2_RecordTargetCombat( damage, isHeal )
	if isHeal then
		MI2_HpData.totalDmg = max( (MI2_HpData.totalDmg - damage), 0 )
	else
		MI2_HpData.totalDmg = MI2_HpData.totalDmg + damage
	end
	if MI2_HpData.totalDmg > 0 then
		tinsert( MI2_HpDmg, MI2_HpData.totalDmg )
		if MI2_HpData.pctAdded then
			MI2_CalculateHp()
			MI2_HpData.pctAdded = nil
		end
	end
end

-----------------------------------------------------------------------------
-- MI2_RecordTargetHealth()
--
-- The health of the target changed: take a new sample and refresh the
-- health shown on the target frame.
-----------------------------------------------------------------------------
function MI2_RecordTargetHealth( health )
	if not MI2_HpData.dbQuality then return end      -- target has no health database

	local unitHpMax = UnitHealthMax("target")
	if unitHpMax ~= 100 and unitHpMax > 0 then
		-- the server sends real health values
		MI2_HpData.newMax = unitHpMax
		MI2_HpData.newQuality = 3
		MI2_HpData.pctAdded = nil
		MI2_Target.unitHealth = floor( 100.0 * health / unitHpMax + 0.5 )
		MI2_Target.curHealth = health
		MI2_Target.maxHealth = unitHpMax
	else
		MI2_Target.unitHealth = health
		if MI2_HpData.newQuality < 3 and health > 1 and health < 100 then
			tinsert( MI2_HpPctList, { health, getn( MI2_HpDmg ) } )
			MI2_HpData.pctAdded = true
		end
		local hpMax = (MI2_HpData.newMax or MI2_HpData.dbMax)
		if hpMax then
			if MI2_HpData.dbQuality < 2 or not MI2_Target.maxHealth then
				MI2_Target.maxHealth = floor( hpMax + 0.5 )
				if MI2_HpData.dbQuality < 1 then
					-- first value ever for this unit: store it right away
					MI2_SaveTargetHealthData()
				end
			end
			MI2_Target.curHealth = floor( (MI2_Target.maxHealth * health) / 100 + 0.5 )
		end
	end

	MobHealth_Display()
end
