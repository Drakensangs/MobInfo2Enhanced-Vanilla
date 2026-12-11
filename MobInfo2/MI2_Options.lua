if not C_Item then return end

--
-- MI2_Options.lua
--
-- The MobInfo2 options, shown inside the ClassicAPI Options window
-- (Game Menu > Options > AddOns > MobInfo2). There is one page per former
-- tab: Tooltip, Health/Mana, Database and Search.
--
-- Each page keeps the arrangement of the original options dialog, drawn
-- with the controls of the ClassicAPI Options window. A page is only built
-- when it is shown for the first time.
--
-- Every control is named like its entry in MI2_OPTIONS ("MI2_Opt...") and
-- gets its label and help tooltip from there (see localization.lua).
--

-- The page layout uses the coordinates of the original 448 x 438 dialog,
-- stretched to fill the Options window.
local SX, SY = 1.46, 1.15            -- horizontal / vertical stretch
local ROW = 23                       -- height of one option row (20 * SY)
local CHECK = 23                     -- size of a checkbox
local ORIGIN_X, ORIGIN_Y = 10, -58   -- where the original dialog area starts on a page
local PAGE_WIDTH = 645               -- usable width of a page
local LIST_ROWS, LIST_ROW_HEIGHT = 21, 17

local function X(x) return floor( x * SX + 0.5 ) end
local function Y(y) return floor( y * SY + 0.5 ) end

local pages = {}                     -- [key] = page frame ("root", "tooltip", "health", "database", "search")
local controls = {}                  -- [option widget name] = control, for refreshing
local tooltipPageControls = {}       -- controls that grey out with "Disable Tooltip Info"
local footerButtons = {}             -- extra Tooltip footer buttons added by other addons
local refreshing = false             -- true while controls are being set from the options
local lastPage = "tooltip"

-----------------------------------------------------------------------------
-- Help tooltip of a control: its label, the help line and the extra info
-- from MI2_OPTIONS, shown in the tooltip of the Options window.
-----------------------------------------------------------------------------
local function FillHelpTooltip( tooltip, name )
	local option = MI2_OPTIONS[name]
	if not option then return end
	tooltip:AddLine( option.text ~= "" and option.text or option.help, 1, 1, 1 )
	if option.text ~= "" then
		tooltip:AddLine( option.help, 1, 0.82, 0 )
	end
	if option.info then
		tooltip:AddLine( option.info, 1, 0.82, 0 )
	end
end

local function ShowHelpTooltip( owner, name, xOffset )
	local tooltip = SettingsTooltip or GameTooltip
	tooltip:SetOwner( owner, "ANCHOR_RIGHT", xOffset or 0, 0 )
	FillHelpTooltip( tooltip, name )
	tooltip:Show()
end

local function HideHelpTooltip()
	(SettingsTooltip or GameTooltip):Hide()
end

-- The hover highlight of a control: a faint white bar exactly as large as
-- the control's own cell, so highlights of neighbours never overlap.
local function AddHighlight( frame, width, height )
	local highlight = frame:CreateTexture( nil, "BACKGROUND" )
	highlight:SetTexture( 1, 1, 1, 0.1 )
	highlight:SetPoint( "TOPLEFT", frame, "TOPLEFT", 0, 0 )
	highlight:SetWidth( width )
	highlight:SetHeight( height )
	highlight:Hide()
	frame.MI2Highlight = highlight
	return highlight
end

-- Make a label fit into maxWidth so it is never cut off: use the small
-- font if the normal one is too wide, and wrap onto a second line if even
-- that is not enough (long translations).
local function FitLabel( label, maxWidth )
	if label:GetStringWidth() > maxWidth then
		label:SetFontObject( GameFontNormalSmall )
		if label:GetStringWidth() > maxWidth then
			label:SetWidth( maxWidth )
		end
	end
end

-----------------------------------------------------------------------------
-- Control builders. x / y are positions in the original dialog; "parent"
-- is the page content frame. Each builder registers the control in
-- "controls" so MI2_RefreshOptionPages can update it.
-----------------------------------------------------------------------------

-- A titled box around a group of options.
local function NewBox( parent, x, y, width, height, title )
	local box = CreateFrame( "Frame", nil, parent )
	box:SetPoint( "TOPLEFT", parent, "TOPLEFT", X(x), Y(y) )
	box:SetWidth( X(width) )
	box:SetHeight( Y(height) )
	local bg = box:CreateTexture( nil, "BACKGROUND" )
	bg:SetAllPoints( box )
	bg:SetTexture( 1, 1, 1, 0.03 )
	for _, edge in ipairs({ { "TOPLEFT", "TOPRIGHT" }, { "BOTTOMLEFT", "BOTTOMRIGHT" }, { "TOPLEFT", "BOTTOMLEFT" }, { "TOPRIGHT", "BOTTOMRIGHT" } }) do
		local line = box:CreateTexture( nil, "BORDER" )
		line:SetTexture( 1, 1, 1, 0.15 )
		line:SetPoint( edge[1], box, edge[1], 0, 0 )
		line:SetPoint( edge[2], box, edge[2], 0, 0 )
		if edge[1] == "TOPLEFT" and edge[2] == "TOPRIGHT" or edge[1] == "BOTTOMLEFT" and edge[2] == "BOTTOMRIGHT" then
			line:SetHeight( 1 )
		else
			line:SetWidth( 1 )
		end
	end
	if title then
		local text = box:CreateFontString( nil, "ARTWORK", "GameFontHighlight" )
		text:SetPoint( "BOTTOMLEFT", box, "TOPLEFT", 6, 3 )
		text:SetText( title )
		box.Title = text
	end
	return box
end

-- A checkbox with its label. "cellWidth" is the width of the whole entry
-- (box + label): the click area and the hover highlight cover exactly that.
-- onClick (optional) replaces the default action of toggling the option.
local function NewCheck( parent, name, px, py, cellWidth, onClick )
	local check = CreateFrame( "CheckButton", name, parent, "SettingsCheckboxTemplate" )
	check:SetWidth( CHECK )
	check:SetHeight( CHECK )
	check:SetPoint( "TOPLEFT", parent, "TOPLEFT", px, py )
	check:SetHitRectInsets( 0, -(cellWidth - CHECK), 0, 0 )

	-- the template's hover bar spans its parent; make it span this entry only
	if check.HoverBackground then
		check.HoverBackground:ClearAllPoints()
		check.HoverBackground:SetPoint( "TOPLEFT", check, "TOPLEFT", 0, 0 )
		check.HoverBackground:SetPoint( "BOTTOMRIGHT", check, "BOTTOMRIGHT", cellWidth - CHECK, 0 )
	end
	check.MI2CellWidth = cellWidth

	local label = check:CreateFontString( name.."Text", "ARTWORK", "GameFontNormal" )
	label:SetPoint( "LEFT", check, "RIGHT", 2, 0 )
	label:SetJustifyH( "LEFT" )
	label:SetText( MI2_OPTIONS[name].text )
	FitLabel( label, cellWidth - CHECK - 4 )
	check.Label = label

	check:SetTooltipFunc( function() FillHelpTooltip( SettingsTooltip, name ) end )
	check:SetCustomTooltipAnchoring( check, "ANCHOR_RIGHT", cellWidth - CHECK, 0 )
	check:SetScript( "OnClick", function()
		if onClick then
			onClick( check:GetChecked() and 1 or 0 )
		else
			MI2_SetOption( string.sub( name, 8 ) )
		end
	end )
	controls[name] = check
	return check
end

-- enable / disable a button, slider or edit box
local function SetEnabled( control, enabled )
	if control.Steppers then
		control.Steppers:SetEnabled( enabled )
		control.Title:SetTextColor( (enabled and NORMAL_FONT_COLOR or GRAY_FONT_COLOR):GetRGB() )
	elseif control.Dropdown then
		control.Dropdown:SetEnabled( enabled )
		if control.IncrementButton then control.IncrementButton:SetEnabled( enabled ) end
		if control.DecrementButton then control.DecrementButton:SetEnabled( enabled ) end
	elseif enabled then control:Enable() else control:Disable() end
end

-- enable / disable a checkbox together with its label colour
local function SetCheckEnabled( check, enabled, color )
	if enabled then
		check:Enable()
		color = color or NORMAL_FONT_COLOR
	else
		check:Disable()
		color = GRAY_FONT_COLOR
	end
	check.Label:SetTextColor( color.r, color.g, color.b )
end

-- The dark button the ClassicAPI Options window uses on its pages.
local function CreatePanelButton( parent, name, text, minWidth )
	local button = CreateFrame( "Button", name, parent, "UIMenuButtonStretchTemplate" )
	button:SetHeight( 22 )
	button:SetText( text )
	button:SetWidth( max( minWidth, button:GetTextWidth() + 24 ) )
	return button
end

-- A push button. The button grows if its text needs more room.
local function NewButton( parent, name, px, py, width, onClick )
	local button = CreatePanelButton( parent, name, MI2_OPTIONS[name] and MI2_OPTIONS[name].text or name, width )
	button:SetPoint( "TOPLEFT", parent, "TOPLEFT", px, py )
	button:SetScript( "OnClick", onClick or function() MI2_SetOption( string.sub( name, 8 ) ) end )
	if MI2_OPTIONS[name] then
		button:SetScript( "OnEnter", function() ShowHelpTooltip( button, name ) end )
		button:SetScript( "OnLeave", HideHelpTooltip )
	end
	if name then controls[name] = button end
	return button
end

-- A slider of the Options window, with arrow buttons on both sides, its
-- title above and the current value to the right.
local function NewSlider( parent, name, px, py, width, minValue, maxValue )
	local frame = CreateFrame( "Frame", nil, parent, "MinimalSliderWithSteppersTemplate" )
	frame:SetWidth( width )
	frame:SetHeight( 19 )
	frame:SetPoint( "TOPLEFT", parent, "TOPLEFT", px, py )
	local value = MobInfoConfig[string.sub( name, 8 )] or minValue
	frame:Init( value, minValue, maxValue, maxValue - minValue,
		{ [MinimalSliderWithSteppersMixin.Label.Right] = function( v ) return floor( v + 0.5 ) end } )

	local slider = frame.Slider
	slider.Steppers = frame
	slider.ValueText = frame.RightText

	local title = frame:CreateFontString( nil, "ARTWORK", "GameFontNormal" )
	title:SetPoint( "BOTTOM", frame, "TOP", 0, 1 )
	title:SetText( MI2_OPTIONS[name].text )
	FitLabel( title, width )
	slider.Title = title

	local optionName = string.sub( name, 8 )
	frame:RegisterCallback( MinimalSliderWithSteppersMixin.Event.OnValueChanged, function( _, newValue )
		newValue = floor( newValue + 0.5 )
		if not refreshing and MobInfoConfig[optionName] ~= newValue then
			MI2_SetOption( optionName, newValue )
		end
	end, frame )
	slider:HookScript( "OnEnter", function() ShowHelpTooltip( slider, name ) end )
	slider:HookScript( "OnLeave", HideHelpTooltip )
	controls[name] = slider
	return slider
end

-- A dropdown whose choices are "choice1", "choice2", ... of the option:
-- the dropdown of the Options window, with its two arrow buttons.
-- getValue / setValue (optional) replace reading and changing the option.
local function NewDropdown( parent, name, px, py, width, getValue, setValue )
	local control = CreateFrame( "Frame", name, parent, "SettingsDropdownWithButtonsTemplate" )
	control:SetWidth( width )
	control:SetHeight( 25 )
	control:SetPoint( "TOPLEFT", parent, "TOPLEFT", px, py + 1 )
	local dropdown = control.Dropdown
	dropdown:SetWidth( width - 62 )      -- the rest is taken by the arrow buttons

	local optionName = string.sub( name, 8 )
	getValue = getValue or function() return MobInfoConfig[optionName] end
	setValue = setValue or function( choice ) MI2_SetOption( optionName, choice ) end
	dropdown:SetupMenu( function( _, rootDescription )
		rootDescription:SetGridMode( MenuConstants.VerticalGridDirection )
		local index = 1
		while MI2_OPTIONS[name]["choice"..index] do
			rootDescription:CreateHighlightRadio( MI2_OPTIONS[name]["choice"..index],
				function( choice ) return getValue() == choice end, setValue, index )
			index = index + 1
		end
	end )
	dropdown:SetScript( "OnEnter", function()
		ButtonStateBehaviorMixin.OnEnter( dropdown )
		ShowHelpTooltip( dropdown, name )
	end )
	dropdown:SetScript( "OnLeave", function()
		ButtonStateBehaviorMixin.OnLeave( dropdown )
		HideHelpTooltip()
	end )
	controls[name] = control
	return control
end

-- An edit box. onChanged( text ) runs when the user changes the text.
local function NewEditBox( parent, name, width, maxLetters, numeric, onChanged )
	local box = CreateFrame( "EditBox", name, parent, "InputBoxTemplate" )
	box:SetWidth( width )
	box:SetHeight( 20 )
	box:SetAutoFocus( false )
	box:SetFontObject( GameFontHighlightSmall )
	box:SetMaxLetters( maxLetters )
	if numeric and box.SetNumeric then box:SetNumeric( true ) end
	box:SetScript( "OnEnterPressed", function() box:ClearFocus() end )
	box:SetScript( "OnEscapePressed", function() box:ClearFocus() end )
	box:SetScript( "OnTextChanged", function()
		if not refreshing then onChanged( box:GetText() ) end
	end )
	box:SetScript( "OnEnter", function() ShowHelpTooltip( box, name ) end )
	box:SetScript( "OnLeave", HideHelpTooltip )
	controls[name] = box
	return box
end

-- a small gold label
local function NewLabel( parent, text, font )
	local label = parent:CreateFontString( nil, "ARTWORK", font or "GameFontNormal" )
	label:SetJustifyH( "LEFT" )
	label:SetText( text )
	return label
end

-----------------------------------------------------------------------------
-- Page frame: title and divider like the pages of the Options window and
-- a content area for the options.
-----------------------------------------------------------------------------
local OnPageShow      -- defined further down

local function NewPage( key, title )
	local page = CreateFrame( "Frame" )
	page:Hide()
	page.key = key
	page.title = title
	page:SetScript( "OnShow", function() OnPageShow( page ) end )
	pages[key] = page
	return page
end

local function BuildPageFrame( page )
	local title = page:CreateFontString( nil, "ARTWORK", "GameFontHighlightHuge" )
	title:SetPoint( "TOPLEFT", page, "TOPLEFT", 7, -22 )
	title:SetText( page.title )
	page.Title = title

	local divider = page:CreateTexture( nil, "ARTWORK" )
	divider:SetTexture( 1, 1, 1, 0.2 )
	divider:SetHeight( 1 )
	divider:SetPoint( "TOPLEFT", page, "TOPLEFT", 7, -50 )
	divider:SetPoint( "TOPRIGHT", page, "TOPRIGHT", -20, -50 )

	local content = CreateFrame( "Frame", nil, page )
	content:SetPoint( "TOPLEFT", page, "TOPLEFT", ORIGIN_X, ORIGIN_Y )
	content:SetPoint( "BOTTOMRIGHT", page, "BOTTOMRIGHT", -10, 34 )
	page.Content = content
end

-----------------------------------------------------------------------------
-- MI2_AddOptionsButton()
--
-- Lets another addon put a button at the bottom of the Tooltip
-- page (MobInfo2_Browser adds "MI2 Browser"). Call it before the options
-- are opened for the first time.
-----------------------------------------------------------------------------
function MI2_AddOptionsButton( text, onClick )
	table.insert( footerButtons, { text = text, onClick = onClick } )
end

-----------------------------------------------------------------------------
-- Tooltip page
-----------------------------------------------------------------------------
local function BuildTooltipPage( page )
	local c = page.Content
	local function check( name, x, y, width )
		local control = NewCheck( c, name, X(x), Y(y), width )
		if name ~= "MI2_OptDisableMobInfo" then table.insert( tooltipPageControls, control ) end
		return control
	end

	-- left: what the mob tooltip shows
	NewBox( c, 10, -30, 220, 380, MI2_FRAME_TEXTS["MI2_FrmTooltipOptions"] )
	local half = X(101) - X(10)          -- width of an entry in the two column rows
	local full = X(220) - X(10) - 4      -- width of an entry that has the row to itself
	local right = full - half
	check( "MI2_OptShowClass", 20, -40, full )
	check( "MI2_OptShowHealth", 20, -76, half )
	check( "MI2_OptShowMana", 111, -76, right )
	check( "MI2_OptShowXp", 20, -96, half )
	check( "MI2_OptShowNo2lev", 111, -96, right )
	check( "MI2_OptShowDamage", 20, -132, full )
	check( "MI2_OptShowKills", 20, -152, half )
	check( "MI2_OptShowLoots", 111, -152, right )
	check( "MI2_OptShowCloth", 20, -172, half )
	check( "MI2_OptShowEmpty", 111, -172, right )
	check( "MI2_OptShowTotal", 20, -192, half )
	check( "MI2_OptShowCoin", 111, -192, right )
	local y = -228
	for _, name in ipairs({ "MI2_OptShowIV", "MI2_OptShowQuality", "MI2_OptShowLocation", "MI2_OptShowItems",
			"MI2_OptShowClothSkin", "MI2_OptShowQuestLoot", "MI2_OptShowResists", "MI2_OptShowLowHpAction" }) do
		check( name, 20, y, full )
		y = y - 20
	end

	-- right: presets and general tooltip options (column starts at 235)
	local colWidth = X(430) - X(235)
	local buttonWidth = floor( (colWidth - 6) / 2 )
	local presets = { NewButton( c, "MI2_OptMinimal", X(235), Y(-30), buttonWidth ),
		NewButton( c, "MI2_OptDefault", X(235) + buttonWidth + 6, Y(-30), buttonWidth ),
		NewButton( c, "MI2_OptAllOff", X(235), Y(-55), buttonWidth ),
		NewButton( c, "MI2_OptAllOn", X(235) + buttonWidth + 6, Y(-55), buttonWidth ) }
	for _, button in ipairs(presets) do table.insert( tooltipPageControls, button ) end

	local disable = check( "MI2_OptDisableMobInfo", 235, -79, colWidth )
	disable.Label:SetFontObject( GameFontHighlight )
	y = -99
	for _, name in ipairs({ "MI2_OptCompactMode", "MI2_OptCombinedMode", "MI2_OptKeypressMode",
			"MI2_OptShowBlankLines" }) do
		check( name, 235, y, colWidth )
		y = y - 20
	end

	local filterLabel = NewLabel( c, MI2_OPTIONS["MI2_OptItemFilter"].text, "GameFontNormalSmall" )
	filterLabel:SetPoint( "TOPLEFT", c, "TOPLEFT", X(235) + 4, Y(-183) )
	local filter = NewEditBox( c, "MI2_OptItemFilter", colWidth - 12, 28, false, function( text )
		MI2_SetOption( "ItemFilter", text )
	end )
	filter:SetPoint( "TOPLEFT", c, "TOPLEFT", X(235) + 10, Y(-196) )
	table.insert( tooltipPageControls, filter )

	-- loot item quality: three rows of two
	NewBox( c, 235, -242, 195, 68, MI2_FRAME_TEXTS["MI2_LootQualFrame"] )
	local qualWidth = floor( (colWidth - 8) / 2 )
	local qualNames = { "MI2_OptShowQualPoor", "MI2_OptShowQualCommon", "MI2_OptShowQualUncommon",
		"MI2_OptShowQualRare", "MI2_OptShowQualEpic", "MI2_OptShowQualLegendary" }
	for index, name in ipairs(qualNames) do
		local column = (index - 1) - floor( (index - 1) / 2 ) * 2
		local row = floor( (index - 1) / 2 )
		local control = NewCheck( c, name, X(235) + 4 + column * qualWidth, Y(-246) - row * ROW, qualWidth )
		table.insert( tooltipPageControls, control )
	end

	NewBox( c, 235, -332, 195, 34, MI2_FRAME_TEXTS["MI2_FrmItemTooltip"] )
	check( "MI2_OptItemTooltip", 239, -338, colWidth - 8 )

	local lines = NewSlider( c, "MI2_OptTooltipLines", X(235) + 8, Y(-392), colWidth - 40, 30, 80 )
	table.insert( tooltipPageControls, lines )

	local minimap = NewCheck( page, "MI2_OptShowMinimapButton", 0, 0, X(220) )
	minimap:ClearAllPoints()
	minimap:SetPoint( "BOTTOMLEFT", page, "BOTTOMLEFT", ORIGIN_X + X(20), 10 )

	local previous
	for _, info in ipairs(footerButtons) do
		local button = CreatePanelButton( page, nil, info.text, 130 )
		if previous then
			button:SetPoint( "RIGHT", previous, "LEFT", -10, 0 )
		else
			button:SetPoint( "BOTTOMRIGHT", page, "BOTTOMRIGHT", -20, 10 )
		end
		button:SetScript( "OnClick", info.onClick )
		previous = button
	end
end

-----------------------------------------------------------------------------
-- Health / Mana page
-----------------------------------------------------------------------------
local function BuildHealthPage( page )
	local c = page.Content
	NewBox( c, 10, -30, 420, 300, MI2_FRAME_TEXTS["MI2_FrmHealthOptions"] )

	local fontLabel = NewLabel( c, MI2_OPTIONS["MI2_OptTargetFont"].text, "GameFontNormalSmall" )
	fontLabel:SetPoint( "TOPLEFT", c, "TOPLEFT", X(30), Y(-40) )
	NewDropdown( c, "MI2_OptTargetFont", X(30), Y(-54), 230 )
	NewSlider( c, "MI2_OptTargetFontSize", X(215), Y(-56), X(140), 6, 20 )

	local sliderWidth = X(215)
	local checkWidth = X(160) - X(30) - 6
	local function valueBox( boxY, title, checkValue, checkPercent, sliderX, sliderY )
		NewBox( c, 20, boxY, 400, 80, title )
		NewCheck( c, checkValue, X(30), Y(boxY - 10), checkWidth )
		NewCheck( c, checkPercent, X(30), Y(boxY - 44), checkWidth )
		NewSlider( c, sliderX, X(165), Y(boxY - 24), sliderWidth, -50, 50 )
		NewSlider( c, sliderY, X(165), Y(boxY - 58), sliderWidth, -40, 80 )
	end
	valueBox( -112, MI2_FRAME_TEXTS["MI2_FrmHealthValueOptions"], "MI2_OptTargetHealth", "MI2_OptHealthPercent", "MI2_OptHealthPosX", "MI2_OptHealthPosY" )
	valueBox( -216, MI2_FRAME_TEXTS["MI2_FrmManaValueOptions"], "MI2_OptTargetMana", "MI2_OptManaPercent", "MI2_OptManaPosX", "MI2_OptManaPosY" )

	NewCheck( c, "MI2_OptAbbrevHP", X(30), Y(-304), X(400) - X(30) )
end

-----------------------------------------------------------------------------
-- Database page
-----------------------------------------------------------------------------
local function BuildDatabasePage( page )
	local c = page.Content
	NewBox( c, 10, -25, 420, 298, MI2_FRAME_TEXTS["MI2_FrmDatabaseOptions"] )

	-- database sizes with their delete buttons
	local rows = { { "MobDbSize", "MI2_OptClearMobDb" }, { "HealthDbSize", "MI2_OptClearHealthDb" },
		{ "PlayerDbSize", "MI2_OptClearPlayerDb" }, { "TargetIndex", "MI2_OptClearTarget" } }
	for index, row in ipairs(rows) do
		local y = Y(-35) - (index - 1) * (ROW + 3)
		local text = NewLabel( c, "", "GameFontNormal" )
		text:SetPoint( "LEFT", c, "TOPLEFT", X(20), y - 11 )
		page[row[1]] = text
		NewButton( c, row[2], X(275), y, X(135) )
		-- the text must end before its button
		text:SetWidth( X(275) - X(20) - 6 )
		text:SetHeight( 14 )
	end

	-- what gets recorded
	local y = -131
	local full = X(420) - X(20)
	NewCheck( c, "MI2_OptSaveBasicInfo", X(20), Y(y), full )
	NewCheck( c, "MI2_OptSaveCritters", X(20), Y(y - 20), full )
	NewCheck( c, "MI2_OptSaveCharData", X(20), Y(y - 40), full )
	NewCheck( c, "MI2_OptSaveLocation", X(20), Y(y - 60), full )
	NewCheck( c, "MI2_OptSaveResist", X(20), Y(y - 80), full )
	-- the quality dropdown is a little taller than a row, so the entries
	-- left of it and below it end before it starts
	NewCheck( c, "MI2_OptSaveItems", X(20), Y(y - 100), X(285) - X(20) - 6 )
	NewDropdown( c, "MI2_OptItemsQuality", X(285), Y(y - 100), X(420) - X(285) )
	NewCheck( c, "MI2_OptSaveMobHp", X(20), Y(y - 120), X(285) - X(20) - 6 )
	NewCheck( c, "MI2_OptRecordPlayerHp", X(20), Y(y - 140), full )
	NewCheck( c, "MI2_OptSavePlayerHp", X(40), Y(y - 160), full - (X(40) - X(20)) )

	NewButton( c, "MI2_OptTrimDownMobData", X(118), Y(-329), X(205) )

	NewBox( c, 10, -375, 420, 68, MI2_FRAME_TEXTS["MI2_FrmImportDatabase"] )
	local status = NewLabel( c, "", "GameFontNormalSmall" )
	status:SetPoint( "TOPLEFT", c, "TOPLEFT", X(20), Y(-383) )
	status:SetWidth( X(420) - X(20) )
	page.ImportStatus = status
	NewButton( c, "MI2_OptImportMobData", X(20), Y(-405), X(160) )
	NewCheck( c, "MI2_OptImportOnlyNew", X(200), Y(-405), X(420) - X(200) )
end

-- fill the texts of the Database page
local function RefreshDatabaseTexts( page )
	local mobDbSize, healthDbSize, playerDbSize = 0, 0, 0
	for index, mobInfo in pairs(MobInfoDB) do
		if index ~= "DatabaseVersion:0" then
			mobDbSize = mobDbSize + 1
			if type(mobInfo) == "table" and mobInfo.mh then
				healthDbSize = healthDbSize + 1
			end
		end
	end
	for _ in pairs(MobHealthPlayerDB) do playerDbSize = playerDbSize + 1 end
	page.MobDbSize:SetText( MI_TXT_MOB_DB_SIZE..mifontWhite..mobDbSize )
	page.HealthDbSize:SetText( MI_TXT_HEALTH_DB_SIZE..mifontWhite..healthDbSize )
	page.PlayerDbSize:SetText( MI_TXT_PLAYER_DB_SIZE..mifontWhite..playerDbSize )

	if MI2_Target.mobIndex and MobInfoDB[MI2_Target.mobIndex] then
		controls["MI2_OptClearTarget"]:Enable()
		page.TargetIndex:SetText( MI_TXT_CUR_TARGET..mifontWhite..MI2_Target.name..":"..MI2_Target.level )
	else
		controls["MI2_OptClearTarget"]:Disable()
		page.TargetIndex:SetText( MI_TXT_CUR_TARGET..mifontWhite.."---" )
	end

	local import = controls["MI2_OptImportMobData"]
	if MI2_Import_Status == "BADVER" then
		import:Disable()
		page.ImportStatus:SetText( MI_TXT_IMPORT_TOO_OLD )
	elseif MI2_Import_Signature and MobInfoConfig.ImportSignature == MI2_Import_Signature then
		import:Disable()
		page.ImportStatus:SetText( string.format( MI_TXT_IMPORT_ALREADY, MI2_Import_Status or "" ) )
	elseif MI2_Import_Status and MobInfoDB_Import then
		import:Enable()
		page.ImportStatus:SetText( string.format( MI_TXT_IMPORT_AVAILABLE, MI2_Import_Status ) )
	else
		import:Disable()
		page.ImportStatus:SetText( MI_TXT_IMPORT_NONE )
	end
end

-----------------------------------------------------------------------------
-- Search page
-----------------------------------------------------------------------------
local function BuildSearchPage( page )
	local c = page.Content

	-- a label followed by controls on one line; each piece is placed right
	-- of the previous one, so longer translations simply push along
	local function after( region, anchor, gap, yOffset )
		region:SetPoint( "LEFT", anchor, "RIGHT", gap, yOffset or 0 )
		return region
	end
	local function numberBox( name, optionName, width, letters )
		local label = NewLabel( c, MI2_OPTIONS[name].text, "GameFontNormalSmall" )
		local box = NewEditBox( c, name, width, letters, true, function( text )
			MI2_SetSearchOption( optionName, tonumber( text ) or 0 )
		end )
		box.Label = label
		after( box, label, 9 )
		return label, box
	end

	-- row 1: level range and minimum loots
	local levelTitle = NewLabel( c, MI_TXT_SEARCH_LEVEL )
	levelTitle:SetPoint( "LEFT", c, "TOPLEFT", X(15), Y(-24) )
	local minLabel, minBox = numberBox( "MI2_OptSearchMinLevel", "MinLevel", 30, 2 )
	after( minLabel, levelTitle, 12 )
	local maxLabel, maxBox = numberBox( "MI2_OptSearchMaxLevel", "MaxLevel", 30, 2 )
	after( maxLabel, minBox, 12 )
	local lootsTitle = NewLabel( c, MI_TXT_SEARCH_LOOTS )
	after( lootsTitle, maxBox, 30 )
	local lootsLabel = numberBox( "MI2_OptSearchMinLoots", "MinLoots", 36, 3 )
	after( lootsLabel, lootsTitle, 12 )

	-- row 2: mob types
	local typeTitle = NewLabel( c, MI_TXT_SEARCH_MOBTYPE )
	typeTitle:SetPoint( "LEFT", c, "TOPLEFT", X(15), Y(-56) )
	local previous, previousWidth = typeTitle, 0
	for _, optionName in ipairs({ "Normal", "Rare", "Elite", "Boss" }) do
		local name = "MI2_OptSearch"..optionName
		local probe = NewLabel( c, MI2_OPTIONS[name].text )
		local cellWidth = CHECK + 6 + floor( probe:GetStringWidth() + 0.5 )
		probe:Hide()
		local searchOption = optionName       -- a copy for the click handler below
		local check = NewCheck( c, name, 0, 0, cellWidth, function( checked )
			MI2_SetSearchOption( searchOption, checked )
		end )
		check:ClearAllPoints()
		-- the next box starts after the label of the previous one
		after( check, previous, previous == typeTitle and 10 or (previousWidth - CHECK + 12) )
		previous, previousWidth = check, cellWidth
	end

	-- row 3: name filter and sort order
	local nameLabel = NewLabel( c, MI2_OPTIONS["MI2_OptSearchName"].text, "GameFontNormalSmall" )
	nameLabel:SetPoint( "LEFT", c, "TOPLEFT", X(15), Y(-88) )
	local nameBox = NewEditBox( c, "MI2_OptSearchName", X(160), 28, false, function( text )
		MI2_SetSearchOption( "Name", text )
	end )
	after( nameBox, nameLabel, 9 )
	local sortModes = { "profit", "item" }
	local sort = NewDropdown( c, "MI2_OptSearchSort", 0, 0, X(170),
		function() return MI2_SearchOptions.SortMode == "item" and 2 or 1 end,
		function( choice ) MI2_SetSearchOption( "SortMode", sortModes[choice] ) end )
	sort:ClearAllPoints()
	after( sort, nameBox, 12 )

	-- result list with the list choice, the count and the delete button
	local listTop = Y(-140)
	local listModes = { "Mobs", "Items" }
	local list = NewDropdown( c, "MI2_OptSearchList", 0, 0, 170,
		function() return MI2_SearchOptions.ListMode == "Items" and 2 or 1 end,
		function( choice ) MI2_SetSearchOption( "ListMode", listModes[choice] ) end )
	list:ClearAllPoints()
	list:SetPoint( "BOTTOMLEFT", c, "TOPLEFT", X(15) - 4, listTop + 3 )

	local count = NewLabel( c, "", "GameFontHighlightSmall" )
	after( count, list, 12 )
	page.Count = count

	local delete = NewButton( c, "MI2_OptDeleteSearch", 0, 0, 80, MI2_SlashAction_DeleteSearch )
	delete:ClearAllPoints()
	delete:SetPoint( "BOTTOMRIGHT", c, "TOPLEFT", X(430), listTop + 3 )

	local listWidth = X(430) - X(15)
	local listHeight = LIST_ROWS * LIST_ROW_HEIGHT
	local frame = NewBox( c, 0, 0, 0, 0 )
	frame:ClearAllPoints()
	frame:SetPoint( "TOPLEFT", c, "TOPLEFT", X(15), listTop )
	frame:SetWidth( listWidth )
	frame:SetHeight( listHeight + 8 )

	local scrollBox = CreateFrame( "Frame", "MI2_SearchResultList", frame, "WowScrollBoxList" )
	scrollBox:SetPoint( "TOPLEFT", frame, "TOPLEFT", 4, -4 )
	scrollBox:SetWidth( listWidth - 26 )
	scrollBox:SetHeight( listHeight )
	local scrollBar = CreateFrame( "EventFrame", "MI2_SearchResultScrollBar", frame, "MinimalScrollBar" )
	scrollBar:SetPoint( "TOPLEFT", scrollBox, "TOPRIGHT", 6, 0 )
	scrollBar:SetPoint( "BOTTOMLEFT", scrollBox, "BOTTOMRIGHT", 6, 0 )

	-- one result line: number, value, name. Lines are reused while
	-- scrolling, so the line is filled again every time it is initialised.
	local rowWidth = listWidth - 26
	local view = CreateScrollBoxListLinearView()
	view:SetElementExtent( LIST_ROW_HEIGHT )
	view:SetElementInitializer( "Button", function( line, entry )
		if not line.Name then
			line:SetHeight( LIST_ROW_HEIGHT )
			AddHighlight( line, rowWidth, LIST_ROW_HEIGHT )
			line.Index = line:CreateFontString( nil, "ARTWORK", "GameFontNormalSmall" )
			line.Index:SetPoint( "LEFT", line, "LEFT", 0, 0 )
			line.Index:SetWidth( 38 )
			line.Index:SetJustifyH( "RIGHT" )
			line.Value = line:CreateFontString( nil, "ARTWORK", "GameFontNormalSmall" )
			line.Value:SetPoint( "LEFT", line, "LEFT", 42, 0 )
			line.Value:SetWidth( 96 )
			line.Value:SetJustifyH( "RIGHT" )
			line.Icon = line:CreateTexture( nil, "ARTWORK" )
			line.Icon:SetPoint( "RIGHT", line, "LEFT", 148, 0 )
			line.Icon:SetWidth( LIST_ROW_HEIGHT - 3 )
			line.Icon:SetHeight( LIST_ROW_HEIGHT - 3 )
			line.Name = line:CreateFontString( nil, "ARTWORK", "GameFontNormalSmall" )
			line.Name:SetJustifyH( "LEFT" )
			line:SetScript( "OnEnter", function()
				line.MI2Highlight:Show()
				MI2_ShowSearchResultTooltip( line.MI2Entry )
			end )
			line:SetScript( "OnLeave", function()
				line.MI2Highlight:Hide()
				GameTooltip:Hide()
			end )
		end
		line.MI2Entry = entry
		line.Index:SetText( entry.position )
		line.Value:SetText( entry.val )
		-- item names line up with mob names, the icon sits just before them
		local nameX = 150
		if entry.itemID then
			line.Icon:SetTexture( GetItemIcon( entry.itemID ) or "Interface\\Icons\\INV_Misc_QuestionMark" )
			line.Icon:Show()
		else
			line.Icon:Hide()
		end
		line.Name:SetPoint( "LEFT", line, "LEFT", nameX, 0 )
		line.Name:SetWidth( rowWidth - nameX - 4 )
		line.Name:SetText( MI2_GetSearchResultText( entry ) )
	end )
	ScrollUtil.InitScrollBoxListWithScrollBar( scrollBox, scrollBar, view )
	page.ScrollBox = scrollBox
end

-----------------------------------------------------------------------------
-- MI2_DisplaySearchResult()
--
-- Show the current search result in the list of the Search page.
-----------------------------------------------------------------------------
function MI2_DisplaySearchResult( resultType )
	local page = pages.search
	if not page or not page.built then return end
	local results = MI2_GetSearchResults()
	for position, entry in ipairs(results) do
		entry.position = position
	end
	page.ScrollBox:SetDataProvider( CreateDataProvider( results ) )
	page.Count:SetText( "("..MI2_NumMobsFound.." "..((resultType or MI2_SearchOptions.ListMode) == "Items" and MI_TXT_ITEMS or MI_TXT_MOBS)..")" )

	local mobsMode = (MI2_SearchOptions.ListMode == "Mobs")
	for _, name in ipairs({ "MI2_OptSearchList", "MI2_OptSearchSort" }) do
		local dropdown = controls[name].Dropdown
		if dropdown:GetMenuDescription() then dropdown:Update() end
	end
	SetEnabled( controls["MI2_OptSearchSort"], mobsMode )
	SetEnabled( controls["MI2_OptDeleteSearch"], mobsMode and MI2_NumMobsFound > 0 )
end

-- names in the list are filled in when creature data arrives
local namesRefreshScheduled = false
function MI2_RefreshSearchNames()
	local page = pages.search
	if namesRefreshScheduled or not page or not page.built or not page:IsVisible() then return end
	namesRefreshScheduled = true
	C_Timer.After( 0.5, function()
		namesRefreshScheduled = false
		if page:IsVisible() then MI2_DisplaySearchResult() end
	end )
end

-- run the search again if the Search page is open
function MI2_RefreshSearchPage()
	local page = pages.search
	if page and page.built and page:IsVisible() then
		MI2_UpdateSearchResultList()
	end
end

function MI2_RefreshDatabasePage()
	local page = pages.database
	if page and page.built and page:IsVisible() then
		RefreshDatabaseTexts( page )
	end
end

-----------------------------------------------------------------------------
-- Refreshing
--
-- Set every control of the pages that are built to the current option
-- values. Called whenever an option changes and when a page is shown.
-----------------------------------------------------------------------------
local function RefreshControl( name, control )
	local value = MobInfoConfig[string.sub( name, 8 )]
	local kind = control:GetObjectType()
	if kind == "CheckButton" then
		if value ~= nil then control:SetChecked( value == 1 ) end
	elseif kind == "Slider" then
		if value then
			control:SetValue( value )
		end
	elseif kind == "EditBox" then
		if value and control:GetText() ~= tostring( value ) then control:SetText( value ) end
	elseif control.Dropdown then
		if control.Dropdown:GetMenuDescription() then control.Dropdown:Update() end
	end
end

local function RefreshSearchControls()
	for _, optionName in ipairs({ "MinLevel", "MaxLevel", "MinLoots", "Name" }) do
		local box = controls["MI2_OptSearch"..optionName]
		local text = tostring( MI2_SearchOptions[optionName] )
		if box and box:GetText() ~= text then box:SetText( text ) end
	end
	for _, optionName in ipairs({ "Normal", "Rare", "Elite", "Boss" }) do
		local check = controls["MI2_OptSearch"..optionName]
		if check then check:SetChecked( MI2_SearchOptions[optionName] == 1 ) end
	end
end

function MI2_RefreshOptionPages()
	if refreshing then return end
	refreshing = true
	for name, control in pairs(controls) do
		if MI2_OPTIONS[name] and string.sub( name, 1, 13 ) ~= "MI2_OptSearch" then
			RefreshControl( name, control )
		end
	end

	-- "Disable Tooltip Info" greys out the rest of the Tooltip page
	local enabled = (MobInfoConfig.DisableMobInfo == 0)
	for _, control in ipairs(tooltipPageControls) do
		if control.Label then
			SetCheckEnabled( control, enabled )
		else
			SetEnabled( control, enabled )
		end
	end
	if controls["MI2_OptDisableMobInfo"] then
		controls["MI2_OptDisableMobInfo"].Label:SetTextColor( 1, 1, 1 )
	end
	-- "Save player health data permanently" needs "Record Player Health Data"
	if controls["MI2_OptSavePlayerHp"] then
		SetCheckEnabled( controls["MI2_OptSavePlayerHp"], MobInfoConfig.RecordPlayerHp == 1 )
	end
	if pages.search and pages.search.built then RefreshSearchControls() end
	refreshing = false
	MI2_RefreshDatabasePage()
end

-----------------------------------------------------------------------------
-- Registration and opening
-----------------------------------------------------------------------------
local builders = { tooltip = BuildTooltipPage, health = BuildHealthPage,
	database = BuildDatabasePage, search = BuildSearchPage }

-- build a page the first time it is shown, then bring it up to date
function OnPageShow( page )
	if page.key == "root" then return end
	if not page.built then
		BuildPageFrame( page )
		builders[page.key]( page )
		page.built = true
	end
	if page.key ~= "root" then lastPage = page.key end
	MI2_RefreshOptionPages()
	if page.key == "search" then MI2_UpdateSearchResultList() end
end

function MI2_RegisterOptions()
	if pages.root or not Settings or not Settings.RegisterCanvasLayoutCategory then return end

	local root = NewPage( "root", "MobInfo2" )
	local rootCategory = Settings.RegisterCanvasLayoutCategory( root, "MobInfo2" )
	root.category = rootCategory
	-- "Defaults > All Settings" in the Options window resets MobInfo2 too
	root.OnDefault = function()
		MI2_ResetOptions()
		MI2_UpdateMinimapButton()
		MI2_InitializeEventTable()
		MI2_MobHealth_SetPos()
		MI2_RefreshOptionPages()
	end

	for index, key in ipairs({ "tooltip", "health", "database", "search" }) do
		local page = NewPage( key, MI2_OPTIONS["MI2_MainOptionsFrameTab"..index].text )
		page.category = Settings.RegisterCanvasLayoutSubcategory( rootCategory, page, page.title )
	end
	local categoryList = SettingsPanel:GetCategoryList()
	categoryList.ScrollBox:RegisterCallback( ScrollBoxListMixin.Event.OnInitializedFrame, function( _, button, elementData )
		if elementData.data and elementData.data.category == rootCategory then
			button:SetScript( "OnClick", function()
				button:SetExpanded( not rootCategory:IsExpanded() )
				categoryList:CreateCategories()
			end )
		end
	end, root )
	Settings.RegisterAddOnCategory( rootCategory )
end

-- open the Options window on a MobInfo2 page (default: the last one used)
function MI2_OpenOptions( key )
	local page = pages[key or lastPage] or pages.tooltip
	if page and page.category then
		Settings.OpenToCategory( page.category:GetID() )
	else
		chattext( MI_TXT_OPTIONS_UNAVAILABLE )
	end
end

-- open the options, or close the Options window if it is open
function MI2_ToggleOptions()
	if SettingsPanel and SettingsPanel:IsShown() then
		SettingsPanel:Close( true )
	else
		MI2_OpenOptions()
	end
end
