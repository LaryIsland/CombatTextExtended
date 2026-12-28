local _, ns = ...

-- The outgoing hits probe (/ctx probe outgoing, design document 2.13 and 6.2), for development only like Probe.lua.
-- Records the combat log lines Outgoing.lua follows, UNIT_COMBAT, PLAYER_SWING, the player's casts and what Outgoing
-- Text showed, to measure how each kind of hit arrives and to check OutgoingMatched.lua. Hidden values are never kept,
-- only that they were hidden. Lines are told apart by Outgoing Text's filter, so it has to be on.
--   /ctx probe outgoing start   start recording afresh
--   /ctx probe outgoing stop
--   /ctx probe outgoing show
--   /ctx probe outgoing lines   show each line's text in the first area, or stop showing them

local Outgoing = {}
ns.OutgoingProbe = Outgoing

local Probe = ns.Probe
local Kind, Context, SpellName, Counts = Probe.Kind, Probe.Context, Probe.SpellName, Probe.Counts

local MAX_LOG = 6000
local EARLY, LATE = 0.5, 1.5    -- a hit is looked for from this long before its line to this long after
local CAST_WAIT = 3             -- a spell's line belongs to the last cast within this long
local PHYSICAL = 1

local HANDS = { [0] = "main hand", [1] = "off hand", [2] = "ranged" }

local data                      -- ns.global.outgoing while recording
local running, showLines = false, false
local frame = CreateFrame("Frame")

local function Bump(tbl, key)
	tbl[key] = (tbl[key] or 0) + 1
end

-- To the millisecond, as the log keeps times.
local function Now()
	return math.floor(GetTime() * 1000 + 0.5) / 1000
end

local function Log(kind, entry)
	local log = data.log
	if #log >= MAX_LOG then
		if not data.full then
			data.full = true
			ns.Print("The outgoing probe's log is full. /ctx probe outgoing show for what it found.")
		end
		return
	end
	entry.k, entry.t = kind, Now()
	log[#log + 1] = entry
end

-- Recording -----------------------------------------------------------------------------------------------------------

local line = {}
local function ShowLine(text, r, g, b)
	line.text, line.r, line.g, line.b = text, r, g, b
	Bump(data.shown, ns.Areas.Add(ns.Areas.Fallback(), line) and "shown" or "not shown")
end

local function OnLine(text, r, g, b, order)
	-- Older lines, replayed when a filter is selected.
	if order == Enum.CombatLogMessageOrder.Oldest then return end
	Bump(data.lineKinds, Context() .. ", text " .. Kind(text) .. ", colour " .. Kind(r))
	if ns.IsSecret(r) or ns.IsSecret(g) or ns.IsSecret(b) then return end
	local event = ns.Outgoing.Ready() and ns.Outgoing.EventOf(r, g, b)
	Log("line", { event = event or ("unknown %.2f %.2f %.2f"):format(r, g, b) })
	if showLines then ShowLine(text, r, g, b) end
end

-- Hits on enemies and on the player. One arrives again for each other unit ID its enemy has, marked here as a copy.
local function OnHit(unit, action, flag, amount, school)
	if ns.IsSecret(unit) or ns.IsSecret(action) then
		Bump(data.units, "secret unit or action")
		return
	end
	Bump(data.units, (unit:gsub("%d+$", "")))
	if unit ~= "player" and not UnitCanAttack("player", unit) then return end
	local kind = Kind(amount)
	Bump(data.amounts, Context() .. " " .. kind)
	if not ns.IsSecret(amount) and amount == 0 then kind = "zero" end
	flag, school = ns.Readable(flag), ns.Readable(school)
	local index = #data.log
	while index > 0 and data.log[index].k == "shown" do index = index - 1 end
	local last = data.log[index]
	local copy = unit ~= "player" and last and last.k == "hit" and last.unit ~= "player" and last.t == Now()
		and last.unit ~= unit and last.action == action and last.flag == flag and last.school == school
	Log("hit", { unit = unit, action = action, flag = flag, school = school, amount = kind, copy = copy or nil })
end

local function OnSwing(duration, swingType)
	swingType = ns.Readable(swingType)
	Log("swing", { hand = swingType and HANDS[swingType] or "unknown hand", duration = ns.Readable(duration) })
end

local function OnCast(_, _, spellID)
	local id = ns.SpellID(spellID)
	if id then Log("cast", { spell = id }) end
end

local handlers = {
	COMBAT_LOG_MESSAGE = OnLine,
	UNIT_COMBAT = OnHit,
	PLAYER_SWING = OnSwing,
	UNIT_SPELLCAST_SUCCEEDED = OnCast,
	PLAYER_REGEN_DISABLED = function() Log("combat", { on = true, group = GetNumGroupMembers() }) end,
	PLAYER_REGEN_ENABLED = function() Log("combat", { on = false }) end,
}

frame:SetScript("OnEvent", function(_, event, ...)
	ns.SafeCall("OutgoingProbe " .. event, handlers[event], ...)
end)

hooksecurefunc(ns.Router, "Show", function(typeKey)
	local def = running and ns.TYPE[typeKey]
	if def and def.group == "outgoing" then Log("shown", { type = typeKey }) end
end)

local function StartRecording()
	running = true
	for event in pairs(handlers) do
		if event == "UNIT_SPELLCAST_SUCCEEDED" then
			frame:RegisterUnitEvent(event, "player")
		else
			frame:RegisterEvent(event)
		end
	end
end

local function StopRecording()
	running = false
	frame:UnregisterAllEvents()
end

-- Findings ------------------------------------------------------------------------------------------------------------
-- A delay is only counted when it's certain: the line has one hit it fits in its window, and that hit has one line.

-- What a line's hit looks like in UNIT_COMBAT ("damage", "miss" or "heal"), nil for a line with none or an unknown one.
local function HitOf(event)
	local followed = ns.Outgoing.LINES[event]
	return followed and followed.hit
end

local function Fits(lineEntry, hit)
	local wanted = HitOf(lineEntry.event)
	if wanted == "heal" then return hit.action == "HEAL" end
	if hit.unit == "player" then return false end
	if wanted == "miss" then return ns.Outgoing.MISSES[hit.action] == true end
	if wanted ~= "damage" or hit.action ~= "WOUND" or hit.amount == "zero" then return false end
	return lineEntry.event ~= "SWING_DAMAGE" or hit.school == nil or hit.school == PHYSICAL
end

-- Calls fn(entry, index) for each entry from `before` s before log[index] to `after` s after it, in time order.
local function Around(log, index, before, after, fn)
	local t = log[index].t
	local first = index
	while first > 1 and t - log[first - 1].t <= before do first = first - 1 end
	for i = first, #log do
		if log[i].t - t > after then break end
		if i ~= index then fn(log[i], i) end
	end
end

-- What a line was for (the hand that swung, the spell cast) and for spells how long after the cast it came.
local function Cause(log, index)
	local entry = log[index]
	if entry.event:find("^SWING") then
		local hands = {}
		Around(log, index, 0, 0, function(other)
			if other.k == "swing" then hands[#hands + 1] = other.hand end
		end)
		return #hands > 0 and table.concat(hands, " and ") or "no PLAYER_SWING in its frame"
	end
	if entry.event:find("PERIODIC") or entry.event:find("SHIELD") or not HitOf(entry.event) then return nil end
	local cast
	Around(log, index, CAST_WAIT, 0, function(other)
		if other.k == "cast" then cast = other end
	end)
	if not cast then return "no cast before it" end
	return ("%s (%d)"):format(SpellName(cast.spell), cast.spell), entry.t - cast.t
end

local function Spread(values)
	table.sort(values)
	return ("%.2f to %.2f s, median %.2f"):format(values[1], values[#values], values[math.ceil(#values / 2)])
end

local function Groups(log)
	local groups, order = {}, {}
	for index, entry in ipairs(log) do
		if entry.k == "line" then
			local cause, sinceCast = Cause(log, index)
			local key = entry.event .. (cause and (", " .. cause) or "")
			local group = groups[key]
			if not group then
				group = { key = key, lines = 0, none = 0, unclear = 0, sameFrame = 0, delays = {}, sinceCast = {} }
				groups[key] = group
				order[#order + 1] = group
			end
			group.lines = group.lines + 1
			group.hasHit = HitOf(entry.event)
			if sinceCast then table.insert(group.sinceCast, sinceCast) end

			local hits, hitIndex = 0, nil
			Around(log, index, EARLY, LATE, function(other, i)
				if other.k == "hit" and not other.copy and Fits(entry, other) then hits, hitIndex = hits + 1, i end
			end)
			local rivals = 0
			if hits == 1 then
				local hit = log[hitIndex]
				Around(log, hitIndex, LATE, EARLY, function(other)
					if other.k == "line" and other ~= entry and Fits(other, hit) then rivals = rivals + 1 end
				end)
				if rivals == 0 then
					table.insert(group.delays, hit.t - entry.t)
					if hit.t == entry.t then group.sameFrame = group.sameFrame + 1 end
				end
			end
			if hits == 0 then
				group.none = group.none + 1
			elseif hits > 1 or rivals > 0 then
				group.unclear = group.unclear + 1
			end
		end
	end
	table.sort(order, function(a, b) return a.key < b.key end)
	return order
end

local function Report()
	local found = ns.global and ns.global.outgoing or {}
	local log = found.log or {}
	local lines = {}
	local function Add(text) lines[#lines + 1] = text end

	Add("Combat Text Extended outgoing probe, " .. date("%Y-%m-%d %H:%M"))
	Add("Client: " .. table.concat({ GetBuildInfo() }, ", ", 1, 2))
	Add("Recording: " .. (running and "on" or "off") .. (found.started and (", since " .. found.started) or ""))
	Add("Outgoing Text on: " .. tostring(ns.OutgoingOn()) ..
		", its filter selected: " .. tostring(ns.Outgoing.Ready()) ..
		", line feed on: " .. tostring(C_CombatLog.AreFilteredEventsEnabled()))
	Add("Log: " .. #log .. " of " .. MAX_LOG .. " entries")
	Add("")
	Add("Lines: " .. Counts(found.lineKinds))
	Add("Lines in a CTX area: " .. Counts(found.shown))
	local byType = {}
	for _, entry in ipairs(log) do
		if entry.k == "shown" then Bump(byType, entry.type) end
	end
	Add("Shown by Outgoing Text: " .. Counts(byType))
	Add("UNIT_COMBAT amounts: " .. Counts(found.amounts))
	Add("UNIT_COMBAT by unit: " .. Counts(found.units))
	Add("")
	Add(("From line to hit (certain pairs only, hits from %.1f s before to %.1f s after):"):format(EARLY, LATE))
	local groups = Groups(log)
	if #groups == 0 then Add("No lines yet.") end
	for _, group in ipairs(groups) do
		Add(group.key .. ": " .. group.lines .. " lines")
		if #group.delays > 0 then
			Add(("  %d paired, %d in the same frame: %s"):format(#group.delays, group.sameFrame, Spread(group.delays)))
		end
		if group.hasHit then Add(("  %d with no hit, %d unclear"):format(group.none, group.unclear)) end
		if #group.sinceCast > 0 then Add("  line after its cast: " .. Spread(group.sinceCast)) end
	end
	return table.concat(lines, "\n")
end

-- Commands ------------------------------------------------------------------------------------------------------------

function Outgoing.Run(action)
	if not ns.global then return end
	if action == "start" then
		if not ns.OutgoingOn() then
			ns.Print("Turn on Outgoing Text in the options first: the probe uses its filter.")
			return
		end
		StopRecording()
		data = {
			running = true, started = date("%Y-%m-%d %H:%M"), log = {},
			lineKinds = {}, shown = {}, amounts = {}, units = {},
		}
		ns.global.outgoing = data
		StartRecording()
		ns.Print(ns.Outgoing.Ready() and "Outgoing probe recording. Fight, then /ctx probe outgoing show."
			or "Outgoing probe recording. /reload once so Outgoing Text's filter is selected, then fight.")
	elseif action == "stop" then
		StopRecording()
		showLines = false
		if ns.global.outgoing then ns.global.outgoing.running = false end
		ns.Print("Outgoing probe stopped.")
	elseif action == "show" then
		Probe.ShowCopyBox("Outgoing probe", Report())
	elseif action == "lines" then
		if not running then
			ns.Print("Start it first: /ctx probe outgoing start")
			return
		end
		showLines = not showLines
		ns.Print(showLines and "Combat log lines now show in the first area." or "Combat log lines no longer show.")
	else
		ns.Print("/ctx probe outgoing start | stop | show | lines")
	end
end

ns.Listen("LOGIN", function()
	local saved = ns.global and ns.global.outgoing
	if type(saved) == "table" and saved.running then
		data = saved
		StartRecording()
	end
end)
