--[[
	ObbyManager
	Ella's Obby: a short workout obstacle course near the Hub.

	Course: a start pad plus PLATFORM_COUNT jumps in a gentle zigzag line.
	Some platforms slide side to side (Heartbeat-driven sine), some blink
	in and out on a timer. Numbered checkpoint pads (stages 0, 4, 8) save
	the player's progress for the current run; leaderstats ("Obby Stage")
	shows the best stage reached this session.

	Falling off does not hurt in Roblox, so checkpoints are reached again
	through the glowing "Back to Stage N" pads on the ground under each
	checkpoint: step on one and, if you have reached that stage on this
	run, you are lifted back up. (Dying ON the course also respawns you at
	your checkpoint; dying anywhere else respawns you at the Hub as usual.)

	The gold winner pad pays Coins via CurrencyManager with a 5-minute
	cooldown, bursts confetti, and starts a fresh run.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Constants = require(ReplicatedStorage.Shared.Constants)

local ObbyManager = {}
ObbyManager.CurrencyManager = nil

local OBBY = Constants.OBBY

-- stage -> world CFrame of that checkpoint pad (for respawning)
local checkpointPads = {}
-- player.UserId -> highest stage reached on the CURRENT run (reset on a win)
local playerStages = {}
-- player.UserId -> true when the last death happened on the course
local diedOnCourse = {}
-- player.UserId -> os.clock() of the last "not yet" hint (anti-spam)
local lastHintTime = {}
-- player.UserId -> { [padName] = os.clock() } so one step on a pad is one event
local padDebounce = {}

-- True at most once per `seconds` for this player on this pad
local function padReady(player, padName, seconds)
	local perPlayer = padDebounce[player.UserId]
	if not perPlayer then
		perPlayer = {}
		padDebounce[player.UserId] = perPlayer
	end
	local now = os.clock()
	if perPlayer[padName] and now - perPlayer[padName] < seconds then
		return false
	end
	perPlayer[padName] = now
	return true
end

-- Is the character standing ON the pad (not bumping it from below or the
-- side)? Checkpoints only count from on top - otherwise hopping up under
-- one from its "Back to Stage" pad would claim the stage without doing
-- the course.
local function isAbovePad(player, pad)
	local character = player.Character
	local rootPart = character and character:FindFirstChild("HumanoidRootPart")
	return rootPart ~= nil and rootPart.Position.Y > pad.Position.Y + pad.Size.Y / 2 + 1
end
-- player.UserId -> os.time() of last winner-pad payout
local lastWinTime = {}
-- moving platforms: { part, basePosition, phase }
local movingPlatforms = {}
-- blinking platforms: { part, phase }
local blinkingPlatforms = {}

-- World position of platform i (0 = start pad, PLATFORM_COUNT+1 = winner)
local function platformPosition(index)
	local zigzag = ((index % 2 == 0) and 1 or -1) * OBBY.LATERAL_ZIGZAG
	if index == 0 or index == OBBY.PLATFORM_COUNT + 1 then
		zigzag = 0 -- Start and winner pads stay centered
	end
	return OBBY.START + Vector3.new(
		index * OBBY.SPACING,
		0.5 + index * OBBY.RISE_PER_PLATFORM,
		zigzag
	)
end

local function playerFromHit(hit)
	local character = hit and hit.Parent
	if not character then
		return nil
	end
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if not humanoid or humanoid.Health <= 0 then
		return nil
	end
	return Players:GetPlayerFromCharacter(character)
end

-- Shared toast remote (find-or-create: ObbyManager runs before the module
-- that originally created it)
local function getNotifyEvent()
	local event = ReplicatedStorage:FindFirstChild("NotifyPlayer")
	if not event then
		event = Instance.new("RemoteEvent")
		event.Name = "NotifyPlayer"
		event.Parent = ReplicatedStorage
	end
	return event
end

-- Toast, at most once every few seconds per player (Touched fires a lot)
local function hint(player, text)
	local now = os.clock()
	if lastHintTime[player.UserId] and now - lastHintTime[player.UserId] < 4 then
		return
	end
	lastHintTime[player.UserId] = now
	getNotifyEvent():FireClient(player, text)
end

-- Is this position on (or right beside / under) the course?
local function isOnCourse(position)
	local startX = OBBY.START.X - 12
	local endX = OBBY.START.X + (OBBY.PLATFORM_COUNT + 1) * OBBY.SPACING + 12
	return position.X >= startX and position.X <= endX
		and math.abs(position.Z - OBBY.START.Z) <= OBBY.LATERAL_ZIGZAG + OBBY.MOVE_AMPLITUDE + 14
end

local function setStage(player, stage)
	local current = playerStages[player.UserId] or 0
	if stage <= current then
		return
	end
	playerStages[player.UserId] = stage

	-- The leaderboard keeps the BEST stage of the session
	local leaderstats = player:FindFirstChild("leaderstats")
	local stageValue = leaderstats and leaderstats:FindFirstChild("Obby Stage")
	if stageValue and stage > stageValue.Value then
		stageValue.Value = stage
	end
end

-- Put a character on top of a checkpoint pad
local function sendToCheckpoint(character, pad)
	local rootPart = character:FindFirstChild("HumanoidRootPart")
	if rootPart then
		character:PivotTo(CFrame.new(pad.Position + Vector3.new(0, 4, 0)))
		rootPart.AssemblyLinearVelocity = Vector3.zero
	end
end

local function createPad(parent, name, position, size, color, material)
	local pad = Instance.new("Part")
	pad.Name = name
	pad.Size = size
	pad.Position = position
	pad.Anchored = true
	pad.BrickColor = color
	pad.Material = material or Enum.Material.SmoothPlastic
	pad.TopSurface = Enum.SurfaceType.Smooth
	pad.Parent = parent
	return pad
end

-- Checkpoint pad: touching it saves progress
local function createCheckpoint(parent, stage, position)
	local pad = createPad(
		parent,
		"Checkpoint" .. stage,
		position,
		Vector3.new(8, 1, 8),
		BrickColor.new("Bright green")
	)
	checkpointPads[stage] = pad

	-- Number label so players can see their progress
	local gui = Instance.new("BillboardGui")
	gui.Size = UDim2.new(0, 60, 0, 30)
	gui.StudsOffset = Vector3.new(0, 4, 0)
	gui.AlwaysOnTop = false
	gui.Parent = pad

	local label = Instance.new("TextLabel")
	label.Size = UDim2.new(1, 0, 1, 0)
	label.BackgroundTransparency = 1
	label.Text = (stage == 0) and "START" or ("Stage " .. stage)
	label.TextColor3 = Color3.fromRGB(255, 255, 255)
	label.TextStrokeTransparency = 0.5
	label.TextScaled = true
	label.Font = Enum.Font.GothamBold
	label.Parent = gui

	pad.Touched:Connect(function(hit)
		local player = playerFromHit(hit)
		if not player or not isAbovePad(player, pad) then
			return
		end
		if padReady(player, pad.Name, 1) then
			setStage(player, stage)
		end
	end)
end

-- Ground-level pad under a checkpoint: lifts you back up to it once you
-- have reached that stage on this run
local function createReturnPad(parent, stage)
	local checkpoint = checkpointPads[stage]
	if not checkpoint then
		return
	end

	local pad = createPad(
		parent,
		"ReturnPad" .. stage,
		Vector3.new(checkpoint.Position.X, Constants.WORLD.GROUND_LEVEL + 0.2, checkpoint.Position.Z),
		Vector3.new(6, 0.4, 6),
		BrickColor.new("Lime green"),
		Enum.Material.Neon
	)

	local gui = Instance.new("BillboardGui")
	gui.Size = UDim2.new(0, 130, 0, 30)
	gui.StudsOffset = Vector3.new(0, 3, 0)
	gui.MaxDistance = 80
	gui.Parent = pad

	local label = Instance.new("TextLabel")
	label.Size = UDim2.new(1, 0, 1, 0)
	label.BackgroundTransparency = 1
	label.Text = "Back to Stage " .. stage
	label.TextColor3 = Color3.fromRGB(255, 255, 255)
	label.TextStrokeTransparency = 0.5
	label.TextScaled = true
	label.Font = Enum.Font.GothamBold
	label.Parent = gui

	pad.Touched:Connect(function(hit)
		local player = playerFromHit(hit)
		if not player or not padReady(player, pad.Name, 1) then
			return
		end

		if (playerStages[player.UserId] or 0) >= stage then
			sendToCheckpoint(player.Character, checkpoint)
		else
			hint(player, "Reach Stage " .. stage .. " on the course first - then this pad lifts you back up!")
		end
	end)
end

-- Winner pad: confetti every time, coins once per cooldown per player
local function createWinnerPad(parent, position)
	local pad = createPad(
		parent,
		"WinnerPad",
		position,
		Vector3.new(8, 1, 8),
		BrickColor.new("Bright yellow"),
		Enum.Material.Neon
	)

	local light = Instance.new("PointLight")
	light.Color = Color3.fromRGB(255, 220, 120)
	light.Brightness = 1.5
	light.Range = 16
	light.Parent = pad

	local confetti = Instance.new("ParticleEmitter")
	confetti.Rate = 0
	confetti.Lifetime = NumberRange.new(1, 2)
	confetti.Speed = NumberRange.new(10, 18)
	confetti.SpreadAngle = Vector2.new(180, 180)
	confetti.Size = NumberSequence.new(0.4)
	confetti.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.fromRGB(255, 105, 180)),
		ColorSequenceKeypoint.new(0.5, Color3.fromRGB(135, 206, 250)),
		ColorSequenceKeypoint.new(1, Color3.fromRGB(255, 215, 0)),
	})
	confetti.Parent = pad

	local gui = Instance.new("BillboardGui")
	gui.Size = UDim2.new(0, 120, 0, 40)
	gui.StudsOffset = Vector3.new(0, 6, 0)
	gui.Parent = pad

	local label = Instance.new("TextLabel")
	label.Size = UDim2.new(1, 0, 1, 0)
	label.BackgroundTransparency = 1
	label.Text = "YOU DID IT!"
	label.TextColor3 = Color3.fromRGB(255, 215, 0)
	label.TextStrokeTransparency = 0.5
	label.TextScaled = true
	label.Font = Enum.Font.GothamBold
	label.Parent = gui

	-- A finish only counts for a run that came through the last checkpoint.
	-- Winning resets the run to stage 0, so walking around on the pad
	-- afterwards (say, to grab the music note at its edge) is not another
	-- "finish" - the next one needs a fresh lap.
	local lastCheckpoint = 0
	for _, checkpointStage in ipairs(OBBY.CHECKPOINT_STAGES) do
		lastCheckpoint = math.max(lastCheckpoint, checkpointStage)
	end

	pad.Touched:Connect(function(hit)
		local player = playerFromHit(hit)
		if not player or not isAbovePad(player, pad) then
			return
		end
		if (playerStages[player.UserId] or 0) < lastCheckpoint then
			return
		end

		-- Leaderboard shows the finish; the run itself starts over so the
		-- next lap has to earn its checkpoints again
		setStage(player, OBBY.PLATFORM_COUNT)
		playerStages[player.UserId] = 0
		confetti:Emit(60)

		local now = os.time()
		local sinceLastWin = lastWinTime[player.UserId] and (now - lastWinTime[player.UserId])
		if sinceLastWin and sinceLastWin < OBBY.WIN_COOLDOWN then
			local minutesLeft = math.ceil((OBBY.WIN_COOLDOWN - sinceLastWin) / 60)
			getNotifyEvent():FireClient(player,
				"You did it again! Coins for the obby are ready in about " .. minutesLeft .. " min.")
			return
		end
		lastWinTime[player.UserId] = now

		if ObbyManager.CurrencyManager then
			ObbyManager.CurrencyManager:AddCurrency(player, OBBY.WIN_REWARD, "Finished Ella's Obby")
		end
	end)
end

function ObbyManager:BuildCourse()
	local old = Workspace:FindFirstChild("EllasObby")
	if old then
		old:Destroy()
	end

	local course = Instance.new("Folder")
	course.Name = "EllasObby"
	course.Parent = Workspace

	table.clear(movingPlatforms)
	table.clear(blinkingPlatforms)
	table.clear(checkpointPads)

	-- Start pad is also checkpoint stage 0
	createCheckpoint(course, 0, platformPosition(0))

	for i = 1, OBBY.PLATFORM_COUNT do
		local position = platformPosition(i)

		if table.find(OBBY.CHECKPOINT_STAGES, i) then
			createCheckpoint(course, i, position)
		else
			local platform = createPad(
				course,
				"Platform" .. i,
				position,
				OBBY.PLATFORM_SIZE,
				BrickColor.new("Bright blue")
			)

			if OBBY.MOVING_STAGES[i] then
				platform.BrickColor = BrickColor.new("Bright violet")
				table.insert(movingPlatforms, {
					part = platform,
					base = position,
					phase = i * 0.7,
				})
			elseif OBBY.BLINKING_STAGES[i] then
				platform.BrickColor = BrickColor.new("Bright orange")
				table.insert(blinkingPlatforms, {
					part = platform,
					phase = i * 0.9, -- Stagger so they don't all vanish together
				})
			end
		end
	end

	createWinnerPad(course, platformPosition(OBBY.PLATFORM_COUNT + 1))

	for _, stage in ipairs(OBBY.RETURN_STAGES) do
		createReturnPad(course, stage)
	end
end

-- Smooth side-to-side motion for the moving platforms.
-- An anchored part moved by Position alone slides out from under whoever
-- is standing on it. Giving it a matching AssemblyLinearVelocity (the
-- derivative of the sine) makes it carry its riders like a conveyor.
function ObbyManager:StartMovingLoop()
	local omega = 2 * math.pi / OBBY.MOVE_PERIOD
	RunService.Heartbeat:Connect(function()
		local t = os.clock()
		for _, mover in ipairs(movingPlatforms) do
			if mover.part.Parent then
				local angle = (t + mover.phase) * omega
				mover.part.Position = mover.base + Vector3.new(0, 0, math.sin(angle) * OBBY.MOVE_AMPLITUDE)
				mover.part.AssemblyLinearVelocity = Vector3.new(0, 0, math.cos(angle) * OBBY.MOVE_AMPLITUDE * omega)
			end
		end
	end)
end

-- Blinking platforms: solid for a while, then ghosted and non-collidable
function ObbyManager:StartBlinkingLoop()
	task.spawn(function()
		local cycle = OBBY.BLINK_VISIBLE_TIME + OBBY.BLINK_HIDDEN_TIME
		while true do
			local t = os.clock()
			for _, blinker in ipairs(blinkingPlatforms) do
				if blinker.part.Parent then
					local phaseTime = (t + blinker.phase) % cycle
					local visible = phaseTime < OBBY.BLINK_VISIBLE_TIME
					blinker.part.Transparency = visible and 0 or 0.75
					blinker.part.CanCollide = visible
				end
			end
			task.wait(0.1)
		end
	end)
end

-- leaderstats + checkpoint respawning
function ObbyManager:SetupPlayer(player)
	local leaderstats = player:FindFirstChild("leaderstats")
	if not leaderstats then
		leaderstats = Instance.new("Folder")
		leaderstats.Name = "leaderstats"
		leaderstats.Parent = player
	end

	if not leaderstats:FindFirstChild("Obby Stage") then
		local stageValue = Instance.new("IntValue")
		stageValue.Name = "Obby Stage"
		stageValue.Value = 0
		stageValue.Parent = leaderstats
	end

	playerStages[player.UserId] = playerStages[player.UserId] or 0

	-- After dying ON THE COURSE, respawn at the highest checkpoint reached.
	-- Deaths anywhere else (or a Reset from the menu while exploring) are
	-- left alone so the player comes back at the Hub like normal.
	local function onCharacterAdded(character)
		local userId = player.UserId
		local shouldReturn = diedOnCourse[userId]
		diedOnCourse[userId] = nil

		task.spawn(function()
			local humanoid = character:WaitForChild("Humanoid", 5)
			if humanoid then
				humanoid.Died:Connect(function()
					local rootPart = character:FindFirstChild("HumanoidRootPart")
					diedOnCourse[userId] = rootPart ~= nil and isOnCourse(rootPart.Position)
				end)
			end
		end)

		local stage = playerStages[userId] or 0
		local pad = checkpointPads[stage]
		if not shouldReturn or stage == 0 or not pad then
			return
		end

		task.spawn(function()
			local rootPart = character:WaitForChild("HumanoidRootPart", 5)
			if rootPart then
				task.wait(0.1) -- Let the default spawn finish first
				sendToCheckpoint(character, pad)
			end
		end)
	end

	player.CharacterAdded:Connect(onCharacterAdded)
	if player.Character then
		onCharacterAdded(player.Character)
	end
end

function ObbyManager:Init(currencyManager)
	self.CurrencyManager = currencyManager

	self:BuildCourse()
	self:StartMovingLoop()
	self:StartBlinkingLoop()

	Players.PlayerAdded:Connect(function(player)
		self:SetupPlayer(player)
	end)
	for _, player in ipairs(Players:GetPlayers()) do
		self:SetupPlayer(player)
	end

	Players.PlayerRemoving:Connect(function(player)
		playerStages[player.UserId] = nil
		lastWinTime[player.UserId] = nil
		diedOnCourse[player.UserId] = nil
		lastHintTime[player.UserId] = nil
		padDebounce[player.UserId] = nil
	end)

	print("ObbyManager initialized: Ella's Obby is open")
end

return ObbyManager
