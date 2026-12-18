--[[
	InteractionManager
	Adds interactive elements (ProximityPrompts) to world objects
	Connects interactions to game systems
]]

local Workspace = game:GetService("Workspace")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Constants = require(ReplicatedStorage.Shared.Constants)

local InteractionManager = {}
InteractionManager.PlayerDataService = nil
InteractionManager.CurrencyManager = nil

-- Helper: create a glowing interaction part with a ProximityPrompt
local function createInteractionPart(name, position, color, lightColor, actionText, objectText)
	local interactionPart = Instance.new("Part")
	interactionPart.Name = name
	interactionPart.Size = Vector3.new(4, 4, 4)
	interactionPart.Position = position
	interactionPart.Anchored = true
	interactionPart.CanCollide = false
	interactionPart.CanTouch = false
	interactionPart.Transparency = 0.5
	interactionPart.BrickColor = color
	interactionPart.Material = Enum.Material.Neon
	interactionPart.Parent = Workspace

	local light = Instance.new("PointLight")
	light.Brightness = 2
	light.Range = 20
	light.Color = lightColor
	light.Parent = interactionPart

	local prompt = Instance.new("ProximityPrompt")
	prompt.ActionText = actionText
	prompt.ObjectText = objectText
	prompt.HoldDuration = 0.5
	prompt.MaxActivationDistance = 15
	prompt.Parent = interactionPart

	return interactionPart, prompt
end

-- Helper: where a building's glowing prompt cube goes - at head height
-- just to the right of the front door (the doorway is 8 studs wide and the
-- front wall sits 15 studs in front of the zone position for both the
-- Library and the Boutique). The old cubes hung 12 studs up in the air.
local function getDoorPromptPosition(zoneName)
	local zonePos = Constants.ZONES[zoneName].Position
	return Vector3.new(zonePos.X + 7, Constants.WORLD.GROUND_LEVEL + 4, zonePos.Z - 18)
end

-- Create Wordle prompt at library
function InteractionManager:CreateWordlePrompt()
	local library = Workspace:FindFirstChild("WordleLibrary", true)
	if not library then
		warn("Wordle Library not found")
		return
	end

	local _, prompt = createInteractionPart(
		"WordleInteraction",
		getDoorPromptPosition("WordleLibrary"),
		BrickColor.new("Bright purple"),
		Color3.fromRGB(200, 150, 255),
		"Play Wordle",
		"Wordle Library"
	)

	prompt.Triggered:Connect(function(player)
		-- Fire remote to open Wordle UI
		local openWordle = ReplicatedStorage:FindFirstChild("OpenWordleUI")
		if openWordle then
			openWordle:FireClient(player)
		else
			warn("OpenWordleUI RemoteEvent not found!")
		end
	end)

	print("Wordle interaction created")
end

-- Create Fashion Boutique prompt
function InteractionManager:CreateFashionPrompt()
	local boutique = Workspace:FindFirstChild("FashionBoutique", true)
	if not boutique then
		warn("Fashion Boutique not found")
		return
	end

	local _, prompt = createInteractionPart(
		"FashionInteraction",
		getDoorPromptPosition("FashionBoutique"),
		BrickColor.new("Hot pink"),
		Color3.fromRGB(255, 150, 200),
		"Open Shop",
		"Fashion Boutique"
	)

	prompt.Triggered:Connect(function(player)
		-- Open the fashion shop UI, sending the player's current inventory
		-- and balance so the UI can render Owned states immediately.
		local openFashion = ReplicatedStorage:FindFirstChild("OpenFashionUI")
		if not openFashion then
			warn("OpenFashionUI RemoteEvent not found!")
			return
		end

		local ownedItems = {}
		local currency = 0
		if self.CurrencyManager then
			ownedItems = self.CurrencyManager:GetOwnedItems(player)
			currency = self.CurrencyManager:GetCurrency(player)
		end

		openFashion:FireClient(player, ownedItems, currency)
	end)

	print("Fashion interaction created")
end

-- Make the swing interactive: a prompt that actually seats the player, and
-- a drive loop that swings the seat while somebody is on it.
function InteractionManager:MakeSwingInteractive()
	local tree = Workspace:FindFirstChild("WishingTree", true)
	if not tree then
		warn("Wishing tree not found")
		return
	end

	local seat = tree:FindFirstChild("SwingSeat", true)
	if not seat or not seat:IsA("Seat") then
		warn("Swing seat not found")
		return
	end

	local hinge = seat:FindFirstChild("SwingHinge")

	local prompt = Instance.new("ProximityPrompt")
	prompt.ActionText = "Sit on Swing"
	prompt.ObjectText = "Ella's Swing"
	prompt.HoldDuration = 0
	prompt.MaxActivationDistance = 10
	prompt.RequiresLineOfSight = false
	prompt.Parent = seat

	prompt.Triggered:Connect(function(player)
		if seat.Occupant then
			return
		end
		local character = player.Character
		local humanoid = character and character:FindFirstChildOfClass("Humanoid")
		if humanoid and humanoid.Health > 0 then
			seat:Sit(humanoid)
		end
	end)

	if not hinge or not hinge:IsA("HingeConstraint") then
		warn("Swing hinge not found - the swing will not move")
		return
	end

	--[[
		Drive loop. The hinge is a servo: we just move its TargetAngle along a
		sine wave and physics does the rest, so the motion stays smooth no
		matter who owns the seat's network simulation. The swing eases in
		over RAMP_TIME so nobody gets flung the moment they sit down, and
		eases back to rest when they hop off (jump to get off, as usual).
	]]
	local swing = Constants.SWING
	local driveConnection = nil
	local rideStart = 0

	local function stopDriving()
		if driveConnection then
			driveConnection:Disconnect()
			driveConnection = nil
		end
		hinge.TargetAngle = 0
	end

	local function onOccupantChanged()
		prompt.Enabled = seat.Occupant == nil

		if not seat.Occupant then
			stopDriving()
			return
		end

		if driveConnection then
			return
		end

		rideStart = os.clock()
		driveConnection = RunService.Heartbeat:Connect(function()
			local elapsed = os.clock() - rideStart
			local ramp = math.min(elapsed / swing.RAMP_TIME, 1)
			hinge.TargetAngle = swing.MAX_ANGLE * ramp * math.sin(elapsed * 2 * math.pi / swing.PERIOD)
		end)
	end

	seat:GetPropertyChangedSignal("Occupant"):Connect(onOccupantChanged)
	onOccupantChanged()

	print("Swing made interactive")
end

-- Initialize all interactions
function InteractionManager:Init(playerDataService, currencyManager)
	self.PlayerDataService = playerDataService
	self.CurrencyManager = currencyManager

	-- Create RemoteEvents upfront (so clients can connect to them)
	local openWordle = Instance.new("RemoteEvent")
	openWordle.Name = "OpenWordleUI"
	openWordle.Parent = ReplicatedStorage

	local openFashion = Instance.new("RemoteEvent")
	openFashion.Name = "OpenFashionUI"
	openFashion.Parent = ReplicatedStorage

	-- Wait for WorldBuilder to finish deterministically instead of a fixed
	-- task.wait(2) race. BuildWorld() sets Workspace WorldBuilt = true.
	if not Workspace:GetAttribute("WorldBuilt") then
		Workspace:GetAttributeChangedSignal("WorldBuilt"):Wait()
	end

	self:CreateWordlePrompt()
	self:CreateFashionPrompt()
	self:MakeSwingInteractive()

	print("InteractionManager initialized")
end

return InteractionManager
