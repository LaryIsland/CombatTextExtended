local addonName, ns = ...

-- Cooldown ready notifications (design document 4.4). Which spells: every active spell in the spellbook with a
-- cooldown, or with "only the Cooldown Manager's" (profile.cooldowns.cdmOnly) the ones on Blizzard's own Cooldown
-- Manager (its Essential and Utility viewers, as the player arranged them) while it's on. Either way, none shorter than
-- the minimum length, and none on the ignore list. How: each spell's isActive, isEnabled and isOnGCD, which the client
-- never hides, checked on every SPELL_UPDATE_COOLDOWN and every 0.1 s while anything is on cooldown. No casts are
-- needed (cast spell IDs can be secret), and talents just work.
--
--   ns.Cooldowns.IsOnCooldown(spellID)  true / false, or nil when it can't be told
--   ns.Cooldowns.OnReady(fn)            fn(spellID) on every spell that becomes ready
--   ns.Cooldowns.SampleSpell(steady)    name, icon of a tracked spell (samples and previews), or nil

local Cooldowns = {}
ns.Cooldowns = Cooldowns

local TICK = 0.1
local GCD_MAX = 1.6 -- longer than any global cooldown
local BANK = Enum and Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Player or 0
local SPELL_ITEM = Enum and Enum.SpellBookItemType and Enum.SpellBookItemType.Spell or 1

-- Tracked spells by key (the base spell ID), each { key, id (the ID checked), triggerOnly, minimum, seen, onCooldown,
-- unsureSince, startedAt, endsAt, held }. `seen` is false until the first reading, which only records (so nothing fires
-- at login or after a refresh). unsureSince: when a first reading outside an event found it running, which may be only
-- the global cooldown. startedAt: when CTX saw this cooldown start (nil if it was already running); endsAt: when the
-- game says it ends, while that's readable; held: on hold (Stealth), so its cooldown hasn't started yet.
local tracked = {}
local byCheckID = {}       -- the ID checked -> its entry, for IsOnCooldown
local lengths = {}         -- cooldown lengths read out of combat (or timed in it), by key, kept for the session
local bases = {}           -- the game's base cooldown by checked ID, in seconds (0: none), read out of combat
local listeners = {}
local ticker
local refreshQueued

-- Reading one spell -------------------------------------------------------------------------------------------------

-- The client's cooldown for a spell, or nil when there's none to read. isActive, isEnabled and isOnGCD are never
-- secret; startTime and duration can be, so only duration is touched, and only after checking.
local function Read(id)
	local info = C_Spell.GetSpellCooldown(id)
	if type(info) ~= "table" or ns.IsSecret(info.isActive) or ns.IsSecret(info.isEnabled) or ns.IsSecret(info.isOnGCD) then
		return nil
	end
	return info
end

-- Out of combat the duration is usually readable: remembered as the spell's length for the minimum length setting.
local function RememberLength(entry, info)
	if ns.InCombat() or info.isActive ~= true or info.isOnGCD ~= false then return end
	local duration = info.duration
	-- isOnGCD can read false for the global cooldown outside an event about the spell (2.4), so never take that length.
	if ns.IsSecret(duration) or type(duration) ~= "number" or duration <= GCD_MAX then return end
	lengths[entry.key] = duration
end

-- The game's base cooldown in seconds (0 for a spell with none), read out of combat and kept for the session: whether
-- a spell has a cooldown at all, and a first guess at its length before it's been seen on cooldown out of combat.
-- Undocumented (design document 4.4 [Open]), so anything odd is ignored (nil: not known).
local function BaseLength(id)
	if not ns.InCombat() and GetSpellBaseCooldown then
		local ok, ms = pcall(GetSpellBaseCooldown, id)
		if ok and not ns.IsSecret(ms) and type(ms) == "number" and ms >= 0 then
			bases[id] = ms / 1000
		end
	end
	return bases[id]
end

-- The spell's cooldown length for the minimum: as seen out of combat, else the game's base cooldown.
local function Length(entry)
	local length = lengths[entry.key]
	if length then return length end
	local base = bases[entry.id]
	return base and base > 0 and base or nil
end

-- Telling listeners ---------------------------------------------------------------------------------------------------

-- A reset (Cold Snap, Preparation) tells listeners (an ability may be usable again) but shows nothing, not even a
-- cooldown trigger: the player just ended these cooldowns themselves.
local function Ready(entry, reset)
	local id = entry.id
	-- A cooldown trigger for this spell shows its own message instead of the plain notification (4.9).
	local handled = reset or ns.Triggers and ns.Triggers.OnReady and ns.Triggers.OnReady(id)
	if not handled and not entry.triggerOnly then
		local minimum = entry.minimum
		local length = Length(entry)
		if not (minimum and length and length < minimum) then
			local name = ns.Readable(C_Spell.GetSpellName(id))
			if type(name) == "string" then
				ns.Router.Show("COOLDOWN", { s = name }, { icon = ns.Readable(C_Spell.GetSpellTexture(id)) })
			end
		end
	end
	for i = 1, #listeners do
		ns.SafeCall("Cooldowns.OnReady", listeners[i], id)
	end
end

-- Checking ------------------------------------------------------------------------------------------------------------

local Check

local function UpdateTicker(anyOnCooldown)
	if anyOnCooldown and not ticker then
		ticker = C_Timer.NewTicker(TICK, function() Check(nil) end)
	elseif not anyOnCooldown and ticker then
		ticker:Cancel()
		ticker = nil
	end
end

-- While a spell is on cooldown: when it started (if CTX saw it start) and, while the game's times are readable, when it
-- ends. On hold (Stealth) its cooldown starts only when the hold ends.
local function Expect(entry, info, now, starting)
	if info.isEnabled == false then
		entry.held, entry.startedAt, entry.endsAt = true, nil, nil
		return
	end
	if starting or entry.held then
		entry.held, entry.startedAt, entry.endsAt = nil, now, nil
	end
	local start, duration = info.startTime, info.duration
	if info.isActive == true and not ns.IsSecret(start) and not ns.IsSecret(duration)
		and type(start) == "number" and type(duration) == "number" and start > 0 and duration > GCD_MAX then
		entry.endsAt = start + duration
	end
end

-- Whether a cooldown that just ended was cut short (Cold Snap, Preparation): it ended over a global cooldown before it
-- should have, going by the game's own end time, else by when CTX saw it start and its known length. With only the
-- game's base cooldown to go by, which a talent can shorten, it must also have ended in a SPELL_UPDATE_COOLDOWN that
-- doesn't name the spell: a reset brings one, while running out is seen by the ticker or in the spell's own event.
local function WasReset(entry, now, otherEvent)
	local endsAt, exact = entry.endsAt, true
	if not endsAt and entry.startedAt then
		local length = lengths[entry.key]
		if not length then
			length, exact = bases[entry.id], false
		end
		if length and length > 0 then endsAt = entry.startedAt + length end
	end
	if not endsAt or now >= endsAt - GCD_MAX then return false end
	return exact or otherEvent
end

-- about: in a SPELL_UPDATE_COOLDOWN whose isOnGCD can be trusted for this spell (AboutEntry); at any other time only
-- isActive going false ends a cooldown. otherEvent: in one that doesn't name this spell (WasReset).
-- On hold (Stealth: isEnabled false) counts as on cooldown, and isActive is false then, so it never ends a cooldown.
local function CheckEntry(entry, about, otherEvent)
	local info = Read(entry.id)
	if not info then return end
	RememberLength(entry, info)
	local now = GetTime()

	local active, gcd = info.isActive == true, info.isOnGCD
	local onCooldown = entry.onCooldown
	if info.isEnabled == false then
		onCooldown = true
	elseif not active then
		onCooldown = false
	elseif about then
		if gcd == false then
			onCooldown = true
		elseif gcd == true then
			onCooldown = false
		end
	end

	if not entry.seen then
		entry.seen = true
		entry.onCooldown = onCooldown
		if onCooldown then Expect(entry, info, now, false) end
		-- Running at a first reading outside an event (after a reload or zoning, or a new entry): isOnGCD can't be
		-- trusted then, so it's watched. Still running once any global cooldown would be over, it's a real cooldown,
		-- and its end shows Ready; ended before that, it was only the global cooldown.
		if not about and active and not onCooldown then entry.unsureSince = now end
		return
	end
	local starting = true
	if entry.unsureSince then
		if about then
			entry.unsureSince = nil -- the event's reading settles it
		elseif now - entry.unsureSince > GCD_MAX then
			entry.unsureSince = nil
			starting = false -- it was already running when first read
			if active then onCooldown = true else entry.onCooldown = true end
		elseif not active then
			entry.unsureSince = nil
		end
	end
	local was = entry.onCooldown
	entry.onCooldown = onCooldown
	if onCooldown then
		Expect(entry, info, now, starting and not was)
	elseif was then
		local reset = WasReset(entry, now, otherEvent)
		-- A cooldown CTX saw start and run out gives its length, for the next reset and the minimum length.
		if not reset and entry.startedAt and not lengths[entry.key] then
			lengths[entry.key] = now - entry.startedAt
		end
		entry.startedAt, entry.endsAt, entry.held = nil, nil, nil
		Ready(entry, reset)
	end
end

local function NamesEntry(entry, event)
	local spellID, baseSpellID = event.spellID, event.baseSpellID
	return spellID ~= nil and (spellID == entry.id or spellID == entry.key)
		or baseSpellID ~= nil and (baseSpellID == entry.id or baseSpellID == entry.key)
end

-- Whether a SPELL_UPDATE_COOLDOWN's isOnGCD can be trusted for this spell, as Blizzard's Cooldown Viewer has it
-- (CooldownViewerItemMixin:OnSpellUpdateCooldownEvent). In an event about another spell it reads false for spells that
-- are only on the global cooldown, which would announce them all as Ready.
local function AboutEntry(entry, event)
	return event.all or event.globalCooldown or NamesEntry(entry, event)
end

-- Between events only a cooldown ending can be seen, so the ticker reads just the spells on cooldown (and any not yet
-- read): every-spell mode can track a whole spellbook. `event` is SPELL_UPDATE_COOLDOWN's payload, nil outside it.
function Check(event)
	local any = false
	for _, entry in pairs(tracked) do
		local about = event ~= nil and AboutEntry(entry, event)
		if about or entry.onCooldown or entry.unsureSince or not entry.seen then
			CheckEntry(entry, about, event ~= nil and not NamesEntry(entry, event))
		end
		if entry.onCooldown or entry.unsureSince then any = true end
	end
	UpdateTicker(any)
end

-- Which spells --------------------------------------------------------------------------------------------------------

-- A plain spell ID, or nil (IDs from the client are checked before they're used as keys).
local PlainID = ns.SpellID

local function CooldownManagerOn()
	if not ns.GameSetting("cooldownViewerEnabled") then return false end
	if C_CooldownViewer and C_CooldownViewer.IsCooldownViewerAvailable then
		local available = C_CooldownViewer.IsCooldownViewerAvailable()
		if available ~= true then return false end
	end
	return true
end

-- The spells on the live Essential and Utility viewers, read from their item frames as the player arranged them. Read
-- only: the data provider's rebuild functions write to the active layout, so they're never called. Items without a
-- cooldown (Blizzard's empty placeholders) have no info.
local function AddCooldownManagerSpells(into)
	local found = false
	for _, viewerName in ipairs({ "EssentialCooldownViewer", "UtilityCooldownViewer" }) do
		local viewer = _G[viewerName]
		local items = viewer and viewer.GetItemFrames and viewer:GetItemFrames()
		if type(items) == "table" then
			for _, item in ipairs(items) do
				local info = item.GetCooldownInfo and item:GetCooldownInfo()
				local cooldownID = item.GetCooldownID and item:GetCooldownID()
				if type(info) == "table" and cooldownID ~= nil then
					local base = PlainID(item.GetBaseSpellID and item:GetBaseSpellID() or info.spellID)
					local id = PlainID(info.overrideSpellID) or base
					if base and id and not into[base] then
						into[base] = { id = id }
						found = true
					end
				end
			end
		end
	end
	return found
end

-- Every active, non-passive spell in the player's spellbook (highest rank only).
local function AddSpellbookSpells(into)
	local lines = C_SpellBook.GetNumSpellBookSkillLines() or 0
	for line = 1, lines do
		local lineInfo = C_SpellBook.GetSpellBookSkillLineInfo(line)
		if lineInfo and not lineInfo.shouldHide and not lineInfo.offSpecID then
			local first = lineInfo.itemIndexOffset + 1
			for slot = first, lineInfo.itemIndexOffset + lineInfo.numSpellBookItems do
				local item = C_SpellBook.GetSpellBookItemInfo(slot, BANK)
				if item and item.itemType == SPELL_ITEM and not item.isPassive and not item.isOffSpec
					and not (C_SpellBook.IsSpellBookItemLowRank and C_SpellBook.IsSpellBookItemLowRank(slot, BANK)) then
					local base = PlainID(item.actionID)
					local id = PlainID(item.spellID) or base
					if base and id and not into[base] then
						into[base] = { id = id }
					end
				end
			end
		end
	end
end

local function Rebuild(reset)
	refreshQueued = false
	local profile = ns.profile
	if not profile then return end

	local wanted = {}
	if profile.enabled ~= false then
		local settings = profile.cooldowns or {}
		-- Only the Cooldown Manager's spells while it's on and has some; otherwise the whole spellbook.
		local fromManager = settings.cdmOnly ~= false and CooldownManagerOn() and AddCooldownManagerSpells(wanted)
		if not fromManager then
			AddSpellbookSpells(wanted)
		end
		-- Left out: spells the game says have no cooldown, and the ignore list (by name, so every rank).
		local ignoredIDs, ignoredNames = {}, {}
		for _, id in ipairs(type(settings.ignore) == "table" and settings.ignore or {}) do
			id = PlainID(id)
			if id then
				ignoredIDs[id] = true
				local name = ns.Readable(C_Spell.GetSpellName(id))
				if type(name) == "string" and name ~= "" then ignoredNames[name] = true end
			end
		end
		local minimum = tonumber(settings.minLength)
		for key, want in pairs(wanted) do
			local name = ns.Readable(C_Spell.GetSpellName(want.id))
			if BaseLength(want.id) == 0 or ignoredIDs[key] or ignoredIDs[want.id]
				or type(name) == "string" and ignoredNames[name] then
				wanted[key] = nil
			else
				want.minimum = minimum
			end
		end
		-- A cooldown trigger's spell is watched even if neither list has it; only the trigger shows for it.
		local extra = ns.Triggers and ns.Triggers.CooldownSpells and ns.Triggers.CooldownSpells()
		if type(extra) == "table" then
			for _, id in ipairs(extra) do
				id = PlainID(id)
				if id and not wanted[id] then
					wanted[id] = { id = id, triggerOnly = true }
				end
			end
		end
	end

	-- Spells still tracked keep their state, so a refresh in the middle of a cooldown doesn't lose it; a spell whose
	-- checked ID changed (an override) starts again from a first reading.
	local old = tracked
	tracked, byCheckID = {}, {}
	for key, want in pairs(wanted) do
		local entry = not reset and old[key]
		if not entry or entry.id ~= want.id then
			entry = { key = key, id = want.id, seen = false, onCooldown = false }
		end
		entry.triggerOnly = want.triggerOnly
		entry.minimum = want.minimum
		tracked[key] = entry
		byCheckID[want.id] = entry
	end
	Check(nil)
end

-- Many of the refresh events come in bursts, and the Cooldown Manager updates its items after some of them, so the
-- re-read waits a frame.
local function QueueRefresh()
	if refreshQueued then return end
	refreshQueued = true
	C_Timer.After(0, function()
		if refreshQueued then Rebuild(false) end
	end)
end

-- Public ----------------------------------------------------------------------------------------------------------------

function Cooldowns.OnReady(fn)
	if type(fn) == "function" then
		table.insert(listeners, fn)
	end
end

-- One of the tracked spells (not one followed only for triggers), picked at random, for a sample that looks real.
-- steady: the same spell as last time while it's still tracked (previews, which redraw often).
local lastSample
function Cooldowns.SampleSpell(steady)
	local ids = {}
	for _, entry in pairs(tracked) do
		if not entry.triggerOnly then
			if steady and entry.id == lastSample then ids = { entry.id } break end
			ids[#ids + 1] = entry.id
		end
	end
	if #ids == 0 then return nil end
	local id = ids[math.random(#ids)]
	lastSample = id
	local name = ns.Readable(C_Spell.GetSpellName(id))
	if type(name) ~= "string" or name == "" then return nil end
	return name, ns.Readable(C_Spell.GetSpellTexture(id))
end

-- True while the spell is on cooldown beyond the global cooldown (or on hold), false when it isn't, nil when it can't be
-- told. Tracked spells answer from their state; others are read now, where isOnGCD may be stale outside
-- SPELL_UPDATE_COOLDOWN, so an unclear reading is nil.
function Cooldowns.IsOnCooldown(spellID)
	local id = PlainID(spellID)
	if not id then return nil end
	local entry = byCheckID[id] or tracked[id]
	if entry then
		if not entry.seen then return nil end
		return entry.onCooldown
	end
	local info = Read(id)
	if not info then return nil end
	if info.isEnabled == false then return true end
	if info.isActive ~= true then return false end
	if info.isOnGCD == true then return false end
	if info.isOnGCD == false then return true end
	return nil
end

-- Events ----------------------------------------------------------------------------------------------------------------

local GLOBAL_RECOVERY = Constants and Constants.SpellCooldownConsts
	and Constants.SpellCooldownConsts.GLOBAL_RECOVERY_CATEGORY or 133

ns.On("SPELL_UPDATE_COOLDOWN", function(spellID, baseSpellID, _, startRecoveryCategory)
	-- A spell ID that can't be read matches nothing: better a missed Ready than wrong ones.
	Check({
		all = not ns.IsSecret(spellID) and spellID == nil,
		spellID = PlainID(spellID),
		baseSpellID = PlainID(baseSpellID),
		globalCooldown = not ns.IsSecret(startRecoveryCategory) and startRecoveryCategory == GLOBAL_RECOVERY,
	})
end)

ns.On("PLAYER_ENTERING_WORLD", function()
	-- After login or a loading screen, start every spell from a first reading.
	refreshQueued = false
	Rebuild(true)
end)

-- Talents can change cooldown lengths, so the lengths seen so far are forgotten (out of combat, where they're read again).
ns.On("TRAIT_CONFIG_UPDATED", function()
	lengths = {}
end)

for _, event in ipairs({ "SPELLS_CHANGED", "COOLDOWN_VIEWER_DATA_LOADED", "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED" }) do
	ns.On(event, QueueRefresh)
end

ns.On("ADDON_LOADED", function(name)
	if name == "Blizzard_CooldownViewer" then QueueRefresh() end
end)

if EventRegistry and EventRegistry.RegisterCallback then
	EventRegistry:RegisterCallback("CooldownViewerSettings.OnDataChanged", QueueRefresh, Cooldowns)
end

ns.Listen("DB_READY", QueueRefresh)
-- Only what the spell list reads: CTX on or off, the cooldown options, or a whole new profile (nil).
ns.Listen("SETTINGS_CHANGED", function(what)
	if what == nil or what == "cooldowns" or what == "enabled" then QueueRefresh() end
end)
ns.Listen("TRIGGERS_CHANGED", QueueRefresh)
ns.Listen("GAME_SETTING_CHANGED", function(cvar)
	if cvar == "cooldownViewerEnabled" then QueueRefresh() end
end)
