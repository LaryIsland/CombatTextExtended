local addonName, ns = ...
local L = ns.L

-- Options > AddOns > Combat Text Extended (design document 4.2), built with Blizzard's own Settings API so it looks
-- and works like the game's own pages: everything that isn't an area's (areas are set up in Edit Mode, event types in
-- the Event Types popup), the game's own combat text switches (4.3), cooldowns and Outgoing Text. Its Profiles subpage
-- is built by Profiles.lua, with the helpers here (ns.OptionsKit).
--
-- Every control is a proxy setting reading and writing the current profile, so switching profiles only needs the
-- controls told to read again. The game's own settings are read and set as the game's (they change only when
-- clicked), and have no default, so the panel's Defaults button never changes a game setting. Nothing changes in
-- combat.
--   ns.Options.Open(subpage)   opens the page, or its Profiles subpage with "profiles"

ns.Options = {}
local Options = ns.Options

local TITLE = "Combat Text Extended"
local VARIABLE_PREFIX = "COMBATTEXTEXTENDED_"
local POPUP_PREFIX = "COMBATTEXTEXTENDED_"
local GAME_FCT = "enableFloatingCombatText"

local category, profilesCategory

-- Whether the game's options are showing one of CTX's pages.
local function OnOwnPage()
	local current = SettingsPanel and SettingsPanel.GetCurrentCategory and SettingsPanel:GetCurrentCategory()
	return current ~= nil and (current == category or current == profilesCategory)
end

local registered = {}                   -- every setting on CTX's pages, told to read again together
local shown = {}                        -- [setting] = the value its control shows

local RefuseInCombat = ns.RefuseInCombat

-- Controls read their setting again --------------------------------------------------------------------------------
-- After a profile change, a refused change or a game setting changed elsewhere. At most once a frame.

-- Only controls whose value differs from what they show are told: telling a checkbox replays its click sound.
-- Greying (modify predicates) is checked again on every visible control, as the game only does it when a control is
-- first shown or its parent changes.

local refreshQueued = false
local function RefreshNow()
	refreshQueued = false
	for _, setting in ipairs(registered) do
		local ok, value = pcall(setting.GetValue, setting)
		if ok and value ~= shown[setting] then
			shown[setting] = value
			ns.SafeCall("Options refresh", setting.NotifyUpdate, setting)
		end
	end
	-- Only CTX's own pages: the game's rows are left to the game.
	local list = SettingsPanel and SettingsPanel:IsShown() and OnOwnPage() and SettingsPanel:GetSettingsList()
	if list and list.ScrollBox then
		list.ScrollBox:ForEachFrame(function(frame)
			if frame.EvaluateState then ns.SafeCall("Options refresh", frame.EvaluateState, frame) end
		end)
	end
end

local function RefreshSoon()
	if refreshQueued or not category then return end
	refreshQueued = true
	C_Timer.After(0, RefreshNow)
end

-- Settings ------------------------------------------------------------------------------------------------------------

local function Register(where, variable, varType, name, default, get, set)
	local setting
	setting = Settings.RegisterProxySetting(where, VARIABLE_PREFIX .. variable, varType, name, default, get,
		function(value)
			shown[setting] = value -- the control now shows what was picked, whether or not it's kept
			set(value)
		end)
	registered[#registered + 1] = setting
	local ok, value = pcall(get)
	if ok then shown[setting] = value end
	return setting
end

local function Default(field)
	return ns.PROFILE_DEFAULTS[field]
end

-- A setting for one field of the profile. toControl/fromControl turn a saved value into the control's type and back
-- (the Settings API wants one type per setting, so a font of false is "" in its dropdown).
local function ProfileSetting(where, field, varType, name, toControl, fromControl)
	local default = Default(field)
	if toControl then default = toControl(default) end
	local function Get()
		local value = ns.profile and ns.profile[field]
		if toControl then return toControl(value) end
		return value
	end
	local function Set(value)
		if not ns.profile or RefuseInCombat() then
			RefreshSoon()
			return
		end
		if fromControl then value = fromControl(value) end
		ns.profile[field] = value
		ns.Changed(field)
	end
	return Register(where, field, varType, name, default, Get, Set)
end

-- What a dropdown shows instead of its selected choice. The game sets it again (nil for none) each time it draws a
-- dropdown row (SettingsDropdownControlMixin:InitDropdown, Forever 1.60.1), so a reused row never keeps another's.
local function SelectionText(initializer, func)
	initializer.getSelectionTextFunc = func
end

-- CTX's pages are laid out as Clean Tooltips' options are: dropdowns with no arrows either side, and dropdowns and
-- buttons in one column, the one the game's checkboxes and sliders use (the row's centre less 80, just past the end of
-- its labels at the centre less 85). The game centres a dropdown in a control at the row's centre less 48, with its
-- arrows either side, puts a labelled button at the centre less 40, and an unlabelled one where labels go.
local COLUMN = {
	LEFT = -80,
	DROPDOWN_Y = 3,            -- the game's dropdown control sits 3 up
	DROPDOWN_WIDTH = 200,
	BUTTON_WIDTH = 160,
	GAME_DROPDOWN_WIDTH = 220, -- as the game makes them (SettingsDropdownControlMixin, SettingsButtonControlMixin)
	GAME_BUTTON_WIDTH = 200,
}

-- Changes a row after the game draws it, and puts it back as the game made it when the list lets the frame go: row
-- frames are the game's, and are used next for other rows (the game's own pages' too).
local function OnRow(initializer, change, restore)
	local baseInit, baseReset = initializer.InitFrame, initializer.Resetter
	if type(baseInit) ~= "function" then return end
	initializer.InitFrame = function(self, frame)
		baseInit(self, frame)
		change(frame)
	end
	initializer.Resetter = function(self, frame)
		if type(baseReset) == "function" then baseReset(self, frame) end
		restore(frame)
	end
end

-- A dropdown row in the column, with no arrows (the game's own switch, read each time it draws the row). The game
-- sizes and anchors the dropdown only when it makes the frame, so both are put back when the row is let go.
local function InColumn(initializer)
	local data = rawget(initializer, "data")
	if type(data) == "table" then data.forceSteppersHidden = true end
	OnRow(initializer, function(frame)
		local dropdown = frame.Control and frame.Control.Dropdown
		if not dropdown then return end
		dropdown:SetWidth(COLUMN.DROPDOWN_WIDTH)
		dropdown:ClearAllPoints()
		dropdown:SetPoint("LEFT", frame, "CENTER", COLUMN.LEFT, COLUMN.DROPDOWN_Y)
	end, function(frame)
		local dropdown = frame.Control and frame.Control.Dropdown
		if not dropdown then return end
		dropdown:SetWidth(COLUMN.GAME_DROPDOWN_WIDTH)
		dropdown:ClearAllPoints()
		dropdown:SetPoint("CENTER", frame.Control)
	end)
	return initializer
end

local function Dropdown(where, setting, options, tooltip)
	return InColumn(Settings.CreateDropdown(where, setting, options, tooltip))
end

local function Choices(list)
	return function()
		local container = Settings.CreateControlTextContainer()
		for _, choice in ipairs(list()) do
			container:Add(choice.value, choice.text, choice.tooltip)
		end
		return container:GetData()
	end
end

local function Header(layout, name, tooltip)
	layout:AddInitializer(CreateSettingsListSectionHeaderInitializer(name, tooltip))
end

-- A header with text under it. The game has no row for that, so it's one of its headers made as tall as the text needs,
-- which leaves the gap there is between two options.
local NOTE_TOP, NOTE_WIDTH, NOTE_GAP = 39, 609, 7 -- a row is 636 wide, and its title 7 in and 16 down
local function NotedHeader(layout, name, note)
	local text = CreateFrame("Frame", nil, UIParent):CreateFontString(nil, "OVERLAY", "GameFontHighlight")
	text:Hide()
	text:SetWidth(NOTE_WIDTH)
	text:SetJustifyH("LEFT")
	text:SetText(note)
	local initializer = CreateSettingsListSectionHeaderInitializer(name)
	initializer.GetExtent = function() return NOTE_TOP + text:GetStringHeight() + NOTE_GAP end
	OnRow(initializer, function(frame)
		text:SetParent(frame)
		text:ClearAllPoints()
		text:SetPoint("TOPLEFT", 7, -NOTE_TOP)
		text:Show()
	end, function(frame)
		if text:GetParent() == frame then text:Hide() end -- the row may be on another frame already
	end)
	layout:AddInitializer(initializer)
end

-- A button row. With a name it reads like the other rows, label on the left; with "" it has no label of its own and
-- lines up with the other labels, as Blizzard's Open Edit Mode button on its Cooldown Manager options (those get no
-- tooltip, which would start with the empty name).
local function Button(layout, name, text, click, tooltip)
	local initializer = CreateSettingsButtonInitializer(name, text, click, tooltip, true)
	layout:AddInitializer(initializer)
	return initializer
end

-- A button row with its button in the column, labelled or not. The game's Init anchors the button's LEFT again, which
-- replaces this, so only its width is put back.
local function ColumnButton(layout, name, text, click, tooltip)
	local initializer = Button(layout, name, text, click, tooltip)
	OnRow(initializer, function(frame)
		if not frame.Button then return end
		frame.Button:SetWidth(COLUMN.BUTTON_WIDTH)
		frame.Button:ClearAllPoints()
		frame.Button:SetPoint("LEFT", frame, "CENTER", COLUMN.LEFT, 0)
	end, function(frame)
		if frame.Button then frame.Button:SetWidth(COLUMN.GAME_BUTTON_WIDTH) end
	end)
	return initializer
end

-- Opening other windows from the page closes it first, as Blizzard's own Open Edit Mode button does
-- (AdvancedOptions.lua), so nothing opens behind it.
local function CloseSettingsPanel()
	if SettingsPanel and SettingsPanel:IsShown() then
		SettingsPanel:Close(true)
	end
end

-- What Profiles.lua (loaded after this file) builds its page with: the same settings, rows and refresh as this page's.
ns.OptionsKit = {
	POPUP_PREFIX = POPUP_PREFIX,
	Register = Register,
	SelectionText = SelectionText,
	Dropdown = Dropdown,
	Choices = Choices,
	Header = Header,
	ColumnButton = ColumnButton,
	RefreshSoon = RefreshSoon,
}

-- The root page -------------------------------------------------------------------------------------------------------

local function OpenEditMode()
	-- Only close the page when Edit Mode will open; otherwise Open says why it can't.
	if not ns.InCombat() and EditModeManagerFrame and EditModeManagerFrame:CanEnterEditMode() then
		CloseSettingsPanel()
	end
	ns.EditMode.Open()
end

local function FontChoices()
	local list = {}
	for _, font in ipairs(ns.Media.Fonts()) do
		list[#list + 1] = { value = font.value or "", text = font.text }
	end
	return list
end

-- Each number format with what 12345 looks like in it.
local SAMPLE_NUMBER = 12345
local function NumberChoices()
	local grouped = BreakUpLargeNumbers and BreakUpLargeNumbers(SAMPLE_NUMBER) or "12,345"
	local short = AbbreviateNumbers and AbbreviateNumbers(SAMPLE_NUMBER) or "12K"
	return {
		{ value = "full", text = L.OPT_NUMBERS_FULL:format(SAMPLE_NUMBER) },
		{ value = "grouped", text = L.OPT_NUMBERS_GROUPED:format(grouped) },
		{ value = "short", text = L.OPT_NUMBERS_SHORT:format(short) },
	}
end

local function OutlineChoices()
	return {
		{ value = "", text = L.OPT_OUTLINE_NONE },
		{ value = "OUTLINE", text = L.OPT_OUTLINE_THIN },
		{ value = "THICKOUTLINE", text = L.OPT_OUTLINE_THICK },
	}
end

-- The game's own combat text settings (design document 4.3), with Blizzard's own labels and tooltips. Text on Target
-- is drawn by the game over targets; CTX can only switch it.
--
-- The game's Text on Me switches, as its own Combat options list them (CombatOverrides.lua): label, tooltip, setting.
local TEXT_ON_ME = {
	{ "COMBAT_TEXT_SHOW_DODGE_PARRY_MISS_TEXT", "OPTION_TOOLTIP_COMBAT_TEXT_SHOW_DODGE_PARRY_MISS",
		"floatingCombatTextDodgeParryMiss_v2" },
	{ "COMBAT_TEXT_SHOW_RESISTANCES_TEXT", "OPTION_TOOLTIP_COMBAT_TEXT_SHOW_RESISTANCES",
		"floatingCombatTextDamageReduction_v2" },
	{ "COMBAT_TEXT_SHOW_REPUTATION_TEXT", "OPTION_TOOLTIP_COMBAT_TEXT_SHOW_REPUTATION", "floatingCombatTextRepChanges_v2" },
	{ "COMBAT_TEXT_SHOW_REACTIVES_TEXT", "OPTION_TOOLTIP_COMBAT_TEXT_SHOW_REACTIVES", "floatingCombatTextReactives_v2" },
	{ "COMBAT_TEXT_SHOW_FRIENDLY_NAMES_TEXT", "OPTION_TOOLTIP_COMBAT_TEXT_SHOW_FRIENDLY_NAMES",
		"floatingCombatTextFriendlyHealers_v2" },
	{ "COMBAT_TEXT_SHOW_COMBAT_STATE_TEXT", "OPTION_TOOLTIP_COMBAT_TEXT_SHOW_COMBAT_STATE",
		"floatingCombatTextCombatState_v2" },
	{ "SHOW_COMBAT_HEALING_ABSORB_SELF", "OPTION_TOOLTIP_SHOW_COMBAT_HEALING_ABSORB_SELF",
		"floatingCombatTextCombatHealingAbsorbSelf_v2" },
	{ "COMBAT_TEXT_SHOW_COMBO_POINTS_TEXT", "OPTION_TOOLTIP_COMBAT_TEXT_SHOW_COMBO_POINTS",
		"floatingCombatTextComboPoints_v2" },
	{ "COMBAT_TEXT_SHOW_LOW_HEALTH_MANA_TEXT", "OPTION_TOOLTIP_COMBAT_TEXT_SHOW_LOW_HEALTH_MANA",
		"floatingCombatTextLowManaHealth_v2" },
	{ "COMBAT_TEXT_SHOW_ENERGIZE_TEXT", "OPTION_TOOLTIP_COMBAT_TEXT_SHOW_ENERGIZE", "floatingCombatTextEnergyGains_v2" },
	{ "COMBAT_TEXT_SHOW_PERIODIC_ENERGIZE_TEXT", "OPTION_TOOLTIP_COMBAT_TEXT_SHOW_PERIODIC_ENERGIZE",
		"floatingCombatTextPeriodicEnergyGains_v2" },
	{ "COMBAT_TEXT_SHOW_HONOR_GAINED_TEXT", "OPTION_TOOLTIP_COMBAT_TEXT_SHOW_HONOR_GAINED",
		"floatingCombatTextHonorGains_v2" },
	{ "COMBAT_TEXT_SHOW_AURAS_TEXT", "OPTION_TOOLTIP_COMBAT_TEXT_SHOW_AURAS", "floatingCombatTextAuras_v2" },
}

local function GlobalText(name, fallback)
	local text = name and _G[name]
	return type(text) == "string" and text or fallback
end

local function GameSettingTooltip(blizzardTip, extra)
	return function()
		local lines = {}
		local tip = GlobalText(blizzardTip)
		if tip then lines[#lines + 1] = tip end
		if extra then lines[#lines + 1] = extra end
		lines[#lines + 1] = L.OPT_GAME_SETTING_TIP
		return table.concat(lines, "\n\n")
	end
end

-- Sets one of the game's settings, which may be protected (beta check 18). If the game didn't take it, says where the
-- player can change it, and the checkbox goes back to what the game has.
local function SetGameSetting(cvar, label, on)
	if RefuseInCombat() then
		RefreshSoon()
		return
	end
	pcall(ns.SetGameSetting, cvar, on)
	if C_CVar.GetCVarBool(cvar) ~= on then
		ns.Print(L.OPT_GAME_SETTING_FAILED:format(label))
	end
	RefreshSoon()
end
ns.OptionsKit.SetGameSetting = SetGameSetting

local function GameCheckbox(cvar, label, tooltip)
	local setting = Register(category, "GAME_" .. cvar, Settings.VarType.Boolean, label, Settings.CannotDefault,
		function() return C_CVar.GetCVarBool(cvar) == true end,
		function(value) SetGameSetting(cvar, label, value) end)
	return Settings.CreateCheckbox(category, setting, tooltip)
end

-- Text on Me: one dropdown of checkboxes, its value a mask of the switches (as the game's).
local function TextOnMe(parent, modifiable)
	local function Get()
		local mask = 0
		for index, entry in ipairs(TEXT_ON_ME) do
			if C_CVar.GetCVarBool(entry[3]) then mask = bit.bor(mask, bit.lshift(1, index - 1)) end
		end
		return mask
	end
	local function Set(mask)
		for index, entry in ipairs(TEXT_ON_ME) do
			local on = bit.band(mask, bit.lshift(1, index - 1)) ~= 0
			if C_CVar.GetCVarBool(entry[3]) ~= on then SetGameSetting(entry[3], GlobalText(entry[1], entry[3]), on) end
		end
	end
	local function MenuOptions()
		local container = Settings.CreateControlTextContainer()
		for index, entry in ipairs(TEXT_ON_ME) do
			local option = container:AddCheckbox(index, GlobalText(entry[1], entry[3]), GlobalText(entry[2]))
			option.displayCheckboxTooltip = true
		end
		return container:GetData()
	end
	local label = GlobalText("FLOATING_COMBAT_TEXT_ON_ME_DROPDOWN_LABEL", L.OPT_TEXT_ON_ME)
	local setting = Register(category, "GAME_TEXT_ON_ME", Settings.VarType.Number, "", Settings.CannotDefault, Get, Set)
	local initializer = InColumn(Settings.CreateDropdown(category, setting, MenuOptions))
	initializer:SetParentInitializer(parent, modifiable)
	SelectionText(initializer, function() return label end)
	initializer.noTooltip = true
	return initializer
end

-- Text on Target: the game's own menu, built the same way (checkboxes, and On/Off choices under a title).
local function TextOnTarget(parent, modifiable)
	local setting = Register(category, "GAME_TEXT_ON_TARGET", Settings.VarType.Number, "", Settings.CannotDefault,
		function() return 0 end, function() end)
	local initializer = InColumn(Settings.CreateDropdown(category, setting, function() return {} end))
	initializer.customMenuGenerator = function(_, root)
		local function IsRadioSelected(data) return C_CVar.GetCVarBool(data.cvar) == data.value end
		local function SetRadioSelected(data)
			SetGameSetting(data.cvar, data.label, data.value)
			return MenuResponse.Refresh
		end
		local function IsChecked(data) return C_CVar.GetCVarBool(data.cvar) == true end
		local function SetChecked(data)
			SetGameSetting(data.cvar, data.label, not C_CVar.GetCVarBool(data.cvar))
			return MenuResponse.Refresh
		end
		local function SelectorInitializer(frame) frame.leftTexture1:SetPoint("LEFT", frame, "LEFT", 4, 0) end
		local function TitleInitializer(frame) frame.fontString:SetPoint("LEFT", frame, "LEFT", 4, 0) end
		local on, off = GlobalText("TEXT_ON_TARGET_ON_LABEL", L.OPT_ON), GlobalText("TEXT_ON_TARGET_OFF_LABEL", L.OPT_OFF)
		local function Box(labelName, cvar)
			local label = GlobalText(labelName, cvar)
			root:CreateCheckbox(label, IsChecked, SetChecked, { cvar = cvar, label = label })
				:AddInitializer(SelectorInitializer)
		end
		local function OnOff(titleName, cvar)
			local title = GlobalText(titleName, cvar)
			root:CreateDivider()
			root:CreateTitle(title):AddInitializer(TitleInitializer)
			root:CreateRadio(on, IsRadioSelected, SetRadioSelected, { cvar = cvar, value = true, label = title })
				:AddInitializer(SelectorInitializer)
			root:CreateRadio(off, IsRadioSelected, SetRadioSelected, { cvar = cvar, value = false, label = title })
				:AddInitializer(SelectorInitializer)
		end
		Box("SHOW_DAMAGE_TEXT", "floatingCombatTextCombatDamage_v2")
		OnOff("LOG_PERIODIC_EFFECTS", "floatingCombatTextCombatLogPeriodicSpells_v2")
		root:CreateSpacer(17)
		Box("SHOW_COMBAT_HEALING", "floatingCombatTextCombatHealing_v2")
		OnOff("SHOW_COMBAT_HEALING_ABSORB_TARGET", "floatingCombatTextCombatHealingAbsorbTarget_v2")
		root:CreateSpacer(17)
		Box("SHOW_TARGET_EFFECTS", "floatingCombatTextSpellMechanics_v2")
		OnOff("SHOW_OTHER_TARGET_EFFECTS", "floatingCombatTextSpellMechanicsOther_v2")
	end
	local label = GlobalText("FLOATING_COMBAT_TEXT_ON_TARGET_DROPDOWN_LABEL", L.OPT_TEXT_ON_TARGET)
	initializer:SetParentInitializer(parent, modifiable)
	SelectionText(initializer, function() return label end)
	initializer.noTooltip = true
	return initializer
end

local function CooldownSetting(field, varType, name)
	local defaults = Default("cooldowns")
	local function Get()
		local cooldowns = ns.profile and ns.profile.cooldowns
		return cooldowns and cooldowns[field]
	end
	local function Set(value)
		if not (ns.profile and ns.profile.cooldowns) or RefuseInCombat() then
			RefreshSoon()
			return
		end
		ns.profile.cooldowns[field] = value
		ns.Changed("cooldowns")
	end
	return Register(category, "COOLDOWNS_" .. field, varType, name, defaults and defaults[field], Get, Set)
end

-- "Only the Cooldown Manager's" needs the game's Cooldown Manager on; without it every spell is followed.
local function CooldownManagerOn()
	return C_CVar.GetCVarBool("cooldownViewerEnabled") == true
end

-- Ignored spells (design document 4.4): a window of its own, as a list doesn't fit a settings row. Spells are typed as
-- a name or ID, as a trigger's spell is, and kept as IDs; Cooldowns.lua leaves out every spell of the same name.
local IGNORE_WINDOW = "CombatTextExtendedIgnoredSpells"
local IGNORE_ROW_HEIGHT = 26
local ignoreWindow

local function IgnoreList()
	local cooldowns = ns.profile and ns.profile.cooldowns
	if not cooldowns then return nil end
	if type(cooldowns.ignore) ~= "table" then cooldowns.ignore = {} end
	return cooldowns.ignore
end

local function SpellNameOf(id)
	local name = ns.Readable(C_Spell.GetSpellName(id))
	return type(name) == "string" and name ~= "" and name or nil
end

-- The list's rows: the ignored spells by name, alphabetically (one row per name: the ranks are the same spell).
local function IgnoreRows()
	local rows, seen = {}, {}
	for index, id in ipairs(IgnoreList() or {}) do
		local name = SpellNameOf(id) or tostring(id)
		if not seen[name] then
			seen[name] = true
			rows[#rows + 1] = { id = id, name = name, index = index }
		end
	end
	table.sort(rows, function(a, b) return a.name < b.name end)
	return rows
end

local function RefreshIgnoreWindow()
	if not (ignoreWindow and ignoreWindow:IsShown()) then return end
	ignoreWindow.ScrollBox:SetDataProvider(CreateDataProvider(IgnoreRows()), ScrollBoxConstants.RetainScrollPosition)
end

-- Adds what's typed in the box. Unknown spells are refused; one already on the list (any rank) isn't added again.
local function AddIgnored()
	local box = ignoreWindow.Input
	local list = IgnoreList()
	if not list or RefuseInCombat() then return end
	local id = ns.ResolveSpell(box:GetText())
	if not id then
		ns.Refuse(L.POPUP_SPELL_UNKNOWN)
		return
	end
	local name = SpellNameOf(id)
	for _, existing in ipairs(list) do
		if existing == id or name and SpellNameOf(existing) == name then
			box:SetText("")
			return
		end
	end
	list[#list + 1] = id
	box:SetText("")
	ns.Changed("cooldowns")
	RefreshIgnoreWindow()
end

-- Removes a row's spell, and any other rank of it on the list.
local function RemoveIgnored(data)
	local list = IgnoreList()
	if not list or RefuseInCombat() then return end
	for index = #list, 1, -1 do
		local id = list[index]
		if id == data.id or (SpellNameOf(id) or tostring(id)) == data.name then table.remove(list, index) end
	end
	ns.Changed("cooldowns")
	RefreshIgnoreWindow()
end

local function InitIgnoreRow(row, data)
	if not row.ctxBuilt then
		row.ctxBuilt = true
		row:SetHeight(IGNORE_ROW_HEIGHT)
		row.Icon = row:CreateTexture(nil, "ARTWORK")
		row.Icon:SetSize(20, 20)
		row.Icon:SetPoint("LEFT", 6, 0)
		row.Name = row:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
		row.Name:SetPoint("LEFT", row.Icon, "RIGHT", 8, 0)
		row.Name:SetPoint("RIGHT", -32, 0)
		row.Name:SetJustifyH("LEFT")
		row.Name:SetWordWrap(false)
		row.Remove = CreateFrame("Button", nil, row, "UIPanelCloseButtonNoScripts")
		row.Remove:SetSize(24, 24)
		row.Remove:SetPoint("RIGHT", -2, 0)
		row.Remove:SetScript("OnClick", function(self) RemoveIgnored(self:GetParent().data) end)
		row.Remove:SetScript("OnEnter", function(self)
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
			GameTooltip_SetTitle(GameTooltip, REMOVE)
			GameTooltip:Show()
		end)
		row.Remove:SetScript("OnLeave", GameTooltip_Hide)
		row:SetHighlightAtlas("common-button-list-large-hover")
		-- The spell's own tooltip, to tell which spell a name is.
		row:SetScript("OnEnter", function(self)
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
			GameTooltip:SetSpellByID(self.data.id)
			GameTooltip:Show()
		end)
		row:SetScript("OnLeave", GameTooltip_Hide)
	end
	row.data = data
	row.Icon:SetTexture(ns.Readable(C_Spell.GetSpellTexture(data.id)) or ns.QUESTION_MARK_ICON)
	row.Name:SetText(data.name)
end

local function IgnoreWindow()
	if ignoreWindow then return ignoreWindow end
	local frame = CreateFrame("Frame", IGNORE_WINDOW, UIParent)
	frame:SetSize(360, 400)
	frame:SetPoint("CENTER")
	frame:SetFrameStrata("DIALOG")
	frame:EnableMouse(true)
	frame:SetMovable(true)
	frame:SetClampedToScreen(true)
	frame:RegisterForDrag("LeftButton")
	frame:SetScript("OnDragStart", frame.StartMoving)
	frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
	frame:Hide() -- before the edit box is made, so it doesn't take the keyboard
	table.insert(UISpecialFrames, IGNORE_WINDOW)

	frame.Border = CreateFrame("Frame", nil, frame, "DialogBorderTranslucentTemplate")
	ns.TuckBackground(frame.Border)
	frame.CloseButton = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
	frame.CloseButton:SetPoint("TOPRIGHT")

	frame.Title = frame:CreateFontString(nil, "ARTWORK", "GameFontHighlightLarge")
	frame.Title:SetPoint("TOP", 0, -15)
	frame.Title:SetText(L.OPT_IGNORE_TITLE)
	frame.Text = frame:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
	frame.Text:SetPoint("TOPLEFT", 24, -42)
	frame.Text:SetPoint("TOPRIGHT", -24, -42)
	frame.Text:SetJustifyH("LEFT")
	frame.Text:SetText(L.OPT_IGNORE_TEXT)

	frame.Add = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
	frame.Add:SetSize(80, 22)
	frame.Add:SetPoint("TOPRIGHT", frame.Text, "BOTTOMRIGHT", 0, -10)
	frame.Add:SetText(ADD)
	frame.Add:SetScript("OnClick", AddIgnored)
	frame.Add:Disable()
	local input = CreateFrame("EditBox", nil, frame, "InputBoxInstructionsTemplate")
	input:SetAutoFocus(false)
	input:SetHeight(20)
	-- The input box's art reaches a few pixels left of the box itself.
	input:SetPoint("TOPLEFT", frame.Text, "BOTTOMLEFT", 6, -11)
	input:SetPoint("RIGHT", frame.Add, "LEFT", -8, 0)
	input:SetMaxLetters(120)
	input.Instructions:SetText(L.POPUP_SPELL_INPUT)
	input:SetScript("OnEnterPressed", function() if frame.Add:IsEnabled() then AddIgnored() end end)
	input:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
	input:HookScript("OnTextChanged", function(self)
		frame.Add:SetEnabled((self:GetText() or ""):find("%S") ~= nil)
	end)
	frame.Input = input

	local inset = CreateFrame("Frame", nil, frame, "InsetFrameTemplate")
	inset:SetPoint("TOPLEFT", frame.Text, "BOTTOMLEFT", -4, -42)
	inset:SetPoint("BOTTOMRIGHT", -20, 20)
	frame.ScrollBox = CreateFrame("Frame", nil, inset, "WowScrollBoxList")
	frame.ScrollBox:SetPoint("TOPLEFT", 4, -4)
	frame.ScrollBox:SetPoint("BOTTOMRIGHT", -22, 4)
	frame.ScrollBar = CreateFrame("EventFrame", nil, inset, "MinimalScrollBar")
	frame.ScrollBar:SetPoint("TOPLEFT", frame.ScrollBox, "TOPRIGHT", 6, 0)
	frame.ScrollBar:SetPoint("BOTTOMLEFT", frame.ScrollBox, "BOTTOMRIGHT", 6, 0)
	local view = CreateScrollBoxListLinearView()
	view:SetElementExtent(IGNORE_ROW_HEIGHT)
	view:SetElementInitializer("Button", InitIgnoreRow)
	ScrollUtil.InitScrollBoxListWithScrollBar(frame.ScrollBox, frame.ScrollBar, view)
	ScrollUtil.AddManagedScrollBarVisibilityBehavior(frame.ScrollBox, frame.ScrollBar)

	frame:SetScript("OnShow", RefreshIgnoreWindow)
	frame:SetScript("OnHide", function() input:SetText("") input:ClearFocus() end)
	ignoreWindow = frame
	return frame
end

local function OpenIgnoreWindow()
	if RefuseInCombat() or not ns.profile then return end
	IgnoreWindow():Show()
end

-- Icon zoom: the slider's value is shown with an example icon, one of the player's tracked spells (else Auto Attack),
-- cropped as lines crop it, drawn into the value's text so it needs no frame of its own.
local EXAMPLE_SPELL = 6603
local EXAMPLE_SIZE = 64
local EXAMPLE_X = 44 -- from the value's left edge, past its widest ("50%"), so the icon never moves
local exampleIcon -- on the Zoom row while it's shown

local function ExampleTexture()
	local _, texture = ns.Cooldowns.SampleSpell(true)
	if not texture then texture = ns.Readable(C_Spell.GetSpellTexture(EXAMPLE_SPELL)) end
	return texture or ns.QUESTION_MARK_ICON
end

-- value: the slider's while it's moved; nil for the profile's.
local function UpdateExample(value)
	if not exampleIcon then return end
	local crop = ns.Areas.IconCrop(value)
	exampleIcon:SetTexture(ExampleTexture())
	exampleIcon:SetTexCoord(crop, 1 - crop, crop, 1 - crop)
end

local function ZoomLabel(value)
	UpdateExample(value)
	return L.OPT_ICON_ZOOM_VALUE:format(value)
end

-- The example icon: a texture on the Zoom row, after the value at a fixed place. The row's frame is the game's and is
-- used for other sliders too, so the icon is hidden when the row is released.
local function AddExample(initializer)
	local baseInit = initializer.InitFrame
	if type(baseInit) ~= "function" then return end
	initializer.InitFrame = function(self, frame)
		baseInit(self, frame)
		local slider = frame.SliderWithSteppers
		local text = slider and slider.RightText
		if not text then return end
		local icon = frame.ctxExample
		if not icon then
			icon = frame:CreateTexture(nil, "OVERLAY")
			icon:SetSize(EXAMPLE_SIZE, EXAMPLE_SIZE)
			frame.ctxExample = icon
			if frame.Release then
				hooksecurefunc(frame, "Release", function()
					icon:Hide()
					if exampleIcon == icon then exampleIcon = nil end
				end)
			end
		end
		icon:ClearAllPoints()
		icon:SetPoint("LEFT", text, "LEFT", EXAMPLE_X, 0)
		icon:Show()
		exampleIcon = icon
		UpdateExample()
	end
end

-- Outgoing Text (design document 4.3): account-wide, as the game's combat log filters are.
local OUTGOING_POPUP = POPUP_PREFIX .. "OUTGOING_RELOAD"
StaticPopupDialogs[OUTGOING_POPUP] = {
	text = L.OPT_OUTGOING_RELOAD,
	button1 = RELOADUI,
	button2 = L.PROMPT_NOT_NOW,
	OnAccept = function() ReloadUI() end,
	timeout = 0,
	whileDead = true,
	hideOnEscape = true,
}

local function OutgoingCheckbox()
	local function Set(on)
		if RefuseInCombat() then
			RefreshSoon()
			return
		end
		ns.Outgoing.SetOn(on)
		if on and not ns.Outgoing.Ready() then StaticPopup_Show(OUTGOING_POPUP) end
	end
	local function Tooltip()
		local tip = ns.Digits.FITS and L.OPT_OUTGOING_TIP or L.OPT_OUTGOING_TIP_MATCHED
		if not ns.OutgoingOn() or ns.Outgoing.Ready() then return tip end
		return tip .. "\n\n" .. (ns.Outgoing.Paused() and L.OPT_OUTGOING_PAUSED or L.OPT_OUTGOING_WAITING)
	end
	local setting = Register(category, "OUTGOING_TEXT", Settings.VarType.Boolean, L.OPT_OUTGOING, false,
		ns.OutgoingOn, Set)
	return Settings.CreateCheckbox(category, setting, Tooltip)
end

local function BuildRoot()
	local layout
	category, layout = Settings.RegisterVerticalLayoutCategory(TITLE)

	-- At the top: on or off, and where everything else is set up (areas, and from their dialogs the event types and
	-- triggers), as Blizzard's own Cooldown Manager page opens Edit Mode.
	local enabled = Settings.CreateCheckbox(category,
		ProfileSetting(category, "enabled", Settings.VarType.Boolean, L.OPT_ENABLED))
	Button(layout, "", L.OPT_OPEN_EDIT_MODE, OpenEditMode, L.OPT_OPEN_EDIT_MODE_TIP)

	-- Style (design document 4.2): how the text looks everywhere.
	Header(layout, L.OPT_HEADER_STYLE)
	local function FontToControl(value) return type(value) == "string" and value or "" end
	local function FontFromControl(value) return value ~= "" and value or false end
	Dropdown(category,
		ProfileSetting(category, "font", Settings.VarType.String, L.OPT_FONT, FontToControl, FontFromControl),
		Choices(FontChoices), L.OPT_FONT_TIP)
	Dropdown(category, ProfileSetting(category, "outline", Settings.VarType.String, L.OPT_OUTLINE),
		Choices(OutlineChoices), L.OPT_OUTLINE_TIP)
	Settings.CreateCheckbox(category, ProfileSetting(category, "shadow", Settings.VarType.Boolean, L.OPT_SHADOW),
		L.OPT_SHADOW_TIP)
	Dropdown(category, ProfileSetting(category, "numbers", Settings.VarType.String, L.OPT_NUMBERS),
		Choices(NumberChoices), L.OPT_NUMBERS_TIP)
	Settings.CreateCheckbox(category,
		ProfileSetting(category, "noBrackets", Settings.VarType.Boolean, L.OPT_NO_BRACKETS), L.OPT_NO_BRACKETS_TIP)
	Settings.CreateCheckbox(category,
		ProfileSetting(category, "alignIcons", Settings.VarType.Boolean, L.OPT_ALIGN_ICONS), L.OPT_ALIGN_ICONS_TIP)
	local zoomOptions = Settings.CreateSliderOptions(0, 50, 1)
	zoomOptions:SetLabelFormatter(MinimalSliderWithSteppersMixin.Label.Right, ZoomLabel)
	local zoom = Settings.CreateSlider(category,
		ProfileSetting(category, "iconZoom", Settings.VarType.Number, L.OPT_ICON_ZOOM), zoomOptions)
	AddExample(zoom)
	Settings.CreateCheckbox(category, ProfileSetting(category, "sounds", Settings.VarType.Boolean, L.OPT_SOUNDS),
		L.OPT_SOUNDS_TIP)

	-- Blizzard Settings: the game's own rows, as its Combat options build them (CombatOverrides.lua
	-- CreateFloatingCombatTextSetting), read and set as the game's (4.3): Scrolling Combat Text for Self, then its
	-- Text on Me and Text on Target dropdowns under it. Its float mode isn't here: CTX's areas set where text goes.
	Header(layout, L.OPT_HEADER_BLIZZARD)
	local fctLabel = GlobalText("SHOW_COMBAT_TEXT_TEXT", L.OPT_GAME_FCT)
	local fct = GameCheckbox(GAME_FCT, fctLabel,
		GameSettingTooltip("OPTION_TOOLTIP_SHOW_COMBAT_TEXT"))
	local function GameTextOn() return C_CVar.GetCVarBool(GAME_FCT) == true end
	TextOnMe(fct, GameTextOn)
	TextOnTarget(fct, GameTextOn)

	-- Cooldowns (design document 4.4).
	Header(layout, L.OPT_HEADER_COOLDOWNS)
	local sliderOptions = Settings.CreateSliderOptions(0, 60, 1)
	sliderOptions:SetLabelFormatter(MinimalSliderWithSteppersMixin.Label.Right, function(value)
		return L.OPT_SECONDS:format(value)
	end)
	Settings.CreateSlider(category,
		CooldownSetting("minLength", Settings.VarType.Number, L.OPT_COOLDOWN_MIN), sliderOptions, L.OPT_COOLDOWN_MIN_TIP)
	local cdmOnly = Settings.CreateCheckbox(category,
		CooldownSetting("cdmOnly", Settings.VarType.Boolean, L.OPT_COOLDOWN_CDM_ONLY), L.OPT_COOLDOWN_CDM_ONLY_TIP)
	cdmOnly:AddModifyPredicate(CooldownManagerOn)
	cdmOnly:AddEvaluateStateCVar("cooldownViewerEnabled")
	ColumnButton(layout, L.OPT_COOLDOWN_IGNORE, L.OPT_COOLDOWN_IGNORE_BUTTON, OpenIgnoreWindow, L.OPT_COOLDOWN_IGNORE_TIP)

	NotedHeader(layout, L.OPT_HEADER_OUTGOING, L.OPT_OUTGOING_NOTE)
	local outgoing = OutgoingCheckbox()
	local function Usable() return ns.OutgoingOn() and ns.Digits.FITS end
	Dropdown(category, ProfileSetting(category, "outgoingFont", Settings.VarType.String, L.OPT_OUTGOING_FONT),
		Choices(function() return ns.Digits.FACES end), L.OPT_OUTGOING_FONT_TIP):SetParentInitializer(outgoing, Usable)
	if not ns.Digits.ALWAYS_MORE then
		Settings.CreateCheckbox(category, ProfileSetting(category, "secondAmounts", Settings.VarType.Boolean,
			L.OPT_SECOND_AMOUNTS), L.OPT_SECOND_AMOUNTS_TIP):SetParentInitializer(outgoing, Usable)
	end
end

-- Opening -------------------------------------------------------------------------------------------------------------

function Options.Open(subpage)
	if not category or RefuseInCombat() then return false end
	local target = subpage == "profiles" and profilesCategory or category
	Settings.OpenToCategory(target:GetID())
	return true
end

-- Building and keeping current -------------------------------------------------------------------------------------

-- The game's rows show their name as a tooltip even when there's nothing more to say. On CTX's pages a tooltip that's
-- only that title is hidden (one hook on the game's settings tooltip, which does nothing on its other pages).
local function HideBareTooltips()
	if not (SettingsTooltip and SettingsTooltip.NumLines) then return end
	hooksecurefunc(SettingsTooltip, "Show", function(tooltip)
		local lines = tooltip:NumLines()
		if type(lines) == "number" and lines <= 1 and OnOwnPage() then tooltip:Hide() end
	end)
end

-- No Defaults button on CTX's pages: Reset Profile, which asks first, is on Profiles. The game has no switch for it per
-- page; it only hides the button while searching, and shows it again when the search is cleared, right after displaying
-- the page again (SettingsPanelMixin:OnSearchTextChanged). So the button is hidden whenever one of CTX's pages is
-- displayed, kept hidden if the game shows it again there, and shown again on the next page only if CTX hid it.
local function HideDefaultsButton()
	local panel = SettingsPanel
	local list = panel and panel.GetSettingsList and panel:GetSettingsList()
	local button = list and list.Header and list.Header.DefaultsButton
	if not (button and button.HookScript and type(panel.DisplayCategory) == "function") then return end
	local onOwnPage, hiddenByCTX = false, false
	hooksecurefunc(panel, "DisplayCategory", function(_, shown)
		onOwnPage = shown ~= nil and (shown == category or shown == profilesCategory)
		if onOwnPage then
			if button:IsShown() then
				button:Hide()
				hiddenByCTX = true
			end
		elseif hiddenByCTX then
			hiddenByCTX = false
			-- Not while searching: the game keeps it hidden then.
			local search = panel.SearchBox
			if not (search and search.HasText and search:HasText()) then button:Show() end
		end
	end)
	button:HookScript("OnShow", function(self)
		if onOwnPage then
			self:Hide()
			hiddenByCTX = true
		end
	end)
end

ns.Listen("DB_READY", function()
	if category then return end
	BuildRoot()
	profilesCategory = ns.Profiles and ns.Profiles.Build(category)
	Settings.RegisterAddOnCategory(category)
	HideBareTooltips()
	HideDefaultsButton()
end)

-- A profile change (nil) changes everything; CTX's own changes from this page are already shown.
ns.Listen("SETTINGS_CHANGED", function(what)
	if what == nil then RefreshSoon() RefreshIgnoreWindow() end
	if what == nil or what == "iconZoom" then UpdateExample() end
end)

ns.Listen("GAME_SETTING_CHANGED", RefreshSoon)

-- Nothing of CTX's stays open in combat (design document 4.2). The game's options page itself is the game's, so it's
-- left open; its CTX controls refuse changes until combat ends.
ns.Listen("COMBAT", function(inCombat)
	if not inCombat then return end
	if ignoreWindow then ignoreWindow:Hide() end
end)
