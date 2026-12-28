local addonName, ns = ...
local L = ns.L

-- Loot, money, currency, experience and skill ups (design document 3, 4.8). Blizzard has no combat text for these, so
-- they're read from the chat messages it prints, matched against the game's own global strings (so they follow the
-- client's language), as MSBT does. Chat text can be secret (CHAT_MSG_SKILL in instances, for one); a secret message is
-- skipped before any string function touches it. Monster emotes, the player's interrupted casts and their weapons'
-- buffs are at the end.
--
-- Values given to the router (template codes, Notes/Architecture.md):
--   LOOT        e item link, a amount, t total in bags after this (only when over 1)
--   MONEY       e the money text as the game wrote it
--   CURRENCY    e currency link, a amount, t total (as the currency info says)
--   EXPERIENCE  a amount, n who died (when named)
--   SKILL       s skill name, a new rank
--   MONSTER_EMOTE  e the emote
--   INTERRUPTED    s the player's spell, n who interrupted it (when named)
--   WEAPON_BUFF, WEAPON_BUFF_END  s the buff, e the weapon's link

local POOR = Enum and Enum.ItemQuality and Enum.ItemQuality.Poor or 0
local QUEST_ITEM = Enum and Enum.ItemClass and Enum.ItemClass.Questitem or 12

-- Turning global strings into patterns ------------------------------------------------------------------------------------

local MAGIC = "[%^%$%(%)%.%[%]%*%+%-%?]"

-- "You receive loot: %sx%d" -> "^You receive loot: (.+)x(%d+)", with which argument each capture is (positional forms
-- like %1$s can reorder them in other languages).
local function BuildPattern(format)
	local parts, order, count, i = { "^" }, {}, 0, 1
	while i <= #format do
		local c = format:sub(i, i)
		if c == "%" then
			local position, conversion, after = format:match("^%%(%d*)%$?([sd])()", i)
			if conversion then
				count = count + 1
				order[count] = tonumber(position) or count
				parts[#parts + 1] = conversion == "s" and "(.+)" or "(%d+)"
				i = after
			else
				parts[#parts + 1] = "%%"
				i = i + (format:sub(i + 1, i + 1) == "%" and 2 or 1)
			end
		else
			parts[#parts + 1] = c:find(MAGIC) and ("%" .. c) or c
			i = i + 1
		end
	end
	return table.concat(parts), order, count
end

-- Per chat event: the type it shows as, and each global string with the meaning of its arguments in order.
local SOURCES = {
	CHAT_MSG_LOOT = { type = "LOOT", strings = {
		LOOT_ITEM_SELF = { "link" },
		LOOT_ITEM_SELF_MULTIPLE = { "link", "count" },
		LOOT_ITEM_PUSHED_SELF = { "link" },
		LOOT_ITEM_PUSHED_SELF_MULTIPLE = { "link", "count" },
		LOOT_ITEM_CREATED_SELF = { "link" },
		LOOT_ITEM_CREATED_SELF_MULTIPLE = { "link", "count" },
	} },
	CHAT_MSG_MONEY = { type = "MONEY", strings = {
		YOU_LOOT_MONEY = { "money" },
		YOU_LOOT_MONEY_GUILD = { "money", "deposit" },
		YOU_LOOT_MONEY_MOD = { "money", "bonus" },
		LOOT_MONEY_SPLIT = { "money" },
		LOOT_MONEY_SPLIT_GUILD = { "money", "deposit" },
		LOOT_MONEY_SPLIT_MOD = { "money", "bonus" },
	} },
	CHAT_MSG_CURRENCY = { type = "CURRENCY", strings = {
		CURRENCY_GAINED = { "link" },
		CURRENCY_GAINED_MULTIPLE = { "link", "count" },
		CURRENCY_GAINED_MULTIPLE_BONUS = { "link", "count" },
	} },
	CHAT_MSG_COMBAT_XP_GAIN = { type = "EXPERIENCE", strings = {
		COMBATLOG_XPGAIN_FIRSTPERSON = { "name", "amount" },
		COMBATLOG_XPGAIN_FIRSTPERSON_GROUP = { "name", "amount", "bonus" },
		COMBATLOG_XPGAIN_FIRSTPERSON_RAID = { "name", "amount", "penalty" },
		COMBATLOG_XPGAIN_FIRSTPERSON_UNNAMED = { "amount" },
		COMBATLOG_XPGAIN_FIRSTPERSON_UNNAMED_GROUP = { "amount", "bonus" },
		COMBATLOG_XPGAIN_FIRSTPERSON_UNNAMED_RAID = { "amount", "penalty" },
	} },
	CHAT_MSG_SKILL = { type = "SKILL", strings = {
		SKILL_RANK_UP = { "skill", "rank" },
	} },
}

-- Built on first use, when the game's strings are certainly loaded. Most specific first (the most fixed text, then
-- the fewest captures), so "You receive loot: %s" never takes a "...x%d" line.
local patterns = {}
local function Patterns(event)
	local list = patterns[event]
	if list then return list end
	list = {}
	for globalName, fields in pairs(SOURCES[event].strings) do
		local format = _G[globalName]
		if type(format) == "string" and format ~= "" then
			local pattern, order, count = BuildPattern(format)
			local fixed = #(format:gsub("%%%d*%$?[sd]", ""))
			list[#list + 1] = { pattern = pattern, order = order, count = count, fields = fields, fixed = fixed }
		end
	end
	table.sort(list, function(a, b)
		if a.fixed ~= b.fixed then return a.fixed > b.fixed end
		return a.count < b.count
	end)
	patterns[event] = list
	return list
end

-- The message's arguments by meaning ({ link = ..., count = ... }), or nil when no string matches.
local function Parse(event, text)
	for _, entry in ipairs(Patterns(event)) do
		local captures = { text:match(entry.pattern) }
		if captures[1] ~= nil then
			local args = {}
			for k = 1, entry.count do
				local field = entry.fields[entry.order[k]]
				if field then args[field] = captures[k] end
			end
			return args
		end
	end
	return nil
end

-- Showing ------------------------------------------------------------------------------------------------------------------

-- Just the link out of a captured argument, so a full stop or other text another language puts after it is left out.
local function LinkOf(text)
	if type(text) ~= "string" then return nil end
	return text:match("|c.-|h|r") or text:match("|H.-|h.-|h") or text
end

local function Show(typeKey, values, icon)
	ns.Router.Show(typeKey, values, { icon = icon })
end

-- Poor items are left out, unless they're quest items.
local function ShowItem(link, count, total)
	local _, _, quality, _, _, _, _, _, _, icon, _, classID = C_Item.GetItemInfo(link)
	if quality == nil then
		local _, _, _, _, instantIcon, instantClass = C_Item.GetItemInfoInstant(link)
		icon, classID = icon or instantIcon, classID or instantClass
	end
	if quality == POOR and classID ~= QUEST_ITEM then return end
	-- A total of 1 says nothing; without it the template drops "(%t)" with its brackets (Format).
	Show("LOOT", { e = link, a = count, t = total > 1 and total or nil }, icon)
end

local function Loot(args)
	local link = LinkOf(args.link)
	if type(link) ~= "string" then return end
	local count = tonumber(args.count) or 1
	-- Counted now: the bags may change again before an uncached item's data arrives.
	local total = (C_Item.GetItemCount(link) or 0) + count
	local quality = select(3, C_Item.GetItemInfo(link))
	if quality == nil and Item and Item.CreateFromItemLink then
		local item = Item:CreateFromItemLink(link)
		if not item:IsItemEmpty() then
			item:ContinueOnItemLoad(function()
				ns.SafeCall("CHAT_MSG_LOOT", ShowItem, link, count, total)
			end)
			return
		end
	end
	ShowItem(link, count, total)
end

local function Money(args)
	if type(args.money) ~= "string" then return end
	Show("MONEY", { e = args.money })
end

local function Currency(args)
	local link = LinkOf(args.link)
	if type(link) ~= "string" then return end
	local values = { e = link, a = tonumber(args.count) or 1 }
	local info = C_CurrencyInfo and C_CurrencyInfo.GetCurrencyInfoFromLink and C_CurrencyInfo.GetCurrencyInfoFromLink(link)
	local icon
	if type(info) == "table" then
		values.t = ns.Readable(info.quantity)
		icon = ns.Readable(info.iconFileID)
	end
	Show("CURRENCY", values, icon)
end

local function Experience(args)
	local amount = tonumber(args.amount)
	if not amount then return end
	Show("EXPERIENCE", { a = amount, n = args.name })
end

local function Skill(args)
	if type(args.skill) ~= "string" then return end
	Show("SKILL", { s = args.skill, a = tonumber(args.rank) })
end

local HANDLERS = {
	CHAT_MSG_LOOT = Loot,
	CHAT_MSG_MONEY = Money,
	CHAT_MSG_CURRENCY = Currency,
	CHAT_MSG_COMBAT_XP_GAIN = Experience,
	CHAT_MSG_SKILL = Skill,
}

-- Skips the parsing when CTX is off or the type is (the router would drop the line anyway).
local function TypeOn(typeKey)
	local profile = ns.profile
	if not profile or profile.enabled == false then return false end
	local settings = ns.Router.TypeSettings(typeKey)
	return not (settings and settings.enabled == false)
end

for event, handler in pairs(HANDLERS) do
	local typeKey = SOURCES[event].type
	ns.On(event, function(text)
		if ns.IsSecret(text) or type(text) ~= "string" then return end
		if not TypeOn(typeKey) then return end
		local args = Parse(event, text)
		if args then handler(args) end
	end)
end

-- An emote has %s where its creature's name goes.
ns.On("CHAT_MSG_MONSTER_EMOTE", function(text, name)
	if ns.IsSecret(text) or ns.IsSecret(name) or type(text) ~= "string" then return end
	Show("MONSTER_EMOTE", { e = (text:gsub("%%s", function() return name end)) })
end)

-- The player's cast or channel, stopped by someone: `by` is their GUID. Moving or cancelling has none. The game can send
-- one interrupt more than once.
local lastInterrupt = 0
local function OnStopped(_, _, spellID, by)
	if not by or ns.IsSecret(by) or by == "" or by == ns.Readable(UnitGUID("player")) then return end
	if GetTime() - lastInterrupt < 0.5 then return end
	local name = C_Spell.GetSpellName(spellID)
	if not ns.Present(name) then return end
	lastInterrupt = GetTime()
	Show("INTERRUPTED", { s = name, n = UnitNameFromGUID(by) }, C_Spell.GetSpellTexture(spellID))
end
ns.OnUnit("UNIT_SPELLCAST_INTERRUPTED", "player", OnStopped)
ns.OnUnit("UNIT_SPELLCAST_CHANNEL_STOP", "player", OnStopped)

-- Weapon buffs --------------------------------------------------------------------------------------------------------
-- Temporary enchants on the player's weapons: poisons, stones, oils, imbues, lures. The game says when they've changed
-- but not how, so each weapon's are compared with the last look. Another weapon in the slot, and whatever comes in with
-- a loading screen, only sets what's there.

local timePatterns

-- For the time after a buff's name in a tooltip, "%s (%d min)" and the like, and what comes after it. Where the game
-- writes a plural, "%s (%d |4hour:hours;)", also with each of its words, as the tooltip may have it worked out.
local function TimePatterns()
	if timePatterns then return timePatterns end
	timePatterns = {}
	local function Add(format)
		timePatterns[#timePatterns + 1] = BuildPattern(format) .. "(.*)$"
	end
	for _, unit in ipairs({ "DAYS", "HOURS", "MIN", "SEC" }) do
		local format = _G["ITEM_ENCHANT_TIME_LEFT_" .. unit]
		Add(format)
		for word in (format:match("|4(.-);") or ""):gmatch("[^:]+") do
			Add((format:gsub("|4.-;", word)))
		end
	end
	return timePatterns
end

-- The game's functions don't name these buffs; only the weapon's tooltip does: "Instant Poison VI (30 min)", maybe with
-- the charges left in more brackets.
local function BuffName(inventorySlot, taken)
	local data = C_TooltipInfo.GetInventoryItem("player", inventorySlot)
	for _, line in ipairs(data and data.lines or {}) do
		local text = ns.Readable(line.leftText)
		for _, pattern in ipairs(TimePatterns()) do
			local name, _, rest = (text or ""):match(pattern)
			if name and (rest == "" or rest:find("^ ?%(")) and not tContains(taken, name) then return name end
		end
	end
	return false
end

local weapons = {} -- by slot: the weapon's GUID, and its buffs' names (false if none was found) and icons by enchant ID
local showFrom = math.huge -- the time changes show from

local function CheckWeapon(slot)
	local inventorySlot = INVSLOT_MAINHAND + slot
	local location = ItemLocation:CreateFromEquipmentSlot(inventorySlot)
	local last = weapons[slot]
	local now = { item = C_Item.DoesItemExist(location) and C_Item.GetItemGUID(location), names = {}, icons = {} }
	weapons[slot] = now
	if last and last.item ~= now.item then last = nil end
	for _, enchant in pairs(C_Item.GetWeaponEnchantInfo(slot)) do
		local id, icon = enchant.enchantID, enchant.enchantIconID
		if enchant.hasEnchant and enchant.enchantType ~= Enum.ItemEnchantType.Permanent then
			now.names[id] = last and last.names[id] or false
			now.icons[id] = icon ~= 0 and icon or GetInventoryItemTexture("player", inventorySlot)
		end
	end

	local function ShowBuff(typeKey, from, id)
		if GetTime() < showFrom then return end
		local values = { s = from.names[id] or L.TYPE_WEAPON_BUFF, e = GetInventoryItemLink("player", inventorySlot) }
		Show(typeKey, values, from.icons[id])
	end
	local gained = false
	for id, name in pairs(now.names) do
		now.names[id] = name or BuffName(inventorySlot, now.names)
		if last and last.names[id] == nil then
			gained = true
			ShowBuff("WEAPON_BUFF", now, id)
		end
	end
	-- One put on over another says enough by itself.
	if gained or not last then return end
	for id in pairs(last.names) do
		if now.names[id] == nil then ShowBuff("WEAPON_BUFF_END", last, id) end
	end
end

local function CheckWeapons()
	for _, slot in pairs(Enum.WeaponSlot) do CheckWeapon(slot) end
end
ns.On("WEAPON_ENCHANT_CHANGED", CheckWeapons)
ns.On("WEAPON_SLOT_CHANGED", CheckWeapons)
ns.On("LOADING_SCREEN_ENABLED", function() showFrom = math.huge end)
ns.On("LOADING_SCREEN_DISABLED", function()
	showFrom = GetTime() + 3
	CheckWeapons()
end)
