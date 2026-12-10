-- Chorus Flicker | Robust edition
-- Client-side. Optional capabilities degrade independently.
-- No PlaceId or UniverseId checks. No guarantee outside a compatible Roblox client.

local Config = {
    FollowTimeMs = 500, RotationSpeed = 1800, RightMargin = 12,
    MaxDistance = 500, VisibleOnly = false, FlickSize = 65,
}
local Limits = { FollowTimeMs = {50,5000}, RotationSpeed = {90,7200},
    RightMargin = {0,1000}, MaxDistance = {0,1000000}, FlickSize = {40,75} }
local Name = "MM2StandaloneFlick"
local RenderName = "MM2StandaloneFlickCamera"
local VerifyName = RenderName .. "Verify"
local running = true
local services, logs, connections, prefs = {}, {}, {}, {}
local player, gui, guiState, cameraSession, backend, roleCache
local generation, configRevision = 0, 0
local statusText = "Inicializando"
local renderReady = false
local roleCacheAt, roleRevision, roundMap = 0, 0, nil
local knownRoles = setmetatable({}, {__mode = "k"})
local roleConnection, roleRemote, queryRemote
local lastRoleAttempt, lastGuiAttempt = 0, 0
local savedEnv, savedKey, savedPath
local saveScheduled = false
local stop, requestFlick, refreshUI

-- Diagnostics: report errors with origin and original message; suppress only repeats.
local function log(tag, ok, message)
    local text = "[Flick] " .. tag .. (ok and " OK" or " ERRO")
    if message ~= nil then text = text .. ": " .. tostring(message) end
    local now = os.clock()
    local old = logs[tag]
    if old and old.text == text and (ok or now - old.time < 8) then return end
    logs[tag] = {text = text, time = now}
    if ok then print(text) else warn(text) end
end

local function attempt(tag, callback, ...)
    local result = table.pack(pcall(callback, ...))
    if not result[1] then log(tag, false, result[2]) end
    return table.unpack(result, 1, result.n)
end

local function service(name)
    if services[name] then return services[name] end
    local ok, result = attempt("Service/" .. name, function() return game:GetService(name) end)
    if ok and result then services[name] = result; log("Service/" .. name, true) end
    return services[name]
end

local function localPlayer()
    local players = service("Players")
    if not players then return nil end
    local ok, value = attempt("LocalPlayer", function() return players.LocalPlayer end)
    if ok and value then player = value; log("LocalPlayer", true) end
    return player
end

local function link(scope, tag, signal, callback)
    if not signal then log(tag, false, "evento ausente"); return nil end
    local ok, connection = attempt(tag, function()
        return signal:Connect(function(...)
            if running then attempt(tag .. "/callback", callback, ...) end
        end)
    end)
    if ok and connection then
        table.insert(scope, connection)
        log(tag, true)
        return connection
    end
    return nil
end

local function disconnectAll(scope)
    for _, connection in ipairs(scope) do
        attempt("Disconnect", function() connection:Disconnect() end)
    end
    table.clear(scope)
end

local function spawnTask(tag, callback)
    local ok, thread = attempt(tag .. "/spawn", function()
        return task.spawn(function() attempt(tag, callback) end)
    end)
    return ok and thread or nil
end

local function setStatus(text)
    statusText = tostring(text)
    if refreshUI then attempt("UI/status", refreshUI) end
end

local function finite(n)
    return type(n) == "number" and n == n and math.abs(n) < math.huge
end
local function positionValid(t)
    return type(t) == "table" and #t == 4 and finite(t[1]) and finite(t[2])
        and finite(t[3]) and finite(t[4])
end
local function restorePosition(key, default)
    local p = prefs[key]
    if positionValid(p) then
        local ok, value = attempt("Prefs/position", function() return UDim2.new(p[1],p[2],p[3],p[4]) end)
        if ok then return value end
    end
    return default
end
local function storePosition(key, p)
    prefs[key] = {p.X.Scale,p.X.Offset,p.Y.Scale,p.Y.Offset}
end

-- Persistence is optional. No disk function is required for startup.
local function setupPrefs()
    local p = localPlayer()
    if not p then return false end
    local id = tostring(p.UserId)
    savedPath = "ChorusFlicker_" .. id .. ".json"
    savedKey = "ChorusFlickerPreferences_" .. id
    savedEnv = _G
    if type(getgenv) == "function" then
        local ok, env = attempt("Prefs/environment", getgenv)
        if ok and type(env) == "table" then savedEnv = env end
    end
    local revision = configRevision
    local ok, loaded = attempt("Prefs/memory/read", function() return savedEnv[savedKey] end)
    if not ok then loaded = nil end
    local http = service("HttpService")
    if http and type(readfile) == "function" then
        local exists = true
        if type(isfile) == "function" then
            local checked, result = attempt("Prefs/exists", isfile, savedPath)
            if checked then exists = result end
        end
        if exists then
            local readOK, data = attempt("Prefs/disk/read", function()
                return http:JSONDecode(readfile(savedPath))
            end)
            if readOK and type(data) == "table" then loaded = data; log("Prefs/disk/read", true) end
        end
    end
    if configRevision == revision and revision == 0 and type(loaded) == "table" then
        if type(loaded.Config) == "table" then
            for key, default in pairs(Config) do
                local value = loaded.Config[key]
                if type(default) == "boolean" and type(value) == "boolean" then Config[key] = value
                elseif Limits[key] and finite(value) then
                    Config[key] = math.clamp(math.floor(value + 0.5), Limits[key][1], Limits[key][2])
                end
            end
        end
        for _, key in ipairs({"ButtonPosition","SettingsPosition","PanelPosition"}) do
            if positionValid(loaded[key]) then prefs[key] = table.clone(loaded[key]) end
        end
        if guiState and guiState.applyPreferences then attempt("UI/preferences", guiState.applyPreferences) end
    end
    log("Prefs", true, "memória disponível")
    return true
end

local function flushPrefs()
    if not savedKey or not savedEnv then return end
    prefs.Config = table.clone(Config)
    local ok = attempt("Prefs/memory/write", function() savedEnv[savedKey] = table.clone(prefs) end)
    if ok then log("Prefs/memory/write", true) end
    local http = service("HttpService")
    if http and type(writefile) == "function" then
        local wrote = attempt("Prefs/disk/write", function() writefile(savedPath, http:JSONEncode(prefs)) end)
        if wrote then log("Prefs/disk/write", true) end
    else
        log("Prefs/disk", true, "fallback: memória")
    end
end
local function savePrefs()
    configRevision = configRevision + 1
    if saveScheduled then return end
    saveScheduled = true
    spawnTask("Prefs/save", function()
        task.wait(0.3)
        saveScheduled = false
        if running then flushPrefs() end
    end)
end

-- Role adapter: missing remotes, maps or role data are nonfatal.
local function aliveCharacter(target)
    if not target then return nil end
    local character = target.Character
    local humanoid = character and character:FindFirstChildOfClass("Humanoid")
    local root = character and (character:FindFirstChild("HumanoidRootPart") or character.PrimaryPart)
    local world = service("Workspace")
    if not (character and humanoid and humanoid.Health > 0 and root and root:IsA("BasePart")) then return nil end
    if world and not character:IsDescendantOf(world) then return nil end
    return character, root, humanoid
end
local function currentMap()
    local world = service("Workspace")
    if not world then return nil end
    for _, item in ipairs(world:GetChildren()) do
        if item:IsA("Model") and item:GetAttribute("MapID") ~= nil then return item end
    end
    return nil
end
local function checkMap()
    local map = currentMap()
    if map ~= roundMap then
        roundMap = map; roleCache = nil; roleCacheAt = 0
        roleRevision = roleRevision + 1; table.clear(knownRoles)
    end
    return map
end
local function normalize(data)
    if type(data) ~= "table" then return nil end
    local value = data.PlayerData or data.Players or data
    return type(value) == "table" and value or nil
end
local function roleOf(target)
    local character = aliveCharacter(target)
    if not character or target:GetAttribute("Alive") == false then knownRoles[target] = nil; return nil end
    local map = checkMap()
    local data = os.clock() - roleCacheAt <= 2 and normalize(roleCache) or nil
    local profile = data and (data[target.Name] or data[target.UserId] or data[tostring(target.UserId)])
    if type(profile) == "table" then
        if profile.Dead == true or profile.Killed == true then knownRoles[target] = nil; return nil end
        local role = profile.Role or profile.role
        if type(role) == "string" then
            if map and target:GetAttribute("Alive") == true then knownRoles[target] = {role, character} end
            return string.lower(role)
        end
    end
    local attribute = target:GetAttribute("Role") or character:GetAttribute("Role")
    if type(attribute) == "string" then return string.lower(attribute) end
    local cached = knownRoles[target]
    if map and target:GetAttribute("Alive") == true and cached and cached[2] == character then
        return string.lower(cached[1])
    end
    local backpack = target:FindFirstChildOfClass("Backpack")
    local knife = character:FindFirstChild("Knife") or (backpack and backpack:FindFirstChild("Knife"))
    if (map or roleRemote or queryRemote) and knife and knife:IsA("Tool") then return "murderer" end
    return nil
end
local function rememberRoles()
    local players = service("Players")
    if not players then return end
    for _, target in ipairs(players:GetPlayers()) do attempt("Roles/profile", roleOf, target) end
end
local function updateRoleRemote()
    local storage = service("ReplicatedStorage")
    if not storage then return end
    local remote = storage:FindFirstChild("PlayerDataChanged", true)
    if remote == roleRemote and roleConnection and roleConnection.Connected then return end
    if roleConnection then attempt("Roles/disconnect", function() roleConnection:Disconnect() end) end
    roleConnection, roleRemote = nil, nil
    if not remote or not remote:IsA("RemoteEvent") then return end
    roleRemote = remote
    roleConnection = link(connections, "Roles/event", remote.OnClientEvent, function(changes)
        checkMap()
        changes = normalize(changes)
        if not changes then log("Roles/data", false, "evento inválido"); return end
        local data = normalize(roleCache) or {}
        for key, profile in pairs(changes) do if type(profile) == "table" then data[key] = profile end end
        roleCache = data; roleCacheAt = os.clock(); roleRevision = roleRevision + 1
        rememberRoles(); log("Roles/data", true, "evento")
    end)
end
local roleQueryBusy, roleQueryStarted = false, 0
local function pollRoles()
    if roleQueryBusy then
        if os.clock() - roleQueryStarted > 5 then log("Roles/query", false, "resposta pendente; outras fontes continuam disponíveis") end
        return
    end
    local storage = service("ReplicatedStorage")
    if not storage then return end
    local remote = storage:FindFirstChild("GetPlayerData", true)
    queryRemote = remote and remote:IsA("RemoteFunction") and remote or nil
    if not queryRemote then
        log("Roles/remote", false, "GetPlayerData ausente; usando fontes compatíveis locais")
        return
    end
    local map = checkMap()
    local revision = roleRevision
    roleQueryBusy = true
    roleQueryStarted = os.clock()
    local thread = spawnTask("Roles/query", function()
        local ok, data = attempt("Roles/InvokeServer", function() return remote:InvokeServer() end)
        roleQueryBusy = false
        if not running then return end
        if ok and normalize(data) and map == checkMap() and revision == roleRevision then
            roleCache = data; roleCacheAt = os.clock(); rememberRoles(); log("Roles/query", true)
        elseif ok and not normalize(data) then log("Roles/query", false, "resposta incompatível") end
    end)
    if not thread then roleQueryBusy = false end
end

local function targetPart(character, root)
    local part = character:FindFirstChild("UpperTorso") or character:FindFirstChild("Torso")
    return part and part:IsA("BasePart") and part or root
end
local function withinRange(root)
    local _, origin = aliveCharacter(localPlayer())
    return origin and root and (origin.Position - root.Position).Magnitude <= Config.MaxDistance
end
local function visible(camera, character, part)
    if not Config.VisibleOnly then return true end
    local point, onScreen = camera:WorldToViewportPoint(part.Position)
    if not onScreen or point.Z <= 0 then return false end
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    local exclude = {camera}
    if player and player.Character then table.insert(exclude, player.Character) end
    params.FilterDescendantsInstances = exclude
    local world = service("Workspace")
    if not world then return false end
    local result = world:Raycast(camera.CFrame.Position, part.Position - camera.CFrame.Position, params)
    return not result or result.Instance:IsDescendantOf(character)
end
local function findTarget(camera)
    local players = service("Players")
    if not players then return nil end
    for _, target in ipairs(players:GetPlayers()) do
        if target ~= player then
            local ok, character, root = attempt("Target/" .. target.Name, function()
                if roleOf(target) ~= "murderer" then return nil end
                local ch, rt = aliveCharacter(target)
                if ch and withinRange(rt) and visible(camera, ch, targetPart(ch, rt)) then return ch, rt end
            end)
            if ok and character then return target, character, root end
        end
    end
    return nil
end

-- Camera is initialized without any dependency on GUI instances.
local native, originalRotation, rotationHook
local pending, consumed = Vector2.zero, false
local function detachNative()
    pending = Vector2.zero
    if native and rotationHook then
        attempt("Camera/restore", function()
            if native.getRotation == rotationHook then native.getRotation = originalRotation end
        end)
    end
    native, originalRotation, rotationHook = nil, nil, nil
end
local function attachNative(expected)
    if not running or cameraSession ~= expected then return false end
    local ok, api = attempt("Camera/native", function()
        local scripts = player and player:FindFirstChild("PlayerScripts")
        local module = scripts and scripts:FindFirstChild("PlayerModule")
        local cameras = module and module:FindFirstChild("CameraModule")
        local input = cameras and cameras:FindFirstChild("CameraInput")
        if not input or not input:IsA("ModuleScript") then error("CameraInput não encontrado") end
        local result = require(input)
        if type(result) ~= "table" or type(result.getRotation) ~= "function" then error("CameraInput incompatível") end
        return result
    end)
    if not ok or not running or cameraSession ~= expected or backend ~= "direct" then return false end
    local base = api.getRotation
    local hook = function(...)
        local rotation = base(...)
        local assist = pending; pending = Vector2.zero; consumed = true
        if typeof(rotation) == "Vector2" then return rotation + assist end
        return rotation
    end
    local installed = attempt("Camera/hook", function() api.getRotation = hook end)
    if not installed then return false end
    native, originalRotation, rotationHook = api, base, hook
    backend = "native"
    expected.missingFrames = 0
    log("Camera/native", true)
    return true
end
local function finish(message)
    cameraSession = nil; backend = nil; detachNative()
    setStatus(message or "Pronto")
end
local function fallbackCamera(reason)
    detachNative(); backend = "direct"
    log("Camera/fallback", true, reason or "CFrame")
end
local function wrap(a) return (a + math.pi) % (2 * math.pi) - math.pi end
local function angles(v) return math.atan2(-v.X,-v.Z), math.asin(math.clamp(v.Y,-1,1)) end
local function computeStep(active, dt)
    local camera = active.camera
    local world = service("Workspace")
    if not world or world.CurrentCamera ~= camera or not player or player.Character ~= active.character
        or not aliveCharacter(player) or camera.CameraSubject ~= active.subject or camera.CameraType ~= active.cameraType then
        finish("Câmera/personagem mudou"); return nil
    end
    local desired = active.originalLook
    if active.phase == "follow" then
        if os.clock() >= active.deadline then active.phase = "return" end
        if active.phase == "follow" then
            local ch, root = aliveCharacter(active.target)
            if ch ~= active.targetCharacter or not root or roleOf(active.target) ~= "murderer" or not withinRange(root) then
                active.phase = "return"
            else
                local part = targetPart(ch, root)
                if not visible(camera, ch, part) then active.phase = "return"
                else
                    local direction = part.Position - camera.CFrame.Position
                    if direction.Magnitude > 0.01 then desired = direction.Unit end
                end
            end
        end
    end
    if active.phase == "return" then
        desired = active.originalLook
        if not active.returnStarted then active.returnStarted = os.clock(); setStatus("Retornando") end
        if os.clock() - active.returnStarted > 5 then finish("Retorno expirou"); return nil end
    end
    local yaw, pitch = angles(camera.CFrame.LookVector)
    local targetYaw, targetPitch = angles(desired)
    if backend == "native" then targetPitch = math.clamp(targetPitch, math.rad(-80), math.rad(80)) end
    local delta = Vector2.new(wrap(targetYaw-yaw), targetPitch-pitch)
    if active.phase == "return" and delta.Magnitude < math.rad(0.15) then finish(); return nil end
    local stepTime = math.clamp(dt or 0, 0, 1/15)
    local step = delta * (1-math.exp(-45*stepTime))
    local limit = math.rad(Config.RotationSpeed)*stepTime
    if step.Magnitude > limit then step = step.Unit*limit end
    return step, yaw, pitch
end
local function directStep(dt)
    local active = cameraSession
    if not active then return end
    local step, yaw, pitch = computeStep(active, dt)
    if not step then return end
    yaw = yaw + step.X; pitch = math.clamp(pitch+step.Y, -math.pi/2+0.0001, math.pi/2-0.0001)
    local direction = Vector3.new(-math.sin(yaw)*math.cos(pitch), math.sin(pitch), -math.cos(yaw)*math.cos(pitch))
    local position = active.camera.CFrame.Position
    active.camera.CFrame = CFrame.lookAt(position, position+direction)
end
local function beforeCamera(dt)
    consumed = false; pending = Vector2.zero
    local active = cameraSession
    if not active or backend ~= "native" then return end
    if not native or native.getRotation ~= rotationHook then fallbackCamera("hook indisponível"); return end
    local step = computeStep(active, dt)
    if step then pending = -step end
end
local function afterCamera(dt)
    pending = Vector2.zero
    local active = cameraSession
    if not active then return end
    if backend == "native" then
        active.missingFrames = consumed and 0 or active.missingFrames+1
        if active.missingFrames >= 3 then fallbackCamera("entrada não consumida") end
    end
    if backend == "direct" then directStep(dt) end
end
local function guardedFrame(tag, callback, dt)
    if not running then return end
    local ok = attempt(tag, callback, dt)
    if not ok then
        if backend == "native" then fallbackCamera(tag) else finish("Falha na câmera; veja console") end
    end
end
local renderConnections = {}
local function bindCamera()
    if renderReady then return true end
    local run = service("RunService")
    if not run then return false end
    local function unbind()
        attempt("Camera/unbind/pre", function() run:UnbindFromRenderStep(RenderName) end)
        attempt("Camera/unbind/post", function() run:UnbindFromRenderStep(VerifyName) end)
    end
    unbind()
    local pre = attempt("Camera/bind/pre", function()
        run:BindToRenderStep(RenderName, Enum.RenderPriority.Camera.Value-1, function(dt) guardedFrame("Camera/pre", beforeCamera, dt) end)
    end)
    local post = attempt("Camera/bind/post", function()
        run:BindToRenderStep(VerifyName, Enum.RenderPriority.Camera.Value+1, function(dt) guardedFrame("Camera/post", afterCamera, dt) end)
    end)
    if pre and post then renderReady = true; log("Camera/render", true, "RenderStep"); return true end
    unbind()
    for _, signalName in ipairs({"PreRender","RenderStepped","Heartbeat"}) do
        local ok, signal = attempt("Camera/signal/"..signalName, function() return run[signalName] end)
        if ok and signal then
            local connection = link(renderConnections, "Camera/"..signalName, signal, function(dt)
                if cameraSession then
                    if backend ~= "direct" then fallbackCamera("evento alternativo") end
                    guardedFrame("Camera/direct", directStep, dt)
                end
            end)
            if connection then renderReady = signalName; log("Camera/render", true, signalName); return true end
        end
    end
    return false
end
local starting = false
requestFlick = function()
    if starting or cameraSession or not running then return end
    starting = true
    local thread = spawnTask("Flick/start", function()
        local ok, err = attempt("Flick/request", function()
            if not localPlayer() then error("LocalPlayer indisponível") end
            if not bindCamera() then error("render indisponível") end
            local world = service("Workspace")
            local camera = world and world.CurrentCamera
            local character = aliveCharacter(player)
            if not camera or not character then error("câmera/personagem indisponível") end
            local target, targetCharacter = findTarget(camera)
            if not target then setStatus("Nenhum Murderer válido"); log("Flick/target", false, "nenhum alvo compatível"); return end
            backend = "direct"
            -- Do not let require() delay the start. Native is optional and is probed separately.
            cameraSession = {camera=camera, character=character, subject=camera.CameraSubject,
                cameraType=camera.CameraType, originalLook=camera.CFrame.LookVector, target=target,
                targetCharacter=targetCharacter, deadline=os.clock()+Config.FollowTimeMs/1000,
                phase="follow", missingFrames=0}
            log("Flick", true); setStatus("Acompanhando " .. target.DisplayName)
            if renderReady == true and camera.CameraType == Enum.CameraType.Custom then
                local expected = cameraSession
                spawnTask("Camera/native/probe", function()
                    if not attachNative(expected) and cameraSession == expected then log("Camera/fallback", true, "CFrame") end
                end)
            end
        end)
        starting = false
        if not ok then finish("Falha ao iniciar; veja console") end
    end)
    if not thread then starting = false end
end

-- UI module. Each optional component is built independently. The primary button
-- does not require settings, tweens, preferences, role data or camera readiness.
local uiConnections = {}
local activeTweens = setmetatable({}, {__mode="k"})
local function new(class, props, parent)
    local ok, object = attempt("UI/new/"..class, Instance.new, class)
    if not ok or not object then return nil end
    for key, value in pairs(props or {}) do
        attempt("UI/property/"..class.."/"..key, function() object[key] = value end)
    end
    if parent then
        local attached = attempt("UI/parent/"..class, function() object.Parent = parent end)
        if not attached then attempt("UI/dispose", function() object:Destroy() end); return nil end
    end
    return object
end
local function put(object, key, value)
    if object then attempt("UI/set/"..key, function() object[key] = value end) end
end
local function rounded(object, radius)
    if object then new("UICorner", {CornerRadius=UDim.new(0,radius)}, object) end
end
local function tween(object, goals, duration)
    if not object then return end
    local old = activeTweens[object]
    if old then attempt("UI/tween/cancel", function() old:Cancel() end) end
    local ts = service("TweenService")
    if ts then
        local ok, result = attempt("UI/tween", function()
            local t = ts:Create(object, TweenInfo.new(duration or 0.18, Enum.EasingStyle.Sine, Enum.EasingDirection.Out), goals)
            t:Play(); return t
        end)
        if ok then activeTweens[object] = result; return end
    end
    for k,v in pairs(goals) do put(object,k,v) end
end
local color = {bg=Color3.fromRGB(24,24,27), surface=Color3.fromRGB(40,40,44),
    accent=Color3.fromRGB(105,130,235), white=Color3.fromRGB(255,255,255), gray=Color3.fromRGB(160,160,168)}
local function textObject(class, parent, props)
    props.BorderSizePixel = 0
    props.TextColor3 = props.TextColor3 or color.white
    props.Font = props.Font or Enum.Font.GothamMedium
    props.TextSize = props.TextSize or 12
    if class == "TextLabel" then props.BackgroundTransparency = 1
    else props.BackgroundColor3 = props.BackgroundColor3 or color.surface end
    local object = new(class,props,parent)
    if class ~= "TextLabel" then rounded(object,7) end
    return object
end
local function button(parent, props, action, tag)
    local object = textObject("TextButton",parent,props)
    if not object then return nil end
    if action then link(uiConnections,"UI/"..tag,object.Activated,action) end
    return object
end
local function candidates()
    local list = {}
    local p = localPlayer()
    if p then
        local ok, pg = attempt("UI/PlayerGui",function() return p:FindFirstChildOfClass("PlayerGui") or p:FindFirstChild("PlayerGui") end)
        if ok and pg then table.insert(list,{pg,"PlayerGui"})
        elseif ok then log("UI/PlayerGui",false,"ainda indisponível") end
    end
    -- Only use containers that the current client actually permits writing to.
    local core = service("CoreGui")
    if core then table.insert(list,{core,"CoreGui"}) end
    return list
end
local function disposeUI()
    disconnectAll(uiConnections)
    for object, animation in pairs(activeTweens) do
        attempt("UI/tween/cancel",function() animation:Cancel() end)
        activeTweens[object] = nil
    end
    local old = gui
    gui, guiState = nil, nil
    if old then attempt("UI/destroy",function() old:Destroy() end) end
end
local failedContainer, mountedContainer
local function mount()
    local choices = candidates()
    if failedContainer and #choices > 1 and choices[1][2] == failedContainer then
        table.insert(choices,table.remove(choices,1))
    end
    for _, choice in ipairs(choices) do
        local parent, label = choice[1],choice[2]
        local ok, root = attempt("UI/mount/"..label,function()
            local existing = parent:FindFirstChild(Name)
            if existing then
                local event = existing:FindFirstChild("Shutdown")
                if event and event:IsA("BindableEvent") then attempt("UI/old/shutdown",function() event:Fire() end) end
                attempt("UI/old/destroy",function() existing:Destroy() end)
            end
            local screen = new("ScreenGui",{Name=Name,ResetOnSpawn=false,IgnoreGuiInset=true,
                DisplayOrder=100,ZIndexBehavior=Enum.ZIndexBehavior.Sibling},parent)
            if not screen then error("ScreenGui não pôde ser criado") end
            if screen.Parent ~= parent then screen:Destroy(); error("parent não aplicado") end
            return screen
        end)
        if ok and root then mountedContainer=label; log("UI/mount",true,label); return root end
    end
    log("UI/mount",false,"nenhum contêiner disponível; tentando novamente")
end
local function constrain(object, position)
    -- Recover saved positions that lie entirely outside a resized viewport.
    local world = service("Workspace")
    local camera = world and world.CurrentCamera
    if not camera then return position end
    local size = camera.ViewportSize
    if size.X <= 0 or size.Y <= 0 then return position end
    local x = position.X.Scale*size.X+position.X.Offset
    local y = position.Y.Scale*size.Y+position.Y.Offset
    local anchor = object.AnchorPoint
    local w,h = object.Size.X.Offset,object.Size.Y.Offset
    local left,right = math.min(size.X/2,w*anchor.X),math.max(size.X/2,size.X-w*(1-anchor.X))
    local top,bottom = math.min(size.Y/2,h*anchor.Y),math.max(size.Y/2,size.Y-h*(1-anchor.Y))
    return UDim2.new(position.X.Scale,math.clamp(x,left,right)-position.X.Scale*size.X,
        position.Y.Scale,math.clamp(y,top,bottom)-position.Y.Scale*size.Y)
end
local function buildUI()
    disposeUI()
    gui = mount()
    if not gui then return false end
    local root = gui
    local state = {open=false, fields={}, dragging=false, dragged=false}
    guiState = state
    local flickDefault = UDim2.new(1,-Config.RightMargin,0.5,0)
    local settingsDefault = UDim2.new(1,-Config.RightMargin,0.5,39)
    local panelDefault = UDim2.new(1,-Config.RightMargin-75,0.5,0)
    local flick = button(root,{Name="Flick",AnchorPoint=Vector2.new(1,0.5),Position=flickDefault,
        Size=UDim2.fromOffset(Config.FlickSize,Config.FlickSize),Text="Flick",TextSize=17,BackgroundColor3=color.bg},
        function() if not state.dragged then requestFlick() end end,"Flick")
    if not flick then failedContainer=mountedContainer; log("UI/Flick",false,"botão indisponível; tentando outro contêiner"); disposeUI(); return false end
    failedContainer=nil
    state.flick = flick
    rounded(flick,15)
    new("UIStroke",{Color=color.accent,Thickness=1.5,Transparency=0.25},flick)
    log("UI/Flick",true)
    local function toggleMenu()
        state.open = not state.open
        put(state.panel,"Visible",state.open)
        tween(state.settings,{BackgroundColor3=state.open and color.accent or color.surface},0.18)
    end
    local shutdown = new("BindableEvent",{Name="Shutdown"},root)
    if shutdown then link(uiConnections,"UI/shutdown",shutdown.Event,function() if stop then stop() end end) end
    local settings
    attempt("UI/settings/build",function()
        settings = button(root,{Name="Settings",AnchorPoint=Vector2.new(1,0),Position=settingsDefault,
            Size=UDim2.fromOffset(65,24),Text="Ajustes",TextSize=10},toggleMenu,"settings")
        state.settings = settings
        local panel = new("Frame",{Name="Panel",AnchorPoint=Vector2.new(1,0.5),Position=panelDefault,
            Size=UDim2.fromOffset(210,286),BackgroundColor3=color.bg,BorderSizePixel=0,Visible=false},root)
        state.panel = panel
        if not panel then log("UI/settings",false,"painel indisponível"); return end
        rounded(panel,10)
        new("UIStroke",{Color=color.accent,Thickness=1,Transparency=0.75},panel)
        textObject("TextLabel",panel,{Position=UDim2.fromOffset(12,8),Size=UDim2.fromOffset(155,24),Text="Flick · Ajustes",TextXAlignment=Enum.TextXAlignment.Left})
        button(panel,{Position=UDim2.fromOffset(178,8),Size=UDim2.fromOffset(24,24),Text="×",TextSize=16},toggleMenu,"close")
        local function field(label,key,y)
            attempt("UI/field/"..key,function()
                textObject("TextLabel",panel,{Position=UDim2.fromOffset(12,y),Size=UDim2.fromOffset(112,29),Text=label,TextColor3=color.gray,TextXAlignment=Enum.TextXAlignment.Left})
                local box = textObject("TextBox",panel,{Position=UDim2.fromOffset(128,y),Size=UDim2.fromOffset(70,29),Text=tostring(Config[key]),ClearTextOnFocus=false})
                if not box then return end
                state.fields[key]=box
                link(uiConnections,"UI/field/"..key,box.FocusLost,function()
                    local value=tonumber((box.Text:gsub(",",".")))
                    if finite(value) then Config[key]=math.clamp(math.floor(value+0.5),Limits[key][1],Limits[key][2]); savePrefs()
                    else log("Prefs/"..key,false,"valor inválido") end
                    put(box,"Text",tostring(Config[key]))
                end)
            end)
        end
        field("Tempo (ms)","FollowTimeMs",43)
        field("Rotação (°/s)","RotationSpeed",81)
        state.visibility = button(panel,{Position=UDim2.fromOffset(12,120),Size=UDim2.fromOffset(186,29),Text="Somente visível"},function()
            Config.VisibleOnly=not Config.VisibleOnly; savePrefs(); if refreshUI then refreshUI() end
        end,"visibility")
        attempt("UI/size/build",function()
            local title=textObject("TextLabel",panel,{Position=UDim2.fromOffset(12,156),Size=UDim2.fromOffset(186,18),Text="Tamanho do Flick",TextColor3=color.gray,TextXAlignment=Enum.TextXAlignment.Left})
            state.sizeTitle=title
            local track=button(panel,{Position=UDim2.fromOffset(12,178),Size=UDim2.fromOffset(186,18),Text="",BackgroundTransparency=1},nil,"slider")
            if not track then return end
            local rail=new("Frame",{Position=UDim2.fromScale(0,0.35),Size=UDim2.fromScale(1,0.3),BackgroundColor3=color.surface,BorderSizePixel=0},track)
            if not rail then return end
            rounded(rail,3)
            state.fill=new("Frame",{Size=UDim2.fromScale(0,1),BackgroundColor3=color.accent,BorderSizePixel=0},rail)
            state.knob=new("Frame",{AnchorPoint=Vector2.new(0.5,0.5),Position=UDim2.fromScale(0,0.5),Size=UDim2.fromOffset(14,14),BackgroundColor3=color.white,BorderSizePixel=0},rail)
            rounded(state.fill,3); rounded(state.knob,7)
            local function update(input)
                if track.AbsoluteSize.X<=0 then return end
                local t=math.clamp((input.Position.X-track.AbsolutePosition.X)/track.AbsoluteSize.X,0,1)
                Config.FlickSize=math.floor(40+t*35+0.5); savePrefs(); if refreshUI then refreshUI() end
            end
            link(uiConnections,"UI/slider/begin",track.InputBegan,function(input)
                if input.UserInputType==Enum.UserInputType.MouseButton1 or input.UserInputType==Enum.UserInputType.Touch then state.sliderInput=input; update(input) end
            end)
            state.sliderUpdate=update
        end)
        state.status=textObject("TextLabel",panel,{Position=UDim2.fromOffset(12,204),Size=UDim2.fromOffset(186,40),Text=statusText,TextWrapped=true,TextColor3=color.gray,TextSize=10})
        button(panel,{Position=UDim2.fromOffset(12,250),Size=UDim2.fromOffset(186,25),Text="Encerrar Flick"},function() if stop then stop() end end,"exit")
        log("UI/settings",true)
    end)
    refreshUI=function()
        if guiState~=state then return end
        put(state.status,"Text",statusText)
        local active = cameraSession ~= nil
        if state.lastActive ~= active then
            state.lastActive=active
            tween(flick,{BackgroundColor3=active and color.accent or color.bg},0.18)
        end
        put(flick,"Size",UDim2.fromOffset(Config.FlickSize,Config.FlickSize))
        put(state.visibility,"Text","Somente visível: "..(Config.VisibleOnly and "LIGADO" or "DESLIGADO"))
        put(state.visibility,"BackgroundColor3",Config.VisibleOnly and color.accent or color.surface)
        put(state.sizeTitle,"Text","Tamanho do Flick: "..tostring(Config.FlickSize))
        local f=math.clamp((Config.FlickSize-40)/35,0,1)
        put(state.fill,"Size",UDim2.fromScale(f,1)); put(state.knob,"Position",UDim2.fromScale(f,0.5))
    end
    state.applyPreferences=function()
        for key,box in pairs(state.fields) do put(box,"Text",tostring(Config[key])) end
        for _,entry in ipairs({{flick,"ButtonPosition",flickDefault},{settings,"SettingsPosition",settingsDefault},{state.panel,"PanelPosition",panelDefault}}) do
            if entry[1] then
                attempt("UI/restore/"..entry[2],function() entry[1].Position=constrain(entry[1],restorePosition(entry[2],entry[3])) end)
            end
        end
        refreshUI()
    end
    attempt("UI/restore",state.applyPreferences)
    attempt("UI/drag/build",function()
        local inputService=service("UserInputService")
        if not inputService then return end
        local function isPointer(input) return input.UserInputType==Enum.UserInputType.MouseButton1 or input.UserInputType==Enum.UserInputType.Touch end
        local function matching(input,original) return original and (input==original or (original.UserInputType==Enum.UserInputType.MouseButton1 and input.UserInputType==Enum.UserInputType.MouseMovement)) end
        link(uiConnections,"UI/drag/begin",flick.InputBegan,function(input)
            if not isPointer(input) then return end
            state.dragInput=input; state.dragged=false; state.dragStart=input.Position
            state.starts={flick.Position,settings and settings.Position,state.panel and state.panel.Position}
        end)
        link(uiConnections,"UI/drag/move",inputService.InputChanged,function(input)
            if matching(input,state.sliderInput) and state.sliderUpdate then attempt("UI/slider/update",state.sliderUpdate,input) end
            if not matching(input,state.dragInput) then return end
            local d=input.Position-state.dragStart
            if not state.dragged and d.Magnitude<6 then return end
            state.dragged=true
            local offset=UDim2.fromOffset(d.X,d.Y)
            put(flick,"Position",constrain(flick,state.starts[1]+offset))
            if settings and state.starts[2] then put(settings,"Position",constrain(settings,state.starts[2]+offset)) end
            if state.panel and state.starts[3] then put(state.panel,"Position",constrain(state.panel,state.starts[3]+offset)) end
        end)
        link(uiConnections,"UI/drag/end",inputService.InputEnded,function(input)
            if input==state.sliderInput then state.sliderInput=nil end
            if input~=state.dragInput then return end
            state.dragInput=nil
            if state.dragged then
                storePosition("ButtonPosition",flick.Position)
                if settings then storePosition("SettingsPosition",settings.Position) end
                if state.panel then storePosition("PanelPosition",state.panel.Position) end
                savePrefs()
            end
        end)
    end)
    log("UI",true)
    return true
end

-- Lifecycle and workers: each subsystem has its own retry loop.
local workers = {}
local function repeatTask(tag, interval, action)
    local thread=spawnTask(tag,function()
        while running do
            attempt(tag.."/tick",action)
            task.wait(interval)
        end
    end)
    if thread then table.insert(workers,thread); log(tag,true) end
end
local lifecycleKey="ChorusFlickerRobustStop"
local lifecycleEnv=_G
if type(getgenv)=="function" then
    local ok, env=attempt("Runtime/environment",getgenv)
    if ok and type(env)=="table" then lifecycleEnv=env end
end
attempt("Runtime/previous",function()
    local previous=lifecycleEnv[lifecycleKey]
    if type(previous)=="function" then previous() end
end)
stop=function()
    if not running then return end
    running=false
    attempt("Cleanup/camera",finish)
    attempt("Cleanup/prefs",flushPrefs)
    local run=service("RunService")
    if run then
        attempt("Cleanup/render/pre",function() run:UnbindFromRenderStep(RenderName) end)
        attempt("Cleanup/render/post",function() run:UnbindFromRenderStep(VerifyName) end)
    end
    disconnectAll(renderConnections); disconnectAll(connections); disposeUI()
    for _,thread in ipairs(workers) do
        if thread~=coroutine.running() then attempt("Cleanup/thread",task.cancel,thread) end
    end
    attempt("Cleanup/environment",function() if lifecycleEnv[lifecycleKey]==stop then lifecycleEnv[lifecycleKey]=nil end end)
    log("Encerrado",true)
end
attempt("Runtime/register",function() lifecycleEnv[lifecycleKey]=stop end)

-- Independent UI worker. Rebuilds the main interface if it is removed.
repeatTask("Worker/UI",1,function()
    local valid=gui and gui.Parent and guiState and guiState.flick and guiState.flick.Parent==gui
    if not valid then buildUI() end
end)
local prefsReady=false
repeatTask("Worker/Prefs",2,function()
    if not prefsReady then prefsReady=setupPrefs() end
end)
repeatTask("Worker/RolesEvent",1,function() updateRoleRemote() end)
repeatTask("Worker/RolesQuery",0.65,function() pollRoles() end)
repeatTask("Worker/Camera",1,function() if not renderReady then bindCamera() end end)
-- Keyboard is an independent trigger if UI is temporarily unavailable.
local inputReady=false
repeatTask("Worker/Input",2,function()
    if inputReady then return end
    local input=service("UserInputService")
    if not input then return end
    local connection=link(connections,"Input/F",input.InputBegan,function(key,processed)
        if not processed and key.KeyCode==Enum.KeyCode.F and not input:GetFocusedTextBox() then requestFlick() end
    end)
    inputReady=connection~=nil
end)
log("Runtime",true,"iniciado")
