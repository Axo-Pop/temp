--!strict
-- Created by Moonlord_A
-- Test game: https://www.roblox.com/games/129784200008761/TEMP
-- Client video showcase: https://youtu.be/3pamqSvMmzQ

--============================================================
-- SETUP
--============================================================
local HostileNPC = {}
HostileNPC.__index = HostileNPC

-- Types
type Hostile_NPC_Config = {
	WalkSpeed: number, -- Speed while wandering, searching or returning to guard position
	RunSpeed: number, -- Speed while chasing a target
	JumpPower: number, -- How high npc can jump
	ChaseRange: number, -- Distance at which npc spots a player and starts running towards them
	LoseSightRange: number, -- Distance at which npc stops seeing its target (should be bigger than ChaseRange)
	FieldOfView: number, -- Angle (degrees) in front of npc in which it can see players beyond Range360
	Range360: number, -- Distance at which npc sees players in every direction, even behind it
	WanderRange: number, -- How far npc wanders from its guard position while idle
	WanderWaitTime: number, -- How long (seconds) npc stands at a wander/search point before picking a new one
	SearchDuration: number, -- How long (seconds) npc searches around last seen position before giving up
	SearchRange: number, -- How far from last seen position npc wanders while searching
	MaxWanderAttempts: number, -- How many random wander points npc tries before giving up (if path to point fails)
	UpdateInterval: number, -- How often (seconds) npc behaviour is updated
	WaypointTimeout: number, -- How long (seconds) npc tries to reach a waypoint in FollowPath before it counts as stuck
	AttackRange: number, -- Distance at which npc attacks its target
	AttackDamage: number, -- Damage dealt to target per attack
	AttackCooldown: number, -- How long (seconds) npc waits after attacking before continuing its behaviour
	DestroyDelay: number, -- How long (seconds) after dying npc is destroyed
	WalkAnimation: Animation?, -- Animation played while walking (wandering, searching)
	RunAnimation: Animation?, -- Animation played while running (chasing)
	AttackAnimation: Animation? -- Animation played when attacking
}

type Partial_Hostile_NPC_Config = {
	WalkSpeed: number?,
	RunSpeed: number?,
	JumpPower: number?,
	ChaseRange: number?,
	LoseSightRange: number?,
	FieldOfView: number?,
	Range360: number?,
	WanderRange: number?,
	WanderWaitTime: number?,
	SearchDuration: number?,
	SearchRange: number?,
	MaxWanderAttempts: number?,
	UpdateInterval: number?,
	WaypointTimeout: number?,
	AttackRange: number?,
	AttackDamage: number?,
	AttackCooldown: number?,
	DestroyDelay: number?,
	WalkAnimation: Animation?,
	RunAnimation: Animation?,
	AttackAnimation: Animation?
}

type Hostile_NPC_State =
	"Idle" -- Standing at guard position or wander point, waiting before next wander
	| "Wandering" -- Walking to random point around guard position
	| "Chasing" -- Running towards current target
	| "Searching" -- Walking to random point around last seen position
	| "SearchingIdle" -- Standing at search point, waiting before next search point
	| "Attacking" -- Attacking current target

export type Hostile_NPC = {
	Config: Hostile_NPC_Config, -- Final config (defaults merged with config passed to New)
	Model: Model, -- Npc character model
	Humanoid: Humanoid, -- Npc humanoid, used for movement
	RootPart: BasePart, -- Npc HumanoidRootPart, used for npc position
	Animator: Animator?, -- Animator used to play animations, nil if humanoid has none
	State: Hostile_NPC_State, -- What npc is currently doing
	CurrentTarget: Player?, -- Player npc is chasing or attacking, nil if it has none
	GuardPosition: Vector3, -- Position npc is covering, it wanders around it and returns to it
	LastSeenPosition: Vector3?, -- Where target was last seen, nil if npc has not seen anyone yet
	WanderWaitTimer: number, -- Seconds left standing at current wander/search point before picking a new one
	SearchTimer: number, -- Seconds left searching around last seen position before giving up
	AttackCooldownTimer: number, -- Seconds left before npc can continue its behaviour after attacking
	Path: Path, -- Path object reused for computing all npc paths
	WalkTrack: AnimationTrack?, -- Loaded walk animation, nil if there is no animator or walk animation
	RunTrack: AnimationTrack?, -- Loaded run animation, nil if there is no animator or run animation
	AttackTrack: AnimationTrack?, -- Loaded attack animation, nil if there is no animator or attack animation
	SightParams: RaycastParams, -- Raycast params reused for sight checks, excludes npc model
	Frozen: boolean, -- True while npc is frozen, its behaviour is not updated
	UpdateThread: thread?, -- Thread updating npc behaviour every UpdateInterval, nil while frozen
	PathThread: thread?, -- Thread walking npc along its path, nil while npc is not following a path
	PathVersion: number, -- Increased whenever path following is stopped, running FollowPath stops when it changes
	DiedConnection: RBXScriptConnection?, -- Humanoid.Died, destroys npc after DestroyDelay
	DestroyedConnection: RBXScriptConnection?, -- Model.Destroying, cleans up npc if its model is destroyed from outside
	RunningConnection: RBXScriptConnection? -- Humanoid.Running, switches walk/run animation with npc speed
}

-- Configuration
local DEFAULT_NPC_CONFIG = {
	WalkSpeed = 16,
	RunSpeed = 24,
	JumpPower = 50,
	ChaseRange = 40,
	LoseSightRange = 70, 
	FieldOfView = 120,
	Range360 = 10,
	WanderRange = 30,
	WanderWaitTime = 3,
	SearchDuration = 20,
	SearchRange = 25,
	MaxWanderAttempts = 5,
	UpdateInterval = 0.1,
	WaypointTimeout = 8,
	AttackRange = 5,
	AttackDamage = 10,
	AttackCooldown = 0.3,
	DestroyDelay = 5,
	WalkAnimation = nil,
	RunAnimation = nil,
	AttackAnimation = nil
} :: Hostile_NPC_Config

local AGENT_RADIUS_MARGIN = 0.5 -- Extra space around npc body so it does not scrape walls
local AGENT_HEIGHT_MARGIN = 0.5 -- Extra space above npc head
local WAYPOINT_SPACING = 4 -- Distance between waypoints
local WATER_COST = 20 -- Makes npc prefer walking around water instead of swimming
local MOVING_SPEED_THRESHOLD = 0.5 -- Speed above which npc counts as moving and plays walk/run animation
local ANIMATION_FADE_TIME = 0.2 -- Fade time (seconds) when switching walk/run animations

--============================================================
-- SERVICES
--============================================================
local Players = game:GetService("Players")
local PathfindingService = game:GetService("PathfindingService")

--============================================================
-- VARIABLES
--============================================================
local RNG = Random.new()

--============================================================
-- HELPER FUNCTIONS
--============================================================

-------------------- Pathfinding --------------------

-- Builds pathfinding agent parameters from npc body size (accessories are ignored)
local function getAgentParameters(Model: Model, RootPart: BasePart, Config: Hostile_NPC_Config): { [string]: any }
	-- Measure body parts relative to root part
	local MinBounds = Vector3.one * math.huge
	local MaxBounds = -Vector3.one * math.huge
	for _, Child in Model:GetChildren() do
		if Child:IsA("BasePart") then
			local LocalPosition = RootPart.CFrame:PointToObjectSpace(Child.Position)
			MinBounds = MinBounds:Min(LocalPosition - Child.Size / 2)
			MaxBounds = MaxBounds:Max(LocalPosition + Child.Size / 2)
		end
	end
	local BodySize = MaxBounds - MinBounds

	return {
		AgentRadius = math.max(BodySize.X, BodySize.Z) / 2 + AGENT_RADIUS_MARGIN,
		AgentHeight = BodySize.Y + AGENT_HEIGHT_MARGIN,
		AgentCanJump = Config.JumpPower > 0,
		AgentCanClimb = false,
		WaypointSpacing = WAYPOINT_SPACING,
		Costs = {
			Water = WATER_COST,
		},
	}
end

-- Computes npc path from its current position to target position, returns true if path was found
local function computePath(self: Hostile_NPC, TargetPosition: Vector3): boolean
	local Success = pcall(function()
		self.Path:ComputeAsync(self.RootPart.Position, TargetPosition)
	end)

	return Success and self.Path.Status == Enum.PathStatus.Success
end

-- Picks random point in range around center and computes path to it, retries with new point if it fails, returns true if path was found
local function computeWanderPath(self: Hostile_NPC, CenterPosition: Vector3, Range: number): boolean
	for _ = 1, self.Config.MaxWanderAttempts do
		local Angle = RNG:NextNumber(0, math.pi * 2)
		local Distance = math.sqrt(RNG:NextNumber()) * Range
		local WanderPoint = CenterPosition + Vector3.new(math.cos(Angle) * Distance, 0, math.sin(Angle) * Distance)

		if computePath(self, WanderPoint) then
			return true
		end
	end

	return false
end

-------------------- Sight --------------------

-- Returns HumanoidRootPart of player's character, nil if player has no character or is dead
local function getAliveRootPart(Player: Player): BasePart?
	local Character = Player.Character
	if not Character then
		return nil
	end
	local Humanoid = Character:FindFirstChildOfClass("Humanoid")
	if not Humanoid or Humanoid.Health <= 0 then
		return nil
	end

	return Character:FindFirstChild("HumanoidRootPart") :: BasePart?
end

-- Returns true if player is in front of npc within FieldOfView 
local function isInFieldOfView(self: Hostile_NPC, Offset: Vector3): boolean
	local FlatLook = Vector3.new(self.RootPart.CFrame.LookVector.X, 0, self.RootPart.CFrame.LookVector.Z)
	local FlatOffset = Vector3.new(Offset.X, 0, Offset.Z)
	if FlatLook.Magnitude < 1e-3 or FlatOffset.Magnitude < 1e-3 then
		return true 
	end

	return FlatLook.Unit:Dot(FlatOffset.Unit) >= math.cos(math.rad(self.Config.FieldOfView / 2))
end

-- Returns true if player is alive, can be seen and is not blocked by anything
-- Player can be seen within Range360 in every direction, or within Range when inside FieldOfView
local function isPlayerInSight(self: Hostile_NPC, Player: Player, Range: number): boolean
	local TargetRootPart = getAliveRootPart(Player)
	if not TargetRootPart then
		return false
	end

	-- Range and field of view check before raycast
	local Origin = self.RootPart.Position
	local Offset = TargetRootPart.Position - Origin
	local Distance = Offset.Magnitude
	if Distance > self.Config.Range360 then
		if Distance > Range or not isInFieldOfView(self, Offset) then
			return false
		end
	end

	-- Sight check
	local Result = workspace:Raycast(Origin, Offset, self.SightParams)
	if not Result then
		return true
	end

	local Character = Player.Character
	return Character ~= nil and Result.Instance:IsDescendantOf(Character)
end

-- Returns closest alive player within range that npc can see and distance to them, nil if there is none
local function getClosestPlayerInSight(self: Hostile_NPC, Range: number): (Player?, number?)
	-- Collect players within range (or Range360 if it is bigger), isPlayerInSight does field of view check
	local MaxRange = math.max(Range, self.Config.Range360)
	local Candidates: { { Player: Player, Distance: number } } = {}
	for _, Player in Players:GetPlayers() do
		local TargetRootPart = getAliveRootPart(Player)
		if TargetRootPart then
			local Distance = (TargetRootPart.Position - self.RootPart.Position).Magnitude
			if Distance <= MaxRange then
				table.insert(Candidates, { Player = Player, Distance = Distance })
			end
		end
	end

	-- Raycast closest first, stop at first visible player
	table.sort(Candidates, function(A: { Distance: number }, B: { Distance: number })
		return A.Distance < B.Distance
	end)
	for _, Candidate in Candidates do
		if isPlayerInSight(self, Candidate.Player, Range) then
			return Candidate.Player, Candidate.Distance
		end
	end

	return nil, nil
end

-------------------- Path following --------------------

-- Stops path npc is following and stops npc in place
local function stopFollowingPath(self: Hostile_NPC)
	self.PathVersion += 1
	self.PathThread = nil
	self.Humanoid:MoveTo(self.RootPart.Position)
end

-- Follows last computed path in separate thread, calls OnFinished when npc stops
-- OnFinished is not called if path is stopped with stopFollowingPath
local function startFollowingPath(self: Hostile_NPC, OnFinished: (Success: boolean) -> ())
	stopFollowingPath(self)

	local Thread: thread
	Thread = coroutine.create(function()
		local Success = HostileNPC.FollowPath(self)
		if self.PathThread == Thread then
			self.PathThread = nil
			OnFinished(Success)
		end
	end)
	self.PathThread = Thread 
	task.spawn(Thread)
end

-------------------- Animation --------------------

-- Loads animation on animator with given priority, returns nil if there is no animator or animation
local function loadTrack(Animator: Animator?, Animation: Animation?, Priority: Enum.AnimationPriority, Looped: boolean): AnimationTrack?
	if not Animator or not Animation then
		return nil
	end

	local Track = Animator:LoadAnimation(Animation)
	Track.Priority = Priority
	Track.Looped = Looped
	return Track
end

-- Plays run animation while chasing and walk animation otherwise when npc is moving, stops both when it stands still
local function updateMovementAnimation(self: Hostile_NPC, Speed: number)
	local WantedTrack: AnimationTrack? = nil
	if Speed > MOVING_SPEED_THRESHOLD then
		WantedTrack = if self.State == "Chasing" then self.RunTrack else self.WalkTrack
	end

	local WalkTrack = self.WalkTrack
	if WalkTrack and WalkTrack ~= WantedTrack and WalkTrack.IsPlaying then
		WalkTrack:Stop(ANIMATION_FADE_TIME)
	end
	local RunTrack = self.RunTrack
	if RunTrack and RunTrack ~= WantedTrack and RunTrack.IsPlaying then
		RunTrack:Stop(ANIMATION_FADE_TIME)
	end
	if WantedTrack and not WantedTrack.IsPlaying then
		WantedTrack:Play(ANIMATION_FADE_TIME)
	end
end

-------------------- Combat --------------------

-- Starts chasing target, stops any path npc was following 
local function chase(self: Hostile_NPC, Target: Player)
	stopFollowingPath(self)

	self.CurrentTarget = Target
	self.Humanoid.WalkSpeed = self.Config.RunSpeed
	self.State = "Chasing"
end

-- Stops npc, damages target, plays attack animation and starts attack cooldown
local function attack(self: Hostile_NPC, Target: Player)
	self.Humanoid:MoveTo(self.RootPart.Position)

	self.State = "Attacking"
	self.AttackCooldownTimer = self.Config.AttackCooldown

	if self.AttackTrack then
		self.AttackTrack:Play()
	end

	local Character = Target.Character
	local TargetHumanoid = if Character then Character:FindFirstChildOfClass("Humanoid") else nil
	if TargetHumanoid then
		TargetHumanoid:TakeDamage(self.Config.AttackDamage)

		-- Target was killed, nothing to search for
		if TargetHumanoid.Health <= 0 then
			self.LastSeenPosition = nil
		end
	end
end

-------------------- Behaviour --------------------

-- Updates npc behaviour, called every UpdateInterval
local function updateBehaviour(self: Hostile_NPC, DeltaTime: number)
	-- Wait for attack cooldown, then continue behaviour
	if self.State == "Attacking" then
		self.AttackCooldownTimer -= DeltaTime
		if self.AttackCooldownTimer > 0 then
			return
		end
		self.State = "Idle"
	end

	-- Keep current target while it is in sight within LoseSightRange
	local Target = self.CurrentTarget
	if Target and not isPlayerInSight(self, Target, self.Config.LoseSightRange) then
		Target = nil
	end

	-- Switch to closest player in sight within ChaseRange 
	local ClosestPlayer = getClosestPlayerInSight(self, self.Config.ChaseRange)
	if ClosestPlayer then
		Target = ClosestPlayer
	end

	local TargetRootPart = if Target then getAliveRootPart(Target) else nil
	if Target and TargetRootPart then
		self.LastSeenPosition = TargetRootPart.Position

		if self.State ~= "Chasing" or self.CurrentTarget ~= Target then
			chase(self, Target)
		end

		-- Attack when target is within attack range, otherwise run towards it
		if (TargetRootPart.Position - self.RootPart.Position).Magnitude <= self.Config.AttackRange then
			attack(self, Target)
		else
			self.Humanoid:MoveTo(TargetRootPart.Position)
		end
		return
	end

	-- Target was lost, search around last seen position
	if self.CurrentTarget then
		self.CurrentTarget = nil
		self.Humanoid:MoveTo(self.LastSeenPosition or self.RootPart.Position)
		self.Humanoid.WalkSpeed = self.Config.WalkSpeed
		self.SearchTimer = self.Config.SearchDuration
		self.WanderWaitTimer = self.Config.WanderWaitTime * 2
		self.State = "SearchingIdle"
	end

	-- Search around last seen position until search timer runs out
	if self.State == "Searching" or self.State == "SearchingIdle" then
		self.SearchTimer -= DeltaTime
		local LastSeenPosition = self.LastSeenPosition
		
		-- If there is no lastseenposition, give up and go back to wandering around guard position
		if self.SearchTimer <= 0 or not LastSeenPosition then
			stopFollowingPath(self)
			self.LastSeenPosition = nil
			self.WanderWaitTimer = self.Config.WanderWaitTime
			self.State = "Idle"
			return
		end

		if self.State == "SearchingIdle" then
			-- Stand still until wander wait timer runs out
			if self.WanderWaitTimer > 0 then
				self.WanderWaitTimer -= DeltaTime
				return
			end

			-- Try getting new search point, wait again before retrying if no path was found
			if not computeWanderPath(self, LastSeenPosition, self.Config.SearchRange) then
				self.WanderWaitTimer = self.Config.WanderWaitTime
				return
			end

			-- Walk to search point in separate thread, then stand there
			self.State = "Searching"
			startFollowingPath(self, function()
				self.WanderWaitTimer = self.Config.WanderWaitTime
				self.State = "SearchingIdle"
			end)
		end
		return
	end

	-- Wander around guard position
	if self.State == "Idle" then
		-- Stand still until wander wait timer runs out
		if self.WanderWaitTimer > 0 then
			self.WanderWaitTimer -= DeltaTime
			return
		end

		-- Try getting new wander point, wait again before retrying if no path was found
		if not computeWanderPath(self, self.GuardPosition, self.Config.WanderRange) then
			self.WanderWaitTimer = self.Config.WanderWaitTime
			return
		end

		-- Walk to wander point in separate thread, then stand there
		self.State = "Wandering"
		self.Humanoid.WalkSpeed = self.Config.WalkSpeed
		startFollowingPath(self, function()
			self.WanderWaitTimer = self.Config.WanderWaitTime
			self.State = "Idle"
		end)
	end
end

-- Starts thread that updates npc behaviour every UpdateInterval
local function startUpdateLoop(self: Hostile_NPC)
	self.UpdateThread = task.spawn(function()
		while true do
			local DeltaTime = task.wait(self.Config.UpdateInterval)
			updateBehaviour(self, DeltaTime)
		end
	end)
end

--============================================================
-- PUBLIC FUNCTIONS
--============================================================

-- Creates a new hostile npc, instance must have a humanoid and HumanoidRootPart, guard position defaults to npc position
function HostileNPC.New(Model: Model, NPC_Config: Partial_Hostile_NPC_Config?, GuardPosition: Vector3?): Hostile_NPC
	-- Get npc components
	local Humanoid = Model:FindFirstChildOfClass("Humanoid")
	if not Humanoid then
		error("No humanoid found in npc model")
	end
	local RootPart = Model.PrimaryPart or Model:FindFirstChild("HumanoidRootPart") :: BasePart?
	if not RootPart then
		error("No HumanoidRootPart found in npc model")
	end
	local Animator = Humanoid:FindFirstChildOfClass("Animator")
	
	-- Create npc object
	local self = setmetatable({}, HostileNPC) :: Hostile_NPC
	self.Humanoid = Humanoid
	self.RootPart = RootPart
	self.Animator = Animator
	self.State = "Idle"
	self.Model = Model
	self.GuardPosition = GuardPosition or Model:GetPivot().Position
	self.LastSeenPosition = nil
	self.WanderWaitTimer = 0
	self.SearchTimer = 0
	self.CurrentTarget = nil
	self.Frozen = false
	self.UpdateThread = nil
	self.PathThread = nil
	self.PathVersion = 0
	self.AttackCooldownTimer = 0
	
	-- Apply npc config
	local Config = table.clone(DEFAULT_NPC_CONFIG) :: {[string]: any}
	if NPC_Config then
		for Key, Value in NPC_Config :: {[string]: any} do
			Config[Key] = Value
		end
	end
	self.Config = Config :: Hostile_NPC_Config
	
	-- Server controls npc physics, so movement does not stutter when players get close
	if RootPart:CanSetNetworkOwnership() then
		RootPart:SetNetworkOwner(nil)
	end
	
	-- Apply jump power
	Humanoid.UseJumpPower = true
	Humanoid.JumpPower = self.Config.JumpPower
	
	-- Create path used for pathfinding
	self.Path = PathfindingService:CreatePath(getAgentParameters(Model, RootPart, self.Config))
	
	-- Create raycast params used for sight checks
	local SightParams = RaycastParams.new()
	SightParams.FilterType = Enum.RaycastFilterType.Exclude
	SightParams.FilterDescendantsInstances = { Model }
	SightParams.IgnoreWater = true
	self.SightParams = SightParams
	
	-- Load animations (Movement and Action priority play over idle/walk/run from Animate script)
	self.WalkTrack = loadTrack(Animator, self.Config.WalkAnimation, Enum.AnimationPriority.Movement, true)
	self.RunTrack = loadTrack(Animator, self.Config.RunAnimation, Enum.AnimationPriority.Movement, true)
	self.AttackTrack = loadTrack(Animator, self.Config.AttackAnimation, Enum.AnimationPriority.Action, false)
	
	-- Switch walk/run animation whenever npc speed changes
	self.RunningConnection = Humanoid.Running:Connect(function(Speed: number)
		updateMovementAnimation(self, Speed)
	end)
	
	-- Stop behaviour on death, destroy npc after DestroyDelay
	self.DiedConnection = Humanoid.Died:Connect(function()
		HostileNPC.Freeze(self)
		task.delay(self.Config.DestroyDelay, HostileNPC.Destroy, self)
	end)
	
	-- Clean up npc object if its model gets destroyed from outside
	self.DestroyedConnection = Model.Destroying:Connect(function()
		HostileNPC.Destroy(self)
	end)
	
	-- Start updating npc behaviour
	startUpdateLoop(self)
	
	return self
end

-- Changes position npc is covering
function HostileNPC.SetGuardPosition(self: Hostile_NPC, Position: Vector3)
	self.GuardPosition = Position
end

-- Returns where npc is currently walking: target position while chasing, end of path while following one, nil otherwise
function HostileNPC.GetCurrentWalkPoint(self: Hostile_NPC): Vector3?
	-- Chasing target
	local Target = self.CurrentTarget
	if self.State == "Chasing" and Target then
		local TargetRootPart = getAliveRootPart(Target)
		if TargetRootPart then
			return TargetRootPart.Position
		end
	end

	-- Following path (wandering or searching)
	if self.PathThread then
		local Waypoints = self.Path:GetWaypoints()
		local LastWaypoint = Waypoints[#Waypoints]
		if LastWaypoint then
			return LastWaypoint.Position
		end
	end

	return nil
end

-- Stops npc behaviour updates and stops npc in place
function HostileNPC.Freeze(self: Hostile_NPC)
	if self.Frozen then
		return
	end
	self.Frozen = true
	
	-- Stop update thread
	if self.UpdateThread then
		task.cancel(self.UpdateThread)
		self.UpdateThread = nil
	end
	
	-- Stop npc movement
	stopFollowingPath(self)
	self.State = "Idle"
end

-- Resumes npc behaviour updates
function HostileNPC.Unfreeze(self: Hostile_NPC)
	if not self.Frozen then
		return
	end
	self.Frozen = false
	
	startUpdateLoop(self)
end

-- Makes npc walk along its last computed path, yields until npc stops, returns true if npc reached end of path
-- Returns false if path was not computed successfully, npc got stuck, path got blocked, npc was frozen or died
function HostileNPC.FollowPath(self: Hostile_NPC): boolean
	if self.Path.Status ~= Enum.PathStatus.Success then
		return false
	end

	local Waypoints = self.Path:GetWaypoints()
	local CurrentIndex = 2 
	local PathVersion = self.PathVersion

	-- Stop npc if path gets blocked ahead of it
	local Blocked = false
	local BlockedConnection = self.Path.Blocked:Connect(function(BlockedIndex: number)
		if BlockedIndex >= CurrentIndex then
			Blocked = true
			self.Humanoid:MoveTo(self.RootPart.Position)
		end
	end)

	-- Returns true if npc should stop following path
	local function shouldStop(): boolean
		return Blocked or self.Frozen or self.Humanoid.Health <= 0 or self.PathVersion ~= PathVersion
	end

	-- Walk to each waypoint in order
	local Success = true
	while CurrentIndex <= #Waypoints do
		local Waypoint = Waypoints[CurrentIndex]
		if Waypoint.Action == Enum.PathWaypointAction.Jump then
			self.Humanoid.Jump = true
		end
		self.Humanoid:MoveTo(Waypoint.Position)

		-- Wait until npc reaches waypoint or WaypointTimeout runs out
		local Finished: boolean? = nil
		local FinishedConnection = self.Humanoid.MoveToFinished:Connect(function(Reached: boolean)
			Finished = Reached
		end)
		
		local Elapsed = 0
		while Finished ~= true and Elapsed < self.Config.WaypointTimeout do
			if shouldStop() then
				break
			end
			if Finished == false then
				Finished = nil
				self.Humanoid:MoveTo(Waypoint.Position)
			end
			Elapsed += task.wait()
		end
		FinishedConnection:Disconnect()

		if Finished ~= true or shouldStop() then
			if self.PathVersion == PathVersion then
				self.Humanoid:MoveTo(self.RootPart.Position)
			end
			Success = false
			break
		end

		CurrentIndex += 1
	end

	BlockedConnection:Disconnect()
	return Success
end

-- Stops npc behaviour updates, destroys npc model and path, npc object can not be used after this
function HostileNPC.Destroy(self: Hostile_NPC)
	-- Already destroyed 
	if (self :: any).Model == nil then
		return
	end
	
	-- Stop threads 
	local RunningThread = coroutine.running()
	local UpdateThread = self.UpdateThread
	if UpdateThread and UpdateThread ~= RunningThread then
		task.cancel(UpdateThread)
	end
	local PathThread = self.PathThread
	if PathThread and PathThread ~= RunningThread then
		task.cancel(PathThread)
	end
	self.UpdateThread = nil
	self.PathThread = nil
	
	-- Disconnect events 
	if self.DiedConnection then
		self.DiedConnection:Disconnect()
	end
	if self.DestroyedConnection then
		self.DestroyedConnection:Disconnect()
	end
	if self.RunningConnection then
		self.RunningConnection:Disconnect()
	end
	
	-- Stop and destroy animations
	local function destroyTrack(Track: AnimationTrack?)
		if Track then
			Track:Stop(0)
			Track:Destroy()
		end
	end
	destroyTrack(self.WalkTrack)
	destroyTrack(self.RunTrack)
	destroyTrack(self.AttackTrack)
	
	-- Destroy instances 
	self.Path:Destroy()
	self.Model:Destroy()
	
	-- Clear npc object
	table.clear(self :: any)
	setmetatable(self :: any, nil)
end


return HostileNPC
