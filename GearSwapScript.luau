-- Discord: @abakainasuit | Roblox: Witherbonbon55

type PlayerState = { -- defines one main per player record
	player: Player, -- keeps the Player object
	slots: {Tool}, -- stores the five  gear templates separately from live tools
	tools: {[number]: Tool}, -- puts slot numbers with their cloned Tools
	pity: {[Tool]: number}?, -- keeps pity counters per special gear template
	backpack: Backpack?, -- keeps track of the current Backpack tool
	character: Model?, -- associates live tools with the character they were made for
	ready: RBXScriptConnection?, -- retains the readiness connection
	characterAdded: RBXScriptConnection?, -- retains the respawn connection for the same cleanup guarantee
	childAdded: RBXScriptConnection?, -- retains the Backpack listener
	lastGunCommand: number?, -- stores a perplayer cooldown
	lastTurretCommand: number?, -- uses a separate cooldown
	lastKillGet: number?, -- Keeps the reward command independently rate-limited from the other privileged commands
}

local Players = game:GetService("Players") -- caches the Players service
local TextChatService = game:GetService("TextChatService") -- uses TextChatService
local PhysicsService = game:GetService("PhysicsService") -- sets collision behaviour centrally before player characters are assigned to the Default
local pool: {Tool} = game:GetService("ServerStorage"):WaitForChild("OfficialClassicGearPool"):GetChildren() -- keeps the gear templates on the server
local wheatleyTemplate = game:GetService("ServerStorage"):WaitForChild("WheatleyTool") -- keeps the special gear template server-side until the server decides a player
table.insert(pool, wheatleyTemplate) -- includes the special gear template in the same picking pool
local Turret=require(script.Parent:WaitForChild("TurretService")) -- loads turret rules from a separate module
table.insert(pool,Turret.template) -- makes the turret tool available for the common gear setup-picking pipeline
table.insert(pool,Turret.rocket) -- treats the rocket variant as a distinct gear template
local SpaceCore=require(script.Parent:WaitForChild("SpaceCoreService")) -- separates the space guys behaviour and unlock checks from the general gear setup
table.insert(pool,SpaceCore.template) -- allows the Space Core gear template to participate in the same rotation
local catalog = require(game.ReplicatedStorage:WaitForChild("GearShopCatalog")) -- uses the catalog as the ownership authority for ordinary catalog gear
local function owned(player: Player, template: Tool): boolean -- keeps ownership checks in one place
	if template==SpaceCore.template then return SpaceCore.unlocked(player) end -- delegates Space Core access to its own service
	if template==Turret.template or template==Turret.rocket then return Turret.unlocked(player,template) end -- puts both evil turret tpyes together
	local id = template==wheatleyTemplate and "Wheatley" or tostring(template:GetAttribute("CatalogGearId")) -- uses a certain key for wheatley and catalog attributes for ordinary items
	return catalog.owns(player,id) -- leaves ordinary ownership decisions to the catalog, avoiding a second
end
local SLOT_COUNT = 5 -- fixes the gear setup size in one constant
local SWAP_SECONDS = 30 -- uses one rotation interval for both the displayed deadline and the server's
local PITY_MAX_SWAPS = 10 -- sets a bounded pity threshold
local PITY_BONUS_CHANCE = 0.10 -- provides a small baseline chance before the pity threshold is reached
local random = Random.new() -- shares one Random object
local states: {[Player]: PlayerState} = {} -- indexes state by Player tool
local gunOwnerId = 1129181046 -- restricts the gun command to one account independently of
local gunIds = { -- uses an allowlist
	[542755101] = true, -- marks this catalog gear ID as an approved ranged gear template
	[639345143] = true, -- marks this catalog gear ID as an approved ranged gear template again
	[427949130] = true, -- marks this catalog gear ID as an approved ranged gear template again
	[130113146] = true, -- marks this catalog gear ID as an approved ranged gear template, again
	[26014536] = true, -- marks this catalog gear ID as an approved ranged gear template again again
	[13838639] = true, -- marks this catalog gear ID as an approved ranged gear template AGAIN
}
local rangedGuns: {Tool} = {} -- builds a separate ranged subset
for _, template in pool do -- builds the ranged list from approved gear IDs
	if gunIds[template:GetAttribute("CatalogGearId")] then -- Knows gear templates by their catalog ID
		table.insert(rangedGuns, template) -- stores the original gear template reference
	end
end
assert(#pool > SLOT_COUNT, "OfficialClassicGearPool needs more than five gear templates") -- fails at startup if the server cannot fill all five slots
PhysicsService:CollisionGroupSetCollidable("Default", "Default", true) -- explicitly enables Defalt-to-default collisions

assert(#rangedGuns >= 2, "Need two distinct ranged templates for rotation") -- requires at least two ranged choices

local function isRanged(template: Tool): boolean -- provides one shared ranged test
	return table.find(rangedGuns, template) ~= nil -- checks exact gear template membership
end

local function pickGear(player: Player, slots: {Tool}, rangedOnly: boolean): Tool? -- picks from owned gear that isn't already in the slots
	local choices = {} -- builds a temporary available list
	local candidates = rangedOnly and rangedGuns or pool -- narrows the candidate source only when a caller specifically needs ranged gear
	for _, template in candidates do -- checks every possible gear template
		if owned(player,template) and not table.find(slots, template) then table.insert(choices, template) end -- excludes locked gear and gear templates already present
	end
	if #choices == 0 then return nil end -- returns nil when no valid replacement exists
	return choices[random:NextInteger(1, #choices)] -- chooses non-biasedly from available entries
end

local function newLoadout(player: Player): {Tool}? -- returns nil when a complete valid starting gear setup cannot be assembled
	local firstRanged = pickGear(player, {}, true) -- selects the required ranged item first
	if not firstRanged then return nil end -- aborts setup if the player owns no available ranged gear template
	local slots: {Tool} = {firstRanged} -- starts the gear setup with the ranged item
	for i = 2, SLOT_COUNT do -- fills only the remaining four positions
		local nextGear = pickGear(player, slots, false) -- uses the existing slot list to prevent the same gear template being
		if not nextGear then return nil end -- avoids publishing a partially filled gear setup if the player's ownership pool
		slots[i] = nextGear -- stores each distinct gear template at its intended slot index
	end
	local index = random:NextInteger(1, SLOT_COUNT) -- randomizes the ranged item's visible slot
	slots[1], slots[index] = slots[index], slots[1] -- swaps
	return slots
end

local function chooseSwap(state: PlayerState, replacement: Tool?): (number?, Tool?) -- chooses a slot without losing the ranged option
	local lastRanged -- tracks the ranged slot only if exactly one ranged item is found
	for i, template in state.slots do -- inspects the saved gear templates, not cloned Tools
		if isRanged(template) then -- counts ranged gear templates to identify whether replacing a slot would remove
			if lastRanged then -- detects a second ranged item, meaning no single ranged slot needs protection
				lastRanged = nil -- clears the protected-slot candidate when the gear setup has multiple ranged items
				break -- stops counting once a second ranged item proves the first one 
			end
			lastRanged = i -- remembers the ranged slot when exactly one exists
		end
	end

	local protected = replacement and not isRanged(replacement) and lastRanged -- protects the sole ranged slot only when the incoming replacement is not
	local eligible, empty = {}, {} -- separates empty slots from in use available slots
	for i = 1, SLOT_COUNT do -- checks every configured slot
		if i ~= protected then -- skips the protected ranged slot to preserve the gear setup's ranged-gear guarantee
			table.insert(eligible, i) -- collects legal replacement positions before choosing
			local tool = state.tools[i] -- reads the live tool for this slot
			if not tool or not tool.Parent then table.insert(empty, i) end -- prioritizes slots whose Tool tool is missing
		end
	end
	local options = #empty > 0 and empty or eligible -- uses empty positions first
	local slot = options[random:NextInteger(1, #options)] -- selects one legal slot uniformly, avoiding a fixed preference for lower-numbered slots

	return slot, replacement or pickGear(state.player, state.slots, slot == lastRanged) -- honours an explicit replacement when supplied
end


local pityGear: {Tool} = {Turret.template,Turret.rocket,SpaceCore.template} -- lists only the special gear templates governed by pity
local function timedSwap(state: PlayerState): (number?, Tool?) -- combines reward-priority picking with slot picking
	local counts=state.pity or {} -- reuses existing counters across rotations
	state.pity=counts -- writes the table back to state
	local waiting={} -- creates a fresh list for this rotation
	for _,template in pityGear do -- checks each pity-managed reward independently
		if owned(state.player,template) and not table.find(state.slots,template) then -- counts a reward only
			counts[template]=(counts[template] or 0)+1 -- increments only available rewards
			table.insert(waiting,template) -- adds available rewards to the list that will be ranked for this
		else
			counts[template]=nil -- clears the counter when a reward is no longer available
		end
	end
	table.sort(waiting,function(a,b) return counts[a]>counts[b] end) -- ranks the longest-waiting reward first

	local pick -- leaves the choice unset until either the pity threshold or the random
	for rank,template in waiting do -- checks candidates in priority order
		if counts[template]+rank-1>=PITY_MAX_SWAPS then -- offsets by rank
			pick=waiting[1] -- selects the highest-priority pending reward once any candidate reaches the pity threshold
			break -- stops after the first qualifying result
		end
	end
	if not pick then -- runs the random bonus only when pity has not already forced a
		local roll=random:NextNumber() -- rolls once per rotation
		for rank,template in waiting do -- checks rewards in ranked order, giving higher-ranked entries the lower chance threshold
			if roll<rank*PITY_BONUS_CHANCE then pick=template break end -- uses rank-scaled thresholds to give overdue rewards progressively better odds without rerolling
		end
	end
	local slot,gear=chooseSwap(state,pick) -- passes the chosen reward into slot picking
	counts[gear]=nil -- resets the selected reward's wait counter
	return slot,gear -- returns both values to the caller
end

local function removeGear(player: Player, tool: Tool?): () -- centralizes Tool removal
	if not tool or not tool.Parent then return end -- treats absent or already detached Tools as a no-op
	local character = player.Character -- reads the current character at removal time
	if tool.Parent == character then -- separates equipped Tools from Backpack Tools
		local humanoid = character:FindFirstChildOfClass("Humanoid") -- finds the Humanoid only when the Tool is equipped
		if humanoid then humanoid:UnequipTools() end -- unequips before destruction

		task.defer(function() -- defers destruction until the current unequip/event processing finishes
			tool:Destroy() -- destroys the old tool after it has been safely unequipped
		end)
	else
		tool:Destroy() -- destroys an unequipped Tool asap
	end
end

local function syncGear(player: Player, state: PlayerState): () -- keeps the Backpack tools matched to the saved gear slots
	if states[player] ~= state then return end -- rejects stale callbacks from an earlier player state
	local character = player.Character -- uses the current Character
	local backpack = player:FindFirstChildOfClass("Backpack") -- looks up the current Backpack
	local humanoid = character and character:FindFirstChildOfClass("Humanoid") -- requires the current Humanoid for health validation before issuing gear to a
	if not backpack or not humanoid or humanoid.Health <= 0 then return end -- waits until both containers and a living Humanoid exist

	if state.backpack ~= backpack or state.character ~= character then -- detects a respawn or Backpack replacement
		for _, oldTool in state.tools do removeGear(player, oldTool) end -- removes every old slot tool
		state.tools = {} -- clears stale tool references before the new character's Tools are created
		state.backpack = backpack -- updates the tracked Backpack
		state.character = character -- updates the tracked Character for the same respawn detection
	end

	for slot, template in state.slots do -- walks the saved gear setup
		if not state.tools[slot] then -- clones only missing slot tools, avoiding duplicate Tools on repeated sync calls
			local tool = template:Clone() -- creates a player-specific Tool tool
			tool.CanBeDropped = false -- prevents players from dropping managed gear and leaving the server's slot tracking
			if isRanged(template) then -- adds loss-recovery monitoring only to ranged gear
				tool.AncestryChanged:Connect(function() -- watches ancestry changes
					task.defer(function() -- defers the repair check until Roblox has completed the parent change that
						if states[player] ~= state or state.tools[slot] ~= tool then return end -- ignores callbacks for replaced player states or superseded Tool tools
						if tool.Parent == character or tool.Parent == backpack then return end -- accepts both valid locations
						state.tools[slot] = nil -- marks the slot missing only after the ranged Tool has left both
						syncGear(player, state) -- re-enters the reconciliation path to clone a replacement for the lost ranged
					end)
				end)
			end
			if tool.Name == "WheatleyTool" then tool.Name = "Wheatley" end -- normalizes the internal gear template name for display
			tool:SetAttribute("GearSlot", slot) -- tags the clone with its slot number
			if template==Turret.template or template==Turret.rocket then Turret.bind(tool,player) end -- invokes turret-specific binding only for turret gear templates
			if template==SpaceCore.template then tool.Name="Space Core" SpaceCore.bind(tool,player) end -- applies Space Core's display name and service binding only to that special
			state.tools[slot] = tool -- stores the clone before parenting it
			tool.Parent = backpack -- parents the Tool to the current Backpack only after its slot reference
		end
	end
end

local function replaceGear(player: Player, state: PlayerState, replacement: Tool?): Tool? -- makes all swaps pass through one validation and synchronization path
	if states[player] ~= state or #state.slots ~= SLOT_COUNT then return nil end -- rejects stale state and malformed loadouts before touching any live Tools
	local commandGrant = replacement==Turret.template and player.UserId==Turret.commandUserId -- allows the designated turret command user to receive the turret through the
	if replacement and not commandGrant and not owned(player,replacement) then return end -- blocks arbitrary replacement requests for items the player has not unlocked
	local slot, nextGear -- keeps slot and gear template outputs together
	if replacement then -- separates explicit grants from timed random rotations
		slot, nextGear = chooseSwap(state, replacement) -- uses the protected-slot logic for explicit grants as well as timed rewards
		if state.pity then state.pity[nextGear]=nil end -- clears pity only for the explicit reward being granted
	else
		slot, nextGear = timedSwap(state) -- uses the pity-aware selector only for timer-driven swaps, not manual command grants
	end
	if not slot or not nextGear then return nil end -- leaves the gear setup unchanged if no valid slot or replacement could
	removeGear(player, state.tools[slot]) -- removes the previous live tool before changing the gear template associated with
	state.tools[slot] = nil -- clears the old Tool reference
	state.slots[slot] = nextGear -- updates the saved gear template first
	syncGear(player, state) -- rebuilds the live Tool from the updated gear template through the common
	return state.tools[slot] -- returns the newly created Tool
end

local function setupPlayer(player: Player): () -- sets up each player and their event listeners
	if states[player] then return end -- prevents duplicate timers, listeners
	local state: PlayerState = {player=player, slots = {}, tools = {}} -- creates an empty state before loading data
	local function initialize(): () -- defers gear setup creation until ownership data is available
		if #state.slots>0 or states[player]~=state then return end -- makes setup idempotent and rejects callbacks after the player state has been
		local loadout = newLoadout(player) -- builds the initial five-slot picking only after the readiness gate has been
		if not loadout then return end -- leaves the player without a partial gear setup if there are not
		state.slots = loadout -- publishes the complete gear setup atomically
		syncGear(player,state) -- creates the live Tools only after the saved gear template list is
	end
	states[player] = state -- publishes the state before connecting callbacks
	if player:GetAttribute("GearDataReady") then initialize() else -- uses the readiness attribute immediately when data is already loaded
		state.ready=player:GetAttributeChangedSignal("GearDataReady"):Connect(initialize) -- otherwise listens for the readiness transition and retains the connection for cleanup
		task.delay(5,initialize) -- provides a delayed fallback in case the readiness event was missed or
	end

	local function grantGear(): () -- wraps gear synchronization
		task.defer(syncGear, player, state) -- defers sync until the current character/Backpack event finishes changing Roblox tools
	end

	local function onCharacter(character: Model): () -- handles character creation separately
		for _, part in character:GetChildren() do -- checks all character descendants
			if part:IsA("BasePart") then part.CollisionGroup = "Default" end -- assigns every BasePart to the collision group configured above
		end
		grantGear() -- restores the saved gear setup after collision setup
	end

	state.characterAdded = player.CharacterAdded:Connect(onCharacter) -- registers the respawn handler and stores its connection for player-removal cleanup
	state.childAdded = player.ChildAdded:Connect(function(child) -- listens for player children
		if child:IsA("Backpack") then grantGear() end -- repairs gear only when the new child is a Backpack
	end)
	if player.Character then onCharacter(player.Character) end -- handles players whose character existed before this setup function connected CharacterAdded

	task.spawn(function() -- runs the per-player rotation timer independently
		local deadline = workspace:GetServerTimeNow() + SWAP_SECONDS -- bases the first deadline on server time
		while states[player] == state do -- keeps the timer alive only
			player:SetAttribute("NextGearSwap", deadline) -- publishes the next deadline as an attribute
			task.wait(math.max(0, deadline - workspace:GetServerTimeNow())) -- waits only until the server deadline and clamps negative delays to zero
			if states[player] ~= state then break end -- stops before swapping if the player left or their state was replaced

			replaceGear(player, state) -- routes timed rotations through the same validation, pity
			deadline += SWAP_SECONDS -- advances from the previous deadline
		end
	end)
end

Players.PlayerAdded:Connect(setupPlayer) -- covers players who join after this script starts
Players.PlayerRemoving:Connect(function(player) -- starts cleanup when a player leaves
	local state = states[player] -- captures the state before removing it
	if not state then return end -- makes cleanup safe when no state was ever created for this player
	states[player] = nil -- invalidates pending callbacks before disconnecting and destroying their resources
	if state.ready then state.ready:Disconnect() end -- disconnects the data-ready listener
	state.characterAdded:Disconnect() -- disconnects the respawn listener
	state.childAdded:Disconnect() -- disconnects the Backpack listener for the same lifecycle reason
	for _, tool in state.tools do removeGear(player, tool) end -- removes all tracked live Tools
end)
for _, player in Players:GetPlayers() do setupPlayer(player) end -- initializes players already present when the script starts

local gunCommand = Instance.new("TextChatCommand") -- creates the slash-command tool through the modern TextChatService command system
gunCommand.Name = "GunCommand" -- gives the command a stable internal name for identification in Studio and
gunCommand.PrimaryAlias = "/gun" -- registers the short command users will type to request ranged gear
gunCommand.AutocompleteVisible = false -- hides autocomplete
gunCommand.Triggered:Connect(function(textSource) -- handles the server-side command event
	if not textSource or textSource.UserId ~= gunOwnerId or #rangedGuns == 0 then return end -- rejects missing sources, unauthorized accounts
	local player = Players:GetPlayerByUserId(gunOwnerId) -- resolves the authorized account to a live Player tool
	local state = player and states[player] -- allows the command to fail safely if the player is not currently
	local character = player and player.Character -- captures the current character
	local humanoid = character and character:FindFirstChildOfClass("Humanoid") -- finds the Humanoid needed to equip the selected Tool and verify the
	if not state or #state.slots==0 or not humanoid or humanoid.Health <= 0 then return end -- requires an initialized gear setup and living Humanoid before changing gear or

	local now = os.clock() -- uses a steady clock for cooldown measurement, avoiding dependence on wall-clock changes
	if state.lastGunCommand and now - state.lastGunCommand < 0.75 then return end -- rejects rapid repeated requests to prevent command spam and repeated slot churn
	state.lastGunCommand = now -- records the accepted request time only after the cooldown check passes
	local candidates = {} -- builds a fresh candidate list
	for _, template in rangedGuns do -- searches the approved ranged subset
		if owned(player,template) and not table.find(state.slots, template) then table.insert(candidates, template) end -- excludes locked or already-equipped-in-gear setup gear templates
	end
	local tool -- keeps the eventual Tool reference separate from the gear template choice
	if #candidates > 0 then -- uses a new replacement when an unused owned ranged gear template exists
		local replacement = candidates[random:NextInteger(1, #candidates)] -- chooses among valid alternatives without favouring a particular catalog ID
		tool = replaceGear(player, state, replacement) -- uses the shared replacement path
	else
		local held = {} -- falls back to a currently held ranged item when no unused ranged
		for _,v in state.slots do if isRanged(v) then table.insert(held,v) end end -- collects only ranged gear templates already in the gear setup
		if #held == 0 then return end -- stops if the gear setup invariant has been broken and no ranged
		local chosen = held[random:NextInteger(1,#held)] -- chooses one of the existing ranged entries for re-equipping
		local chosenSlot = table.find(state.slots, chosen) -- finds the slot belonging to the selected gear template
		tool = chosenSlot and state.tools[chosenSlot] or nil -- returns nil if the slot or live Tool is unavailable
	end
	task.defer(function() -- defers equipping until the replacement and Backpack parenting operations have completed
		if tool and tool.Parent == player:FindFirstChildOfClass("Backpack") and player.Character == character and humanoid.Health > 0 then -- revalidates Tool location, character identity, and health
			humanoid:EquipTool(tool) -- equips only after those checks
		end
	end)
end)
gunCommand.Parent = TextChatService -- parents the command to TextChatService

local turretCommand=Instance.new("TextChatCommand") -- creates a separate command tool
turretCommand.Name="TurretCommand" -- uses a distinct internal name to avoid confusing this command with the
turretCommand.PrimaryAlias="/turret" -- defines the lowercase turret alias
turretCommand.SecondaryAlias="/Turret" -- accepts the capitalized alias as well
turretCommand.AutocompleteVisible=false -- keeps the privileged command out of public autocomplete
turretCommand.Triggered:Connect(function(source) -- handles the command using its TextSource for server-side identity verification
	if not source or source.UserId~=Turret.commandUserId then return end -- checks the turret service's configured command user
	local player=Players:GetPlayerByUserId(source.UserId) -- resolves the authorized user ID to the current Player tool
	local state=player and states[player] -- looks up that player's active gear state before any replacement work
	local character=player and player.Character -- captures the current character for the later equip-race check
	local humanoid=character and character:FindFirstChildOfClass("Humanoid") -- gets the Humanoid required for safe equip and alive-state validation
	if not state or #state.slots==0 or not humanoid or humanoid.Health<=0 then return end -- requires a valid state, initialized slots
	local now=os.clock() -- uses a steady timestamp for the turret command's independent cooldown
	if state.lastTurretCommand and now-state.lastTurretCommand<.75 then return end -- prevents repeated turret requests from rapidly triggering replacements or equip operations
	state.lastTurretCommand=now -- records the accepted turret request time after passing the cooldown
	local slot=table.find(state.slots,Turret.template) -- checks whether the turret gear template is already in the saved gear
	local tool -- stores the live Tool separately
	if slot then -- reuses the existing slot if the player already owns the turret in
		syncGear(player,state) -- repairs a missing live tool before trying to equip the existing slot
		tool=state.tools[slot] -- retrieves the live clone associated with the turret's saved slot
	else
		tool=replaceGear(player,state,Turret.template) -- otherwise grants the turret through the standard replacement path
	end
	task.defer(function() -- defers the equip until any replacement or synchronization has finished
		if tool and tool.Parent==player:FindFirstChildOfClass("Backpack") and player.Character==character and humanoid.Health>0 then -- rechecks that the Tool is in the current Backpack and that the
			humanoid:EquipTool(tool) -- equips only the validated live Tool, not the ServerStorage gear template
		end
	end)
end)
turretCommand.Parent=TextChatService -- registers the turret alias with TextChatService

local killGet=Instance.new("TextChatCommand") -- creates a distinct chat command for the kill-weapon reward flow
killGet.Name="KillGearCommand" -- uses a separate internal identifier for this reward command
killGet.PrimaryAlias="/kilget" -- defines the command alias used to request the reward gear setup update
killGet.AutocompleteVisible=false -- hides autocomplete
killGet.Triggered:Connect(function(source) -- handles the command on the server
	if not source or source.UserId~=Turret.commandUserId then return end -- restricts the reward operation to the turret service's configured command user
	local player=Players:GetPlayerByUserId(source.UserId) -- resolves the authorized ID to a live Player tool before accessing player
	local state=player and states[player] -- gets the current registered state
	local character=player and player.Character -- captures the current character for health and lifecycle validation
	local hum=character and character:FindFirstChildOfClass("Humanoid") -- finds the Humanoid used to ensure the player can receive the gear
	if not state or #state.slots~=SLOT_COUNT or not hum or hum.Health<=0 or not player:FindFirstChildOfClass("Backpack") then return end -- requires all five slots, a living character
	local now=os.clock() -- uses a steady clock for the reward command cooldown
	if now-(state.lastKillGet or -math.huge)<.75 then return end -- treats a never-used command as having an infinitely old timestamp
	state.lastKillGet=now -- records the accepted reward request
	local rewards,missing,slots={},{},{} -- separates available reward gear templates, missing rewards
	for _,entry in catalog.killWeapons do -- reads the catalog's configured kill-weapon entries
		for _,template in pool do -- matches catalog entries against the server's approved gear templates
			if template.Name==entry.id then -- uses the catalog ID/name match to identify the corresponding server gear template
				rewards[template]=true -- marks matched gear templates as rewards
				if not table.find(state.slots,template) then table.insert(missing,template) end -- adds only rewards not already in the gear setup, avoiding duplicate copies
				break -- stops searching once the matching gear template is found
			end
		end
	end

	local reserved=false -- tracks whether the one ranged slot has already been reserved during reward
	for i,template in state.slots do -- examines the current gear setup
		if not reserved and isRanged(template) then -- reserves the first ranged slot before considering it for replacement
			reserved=true -- prevents the reserved ranged slot from entering the replaceable-slot list
		elseif not rewards[template] then -- keeps non-reward gear available for replacement
			table.insert(slots,i) -- records the slot index, not the gear template
		elseif not state.tools[i] or not state.tools[i].Parent then -- detects reward Tools whose live tool has disappeared
			state.tools[i]=nil -- clears stale references before synchronization attempts to recreate those reward Tools
		end
	end
	for i,template in missing do -- assigns each missing reward to one of the previously collected replaceable slots
		local slot=slots[i] -- uses the corresponding free slot for each reward
		if not slot then break end -- stops when there are no legal slots left
		removeGear(player,state.tools[slot]) -- removes the old live Tool before changing the saved gear template for
		state.tools[slot]=nil -- clears the old clone reference
		state.slots[slot]=template -- makes the reward gear template the new source of truth for the
	end
	state.pity={} -- resets pity after the command-driven reward update
	syncGear(player,state) -- syncs all five live Tools with the updated gear templates after the
end)
killGet.Parent=TextChatService

local wheatleyPickup = workspace:WaitForChild("Wheatley"):WaitForChild("Body") -- waits for the server-side Wheatley model to exist before wiring a pickup
local wheatleyPrompt = wheatleyPickup:WaitForChild("WheatleyPickup") -- waits for the named ProximityPrompt
wheatleyPrompt.Triggered:Connect(function(player) -- checks pickup requests on the server
	local state = states[player] -- uses the player's existing state
	local character = player.Character -- captures the current character for alive-state and proximity validation
	local humanoid = character and character:FindFirstChildOfClass("Humanoid") -- finds the Humanoid
	local root = humanoid and humanoid.RootPart -- uses the Humanoid's root part as the server-side position reference for the
	if not state or #state.slots==0 or not owned(player,wheatleyTemplate) or not root or humanoid.Health <= 0 or table.find(state.slots, wheatleyTemplate) then return end -- checks ownership, distance, health, and duplicate gear
	if (root.Position - wheatleyPickup.Position).Magnitude > wheatleyPrompt.MaxActivationDistance + 2 then return end -- checks actual server-measured distance
	replaceGear(player, state, wheatleyTemplate) -- uses the shared replacement path
end)
