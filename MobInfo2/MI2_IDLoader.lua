if not C_Item then return end

--
-- MI2_IDLoader.lua
--
-- Item and creature data (names, quality, prices) is loaded by the game on
-- request and arrives a moment later. This file
--   * queues those requests so only a few are in flight at a time,
--   * gives priority to what is on screen (the open tooltip, the target),
--   * refreshes the open tooltip when data it was waiting for arrives.
--

-----------------------------------------------------------------------------
-- A queue that keeps insertion order and can remove any entry quickly
-- (a doubly linked list plus a lookup table).
-----------------------------------------------------------------------------
local function NewQueue()
	return { nodes = {} }
end

local function Add(queue, id)
	if queue.nodes[id] then return end
	local node = { id = id, previous = queue.last }
	if queue.last then queue.last.following = node else queue.first = node end
	queue.last, queue.nodes[id] = node, node
end

local function Remove(queue, id)
	local node = queue.nodes[id]
	if not node then return end
	if node.previous then node.previous.following = node.following else queue.first = node.following end
	if node.following then node.following.previous = node.previous else queue.last = node.previous end
	queue.nodes[id] = nil
end

local function Take(queue)
	local node = queue.first
	if not node then return end
	Remove(queue, node.id)
	return node.id
end

-----------------------------------------------------------------------------
-- Item requests
--
-- queues[1] : items of the open tooltip
-- queues[2] : items some other part of the UI asked about
-- queues[3] : background preload of every item in the database
-- targetQueue / targetItems : loot of the current target, loaded first
-----------------------------------------------------------------------------
local queues = { NewQueue(), NewQueue(), NewQueue() }
local waiting, retryAt = {}, {}        -- requests in flight / failed items and when to retry
local pending, scheduled = 0, false
local targetItems, targetQueue = {}, NewQueue()
local creatureItems = {}               -- [creatureID] = { [itemID] = true }
local MAX_PENDING, BACKGROUND_PENDING, BATCH_SIZE = 32, 24, 8
local RETRY_DELAY, REFRESH_DELAY = 30, 0.25

local function IsReady(itemID)
	return C_Item.IsItemDataCachedByID(itemID)
end

local function MayRequest(itemID)
	return not (retryAt[itemID] and GetTime() < retryAt[itemID])
end

function MI2_IndexCreatureItem(creatureID, itemID)
	if not creatureID then return end
	local items = creatureItems[creatureID]
	if not items then
		items = {}
		creatureItems[creatureID] = items
	end
	items[itemID] = true
end

function MI2_ResetCreatureItems()
	creatureItems = {}
end

function MI2_HasPriorityItems()
	return next(targetItems) ~= nil
end

local function Enqueue(itemID, priority)
	if not itemID or itemID <= 0 or IsReady(itemID) or waiting[itemID] or not MayRequest(itemID) then return end
	Add(queues[priority], itemID)
end

-- Send the next batch of requests. Target items go first; the background
-- queues only run while fewer than BACKGROUND_PENDING requests are open.
local function Pump()
	scheduled = false
	local examined = 0
	while pending < MAX_PENDING and examined < BATCH_SIZE do
		local itemID = Take(targetQueue)
		if not itemID and not MI2_HasPriorityItems() then
			itemID = Take(queues[1])
			if not itemID and pending < BACKGROUND_PENDING then
				itemID = Take(queues[2]) or Take(queues[3])
			end
		end
		if not itemID then break end
		examined = examined + 1
		for i = 1, 3 do Remove(queues[i], itemID) end
		if IsReady(itemID) then
			targetItems[itemID] = nil
		elseif not waiting[itemID] and MayRequest(itemID) then
			waiting[itemID] = true
			pending = pending + 1
			-- the answer arrives as ITEM_DATA_LOAD_RESULT (see MI2_ItemLoadDone)
			C_Item.RequestLoadItemDataByID(itemID)
		elseif not waiting[itemID] then
			targetItems[itemID] = nil
		end
	end
	if pending < MAX_PENDING and (targetQueue.first or
		(not MI2_HasPriorityItems() and (queues[1].first or
		(pending < BACKGROUND_PENDING and (queues[2].first or queues[3].first))))) then
		MI2_ItemPreload_Next()
	end
	if not MI2_HasPriorityItems() then MI2_CreaturePreload_Next() end
end

function MI2_ItemPreload_Next()
	if scheduled then return end
	scheduled = true
	C_Timer.After(0.05, Pump)
end

-- queue every item of the database that is not loaded yet
function MI2_PreloadItems()
	for itemID in pairs(MI2_GetXRefItemTable()) do Enqueue(itemID, 3) end
	MI2_ItemPreload_Next()
end

-- the loot of the new target is loaded before anything else
function MI2_PrioritizeCreatureItems(creatureID)
	for itemID in pairs(targetItems) do Enqueue(itemID, 3) end
	targetItems, targetQueue = {}, NewQueue()
	for itemID in pairs(creatureItems[creatureID] or {}) do
		if not IsReady(itemID) and MayRequest(itemID) then
			targetItems[itemID] = true
			if not waiting[itemID] then Add(targetQueue, itemID) end
		end
	end
	MI2_ItemPreload_Next()
end

-- True if the item data is loaded. If not, the item is queued so it will
-- be loaded soon; the caller shows a placeholder until then.
function MI2_IsItemCached(itemID)
	if IsReady(itemID) then return true end
	Enqueue(itemID, 2)
	MI2_ItemPreload_Next()
	return false
end

-- an item request was answered
function MI2_ItemLoadDone(itemID, success)
	if waiting[itemID] then
		waiting[itemID] = nil
		pending = pending - 1
	end
	if success then retryAt[itemID] = nil else retryAt[itemID] = GetTime() + RETRY_DELAY end
	targetItems[itemID] = nil
	Remove(targetQueue, itemID)
	MI2_ItemPreload_Next()
end

-----------------------------------------------------------------------------
-- Creature requests that should jump the preload queue
-- (the mob under the mouse, mobs listed in an item tooltip)
-----------------------------------------------------------------------------
local visibleCreatures, creatureScheduled = NewQueue(), false

function MI2_TakeVisibleCreature()
	return Take(visibleCreatures)
end

function MI2_HasVisibleCreatures()
	return visibleCreatures.first ~= nil
end

function MI2_ScheduleCreatureLoads()
	if creatureScheduled then return end
	creatureScheduled = true
	C_Timer.After(0.05, function()
		creatureScheduled = false
		MI2_CreaturePreload_Next()
	end)
end

function MI2_QueueCreatureLoad(creatureID)
	if not C_CreatureInfo.GetCreatureInfoByID(creatureID) and
		not MI2_CreaturePreloadWaiting[creatureID] then
		Add(visibleCreatures, creatureID)
		MI2_ScheduleCreatureLoads()
	end
end

-----------------------------------------------------------------------------
-- Tooltip watch
--
-- "watch" describes the tooltip MobInfo last added lines to and what it is
-- still waiting for. When that data arrives the tooltip is refreshed, but
-- only if it still shows the same mob or item. Refreshes are bundled: at
-- most one every REFRESH_DELAY seconds.
-----------------------------------------------------------------------------
local watch, refreshScheduled = nil, false

function MI2_ClearTooltipWatch()
	watch = nil
	MI2_ItemTooltipNameLines = {}
end

local function SameTooltip(state)
	if watch ~= state or not GameTooltip:IsVisible() or not MI2_IsTooltipEnabled() then return false end
	if state.kind == "item" then
		local _, link, itemID = GameTooltip:GetItem()
		return itemID == state.itemID and link == state.link
	end
	local _, guid = GameTooltip:GetUnitGUID()
	return guid == state.guid and UnitGUID(state.unit) == state.guid
end

local function Refresh()
	refreshScheduled = false
	local state = watch
	if not state or not state.dirty or not SameTooltip(state) then return end
	state.dirty = nil
	if state.kind == "mob" then
		-- setting the unit again rebuilds the tooltip through the hook
		GameTooltip:SetUnit(state.unit)
	else
		if not MI2_IsItemTooltipDone() and MI2_BuildItemDataTooltip(state.itemID, GameTooltip) then
			MI2_SetItemTooltipDone()
			GameTooltip:Show()
		end
		local changed = false
		for creatureID in pairs(MI2_ItemTooltipNameLines) do
			changed = MI2_UpdateItemTooltipMobName(creatureID, true) or changed
		end
		if changed then GameTooltip:Show() end
	end
end

local function MarkDirty()
	if not watch then return end
	watch.dirty = true
	if refreshScheduled then return end
	refreshScheduled = true
	C_Timer.After(REFRESH_DELAY, Refresh)
end

-- remember the mob tooltip and request the loot items it could not show
function MI2_WatchMobItems(creatureID, mobData, unit)
	local guid = UnitGUID(unit)
	if not guid then return end
	watch = { kind = "mob", guid = guid, unit = unit, items = {}, creatureID = creatureID }
	local isTarget = UnitCreatureID("target") == creatureID
	for itemID in pairs(mobData.itemList or {}) do
		MI2_IndexCreatureItem(creatureID, itemID)
		if not IsReady(itemID) then
			watch.items[itemID] = true
			if isTarget and MayRequest(itemID) then
				targetItems[itemID] = true
				if not waiting[itemID] then Add(targetQueue, itemID) end
			else
				Enqueue(itemID, 1)
			end
		end
	end
	MI2_ItemPreload_Next()
end

function MI2_WatchItemTooltip(itemID, link)
	watch = { kind = "item", itemID = itemID, link = link }
end

function MI2_TooltipItemLoaded(itemID)
	if not watch then return end
	if watch.kind == "mob" and watch.items[itemID] then
		watch.items[itemID] = nil
		MarkDirty()
	end
end

function MI2_TooltipCreatureLoaded(creatureID)
	if not watch then return end
	if (watch.kind == "mob" and watch.creatureID == creatureID) or
		(watch.kind == "item" and MI2_ItemTooltipNameLines[creatureID]) then MarkDirty() end
end
