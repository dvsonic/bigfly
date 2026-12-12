-- Shared module used by client and server.
local Hello = {}

function Hello.message(): string
	return "bigfly ready"
end

return Hello
