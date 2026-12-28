local addonName, ns = ...
local L = ns.L

-- Options > AddOns > Combat Text Extended > Profiles (design document 4.2): AceDB profiles, Import/Export (the profile
-- as text, and MSBT's profiles), and the presets, each copied into a new profile. A list page of the game's Settings
-- controls, built with Options.lua's helpers (ns.OptionsKit) so it looks and refreshes as the options page does.
--   ns.Profiles.Build(parent)   registers the page under the options page's category; returns its category

ns.Profiles = {}
local Profiles = ns.Profiles

local Kit = ns.OptionsKit
local POPUP_PREFIX = Kit.POPUP_PREFIX
local Register, SelectionText, Dropdown, Choices = Kit.Register, Kit.SelectionText, Kit.Dropdown, Kit.Choices
local Header, ColumnButton, RefreshSoon, SetGameSetting = Kit.Header, Kit.ColumnButton, Kit.RefreshSoon, Kit.SetGameSetting
local RefuseInCombat = ns.RefuseInCombat
local NAME_LETTERS = ns.NAME_LETTERS
local EXPORT_PREFIX = "CTX1:" -- export format version (design document 4.2)

-- Profiles ------------------------------------------------------------------------------------------------------------
-- AceDB profiles, as Better Personal Resource Display and Cooldown Manager Centered offer them (settings.md 2).

local function Trim(text)
	return strtrim(tostring(text or ""))
end

local function ProfileNames(skipCurrent)
	local names = {}
	if not ns.db then return names end
	local current = ns.db:GetCurrentProfile()
	for _, name in ipairs((ns.db:GetProfiles({}))) do
		if not (skipCurrent and name == current) then names[#names + 1] = name end
	end
	table.sort(names)
	return names
end

local function ProfileExists(name)
	for _, existing in ipairs(ProfileNames()) do
		if existing == name then return true end
	end
	return false
end

local function ProfileChoices(skipCurrent, extra)
	return function()
		local list = {}
		local seen = {}
		for _, name in ipairs(ProfileNames(skipCurrent)) do
			list[#list + 1] = { value = name, text = name }
			seen[name] = true
		end
		if extra and not seen[extra] then
			table.insert(list, 1, { value = extra, text = extra })
		end
		return list
	end
end

local function HasOtherProfiles()
	return #ProfileNames(true) > 0
end

-- Export and import (design document 4.2): the profile as CBOR, deflated and in URL-safe base64, behind a version
-- prefix. The game's own encoding, so no extra libraries; every step can fail on bad input, so each is guarded.

-- A plain copy of the profile: AceDB's tables carry metatables for their defaults, which CBOR doesn't need.
local function PlainCopy(value)
	if type(value) ~= "table" then return value end
	local copy = {}
	for key, inner in pairs(value) do
		local keyType, innerType = type(key), type(inner)
		if (keyType == "string" or keyType == "number") and innerType ~= "function" and innerType ~= "userdata" then
			copy[key] = PlainCopy(inner)
		end
	end
	return copy
end

local function Step(fn)
	local ok, result = pcall(fn)
	if ok then return result end
	return nil
end

local function Encode(profile)
	local cbor = Step(function() return C_EncodingUtil.SerializeCBOR(PlainCopy(profile)) end)
	if type(cbor) ~= "string" then return nil end
	local packed = Step(function()
		return C_EncodingUtil.CompressString(cbor, Enum.CompressionMethod.Deflate, Enum.CompressionLevel.OptimizeForSize)
	end)
	if type(packed) ~= "string" then return nil end
	local text = Step(function() return C_EncodingUtil.EncodeBase64(packed, Enum.Base64Variant.StandardUrlSafe) end)
	if type(text) ~= "string" then return nil end
	return EXPORT_PREFIX .. text
end

-- What an import keeps: every field the profile's own settings have (Notes/Architecture.md), at every level, each of
-- the type its default has, and nothing else. A string from an older build (no migrations before 1.0) or edited by
-- hand loses what doesn't fit rather than writing settings that fail each time a line is drawn. A rule takes a value
-- and returns it cleaned, or nil to leave it out. Built from the defaults, so a new setting is kept without a change
-- here; only fields whose default is false (taking text, or a colour) or a list or map need a rule of their own.
local function Is(kind)
	return function(value) if type(value) == kind then return value end end
end
local Text, Number = Is("string"), Is("number")

local function OrFalse(rule)
	return function(value) if value == false then return false end return rule(value) end
end

local function ColorRule(value)
	if type(value) ~= "table" then return nil end
	local r, g, b, a = value.r, value.g, value.b, value.a
	if type(r) ~= "number" or type(g) ~= "number" or type(b) ~= "number" then return nil end
	return { r = r, g = g, b = b, a = type(a) == "number" and a or nil }
end

local function PointRule(value)
	if type(value) ~= "table" or type(value.point) ~= "string" then return nil end
	if type(value.x) ~= "number" or type(value.y) ~= "number" then return nil end
	return { point = value.point, x = value.x, y = value.y }
end

-- keys: only these keys (a set), else any text key.
local function MapOf(rule, keys)
	return function(value)
		if type(value) ~= "table" then return nil end
		local clean = {}
		for key, inner in pairs(value) do
			if type(key) == "string" and (not keys or keys[key] ~= nil) then clean[key] = rule(inner) end
		end
		return clean
	end
end

local function ListOf(rule)
	return function(value)
		if type(value) ~= "table" then return nil end
		local clean = {}
		for _, inner in ipairs(value) do clean[#clean + 1] = rule(inner) end
		return clean
	end
end

-- A false default is either a switch or "not set" before a name (a font, a sound, a template).
local function SwitchOrText(value)
	local kind = type(value)
	if kind == "boolean" or kind == "string" then return value end
end

-- A record shaped like `sample`; `rules` overrides or adds fields. A false default with no rule takes true, false or
-- text.
local function Record(sample, rules)
	local fields = {}
	for key, default in pairs(sample) do
		local kind = type(default)
		if default == false then
			fields[key] = SwitchOrText
		elseif kind == "table" then
			fields[key] = Record(default)
		else
			fields[key] = Is(kind)
		end
	end
	for key, rule in pairs(rules or {}) do fields[key] = rule end
	return function(value)
		if type(value) ~= "table" then return nil end
		local clean = {}
		for key, rule in pairs(fields) do
			if value[key] ~= nil then clean[key] = rule(value[key]) end
		end
		return clean
	end
end

local CleanProfile -- built on first use, once every file's defaults exist
local function ProfileRule()
	if CleanProfile then return CleanProfile end
	local defaults = ns.PROFILE_DEFAULTS
	local _, typeSample = next(defaults.types)
	local _, builtinSample = next(defaults.triggers.builtin)
	local areaDefaults = ns.DEFAULT_AREAS.main
	local cleanArea = Record(areaDefaults, { positions = MapOf(PointRule), default = PointRule })
	-- Areas have no defaults to fall back on (players add them), so what an area lacks comes from a new one's.
	local function AreaRule(value)
		local area = cleanArea(value)
		if not area then return nil end
		for key, default in pairs(areaDefaults) do
			if area[key] == nil then area[key] = ns.Copy(default) end
		end
		return area
	end
	local cleanCustom = Record(ns.Triggers.NEW_SETTINGS, {
		kind = Text, spell = Number, classes = ListOf(Text), color = ColorRule,
	})
	-- A trigger of the player's own is nothing without its kind and spell; it has no defaults either, so what else it
	-- lacks comes from a new one's.
	local function CustomRule(value)
		local trigger = cleanCustom(value)
		if not (trigger and trigger.kind and trigger.spell) then return nil end
		for key, default in pairs(ns.Triggers.NEW_SETTINGS) do
			if trigger[key] == nil then trigger[key] = ns.Copy(default) end
		end
		trigger.classes = trigger.classes or {}
		return trigger
	end
	CleanProfile = Record(defaults, {
		font = OrFalse(Text),
		cooldowns = Record(defaults.cooldowns, { ignore = ListOf(Number) }),
		types = MapOf(Record(typeSample, { color = OrFalse(ColorRule) }), defaults.types),
		areas = MapOf(AreaRule),
		lastAreaNumber = Number,
		triggers = Record({}, {
			builtin = MapOf(Record(builtinSample, { color = ColorRule }), defaults.triggers.builtin),
			custom = ListOf(CustomRule),
		}),
	})
	return CleanProfile
end

local function Validate(data)
	local clean = ProfileRule()(data)
	return clean and next(clean) ~= nil and clean or nil
end

local function Decode(text)
	text = Trim(text)
	if text:sub(1, #EXPORT_PREFIX) ~= EXPORT_PREFIX then return nil end
	local body = text:sub(#EXPORT_PREFIX + 1)
	local packed = Step(function() return C_EncodingUtil.DecodeBase64(body, Enum.Base64Variant.StandardUrlSafe) end)
	if type(packed) ~= "string" or packed == "" then return nil end
	local cbor = Step(function() return C_EncodingUtil.DecompressString(packed, Enum.CompressionMethod.Deflate) end)
	if type(cbor) ~= "string" or cbor == "" then return nil end
	return Validate(Step(function() return C_EncodingUtil.DeserializeCBOR(cbor) end))
end

-- Fills a table that may carry AceDB's defaults without replacing it, so the defaults stay in place.
local function Merge(into, from)
	for key, value in pairs(from) do
		if type(value) == "table" and type(into[key]) == "table" then
			Merge(into[key], value)
		else
			into[key] = value
		end
	end
end

-- A new profile from imported data. Areas and the player's own triggers are lists the player builds, so they're
-- taken as they are rather than merged into the new profile's preset areas.
local function CreateImported(name, data)
	ns.db:SetProfile(name)
	local profile = ns.db.profile
	local areas = data.areas
	data.areas = nil
	local custom = type(data.triggers) == "table" and data.triggers.custom or nil
	if type(data.triggers) == "table" then data.triggers.custom = nil end
	Merge(profile, data)
	if type(areas) == "table" and next(areas) ~= nil then profile.areas = areas end
	if type(profile.triggers) == "table" then profile.triggers.custom = type(custom) == "table" and custom or nil end
	ns.ProfileChanged()
end

-- Checks a name typed for a new profile. Returns it, or nil after saying why not.
local function NewName(editBox)
	local name = Trim(editBox:GetText())
	if name == "" then return nil end
	if ProfileExists(name) then
		ns.Print(L.PROFILE_EXISTS:format(name))
		return nil
	end
	return name
end

-- A profile name not taken yet: `base`, else "base 2", "base 3"...
local function FreeName(base)
	local name, number = base, 1
	while ProfileExists(name) do
		number = number + 1
		name = base .. " " .. number
	end
	return name
end

-- Importing MSBT's profiles: its saved settings file is pasted into a window of its own, as it's many lines and a
-- popup's box takes one. Then a popup lists the profiles found and asks.
local MSBT_WINDOW = "CombatTextExtendedMSBTImport"
local msbtWindow

local function MSBTNext()
	if RefuseInCombat() then return end
	local profiles = ns.MSBTImport.Parse(msbtWindow.EditBox:GetText())
	if not profiles then
		ns.Print(L.PROFILE_MSBT_BAD)
		return
	end
	msbtWindow:Hide()
	StaticPopup_Show(POPUP_PREFIX .. "PROFILE_MSBT", table.concat(ns.MSBTImport.Names(profiles), "\n"), nil, profiles)
end

local function MSBTWindow()
	if msbtWindow then return msbtWindow end
	local frame = CreateFrame("Frame", MSBT_WINDOW, UIParent)
	frame:SetSize(520, 380)
	frame:SetPoint("CENTER")
	frame:SetFrameStrata("DIALOG")
	frame:EnableMouse(true)
	frame:SetMovable(true)
	frame:SetClampedToScreen(true)
	frame:RegisterForDrag("LeftButton")
	frame:SetScript("OnDragStart", frame.StartMoving)
	frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
	frame:Hide()
	table.insert(UISpecialFrames, MSBT_WINDOW)

	frame.Border = CreateFrame("Frame", nil, frame, "DialogBorderTranslucentTemplate")
	ns.TuckBackground(frame.Border)
	frame.CloseButton = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
	frame.CloseButton:SetPoint("TOPRIGHT")

	frame.Title = frame:CreateFontString(nil, "ARTWORK", "GameFontHighlightLarge")
	frame.Title:SetPoint("TOP", 0, -15)
	frame.Title:SetText(L.PROFILE_MSBT_PASTE_TITLE)
	frame.Text = frame:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
	frame.Text:SetPoint("TOPLEFT", 24, -42)
	frame.Text:SetPoint("TOPRIGHT", -24, -42)
	frame.Text:SetJustifyH("LEFT")
	frame.Text:SetText(L.PROFILE_MSBT_PASTE_TEXT)

	local box = CreateFrame("Frame", nil, frame, "InsetFrameTemplate")
	box:SetPoint("TOPLEFT", frame.Text, "BOTTOMLEFT", -4, -10)
	box:SetPoint("BOTTOMRIGHT", -20, 50)
	local scroll = CreateFrame("ScrollFrame", nil, box, "ScrollFrameTemplate")
	scroll:SetPoint("TOPLEFT", 8, -6)
	scroll:SetPoint("BOTTOMRIGHT", -26, 6)
	local edit = CreateFrame("EditBox", nil, scroll)
	edit:SetMultiLine(true)
	edit:SetAutoFocus(false)
	edit:SetFontObject("ChatFontNormal")
	edit:SetWidth(430)
	edit:SetScript("OnEscapePressed", function() frame:Hide() end)
	edit:SetScript("OnTextChanged", function(self)
		frame.Next:SetEnabled((self:GetText() or ""):find("%S") ~= nil)
	end)
	scroll:SetScrollChild(edit)
	-- A click anywhere in the box, not just on the text so far, puts the cursor in it.
	box:SetScript("OnMouseDown", function() edit:SetFocus() end)
	frame.EditBox = edit

	frame.Next = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
	frame.Next:SetSize(120, 22)
	frame.Next:SetPoint("BOTTOMRIGHT", frame, "BOTTOM", -4, 18)
	frame.Next:SetText(NEXT)
	frame.Next:SetScript("OnClick", MSBTNext)
	frame.Cancel = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
	frame.Cancel:SetSize(120, 22)
	frame.Cancel:SetPoint("BOTTOMLEFT", frame, "BOTTOM", 4, 18)
	frame.Cancel:SetText(CANCEL)
	frame.Cancel:SetScript("OnClick", function() frame:Hide() end)

	-- The pasted file isn't kept once the window closes.
	frame:SetScript("OnHide", function() edit:SetText("") end)
	msbtWindow = frame
	return frame
end

local function ImportMSBT()
	if RefuseInCombat() or not ns.db then return end
	local frame = MSBTWindow()
	frame.EditBox:SetText("")
	frame.Next:Disable()
	frame:Show()
	frame.EditBox:SetFocus()
end

local function ExportProfile()
	if RefuseInCombat() or not ns.db then return end
	local text = Encode(ns.profile)
	if not text then
		ns.Print(L.PROFILE_EXPORT_FAILED)
		return
	end
	StaticPopup_Show(POPUP_PREFIX .. "PROFILE_EXPORT", ns.db:GetCurrentProfile(), nil, { text = text })
end

local function PresetPopup(preset)
	if RefuseInCombat() then return end
	StaticPopup_Show(POPUP_PREFIX .. "PRESET", preset.label, nil, preset.key)
end

-- A dropdown that picks a profile to act on (copy from, delete): it always reads as a prompt, and picking one asks to
-- confirm.
local function PickerDropdown(where, variable, name, tooltip, popup)
	local setting = Register(where, variable, Settings.VarType.String, name, Settings.CannotDefault,
		function() return "" end,
		function(value)
			if value == "" or RefuseInCombat() then return end
			StaticPopup_Show(popup, value, ns.db and ns.db:GetCurrentProfile() or "", value)
		end)
	local initializer = Dropdown(where, setting, Choices(ProfileChoices(true)), tooltip)
	SelectionText(initializer, function() return L.PROFILE_CHOOSE end)
	initializer:AddModifyPredicate(HasOtherProfiles)
	return initializer
end

-- The page, under CTX's options page (`parent`). Returns its category.
function Profiles.Build(parent)
	local profilesCategory, layout = Settings.RegisterVerticalLayoutSubcategory(parent, L.PROFILE_PAGE)

	local active = Register(profilesCategory, "PROFILE_ACTIVE", Settings.VarType.String, L.PROFILE_ACTIVE,
		Settings.CannotDefault,
		function() return ns.db and ns.db:GetCurrentProfile() or "" end,
		function(value)
			if not ns.db or RefuseInCombat() then
				RefreshSoon()
				return
			end
			ns.db:SetProfile(value)
		end)
	Dropdown(profilesCategory, active, Choices(ProfileChoices(false)))

	-- The default for new characters may name a profile that doesn't exist yet (AceDB makes it on first use).
	local defaultSetting = Register(profilesCategory, "PROFILE_DEFAULT", Settings.VarType.String, L.PROFILE_DEFAULT,
		Settings.CannotDefault,
		function() return ns.global and ns.global.defaultProfile or "Default" end,
		function(value)
			if not ns.global or RefuseInCombat() then
				RefreshSoon()
				return
			end
			ns.global.defaultProfile = value
		end)
	Dropdown(profilesCategory, defaultSetting, Choices(function()
		return ProfileChoices(false, ns.global and ns.global.defaultProfile or "Default")()
	end))

	ColumnButton(layout, "", L.PROFILE_NEW, function()
		if RefuseInCombat() then return end
		StaticPopup_Show(POPUP_PREFIX .. "PROFILE_NEW")
	end)
	PickerDropdown(profilesCategory, "PROFILE_COPY", L.PROFILE_COPY, nil, POPUP_PREFIX .. "PROFILE_COPY")
	PickerDropdown(profilesCategory, "PROFILE_DELETE", L.PROFILE_DELETE, nil,
		POPUP_PREFIX .. "PROFILE_DELETE")
	ColumnButton(layout, "", L.PROFILE_RESET, function()
		if RefuseInCombat() or not ns.db then return end
		StaticPopup_Show(POPUP_PREFIX .. "PROFILE_RESET", ns.db:GetCurrentProfile())
	end)

	-- Import/Export: a profile from text and back, and MSBT's profiles. Each row says what it does; the buttons are short.
	Header(layout, L.PROFILE_HEADER_IMPORT_EXPORT)
	ColumnButton(layout, L.PROFILE_IMPORT, L.PROFILE_IMPORT_BUTTON, function()
		if RefuseInCombat() then return end
		StaticPopup_Show(POPUP_PREFIX .. "PROFILE_IMPORT")
	end)
	ColumnButton(layout, L.PROFILE_EXPORT, L.PROFILE_EXPORT_BUTTON, ExportProfile)
	ColumnButton(layout, L.PROFILE_MSBT, L.PROFILE_MSBT_IMPORT, ImportMSBT, L.PROFILE_MSBT_TIP)

	-- Presets (design document 1.1, 4.1): each is copied into a new profile, named first.
	Header(layout, L.OPT_HEADER_PRESETS, L.OPT_HEADER_PRESETS_TIP)
	for _, preset in ipairs(ns.PRESETS) do
		ColumnButton(layout, preset.label, L.OPT_PRESET_COPY, function() PresetPopup(preset) end, preset.description)
	end
	return profilesCategory
end

-- Popups --------------------------------------------------------------------------------------------------------------

local popups = {} -- every popup's name, hidden when combat starts
local function Popup(key, info)
	local name = POPUP_PREFIX .. key
	info.timeout = 0
	info.whileDead = true
	info.hideOnEscape = true
	StaticPopupDialogs[name] = info
	popups[#popups + 1] = name
end

-- Enter clicks the first button, as in the game's own popups with a text box.
local function EnterClicksAccept(editBox)
	local button = editBox:GetParent():GetButton1()
	if button:IsEnabled() then button:Click() end
end

-- The first button only works once something is typed.
local function NeedsText(editBox)
	StaticPopup_StandardNonEmptyTextHandler(editBox)
end

local function DisableAccept(dialog)
	dialog:GetButton1():Disable()
end

-- The game's switches that keep a preset's text from showing: those of every type the preset sets up and leaves on,
-- where the game has all of the type's switches off.
local function SwitchesOff(preset)
	local cvars, seen = {}, {}
	for key in pairs(preset.types) do
		local def = ns.TYPE[key]
		local settings = ns.Router.TypeSettings(key)
		if def and settings and settings.enabled ~= false and not ns.GameShows(def) then
			for _, cvar in ipairs(ns.GameSettingsOf(def)) do
				if not seen[cvar] then
					seen[cvar] = true
					cvars[#cvars + 1] = cvar
				end
			end
		end
	end
	table.sort(cvars)
	return cvars
end

-- After a preset with gameSwitches is applied, asks once to turn on the game's switches its text needs. Asking keeps
-- the game's settings the player's own: nothing changes unless they click Turn On.
local function OfferSwitches(key)
	local preset = ns.PRESET[key]
	if not (preset and preset.gameSwitches) then return end
	local cvars = SwitchesOff(preset)
	if #cvars == 0 then return end
	local labels = {}
	for i, cvar in ipairs(cvars) do
		labels[i] = ns.GameSettingLabel(cvar) or cvar
	end
	StaticPopup_Show(POPUP_PREFIX .. "SWITCHES", table.concat(labels, "\n"), nil, cvars)
end

-- A preset is copied into a new profile, so the one in use is never overwritten: named first (a free name from the
-- preset's is filled in), then this character goes on to it.
Popup("PRESET", {
	text = L.OPT_PRESET_NEW_TEXT, -- %s the preset's name
	button1 = ACCEPT, button2 = CANCEL,
	hasEditBox = true, maxLetters = NAME_LETTERS,
	OnShow = function(dialog, key)
		local preset = ns.PRESET[key]
		local editBox = dialog:GetEditBox()
		editBox:SetText(FreeName(preset and preset.label or ""))
		editBox:HighlightText()
	end,
	EditBoxOnTextChanged = NeedsText,
	EditBoxOnEnterPressed = EnterClicksAccept,
	OnAccept = function(dialog, key)
		if RefuseInCombat() or not ns.db or not ns.PRESET[key] then return end
		local name = NewName(dialog:GetEditBox())
		if not name then return true end
		ns.db:SetProfile(name)
		ns.ApplyPreset(key)
		C_Timer.After(0, function() OfferSwitches(key) end)
	end,
})

Popup("SWITCHES", {
	text = L.OPT_PRESET_SWITCHES, -- %s the switches, one per line, in the game's words
	button1 = L.OPT_PRESET_SWITCHES_ON, button2 = L.OPT_PRESET_SWITCHES_NOT_NOW,
	OnAccept = function(_, cvars)
		if RefuseInCombat() then return end
		for _, cvar in ipairs(cvars or {}) do
			SetGameSetting(cvar, ns.GameSettingLabel(cvar) or cvar, true)
		end
	end,
})

Popup("PROFILE_NEW", {
	text = L.PROFILE_NEW_TEXT,
	button1 = ACCEPT, button2 = CANCEL,
	hasEditBox = true, maxLetters = NAME_LETTERS,
	OnShow = DisableAccept,
	EditBoxOnTextChanged = NeedsText,
	EditBoxOnEnterPressed = EnterClicksAccept,
	OnAccept = function(dialog)
		if RefuseInCombat() or not ns.db then return end
		local name = NewName(dialog:GetEditBox())
		if not name then return true end
		ns.db:SetProfile(name)
	end,
})

Popup("PROFILE_COPY", {
	text = L.PROFILE_COPY_CONFIRM, -- %s the profile copied from, %s the current one
	button1 = YES, button2 = NO, showAlert = true,
	OnAccept = function(_, source)
		if RefuseInCombat() or not ns.db or not ProfileExists(source) then return end
		if source == ns.db:GetCurrentProfile() then return end
		ns.db:CopyProfile(source)
	end,
})

Popup("PROFILE_DELETE", {
	text = L.PROFILE_DELETE_CONFIRM, -- %s the profile
	button1 = YES, button2 = NO, showAlert = true,
	OnAccept = function(_, name)
		if RefuseInCombat() or not ns.db or not ProfileExists(name) then return end
		if name == ns.db:GetCurrentProfile() then return end
		ns.db:DeleteProfile(name)
		-- New characters would otherwise get a fresh profile of that name back.
		if ns.global and ns.global.defaultProfile == name then
			ns.global.defaultProfile = "Default"
		end
		RefreshSoon()
	end,
})

Popup("PROFILE_RESET", {
	text = L.PROFILE_RESET_CONFIRM, -- %s the profile
	button1 = YES, button2 = NO, showAlert = true,
	OnAccept = function()
		if RefuseInCombat() or not ns.db then return end
		ns.db:ResetProfile()
	end,
})

-- The text is selected for copying, and typing can't change it.
Popup("PROFILE_EXPORT", {
	text = L.PROFILE_EXPORT_TEXT, -- %s the profile
	button1 = CLOSE,
	hasEditBox = true, editBoxWidth = 350, maxLetters = 0,
	OnShow = function(dialog, data)
		local editBox = dialog:GetEditBox()
		editBox:SetText(data.text)
		editBox:HighlightText()
		editBox:SetFocus()
	end,
	EditBoxOnTextChanged = function(editBox, data)
		-- Not while hiding, when the game empties the box for the next popup.
		if editBox:GetParent():IsShown() and data and editBox:GetText() ~= data.text then
			editBox:SetText(data.text)
			editBox:HighlightText()
		end
	end,
	EditBoxOnEnterPressed = function(editBox) editBox:GetParent():Hide() end,
})

-- Then this character uses the profile made from MSBT's Default (or the first made).
Popup("PROFILE_MSBT", {
	text = L.PROFILE_MSBT_CONFIRM, -- %s MSBT's profiles, one per line
	button1 = YES, button2 = NO,
	OnAccept = function(_, profiles)
		if RefuseInCombat() or not ns.db then return end
		local made, target = ns.MSBTImport.ImportAll(profiles)
		if #made == 0 then return end
		ns.Print(L.PROFILE_MSBT_DONE:format(table.concat(made, ", ")))
		if target then
			ns.db:SetProfile(target)
			C_Timer.After(0, function() OfferSwitches("msbt") end)
		end
		RefreshSoon()
	end,
})

-- Importing is two steps, as in both model addons: paste the text (checked before going on), then name the profile.
Popup("PROFILE_IMPORT", {
	text = L.PROFILE_IMPORT_TEXT,
	button1 = NEXT, button2 = CANCEL,
	hasEditBox = true, editBoxWidth = 350, maxLetters = 0,
	OnShow = DisableAccept,
	EditBoxOnTextChanged = NeedsText,
	EditBoxOnEnterPressed = EnterClicksAccept,
	OnAccept = function(dialog)
		if RefuseInCombat() then return end
		local data = Decode(dialog:GetEditBox():GetText())
		if not data then
			ns.Print(L.PROFILE_IMPORT_BAD)
			return true
		end
		StaticPopup_Show(POPUP_PREFIX .. "PROFILE_IMPORT_NAME", nil, nil, data)
	end,
})

Popup("PROFILE_IMPORT_NAME", {
	text = L.PROFILE_IMPORT_NAME_TEXT,
	button1 = ACCEPT, button2 = CANCEL,
	hasEditBox = true, maxLetters = NAME_LETTERS,
	OnShow = DisableAccept,
	EditBoxOnTextChanged = NeedsText,
	EditBoxOnEnterPressed = EnterClicksAccept,
	OnAccept = function(dialog, data)
		if RefuseInCombat() or not ns.db then return end
		local name = NewName(dialog:GetEditBox())
		if not name then return true end
		CreateImported(name, data)
	end,
})

-- Nothing of CTX's stays open in combat (design document 4.2).
ns.Listen("COMBAT", function(inCombat)
	if not inCombat then return end
	for _, name in ipairs(popups) do
		StaticPopup_Hide(name)
	end
	if msbtWindow then msbtWindow:Hide() end
end)
