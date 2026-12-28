local addonName, ns = ...

-- The languages probe (/ctx probe languages, design document 4.3 and 5), for development only like Probe.lua. The fonts
-- for other languages can only be seen at work on a client in each, so this shows what such a client's lines
-- (LanguageLines.lua) look like in them on any: the numbers in each row should be those at its left, and stand at the
-- grey lines. It also measures more lines, each of which should be as wide as Tools/digits_font.py's checks have it.
-- Rows are in the font picked in the options, and every font is measured. What it finds is in the window and
-- ns.global.languages.

ns.LanguageProbe = {}
local Probe = ns.LanguageProbe

local FOLDER = "Interface\\AddOns\\" .. addonName .. "\\Fonts\\"
local LOADED = 24 -- pixels, the size every font is first asked for at
local WAIT = 40   -- seconds the fonts get to load
local CLOSE = 1.5 -- pixels a line's width may be out

-- The columns a line's widths are in in LanguageLines.lua: these in each font, then the marks.
local MEASURED = {}
for _, face in ipairs(ns.Digits.FACES) do
	local folder = face.folder:sub(#FOLDER + 1)
	for _, each in ipairs({ { "", "digits42", 24, "" }, { "more", "digits42", 24, "" },
		{ "", "digits22", 32, "THICKOUTLINE" }, { "more", "digits22", 32, "THICKOUTLINE" } }) do
		MEASURED[#MEASURED + 1] = { folder = folder, kind = each[1], style = each[2], size = each[3], outline = each[4] }
	end
end
MEASURED[#MEASURED + 1] = { folder = "", kind = "", style = "marks", size = 24, outline = "" } -- English's are `signs`
-- How each is measured: as the layout's rules were found, and as Digits.lua has to for the combat log's own lines, from
-- a text with no width of its own.
local WAYS = { "GetUnboundedStringWidth", "GetWidth" }

-- The window's columns.
local TEXT, ROW = 17, 21
local LABEL, READS, TOP, LEFT = 150, 170, 126, 16
local COLUMNS = {
	{ title = "One number", kind = "", align = "CENTER", width = 90 },
	{ title = "All, left", kind = "more", align = "LEFT", width = 190 },
	{ title = "All, centre", kind = "more", align = "CENTER", width = 190 },
	{ title = "All, right", kind = "more", align = "RIGHT", width = 190 },
}

local window, measure
local fonts, samples = {}, {} -- by file, size and outline; a text for each, to see whether it has loaded
local drawn = {}              -- the window's texts in the digits fonts: { text, font, words }
local measured = {}           -- by way, the text whose width is read

local function Font(file, size, outline)
	local key = file .. " " .. size .. outline
	if not fonts[key] then
		local font = ns.NewFont("Languages" .. key:gsub("%W", ""))
		font:CopyFontObject(CombatTextFont)
		font:SetTextColor(1, 1, 0)
		fonts[key] = { font = font, file = file, path = FOLDER .. file .. ".ttf", size = size, outline = outline }
	end
	return fonts[key]
end

-- As in Digits.lua: a text isn't drawn again by itself once its font has loaded, and ignores a font it already has.
local function Write(text, font, words)
	font.font:SetFont(font.path, font.size, font.outline)
	text:SetFontObject(CombatTextFont)
	text:SetFontObject(font.font)
	text:SetText("")
	text:SetText(words)
end

local function Sample(file, size, outline)
	local font = Font(file, size, outline)
	if samples[font] then return end
	samples[font] = measure:CreateFontString()
	samples[font]:SetPoint("TOPLEFT")
end

local function Loaded(text, font)
	Write(text, font, "(Critical)")
	if font.file:find("marks") or font.file == "signs" then return text:GetWidth() > 20 * font.size end
	return ns.Digits.Works(text, font.size)
end

-- The file the addon uses for a text of a size on the screen, for any language.
local function FileFor(prefix, size, outline)
	local folder, file = ns.Digits.File(ns.Digits.FONT, outline, size):sub(#FOLDER + 1):match("^(.-)(%w+)%.ttf$")
	return folder .. prefix .. file:gsub("^other", "")
end

local function Prefix(entry)
	return entry.language == "enUS" and "" or "other"
end

local function MeasuredFile(prefix, each)
	return prefix == "" and each.style == "marks" and "signs" or each.folder .. prefix .. each.kind .. each.style
end

local function Named(each, way)
	return each.folder .. each.kind .. each.style .. " " .. way
end

local function Label(x, y, width, words, align, font)
	local text = window:CreateFontString(nil, "ARTWORK", font or "GameFontHighlightSmall")
	text:SetPoint("TOPLEFT", x, y)
	text:SetSize(width, ROW)
	text:SetJustifyH(align or "LEFT")
	text:SetWordWrap(false)
	text:SetText(words)
	return text
end

local function BuildWindow()
	window = CreateFrame("Frame", "CombatTextExtendedLanguages", UIParent, "PortraitFrameTemplate")
	window:Hide()
	window:SetFrameStrata("DIALOG")
	window:SetPoint("CENTER")
	window:SetMovable(true)
	window:EnableMouse(true)
	window:RegisterForDrag("LeftButton")
	window:SetScript("OnDragStart", window.StartMoving)
	window:SetScript("OnDragStop", window.StopMovingOrSizing)
	window:SetPortraitToAsset("Interface\\Icons\\INV_Letter_15")
	window:SetTitle("Outgoing Text in every language")
	table.insert(UISpecialFrames, "CombatTextExtendedLanguages")

	-- A unit a pixel, for the measured texts, too faint to see.
	measure = CreateFrame("Frame", nil, window)
	measure:SetSize(1, 1)
	measure:SetPoint("TOPLEFT")
	measure:SetIgnoreParentScale(true)
	measure:SetScale(768 / select(2, GetPhysicalScreenSize()))
	measure:SetAlpha(0.01)

	window.status = Label(70, -36, 700, "Loading the fonts...", "LEFT", "GameFontNormal")
	window.wrong = Label(70, -36 - ROW, 960, "")
	window.wrong:SetHeight(2 * ROW)
	window.wrong:SetWordWrap(true)
	window.wrong:SetJustifyV("TOP")
	local x, starts = LEFT + LABEL + READS, {}
	Label(LEFT + LABEL, 26 - TOP, READS, "Should read")
	for i, column in ipairs(COLUMNS) do
		starts[i] = x
		Label(x, 26 - TOP, column.width, column.title, column.align)
		x = x + column.width + 14
	end

	local pixels = TEXT * window:GetEffectiveScale() * select(2, GetPhysicalScreenSize()) / 768
	local y = -TOP
	for _, entry in ipairs(ns.LanguageLines) do
		entry.label = Label(LEFT, y, LABEL, entry.name)
		for _, row in ipairs(entry.rows) do
			Label(LEFT + LABEL, y, READS, row[2])
			for i, column in ipairs(COLUMNS) do
				-- Korean damage only fits the fonts with all amounts.
				if entry.language ~= "koKR" or column.kind == "more" then
					local brackets = entry.language == "enUS" and column.kind == "more"
					local file = FileFor(brackets and "single" or Prefix(entry) .. column.kind, pixels, "")
					Sample(file, LOADED, "")
					local text = window:CreateFontString(nil, "OVERLAY")
					-- As Areas.lua's lines. With no width of its own the game cuts a line short or wraps it.
					text:SetWidth(ns.Styles.LINE_WIDTH)
					text:SetWordWrap(false)
					text:SetJustifyH(column.align)
					text:SetPoint(column.align, window, "TOPLEFT",
						starts[i] + column.width * ({ LEFT = 0, CENTER = 0.5, RIGHT = 1 })[column.align], y - ROW / 2)
					drawn[#drawn + 1] = { text = text, font = Font(file, TEXT, ""), words = row[1] }
					Write(text, Font(file, TEXT, ""), row[1])
				end
			end
			y = y - ROW
		end
	end
	for i, column in ipairs(COLUMNS) do
		local line = window:CreateTexture(nil, "BACKGROUND", nil, 2)
		line:SetColorTexture(0.6, 0.6, 0.6, 0.6)
		line:SetSize(1, -y - TOP)
		line:SetPoint("TOP", window, "TOPLEFT",
			starts[i] + column.width * ({ LEFT = 0, CENTER = 0.5, RIGHT = 1 })[column.align], -TOP)
	end
	window:SetSize(x + 6, 14 - y)

	for _, prefix in ipairs({ "", "other" }) do
		for _, each in ipairs(MEASURED) do Sample(MeasuredFile(prefix, each), each.size, each.outline) end
	end
	for _, way in ipairs(WAYS) do
		measured[way] = measure:CreateFontString()
		measured[way]:SetPoint("TOPLEFT")
	end
	measured.GetUnboundedStringWidth:SetWidth(ns.Styles.LINE_WIDTH)
	measured.GetUnboundedStringWidth:SetWordWrap(false)
end

-- Measures every line. Returns how many are as wide as they should be in every font, of how many, and how far out each
-- is, by font and way. `tally` takes how many are right, and how far out the others are, in each font and way.
local function Check(entry, tally)
	local result, off = { right = #entry.lines, lines = #entry.lines, out = {} }, {}
	for column, each in ipairs(MEASURED) do
		local file = MeasuredFile(Prefix(entry), each)
		for _, way in ipairs(WAYS) do
			local text, outs = measured[way], {}
			local what = Named(each, way)
			tally[what] = tally[what] or { right = 0, wrong = {} }
			Write(text, Font(file, each.size, each.outline), "")
			for i, line in ipairs(entry.lines) do
				local wanted = line[column + 1]
				if wanted then
					text:SetText(line[1])
					local out = text[way](text) - wanted
					outs[#outs + 1] = ("%.1f"):format(out)
					if math.abs(out) <= CLOSE then
						tally[what].right = tally[what].right + 1
					else
						table.insert(tally[what].wrong, out)
						if not off[i] then result.right, off[i] = result.right - 1, true end
					end
				end
			end
			result.out[file .. " " .. way] = table.concat(outs, " ")
		end
	end
	return result
end

-- "Friz\digits22 GetWidth 3/480 (+2.0)" for each font and way with a line that's wrong: how many are right, and how far out
-- most others are.
local function Wrong(tally)
	local all = {}
	for _, each in ipairs(MEASURED) do
		for _, way in ipairs(WAYS) do
			local what = Named(each, way)
			local right, wrong = tally[what].right, tally[what].wrong
			table.sort(wrong)
			if wrong[1] then
				all[#all + 1] = ("%s %d/%d (%+.1f)"):format(what, right, right + #wrong, wrong[math.ceil(#wrong / 2)])
			end
		end
	end
	return table.concat(all, ", ")
end

local function Report(missing)
	local found = { when = date("%Y-%m-%d %H:%M"), client = table.concat({ GetBuildInfo() }, ", ", 1, 2),
		screen = select(2, GetPhysicalScreenSize()), missing = missing, languages = {} }
	if ns.global then ns.global.languages = found end
	if missing[1] then
		window.status:SetText("These fonts haven't loaded: " .. table.concat(missing, ", "))
		ns.Print(window.status:GetText())
		return
	end
	local all, of, tally = 0, 0, {}
	-- A language a frame.
	local function Next(index)
		local entry = ns.LanguageLines[index]
		if not entry then
			window.status:SetText(("%d of %d lines are as wide as they should be."):format(all, of))
			window.wrong:SetText(Wrong(tally))
			found.wrong = window.wrong:GetText()
			ns.Print(window.status:GetText())
			return
		end
		local result = Check(entry, tally)
		found.languages[entry.language] = result
		all, of = all + result.right, of + result.lines
		local words = ("%s %d of %d"):format(entry.name, result.right, result.lines)
		entry.label:SetText(result.right == result.lines and "|cff20ff20" .. words .. "|r" or "|cffff4040" .. words .. "|r")
		C_Timer.After(0, function() Next(index + 1) end)
	end
	Next(1)
end

local function Try(waited)
	local missing = {}
	for font, text in pairs(samples) do
		if not Loaded(text, font) then missing[#missing + 1] = font.file end
	end
	table.sort(missing)
	if missing[1] and waited < WAIT then
		C_Timer.After(1, function() Try(waited + 1) end)
		return
	end
	for _, each in ipairs(drawn) do Write(each.text, each.font, each.words) end
	Report(missing)
end

function Probe.Toggle()
	if window then
		window:SetShown(not window:IsShown())
		return
	end
	BuildWindow()
	window:Show()
	Try(0)
end
