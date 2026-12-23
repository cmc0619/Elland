--[[
	WorldUtils
	Small shared geometry helpers for world builders: the shape of the ground
	(river channel and hill), distance to the meandering river centerline, and
	point-to-segment distance. WorldBuilder shapes the terrain from these same
	functions, so the helpers always match the real ground.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Constants = require(ReplicatedStorage.Shared.Constants)

local WorldUtils = {}

local riverPoints = nil

-- Work out the river centerline from Constants.WORLD
local function buildRiverPoints()
	riverPoints = {}

	local riverStart = Constants.WORLD.RIVER_START
	local riverEnd = Constants.WORLD.RIVER_END
	local segments = 100
	local totalDist = (riverEnd - riverStart).Magnitude
	local dir = (riverEnd - riverStart).Unit
	local perp = Vector3.new(-dir.Z, 0, dir.X)

	for i = 0, segments do
		local t = i / segments
		local basePos = riverStart + (dir * (totalDist * t))
		local meanderOffset = math.sin(t * math.pi * 4) * Constants.WORLD.RIVER_MEANDER_AMPLITUDE
		table.insert(riverPoints, basePos + (perp * meanderOffset))
	end
end

-- Horizontal distance from a world position to the river centerline
function WorldUtils:DistanceToRiver(position)
	if not riverPoints then
		buildRiverPoints()
	end

	local nearest = math.huge
	for i = 1, #riverPoints - 1 do
		nearest = math.min(nearest, self:DistanceToSegment2D(position, riverPoints[i], riverPoints[i + 1]))
	end

	return nearest
end

-- Corners (X and Z) of the smallest box that holds the whole river channel
function WorldUtils:GetRiverBounds()
	if not riverPoints then
		buildRiverPoints()
	end

	local minX, minZ, maxX, maxZ = math.huge, math.huge, -math.huge, -math.huge
	for _, point in ipairs(riverPoints) do
		minX, maxX = math.min(minX, point.X), math.max(maxX, point.X)
		minZ, maxZ = math.min(minZ, point.Z), math.max(maxZ, point.Z)
	end

	local halfWidth = Constants.WORLD.RIVER_HALF_WIDTH
	return Vector3.new(minX - halfWidth, 0, minZ - halfWidth), Vector3.new(maxX + halfWidth, 0, maxZ + halfWidth)
end

--[[
	Height of the solid ground at a spot, and whether that spot is in the
	river channel. The channel has a flat bed in the middle and banks that
	level off at the top, so swimmers can walk out. The hill is one straight
	slope from the grass to its flat top.
]]
function WorldUtils:GetGroundHeight(position)
	local world = Constants.WORLD
	local ground = world.GROUND_LEVEL

	local riverDistance = self:DistanceToRiver(position)
	if riverDistance < world.RIVER_HALF_WIDTH then
		local bed = world.RIVER_WATER_LEVEL - world.RIVER_DEPTH
		local t = math.clamp(
			(world.RIVER_HALF_WIDTH - riverDistance) / (world.RIVER_HALF_WIDTH - world.RIVER_BED_HALF_WIDTH), 0, 1)
		return ground - (ground - bed) * t * t * (3 - 2 * t), true
	end

	local hill = Constants.ZONES.EllasLookout.Position
	local dx, dz = position.X - hill.X, position.Z - hill.Z
	local t = math.clamp(
		(world.HILL_BASE_RADIUS - math.sqrt(dx * dx + dz * dz)) / (world.HILL_BASE_RADIUS - world.HILL_TOP_RADIUS), 0, 1)
	return ground + (hill.Y - ground) * t, false
end

function WorldUtils:IsNearRiver(position, clearance)
	return self:DistanceToRiver(position) < clearance
end

-- Horizontal distance from point p to the segment a-b (Y ignored)
function WorldUtils:DistanceToSegment2D(p, a, b)
	local abX = b.X - a.X
	local abZ = b.Z - a.Z
	local apX = p.X - a.X
	local apZ = p.Z - a.Z

	local lengthSq = abX * abX + abZ * abZ
	local t = 0
	if lengthSq > 0 then
		t = math.clamp((apX * abX + apZ * abZ) / lengthSq, 0, 1)
	end

	local closestX = a.X + abX * t
	local closestZ = a.Z + abZ * t

	local dx = p.X - closestX
	local dz = p.Z - closestZ
	return math.sqrt(dx * dx + dz * dz)
end

-- Distance from a point to the nearest Hub-to-zone walking path
function WorldUtils:DistanceToNearestPath(position)
	local hubPos = Constants.ZONES.Hub.Position
	local hub2D = Vector3.new(hubPos.X, 0, hubPos.Z)

	local nearest = math.huge
	for zoneName, zone in pairs(Constants.ZONES) do
		if zoneName ~= "Hub" then
			local to2D = Vector3.new(zone.Position.X, 0, zone.Position.Z)
			nearest = math.min(nearest, self:DistanceToSegment2D(position, hub2D, to2D))
		end
	end

	return nearest
end

return WorldUtils
