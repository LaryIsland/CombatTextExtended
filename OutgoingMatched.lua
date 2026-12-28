local _, ns = ...

-- Outgoing text for languages the digits fonts don't fit (design document 4.3). UNIT_COMBAT gives a hit's amount
-- (hidden, but it can be shown), school, crit and miss, but not whose it was. So each of the player's combat log lines
-- is matched with its hit by the order the two arrive in, as measured in game (2.13).
--   ns.Outgoing.Matched.OnLine(line)   one of the player's lines (Outgoing.LINES) that has a hit or heal, nil for one of
--                                      an unknown colour
--   ns.Outgoing.Matched.OnHit(...)     UNIT_COMBAT
--   ns.Outgoing.Matched.EndFrame()     nothing more comes this frame
--   ns.Outgoing.Matched.Forget()       outgoing text is off

local Matched = {}
ns.Outgoing.Matched = Matched

local PHYSICAL = 1
local SWING_WAIT = 2.5 -- a swing's hit lands up to 2.4 s after its line

local MISSES = ns.Outgoing.MISSES
-- These can also come as a WOUND with the word as its flag, whether or not any damage got through.
local REDUCED = { ABSORB = true, BLOCK = true, RESIST = true }

local nextLine -- the line whose hit comes next, dropped if anything else does
local swings = {} -- swings still waiting for their hit, oldest first: { line, time }
-- The last hit. It's `open` until something else arrives or the frame ends: UNIT_COMBAT sends a hit again for each unit
-- ID its enemy has, and a tick's line comes after its hit.
local hit = { units = {} }

local function Show(line, amount)
	local miss = line.hit == "miss" and (hit.action == "WOUND" and hit.flag or hit.action) or nil
	local colors = COMBATLOG_DEFAULT_COLORS and COMBATLOG_DEFAULT_COLORS.schoolColoring
	ns.Outgoing.Show(line, amount, miss, not miss and hit.flag == "CRITICAL", colors and colors[hit.school])
end

-- Whether the last hit can be a line's. Only the line says whether anything got through an absorb, block or resist.
local function Fits(line)
	if line.hit == "damage" then return hit.action == "WOUND" end
	return MISSES[hit.action] or (hit.action == "WOUND" and REDUCED[hit.flag]) or false
end

-- Swings stop waiting after SWING_WAIT, and never wait in a group: their hits come too late to be told by their place,
-- and the game doesn't say whose hits are whose.
local function DropSwings()
	if IsInGroup() then
		table.wipe(swings)
		return
	end
	local oldest = GetTime() - SWING_WAIT
	while swings[1] and swings[1].time < oldest do table.remove(swings, 1) end
end

-- Closes the last hit. If no ability or tick had it, it's the oldest waiting swing's with the same outcome.
local function Settle()
	if not hit.open then return end
	hit.open = false
	if hit.taken or not hit.onTarget or hit.school ~= PHYSICAL then return end
	DropSwings()
	for i, swing in ipairs(swings) do
		if Fits(swing.line) then
			table.remove(swings, i)
			Show(swing.line, hit.targetAmount)
			return
		end
	end
end

function Matched.OnLine(line)
	local at = line and line.at
	if at == "before" and hit.open and not hit.taken and Fits(line) then
		hit.taken = true
		Show(line, hit.amount)
	end
	Settle()
	nextLine = at == "after" and line or nil
	if at == "late" then
		swings[#swings + 1] = { line = line, time = GetTime() }
		DropSwings()
	end
end

function Matched.OnHit(unit, action, flag, amount, school)
	if ns.IsSecret(unit) or ns.IsSecret(action) then return end
	flag, school = ns.Readable(flag), ns.Readable(school)
	local onEnemy, onTarget = UnitCanAttack("player", unit), unit == "target"
	local copy = onEnemy and hit.open and not hit.units[unit]
		and hit.action == action and hit.flag == flag and hit.school == school
	if not copy then
		Settle()
		local line = nextLine
		nextLine = nil
		if not onEnemy or not (action == "WOUND" or MISSES[action]) then return end
		table.wipe(hit.units)
		hit.action, hit.flag, hit.school = action, flag, school
		hit.open, hit.taken, hit.onTarget = true, false, false
		if line and Fits(line) then
			hit.taken = true
			Show(line, amount)
		end
	end
	-- Two enemies' hits can look like copies of one, so a tick takes the last amount and a swing the target's.
	hit.units[unit] = true
	hit.amount = amount
	if onTarget then hit.onTarget, hit.targetAmount = true, amount end
end

function Matched.EndFrame()
	Settle()
	nextLine = nil
end

function Matched.Forget()
	hit.open, nextLine = false, nil
	table.wipe(swings)
end
