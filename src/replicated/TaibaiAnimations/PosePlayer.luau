-- Lossless TBP1 clip decoder and sampler. No asset upload or session-only IDs.
local Encoding = game:GetService("EncodingService")
local RunService = game:GetService("RunService")
local Config = require(script.Parent.Config)
local Player = {}
local cache = {}
local partNames = {
	"LowerTorso",
	"UpperTorso",
	"Head",
	"LeftUpperArm",
	"LeftLowerArm",
	"LeftHand",
	"RightUpperArm",
	"RightLowerArm",
	"RightHand",
	"LeftUpperLeg",
	"LeftLowerLeg",
	"LeftFoot",
	"RightUpperLeg",
	"RightLowerLeg",
	"RightFoot",
}
local motorNames = {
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
local parents = { 0, 1, 2, 2, 4, 5, 2, 7, 8, 1, 10, 11, 1, 13, 14 }
local STRIDE = 256

local function decode(id, strings)
	local encoded = buffer.fromstring(table.concat(strings))
	local compressed = Encoding:Base64Decode(encoded)
	local raw = Encoding:DecompressBuffer(compressed, Enum.CompressionAlgorithm.Zstd)
	assert(buffer.readstring(raw, 0, 4) == "TBP1", "Invalid Taibai clip header")
	local count = buffer.readu32(raw, 4)
	assert(buffer.readu32(raw, 8) == 15 and buffer.len(raw) == 24 + STRIDE * count, "Invalid Taibai clip length")
	local clip =
		{ id = id, data = raw, count = count, duration = buffer.readf32(raw, 12), loop = buffer.readu32(raw, 16) == 1 }
	cache[id] = clip
	return clip
end

function Player.Load(id)
	if cache[id] then
		return cache[id]
	end
	local core = script.Parent.CoreClips:FindFirstChild(id)
	if core then
		return decode(id, require(core))
	end
	if RunService:IsClient() then
		local data = script.Parent:WaitForChild("FetchClip"):InvokeServer(id)
		assert(data, "Unknown or unavailable Taibai clip: " .. tostring(id))
		return decode(id, data)
	end
	local library = game:GetService("ServerStorage"):FindFirstChild("TaibaiAnimationLibrary")
	assert(library, "Taibai library is missing")
	for _, category in ipairs(library.Clips:GetChildren()) do
		local data = category:FindFirstChild(id)
		if data then
			return decode(id, require(data))
		end
	end
	error("Unknown Taibai clip: " .. tostring(id))
end

local function keyTime(clip, index)
	return buffer.readf32(clip.data, 24 + index * STRIDE)
end

local function readPose(clip, index, joint, inPlace)
	local b = clip.data
	local base = 24 + index * STRIDE
	local p = base + 16 + (joint - 1) * 16
	local x, y, z = 0, 0, 0
	if joint == 1 and not inPlace then
		x = buffer.readf32(b, base + 4)
		y = buffer.readf32(b, base + 8)
		z = buffer.readf32(b, base + 12)
	end
	return CFrame.new(
		x,
		y,
		z,
		buffer.readf32(b, p),
		buffer.readf32(b, p + 4),
		buffer.readf32(b, p + 8),
		buffer.readf32(b, p + 12)
	)
end

function Player.Sample(id, time, loopOverride, inPlace)
	local clip = cache[id]
	if not clip then
		return nil
	end -- Never yield from PreSimulation.
	local loop = if loopOverride == nil then clip.loop else loopOverride
	time = if loop and clip.duration > 0 then time % clip.duration else math.clamp(time, 0, clip.duration)
	local lo, hi = 0, clip.count - 1
	while lo < hi do
		local mid = math.ceil((lo + hi) / 2)
		if keyTime(clip, mid) <= time then
			lo = mid
		else
			hi = mid - 1
		end
	end
	local nextIndex = math.min(lo + 1, clip.count - 1)
	local t0, t1 = keyTime(clip, lo), keyTime(clip, nextIndex)
	local alpha = if t1 > t0 then math.clamp((time - t0) / (t1 - t0), 0, 1) else 0
	local pose = {}
	for j, name in ipairs(motorNames) do
		pose[name] = readPose(clip, lo, j, inPlace):Lerp(readPose(clip, nextIndex, j, inPlace), alpha)
	end
	return pose
end

function Player.GetClip(id)
	return cache[id]
end
function Player.GetConfig()
	return Config
end

function Player.GetFlightPose(st, clock)
	local slots = Config.Slots
	local id, time, loop
	if st.mode == "CurvePhase" then
		id = slots["fly" .. tostring(st.stageIndex)]
		local clip = id and cache[id]
		if not clip then
			return nil
		end
		time = math.clamp(st.stageTime / math.max(st.stageDuration, 0.01), 0, 1) * clip.duration
		loop = false
	elseif st.mode == "SlidePhase" then
		id = slots.glide
		time = clock
		loop = true
	elseif st.mode == "Retreat" then
		id = slots.retreat
		time = st.progress * cache[id].duration
		loop = false
	elseif st.mode == "Smashing" then
		id = slots.smash
		time = st.stageTime
		loop = false
	elseif st.mode == "SmashRecover" then
		id = slots.land
		time = st.progress * cache[id].duration
		loop = false
	elseif st.mode == "Slipping" then
		id = slots.slip
		time = st.progress * cache[id].duration
		loop = false
	elseif st.mode == "Sprint" then
		id = slots.sprint
		time = clock * 1.25
		loop = true
	else
		return nil
	end
	if not id then
		return nil
	end
	-- The existing BigFly controller owns world movement. Root translation in
	-- an animation must not move the character along the path a second time.
	return Player.Sample(id, time, loop, true)
end

function Player.ToKeyframeSequence(id)
	local clip = Player.Load(id)
	local seq = Instance.new("KeyframeSequence")
	seq.Name = id
	seq.Loop = clip.loop
	seq.Priority = Enum.AnimationPriority.Action
	for i = 0, clip.count - 1 do
		local frame = Instance.new("Keyframe")
		frame.Name = string.format("Frame%04d", i)
		frame.Time = keyTime(clip, i)
		local root = Instance.new("Pose")
		root.Name = "HumanoidRootPart"
		root.CFrame = CFrame.identity
		root.Weight = 1
		root.Parent = frame
		local poses = {}
		for j, name in ipairs(partNames) do
			local pose = Instance.new("Pose")
			pose.Name = name
			pose.CFrame = readPose(clip, i, j, false)
			pose.EasingStyle = Enum.PoseEasingStyle.Linear
			pose.Weight = 1
			pose.Parent = if parents[j] == 0 then root else poses[parents[j]]
			poses[j] = pose
		end
		frame.Parent = seq
		if i % 40 == 0 then
			task.wait()
		end
	end
	return seq
end

for _, module in ipairs(script.Parent.CoreClips:GetChildren()) do
	if module:IsA("ModuleScript") then
		decode(module.Name, require(module))
	end
end
Player.MotorNames = motorNames
return Player
