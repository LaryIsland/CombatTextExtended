local addonName, ns = ...
local L = ns.L

-- /ctx (design document 4.2). On its own it opens the options page; the rest open CTX's other places.
-- Nothing here opens in combat: each place it opens refuses then itself.

local HELP = { L.HELP_OPTIONS, L.HELP_TYPES, L.HELP_TEST, L.HELP_HELP }

local function Args(text)
	local args = {}
	for word in tostring(text or ""):gmatch("%S+") do
		args[#args + 1] = word
	end
	return args
end

local commands = {}

function commands.help()
	for _, line in ipairs(HELP) do ns.Print(line) end
	--@do-not-package@
	ns.Print("/ctx probe start | stop | show - record and show what the client exposes for the beta checks")
	--@end-do-not-package@
end

function commands.types()
	ns.EventTypes.Open()
end

function commands.test()
	if ns.TestMode and ns.TestMode.Toggle then ns.TestMode.Toggle() end
end

--@do-not-package@
function commands.probe(args)
	ns.Probe.Run(args)
end
--@end-do-not-package@

SLASH_COMBATTEXTEXTENDED1 = "/ctx"
SLASH_COMBATTEXTEXTENDED2 = "/combattextextended"
SlashCmdList.COMBATTEXTEXTENDED = function(text)
	local args = Args(text)
	local name = args[1] and args[1]:lower()
	local command = name and commands[name]
	if command then
		command(args)
	elseif name then
		commands.help()
	else
		ns.Options.Open()
	end
end
