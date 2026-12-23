--[[
	PlayerDataService
	Handles player data loading, saving, and management using Roblox's
	built-in DataStoreService (raw UpdateAsync with retry logic).
	Persistent storage for player progress, currency, and unlocks across
	all zones.

	Sessions: every visit gets its own session, keyed by the Player OBJECT
	(not the UserId), so a player who leaves and quickly rejoins can never
	have their new visit's data unloaded by the old visit's cleanup.

	Lock: while a session is live, the saved profile carries a SessionLock
	with that session's id. Loading takes the lock, every save checks it,
	and the leaving save clears it. A server that finds somebody else's
	lock waits for that leaving save to finish instead of loading an old
	copy, and an old server can never save over a newer session.
]]

local Players = game:GetService("Players")
local DataStoreService = game:GetService("DataStoreService")
local HttpService = game:GetService("HttpService")
local RunService = game:GetService("RunService")

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Constants = require(ReplicatedStorage.Shared.Constants)

local PlayerDataService = {}

-- DataStore setup. GetDataStore itself can THROW (e.g. in a place that has
-- never been published), and an error at module load would take the whole
-- server Init down with it - so fetch it lazily inside a pcall instead.
local playerDataStore = nil
local function getStore()
	if not playerDataStore then
		local ok, store = pcall(function()
			return DataStoreService:GetDataStore("PlayerData_v1")
		end)
		if ok then
			playerDataStore = store
		else
			error("DataStore unavailable: " .. tostring(store))
		end
	end
	return playerDataStore
end

local REQUEST_RETRIES = 3 -- Attempts per load/save before giving up
local AUTOSAVE_INTERVAL = 300 -- Seconds; also refreshes the session lock
local LOCK_EXPIRY = 600 -- A lock this old belongs to a crashed server (keep above AUTOSAVE_INTERVAL)
local LOCK_WAIT = 15 -- Seconds to wait for another server's leaving save before taking over
local LOCK_POLL = 2 -- Seconds between checks while waiting
local SHUTDOWN_WAIT = 25 -- BindToClose is cut off at 30 seconds

-- Default player data structure.
-- LastPlayed is set at data-creation time (not at module load).
-- mergeData on load adds any new fields here to existing saves, so adding
-- a field below is always migration-safe.
local DEFAULT_DATA = {
	Currency = Constants.STARTING_CURRENCY, -- 100
	Level = 1,
	Experience = 0,
	-- Pet Corner: adopted pet IDs and the pet currently following the player
	Pets = {},
	ActivePet = nil,
	-- Ella's Bake Shop: recipes the player has baked
	BakeryItems = {},
	-- Music Note Hunt: collected note indexes + completion flag
	HuntNotes = {},
	HuntCompleted = false,
	-- Talent Show: shows hosted at Ella's Stage + best audience reaction
	TalentShowsHosted = 0,
	BestApplause = 0,
	-- Algebra Academy: Linear Lab practice stats
	AlgebraStats = {
		Sessions = 0,
		Correct = 0,
		BestStreak = 0,
	},
	Zones = {
		WordleLibrary = {
			Completed = {},
			BestScores = {},
		},
		FashionBoutique = {
			OwnedItems = {},
			CurrentOutfit = {},
		},
		BuildingArea = {
			Builds = {},
		},
	},
	Settings = {
		MusicVolume = 0.7,
		SFXVolume = 0.8,
	},
	LastPlayed = nil,
}

--[[
	Live sessions, keyed by Player object:
	  id       string   Unique id written into the profile's SessionLock
	  data     table?   The player's data (nil until it has loaded)
	  fallback boolean? Running on default data because the real save could
	                    not be loaded. Never written back, so a Studio hiccup
	                    can't overwrite real progress with a fresh profile.
	  leaving  boolean? The visit is over; the next write clears the lock
]]
local sessions = {}

-- [UserId] = number of loads/saves still running. Shutdown waits for this
-- to empty, which covers players who have already left the server.
local pendingRequests = {}

-- Callbacks that must finish before a leaving player's final save
local leavingCallbacks = {}

local function beginRequest(userId)
	pendingRequests[userId] = (pendingRequests[userId] or 0) + 1
end

local function endRequest(userId)
	local count = (pendingRequests[userId] or 1) - 1
	pendingRequests[userId] = if count > 0 then count else nil
end

-- Deep copy function for tables
local function deepCopy(original)
	local copy = {}
	for k, v in pairs(original) do
		if type(v) == "table" then
			copy[k] = deepCopy(v)
		else
			copy[k] = v
		end
	end
	return copy
end

-- Merge saved data with default data (adds new fields if defaults updated)
local function mergeData(savedData, defaultData)
	local merged = deepCopy(defaultData)

	for key, value in pairs(savedData) do
		if type(value) == "table" and type(merged[key]) == "table" then
			merged[key] = mergeData(value, merged[key])
		else
			merged[key] = value
		end
	end

	return merged
end

local function lockOf(profile)
	local lock = type(profile) == "table" and profile.SessionLock
	return type(lock) == "table" and lock or nil
end

-- What gets written to the DataStore: the data plus this session's lock.
-- (The lock never goes into the live data itself.)
local function buildPayload(session, data)
	local payload = table.clone(data)
	payload.SessionLock = nil
	if not session.leaving then
		payload.SessionLock = { Id = session.id, Time = os.time() }
	end
	return payload
end

-- Load a profile and take its lock in one step. Returns true and the data,
-- or false when the DataStore failed or the player left while waiting.
function PlayerDataService:LoadData(player, session)
	local userId = player.UserId
	local deadline = os.clock() + LOCK_WAIT
	local failures = 0

	while true do
		local data = nil
		local isNew = false
		local lockedElsewhere = false
		local takeOver = os.clock() >= deadline

		local success = pcall(function()
			-- The callback can run more than once, so it sets every result anew
			getStore():UpdateAsync(userId, function(saved)
				data = nil
				isNew = false
				lockedElsewhere = false

				local lock = lockOf(saved)
				if session.leaving and not (lock and lock.Id == session.id) then
					return nil -- Cancel: a visit that is already over must not take the lock
				end
				if lock and lock.Id ~= session.id and not takeOver
					and os.time() - (tonumber(lock.Time) or 0) < LOCK_EXPIRY then
					lockedElsewhere = true
					return nil -- Cancel: the other server is still saving
				end

				if type(saved) == "table" then
					-- Merge with defaults to add any new fields
					data = mergeData(saved, DEFAULT_DATA)
					data.SessionLock = nil
				else
					-- New player: stamp LastPlayed at creation time
					isNew = true
					data = deepCopy(DEFAULT_DATA)
					data.LastPlayed = os.time()
				end
				return buildPayload(session, data)
			end)
		end)

		if success and data then
			print(isNew and "Created new data for" or "Loaded data for", player.Name)
			return true, data
		elseif success and session.leaving then
			return false, nil
		elseif success and lockedElsewhere then
			task.wait(LOCK_POLL)
		else
			failures += 1
			warn("Failed to load data for", player.Name, "- Attempt", failures, "/", REQUEST_RETRIES)
			if failures >= REQUEST_RETRIES then
				return false, nil
			end
			task.wait(1)
		end
	end
end

-- Write one session to the DataStore, but only while it still owns the lock
local function writeSession(player, session)
	local userId = player.UserId
	local data = session.data

	-- Update last played timestamp
	data.LastPlayed = os.time()

	beginRequest(userId)
	local saved = false

	for attempt = 1, REQUEST_RETRIES do
		local lostLock = false
		local success = pcall(function()
			getStore():UpdateAsync(userId, function(stored)
				lostLock = false
				local lock = lockOf(stored)
				if stored ~= nil and not (lock and lock.Id == session.id) then
					lostLock = true
					return nil -- Cancel: this copy is no longer the newest
				end
				return buildPayload(session, data)
			end)
		end)

		if success then
			saved = not lostLock
			if lostLock then
				warn("Save skipped for", player.Name, "- already saved, or a newer session owns the profile")
			end
			break
		end

		warn("Failed to save data for", player.Name, "- Attempt", attempt, "/", REQUEST_RETRIES)
		if attempt < REQUEST_RETRIES then
			task.wait(1)
		end
	end

	endRequest(userId)
	return saved
end

-- Save player data to DataStore
function PlayerDataService:SaveData(player)
	local session = sessions[player]

	if not session or not session.data then
		warn("No data to save for", player.Name)
		return false
	end

	if session.fallback then
		return false -- Default data from a failed load: never write it back
	end

	return writeSession(player, session)
end

-- Get player data from cache
function PlayerDataService:GetData(player)
	local session = sessions[player]
	return session and session.data
end

-- Update specific data field
function PlayerDataService:UpdateData(player, path, value)
	local data = self:GetData(player)
	if not data then
		warn("No data found for", player.Name)
		return false
	end

	-- Handle nested paths like "Zones.WordleLibrary.Completed"
	local keys = string.split(path, ".")
	local current = data

	for i = 1, #keys - 1 do
		if not current[keys[i]] then
			current[keys[i]] = {}
		end
		current = current[keys[i]]
	end

	current[keys[#keys]] = value
	return true
end

-- Register a callback(player) that runs just BEFORE a leaving player's
-- final save. Use this instead of PlayerRemoving for anything that still
-- changes the player's data. The callback must not yield.
function PlayerDataService:OnLeaving(callback)
	table.insert(leavingCallbacks, callback)
end

-- Start a player's session: load their data (or fall back / kick)
function PlayerDataService:StartSession(player)
	if sessions[player] then
		return
	end

	local userId = player.UserId
	local session = { id = HttpService:GenerateGUID(false) }
	sessions[player] = session

	-- A quick rejoin to this same server: let the last visit's save finish
	while pendingRequests[userId] and not session.leaving do
		task.wait(0.1)
	end
	if session.leaving then
		return
	end

	beginRequest(userId)
	local success, data = self:LoadData(player, session)

	if session.leaving or not player.Parent then
		-- Left while the load was still in flight: hand the lock straight
		-- back so the next visit doesn't have to wait for it.
		session.leaving = true
		sessions[player] = nil
		if success then
			session.data = data
			writeSession(player, session)
		end
	elseif success then
		session.data = data
	elseif RunService:IsStudio() then
		-- DataStores don't work in Studio without API access enabled, so
		-- just use default data (flagged so it is never saved)
		warn("Studio mode: Using default data for", player.Name, "(this session will not be saved)")
		local fallbackData = deepCopy(DEFAULT_DATA)
		fallbackData.LastPlayed = os.time()
		session.fallback = true
		session.data = fallbackData
	else
		-- In production, kick player if data fails to load
		player:Kick("Failed to load player data. Please rejoin.")
	end

	endRequest(userId)
end

-- End a player's session: last changes, final save, release the lock
function PlayerDataService:EndSession(player)
	local session = sessions[player]
	if not session or session.leaving then
		return
	end

	if session.data then
		for _, callback in ipairs(leavingCallbacks) do
			local ok, err = pcall(callback, player)
			if not ok then
				warn("Leaving callback failed for", player.Name, "-", err)
			end
		end
	end

	session.leaving = true
	if session.data then
		self:SaveData(player)
	end
	sessions[player] = nil
end

-- Initialize service
function PlayerDataService:Init()
	Players.PlayerAdded:Connect(function(player)
		self:StartSession(player)
	end)
	-- Anyone who connected before this script got here (common in Studio)
	for _, player in ipairs(Players:GetPlayers()) do
		task.spawn(function()
			self:StartSession(player)
		end)
	end

	-- Handle player leaving
	Players.PlayerRemoving:Connect(function(player)
		self:EndSession(player)
	end)

	-- Auto-save
	task.spawn(function()
		while true do
			task.wait(AUTOSAVE_INTERVAL)
			for _, player in ipairs(Players:GetPlayers()) do
				if self:GetData(player) then
					self:SaveData(player)
				end
			end
		end
	end)

	-- Save all data on server shutdown. Saves run in parallel: one slow
	-- save must not eat the shutdown budget of everybody behind it. Then
	-- wait for EVERY running request, including the save of a player who
	-- has already left - when the last player leaves, theirs is the only one.
	game:BindToClose(function()
		for player in pairs(table.clone(sessions)) do
			task.spawn(function()
				self:EndSession(player)
			end)
		end

		local deadline = os.clock() + SHUTDOWN_WAIT
		while next(pendingRequests) ~= nil and os.clock() < deadline do
			task.wait(0.1)
		end
	end)

	print("PlayerDataService initialized")
end

return PlayerDataService
