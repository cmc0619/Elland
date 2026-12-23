# Claude Development Notes

This file contains lessons learned and important notes for AI assistants working on this project.

## Rojo Configuration Lessons Learned

### Issue #1: Conflicting $className and $path directives

**Error Message:**
```
ClassName for Instance "CreativeCommons" was specified in both the project file (as "Folder")
and from the filesystem (as "ModuleScript").
If $className and $path are both set, $path must refer to a Folder.
```

**Root Cause:**
In Rojo, when a directory contains an `init.lua` file, Rojo automatically infers it as a ModuleScript. If you also specify `$className: "Folder"` in the project file, this creates a conflict.

**Solution:**
1. **If you want a Folder:** Remove the `init.lua` file from the directory, or use only `$path` without `$className`
2. **If you want a ModuleScript:** Remove the `$className: "Folder"` directive and let Rojo infer it from the `init.lua` file

**Key Rojo Rules:**
- Directory + `init.lua` = ModuleScript (Rojo infers automatically)
- Directory without `init.lua` = Folder (when using `$path`)
- When using `$path`, let Rojo infer the type from filesystem structure
- Only use explicit `$className` when pointing to a specific `.lua` file or when you need to override inference

**Current state:** The world is entirely code-generated, so `default.project.json` maps only scripts/modules - no Workspace model folders. The Build Tool is created in code too (`BuildingSandbox:GiveBuildTool`); its behavior lives in the `BuildToolClient` LocalScript in StarterPlayerScripts so no Script needs to be nested inside a Tool instance (Script source can't be authored at runtime).

### Correct Rojo Patterns

**Pattern 1: Individual Lua file as ModuleScript/Script**
```json
"MyModule": {
  "$path": "src/MyModule.lua"
}
```

**Pattern 2: Folder with contents**
```json
"MyFolder": {
  "$path": "src/MyFolder"
}
```

**Pattern 3: Explicit children without $path**
```json
"MyFolder": {
  "$className": "Folder",
  "Child1": { "$path": "src/Child1.lua" },
  "Child2": { "$path": "src/Child2.lua" }
}
```

## Project Structure Notes

### World Generation
- The entire world is built by code on every server start - there is no "run once in Studio" step
- `WorldBuilder:BuildWorld()` builds terrain/river/hill/structures/spawns and sets `Workspace:GetAttribute("WorldBuilt")`
- Right after, `Init.server.lua` runs the additional builders in order (all destroy any previous copy of their output folder first, so they stay idempotent):
  1. `PolishBuilder` - Lighting (Atmosphere/ColorCorrection/Bloom/SunRays, ClockTime 17.2, ShadowMap), Clouds, Hub-to-zone cobble paths (they bridge the river), lampposts, Hub fountain
  2. `NatureBuilder` - Seeded (`NATURE.TREE_SEED`) tree/flower scatter with keep-outs (river, paths, hill+swing, zone structures, all attraction areas including Pet Corner, the Bake Shop, and the Algebra Academy)
  3. `BuildingSandbox`, `ObbyManager`, `SoccerManager`, `StageManager`, `TalentShowManager`, `NutcrackerBuilder`, `FamilyBuilder`, `PetManager`, `BakeryManager`, `HuntManager`, `AlgebraManager` - the attractions
  4. `SeasonManager` - seasonal overlay LAST among builders (it decorates what the others built: lampposts, canopies, plaza snow)
- `WorldUtils` provides `GetGroundHeight` (the river channel and hill shape - `WorldBuilder` builds the terrain from it, so the helpers and the real ground cannot drift apart), `DistanceToRiver`, `DistanceToSegment2D`, and `DistanceToNearestPath` - reuse these for any new scatter/placement logic
- `BuildWorld` deletes the `Baseplate` and `SpawnLocation` that Studio's Baseplate template puts in the place: the slab's top (Y=0) is above the riverbed (Y=-4.2) and showed as a dark floor in the river
- Only the **Hub** SpawnLocation is `Enabled` (`WorldBuilder:CreateSpawn`). The other five pads are disabled teleport targets that `ZoneManager` looks up by name - with six enabled neutral spawns Roblox picked a random one on every join/respawn
- Facing cheat-sheet (every one of these was wrong at least once): a `Seat` faces its own **-Z**; a `WedgePart`'s tall face is **+Z** and it slopes down toward -Z; a `ParticleEmitter` shoots out of the part's **Top** face unless `EmissionDirection` says otherwise (snow needs `Bottom`); a SurfaceGui on `Front` is on the **-Z** face. Work out which way a part needs to point before placing benches, roofs, signs, or emitters
- `Terrain:FillCylinder`'s axis runs along the CFrame's **Y axis**, so an unrotated CFrame already gives a flat disc (this note used to say Z, and the hill became a thin wall on edge). For cylinder PARTS, the axis runs along the part's **X axis** - rotate about Z (`CFrame.Angles(0, 0, math.rad(90))`) to stand them up (fountain basin, candy canes, nutcracker hat, cupcake wrappers)

### The Swing (WorldBuilder + InteractionManager, `Constants.SWING`)
- The swing is a RIGID pendulum: seat + two welded, massless, non-colliding rope parts hanging from the branch on ONE `HingeConstraint` (axis along the branch, both attachments at the pivot with identical world orientation). Do not go back to `RopeConstraint`s: ropes only limit distance, so the seated player's weight tipped the seat over, and nothing ever made it swing
- The hinge is a Servo. `InteractionManager:MakeSwingInteractive` connects the "Sit on Swing" prompt to `seat:Sit(humanoid)` and, while `seat.Occupant` is set, moves `hinge.TargetAngle` along a sine wave on Heartbeat (eases in over `RAMP_TIME`, returns to 0 when the seat empties)
- The seat hangs `SEAT_CLEARANCE` studs above the hilltop (it used to be 9 studs up - unreachable). The arc runs along world Z, perpendicular to the branch, so it cannot hit the trunk

### Positions and Constants
- All attraction positions/sizes/rewards/cooldowns live in `Constants` (`SWING`, `LIGHTING`, `NATURE`, `PATHS`, `HUB`, `BUILDING_SANDBOX`, `OBBY`, `SOCCER`, `STAGE`, `TALENT_SHOW`, `NUTCRACKER`, `SEASONS`, `ALGEBRA`, `FAMILY`, `PETS`, `BAKERY`, `HUNT`) - never hardcode coordinates in builders. New sections should be purely additive tables like these
- New attractions were placed far from the river diagonal (RIVER_START (-300,-100) to RIVER_END (300,100) passes through the Hub with a 30-stud meander). `WORLD.RIVER_MEANDER_AMPLITUDE` is NEGATIVE on purpose: at +30 the bends followed the Boutique and Building Area diagonals, so those two cobble paths ran down the middle of the river. The Hub platform still bridges the river at the map center, and the fountain sits at `HUB.FOUNTAIN_OFFSET` (0, 0, 32), clear of both the channel and the paths. Always check `WorldUtils:DistanceToRiver` before placing anything new near the map center
- `Constants.ZONE_FOOTPRINTS` holds the ground size of the House, Library, Boutique and build platform. `WorldBuilder` builds from it and `PolishBuilder` keeps lampposts out of it (the paths themselves run on to each zone center)
- When adding a structure anywhere the NatureBuilder scatter might reach, add a keep-out circle in `NatureBuilder`'s `buildKeepOuts()` (see the PETS/BAKERY/ALGEBRA entries)

### Player Data (PlayerDataService)
- Sessions are keyed by the Player OBJECT, not the UserId: a quick rejoin is a new session, so the old visit's cleanup can never unload the new visit's data
- The saved profile carries a `SessionLock` (`{ Id, Time }`) while a session is live. Loading takes it, autosave refreshes it, the leaving save clears it, and every write is cancelled if somebody else holds it. A server that finds a live lock waits up to `LOCK_WAIT` seconds, then takes over. Always go through `UpdateAsync` - a plain `SetAsync` would skip the lock
- Anything that changes a leaving player's data belongs in `PlayerDataService:OnLeaving(callback)`, which runs BEFORE the final save. A `PlayerRemoving` handler runs too late: the save has already started
- `BindToClose` waits for every running request, including the save of a player who has already left (when the last player leaves, theirs is the only one)

### Economy and Rewards
- ALL currency awards go through `CurrencyManager:AddCurrency` server-side with per-player cooldown tables keyed by `UserId` (obby winner 5 min, soccer goal 1 min, stage perform 2 min, talent show 10 min server-wide, sandbox rate limit 0.15 s, bake perfect bonus 2 min, Linear Lab 5 min + 10-coin session cap, graph bonus 5 min)
- Cooldown/state tables are cleaned up in `Players.PlayerRemoving`

### Wave 2: Talent Show (TalentShowManager / TalentShowUI)
- Extends Ella's Stage (requires StageManager to init first - it looks up `Workspace.EllasStage`)
- Server-managed state machine: one `activeShow` table; `task.delay` opens the voting window (last 30s) and ends the show; a host leaving mid-show triggers `EndShow` via `PlayerDataService:OnLeaving`, so the payout is in their final save
- Remotes: `TalentShowEvent` (server→all: phases start/voting/end) + `TalentShowVote` (client→server: "applause"/"star", rate-limited 1/sec per player server-side, performer blocked)
- Payout: `min(floor(totalVotes / VOTES_PER_COIN), MAX_COINS)`; persists `TalentShowsHosted` / `BestApplause` (migration-safe DEFAULT_DATA fields)
- TalentShowUI only opens for non-hosts during the voting phase; client debounce mirrors the server limit

### Wave 2: Seasons (SeasonManager / Constants.SEASONS)
- Data-driven: `SEASONS.ORDER` = priority list, `SEASONS.LIST[id]` = date window + decoration fields. Date windows are INCLUSIVE and wrap the new year when StartMonth > EndMonth (see `isInWindow`)
- Snow emitters need `EmissionDirection = Bottom` (the default Top made it "snow" upward), and the map-wide sheet floats above the top of Ella's Lookout so it snows on the hill too
- Runs at server start only (os.date), after Polish/Nature/Nutcracker so it can find lampposts (`Polish` folder: `LamppostPole`/`LamppostHead`), tree canopies (`Nature` folder: parts named `Canopy`), and the plaza snow (`NutcrackerPlaza.SnowEmitter`)
- WINTER boosts the plaza's EXISTING emitter rate - never adds a duplicate. Adding Halloween/Spring = LIST entry + ORDER entry (+ one new apply-step only if a new decoration TYPE is needed)

### Wave 2: Algebra Academy (AlgebraManager / AlgebraUI / GraphUI / EquationParser)
- Linear Lab is LINEAR-ONLY **by construction**: the 4 generators build problems from slope-intercept pieces; there is no quadratic generator to accidentally pick. Keep it that way - the easel may graph quadratics, the practice problems may never include them
- Session flow mirrors the bakery's two-step pattern: `AlgebraStartRequest` → `AlgebraSession` (payload = prompts + options ONLY; correctIndex stays server-side) → `AlgebraAnswer(choiceIndex)` → `AlgebraAnswerResult`. Never send the correct index to the client before it answers
- A start request while a worksheet is active RESENDS it with `current`/`streak` so a reopened panel resumes. Never answer that case with an error: the client has already dropped its questions when the panel closed, so an error locks the Lab until the session times out
- `GraphBonusRequest(equationText)` pays +2 Coins only after the SERVER re-parses the string with the shared `EquationParser` module - never trust the client's "it was valid"
- `Shared/EquationParser.lua` is required by BOTH server and client (`ReplicatedStorage.Shared.EquationParser`). Trick: `gsub("%-", "+-")` then split on `+` gives signed terms; each term is `coeff .. varPart` where varPart ∈ {"x^2", "x", ""}. Empty-term cases ("y=x+", "++") are explicitly rejected
- GraphUI renders into the easel board's SurfaceGui (`Workspace.AlgebraAcademy.GraphBoard.GraphPaperGui.GraphArea`) LOCALLY - workspace edits from a client don't replicate, which gives every player their own view for free. Lines = one clipped rotated Frame; parabolas = 40 sampled segments; math.atan2 for segment rotation (screen Y points down)

### Pet Corner (PetManager / PetUI / PetFollow)
- `PetManager:Init` creates `Workspace/Pets` up front - `PetFollow` waits for that folder when a player joins, so creating it lazily on the first adoption left pets frozen
- Catalog: `Constants.PETS.LIST` (Id/Name/Cost/Description/BodyColor/AccentColor); server builds its price catalog from it - client sends only the petId
- Remotes (created at module load): `OpenPetUI`, `PetPurchaseRequest`/`PetPurchaseResult`, `PetEquipRequest`/`PetEquipResult`. `PetEquipRequest` with NO petId = dismiss
- Data: `Pets` (array of IDs) + `ActivePet` in DEFAULT_DATA; `mergeData` migrates old saves
- Follow trick: the server spawns an ANCHORED model in `Workspace/Pets` with an `OwnerUserId` attribute and positions it once; `PetFollow.client.lua` lerps every pet on Heartbeat toward a point behind its owner's replicated character (+ sine bob). Zero per-frame network traffic, smooth for every viewer. Never make pet parts collidable

### Ella's Bake Shop (BakeryManager / BakeShopUI)
- Recipes: `Constants.BAKERY.ITEMS`; baking is an activity, not a plain purchase
- A new `BakeStartRequest` REPLACES any unfinished bake (nothing is charged until completion). Do not reject it as "already baking": an abandoned bake would lock the bakery for the session. The client sends one start at a time (`StartRequestedAt`), and a completion for a different recipe must not clear the real pending bake
- Two-step flow: `BakeStartRequest` (validate recipe/ownership/funds, stamp `os.clock()`) -> client minigame (progress bar + one timed button per `BAKERY.STEPS` entry) -> `BakeCompleteRequest(itemId, perfectClicks)`. Server rejects completions faster than `BAKERY.MIN_COMPLETION_TIME`, charges on completion only, saves to `BakeryItems`
- Perfect bonus (+5 Coins when every step clicked in time) has a 2-minute per-player cooldown - do not make it farmable

### Music Note Hunt (HuntManager / HuntClient)
- `Constants.HUNT.NOTES` = 10 positions, none underwater (checked against the river meander)
- Touch collection is once per player, persisted (`HuntNotes` array of indexes, `HuntCompleted` flag); the server ignores repeat touches, so notes never respawn for that player
- Per-player visibility: server fires `HuntNoteUpdate(collectedIndexes, completed, total)` on join (after data load) and after each pickup; `HuntClient` hides those notes LOCALLY (Transparency/emitters/lights) and shows a HUD counter. Hiding is local-only so other players still see their own uncollected notes
- Notes are STATIC on the server; `HuntClient` does the spin/bob locally from `Constants.HUNT.NOTES` (a server Heartbeat pivoting every note was constant replication traffic for a cosmetic effect). Note 5 sits at the far edge of the obby winner pad - move it if the obby layout changes

### Wordle (WordleManager / WordleUI)
- Guesses: any five letters A-Z. Do NOT validate against `Constants.WORDLE.WORDS` - the daily word normally comes from the API and is not in that list, so list-only validation makes the puzzle unwinnable
- `progress.TodayWord` pins each player's word for the day (every server fetches its own random word); `selectDailyWord()` can yield, so call it BEFORE reading/modifying progress
- WordleUI locks input (`Busy`) from submit until the reveal finishes, restores a finished board instead of auto-closing, and uses `SessionToken` so animations/timers from a closed session never touch a reopened board. While open it sinks the letter keys with ContextActionService so typing doesn't walk the character
- A guess sent after midnight from a board opened the day before is NOT scored: `HandleGuess` sends today's board (`newDay = true`) instead, and `HandleNewGame` blanks the grid before painting

### Leaderstats
- `ObbyManager` creates `leaderstats["Obby Stage"]`; `SoccerManager` adds `leaderstats["Goals"]`. Both create the `leaderstats` folder if missing and guard with `FindFirstChild`, so init order between them doesn't matter
- `ZoneManager` only teleports to the Hub on the FIRST `CharacterAdded` per player - later respawns belong to the Obby checkpoint system (it teleports the character to its highest checkpoint pad after a death ON the course; deaths elsewhere respawn at the Hub)
- `ZoneManager:TeleportToZone` stands a seated character up first (destroys the SeatWeld) - otherwise teleporting off the swing drags the swing along

### Obby (ObbyManager / `Constants.OBBY`)
- A default jump covers about 8 studs at the course's 1.5-stud rise. Keep `SPACING - PLATFORM_SIZE.X` and `2 * LATERAL_ZIGZAG - PLATFORM_SIZE.Z` well under that (currently a 4-stud gap with a 2-stud sidestep). The original 14/6 layout needed a 10-stud diagonal leap and could not be finished
- Moving platforms set `AssemblyLinearVelocity` to the derivative of their motion every frame; without it an anchored part slides out from under its riders
- Falling does no damage, so checkpoints work through the ground-level `ReturnPad<N>` pads (`OBBY.RETURN_STAGES`): they lift a player back to a checkpoint already reached on the current run. `playerStages` is the CURRENT run and resets on a win; the leaderstat keeps the session best
- Checkpoint and winner pads only count a touch from ON TOP (`isAbovePad`) - the return pads sit directly under the checkpoints, so a head-bump from below must not claim the stage. A finish only counts for a run that came through the last checkpoint

### Notifications
- Server modules fire the shared `NotifyPlayer` RemoteEvent (created by `NutcrackerBuilder` if missing - newer modules use the same `FindFirstChild`-or-create pattern); `ClientController:ShowNotification(text)` renders a toast. Reuse this for any new one-liner world events (TalentShowManager and AlgebraManager already do)

### Building Sandbox
- Blocks are session-only (`Workspace/PlayerBuilds/<UserId>`), cap 200/player, 2-stud grid snap, no overlapping blocks, owner-only delete. Persistence via `Constants.BUILDING`/DataStore is future work
- `BuildPlaceRequest(position, normal)`: the server moves the block half a block out along the clicked face before snapping. Snapping the clicked spot itself buried side-placed blocks halfway in their neighbor
- Right-click must not delete: holding it turns the camera. Delete is R or the Mode button

### Stage Audio
- `Constants.STAGE.CHOIR_SONGS` is intentionally EMPTY. Never invent audio asset IDs - the owner uploads/licenses audio and pastes `rbxassetid://...` IDs; `StageManager` only plays when the list is non-empty

### Server Initialization Order (as implemented in Init.server.lua)
1. PlayerDataService - Must initialize first (data dependency)
2. CurrencyManager - Depends on PlayerDataService
3. WorldBuilder:BuildWorld() - Terrain/structures/spawns BEFORE anything that needs them
4. PolishBuilder, NatureBuilder - Visual pass on top of the base world
5. BuildingSandbox, ObbyManager, SoccerManager, StageManager, TalentShowManager - Attractions (currency/data-aware ones receive the managers; TalentShow needs the stage built)
6. NutcrackerBuilder, FamilyBuilder - Decorative corners
7. PetManager, BakeryManager, HuntManager, AlgebraManager - Persistent-data attractions (receive PlayerDataService + CurrencyManager)
8. SeasonManager - Decorates what steps 3-7 built (lampposts, canopies, plaza snow)
9. ZoneManager - Needs the spawn locations WorldBuilder created
10. WordleManager - Depends on PlayerDataService and CurrencyManager
11. InteractionManager - Waits on the `WorldBuilt` attribute, then creates ProximityPrompts

### Client-Server Communication
- RemoteEvents are created in server-side managers (at module load where clients `WaitForChild` them, e.g. `BuildPlaceRequest`, `NotifyPlayer`, `PetPurchaseRequest`, `HuntNoteUpdate`, `TalentShowEvent`, `AlgebraSession`, `GraphBonusRequest`)
- Client fires, server validates (placement, purchases, adoptions, bakes, votes, answers, graph bonuses); server fires, client renders (currency, notifications, UI opens, note hiding, voting panels)
- New UI modules follow the FashionUI pattern: ModuleScript in StarterPlayerScripts with `CreateUI/Open/Close/Init`, required and initialized by `ClientController` inside a pcall; the module waits on its own remotes in `Init`. Call `UIFit.Apply(container, width, height)` (`ReplicatedStorage.Shared.UIFit`) on every fixed-pixel panel so it shrinks to fit phone screens - Ella plays on a phone
- HUD layout (keep it out of the corners Roblox uses): zone label top-left, then one row with Map button / note counter / Coins. Top-right belongs to the Roblox player list on a computer and bottom-right to the jump button on a phone. Toasts stack in `MainHUD.Toasts` (UIListLayout, wrapped text) below those rows; the Build Tool's Mode button sits bottom-center above the tool bar
- `default.project.json` lists every file explicitly - a new module needs its own entry there or Rojo will not sync it Standalone client behaviors (PetFollow, HuntClient) are `.client.lua` LocalScripts that don't need ClientController wiring

## Git Configuration

Commits go directly to `main`. **CRITICAL:** Always push commits to remote immediately - the user only sees what's pushed to GitHub.

## Development Workflow

### Testing Checklist
- [ ] Check Output window for errors on server start
- [ ] Verify player spawns at Hub, lighting looks warm, clouds visible
- [ ] HUD displays (currency, zone name); M opens the zone map
- [ ] Wordle round and boutique purchase still work
- [ ] Pet Corner: adopt, follow/bob, switch, dismiss, respawn persistence
- [ ] Bake Shop: minigame completes, timing sanity holds, recipe saved, bonus cooldown
- [ ] Hunt: note pays + toasts, counter updates, hidden after rejoin, completion confetti
- [ ] Build Tool: place/delete in-plot only, grid snap, cap, Clear My Plot
- [ ] Obby: every jump makeable, moving platforms carry you, "Back to Stage" pads, winner cooldown
- [ ] Soccer: kick direction, goal scoring, ball reset watchdog
- [ ] Stage: Perform! cooldown + billboard; Nutcracker tree toast
- [ ] Talent Show: host → all-player toast, voting panel for others in last 30s, rate limit, payout + confetti + results, 10-min cooldown, host-leave ends show
- [ ] Algebra: 5 linear-only questions, server-side scoring, +2/correct (cap 10), 5-min cooldown, stats persist; easel graphs `y=2x+1` / `y=x^2-4` / `x=-2`, friendly error on garbage, +2 first-graph bonus
- [ ] Winter window (or temp test window): map snow, fairy lights, canopy tint, boosted plaza snow
- [ ] Hill: walk up it from every side without jumping; River: continuous deep water, no ridges, and you can swim to the bank and walk out
- [ ] Swing: prompt seats you, eases into a swing, jump off and it settles; no trees/grass in the river
- [ ] On a phone (or Studio's device emulator): every menu fits on screen, block delete works via the Mode button

## Terrain and Positioning Lessons Learned

### Issue #2: FillBlock Y is the CENTER, not the bottom
- Base terrain Y=-16 to Y=10 (`TERRAIN_SIZE.Y` = 26); ground level `Constants.WORLD.GROUND_LEVEL = 10`
- Spawn locations need `CanCollide = true` or players fall through

### Issue #3: River/Water Construction
- The river and the hill are both shaped by `shapeTerrain` in `WorldBuilder`: it works out every voxel ONCE from `WorldUtils:GetGroundHeight` and writes how full it is, which gives smooth slopes. Never go back to overlapping FillBlock/FillCylinder passes: each river block dug out part of the water the one before had poured (dry grass ridges across half the river), and the hill's cylinders stood on edge as a thin wall that buried the tree
- Sizes are in `Constants.WORLD` (`RIVER_*`, `HILL_*`); the hill's height is `ZONES.EllasLookout.Position.Y`, the hilltop SURFACE. Hunt note 1 sits on the hilltop - move it if the height changes
- Water surface at Y=9.8, 14 studs deep in the middle. `TERRAIN_SIZE.Y` must leave ground under the riverbed, and its sides and bottom must sit on multiples of 4
- Keep all new scatter/structures out of the channel: use `WorldUtils:IsNearRiver(pos, clearance)`

## Common Issues

### DataStore/Wordle API Errors in Studio
Enable **Game Settings → Security → Enable Studio Access to API Services**; otherwise PlayerDataService falls back to default data and Wordle uses its offline list.

### Player Doesn't Spawn
Check ZoneManager init, spawn locations exist in Workspace, and `spawn.CanCollide = true`.

### Currency Not Updating
Verify `CurrencyChanged` RemoteEvent exists and the client listener is connected.

### Obby respawns at the wrong place
ZoneManager must stay "Hub on first spawn only" - if it teleports on every CharacterAdded it will fight the Obby checkpoint respawn.

### Pet doesn't follow / appears frozen
The server only positions the pet once - movement is `PetFollow.client.lua` pivoting models in `Workspace/Pets` each Heartbeat. If pets freeze, check that the model has the `OwnerUserId` attribute and that `PetManager:Init` ran (it creates the `Pets` folder PetFollow waits for).

### Swing doesn't move / flips
Check `WishingTree.SwingSeat.SwingHinge` exists with `ActuatorType = Servo`, that both `SwingPivot` attachments share the same world CFrame, and that nothing re-anchored the seat. The drive loop only runs while `seat.Occupant` is set.

### Talent Show voting panel never appears
The panel opens only for NON-host players when the server broadcasts `phase = "voting"` - in solo Studio testing you are the host, so the panel correctly stays hidden. Test with 2+ players (Studio: Test → Start 2 Players).

### Graph doesn't draw on the easel
GraphUI looks up `Workspace.AlgebraAcademy.GraphBoard.GraphPaperGui.GraphArea` at render time. Check AlgebraManager initialized (the folder exists) and that the parse succeeded (error label shows the friendly message otherwise).

## Future Improvements
- [ ] Fashion Boutique: apply purchased items visually to the character
- [ ] Pet accessories / tricks
- [ ] Persist Building Area builds via DataStore
- [ ] Owner-provided stage songs (`Constants.STAGE.CHOIR_SONGS`)
- [ ] Add zone icons to Constants.ZONES
- [ ] More seasons: Halloween/Spring entries in `Constants.SEASONS` (data-only)
- [ ] Implement mock DataStore for offline testing
- [ ] Add admin commands for testing currency/zones
- [ ] Add automated tests for core systems (EquationParser is pure and the easiest first target)

## Roblox Development Best Practices

- **Use `task.*` library** - `task.wait()`, `task.spawn()`, `task.delay()`; never deprecated `wait()`/`spawn()`
- **No `_G`** - share via ModuleScripts and RemoteEvents
- **Server-authoritative economy** - clients request, the server validates and pays
- **Playtest with specific goals** - test each attraction's full loop (reward + cooldown)
- **Think about your audience** - Elland is for an 11-year-old; keep mechanics simple and forgiving

## Resources
- [Rojo Documentation](https://rojo.space/docs)
- [Roblox DataStore Guide](https://create.roblox.com/docs/cloud-services/data-stores)
- [Roblox Remote Events](https://create.roblox.com/docs/scripting/events/remote)

---

**Last Updated:** 2026-12-23
**Project Version:** 0.4.0
