local _, ns = ...
local L = ns.L

-- Outgoing text (design document 4.3): the player's own hits, heals and the like. Off until the player turns it on.
--
-- Nothing in the game gives addons these. The combat log's line feed (COMBAT_LOG_MESSAGE) can be asked for only the
-- player's lines, but a line's text can be shown, not read. So a hit's line is itself the text, in a font that shows
-- only its number (Digits.lua). Where those fonts turn out not to fit the game's language, each line is matched with a
-- hit instead (OutgoingMatched.lua), without heals. Kills, interrupts and the like are only words: who or what they were
-- about can't be read.
--
-- Only a line's colour says what it is, which takes a filter of CTX's own in the Combat Log tab. Applying a filter is
-- protected, so it goes into the game's saved filters at logout and works from the next login or reload.
--   ns.Outgoing.SetOn(on)         turns it on or off (ns.OutgoingOn, Core.lua)
--   ns.Outgoing.Ready()           CTX's filter is the one selected, so lines can be told apart
--   ns.Outgoing.Paused()          another filter is selected, with CTX's there to pick
--   ns.Outgoing.LINES             the combat log events followed, by name
--   ns.Outgoing.MISSES            the kinds of miss, as the combat log and UNIT_COMBAT call them
--   ns.Outgoing.EventOf(r, g, b)  the event a line's colour stands for and its kind of miss, or nil
--   ns.Outgoing.Show(line, amount, miss, crit, color)  shows a line's hit, for OutgoingMatched.lua

local Outgoing = {}
ns.Outgoing = Outgoing

local FILTER = "Combat Text Extended" -- its name in the Combat Log tab

local MISS_WORDS = {
	"MISS", "DODGE", "PARRY", "BLOCK", "RESIST", "ABSORB", "IMMUNE", "DEFLECT", "REFLECT", "EVADE", "MISFIRE",
}
local MISSES = {}
for _, word in ipairs(MISS_WORDS) do MISSES[word] = true end
Outgoing.MISSES = MISSES

-- The player's lines the filter asks for: each one's own colour, whether it's "damage", a "miss" or a "heal" (nil when
-- it's none of them), the type it shows as (nil when it doesn't), and for OutgoingMatched.lua where its hit in
-- UNIT_COMBAT is: "after" the line or "before" it with nothing in between, or "late" for swings. It needs those with
-- no type too, so their hits aren't taken for others'.
local function Line(r, g, b, hit, at, typeKey)
	return { r = r, g = g, b = b, hit = hit, at = at, type = typeKey }
end
local LINES = {
	SWING_DAMAGE = Line(1, 1, 0.7, "damage", "late", "OUTGOING_DAMAGE"),
	SWING_MISSED = Line(0.7, 0.7, 1, "miss", "late", "OUTGOING_MISS"),
	RANGE_DAMAGE = Line(1, 0.7, 0.7, "damage", "after", "OUTGOING_SPELL_DAMAGE"),
	RANGE_MISSED = Line(0.7, 1, 1, "miss", "after", "OUTGOING_SPELL_MISS"),
	SPELL_DAMAGE = Line(1, 1, 0.4, "damage", "after", "OUTGOING_SPELL_DAMAGE"),
	SPELL_MISSED = Line(0.4, 0.7, 1, "miss", "after", "OUTGOING_SPELL_MISS"),
	SPELL_PERIODIC_DAMAGE = Line(1, 0.7, 0.4, "damage", "before", "OUTGOING_PERIODIC_DAMAGE"),
	SPELL_PERIODIC_MISSED = Line(0.4, 0.4, 1, "miss", "before", "OUTGOING_SPELL_MISS"),
	DAMAGE_SHIELD = Line(1, 0.4, 0.4, "damage", "after", "OUTGOING_DAMAGE_SHIELD"),
	DAMAGE_SHIELD_MISSED = Line(0.7, 0.4, 1, "miss", "after"),
	SPELL_LEECH = Line(1, 0.7, 1, "damage", "after"),
	SPELL_PERIODIC_LEECH = Line(0.7, 0.4, 0.7, "damage", "before"),
	SPELL_HEAL = Line(0.4, 1, 0.4, "heal", nil, "OUTGOING_HEAL"),
	SPELL_PERIODIC_HEAL = Line(0.7, 1, 0.7, "heal", nil, "OUTGOING_PERIODIC_HEAL"),
	PARTY_KILL = Line(1, 0.4, 1, nil, nil, "OUTGOING_KILLING_BLOW"),
	SPELL_INTERRUPT = Line(0.4, 1, 1, nil, nil, "OUTGOING_INTERRUPT"),
	SPELL_DISPEL = Line(0.4, 1, 0.7, nil, nil, "OUTGOING_DISPEL"),
	SPELL_EXTRA_ATTACKS = Line(0.7, 1, 0.4, nil, nil, "OUTGOING_EXTRA_ATTACK"),
}
Outgoing.LINES = LINES

-- Each kind of miss is a little less blue than the last, so a line's colour says which it was. STEP is as fine as
-- colours are told apart: they may not come back from the game exactly as they were asked for.
local STEP = 0.02
local function MissBlue(line, index)
	return line.b - (index - 1) * STEP
end
local function Steps(value)
	return math.floor(value / STEP + 0.5)
end
local function ColorKey(r, g, b)
	return Steps(r) * 10000 + Steps(g) * 100 + Steps(b)
end

local EVENT_OF = {} -- { event, kind of miss } by colour
for event, line in pairs(LINES) do
	EVENT_OF[ColorKey(line.r, line.g, line.b)] = { event }
	if line.hit == "miss" then
		for index, word in ipairs(MISS_WORDS) do
			EVENT_OF[ColorKey(line.r, line.g, MissBlue(line, index))] = { event, word }
		end
	end
end

function Outgoing.EventOf(r, g, b)
	if ns.IsSecret(r) or ns.IsSecret(g) or ns.IsSecret(b) then return nil end
	local found = EVENT_OF[ColorKey(r, g, b)]
	if found then return found[1], found[2] end
end

-- The filter ----------------------------------------------------------------------------------------------------------

-- Right-clicking a name in the Combat Log tab can put a temporary copy of the filter in use, same name and all, that
-- lets in other units' events.
local function Selected()
	local current = Blizzard_CombatLog_CurrentSettings
	return type(current) == "table" and current.name == FILTER and not current.isTemp
end

-- Whole sentences are a setting the player can turn off in the filter, and misses can't be told apart without them.
function Outgoing.Ready()
	return Selected() and Blizzard_CombatLog_CurrentSettings.settings.fullText == true
end

-- CTX's filter isn't there to pick until the reload that adds it.
function Outgoing.Paused()
	if Selected() then return false end
	local saved = Blizzard_CombatLog_Filters
	for _, filter in ipairs(saved and saved.filters or {}) do
		if filter.name == FILTER then return true end
	end
	return false
end

local function NewFilter()
	local filter = CopyTable(DEFAULT_COMBATLOG_FILTER_TEMPLATE)
	filter.name, filter.tooltip = FILTER, L.OUTGOING_FILTER_TIP
	local settings = filter.settings
	settings.lineColoring = true
	settings.lineColorPriority = 3 -- by event
	settings.lineHighlighting = false -- it changes the colours
	settings.fullText = true -- the game only looks up most misses' colours by their kind with this on
	-- Amounts in their school's colour, but white for a Physical auto attack's.
	settings.amountColoring, settings.amountSchoolColoring, settings.noMeleeSwingColoring = true, true, true
	settings.amountActorColoring, settings.amountHighlighting = false, false
	-- What the digits fonts hide is in brackets, so names are too, as some have numbers in them.
	settings.braces, settings.unitBraces, settings.sourceBraces, settings.destBraces = true, true, true, true
	settings.spellBraces = true
	settings.unitIcons, settings.timestamp = false, false -- fonts can't hide these

	local colors, events = {}, {}
	for event, line in pairs(LINES) do
		colors[event] = { r = line.r, g = line.g, b = line.b, a = 1 }
		events[event] = true
		if line.hit == "miss" then
			for index, word in ipairs(MISS_WORDS) do
				colors[event .. "_" .. word] = { r = line.r, g = line.g, b = MissBlue(line, index), a = 1 }
			end
		end
	end
	-- The game looks a dispel's colour up by what kind of aura it took off.
	colors.SPELL_DISPEL_BUFF, colors.SPELL_DISPEL_DEBUFF = colors.SPELL_DISPEL, colors.SPELL_DISPEL
	filter.colors.eventColoring = colors
	filter.filters = { { eventList = events, sourceFlags = { [COMBATLOG_FILTER_MINE] = true } } }
	return filter
end

-- Puts the filter in the game's saved filters and selects it, or takes it out and selects the player's own again. Only
-- at logout: Blizzard's code would run tainted on tables changed during the session.
ns.On("PLAYER_LOGOUT", function()
	local saved = Blizzard_CombatLog_Filters
	local filters = type(saved) == "table" and saved.filters
	if type(filters) ~= "table" then return end
	-- AceDB may already have taken the profile's defaults out, so only `false` means CTX is off.
	local wanted = ns.OutgoingOn() and ns.profile.enabled ~= false and DEFAULT_COMBATLOG_FILTER_TEMPLATE ~= nil
	local current, found = filters[saved.currentFilter], false
	for i = #filters, 1, -1 do
		if filters[i].name == FILTER then
			table.remove(filters, i)
			found = true
		end
	end
	if not (wanted or found) then return end
	if current and current.name ~= FILTER then ns.global.combatLogFilter = current.name end
	if wanted then
		filters[#filters + 1] = NewFilter()
		saved.currentFilter = #filters
		return
	end
	if #filters == 0 then
		Blizzard_CombatLog_Filters = nil -- the game's own come back; it can't load an empty list
		return
	end
	saved.currentFilter = 1
	for i, filter in ipairs(filters) do
		if filter.name == ns.global.combatLogFilter then saved.currentFilter = i end
	end
	ns.global.combatLogFilter = nil
end)

-- Showing -------------------------------------------------------------------------------------------------------------

local function MissWord(miss)
	local text = _G["COMBAT_TEXT_" .. miss]
	return type(text) == "string" and text or miss
end

-- amount: a number, or the combat log line that shows as one. miss: the kind of miss instead. color: the school's, for
-- types that take it; a combat log line has its own written in it. nameWidth: Digits.NameWidth's.
-- more: Digits.Marks's. Lines with no type show nothing.
local values, extra = {}, {}
function Outgoing.Show(line, amount, miss, crit, color, nameWidth, more)
	local def = ns.TYPE[line.type]
	if not def then return end
	if crit then def = ns.TYPE[def.key .. "_CRIT"] or def end
	local settings = ns.Router.TypeSettings(def.key)
	if miss then
		values.a, values.m = nil, MissWord(miss)
	else
		values.a, values.m = amount, nil
	end
	extra.color = def.schoolColor and not (settings and settings.color) and color or nil
	extra.nameWidth, extra.more = nameWidth, more
	ns.Router.Show(def.key, values, extra)
end

-- On and off ----------------------------------------------------------------------------------------------------------

local matched = false
local frame = CreateFrame("Frame")
local running = false
local switchedFeed = false
local toldPaused = false

local function OnLine(text, r, g, b, order)
	-- The game sends older lines again when a filter is selected.
	if order == Enum.CombatLogMessageOrder.Oldest or not Outgoing.Ready() then return end
	local event, miss = Outgoing.EventOf(r, g, b)
	local line = LINES[event]
	if line and not line.hit then
		Outgoing.Show(line)
	elseif matched then
		Outgoing.Matched.OnLine(line)
	elseif line and line.type then
		local crit, zero, more = ns.Digits.Marks(text)
		-- A heal that did nothing.
		if zero and line.hit == "heal" then return end
		local path = ns.Digits.For(ns.TYPE[line.type], more)
		Outgoing.Show(line, text, miss, crit, nil, not miss and ns.Digits.NameWidth(text, event, path) or nil, more)
	end
end

frame:SetScript("OnEvent", function(_, event, ...)
	ns.SafeCall(event, event == "UNIT_COMBAT" and Outgoing.Matched.OnHit or OnLine, ...)
end)

local function EndFrame()
	if matched then Outgoing.Matched.EndFrame() end
	if not Outgoing.Ready() then return end
	toldPaused = false
	-- Blizzard switches the line feed off whenever the Combat Log tab is hidden.
	if not C_CombatLog.AreFilteredEventsEnabled() then
		C_CombatLog.SetFilteredEventsEnabled(true)
		switchedFeed = true
	end
end

local function OnUpdate()
	ns.SafeCall("Outgoing", EndFrame)
end

local function Update()
	local wanted = ns.OutgoingOn() and ns.Router.Active()
	matched = not ns.Digits.FITS
	if wanted then
		if matched then frame:RegisterEvent("UNIT_COMBAT") else ns.Digits.Load() end
	end
	if wanted == running then return end
	running = wanted
	if running then
		frame:RegisterEvent("COMBAT_LOG_MESSAGE")
		frame:SetScript("OnUpdate", OnUpdate)
		return
	end
	frame:UnregisterAllEvents()
	frame:SetScript("OnUpdate", nil)
	if matched then Outgoing.Matched.Forget() end
	if switchedFeed and not (COMBATLOG and COMBATLOG:IsVisible()) then C_CombatLog.SetFilteredEventsEnabled(false) end
	switchedFeed = false
end

function Outgoing.SetOn(on)
	ns.global.outgoingText = on
	local areaID = ns.AddOutgoingArea(ns.profile)
	if areaID then ns.Fire("AREAS_CHANGED", areaID) end
	ns.Changed("outgoingText")
end

for _, name in ipairs({ "LOGIN", "SETTINGS_CHANGED", "GAME_SETTING_CHANGED", "BLIZZARD_READY" }) do
	ns.Listen(name, Update)
end

-- Numbers that stop with nothing to say why look like a fault, so a fight started with another filter picked says it,
-- once each time the player switches away.
ns.Listen("COMBAT", function(inCombat)
	if inCombat and running and not toldPaused and Outgoing.Paused() then
		toldPaused = true
		ns.Print(L.OUTGOING_PAUSED)
	end
end)
