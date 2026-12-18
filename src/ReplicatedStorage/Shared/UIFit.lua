--[[
	UIFit
	Shrinks a fixed-pixel panel so it always fits on the screen.

	Elland's menus are laid out in plain pixels (e.g. a 520x460 shop
	panel), which is simple and looks right on a computer - but a phone in
	landscape is often under 400 pixels tall, so the bottom of the panel
	(and sometimes the close button) ended up off-screen. UIFit.Apply adds
	a UIScale to the panel and keeps it updated as the screen size changes
	(rotation, window resize), scaling the whole panel down uniformly. It
	never scales UP past 1, so nothing changes on big screens.

	Usage: UIFit.Apply(container, 520, 460)
]]

local GuiService = game:GetService("GuiService")
local Workspace = game:GetService("Workspace")

local UIFit = {}

local DEFAULT_MARGIN = 24 -- Breathing room for notches / rounded corners

function UIFit.Apply(frame, width, height, margin)
	margin = margin or DEFAULT_MARGIN

	local uiScale = Instance.new("UIScale")
	uiScale.Name = "FitScale"
	uiScale.Parent = frame

	local function fit()
		local camera = Workspace.CurrentCamera
		if not camera then
			return
		end

		-- ScreenGuis live below the Roblox top bar, so take it off the
		-- usable height
		local topLeftInset, bottomRightInset = GuiService:GetGuiInset()
		local usable = camera.ViewportSize - topLeftInset - bottomRightInset
		if usable.X <= 0 or usable.Y <= 0 then
			return
		end

		local scale = math.min((usable.X - margin) / width, (usable.Y - margin) / height)
		uiScale.Scale = math.clamp(scale, 0.3, 1)
	end

	local viewportConnection = nil
	local function watchCamera()
		if viewportConnection then
			viewportConnection:Disconnect()
			viewportConnection = nil
		end
		local camera = Workspace.CurrentCamera
		if camera then
			viewportConnection = camera:GetPropertyChangedSignal("ViewportSize"):Connect(fit)
		end
		fit()
	end

	local cameraConnection = Workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(watchCamera)
	watchCamera()

	-- Short-lived panels (the baking minigame) are destroyed after use;
	-- let go of the listeners with them
	frame.Destroying:Connect(function()
		cameraConnection:Disconnect()
		if viewportConnection then
			viewportConnection:Disconnect()
			viewportConnection = nil
		end
	end)

	return uiScale
end

return UIFit
