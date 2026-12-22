--[[
	BuildToolClient.client.lua
	Client-side behavior for the Build Tool handed out in the Building Area.

	While the tool is equipped, a small mode button appears on screen:
	  - Place mode (default): click/tap asks the server to place a block
	    at the spot you aimed at.
	  - Delete mode: click/tap asks the server to delete the block you
	    aimed at.
	On a computer, R still deletes straight away in either mode. The mode
	button exists because a phone has no R key. Right-click must NOT delete:
	holding it is how you turn the camera, so looking around ate blocks.

	The server re-validates everything - this script only reports what
	the player aimed at.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")
local mouse = player:GetMouse()

local BuildPlaceRequest = ReplicatedStorage:WaitForChild("BuildPlaceRequest", 10)
local BuildDeleteRequest = ReplicatedStorage:WaitForChild("BuildDeleteRequest", 10)

if not BuildPlaceRequest or not BuildDeleteRequest then
	warn("Build tool remotes not found - server may still be starting")
	return
end

local equippedTool = nil -- The BuildTool currently in the character's hands
local deleteMode = false

-- Mode button (only visible while the tool is equipped)
local screenGui = Instance.new("ScreenGui")
screenGui.Name = "BuildToolHUD"
screenGui.ResetOnSpawn = false
screenGui.Enabled = false

local modeButton = Instance.new("TextButton")
modeButton.Name = "ModeButton"
modeButton.Size = UDim2.new(0, 230, 0, 44)
-- Bottom-center, just above the Roblox tool bar: clear of the HUD rows at
-- the top-left, the thumbstick (bottom-left) and the jump button (bottom-right)
modeButton.Position = UDim2.new(0.5, 0, 1, -90)
modeButton.AnchorPoint = Vector2.new(0.5, 1)
modeButton.BorderSizePixel = 0
modeButton.TextSize = 16
modeButton.Font = Enum.Font.GothamBold
modeButton.TextColor3 = Color3.fromRGB(255, 255, 255)
modeButton.Parent = screenGui

local modeCorner = Instance.new("UICorner")
modeCorner.CornerRadius = UDim.new(0, 10)
modeCorner.Parent = modeButton

screenGui.Parent = playerGui

local function refreshModeButton()
	if deleteMode then
		modeButton.Text = "Mode: Delete (tap to switch)"
		modeButton.BackgroundColor3 = Color3.fromRGB(237, 66, 69)
	else
		modeButton.Text = "Mode: Place (tap to switch)"
		modeButton.BackgroundColor3 = Color3.fromRGB(67, 181, 129)
	end
end

modeButton.Activated:Connect(function()
	deleteMode = not deleteMode
	refreshModeButton()
end)

local function setEquipped(tool)
	equippedTool = tool
	screenGui.Enabled = tool ~= nil
	if not tool then
		deleteMode = false -- Always start the next build session in Place mode
	end
	refreshModeButton()
end

local function requestDelete()
	local target = mouse.Target
	if target then
		BuildDeleteRequest:FireServer(target)
	end
end

-- Send the clicked spot and which way that face points, so the server can
-- put the new block against the face (on top, or beside)
local function requestPlace()
	local target = mouse.Target
	if not target then
		return
	end
	local normal = target.CFrame:VectorToWorldSpace(Vector3.FromNormalId(mouse.TargetSurface))
	BuildPlaceRequest:FireServer(mouse.Hit.Position, normal)
end

local function hookTool(tool)
	if tool.Name ~= "BuildTool" then
		return
	end

	-- The tool moves Backpack <-> Character on equip/unequip; hook each
	-- instance exactly once so Activated doesn't fire multiple times per click.
	if tool:GetAttribute("Hooked") then
		return
	end
	tool:SetAttribute("Hooked", true)

	tool.Equipped:Connect(function()
		setEquipped(tool)
	end)

	tool.Unequipped:Connect(function()
		if equippedTool == tool then
			setEquipped(nil)
		end
	end)

	-- A tool that is destroyed while held (respawn, leaving) never fires
	-- Unequipped, so clear the state here too
	tool.Destroying:Connect(function()
		if equippedTool == tool then
			setEquipped(nil)
		end
	end)

	tool.Activated:Connect(function()
		if deleteMode then
			requestDelete()
		else
			requestPlace()
		end
	end)

	-- Already in hand when we first saw it
	if player.Character and tool.Parent == player.Character then
		setEquipped(tool)
	end
end

-- Watch a container (Backpack or Character) for the tool, including tools
-- already present when this script starts
local function watchContainer(container)
	for _, child in ipairs(container:GetChildren()) do
		if child:IsA("Tool") then
			hookTool(child)
		end
	end
	container.ChildAdded:Connect(function(child)
		if child:IsA("Tool") then
			hookTool(child)
		end
	end)
end

-- Roblox makes a brand-new Backpack every time the character respawns, so
-- watch for each one (watching only the first missed every later tool)
player.ChildAdded:Connect(function(child)
	if child:IsA("Backpack") then
		watchContainer(child)
	end
end)
local backpack = player:FindFirstChildOfClass("Backpack")
if backpack then
	watchContainer(backpack)
end

player.CharacterAdded:Connect(function(character)
	setEquipped(nil)
	watchContainer(character)
end)
if player.Character then
	watchContainer(player.Character)
end

-- Quick delete on a computer: R key while the tool is equipped
UserInputService.InputBegan:Connect(function(input, gameProcessed)
	if gameProcessed or not equippedTool then
		return
	end

	if input.KeyCode == Enum.KeyCode.R then
		requestDelete()
	end
end)
