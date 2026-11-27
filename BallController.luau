--!strict
-- Created by Moonlord_A
-- Test game: https://www.roblox.com/games/129784200008761/TEMP
-- Client video showcase: https://youtu.be/Ab9Uu4w2U4Q

--============================================================
-- SETUP
--============================================================
local BallController = {}

-- Configurations
local BALL_ACCELERATION = 30
local BALL_MAX_SPEED = 60
local BALL_BREAKING = 40

local BALL_AIR_STEERING = 50
local BALL_GROUND_STEERING = 80

local BALL_GROUND_CHECK_DISTANCE = 0.3

local BALL_JUMP_COOLDOWN = 0.2
local BALL_JUMP_POWER = 80
local BALL_JUMP_ACTION = "BallJump"

local BALL_DASH_COOLDOWN = 2
local BALL_DASH_POWER = 300
local BALL_DASH_LENGTH = 0.3
local BALL_DASH_ACTION = "BallDash"

local BALL_GRAVITY_COOLDOWN = 1
local BALL_GRAVITY_ACTION = "BallGravity"

--============================================================
-- SERVICES
--============================================================
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ContextActionService = game:GetService("ContextActionService")

--============================================================
-- VARIABLES
--============================================================
local Player = Players.LocalPlayer :: Player
local Camera = workspace.CurrentCamera :: Camera

local PlayerModule = require(Player:WaitForChild("PlayerScripts"):WaitForChild("PlayerModule") :: ModuleScript) :: any
local Controls = PlayerModule:GetControls()

--============================================================
-- DYNAMIC VARIABLES
--============================================================
local CurrentBall: Part? = nil
local CurrentRaycastParams: RaycastParams? = nil
local CurrentCharacter: Model? = nil
local CurrentHumanoid: Humanoid? = nil
local CurrentGravityForce: VectorForce? = nil
local CurrentGravityAttachment: Attachment? = nil

local CurrentBallDestroyedConnection: RBXScriptConnection? = nil
local CurrentCharacterDestroyedConnection: RBXScriptConnection? = nil
local CurrentHumanoidDiedConnection: RBXScriptConnection? = nil

local LastDashTime = 0
local LastGravityTime = 0
local LastJumpTime = 0
local IsBallDashing = false

local GravityStep = 0
local GravityDirection = -Vector3.yAxis

--============================================================
-- PRIVATE FUNCTIONS
--============================================================

-- ## Helper functions ## --

--[[
	Rotates a vector by the current gravity rotation (GravityStep * 90 degrees around Z).
]]
local function rotateToGravity(Vector: Vector3): Vector3
	local Result = Vector
	for _ = 1, GravityStep do
		Result = Vector3.new(-Result.Y, Result.X, Result.Z)
	end
	return Result
end

--[[
	Removes the part of a vector that points along Up
]]
local function flatten(Vector: Vector3, Up: Vector3): Vector3
	return Vector - Up * Vector:Dot(Up)
end

--[[
	Returns the movement direction in world space, respecting gravity.
]]
local function getMoveDirection(): Vector3
	local MoveVector: Vector3 = Controls:GetMoveVector()
	if MoveVector.Magnitude <= 0 then
		return Vector3.zero
	end

	-- Prepare vectors
	local Up = -GravityDirection
	local CameraCFrame = Camera.CFrame
	local Look = CameraCFrame.LookVector
	local CameraRight = CameraCFrame.RightVector
	local FlatCameraUp = flatten(CameraCFrame.UpVector, Up)

	-- Calculate right and forward
	local Forward = flatten(Look, Up) - FlatCameraUp * Look:Dot(Up)
	local Right = flatten(CameraRight, Up) - FlatCameraUp * CameraRight:Dot(Up)
	if Forward.Magnitude < 1e-4 or Right.Magnitude < 1e-4 then
		return Vector3.zero
	end

	-- Normalize and return
	local Direction = Right.Unit * MoveVector.X + Forward.Unit * -MoveVector.Z
	if Direction.Magnitude > 1 then
		Direction = Direction.Unit
	end
	return Direction
end

--[[
	Raycasts to check if the ball is grounded, uses ball radius and extra height
]]--
local function isBallGrounded(): RaycastResult?
	assert(CurrentBall)
	assert(CurrentRaycastParams)
	local Radius = CurrentBall.Size.X / 2
	local CastRadius = Radius * 0.9
	local CastDistance = (Radius - CastRadius) + BALL_GROUND_CHECK_DISTANCE
	return workspace:Spherecast(CurrentBall.Position, CastRadius, GravityDirection * CastDistance, CurrentRaycastParams)
end

--[[
	Updates the ball's gravity force to match the current gravity direction and step
]]
local function updateGravityForce()
	local Ball = CurrentBall
	local GravityForce = CurrentGravityForce
	if not Ball or not GravityForce then
		return
	end

	if GravityStep == 0 then
		GravityForce.Force = Vector3.zero
	else
		GravityForce.Force = (GravityDirection + Vector3.yAxis) * workspace.Gravity * Ball.AssemblyMass
	end
end

-- ## Ball Controllers ## --

--[[
	Handles ball gravity action, checks if enough time has passed, then updates variables
]]--
local function onBallGravity(_ActionName: string, InputState: Enum.UserInputState, _InputObject: InputObject): Enum.ContextActionResult?
	if InputState ~= Enum.UserInputState.Begin or not CurrentBall then
		return Enum.ContextActionResult.Sink
	end

	-- Validate gravity
	local TimeNow = os.clock()
	if TimeNow - LastGravityTime < BALL_GRAVITY_COOLDOWN then
		return Enum.ContextActionResult.Sink
	end

	-- Update variables
	LastGravityTime = TimeNow
	GravityStep = (GravityStep + 1) % 4
	
	GravityDirection = rotateToGravity(-Vector3.yAxis)
	updateGravityForce()

	return Enum.ContextActionResult.Sink
end

--[[
	Handles ball dash action, checks if enough time has passed,
	then updates variables
]]--
local function onBallDash(_ActionName: string, InputState: Enum.UserInputState, _InputObject: InputObject): Enum.ContextActionResult?
	if InputState ~= Enum.UserInputState.Begin or not CurrentBall or not CurrentHumanoid then
		return Enum.ContextActionResult.Sink
	end
	assert(CurrentBall)

	-- Validate dash
	local TimeNow = os.clock()
	if TimeNow - LastDashTime < BALL_DASH_COOLDOWN then
		return Enum.ContextActionResult.Sink
	end

	local Direction = getMoveDirection()
	if Direction.Magnitude <= 0 then
		return Enum.ContextActionResult.Sink
	end

	-- Update variables
	LastDashTime = TimeNow
	IsBallDashing = true
	CurrentBall.AssemblyLinearVelocity = Direction.Unit * BALL_DASH_POWER

	return Enum.ContextActionResult.Sink
end

--[[
	Handles ball jump action, checks if ball is grounded and if enough time has passed,
	then updates variables
]]--
local function onBallJump(_ActionName: string, InputState: Enum.UserInputState, _InputObject: InputObject): Enum.ContextActionResult?
	if InputState ~= Enum.UserInputState.Begin or not CurrentBall then
		return Enum.ContextActionResult.Sink
	end
	assert(CurrentBall)

	-- Validate jump
	local TimeNow = os.clock()
	if TimeNow - LastJumpTime < BALL_JUMP_COOLDOWN then
		return Enum.ContextActionResult.Sink
	end

	if not isBallGrounded() then
		return Enum.ContextActionResult.Sink
	end

	-- Update variables
	LastJumpTime = TimeNow
	CurrentBall.AssemblyLinearVelocity += -GravityDirection * BALL_JUMP_POWER

	return Enum.ContextActionResult.Sink
end

--[[
	Handles ball movements, runs every frame and calculates new velocity based on
	current input. Gravity itself is handled by the VectorForce.
]]--
local function onPreSimulation(DeltaTime: number)
	local Ball = CurrentBall
	local Humanoid = CurrentHumanoid
	if not Ball or not Humanoid or not CurrentRaycastParams then
		return
	end

	updateGravityForce()

	-- Handle dashing
	if IsBallDashing then
		if os.clock() - LastDashTime > BALL_DASH_LENGTH then
			IsBallDashing = false
		end
		return
	end

	-- Prepare variables
	local Up = -GravityDirection
	local Direction = getMoveDirection()

	local AngularVelocity = Ball.AssemblyAngularVelocity
	local LinearVelocity = Ball.AssemblyLinearVelocity
	local BallRadius = Ball.Size.X / 2
	local IsBallGrounded = isBallGrounded() ~= nil

	-- Split velocity
	local VerticalVelocity = Up * LinearVelocity:Dot(Up)
	local HorizontalVelocity = LinearVelocity - VerticalVelocity

	if Direction.Magnitude > 0 then
		-- Calculate angular velocity
		local RotationAxis = Up:Cross(Direction)
		local AccelerationStrength = BALL_ACCELERATION
		if AngularVelocity.Magnitude > 1e-3 and RotationAxis.Magnitude > 1e-3 then
			local Alignment = AngularVelocity.Unit:Dot(RotationAxis.Unit)
			if Alignment < 0 then
				AccelerationStrength += -Alignment * (BALL_BREAKING - BALL_ACCELERATION)
			end
		end

		AngularVelocity += RotationAxis * (AccelerationStrength / BallRadius) * DeltaTime

		-- Calculate linear velocity
		local SteeringStrength = if IsBallGrounded then BALL_GROUND_STEERING else BALL_AIR_STEERING
		HorizontalVelocity += Direction * SteeringStrength * DeltaTime

		-- Cap horizontal velocity
		if HorizontalVelocity.Magnitude > BALL_MAX_SPEED then
			HorizontalVelocity = HorizontalVelocity.Unit * BALL_MAX_SPEED
		end
	else
		-- Apply breaking
		local AngularVelocityMagnitude = AngularVelocity.Magnitude
		if AngularVelocityMagnitude > 0 then
			local BreakingPower = math.min((BALL_BREAKING / BallRadius) * DeltaTime, AngularVelocityMagnitude)
			AngularVelocity -= AngularVelocity.Unit * BreakingPower
		end

		local HorizontalSpeed = HorizontalVelocity.Magnitude
		if HorizontalSpeed > 0 then
			local BreakingPower = math.min(BALL_BREAKING * DeltaTime, HorizontalSpeed)
			HorizontalVelocity -= HorizontalVelocity.Unit * BreakingPower
		end
	end

	LinearVelocity = HorizontalVelocity + VerticalVelocity

	-- Cap rotation speed
	local MaxRotationSpeed = BALL_MAX_SPEED / BallRadius
	if AngularVelocity.Magnitude > MaxRotationSpeed then
		AngularVelocity = AngularVelocity.Unit * MaxRotationSpeed
	end

	-- Apply velocity
	Ball.AssemblyLinearVelocity = LinearVelocity
	Ball.AssemblyAngularVelocity = AngularVelocity
end

-- ## Setups ## --

--[[
	Resets camera and cleans up variables, actions
]]--
local function stopBallController()
	-- Reset humanoid and camera
	if CurrentHumanoid then
		CurrentHumanoid.WalkSpeed = 16
		Camera.CameraSubject = CurrentHumanoid
	end

	-- Clear connections
	if CurrentBallDestroyedConnection then
		CurrentBallDestroyedConnection:Disconnect()
		CurrentBallDestroyedConnection = nil
	end
	if CurrentHumanoidDiedConnection then
		CurrentHumanoidDiedConnection:Disconnect()
		CurrentHumanoidDiedConnection = nil
	end
	if CurrentCharacterDestroyedConnection then
		CurrentCharacterDestroyedConnection:Disconnect()
		CurrentCharacterDestroyedConnection = nil
	end

	-- Remove gravity force
	if CurrentGravityForce then
		CurrentGravityForce:Destroy()
		CurrentGravityForce = nil
	end
	if CurrentGravityAttachment then
		CurrentGravityAttachment:Destroy()
		CurrentGravityAttachment = nil
	end

	-- Unbind actions
	ContextActionService:UnbindAction(BALL_JUMP_ACTION)
	ContextActionService:UnbindAction(BALL_DASH_ACTION)
	ContextActionService:UnbindAction(BALL_GRAVITY_ACTION)

	-- Reset variables
	CurrentBall = nil
	CurrentCharacter = nil
	CurrentHumanoid = nil
	CurrentRaycastParams = nil
	IsBallDashing = false
	GravityStep = 0
	GravityDirection = -Vector3.yAxis
end

--[[
	Sets camera subject to ball, updates current ball variable and binds actions
]]--
local function setUpBall(Ball: Part)
	-- Update variables
	Camera.CameraSubject = Ball
	CurrentBall = Ball

	-- Setup raycast params
	local FilterInstances: { Instance } = { Ball }
	if CurrentCharacter then
		table.insert(FilterInstances, CurrentCharacter)
	end
	CurrentRaycastParams = RaycastParams.new()
	CurrentRaycastParams.FilterDescendantsInstances = FilterInstances
	CurrentRaycastParams.FilterType = Enum.RaycastFilterType.Exclude

	-- Create gravity force
	local GravityAttachment = Instance.new("Attachment")
	GravityAttachment.Name = "BallGravityAttachment"
	GravityAttachment.Parent = Ball

	local GravityForce = Instance.new("VectorForce")
	GravityForce.Name = "BallGravityForce"
	GravityForce.Attachment0 = GravityAttachment
	GravityForce.RelativeTo = Enum.ActuatorRelativeTo.World
	GravityForce.ApplyAtCenterOfMass = true
	GravityForce.Force = Vector3.zero
	GravityForce.Parent = Ball

	CurrentGravityAttachment = GravityAttachment
	CurrentGravityForce = GravityForce

	-- Bind Actions
	ContextActionService:BindAction(BALL_JUMP_ACTION, onBallJump, true, Enum.KeyCode.Space)
	ContextActionService:BindAction(BALL_DASH_ACTION, onBallDash, true, Enum.KeyCode.F)
	ContextActionService:BindAction(BALL_GRAVITY_ACTION, onBallGravity, true, Enum.KeyCode.G)
end

--============================================================
-- PUBLIC FUNCTIONS
--============================================================

--[[
	Sets up ball for a local player, and start controlling it.
	If player has valid character and humanoid
]]--
function BallController.SetPlayerBall(Ball: Part?)
	-- Check if ball was passed
	if not Ball then
		stopBallController()
		return
	end

	local Character = Player.Character
	if not Character then
		return
	end

	local Humanoid = Character:FindFirstChildOfClass("Humanoid")
	if not Humanoid then
		return
	end

	-- Clear old ball
	if CurrentBall then
		stopBallController()
	end

	-- Set humanoid walkspeed
	Humanoid.WalkSpeed = 0

	-- Update variables
	CurrentCharacter = Character
	CurrentHumanoid = Humanoid

	-- Setup ball
	setUpBall(Ball)
	assert(CurrentBall)

	-- Connect on ball destroy
	CurrentBallDestroyedConnection = CurrentBall.Destroying:Connect(stopBallController)
	CurrentCharacterDestroyedConnection = Character.Destroying:Connect(stopBallController)
	CurrentHumanoidDiedConnection = Humanoid.Died:Connect(stopBallController)
end

--============================================================
-- MAIN
--============================================================
RunService.PreSimulation:Connect(onPreSimulation)

return BallController
