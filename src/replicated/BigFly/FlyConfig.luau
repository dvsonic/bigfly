--!strict
-- 还原 Unity 工程 AnimationPathTable.cs + AnimationPath_Taibai.xml + SkillLogicalQG.xml 的真实大轻功数据
-- 包含：踏风揽云 4 段大轻功曲线 (PathId 11, 12, 13, 14)、Slide 自由下落参数、千斤坠与落地滑步配置

export type SlideParam = {
	gravity: number, -- studs/s^2 (正值大小，计算时向下取负)
	speedHMax: number, -- 水平最大速度 (studs/s)
	speedVMax: number, -- 垂直最大下落速度 (studs/s)
	speedHFactor: number, -- 转入自由下落时的水平速度缩放系数
	speedVInit: number, -- 初始附加下落速度 (studs/s, 0 表示继承曲线末端垂直速度)
}

export type StageConfig = {
	stageIndex: number,
	pathId: number,
	name: string,
	subTitle: string,
	points: { Vector3 }, -- 局部空间位移采样点: Vector3(Right, Up, Forward) 单位: studs
	slide: SlideParam,
}

local FlyConfig = {}

-- 1 米(Unity) 对应 Roblox Studs 比例 (R15 角色高约 5 studs ≈ 1.8m，取 3.5 studs/m 兼顾空间感与操控感)
FlyConfig.METER_TO_STUD = 3.5

-- 原工程 AnimationPathInfo.TimeStep = 1.0f / 6.0f
FlyConfig.TIME_STEP = 1.0 / 6.0

-- 网络同步窗口大小 (MoveStateFly.SyncSendWindow = 3: 当前点 + 未来2个预测点)
FlyConfig.SYNC_SEND_WINDOW = 3

-- 大轻功最大段数
FlyConfig.MAX_STAGE = 4

-- 摇杆/移动方向与当前朝向夹角超过 170 度触发急停下落 (MainPlayerController.ProcessFlyControl)
FlyConfig.RETREAT_ANGLE_DEG = 170.0

-- 大轻功空中转向速率 (MainPlayerController.ProcessFlyControl)
FlyConfig.CURVE_TURN_SPEED = 1.8 -- rad/s 级别插值权重
FlyConfig.SLIDE_TURN_SPEED = 2.6

-- 千斤坠配置 (SkillLogicalQG.xml SKILLL_QG_Smash 1200401)
FlyConfig.SMASH_MIN_HEIGHT = 2.0 * FlyConfig.METER_TO_STUD -- 离地至少 2m 才可释放千斤坠
FlyConfig.SMASH_DELAY = 0.14 -- 蓄力停顿秒数
FlyConfig.SMASH_SPEED = 260.0 -- 千斤坠下砸展示速度 (studs/s)

-- 落地滑步配置 (MoveStateFly.SendSlipSkill: 仅大轻功非千斤坠落地，速度 >= 12m/s 且俯仰角平缓 < 65度)
FlyConfig.SLIP_MIN_SPEED = 12.0 * FlyConfig.METER_TO_STUD
FlyConfig.SLIP_MAX_PITCH_DEG = 65.0
FlyConfig.SLIP_DURATION = 0.42

-- 疾跑速度配置
FlyConfig.NORMAL_WALK_SPEED = 16
FlyConfig.SPRINT_WALK_SPEED = 28

-- 将原工程 XML 的 PC 导出格式 (x, y, z) 转换为局部 (Right, Up, Forward) 并换算为 Studs
-- 对应 AnimationPathInfo.ConvertFormatFromPC():
--   rx = -raw.x, ry = raw.z (高度 Up), rz = -raw.y (前进 Forward)
local function convertPCPath(rawPoints: { { number } }): { Vector3 }
	local s = FlyConfig.METER_TO_STUD
	local out = table.create(#rawPoints)
	for i, pt in ipairs(rawPoints) do
		local right = -pt[1] * s
		local up = pt[3] * s
		local forward = -pt[2] * s
		out[i] = Vector3.new(right, up, forward)
	end
	return out
end

-- 原工程 Slide(speed_v, gravity, speed_h_max, speed_v_max, speed_h_factor, speed_h_addition, ...) 换算
-- MoveStateFly.SetSlideParam: gravity = slide.gravity/50, horSpeedMax = speed_h_max/100, verSpeedMax = speed_v_max/50
local function makeSlide(
	speedV: number,
	gravityRaw: number,
	hMaxRaw: number,
	vMaxRaw: number,
	hFactor: number
): SlideParam
	local s = FlyConfig.METER_TO_STUD
	return {
		gravity = (gravityRaw / 50.0) * s,
		speedHMax = (hMaxRaw / 100.0) * s,
		speedVMax = (vMaxRaw / 50.0) * s,
		speedHFactor = hFactor,
		speedVInit = (speedV / 50.0) * s,
	}
end

-- 真实提取自 AnimationPath_Taibai.xml (PathId 11, 12, 13, 14)
FlyConfig.Stages = {
	-- 第 1 段：PathId = 11 (腾空跃起：前进 15.7m，上升 8.77m -> 6.92m)
	[1] = {
		stageIndex = 1,
		pathId = 11,
		name = "踏风揽云 · 一段",
		subTitle = "乘风起势",
		points = convertPCPath({
			{ 0, 0, 0 },
			{ 0, -1.812, 2.376 },
			{ 0, -3.57, 4.374 },
			{ 0, -5.274, 6.006 },
			{ 0, -6.924, 7.26 },
			{ 0, -8.526, 8.136 },
			{ 0, -10.068, 8.64 },
			{ 0, -11.556, 8.772 },
			{ 0, -12.996, 8.526 },
			{ 0, -14.376, 7.908 },
			{ 0, -15.708, 6.918 },
		}),
		slide = makeSlide(0, 980, 1600, 10000, 1.2),
	},

	-- 第 2 段：PathId = 12 (扶摇直上：前进 38.15m，拔高 30.63m -> 22.2m)
	[2] = {
		stageIndex = 2,
		pathId = 12,
		name = "踏风揽云 · 二段",
		subTitle = "扶摇直上",
		points = convertPCPath({
			{ 0, 0, 0 },
			{ 0, -4.508, 8.04 },
			{ 0, -8.834, 14.85 },
			{ 0, -12.95, 20.43 },
			{ 0, -16.856, 24.81 },
			{ 0, -20.58, 27.96 },
			{ 0, -24.094, 29.91 },
			{ 0, -27.398, 30.63 },
			{ 0, -30.506, 30.12 },
			{ 0, -33.418, 28.38 },
			{ 0, -36.134, 25.44 },
			{ 0, -38.15, 22.2 },
		}),
		slide = makeSlide(0, 980, 1600, 10000, 1.2),
	},

	-- 第 3 段：PathId = 13 (流云飞渡：高速前冲 71.0m，先升 11.8m 再滑翔至 +3.66m)
	[3] = {
		stageIndex = 3,
		pathId = 13,
		name = "踏风揽云 · 三段",
		subTitle = "流云飞渡",
		points = convertPCPath({
			{ 0, 0, 0 },
			{ 0, -6.547898, 8.319508 },
			{ 0, -13.68279, 11.1439 },
			{ 0, -19.74055, 11.83442 },
			{ 0, -25.65665, 11.81545 },
			{ 0, -31.48305, 11.17923 },
			{ 0, -36.96, 10.09857 },
			{ 0, -42.0875, 8.729752 },
			{ 0, -46.935, 7.26 },
			{ 0, -51.485, 6.752075 },
			{ 0, -55.83799, 6.542075 },
			{ 0, -59.71, 6.371037 },
			{ 0, -63.385, 5.99 },
			{ 0, -66.78, 5.16 },
			{ 0, -69.86, 4.13 },
			{ 0, -71.015, 3.66 },
		}),
		slide = makeSlide(0, 980, 1600, 10000, 1.2),
	},

	-- 第 4 段：PathId = 14 (御风万里：72 个关键采样点，巡航 + 二次冲霄，总前冲 197.04m)
	[4] = {
		stageIndex = 4,
		pathId = 14,
		name = "踏风揽云 · 四段",
		subTitle = "御风万里",
		points = convertPCPath({
			{ 0, 0, 0 },
			{ 0, -4.578562, 0.7018989 },
			{ 0, -7.584298, 1.278701 },
			{ 0, -8.869714, 3.512468 },
			{ 0, -11.44862, 5.693539 },
			{ 0, -14.63419, 6.180481 },
			{ 0, -25.74964, 6.659017 },
			{ 0, -29.59379, 6.994805 },
			{ 0, -35.02534, 7.599481 },
			{ 0, -41.15521, 8.118961 },
			{ 0, -50.36985, 8.514298 },
			{ 0, -63.24075, 8.311451 },
			{ 0, -67.30638, 8.174197 },
			{ 0, -71.94188, 7.547927 },
			{ 0, -75.62557, 7.015938 },
			{ 0, -78.309, 6.362643 },
			{ 0, -80.35605, 6.074124 },
			{ 0, -82.054, 5.818041 },
			{ 0, -83.923, 5.76 },
			{ 0, -85.834, 5.88 },
			{ 0, -87.906, 6.03 },
			{ 0, -89.978, 6.21 },
			{ 0, -92.043, 6.36 },
			{ 0, -94.087, 6.5 },
			{ 0, -96.117, 6.64 },
			{ 0, -98.147, 6.74 },
			{ 0, -100.17, 6.82 },
			{ 0, -102.186, 6.88 },
			{ 0, -104.209, 6.94 },
			{ 0, -106.232, 7 },
			{ 0, -108.262, 7.04 },
			{ 0, -110.299, 7.09 },
			{ 0, -112.364, 7.14 },
			{ 0, -114.485, 7.23 },
			{ 0, -116.606, 7.22 },
			{ 0, -118.419, 6.93 },
			{ 0, -120.288, 6.42 },
			{ 0, -124.81, 5.87 },
			{ 0, -129.92, 5.49 },
			{ 0, -132.363, 5.34 },
			{ 0, -134.274, 5.28 },
			{ 0, -135.905, 5.29 },
			{ 0, -137.403, 5.33 },
			{ 0, -138.943, 5.39 },
			{ 0, -140.665, 5.45 },
			{ 0, -143.143, 5.55 },
			{ 0, -146.16, 5.71 },
			{ 0, -148.799, 6.62 },
			{ 0, -151.788, 8.68 },
			{ 0, -154.889, 11.13 },
			{ 0, -157.724, 13.11 },
			{ 0, -160.188, 14.43 },
			{ 0, -162.456, 15.48 },
			{ 0, -164.577, 16.32 },
			{ 0, -166.6, 16.98 },
			{ 0, -168.574, 17.54 },
			{ 0, -170.471, 17.95 },
			{ 0, -172.249, 18.18 },
			{ 0, -173.943, 18.27 },
			{ 0, -175.6642, 18.3092 },
			{ 0, -177.3022, 18.38682 },
			{ 0, -179.0374, 18.26602 },
			{ 0, -180.662, 18.14036 },
			{ 0, -182.4042, 17.84578 },
			{ 0, -183.994, 17.5539 },
			{ 0, -185.729, 17.16231 },
			{ 0, -187.291, 16.73585 },
			{ 0, -188.839, 16.34488 },
			{ 0, -190.5252, 15.82169 },
			{ 0, -192.3428, 15.13931 },
			{ 0, -194.361, 14.36692 },
			{ 0, -197.0406, 13.23419 },
		}),
		slide = makeSlide(0, 980, 1600, 10000, 1.0),
	},
}

function FlyConfig.GetStage(stageIndex: number): StageConfig?
	return FlyConfig.Stages[stageIndex]
end

return FlyConfig
