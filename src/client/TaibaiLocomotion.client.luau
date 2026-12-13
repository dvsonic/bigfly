-- Base R15 locomotion for every visible player. BigFly owns airborne skill
-- states; its existing remote-state broadcasts also drive the imported clips.
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local root = game:GetService("ReplicatedStorage"):WaitForChild("TaibaiAnimations")
local PosePlayer = require(root:WaitForChild("PosePlayer"))
local Config = require(root.Config)
local entries = {}

local function bind(character)
	local humanoid = character:WaitForChild("Humanoid", 15)
	if not humanoid or humanoid.RigType ~= Enum.HumanoidRigType.R15 then
		return
	end
	local entry = { character = character, humanoid = humanoid, joints = {}, time = 0, state = "", pose = {} }
	local function add(v)
		if v:IsA("Motor6D") or v:IsA("AnimationConstraint") then
			entry.joints[v.Name] = v
			if v:IsA("AnimationConstraint") then
				v.IsKinematic = true
			end
		end
	end
	for _, v in ipairs(character:GetDescendants()) do
		add(v)
	end
	entry.added = character.DescendantAdded:Connect(add)
	entries[character] = entry
	character:SetAttribute("TaibaiAnimationLibrary", "taibai_male")
end

local function unbind(character)
	local entry = entries[character]
	if entry and entry.added then
		entry.added:Disconnect()
	end
	entries[character] = nil
end

local function attach(player)
	player.CharacterAdded:Connect(function(character)
		task.spawn(bind, character)
	end)
	player.CharacterRemoving:Connect(unbind)
	if player.Character then
		task.spawn(bind, player.Character)
	end
end
for _, player in ipairs(Players:GetPlayers()) do
	attach(player)
end
Players.PlayerAdded:Connect(attach)

local function animateEnabled(entry, enabled)
	local animate = entry.character:FindFirstChild("Animate")
	if animate and animate:IsA("LocalScript") then
		if entry.originalDisabled == nil then
			entry.originalDisabled = animate.Disabled
		end
		animate.Disabled = if enabled then entry.originalDisabled else true
	end
	if not enabled and not entry.stoppedDefault then
		local animator = entry.humanoid:FindFirstChildOfClass("Animator")
		if animator then
			for _, track in ipairs(animator:GetPlayingAnimationTracks()) do
				track:Stop(0.12)
			end
		end
		entry.stoppedDefault = true
	elseif enabled then
		entry.stoppedDefault = false
	end
end

RunService.PreSimulation:Connect(function(dt)
	dt = math.min(dt, 0.1)
	for character, entry in pairs(entries) do
		local humanoid = entry.humanoid
		if not character.Parent then
			unbind(character)
			continue
		end
		local physics = humanoid:GetState()
		if
			humanoid.Health <= 0
			or physics == Enum.HumanoidStateType.Climbing
			or character:GetAttribute("UseTaibaiAnimations") == false
		then
			animateEnabled(entry, true)
			entry.state = ""
			continue
		end
		animateEnabled(entry, false)
		if character:GetAttribute("TaibaiFlyOverride") or character:GetAttribute("TaibaiActionOverride") then
			entry.state = ""
			continue
		end
		local part = character:FindFirstChild("HumanoidRootPart")
		if not part then
			continue
		end
		local velocity = part.AssemblyLinearVelocity
		local speed = Vector3.new(velocity.X, 0, velocity.Z).Magnitude
		local state = "idle"
		if physics == Enum.HumanoidStateType.Seated then
			state = "sit"
		elseif physics == Enum.HumanoidStateType.Swimming then
			state = if speed > 1 then "swim" else "swimidle"
		elseif physics == Enum.HumanoidStateType.Jumping then
			state = "jump"
		elseif physics == Enum.HumanoidStateType.Freefall then
			state = if entry.state == "jump" and entry.time < 0.28 then "jump" else "fall"
		elseif entry.state == "land" and entry.time < 0.25 then
			state = "land"
		elseif physics == Enum.HumanoidStateType.Landed and (entry.state == "fall" or entry.state == "jump") then
			state = "land"
		elseif speed > 0.65 then
			state = if speed < 8 then "walk" elseif speed > 21 then "sprint" else "run"
		end
		local id = Config.Slots[state]
		if not id then
			continue
		end
		if state ~= entry.state then
			entry.state = state
			entry.time = 0
			character:SetAttribute("TaibaiBaseState", state)
			character:SetAttribute("TaibaiActiveClip", id)
		end
		local rate = 1
		if state == "walk" then
			rate = math.clamp(speed / 6, 0.35, 1.5)
		elseif state == "run" then
			rate = math.clamp(speed / 16, 0.4, 1.5)
		elseif state == "sprint" then
			rate = math.clamp(speed / 28, 0.5, 1.8)
		end
		entry.time += dt * rate
		local pose = PosePlayer.Sample(id, entry.time, nil, false)
		if pose then
			-- RootPart movement comes from Humanoid/BigFly, never the source
			-- trajectory. Keep only bounded local vertical body bobbing.
			local cf = pose.Root
			pose.Root = CFrame.new(0, math.clamp(cf.Position.Y, -0.65, 0.65), 0) * cf.Rotation
			local alpha = 1 - math.exp(-20 * dt)
			for name, goal in pairs(pose) do
				local joint = entry.joints[name]
				if joint and joint.Parent then
					local previous = entry.pose[name] or joint.Transform
					local current = previous:Lerp(goal, alpha)
					entry.pose[name] = current
					joint.Transform = current
				end
			end
		end
	end
end)
