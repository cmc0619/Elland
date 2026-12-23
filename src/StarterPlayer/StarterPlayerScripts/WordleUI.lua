--[[
	WordleUI
	Client-side Wordle game interface
	"Premium" Design Edition
]]

local ContextActionService = game:GetService("ContextActionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")

local Constants = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Constants"))

local WordleUI = {}

-- Remote Events
local WordleGuess
local WordleResult
local WordleNewGame

WordleUI.IsOpen = false
WordleUI.CurrentGuess = ""
WordleUI.CurrentRow = 1
WordleUI.GuessBoxes = {}
WordleUI.KeyboardButtons = {}
-- Busy = waiting on the server or playing the reveal animation. Keys are
-- ignored meanwhile, so a double-tapped ENTER can't burn two guesses.
WordleUI.Busy = false
-- Finished = today's puzzle is over (won or out of attempts)
WordleUI.Finished = false
-- Bumped on every Open/Close so delayed work from an earlier session
-- (reveal animations, fades, timeouts) can tell it is stale and stop.
WordleUI.SessionToken = 0
WordleUI.MessageToken = 0
-- Best status shown so far per keyboard key: 1 absent, 2 present, 3 correct
WordleUI.KeyRank = {}

local STATUS_RANK = { absent = 1, present = 2, correct = 3 }
local TYPING_ACTION = "WordleTyping"

-- Modern Color Palette
local COLORS = {
	CORRECT = Color3.fromRGB(106, 170, 100),    -- Green
	PRESENT = Color3.fromRGB(201, 180, 88),     -- Yellow
	ABSENT = Color3.fromRGB(120, 124, 126),     -- Grey
	EMPTY = Color3.fromRGB(251, 252, 255),      -- Off-white
	BORDER = Color3.fromRGB(223, 224, 226),     -- Light border
	ACTIVE = Color3.fromRGB(135, 138, 140),     -- Active border
	TEXT = Color3.fromRGB(26, 26, 27),          -- Dark text
	BACKGROUND = Color3.fromRGB(255, 255, 255), -- White bg
	OVERLAY = Color3.fromRGB(0, 0, 0),          -- Dark overlay
	KEY_BG = Color3.fromRGB(211, 214, 218),     -- Keyboard key
}

-- Create the main Wordle UI
function WordleUI:CreateUI()
	local screenGui = Instance.new("ScreenGui")
	screenGui.Name = "WordleUI"
	screenGui.ResetOnSpawn = false
	screenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	screenGui.Enabled = false

	-- Background dimmer. It is a TextButton so tapping anywhere outside the
	-- panel closes the UI - important on phones where the close button can
	-- be hard to reach.
	local dimmer = Instance.new("TextButton")
	dimmer.Name = "Dimmer"
	dimmer.Size = UDim2.new(1, 0, 1, 0)
	dimmer.BackgroundColor3 = COLORS.OVERLAY
	dimmer.BackgroundTransparency = 1 -- Start transparent for fade in
	dimmer.BorderSizePixel = 0
	dimmer.Text = ""
	dimmer.AutoButtonColor = false
	dimmer.Parent = screenGui

	dimmer.Activated:Connect(function()
		self:Close()
	end)

	-- Main container. Wide (landscape) layout: guess grid on the left,
	-- keyboard on the right. The UIScale below shrinks the whole panel
	-- uniformly on small screens, so this fixed-pixel layout stays simple.
	local container = Instance.new("Frame")
	container.Name = "Container"
	container.Size = UDim2.new(0, 660, 0, 400)
	container.Position = UDim2.new(0.5, 0, 0.55, 0) -- Start slightly lower for slide up
	container.AnchorPoint = Vector2.new(0.5, 0.5)
	container.BackgroundColor3 = COLORS.BACKGROUND
	container.BorderSizePixel = 0
	-- Sink taps on the panel so they don't fall through to the dimmer,
	-- whose Activated handler closes the UI.
	container.Active = true
	container.Parent = screenGui

	-- Fit the 660x400 panel to the viewport (phones in landscape can be
	-- under 400 px tall), with a small margin for notches/rounded corners.
	local uiScale = Instance.new("UIScale")
	uiScale.Parent = container

	local function fitToViewport()
		local camera = workspace.CurrentCamera
		if camera then
			local vp = camera.ViewportSize
			uiScale.Scale = math.min(1, (vp.X - 24) / 660, (vp.Y - 24) / 400)
		end
	end

	local camera = workspace.CurrentCamera
	if camera then
		camera:GetPropertyChangedSignal("ViewportSize"):Connect(fitToViewport)
	end
	fitToViewport()

	-- Styling: Shadow
	local shadow = Instance.new("UIStroke")
	shadow.Thickness = 6
	shadow.Transparency = 0.8
	shadow.Color = Color3.new(0, 0, 0)
	shadow.Parent = container

	-- Styling: Rounded Corners
	local containerCorner = Instance.new("UICorner")
	containerCorner.CornerRadius = UDim.new(0, 16)
	containerCorner.Parent = container

	-- Header
	local header = Instance.new("Frame")
	header.Name = "Header"
	header.Size = UDim2.new(1, 0, 0, 50)
	header.BackgroundTransparency = 1
	header.Parent = container

	local headerBorder = Instance.new("Frame")
	headerBorder.Name = "Border"
	headerBorder.Size = UDim2.new(1, 0, 0, 1)
	headerBorder.Position = UDim2.new(0, 0, 1, -1)
	headerBorder.BackgroundColor3 = COLORS.BORDER
	headerBorder.BorderSizePixel = 0
	headerBorder.Parent = header

	local title = Instance.new("TextLabel")
	title.Name = "Title"
	title.Size = UDim2.new(1, 0, 1, 0)
	title.BackgroundTransparency = 1
	title.Text = "Wordle"
	title.TextSize = 24
	title.Font = Enum.Font.GothamBold
	title.TextColor3 = COLORS.TEXT
	title.Parent = header

	-- Close button (big enough for thumbs)
	local closeButton = Instance.new("TextButton")
	closeButton.Name = "CloseButton"
	closeButton.Size = UDim2.new(0, 44, 0, 44)
	closeButton.Position = UDim2.new(1, -45, 0.5, 0)
	closeButton.AnchorPoint = Vector2.new(0, 0.5)
	closeButton.BackgroundTransparency = 1
	closeButton.Text = "X"
	closeButton.TextSize = 20
	closeButton.Font = Enum.Font.Gotham
	closeButton.TextColor3 = COLORS.ABSENT
	closeButton.Parent = header

	closeButton.MouseButton1Click:Connect(function()
		self:Close()
	end)

	-- Stats/Message display
	local messageLabel = Instance.new("TextLabel")
	messageLabel.Name = "Message"
	messageLabel.Size = UDim2.new(1, -40, 0, 26)
	messageLabel.Position = UDim2.new(0.5, 0, 0, 52)
	messageLabel.AnchorPoint = Vector2.new(0.5, 0)
	messageLabel.BackgroundTransparency = 1
	messageLabel.Text = "Welcome!"
	messageLabel.TextSize = 14
	messageLabel.Font = Enum.Font.Gotham
	messageLabel.TextColor3 = COLORS.TEXT
	messageLabel.Parent = container

	-- Grid for guesses (left side of the wide layout).
	-- 5 cols * 48 + 4 * 5 gap = 260 wide; 6 rows * 48 + 5 * 5 gap = 313 tall.
	local gridFrame = Instance.new("Frame")
	gridFrame.Name = "GridFrame"
	gridFrame.Size = UDim2.new(0, 260, 0, 313)
	gridFrame.Position = UDim2.new(0, 20, 0, 80)
	gridFrame.BackgroundTransparency = 1
	gridFrame.Parent = container

	local gridLayout = Instance.new("UIGridLayout")
	gridLayout.CellSize = UDim2.new(0, 48, 0, 48)
	gridLayout.CellPadding = UDim2.new(0, 5, 0, 5)
	gridLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	gridLayout.SortOrder = Enum.SortOrder.LayoutOrder
	gridLayout.Parent = gridFrame

	-- Create 6x5 grid
	for row = 1, Constants.WORDLE.MAX_ATTEMPTS do
		self.GuessBoxes[row] = {}
		for col = 1, Constants.WORDLE.WORD_LENGTH do
			local box = Instance.new("Frame")
			box.Name = "Box_" .. row .. "_" .. col
			box.LayoutOrder = (row - 1) * 5 + col
			box.BackgroundColor3 = COLORS.BACKGROUND
			box.Parent = gridFrame

			local stroke = Instance.new("UIStroke")
			stroke.Thickness = 2
			stroke.Color = COLORS.BORDER
			stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
			stroke.Parent = box

			local letter = Instance.new("TextLabel")
			letter.Name = "Letter"
			letter.Size = UDim2.new(1, 0, 1, 0)
			letter.BackgroundTransparency = 1
			letter.Text = ""
			letter.TextSize = 28
			letter.Font = Enum.Font.GothamBold
			letter.TextColor3 = COLORS.TEXT
			letter.Parent = box

			self.GuessBoxes[row][col] = box
		end
	end

	-- Keyboard (right side of the wide layout, big thumb-friendly keys)
	local keyboardFrame = Instance.new("Frame")
	keyboardFrame.Name = "KeyboardFrame"
	keyboardFrame.Size = UDim2.new(0, 350, 0, 176)
	keyboardFrame.Position = UDim2.new(0, 296, 0, 148)
	keyboardFrame.BackgroundTransparency = 1
	keyboardFrame.Parent = container

	local keyboardLayout = {
		{"Q", "W", "E", "R", "T", "Y", "U", "I", "O", "P"},
		{"A", "S", "D", "F", "G", "H", "J", "K", "L"},
		{"ENTER", "Z", "X", "C", "V", "B", "N", "M", "<"}
	}

	local rowHeight = 56
	local keyGap = 4

	for rowIndex, keys in ipairs(keyboardLayout) do
		local rowFrame = Instance.new("Frame")
		rowFrame.Size = UDim2.new(1, 0, 0, rowHeight)
		rowFrame.Position = UDim2.new(0, 0, 0, (rowIndex - 1) * (rowHeight + keyGap))
		rowFrame.BackgroundTransparency = 1
		rowFrame.Parent = keyboardFrame

		local list = Instance.new("UIListLayout")
		list.FillDirection = Enum.FillDirection.Horizontal
		list.HorizontalAlignment = Enum.HorizontalAlignment.Center
		list.Padding = UDim.new(0, keyGap)
		list.Parent = rowFrame

		for _, key in ipairs(keys) do
			local keyButton = Instance.new("TextButton")
			keyButton.Name = "Key_" .. key

			local width = 30
			if key == "ENTER" or key == "<" then width = 50 end

			keyButton.Size = UDim2.new(0, width, 1, 0)
			keyButton.BackgroundColor3 = COLORS.KEY_BG
			keyButton.Text = key
			keyButton.TextSize = 16
			keyButton.Font = Enum.Font.GothamBold
			keyButton.TextColor3 = COLORS.TEXT
			keyButton.AutoButtonColor = false -- handled manually for style
			keyButton.Parent = rowFrame

			local corner = Instance.new("UICorner")
			corner.CornerRadius = UDim.new(0, 4)
			corner.Parent = keyButton

			self.KeyboardButtons[key] = keyButton

			-- Hover effect
			keyButton.MouseEnter:Connect(function()
				TweenService:Create(keyButton, TweenInfo.new(0.2), {BackgroundTransparency = 0.2}):Play()
			end)
			keyButton.MouseLeave:Connect(function()
				TweenService:Create(keyButton, TweenInfo.new(0.2), {BackgroundTransparency = 0}):Play()
			end)

			keyButton.MouseButton1Click:Connect(function()
				self:HandleKeyPress(key)
			end)
		end
	end

	screenGui.Parent = playerGui
	self.ScreenGui = screenGui
	self.Dimmer = dimmer
	self.Container = container
	self.MessageLabel = messageLabel

	print("Wordle UI created")
end

local function statusColor(status)
	if status == "correct" then
		return COLORS.CORRECT
	elseif status == "present" then
		return COLORS.PRESENT
	end
	return COLORS.ABSENT
end

-- Color a keyboard key, never downgrading (green stays green, yellow never
-- drops back to grey)
function WordleUI:PaintKey(letter, status, animate)
	local keyButton = self.KeyboardButtons[letter]
	local rank = STATUS_RANK[status] or 1
	if not keyButton or rank <= (self.KeyRank[letter] or 0) then
		return
	end
	self.KeyRank[letter] = rank

	local goal = {
		BackgroundColor3 = statusColor(status),
		TextColor3 = Color3.fromRGB(255, 255, 255),
	}
	if animate then
		TweenService:Create(keyButton, TweenInfo.new(0.4), goal):Play()
	else
		keyButton.BackgroundColor3 = goal.BackgroundColor3
		keyButton.TextColor3 = goal.TextColor3
	end
end

-- Show a finished/filled cell without animation
function WordleUI:PaintBox(row, col, letterData)
	local box = self.GuessBoxes[row] and self.GuessBoxes[row][col]
	if not box then
		return
	end
	box.Rotation = 0
	box.BackgroundColor3 = statusColor(letterData.status)
	box:FindFirstChild("UIStroke").Transparency = 1
	local letter = box:FindFirstChild("Letter")
	letter.Text = letterData.letter
	letter.TextColor3 = Color3.fromRGB(255, 255, 255)
end

-- Handle key press (on-screen keys and the physical keyboard)
function WordleUI:HandleKeyPress(key)
	if not self.IsOpen or self.Busy or self.Finished then
		return
	end
	if not self.GuessBoxes[self.CurrentRow] then
		return
	end

	if key == "ENTER" then
		self:SubmitGuess()
	elseif key == "<" then
		if string.len(self.CurrentGuess) > 0 then
			self.CurrentGuess = string.sub(self.CurrentGuess, 1, -2)
			self:UpdateDisplay()
		end
	else
		-- Letter
		if string.len(self.CurrentGuess) < Constants.WORDLE.WORD_LENGTH then
			self.CurrentGuess = self.CurrentGuess .. key

			-- Pop animation for typing. Tween the letter's TextSize, not the
			-- box Size: the UIGridLayout owns cell sizes and would fight a
			-- Size tween.
			local box = self.GuessBoxes[self.CurrentRow][string.len(self.CurrentGuess)]
			local letter = box and box:FindFirstChild("Letter")
			if letter then
				letter.TextSize = 34
				TweenService:Create(letter, TweenInfo.new(0.15, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
					TextSize = 28
				}):Play()
			end

			self:UpdateDisplay()
		end
	end
end

-- Update the display
function WordleUI:UpdateDisplay()
	local rowBoxes = self.GuessBoxes[self.CurrentRow]
	if not rowBoxes then
		return
	end

	for col = 1, Constants.WORDLE.WORD_LENGTH do
		local box = rowBoxes[col]
		local letter = box:FindFirstChild("Letter")
		local stroke = box:FindFirstChild("UIStroke")

		if col <= string.len(self.CurrentGuess) then
			letter.Text = string.sub(self.CurrentGuess, col, col)
			stroke.Color = COLORS.ACTIVE
			stroke.Thickness = 2
		else
			letter.Text = ""
			stroke.Color = COLORS.BORDER
			stroke.Thickness = 2
		end
	end
end

-- Submit guess
function WordleUI:SubmitGuess()
	if string.len(self.CurrentGuess) ~= Constants.WORDLE.WORD_LENGTH then
		self:FlashMessage("Not enough letters")
		-- Flash the row borders to indicate the rejection (a positional
		-- shake would fight the UIGridLayout)
		local rowBoxes = self.GuessBoxes[self.CurrentRow]
		for _, box in pairs(rowBoxes) do
			local stroke = box:FindFirstChild("UIStroke")
			stroke.Color = COLORS.ABSENT
			task.delay(0.2, function()
				stroke.Color = COLORS.ACTIVE
				self:UpdateDisplay()
			end)
		end
		return
	end

	-- Lock the keyboard until the server answers (and the reveal finishes)
	self.Busy = true
	self.SubmitCount = (self.SubmitCount or 0) + 1
	local submitId = self.SubmitCount
	self.PendingSubmit = submitId
	self.PendingSession = self.SessionToken
	WordleGuess:FireServer(self.CurrentGuess)

	-- Safety net: never stay locked forever if the reply gets lost. Rather
	-- than guessing whether the server counted the guess, ask it for the
	-- real board (HandleNewGame repaints it and unlocks the keys).
	task.delay(8, function()
		if self.PendingSubmit == submitId and self.PendingSession == self.SessionToken then
			self.PendingSubmit = nil
			self:SetMessage("Checking with the library...")
			if WordleNewGame then
				WordleNewGame:FireServer()
			end
		end
	end)
end

-- Handle result from server
function WordleUI:HandleResult(data)
	-- Only the answer to the guess THIS open board is waiting on counts.
	-- (If the board was closed or reopened meanwhile, the fresh state the
	-- server sends on open already includes that guess.)
	if not self.IsOpen or type(data) ~= "table"
		or self.PendingSubmit == nil or self.PendingSession ~= self.SessionToken then
		return
	end
	self.PendingSubmit = nil -- Tells the safety net above that the answer arrived

	if not data.success or type(data.result) ~= "table" then
		self.Busy = false
		self:FlashMessage(data.error or "Something went wrong")
		return
	end

	local token = self.SessionToken
	local row = self.CurrentRow

	-- Reveal animation. Flip via Rotation instead of Size so the tween
	-- doesn't fight the UIGridLayout, which owns cell sizes.
	for col, letterData in ipairs(data.result) do
		local box = self.GuessBoxes[row] and self.GuessBoxes[row][col]
		if not box then
			break
		end
		local letter = box:FindFirstChild("Letter")
		local stroke = box:FindFirstChild("UIStroke")

		-- Cascading delay
		task.wait(0.2)
		if self.SessionToken ~= token then
			return -- UI was closed/reopened mid-reveal; that session owns the board now
		end

		-- Flip part 1: rotate away
		local tween1 = TweenService:Create(box, TweenInfo.new(0.2, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
			Rotation = 90
		})
		tween1:Play()
		tween1.Completed:Wait()
		if self.SessionToken ~= token then
			return
		end

		-- Apply state while flipped
		box.BackgroundColor3 = statusColor(letterData.status)
		stroke.Transparency = 1 -- Hide border on filled cells
		letter.Text = letterData.letter
		letter.TextColor3 = Color3.fromRGB(255, 255, 255) -- White text on colored bg

		-- Flip part 2: rotate back
		TweenService:Create(box, TweenInfo.new(0.2, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
			Rotation = 0
		}):Play()

		self:PaintKey(letterData.letter, letterData.status, true)
	end

	if data.complete then
		self.Finished = true
		self.Busy = false

		local msg
		if data.won then
			local flavor = {"Genius", "Magnificent", "Impressive", "Splendid", "Great", "Phew"}
			msg = flavor[math.min(data.attempts, #flavor)] .. "!"
			if data.reward then
				msg = msg .. "  +" .. data.reward .. " " .. Constants.CURRENCY_NAME
			end
		else
			-- The server's message contains the actual answer
			msg = data.message or "Out of attempts!"
		end

		-- The message stays up and the board stays open so the player can
		-- look at their finished puzzle; they close it when they're ready.
		self:SetMessage(msg .. "  Come back tomorrow!")
	else
		self.CurrentRow = row + 1
		self.CurrentGuess = ""
		self.Busy = false
	end
end

-- Show a message that stays until something replaces it
function WordleUI:SetMessage(text)
	self.MessageToken = self.MessageToken + 1
	-- Stop a fade that is already running, or it would carry on and make
	-- this new message invisible
	if self.MessageFade then
		self.MessageFade:Cancel()
		self.MessageFade = nil
	end
	self.MessageLabel.Text = text
	self.MessageLabel.TextTransparency = 0
end

-- Flash message on screen
function WordleUI:FlashMessage(text)
	self:SetMessage(text)
	local token = self.MessageToken

	-- Fade out after delay (unless a newer message took over)
	task.delay(1.5, function()
		if self.MessageToken == token then
			self.MessageFade = TweenService:Create(self.MessageLabel, TweenInfo.new(1), {TextTransparency = 1})
			self.MessageFade:Play()
		end
	end)
end

-- Physical keyboard support. While the board is open the letter keys are
-- SUNK so typing a guess doesn't also walk the character around (WASD) or
-- pop the zone map open (M).
function WordleUI:BindTyping()
	local keyCodes = { Enum.KeyCode.Return, Enum.KeyCode.KeypadEnter, Enum.KeyCode.Backspace }
	for byte = string.byte("A"), string.byte("Z") do
		table.insert(keyCodes, Enum.KeyCode[string.char(byte)])
	end

	ContextActionService:BindActionAtPriority(TYPING_ACTION, function(_, inputState, inputObject)
		if inputState == Enum.UserInputState.Begin then
			local keyCode = inputObject.KeyCode
			if keyCode == Enum.KeyCode.Return or keyCode == Enum.KeyCode.KeypadEnter then
				self:HandleKeyPress("ENTER")
			elseif keyCode == Enum.KeyCode.Backspace then
				self:HandleKeyPress("<")
			else
				self:HandleKeyPress(keyCode.Name)
			end
		end
		return Enum.ContextActionResult.Sink
	end, false, Enum.ContextActionPriority.High.Value, table.unpack(keyCodes))
end

function WordleUI:UnbindTyping()
	ContextActionService:UnbindAction(TYPING_ACTION)
end

-- Blank every cell and keyboard key
function WordleUI:ResetBoard()
	-- Reset visual state of grid
	for row = 1, Constants.WORDLE.MAX_ATTEMPTS do
		for col = 1, Constants.WORDLE.WORD_LENGTH do
			local box = self.GuessBoxes[row][col]
			if box then
				box.Rotation = 0
				box.BackgroundColor3 = COLORS.BACKGROUND
				box:FindFirstChild("Letter").Text = ""
				box:FindFirstChild("Letter").TextColor3 = COLORS.TEXT
				box:FindFirstChild("UIStroke").Color = COLORS.BORDER
				box:FindFirstChild("UIStroke").Transparency = 0
			end
		end
	end

	-- Reset Keyboard
	table.clear(self.KeyRank)
	for _, button in pairs(self.KeyboardButtons) do
		button.BackgroundColor3 = COLORS.KEY_BG
		button.TextColor3 = COLORS.TEXT
	end
end

-- Open Wordle UI
function WordleUI:Open()
	if self.IsOpen then return end
	if not self.ScreenGui then self:CreateUI() end

	self.IsOpen = true
	self.SessionToken = self.SessionToken + 1
	local token = self.SessionToken

	self.ScreenGui.Enabled = true

	self.CurrentGuess = ""
	self.CurrentRow = 1
	self.Finished = false
	self.PendingSubmit = nil
	self.Busy = true -- Until the server sends today's board (HandleNewGame)
	self:SetMessage("Opening today's puzzle...")

	self:ResetBoard()

	self:BindTyping()

	-- Entrance Animation
	self.Dimmer.BackgroundTransparency = 1
	self.Container.Position = UDim2.new(0.5, 0, 0.55, 0) -- Start lower

	local tweenDim = TweenService:Create(self.Dimmer, TweenInfo.new(0.3), {BackgroundTransparency = 0.5})
	local tweenCont = TweenService:Create(self.Container, TweenInfo.new(0.4, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {
		Position = UDim2.new(0.5, 0, 0.5, 0)
	})

	tweenDim:Play()
	tweenCont:Play()

	-- Request State
	if WordleNewGame then WordleNewGame:FireServer() end

	-- If the board never arrives, say so instead of sitting there locked
	task.delay(8, function()
		if self.SessionToken == token and self.Busy and not self.Finished and self.CurrentRow == 1
			and self.MessageLabel.Text == "Opening today's puzzle..." then
			self:SetMessage("Couldn't reach the library - close and try again")
		end
	end)
end

-- Close Wordle UI
function WordleUI:Close()
	if not self.IsOpen then return end
	self.IsOpen = false
	self.SessionToken = self.SessionToken + 1
	self:UnbindTyping()

	-- Exit Animation
	local tweenDim = TweenService:Create(self.Dimmer, TweenInfo.new(0.3), {BackgroundTransparency = 1})
	local tweenCont = TweenService:Create(self.Container, TweenInfo.new(0.3, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
		Position = UDim2.new(0.5, 0, 0.55, 0)
	})

	tweenDim:Play()
	tweenCont:Play()

	tweenCont.Completed:Wait()

	-- Only hide if it wasn't reopened during the exit animation (hiding
	-- then would leave the UI open-but-invisible until the next rejoin)
	if not self.IsOpen then
		self.ScreenGui.Enabled = false
	end
end

-- Handle new game state (restore today's board, finished or not)
function WordleUI:HandleNewGame(data)
	if not self.IsOpen or type(data) ~= "table" then
		return
	end

	local guesses = type(data.guesses) == "table" and data.guesses or {}

	-- Start clean: at midnight the open board still shows yesterday's rows
	self:ResetBoard()

	-- Restore previous attempts (no animation)
	for i, guess in ipairs(guesses) do
		if type(guess) == "table" and type(guess.result) == "table" then
			for col, letterData in ipairs(guess.result) do
				self:PaintBox(i, col, letterData)
				self:PaintKey(letterData.letter, letterData.status, false)
			end
		end
	end

	self.CurrentRow = #guesses + 1
	self.CurrentGuess = ""
	self.PendingSubmit = nil
	self.Busy = false
	self:UpdateDisplay() -- Clears any half-typed letters left in the new current row

	if data.complete then
		self.Finished = true
		if data.won then
			self:SetMessage("You solved today's Wordle! Come back tomorrow.")
		elseif data.answer then
			self:SetMessage("Today's word was " .. tostring(data.answer) .. ". Come back tomorrow!")
		else
			self:SetMessage("That's today's Wordle done. Come back tomorrow!")
		end
	else
		self.Finished = false
		self:SetMessage(data.newDay and "It's a new day - here's a fresh puzzle!" or "Guess the Wordle")
	end
end

-- Initialize
function WordleUI:Init()
	-- Lazy load Remotes
	WordleGuess = ReplicatedStorage:WaitForChild("WordleGuess", 10)
	WordleResult = ReplicatedStorage:WaitForChild("WordleResult", 10)
	WordleNewGame = ReplicatedStorage:WaitForChild("WordleNewGame", 10)

	if not (WordleGuess and WordleResult and WordleNewGame) then
		warn("WordleUI: Missing Remotes")
		return
	end

	self:CreateUI()

	-- Wrap handlers in task.spawn so their animation delays don't block
	-- the RemoteEvent dispatch thread.
	WordleResult.OnClientEvent:Connect(function(data)
		task.spawn(function()
			self:HandleResult(data)
		end)
	end)
	WordleNewGame.OnClientEvent:Connect(function(data)
		task.spawn(function()
			self:HandleNewGame(data)
		end)
	end)

	print("WordleUI Initialized")
end

return WordleUI
