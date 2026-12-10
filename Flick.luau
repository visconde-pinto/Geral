-- [[ flick ]]

-- configuration
local Config = {
  FollowTimeMs = 500,
  RotationSpeed = 1800,
  RightMargin = 12,
  MaxDistance = 500,
  VisibleOnly = false,
  FlickSize = 65,
}

-- services
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")
local player = Players.LocalPlayer

assert(player, "Flick precisa executar no cliente.")

local guiParent = player:WaitForChild("PlayerGui")
local guiName = "MM2StandaloneFlick"
local renderName = "MM2StandaloneFlickCamera"
local verifyRenderName = renderName .. "Verify"

-- state
local previous = guiParent:FindFirstChild(guiName)

if previous then
  local shutdown = previous:FindFirstChild("Shutdown")

  if shutdown and shutdown:IsA("BindableEvent") then
    shutdown:Fire()
  end

  previous:Destroy()
end

-- Persist preferences locally across executions and game sessions.
local HttpService = game:GetService("HttpService")
local configPath = "ChorusFlicker_" .. tostring(player.UserId) .. ".json"
local environment = type(getgenv) == "function" and getgenv() or _G
local memoryKey = "ChorusFlickerPreferences_" .. tostring(player.UserId)
local preferences = {}
local saveGeneration = 0
local saveWarningShown = false
local limits = {
  FollowTimeMs = { 50, 5000 },
  RotationSpeed = { 90, 7200 },
  RightMargin = { 0, 1000 },
  MaxDistance = { 0, 1000000 },
  FlickSize = { 40, 75 },
}

local function finiteNumber(value)
  return type(value) == "number" and value == value and math.abs(value) < math.huge
end

local function validPosition(value)
  return type(value) == "table" and #value == 4
    and finiteNumber(value[1]) and finiteNumber(value[2])
    and finiteNumber(value[3]) and finiteNumber(value[4])
end

local function savePreferences(immediate)
  preferences.Config = table.clone(Config)
  environment[memoryKey] = preferences
  saveGeneration += 1
  local generation = saveGeneration
  local function write()
    if generation ~= saveGeneration then return end
    local ok, problem = pcall(function()
      assert(type(writefile) == "function", "writefile indisponível")
      writefile(configPath, HttpService:JSONEncode(preferences))
    end)
    if not ok and not saveWarningShown then
      saveWarningShown = true
      warn("[Chorus Flicker] Configurações mantidas nesta sessão. Falha ao salvar em disco: " .. tostring(problem))
    end
  end
  if immediate then write() else task.delay(0.3, write) end
end

local loaded = environment[memoryKey]
if type(readfile) == "function" then
  local ok, data = pcall(function()
    return HttpService:JSONDecode(readfile(configPath))
  end)
  if ok and type(data) == "table" then loaded = data end
end
if type(loaded) == "table" then
  local savedConfig = loaded.Config
  if type(savedConfig) == "table" then
    for key, default in pairs(Config) do
      local value = savedConfig[key]
      if type(default) == "boolean" and type(value) == "boolean" then
        Config[key] = value
      elseif limits[key] and finiteNumber(value) then
        Config[key] = math.clamp(value, limits[key][1], limits[key][2])
      end
    end
  end
  for _, key in ipairs({ "ButtonPosition", "SettingsPosition", "PanelPosition" }) do
    if validPosition(loaded[key]) then preferences[key] = table.clone(loaded[key]) end
  end
end

local function restorePosition(key, fallback)
  local position = preferences[key]
  if not validPosition(position) then return fallback end
  return UDim2.new(position[1], position[2], position[3], position[4])
end

local function storePosition(key, position)
  preferences[key] = { position.X.Scale, position.X.Offset, position.Y.Scale, position.Y.Offset }
end

local connections = {}
local destroyed = false
local exiting = false
local menuOpen = false
local menuGeneration = 0
local tweens = {}
local nativeInput, originalRotation, rotationHook = nil, nil, nil
local pendingRotation = Vector2.zero
local inputConsumed = false
local session = nil
local roleData, roleDataAt = nil, 0
local roleThread = nil

local colors = {
  Background = Color3.fromRGB(24, 24, 27),
  Surface = Color3.fromRGB(40, 40, 44),
  Accent = Color3.fromRGB(105, 130, 235),
  White = Color3.fromRGB(255, 255, 255),
  Gray = Color3.fromRGB(160, 160, 168),
  Error = Color3.fromRGB(235, 130, 105),
}

-- helpers
local function connect(signal, callback)
  local connection = signal:Connect(callback)
  table.insert(connections, connection)
  return connection
end

local function create(className, properties, parent)
  local object = Instance.new(className)

  for key, value in pairs(properties) do
    object[key] = value
  end

  object.Parent = parent
  return object
end

local function round(object, radius)
  create("UICorner", {
    CornerRadius = UDim.new(0, radius),
  }, object)
end

local function animate(object, goals, duration, style)
  local slots = tweens[object]

  if not slots then
    slots = {}
    tweens[object] = slots
  end

  for property in pairs(goals) do
    local old = slots[property]

    if old then
      old:Cancel()
    end
  end

  local tween = TweenService:Create(
    object,
    TweenInfo.new(
      duration or 0.18,
      style or Enum.EasingStyle.Quart,
      Enum.EasingDirection.Out
    ),
    goals
  )

  for property in pairs(goals) do
    slots[property] = tween
  end

  tween:Play()
  return tween
end

-- ui library
local UI = {
  Colors = colors,
  Spacing = 12,
  Radius = 6,
  Width = 210,
}

function UI.label(parent, properties)
  local defaults = {
    BackgroundTransparency = 1,
    TextColor3 = colors.Gray,
    Font = Enum.Font.Gotham,
    TextSize = 11,
    TextXAlignment = Enum.TextXAlignment.Left,
  }

  for key, value in pairs(properties) do
    defaults[key] = value
  end

  return create("TextLabel", defaults, parent)
end

function UI.button(parent, properties, options)
  options = options or {}
  local defaults = {
    BackgroundColor3 = colors.Surface,
    BorderSizePixel = 0,
    TextColor3 = colors.Gray,
    TextSize = 10,
    Font = Enum.Font.GothamMedium,
    AutoButtonColor = false,
  }

  for key, value in pairs(properties) do
    defaults[key] = value
  end

  local object = create("TextButton", defaults, parent)
  round(object, options.Radius or UI.Radius)

  local scale = create("UIScale", { Scale = 1 }, object)
  local active = options.Active == true
  local hovering, pressing = false, false
  local inactiveBackground = options.Background or colors.Surface
  local inactiveText = options.TextColor or colors.Gray

  local function refresh(duration)
    if destroyed or exiting then
      return
    end

    local base = active and colors.Accent or inactiveBackground

    animate(scale, {
      Scale = pressing and 0.94 or (hovering and 1.035 or 1),
    }, pressing and 0.09 or 0.2, Enum.EasingStyle.Quint)

    animate(object, {
      BackgroundColor3 = base:Lerp(
        colors.White,
        pressing and 0.12 or (hovering and 0.06 or 0)
      ),
      TextColor3 = active and colors.White or inactiveText,
    }, duration or 0.16)
  end

  local control = { Object = object, Scale = scale }

  function control:SetActive(value)
    active = value == true
    refresh(0.18)
  end

  connect(object.MouseEnter, function()
    hovering = true
    refresh()
  end)

  connect(object.MouseLeave, function()
    hovering, pressing = false, false
    refresh()
  end)

  connect(object.InputBegan, function(input)
    if input.UserInputType == Enum.UserInputType.MouseButton1
      or input.UserInputType == Enum.UserInputType.Touch
    then
      pressing = true
      refresh()
    end
  end)

  connect(object.InputEnded, function(input)
    if input.UserInputType == Enum.UserInputType.MouseButton1
      or input.UserInputType == Enum.UserInputType.Touch
    then
      pressing = false
      refresh()
    end
  end)

  connect(object.Activated, function()
    if not destroyed and not exiting then
      pressing = false
      refresh()
    end
  end)

  refresh(0)
  return control
end

function UI.field(parent, label, y, key, minimum, maximum)
  UI.label(parent, {
    Position = UDim2.fromOffset(12, y),
    Size = UDim2.fromOffset(112, 29),
    Text = label,
  })

  local box = create("TextBox", {
    Position = UDim2.fromOffset(128, y),
    Size = UDim2.fromOffset(70, 29),
    BackgroundColor3 = colors.Surface,
    BorderSizePixel = 0,
    Text = tostring(Config[key]),
    TextColor3 = colors.White,
    Font = Enum.Font.GothamMedium,
    TextSize = 12,
    ClearTextOnFocus = false,
  }, parent)

  round(box, UI.Radius)

  local outline = create("UIStroke", {
    Color = colors.Accent,
    Thickness = 1.2,
    Transparency = 1,
  }, box)

  connect(box.Focused, function()
    outline.Color = colors.Accent
    animate(outline, { Transparency = 0.15 }, 0.18)
    animate(box, {
      BackgroundColor3 = colors.Surface:Lerp(colors.Accent, 0.12),
    }, 0.18)
  end)

  connect(box.FocusLost, function()
    local value = tonumber((box.Text:gsub(",", ".")))
    local valid = value and value == value and math.abs(value) < math.huge

    if valid then
      Config[key] = math.clamp(math.floor(value + 0.5), minimum, maximum)
      savePreferences()
    end

    box.Text = tostring(Config[key])
    outline.Color = valid and value >= minimum and value <= maximum
      and colors.Accent or colors.Error
    outline.Transparency = 0.1
    animate(outline, { Transparency = 1 }, 0.45)
    animate(box, { BackgroundColor3 = colors.Surface }, 0.2)
  end)

  return box
end

function UI.slider(parent, label, y, minimum, maximum, initial, callback)
  local title = UI.label(parent, {
    Position = UDim2.fromOffset(12, y),
    Size = UDim2.fromOffset(186, 18),
    Text = label,
  })

  local track = create("TextButton", {
    Position = UDim2.fromOffset(12, y + 22),
    Size = UDim2.fromOffset(186, 18),
    BackgroundTransparency = 1,
    BorderSizePixel = 0,
    Text = "",
    AutoButtonColor = false,
  }, parent)

  local rail = create("Frame", {
    AnchorPoint = Vector2.new(0, 0.5),
    Position = UDim2.fromScale(0, 0.5),
    Size = UDim2.new(1, 0, 0, 6),
    BackgroundColor3 = colors.Surface,
    BorderSizePixel = 0,
  }, track)
  round(rail, 3)

  local fill = create("Frame", {
    Size = UDim2.fromScale(0, 1),
    BackgroundColor3 = colors.Accent,
    BorderSizePixel = 0,
  }, rail)
  round(fill, 3)

  local knob = create("Frame", {
    AnchorPoint = Vector2.new(0.5, 0.5),
    Position = UDim2.fromScale(0, 0.5),
    Size = UDim2.fromOffset(14, 14),
    BackgroundColor3 = colors.White,
    BorderSizePixel = 0,
  }, rail)
  round(knob, 7)

  local value = initial
  local draggingInput = nil
  local control = {}

  function control:SetValue(newValue)
    value = math.clamp(math.floor(newValue + 0.5), minimum, maximum)
    local fraction = (value - minimum) / (maximum - minimum)
    fill.Size = UDim2.fromScale(fraction, 1)
    knob.Position = UDim2.fromScale(fraction, 0.5)
    title.Text = label .. ": " .. tostring(value)
    callback(value)
  end

  local function update(input)
    if track.AbsoluteSize.X > 0 then
      local fraction = math.clamp(
        (input.Position.X - track.AbsolutePosition.X) / track.AbsoluteSize.X,
        0,
        1
      )
      control:SetValue(minimum + fraction * (maximum - minimum))
    end
  end

  connect(track.InputBegan, function(input)
    if input.UserInputType == Enum.UserInputType.MouseButton1
      or input.UserInputType == Enum.UserInputType.Touch
    then
      draggingInput = input
      update(input)
    end
  end)

  connect(UserInputService.InputChanged, function(input)
    if draggingInput and (
      input == draggingInput
      or (draggingInput.UserInputType == Enum.UserInputType.MouseButton1
        and input.UserInputType == Enum.UserInputType.MouseMovement)
    ) then
      update(input)
    end
  end)

  connect(UserInputService.InputEnded, function(input)
    if input == draggingInput then
      draggingInput = nil
    end
  end)

  control:SetValue(initial)
  return control
end

local function aliveCharacter(target)
  if not target or target.Parent ~= Players then
    return nil
  end

  local character = target.Character
  local humanoid = character and character:FindFirstChildOfClass("Humanoid")
  local root = character and character:FindFirstChild("HumanoidRootPart")

  if not character
    or not character:IsDescendantOf(Workspace)
    or not humanoid
    or humanoid.Health <= 0
    or not root
    or not root:IsA("BasePart")
  then
    return nil
  end

  return character, root
end

local function profileAlive(profile)
  return type(profile) == "table"
    and profile.Dead ~= true
    and profile.Killed ~= true
end

-- Role sources mirrored from Chorus ESP and MatchService.
local lastKnownRoles = setmetatable({}, { __mode = "k" })
local roleRevision = 0
local roundMap = nil

local function currentRoundMap()
  for _, map in ipairs(Workspace:GetChildren()) do
    if map:IsA("Model") and map:GetAttribute("MapID") ~= nil then
      return map
    end
  end
  return nil
end

local function normalizeRoleData(data)
  return data.PlayerData or data.Players or data
end

local function targetProfile(target)
  local map = currentRoundMap()
  if map ~= roundMap then
    table.clear(lastKnownRoles)
    roleData = nil
    roleDataAt = 0
    roundMap = map
  end

  if target:GetAttribute("Alive") == false or not aliveCharacter(target) then
    lastKnownRoles[target] = nil
    return nil
  end

  local data = roleData
  local profile
  if type(data) == "table" and os.clock() - roleDataAt <= 2 then
    data = normalizeRoleData(data)
    if type(data) == "table" then
      profile = data[target.Name] or data[target.UserId] or data[tostring(target.UserId)]
    end
  end

  if type(profile) == "table" then
    if profile.Dead == true or profile.Killed == true then
      lastKnownRoles[target] = nil
      return profile
    end
    local role = profile.Role or profile.role
    if type(role) == "string" then
      if map and target:GetAttribute("Alive") == true then
        lastKnownRoles[target] = { Role = role, Character = target.Character }
      end
      return { Role = string.lower(role) == "murderer" and "Murderer" or role }
    end
  end

  local known = lastKnownRoles[target]
  if map and target:GetAttribute("Alive") == true
    and known and known.Character == target.Character
  then
    return { Role = string.lower(known.Role) == "murderer" and "Murderer" or known.Role }
  end

  local character = target.Character
  local backpack = target:FindFirstChildOfClass("Backpack")
  local knife = (character and character:FindFirstChild("Knife"))
    or (backpack and backpack:FindFirstChild("Knife"))
  if knife and knife:IsA("Tool") then
    return { Role = "Murderer" }
  end
  return nil
end

local function withinRange(targetRoot)
  local _, localRoot = aliveCharacter(player)

  return localRoot
    and targetRoot
    and (localRoot.Position - targetRoot.Position).Magnitude <= Config.MaxDistance
end

local function isVisible(camera, character, part)
  local point, onScreen = camera:WorldToViewportPoint(part.Position)

  if not onScreen or point.Z <= 0 then
    return false
  end

  local params = RaycastParams.new()
  params.FilterType = Enum.RaycastFilterType.Exclude
  params.FilterDescendantsInstances = { player.Character, camera }

  local origin = camera.CFrame.Position
  local result = Workspace:Raycast(origin, part.Position - origin, params)

  return not result or result.Instance:IsDescendantOf(character)
end

local function findKiller()
  for _, target in ipairs(Players:GetPlayers()) do
    local profile = targetProfile(target)

    if target ~= player
      and profileAlive(profile)
      and profile.Role == "Murderer"
    then
      local character = aliveCharacter(target)

      if character then
        return target, character
      end
    end
  end

  return nil
end

-- gui
local gui = create("ScreenGui", {
  Name = guiName,
  ResetOnSpawn = false,
  IgnoreGuiInset = true,
  DisplayOrder = 100,
  ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
}, guiParent)

local shutdown = create("BindableEvent", {
  Name = "Shutdown",
}, gui)

local visualRoot = create("CanvasGroup", {
  Name = "Visuals",
  Size = UDim2.fromScale(1, 1),
  BackgroundTransparency = 1,
  GroupTransparency = 1,
}, gui)

local flickControl = UI.button(visualRoot, {
  Name = "Flick",
  AnchorPoint = Vector2.new(1, 0.5),
  Position = UDim2.new(1, -Config.RightMargin, 0.5, 0),
  Size = UDim2.fromOffset(Config.FlickSize, Config.FlickSize),
  BackgroundColor3 = colors.Background,
  BackgroundTransparency = 0.04,
  Text = "Flick",
  TextColor3 = colors.White,
  TextSize = 17,
  Font = Enum.Font.GothamBold,
}, { Radius = 15, Background = colors.Background, TextColor = colors.White })
local button = flickControl.Object

create("UIStroke", {
  Color = colors.Accent,
  Thickness = 1.5,
  Transparency = 0.25,
}, button)

local settingsControl = UI.button(visualRoot, {
  AnchorPoint = Vector2.new(1, 0),
  Position = UDim2.new(1, -Config.RightMargin, 0.5, 39),
  Size = UDim2.fromOffset(65, 24),
  Text = "Ajustes",
}, { Radius = 7 })
local settingsButton = settingsControl.Object

local panel = create("CanvasGroup", {
  AnchorPoint = Vector2.new(1, 0.5),
  Position = UDim2.new(1, -(Config.RightMargin + 75), 0.5, 0),
  Size = UDim2.fromOffset(UI.Width, 286),
  GroupTransparency = 1,
  BackgroundTransparency = 1,
  BorderSizePixel = 0,
  Visible = false,
}, visualRoot)

local panelSurface = create("Frame", {
  Size = UDim2.fromScale(1, 1),
  BackgroundColor3 = colors.Background,
  BorderSizePixel = 0,
}, panel)
round(panelSurface, 10)

create("UIStroke", {
  Color = colors.Accent,
  Transparency = 0.75,
  Thickness = 1,
}, panelSurface)

local panelScale = create("UIScale", { Scale = 0.975 }, panel)
button.Position = restorePosition("ButtonPosition", button.Position)
settingsButton.Position = restorePosition("SettingsPosition", settingsButton.Position)
local panelPosition = restorePosition("PanelPosition", panel.Position)

UI.label(panel, {
  Position = UDim2.fromOffset(12, 8),
  Size = UDim2.fromOffset(160, 24),
  Text = "Flick · Ajustes",
  TextColor3 = colors.White,
  Font = Enum.Font.GothamSemibold,
  TextSize = 13,
})

local close = UI.button(panel, {
  Position = UDim2.new(1, -32, 0, 8),
  Size = UDim2.fromOffset(24, 24),
  Text = "×",
  TextColor3 = colors.White,
  Font = Enum.Font.GothamBold,
  TextSize = 16,
}, { TextColor = colors.White }).Object

local function setMenu(open)
  if destroyed or exiting then
    return
  end

  menuOpen = open
  menuGeneration += 1
  local generation = menuGeneration

  if not open then
    for _, object in ipairs(panel:GetDescendants()) do
      if object:IsA("TextBox") and object:IsFocused() then
        object:ReleaseFocus()
      end
    end
  end

  local duration = open and 0.48 or 0.4
  panel.Visible = true
  settingsControl:SetActive(open)

  animate(panelScale, {
    Scale = open and 1 or 0.975,
  }, duration, Enum.EasingStyle.Sine)

  local destination = open
    and panelPosition
    or (panelPosition + UDim2.fromOffset(8, 0))

  local tween = animate(panel, {
    Position = destination,
    GroupTransparency = open and 0 or 1,
  }, duration, Enum.EasingStyle.Sine)

  if not open then
    tween.Completed:Once(function(state)
      if not destroyed
        and generation == menuGeneration
        and state == Enum.PlaybackState.Completed
      then
        panel.Visible = false
      end
    end)
  end
end

panel.Position = panelPosition + UDim2.fromOffset(8, 0)

UI.field(panel, "Tempo (ms)", 43, "FollowTimeMs", 50, 5000)
UI.field(panel, "Rotação (°/s)", 81, "RotationSpeed", 90, 7200)

local visibilityControl = UI.button(panel, {
  Position = UDim2.fromOffset(12, 120),
  Size = UDim2.fromOffset(186, 29),
  Text = "Somente visível: " .. (Config.VisibleOnly and "LIGADO" or "DESLIGADO"),
})
local visibilityButton = visibilityControl.Object
visibilityControl:SetActive(Config.VisibleOnly)

connect(visibilityButton.Activated, function()
  Config.VisibleOnly = not Config.VisibleOnly
  savePreferences()
  visibilityButton.Text = "Somente visível: "
    .. (Config.VisibleOnly and "LIGADO" or "DESLIGADO")
  visibilityControl:SetActive(Config.VisibleOnly)
end)

UI.slider(panel, "Tamanho do Flick", 156, 40, 75, Config.FlickSize, function(value)
  Config.FlickSize = value
  savePreferences()
  button.Size = UDim2.fromOffset(value, value)
end)

local status = UI.label(panel, {
  Position = UDim2.fromOffset(12, 204),
  Size = UDim2.fromOffset(186, 40),
  Text = "Pronto · tempo contado ao clicar",
  TextSize = 10,
  TextWrapped = true,
  TextXAlignment = Enum.TextXAlignment.Center,
})

local exitButton = UI.button(panel, {
  Position = UDim2.fromOffset(12, 250),
  Size = UDim2.fromOffset(186, 25),
  Text = "Encerrar Flick",
}).Object

local statusGeneration = 0

local function setStatus(message)
  statusGeneration += 1
  local generation = statusGeneration
  animate(status, { TextTransparency = 1 }, 0.07)

  task.delay(0.07, function()
    if destroyed or exiting or generation ~= statusGeneration then
      return
    end

    status.Text = message
    animate(status, { TextTransparency = 0 }, 0.16)
  end)
end

-- camera
local function detachInput()
  pendingRotation = Vector2.zero

  if nativeInput and nativeInput.getRotation == rotationHook then
    nativeInput.getRotation = originalRotation
  end

  nativeInput, originalRotation, rotationHook = nil, nil, nil
end

local function attachInput()
  if nativeInput and nativeInput.getRotation == rotationHook then
    return true
  end

  detachInput()

  local ok, result = pcall(function()
    local scripts = player:FindFirstChild("PlayerScripts")
    local module = scripts and scripts:FindFirstChild("PlayerModule")
    local cameras = module and module:FindFirstChild("CameraModule")
    local input = cameras and cameras:FindFirstChild("CameraInput")

    assert(input and input:IsA("ModuleScript"), "CameraInput não encontrado")
    local api = require(input)
    assert(type(api) == "table" and type(api.getRotation) == "function", "CameraInput incompatível")
    return api
  end)

  if not ok then
    return false
  end

  nativeInput = result
  originalRotation = nativeInput.getRotation
  local base = originalRotation

  rotationHook = function(...)
    local userRotation = base(...)
    local assist = pendingRotation
    pendingRotation = Vector2.zero
    inputConsumed = true
    return userRotation + assist
  end

  local installed = pcall(function()
    nativeInput.getRotation = rotationHook
  end)

  if not installed then
    nativeInput, originalRotation, rotationHook = nil, nil, nil
    return false
  end

  return true
end

local function finish()
  session = nil
  detachInput()

  if not destroyed and not exiting then
    flickControl:SetActive(false)
    setStatus("Pronto")
  end
end

local function beginReturn(active)
  if active.Phase == "return" then
    return
  end

  active.Phase = "return"
  setStatus("Retornando à direção original")
end

local function start()
  if destroyed or exiting or session then
    return
  end

  local target, targetCharacter = findKiller()

  if not target then
    return
  end

  local _, targetRoot = aliveCharacter(target)

  if not withinRange(targetRoot) then
    return
  end

  local camera = Workspace.CurrentCamera
  local targetPart = targetCharacter:FindFirstChild("UpperTorso")
    or targetCharacter:FindFirstChild("Torso")
    or targetRoot

  if Config.VisibleOnly and camera and not isVisible(camera, targetCharacter, targetPart) then
    return
  end

  local character = player.Character
  local humanoid = character and character:FindFirstChildOfClass("Humanoid")

  if not camera
    or not humanoid
    or camera.CameraType ~= Enum.CameraType.Custom
    or camera.CameraSubject ~= humanoid
  then
    setStatus("Ative a câmera padrão do personagem")
    return
  end

  if not attachInput() then
    setStatus("Este ambiente não permite acessar a entrada da câmera padrão")
    return
  end

  session = {
    Camera = camera,
    Subject = camera.CameraSubject,
    Character = character,
    OriginalLook = camera.CFrame.LookVector,
    Target = target,
    TargetCharacter = targetCharacter,
    Deadline = os.clock() + Config.FollowTimeMs / 1000,
    Phase = "follow",
    MissingInputFrames = 0,
  }

  flickControl:SetActive(true)
  setStatus("Acompanhando " .. target.DisplayName)
end

local function wrapAngle(angle)
  return (angle + math.pi) % (2 * math.pi) - math.pi
end

local function render(dt)
  pendingRotation = Vector2.zero
  inputConsumed = false
  local active = session

  if not active then
    return
  end

  local camera = Workspace.CurrentCamera

  if camera ~= active.Camera
    or camera.CameraType ~= Enum.CameraType.Custom
    or camera.CameraSubject ~= active.Subject
    or player.Character ~= active.Character
    or not aliveCharacter(player)
  then
    finish()
    return
  end

  if not nativeInput or nativeInput.getRotation ~= rotationHook then
    finish()
    return
  end

  local now = os.clock()

  if active.Phase == "follow" and now >= active.Deadline then
    beginReturn(active)
  end

  local desiredLook = active.OriginalLook

  if active.Phase == "follow" then
    local targetCharacter, targetRoot = aliveCharacter(active.Target)
    local profile = targetProfile(active.Target)

    if targetCharacter ~= active.TargetCharacter
      or not targetRoot
      or not profileAlive(profile)
      or profile.Role ~= "Murderer"
      or not withinRange(targetRoot)
    then
      beginReturn(active)
    else
      local part = targetCharacter:FindFirstChild("UpperTorso")
        or targetCharacter:FindFirstChild("Torso")
        or targetRoot
      local direction = part.Position - camera.CFrame.Position

      if Config.VisibleOnly and not isVisible(camera, targetCharacter, part) then
        beginReturn(active)
      elseif direction.Magnitude > 0.01 then
        desiredLook = direction.Unit
      else
        desiredLook = camera.CFrame.LookVector
      end
    end
  end

  local look = camera.CFrame.LookVector
  local currentYaw = math.atan2(-look.X, -look.Z)
  local desiredYaw = math.atan2(-desiredLook.X, -desiredLook.Z)
  local currentPitch = math.asin(math.clamp(look.Y, -1, 1))
  local desiredPitch = math.clamp(
    math.asin(math.clamp(desiredLook.Y, -1, 1)),
    math.rad(-80),
    math.rad(80)
  )
  local delta = Vector2.new(
    wrapAngle(desiredYaw - currentYaw),
    desiredPitch - currentPitch
  )

  if active.Phase == "return" and delta.Magnitude < math.rad(0.04) then
    finish()
    return
  end

  local stepTime = math.clamp(dt, 0, 1 / 30)
  local step = delta * (1 - math.exp(-45 * stepTime))
  local limit = math.rad(Config.RotationSpeed) * stepTime

  if step.Magnitude > limit then
    step = step.Unit * limit
  end

  pendingRotation = -step
end

-- cleanup
local function cleanup()
  if destroyed then
    return
  end

  finish()
  storePosition("ButtonPosition", button.Position)
  storePosition("SettingsPosition", settingsButton.Position)
  storePosition("PanelPosition", panelPosition)
  savePreferences(true)
  destroyed = true
  RunService:UnbindFromRenderStep(renderName)
  RunService:UnbindFromRenderStep(verifyRenderName)

  for _, connection in ipairs(connections) do
    connection:Disconnect()
  end

  for _, slots in pairs(tweens) do
    for _, tween in pairs(slots) do
      tween:Cancel()
    end
  end

  table.clear(tweens)

  if roleThread then
    pcall(task.cancel, roleThread)
  end

  gui:Destroy()
end

connect(shutdown.Event, cleanup)
connect(gui.Destroying, cleanup)

connect(close.Activated, function()
  setMenu(false)
end)

connect(settingsButton.Activated, function()
  setMenu(not menuOpen)
end)

-- Segure e arraste o botão Flick para mover a interface.
local dragInput, dragStart, startButton, startSettings, startPanel
local dragging, dragged = false, false

connect(button.InputBegan, function(input)
  if input.UserInputType ~= Enum.UserInputType.MouseButton1
    and input.UserInputType ~= Enum.UserInputType.Touch
  then
    return
  end

  dragging, dragged = true, false
  dragInput, dragStart = input, input.Position
  startButton, startSettings, startPanel =
    button.Position, settingsButton.Position, panelPosition
end)

connect(UserInputService.InputChanged, function(input)
  if not dragging then
    return
  end

  if not (
    (dragInput.UserInputType == Enum.UserInputType.Touch and input == dragInput)
    or (
      dragInput.UserInputType == Enum.UserInputType.MouseButton1
      and input.UserInputType == Enum.UserInputType.MouseMovement
    )
  ) then
    return
  end

  local delta = input.Position - dragStart

  if not dragged and delta.Magnitude < 6 then
    return
  end

  dragged = true
  local offset = UDim2.fromOffset(delta.X, delta.Y)
  button.Position = startButton + offset
  settingsButton.Position = startSettings + offset
  panelPosition = startPanel + offset

  local slots = tweens[panel]

  if slots and slots.Position then
    slots.Position:Cancel()
    slots.Position = nil
  end

  panel.Position = panelPosition
    + (menuOpen and UDim2.fromOffset(0, 0) or UDim2.fromOffset(8, 0))
end)

connect(UserInputService.InputEnded, function(input)
  if input == dragInput then
    dragging = false
    dragInput = nil
    storePosition("ButtonPosition", button.Position)
    storePosition("SettingsPosition", settingsButton.Position)
    storePosition("PanelPosition", panelPosition)
    savePreferences()
  end
end)

connect(button.Activated, function()
  if not dragged then
    start()
  end
end)

connect(exitButton.Activated, function()
  if exiting then
    return
  end

  exiting = true
  finish()

  for _, slots in pairs(tweens) do
    for _, tween in pairs(slots) do
      tween:Cancel()
    end
  end

  local fade = animate(visualRoot, { GroupTransparency = 1 }, 0.5, Enum.EasingStyle.Sine)
  fade.Completed:Once(function(state)
    if state == Enum.PlaybackState.Completed then
      cleanup()
    end
  end)
end)

connect(player.CharacterRemoving, finish)

RunService:BindToRenderStep(
  renderName,
  Enum.RenderPriority.Camera.Value - 1,
  function(dt)
    local ok, message = pcall(render, dt)

    if not ok then
      finish()
      setStatus("Falha ao controlar a câmera")
      warn("[Flick] " .. tostring(message))
    end
  end
)

RunService:BindToRenderStep(
  verifyRenderName,
  Enum.RenderPriority.Camera.Value + 1,
  function()
    pendingRotation = Vector2.zero

    if not session then
      return
    end

    session.MissingInputFrames = inputConsumed
      and 0
      or session.MissingInputFrames + 1

    if session.MissingInputFrames >= 3 then
      finish()
      setStatus("O controlador atual não usa a entrada padrão da câmera")
    end
  end
)

animate(visualRoot, { GroupTransparency = 0 }, 0.6, Enum.EasingStyle.Sine)
flickControl.Scale.Scale = 0.975
animate(flickControl.Scale, { Scale = 1 }, 0.6, Enum.EasingStyle.Sine)

-- roles
roundMap = currentRoundMap()
local roleChangedRemote = nil
local roleChangedConnection = nil

local function connectRoleChanges(remote)
  if remote.Name ~= "PlayerDataChanged" or not remote:IsA("RemoteEvent") then
    return
  end
  if remote == roleChangedRemote and roleChangedConnection.Connected then
    return
  end
  if roleChangedConnection then
    roleChangedConnection:Disconnect()
  end
  roleChangedRemote = remote
  roleChangedConnection = connect(remote.OnClientEvent, function(changes)
    if type(changes) ~= "table" then return end
    local map = currentRoundMap()
    if map ~= roundMap then
      table.clear(lastKnownRoles)
      roleData = nil
      roundMap = map
    end
    changes = normalizeRoleData(changes)
    if type(changes) ~= "table" then return end
    local data = roleData and normalizeRoleData(roleData) or {}
    if type(data) ~= "table" then data = {} end
    for key, profile in pairs(changes) do
      if type(profile) == "table" then
        data[key] = profile
      end
    end
    roleData = data
    roleDataAt = os.clock()
    roleRevision = roleRevision + 1
    for _, target in ipairs(Players:GetPlayers()) do
      targetProfile(target)
    end
  end)
end

local changedRemote = ReplicatedStorage:FindFirstChild("PlayerDataChanged", true)
if changedRemote then connectRoleChanges(changedRemote) end
connect(ReplicatedStorage.DescendantAdded, connectRoleChanges)
connect(Players.PlayerRemoving, function(target)
  lastKnownRoles[target] = nil
  if type(roleData) == "table" then
    local data = normalizeRoleData(roleData)
    if type(data) == "table" then
      data[target.Name] = nil
      data[target.UserId] = nil
      data[tostring(target.UserId)] = nil
    end
  end
end)

roleThread = task.spawn(function()
  while not destroyed do
    local remote = ReplicatedStorage:FindFirstChild("GetPlayerData", true)

    if remote and remote:IsA("RemoteFunction") then
      local revision = roleRevision
      local requestMap = currentRoundMap()
      local ok, data = pcall(function()
        return remote:InvokeServer()
      end)

      if destroyed then
        return
      end

      if ok and type(data) == "table" and revision == roleRevision
        and requestMap == currentRoundMap()
      then
        if roundMap ~= requestMap then table.clear(lastKnownRoles) end
        roundMap = requestMap
        roleData = data
        roleDataAt = os.clock()
        for _, target in ipairs(Players:GetPlayers()) do
          targetProfile(target)
        end
      end
    end

    task.wait(0.45)
  end
end)