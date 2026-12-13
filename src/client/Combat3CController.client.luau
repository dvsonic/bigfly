--!strict
-- 基本 3C 客户端控制器（Character / Control / Camera）
-- 1. 三段跳（Space：一段原生跳 + 空中二/三段跳 + 土狼时间 + 输入缓冲，大轻功期间自动让位）
-- 2. 太白 4 段普攻连击（鼠标左键 / J 键：输入缓冲 + 出招前冲 + 扇形判定 + 剑气刀光 + 镜头反馈）
-- 3. 四向闪避翻滚（Q 键：可取消普攻后摇，带位移脉冲与冷却）

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local localPlayer = Players.LocalPlayer

local combatFolder = ReplicatedStorage:WaitForChild("Combat3C")
local Config3C = require(combatFolder:WaitForChild("Config3C"))
local CombatActionEvent = combatFolder:WaitForChild("CombatActionEvent") :: RemoteEvent

local taibaiFolder = ReplicatedStorage:WaitForChild("TaibaiAnimations")
local PosePlayer = require(taibaiFolder:WaitForChild("PosePlayer"))

-- ==========================================
-- 1. 预加载 3C 所需太白动画（避开服务端 8 req/s 限流）
-- ==========================================
local function preloadClips()
	local ids: { string } = {}
	for _, clipId in ipairs(Config3C.Jump.CLIPS) do
		table.insert(ids, clipId)
	end
	for _, step in ipairs(Config3C.Combat.STEPS) do
		table.insert(ids, step.clipId)
	end
	for _, clipId in pairs(Config3C.Dodge.CLIPS) do
		table.insert(ids, clipId)
	end

	task.spawn(function()
		for _, id in ipairs(ids) do
			if not PosePlayer.GetClip(id) then
				pcall(PosePlayer.Load, id)
				task.wait(0.16)
			end
		end
	end)
end

-- ==========================================
-- 2. 角色状态与骨骼缓存
-- ==========================================
local character: Model? = nil
local humanoid: Humanoid? = nil
local rootPart: BasePart? = nil
local joints: { [string]: Motor6D | AnimationConstraint } = {}
local jointPoseCache: { [string]: CFrame } = {}
local descendantConn: RBXScriptConnection? = nil

-- 跳跃状态
local jumpCount = 0
local lastGroundedTime = 0
local lastAirJumpTime = 0
local jumpBufferUntil = 0
local airJumpAnimClip: string? = nil
local airJumpAnimTime = 0
local airJumpAnimDuration = 0

-- 攻击状态
local isAttacking = false
local attackStepIndex = 0
local attackTimer = 0
local attackHitSent = false
local attackBuffered = false
local lastAttackEndTime = 0
local savedWalkSpeed = 16

-- 闪避状态
local isDodging = false
local dodgeTimer = 0
local lastDodgeTime = -10
local dodgeClipId: string? = nil
local dodgeVelocity = Vector3.zero

-- 相机反馈状态
local fovOffset = 0
local shakeIntensity = 0

local function isBigFlying(): boolean
	if localPlayer:GetAttribute("IsBigFlying") == true then
		return true
	end
	if character and character:GetAttribute("TaibaiFlyOverride") == true then
		return true
	end
	return false
end

local function isGrounded(): boolean
	if not humanoid then
		return false
	end
	local st = humanoid:GetState()
	return st ~= Enum.HumanoidStateType.Freefall
		and st ~= Enum.HumanoidStateType.Jumping
		and st ~= Enum.HumanoidStateType.FallingDown
		and st ~= Enum.HumanoidStateType.Swimming
end

local function getCameraFlatLook(): Vector3
	local cam = Workspace.CurrentCamera
	if cam then
		local look = Vector3.new(cam.CFrame.LookVector.X, 0, cam.CFrame.LookVector.Z)
		if look.Magnitude > 0.01 then
			return look.Unit
		end
	end
	if rootPart then
		local look = Vector3.new(rootPart.CFrame.LookVector.X, 0, rootPart.CFrame.LookVector.Z)
		if look.Magnitude > 0.01 then
			return look.Unit
		end
	end
	return Vector3.new(0, 0, -1)
end

local function getDesiredMoveDir(): Vector3
	if humanoid and humanoid.MoveDirection.Magnitude > 0.05 then
		local d = Vector3.new(humanoid.MoveDirection.X, 0, humanoid.MoveDirection.Z)
		if d.Magnitude > 0.01 then
			return d.Unit
		end
	end
	return getCameraFlatLook()
end

-- 简易剑气挥砍特效
local function spawnSlashEffect(stepIndex: number)
	if not rootPart then
		return
	end
	local slash = Instance.new("Part")
	slash.Name = "TaibaiSlashVFX"
	slash.Anchored = true
	slash.CanCollide = false
	slash.CanQuery = false
	slash.CanTouch = false
	slash.CastShadow = false
	slash.Material = Enum.Material.Neon
	slash.Color = if stepIndex == 4 then Color3.fromRGB(160, 235, 255) else Color3.fromRGB(115, 205, 245)
	slash.Transparency = 0.28
	slash.Size = Vector3.new(5.5 + stepIndex * 0.8, 0.18, 2.2)

	local tilt = if stepIndex % 2 == 1 then math.rad(22) else math.rad(-22)
	if stepIndex == 4 then
		tilt = 0
	end
	local startCF = rootPart.CFrame * CFrame.new(0, 0.3, -3.2) * CFrame.Angles(0, math.rad(35), tilt)
	local endCF = rootPart.CFrame * CFrame.new(0, 0.3, -4.6) * CFrame.Angles(0, math.rad(-45), tilt)
	slash.CFrame = startCF
	slash.Parent = Workspace

	local tween = TweenService:Create(
		slash,
		TweenInfo.new(0.18, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{ CFrame = endCF, Transparency = 1, Size = slash.Size * Vector3.new(1.25, 0.6, 1.3) }
	)
	tween:Play()
	tween.Completed:Connect(function()
		slash:Destroy()
	end)
end

-- ==========================================
-- 3. 动作触发：跳跃 / 普攻 / 闪避
-- ==========================================
local function stopAttack()
	if not isAttacking then
		return
	end
	isAttacking = false
	attackBuffered = false
	lastAttackEndTime = os.clock()
	if humanoid then
		humanoid.WalkSpeed = savedWalkSpeed
	end
end

local function startAttackStep(stepIndex: number)
	if not humanoid or not rootPart or humanoid.Health <= 0 then
		return
	end
	local step = Config3C.Combat.STEPS[stepIndex]
	if not step then
		return
	end

	if not isAttacking then
		savedWalkSpeed = humanoid.WalkSpeed
	end
	isAttacking = true
	attackStepIndex = stepIndex
	attackTimer = 0
	attackHitSent = false
	attackBuffered = false

	-- 面向输入或镜头方向并施加前冲
	local dir = getDesiredMoveDir()
	rootPart.CFrame = CFrame.lookAt(rootPart.Position, rootPart.Position + dir)
	humanoid.WalkSpeed = Config3C.Combat.ATTACK_MOVE_SPEED
	local curVel = rootPart.AssemblyLinearVelocity
	rootPart.AssemblyLinearVelocity = Vector3.new(dir.X * step.lungeSpeed, curVel.Y, dir.Z * step.lungeSpeed)

	fovOffset += step.fovKick
	shakeIntensity = math.max(shakeIntensity, 0.14 + stepIndex * 0.04)
	spawnSlashEffect(stepIndex)
	CombatActionEvent:FireServer("PlayAction", step.clipId, step.duration)
end

local function tryAttack()
	if not humanoid or not rootPart or humanoid.Health <= 0 then
		return
	end
	if isBigFlying() or isDodging then
		return
	end

	local maxSteps = #Config3C.Combat.STEPS
	if isAttacking then
		local step = Config3C.Combat.STEPS[attackStepIndex]
		if step and attackTimer >= step.cancelTime then
			local nextIdx = (attackStepIndex % maxSteps) + 1
			startAttackStep(nextIdx)
		elseif step and attackTimer >= step.cancelTime - Config3C.Combat.INPUT_BUFFER_WINDOW then
			attackBuffered = true
		end
		return
	end

	local now = os.clock()
	local nextIdx = if now - lastAttackEndTime <= Config3C.Combat.COMBO_RESET_TIME
		then (attackStepIndex % maxSteps) + 1
		else 1
	startAttackStep(nextIdx)
end

local function tryDodge()
	if not humanoid or not rootPart or humanoid.Health <= 0 then
		return
	end
	if isBigFlying() or isDodging then
		return
	end

	local now = os.clock()
	if now - lastDodgeTime < Config3C.Dodge.COOLDOWN then
		return
	end

	-- 闪避可取消普攻后摇
	stopAttack()

	lastDodgeTime = now
	isDodging = true
	dodgeTimer = 0

	local dir = getDesiredMoveDir()
	local look = getCameraFlatLook()
	local right = Vector3.new(-look.Z, 0, look.X)
	local fwdDot = dir:Dot(look)
	local rightDot = dir:Dot(right)

	local clipKey = "Forward"
	if math.abs(fwdDot) >= math.abs(rightDot) then
		clipKey = if fwdDot >= 0 then "Forward" else "Back"
	else
		clipKey = if rightDot >= 0 then "Right" else "Left"
	end

	dodgeClipId = Config3C.Dodge.CLIPS[clipKey]
	dodgeVelocity = dir * Config3C.Dodge.SPEED
	rootPart.CFrame = CFrame.lookAt(rootPart.Position, rootPart.Position + dir)

	fovOffset += 2.2
	if dodgeClipId then
		CombatActionEvent:FireServer("PlayAction", dodgeClipId, Config3C.Dodge.DURATION)
	end
end

local function executeAirJump()
	if not humanoid or not rootPart or humanoid.Health <= 0 then
		return
	end
	local now = os.clock()
	if now - lastAirJumpTime < Config3C.Jump.MIN_AIR_JUMP_INTERVAL then
		return
	end
	if jumpCount >= Config3C.Jump.MAX_JUMPS then
		return
	end

	stopAttack()
	jumpCount = math.max(jumpCount, 1) + 1
	lastAirJumpTime = now

	local velIdx = math.clamp(jumpCount - 1, 1, #Config3C.Jump.AIR_JUMP_VELOCITIES)
	local upSpeed = Config3C.Jump.AIR_JUMP_VELOCITIES[velIdx]
	local curVel = rootPart.AssemblyLinearVelocity
	local boost = Vector3.zero
	if humanoid.MoveDirection.Magnitude > 0.05 then
		local moveDir = Vector3.new(humanoid.MoveDirection.X, 0, humanoid.MoveDirection.Z).Unit
		boost = moveDir * Config3C.Jump.AIR_JUMP_FORWARD_BOOST
	end
	rootPart.AssemblyLinearVelocity = Vector3.new(curVel.X + boost.X, upSpeed, curVel.Z + boost.Z)

	local clipId = Config3C.Jump.CLIPS[math.clamp(jumpCount, 1, #Config3C.Jump.CLIPS)]
	local clip = PosePlayer.GetClip(clipId)
	airJumpAnimClip = clipId
	airJumpAnimTime = 0
	airJumpAnimDuration = if clip then math.min(clip.duration, 0.55) else 0.45
	fovOffset += 1.5
	CombatActionEvent:FireServer("PlayAction", clipId, airJumpAnimDuration)
end

local function tryJumpInput()
	if not humanoid or not rootPart or humanoid.Health <= 0 then
		return
	end
	if isBigFlying() then
		return
	end

	local now = os.clock()
	if isGrounded() or (now - lastGroundedTime <= Config3C.Jump.COYOTE_TIME and jumpCount == 0) then
		stopAttack()
		jumpCount = 1
		humanoid.Jump = true
		return
	end

	if jumpCount < Config3C.Jump.MAX_JUMPS then
		executeAirJump()
	else
		-- 落地前缓冲一次跳跃
		jumpBufferUntil = now + Config3C.Jump.JUMP_BUFFER_TIME
	end
end

-- ==========================================
-- 4. 角色绑定与骨骼应用
-- ==========================================
local function bindCharacter(char: Model)
	if descendantConn then
		descendantConn:Disconnect()
		descendantConn = nil
	end
	character = char
	humanoid = char:WaitForChild("Humanoid", 15) :: Humanoid?
	rootPart = char:WaitForChild("HumanoidRootPart", 15) :: BasePart?
	joints = {}
	jointPoseCache = {}

	isAttacking = false
	isDodging = false
	jumpCount = 0
	airJumpAnimClip = nil

	if humanoid then
		humanoid.UseJumpPower = true
		humanoid.JumpPower = Config3C.Jump.FIRST_JUMP_POWER
	end

	local function addJoint(inst: Instance)
		if inst:IsA("Motor6D") or inst:IsA("AnimationConstraint") then
			joints[inst.Name] = inst
		end
	end
	for _, desc in ipairs(char:GetDescendants()) do
		addJoint(desc)
	end
	descendantConn = char.DescendantAdded:Connect(addJoint)
end

local function applyPose(clipId: string, timePos: number, dt: number)
	local pose = PosePlayer.Sample(clipId, timePos, false, true)
	if not pose then
		return
	end
	local alpha = 1 - math.exp(-24 * dt)
	for name, goal in pairs(pose) do
		local joint = joints[name]
		if joint and joint.Parent then
			local prev = jointPoseCache[name] or joint.Transform
			local cur = prev:Lerp(goal, alpha)
			jointPoseCache[name] = cur
			joint.Transform = cur
		end
	end
end

-- ==========================================
-- 4.5 3C HUD（与 BigFlyHudGui 风格一致，大轻功期间自动隐藏）
-- ==========================================
local hudRefs: {
	root: Frame?,
	attackBtn: TextButton?,
	attackStroke: UIStroke?,
	jumpBtn: TextButton?,
	dodgeBtn: TextButton?,
	statusLabel: TextLabel?,
	comboDots: { Frame },
	jumpDots: { Frame },
} =
	{
		comboDots = {},
		jumpDots = {},
	}

local function build3CHud()
	local playerGui = localPlayer:WaitForChild("PlayerGui")
	local existing = playerGui:FindFirstChild("Combat3CHudGui")
	if existing then
		existing:Destroy()
	end

	local screenGui = Instance.new("ScreenGui")
	screenGui.Name = "Combat3CHudGui"
	screenGui.ResetOnSpawn = false
	screenGui.IgnoreGuiInset = false
	screenGui.Parent = playerGui

	local root = Instance.new("Frame")
	root.Name = "Combat3CRoot"
	root.Size = UDim2.fromScale(1, 1)
	root.BackgroundTransparency = 1
	root.Parent = screenGui
	hudRefs.root = root

	local function createCircleBtn(
		name: string,
		text: string,
		sizePx: number,
		pos: UDim2,
		bgColor: Color3
	): (TextButton, UIStroke)
		local btn = Instance.new("TextButton")
		btn.Name = name
		btn.AnchorPoint = Vector2.new(1, 1)
		btn.Size = UDim2.fromOffset(sizePx, sizePx)
		btn.Position = pos
		btn.BackgroundColor3 = bgColor
		btn.BackgroundTransparency = 0.12
		btn.Font = Enum.Font.GothamBold
		btn.TextSize = 14
		btn.TextColor3 = Color3.fromRGB(245, 250, 255)
		btn.Text = text
		btn.Parent = root

		local corner = Instance.new("UICorner")
		corner.CornerRadius = UDim.new(1, 0)
		corner.Parent = btn

		local stroke = Instance.new("UIStroke")
		stroke.Color = Color3.fromRGB(160, 220, 255)
		stroke.Transparency = 0.35
		stroke.Thickness = 1.6
		stroke.Parent = btn

		return btn, stroke
	end

	-- 右下角常态 3C 按钮（与 BigFlyHudGui.NormalSkillArea 错开不重叠）
	local attackBtn, attackStroke = createCircleBtn(
		"AttackBtn",
		"普攻\n[左键 / J]",
		92,
		UDim2.new(1, -28, 1, -138),
		Color3.fromRGB(32, 108, 148)
	)
	hudRefs.attackBtn = attackBtn
	hudRefs.attackStroke = attackStroke

	local jumpBtn =
		createCircleBtn("JumpBtn", "跳跃\n[空格]", 74, UDim2.new(1, -132, 1, -138), Color3.fromRGB(42, 78, 108))
	jumpBtn.TextSize = 13
	hudRefs.jumpBtn = jumpBtn

	local dodgeBtn =
		createCircleBtn("DodgeBtn", "闪避\n[Q]", 74, UDim2.new(1, -236, 1, -34), Color3.fromRGB(72, 62, 104))
	dodgeBtn.TextSize = 13
	hudRefs.dodgeBtn = dodgeBtn

	-- 底部居中 3C 状态条（连段指示 + 跳跃段数指示）
	local bar = Instance.new("Frame")
	bar.Name = "Combat3CStatusBar"
	bar.AnchorPoint = Vector2.new(0.5, 1)
	bar.Position = UDim2.new(0.5, 0, 1, -18)
	bar.Size = UDim2.fromOffset(360, 44)
	bar.BackgroundColor3 = Color3.fromRGB(18, 24, 34)
	bar.BackgroundTransparency = 0.25
	bar.Parent = root

	local barCorner = Instance.new("UICorner")
	barCorner.CornerRadius = UDim.new(0, 10)
	barCorner.Parent = bar

	local barStroke = Instance.new("UIStroke")
	barStroke.Color = Color3.fromRGB(95, 165, 215)
	barStroke.Transparency = 0.45
	barStroke.Thickness = 1.2
	barStroke.Parent = bar

	local statusLabel = Instance.new("TextLabel")
	statusLabel.Name = "CombatStatusText"
	statusLabel.Size = UDim2.new(1, -20, 0, 22)
	statusLabel.Position = UDim2.fromOffset(10, 4)
	statusLabel.BackgroundTransparency = 1
	statusLabel.Font = Enum.Font.GothamMedium
	statusLabel.TextSize = 13
	statusLabel.TextColor3 = Color3.fromRGB(230, 242, 255)
	statusLabel.Text = "太白剑法 · 就绪"
	statusLabel.Parent = bar
	hudRefs.statusLabel = statusLabel

	local dotsRow = Instance.new("Frame")
	dotsRow.AnchorPoint = Vector2.new(0.5, 1)
	dotsRow.Position = UDim2.new(0.5, 0, 1, -6)
	dotsRow.Size = UDim2.fromOffset(300, 8)
	dotsRow.BackgroundTransparency = 1
	dotsRow.Parent = bar

	local rowLayout = Instance.new("UIListLayout")
	rowLayout.FillDirection = Enum.FillDirection.Horizontal
	rowLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	rowLayout.Padding = UDim.new(0, 8)
	rowLayout.Parent = dotsRow

	table.clear(hudRefs.comboDots)
	for i = 1, #Config3C.Combat.STEPS do
		local dot = Instance.new("Frame")
		dot.Name = "ComboDot_" .. i
		dot.Size = UDim2.fromOffset(26, 6)
		dot.BackgroundColor3 = Color3.fromRGB(55, 65, 80)
		dot.Parent = dotsRow
		local dc = Instance.new("UICorner")
		dc.CornerRadius = UDim.new(1, 0)
		dc.Parent = dot
		table.insert(hudRefs.comboDots, dot)
	end

	local sep = Instance.new("Frame")
	sep.Size = UDim2.fromOffset(10, 6)
	sep.BackgroundTransparency = 1
	sep.Parent = dotsRow

	table.clear(hudRefs.jumpDots)
	for i = 1, Config3C.Jump.MAX_JUMPS do
		local dot = Instance.new("Frame")
		dot.Name = "JumpDot_" .. i
		dot.Size = UDim2.fromOffset(20, 6)
		dot.BackgroundColor3 = Color3.fromRGB(55, 65, 80)
		dot.Parent = dotsRow
		local dc = Instance.new("UICorner")
		dc.CornerRadius = UDim.new(1, 0)
		dc.Parent = dot
		table.insert(hudRefs.jumpDots, dot)
	end

	attackBtn.Activated:Connect(tryAttack)
	jumpBtn.Activated:Connect(tryJumpInput)
	dodgeBtn.Activated:Connect(tryDodge)
end

local function update3CHud()
	if not hudRefs.root then
		return
	end
	local flying = isBigFlying()
	hudRefs.root.Visible = not flying
	if flying then
		return
	end

	local now = os.clock()
	local comboActive = isAttacking
		or (now - lastAttackEndTime <= Config3C.Combat.COMBO_RESET_TIME and attackStepIndex > 0)
	local shownCombo = if comboActive then attackStepIndex else 0

	if hudRefs.attackBtn then
		if isAttacking then
			hudRefs.attackBtn.Text =
				string.format("连击 %d/%d\n[左键 / J]", attackStepIndex, #Config3C.Combat.STEPS)
			hudRefs.attackBtn.BackgroundColor3 = Color3.fromRGB(48, 152, 205)
		else
			hudRefs.attackBtn.Text = "普攻\n[左键 / J]"
			hudRefs.attackBtn.BackgroundColor3 = Color3.fromRGB(32, 108, 148)
		end
	end
	if hudRefs.attackStroke then
		hudRefs.attackStroke.Color = if isAttacking
			then Color3.fromRGB(190, 245, 255)
			else Color3.fromRGB(160, 220, 255)
	end

	if hudRefs.jumpBtn then
		if jumpCount > 0 then
			hudRefs.jumpBtn.Text = string.format("跳跃 %d/%d\n[空格]", jumpCount, Config3C.Jump.MAX_JUMPS)
			hudRefs.jumpBtn.BackgroundColor3 = Color3.fromRGB(58, 128, 168)
		else
			hudRefs.jumpBtn.Text = "跳跃\n[空格]"
			hudRefs.jumpBtn.BackgroundColor3 = Color3.fromRGB(42, 78, 108)
		end
	end

	local dodgeLeft = math.max(0, Config3C.Dodge.COOLDOWN - (now - lastDodgeTime))
	if hudRefs.dodgeBtn then
		if dodgeLeft > 0.01 then
			hudRefs.dodgeBtn.Text = string.format("闪避\n%.1fs", dodgeLeft)
			hudRefs.dodgeBtn.BackgroundColor3 = Color3.fromRGB(45, 42, 58)
		else
			hudRefs.dodgeBtn.Text = "闪避\n[Q]"
			hudRefs.dodgeBtn.BackgroundColor3 = Color3.fromRGB(72, 62, 104)
		end
	end

	if hudRefs.statusLabel then
		if isDodging then
			hudRefs.statusLabel.Text = "身法闪避中"
		elseif isAttacking then
			hudRefs.statusLabel.Text =
				string.format("太白剑法 · 第 %d / %d 段", attackStepIndex, #Config3C.Combat.STEPS)
		elseif jumpCount > 0 then
			hudRefs.statusLabel.Text = string.format("凌空跳跃 · %d / %d 段", jumpCount, Config3C.Jump.MAX_JUMPS)
		else
			hudRefs.statusLabel.Text = "常态 · [左键/J] 普攻  [空格] 三段跳  [Q] 闪避"
		end
	end

	for i, dot in ipairs(hudRefs.comboDots) do
		dot.BackgroundColor3 = if i <= shownCombo then Color3.fromRGB(115, 225, 255) else Color3.fromRGB(55, 65, 80)
	end
	for i, dot in ipairs(hudRefs.jumpDots) do
		dot.BackgroundColor3 = if i <= jumpCount then Color3.fromRGB(130, 235, 185) else Color3.fromRGB(55, 65, 80)
	end
end

-- ==========================================
-- 5. 主循环（状态更新 + 骨骼覆盖 + 相机反馈）
-- ==========================================
RunService.PreSimulation:Connect(function(dt: number)
	dt = math.min(dt, 0.1)
	if not character or not humanoid or not rootPart or humanoid.Health <= 0 then
		return
	end

	local now = os.clock()
	if isBigFlying() then
		stopAttack()
		isDodging = false
		airJumpAnimClip = nil
		character:SetAttribute("TaibaiActionOverride", false)
		return
	end

	-- 落地检测与跳跃缓冲
	if isGrounded() then
		lastGroundedTime = now
		if jumpCount > 0 and now - lastAirJumpTime > 0.12 then
			jumpCount = 0
			airJumpAnimClip = nil
		end
		if now <= jumpBufferUntil then
			jumpBufferUntil = 0
			jumpCount = 1
			humanoid.Jump = true
		end
	end

	local activeClip: string? = nil
	local activeTime = 0

	-- 闪避更新
	if isDodging then
		dodgeTimer += dt
		local t = math.clamp(dodgeTimer / Config3C.Dodge.DURATION, 0, 1)
		local decay = 1 - t * 0.65
		local curVel = rootPart.AssemblyLinearVelocity
		rootPart.AssemblyLinearVelocity = Vector3.new(dodgeVelocity.X * decay, curVel.Y, dodgeVelocity.Z * decay)

		activeClip = dodgeClipId
		activeTime = dodgeTimer
		if dodgeTimer >= Config3C.Dodge.DURATION then
			isDodging = false
			dodgeClipId = nil
		end
	elseif isAttacking then
		local step = Config3C.Combat.STEPS[attackStepIndex]
		if step then
			attackTimer += dt
			if not attackHitSent and attackTimer >= step.hitTime then
				attackHitSent = true
				CombatActionEvent:FireServer("AttackHit", attackStepIndex, rootPart.CFrame.LookVector)
			end
			if attackBuffered and attackTimer >= step.cancelTime then
				local nextIdx = (attackStepIndex % #Config3C.Combat.STEPS) + 1
				startAttackStep(nextIdx)
			elseif attackTimer >= step.duration then
				stopAttack()
			else
				activeClip = step.clipId
				activeTime = attackTimer
			end
		else
			stopAttack()
		end
	elseif airJumpAnimClip then
		airJumpAnimTime += dt
		if airJumpAnimTime >= airJumpAnimDuration then
			airJumpAnimClip = nil
		else
			activeClip = airJumpAnimClip
			activeTime = airJumpAnimTime
		end
	end

	if activeClip then
		character:SetAttribute("TaibaiActionOverride", true)
		applyPose(activeClip, activeTime, dt)
	else
		character:SetAttribute("TaibaiActionOverride", false)
	end
end)

RunService.RenderStepped:Connect(function(dt: number)
	update3CHud()

	local cam = Workspace.CurrentCamera
	if not cam or isBigFlying() then
		return
	end
	if math.abs(fovOffset) > 0.02 then
		fovOffset *= math.exp(-Config3C.Camera.FOV_DAMP * dt)
		cam.FieldOfView = Config3C.Camera.BASE_FOV + fovOffset
	elseif math.abs(cam.FieldOfView - Config3C.Camera.BASE_FOV) > 0.05 and fovOffset ~= 0 then
		fovOffset = 0
		cam.FieldOfView = Config3C.Camera.BASE_FOV
	end

	if shakeIntensity > 0.005 then
		shakeIntensity *= math.exp(-Config3C.Camera.SHAKE_DAMP * dt)
		local rx = (math.random() - 0.5) * shakeIntensity
		local ry = (math.random() - 0.5) * shakeIntensity
		cam.CFrame = cam.CFrame * CFrame.new(rx, ry, 0)
	end
end)

-- ==========================================
-- 6. 输入绑定
-- ==========================================
UserInputService.InputBegan:Connect(function(input: InputObject, gameProcessed: boolean)
	if gameProcessed then
		return
	end
	if input.UserInputType == Enum.UserInputType.MouseButton1 or input.KeyCode == Enum.KeyCode.J then
		tryAttack()
	elseif input.KeyCode == Enum.KeyCode.Space then
		tryJumpInput()
	elseif input.KeyCode == Enum.KeyCode.Q then
		tryDodge()
	end
end)

-- 初始化
preloadClips()
build3CHud()
if localPlayer.Character then
	task.spawn(bindCharacter, localPlayer.Character)
end
localPlayer.CharacterAdded:Connect(function(char)
	task.spawn(bindCharacter, char)
end)
