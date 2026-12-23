--[[
	WorldBuilder
	Generates the terrain and builds the structures for Elland.

	Init.server.lua calls WorldBuilder:BuildWorld() on EVERY server start
	(it cleans up any previously built world first), so this module must
	stay idempotent. There is no separate "run once in Studio" step.

	When the build finishes, Workspace:GetAttribute("WorldBuilt") is set
	to true so other services (e.g. InteractionManager) can wait on the
	world deterministically instead of guessing with task.wait().
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Constants = require(ReplicatedStorage.Shared.Constants)
local WorldUtils = require(script.Parent.WorldUtils)

local WorldBuilder = {}

local GROUND_LEVEL = 10 -- Top surface of the base terrain (Y=-16 to Y=10)
local VOXEL = 4 -- Terrain is stored in 4-stud cubes

-- Create grass terrain
function WorldBuilder:CreateTerrain()
	print("Creating terrain...")

	local terrain = Workspace.Terrain
	terrain:Clear()

	-- One flat block with its top at ground level, thick enough for the riverbed
	local size = Constants.WORLD.TERRAIN_SIZE
	local center = Vector3.new(0, GROUND_LEVEL - size.Y / 2, 0)

	terrain:FillBlock(
		CFrame.new(center),
		size,
		Enum.Material.Grass
	)

	print("Base terrain created")
end

--[[
	Reshape the terrain inside a box to match WorldUtils:GetGroundHeight.

	Every voxel is worked out once and stores HOW FULL it is, which is what
	makes Roblox draw a smooth slope. Do not go back to stacking FillBlock /
	FillCylinder calls: the hill's cylinders ended up standing on edge as a
	thin wall that buried the tree, and each overlapping river block dug out
	part of the water the block before it had just poured.
]]
local function shapeTerrain(minCorner, maxCorner)
	local size = Constants.WORLD.TERRAIN_SIZE
	local waterLevel = Constants.WORLD.RIVER_WATER_LEVEL

	-- Stay on the map and on the voxel grid
	local minX = math.floor(math.max(minCorner.X, -size.X / 2) / VOXEL) * VOXEL
	local minY = math.floor(minCorner.Y / VOXEL) * VOXEL
	local minZ = math.floor(math.max(minCorner.Z, -size.Z / 2) / VOXEL) * VOXEL
	local countX = math.ceil((math.min(maxCorner.X, size.X / 2) - minX) / VOXEL)
	local countY = math.ceil((maxCorner.Y - minY) / VOXEL)
	local countZ = math.ceil((math.min(maxCorner.Z, size.Z / 2) - minZ) / VOXEL)

	local materials, solids, liquids = {}, {}, {}
	for x = 1, countX do
		materials[x], solids[x], liquids[x] = {}, {}, {}
		for y = 1, countY do
			materials[x][y], solids[x][y], liquids[x][y] = {}, {}, {}
		end

		for z = 1, countZ do
			local height, inRiver = WorldUtils:GetGroundHeight(
				Vector3.new(minX + (x - 0.5) * VOXEL, 0, minZ + (z - 0.5) * VOXEL))
			local material = if inRiver then Enum.Material.Sand else Enum.Material.Grass

			for y = 1, countY do
				local bottom = minY + (y - 1) * VOXEL
				local solid = math.clamp((height - bottom) / VOXEL, 0, 1)
				local liquid = 0
				if inRiver and solid < 1 and height < waterLevel then
					liquid = math.clamp((waterLevel - bottom) / VOXEL, 0, 1)
				end

				materials[x][y][z] = if solid > 0 then material else Enum.Material.Air
				solids[x][y][z] = solid
				liquids[x][y][z] = liquid
			end
		end
	end

	local corner = Vector3.new(minX, minY, minZ)
	Workspace.Terrain:WriteVoxelChannels(
		Region3.new(corner, corner + Vector3.new(countX, countY, countZ) * VOXEL),
		VOXEL,
		{ SolidMaterial = materials, SolidOccupancy = solids, LiquidOccupancy = liquids }
	)
end

-- Create the river: sandy channel with sloping banks, filled with water
function WorldBuilder:CreateRiver()
	print("Creating river...")

	local minCorner, maxCorner = WorldUtils:GetRiverBounds()
	local bottomY = GROUND_LEVEL - Constants.WORLD.TERRAIN_SIZE.Y
	shapeTerrain(
		Vector3.new(minCorner.X, bottomY, minCorner.Z),
		Vector3.new(maxCorner.X, GROUND_LEVEL, maxCorner.Z)
	)

	print("River created")
end

-- Create Ella's Lookout - the big hill with the wishing tree and swing
function WorldBuilder:CreateEllasLookout()
	print("Creating Ella's Lookout...")

	local pos = Constants.ZONES.EllasLookout.Position
	local hillCenterX = pos.X
	local hillCenterZ = pos.Z
	local surfaceY = pos.Y -- The flat hilltop that the tree stands on

	local radius = Constants.WORLD.HILL_BASE_RADIUS
	shapeTerrain(
		Vector3.new(hillCenterX - radius, GROUND_LEVEL, hillCenterZ - radius),
		Vector3.new(hillCenterX + radius, surfaceY, hillCenterZ + radius)
	)

	-- Create the tree ON TOP of the hill
	local tree = Instance.new("Model")
	tree.Name = "WishingTree"

	-- Tree trunk: stands on the hilltop, with its top hidden in the leaves
	local trunk = Instance.new("Part")
	trunk.Name = "Trunk"
	trunk.Size = Vector3.new(3, 22, 3)
	trunk.Position = Vector3.new(hillCenterX, surfaceY + 11, hillCenterZ)
	trunk.Anchored = true
	trunk.Material = Enum.Material.Wood
	trunk.BrickColor = BrickColor.new("Brown")
	trunk.Parent = tree

	-- Leafy crown: { offset from the foot of the trunk, size, color }. It
	-- starts above head height, so the trunk and the swing stay in plain view.
	-- Decorative only: solid leaves colliding with the seated player's head is
	-- what flipped sitters upside down. NatureBuilder's trees are
	-- non-collidable for the same reason.
	local crown = {
		{ Vector3.new(0, 26, 0), 18, Color3.fromRGB(70, 145, 75) },
		{ Vector3.new(0, 32, 0), 12, Color3.fromRGB(101, 180, 92) },
		{ Vector3.new(7, 24, 3), 12, Color3.fromRGB(84, 160, 84) },
		{ Vector3.new(-8, 23, -2), 12, Color3.fromRGB(84, 160, 84) },
		{ Vector3.new(2, 24, -8), 12, Color3.fromRGB(101, 180, 92) },
		{ Vector3.new(-2, 23, 8), 12, Color3.fromRGB(70, 145, 75) },
	}
	for _, leaves in ipairs(crown) do
		local foliage = Instance.new("Part")
		foliage.Name = "Foliage"
		foliage.Shape = Enum.PartType.Ball
		foliage.Size = Vector3.new(leaves[2], leaves[2], leaves[2])
		foliage.Position = Vector3.new(hillCenterX, surfaceY, hillCenterZ) + leaves[1]
		foliage.Anchored = true
		foliage.CanCollide = false
		foliage.Material = Enum.Material.Grass
		foliage.Color = leaves[3]
		foliage.Parent = tree
	end

	-- Limbs reaching from the trunk into the crown, on the sides away from the swing
	for _, tip in ipairs({ Vector3.new(-8, 20, -2), Vector3.new(1, 20, -7), Vector3.new(-2, 20, 7) }) do
		local from = Vector3.new(hillCenterX, surfaceY + 12, hillCenterZ)
		local to = Vector3.new(hillCenterX, surfaceY, hillCenterZ) + tip
		local limb = Instance.new("Part")
		limb.Name = "Limb"
		limb.Size = Vector3.new(1, 1, (to - from).Magnitude)
		limb.CFrame = CFrame.lookAt((from + to) / 2, to)
		limb.Anchored = true
		limb.CanCollide = false
		limb.Material = Enum.Material.Wood
		limb.BrickColor = BrickColor.new("Brown")
		limb.Parent = tree
	end

	-- Swing branch, long enough to stick out past the trunk so the swing
	-- hangs clear of it
	local swing = Constants.SWING
	local branch = Instance.new("Part")
	branch.Name = "SwingBranch"
	branch.Size = Vector3.new(16, 1, 1)
	branch.Position = Vector3.new(hillCenterX + 8, surfaceY + swing.BRANCH_HEIGHT, hillCenterZ)
	branch.Anchored = true
	branch.Material = Enum.Material.Wood
	branch.BrickColor = BrickColor.new("Brown")
	branch.Parent = tree

	--[[
		The swing is a RIGID pendulum: seat + two rope parts welded into one
		assembly that hangs from the branch on a single HingeConstraint.

		Why not RopeConstraints (the old build)? Ropes only limit distance,
		so a seated player (whose weight sits ABOVE the seat) tipped the seat
		over and ended up upside down, and nothing ever pushed the swing, so
		it never actually swung. A hinge can only rotate about one axis - the
		branch - so the seat cannot flip or twist, and its built-in servo
		lets InteractionManager drive a smooth back-and-forth while somebody
		is sitting on it.

		The swing arc runs along world Z (perpendicular to the branch, like a
		real tree swing), so it can never hit the trunk.
	]]
	local pivot = Vector3.new(hillCenterX + swing.PIVOT_OFFSET, branch.Position.Y, hillCenterZ)
	local seatY = surfaceY + swing.SEAT_CLEARANCE

	local seat = Instance.new("Seat")
	seat.Name = "SwingSeat"
	seat.Size = Vector3.new(5, 0.5, 2) -- Wide enough that the ropes clear the sitter's arms
	-- A Seat's front is its -Z face. Turn it 180 degrees so the sitter
	-- faces +Z, looking out over Elland instead of off the back of the map.
	seat.CFrame = CFrame.new(pivot.X, seatY, pivot.Z) * CFrame.Angles(0, math.rad(180), 0)
	seat.Anchored = false
	seat.Material = Enum.Material.Wood
	seat.BrickColor = BrickColor.new("Medium brown")
	seat.Parent = tree

	-- Rope parts: purely visual, welded to the seat so they swing with it
	local ropeBottom = seatY + seat.Size.Y / 2
	local ropeLength = pivot.Y - ropeBottom
	for _, xSign in ipairs({ -1, 1 }) do
		local rope = Instance.new("Part")
		rope.Name = "SwingRope"
		rope.Size = Vector3.new(0.25, ropeLength, 0.25)
		rope.Position = Vector3.new(pivot.X + xSign * 2.3, ropeBottom + ropeLength / 2, pivot.Z)
		rope.Anchored = false
		rope.CanCollide = false
		rope.CanTouch = false
		rope.CanQuery = false
		rope.Massless = true
		rope.Material = Enum.Material.Fabric
		rope.BrickColor = BrickColor.new("Brick yellow")
		rope.Parent = tree

		local weld = Instance.new("WeldConstraint")
		weld.Part0 = seat
		weld.Part1 = rope
		weld.Parent = rope
	end

	-- Hinge: both attachments sit at the pivot with identical world
	-- orientation; the hinge rotates about the attachments' X axis, which
	-- is world X here (along the branch).
	local pivotCFrame = CFrame.new(pivot)

	local branchAttach = Instance.new("Attachment")
	branchAttach.Name = "SwingPivot"
	branchAttach.CFrame = branch.CFrame:ToObjectSpace(pivotCFrame)
	branchAttach.Parent = branch

	local seatAttach = Instance.new("Attachment")
	seatAttach.Name = "SwingPivot"
	seatAttach.CFrame = seat.CFrame:ToObjectSpace(pivotCFrame)
	seatAttach.Parent = seat

	local hinge = Instance.new("HingeConstraint")
	hinge.Name = "SwingHinge"
	hinge.Attachment0 = branchAttach
	hinge.Attachment1 = seatAttach
	hinge.LimitsEnabled = true
	hinge.LowerAngle = -(swing.MAX_ANGLE + 6)
	hinge.UpperAngle = swing.MAX_ANGLE + 6
	hinge.ActuatorType = Enum.ActuatorType.Servo
	hinge.ServoMaxTorque = math.huge
	hinge.AngularSpeed = 3 -- rad/s cap; the drive loop never asks for more than ~1
	hinge.AngularResponsiveness = 20
	hinge.TargetAngle = 0 -- Hangs straight down until someone sits
	hinge.Parent = seat

	tree.Parent = Workspace

	-- Create spawn location at base of hill (on the flat ground, not on the slope)
	-- (-90 degrees: arriving players face +X, looking up at the hill)
	self:CreateSpawn("LookoutSpawn", Vector3.new(hillCenterX - 100, 12, hillCenterZ),
		BrickColor.new("Bright green"), -90)

	print("Ella's Lookout created - smooth hill with the wishing tree and swing")
end

--[[
	BuildStructure
	Shared helper for the repeated base + walls + door + roof + sign pattern
	used by Ella's House, the Wordle Library and the Fashion Boutique.

	config = {
		Name            string
		Position        Vector3 (ground-level center of the footprint)
		Size            Vector3 (footprint X/Z; Y ignored)
		WallHeight      number
		WallColor       BrickColor
		WallMaterial    Enum.Material? (default SmoothPlastic)
		WallTransparency number? (default 0)
		RoofColor       BrickColor
		GabledRoof      boolean? (two wedges, like the house; default flat slab)
		Door            boolean? (add a physical door part; default false)
		SignText        string?
		SignTextColor   Color3?
	}
]]
function WorldBuilder:BuildStructure(config)
	local pos = config.Position
	local sizeX = config.Size.X
	local sizeZ = config.Size.Z
	local wallHeight = config.WallHeight
	local baseHeight = 1
	local baseCenter = GROUND_LEVEL + baseHeight / 2
	local wallY = GROUND_LEVEL + baseHeight + wallHeight / 2
	local doorWidth = 8

	local model = Instance.new("Model")
	model.Name = config.Name

	local wallMaterial = config.WallMaterial or Enum.Material.SmoothPlastic
	local wallTransparency = config.WallTransparency or 0

	local function newPart(name, partSize, partPos, color, material, transparency)
		local p = Instance.new("Part")
		p.Name = name
		p.Size = partSize
		p.Position = partPos
		p.Anchored = true
		p.BrickColor = color
		p.Material = material or Enum.Material.SmoothPlastic
		p.Transparency = transparency or 0
		p.Parent = model
		return p
	end

	-- Base slab sits ON the ground
	newPart("Base", Vector3.new(sizeX, baseHeight, sizeZ),
		Vector3.new(pos.X, baseCenter, pos.Z), BrickColor.new("Dark stone grey"))

	-- Front wall with a door opening (split into left/right pieces + frame top)
	local sideWidth = (sizeX - doorWidth) / 2
	local frontZ = pos.Z - sizeZ / 2
	newPart("FrontWallLeft", Vector3.new(sideWidth, wallHeight, 1),
		Vector3.new(pos.X - (doorWidth + sideWidth) / 2, wallY, frontZ),
		config.WallColor, wallMaterial, wallTransparency)
	newPart("FrontWallRight", Vector3.new(sideWidth, wallHeight, 1),
		Vector3.new(pos.X + (doorWidth + sideWidth) / 2, wallY, frontZ),
		config.WallColor, wallMaterial, wallTransparency)
	newPart("DoorFrame", Vector3.new(doorWidth, 4, 1),
		Vector3.new(pos.X, wallY + wallHeight / 2 - 2, frontZ),
		config.WallColor, wallMaterial, wallTransparency)

	-- Back and side walls
	newPart("BackWall", Vector3.new(sizeX, wallHeight, 1),
		Vector3.new(pos.X, wallY, pos.Z + sizeZ / 2), config.WallColor, wallMaterial, wallTransparency)
	newPart("LeftWall", Vector3.new(1, wallHeight, sizeZ),
		Vector3.new(pos.X - sizeX / 2, wallY, pos.Z), config.WallColor, wallMaterial, wallTransparency)
	newPart("RightWall", Vector3.new(1, wallHeight, sizeZ),
		Vector3.new(pos.X + sizeX / 2, wallY, pos.Z), config.WallColor, wallMaterial, wallTransparency)

	-- Roof
	local wallTop = wallY + wallHeight / 2
	if config.GabledRoof then
		-- Two wedges meeting at a ridge that runs front-to-back. A wedge's
		-- tall face is its +Z (Back) face and it slopes down toward -Z, so
		-- each half is turned to put its tall face on the ridge:
		--   Orientation Y = +90 -> local +Z points to world +X (the -X half)
		--   Orientation Y = -90 -> local +Z points to world -X (the +X half)
		-- After the turn, the wedge's X size runs along the house depth and
		-- its Z size covers half the house width (plus a 1-stud eave).
		local roofHeight = 8
		local halfWidth = sizeX / 2 + 1
		for _, side in ipairs({ -1, 1 }) do
			local roof = Instance.new("WedgePart")
			roof.Name = "Roof"
			roof.Size = Vector3.new(sizeZ + 2, roofHeight, halfWidth)
			roof.CFrame = CFrame.new(pos.X + side * halfWidth / 2, wallTop + roofHeight / 2, pos.Z)
				* CFrame.Angles(0, math.rad(-90 * side), 0)
			roof.Anchored = true
			roof.BrickColor = config.RoofColor
			roof.Material = Enum.Material.Slate
			roof.Parent = model
		end
	else
		newPart("Roof", Vector3.new(sizeX, 1, sizeZ),
			Vector3.new(pos.X, wallTop + 0.5, pos.Z), config.RoofColor)
	end

	-- Optional physical door. It hangs OPEN: swung outward at the left edge
	-- of the doorway, so the whole opening is clear to walk through.
	if config.Door then
		local doorLength = 4
		newPart("Door", Vector3.new(0.5, 8, doorLength),
			Vector3.new(pos.X - doorWidth / 2 - 0.25, GROUND_LEVEL + baseHeight + 4, frontZ - 0.5 - doorLength / 2),
			BrickColor.new("Brown"))
	end

	-- Optional sign above the entrance
	if config.SignText then
		local sign = newPart("Sign", Vector3.new(math.min(sizeX - 10, 20), 3, 0.5),
			Vector3.new(pos.X, GROUND_LEVEL + baseHeight + 10, frontZ - 0.5),
			BrickColor.new("White"))

		local signGui = Instance.new("SurfaceGui")
		signGui.Face = Enum.NormalId.Front
		signGui.Parent = sign

		local label = Instance.new("TextLabel")
		label.Size = UDim2.new(1, 0, 1, 0)
		label.BackgroundTransparency = 1
		label.Text = config.SignText
		label.TextScaled = true
		label.Font = Enum.Font.GothamBold
		label.TextColor3 = config.SignTextColor or Color3.fromRGB(50, 50, 50)
		label.Parent = signGui
	end

	model.Parent = Workspace
	return model
end

-- Helper: create a spawn location for a zone.
-- facingDegrees (optional) turns the pad about Y; characters arrive facing
-- the pad's -Z direction, so 180 makes them face +Z.
-- Only the Hub pad is ENABLED: with six enabled neutral spawns Roblox picks
-- one at random on every join and respawn. The other pads are just the
-- teleport targets ZoneManager looks up by name.
function WorldBuilder:CreateSpawn(name, position, color, facingDegrees)
	local spawn = Instance.new("SpawnLocation")
	spawn.Name = name
	spawn.Size = Vector3.new(6, 1, 6)
	spawn.CFrame = CFrame.new(position) * CFrame.Angles(0, math.rad(facingDegrees or 0), 0)
	spawn.Enabled = (name == Constants.ZONES.Hub.SpawnName)
	spawn.Neutral = true
	spawn.Anchored = true
	spawn.Transparency = 0.5
	spawn.BrickColor = color
	spawn.CanCollide = true -- IMPORTANT: Must be true so players don't fall through
	spawn.Duration = 0 -- Remove ForceField
	spawn.Parent = Workspace
	return spawn
end

-- Create Ella's House
function WorldBuilder:CreateEllasHouse()
	print("Creating Ella's House...")

	local pos = Constants.ZONES.EllasHouse.Position

	self:BuildStructure({
		Name = "EllasHouse",
		Position = pos,
		Size = Constants.ZONE_FOOTPRINTS.EllasHouse,
		WallHeight = 12,
		WallColor = BrickColor.new("Light yellow"),
		RoofColor = BrickColor.new("Bright red"),
		GabledRoof = true,
		Door = true,
	})

	self:CreateSpawn("HouseSpawn", pos + Vector3.new(0, 2, -20), BrickColor.new("Light yellow"), 180)

	print("Ella's House created")
end

-- Create Wordle Library
function WorldBuilder:CreateWordleLibrary()
	print("Creating Wordle Library...")

	local pos = Constants.ZONES.WordleLibrary.Position

	self:BuildStructure({
		Name = "WordleLibrary",
		Position = pos,
		Size = Constants.ZONE_FOOTPRINTS.WordleLibrary,
		WallHeight = 14,
		WallColor = BrickColor.new("Lavender"),
		RoofColor = BrickColor.new("Dark indigo"),
		SignText = "WORDLE LIBRARY",
		SignTextColor = Color3.fromRGB(100, 50, 150),
	})

	self:CreateSpawn("LibrarySpawn", pos + Vector3.new(0, 2, -22), BrickColor.new("Lavender"), 180)

	print("Wordle Library created")
end

-- Create Fashion Boutique
function WorldBuilder:CreateFashionBoutique()
	print("Creating Fashion Boutique...")

	local pos = Constants.ZONES.FashionBoutique.Position

	self:BuildStructure({
		Name = "FashionBoutique",
		Position = pos,
		Size = Constants.ZONE_FOOTPRINTS.FashionBoutique,
		WallHeight = 14,
		WallColor = BrickColor.new("Pink"),
		WallMaterial = Enum.Material.Glass,
		WallTransparency = 0.3,
		RoofColor = BrickColor.new("Hot pink"),
		SignText = "FASHION BOUTIQUE",
		SignTextColor = Color3.fromRGB(255, 100, 150),
	})

	self:CreateSpawn("BoutiqueSpawn", pos + Vector3.new(0, 2, -22), BrickColor.new("Pink"), 180)

	print("Fashion Boutique created")
end

-- Create Building Area
function WorldBuilder:CreateBuildingArea()
	print("Creating Building Area...")

	local pos = Constants.ZONES.BuildingArea.Position

	-- Just a large platform for building
	local platform = Instance.new("Part")
	platform.Name = "BuildingPlatform"
	local footprint = Constants.ZONE_FOOTPRINTS.BuildingArea
	platform.Size = Vector3.new(footprint.X, 1, footprint.Z)
	platform.Position = Vector3.new(pos.X, GROUND_LEVEL + 0.5, pos.Z)
	platform.Anchored = true
	platform.BrickColor = BrickColor.new("Sand yellow")
	platform.Material = Enum.Material.Concrete
	platform.Parent = Workspace

	self:CreateSpawn("BuildingSpawn", pos + Vector3.new(0, 2, 30), BrickColor.new("Sand yellow"))

	print("Building Area created")
end

-- Create Hub (central spawn by the river)
function WorldBuilder:CreateHub()
	print("Creating Hub...")

	local pos = Constants.ZONES.Hub.Position
	local hubCenter = Vector3.new(pos.X, GROUND_LEVEL, pos.Z)

	-- Create a nice platform by the river
	local platform = Instance.new("Part")
	platform.Name = "HubPlatform"
	platform.Size = Vector3.new(20, 2, 20)
	platform.Position = hubCenter + Vector3.new(0, 1, 0) -- Platform center at Y=11
	platform.Anchored = true
	platform.BrickColor = BrickColor.new("Sand blue")
	platform.Material = Enum.Material.Slate
	platform.Parent = Workspace

	-- Bench
	local bench = Instance.new("Part")
	bench.Name = "Bench"
	bench.Size = Vector3.new(6, 2, 2)
	bench.Position = hubCenter + Vector3.new(0, 3, 8) -- Resting on the platform (top at Y=12)
	bench.Anchored = true
	bench.BrickColor = BrickColor.new("Brown")
	bench.Parent = Workspace

	-- Welcome sign
	local sign = Instance.new("Part")
	sign.Name = "WelcomeSign"
	sign.Size = Vector3.new(10, 5, 0.5)
	sign.Position = hubCenter + Vector3.new(0, 4.5, -10) -- On top of platform
	sign.Anchored = true
	sign.BrickColor = BrickColor.new("White")
	sign.Parent = Workspace

	-- Text on BOTH faces: players spawn facing -Z, so they see the sign's
	-- Back face first (Front-only text greeted them with a blank board).
	for _, face in ipairs({ Enum.NormalId.Front, Enum.NormalId.Back }) do
		local signGui = Instance.new("SurfaceGui")
		signGui.Face = face
		signGui.Parent = sign

		local label = Instance.new("TextLabel")
		label.Size = UDim2.new(1, 0, 1, 0)
		label.BackgroundTransparency = 1
		label.Text = "Welcome to\nELLAND"
		label.TextScaled = true
		label.Font = Enum.Font.GothamBold
		label.TextColor3 = Color3.fromRGB(100, 150, 255)
		label.Parent = signGui
	end

	-- Spawn location ON TOP of platform (platform top is Y=12, spawn center at Y=12.5)
	local spawn = self:CreateSpawn("HubSpawn", hubCenter + Vector3.new(0, 2.5, 0), BrickColor.new("Bright green"))
	spawn.Size = Vector3.new(8, 1, 8)

	print("Hub created")
end

-- Build everything
function WorldBuilder:BuildWorld()
	print("======================")
	print("Building Elland World")
	print("======================")

	Workspace:SetAttribute("WorldBuilt", false)

	-- Clean up old world if it exists
	local oldSpawns = {
		"HubSpawn", "LookoutSpawn", "HouseSpawn", "LibrarySpawn",
		"BoutiqueSpawn", "BuildingSpawn"
	}

	for _, spawnName in ipairs(oldSpawns) do
		local oldSpawn = Workspace:FindFirstChild(spawnName, true)
		if oldSpawn then
			oldSpawn:Destroy()
		end
	end

	local oldModels = {
		"WishingTree", "EllasHouse", "WordleLibrary", "FashionBoutique",
		"BuildingPlatform", "HubPlatform", "Bench", "WelcomeSign"
	}

	for _, modelName in ipairs(oldModels) do
		local oldModel = Workspace:FindFirstChild(modelName, true)
		if oldModel then
			oldModel:Destroy()
		end
	end

	-- Remove what Studio's Baseplate template leaves in the place. Its slab
	-- sits higher than the riverbed, so it showed as a dark floor in the
	-- river, and its spawn could be picked over the Hub's on a respawn.
	for _, child in ipairs(Workspace:GetChildren()) do
		if (child.Name == "Baseplate" and child:IsA("BasePart"))
			or (child.Name == "SpawnLocation" and child:IsA("SpawnLocation")) then
			child:Destroy()
		end
	end

	-- Clear terrain
	Workspace.Terrain:Clear()

	print("Cleaned up old world")

	-- Build new world. Order matters:
	-- the flat ground first, then the hill and river shaped into it, then
	-- the structures on top.
	self:CreateTerrain()
	self:CreateEllasLookout()
	self:CreateRiver()
	self:CreateHub()
	self:CreateEllasHouse()
	self:CreateWordleLibrary()
	self:CreateFashionBoutique()
	self:CreateBuildingArea()

	-- Signal that the world is ready (InteractionManager waits on this)
	Workspace:SetAttribute("WorldBuilt", true)

	print("======================")
	print("Elland World Complete!")
	print("======================")
end

return WorldBuilder
