--[[
	WordleManager
	Manages Wordle game logic, daily words, and player attempts
	Server-authoritative word checking and scoring

	Daily word source: the Random Words API by Kush Creates
	(https://random-words-api.kushcreates.com) - GET /api returns
	[{"word":"WASTE","length":5,"category":"wordle",...}]. The fetched
	word is validated (5 letters, A-Z), retried a few times, and cached
	in memory keyed by date so every player in the server gets the same
	daily word. If the API is unreachable, the daily word falls back to a
	deterministic pick from the vendored Constants.WORDLE.WORDS list using
	Random.new(dateSeed), so the game works fully offline.

	Guess validation: ANY five letters A-Z are accepted. The daily word
	usually comes from the API, and there is no dictionary to check guesses
	against - the old rule ("must be one of the 71 vendored words") meant
	that whenever the API answered, the word of the day could not even be
	typed in, so the puzzle was unwinnable.

	Each player's word for the day is stored with their progress
	(Wordle.TodayWord). Every server fetches its own random word, so without
	this a player who rejoined on a different server would have earlier
	guesses scored against one word and later guesses against another.
]]

local HttpService = game:GetService("HttpService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local WordleManager = {}
WordleManager.PlayerDataService = nil
WordleManager.CurrencyManager = nil

local Constants = require(ReplicatedStorage.Shared.Constants)

-- Remote Events
local WordleGuess = Instance.new("RemoteEvent")
WordleGuess.Name = "WordleGuess"
WordleGuess.Parent = ReplicatedStorage

local WordleResult = Instance.new("RemoteEvent")
WordleResult.Name = "WordleResult"
WordleResult.Parent = ReplicatedStorage

local WordleNewGame = Instance.new("RemoteEvent")
WordleNewGame.Name = "WordleNewGame"
WordleNewGame.Parent = ReplicatedStorage

-- Random Words API (Kush Creates). Verified live: returns an array of
-- objects like {"word":"WASTE","length":5,"category":"wordle"}.
-- category=wordle restricts results to common Wordle-style words.
local WORD_API_URL = "https://random-words-api.kushcreates.com/api?category=wordle&length=5&words=1&type=uppercase"
local API_RETRIES = 3
local API_TIMEOUT = 5 -- seconds per attempt

-- Daily word cache, keyed by date string so all players share one word
local dailyWordCache = {}
-- True while a fetch is running, so two callers never fetch two different
-- "words of the day" at the same time
local fetchInFlight = false

-- Get today's date string
local function getTodayDate()
	local now = os.time()
	local date = os.date("*t", now)
	return string.format("%04d-%02d-%02d", date.year, date.month, date.day)
end

-- Deterministic fallback word from the vendored list, seeded by date so
-- all servers pick the same fallback word on the same day
local function fallbackWord(today)
	local seed = 0
	for i = 1, #today do
		seed = seed * 31 + string.byte(today, i)
	end
	local rng = Random.new(seed)

	local wordList = Constants.WORDLE.WORDS
	return wordList[rng:NextInteger(1, #wordList)]:upper()
end

-- Fetch one 5-letter word from the Random Words API.
-- Returns the word (uppercase) or nil if every attempt failed.
local function fetchWordFromAPI()
	for attempt = 1, API_RETRIES do
		local ok, response = pcall(function()
			return HttpService:RequestAsync({
				Url = WORD_API_URL,
				Method = "GET",
				Timeout = API_TIMEOUT,
			})
		end)

		if ok and response.Success then
			local decodeOk, decoded = pcall(function()
				return HttpService:JSONDecode(response.Body)
			end)

			if decodeOk and type(decoded) == "table" and type(decoded[1]) == "table" and type(decoded[1].word) == "string" then
				local word = decoded[1].word:upper()

				-- Only accept a clean 5-letter A-Z word
				if #word == Constants.WORDLE.WORD_LENGTH and word:match("^[A-Z]+$") then
					return word
				end
			end
		end

		-- Back off briefly before retrying
		if attempt < API_RETRIES then
			task.wait(0.5 * attempt)
		end
	end

	return nil
end

-- Get today's daily word: cached per date, API first, vendored fallback
local function selectDailyWord()
	local today = getTodayDate()

	-- Somebody else is already fetching: wait for their answer
	while fetchInFlight and not dailyWordCache[today] do
		task.wait(0.1)
	end

	if dailyWordCache[today] then
		return dailyWordCache[today]
	end

	fetchInFlight = true
	local word = fetchWordFromAPI() or fallbackWord(today)
	table.clear(dailyWordCache) -- Yesterday's word is no longer needed
	dailyWordCache[today] = word
	fetchInFlight = false
	return word
end

-- Check if a guess is valid: exactly WORD_LENGTH letters, A-Z only
local function isValidWord(word)
	return #word == Constants.WORDLE.WORD_LENGTH and string.match(word, "^[A-Za-z]+$") ~= nil
end

-- Day arithmetic for streaks: "YYYY-MM-DD" -> day number (or nil)
local function dayNumber(dateString)
	local year, month, day = string.match(dateString or "", "^(%d+)-(%d+)-(%d+)$")
	if not year then
		return nil
	end
	return math.floor(os.time({
		year = tonumber(year), month = tonumber(month), day = tonumber(day), hour = 12,
	}) / 86400)
end

-- Check guess against target word
-- Returns array of results: "correct", "present", "absent"
local function checkGuess(guess, target)
	guess = guess:upper()
	target = target:upper()

	local result = {}
	local targetLetters = {}

	-- Count letters in target
	for i = 1, #target do
		local letter = target:sub(i, i)
		targetLetters[letter] = (targetLetters[letter] or 0) + 1
	end

	-- First pass: mark correct positions
	for i = 1, #guess do
		local guessLetter = guess:sub(i, i)
		local targetLetter = target:sub(i, i)

		if guessLetter == targetLetter then
			result[i] = {
				letter = guessLetter,
				status = "correct"
			}
			targetLetters[guessLetter] = targetLetters[guessLetter] - 1
		end
	end

	-- Second pass: mark present/absent
	for i = 1, #guess do
		if not result[i] then
			local guessLetter = guess:sub(i, i)

			if targetLetters[guessLetter] and targetLetters[guessLetter] > 0 then
				result[i] = {
					letter = guessLetter,
					status = "present"
				}
				targetLetters[guessLetter] = targetLetters[guessLetter] - 1
			else
				result[i] = {
					letter = guessLetter,
					status = "absent"
				}
			end
		end
	end

	return result
end

-- Get player's Wordle progress
function WordleManager:GetPlayerProgress(player)
	if not self.PlayerDataService then
		return nil
	end

	local data = self.PlayerDataService:GetData(player)
	if not data then
		return nil
	end

	-- Initialize Wordle data if it doesn't exist
	if not data.Wordle then
		data.Wordle = {
			LastPlayedDate = "",
			TodayAttempts = 0,
			TodayGuesses = {},
			TodayComplete = false,
			TodayWon = false,
			TotalGamesPlayed = 0,
			TotalWins = 0,
			CurrentStreak = 0,
			MaxStreak = 0,
		}
		self.PlayerDataService:UpdateData(player, "Wordle", data.Wordle)
	end

	return data.Wordle
end

-- Roll the player's progress over to a new day (and pin their word for the
-- day). Returns true if anything changed.
function WordleManager:StartDayIfNeeded(progress, serverWord)
	local today = getTodayDate()
	local changed = false

	if progress.LastPlayedDate ~= today then
		progress.LastPlayedDate = today
		progress.TodayAttempts = 0
		progress.TodayGuesses = {}
		progress.TodayComplete = false
		progress.TodayWon = false
		progress.TodayWord = serverWord
		changed = true
	end

	-- Saves from before TodayWord existed (or a damaged value)
	if type(progress.TodayWord) ~= "string" or #progress.TodayWord ~= Constants.WORDLE.WORD_LENGTH then
		progress.TodayWord = serverWord
		changed = true
	end

	return changed
end

-- Handle player guess
function WordleManager:HandleGuess(player, guess)
	if type(guess) ~= "string" or #guess ~= Constants.WORDLE.WORD_LENGTH then
		WordleResult:FireClient(player, {
			success = false,
			error = "Word must be " .. Constants.WORDLE.WORD_LENGTH .. " letters"
		})
		return
	end

	-- Check if valid word
	if not isValidWord(guess) then
		WordleResult:FireClient(player, {
			success = false,
			error = "Letters A-Z only"
		})
		return
	end

	-- Resolve today's word FIRST: this can yield on the very first call of
	-- the day, and everything below must run without yielding so two fast
	-- guesses can't both slip past the attempt checks.
	local serverWord = selectDailyWord()

	local progress = self:GetPlayerProgress(player)
	if not progress then
		WordleResult:FireClient(player, {
			success = false,
			error = "Still loading your save - try again in a moment"
		})
		return
	end

	-- The day changed while the board was open. This guess was made against
	-- yesterday's clues, so don't score it: send today's fresh board.
	if self:StartDayIfNeeded(progress, serverWord) then
		self.PlayerDataService:UpdateData(player, "Wordle", progress)
		self:SendGameState(player, true)
		return
	end

	-- Check if already complete
	if progress.TodayComplete then
		WordleResult:FireClient(player, {
			success = false,
			error = "You've already completed today's Wordle!"
		})
		return
	end

	-- Check if max attempts reached
	if progress.TodayAttempts >= Constants.WORDLE.MAX_ATTEMPTS then
		WordleResult:FireClient(player, {
			success = false,
			error = "No more attempts left!"
		})
		return
	end

	-- Check the guess against THIS PLAYER's word for the day
	local dailyWord = progress.TodayWord
	local result = checkGuess(guess, dailyWord)

	progress.TodayAttempts = progress.TodayAttempts + 1
	table.insert(progress.TodayGuesses, {
		word = guess:upper(),
		result = result
	})

	-- Check if won
	local isCorrect = true
	for _, letterResult in ipairs(result) do
		if letterResult.status ~= "correct" then
			isCorrect = false
			break
		end
	end

	if isCorrect then
		progress.TodayComplete = true
		progress.TodayWon = true
		progress.TotalGamesPlayed = progress.TotalGamesPlayed + 1
		progress.TotalWins = progress.TotalWins + 1

		-- A streak only continues if the previous win was yesterday.
		-- (Saves from before LastWinDate existed keep their streak going.)
		local today = getTodayDate()
		local lastWinDay = dayNumber(progress.LastWinDate)
		local todayDay = dayNumber(today)
		if lastWinDay and todayDay and todayDay - lastWinDay > 1 then
			progress.CurrentStreak = 0
		end
		progress.CurrentStreak = progress.CurrentStreak + 1
		progress.LastWinDate = today
		progress.MaxStreak = math.max(progress.MaxStreak, progress.CurrentStreak)

		-- Award currency
		if self.CurrencyManager then
			self.CurrencyManager:AddCurrency(player, Constants.WORDLE.DAILY_REWARD, "Wordle Daily Complete")
		end

		WordleResult:FireClient(player, {
			success = true,
			result = result,
			complete = true,
			won = true,
			attempts = progress.TodayAttempts,
			message = "Congratulations! You solved today's Wordle!",
			reward = Constants.WORDLE.DAILY_REWARD
		})
	elseif progress.TodayAttempts >= Constants.WORDLE.MAX_ATTEMPTS then
		-- Out of attempts. The client displays data.message verbatim, so it
		-- always shows the server's real answer.
		progress.TodayComplete = true
		progress.TodayWon = false
		progress.TotalGamesPlayed = progress.TotalGamesPlayed + 1
		progress.CurrentStreak = 0

		WordleResult:FireClient(player, {
			success = true,
			result = result,
			complete = true,
			won = false,
			attempts = progress.TodayAttempts,
			message = "Out of attempts! The word was: " .. dailyWord
		})
	else
		-- Continue playing
		WordleResult:FireClient(player, {
			success = true,
			result = result,
			complete = false,
			attempts = progress.TodayAttempts,
			remaining = Constants.WORDLE.MAX_ATTEMPTS - progress.TodayAttempts
		})
	end

	-- Save progress
	self.PlayerDataService:UpdateData(player, "Wordle", progress)
end

-- Send current game state to player. isNewDay = the board they had open
-- was yesterday's, so the UI can say why it was swapped.
function WordleManager:SendGameState(player, isNewDay)
	local serverWord = selectDailyWord() -- May yield; resolve before touching progress

	local progress = self:GetPlayerProgress(player)
	if not progress then
		return
	end

	if self:StartDayIfNeeded(progress, serverWord) then
		self.PlayerDataService:UpdateData(player, "Wordle", progress)
	end

	WordleNewGame:FireClient(player, {
		attempts = progress.TodayAttempts,
		maxAttempts = Constants.WORDLE.MAX_ATTEMPTS,
		guesses = progress.TodayGuesses,
		complete = progress.TodayComplete,
		won = progress.TodayWon,
		newDay = isNewDay == true,
		-- Only revealed once the day is over (lets the UI say what it was)
		answer = (progress.TodayComplete and not progress.TodayWon) and progress.TodayWord or nil,
		stats = {
			totalGames = progress.TotalGamesPlayed,
			totalWins = progress.TotalWins,
			currentStreak = progress.CurrentStreak,
			maxStreak = progress.MaxStreak,
		}
	})
end

-- Initialize the manager
function WordleManager:Init(playerDataService, currencyManager)
	self.PlayerDataService = playerDataService
	self.CurrencyManager = currencyManager

	-- Warm the daily word cache in the background (the fetch can yield)
	task.spawn(selectDailyWord)

	-- Handle guess requests
	WordleGuess.OnServerEvent:Connect(function(player, guess)
		self:HandleGuess(player, guess)
	end)

	-- Handle new game requests
	WordleNewGame.OnServerEvent:Connect(function(player)
		self:SendGameState(player)
	end)

	print("WordleManager initialized (Random Words API + vendored fallback of", #Constants.WORDLE.WORDS, "words)")
end

return WordleManager
