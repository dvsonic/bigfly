--!strict
-- 还原原工程轻功网络协议同步服务 (CS_SLIDE_REQ / SC_EXPORT_PATH_BC / CS_STOP_MOVE_REQ / SC_SLIDE_LAND_BC)
-- 维护每个玩家的轻功序列号 seqId (消除多段轻功请求与停飞请求交错时的乱序歧义)，并向其他客户端广播飞行轨迹与落地点

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local bigFlyFolder = ReplicatedStorage:WaitForChild("BigFly")
local remotesFolder = bigFlyFolder:WaitForChild("FlyRemotes")

local StartStageEvent = remotesFolder:WaitForChild("StartStageEvent") :: RemoteEvent
local SyncSlideEvent = remotesFolder:WaitForChild("SyncSlideEvent") :: RemoteEvent
local StopFlyEvent = remotesFolder:WaitForChild("StopFlyEvent") :: RemoteEvent

type PlayerFlyState = {
	seqId: number,
	isFlying: boolean,
	stageIndex: number,
	lastPos: Vector3?,
	lastSyncClock: number,
}

local playerStates: { [Player]: PlayerFlyState } = {}

local function getState(player: Player): PlayerFlyState
	local st = playerStates[player]
	if not st then
		st = {
			seqId = 0,
			isFlying = false,
			stageIndex = 0,
			lastPos = nil,
			lastSyncClock = os.clock(),
		}
		playerStates[player] = st
	end
	return st
end

local function broadcastExcept(sender: Player, remote: RemoteEvent, ...: any)
	for _, other in ipairs(Players:GetPlayers()) do
		if other ~= sender then
			remote:FireClient(other, sender, ...)
		end
	end
end

-- 1. 起飞 / 续接新段请求 (对应 BC_SPELL_EFFECT_START_EXPORT_PATH)
StartStageEvent.OnServerEvent:Connect(function(player: Player, seqId: any, stageIndex: any, startPos: any, yaw: any)
	if
		typeof(seqId) ~= "number"
		or typeof(stageIndex) ~= "number"
		or typeof(startPos) ~= "Vector3"
		or typeof(yaw) ~= "number"
	then
		return
	end
	if stageIndex < 1 or stageIndex > 4 then
		return
	end

	local st = getState(player)
	if seqId <= st.seqId then
		return
	end

	st.seqId = seqId
	st.isFlying = true
	st.stageIndex = stageIndex
	st.lastPos = startPos
	st.lastSyncClock = os.clock()

	player:SetAttribute("IsBigFlying", true)
	player:SetAttribute("BigFlyStage", stageIndex)

	broadcastExcept(player, StartStageEvent, seqId, stageIndex, startPos, yaw, workspace:GetServerTimeNow())
end)

-- 2. 飞行路径窗口同步 (对应 CS_SLIDE_REQ -> SC_EXPORT_PATH_BC, SyncSendWindow = 3)
SyncSlideEvent.OnServerEvent:Connect(function(player: Player, seqId: any, mode: any, pathPoints: any, yaw: any)
	if
		typeof(seqId) ~= "number"
		or typeof(mode) ~= "string"
		or typeof(pathPoints) ~= "table"
		or typeof(yaw) ~= "number"
	then
		return
	end

	local st = getState(player)
	if not st.isFlying or seqId < st.seqId then
		return
	end

	local sanitizedPoints: { Vector3 } = {}
	for i = 1, math.min(#pathPoints, 4) do
		if typeof(pathPoints[i]) == "Vector3" then
			table.insert(sanitizedPoints, pathPoints[i])
		end
	end
	if #sanitizedPoints == 0 then
		return
	end

	st.lastPos = sanitizedPoints[1]
	st.lastSyncClock = os.clock()

	broadcastExcept(player, SyncSlideEvent, seqId, mode, sanitizedPoints, yaw, workspace:GetServerTimeNow())
end)

-- 3. 停飞落地 / 千斤坠同步 (对应 CS_STOP_MOVE_REQ / E_MOVE_MODE_SMASH -> SC_SLIDE_LAND_BC)
StopFlyEvent.OnServerEvent:Connect(function(player: Player, seqId: any, landPos: any, yaw: any, reason: any)
	if typeof(seqId) ~= "number" or typeof(landPos) ~= "Vector3" or typeof(yaw) ~= "number" then
		return
	end

	local st = getState(player)
	-- 若收到旧一段轻功的停飞包，而玩家已经切入了新一段轻功(seqId 更大)，忽略旧停飞包(对应原工程 sequnceId 设计意图)
	if seqId < st.seqId then
		return
	end

	st.isFlying = false
	st.stageIndex = 0
	st.lastPos = landPos

	player:SetAttribute("IsBigFlying", false)
	player:SetAttribute("BigFlyStage", 0)

	local reasonStr = if typeof(reason) == "string" then reason else "Land"
	broadcastExcept(player, StopFlyEvent, seqId, landPos, yaw, reasonStr)
end)

Players.PlayerRemoving:Connect(function(player: Player)
	playerStates[player] = nil
end)
