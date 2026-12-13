--!strict
-- 基本 3C 服务端校验与同步（普攻命中校验、伤害与击退、动作广播）

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local combatFolder = ReplicatedStorage:WaitForChild("Combat3C")
local Config3C = require(combatFolder:WaitForChild("Config3C"))

local actionEvent = combatFolder:FindFirstChild("CombatActionEvent") :: RemoteEvent?
if not actionEvent then
	local created = Instance.new("RemoteEvent")
	created.Name = "CombatActionEvent"
	created.Parent = combatFolder
	actionEvent = created
end
local CombatActionEvent = actionEvent :: RemoteEvent

local lastAttackClock: { [Player]: number } = {}

local function broadcastExcept(sender: Player, ...: any)
	for _, other in ipairs(Players:GetPlayers()) do
		if other ~= sender then
			CombatActionEvent:FireClient(other, sender, ...)
		end
	end
end

local function handleAttackHit(player: Player, stepIndex: number, lookDir: Vector3)
	local step = Config3C.Combat.STEPS[stepIndex]
	if not step then
		return
	end

	local now = os.clock()
	local prev = lastAttackClock[player] or 0
	if now - prev < 0.14 then
		return
	end
	lastAttackClock[player] = now

	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart") :: BasePart?
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	if not character or not root or not humanoid or humanoid.Health <= 0 then
		return
	end

	local flatLook = Vector3.new(lookDir.X, 0, lookDir.Z)
	if flatLook.Magnitude < 0.01 then
		flatLook = Vector3.new(root.CFrame.LookVector.X, 0, root.CFrame.LookVector.Z)
	end
	flatLook = flatLook.Unit

	local origin = root.Position
	local overlapParams = OverlapParams.new()
	overlapParams.FilterType = Enum.RaycastFilterType.Exclude
	overlapParams.FilterDescendantsInstances = { character }

	local parts = Workspace:GetPartBoundsInRadius(origin + flatLook * (step.range * 0.45), step.range, overlapParams)
	local hitHumanoids: { [Humanoid]: boolean } = {}

	for _, part in ipairs(parts) do
		local model = part:FindFirstAncestorOfClass("Model")
		if not model or model == character then
			continue
		end
		local targetHumanoid = model:FindFirstChildOfClass("Humanoid")
		local targetRoot = model:FindFirstChild("HumanoidRootPart") :: BasePart?
		if not targetHumanoid or targetHumanoid.Health <= 0 or not targetRoot or hitHumanoids[targetHumanoid] then
			continue
		end

		local toTarget = targetRoot.Position - origin
		local flatDelta = Vector3.new(toTarget.X, 0, toTarget.Z)
		local dist = flatDelta.Magnitude
		if dist > step.range + 1.5 then
			continue
		end
		if dist > 0.05 and flatDelta.Unit:Dot(flatLook) < step.arcCos then
			continue
		end

		hitHumanoids[targetHumanoid] = true
		targetHumanoid:TakeDamage(step.damage)

		local knockDir = if dist > 0.05 then flatDelta.Unit else flatLook
		targetRoot.AssemblyLinearVelocity = knockDir * (14 + stepIndex * 3) + Vector3.new(0, 8, 0)
	end
end

CombatActionEvent.OnServerEvent:Connect(function(player: Player, action: any, arg1: any, arg2: any)
	if typeof(action) ~= "string" then
		return
	end

	if action == "AttackHit" then
		if typeof(arg1) == "number" and typeof(arg2) == "Vector3" then
			handleAttackHit(player, math.floor(arg1), arg2)
		end
	elseif action == "PlayAction" then
		if typeof(arg1) == "string" and typeof(arg2) == "number" then
			broadcastExcept(player, "PlayAction", arg1, arg2)
		end
	end
end)

Players.PlayerRemoving:Connect(function(player: Player)
	lastAttackClock[player] = nil
end)
