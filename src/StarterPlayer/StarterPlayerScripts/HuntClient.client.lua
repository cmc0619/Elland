--[[
	HuntClient.client.lua
	Client side of the Music Note Hunt.

	The server (HuntManager) owns collection state; this script:
	  - Spins and bobs every note locally (the server keeps them still, so
	    the animation costs no network traffic and is perfectly smooth).
	  - Hides notes the local player already collected (the server fires
	    HuntNoteUpdate with the collected indexes on join and after every
	    pickup; hiding is local-only so other players still see them).
	  - Shows a small HUD counter with hunt progress ("Notes 3/10").
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Constants = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Constants"))
local HUNT = Constants.HUNT

local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")

local HuntNoteUpdate = ReplicatedStorage:WaitForChild("HuntNoteUpdate", 15)
if not HuntNoteUpdate then
	return -- Server is not running the hunt
end

-- Small progress HUD: top-left, on the same row as the Map button. (It used
-- to sit bottom-right, exactly where the jump button is on a phone.)
local screenGui = Instance.new("ScreenGui")
screenGui.Name = "HuntHUD"
screenGui.ResetOnSpawn = false

local counter = Instance.new("TextLabel")
counter.Name = "HuntCounter"
counter.Size = UDim2.new(0, 120, 0, 36)
counter.Position = UDim2.new(0, 140, 0, 88)
counter.BackgroundColor3 = Color3.fromRGB(255, 205, 60)
counter.BorderSizePixel = 0
counter.Text = "Notes 0/" .. #HUNT.NOTES
counter.TextSize = 16
counter.TextColor3 = Color3.fromRGB(90, 70, 20)
counter.Font = Enum.Font.GothamBold
counter.Parent = screenGui

local counterCorner = Instance.new("UICorner")
counterCorner.CornerRadius = UDim.new(0, 10)
counterCorner.Parent = counter

screenGui.Parent = playerGui

-- [noteIndex] = true for every note this player has already collected
local collected = {}

-- Hide one collected note locally (parts, light, sparkles)
local function hideNote(model)
	for _, descendant in ipairs(model:GetDescendants()) do
		if descendant:IsA("BasePart") then
			descendant.Transparency = 1
		elseif descendant:IsA("ParticleEmitter") then
			descendant.Enabled = false
		elseif descendant:IsA("PointLight") then
			descendant.Enabled = false
		end
	end
end

local function noteIndexOf(model)
	local index = model:GetAttribute("NoteIndex")
	if type(index) == "number" then
		return index
	end
	return tonumber(string.match(model.Name, "^Note(%d+)$"))
end

HuntNoteUpdate.OnClientEvent:Connect(function(collectedNotes, huntCompleted, totalNotes)
	if type(collectedNotes) == "table" then
		for _, noteIndex in ipairs(collectedNotes) do
			collected[noteIndex] = true
		end
	end

	local folder = Workspace:FindFirstChild("MusicNotes")
	if folder then
		for noteIndex in pairs(collected) do
			local model = folder:FindFirstChild("Note" .. noteIndex)
			if model then
				hideNote(model)
			end
		end
	end

	local found = type(collectedNotes) == "table" and #collectedNotes or 0
	totalNotes = type(totalNotes) == "number" and totalNotes or #HUNT.NOTES

	if huntCompleted then
		counter.Text = "Notes " .. totalNotes .. "/" .. totalNotes .. "!"
		counter.BackgroundColor3 = Color3.fromRGB(140, 200, 140)
	else
		counter.Text = "Notes " .. found .. "/" .. totalNotes
	end
end)

-- The folder is rebuilt by the server on start; wait for it, then animate
task.spawn(function()
	local folder = Workspace:WaitForChild("MusicNotes", 60)
	if not folder then
		return
	end

	-- A collected note that streams in later (far-away notes load as you
	-- walk toward them) must be hidden as soon as it arrives
	folder.ChildAdded:Connect(function(model)
		local index = noteIndexOf(model)
		if index and collected[index] then
			task.defer(hideNote, model)
		end
	end)
	-- ...and so must any that were already here if the server's progress
	-- message beat the folder to this client
	for _, model in ipairs(folder:GetChildren()) do
		local index = noteIndexOf(model)
		if index and collected[index] then
			hideNote(model)
		end
	end

	RunService.Heartbeat:Connect(function()
		local t = os.clock()
		for _, model in ipairs(folder:GetChildren()) do
			local index = noteIndexOf(model)
			local base = index and HUNT.NOTES[index]
			if base and not collected[index] and model:IsA("Model") and model.PrimaryPart then
				local phase = index * 0.9 -- Stagger so they don't bob in sync
				local bob = math.sin(t * 1.6 + phase) * HUNT.BOB_AMPLITUDE
				model:PivotTo(
					CFrame.new(base + Vector3.new(0, bob, 0)) * CFrame.Angles(0, t * HUNT.SPIN_SPEED + phase, 0)
				)
			end
		end
	end)
end)
