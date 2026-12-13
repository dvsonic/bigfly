--!strict
-- 基本 3C（Character / Control / Camera）配置
-- 结合 Native 工程（MainPlayerController / MoveStateJump / QSCameraControllerTPS）与太白动画库

export type AttackStep = {
	clipId: string,
	duration: number,
	hitTime: number,
	cancelTime: number,
	lungeSpeed: number,
	damage: number,
	range: number,
	arcCos: number,
	fovKick: number,
}

local Config3C = {}

-- ==========================================
-- 1. 跳跃配置（支持三段跳 + 土狼时间 + 输入缓冲）
-- ==========================================
Config3C.Jump = {
	MAX_JUMPS = 3,
	-- 一段跳由 Humanoid 原生触发，二/三段跳由竖直速度脉冲驱动
	FIRST_JUMP_POWER = 52,
	AIR_JUMP_VELOCITIES = { 50, 48 }, -- 第 2 段、第 3 段起跳竖直速度 (stud/s)
	AIR_JUMP_FORWARD_BOOST = 14, -- 空中二/三段跳沿输入方向的前向推力
	COYOTE_TIME = 0.12,
	JUMP_BUFFER_TIME = 0.12,
	MIN_AIR_JUMP_INTERVAL = 0.18,
	CLIPS = {
		"Air_HS_FrontJump_04__e5f9b8df43", -- 一段跳（CoreClips 已有）
		"Air_HS_FrontJump_05__fbb68c8611", -- 二段跳
		"Air_HS_FrontJump_06__331e1625f3", -- 三段跳
	},
}

-- ==========================================
-- 2. 太白普攻 4 段连击配置（对应 Native NormalAttack / Combo）
-- ==========================================
Config3C.Combat = {
	COMBO_RESET_TIME = 1.6,
	INPUT_BUFFER_WINDOW = 0.35,
	ATTACK_MOVE_SPEED = 4, -- 出招期间的移动速度限制
	STEPS = {
		{
			clipId = "Skill_HS_PuGong_A01__7e813826c9",
			duration = 0.56,
			hitTime = 0.16,
			cancelTime = 0.32,
			lungeSpeed = 18,
			damage = 12,
			range = 9,
			arcCos = math.cos(math.rad(75)),
			fovKick = 1.2,
		},
		{
			clipId = "Skill_HS_PuGong_A02__1453f84548",
			duration = 0.58,
			hitTime = 0.18,
			cancelTime = 0.34,
			lungeSpeed = 20,
			damage = 14,
			range = 9.5,
			arcCos = math.cos(math.rad(80)),
			fovKick = 1.5,
		},
		{
			clipId = "Skill_HS_PuGong_A03__c541cc4723",
			duration = 0.64,
			hitTime = 0.20,
			cancelTime = 0.38,
			lungeSpeed = 24,
			damage = 18,
			range = 10,
			arcCos = math.cos(math.rad(85)),
			fovKick = 2.0,
		},
		{
			clipId = "Skill_HS_PuGong_A04__4016f755c9",
			duration = 0.78,
			hitTime = 0.26,
			cancelTime = 0.56,
			lungeSpeed = 30,
			damage = 26,
			range = 11.5,
			arcCos = math.cos(math.rad(95)),
			fovKick = 3.2,
		},
	} :: { AttackStep },
}

-- ==========================================
-- 3. 四向闪避/翻滚配置（对应 Native SkillRoll）
-- ==========================================
Config3C.Dodge = {
	COOLDOWN = 0.85,
	DURATION = 0.42,
	SPEED = 46,
	CLIPS = {
		Forward = "Gen_HS_FMove_02__4173ac0883",
		Back = "Gen_HS_BMove_02__9d8e647885",
		Left = "Gen_HS_LMove_02__f04d809a5a",
		Right = "Gen_HS_RMove_02__bc2a67a8fb",
	},
}

-- ==========================================
-- 4. 相机反馈参数（参考 QSCameraControllerTPS 平滑阻尼）
-- ==========================================
Config3C.Camera = {
	BASE_FOV = 70,
	FOV_DAMP = 10,
	SHAKE_DAMP = 18,
}

return Config3C
