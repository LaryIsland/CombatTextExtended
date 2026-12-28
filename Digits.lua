local addonName, ns = ...

-- The digits fonts (design document 2.6, 4.3; Tools/digits_font.py makes them). Addons can show a line of the combat
-- log but not read or cut it. In these fonts only its numbers show: the hit's alone, or with what was blocked, resisted,
-- absorbed or overkill. Two more show nothing of use, but say something of a line by how it's laid out: the marks
-- whether it's a crit's or a heal's that did nothing, and in English how many second amounts it has; the names fonts
-- how much room a number in the enemy's name takes. One set fits English and one every other language, and both come in
-- each font the numbers can be in.
--   ns.Digits.FITS                   whether this client's combat log can be shown this way
--   ns.Digits.FACES                  the fonts the numbers can be in: { value (profile.outgoingFont), text, folder }
--   ns.Digits.FONT, ns.Digits.MORE   stand for these fonts where Areas.lua takes a font file: one number, or all
--   ns.Digits.SINGLE, ns.Digits.SEVERAL  with brackets, which is only right for lines with one second amount, or with
--                                    more of them that aren't a crit's or a glancing blow's (English only)
--   ns.Digits.Is(path)               whether it's one of those
--   ns.Digits.For(def, more)         the one an event type shows a line in, nil when it shows none. more: from Marks
--   ns.Digits.ALWAYS_MORE            whether damage only fits MORE, whatever the player picked
--   ns.Digits.File(path, outline, pixels)  the font file for a text of that size on the screen
--   ns.Digits.Works(fontString, height)  whether a text in one of them really shows as it should
--   ns.Digits.Load()                 gets the game to load those needed
--   ns.Digits.Marks(text)            whether a combat log line is a crit's, whether its number is 0, and the font that
--                                    suits its second amounts
--   ns.Digits.NameWidth(text, event, path)  the room a number in its enemy's name takes, in text heights, nil for none.
--                                    path: the font it shows in, as "Ab" takes some too in those with brackets
--   ns.Digits.Line(event, enemy, crit)  a line as the game words it, with SAMPLE for its number

local Digits = {}
ns.Digits = Digits

local locale = GetLocale()
-- The Italian client's combat log is in English.
local ENGLISH = locale == "enUS" or locale == "enGB" or locale == "itIT"
Digits.FITS = true
Digits.FONT, Digits.MORE = "ctx:digits", "ctx:digits more"
Digits.SINGLE, Digits.SEVERAL = "ctx:digits single", "ctx:digits several"
-- Korean has the damage itself in brackets, which is what the fonts for one number hide.
Digits.ALWAYS_MORE = (TEXT_MODE_A_STRING_VALUE_SCHOOL or ""):sub(1, 1) == "("

local FOLDER = "Interface\\AddOns\\" .. addonName .. "\\Fonts\\"
Digits.FACES = {
	{ value = "friz", text = "Friz Quadrata", folder = FOLDER .. "Friz\\" },
	{ value = "cabin", text = "Cabin", folder = FOLDER .. "Cabin\\" },
}
local LANGUAGE = ENGLISH and "" or "other"
local PREFIXES = {
	[Digits.FONT] = LANGUAGE, [Digits.MORE] = LANGUAGE .. "more",
	[Digits.SINGLE] = "single", [Digits.SEVERAL] = "several",
}

-- What a file hides only comes to exactly nothing at some text sizes, which are twice as big with a thick outline: the
-- file (named after its smallest size with one), and the sizes in pixels the next one takes over at, without a thick
-- outline and with one.
local FILES = {
	{ "digits7", 6, 12.5 }, { "digits12", 11, 22.5 }, { "digits22", 21, 42.5 }, { "digits42", 41, 82.5 },
	{ "digits82", 78, 155 }, { "digits152", 125, 302 }, { "digits301", math.huge, math.huge },
}

-- The folder of the font the player picked.
local function Folder()
	local picked = ns.profile and ns.profile.outgoingFont
	for _, face in ipairs(Digits.FACES) do
		if face.value == picked then return face.folder end
	end
	return Digits.FACES[1].folder
end

function Digits.Is(path)
	return PREFIXES[path] ~= nil
end

local function WantsMore()
	return Digits.ALWAYS_MORE or ns.profile ~= nil and ns.profile.secondAmounts == true
end

function Digits.For(def, more)
	if not (Digits.FITS and def.digits) then return nil end
	if not (def.secondAmounts and WantsMore()) then return Digits.FONT end
	return ENGLISH and (more or Digits.SINGLE) or Digits.MORE
end

local function PathOf(path, file)
	return Folder() .. PREFIXES[path] .. file[1] .. ".ttf"
end

function Digits.File(path, outline, pixels)
	local limit = outline == "THICKOUTLINE" and 3 or 2
	for _, file in ipairs(FILES) do
		if pixels < file[limit] then return PathOf(path, file) end
	end
end

-- Until the game has loaded a font, a text in it keeps its last one, which would show the whole line. In a digits font
-- these letters take no room.
function Digits.Works(fontString, height)
	fontString:SetText("")
	fontString:SetText("MMMM1")
	local width = fontString:GetUnboundedStringWidth()
	return not ns.IsSecret(width) and width > 0 and width < 2 * height
end

-- The game's wording ---------------------------------------------------------------------------------------------------

Digits.SAMPLE = "523"

local function InBrackets(name)
	return "[" .. name .. "]"
end

-- As Blizzard's Blizzard_CombatLogProcessor.lua puts a line together, under CTX's own filter.
function Digits.Line(event, enemy, crit)
	local swing = event == "SWING_DAMAGE"
	local school = STRING_SCHOOL_PHYSICAL
	local result = crit and _G["TEXT_MODE_A_STRING_RESULT_CRITICAL" .. (swing and "" or "_SPELL")] or ""
	local text = _G["ACTION_" .. event .. "_FULL_TEXT"]:format(InBrackets(TEXT_MODE_A_STRING_POSSESSIVE:format("A B")),
		InBrackets("C"), "", InBrackets(enemy), TEXT_MODE_A_STRING_VALUE_SCHOOL:format(Digits.SAMPLE, school), result,
		school, "", Digits.SAMPLE, "", "")
	return (text:gsub(" [ ]+", " "):gsub(" ([.,])", "%1"))
end

-- Loading ------------------------------------------------------------------------------------------------------------
-- The game loads a font in the background once a text uses it, and maybe only one that's drawn. So each has a text on
-- the screen, too faint to see, which is given its font and words again every second until they fit. That can take a
-- while: nothing is drawn while the interface is hidden.

local SIZE = 24 -- a pixel each; the marks and `names` fit 13 to 37
local CRIT, ZERO = "(Critical)", " 0 "
local SECOND, GLANCING = 6 * SIZE, 3 * SIZE -- what `signs` makes of each second amount, and of a glancing blow
-- The combat log events with a number.
local EVENTS = {
	"SWING_DAMAGE", "RANGE_DAMAGE", "SPELL_DAMAGE", "SPELL_PERIODIC_DAMAGE", "DAMAGE_SHIELD", "SPELL_HEAL",
	"SPELL_PERIODIC_HEAL",
}

local frame, critWidth, zeroWidth
local MeasureNames
-- By folder, those of the texts Digits.Load asks for its fonts with that are used again: One, More, Names, Bracketed.
local sets = {}
-- Font files not loaded yet: { text, font, path, size, use }, and how many were asked for. use: "marks", "names", or
-- "sample" for one CheckWording needs.
local waiting, asked = {}, 0
local checked = ENGLISH

-- Keeps SIZE in pixels, which the marks and the names' room are measured in.
local function ScaleFrame()
	if frame then frame:SetScale(768 / select(2, GetPhysicalScreenSize())) end
end
ns.On("DISPLAY_SIZE_CHANGED", ScaleFrame)

local function AddText(path, use, size)
	asked = asked + 1
	local font = ns.NewFont("Digits" .. asked)
	font:CopyFontObject(CombatTextFont)
	local text = frame:CreateFontString()
	text:SetPoint("TOPLEFT")
	waiting[#waiting + 1] = { text = text, font = font, path = path, size = size or SIZE, use = use }
	return text
end

-- Outside English the wording is the game's own, which this hasn't been seen with, so lines made of it have to come out
-- as their number alone and with the right marks. Otherwise lines are matched with hits (OutgoingMatched.lua).
local function CheckWording()
	local _, set = next(sets)
	for _, event in ipairs(EVENTS) do
		local sample = Digits.ALWAYS_MORE and event:find("DAMAGE") and set.More or set.One
		sample:SetText(Digits.SAMPLE .. " ") -- Korean lines end in a space, which takes room there and nowhere else
		local alone = sample:GetWidth()
		for _, crit in ipairs({ false, true }) do
			local text = Digits.Line(event, "Yeti", crit)
			sample:SetText(text)
			local marked, zero = Digits.Marks(text)
			if math.abs(sample:GetWidth() - alone) > SIZE / 2 or marked ~= crit or zero then return false end
		end
	end
	return true
end

local function Try()
	for i = #waiting, 1, -1 do
		local each = waiting[i]
		each.font:SetFont(each.path, each.size, "")
		each.text:SetFontObject(CombatTextFont) -- a text ignores a font it already has
		each.text:SetFontObject(each.font)
		local works
		if each.use == "marks" then
			each.text:SetText(CRIT)
			local crit = each.text:GetWidth()
			each.text:SetText(ZERO)
			local zero = each.text:GetWidth()
			works = zero > 20 * SIZE and crit > zero
			if works then critWidth, zeroWidth = crit, zero end
		else
			works = Digits.Works(each.text, each.size)
			if works and each.use == "names" then
				MeasureNames(each.text)
			elseif works and (checked or each.use ~= "sample") then
				each.text:Hide()
			end
		end
		if works then table.remove(waiting, i) end
	end
	if waiting[1] then
		C_Timer.After(1, Try)
	elseif not checked then
		checked = true
		local ran, fits = pcall(CheckWording)
		for _, set in pairs(sets) do
			set.One:Hide()
			if set.More then set.More:Hide() end
		end
		if not (ran and fits) then
			Digits.FITS = false
			ns.Changed("digits")
		end
	end
end

-- Asks for every size of one kind of font. Returns the text whose font suits SIZE.
local function AddSizes(path)
	local sample
	local suits = Digits.File(path, "", SIZE)
	for _, file in ipairs(FILES) do
		local name = PathOf(path, file)
		local text = AddText(name, name == suits and "sample" or nil, math.min(SIZE, file[2] - 1))
		if name == suits then sample = text end
	end
	return sample
end

function Digits.Load()
	local idle = waiting[1] == nil
	if not frame then
		frame = CreateFrame("Frame", nil, UIParent)
		frame:SetSize(1, 1)
		frame:SetPoint("TOPLEFT")
		frame:SetIgnoreParentScale(true)
		ScaleFrame()
		frame:SetAlpha(0.01)
		frame.Marks = AddText(FOLDER .. (ENGLISH and "signs" or "othermarks") .. ".ttf", "marks")
	end
	local folder = Folder()
	local set = sets[folder]
	if not set then
		set = { One = AddSizes(Digits.FONT), Names = AddText(folder .. "names.ttf", "names") }
		sets[folder] = set
	end
	if WantsMore() and not set.More then
		set.More = AddSizes(Digits.MORE)
		if ENGLISH then
			AddSizes(Digits.SINGLE)
			AddSizes(Digits.SEVERAL)
			set.Bracketed = AddText(folder .. "bracketnames.ttf", "names")
		end
	end
	if idle and waiting[1] then Try() end
end

-- GetStringWidth and GetUnboundedStringWidth don't work on hidden text, but GetWidth on a text with no width set does
-- (Blizzard's FriendsListTemplates.lua).
function Digits.Marks(text)
	if not critWidth then return false, false, Digits.MORE end
	frame.Marks:SetText(text)
	local width = frame.Marks:GetWidth()
	if ns.IsSecret(width) then return false, false, Digits.MORE end
	local crit = width > (critWidth + zeroWidth) / 2
	if crit then width = width - critWidth end
	local seconds = math.floor(width / SECOND + 0.25)
	local glancing = width - seconds * SECOND > GLANCING / 2
	local more = seconds == 1 and Digits.SINGLE or seconds > 1 and not (crit or glancing) and Digits.SEVERAL or Digits.MORE
	return crit, width > zeroWidth - SIZE, more
end

-- Numbers in names ----------------------------------------------------------------------------------------------------
-- A number in an enemy's name is hidden, but takes up room, which moves the damage's number. How many lines a text wraps
-- to can be read. In `names`, "] " is as wide as JUMP below and only digits and "," have any other width, so a line
-- that's given room for the jumps before its damage and a little more takes one line longer when the name's digits need
-- more than that little. Halving finds how much they need. `bracketnames` is for lines with second amounts in brackets,
-- where the "Ab" of "Absorbed" is wide, and so is a name's.

local JUMP = 40 * SIZE
local MOST = 6 * SIZE -- about ten digits

-- For the text in each of those fonts, by event: what's put before and after its line to give it the jumps this takes,
-- how many of them come before its damage, and the room it takes besides the name's digits. None for one whose damage
-- comes before the name, or with no space after the name, as in Chinese and Korean.
local forms = {}

local function Fits(names, form, room)
	names:SetWidth(form.jumps * JUMP + room)
	local lines = names:GetNumLines()
	return ns.IsSecret(lines) or lines <= 2
end

-- The least room the name in a line fits in.
local function Room(names, form, text, low)
	names:SetText(form.before .. text .. form.after)
	if Fits(names, form, low) then return low end
	local high = MOST
	while high - low > 1 do
		local middle = math.floor((low + high) / 2)
		if Fits(names, form, middle) then high = middle else low = middle end
	end
	return high
end

-- The damage has to come after two jumps at least, with one fewer after it.
local function NewForm(names, event)
	local line = Digits.Line(event, "Yeti")
	-- As the game draws it: Russian has "|3-1([Yeti])" for a name in one of its cases.
	local drawn = line:gsub("|3%-%d+(%b())", function(name) return name:sub(2, -2) end)
	local name, number = drawn:find("[Yeti] ", 1, true), drawn:find(Digits.SAMPLE, 1, true)
	if not (name and number and name < number) then return nil end
	local _, before = drawn:sub(1, number):gsub("%] ", "")
	local _, after = drawn:sub(number):gsub("%] ", "")
	local added = math.max(2 - before, 0)
	local jumps = before + added
	local missing = jumps - 1 - after
	-- Where a line could break between the name and its damage, digits as wide as MOST keep the next one full.
	local breaks = drawn:sub(name + #"[Yeti] ", number):find("] ", 1, true)
	local form = {
		before = ("] "):rep(added), jumps = jumps,
		after = (missing > 0 and (" ]"):rep(missing) .. " ." or "") .. (breaks and " " .. ("0"):rep(12) or ""),
	}
	form.spare = Room(names, form, line, 0)
	-- Names are only measured if a made-up one comes out right.
	local width = Room(names, form, Digits.Line(event, "Yeti 6000"), 0) - form.spare
	return width > 2 * SIZE and width < 3 * SIZE and form or nil
end

MeasureNames = function(names)
	forms[names] = {}
	for _, event in ipairs(EVENTS) do
		local ran, form = pcall(NewForm, names, event)
		forms[names][event] = ran and form or nil
	end
end

function Digits.NameWidth(text, event, path)
	local set = sets[Folder()]
	local names = set and ((path == Digits.SINGLE or path == Digits.SEVERAL) and set.Bracketed or set.Names)
	local form = names and forms[names] and forms[names][event]
	if not form then return nil end
	local width = Room(names, form, text, form.spare + 2) - form.spare
	return width > 2 and width / SIZE or nil
end
