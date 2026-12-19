--[[
	LagBall para Blue Lock Rivals
	--------------------------------
	Objetivo: que la pelota se perciba más lenta al acercarse a tu personaje,
	dándote más tiempo de reacción para moverte, esquivar o patear.

	Contiene:
	  1. Ajustes de física (escala la velocidad de la pelota al entrar en rango)
	  2. Interpolación de movimiento (buffer de posiciones + CFrame retrasado)
	  3. Procesamiento de paquetes de red (cola de muestras con ping/jitter simulados)
	  4. Configuraciones de rendimiento (FPS adaptativo, escaneo espaciado)

	Modos:
	  "Velocity"     -> solo frena la velocidad (recomendado, el más estable)
	  "Interpolate"  -> solo aplica el CFrame retrasado (requiere network ownership)
	  "Both"         -> velocidad + interpolación (efecto más fuerte)

	Teclas: F8 activar/pausar · F9 descargar el script

	Configuración externa opcional (solo ejecutores con readfile/isfile):
	  Crea "LagBallConfig.json" junto al script con la misma estructura
	  que la tabla Config de abajo y se cargará automáticamente.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local HttpService = game:GetService("HttpService")

local LocalPlayer = Players.LocalPlayer
if not LocalPlayer then
	warn("[LagBall] Este script debe ejecutarse en el cliente (LocalScript / executor).")
	return
end

local CONFIG_FILE = "LagBallConfig.json"
local RENDER_STEP_NAME = "LagBallRender"

--------------------------------------------------
-- CONFIG (equivalente al JSON)
--------------------------------------------------
local Config = {
	Enabled = true,
	ToggleKey = Enum.KeyCode.F8,
	UnloadKey = Enum.KeyCode.F9,
	Mode = "Velocity", -- "Velocity" | "Interpolate" | "Both"

	Physics = {
		TriggerRadius = 18, -- studs: distancia a la que empieza el efecto
		MinBallSpeed = 16, -- velocidad mínima de la pelota para activarlo
		SlowFactor = 0.38, -- velocidad al estar pegado a la pelota (0.38 = 38%)
		ScaleAngularVelocity = true, -- frena también el giro/spin
	},

	Interpolation = {
		BaseDelay = 0.15, -- retraso visual base (segundos)
		ExtraDelayByDistance = 0.10, -- retraso extra conforme la pelota se acerca
		MaxDelay = 0.32, -- tope del retraso
		BufferSize = 140, -- máx. muestras en la cola
		ApplyToBall = true, -- Interpolate: aplicar el CFrame retrasado a la pelota real
	},

	Network = {
		SimulatedPing = 0, -- ms extra de retraso simulado en la cola de paquetes
		Jitter = 0.015, -- variación aleatoria del retraso (segundos)
	},

	Performance = {
		ScanInterval = 0.08, -- segundos entre búsquedas de la pelota
		Adaptive = true, -- reduce trabajo si bajan los FPS
		LowFpsThreshold = 45,
		LowFpsBufferSize = 70,
	},

	Visual = {
		ShowBoxWhenClose = true, -- recuadro naranja sobre la pelota al activarse
		ShowRadius = false, -- esfera que muestra el TriggerRadius
	},
}

local function deepMerge(dst, src)
	if type(src) ~= "table" then
		return dst
	end
	for key, value in pairs(src) do
		if type(value) == "table" and type(dst[key]) == "table" then
			deepMerge(dst[key], value)
		else
			dst[key] = value
		end
	end
	return dst
end

if typeof(readfile) == "function" and typeof(isfile) == "function" then
	local ok, data = pcall(function()
		if isfile(CONFIG_FILE) then
			return readfile(CONFIG_FILE)
		end
	end)
	if ok and data then
		local okDecode, decoded = pcall(function()
			return HttpService:JSONDecode(data)
		end)
		if okDecode and decoded then
			deepMerge(Config, decoded)
			print("[LagBall] Configuración cargada desde " .. CONFIG_FILE)
		end
	end
end

-- El JSON puede pisar las teclas con strings: se restauran si no son EnumItem.
if typeof(Config.ToggleKey) ~= "EnumItem" then
	Config.ToggleKey = Enum.KeyCode.F8
end
if typeof(Config.UnloadKey) ~= "EnumItem" then
	Config.UnloadKey = Enum.KeyCode.F9
end
if Config.Mode ~= "Velocity" and Config.Mode ~= "Interpolate" and Config.Mode ~= "Both" then
	Config.Mode = "Velocity"
end

--------------------------------------------------
-- ESTADO
--------------------------------------------------
local State = {
	Enabled = Config.Enabled,
	Unloaded = false,
	Ball = nil,
	SavedVelocity = nil,
	SavedAngularVelocity = nil,
	WasSlowing = false,
	SmoothProximity = 0, -- 0 lejos · 1 pegado a la pelota
	EffectiveDelay = Config.Interpolation.BaseDelay,
	Distance = math.huge,
	BallSpeed = 0,
	IsClose = false,
	IsOwner = false,
	Buffer = {}, -- cola de paquetes: { Time, CFrame, Velocity }
	LastRealCFrame = nil, -- última posición "real" estimada (sin el retraso aplicado)
	LastAppliedCFrame = nil, -- último CFrame retrasado que escribimos en la pelota
	FpsEma = 60,
	LastScan = 0,
	ScanCount = 0,
}

local Connections = {}

--------------------------------------------------
-- HELPERS
--------------------------------------------------
local function getRootPart()
	local character = LocalPlayer.Character
	if not character then
		return nil
	end
	return character:FindFirstChild("HumanoidRootPart")
end

local BALL_NAMES = { "Ball", "Football", "SoccerBall", "Pelota", "Bola" }

local function findBall(includeFallback)
	for _, name in ipairs(BALL_NAMES) do
		local direct = workspace:FindFirstChild(name)
		if direct and direct:IsA("BasePart") then
			return direct
		end
		local nested = workspace:FindFirstChild(name, true)
		if nested and nested:IsA("BasePart") then
			return nested
		end
	end

	for _, folderName in ipairs({ "Balls", "Footballs", "SoccerBalls" }) do
		local folder = workspace:FindFirstChild(folderName, true)
		if folder then
			for _, child in ipairs(folder:GetChildren()) do
				if child:IsA("BasePart") then
					return child
				end
			end
		end
	end

	-- Fallback caro a propósito: solo cada cierto número de escaneos.
	if includeFallback then
		for _, inst in ipairs(workspace:GetDescendants()) do
			if inst:IsA("BasePart") and string.find(string.lower(inst.Name), "ball", 1, true) then
				return inst
			end
		end
	end

	return nil
end

local function restoreBallVelocity()
	local ball = State.Ball
	if ball and ball.Parent and State.SavedVelocity then
		local savedVelocity = State.SavedVelocity
		local savedAngular = State.SavedAngularVelocity
		pcall(function()
			ball.AssemblyLinearVelocity = savedVelocity
			if savedAngular then
				ball.AssemblyAngularVelocity = savedAngular
			end
		end)
	end
	State.SavedVelocity = nil
	State.SavedAngularVelocity = nil
	State.WasSlowing = false
	State.SmoothProximity = 0
end

local function setBall(newBall)
	if State.Ball == newBall then
		return
	end
	restoreBallVelocity() -- restaura la pelota anterior si estaba frenada
	State.Ball = newBall
	State.Buffer = {}
	State.LastRealCFrame = nil
	State.LastAppliedCFrame = nil
	State.EffectiveDelay = Config.Interpolation.BaseDelay
	State.IsClose = false
	State.IsOwner = false
end

local function updateOwnership(ball)
	if not ball then
		State.IsOwner = false
		return false
	end
	local ok, owner = pcall(function()
		return ball:GetNetworkOwner()
	end)
	State.IsOwner = ok and owner == LocalPlayer
	return State.IsOwner
end

local function isApproaching(ballPosition, velocity, rootPosition)
	if velocity.Magnitude < 0.01 then
		return false
	end
	local toPlayer = rootPosition - ballPosition
	if toPlayer.Magnitude < 0.01 then
		return true
	end
	return velocity.Unit:Dot(toPlayer.Unit) > 0.25
end

local function computeTargetDelay(distance)
	local radius = math.max(Config.Physics.TriggerRadius, 1)
	local proximity = 1 - math.clamp(distance / radius, 0, 1)
	local delay = Config.Interpolation.BaseDelay
		+ Config.Interpolation.ExtraDelayByDistance * proximity
		+ (Config.Network.SimulatedPing or 0) / 1000
	return math.clamp(delay, 0, Config.Interpolation.MaxDelay)
end

--------------------------------------------------
-- RED: cola de paquetes / buffer de posiciones
--------------------------------------------------
local function pushSample(cframe, velocity, timestamp)
	local buffer = State.Buffer

	table.insert(buffer, {
		Time = timestamp,
		CFrame = cframe,
		Velocity = velocity,
	})

	local maxSamples = Config.Interpolation.BufferSize
	if Config.Performance.Adaptive and State.FpsEma < Config.Performance.LowFpsThreshold then
		maxSamples = math.min(maxSamples, Config.Performance.LowFpsBufferSize)
	end
	while #buffer > maxSamples do
		table.remove(buffer, 1)
	end

	local cutoff = timestamp - (Config.Interpolation.MaxDelay + 0.25)
	while buffer[1] and buffer[1].Time < cutoff do
		table.remove(buffer, 1)
	end
end

local function sampleDelayed(targetTime)
	local buffer = State.Buffer
	if #buffer == 0 then
		return nil
	end
	if targetTime <= buffer[1].Time then
		return buffer[1].CFrame
	end
	if targetTime >= buffer[#buffer].Time then
		return buffer[#buffer].CFrame
	end
	for i = #buffer - 1, 1, -1 do
		local a = buffer[i]
		local b = buffer[i + 1]
		if targetTime >= a.Time and targetTime <= b.Time then
			local alpha = math.clamp((targetTime - a.Time) / math.max(b.Time - a.Time, 0.000001), 0, 1)
			return a.CFrame:Lerp(b.CFrame, alpha)
		end
	end
	return buffer[#buffer].CFrame
end

--------------------------------------------------
-- VISUALES AUXILIARES (locales, no se replican)
--------------------------------------------------
local selectionBox = Instance.new("BoxHandleAdornment")
selectionBox.Name = "LagBallBox"
selectionBox.AlwaysOnTop = true
selectionBox.Transparency = 0.55
selectionBox.Color3 = Color3.fromRGB(255, 150, 40)
selectionBox.ZIndex = 10
selectionBox.Parent = workspace

local radiusPart = Instance.new("Part")
radiusPart.Name = "LagBallRadius"
radiusPart.Shape = Enum.PartType.Ball
radiusPart.Anchored = true
radiusPart.CanCollide = false
radiusPart.CanQuery = false
radiusPart.CanTouch = false
radiusPart.Material = Enum.Material.ForceField
radiusPart.Transparency = 0.88
radiusPart.Color = Color3.fromRGB(255, 170, 60)
radiusPart.Size = Vector3.one * (Config.Physics.TriggerRadius * 2)
radiusPart.Parent = workspace

local function updateVisuals(ball, isClose)
	if ball and isClose and Config.Visual.ShowBoxWhenClose then
		selectionBox.Adornee = ball
		selectionBox.Size = ball.Size + Vector3.one * 0.3
		selectionBox.Visible = true
	else
		selectionBox.Visible = false
	end

	if ball and Config.Visual.ShowRadius and State.Enabled then
		local diameter = Config.Physics.TriggerRadius * 2
		radiusPart.Size = Vector3.new(diameter, diameter, diameter)
		radiusPart.CFrame = CFrame.new(ball.Position)
		radiusPart.Transparency = 0.88
	else
		radiusPart.Transparency = 1
	end
end

--------------------------------------------------
-- UI
--------------------------------------------------
local playerGui = LocalPlayer:WaitForChild("PlayerGui")

local gui = Instance.new("ScreenGui")
gui.Name = "LagBallGui"
gui.ResetOnSpawn = false
gui.DisplayOrder = 999
gui.Parent = playerGui

local mainFrame = Instance.new("Frame")
mainFrame.Size = UDim2.new(0, 272, 0, 252)
mainFrame.Position = UDim2.new(0, 16, 0, 140)
mainFrame.BackgroundColor3 = Color3.fromRGB(22, 22, 28)
mainFrame.BorderSizePixel = 0
mainFrame.Active = true
mainFrame.Parent = gui

local titleFrame = Instance.new("Frame")
titleFrame.Size = UDim2.new(1, 0, 0, 30)
titleFrame.BackgroundColor3 = Color3.fromRGB(35, 35, 46)
titleFrame.BorderSizePixel = 0
titleFrame.Active = true
titleFrame.Parent = mainFrame

local titleLabel = Instance.new("TextLabel")
titleLabel.Size = UDim2.new(1, -40, 1, 0)
titleLabel.Position = UDim2.new(0, 10, 0, 0)
titleLabel.BackgroundTransparency = 1
titleLabel.Text = "LagBall · Blue Lock Rivals"
titleLabel.TextColor3 = Color3.fromRGB(255, 255, 255)
titleLabel.Font = Enum.Font.GothamBold
titleLabel.TextSize = 14
titleLabel.TextXAlignment = Enum.TextXAlignment.Left
titleLabel.Parent = titleFrame

local minimizeButton = Instance.new("TextButton")
minimizeButton.Size = UDim2.new(0, 28, 0, 22)
minimizeButton.Position = UDim2.new(1, -32, 0, 4)
minimizeButton.BackgroundColor3 = Color3.fromRGB(55, 55, 70)
minimizeButton.BorderSizePixel = 0
minimizeButton.Text = "-"
minimizeButton.TextColor3 = Color3.fromRGB(255, 255, 255)
minimizeButton.Font = Enum.Font.GothamBold
minimizeButton.TextSize = 16
minimizeButton.Parent = titleFrame

local bodyFrame = Instance.new("Frame")
bodyFrame.Size = UDim2.new(1, 0, 1, -30)
bodyFrame.Position = UDim2.new(0, 0, 0, 30)
bodyFrame.BackgroundTransparency = 1
bodyFrame.Parent = mainFrame

local statusLabel = Instance.new("TextLabel")
statusLabel.Size = UDim2.new(1, -16, 0, 52)
statusLabel.Position = UDim2.new(0, 8, 0, 8)
statusLabel.BackgroundTransparency = 1
statusLabel.Text = "cargando..."
statusLabel.TextColor3 = Color3.fromRGB(200, 210, 225)
statusLabel.Font = Enum.Font.Code
statusLabel.TextSize = 12
statusLabel.TextXAlignment = Enum.TextXAlignment.Left
statusLabel.TextYAlignment = Enum.TextYAlignment.Top
statusLabel.Parent = bodyFrame

local function addCorner(inst, radius)
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, radius or 8)
	corner.Parent = inst
end
addCorner(mainFrame, 10)
addCorner(titleFrame, 10)
addCorner(minimizeButton, 6)

local uiRefreshers = {}

local function createStepRow(yPosition, name, getText, onMinus, onPlus)
	local label = Instance.new("TextLabel")
	label.Size = UDim2.new(1, -96, 0, 24)
	label.Position = UDim2.new(0, 8, 0, yPosition)
	label.BackgroundTransparency = 1
	label.TextColor3 = Color3.fromRGB(235, 240, 250)
	label.Font = Enum.Font.Gotham
	label.TextSize = 13
	label.TextXAlignment = Enum.TextXAlignment.Left
	label.Parent = bodyFrame

	local function makeButton(text, xOffset, callback)
		local button = Instance.new("TextButton")
		button.Size = UDim2.new(0, 26, 0, 24)
		button.Position = UDim2.new(1, xOffset, 0, yPosition)
		button.BackgroundColor3 = Color3.fromRGB(55, 55, 70)
		button.BorderSizePixel = 0
		button.Text = text
		button.TextColor3 = Color3.fromRGB(255, 255, 255)
		button.Font = Enum.Font.GothamBold
		button.TextSize = 15
		button.Parent = bodyFrame
		addCorner(button, 6)
		button.MouseButton1Click:Connect(callback)
	end

	makeButton("-", -58, onMinus)
	makeButton("+", -28, onPlus)

	local refresh = function()
		label.Text = name .. ": " .. getText()
	end
	table.insert(uiRefreshers, refresh)
	refresh()
	return refresh
end

createStepRow(
	66,
	"Delay",
	function()
		return string.format("%.0f ms", Config.Interpolation.BaseDelay * 1000)
	end,
	function()
		Config.Interpolation.BaseDelay = math.clamp(Config.Interpolation.BaseDelay - 0.02, 0, Config.Interpolation.MaxDelay)
	end,
	function()
		Config.Interpolation.BaseDelay = math.clamp(Config.Interpolation.BaseDelay + 0.02, 0, Config.Interpolation.MaxDelay)
	end
)

createStepRow(
	94,
	"Radio",
	function()
		return string.format("%.0f studs", Config.Physics.TriggerRadius)
	end,
	function()
		Config.Physics.TriggerRadius = math.clamp(Config.Physics.TriggerRadius - 2, 6, 40)
	end,
	function()
		Config.Physics.TriggerRadius = math.clamp(Config.Physics.TriggerRadius + 2, 6, 40)
	end
)

createStepRow(
	122,
	"Frenado",
	function()
		return string.format("%.0f%%", Config.Physics.SlowFactor * 100)
	end,
	function()
		Config.Physics.SlowFactor = math.clamp(Config.Physics.SlowFactor - 0.05, 0.05, 1)
	end,
	function()
		Config.Physics.SlowFactor = math.clamp(Config.Physics.SlowFactor + 0.05, 0.05, 1)
	end
)

local modeButton = Instance.new("TextButton")
modeButton.Size = UDim2.new(1, -16, 0, 28)
modeButton.Position = UDim2.new(0, 8, 0, 152)
modeButton.BackgroundColor3 = Color3.fromRGB(55, 55, 70)
modeButton.BorderSizePixel = 0
modeButton.TextColor3 = Color3.fromRGB(255, 255, 255)
modeButton.Font = Enum.Font.GothamBold
modeButton.TextSize = 13
modeButton.Parent = bodyFrame
addCorner(modeButton, 6)

local enableButton = Instance.new("TextButton")
enableButton.Size = UDim2.new(1, -16, 0, 28)
enableButton.Position = UDim2.new(0, 8, 0, 186)
enableButton.BackgroundColor3 = Color3.fromRGB(46, 120, 70)
enableButton.BorderSizePixel = 0
enableButton.TextColor3 = Color3.fromRGB(255, 255, 255)
enableButton.Font = Enum.Font.GothamBold
enableButton.TextSize = 13
enableButton.Parent = bodyFrame
addCorner(enableButton, 6)

local function refreshButtons()
	modeButton.Text = "Modo: " .. Config.Mode .. "  (clic para cambiar)"
	enableButton.Text = State.Enabled and "ACTIVO  [F8]" or "PAUSADO  [F8]"
	enableButton.BackgroundColor3 = State.Enabled
		and Color3.fromRGB(46, 120, 70)
		or Color3.fromRGB(120, 46, 46)
end

local function refreshUi()
	for _, refresh in ipairs(uiRefreshers) do
		refresh()
	end
	refreshButtons()
	local distanceText = State.Distance == math.huge and "-1" or string.format("%.1f", State.Distance)
	statusLabel.Text = string.format(
		"%s  ·  %s\nDist: %s studs   Vel: %.0f\nDelay: %.0f ms   FPS: %.0f\nOwnership: %s",
		State.Enabled and "ON" or "OFF",
		State.IsClose and "CERCA" or "lejos",
		distanceText,
		State.BallSpeed,
		State.EffectiveDelay * 1000,
		State.FpsEma,
		State.IsOwner and "tuya" or "del servidor/otro"
	)
end

local function setEnabled(value)
	State.Enabled = value == true
	Config.Enabled = State.Enabled
	if not State.Enabled then
		restoreBallVelocity()
		State.Buffer = {}
		State.LastAppliedCFrame = nil
		State.LastRealCFrame = nil
		State.IsClose = false
	end
	refreshUi()
end

modeButton.MouseButton1Click:Connect(function()
	if Config.Mode == "Velocity" then
		Config.Mode = "Interpolate"
	elseif Config.Mode == "Interpolate" then
		Config.Mode = "Both"
	else
		Config.Mode = "Velocity"
	end
	State.LastAppliedCFrame = nil
	refreshUi()
end)

enableButton.MouseButton1Click:Connect(function()
	setEnabled(not State.Enabled)
end)

minimizeButton.MouseButton1Click:Connect(function()
	bodyFrame.Visible = not bodyFrame.Visible
	mainFrame.Size = UDim2.new(0, 272, 0, bodyFrame.Visible and 252 or 30)
	minimizeButton.Text = bodyFrame.Visible and "-" or "+"
end)

-- Arrastre del panel con mouse o pantalla tactil (Android/iPhone).
local dragging = false
local dragInput = nil
local dragStart = nil
local startPosition = nil

titleFrame.InputBegan:Connect(function(input)
	local inputType = input.UserInputType
	if inputType == Enum.UserInputType.MouseButton1 or inputType == Enum.UserInputType.Touch then
		dragging = true
		dragInput = input
		dragStart = input.Position
		startPosition = mainFrame.Position
	end
end)

UserInputService.InputChanged:Connect(function(input)
	if not dragging then
		return
	end

	local isMouseMove = input.UserInputType == Enum.UserInputType.MouseMovement
	local isTouchMove = input == dragInput
	if isMouseMove or isTouchMove then
		local delta = input.Position - dragStart
		mainFrame.Position = UDim2.new(
			startPosition.X.Scale,
			startPosition.X.Offset + delta.X,
			startPosition.Y.Scale,
			startPosition.Y.Offset + delta.Y
		)
	end
end)

UserInputService.InputEnded:Connect(function(input)
	if input.UserInputType == Enum.UserInputType.MouseButton1 or input == dragInput then
		dragging = false
		dragInput = nil
	end
end)

--------------------------------------------------
-- DESCARGA LIMPIA
--------------------------------------------------
local unload
unload = function()
	if State.Unloaded then
		return
	end
	State.Unloaded = true
	setEnabled(false)
	pcall(function()
		RunService:UnbindFromRenderStep(RENDER_STEP_NAME)
	end)
	for _, connection in ipairs(Connections) do
		connection:Disconnect()
	end
	table.clear(Connections)
	gui:Destroy()
	selectionBox:Destroy()
	radiusPart:Destroy()
	print("[LagBall] descargado. Pelota restaurada.")
end

--------------------------------------------------
-- FÍSICA: frenado por velocidad
--------------------------------------------------
local function applyVelocitySlow(ball, rootPart, deltaTime)
	local velocity = ball.AssemblyLinearVelocity
	local distance = (ball.Position - rootPart.Position).Magnitude

	-- Suaviza la proximidad para que el frenado no dé tirones al entrar/salir.
	local radius = math.max(Config.Physics.TriggerRadius, 1)
	local proximity = 1 - math.clamp(distance / radius, 0, 1)
	State.SmoothProximity = State.SmoothProximity
		+ (proximity - State.SmoothProximity) * math.clamp(deltaTime * 10, 0, 1)

	if not State.SavedVelocity then
		State.SavedVelocity = velocity
		State.SavedAngularVelocity = ball.AssemblyAngularVelocity
	else
		-- Detecta un pateo/bote nuevo mientras está frenada para no
		-- restaurar la velocidad vieja encima de la nueva.
		local savedSpeed = State.SavedVelocity.Magnitude
		local isNewKick = velocity.Magnitude > math.max(savedSpeed * 1.5, savedSpeed + 25)
		if not isNewKick and savedSpeed > 0.01 and velocity.Magnitude > 0.01 then
			if State.SavedVelocity.Unit:Dot(velocity.Unit) < 0.45 then
				isNewKick = true
			end
		end
		if isNewKick then
			State.SavedVelocity = velocity
			State.SavedAngularVelocity = ball.AssemblyAngularVelocity
		end
	end

	local factor = 1 - (1 - Config.Physics.SlowFactor) * State.SmoothProximity
	local ok = pcall(function()
		ball.AssemblyLinearVelocity = State.SavedVelocity * factor
		if Config.Physics.ScaleAngularVelocity and State.SavedAngularVelocity then
			ball.AssemblyAngularVelocity = State.SavedAngularVelocity * factor
		end
	end)

	if ok then
		State.WasSlowing = true
	else
		restoreBallVelocity()
	end
end

local function getScanInterval()
	if not Config.Performance.Adaptive then
		return Config.Performance.ScanInterval
	end
	if State.FpsEma < 30 then
		return 0.5
	end
	if State.FpsEma < Config.Performance.LowFpsThreshold then
		return 0.3
	end
	return Config.Performance.ScanInterval
end

--------------------------------------------------
-- BUCLES PRINCIPALES
--------------------------------------------------
-- 1) Muestreo de paquetes en Stepped (antes de la física).
--    Compensa el CFrame retrasado aplicado en el frame anterior para
--    estimar la posición real y que la cola no acumule retraso de más.
table.insert(
	Connections,
	RunService.Stepped:Connect(function()
		if State.Unloaded or not State.Enabled then
			return
		end
		local ball = State.Ball
		if not ball or not ball.Parent then
			return
		end

		local estimated = ball.CFrame
		if State.LastAppliedCFrame and State.LastRealCFrame then
			local ok, compensated = pcall(function()
				return State.LastRealCFrame * (State.LastAppliedCFrame:Inverse() * ball.CFrame)
			end)
			if ok and compensated then
				estimated = compensated
			end
		end

		State.LastRealCFrame = estimated
		pushSample(estimated, ball.AssemblyLinearVelocity, os.clock())
	end)
)

-- 2) Física en Heartbeat (después de la física): decide cerca/lejos y frena.
table.insert(
	Connections,
	RunService.Heartbeat:Connect(function(deltaTime)
		if State.Unloaded then
			return
		end

		local now = os.clock()
		if now - State.LastScan >= getScanInterval() then
			State.LastScan = now
			State.ScanCount = State.ScanCount + 1
			local found = findBall(State.ScanCount % 10 == 1)
			if found ~= State.Ball then
				setBall(found)
			end
		end

		local ball = State.Ball
		local rootPart = getRootPart()

		if not State.Enabled or not ball or not ball.Parent or not rootPart then
			if State.WasSlowing then
				restoreBallVelocity()
			end
			State.Distance = math.huge
			State.BallSpeed = (ball and ball.Parent) and ball.AssemblyLinearVelocity.Magnitude or 0
			State.IsClose = false
			updateVisuals(nil, false)
			return
		end

		updateOwnership(ball)

		local velocity = ball.AssemblyLinearVelocity
		local distance = (ball.Position - rootPart.Position).Magnitude
		State.Distance = distance
		State.BallSpeed = velocity.Magnitude

		local close = distance <= Config.Physics.TriggerRadius
			and velocity.Magnitude >= Config.Physics.MinBallSpeed
			and isApproaching(ball.Position, velocity, rootPart.Position)
		State.IsClose = close

		if close then
			local targetDelay = computeTargetDelay(distance)
			State.EffectiveDelay = State.EffectiveDelay
				+ (targetDelay - State.EffectiveDelay) * math.clamp(deltaTime * 8, 0, 1)

			if Config.Mode == "Velocity" or Config.Mode == "Both" then
				applyVelocitySlow(ball, rootPart, deltaTime)
			end
		else
			State.SmoothProximity = State.SmoothProximity
				+ (0 - State.SmoothProximity) * math.clamp(deltaTime * 8, 0, 1)
			if State.WasSlowing then
				restoreBallVelocity()
			end
		end

		updateVisuals(ball, close)
	end)
)

-- 3) Interpolación visual en RenderStep (después de la física, antes de dibujar).
pcall(function()
	RunService:UnbindFromRenderStep(RENDER_STEP_NAME)
end)
RunService:BindToRenderStep(RENDER_STEP_NAME, Enum.RenderPriority.Camera.Value + 1, function(deltaTime)
	if State.Unloaded then
		return
	end

	State.FpsEma = State.FpsEma + ((1 / math.max(deltaTime, 0.001)) - State.FpsEma) * 0.05

	if not State.Enabled or not State.Ball or not State.Ball.Parent then
		State.LastAppliedCFrame = nil
		return
	end
	if Config.Mode ~= "Interpolate" and Config.Mode ~= "Both" then
		State.LastAppliedCFrame = nil
		return
	end
	if not State.IsClose or not Config.Interpolation.ApplyToBall then
		State.LastAppliedCFrame = nil
		return
	end
	-- Sin ownership local, el servidor pisa el CFrame y solo habría parpadeo.
	if not State.IsOwner then
		State.LastAppliedCFrame = nil
		return
	end

	local jitter = (math.random() * 2 - 1) * (Config.Network.Jitter or 0)
	local delayed = sampleDelayed(os.clock() - State.EffectiveDelay - jitter)
	if delayed then
		local ok = pcall(function()
			State.Ball.CFrame = delayed
		end)
		State.LastAppliedCFrame = ok and delayed or nil
	end
end)

-- 4) Refresco de la UI a ritmo fijo (no en cada frame).
local uiAccumulator = 0
table.insert(
	Connections,
	RunService.Heartbeat:Connect(function(deltaTime)
		if State.Unloaded then
			return
		end
		uiAccumulator = uiAccumulator + deltaTime
		if uiAccumulator >= 0.15 then
			uiAccumulator = 0
			refreshUi()
		end
	end)
)

--------------------------------------------------
-- TECLAS + SPAWN
--------------------------------------------------
table.insert(
	Connections,
	UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if gameProcessed or State.Unloaded then
			return
		end
		if input.KeyCode == Config.ToggleKey then
			setEnabled(not State.Enabled)
		elseif input.KeyCode == Config.UnloadKey then
			unload()
		end
	end)
)

table.insert(
	Connections,
	LocalPlayer.CharacterAdded:Connect(function()
		restoreBallVelocity()
		State.Buffer = {}
		State.LastAppliedCFrame = nil
		State.LastRealCFrame = nil
		State.IsClose = false
	end)
)

--------------------------------------------------
-- INIT
--------------------------------------------------
setBall(findBall(true))
refreshUi()
print("[LagBall] listo · Modo:", Config.Mode, "· Delay:", Config.Interpolation.BaseDelay, "s · Radio:", Config.Physics.TriggerRadius, "studs · F8 pausar · F9 descargar")