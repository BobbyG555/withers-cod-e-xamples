
--[[
    Blob Food System
    Server sided food spawning, collection, rewards and player progression
]]

local Players = game:GetService("Players")
local TweenService = game:GetService("TweenService")
local CollectionService = game:GetService("CollectionService")

local RandomGenerator = Random.new()

-- Arena configuration
local Arena: BasePart = workspace:WaitForChild("BlobArena") :: BasePart

local CONFIG = {
    MaxFood = 150,
    StartingFood = 80,
    RespawnInterval = 0.3,
    SpawnBatchDelay = 0.01,
    ArenaPadding = 5,
    SpawnHeight = 1.5,

    StartingMass = 10,
    DeathLoss = 0.25,

    GoldenChance = 2,
    GoldenWorth = 25,
    GoldenSize = 1.8,
    GoldenColor = Color3.fromRGB(255, 190, 0),

    AppearDuration = 0.25,
    DisappearDuration = 0.15,
}

-- Food storage
local FoodFolder = Instance.new("Folder")
FoodFolder.Name = "BlobFood"
FoodFolder.Parent = workspace

-- Food definitions
type FoodInfo = {
    Worth: number,
    Size: number,
    Color: Color3,
    Chance: number,
}

type FoodData = {
    Worth: number,
    Collected: boolean,
    Golden: boolean,
}

local FoodTypes: {FoodInfo} = {
    {
        Worth = 1,
        Size = 0.7,
        Color = Color3.fromRGB(255, 220, 70),
        Chance = 55,
    },

    {
        Worth = 3,
        Size = 1,
        Color = Color3.fromRGB(70, 255, 120),
        Chance = 30,
    },

    {
        Worth = 5,
        Size = 1.3,
        Color = Color3.fromRGB(255, 80, 180),
        Chance = 15,
    },
}

-- Runtime data
local FoodDataByPart: {[BasePart]: FoodData} = {}
local ActiveFoodCount = 0
local ConfiguredPlayers: {[Player]: boolean} = {}

-- Arena validation
local function IsArenaAvailable(): boolean
    return Arena.Parent ~= nil
        and Arena:IsDescendantOf(workspace)
end

-- Random position generation
local function GetRandomPosition(): Vector3
    local ArenaSize = Arena.Size

    local HalfX = math.max(
        0,
        ArenaSize.X / 2 - CONFIG.ArenaPadding
    )

    local HalfZ = math.max(
        0,
        ArenaSize.Z / 2 - CONFIG.ArenaPadding
    )

    local LocalPosition = Vector3.new(
        RandomGenerator:NextNumber(-HalfX, HalfX),
        ArenaSize.Y / 2 + CONFIG.SpawnHeight,
        RandomGenerator:NextNumber(-HalfZ, HalfZ)
    )

    return Arena.CFrame:PointToWorldSpace(LocalPosition)
end

-- Weighted food selection
local function SelectFoodType(): FoodInfo
    local TotalChance = 0

    for _, Info in ipairs(FoodTypes) do
        TotalChance += Info.Chance
    end

    local Roll = RandomGenerator:NextNumber(0, TotalChance)
    local CurrentChance = 0

    for _, Info in ipairs(FoodTypes) do
        CurrentChance += Info.Chance

        if Roll <= CurrentChance then
            return Info
        end
    end

    return FoodTypes[#FoodTypes]
end

-- Player validation
local function GetPlayerFromHit(Hit: BasePart): Player?
    local Character = Hit:FindFirstAncestorOfClass("Model")

    if not Character then
        return nil
    end

    local Player = Players:GetPlayerFromCharacter(Character)

    if not Player then
        return nil
    end

    local Humanoid = Character:FindFirstChildOfClass("Humanoid")

    if not Humanoid or Humanoid.Health <= 0 then
        return nil
    end

    if not Character:FindFirstChild("BlobBody") then
        return nil
    end

    return Player
end

-- Player mass management
local function AddMass(Player: Player, Amount: number)
    local CurrentMass = Player:GetAttribute("Mass")

    if typeof(CurrentMass) ~= "number" then
        CurrentMass = CONFIG.StartingMass
    end

    Player:SetAttribute("Mass", CurrentMass + Amount)
end

-- Collection statistics
local function AddFoodStat(Player: Player)
    local CurrentFood = Player:GetAttribute("FoodEaten")

    if typeof(CurrentFood) ~= "number" then
        CurrentFood = 0
    end

    Player:SetAttribute("FoodEaten", CurrentFood + 1)
end

-- Food appearance animation
local function AnimateFoodAppearance(
    Food: BasePart,
    TargetSize: number
)
    local Tween = TweenService:Create(
        Food,
        TweenInfo.new(
            CONFIG.AppearDuration,
            Enum.EasingStyle.Back,
            Enum.EasingDirection.Out
        ),
        {
            Size = Vector3.one * TargetSize,
        }
    )

    Tween:Play()
end

-- Golden food effects
local function AddGoldenEffects(Food: BasePart)
    local Light = Instance.new("PointLight")
    Light.Color = CONFIG.GoldenColor
    Light.Brightness = 2
    Light.Range = 12
    Light.Parent = Food

    local Particles = Instance.new("ParticleEmitter")
    Particles.Rate = 8
    Particles.Lifetime = NumberRange.new(0.4, 0.8)
    Particles.Speed = NumberRange.new(1, 3)
    Particles.SpreadAngle = Vector2.new(180, 180)
    Particles.Color = ColorSequence.new(CONFIG.GoldenColor)
    Particles.Parent = Food

    task.spawn(function()
        while Food.Parent and FoodDataByPart[Food] do
            local Increase = TweenService:Create(
                Light,
                TweenInfo.new(0.5),
                {Brightness = 4}
            )

            Increase:Play()
            Increase.Completed:Wait()

            if not Food.Parent or not FoodDataByPart[Food] then
                break
            end

            local Decrease = TweenService:Create(
                Light,
                TweenInfo.new(0.5),
                {Brightness = 1}
            )

            Decrease:Play()
            Decrease.Completed:Wait()
        end
    end)
end

-- Food removal animation
local function RemoveFood(Food: BasePart)
    if not Food.Parent then
        return
    end

    Food.CanTouch = false
    Food.CanQuery = false

    local Tween = TweenService:Create(
        Food,
        TweenInfo.new(
            CONFIG.DisappearDuration,
            Enum.EasingStyle.Quad,
            Enum.EasingDirection.In
        ),
        {
            Size = Vector3.new(0.1, 0.1, 0.1),
            Transparency = 1,
        }
    )

    Tween:Play()
    Tween.Completed:Wait()

    if Food.Parent then
        Food:Destroy()
    end
end

-- Food collection handler
local function CollectFood(
    Food: BasePart,
    Hit: BasePart
)
    local Data = FoodDataByPart[Food]

    if not Data or Data.Collected then
        return
    end

    local Player = GetPlayerFromHit(Hit)

    if not Player then
        return
    end

    -- Lock collection before applying rewards
    Data.Collected = true
    Food.CanTouch = false

    AddMass(Player, Data.Worth)
    AddFoodStat(Player)

    task.spawn(RemoveFood, Food)
end

-- Food touch connection
local function ConnectFood(Food: BasePart)
    Food.Touched:Connect(function(Hit: BasePart)
        if not Food.Parent then
            return
        end

        CollectFood(Food, Hit)
    end)
end

-- Food instance creation
local function CreateFoodPart(
    Position: Vector3,
    Size: number,
    Color: Color3,
    IsGolden: boolean
): Part

    local Food = Instance.new("Part")

    Food.Name = IsGolden and "GoldenFood" or "Food"
    Food.Shape = Enum.PartType.Ball
    Food.Size = Vector3.new(0.1, 0.1, 0.1)
    Food.CFrame = CFrame.new(Position)

    Food.Anchored = true
    Food.CanCollide = false
    Food.CanTouch = true
    Food.CanQuery = true
    Food.CastShadow = false

    Food.Material = Enum.Material.Neon
    Food.Color = Color

    CollectionService:AddTag(Food, "BlobFood")

    return Food
end

-- Main food spawning function
local function SpawnFood(): boolean
    if not IsArenaAvailable() then
        return false
    end

    if ActiveFoodCount >= CONFIG.MaxFood then
        return false
    end

    local Info = SelectFoodType()
    local IsGolden = RandomGenerator:NextInteger(1, 100)
        <= CONFIG.GoldenChance

    local Worth = Info.Worth
    local Size = Info.Size
    local Color = Info.Color

    if IsGolden then
        Worth = CONFIG.GoldenWorth
        Size = CONFIG.GoldenSize
        Color = CONFIG.GoldenColor
    end

    local Position = GetRandomPosition()

    local Food = CreateFoodPart(
        Position,
        Size,
        Color,
        IsGolden
    )

    -- Register food data before enabling the touch connection
    FoodDataByPart[Food] = {
        Worth = Worth,
        Collected = false,
        Golden = IsGolden,
    }

    ConnectFood(Food)

    Food.Parent = FoodFolder
    ActiveFoodCount += 1

    AnimateFoodAppearance(Food, Size)

    if IsGolden then
        AddGoldenEffects(Food)
    end

    return true
end

-- Food cleanup and active count tracking
FoodFolder.ChildRemoved:Connect(function(Child: Instance)
    if not Child:IsA("BasePart") then
        return
    end

    if FoodDataByPart[Child] then
        FoodDataByPart[Child] = nil
        ActiveFoodCount = math.max(0, ActiveFoodCount - 1)
    end
end)

-- Leaderstats configuration
local function SetupLeaderstats(Player: Player)
    Player:SetAttribute("Mass", CONFIG.StartingMass)
    Player:SetAttribute("FoodEaten", 0)

    local Leaderstats = Instance.new("Folder")
    Leaderstats.Name = "leaderstats"
    Leaderstats.Parent = Player

    local Mass = Instance.new("IntValue")
    Mass.Name = "Mass"
    Mass.Value = CONFIG.StartingMass
    Mass.Parent = Leaderstats

    Player:GetAttributeChangedSignal("Mass"):Connect(function()
        local CurrentMass = Player:GetAttribute("Mass")

        if typeof(CurrentMass) == "number" then
            Mass.Value = math.floor(CurrentMass)
        end
    end)
end

-- Death penalty handling
local function HandleDeath(Player: Player)
    local CurrentMass = Player:GetAttribute("Mass")

    if typeof(CurrentMass) ~= "number" then
        return
    end

    if CurrentMass <= CONFIG.StartingMass then
        return
    end

    local LostMass = math.floor(
        CurrentMass * CONFIG.DeathLoss
    )

    local RemainingMass = math.max(
        CONFIG.StartingMass,
        CurrentMass - LostMass
    )

    Player:SetAttribute("Mass", RemainingMass)
end

-- Character event configuration
local function SetupCharacter(
    Player: Player,
    Character: Model
)
    local Humanoid = Character:WaitForChild("Humanoid")

    if not Humanoid:IsA("Humanoid") then
        return
    end

    Humanoid.Died:Connect(function()
        HandleDeath(Player)
    end)
end

-- Player initialization
local function SetupPlayer(Player: Player)
    if ConfiguredPlayers[Player] then
        return
    end

    ConfiguredPlayers[Player] = true

    SetupLeaderstats(Player)

    Player.CharacterAdded:Connect(function(Character)
        SetupCharacter(Player, Character)
    end)

    if Player.Character then
        task.spawn(
            SetupCharacter,
            Player,
            Player.Character
        )
    end
end

-- Player removal cleanup
Players.PlayerRemoving:Connect(function(Player: Player)
    ConfiguredPlayers[Player] = nil
end)

-- Register incoming players
Players.PlayerAdded:Connect(SetupPlayer)

-- Register existing players
for _, Player in ipairs(Players:GetPlayers()) do
    SetupPlayer(Player)
end

-- Initial food generation
local function SpawnStartingFood()
    for Index = 1, CONFIG.StartingFood do
        if not IsArenaAvailable() then
            break
        end

        if ActiveFoodCount >= CONFIG.MaxFood then
            break
        end

        SpawnFood()
        task.wait(CONFIG.SpawnBatchDelay)
    end
end

-- Continuous food regeneration
local function StartFoodRespawn()
    task.spawn(function()
        while IsArenaAvailable() do
            task.wait(CONFIG.RespawnInterval)

            local MissingFood = CONFIG.MaxFood - ActiveFoodCount

            if MissingFood > 0 then
                SpawnFood()
            end
        end
    end)
end

-- Arena monitoring and cleanup
local function StartArenaMonitoring()
    task.spawn(function()
        while task.wait(5) do
            if not IsArenaAvailable() then
                FoodFolder:ClearAllChildren()
                break
            end
        end
    end)
end

-- System initialization
local function Initialize()
    if not IsArenaAvailable() then
        warn("BlobArena is unavailable. Food system stopped.")
        return
    end

    SpawnStartingFood()

    StartFoodRespawn()
    StartArenaMonitoring()
end

Initialize()
