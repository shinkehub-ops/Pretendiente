local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")
local VIM = game:GetService("VirtualInputManager")
local Stats = game:GetService("Stats")
local LocalPlayer = Players.LocalPlayer

-- =========================================================
-- CONFIGURACIÓN (BHR GK AUTO/MANUAL V1.2 NO-CD + ANTI BUG DE LÍNEA + AUTOGK LATERAL + DIVE DEL AUTODIVE 2)
-- =========================================================
local ENABLE_KEY = Enum.KeyCode.F1
local MANUAL_TOGGLE_KEY = Enum.KeyCode.P
local MANUAL_DIVE_KEY = Enum.KeyCode.L
local DISABLE_KEY = Enum.KeyCode.F2
-- AutoGK lateral: independiente del autodive (se puede usar con F1/P apagados)
local AUTOGK_TOGGLE_KEY = Enum.KeyCode.J
local AUTOGK_TOGGLE_KEY_PAD = Enum.KeyCode.ButtonB      -- mando: B = movimiento lateral on/off
local AUTODIVE_TOGGLE_KEY_PAD = Enum.KeyCode.DPadRight  -- mando: D-pad derecho = autodive on/off
local AUTOGK_JUMP_TOGGLE_KEY = Enum.KeyCode.K           -- salto del AutoGK on/off
local AUTOGK_JUMP_TOGGLE_KEY_PAD = Enum.KeyCode.DPadLeft
local AUTOGK_LATERAL_TOGGLE_KEY = Enum.KeyCode.N        -- movimiento lateral del AutoGK on/off

-- Teclas del juego. Si en BHR la estirada no es Q, se cambia solo esta línea.
local DIVE_KEY = Enum.KeyCode.Q
local MOVE_LEFT_KEY = Enum.KeyCode.A
local MOVE_RIGHT_KEY = Enum.KeyCode.D

-- Poner en true y mirar la consola del executor si no engancha arco o balón.
local DEBUG_DISCOVERY = false

-- Sin cooldown real: solo un piso mínimo para que los dos motores no dupliquen el mismo dive
local DIVE_HARD_FLOOR = 0.07
local DIVE_SPEED = 90.0          -- studs/s de la estirada (para el lead exacto)
local DIVE_RETRY_COUNT = 3
local DIVE_RETRY_STEP = 0.075
local DIVE_RETRY_MIN_MOVE = 0.30

local WIDTH_TOLERANCE = 2.4
local GOAL_MAX_HEIGHT = 17.0
local CENTER_MARGIN = 0.10

local MIN_SHOT_SPEED = 38
local MIN_STRAIGHT_DISPLACEMENT = 2.2
local MIN_CURVE_DISPLACEMENT = 3.0
local SAFE_SEPARATION_FROM_SHOOTER = 11.8
local CONFIRMED_POWER_SHOT_SPEED = 74.0

local HIGH_SHOT_THRESHOLD = 5.5

-- Combo seco y determinista (independiente del framerate)
local COMBO_GAP = 0.012
local COMBO_HOLD = 0.045

-- =========================================================
-- ANTI BUG DE LÍNEA
-- A veces el balón "salta" de sitio (reset / teletransporte en la línea). Ese salto
-- produce velocidades basura y el portero se tira a un tiro que no existe. Si el
-- balón se desplaza más de lo que su velocidad permite, se descarta el vuelo y no
-- se reacciona durante BLOCK_TIME.
-- =========================================================
local LINE_BUG = {
    BLOCK_TIME = 0.25,      -- s sin reaccionar tras detectar el salto
    MIN_JUMP = 55,          -- studs: salto mínimo para considerarlo bug
    VELOCITY_FACTOR = 3,    -- margen sobre lo que explica la velocidad previa
    SAMPLE_GAP = 0.025,     -- s entre muestras (entre medias se devuelve lo cacheado)
    STALE_TIME = 1.5,       -- muestra más vieja que esto: se recalibra sin marcar bug
}

-- =========================================================
-- AUTOGK LATERAL
-- Mueve al portero en Z hacia el punto de impacto previsto mientras el balón viene.
-- =========================================================
local GK_CFG = {
    MIN_SHOT_SPEED = 30,        -- por debajo no es tiro
    MIN_TIME_TO_GOAL = 0.06,
    MAX_TIME_TO_GOAL = 2.2,
    UPDATE_INTERVAL = 0.03,     -- s entre evaluaciones
    MOVE_COOLDOWN = 0.05,       -- s entre desplazamientos
    MAX_LATERAL = 18,           -- studs máximos de offset que se persiguen
    STEP_FACTOR = 0.50,         -- fracción del offset que se corrige por paso
    MAX_STEP = 4.0,             -- studs máximos por paso
    MIN_OFFSET = 0.7,           -- offset mínimo para moverse
    MIN_TARGET_DELTA = 0.25,    -- no repetir un destino casi idéntico
    CONFIRM_DELAY = 0.08,       -- el tiro debe sostenerse este tiempo antes de moverse
    CONFIRM_TOLERANCE = 7,      -- si el impacto cambia más que esto, se reconfirma
    WIDTH_MARGIN = 5.0,         -- holgura lateral sobre el ancho del arco
    HEIGHT_MARGIN = 6.0,        -- holgura sobre el larguero (sin modelo de gravedad)
    CONTROL_RADIUS = 4.0,       -- balón a menos de esto de otro jugador = controlado
    PAUSE_AFTER_DIVE = 0.6,     -- no teletransportar mientras sale la estirada
    JUMP_UP = 50,               -- velocidad vertical del salto (studs/s)
    JUMP_COOLDOWN = 0.65,       -- s mínimos entre saltos
    JUMP_CONFIRM_DELAY = 0,     -- s que el tiro debe sostenerse antes de saltar
    JUMP_MAX_TIME_TO_GOAL = 2.2, -- solo salta si el balón llega en menos de esto (bájalo para saltar más tarde)
}

-- =========================================================
-- LÓGICA DE DIVE DEL AUTODIVE 2 (SHINKEHUB)
-- Cuándo se tira: ventana de reacción según la distancia del balón (no instantáneo).
-- Hacia dónde: si el impacto cae a <= STRAIGHT_DEADZONE del portero, es tiro al
-- centro y NO se hace estirada lateral; si no, se tira al lado del impacto.
-- =========================================================
local DIVE2 = {
    MIN_REACTION_TIME = 0.18,
    MAX_REACTION_TIME = 0.45,
    EARLY_DIVE_TIME = 0.16,
    DISTANCE_REACTION_SCALE = 0.0030,
    MIN_PREDICTION_TIME = 0.03,
    MAX_PREDICTION_TIME = 3.5,
    STRAIGHT_DEADZONE = 2.0,
    FAST_SHOT_SPEED = 85,        -- tiros así de rápidos esperan a ttg <= 0.30
    MANUAL_DIVE_LOCK = 3.0,      -- s sin autodive tras una estirada tuya (Q / L1)
    CENTER_STRAIGHT_DIVE = true, -- true: tiro al centro = Q sin A/D. false: elige lado como antes
}

-- =========================================================
-- DESCUBRIMIENTO DE ESCENA (BHR no usa los mismos nombres que BLR)
-- =========================================================
local BALL_NAME_HINTS = { "football", "ball", "pelota", "balon", "balón" }
local GOAL_NAME_HINTS = { "goalline", "goal line", "goal", "arco", "porteria", "portería", "net" }
local GOAL_NAME_BLACKLIST = {
    "keeper", "effect", "gui", "text", "sound", "corner", "score",
    "celebration", "indicator", "marker", "arrow", "ui"
}
local BALL_MAX_SIZE = 14.0
local GOAL_MIN_SEPARATION = 40.0

-- =========================================================
-- AJUSTES DE PREDICCIÓN
-- =========================================================
local GOAL_HALF_WIDTH_MIN = 5.0      -- piso de cordura para el ancho del arco
local GOAL_HALF_WIDTH_MAX = 18.0     -- techo: un part mal medido no ensancha el arco
local TRAJECTORY_CACHE_TTL = 0.12    -- el scan de la línea del juego se cachea
local TRAJECTORY_PLANE_TOL = 3.0     -- la línea debe estar sobre el plano del arco
local TRAJECTORY_LINE_TOL = 2.0      -- y dentro del ancho real
local DECISIVE_MARGIN = 2.0          -- cruce a más de 2 studs: lado decidido
local ARM_WINDOW = 0.40              -- ventana máxima para armar el dive
local FIRE_EPS = 0.012               -- disparo en el frame que cumpla
local SHOT_AWAY_HYSTERESIS = 0.06    -- Vx en contra debe sostenerse para matar el vuelo
local SEPARATION_EXPIRE_TRAVEL = 9.0 -- pasado esto, la separación del tirador ya no bloquea
local SEPARATION_EXPIRE_TIME = 0.22
local FALLBACK_REACT_TIME = 0.34     -- red de seguridad: último instante útil
local FALLBACK_WIDTH_MARGIN = 3.0   -- holgura del impacto de respaldo (antes 7: tiros al palo disparaban de una)
local POSSESSION_SCAN_MAX_SPEED = 34.0
local SHOOTER_ID_RADIUS = 8.0
local REVERSE_CHECK_EPS = 1e-3
local SHOT_DIVED_COOLDOWN = 0.8      -- un tiro = una estirada; no spam de Q que la cancela

-- ================= ESTADO INTERNO =================
local autoModeEnabled = false
local permanentlyDisabled = false
local inputConnection = nil
local shutdownSequenceIndex = 1
local shutdownSequenceLastInput = 0
local manualModeEnabled = false
local trackingConn = nil
local heartbeatConn = nil
local descendantConn = nil
local lastDiveTime = 0
local manualTriggerUntil = 0
local lastCacheRescan = 0
local lastProcessTime = 0

local diveScheduled = false
local currentShotToken = 0

local football = nil
local allFootballs = {}
local goalLine1 = nil
local goalLine2 = nil
local ballLocked = false

local ballHistory = {}
local MAX_HISTORY = 8
local SAMPLE_INTERVAL = 0.006
local lastSampleTime = 0
local shotStartPos = nil
local shotStartTime = 0
local awaySince = nil
local shotDived = false
local lastDiveAtShot = 0
local peakShotSpeed = 0
local shooterHRP = nil
local lastPossessorHRP = nil
local lastPossessorTime = 0
local lastHeldBallPos = nil
local prevFrameSpeed = 0
local prevFrameTime = 0

local trajectoryCache = { parts = {}, at = -999 }

local LineBugData = {
    ball = nil,
    position = nil,
    velocity = nil,
    time = 0,
    blockedUntil = 0,
    cachedResult = false,
    lastCheck = 0,
}

local GK = {
    enabled = false,
    conn = nil,
    inputConn = nil,
    lastUpdate = 0,
    lastMove = 0,
    lastTargetZ = nil,
    pendingBall = nil,
    pendingSince = 0,
    pendingZ = nil,
    manualDiveAt = 0,
    manualLockUntil = 0,
    jumpOn = true,
    lateralOn = true,
    jumped = false,
    lastJump = 0,
}

local function name_has_any(name, list)
    local n = name:lower()
    for _, h in ipairs(list) do
        if n:find(h, 1, true) then
            return true
        end
    end
    return false
end

local function name_blocked(name)
    local n = name:lower()
    for _, h in ipairs(GOAL_NAME_BLACKLIST) do
        if n:find(h, 1, true) then
            return true
        end
    end
    return false
end

local function get_network_ping()
    local ok, p = pcall(function()
        return LocalPlayer:GetNetworkPing()
    end)
    if ok and type(p) == "number" and p > 0 then
        return math.clamp(p, 0.015, 0.220)
    end
    local ok2, statsPing = pcall(function()
        return Stats.Network.ServerStatsItem["Data Ping"]:GetValue() / 1000
    end)
    if ok2 and type(statsPing) == "number" and statsPing > 0 then
        return math.clamp(statsPing, 0.015, 0.220)
    end
    return 0.065
end

-- Un solo lugar decide el ancho del arco.
local function goal_half_width(goalPart)
    local half = math.max(goalPart.Size.X, goalPart.Size.Z) / 2
    return math.clamp(half, GOAL_HALF_WIDTH_MIN, GOAL_HALF_WIDTH_MAX)
end

-- ANTI BUG DE LÍNEA: true mientras el balón esté "bugueado" (salto de posición
-- imposible para su velocidad) y durante LINE_BUG.BLOCK_TIME después.
local function is_line_bugged(ball)
    if not ball or not ball:IsA("BasePart") then
        return false
    end

    local d = LineBugData
    local now = os.clock()

    if d.ball == ball and (now - d.lastCheck) < LINE_BUG.SAMPLE_GAP then
        return d.cachedResult or now < d.blockedUntil
    end

    local position = ball.Position
    local velocity = ball.AssemblyLinearVelocity
    local elapsed = now - d.time

    -- Balón nuevo, muestra caducada o primera muestra: solo se recalibra.
    if d.ball ~= ball or not d.position or elapsed > LINE_BUG.STALE_TIME then
        d.ball = ball
        d.position = position
        d.velocity = velocity
        d.time = now
        d.lastCheck = now
        d.cachedResult = false
        return now < d.blockedUntil
    end

    if elapsed <= 0 then
        return now < d.blockedUntil
    end

    local distance = (position - d.position).Magnitude
    local allowedDistance = math.max(
        LINE_BUG.MIN_JUMP,
        d.velocity.Magnitude * elapsed * LINE_BUG.VELOCITY_FACTOR + 12
    )

    if distance > allowedDistance then
        d.blockedUntil = now + LINE_BUG.BLOCK_TIME
        d.cachedResult = true
    else
        d.cachedResult = false
    end

    d.position = position
    d.velocity = velocity
    d.time = now
    d.lastCheck = now

    return d.cachedResult or now < d.blockedUntil
end

-- [BHR] el balón puede llamarse Football, Ball, SoccerBall o no llevar nombre
-- útil pero sí tener marcadores (OnPlayer, Trail, TouchTransmitter). Se puntúa
-- por marcador y por nombre; el que gane es el balón.
local function score_football_candidate(b)
    if not b or not b.Parent or not b:IsA("BasePart") then return -9999 end
    if b.Size.Magnitude > BALL_MAX_SIZE then return -9999 end
    if name_blocked(b.Name) then return -9999 end

    local named = name_has_any(b.Name, BALL_NAME_HINTS)
    local marked = false
    local s = 0

    if b:FindFirstChild("OnPlayer") then
        s = s + 6000
        marked = true
    end
    if b:FindFirstChild("Trail") then
        s = s + 2500
        marked = true
    end
    if b:FindFirstChildOfClass("TouchTransmitter") then
        s = s + 1500
        marked = true
    end
    if named then
        s = s + 3000
    end
    if not named and not marked then
        return -9999
    end

    if b.Parent == Workspace then
        s = s + 800
    end

    local spd = b.AssemblyLinearVelocity.Magnitude
    if spd > 5 then
        s = s + math.min(spd * 20, 1500)
    end

    return s
end

-- [BHR] los arcos se descubren por nombre y se emparejan por los extremos en X.
-- Se descartan los que se mueven: un arco está anclado o quieto.
local function discover_goal_lines()
    local cands = {}

    for _, v in ipairs(Workspace:GetDescendants()) do
        if v:IsA("BasePart") and not name_blocked(v.Name) and name_has_any(v.Name, GOAL_NAME_HINTS) then
            if v.Anchored or v.AssemblyLinearVelocity.Magnitude < 1.0 then
                table.insert(cands, v)
            end
        end
    end

    if #cands < 2 then
        return nil, nil
    end

    table.sort(cands, function(a, b)
        return a.Position.X < b.Position.X
    end)

    local lo = cands[1]
    local hi = cands[#cands]

    if math.abs(hi.Position.X - lo.Position.X) < GOAL_MIN_SEPARATION then
        return nil, nil
    end

    return lo, hi
end

local function build_cache()
    allFootballs = {}

    local lo, hi = discover_goal_lines()
    goalLine1 = lo
    goalLine2 = hi

    local bestBall = nil
    local bestScore = -9999

    for _, v in ipairs(Workspace:GetDescendants()) do
        if v:IsA("BasePart") then
            local sc = score_football_candidate(v)
            if sc > -9999 then
                table.insert(allFootballs, v)
                if sc > bestScore then
                    bestScore = sc
                    bestBall = v
                end
            end
        end
    end

    football = bestBall
    ballLocked = false
    lastCacheRescan = tick()

    if DEBUG_DISCOVERY then
        print(string.format(
            "[BHR] arco izq: %s | arco der: %s | balones: %d | balon: %s",
            goalLine1 and goalLine1:GetFullName() or "nil",
            goalLine2 and goalLine2:GetFullName() or "nil",
            #allFootballs,
            football and football:GetFullName() or "nil"
        ))
    end

    return (football ~= nil and goalLine1 ~= nil and goalLine2 ~= nil)
end

local function get_active_football()
    local now = tick()
    if not football or not football.Parent then
        ballLocked = false
        if (now - lastCacheRescan) > 0.25 then
            build_cache()
        end
        return football
    end

    -- Con disparo vivo el balón queda clavado: el scoring no puede saltar a
    -- otro part en pleno vuelo y mezclar dos historiales.
    if ballLocked then
        return football
    end

    local bestBall = football
    local bestScore = score_football_candidate(football)

    for i = #allFootballs, 1, -1 do
        local b = allFootballs[i]
        if not b or not b.Parent then
            table.remove(allFootballs, i)
        elseif b ~= football then
            local sc = score_football_candidate(b)
            if sc > bestScore + 500 then
                bestScore = sc
                bestBall = b
            end
        end
    end

    football = bestBall

    if (now - lastCacheRescan) > 2.5 and football.AssemblyLinearVelocity.Magnitude < 5 then
        build_cache()
    end

    return football
end

local function get_my_goalline()
    local char = LocalPlayer.Character
    if not char or not char:FindFirstChild("HumanoidRootPart") then return nil end
    if not goalLine1 or not goalLine2 then return nil end

    local myPos = char.HumanoidRootPart.Position
    local d1 = (myPos - goalLine1.Position).Magnitude
    local d2 = (myPos - goalLine2.Position).Magnitude
    return d1 < d2 and goalLine1 or goalLine2
end

local function find_initial_shooter(ballPos, myChar, radius)
    local closestHRP = nil
    local minDist = radius or 16.0
    for _, player in ipairs(Players:GetPlayers()) do
        local c = player.Character
        if c and c ~= myChar then
            local hrp = c:FindFirstChild("HumanoidRootPart")
            if hrp then
                local d = (hrp.Position - ballPos).Magnitude
                if d < minDist then
                    minDist = d
                    closestHRP = hrp
                end
            end
        end
    end
    return closestHRP
end

local function is_ball_in_possession(ball, myChar, ballSpeed)
    local onPlayer = ball:FindFirstChild("OnPlayer")
    if onPlayer then
        if onPlayer:IsA("BoolValue") and onPlayer.Value == true then
            local closest = find_initial_shooter(ball.Position, myChar, SHOOTER_ID_RADIUS)
            if closest then
                lastPossessorHRP = closest
                lastPossessorTime = tick()
            end
            return true
        elseif onPlayer:IsA("ObjectValue") and onPlayer.Value ~= nil then
            local val = onPlayer.Value
            if val:IsA("Model") and val:FindFirstChild("HumanoidRootPart") then
                lastPossessorHRP = val.HumanoidRootPart
                lastPossessorTime = tick()
            elseif val:IsA("Player") and val.Character and val.Character:FindFirstChild("HumanoidRootPart") then
                lastPossessorHRP = val.Character.HumanoidRootPart
                lastPossessorTime = tick()
            end
            return true
        elseif onPlayer:IsA("StringValue") and onPlayer.Value ~= "" then
            local p = Players:FindFirstChild(onPlayer.Value)
            if p and p.Character and p.Character:FindFirstChild("HumanoidRootPart") then
                lastPossessorHRP = p.Character.HumanoidRootPart
                lastPossessorTime = tick()
            end
            return true
        end
    end

    for _, child in ipairs(ball:GetChildren()) do
        if child:IsA("Weld") or child:IsA("WeldConstraint") or child:IsA("Motor6D") then
            local other = (child.Part0 ~= ball and child.Part0) or (child.Part1 ~= ball and child.Part1)
            if other then
                local model = other:FindFirstAncestorOfClass("Model")
                if model and model:FindFirstChild("HumanoidRootPart") then
                    lastPossessorHRP = model.HumanoidRootPart
                    lastPossessorTime = tick()
                end
                return true
            end
        end
    end

    -- El scan de welds por jugador es lo más caro del archivo. En balón rápido
    -- ya se sabe que no hay posesión: se corta acá.
    if (ballSpeed or 0) > POSSESSION_SCAN_MAX_SPEED then
        return false
    end

    local ballPos = ball.Position
    for _, player in ipairs(Players:GetPlayers()) do
        local c = player.Character
        if c then
            local hrp = c:FindFirstChild("HumanoidRootPart")
            if hrp and (hrp.Position - ballPos).Magnitude < 6.8 then
                for _, child in ipairs(c:GetChildren()) do
                    if child:IsA("BasePart") then
                        for _, w in ipairs(child:GetChildren()) do
                            if w:IsA("Weld") or w:IsA("WeldConstraint") or w:IsA("Motor6D") then
                                if w.Part0 == ball or w.Part1 == ball then
                                    lastPossessorHRP = hrp
                                    lastPossessorTime = tick()
                                    return true
                                end
                            end
                        end
                    elseif child:IsA("Weld") or child:IsA("WeldConstraint") or child:IsA("Motor6D") then
                        if child.Part0 == ball or child.Part1 == ball then
                            lastPossessorHRP = hrp
                            lastPossessorTime = tick()
                            return true
                        end
                    end
                end
            end
        end
    end

    return false
end

local function clamp_flight_acceleration(accel)
    local ax = math.clamp(accel.X, -130, 130)
    local ay = math.clamp(accel.Y, -120, 45)
    local az = math.clamp(accel.Z, -150, 150)
    return Vector3.new(ax, ay, az)
end

-- ================= LEAD DE ESTIRADA (SIN VENTANA, SIN COOLDOWN) =================
local function compute_dive_lead(speed, isHigh, isCurved, lateralDist)
    local ping = get_network_ping()
    local latDist = math.clamp(lateralDist or 6.0, 0, 16.0)
    local travel = latDist / DIVE_SPEED

    local lead = travel + (ping * 0.5) + 0.030
    if isHigh then lead = lead + 0.050 end
    if isCurved then lead = lead + 0.020 end

    return math.clamp(lead, 0.045, 0.420)
end

-- La "línea" del juego se cachea y se valida contra el plano del arco, el ancho
-- real y la altura. Sin esa validación cualquier efecto con nombre trajectory
-- forzaba isCurved y mataba el disparo.
local function scan_trajectory_candidates()
    local found = {}
    local roots = {
        Workspace:FindFirstChild("Effects"),
        Workspace:FindFirstChild("Visuals")
    }
    for _, root in ipairs(roots) do
        if root then
            for _, item in ipairs(root:GetChildren()) do
                local n = item.Name:lower()
                if n:find("trajectory") or n:find("shotline") or n:find("prediction") then
                    if item:IsA("BasePart") then
                        table.insert(found, item)
                    else
                        for _, p in ipairs(item:GetChildren()) do
                            if p:IsA("BasePart") then
                                table.insert(found, p)
                            end
                        end
                    end
                end
            end
        end
    end
    trajectoryCache.parts = found
    trajectoryCache.at = tick()
    return found
end

local function get_game_trajectory_impact(goalLinePart)
    local now = tick()
    if #trajectoryCache.parts == 0 or (now - trajectoryCache.at) > TRAJECTORY_CACHE_TTL then
        scan_trajectory_candidates()
    end

    local planeX = goalLinePart.Position.X
    local groundY = goalLinePart.Position.Y
    local half = goal_half_width(goalLinePart)

    local best = nil
    local bestScore = math.huge

    for _, p in ipairs(trajectoryCache.parts) do
        if p.Parent then
            local pos = p.Position
            local planeGap = math.abs(pos.X - planeX)
            if planeGap <= TRAJECTORY_PLANE_TOL then
                local diffZ = math.abs(pos.Z - goalLinePart.Position.Z)
                local hAbove = pos.Y - groundY
                if diffZ <= (half + TRAJECTORY_LINE_TOL)
                    and hAbove >= -3.5
                    and hAbove <= (GOAL_MAX_HEIGHT + 2.0) then
                    local score = planeGap + diffZ * 0.05
                    if score < bestScore then
                        bestScore = score
                        best = pos
                    end
                end
            end
        end
    end

    return best
end

local function solve_plane_impact(origin, vel, accel, goalLinePart, extraWidthTolerance)
    local planeX = goalLinePart.Position.X
    local toPlaneX = planeX - origin.X
    local dx = vel.X
    if (toPlaneX * dx) <= 0 or math.abs(dx) < REVERSE_CHECK_EPS then
        return false, nil, 0
    end

    local ax = accel.X
    local t = nil
    local isBrakingInX = (dx * ax) < 0 and math.abs(ax) > 8.0

    if math.abs(ax) > 1.5 then
        local a = 0.5 * ax
        local b = dx
        local c = origin.X - planeX
        local disc = b * b - 4 * a * c
        if disc >= 0 then
            local sqrtDisc = math.sqrt(disc)
            local t1 = (-b + sqrtDisc) / (2 * a)
            local t2 = (-b - sqrtDisc) / (2 * a)
            if t1 > 0 and t2 > 0 then
                t = math.min(t1, t2)
            elseif t1 > 0 then
                t = t1
            elseif t2 > 0 then
                t = t2
            end
        elseif isBrakingInX then
            return false, nil, 0
        end
    end

    if not t then
        t = toPlaneX / dx
    end

    if not t or t <= 0 or t > 2.2 then
        return false, nil, 0
    end

    local impactX = planeX
    local impactY = origin.Y + vel.Y * t + 0.5 * accel.Y * (t * t)
    local impactZ = origin.Z + vel.Z * t + 0.5 * accel.Z * (t * t)
    local impact = Vector3.new(impactX, impactY, impactZ)

    local tol = WIDTH_TOLERANCE + (extraWidthTolerance or 0)
    local halfWidth = goal_half_width(goalLinePart) + tol
    local diffZ = impact.Z - goalLinePart.Position.Z
    local groundY = goalLinePart.Position.Y

    local heightOk = (impact.Y >= groundY - 3.5) and (impact.Y <= groundY + GOAL_MAX_HEIGHT + (extraWidthTolerance or 0))
    local widthOk  = (math.abs(diffZ) <= halfWidth)

    if not widthOk or not heightOk then
        return false, impact, t
    end

    return true, impact, t
end

-- El fallback lineal corre siempre que falla el solve con aceleración. Antes
-- una sola curva detectada lo bloqueaba y el tiro se descartaba entero.
local function calculate_impact(origin, vel, accel, goalLinePart, extraWidthTolerance, isCurved)
    local effectiveAccel = isCurved and accel or Vector3.new(accel.X, accel.Y, 0)
    local ok, impact, t = solve_plane_impact(origin, vel, effectiveAccel, goalLinePart, extraWidthTolerance)
    if ok then
        return true, impact, t
    end

    local okLin, impactLin, tLin = solve_plane_impact(origin, vel, Vector3.zero, goalLinePart, extraWidthTolerance)
    if okLin then
        return true, impactLin, tLin
    end

    return false, impact, t
end

local function send_dive_press(dirKey, oppKey, unitMove, isHigh, hum)
    if hum and hum.Parent and unitMove then
        hum:Move(unitMove, false)
    end
    VIM:SendKeyEvent(false, Enum.KeyCode.W, false, game)
    VIM:SendKeyEvent(false, Enum.KeyCode.S, false, game)
    if dirKey then
        VIM:SendKeyEvent(false, oppKey, false, game)
        VIM:SendKeyEvent(true, dirKey, false, game)
    else
        -- Estirada recta (tiro al centro): sin A ni D.
        VIM:SendKeyEvent(false, MOVE_LEFT_KEY, false, game)
        VIM:SendKeyEvent(false, MOVE_RIGHT_KEY, false, game)
    end
    if isHigh then
        VIM:SendKeyEvent(true, Enum.KeyCode.Space, false, game)
    end

    task.wait(COMBO_GAP)

    VIM:SendKeyEvent(true, DIVE_KEY, false, game)
end

local function execute_dive(direction, isHigh)
    local dirKey = nil
    local oppKey = nil
    if direction == "left" then
        dirKey = MOVE_LEFT_KEY
        oppKey = MOVE_RIGHT_KEY
    elseif direction == "right" then
        dirKey = MOVE_RIGHT_KEY
        oppKey = MOVE_LEFT_KEY
    elseif direction ~= "center" then
        return
    end

    lastDiveTime = tick()
    manualTriggerUntil = 0
    diveScheduled = false

    local char = LocalPlayer.Character
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    local cam = Workspace.CurrentCamera
    local unitMove = nil

    if hum and dirKey then
        local rightVec = cam and cam.CFrame.RightVector or Vector3.new(0, 0, 1)
        local moveVec = (direction == "right") and rightVec or -rightVec
        local flatMove = Vector3.new(moveVec.X, 0, moveVec.Z)
        if flatMove.Magnitude > 1e-3 then
            unitMove = flatMove.Unit
        end
    end

    local token = currentShotToken

    task.spawn(function()
        send_dive_press(dirKey, oppKey, unitMove, isHigh, hum)

        local hrp = char and char:FindFirstChild("HumanoidRootPart")
        -- Los reintentos solo tienen sentido con estirada lateral (se mide el desplazamiento).
        if hrp and dirKey then
            local startPos = hrp.Position
            for _ = 1, DIVE_RETRY_COUNT do
                task.wait(DIVE_RETRY_STEP)
                if token ~= currentShotToken then break end
                if not char or not char.Parent or not hrp.Parent then break end

                -- Si la pelota ya cruzó el plano del arquero, reintentar la tecla
                -- solo cancela la estirada que sí estaba saliendo.
                local gl = get_my_goalline()
                local b = football
                if gl and b and b.Parent then
                    local gkGap = gl.Position.X - hrp.Position.X
                    local ballGap = gl.Position.X - b.Position.X
                    if (gkGap * ballGap) <= 0 then break end
                end

                local flat = Vector3.new(hrp.Position.X - startPos.X, 0, hrp.Position.Z - startPos.Z)
                if flat.Magnitude > DIVE_RETRY_MIN_MOVE then break end

                VIM:SendKeyEvent(false, DIVE_KEY, false, game)
                task.wait(0.012)
                send_dive_press(dirKey, oppKey, unitMove, isHigh, hum)
            end
        end

        task.wait(COMBO_HOLD)
        VIM:SendKeyEvent(false, DIVE_KEY, false, game)
        if isHigh then
            VIM:SendKeyEvent(false, Enum.KeyCode.Space, false, game)
        end
        if dirKey then
            VIM:SendKeyEvent(false, dirKey, false, game)
            VIM:SendKeyEvent(false, oppKey, false, game)
        end
    end)
end

-- Lado según el autodive 2: dentro de la zona muerta es tiro al centro.
local function resolve_dive_side(isHome, diffAtGoal)
    if math.abs(diffAtGoal) <= DIVE2.STRAIGHT_DEADZONE then
        return "center"
    end
    local targetRight
    if isHome then
        targetRight = (diffAtGoal < 0)
    else
        targetRight = (diffAtGoal > 0)
    end
    return targetRight and "right" or "left"
end

-- Lado decidido por el cruce proyectado cuando hay margen real. En la zona
-- ambigua manda la lógica original.
local function resolve_dive_direction(isHome, isCurved, diffAtGoal, diffAtGK, lateralVel)
    local targetRight
    if isHome then
        targetRight = (diffAtGoal < 0)
    else
        targetRight = (diffAtGoal > 0)
    end

    if math.abs(diffAtGoal) >= DECISIVE_MARGIN then
        return targetRight and "right" or "left"
    end

    if isCurved then
        local curvedDiff = (diffAtGoal * 0.72) + (diffAtGK * 0.28)
        if isHome then
            if curvedDiff < -CENTER_MARGIN then
                return "right"
            elseif curvedDiff > CENTER_MARGIN then
                return "left"
            else
                return (curvedDiff <= 0) and "right" or "left"
            end
        else
            if curvedDiff > CENTER_MARGIN then
                return "right"
            elseif curvedDiff < -CENTER_MARGIN then
                return "left"
            else
                return (curvedDiff >= 0) and "right" or "left"
            end
        end
    else
        if isHome then
            if (diffAtGoal < -CENTER_MARGIN) or (diffAtGK < -0.22 and diffAtGoal < 0.15) or (lateralVel < -1.8 and diffAtGoal < 0.25) then
                return "right"
            elseif (diffAtGoal > CENTER_MARGIN) or (diffAtGK > 0.22 and diffAtGoal > -0.15) or (lateralVel > 1.8 and diffAtGoal > -0.25) then
                return "left"
            else
                return (diffAtGoal <= 0) and "right" or "left"
            end
        else
            if (diffAtGoal > CENTER_MARGIN) or (diffAtGK > 0.22 and diffAtGoal > -0.15) or (lateralVel > 1.8 and diffAtGoal > -0.25) then
                return "right"
            elseif (diffAtGoal < -CENTER_MARGIN) or (diffAtGK < -0.22 and diffAtGoal < 0.15) or (lateralVel < -1.8 and diffAtGoal < 0.25) then
                return "left"
            else
                return (diffAtGoal >= 0) and "right" or "left"
            end
        end
    end
end

local function compute_clean_flight_acceleration()
    if #ballHistory < 3 then
        return Vector3.zero
    end
    local first = ballHistory[2]
    local last = ballHistory[#ballHistory]
    local dt = last.time - first.time
    if dt < 0.012 then
        return Vector3.zero
    end
    local rawAccel = (last.vel - first.vel) / dt
    return clamp_flight_acceleration(rawAccel)
end

local function is_receding_from_shooter(hrp)
    if not hrp or #ballHistory < 2 then return false end
    local last = ballHistory[#ballHistory]
    local first = ballHistory[1]
    local dLast = (last.pos - hrp.Position).Magnitude
    local dFirst = (first.pos - hrp.Position).Magnitude
    return (dLast - dFirst) > 0.35
end

local function reset_shot_state()
    diveScheduled = false
    table.clear(ballHistory)
    shotStartPos = nil
    shotStartTime = 0
    awaySince = nil
    shotDived = false
    lastDiveAtShot = 0
    peakShotSpeed = 0
    shooterHRP = nil
    lastPossessorHRP = nil
    lastHeldBallPos = nil
    ballLocked = false
    prevFrameSpeed = 0
    prevFrameTime = 0
end

-- Cierra el vuelo actual sin reabrir el disparo: el balón puede seguir viniendo
-- pero este tiro ya se atajó.
local function clear_flight()
    diveScheduled = false
    table.clear(ballHistory)
    shotStartPos = nil
    shotStartTime = 0
    awaySince = nil
    peakShotSpeed = 0
    shooterHRP = nil
    ballLocked = false
    prevFrameSpeed = 0
    prevFrameTime = 0
end

local function execute_manual_smart_dive()
    if tick() - lastDiveTime < DIVE_HARD_FLOOR then return false end

    local ball = get_active_football()
    if not ball then return false end

    local char = LocalPlayer.Character
    if not char or not char:FindFirstChild("HumanoidRootPart") then return false end
    local hrp = char.HumanoidRootPart

    local myGoalLine = get_my_goalline()
    if not myGoalLine then return false end

    local currentVel = ball.AssemblyLinearVelocity
    local currentPos = ball.Position
    local currentSpeed = currentVel.Magnitude
    local isHome = (myGoalLine.Position.X > 0)
    local toGoalX = myGoalLine.Position.X - currentPos.X

    local acceleration = compute_clean_flight_acceleration()

    if (toGoalX * currentVel.X) > 0 and currentSpeed >= 18 then
        local lineImpact = get_game_trajectory_impact(myGoalLine)
        local isCurved = (#ballHistory >= 3 and math.abs(acceleration.Z) > 12.0)

        local _, impact, _ = calculate_impact(currentPos, currentVel, acceleration, myGoalLine, 8.0, isCurved)
        if lineImpact then
            impact = lineImpact
        end
        if not impact then
            impact = currentPos + currentVel * 0.35
        end

        local speedX = math.max(math.abs(currentVel.X), 1)
        local timeToGK = math.abs(hrp.Position.X - currentPos.X) / speedX
        local accelZ = isCurved and acceleration.Z or 0
        local ballZAtGK = currentPos.Z + currentVel.Z * timeToGK + 0.5 * accelZ * (timeToGK * timeToGK)
        local diffAtGK = ballZAtGK - hrp.Position.Z
        local diffAtGoal = impact.Z - hrp.Position.Z

        local heightAboveGround = impact.Y - myGoalLine.Position.Y
        local isHigh = heightAboveGround >= HIGH_SHOT_THRESHOLD

        local direction = resolve_dive_direction(isHome, isCurved, diffAtGoal, diffAtGK, currentVel.Z)
        currentShotToken = currentShotToken + 1
        execute_dive(direction, isHigh)
        shotDived = true
        lastDiveAtShot = tick()
        clear_flight()
        return true
    end

    local predictedZ = currentPos.Z + currentVel.Z * 0.20
    local diffZ = predictedZ - hrp.Position.Z
    local isHigh = (currentPos.Y - myGoalLine.Position.Y) >= HIGH_SHOT_THRESHOLD
    local direction = nil

    if isHome then
        direction = (diffZ <= 0) and "right" or "left"
    else
        direction = (diffZ >= 0) and "right" or "left"
    end

    currentShotToken = currentShotToken + 1
    execute_dive(direction, isHigh)
    shotDived = true
    lastDiveAtShot = tick()
    return true
end

local function process_auto_dive()
    if not autoModeEnabled and not manualModeEnabled then
        diveScheduled = false
        return
    end

    local now = tick()
    if now - lastProcessTime < 0.0015 then return end
    lastProcessTime = now

    -- El armado no bloquea el frame: se re-evalúa hasta disparar. Antes un
    -- task.delay congelaba la dirección y el portero se tiraba al lado que ya no era.
    if now - lastDiveTime < DIVE_HARD_FLOOR then return end

    local ball = get_active_football()
    if not ball then return end

    -- ANTI BUG DE LÍNEA: un salto imposible del balón (reset / teletransporte en
    -- la línea) no es un tiro. Se descarta el vuelo, se anulan los reintentos de
    -- estirada en curso y no se reacciona a nada hasta que pase el bloqueo.
    if is_line_bugged(ball) then
        clear_flight()
        currentShotToken = currentShotToken + 1
        return
    end

    local char = LocalPlayer.Character
    if not char or not char:FindFirstChild("HumanoidRootPart") then return end
    local hrp = char.HumanoidRootPart

    local myGoalLine = get_my_goalline()
    if not myGoalLine then return end

    local currentVel = ball.AssemblyLinearVelocity
    local currentPos = ball.Position
    local currentSpeed = currentVel.Magnitude

    if shotDived and (now - lastDiveAtShot) > SHOT_DIVED_COOLDOWN then
        shotDived = false
    end

    if is_ball_in_possession(ball, char, currentSpeed) then
        reset_shot_state()
        lastHeldBallPos = currentPos
        return
    end

    if currentSpeed < MIN_SHOT_SPEED then
        local nearPlayer = find_initial_shooter(currentPos, char, SHOOTER_ID_RADIUS)
        reset_shot_state()
        if nearPlayer then
            lastPossessorHRP = nearPlayer
            lastPossessorTime = now
            lastHeldBallPos = currentPos
        end
        return
    end

    local toGoalX = myGoalLine.Position.X - currentPos.X
    if (toGoalX * currentVel.X) <= 0 then
        -- Un tick suelto con Vx invertida no borra el vuelo: tiene que sostenerse.
        if not awaySince then awaySince = now end
        if (now - awaySince) < SHOT_AWAY_HYSTERESIS then
            prevFrameSpeed = currentSpeed
            prevFrameTime = now
            return
        end
        reset_shot_state()
        return
    end
    awaySince = nil

    if not shotStartPos then
        if lastHeldBallPos and (now - lastPossessorTime) < 0.45 and (currentPos - lastHeldBallPos).Magnitude < 9.0 then
            shotStartPos = lastHeldBallPos
        else
            shotStartPos = currentPos
        end
        shotStartTime = now
        peakShotSpeed = 0
        ballLocked = true
        if lastPossessorHRP and lastPossessorHRP.Parent and (now - lastPossessorTime) < 0.65 then
            shooterHRP = lastPossessorHRP
        else
            shooterHRP = find_initial_shooter(shotStartPos, char)
        end
    end

    if shooterHRP == hrp or (hrp.Position - shotStartPos).Magnitude < 6.2 then
        return
    end

    if currentSpeed > peakShotSpeed then
        peakShotSpeed = currentSpeed
    end

    local travelDist = (currentPos - shotStartPos).Magnitude

    if travelDist >= 0.4 then
        if #ballHistory == 0 or (now - lastSampleTime) >= SAMPLE_INTERVAL then
            table.insert(ballHistory, { pos = currentPos, vel = currentVel, time = now })
            lastSampleTime = now
            if #ballHistory > MAX_HISTORY then
                table.remove(ballHistory, 1)
            end
        end
    end

    if manualModeEnabled and not autoModeEnabled then
        if now <= manualTriggerUntil then
            execute_manual_smart_dive()
        end
        prevFrameSpeed = currentSpeed
        prevFrameTime = now
        return
    end

    local lineImpact = get_game_trajectory_impact(myGoalLine)
    local shotAge = now - shotStartTime
    local separationExpired = (travelDist >= SEPARATION_EXPIRE_TRAVEL) or (shotAge >= SEPARATION_EXPIRE_TIME)

    if shooterHRP and shooterHRP.Parent then
        local distFromShooter = (currentPos - shooterHRP.Position).Magnitude
        local shooterToGK = (shooterHRP.Position - hrp.Position).Magnitude
        local shooterVel = shooterHRP.AssemblyLinearVelocity
        local shotDir = currentVel.Unit
        local shooterSpeedAlongShot = shooterVel:Dot(shotDir)
        local separationSpeed = currentSpeed - math.max(0, shooterSpeedAlongShot)

        local isDecelerating = (peakShotSpeed > 0 and currentSpeed < peakShotSpeed * 0.85)
        if #ballHistory >= 2 then
            local dtHist = ballHistory[#ballHistory].time - ballHistory[1].time
            if dtHist > 0.010 then
                local speedDropRate = (ballHistory[#ballHistory].vel.Magnitude - ballHistory[1].vel.Magnitude) / dtHist
                if speedDropRate < -26.0 then
                    isDecelerating = true
                end
            end
        end

        if distFromShooter < 15.0 and isDecelerating and not separationExpired then
            prevFrameSpeed = currentSpeed
            prevFrameTime = now
            return
        end

        if distFromShooter < 9.0 and not is_receding_from_shooter(shooterHRP) and not separationExpired then
            prevFrameSpeed = currentSpeed
            prevFrameTime = now
            return
        end

        local isUnregrabablePowerShot = (not isDecelerating)
            and ((lineImpact ~= nil and currentSpeed >= 52.0) or (currentSpeed >= CONFIRMED_POWER_SHOT_SPEED and separationSpeed >= 54.0 and #ballHistory >= 2))

        local requiredSeparation
        if isUnregrabablePowerShot then
            requiredSeparation = (shooterToGK >= 16.0) and 4.5 or 3.2
        else
            requiredSeparation = (shooterToGK >= 16.5)
                and SAFE_SEPARATION_FROM_SHOOTER
                or math.clamp(shooterToGK * 0.64, 5.8, SAFE_SEPARATION_FROM_SHOOTER)
        end

        -- La separación caduca por recorrido y por tiempo: un tirador mal
        -- identificado no puede bloquear el dive hasta tener la pelota encima.
        if distFromShooter < requiredSeparation and not separationExpired then
            prevFrameSpeed = currentSpeed
            prevFrameTime = now
            return
        end
    end

    if travelDist < MIN_STRAIGHT_DISPLACEMENT then
        prevFrameSpeed = currentSpeed
        prevFrameTime = now
        return
    end

    local acceleration = compute_clean_flight_acceleration()

    local hasCurve = (#ballHistory >= 3 and math.abs(acceleration.Z) > 12.5)
    local isCurved = hasCurve

    if isCurved and (travelDist < MIN_CURVE_DISPLACEMENT or #ballHistory < 2) then
        prevFrameSpeed = currentSpeed
        prevFrameTime = now
        return
    end

    local impact = nil
    local speedX = math.abs(currentVel.X)

    if speedX < REVERSE_CHECK_EPS then
        prevFrameSpeed = currentSpeed
        prevFrameTime = now
        return
    end

    local solved, solvedImpact = calculate_impact(currentPos, currentVel, acceleration, myGoalLine, 0, isCurved)
    if solved then
        impact = solvedImpact
    elseif lineImpact then
        local halfWidth = goal_half_width(myGoalLine) + WIDTH_TOLERANCE
        local diffZ = lineImpact.Z - myGoalLine.Position.Z
        local groundY = myGoalLine.Position.Y
        if (math.abs(diffZ) <= halfWidth) and (lineImpact.Y >= groundY - 3.5) and (lineImpact.Y <= groundY + GOAL_MAX_HEIGHT) then
            impact = lineImpact
        end
    end

    -- Respaldo: si el solve falla pero el balón llega al plano dentro del ancho, se
    -- usa el impacto lineal. Antes esto disparaba la estirada de inmediato; ahora solo
    -- aporta el punto y el momento / lado los decide la lógica del autodive 2.
    if not impact then
        local timeToLine = math.abs(myGoalLine.Position.X - currentPos.X) / speedX
        local zAtLine = currentPos.Z + currentVel.Z * timeToLine
        local diffZ = math.abs(zAtLine - myGoalLine.Position.Z)
        if timeToLine <= DIVE2.MAX_PREDICTION_TIME
            and diffZ <= (goal_half_width(myGoalLine) + FALLBACK_WIDTH_MARGIN) then
            impact = Vector3.new(myGoalLine.Position.X, currentPos.Y, zAtLine)
        end
    end

    if not impact then
        prevFrameSpeed = currentSpeed
        prevFrameTime = now
        return
    end

    -- Tras una estirada tuya (Q / L1) el autodive espera, como en el autodive 2.
    if tick() < GK.manualLockUntil then
        prevFrameSpeed = currentSpeed
        prevFrameTime = now
        return
    end

    -- VENTANA DE REACCIÓN (autodive 2): depende de la distancia, no es instantáneo.
    local timeToGK = math.abs(hrp.Position.X - currentPos.X) / speedX
    if timeToGK < DIVE2.MIN_PREDICTION_TIME or timeToGK > DIVE2.MAX_PREDICTION_TIME then
        prevFrameSpeed = currentSpeed
        prevFrameTime = now
        return
    end

    local distanceToGK = (currentPos - hrp.Position).Magnitude
    local reactionTime = math.clamp(
        DIVE2.MIN_REACTION_TIME + distanceToGK * DIVE2.DISTANCE_REACTION_SCALE,
        DIVE2.MIN_REACTION_TIME,
        DIVE2.MAX_REACTION_TIME
    )
    local reactionPoint = reactionTime + DIVE2.EARLY_DIVE_TIME - 0.10

    if currentSpeed >= DIVE2.FAST_SHOT_SPEED and timeToGK > 0.30 then
        reactionPoint = math.min(reactionPoint, timeToGK - 0.12)
    end

    if timeToGK > reactionPoint then
        prevFrameSpeed = currentSpeed
        prevFrameTime = now
        return
    end

    local heightAboveGround = impact.Y - myGoalLine.Position.Y
    local isHigh = heightAboveGround >= HIGH_SHOT_THRESHOLD

    local isHome = (myGoalLine.Position.X > 0)
    local accelZ = isCurved and acceleration.Z or 0
    local ballZAtGK = currentPos.Z + currentVel.Z * timeToGK + 0.5 * accelZ * (timeToGK * timeToGK)
    local diffAtGK = ballZAtGK - hrp.Position.Z
    local diffAtGoal = impact.Z - hrp.Position.Z

    local direction = resolve_dive_side(isHome, diffAtGoal)
    if direction == "center" and not DIVE2.CENTER_STRAIGHT_DIVE then
        direction = resolve_dive_direction(isHome, isCurved, diffAtGoal, diffAtGK, currentVel.Z)
    end

    if shotDived then
        prevFrameSpeed = currentSpeed
        prevFrameTime = now
        return
    end

    currentShotToken = currentShotToken + 1
    execute_dive(direction, isHigh)
    shotDived = true
    lastDiveAtShot = now
    clear_flight()
end

-- =========================================================
-- AUTOGK LATERAL (lógica de SHINKEHUB integrada al descubrimiento de BHR)
-- Usa el mismo balón y la misma línea de gol que el autodive, y el mismo
-- anti bug de línea. Se activa con J / ButtonB, aparte de F1 / P.
-- =========================================================
local function gk_clear_pending()
    GK.pendingBall = nil
    GK.pendingZ = nil
    GK.lastTargetZ = nil
    GK.jumped = false
end

local function gk_ball_controlled(ball, myChar)
    local onPlayer = ball:FindFirstChild("OnPlayer")
    if onPlayer then
        if onPlayer:IsA("BoolValue") then
            if onPlayer.Value == true then return true end
        elseif onPlayer:IsA("ObjectValue") then
            if onPlayer.Value ~= nil then return true end
        elseif onPlayer:IsA("StringValue") then
            if onPlayer.Value ~= "" then return true end
        end
    end

    local ballPos = ball.Position
    for _, player in ipairs(Players:GetPlayers()) do
        local c = player.Character
        if c and c ~= myChar then
            local otherHrp = c:FindFirstChild("HumanoidRootPart")
            if otherHrp and (ballPos - otherHrp.Position).Magnitude < GK_CFG.CONTROL_RADIUS then
                return true
            end
        end
    end

    return false
end

-- Predicción lineal hasta el plano del arco. No se modela gravedad (la del balón
-- de BHR no se conoce): en altura solo se descartan los tiros claramente por encima.
local function gk_predict_impact(ball, goalLine)
    local origin = ball.Position
    local vel = ball.AssemblyLinearVelocity

    if vel.Magnitude < GK_CFG.MIN_SHOT_SPEED then return nil end
    if math.abs(vel.X) < 2 then return nil end

    local t = (goalLine.Position.X - origin.X) / vel.X
    if t < GK_CFG.MIN_TIME_TO_GOAL or t > GK_CFG.MAX_TIME_TO_GOAL then
        return nil
    end

    local impactY = origin.Y + vel.Y * t
    local impactZ = origin.Z + vel.Z * t

    if impactY >= goalLine.Position.Y + GOAL_MAX_HEIGHT + GK_CFG.HEIGHT_MARGIN then
        return nil
    end

    local halfWidth = goal_half_width(goalLine) + GK_CFG.WIDTH_MARGIN
    if math.abs(impactZ - goalLine.Position.Z) > halfWidth then
        return nil
    end

    return Vector3.new(goalLine.Position.X, impactY, impactZ), t
end

-- Salto del portero cuando viene un tiro a puerta (mecánica de AUTOGT).
local function gk_perform_jump(hrp, hum)
    if hum.Health <= 0 then return false end

    local now = os.clock()
    if now - GK.lastJump < GK_CFG.JUMP_COOLDOWN then return false end

    local ok = pcall(function()
        hum:ChangeState(Enum.HumanoidStateType.Jumping)
        local v = hrp.AssemblyLinearVelocity
        hrp.AssemblyLinearVelocity = Vector3.new(v.X, GK_CFG.JUMP_UP, v.Z)
    end)

    if ok then
        GK.lastJump = now
        return true
    end
    return false
end

local function apply_autogk()
    if not GK.enabled or permanentlyDisabled then return end

    local char = LocalPlayer.Character
    local hrp = char and char:FindFirstChild("HumanoidRootPart")
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    if not hrp or not hum or hum.Health <= 0 then
        gk_clear_pending()
        return
    end

    local ball = get_active_football()
    if not ball or not ball.Parent then
        gk_clear_pending()
        return
    end

    -- Balón bugueado o en posesión de alguien: no es un tiro.
    if is_line_bugged(ball) or gk_ball_controlled(ball, char) then
        gk_clear_pending()
        return
    end

    local goalLine = get_my_goalline()
    if not goalLine then
        gk_clear_pending()
        return
    end

    local impact, timeToGoal = gk_predict_impact(ball, goalLine)
    if not impact then
        gk_clear_pending()
        return
    end

    local now = os.clock()

    if GK.pendingBall ~= ball then
        GK.pendingBall = ball
        GK.pendingSince = now
        GK.pendingZ = impact.Z
        GK.jumped = false
    elseif GK.pendingZ and math.abs(impact.Z - GK.pendingZ) > GK_CFG.CONFIRM_TOLERANCE then
        GK.pendingSince = now
        GK.pendingZ = impact.Z
        GK.jumped = false
    end
    GK.pendingZ = impact.Z

    local held = now - GK.pendingSince

    -- Si sale una estirada (automática o manual) ni se salta ni se mueve el HRP a mano.
    local tnow = tick()
    local diving = (tnow - lastDiveTime) < GK_CFG.PAUSE_AFTER_DIVE
        or (tnow - GK.manualDiveAt) < GK_CFG.PAUSE_AFTER_DIVE

    -- SALTO: una vez por tiro (se rearma si el tiro cambia o desaparece).
    if GK.jumpOn and not GK.jumped and not diving
        and held >= GK_CFG.JUMP_CONFIRM_DELAY
        and timeToGoal <= GK_CFG.JUMP_MAX_TIME_TO_GOAL then
        if gk_perform_jump(hrp, hum) then
            GK.jumped = true
        end
    end

    -- MOVIMIENTO LATERAL
    if not GK.lateralOn or diving then return end
    if held < GK_CFG.CONFIRM_DELAY then return end
    if now - GK.lastMove < GK_CFG.MOVE_COOLDOWN then return end

    local lateralOffset = math.clamp(
        impact.Z - hrp.Position.Z,
        -GK_CFG.MAX_LATERAL,
        GK_CFG.MAX_LATERAL
    )
    if math.abs(lateralOffset) < GK_CFG.MIN_OFFSET then return end

    local movement = math.clamp(
        lateralOffset * GK_CFG.STEP_FACTOR,
        -GK_CFG.MAX_STEP,
        GK_CFG.MAX_STEP
    )
    local targetZ = hrp.Position.Z + movement

    if GK.lastTargetZ and math.abs(targetZ - GK.lastTargetZ) < GK_CFG.MIN_TARGET_DELTA then
        return
    end

    GK.lastTargetZ = targetZ
    GK.lastMove = now

    local p = hrp.Position
    local newPosition = Vector3.new(p.X, p.Y, targetZ)

    pcall(function()
        hrp.CFrame = CFrame.new(newPosition, newPosition + hrp.CFrame.LookVector)
    end)
end

local function ensure_scene_watch()
    if not descendantConn then
        descendantConn = Workspace.DescendantAdded:Connect(function(v)
            if v:IsA("BasePart") and score_football_candidate(v) > -9999 then
                table.insert(allFootballs, v)
            end
        end)
    end
end

local function ensure_tracking()
    if not football or not goalLine1 or not goalLine2 then
        build_cache()
    end
    ensure_scene_watch()
    if not trackingConn then
        trackingConn = RunService.RenderStepped:Connect(process_auto_dive)
    end
    if not heartbeatConn then
        heartbeatConn = RunService.Heartbeat:Connect(process_auto_dive)
    end
end

-- Apaga solo autodive / manual. El AutoGK lateral sigue su propio interruptor.
local function stop_dive_modes()
    autoModeEnabled = false
    manualModeEnabled = false
    manualTriggerUntil = 0
    diveScheduled = false
    currentShotToken = currentShotToken + 1
    if trackingConn then
        trackingConn:Disconnect()
        trackingConn = nil
    end
    if heartbeatConn then
        heartbeatConn:Disconnect()
        heartbeatConn = nil
    end
    if descendantConn and not GK.enabled then
        descendantConn:Disconnect()
        descendantConn = nil
    end
    reset_shot_state()
end

local function start_autogk()
    GK.enabled = true
    GK.lastMove = 0
    GK.lastUpdate = 0
    gk_clear_pending()

    if not football or not goalLine1 or not goalLine2 then
        build_cache()
    end
    ensure_scene_watch()

    if not GK.conn then
        GK.conn = RunService.Heartbeat:Connect(function()
            if not GK.enabled then return end

            local now = os.clock()
            if now - GK.lastUpdate < GK_CFG.UPDATE_INTERVAL then return end
            GK.lastUpdate = now

            apply_autogk()
        end)
    end
end

local function stop_autogk()
    GK.enabled = false
    gk_clear_pending()
    if GK.conn then
        GK.conn:Disconnect()
        GK.conn = nil
    end
    if descendantConn and not (autoModeEnabled or manualModeEnabled) then
        descendantConn:Disconnect()
        descendantConn = nil
    end
end

-- F2 / secuencia de cierre: todo fuera.
local function stop_all_modes()
    stop_dive_modes()
    stop_autogk()
end

local function toggle_auto_mode()
    autoModeEnabled = not autoModeEnabled
    manualModeEnabled = false
    manualTriggerUntil = 0
    diveScheduled = false

    if autoModeEnabled then
        local ok = build_cache()
        if ok then
            ensure_tracking()
        else
            stop_dive_modes()
        end
    else
        stop_dive_modes()
    end
end

local function toggle_manual_mode()
    manualModeEnabled = not manualModeEnabled
    autoModeEnabled = false
    manualTriggerUntil = 0
    diveScheduled = false

    if manualModeEnabled then
        local ok = build_cache()
        if ok then
            ensure_tracking()
        else
            stop_dive_modes()
        end
    else
        stop_dive_modes()
    end
end

local function toggle_autogk()
    if permanentlyDisabled then return end
    if GK.enabled then
        stop_autogk()
    else
        start_autogk()
    end
end

local function trigger_manual_dive_l()
    if not manualModeEnabled then return end
    manualTriggerUntil = tick() + 0.25
    execute_manual_smart_dive()
end

-- Mando (ignora gameProcessed, el juego suele consumir estos botones) y pausa del
-- AutoGK lateral con cualquier estirada (manual o del propio script).
GK.inputConn = UserInputService.InputBegan:Connect(function(input)
    if permanentlyDisabled then return end
    local code = input.KeyCode
    if code == DIVE_KEY or code == Enum.KeyCode.ButtonL1 then
        GK.manualDiveAt = tick()
        -- Solo cuenta como estirada tuya si no es el eco de una que lanzó el propio script.
        if (tick() - lastDiveTime) > 0.5 then
            GK.manualLockUntil = tick() + DIVE2.MANUAL_DIVE_LOCK
        end
    elseif code == AUTOGK_TOGGLE_KEY_PAD then
        toggle_autogk()
    elseif code == AUTODIVE_TOGGLE_KEY_PAD then
        toggle_auto_mode()
    elseif code == AUTOGK_JUMP_TOGGLE_KEY_PAD then
        GK.jumpOn = not GK.jumpOn
    end
end)

local shutdownSequence = {
    Enum.KeyCode.Nine,
    Enum.KeyCode.Nine,
    Enum.KeyCode.Nine,
    Enum.KeyCode.One
}

inputConnection = UserInputService.InputBegan:Connect(function(input, gp)
    if permanentlyDisabled or gp then return end

    local now = tick()
    if now - shutdownSequenceLastInput > 2 then
        shutdownSequenceIndex = 1
    end
    shutdownSequenceLastInput = now

    if input.KeyCode == shutdownSequence[shutdownSequenceIndex] then
        shutdownSequenceIndex = shutdownSequenceIndex + 1
        if shutdownSequenceIndex > #shutdownSequence then
            stop_all_modes()
            permanentlyDisabled = true
            if inputConnection then
                inputConnection:Disconnect()
                inputConnection = nil
            end
            if GK.inputConn then
                GK.inputConn:Disconnect()
                GK.inputConn = nil
            end
            return
        end
    else
        shutdownSequenceIndex = (input.KeyCode == Enum.KeyCode.Nine) and 2 or 1
    end

    if input.KeyCode == ENABLE_KEY then
        toggle_auto_mode()
    elseif input.KeyCode == MANUAL_TOGGLE_KEY then
        toggle_manual_mode()
    elseif input.KeyCode == MANUAL_DIVE_KEY then
        trigger_manual_dive_l()
    elseif input.KeyCode == AUTOGK_TOGGLE_KEY then
        toggle_autogk()
    elseif input.KeyCode == AUTOGK_JUMP_TOGGLE_KEY then
        GK.jumpOn = not GK.jumpOn
    elseif input.KeyCode == AUTOGK_LATERAL_TOGGLE_KEY then
        GK.lateralOn = not GK.lateralOn
    elseif input.KeyCode == DISABLE_KEY then
        stop_all_modes()
    end
end)