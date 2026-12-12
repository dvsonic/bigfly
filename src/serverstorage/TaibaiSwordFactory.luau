-- A lightweight, self-contained jian. All geometry is welded and non-colliding.
local Factory = {}
function Factory.Create()
	local tool = Instance.new("Tool")
	tool.Name = "TaibaiJian"
	tool.ToolTip = "太白·清霜剑"
	tool.CanBeDropped = false
	tool.RequiresHandle = true
	tool:SetAttribute("TaibaiWeapon", true)
	tool:SetAttribute("DisplayName", "太白·清霜剑")
	local steel = Color3.fromRGB(191, 213, 225)
	local edge = Color3.fromRGB(235, 245, 251)
	local gold = Color3.fromRGB(179, 139, 64)
	local dark = Color3.fromRGB(22, 34, 45)
	local blue = Color3.fromRGB(42, 133, 164)
	local handle
	local function part(name, size, cf, color, material, class)
		local p = Instance.new(class or "Part")
		p.Name = name
		p.Size = size
		p.CFrame = cf
		p.Color = color
		p.Material = material or Enum.Material.Metal
		p.TopSurface = Enum.SurfaceType.Smooth
		p.BottomSurface = Enum.SurfaceType.Smooth
		p.CanCollide = false
		p.CanTouch = false
		p.CanQuery = false
		p.Massless = true
		p.CastShadow = true
		p.Anchored = false
		p.Parent = tool
		if handle then
			local weld = Instance.new("WeldConstraint")
			weld.Part0 = handle
			weld.Part1 = p
			weld.Parent = p
		else
			handle = p
		end
		return p
	end
	part("Handle", Vector3.new(0.16, 0.72, 0.16), CFrame.identity, dark, Enum.Material.Leather)
	for i = 0, 7 do
		local y = -0.27 + i * 0.077
		for _, side in ipairs({ -1, 1 }) do
			part(
				"SilkWrap",
				Vector3.new(0.185, 0.026, 0.018),
				CFrame.new(0, y, side * 0.087) * CFrame.Angles(0, 0, math.rad(-24 * side)),
				blue,
				Enum.Material.Fabric
			)
		end
	end
	part("GripCollar", Vector3.new(0.22, 0.07, 0.22), CFrame.new(0, 0.35, 0), gold)
	part("Pommel", Vector3.new(0.24, 0.14, 0.22), CFrame.new(0, -0.43, 0), gold)
	local stone =
		part("PommelJade", Vector3.new(0.15, 0.12, 0.1), CFrame.new(0, -0.435, -0.115), blue, Enum.Material.Glass)
	stone.Shape = Enum.PartType.Ball
	part("Guard", Vector3.new(0.68, 0.12, 0.22), CFrame.new(0, 0.47, 0), gold)
	for _, side in ipairs({ -1, 1 }) do
		part(
			"GuardWing",
			Vector3.new(0.28, 0.095, 0.18),
			CFrame.new(side * 0.41, 0.485, 0) * CFrame.Angles(0, 0, math.rad(side * 13)),
			gold
		)
		local jewel = part(
			"GuardJade",
			Vector3.new(0.15, 0.17, 0.055),
			CFrame.new(0, 0.475, side * 0.128),
			blue,
			Enum.Material.Glass
		)
		jewel.Shape = Enum.PartType.Ball
	end
	part("BladeBase", Vector3.new(0.27, 0.25, 0.085), CFrame.new(0, 0.65, 0), steel)
	part("Blade", Vector3.new(0.255, 2.45, 0.055), CFrame.new(0, 1.98, 0), steel)
	part("BladeRidge", Vector3.new(0.065, 2.44, 0.075), CFrame.new(0, 1.98, 0), edge)
	for _, side in ipairs({ -1, 1 }) do
		part("BladeEdge", Vector3.new(0.025, 2.44, 0.06), CFrame.new(side * 0.12, 1.98, 0), edge)
		part(
			"BladeTip",
			Vector3.new(0.055, 0.37, 0.1275),
			CFrame.new(side * 0.06375, 3.39, 0) * CFrame.Angles(0, math.rad(-side * 90), 0),
			edge,
			nil,
			"WedgePart"
		)
	end
	-- A short blue knot/tassel, kept rigid so it cannot snag the avatar.
	part(
		"TasselCord",
		Vector3.new(0.025, 0.24, 0.025),
		CFrame.new(0.09, -0.59, 0) * CFrame.Angles(0, 0, 0.15),
		blue,
		Enum.Material.Fabric
	)
	for i = -2, 2 do
		part(
			"TasselSilk",
			Vector3.new(0.018, 0.23, 0.022),
			CFrame.new(0.10 + i * 0.025, -0.80, 0) * CFrame.Angles(0, 0, -i * 0.08),
			blue,
			Enum.Material.Fabric
		)
	end
	tool.Grip = CFrame.Angles(math.rad(120), 0, 0)
	return tool
end
return Factory
