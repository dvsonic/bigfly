--!strict
-- 还原 Unity 工程 Assets/Scripts/Game/Utils/Spline.cs 中的 Spline1D 与 Spline3D
-- 支持第一方轻功曲线分段线性采样 (GetLinearPoint) 与第三方网络同步 4 阶 Bezier 插值 (GetBezierPoint)

local Spline3D = {}
Spline3D.__index = Spline3D

export type Spline3DObject = typeof(setmetatable(
	{} :: {
		t: { number },
		pts: { Vector3 },
		TMax: number,
	},
	Spline3D
))

-- 查找区间 [tdata[left], tdata[right]] (1-based)
local function bracket(tdata: { number }, tval: number): (number, number)
	local n = #tdata
	if n <= 1 then
		return 1, 1
	end
	for i = 2, n - 1 do
		if tval < tdata[i] then
			return i - 1, i
		end
	end
	return n - 1, n
end

-- Bernstein 多项式基函数 B_{n, i}(x), x in [0, 1], 返回长度 n + 1 的数组 (1..n+1)
local function bernstein01(n: number, x: number): { number }
	local b = table.create(n + 1, 0)
	b[1] = 1.0
	for j = 1, n do
		local saved = 0.0
		for k = 1, j do
			local temp = b[k]
			b[k] = saved + (1.0 - x) * temp
			saved = x * temp
		end
		b[j + 1] = saved
	end
	return b
end

function Spline3D.new(points: { Vector3 }, customT: { number }?): Spline3DObject
	local n = #points
	local tArr = table.create(n, 0)
	local ptsCopy = table.create(n)

	for i = 1, n do
		ptsCopy[i] = points[i]
		if customT and customT[i] ~= nil then
			tArr[i] = customT[i]
		else
			-- 对应原工程 t[i] = i (0-based 索引，即 0, 1, 2, ..., n-1)
			tArr[i] = i - 1
		end
	end

	local tmax = if n > 0 then tArr[n] else 0
	return setmetatable({
		t = tArr,
		pts = ptsCopy,
		TMax = tmax,
	}, Spline3D)
end

-- 对应原工程 Spline3D.GetLinearPoint(float tval, ref Vector3 outv, ref Vector3 outdv)
function Spline3D.GetLinearPoint(self: Spline3DObject, tval: number): (Vector3, Vector3)
	local n = #self.pts
	if n == 0 then
		return Vector3.zero, Vector3.zero
	elseif n == 1 then
		return self.pts[1], Vector3.zero
	end

	local left, right = bracket(self.t, tval)
	local t0 = self.t[left]
	local t1 = self.t[right]
	local p0 = self.pts[left]
	local p1 = self.pts[right]

	local dt = t1 - t0
	if math.abs(dt) < 1e-6 then
		return p0, Vector3.zero
	end

	local dv = (p1 - p0) / dt
	local val = p0 + dv * (tval - t0)
	return val, dv
end

-- 对应原工程 Spline3D.GetBezierPoint(float tval)
function Spline3D.GetBezierPoint(self: Spline3DObject, tval: number): Vector3
	local n = #self.pts
	if n == 0 then
		return Vector3.zero
	elseif n == 1 then
		return self.pts[1]
	end

	local a = self.t[1]
	local b = self.t[n]
	if math.abs(b - a) < 1e-6 then
		return self.pts[1]
	end

	local x01 = math.clamp((tval - a) / (b - a), 0, 1)
	local bval = bernstein01(n - 1, x01)

	local sum = Vector3.zero
	for i = 1, n do
		sum += self.pts[i] * bval[i]
	end
	return sum
end

function Spline3D.GetKeyPointCount(self: Spline3DObject): number
	return #self.pts
end

function Spline3D.GetOriginalPoint(self: Spline3DObject, oneBasedIndex: number): Vector3
	return self.pts[math.clamp(oneBasedIndex, 1, #self.pts)] or Vector3.zero
end

return Spline3D
