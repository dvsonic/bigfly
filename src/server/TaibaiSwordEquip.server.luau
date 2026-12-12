local Players = game:GetService("Players")
local StarterPack = game:GetService("StarterPack")
local bound = setmetatable({}, { __mode = "k" })
local function bind(tool)
	if not tool:IsA("Tool") or not tool:GetAttribute("TaibaiWeapon") or bound[tool] then
		return
	end
	bound[tool] = true
	local function align()
		local character = tool.Parent
		local hand = character and (character:FindFirstChild("RightHand") or character:FindFirstChild("Right Arm"))
		if not hand then
			return
		end
		local attachment = hand:FindFirstChild("RightGripAttachment")
		local handGrip = if attachment then attachment.CFrame else CFrame.new(0, -1, 0)
		local y = if hand.Name == "RightHand" then -0.10 else -1.05
		-- Point the blade diagonally down and forwards in the hand's frame.
		-- Tool.Grip is the handle-side inverse of the desired relative frame.
		local wanted = CFrame.new(0, y, -0.035) * CFrame.Angles(math.rad(-120), 0, 0)
		tool.Grip = wanted:Inverse() * handGrip
	end
	tool.Equipped:Connect(function()
		task.defer(align)
	end)
	if tool.Parent and tool.Parent:IsA("Model") then
		task.defer(align)
	end
end
local function characterAdded(player, character)
	local humanoid = character:WaitForChild("Humanoid", 15)
	local backpack = player:WaitForChild("Backpack", 15)
	if not humanoid or not backpack then
		return
	end
	local sword = backpack:WaitForChild("TaibaiJian", 10)
	if not sword then
		local template = StarterPack:FindFirstChild("TaibaiJian")
		if not template then
			return
		end
		sword = template:Clone()
		sword.Parent = backpack
	end
	bind(sword)
	local hand =
		character:WaitForChild(if humanoid.RigType == Enum.HumanoidRigType.R15 then "RightHand" else "Right Arm", 10)
	if not hand or player.Character ~= character or humanoid.Health <= 0 then
		return
	end
	task.wait(0.2)
	if player.Character == character and humanoid.Health > 0 then
		humanoid:EquipTool(sword)
	end
end
local function playerAdded(player)
	player.CharacterAdded:Connect(function(character)
		task.spawn(characterAdded, player, character)
	end)
	player:WaitForChild("Backpack").ChildAdded:Connect(bind)
	if player.Character then
		task.spawn(characterAdded, player, player.Character)
	end
end
Players.PlayerAdded:Connect(playerAdded)
for _, player in ipairs(Players:GetPlayers()) do
	task.spawn(playerAdded, player)
end
