--[[
    aimbot.lua — universal aimbot add-on for gui-library (iOS 26 liquid glass UI).
    No game-specific offsets: reads live Player / NPC characters, the active
    Camera and the viewport, so it works across most Roblox places.

    Load:
        loadstring(game:HttpGet("https://raw.githubusercontent.com/kirty65/aimbot/main/aimbot.lua"))()

    Requires gui-library (fetched below from its own repo, never modified):
        https://raw.githubusercontent.com/kirty65/gui-library/main/gui_library.lua

    Targeting: FOV (nearest to crosshair inside the radius) or Distance
    (nearest target in front of the camera within max distance). Target part:
    Head, Body (UpperTorso / Torso / LowerTorso) or HumanoidRootPart.
    Aim methods: Camera CFrame (locks the camera on the target part, applied
    after the game camera via BindToRenderStep at Camera priority + 1) or
    Mouse move (mousemoverel toward the target for cursor-driven games).
    Smoothness scales how fast the aim converges; frame-rate independent.

    Team check matches the ESP: Team object, team attributes, team Value
    objects and non-default Player.TeamColor. NPC humanoid targets are tracked
    with a bounded BFS scan. Optional wall check raycasts the camera -> target.
]]

local REPO = "https://raw.githubusercontent.com/kirty65/gui-library/main/"
local Library = loadstring(game:HttpGet(REPO .. "gui_library.lua"))()

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UIS = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local LocalPlayer = Players.LocalPlayer

-- Config mirrored from the UI ------------------------------------------------------------------------------------------
local Cfg = {
    Enabled = false,
    Activation = "Hold key",       -- "Hold key" | "Toggle key" | "Always"
    TeamCheck = true,
    TargetNPCs = true,
    WallCheck = false,
    ShowFOV = true,
    TargetMode = "FOV",            -- "FOV" | "Distance"
    TargetPart = "Head",           -- "Head" | "Body" | "HumanoidRootPart"
    FOV = 160,
    MaxDistance = 500,
    Smoothness = 8,
    Method = "Camera CFrame",      -- "Camera CFrame" | "Mouse move"
}

local TEAM_REFRESH = 0.5
local NPC_SCAN_INTERVAL = 2
local NPC_SCAN_BUDGET = 400
local MAX_NPC_TARGETS = 24

local holdingKey = false
local toggledOn = false

-- UI -------------------------------------------------------------------------------------------------------------------
local Window = Library:CreateWindow({
    Title = "Aimbot",
    Author = "universal · any game",
    Icon = "◎",
    Footer = "RightShift to hide · MB2 holds aim",
    Size = UDim2.fromOffset(720, 480),
    AutoShow = true,
})

local Tab = Window:AddTab("Aimbot")
local Main = Tab:AddGroupbox({ Name = "Aimbot", Side = "Left" })
local TargetBox = Tab:AddGroupbox({ Name = "Target", Side = "Right" })
local AimBox = Tab:AddGroupbox({ Name = "Aim", Side = "Right" })

local enabledToggle = Main:AddToggle("Aim_Enabled", { Text = "Enable aimbot", Default = false })
enabledToggle:OnChanged(function(v) Cfg.Enabled = v == true end)

local keyPicker = enabledToggle:AddKeyPicker("Aim_Key", { Default = "MB2", Mode = "Hold" })

Main:AddDropdown("Aim_Activation", {
    Text = "Activation",
    Values = { "Hold key", "Toggle key", "Always" },
    Default = "Hold key",
}):OnChanged(function(v)
    Cfg.Activation = tostring(v)
    holdingKey = false
    toggledOn = false
end)
Main:AddToggle("Aim_TeamCheck", { Text = "Team check", Default = true }):OnChanged(function(v) Cfg.TeamCheck = v == true end)
Main:AddToggle("Aim_NPCs", { Text = "Target NPCs", Default = true }):OnChanged(function(v) Cfg.TargetNPCs = v == true end)
Main:AddToggle("Aim_WallCheck", { Text = "Wall check", Default = false }):OnChanged(function(v) Cfg.WallCheck = v == true end)
Main:AddToggle("Aim_FOVCircle", { Text = "Show FOV circle", Default = true }):OnChanged(function(v) Cfg.ShowFOV = v == true end)

TargetBox:AddDropdown("Aim_TargetMode", {
    Text = "Target mode",
    Values = { "FOV", "Distance" },
    Default = "FOV",
}):OnChanged(function(v) Cfg.TargetMode = tostring(v) end)
TargetBox:AddDropdown("Aim_TargetPart", {
    Text = "Target part",
    Values = { "Head", "Body", "HumanoidRootPart" },
    Default = "Head",
}):OnChanged(function(v) Cfg.TargetPart = tostring(v) end)
TargetBox:AddSlider("Aim_FOV", { Text = "FOV radius", Default = 160, Min = 10, Max = 800, Rounding = 0, Suffix = " px" })
    :OnChanged(function(v) Cfg.FOV = tonumber(v) or 160 end)
TargetBox:AddSlider("Aim_MaxDistance", { Text = "Max distance", Default = 500, Min = 10, Max = 3000, Rounding = 0, Suffix = " studs" })
    :OnChanged(function(v) Cfg.MaxDistance = tonumber(v) or 500 end)

AimBox:AddDropdown("Aim_Method", {
    Text = "Aim method",
    Values = { "Camera CFrame", "Mouse move" },
    Default = "Camera CFrame",
}):OnChanged(function(v)
    Cfg.Method = tostring(v)
    if Cfg.Method == "Mouse move" and not mousemoverel then
        Library:Notify({ Title = "Aimbot", Description = "mousemoverel not found in this executor. Camera CFrame still works." })
    end
end)
AimBox:AddSlider("Aim_Smooth", { Text = "Smoothness", Default = 8, Min = 1, Max = 100, Rounding = 0 })
    :OnChanged(function(v) Cfg.Smoothness = tonumber(v) or 8 end)

-- Key activation -------------------------------------------------------------------------------------------------------
local function bindKeyName()
    local v = keyPicker.Value
    if typeof(v) == "EnumItem" then return v.Name end
    return v
end

local function inputMatchesKey(input, key)
    if not key or key == "None" then return false end
    if key == "MB1" then
        return input.UserInputType == Enum.UserInputType.MouseButton1
    elseif key == "MB2" then
        return input.UserInputType == Enum.UserInputType.MouseButton2
    end
    return input.UserInputType == Enum.UserInputType.Keyboard and input.KeyCode.Name == key
end

keyPicker:OnChanged(function()
    holdingKey = false
    toggledOn = false
end)

local function isActive()
    if not Cfg.Enabled or Library.Unloaded then return false end
    local act = Cfg.Activation
    if act == "Always" then return true end
    if act == "Toggle key" then return toggledOn end
    return holdingKey
end

-- Team check -----------------------------------------------------------------------------------------------------------
-- Same signature sources as the ESP: Team object, team attributes on Player
-- / Character, team Value objects under Player / Character (or one folder),
-- and non-default Player.TeamColor. Cached per player for half a second.
local TEAM_ATTRS = {
    "Team", "TeamId", "TeamName", "TeamColor", "TeamColorName",
    "Side", "Faction", "Allegiance",
}
local TEAM_VALUE_NAMES = {
    Team = true, TeamId = true, TeamName = true, TeamColor = true,
    TeamColorName = true, Side = true, Faction = true, Allegiance = true,
}
local DEFAULT_TEAM_COLORS = { ["White"] = true, ["Medium stone grey"] = true }

local function readValueObj(obj)
    local ok, v = pcall(function() return obj.Value end)
    if ok then return v end
    return nil
end

local function scanTeamValues(root)
    if not root then return nil, nil end
    local checked = 0
    for _, c in ipairs(root:GetChildren()) do
        checked += 1
        if checked > 30 then break end
        if c:IsA("ValueBase") and TEAM_VALUE_NAMES[c.Name] then
            local v = readValueObj(c)
            if v ~= nil and v ~= false then return c.Name, v end
        elseif c:IsA("Folder") or c:IsA("Configuration") then
            local n = 0
            for _, cc in ipairs(c:GetChildren()) do
                n += 1
                if n > 30 then break end
                if cc:IsA("ValueBase") and TEAM_VALUE_NAMES[cc.Name] then
                    local v = readValueObj(cc)
                    if v ~= nil and v ~= false then return cc.Name, v end
                end
            end
        end
    end
    return nil, nil
end

local function readTeam(plr, char)
    local team = plr.Team
    if team ~= nil then
        return "Team", team
    end
    for _, a in ipairs(TEAM_ATTRS) do
        local v = plr:GetAttribute(a)
        if v ~= nil and v ~= false then return "Attr:" .. a, v end
    end
    if char then
        for _, a in ipairs(TEAM_ATTRS) do
            local v = char:GetAttribute(a)
            if v ~= nil and v ~= false then return "Attr:" .. a, v end
        end
    end
    local k, v = scanTeamValues(plr)
    if k then return "Val:" .. k, v end
    if char then
        k, v = scanTeamValues(char)
        if k then return "Val:" .. k, v end
    end
    local tc = plr.TeamColor
    if tc ~= nil and not DEFAULT_TEAM_COLORS[tc.Name] then
        return "TeamColor", tc
    end
    return nil, nil
end

local function isSameTeam(k1, v1, k2, v2)
    if k1 == nil or k2 == nil then return false end
    return k1 == k2 and v1 == v2
end

local teamCache = {}
local function cachedTeam(plr, now)
    local c = teamCache[plr]
    if c and now < c.at then return c.k, c.v end
    local k, v = readTeam(plr, plr.Character)
    teamCache[plr] = { at = now + TEAM_REFRESH, k = k, v = v }
    return k, v
end

local lpTeamAt, lpTeamKey, lpTeamVal, lpTeamObj = 0, nil, nil, nil
local function getLocalTeam(now)
    local curTeam = LocalPlayer.Team
    if now >= lpTeamAt or curTeam ~= lpTeamObj then
        lpTeamAt = now + TEAM_REFRESH
        lpTeamObj = curTeam
        lpTeamKey, lpTeamVal = readTeam(LocalPlayer, LocalPlayer.Character)
    end
    return lpTeamKey, lpTeamVal
end

-- Target resolution ----------------------------------------------------------------------------------------------------
local BODY_ORDER = { "UpperTorso", "Torso", "LowerTorso" }

local function resolveAimPart(model, mode)
    if mode == "Head" then
        local head = model:FindFirstChild("Head") or model:FindFirstChild("Head", true)
        if head and head:IsA("BasePart") then return head end
    elseif mode == "Body" then
        for _, n in ipairs(BODY_ORDER) do
            local p = model:FindFirstChild(n) or model:FindFirstChild(n, true)
            if p and p:IsA("BasePart") then return p end
        end
    end
    local root = model:FindFirstChild("HumanoidRootPart")
    if root and root:IsA("BasePart") then return root end
    local prim = model.PrimaryPart
    if prim and prim.Parent ~= nil then return prim end
    return model:FindFirstChildWhichIsA("BasePart")
end

-- NPC tracking: bounded BFS for non-player Humanoid models, nearest cap. -----------------------------------------------------------------
local npcTargets = {}
local npcScanAt = 0

local function refreshNpcTargets(origin)
    local chars = {}
    for _, p in ipairs(Players:GetPlayers()) do
        if p.Character then chars[p.Character] = true end
    end
    local queue = {}
    local head, tail = 1, 0
    for _, c in ipairs(Workspace:GetChildren()) do
        tail += 1
        queue[tail] = c
    end
    local candidates = {}
    local visited = 0
    while head <= tail and visited < NPC_SCAN_BUDGET do
        local inst = queue[head]
        head += 1
        visited += 1
        if inst.Parent ~= nil and not chars[inst] then
            if inst:IsA("Model") and inst:FindFirstChildOfClass("Humanoid") then
                local ok, pivot = pcall(function() return inst:GetPivot().Position end)
                if ok and pivot then
                    candidates[#candidates + 1] = { inst = inst, d = (pivot - origin).Magnitude }
                end
            elseif inst:IsA("Folder") or inst:IsA("Model") then
                local n = 0
                for _, c in ipairs(inst:GetChildren()) do
                    if not chars[c] and (c:IsA("Folder") or c:IsA("Model")) then
                        n += 1
                        if n > 100 then break end
                        tail += 1
                        queue[tail] = c
                    end
                end
            end
        end
    end
    table.sort(candidates, function(a, b) return a.d < b.d end)
    local set = {}
    local limit = math.min(#candidates, MAX_NPC_TARGETS)
    for i = 1, limit do
        set[candidates[i].inst] = true
    end
    npcTargets = set
end

-- Target search --------------------------------------------------------------------------------------------------------
local function findTarget(cam, now)
    local camCF = cam.CFrame
    local camPos = camCF.Position
    local vp = cam.ViewportSize
    local cx, cy = vp.X * 0.5, vp.Y * 0.5
    local fov = Cfg.FOV
    local maxDist = Cfg.MaxDistance
    local wantPart = Cfg.TargetPart
    local modeFov = Cfg.TargetMode == "FOV"
    local teamCheck = Cfg.TeamCheck
    local wallCheck = Cfg.WallCheck
    local lpK, lpV
    if teamCheck then lpK, lpV = getLocalTeam(now) end

    local rayParams
    local function getRayParams()
        if rayParams then return rayParams end
        local rp = RaycastParams.new()
        local ok = pcall(function() rp.FilterType = Enum.RaycastFilterType.Exclude end)
        if not ok then pcall(function() rp.FilterType = Enum.RaycastFilterType.Blacklist end) end
        rp.IgnoreWater = true
        local filter = {}
        for _, p in ipairs(Players:GetPlayers()) do
            if p.Character then filter[#filter + 1] = p.Character end
        end
        for m in pairs(npcTargets) do
            filter[#filter + 1] = m
        end
        rp.FilterDescendantsInstances = filter
        rayParams = rp
        return rp
    end

    local function wallBlocked(from, to)
        local dir = to - from
        if dir.Magnitude < 0.1 then return false end
        local ok, res = pcall(function() return Workspace:Raycast(from, dir, getRayParams()) end)
        if not ok then return false end
        return res ~= nil
    end

    local bestPos, bestScore
    local function consider(model)
        local hum = model:FindFirstChildOfClass("Humanoid")
        if not hum or hum.Health <= 0 then return end
        local part = resolveAimPart(model, wantPart)
        if not part or part.Parent == nil then return end
        local aimPos = part.Position
        local dx, dy, dz = aimPos.X - camPos.X, aimPos.Y - camPos.Y, aimPos.Z - camPos.Z
        local dist = math.sqrt(dx * dx + dy * dy + dz * dz)
        if dist < 1 or dist > maxDist then return end
        local sp = cam:WorldToViewportPoint(aimPos)
        if sp.Z <= 0 then return end
        local sdx, sdy = sp.X - cx, sp.Y - cy
        local screenDist = math.sqrt(sdx * sdx + sdy * sdy)
        if modeFov and screenDist > fov then return end
        local score = modeFov and screenDist or dist
        if bestScore and score >= bestScore then return end
        if wallCheck and wallBlocked(camPos, aimPos) then return end
        bestScore = score
        bestPos = aimPos
    end

    for _, plr in ipairs(Players:GetPlayers()) do
        if plr.UserId ~= LocalPlayer.UserId then
            local skip = false
            if teamCheck then
                local k, v = cachedTeam(plr, now)
                if isSameTeam(k, v, lpK, lpV) then skip = true end
            end
            if not skip then
                local char = plr.Character
                if char then consider(char) end
            end
        end
    end

    if Cfg.TargetNPCs then
        for model in pairs(npcTargets) do
            if model.Parent ~= nil then consider(model) end
        end
    end

    return bestPos
end

-- FOV circle -----------------------------------------------------------------------------------------------------------
local fovDrawing, fovFrame, fovFrameGui
local fovLastPos, fovLastRadius

local function ensureFovVisual()
    if fovDrawing or fovFrame then return end
    if Drawing and Drawing.new then
        local ok, circle = pcall(function()
            local c = Drawing.new("Circle")
            c.Color = Color3.fromRGB(255, 255, 255)
            c.Thickness = 1.5
            c.Transparency = 0.85
            c.Filled = false
            c.NumSides = 48
            c.Visible = false
            return c
        end)
        if ok and circle then
            fovDrawing = circle
            return
        end
    end
    local parent
    if gethui then
        local ok, h = pcall(gethui)
        if ok and h then parent = h end
    end
    if not parent then parent = LocalPlayer:FindFirstChild("PlayerGui") end
    if not parent then return end
    local gui = Instance.new("ScreenGui")
    gui.Name = "Library_Aimbot_FOV"
    gui.IgnoreGuiInset = true
    gui.ResetOnSpawn = false
    gui.DisplayOrder = 998
    gui.Parent = parent
    local frame = Instance.new("Frame")
    frame.AnchorPoint = Vector2.new(0.5, 0.5)
    frame.BackgroundTransparency = 1
    frame.BorderSizePixel = 0
    frame.Visible = false
    frame.Parent = gui
    local corner = Instance.new("UICorner")
    corner.CornerRadius = UDim.new(1, 0)
    corner.Parent = frame
    local stroke = Instance.new("UIStroke")
    stroke.Thickness = 1.5
    stroke.Color = Color3.fromRGB(255, 255, 255)
    stroke.Transparency = 0.15
    stroke.Parent = frame
    fovFrameGui = gui
    fovFrame = frame
end

local function updateFovVisual(cam)
    local show = cam ~= nil and Cfg.Enabled and Cfg.ShowFOV and not Library.Unloaded
    if show then ensureFovVisual() end
    if fovDrawing then
        if fovDrawing.Visible ~= show then fovDrawing.Visible = show end
        if show then
            local vp = cam.ViewportSize
            local cx, cy = vp.X * 0.5, vp.Y * 0.5
            if fovLastPos == nil or fovLastPos.X ~= cx or fovLastPos.Y ~= cy then
                fovLastPos = Vector2.new(cx, cy)
                fovDrawing.Position = fovLastPos
            end
            if fovLastRadius ~= Cfg.FOV then
                fovLastRadius = Cfg.FOV
                fovDrawing.Radius = Cfg.FOV
            end
        end
    end
    if fovFrame then
        if fovFrameGui and fovFrameGui.Parent == nil then
            fovFrameGui = nil
            fovFrame = nil
            return
        end
        if fovFrame.Visible ~= show then fovFrame.Visible = show end
        if show then
            local vp = cam.ViewportSize
            local diameter = math.max(2, math.floor(Cfg.FOV * 2))
            fovFrame.Position = UDim2.fromOffset(math.floor(vp.X * 0.5), math.floor(vp.Y * 0.5))
            fovFrame.Size = UDim2.fromOffset(diameter, diameter)
        end
    end
end

-- Aim application ------------------------------------------------------------------------------------------------------
local function applyCameraAim(cam, aimPos, alpha)
    local camCF = cam.CFrame
    local dir = aimPos - camCF.Position
    if dir.Magnitude < 0.05 then return end
    local desired = CFrame.lookAt(camCF.Position, aimPos)
    cam.CFrame = camCF:Lerp(desired, alpha)
end

local function applyMouseAim(cam, aimPos, alpha)
    if not mousemoverel then return end
    local sp = cam:WorldToViewportPoint(aimPos)
    if sp.Z <= 0 then return end
    local vp = cam.ViewportSize
    local dx = sp.X - vp.X * 0.5
    local dy = sp.Y - vp.Y * 0.5
    if math.abs(dx) < 0.2 and math.abs(dy) < 0.2 then return end
    pcall(mousemoverel, dx * alpha, dy * alpha)
end

-- Render loop ----------------------------------------------------------------------------------------------------------
local RENDER_NAME = "UniversalAimbot_Render"

local function onRender(dt)
    if Library.Unloaded then return end
    local cam = Workspace.CurrentCamera
    if not Cfg.Enabled then
        updateFovVisual(nil)
        return
    end
    updateFovVisual(cam)
    if not cam then return end

    local now = os.clock()
    if Cfg.TargetNPCs then
        if now >= npcScanAt then
            npcScanAt = now + NPC_SCAN_INTERVAL
            refreshNpcTargets(cam.CFrame.Position)
        end
    end

    if not isActive() then return end
    local aimPos = findTarget(cam, now)
    if not aimPos then return end

    local step = math.clamp(tonumber(dt) or 0.016, 0, 0.1)
    local smooth = math.clamp(Cfg.Smoothness, 1, 100)
    local alpha = math.clamp(step * (60 / smooth), 0, 1)
    if Cfg.Method == "Mouse move" then
        applyMouseAim(cam, aimPos, alpha)
    else
        applyCameraAim(cam, aimPos, alpha)
    end
end

local usedBind = pcall(function()
    RunService:BindToRenderStep(RENDER_NAME, Enum.RenderPriority.Camera.Value + 1, onRender)
end)
local fallbackConn
if not usedBind then
    fallbackConn = RunService.RenderStepped:Connect(onRender)
end

-- Input wiring / teardown ----------------------------------------------------------------------------------------------
local conns = {}
table.insert(conns, UIS.InputBegan:Connect(function(input)
    if Library.Unloaded then return end
    if UIS:GetFocusedTextBox() then return end
    if inputMatchesKey(input, bindKeyName()) then
        holdingKey = true
        if Cfg.Activation == "Toggle key" then
            toggledOn = not toggledOn
        end
    end
end))
table.insert(conns, UIS.InputEnded:Connect(function(input)
    if inputMatchesKey(input, bindKeyName()) then
        holdingKey = false
    end
end))
table.insert(conns, Players.PlayerRemoving:Connect(function(plr)
    teamCache[plr] = nil
end))

Library:OnUnload(function()
    if usedBind then
        pcall(function() RunService:UnbindFromRenderStep(RENDER_NAME) end)
    end
    if fallbackConn then
        pcall(function() fallbackConn:Disconnect() end)
        fallbackConn = nil
    end
    for _, c in ipairs(conns) do
        pcall(function() c:Disconnect() end)
    end
    conns = {}
    if fovDrawing then
        pcall(function() fovDrawing:Remove() end)
        fovDrawing = nil
    end
    if fovFrameGui then
        pcall(function() fovFrameGui:Destroy() end)
        fovFrameGui = nil
        fovFrame = nil
    end
    teamCache = {}
    npcTargets = {}
end)
