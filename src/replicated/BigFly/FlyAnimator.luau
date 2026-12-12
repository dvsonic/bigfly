--!strict
-- 大轻功角色骨骼动画控制器 (同时兼容 R15 与 R6)
-- 在 RunService.PreSimulation (Animator 更新之后、物理与渲染之前) 通过 Motor6D.Transform 驱动武侠轻功全身骨骼姿态
-- 覆盖完整生命周期：
--   Stage 1 (乘风起势：蹬地提膝、鹤翼展臂)
--   Stage 2 (扶摇直上：凌空团身 360° 前空翻 -> 单手剑指苍穹冲霄)
--   Stage 3 (流云飞渡：破风 360° 螺旋横滚 -> 飞燕俯冲掠空滑翔)
--   Stage 4 (御风万里：凌空虚踏三步 -> 潇洒侧身负手御风巡航 -> 旋身大鹏展翅冲霄)
--   SlidePhase (滞空飘落：随垂直速度与转向角速度动态张臂扭腰)
--   Retreat (急停撤招：后仰双掌前推卸力)
--   Smashing & SmashRecover (千斤坠：空中团身聚力 -> 流星下贯 -> 单膝重击地面武侠定帧收招)
--   Slipping (落地滑步：压低重心弓步侧身滑行卸力)

local TaibaiPosePlayer =
	require(game:GetService("ReplicatedStorage"):WaitForChild("TaibaiAnimations"):WaitForChild("PosePlayer"))

local FlyAnimator = {}
FlyAnimator.__index = FlyAnimator

export type AnimMode =
	"None"
	| "CurvePhase"
	| "SlidePhase"
	| "Retreat"
	| "Smashing"
	| "SmashRecover"
	| "Slipping"
	| "Sprint"

export type AnimInputState = {
	mode: AnimMode,
	stageIndex: number,
	stageTime: number, -- 当前阶段累计秒数
	stageDuration: number, -- 当前曲线总时长秒数
	verticalSpeed: number, -- 当前垂直速度 (studs/s)
	horizSpeed: number, -- 当前水平速度 (studs/s)
	turnRate: number, -- 当前转向角速度 (rad/s, 正左负右)
	progress: number, -- SmashRecover / Slipping / Retreat 等归一化进度 [0, 1]
}

export type AnimJoint = Motor6D | AnimationConstraint

export type RigAnimator = typeof(setmetatable(
	{} :: {
		character: Model,
		humanoid: Humanoid,
		isR15: boolean,
		joints: { [string]: AnimJoint },
		currentPose: { [string]: CFrame },
		blendWeight: number,
		clock: number,
	},
	FlyAnimator
))

local rad = math.rad
local sin = math.sin
local cos = math.cos
local clamp = math.clamp
local pi = math.pi

local function smoothstep(edge0: number, edge1: number, x: number): number
	local t = clamp((x - edge0) / math.max(edge1 - edge0, 1e-5), 0, 1)
	return t * t * (3 - 2 * t)
end

local function angles(rxDeg: number, ryDeg: number, rzDeg: number): CFrame
	return CFrame.Angles(rad(rxDeg), rad(ryDeg), rad(rzDeg))
end

local function offsetAngles(px: number, py: number, pz: number, rxDeg: number, ryDeg: number, rzDeg: number): CFrame
	return CFrame.new(px, py, pz) * CFrame.Angles(rad(rxDeg), rad(ryDeg), rad(rzDeg))
end

local R15_MOTOR_NAMES = {
	"Root",
	"Waist",
	"Neck",
	"LeftShoulder",
	"LeftElbow",
	"LeftWrist",
	"RightShoulder",
	"RightElbow",
	"RightWrist",
	"LeftHip",
	"LeftKnee",
	"LeftAnkle",
	"RightHip",
	"RightKnee",
	"RightAnkle",
}

function FlyAnimator.new(character: Model): RigAnimator?
	local hum = character:FindFirstChildOfClass("Humanoid")
	if not hum then
		return nil
	end

	local isR15 = (hum.RigType == Enum.HumanoidRigType.R15)
	local joints: { [string]: AnimJoint } = {}

	local function registerJoint(desc: Instance)
		if desc:IsA("Motor6D") or desc:IsA("AnimationConstraint") then
			joints[desc.Name] = desc
		end
	end

	for _, desc in ipairs(character:GetDescendants()) do
		registerJoint(desc)
	end

	-- 监听后续异步构建或切换的关节 (兼容 Motor6D 与新版 AnimationConstraint)
	character.DescendantAdded:Connect(registerJoint)

	return setmetatable({
		character = character,
		humanoid = hum,
		isR15 = isR15,
		joints = joints,
		currentPose = {},
		blendWeight = 0,
		clock = 0,
	}, FlyAnimator)
end

-- ==========================================
-- 计算 R15 标准 15 关节目标姿态表
-- 坐标约定 (R15 标准局部轴: +X右, +Y上, -Z前):
--   躯干/头: rx < 0 前倾/低头, rx > 0 后仰/抬头; ry > 0 左转; rz > 0 头向左歪
--   上臂/大腿(下垂-Y): rx > 0 向前抬起(+90水平向前, +180举过顶), rx < 0 向后掠;
--     右肢 rz > 0 向右侧外展, 左肢 rz < 0 向左侧外展
--   肘部: rx > 0 屈肘向前
--   膝部: rx < 0 屈膝向后
-- ==========================================
local function computeR15TargetPose(st: AnimInputState, tClock: number): ({ [string]: CFrame }, CFrame)
	local pose: { [string]: CFrame } = {}
	local rootSpin = CFrame.identity -- 独立承载 360° 连续翻转，避免四元数 Lerp 在 ±180° 反向回弹
	local breath = sin(tClock * 5.0)
	local flutter = sin(tClock * 11.0)
	local turnDeg = clamp(math.deg(st.turnRate) * 0.28, -28, 28)

	if st.mode == "CurvePhase" then
		local t = st.stageTime

		if st.stageIndex == 1 then
			-- 【一段 · 乘风起势】：蹬地提右膝腾空，双臂如鹤翼舒展上扬
			local lift = smoothstep(0, 0.28, t)
			local relax = smoothstep(0.9, 1.65, t)
			pose.Root = angles(-16 + relax * 6, -turnDeg * 0.3, -turnDeg * 0.4)
			pose.Waist = angles(-8 + breath * 2, turnDeg * 0.35, 0)
			pose.Neck = angles(18 - relax * 6, turnDeg * 0.4, 0)

			pose.LeftShoulder = angles(32 - relax * 18 + flutter * 2, 10, -68 + relax * 14)
			pose.LeftElbow = angles(26 + breath * 4, 0, 0)
			pose.LeftWrist = angles(-12, 0, -10)

			pose.RightShoulder = angles(42 - relax * 20 - flutter * 2, -10, 68 - relax * 14)
			pose.RightElbow = angles(24 - breath * 4, 0, 0)
			pose.RightWrist = angles(-12, 0, 10)

			-- 右腿提膝，左腿修长后伸
			pose.RightHip = angles(74 * lift - relax * 18, -6, 6)
			pose.RightKnee = angles(-98 * lift + relax * 22, 0, 0)
			pose.RightAnkle = angles(-22, 0, 0)

			pose.LeftHip = angles(-28 * lift + relax * 8, 5, -5)
			pose.LeftKnee = angles(-16 - breath * 3, 0, 0)
			pose.LeftAnkle = angles(-32, 0, 0)
		elseif st.stageIndex == 2 then
			-- 【二段 · 扶摇直上】：0~0.62s 团身 360° 前空翻 -> 0.62s+ 剑指苍穹冲天拔高
			local flipEnd = 0.62
			if t < flipEnd then
				local p = smoothstep(0, flipEnd, t)
				local flipDeg = -360 * p
				local tuck = sin(p * pi) -- 空翻中段团身最紧
				rootSpin = CFrame.Angles(rad(flipDeg), 0, 0)
				pose.Root = angles(-12, 0, 0)
				pose.Waist = angles(-28 * tuck, 0, 0)
				pose.Neck = angles(-22 * tuck + 10 * (1 - tuck), 0, 0)

				pose.LeftShoulder = angles(75 * tuck + 25 * (1 - tuck), 15 * tuck, -25 - 30 * (1 - tuck))
				pose.LeftElbow = angles(85 * tuck + 20, 0, 0)
				pose.LeftWrist = CFrame.identity

				pose.RightShoulder = angles(75 * tuck + 35 * (1 - tuck), -15 * tuck, 25 + 30 * (1 - tuck))
				pose.RightElbow = angles(85 * tuck + 20, 0, 0)
				pose.RightWrist = CFrame.identity

				pose.LeftHip = angles(92 * tuck - 15 * (1 - tuck), 0, -4)
				pose.LeftKnee = angles(-118 * tuck - 15, 0, 0)
				pose.LeftAnkle = angles(-20, 0, 0)

				pose.RightHip = angles(96 * tuck + 45 * (1 - tuck), 0, 4)
				pose.RightKnee = angles(-118 * tuck - 65 * (1 - tuck), 0, 0)
				pose.RightAnkle = angles(-20, 0, 0)
			else
				local soar = smoothstep(flipEnd, flipEnd + 0.28, t)
				pose.Root = angles(-10, -14 * soar, -turnDeg * 0.35)
				pose.Waist = angles(8 * soar, 18 * soar + turnDeg * 0.3, 0)
				pose.Neck = angles(24 * soar, -8 * soar + turnDeg * 0.35, 0)

				-- 右臂剑指苍穹高举，左臂斜后掠展翼
				pose.RightShoulder = angles(158 * soar + 40 * (1 - soar), -12, 22 + flutter * 1.5)
				pose.RightElbow = angles(14, 0, 0)
				pose.RightWrist = angles(-8, 0, 0)

				pose.LeftShoulder = angles(-32 * soar, 16, -56 + flutter * 2)
				pose.LeftElbow = angles(28, 0, 0)
				pose.LeftWrist = angles(-15, 0, 0)

				-- 左膝高提、右腿笔直下垂绷脚尖，仙气冲霄姿
				pose.LeftHip = angles(68 * soar, 6, -6)
				pose.LeftKnee = angles(-92 * soar, 0, 0)
				pose.LeftAnkle = angles(-28, 0, 0)

				pose.RightHip = angles(-18 * soar, -4, 5)
				pose.RightKnee = angles(-12, 0, 0)
				pose.RightAnkle = angles(-38, 0, 0)
			end
		elseif st.stageIndex == 3 then
			-- 【三段 · 流云飞渡】：0~0.58s 破风 360° 螺旋横滚 -> 0.58s+ 飞燕掠空俯冲滑翔
			local spinEnd = 0.58
			if t < spinEnd then
				local p = smoothstep(0, spinEnd, t)
				local rollDeg = 360 * p
				rootSpin = CFrame.Angles(0, 0, rad(rollDeg))
				pose.Root = angles(-54, 0, 0)
				pose.Waist = angles(-10, 0, 0)
				pose.Neck = angles(38, 0, 0)

				pose.LeftShoulder = angles(-35, 0, -45)
				pose.LeftElbow = angles(22, 0, 0)
				pose.RightShoulder = angles(145, 0, 20)
				pose.RightElbow = angles(18, 0, 0)

				pose.LeftHip = angles(-14, 0, -4)
				pose.LeftKnee = angles(-14, 0, 0)
				pose.RightHip = angles(-8, 0, 4)
				pose.RightKnee = angles(-20, 0, 0)
			else
				local glide = smoothstep(spinEnd, spinEnd + 0.25, t)
				pose.Root = angles(-52 * glide - 20 * (1 - glide), 0, -turnDeg * 0.55)
				pose.Waist = angles(-12, turnDeg * 0.35, 0)
				pose.Neck = angles(48, turnDeg * 0.45, 0) -- 抬头直视前方

				-- 双臂如燕翼向两侧斜后方掠开
				pose.LeftShoulder = angles(-62 + flutter * 2.2, 22, -56 + breath * 3)
				pose.LeftElbow = angles(8, 0, 0)
				pose.LeftWrist = angles(-10, 0, -12)

				pose.RightShoulder = angles(-62 - flutter * 2.2, -22, 56 - breath * 3)
				pose.RightElbow = angles(8, 0, 0)
				pose.RightWrist = angles(-10, 0, 12)

				pose.LeftHip = angles(-16 + breath * 2, 4, -6)
				pose.LeftKnee = angles(-18, 0, 0)
				pose.LeftAnkle = angles(-34, 0, 0)

				pose.RightHip = angles(-8 - breath * 2, -4, 6)
				pose.RightKnee = angles(-32, 0, 0)
				pose.RightAnkle = angles(-30, 0, 0)
			end
		else
			-- 【四段 · 御风万里 (PathId 14, ~11.8s)】：三幕式武侠长航
			if t < 1.9 then
				-- 第一幕 (0 ~ 1.9s)：凌波踏虚三步登云
				local stepPhase = t * 5.2
				local stride = sin(stepPhase)
				local strideCos = cos(stepPhase)

				pose.Root = offsetAngles(0, math.abs(stride) * 0.25, 0, -24, -stride * 10, -turnDeg * 0.35)
				pose.Waist = angles(-8, stride * 14, 0)
				pose.Neck = angles(22, -stride * 6 + turnDeg * 0.35, 0)

				pose.LeftShoulder = angles(-stride * 48 + 12, 10, -34)
				pose.LeftElbow = angles(38 + max0(-stride) * 24, 0, 0)
				pose.RightShoulder = angles(stride * 48 + 12, -10, 34)
				pose.RightElbow = angles(38 + max0(stride) * 24, 0, 0)

				pose.LeftHip = angles(stride * 56 + 10, 0, -4)
				pose.LeftKnee = angles(-45 - max0(strideCos) * 42, 0, 0)
				pose.LeftAnkle = angles(-20, 0, 0)

				pose.RightHip = angles(-stride * 56 + 10, 0, 4)
				pose.RightKnee = angles(-45 - max0(-strideCos) * 42, 0, 0)
				pose.RightAnkle = angles(-20, 0, 0)
			elseif t < 7.7 then
				-- 第二幕 (1.9 ~ 7.7s)：潇洒侧身负手御风巡航
				local w = smoothstep(1.9, 2.4, t)
				local hoverY = sin(t * 3.4) * 0.22
				pose.Root = offsetAngles(0, hoverY, 0, -14 * w, 30 * w, -turnDeg * 0.45)
				pose.Waist = angles(4, -10 * w + turnDeg * 0.25, 0)
				pose.Neck = angles(10, -20 * w + turnDeg * 0.4, 0) -- 侧身但目光凝视正前方

				-- 左手负于背后腰间 (武侠负手立姿)
				pose.LeftShoulder = angles(-48 * w, 46 * w, 24 * w)
				pose.LeftElbow = angles(96 * w, 0, 0)
				pose.LeftWrist = angles(0, 15 * w, 0)

				-- 右手剑指轻扬御风
				pose.RightShoulder = angles(52 * w + breath * 3, -18 * w, 36 + flutter * 2)
				pose.RightElbow = angles(34 + breath * 4, 0, 0)
				pose.RightWrist = angles(-14, 0, 8)

				-- 双足前后虚立踏风
				pose.RightHip = angles(22 * w + breath * 2, -10 * w, 8)
				pose.RightKnee = angles(-36 * w, 0, 0)
				pose.RightAnkle = angles(-16, 0, 0)

				pose.LeftHip = angles(-18 * w - breath * 2, 8 * w, -6)
				pose.LeftKnee = angles(-16, 0, 0)
				pose.LeftAnkle = angles(-26, 0, 0)
			else
				-- 第三幕 (7.7s+)：二次旋身聚气 -> 大鹏展翅冲霄揽云
				local spinDur = 0.65
				local localT = t - 7.7
				local spinRatio = clamp(localT / spinDur, 0, 1)
				local spinYaw = 360 * smoothstep(0, 1, spinRatio)
				local wing = smoothstep(0.35, 1.0, localT)

				rootSpin = CFrame.Angles(0, rad(spinYaw), 0)
				pose.Root = angles(-20 + wing * 12, 0, -turnDeg * 0.4)
				pose.Waist = angles(10 * wing, turnDeg * 0.3, 0)
				pose.Neck = angles(24 * wing, turnDeg * 0.4, 0)

				pose.LeftShoulder = angles(20 * wing + flutter * 2, 12, -78 * wing - 25 * (1 - wing))
				pose.LeftElbow = angles(20, 0, 0)
				pose.RightShoulder = angles(20 * wing - flutter * 2, -12, 78 * wing + 25 * (1 - wing))
				pose.RightElbow = angles(20, 0, 0)

				pose.RightHip = angles(56 * wing, -6, 8)
				pose.RightKnee = angles(-78 * wing - 15, 0, 0)
				pose.RightAnkle = angles(-24, 0, 0)

				pose.LeftHip = angles(-20 * wing, 6, -8)
				pose.LeftKnee = angles(-16, 0, 0)
				pose.LeftAnkle = angles(-34, 0, 0)
			end
		end
	elseif st.mode == "SlidePhase" then
		-- 【自由下落滑翔】：双臂随下落速度上扬乘风，转身动态扭腰
		local fallFactor = clamp(-st.verticalSpeed / 95.0, 0, 1)
		pose.Root = angles(-16 + fallFactor * 10, -turnDeg * 0.25, -turnDeg * 0.45)
		pose.Waist = angles(-6 + breath * 2.5, turnDeg * 0.4, 0)
		pose.Neck = angles(14 - fallFactor * 8, turnDeg * 0.45, 0)

		local armRaise = 24 + fallFactor * 32
		local armSpread = 58 + fallFactor * 20
		pose.LeftShoulder = angles(armRaise + flutter * 2.5, 12, -armSpread)
		pose.LeftElbow = angles(28 - fallFactor * 10, 0, 0)
		pose.LeftWrist = angles(-14, 0, -12)

		pose.RightShoulder = angles(armRaise - flutter * 2.5, -12, armSpread)
		pose.RightElbow = angles(28 - fallFactor * 10, 0, 0)
		pose.RightWrist = angles(-14, 0, 12)

		pose.RightHip = angles(44 + breath * 3, -6, 7)
		pose.RightKnee = angles(-68 - breath * 4, 0, 0)
		pose.RightAnkle = angles(-20, 0, 0)

		pose.LeftHip = angles(-14 - breath * 2, 5, -6)
		pose.LeftKnee = angles(-20, 0, 0)
		pose.LeftAnkle = angles(-30, 0, 0)
	elseif st.mode == "Retreat" then
		-- 【急停撤招】：后仰收腹，双掌向前平推卸力
		local w = 1.0 - smoothstep(0.55, 1.0, st.progress)
		pose.Root = angles(22 * w - 10 * (1 - w), 0, 0)
		pose.Waist = angles(-14 * w, 0, 0)
		pose.Neck = angles(-8 * w, 0, 0)

		pose.LeftShoulder = angles(92 * w + 25 * (1 - w), 14, -18 - 35 * (1 - w))
		pose.LeftElbow = angles(24, 0, 0)
		pose.LeftWrist = angles(-52 * w, 0, 0)

		pose.RightShoulder = angles(92 * w + 25 * (1 - w), -14, 18 + 35 * (1 - w))
		pose.RightElbow = angles(24, 0, 0)
		pose.RightWrist = angles(-52 * w, 0, 0)

		pose.RightHip = angles(58 * w + 35 * (1 - w), 0, 6)
		pose.RightKnee = angles(-75, 0, 0)
		pose.LeftHip = angles(18 * w - 12 * (1 - w), 0, -6)
		pose.LeftKnee = angles(-32, 0, 0)
	elseif st.mode == "Smashing" then
		-- 【千斤坠空中阶段】：0~0.14s 团身聚气高举右臂 -> >0.14s 重锤贯地
		if st.stageTime < 0.14 then
			local c = smoothstep(0, 0.14, st.stageTime)
			pose.Root = offsetAngles(0, 0.35 * c, 0, -18 * c, 18 * c, 0)
			pose.Waist = angles(-16 * c, -20 * c, 0)
			pose.Neck = angles(-12 * c, 12 * c, 0)

			pose.RightShoulder = angles(165 * c, -15, 22)
			pose.RightElbow = angles(35 * c, 0, 0)
			pose.LeftShoulder = angles(58 * c, 28, -28)
			pose.LeftElbow = angles(78 * c, 0, 0)

			pose.LeftHip = angles(84 * c, 6, -6)
			pose.LeftKnee = angles(-108 * c, 0, 0)
			pose.RightHip = angles(68 * c, -6, 6)
			pose.RightKnee = angles(-96 * c, 0, 0)
		else
			pose.Root = angles(-34, -16, 0)
			pose.Waist = angles(-18, 22, 0)
			pose.Neck = angles(-16, -12, 0)

			-- 右拳向下直贯，左臂向后上方拉满张力
			pose.RightShoulder = angles(52, -12, 12)
			pose.RightElbow = angles(18, 0, 0)
			pose.LeftShoulder = angles(-48, 18, -58)
			pose.LeftElbow = angles(26, 0, 0)

			pose.LeftHip = angles(76, 8, -8)
			pose.LeftKnee = angles(-92, 0, 0)
			pose.RightHip = angles(-24, -6, 8)
			pose.RightKnee = angles(-28, 0, 0)
		end
	elseif st.mode == "SmashRecover" then
		-- 【千斤坠震地收招】：单膝跪地、右拳击地、左臂后扬 -> 平滑起身
		local standUp = smoothstep(0.45, 1.0, st.progress)
		local crouch = 1.0 - standUp

		pose.Root = offsetAngles(0, -1.45 * crouch, 0, -28 * crouch, -18 * crouch, 0)
		pose.Waist = angles(-18 * crouch, 24 * crouch, 0)
		pose.Neck = angles(26 * crouch, -14 * crouch, 0)

		-- 右拳按地，左臂斜后高扬
		pose.RightShoulder = angles(64 * crouch, -14 * crouch, 10 * crouch)
		pose.RightElbow = angles(12 * crouch, 0, 0)
		pose.LeftShoulder = angles(-68 * crouch, 22 * crouch, -48 * crouch)
		pose.LeftElbow = angles(16 * crouch, 0, 0)

		-- 左腿前弓支撑，右腿单膝跪地
		pose.LeftHip = angles(78 * crouch, 10 * crouch, -8 * crouch)
		pose.LeftKnee = angles(-92 * crouch, 0, 0)
		pose.LeftAnkle = angles(14 * crouch, 0, 0)

		pose.RightHip = angles(-26 * crouch, -6 * crouch, 6 * crouch)
		pose.RightKnee = angles(-106 * crouch, 0, 0)
		pose.RightAnkle = angles(-35 * crouch, 0, 0)
	elseif st.mode == "Slipping" then
		-- 【大轻功落地滑步】：压低重心弓步前滑卸力
		local fade = 1.0 - smoothstep(0.55, 1.0, st.progress)
		pose.Root = offsetAngles(0, -0.92 * fade, 0, -22 * fade, 26 * fade, 0)
		pose.Waist = angles(-10 * fade, -14 * fade, 0)
		pose.Neck = angles(20 * fade, -12 * fade, 0)

		-- 左手前探稳重心，右手后掠扬袖
		pose.LeftShoulder = angles(68 * fade, -12 * fade, -28 * fade)
		pose.LeftElbow = angles(32 * fade, 0, 0)
		pose.RightShoulder = angles(-44 * fade, -16 * fade, 54 * fade)
		pose.RightElbow = angles(24 * fade, 0, 0)

		-- 左腿大弓步前滑，右腿向后侧拖滑
		pose.LeftHip = angles(66 * fade, 8 * fade, -10 * fade)
		pose.LeftKnee = angles(-82 * fade, 0, 0)
		pose.LeftAnkle = angles(16 * fade, 0, 0)

		pose.RightHip = angles(-44 * fade, -10 * fade, 14 * fade)
		pose.RightKnee = angles(-18 * fade, 0, 0)
		pose.RightAnkle = angles(-28 * fade, 0, 0)
	elseif st.mode == "Sprint" then
		-- 【地面轻身疾跑叠加态】：仅覆盖腰颈微前倾，保留原生双腿迈步
		pose.Waist = angles(-16, 0, 0)
		pose.Neck = angles(14, 0, 0)
	end

	return pose, rootSpin
end

function max0(x: number): number
	return if x > 0 then x else 0
end

local function setJointTransform(j: AnimJoint?, targetCf: CFrame, alpha: number)
	if not j then
		return
	end
	if j:IsA("AnimationConstraint") and not j.IsKinematic then
		j.IsKinematic = true
	end
	j.Transform = j.Transform:Lerp(targetCf, alpha)
end

-- 将 R15 目标姿态映射为 R6 6 关节的 Transform (兼容 R6 角色)
local function applyR6FromR15Pose(
	joints: { [string]: AnimJoint },
	pose: { [string]: CFrame },
	rootSpin: CFrame,
	weight: number
)
	local rootM = joints["RootJoint"]
	if rootM and pose.Root then
		-- R6 RootJoint C0 绕 X 旋转了 -90° 且绕 Z 180°，转换局部轴
		local combined = pose.Root * rootSpin
		local pos = combined.Position
		local rx, ry, rz = combined:ToEulerAnglesXYZ()
		local r6Root = CFrame.new(pos.X, -pos.Z, pos.Y) * CFrame.Angles(-rx, -rz, ry)
		setJointTransform(rootM, r6Root, weight)
	end

	local neckM = joints["Neck"]
	if neckM and pose.Neck then
		local rx, ry, rz = pose.Neck:ToEulerAnglesXYZ()
		local r6Neck = CFrame.Angles(-rx, -rz, ry)
		setJointTransform(neckM, r6Neck, weight)
	end

	local rShoulder = joints["Right Shoulder"]
	if rShoulder and pose.RightShoulder then
		local rx, _ry, rz = pose.RightShoulder:ToEulerAnglesXYZ()
		local r6RS = CFrame.Angles(rz, 0, rx)
		setJointTransform(rShoulder, r6RS, weight)
	end

	local lShoulder = joints["Left Shoulder"]
	if lShoulder and pose.LeftShoulder then
		local rx, _ry, rz = pose.LeftShoulder:ToEulerAnglesXYZ()
		local r6LS = CFrame.Angles(-rz, 0, -rx)
		setJointTransform(lShoulder, r6LS, weight)
	end

	local rHip = joints["Right Hip"]
	if rHip and pose.RightHip then
		local rx, _ry, rz = pose.RightHip:ToEulerAnglesXYZ()
		local r6RH = CFrame.Angles(rz, 0, rx)
		setJointTransform(rHip, r6RH, weight)
	end

	local lHip = joints["Left Hip"]
	if lHip and pose.LeftHip then
		local rx, _ry, rz = pose.LeftHip:ToEulerAnglesXYZ()
		local r6LH = CFrame.Angles(-rz, 0, -rx)
		setJointTransform(lHip, r6LH, weight)
	end
end

-- 在 RunService.PreSimulation 中每帧调用
function FlyAnimator.Step(self: RigAnimator, dt: number, st: AnimInputState)
	self.clock += dt

	local active = (st.mode ~= "None")
	local targetBlend = if active then 1.0 else 0.0
	local blendSpeed = if active then 14.0 else 10.0
	self.blendWeight += (targetBlend - self.blendWeight) * clamp(dt * blendSpeed, 0, 1)

	self.character:SetAttribute("TaibaiFlyOverride", self.isR15 and self.blendWeight >= 0.005)

	if self.blendWeight < 0.005 then
		self.blendWeight = 0
		table.clear(self.currentPose)
		return
	end

	local targetPose: { [string]: CFrame } = {}
	local rootSpin = CFrame.identity
	local importedPose = if active and self.isR15 then TaibaiPosePlayer.GetFlightPose(st, self.clock) else nil
	if importedPose then
		targetPose = importedPose
	elseif active then
		targetPose, rootSpin = computeR15TargetPose(st, self.clock)
	end

	-- 关节级平滑插值 (消除阶段切换时的瞬间关节跳变)
	local poseLerpAlpha = clamp(dt * 16.0, 0, 1)
	for _, name in ipairs(R15_MOTOR_NAMES) do
		local goal = targetPose[name]
		if goal then
			local prev = self.currentPose[name]
			self.currentPose[name] = if prev then prev:Lerp(goal, poseLerpAlpha) else goal
		end
	end

	if self.isR15 then
		if st.mode == "Sprint" and not importedPose then
			-- 疾跑仅叠加已指定关节，不干涉双腿原生跑步动画
			for name, cf in pairs(targetPose) do
				setJointTransform(self.joints[name], cf, self.blendWeight * 0.85)
			end
		else
			for _, name in ipairs(R15_MOTOR_NAMES) do
				local cf = self.currentPose[name] or CFrame.identity
				if name == "Root" then
					cf = cf * rootSpin
				end
				setJointTransform(self.joints[name], cf, self.blendWeight)
			end
		end
	else
		applyR6FromR15Pose(self.joints, self.currentPose, rootSpin, self.blendWeight)
	end
end

return FlyAnimator
