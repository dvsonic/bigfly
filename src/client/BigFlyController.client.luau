--!strict
-- 还原 Unity 工程 MoveStateFly.cs + MainPlayerController.cs 的大轻功客户端状态机与交互表现
-- 核心机制：
--   1. 两阶段运动模拟：CurvePhase (Spline3D 采样 + 实时朝向旋转累加 + 起始高度锁定) -> SlidePhase (继承末端速度 + Slide 参数缩放 + 重力 + 水平速度随朝向偏转)
--   2. 四段连飞衔接：空中随时触发下一段 (1 -> 2 -> 3 -> 4 段)，自动重置曲线与序列号 seqId
--   3. 空中平滑转向与反向急停：移动输入驱动 Yaw 平滑转向；输入方向与当前朝向夹角 > 170° (或按 C 键) 立即触发 Retreat 中断曲线转自由下落
--   4. 千斤坠 (Smash2Land)：空中按 X 键蓄力停顿后高速垂直下砸并产生落地气浪
--   5. 地形碰撞与落地滑步 (SendSlipSkill)：前向防穿墙射线 + 轨迹地面着陆检测 + 高速平缓着陆自动衔接向前滑步
--   6. 动态轻功 UI 面板切换 (SwitchFlySkillUi / RestoreNormalSkillUi) + 第三方玩家 4 阶 Bezier 插值 (UpdateOtherPlayer)

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local localPlayer = Players.LocalPlayer
local bigFlyFolder = ReplicatedStorage:WaitForChild("BigFly")
local remotesFolder = bigFlyFolder:WaitForChild("FlyRemotes")

local FlyConfig = require(bigFlyFolder:WaitForChild("FlyConfig"))
local Spline3D = require(bigFlyFolder:WaitForChild("Spline3D"))
local FlyAnimator = require(bigFlyFolder:WaitForChild("FlyAnimator"))

local StartStageEvent = remotesFolder:WaitForChild("StartStageEvent") :: RemoteEvent
local SyncSlideEvent = remotesFolder:WaitForChild("SyncSlideEvent") :: RemoteEvent
local StopFlyEvent = remotesFolder:WaitForChild("StopFlyEvent") :: RemoteEvent

-- ==========================================
-- 第一方 MoveStateFly 状态数据
-- ==========================================
type FlyPhase = "None" | "CurvePhase" | "SlidePhase" | "Smashing" | "SmashRecover" | "Slipping"

local SMASH_RECOVER_DURATION = 0.34
local RETREAT_POSE_DURATION = 0.36

local state = {
	phase = "None" :: FlyPhase,
	stageIndex = 0,
	sequenceId = 0,
	hasSentStopMsg = true,

	isSprinting = false,

	spline = nil :: Spline3D.Spline3DObject?,
	accumulateTime = 0.0,
	lastAccSyncTime = -1.0,
	isAnimationEnd = false,

	startPos = Vector3.zero, -- 当前段起飞时的角色中心世界坐标
	lastSamplePos = Vector3.zero, -- 上一帧曲线局部采样点
	yaw = 0.0, -- 当前水平朝向弧度 (atan2(-look.X, -look.Z)，即绕 Y 轴 CFrame.Angles(0, yaw, 0))
	turnRate = 0.0, -- 当前转向角速度 (rad/s)
	visualRoll = 0.0, -- 转向侧倾视觉角
	visualPitch = 0.0, -- 俯仰视觉角

	velocity = Vector3.zero,
	curveEndVelocity = Vector3.zero,
	gravity = 9.8 * FlyConfig.METER_TO_STUD,
	horSpeedMax = 50.0 * FlyConfig.METER_TO_STUD,
	verSpeedMax = 200.0 * FlyConfig.METER_TO_STUD,
	enterSlideSyncFlag = false,

	retreatPoseTimer = 0.0,

	smashTimer = 0.0,
	smashTargetPos = Vector3.zero,
	smashRecoverTimer = 0.0,

	slipTimer = 0.0,
	slipInitialVel = Vector3.zero,
}

-- 角色引用、骨骼动画器与特效实例
local currentChar: Model? = nil
local currentHumanoid: Humanoid? = nil
local currentRoot: BasePart? = nil
local mainRigAnimator: FlyAnimator.RigAnimator? = nil
local trailInstances: { Trail } = {}
local rayParams = RaycastParams.new()
rayParams.FilterType = Enum.RaycastFilterType.Exclude
rayParams.IgnoreWater = false

-- UI 引用
local uiRefs: {
	normalBar: Frame?,
	flyBar: Frame?,
	sprintBtn: TextButton?,
	startFlyBtn: TextButton?,
	nextStageBtn: TextButton?,
	smashBtn: TextButton?,
	retreatBtn: TextButton?,
	statusLabel: TextLabel?,
	stageDots: { Frame },
} =
	{
		stageDots = {},
	}

-- ==========================================
-- 数学与几何辅助函数
-- ==========================================
local function yawToForward(yaw: number): Vector3
	-- Roblox CFrame.Angles(0, yaw, 0).LookVector = (-sin(yaw), 0, -cos(yaw))
	return Vector3.new(-math.sin(yaw), 0, -math.cos(yaw))
end

local function yawToRight(yaw: number): Vector3
	-- Roblox CFrame.Angles(0, yaw, 0).RightVector = (cos(yaw), 0, -sin(yaw))
	return Vector3.new(math.cos(yaw), 0, -math.sin(yaw))
end

local function dirToYaw(dir: Vector3): number
	return math.atan2(-dir.X, -dir.Z)
end

local function deltaAngleRad(fromRad: number, toRad: number): number
	local diff = (toRad - fromRad + math.pi) % (2 * math.pi) - math.pi
	return diff
end

local function lerpAngleRad(fromRad: number, toRad: number, alpha: number): number
	return fromRad + deltaAngleRad(fromRad, toRad) * math.clamp(alpha, 0, 1)
end

local function getStandingCenterOffset(hum: Humanoid, root: BasePart): number
	-- R15 / R6 角色站立时 RootPart 中心距离地面的高度
	return hum.HipHeight + root.Size.Y * 0.5
end

-- ==========================================
-- 视觉特效：破风飘带、起跳气劲环、千斤坠震地波
-- ==========================================
local function setTrailsEnabled(enabled: boolean)
	for _, tr in ipairs(trailInstances) do
		if tr and tr.Parent then
			tr.Enabled = enabled
		end
	end
end

local function setupCharacterTrails(char: Model)
	table.clear(trailInstances)
	local limbNames = { "LeftHand", "RightHand", "LeftFoot", "RightFoot", "Left Arm", "Right Arm" }
	for _, name in ipairs(limbNames) do
		local part = char:FindFirstChild(name)
		if part and part:IsA("BasePart") then
			local a0 = Instance.new("Attachment")
			a0.Name = "BigFlyAtt0"
			a0.Position = Vector3.new(0, 0.35, 0)
			a0.Parent = part

			local a1 = Instance.new("Attachment")
			a1.Name = "BigFlyAtt1"
			a1.Position = Vector3.new(0, -0.35, 0)
			a1.Parent = part

			local trail = Instance.new("Trail")
			trail.Name = "BigFlyWindTrail"
			trail.Attachment0 = a0
			trail.Attachment1 = a1
			trail.Lifetime = 0.32
			trail.MinLength = 0.05
			trail.FaceCamera = true
			trail.LightEmission = 0.6
			trail.Color = ColorSequence.new({
				ColorSequenceKeypoint.new(0, Color3.fromRGB(190, 235, 255)),
				ColorSequenceKeypoint.new(1, Color3.fromRGB(120, 195, 255)),
			})
			trail.Transparency = NumberSequence.new({
				NumberSequenceKeypoint.new(0, 0.25),
				NumberSequenceKeypoint.new(0.6, 0.65),
				NumberSequenceKeypoint.new(1, 1.0),
			})
			trail.WidthScale = NumberSequence.new({
				NumberSequenceKeypoint.new(0, 1.0),
				NumberSequenceKeypoint.new(1, 0.0),
			})
			trail.Enabled = false
			trail.Parent = part
			table.insert(trailInstances, trail)
		end
	end
end

local function spawnWindRingEffect(pos: Vector3, upDir: Vector3, scale: number, color: Color3)
	local ring = Instance.new("Part")
	ring.Name = "QingGongWindRing"
	ring.Anchored = true
	ring.CanCollide = false
	ring.CanQuery = false
	ring.CanTouch = false
	ring.Shape = Enum.PartType.Cylinder
	ring.Material = Enum.Material.Neon
	ring.Color = color
	ring.Transparency = 0.25
	ring.Size = Vector3.new(0.35, 2.5 * scale, 2.5 * scale)
	-- Cylinder 的轴向是局部 X 轴，将其对齐到 upDir
	ring.CFrame = CFrame.lookAt(pos, pos + upDir) * CFrame.Angles(0, math.rad(90), 0)
	ring.Parent = Workspace

	local targetSize = Vector3.new(0.08, 16 * scale, 16 * scale)
	local tw = TweenService:Create(
		ring,
		TweenInfo.new(0.38, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{ Size = targetSize, Transparency = 1.0 }
	)
	tw:Play()
	tw.Completed:Connect(function()
		ring:Destroy()
	end)
end

local function updateCameraFOV(targetFov: number)
	local cam = Workspace.CurrentCamera
	if not cam then
		return
	end
	TweenService:Create(cam, TweenInfo.new(0.28, Enum.EasingStyle.Sine, Enum.EasingDirection.Out), {
		FieldOfView = targetFov,
	}):Play()
end

-- ==========================================
-- UI 更新与面板切换 (对应 SwitchFlySkillUi / RestoreNormalSkillUi)
-- ==========================================
local function refreshSkillUI()
	local inFlyUI = (state.phase == "CurvePhase" or state.phase == "SlidePhase" or state.phase == "Smashing")
	if uiRefs.normalBar then
		uiRefs.normalBar.Visible = not inFlyUI
	end
	if uiRefs.flyBar then
		uiRefs.flyBar.Visible = inFlyUI
	end

	if uiRefs.sprintBtn then
		uiRefs.sprintBtn.Text = if state.isSprinting then "疾跑中 [Shift]" else "疾跑 [Shift]"
		uiRefs.sprintBtn.BackgroundColor3 = if state.isSprinting
			then Color3.fromRGB(45, 135, 195)
			else Color3.fromRGB(38, 48, 62)
	end

	if uiRefs.nextStageBtn then
		if state.stageIndex < FlyConfig.MAX_STAGE then
			local nextCfg = FlyConfig.GetStage(state.stageIndex + 1)
			local sub = if nextCfg then nextCfg.subTitle else ""
			uiRefs.nextStageBtn.Text = string.format("%d段 · %s\n[F / 空格]", state.stageIndex + 1, sub)
			uiRefs.nextStageBtn.AutoButtonColor = true
			uiRefs.nextStageBtn.BackgroundColor3 = Color3.fromRGB(36, 128, 196)
		else
			uiRefs.nextStageBtn.Text = "四段已满\n御风巡航"
			uiRefs.nextStageBtn.AutoButtonColor = false
			uiRefs.nextStageBtn.BackgroundColor3 = Color3.fromRGB(65, 75, 90)
		end
	end

	for i, dot in ipairs(uiRefs.stageDots) do
		dot.BackgroundColor3 = if i <= state.stageIndex
			then Color3.fromRGB(115, 225, 255)
			else Color3.fromRGB(55, 65, 80)
	end
end

local function updateStatusHUD()
	local label = uiRefs.statusLabel
	if not label then
		return
	end
	if state.phase == "None" then
		label.Text = string.format(
			"状态: 地面常态%s  |  按 [F] 释放大轻功（空中连按最多 4 段）",
			if state.isSprinting then " (疾跑中)" else ""
		)
	else
		local cfg = FlyConfig.GetStage(state.stageIndex)
		local stageTitle = if cfg then cfg.name else "-"
		local speedMeters = state.velocity.Magnitude / FlyConfig.METER_TO_STUD
		label.Text = string.format("%s  |  阶段: %s  |  速度: %.1f m/s", stageTitle, state.phase, speedMeters)
	end
end

-- ==========================================
-- 物理碰撞检测 (对应 PreProcessNextPos + CurNaviMap.TryFlyOver)
-- ==========================================
local function preProcessNextPos(lastPos: Vector3, tmpNextPos: Vector3): Vector3
	local ret = tmpNextPos
	local horizDelta = Vector3.new(tmpNextPos.X - lastPos.X, 0, tmpNextPos.Z - lastPos.Z)
	local horizDist = horizDelta.Magnitude
	if horizDist > 0.01 then
		local horizDir = horizDelta / horizDist
		local wallRadius = 1.6
		local hit = Workspace:Raycast(lastPos, horizDir * (horizDist + wallRadius), rayParams)
		-- 若前方撞到陡峭墙面(法线 Y < 0.55)，阻挡水平穿透但保留垂直方向高度 (与 PreProcessNextPos 一致)
		if hit and hit.Instance.CanCollide and hit.Normal.Y < 0.55 then
			local safeDist = math.max(0, hit.Distance - wallRadius)
			local blockedXZ = lastPos + horizDir * safeDist
			ret = Vector3.new(blockedXZ.X, tmpNextPos.Y, blockedXZ.Z)
		end
	end
	return ret
end

local function tryFlyOver(lastPos: Vector3, targetPos: Vector3, standOffset: number): (boolean, Vector3, RaycastResult?)
	-- 检测脚底轨迹是否接触地面或水面
	local footLast = lastPos - Vector3.new(0, standOffset * 0.85, 0)
	local footTarget = targetPos - Vector3.new(0, standOffset, 0)
	local seg = footTarget - footLast

	if seg.Magnitude > 1e-4 then
		local hit = Workspace:Raycast(footLast, seg, rayParams)
		if hit and (hit.Instance.CanCollide or hit.Material == Enum.Material.Water) then
			-- 起飞上升初期如果只是擦到脚下起跳面且正在快速上升，允许起飞
			local movingUp = (targetPos.Y - lastPos.Y) > 0.05
			if not (movingUp and state.accumulateTime < 0.15 and hit.Normal.Y > 0.5) then
				if hit.Normal.Y >= 0.45 or hit.Material == Enum.Material.Water then
					local landedCenter = hit.Position + Vector3.new(0, standOffset, 0)
					return false, landedCenter, hit
				else
					-- 擦碰侧面障碍物，沿法线推出，继续飞行
					local pushed = targetPos + hit.Normal * 0.5
					return true, pushed, nil
				end
			end
		end
	end

	return true, targetPos, nil
end

-- ==========================================
-- 网络上报 (对应 MoveStateFly.SyncPosToServer / SendStopReq)
-- ==========================================
local function clampFlyVelocity(v: Vector3): Vector3
	local horiz = Vector3.new(v.X, 0, v.Z)
	if horiz.Magnitude > state.horSpeedMax then
		horiz = horiz.Unit * state.horSpeedMax
	end
	local vy = math.clamp(v.Y, -state.verSpeedMax, state.verSpeedMax)
	return Vector3.new(horiz.X, vy, horiz.Z)
end

local function syncPosToServer(curPos: Vector3)
	if state.enterSlideSyncFlag then
		state.enterSlideSyncFlag = false
	elseif (state.accumulateTime - state.lastAccSyncTime) < FlyConfig.TIME_STEP then
		return
	end
	state.lastAccSyncTime = state.accumulateTime

	local windowPoints: { Vector3 } = { curPos }
	local t = state.accumulateTime / FlyConfig.TIME_STEP
	local simLastPos = curPos
	local simLastPathPos = state.lastSamplePos
	local simVel = state.velocity
	local fwd = yawToForward(state.yaw)
	local right = yawToRight(state.yaw)

	-- 构建 SyncSendWindow = 3 的未来轨迹预测点发给服务器
	for _ = 2, FlyConfig.SYNC_SEND_WINDOW do
		if state.spline and not state.isAnimationEnd and t <= state.spline.TMax then
			if t + 1.0 > state.spline.TMax then
				t = state.spline.TMax
			else
				t += 1.0
			end
			local samplePos = state.spline:GetLinearPoint(t)
			local deltaLocal = samplePos - simLastPathPos
			simLastPathPos = samplePos

			local worldHoriz = right * deltaLocal.X + fwd * deltaLocal.Z
			local nextP =
				Vector3.new(simLastPos.X + worldHoriz.X, state.startPos.Y + samplePos.Y, simLastPos.Z + worldHoriz.Z)
			simLastPos = nextP
			table.insert(windowPoints, nextP)
		else
			local nextVel = Vector3.new(simVel.X, simVel.Y - state.gravity * FlyConfig.TIME_STEP, simVel.Z)
			nextVel = clampFlyVelocity(nextVel)
			local avgVel = (simVel + nextVel) * 0.5
			local nextP = simLastPos + avgVel * FlyConfig.TIME_STEP
			simVel = nextVel
			simLastPos = nextP
			table.insert(windowPoints, nextP)
		end
	end

	local mode = if state.isAnimationEnd then "Slide" else "ExportPath"
	SyncSlideEvent:FireServer(state.sequenceId, mode, windowPoints, state.yaw)
end

local function sendStopReq(landPos: Vector3, reason: string)
	if state.hasSentStopMsg then
		return
	end
	state.hasSentStopMsg = true
	StopFlyEvent:FireServer(state.sequenceId, landPos, state.yaw, reason)
end

-- ==========================================
-- 状态机转换：进入曲线、转自由下落、急停、千斤坠、落地滑步与退出
-- ==========================================
local function setHumanoidPhysicsControl(active: boolean)
	local hum = currentHumanoid
	local root = currentRoot
	if not hum or not root then
		return
	end

	if active then
		hum.AutoRotate = false
		hum:SetStateEnabled(Enum.HumanoidStateType.GettingUp, false)
		hum:SetStateEnabled(Enum.HumanoidStateType.Freefall, false)
		hum:ChangeState(Enum.HumanoidStateType.Physics)
		root.Anchored = true
		root.AssemblyLinearVelocity = Vector3.zero
		root.AssemblyAngularVelocity = Vector3.zero
	else
		root.Anchored = false
		root.AssemblyLinearVelocity = Vector3.zero
		root.AssemblyAngularVelocity = Vector3.zero
		hum:SetStateEnabled(Enum.HumanoidStateType.GettingUp, true)
		hum:SetStateEnabled(Enum.HumanoidStateType.Freefall, true)
		hum.PlatformStand = false
		hum.AutoRotate = true
		hum:ChangeState(Enum.HumanoidStateType.Running)
		hum.WalkSpeed = if state.isSprinting then FlyConfig.SPRINT_WALK_SPEED else FlyConfig.NORMAL_WALK_SPEED
	end
end

-- 对应 MoveStateFly.SetSlideParam + OnFlySlidePhase
local function enterSlidePhase(applySlideFactor: boolean)
	if state.phase ~= "CurvePhase" then
		return
	end

	state.phase = "SlidePhase"
	state.isAnimationEnd = true
	state.enterSlideSyncFlag = true

	-- SetCurveEndVelocityAsDownInitVelocity
	if state.curveEndVelocity.Magnitude > 0 then
		state.velocity = state.curveEndVelocity
		state.curveEndVelocity = Vector3.zero
	end

	local cfg = FlyConfig.GetStage(state.stageIndex)
	if cfg and applySlideFactor then
		local slide = cfg.slide
		state.gravity = slide.gravity
		state.horSpeedMax = slide.speedHMax
		state.verSpeedMax = slide.speedVMax

		local horiz = Vector3.new(state.velocity.X, 0, state.velocity.Z) * slide.speedHFactor
		if horiz.Magnitude > state.horSpeedMax then
			horiz = horiz.Unit * state.horSpeedMax
		end
		local vy = state.velocity.Y
		if slide.speedVInit ~= 0 then
			vy = -slide.speedVInit
		end
		vy = math.clamp(vy, -state.verSpeedMax, state.verSpeedMax)
		state.velocity = Vector3.new(horiz.X, vy, horiz.Z)
	end

	updateCameraFOV(76)
	refreshSkillUI()
end

-- 完全退出大轻功状态 (对应 MoveStateFly._doExit)
local function exitFlyState(landPos: Vector3, reason: string)
	local root = currentRoot
	if root then
		root.CFrame = CFrame.new(landPos) * CFrame.Angles(0, state.yaw, 0)
		root.AssemblyLinearVelocity = Vector3.zero
		root.AssemblyAngularVelocity = Vector3.zero
	end

	sendStopReq(landPos, reason)

	state.phase = "None"
	state.stageIndex = 0
	state.spline = nil
	state.isAnimationEnd = false
	state.velocity = Vector3.zero
	state.curveEndVelocity = Vector3.zero
	state.retreatPoseTimer = 0.0
	state.turnRate = 0
	state.retreatPoseTimer = 0
	state.visualPitch = 0
	state.visualRoll = 0

	setTrailsEnabled(false)
	setHumanoidPhysicsControl(false)
	updateCameraFOV(70)
	refreshSkillUI()
	updateStatusHUD()
end

-- 落地判定并尝试触发大轻功专属落地滑步 / 千斤坠震地收招 (对应 MoveStateFly.SendSlipSkill)
local function handleTouchGround(landPos: Vector3, isSmash: boolean)
	if isSmash then
		sendStopReq(landPos, "SmashLand")
		spawnWindRingEffect(landPos - Vector3.new(0, 2.2, 0), Vector3.yAxis, 1.5, Color3.fromRGB(255, 215, 130))
		state.phase = "SmashRecover"
		state.smashRecoverTimer = 0.0
		state.velocity = Vector3.zero
		state.visualPitch = 0
		state.visualRoll = 0
		if currentRoot then
			currentRoot.CFrame = CFrame.new(landPos) * CFrame.Angles(0, state.yaw, 0)
		end
		setTrailsEnabled(false)
		updateCameraFOV(72)
		refreshSkillUI()
		return
	end

	local speed = state.velocity.Magnitude
	local horizSpeed = Vector3.new(state.velocity.X, 0, state.velocity.Z).Magnitude
	local pitchDeg = math.abs(math.deg(math.atan2(state.velocity.Y, math.max(horizSpeed, 0.001))))

	-- 满足大轻功落地滑步条件：速度 >= 12m/s 且着陆俯仰角 < 65°
	if speed >= FlyConfig.SLIP_MIN_SPEED and pitchDeg < FlyConfig.SLIP_MAX_PITCH_DEG then
		sendStopReq(landPos, "SlipLand")
		state.phase = "Slipping"
		state.slipTimer = 0.0
		local fwd = yawToForward(state.yaw)
		state.slipInitialVel = fwd * math.clamp(horizSpeed * 0.85, 28, 75)
		spawnWindRingEffect(landPos - Vector3.new(0, 2.2, 0), Vector3.yAxis, 0.75, Color3.fromRGB(185, 235, 255))
		updateCameraFOV(72)
		refreshSkillUI()
		return
	end

	exitFlyState(landPos, "NormalLand")
end

-- 触发或续接下一段大轻功 (对应 OnEffectExportPath -> TransToFly -> SetPathId)
local function tryCastBigFlyStage()
	local hum = currentHumanoid
	local root = currentRoot
	if not hum or not root or hum.Health <= 0 then
		return
	end

	if state.phase == "Smashing" then
		return
	end

	local nextStage = 1
	if state.phase == "CurvePhase" or state.phase == "SlidePhase" then
		if state.stageIndex >= FlyConfig.MAX_STAGE then
			return
		end
		nextStage = state.stageIndex + 1
	elseif state.phase == "Slipping" or state.phase == "SmashRecover" then
		nextStage = 1
	end

	local stageCfg = FlyConfig.GetStage(nextStage)
	if not stageCfg then
		return
	end

	-- 计算起飞初始朝向：优先取当前移动输入方向；若无输入，第 1 段取相机水平朝向 (SD_CAMERA)，后续段保持当前飞行朝向
	local moveDir = hum.MoveDirection
	if moveDir.Magnitude > 0.1 then
		state.yaw = dirToYaw(Vector3.new(moveDir.X, 0, moveDir.Z).Unit)
	elseif nextStage == 1 then
		local cam = Workspace.CurrentCamera
		if cam then
			local camLook = cam.CFrame.LookVector
			local flatLook = Vector3.new(camLook.X, 0, camLook.Z)
			if flatLook.Magnitude > 0.05 then
				state.yaw = dirToYaw(flatLook.Unit)
			else
				state.yaw = dirToYaw(root.CFrame.LookVector)
			end
		else
			state.yaw = dirToYaw(root.CFrame.LookVector)
		end
	end

	-- 递增轻功序列号 seqId
	state.sequenceId += 1
	state.hasSentStopMsg = false
	state.stageIndex = nextStage
	state.phase = "CurvePhase"

	-- 重置当前段曲线采样数据 (MoveStateFly.Reset + SetFlyPath)
	state.spline = Spline3D.new(stageCfg.points)
	state.accumulateTime = 0.0
	state.lastAccSyncTime = -1.0
	state.isAnimationEnd = false
	state.startPos = root.Position
	state.lastSamplePos = Vector3.zero
	state.velocity = Vector3.zero
	state.curveEndVelocity = Vector3.zero

	state.gravity = stageCfg.slide.gravity
	state.horSpeedMax = stageCfg.slide.speedHMax
	state.verSpeedMax = stageCfg.slide.speedVMax

	setHumanoidPhysicsControl(true)
	setTrailsEnabled(true)

	-- 播放破风气环与镜头广角拉伸
	local fwd = yawToForward(state.yaw)
	spawnWindRingEffect(
		root.Position - fwd * 1.5,
		if nextStage <= 2 then Vector3.yAxis else fwd,
		0.8 + nextStage * 0.18,
		Color3.fromRGB(155, 225, 255)
	)
	updateCameraFOV(74 + nextStage * 3.5)

	StartStageEvent:FireServer(state.sequenceId, nextStage, state.startPos, state.yaw)
	refreshSkillUI()
	updateStatusHUD()
end

-- 触发急停下落 (对应 MainPlayerController.ProcessFlyControl 中 RetreatSkill)
local function triggerRetreatDrop()
	if state.phase == "CurvePhase" then
		-- 急停时衰减水平惯性并立即转入自由下落 + 播放双掌前推刹停动作
		state.retreatPoseTimer = RETREAT_POSE_DURATION
		state.curveEndVelocity = Vector3.new(
			state.curveEndVelocity.X * 0.35,
			math.min(state.curveEndVelocity.Y, 0),
			state.curveEndVelocity.Z * 0.35
		)
		enterSlidePhase(false)
	elseif state.phase == "SlidePhase" then
		state.retreatPoseTimer = RETREAT_POSE_DURATION
		state.velocity = Vector3.new(state.velocity.X * 0.3, math.min(state.velocity.Y, -10), state.velocity.Z * 0.3)
		state.enterSlideSyncFlag = true
	end
end

-- 触发千斤坠 (对应 SkillEventHandler.OnSmath -> MoveStateFly.Smash2Land)
local function triggerSmash2Land()
	local hum = currentHumanoid
	local root = currentRoot
	if not hum or not root then
		return
	end
	if state.phase ~= "CurvePhase" and state.phase ~= "SlidePhase" then
		return
	end

	local standOffset = getStandingCenterOffset(hum, root)
	local downHit = Workspace:Raycast(root.Position, Vector3.new(0, -2000, 0), rayParams)
	local groundCenterY = if downHit then (downHit.Position.Y + standOffset) else standOffset
	if (root.Position.Y - groundCenterY) < FlyConfig.SMASH_MIN_HEIGHT then
		return
	end

	state.phase = "Smashing"
	state.smashTimer = 0.0
	state.smashTargetPos = Vector3.new(root.Position.X, groundCenterY, root.Position.Z)
	state.velocity = Vector3.zero
	spawnWindRingEffect(root.Position, Vector3.yAxis, 0.9, Color3.fromRGB(255, 220, 140))
	updateCameraFOV(82)
	refreshSkillUI()
end

-- ==========================================
-- 空中摇杆/按键转向与 >170° 反向急停 (对应 MainPlayerController.ProcessFlyControl)
-- ==========================================
local function processFlyInputControl(dt: number)
	local hum = currentHumanoid
	if not hum then
		return
	end

	local moveDir = hum.MoveDirection
	local flatInput = Vector3.new(moveDir.X, 0, moveDir.Z)
	if flatInput.Magnitude < 0.05 then
		state.turnRate = state.turnRate + (0 - state.turnRate) * math.min(1, dt * 8)
		state.visualRoll = state.visualRoll + (0 - state.visualRoll) * math.min(1, dt * 6)
		return
	end

	local targetYaw = dirToYaw(flatInput.Unit)
	local angleDiffDeg = math.abs(math.deg(deltaAngleRad(state.yaw, targetYaw)))

	-- 还原经典手感：移动输入与当前飞行朝向夹角 > 170° 时自动急停下落
	if angleDiffDeg > FlyConfig.RETREAT_ANGLE_DEG then
		triggerRetreatDrop()
		return
	end

	local turnSpeed = if state.phase == "CurvePhase" then FlyConfig.CURVE_TURN_SPEED else FlyConfig.SLIDE_TURN_SPEED
	local prevYaw = state.yaw
	state.yaw = lerpAngleRad(state.yaw, targetYaw, dt * turnSpeed)

	local yawRate = deltaAngleRad(prevYaw, state.yaw) / math.max(dt, 1e-4)
	state.turnRate = yawRate
	local targetRoll = math.clamp(-yawRate * 0.14, -math.rad(18), math.rad(18))
	state.visualRoll = state.visualRoll + (targetRoll - state.visualRoll) * math.min(1, dt * 8)
end

-- ==========================================
-- 第一方每帧更新 (对应 MoveStateFly.UpdateMainPlayer)
-- ==========================================
local function applyCharacterPose(pos: Vector3, dt: number)
	local root = currentRoot
	if not root then
		return
	end

	local horizSpeed = Vector3.new(state.velocity.X, 0, state.velocity.Z).Magnitude
	local targetPitch = 0.0
	-- 骨骼层已由 FlyAnimator 驱动各阶段专属姿态，RootPart 仅叠加轻柔的轨迹切线倾角
	if state.velocity.Magnitude > 5 and (state.phase == "CurvePhase" or state.phase == "SlidePhase") then
		targetPitch =
			math.clamp(math.atan2(state.velocity.Y, math.max(horizSpeed, 1.0)) * 0.16, -math.rad(16), math.rad(16))
	end
	state.visualPitch = state.visualPitch + (targetPitch - state.visualPitch) * math.min(1, dt * 10)

	root.CFrame = CFrame.new(pos)
		* CFrame.Angles(0, state.yaw, 0)
		* CFrame.Angles(state.visualPitch, 0, state.visualRoll)
	root.AssemblyLinearVelocity = Vector3.zero
	root.AssemblyAngularVelocity = Vector3.zero
end

local function updateMainPlayerFly(dt: number)
	local hum = currentHumanoid
	local root = currentRoot
	if not hum or not root or hum.Health <= 0 then
		if state.phase ~= "None" then
			state.phase = "None"
			setTrailsEnabled(false)
			refreshSkillUI()
		end
		return
	end

	if state.phase == "None" then
		return
	end

	local standOffset = getStandingCenterOffset(hum, root)

	-- 1. 千斤坠阶段 (UpdateSmash + DoSmash)
	if state.phase == "Smashing" then
		state.smashTimer += dt
		if state.smashTimer < FlyConfig.SMASH_DELAY then
			-- 空中短暂凝滞蓄势
			applyCharacterPose(root.Position, dt)
			return
		end

		local curPos = root.Position
		local stepDown = FlyConfig.SMASH_SPEED * dt
		local nextY = curPos.Y - stepDown
		if nextY <= state.smashTargetPos.Y then
			handleTouchGround(state.smashTargetPos, true)
		else
			state.velocity = Vector3.new(0, -FlyConfig.SMASH_SPEED, 0)
			applyCharacterPose(Vector3.new(curPos.X, nextY, curPos.Z), dt)
		end
		updateStatusHUD()
		return
	end

	-- 1.5 千斤坠震地收招阶段 (SmashRecover)
	if state.phase == "SmashRecover" then
		state.smashRecoverTimer += dt
		local progress = state.smashRecoverTimer / SMASH_RECOVER_DURATION
		applyCharacterPose(state.smashTargetPos, dt)
		-- 后半程若玩家推动移动方向，支持提前收招无缝起跑
		if progress >= 1.0 or (progress > 0.48 and hum.MoveDirection.Magnitude > 0.15) then
			exitFlyState(state.smashTargetPos, "SmashLand")
		end
		updateStatusHUD()
		return
	end

	-- 2. 落地滑步阶段 (SlipSkill 缓冲过渡)
	if state.phase == "Slipping" then
		state.slipTimer += dt
		local progress = math.clamp(state.slipTimer / FlyConfig.SLIP_DURATION, 0, 1)
		local decay = (1.0 - progress) * (1.0 - progress)
		local curVel = state.slipInitialVel * decay
		state.velocity = curVel

		local lastPos = root.Position
		local tmpNext = preProcessNextPos(lastPos, lastPos + curVel * dt)
		-- 贴合地面高度
		local groundHit =
			Workspace:Raycast(tmpNext + Vector3.new(0, 3, 0), Vector3.new(0, -(standOffset + 8), 0), rayParams)
		if groundHit and groundHit.Instance.CanCollide then
			tmpNext = Vector3.new(tmpNext.X, groundHit.Position.Y + standOffset, tmpNext.Z)
		end

		state.visualPitch = 0
		state.visualRoll = 0
		applyCharacterPose(tmpNext, dt)

		if progress >= 1.0 or hum.MoveDirection.Magnitude > 0.2 and progress > 0.45 then
			exitFlyState(tmpNext, "SlipEnd")
		end
		updateStatusHUD()
		return
	end

	-- 3. 常规飞行 (CurvePhase 与 SlidePhase)
	state.accumulateTime += dt
	if state.retreatPoseTimer > 0 then
		state.retreatPoseTimer = math.max(0, state.retreatPoseTimer - dt)
	end
	processFlyInputControl(dt)

	local lastPos = root.Position

	if state.phase == "CurvePhase" and state.spline ~= nil then
		local t = state.accumulateTime / FlyConfig.TIME_STEP
		local reachedCurveEnd = false
		if t >= state.spline.TMax then
			t = state.spline.TMax
			reachedCurveEnd = true
		end

		-- 线性采样当前点 (MoveStateFly.cs:1918)
		local samplePos = state.spline:GetLinearPoint(t)
		local instantaneousDelta = samplePos - state.lastSamplePos
		state.lastSamplePos = samplePos

		-- 水平增量随角色当前朝向旋转，Y 轴严格取 startPos.Y + samplePos.Y (MoveStateFly.cs:1926-1934)
		local fwd = yawToForward(state.yaw)
		local right = yawToRight(state.yaw)
		local worldHorizDelta = right * instantaneousDelta.X + fwd * instantaneousDelta.Z
		local tmpNextPos =
			Vector3.new(lastPos.X + worldHorizDelta.X, state.startPos.Y + samplePos.Y, lastPos.Z + worldHorizDelta.Z)

		tmpNextPos = preProcessNextPos(lastPos, tmpNextPos)
		local canFly, nextPos = tryFlyOver(lastPos, tmpNextPos, standOffset)

		local v = (nextPos - lastPos) / math.max(dt, 1e-4)
		state.velocity = v
		if v.Magnitude > 0.01 then
			state.curveEndVelocity = v
		end

		applyCharacterPose(nextPos, dt)

		if not canFly then
			handleTouchGround(nextPos, false)
			return
		end

		syncPosToServer(nextPos)

		if reachedCurveEnd then
			enterSlidePhase(true)
		end
	elseif state.phase == "SlidePhase" then
		-- 自由下落阶段：将水平速度向量旋转对齐至角色当前朝向 (MoveStateFly.cs:2085-2093)
		local horizVel = Vector3.new(state.velocity.X, 0, state.velocity.Z)
		local finalVelocity = state.velocity
		if horizVel.Magnitude > 0.05 then
			local alignedHoriz = yawToForward(state.yaw) * horizVel.Magnitude
			finalVelocity = Vector3.new(alignedHoriz.X, state.velocity.Y, alignedHoriz.Z)
		end

		local tmpNextPos = lastPos + finalVelocity * dt
		tmpNextPos = preProcessNextPos(lastPos, tmpNextPos)
		local canFly, nextPos = tryFlyOver(lastPos, tmpNextPos, standOffset)

		-- 重力更新与限幅 (UpdateVelocityY + ClampVelocity)
		local nextVel = Vector3.new(finalVelocity.X, finalVelocity.Y - state.gravity * dt, finalVelocity.Z)
		state.velocity = clampFlyVelocity(nextVel)

		applyCharacterPose(nextPos, dt)

		if not canFly then
			handleTouchGround(nextPos, false)
			return
		end

		syncPosToServer(nextPos)
	end

	updateStatusHUD()
end

-- ==========================================
-- 第三方玩家轻功平滑插值 (对应 MoveStateFly.UpdateOtherPlayer)
-- ==========================================
type RemoteFlyNode = {
	time: number,
	pos: Vector3,
}

type RemotePlayerFly = {
	seqId: number,
	stageIndex: number,
	mode: string,
	startPos: Vector3,
	lastSamplePos: Vector3,
	accTime: number,
	yaw: number,
	turnRate: number,
	velocity: Vector3,
	localSpline: Spline3D.Spline3DObject?,
	recvFirstFlag: boolean,
	hasValidPoint: boolean,
	newPaths: boolean,
	flyPaths: { RemoteFlyNode },
	predictSpline: Spline3D.Spline3DObject?,
	splineSampleTime: number,
}

local remoteFliers: { [Player]: RemotePlayerFly } = {}
local remoteAnimators: { [Player]: { char: Model, anim: FlyAnimator.RigAnimator, smashRecover: number } } = {}

local function getOrCreateRemoteAnimator(
	plr: Player
): { char: Model, anim: FlyAnimator.RigAnimator, smashRecover: number }?
	local char = plr.Character
	if not char then
		return nil
	end
	local entry = remoteAnimators[plr]
	if entry and entry.char == char then
		return entry
	end
	local anim = FlyAnimator.new(char)
	if not anim then
		return nil
	end
	local newEntry = { char = char, anim = anim, smashRecover = 0 }
	remoteAnimators[plr] = newEntry
	return newEntry
end

StartStageEvent.OnClientEvent:Connect(
	function(sender: Player, seqId: number, stageIndex: number, startPos: Vector3, yaw: number)
		if sender == localPlayer then
			return
		end
		local cfg = FlyConfig.GetStage(stageIndex)
		remoteFliers[sender] = {
			seqId = seqId,
			stageIndex = stageIndex,
			mode = "ExportPath",
			startPos = startPos,
			lastSamplePos = Vector3.zero,
			accTime = 0,
			yaw = yaw,
			turnRate = 0,
			velocity = Vector3.zero,
			localSpline = if cfg then Spline3D.new(cfg.points) else nil,
			recvFirstFlag = true,
			hasValidPoint = false,
			newPaths = false,
			flyPaths = {},
			predictSpline = nil,
			splineSampleTime = 0,
		}
	end
)

SyncSlideEvent.OnClientEvent:Connect(
	function(sender: Player, seqId: number, mode: string, points: { Vector3 }, yaw: number, serverTimestamp: number)
		if sender == localPlayer then
			return
		end
		local rf = remoteFliers[sender]
		if not rf or seqId < rf.seqId then
			return
		end

		table.clear(rf.flyPaths)
		rf.mode = mode
		rf.yaw = yaw

		local ignoreFirst = false
		if rf.recvFirstFlag then
			ignoreFirst = true
			rf.recvFirstFlag = false
		end

		for i, pt in ipairs(points) do
			if not (i == 1 and ignoreFirst) then
				table.insert(rf.flyPaths, {
					time = serverTimestamp + (i - 1) * FlyConfig.TIME_STEP,
					pos = pt,
				})
			end
		end
		if #rf.flyPaths > 0 then
			rf.hasValidPoint = true
			rf.newPaths = true
		end
	end
)

StopFlyEvent.OnClientEvent:Connect(
	function(sender: Player, seqId: number, landPos: Vector3, yaw: number, reason: string)
		if sender == localPlayer then
			return
		end
		local rf = remoteFliers[sender]
		if rf and seqId < rf.seqId then
			return
		end
		remoteFliers[sender] = nil

		local char = sender.Character
		local root = if char then char:FindFirstChild("HumanoidRootPart") else nil
		if root and root:IsA("BasePart") then
			root.CFrame = CFrame.new(landPos) * CFrame.Angles(0, yaw, 0)
			if reason == "SmashLand" then
				spawnWindRingEffect(landPos - Vector3.new(0, 2.2, 0), Vector3.yAxis, 1.3, Color3.fromRGB(255, 215, 130))
				local entry = getOrCreateRemoteAnimator(sender)
				if entry then
					entry.smashRecover = SMASH_RECOVER_DURATION
				end
			end
		end
	end
)

local function updateRemotePlayers(dt: number)
	local now = Workspace:GetServerTimeNow()
	for player, rf in pairs(remoteFliers) do
		local char = player.Character
		local root = if char then char:FindFirstChild("HumanoidRootPart") else nil
		if not (root and root:IsA("BasePart")) then
			continue
		end

		rf.accTime += dt
		local curPos = root.Position
		local nextCurve = false

		while #rf.flyPaths > 0 and (now + dt) >= rf.flyPaths[1].time do
			table.remove(rf.flyPaths, 1)
			nextCurve = true
		end

		local nextPos = curPos
		-- 收到同步位置点前，先用本地轻功曲线零延迟模拟起跳 (MoveStateFly.cs:2789)
		if not rf.hasValidPoint and rf.localSpline then
			local t = math.min(rf.accTime / FlyConfig.TIME_STEP, rf.localSpline.TMax)
			local sample = rf.localSpline:GetLinearPoint(t)
			local dLocal = sample - rf.lastSamplePos
			rf.lastSamplePos = sample
			local fwd = yawToForward(rf.yaw)
			local right = yawToRight(rf.yaw)
			local horiz = right * dLocal.X + fwd * dLocal.Z
			nextPos = Vector3.new(curPos.X + horiz.X, rf.startPos.Y + sample.Y, curPos.Z + horiz.Z)
			rf.velocity = (nextPos - curPos) / math.max(dt, 1e-4)
		elseif #rf.flyPaths >= 2 then
			-- 同步点数 >= 2 时构建 4 控制点 Bezier 样条平滑插值 (MoveStateFly.cs:2960-3000)
			if rf.newPaths or nextCurve or not rf.predictSpline then
				local halfDelta = math.max((rf.flyPaths[1].time - now) * 0.5, dt)
				local ctrlPts = {
					curPos,
					curPos + rf.velocity * halfDelta,
					rf.flyPaths[1].pos,
					rf.flyPaths[2].pos,
				}
				local ctrlT = {
					0,
					halfDelta,
					math.max(halfDelta + 0.01, rf.flyPaths[1].time - now),
					math.max(halfDelta + 0.02, rf.flyPaths[2].time - now),
				}
				rf.predictSpline = Spline3D.new(ctrlPts, ctrlT)
				rf.newPaths = false
				rf.splineSampleTime = 0
			end
			rf.splineSampleTime += dt
			if rf.predictSpline then
				nextPos = rf.predictSpline:GetBezierPoint(rf.splineSampleTime)
			end
			rf.velocity = (nextPos - curPos) / math.max(dt, 1e-4)
		elseif #rf.flyPaths == 1 then
			local remain = math.max(rf.flyPaths[1].time - now, dt)
			rf.velocity = (rf.flyPaths[1].pos - curPos) / remain
			nextPos = curPos + rf.velocity * dt
		else
			rf.velocity = Vector3.new(rf.velocity.X, rf.velocity.Y - 9.8 * FlyConfig.METER_TO_STUD * dt, rf.velocity.Z)
			nextPos = curPos + rf.velocity * dt
		end

		local flatVel = Vector3.new(rf.velocity.X, 0, rf.velocity.Z)
		if flatVel.Magnitude > 0.7 then
			local prevYaw = rf.yaw
			rf.yaw = lerpAngleRad(rf.yaw, dirToYaw(flatVel.Unit), dt * 4)
			rf.turnRate = deltaAngleRad(prevYaw, rf.yaw) / math.max(dt, 1e-4)
		else
			rf.turnRate = 0
		end
		root.CFrame = CFrame.new(nextPos) * CFrame.Angles(0, rf.yaw, 0)
	end
end

-- ==========================================
-- 构建轻功交互 UI 面板 (地面技能栏 <-> 轻功专属技能栏)
-- ==========================================
local function buildSkillUI()
	local playerGui = localPlayer:WaitForChild("PlayerGui")
	local existing = playerGui:FindFirstChild("BigFlyHudGui")
	if existing then
		existing:Destroy()
	end

	local screenGui = Instance.new("ScreenGui")
	screenGui.Name = "BigFlyHudGui"
	screenGui.ResetOnSpawn = false
	screenGui.IgnoreGuiInset = false
	screenGui.Parent = playerGui

	-- 顶部状态指示条
	local statusBar = Instance.new("Frame")
	statusBar.Name = "StatusBar"
	statusBar.AnchorPoint = Vector2.new(0.5, 0)
	statusBar.Position = UDim2.new(0.5, 0, 0, 12)
	statusBar.Size = UDim2.new(0, 520, 0, 46)
	statusBar.BackgroundColor3 = Color3.fromRGB(18, 24, 34)
	statusBar.BackgroundTransparency = 0.25
	statusBar.Parent = screenGui

	local statusCorner = Instance.new("UICorner")
	statusCorner.CornerRadius = UDim.new(0, 10)
	statusCorner.Parent = statusBar

	local statusStroke = Instance.new("UIStroke")
	statusStroke.Color = Color3.fromRGB(95, 165, 215)
	statusStroke.Transparency = 0.45
	statusStroke.Thickness = 1.2
	statusStroke.Parent = statusBar

	local statusLabel = Instance.new("TextLabel")
	statusLabel.Name = "StatusText"
	statusLabel.Size = UDim2.new(1, -20, 0, 24)
	statusLabel.Position = UDim2.new(0, 10, 0, 4)
	statusLabel.BackgroundTransparency = 1
	statusLabel.Font = Enum.Font.GothamMedium
	statusLabel.TextSize = 14
	statusLabel.TextColor3 = Color3.fromRGB(230, 242, 255)
	statusLabel.Text = ""
	statusLabel.Parent = statusBar
	uiRefs.statusLabel = statusLabel

	-- 4 段指示点
	local dotsHolder = Instance.new("Frame")
	dotsHolder.AnchorPoint = Vector2.new(0.5, 1)
	dotsHolder.Position = UDim2.new(0.5, 0, 1, -6)
	dotsHolder.Size = UDim2.new(0, 140, 0, 10)
	dotsHolder.BackgroundTransparency = 1
	dotsHolder.Parent = statusBar

	local dotsLayout = Instance.new("UIListLayout")
	dotsLayout.FillDirection = Enum.FillDirection.Horizontal
	dotsLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	dotsLayout.Padding = UDim.new(0, 8)
	dotsLayout.Parent = dotsHolder

	table.clear(uiRefs.stageDots)
	for i = 1, FlyConfig.MAX_STAGE do
		local dot = Instance.new("Frame")
		dot.Name = "StageDot_" .. i
		dot.Size = UDim2.new(0, 26, 0, 6)
		dot.BackgroundColor3 = Color3.fromRGB(55, 65, 80)
		dot.Parent = dotsHolder
		local dc = Instance.new("UICorner")
		dc.CornerRadius = UDim.new(1, 0)
		dc.Parent = dot
		table.insert(uiRefs.stageDots, dot)
	end

	local function createActionBtn(
		parent: Instance,
		name: string,
		text: string,
		size: UDim2,
		pos: UDim2,
		bgColor: Color3
	): TextButton
		local btn = Instance.new("TextButton")
		btn.Name = name
		btn.Size = size
		btn.Position = pos
		btn.AnchorPoint = Vector2.new(1, 1)
		btn.BackgroundColor3 = bgColor
		btn.BackgroundTransparency = 0.12
		btn.Font = Enum.Font.GothamBold
		btn.TextSize = 15
		btn.TextColor3 = Color3.fromRGB(245, 250, 255)
		btn.Text = text
		btn.Parent = parent

		local corner = Instance.new("UICorner")
		corner.CornerRadius = UDim.new(1, 0)
		corner.Parent = btn

		local stroke = Instance.new("UIStroke")
		stroke.Color = Color3.fromRGB(160, 220, 255)
		stroke.Transparency = 0.35
		stroke.Thickness = 1.6
		stroke.Parent = btn

		return btn
	end

	-- 地面常态技能栏 (NormalBar)
	local normalBar = Instance.new("Frame")
	normalBar.Name = "NormalSkillArea"
	normalBar.AnchorPoint = Vector2.new(1, 1)
	normalBar.Position = UDim2.new(1, -28, 1, -28)
	normalBar.Size = UDim2.new(0, 240, 0, 120)
	normalBar.BackgroundTransparency = 1
	normalBar.Parent = screenGui
	uiRefs.normalBar = normalBar

	local startFlyBtn = createActionBtn(
		normalBar,
		"FlySkill_18",
		"大轻功\n[F]",
		UDim2.new(0, 96, 0, 96),
		UDim2.new(1, 0, 1, 0),
		Color3.fromRGB(36, 128, 196)
	)
	uiRefs.startFlyBtn = startFlyBtn

	local sprintBtn = createActionBtn(
		normalBar,
		"SpeedUpBtn",
		"疾跑 [Shift]",
		UDim2.new(0, 76, 0, 76),
		UDim2.new(1, -112, 1, -6),
		Color3.fromRGB(38, 48, 62)
	)
	sprintBtn.TextSize = 13
	uiRefs.sprintBtn = sprintBtn

	-- 轻功专属技能栏 (FlySkillArea，对应 CHANGE_SKILLAREA = 2)
	local flyBar = Instance.new("Frame")
	flyBar.Name = "FlySkillArea"
	flyBar.AnchorPoint = Vector2.new(1, 1)
	flyBar.Position = UDim2.new(1, -28, 1, -28)
	flyBar.Size = UDim2.new(0, 320, 0, 150)
	flyBar.BackgroundTransparency = 1
	flyBar.Visible = false
	flyBar.Parent = screenGui
	uiRefs.flyBar = flyBar

	local nextStageBtn = createActionBtn(
		flyBar,
		"NextStageBtn",
		"2段 · 扶摇直上\n[F / 空格]",
		UDim2.new(0, 102, 0, 102),
		UDim2.new(1, 0, 1, 0),
		Color3.fromRGB(36, 128, 196)
	)
	nextStageBtn.TextSize = 14
	uiRefs.nextStageBtn = nextStageBtn

	local smashBtn = createActionBtn(
		flyBar,
		"SmashBtn",
		"千斤坠\n[X]",
		UDim2.new(0, 78, 0, 78),
		UDim2.new(1, -116, 1, -4),
		Color3.fromRGB(185, 115, 42)
	)
	smashBtn.TextSize = 14
	uiRefs.smashBtn = smashBtn

	local retreatBtn = createActionBtn(
		flyBar,
		"RetreatBtn",
		"急停\n[C]",
		UDim2.new(0, 68, 0, 68),
		UDim2.new(1, -206, 1, -8),
		Color3.fromRGB(85, 72, 96)
	)
	retreatBtn.TextSize = 13
	uiRefs.retreatBtn = retreatBtn

	-- 绑定按钮事件
	startFlyBtn.Activated:Connect(function()
		tryCastBigFlyStage()
	end)
	nextStageBtn.Activated:Connect(function()
		tryCastBigFlyStage()
	end)
	smashBtn.Activated:Connect(function()
		triggerSmash2Land()
	end)
	retreatBtn.Activated:Connect(function()
		triggerRetreatDrop()
	end)
	sprintBtn.Activated:Connect(function()
		state.isSprinting = not state.isSprinting
		if currentHumanoid and state.phase == "None" then
			currentHumanoid.WalkSpeed = if state.isSprinting
				then FlyConfig.SPRINT_WALK_SPEED
				else FlyConfig.NORMAL_WALK_SPEED
		end
		refreshSkillUI()
		updateStatusHUD()
	end)

	refreshSkillUI()
	updateStatusHUD()
end

-- ==========================================
-- 角色生命周期与按键绑定 (对应 QsKeyboardMap.DaQingGong 等)
-- ==========================================
local function onCharacterAdded(char: Model)
	currentChar = char
	local hum = char:WaitForChild("Humanoid", 10) :: Humanoid?
	local root = char:WaitForChild("HumanoidRootPart", 10) :: BasePart?
	currentHumanoid = hum
	currentRoot = root

	rayParams.FilterDescendantsInstances = { char }
	state.phase = "None"
	state.stageIndex = 0
	state.isSprinting = false

	if hum then
		hum.WalkSpeed = FlyConfig.NORMAL_WALK_SPEED
		hum.Died:Connect(function()
			if state.phase ~= "None" and root then
				sendStopReq(root.Position, "Died")
				state.phase = "None"
				setTrailsEnabled(false)
				refreshSkillUI()
			end
		end)
	end

	setupCharacterTrails(char)
	mainRigAnimator = FlyAnimator.new(char)
	refreshSkillUI()
	updateStatusHUD()
end

UserInputService.InputBegan:Connect(function(input: InputObject, gameProcessed: boolean)
	if gameProcessed then
		return
	end

	if input.KeyCode == Enum.KeyCode.F then
		tryCastBigFlyStage()
	elseif input.KeyCode == Enum.KeyCode.Space then
		-- 地面空格保留原生跳跃；一旦在大轻功空中，按空格也可方便地续接下一段大轻功
		if state.phase == "CurvePhase" or state.phase == "SlidePhase" then
			tryCastBigFlyStage()
		end
	elseif input.KeyCode == Enum.KeyCode.X then
		triggerSmash2Land()
	elseif input.KeyCode == Enum.KeyCode.C then
		triggerRetreatDrop()
	elseif input.KeyCode == Enum.KeyCode.LeftShift then
		state.isSprinting = not state.isSprinting
		if currentHumanoid and state.phase == "None" then
			currentHumanoid.WalkSpeed = if state.isSprinting
				then FlyConfig.SPRINT_WALK_SPEED
				else FlyConfig.NORMAL_WALK_SPEED
		end
		refreshSkillUI()
		updateStatusHUD()
	end
end)

Players.PlayerRemoving:Connect(function(plr: Player)
	remoteFliers[plr] = nil
	remoteAnimators[plr] = nil
end)

-- ==========================================
-- 骨骼动画每帧驱动 (绑定于 PreSimulation：在内置 Animator 之后覆盖 Transform，无缝衔接)
-- ==========================================
local function stepAllFlyAnimations(dt: number)
	-- 1. 本地主角骨骼动画
	if mainRigAnimator and currentHumanoid then
		local animMode: FlyAnimator.AnimMode = "None"
		local progress = 0.0
		local stageTime = state.accumulateTime
		local stageDur = if state.spline then state.spline.TMax * FlyConfig.TIME_STEP else 1.5

		if state.phase == "CurvePhase" then
			animMode = "CurvePhase"
		elseif state.phase == "SlidePhase" then
			if state.retreatPoseTimer > 0 then
				animMode = "Retreat"
				progress = 1.0 - (state.retreatPoseTimer / RETREAT_POSE_DURATION)
			else
				animMode = "SlidePhase"
			end
		elseif state.phase == "Smashing" then
			animMode = "Smashing"
			stageTime = state.smashTimer
		elseif state.phase == "SmashRecover" then
			animMode = "SmashRecover"
			progress = math.clamp(state.smashRecoverTimer / SMASH_RECOVER_DURATION, 0, 1)
		elseif state.phase == "Slipping" then
			animMode = "Slipping"
			progress = math.clamp(state.slipTimer / FlyConfig.SLIP_DURATION, 0, 1)
		elseif state.phase == "None" and state.isSprinting and currentHumanoid.MoveDirection.Magnitude > 0.1 then
			animMode = "Sprint"
		end

		local horizSpeed = Vector3.new(state.velocity.X, 0, state.velocity.Z).Magnitude
		mainRigAnimator:Step(dt, {
			mode = animMode,
			stageIndex = state.stageIndex,
			stageTime = stageTime,
			stageDuration = stageDur,
			verticalSpeed = state.velocity.Y,
			horizSpeed = horizSpeed,
			turnRate = state.turnRate,
			progress = progress,
		})
	end

	-- 2. 第三方玩家骨骼动画
	for _, plr in ipairs(Players:GetPlayers()) do
		if plr == localPlayer then
			continue
		end
		local rf = remoteFliers[plr]
		local entry = if rf then getOrCreateRemoteAnimator(plr) else remoteAnimators[plr]
		if not entry then
			continue
		end

		local rMode: FlyAnimator.AnimMode = "None"
		local rProgress = 0.0
		local rStageIdx = 0
		local rStageTime = 0.0
		local rVertSpeed = 0.0
		local rHorizSpeed = 0.0
		local rTurnRate = 0.0

		if rf then
			rStageIdx = rf.stageIndex
			rStageTime = rf.accTime
			rVertSpeed = rf.velocity.Y
			rHorizSpeed = Vector3.new(rf.velocity.X, 0, rf.velocity.Z).Magnitude
			rTurnRate = rf.turnRate
			local maxCurveTime = if rf.localSpline then rf.localSpline.TMax * FlyConfig.TIME_STEP else 1.8
			if rf.mode == "Slide" or rf.accTime >= maxCurveTime then
				rMode = "SlidePhase"
			else
				rMode = "CurvePhase"
			end
		elseif entry.smashRecover > 0 then
			entry.smashRecover = math.max(0, entry.smashRecover - dt)
			rMode = "SmashRecover"
			rProgress = 1.0 - (entry.smashRecover / SMASH_RECOVER_DURATION)
		end

		entry.anim:Step(dt, {
			mode = rMode,
			stageIndex = rStageIdx,
			stageTime = rStageTime,
			stageDuration = if rf and rf.localSpline then rf.localSpline.TMax * FlyConfig.TIME_STEP else 2.0,
			verticalSpeed = rVertSpeed,
			horizSpeed = rHorizSpeed,
			turnRate = rTurnRate,
			progress = rProgress,
		})
	end
end

buildSkillUI()
if localPlayer.Character then
	task.spawn(onCharacterAdded, localPlayer.Character)
end
localPlayer.CharacterAdded:Connect(onCharacterAdded)

RunService.PreSimulation:Connect(function(dt: number)
	stepAllFlyAnimations(math.min(dt, 0.1))
end)

RunService.Heartbeat:Connect(function(dt: number)
	local clampedDt = math.min(dt, 0.1)
	updateMainPlayerFly(clampedDt)
	updateRemotePlayers(clampedDt)
end)
