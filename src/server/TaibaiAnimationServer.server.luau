local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerStorage = game:GetService("ServerStorage")
local Players = game:GetService("Players")
local folder = ReplicatedStorage:WaitForChild("TaibaiAnimations")
local library = ServerStorage:WaitForChild("TaibaiAnimationLibrary")
local byId = {}
for _, category in ipairs(library:WaitForChild("Clips"):GetChildren()) do
	for _, module in ipairs(category:GetChildren()) do
		if module:IsA("ModuleScript") then
			byId[module.Name] = module
		end
	end
end
local limits = {}
local fetch = folder:WaitForChild("FetchClip")
fetch.OnServerInvoke = function(player, id)
	if type(id) ~= "string" or #id > 160 or not byId[id] then
		return nil
	end
	local now = os.clock()
	local limit = limits[player]
	if not limit or now - limit.start >= 1 then
		limit = { start = now, count = 0 }
		limits[player] = limit
	end
	limit.count += 1
	if limit.count > 8 then
		return nil
	end
	return require(byId[id])
end
Players.PlayerRemoving:Connect(function(player)
	limits[player] = nil
end)
local clipCount = 0
for _ in pairs(byId) do
	clipCount += 1
end
library:SetAttribute("RuntimeClipCount", clipCount)
