-- The drag wheelie itself: the launch, the balance, the dial, the steering with the front up, and the result line.
--
-- Standing still, hold the brake and the throttle, then let the brake go: the car launches and its front comes up.
-- From there it is a balance game. The mod holds the car at the angle the dial's needle says, and the needle is kept on
-- the green spot with the throttle (up), the brake (down) and the left stick (back = up, forward = down). One launch,
-- one wheelie: once the front is down the car is the game's own until the next launch.
--
-- How it moves the car. GTA VI has no native for a car's wheelie, and setting an entity's speed fights the physics.
-- What works is an impulse (APPLY_FORCE_TO_ENTITY, kind 1, scaled by the vehicle's mass): two equal and opposite pushes
-- at either end of the car turn it without moving it. The mod measures how fast the car turns from where its nose and
-- its top point frame by frame, and pushes it towards the angle the needle asks for. In the air it is the game's.

local C = require("core")
local SET = require("settings")
local keys = require("keys")
local BUMPER = require("bumper")
local cfg, HAS, try = SET.cfg, C.HAS, C.try
local TAG = C.TAG

local M = {}  -- what main.lua and the menu use

local function clamp(x, a, b) if x < a then return a elseif x > b then return b end return x end

-- What a car is like. arm: metres ahead of and behind its middle that a turning push is made at. gain, yaw: the turning
-- speed (rad/s) a push of 1 m/s at each end gives. least: the front this far up (degrees) is a wheelie.
local CAR = {arm = 1.3, gain = 0.85, yaw = 1.5, yawMost = 0.25, least = 3.5, keep = 0.95}

local INPUT_ACCELERATE = vh.joaat("INPUT_VEH_ACCELERATE")
local INPUT_BRAKE = vh.joaat("INPUT_VEH_BRAKE")

-- ---- maths ---------------------------------------------------------------------------------------------------------

local function sub(a, b) return {x = a.x - b.x, y = a.y - b.y, z = (a.z or 0) - (b.z or 0)} end
local function dot(a, b) return a.x * b.x + a.y * b.y + a.z * b.z end
local function cross(a, b) return {x = a.y * b.z - a.z * b.y, y = a.z * b.x - a.x * b.z, z = a.x * b.y - a.y * b.x} end
local function norm(a)
  local l = math.sqrt(dot(a, a))
  if l < 1e-6 then return nil end
  return {x = a.x / l, y = a.y / l, z = a.z / l}
end
local RAD = math.pi / 180

-- ---- state ---------------------------------------------------------------------------------------------------------

local S = {
  car = nil, ready = false, can = false, name = nil,
  -- motion: where the car is and how it is turned (its right, forward and up axes in the world), and how fast it
  -- turns about each of its own axes (rad/s): pitch (nose up +), yaw (nose left +), roll (right side down +)
  pos = nil, prevO = nil, pitch = 0, roll = 0, w = {p = 0, y = 0, r = 0},
  speed = 0, vx = 0, vy = 0, vz = 0, inAir = false, onAll = true,
  -- the pitch pushes: this frame's, and the watch on them
  pushed = nil, noRot = false, rotStrikeAt = nil, pc = nil, pcUsed = false, hag = nil, restHag = nil,
  -- the launch it waits for, or the run that is on; the wheelie and its dial; what comes after it
  drag = nil, wh = nil, setDown = nil, loopOut = nil,
  -- the keyboard: driving on it, the lean its two keys give (back 1, forward -1), its throttle eased
  keys = false, keyLean = 0, keyGas = 0, padAt = nil,
  -- the line under the dial when a wheelie is over, and the longest one (metres, kept in store.json)
  shown = nil, best = 0,
  dbgAt = 0,
}
do
  local b = vh.store.get("best", 0)
  if type(b) == "number" and b == b and b > 0 then S.best = b end
end

-- The longest wheelie goes to store.json, a file written on the game's own thread: so not while he drives, only once he
-- stands on both pedals, is out of the car, as the pause menu comes, or as the mod goes.
local SAVE = {}
function SAVE.later(key, value)
  S.unsaved = S.unsaved or {}
  S.unsaved[key] = value
end
function SAVE.now()
  local u = S.unsaved
  if not u then return end
  S.unsaved = nil
  for key, value in pairs(u) do vh.store.set(key, value) end
end

-- ---- reading the car -----------------------------------------------------------------------------------------------

local AHEAD, ABOVE = {x = 0.0, y = 1.0, z = 0.0}, {x = 0.0, y = 0.0, z = 1.0}

local function orient(car)
  local p = try("ENTITY::GET_ENTITY_COORDS", car, true)
  local a = try("ENTITY::GET_OFFSET_FROM_ENTITY_IN_WORLD_COORDS", car, AHEAD)
  local u = try("ENTITY::GET_OFFSET_FROM_ENTITY_IN_WORLD_COORDS", car, ABOVE)
  if type(p) ~= "table" or type(a) ~= "table" or type(u) ~= "table" then return nil end
  local F = norm(sub(a, p))
  local U0 = F and norm(sub(u, p))
  if not U0 then return nil end
  local R = norm(cross(F, U0))
  if not R then return nil end
  local U = cross(R, F)
  return {x = p.x, y = p.y, z = p.z or 0}, F, R, U
end

-- where the car is and its axes, in one table
local function axes(car)
  local pos, F, R, U = orient(car)
  return pos and {pos = pos, F = F, R = R, U = U}
end

local function turned(F0, R0, U0, F, R, U)
  return {
    p = math.asin(clamp((dot(F, U0) - dot(U, F0)) / 2, -1, 1)),
    y = math.asin(clamp((dot(R, F0) - dot(F, R0)) / 2, -1, 1)),
    r = math.asin(clamp((dot(U, R0) - dot(R, U0)) / 2, -1, 1)),
  }
end

-- ---- the pitch pushes ----------------------------------------------------------------------------------------------
-- Two equal and opposite pushes, one at each end of the car, turn it about its middle without moving it. Each is an
-- impulse in the car's own axes, scaled by its mass. Nothing about the pushes is learnt while driving: the car's own
-- springs, the engine and the ground turn it too, at the same moments. The mod asks for an angle (pitchRamp): a small
-- push each frame that takes the nose to an angle and holds it there, never more than GROUND_MOST in one frame.

local GROUND_MOST = 0.4     -- m/s at each end in one frame
local ALPHA_MOST = 22       -- rad/s2: the most turning acceleration asked for
local ROLL_MOST = 30 * RAD  -- leaning further than this no pitch push is given: it would only twist

-- (CARRIED: pushed up by so much besides, the whole car, which the road under its tail does)
local function pitchPush(car, up, carried)
  if S.noRot then return end
  up = clamp(up, -GROUND_MOST, GROUND_MOST)
  -- Where a push is made is given along the WORLD's axes, from the car's middle: so the game takes it, whatever the
  -- flag says. The push itself is in the car's axes.
  -- (entity, 1 = an impulse, the push, where, bone 0, push in the car's axes, -, scaled by its mass, no sound,
  -- scaled with slow motion)
  local o = S.prevO
  if not o then return end
  local half = (carried or 0) / 2
  if math.abs(up) > 1e-4 or half > 1e-4 then
    local arm = CAR.arm
    local at = {x = o.F.x * arm, y = o.F.y * arm, z = o.F.z * arm}
    try("ENTITY::APPLY_FORCE_TO_ENTITY", car, 1, {x = 0.0, y = 0.0, z = half + up}, at, 0, true, true, true, false,
      true)
    try("ENTITY::APPLY_FORCE_TO_ENTITY", car, 1, {x = 0.0, y = 0.0, z = half - up}, {x = -at.x, y = -at.y, z = -at.z},
      0, true, true, true, false, true)
  end
  S.pushed = (S.pushed or 0) + up
end

-- The nose taken to an angle (GOAL, radians nose up) at RATE (rad/s), and held there. The angle asked for moves towards
-- the goal at that rate and never runs more than PC.LEAD ahead of the car, so a car that can't follow is never pushed
-- harder for it. The push is for a turning acceleration: so much for each degree still to go, less for the turning
-- speed there is already, and a share that builds up while the car hangs short of the angle (what gravity takes). That
-- holds a car steady whether the game makes two or three times more or less of a push than the mod thinks.
local PC = {KP = 30, KD = 9, KI = 55, I_MOST = 16, LEAD = 12 * RAD, LEAD_DOWN = 30 * RAD}

local function pitchRamp(car, goal, rate, dt)
  local pc = S.pc
  if not pc then
    pc = {i = 0, target = S.pitch}
    S.pc = pc
  end
  local step = rate * dt
  -- (and never into the road with its tail, but for a car that is to go over)
  local borne = S.loopOut and 0 or BUMPER.carry(goal, dt)
  if not S.loopOut then goal = BUMPER.limit(goal) end
  pc.target = pc.target + clamp(goal - pc.target, -step, step)
  -- (a car steeper than asked is brought back harder than one is lifted)
  local lead = math.abs(S.pitch) > math.abs(goal) and PC.LEAD_DOWN or PC.LEAD
  pc.target = clamp(pc.target, S.pitch - lead, S.pitch + lead)
  local e = pc.target - S.pitch
  -- (the share that builds up builds a third as fast while the car is far over the angle asked for: it would be wound
  -- up by the time the car is back, and take it on down through)
  local carried = math.abs(S.pitch) > math.abs(pc.target) and math.abs(e) > 10 * RAD
  pc.i = clamp(pc.i + PC.KI * (carried and 0.35 or 1) * e * dt, -PC.I_MOST, PC.I_MOST)
  -- (back at the angle: some of it is let go)
  if pc.eWas and pc.eWas * e < 0 then pc.i = pc.i * CAR.keep end
  pc.eWas = e
  local alpha = clamp(PC.KP * e - PC.KD * S.w.p + pc.i, -ALPHA_MOST, ALPHA_MOST)
  if math.abs(S.roll) > ROLL_MOST then return end
  -- The watch on the pushes: pushed a fair amount for a fifth of a second and the car rolls hard, or runs fast away
  -- from the angle asked for: the pushes aren't doing what they are for. They rest for three seconds and the car is the
  -- game's, and the log says so.
  S.restFor = math.max(0, (S.restFor or 0) - dt)
  if S.restFor > 0 then return end
  local u = clamp(alpha * dt / CAR.gain, -GROUND_MOST, GROUND_MOST)
  if not S.loopOut then u = clamp(BUMPER.ease(u, CAR.gain, S.pitch, S.w.p, dt), -GROUND_MOST, GROUND_MOST) end
  local hard = math.abs(pc.last or 0) > 0.1
  local wrong = hard and (math.abs(S.w.r) > 1.5 or (e * S.w.p < 0 and math.abs(S.w.p) > 1.5 and math.abs(e) > 10 * RAD))
  pc.bad = wrong and (pc.bad or 0) + dt or math.max(0, (pc.bad or 0) - dt * 0.5)
  if pc.bad > 0.2 then
    S.restFor, S.pc = 3, nil
    if (S.restSaid or 0) < 20 then
      S.restSaid = (S.restSaid or 0) + 1
      vh.log(string.format("%s: the pushes aren't holding the car (pitch %.0f, asked %.0f, turning %.1f / roll " ..
        "%.1f rad/s, heading %.0f): resting them for 3 s", TAG, S.pitch / RAD, pc.target / RAD, S.w.p, S.w.r,
        S.prevO and math.atan(S.prevO.F.x, S.prevO.F.y) / RAD or 0))
    end
    return
  end
  pc.last = u
  pitchPush(car, u, borne)
  S.pcUsed = true
end


-- The watch on last frame's push: a jump in the car's turning far beyond any push, with nothing hit, twice in a
-- second, turns the pushes off until the mod is loaded again (a game that takes them wrongly).
local function pushCheck(car, wWas, now)
  local u = S.pushed
  S.pushed = nil
  if not u or u == 0 or not wWas then return end
  local dw = S.w.p - wWas.p
  if math.abs(dw) > 25 and try("ENTITY::HAS_ENTITY_COLLIDED_WITH_ANYTHING", car) ~= true then
    if S.rotStrikeAt and now - S.rotStrikeAt <= 1000 then
      S.noRot = true
      vh.log(string.format("%s: twice in a second a push was followed by a jump of %.0f rad/s in the car's " ..
        "turning with nothing hit: the pushes are off until the mod is loaded again", TAG, dw))
    else
      S.rotStrikeAt = now
    end
  end
end

-- ---- the pedals ----------------------------------------------------------------------------------------------------

local function pedals(pad)
  local throttle = pad and type(pad.rt) == "number" and pad.rt or 0
  local brake = pad and type(pad.lt) == "number" and pad.lt or 0
  if throttle < 0.05 and try("PAD::IS_CONTROL_PRESSED", 0, INPUT_ACCELERATE) == true then throttle = 1 end
  if brake < 0.05 and try("PAD::IS_CONTROL_PRESSED", 0, INPUT_BRAKE) == true then brake = 1 end
  return throttle, brake
end

-- ---- the keyboard --------------------------------------------------------------------------------------------------
-- The keys give the game a throttle and a brake, all or nothing, and no stick to lean with. So two keys of the mod's
-- own are the driver's weight, back and forward. A throttle that is only on or off can't carry a needle either, so on
-- the keys the throttle held holds the needle still, and the two keys take it up and down. Let go, the front drops.
--
-- S.keys: is he driving on the keys? With no controller, yes. With one connected, from a press of a lean key until the
-- controller's left stick is moved up or down.
local KEYS = {IN = 8, OUT = 12, GAS = 6, UP = 0.35, DOWN = 0.9, STICK = 0.3, GONE_MS = 1000}

function KEYS.down(key)
  for _, name in ipairs(cfg.keys[key]) do if vh.key_down(name) == true then return true end end
  return false
end
function KEYS.on() return #cfg.keys.key_lean_back > 0 and #cfg.keys.key_lean_forward > 0 end

function KEYS.tick(now, dt, pad, throttle)
  if pad then S.padAt = now end
  local gone = not pad and now - (S.padAt or -1e9) >= KEYS.GONE_MS
  local back, forward = false, false
  if KEYS.on() and not C.menuOpen then back, forward = KEYS.down("key_lean_back"), KEYS.down("key_lean_forward") end
  S.keyBack, S.keyForward = back, forward
  if not KEYS.on() then S.keys = false
  elseif back or forward or gone then S.keys = true
  elseif pad and math.abs(tonumber(pad.ly) or 0) > KEYS.STICK then S.keys = false end
  local function ease(v, goal, rate) return v + clamp(goal - v, -rate * dt, rate * dt) end
  local goal = (back and 1 or 0) - (forward and 1 or 0)
  local lean = S.keyLean or 0
  S.keyLean = ease(lean, goal, goal * lean < 0 and KEYS.IN + KEYS.OUT or goal ~= 0 and KEYS.IN or KEYS.OUT)
  S.keyGas = ease(S.keyGas or 0, throttle, KEYS.GAS)
end

-- What the keys do, in one line (for the menu)
function KEYS.says()
  if not KEYS.on() then return nil end
  return cfg.keys.key_lean_back[1] .. " lifts the front, " .. cfg.keys.key_lean_forward[1] .. " drops it"
end

-- ---- steering with the front up ------------------------------------------------------------------------------------
-- With its front wheels up a car has nothing to steer with. So while a wheelie is on two things are pushed, and nothing
-- at any other time:
--   * the nose: a pair of equal and opposite pushes across its two ends, towards the turning speed the stick asks for.
--     Never against the game's own turning while the stick is held.
--   * the way it goes: a push across its path towards where the nose points, so it neither speeds the car up nor slows
--     it.
-- The turn asked for is so much sideways acceleration (LAT) at any speed: tight when slow, wide when fast. Leaning far
-- into the turn, or with the nose far off the path, the nose is pushed less and then not at all: no spin.
local STEER = {
  LAT = 6.5,                  -- m/s2 to the side at the full stick and drag_steering = 1
  RATE = 60 * RAD,            -- and never a tighter turn than this (rad/s)
  DEAD = 0.12, CURVE = 1.3,   -- the stick's middle, and how gently it begins
  IN = 0.12, IN_KEYS = 0.25, OUT = 0.25,  -- seconds the turn takes to come in (a key is all or nothing) and to go
  UP = 0.3,                   -- seconds from the wheelie's start to the whole of it
  KP = 7, KI = 12, I_MOST = 5, ALPHA = 9,  -- the nose: 1/s, 1/s2, and at most so much turning acceleration (rad/s2)
  FOLLOW = 3,                 -- how quickly the path is brought round to the nose (1/s)
  SLIP0 = 12 * RAD, SLIP1 = 24 * RAD,   -- the nose this far off the path: pushed less, and no more
  LEAN0 = 10 * RAD, LEAN1 = 20 * RAD,   -- the same for how far the car leans into the turn
  REST_MS = 3000,
}
STEER.LR = vh.joaat("INPUT_VEH_MOVE_LR")

-- the stick (or the keys), -1 (left) to 1 (right), its dead middle taken out
function STEER.stick(pad)
  local x = pad and tonumber(pad.lx) or 0
  if S.keys and math.abs(x) < STEER.DEAD then x = tonumber(try("PAD::GET_CONTROL_NORMAL", 0, STEER.LR)) or 0 end
  if x ~= x then return 0 end
  local a = clamp((math.abs(x) - STEER.DEAD) / (1 - STEER.DEAD), 0, 1) ^ STEER.CURVE
  return x < 0 and -a or a
end

-- 1 up to LOW, 0 from HIGH on
local function fade(x, low, high) return clamp((high - x) / (high - low), 0, 1) end

function STEER.tick(now, dt, car, pad)
  local wh, o = S.wh, S.prevO
  local share = cfg.drag_steering
  if not (wh and o) or share <= 0 or S.noRot or now < (S.steerRest or 0) or (S.restFor or 0) > 0 then
    S.steer = nil
    return
  end
  local flat = math.sqrt(o.F.x * o.F.x + o.F.y * o.F.y)
  local v = math.sqrt(S.vx * S.vx + S.vy * S.vy)
  if S.inAir or flat < 0.2 or v < 1.5 or dt <= 0 then return end
  local st = S.steer
  if not st then
    st = {want = 0, i = 0, bad = 0}
    S.steer = st
  end
  local x = STEER.stick(pad)
  local held = x ~= 0
  local most = math.min(STEER.LAT * share / math.max(v, 3), STEER.RATE)
  local goal = x * most * math.min(1, wh.t / STEER.UP)
  local ease = not held and STEER.OUT or S.keys and STEER.IN_KEYS or STEER.IN
  st.want = st.want + (goal - st.want) * math.min(1, dt / ease)
  if not held and math.abs(st.want) < 1 * RAD then
    S.steer = nil  -- (the stick let go and the turn over: the bike is the game's)
    return
  end
  local dir = (held and x or st.want) > 0 and 1 or -1
  local turning = -S.w.y / flat                             -- how fast the nose turns to the right
  local slip = math.asin(clamp((o.F.x * S.vy - o.F.y * S.vx) / (flat * v), -1, 1))  -- the nose, right of the path
  local e = st.want - turning
  if held and e * dir < 0 then e = 0 end                    -- (the game turns it more than that by itself: let it)
  st.i = held and clamp(st.i + STEER.KI * e * dt, -STEER.I_MOST, STEER.I_MOST) or 0
  if st.i * dir < 0 then st.i = 0 end
  if e == 0 then st.i = st.i * math.max(0, 1 - 4 * dt) end
  local alpha = clamp(STEER.KP * e + st.i, -STEER.ALPHA, STEER.ALPHA)
  if alpha * dir > 0 then
    alpha = alpha * fade(S.roll * dir, STEER.LEAN0, STEER.LEAN1) * fade(slip * dir, STEER.SLIP0, STEER.SLIP1)
  end
  local u = clamp(alpha * flat * dt / CAR.yaw, -CAR.yawMost, CAR.yawMost)
  local wrong = u * dir > 0.005 and turning * dir < -0.35
  st.bad = wrong and st.bad + dt or math.max(0, st.bad - dt)
  if st.bad > 0.5 then
    S.steer, S.steerRest = nil, now + STEER.REST_MS
    if (S.steerSaid or 0) < 10 then
      S.steerSaid = (S.steerSaid or 0) + 1
      vh.log(string.format("%s: the steering's pushes turn the car the wrong way (asked %.0f, turning %.0f " ..
        "degrees/s, heading %.0f): resting them for 3 s", TAG, st.want / RAD, turning / RAD,
        math.atan(o.F.x, o.F.y) / RAD))
    end
    return
  end
  if math.abs(u) > 1e-4 then
    local arm = CAR.arm
    local at = {x = o.F.x * arm, y = o.F.y * arm, z = o.F.z * arm}
    try("ENTITY::APPLY_FORCE_TO_ENTITY", car, 1, {x = u, y = 0.0, z = 0.0}, at, 0, true, true, true, false, true)
    try("ENTITY::APPLY_FORCE_TO_ENTITY", car, 1, {x = -u, y = 0.0, z = 0.0}, {x = -at.x, y = -at.y, z = -at.z}, 0,
      true, true, true, false, true)
  end
  local side = 0
  if slip * dir > 0 and st.want * dir > 0 then
    side = dir * math.min(STEER.FOLLOW * math.abs(math.sin(slip)), math.abs(st.want)) * v * dt
    try("ENTITY::APPLY_FORCE_TO_ENTITY_CENTER_OF_MASS", car, 1, {x = side * S.vy / v, y = -side * S.vx / v, z = 0.0},
      false, false, true, false)
  end
  local path = math.atan(S.vx, S.vy)
  if math.abs(x) > 0.5 and st.path and st.dir == dir then
    local d = path - st.path
    if d > math.pi then d = d - 2 * math.pi elseif d < -math.pi then d = d + 2 * math.pi end
    local n = wh.steer or {t = 0, asked = 0, nose = 0, path = 0, u = 0, side = 0}
    wh.steer = n
    n.t, n.asked, n.nose, n.path = n.t + dt, n.asked + st.want * dir * dt, n.nose + turning * dir * dt, n.path + d * dir
    n.u, n.side = n.u + u * dir, n.side + side * dir
  end
  st.path, st.dir = path, dir
end

function STEER.says(wh)
  local n = wh.steer
  if not n or n.t < 0.3 then return "" end
  return string.format(", steered %.1f s: asked %.0f, nose %.0f, path %.0f degrees/s, pushed %.1f and %.1f m/s2", n.t,
    n.asked / n.t / RAD, n.nose / n.t / RAD, n.path / n.t / RAD, n.u / n.t, n.side / n.t)
end

-- ---- the balance and its dial --------------------------------------------------------------------------------------
-- The dial's needle B runs from -1 (the front falling back down) through 0 (the dial's middle) to +1 (over the top). It
-- runs away from the green spot by itself, quicker the further out it is and the longer the wheelie lasts, with a
-- little wobble; the throttle lifts it, the brake brings it down, and the stick (back = up) trims it. The mod holds
-- the car at the angle the needle says: the dial's middle angle (drag_angle) plus its span for each whole needle. Off
-- +1 the car goes over (drag_flip) or its front drops, off -1 the front comes down.

-- How far the car's angle moves for a whole needle
local function meterSpan(mid) return clamp(mid - 5 * RAD, 4 * RAD, 16 * RAD) end
-- the needle a second at full throttle
local GAS = 2.0
-- The brake brings the front down by how hard it is pressed and by how far over the needle is: on the green spot or
-- under it even a full press only eases it down, well over the spot it is the save. Cross counts as most of a press.
local BRAKE_EASY, BRAKE_SAVE, BRAKE_CURVE, CROSS_BRAKE = 0.9, 2.0, 1.4, 0.7
-- The driver's weight, the stick. Held back it helps a little; pushed forward it pulls the front down, and fast; and a
-- move of it counts at once and then fades.
local LEAN_BACK, LEAN_DOWN, LEAN_KICK, LEAN_TAU = 0.35, 1.6, 0.75, 0.4
-- The throttle that keeps the needle still: HOLD_SLOW of it up to 8 m/s, HOLD_FAST from 15, and from there it goes to
-- what the driver has been giving for the last second or so (HOLD_TAU), so the speed is theirs to choose. The full
-- throttle always lifts the needle, by no less than UP_FULL a second, and under the spot the needle's running away is
-- never more than a share of that (RUN_MOST, RUN_HARD more at the top difficulty): more gas is more nose, always.
local WH = {HOLD_SLOW = 0.46, HOLD_FAST = 0.72, UP_FULL = 0.85, RUN_MOST = 0.5, RUN_HARD = 0.25, SPOT_NEAR = 0.15,
  HOLD_TAU = 1.0, HOLD_AFTER = 1.0, HOLD_MIN = 0.3, HOLD_MAX = 0.95, DOWN = 1.44,
  SPOT_TOP = 0.55, SPOT_VTOP = 40,
  ALL_MS = 200,                                    -- on all its wheels for this long it is in no wheelie
  SHOW_MS = 2600, LOST_MS = 1600, COUNT_S = 0.8}   -- the result line; a wheelie counts once it has lasted COUNT_S
local INST0, INST_GROW = 0.5, 0.1  -- the needle's drift away from the middle (1/s), and its growth each second
local ASSIST_PULL = 3.0      -- the wheelie assist's pull to the green spot at 100 % (1/s)
-- The green spot goes with the speed: the faster the wheelie, the further up the dial it is and the higher the nose
-- rides; slow down and it comes back down. It wanders a little too, more at a higher difficulty.
local SPOT_SLOW, SPOT_FAST = -0.4, 0.4    -- where the spot is at SPOT_V0 and under, and at SPOT_V1
local SPOT_V0, SPOT_V1 = 6, 26            -- m/s
local SPOT_ACC = 0.02                     -- and so much further for each m/s2 the bike gains (or back, losing)
local SPOT_MOST = 0.6                     -- never nearer the dial's ends than this
local SPOT_RATE = 0.35                    -- and never faster than this (needles a second)
local GREEN_HALF = 0.2                    -- the green is this far each side of the spot (less when it is harder)
-- The harder the difficulty, the faster the needle runs the further it is from the spot, the sooner it gets lively, and
-- the narrower the green. Nothing of it at the easy difficulties (1 to 3).
local RUNAWAY, GROW_MORE, GREEN_LESS = 2.5, 0.5, 0.08
local EASE_IN = 1.0          -- seconds over which the needle comes alive (half that at the top difficulty)
local SET_DOWN_RATE = 130 * RAD  -- the front on its way back down after a wheelie: no hanging about
local LIFT_RATE = 75 * RAD
local HOLD_RATE = 120 * RAD  -- how fast the bike follows the needle
local LOOP_RATE = 90 * RAD   -- looping out: the nose goes on up this fast until the bike is past its own balance
local LOOP_PAST = 9 * RAD    -- (this far past the dial's OVER end), then the mod lets go
local LOOP_MS = 700
local BLIP_MS = 250          -- a wheelie lasts through this long off the ground (a bump)

local function stickY(pad)
  -- (ViceHook's pad.ly is under zero with the stick pulled back)
  local ly = pad and type(pad.ly) == "number" and -pad.ly or 0
  if cfg.invert_stick then ly = -ly end
  if math.abs(ly) < 0.15 then return 0 end
  return ly  -- > 0: pulled back
end

local function balancePoint() return BUMPER.middle(cfg.drag_angle * RAD, meterSpan) end

local function wobble(t, seed)
  return 0.55 * math.sin(t * 1.7 + seed) + 0.3 * math.sin(t * 3.1 + seed * 2.3) + 0.15 * math.sin(t * 5.3 + seed * 0.7)
end

-- How lively the needle is, and how much of the balancing the mod does (%)
local function lively() return SET.LEVELS[cfg.drag_difficulty][2] end
local function helped() return SET.LEVELS[cfg.drag_difficulty][1] end

-- 0 at the easy difficulties (1 to 3) to 1 at the top one
local function hardness() return clamp((lively() - 0.3) / 2.2, 0, 1) end

local function greenHalf() return GREEN_HALF - GREEN_LESS * hardness() end

-- (with no wheelie given: only where the speed has the spot)
local function spotGoal(wh)
  local bySpeed = SPOT_SLOW + (SPOT_FAST - SPOT_SLOW) * clamp((S.speed - SPOT_V0) / (SPOT_V1 - SPOT_V0), 0, 1) +
    (WH.SPOT_TOP - SPOT_FAST) * clamp((S.speed - SPOT_V1) / (WH.SPOT_VTOP - SPOT_V1), 0, 1)
  if not wh then return bySpeed end
  local acc = SPOT_ACC * clamp(wh.acc or 0, -4, 4)
  local wander = (0.03 + 0.09 * hardness()) *
    (0.6 * math.sin(wh.tm * 1.1 + wh.seed * 1.9) + 0.4 * math.sin(wh.tm * 2.7 + wh.seed * 0.6))
  return clamp(bySpeed + acc + wander, -SPOT_MOST, SPOT_MOST)
end

-- How far up the mod's help brings the front after a launch: a little under where the green spot is at this speed, and
-- further under it the harder the difficulty. From there it is the driver's throttle that carries it.
local function liftNeedle() return clamp(spotGoal() - 0.05 - 0.3 * hardness(), -0.85, 0.3) end

local function wheelieStart(now)
  S.wh = {b = nil, t = 0, tm = 0, dist = 0, seed = (now % 997) / 97, airMs = 0, top = 0}
  S.setDown, S.shown = nil, nil
end

-- When a wheelie is over its length stands for a moment under where the dial was, with the longest one so far, or NEW
-- BEST. One that goes over the top, or over on its side, is lost.
local function result(wh, now, how)
  if wh.t < WH.COUNT_S or how == "over" then return end
  if how == "loop" then
    S.shown = {lost = "TOO FAR BACK", untilAt = now + WH.LOST_MS}
    return
  end
  local m = math.floor(wh.dist + 0.5)
  if m < 1 then return end
  local was = S.best
  if m > was then
    S.best = m
    SAVE.later("best", m)
  end
  S.shown = {m = m, best = m > was, was = was, untilAt = now + WH.SHOW_MS}
end

local function wheelieEnd(now, how)
  local wh = S.wh
  S.wh = nil
  if not wh then return end
  if (S.whSaid or 0) < 40 then
    S.whSaid = (S.whSaid or 0) + 1
    vh.log(string.format("%s: wheelie %.1f s, %.0f m, highest %.0f degrees, ended: %s (needle %s)%s", TAG, wh.t,
      wh.dist, wh.top / RAD, how, wh.b and string.format("%+.2f", wh.b) or "not yet", STEER.says(wh)))
  end
  result(wh, now, how)
  if how == "loop" and cfg.drag_flip then
    S.loopOut = {untilAt = now + LOOP_MS}
  elseif cfg.soft_set_down and how ~= "air" and how ~= "over" then
    S.setDown = {untilAt = now + 900}
  end
end

local function wheelieTick(now, dt, car, pad, throttle, brake)
  local sy = S.keys and S.keyLean or stickY(pad)
  local bp = balancePoint()
  local a = S.pitch  -- how far up the front is
  local wh = S.wh
  local span = meterSpan(bp)
  -- (where the mod's help ends and the dial's needle begins: a little under the green spot at this speed)
  local from = bp + liftNeedle() * span
  if S.inAir then
    -- off the ground for a moment (a bump): nothing is pushed and the needle waits. Longer: it was a jump
    wh.airMs = wh.airMs + dt * 1000
    if wh.airMs > BLIP_MS then wheelieEnd(now, "air") end
    return
  end
  wh.airMs = 0
  if S.onAll and a < BUMPER.least(CAR.least * RAD) * 0.6 then wheelieEnd(now, "down") return end
  -- (the front is down once the car has been on all its wheels for a moment, whatever its angle: up a slope, or sat on
  -- its springs under the throttle, its nose is higher than that with nothing in the air)
  wh.allMs = S.onAll and (wh.allMs or 0) + dt * 1000 or 0
  if wh.allMs > WH.ALL_MS then wheelieEnd(now, "down") return end
  if S.speed < 0.8 then wheelieEnd(now, "slow") return end
  if math.abs(S.roll) > 45 * RAD then wheelieEnd(now, "over") return end
  wh.t = wh.t + dt
  wh.dist = wh.dist + S.speed * dt
  wh.top = math.max(wh.top, a)
  -- the needle takes over once the front is nearly up there (or after a moment, whichever is first)
  if not wh.b then
    if a >= from - 3 * RAD or wh.t > 0.6 then
      wh.b = clamp((a - bp) / span, -0.85, 0.3)
      -- the green spot starts where the speed has it, but near the needle: it doesn't begin out of reach
      wh.c = clamp(spotGoal(wh), wh.b - WH.SPOT_NEAR, wh.b + WH.SPOT_NEAR)
    else
      -- still coming up: on the throttle the mod helps it up to where the needle begins
      if throttle > 0.3 then pitchRamp(car, from, LIFT_RATE * 0.8, dt) end
      wh.upB = clamp((a - bp) / span, -1, 1)
      wh.upC = clamp(spotGoal(), wh.upB - WH.SPOT_NEAR, wh.upB + WH.SPOT_NEAR)
      return
    end
  end
  -- the needle
  wh.tm = wh.tm + dt
  local ease = clamp(wh.tm / (EASE_IN * (1 - 0.5 * hardness())), 0.25, 1)
  local diff = lively()
  -- the green spot on its way (how fast the car is gaining or losing speed, smoothed over a third of a second)
  if wh.vWas and dt > 0 then
    wh.acc = (wh.acc or 0) + ((S.speed - wh.vWas) / dt - (wh.acc or 0)) * math.min(1, dt / 0.33)
  end
  wh.vWas = S.speed
  wh.c = wh.c + clamp(spotGoal(wh) - wh.c, -SPOT_RATE * ease * dt, SPOT_RATE * ease * dt)
  local off = wh.b - wh.c  -- the needle from the spot
  local hard = hardness()
  local inst = (INST0 + INST_GROW * (1 + GROW_MORE * hard) * math.min(wh.tm, 14)) * (0.5 + 0.5 * diff) * ease *
    (1 + RUNAWAY * hard * off * off)
  local stop = math.max(brake, pad and pad.a and CROSS_BRAKE or 0)
  local gas, lean = throttle, sy
  local hold = wh.hold or
    (WH.HOLD_SLOW + (WH.HOLD_FAST - WH.HOLD_SLOW) * clamp((S.speed - 8) / (15 - 8), 0, 1))
  -- on the keys: held, the throttle is the holding one, and the key that lifts the front takes it on up to the full one
  if S.keys then gas = S.keyGas * (hold + (1 - hold) * clamp(lean, 0, 1)) end
  local given = gas + LEAN_BACK * math.max(lean, 0) / math.max(GAS, WH.DOWN / hold)
  -- (not in the wheelie's first second: the full throttle of the launch isn't what the driver rides on)
  if wh.tm > WH.HOLD_AFTER and not S.keys then
    hold = hold + (clamp(given, WH.HOLD_MIN, WH.HOLD_MAX) - hold) * math.min(1, dt / WH.HOLD_TAU)
  end
  wh.hold = hold
  wh.leanAvg = wh.leanAvg or lean
  wh.leanAvg = wh.leanAvg + (lean - wh.leanAvg) * math.min(1, dt / LEAN_TAU)
  wh.weight = (lean >= 0 and LEAN_BACK or LEAN_DOWN) * lean + LEAN_KICK * (lean - wh.leanAvg)
  if S.keys then wh.weight = (lean >= 0 and KEYS.UP or KEYS.DOWN) * lean end
  local braking = (BRAKE_EASY + BRAKE_SAVE * clamp(off, 0, 1)) * clamp(stop, 0, 1) ^ BRAKE_CURVE
  -- what the full throttle gives, what shut gives, and what this much of it does
  local full = math.max(GAS * (1 - hold), WH.UP_FULL)
  local shut = math.max(GAS * hold, WH.DOWN)
  local push = gas > hold and full * (gas - hold) / (1 - hold) or -shut * (hold - gas) / hold
  local input = push + wh.weight - braking
  -- the easier difficulties: so much of the needle's running away is taken off and a pull to the green spot put in its
  -- place. On the throttle the wheelie then holds by itself; let go, the help is off and the needle on its way down.
  local help = helped() / 100
  if gas <= 0.15 and lean <= 0.2 then help = 0 end
  if S.keys then help = help * (1 - clamp(-lean, 0, 1)) end
  local heard = ease * (1 - 0.5 * help)  -- how much of the rider's hand the needle hears
  -- running away from the spot; under it never more than a share of what the full throttle gives
  local run = inst * (1 - help) * off
  if off < 0 then run = math.max(run, -(WH.RUN_MOST + WH.RUN_HARD * hard) * heard * full) end
  local drift = run - ASSIST_PULL * help * off + 0.28 * diff * ease * (1 - help) * wobble(wh.t, wh.seed)
  wh.b = wh.b + (drift + heard * input) * dt
  if wh.b >= 1 then wheelieEnd(now, "loop") return end
  if wh.b <= -1 then wheelieEnd(now, "fall") return end
  -- hold the car where the needle says
  pitchRamp(car, bp + wh.b * span, HOLD_RATE, dt)
end

-- What goes on after a wheelie's end, each frame on the ground: with drag_flip the nose is carried on up until the car
-- goes over by itself; otherwise the front is set down, not dropped.
local function afterWheelie(now, dt, car)
  local lo = S.loopOut
  if lo then
    local mid = balancePoint()
    local past = math.max(mid + meterSpan(mid) + LOOP_PAST, 76 * RAD)
    if now >= lo.untilAt or S.inAir or S.pitch > past then S.loopOut = nil
    else pitchRamp(car, 85 * RAD, LOOP_RATE, dt) end
    return true
  end
  local sd = S.setDown
  if sd and not S.wh then
    if now >= sd.untilAt or S.onAll or S.inAir or S.pitch < 2 * RAD then S.setDown = nil
    else pitchRamp(car, 0, SET_DOWN_RATE, dt) end
  end
  return false
end

-- ---- the recorder --------------------------------------------------------------------------------------------------
-- With record = true in config.lua, every tick of a run (and half a second after) goes to draglog-<model>.csv beside
-- config.lua: what the car did, what the pad asked and what the mod pushed. It is for tuning, not for driving. The
-- newest thousand rows are kept; the file is written as the run is over and on leaving the car.
local REC = {rows = {}, dirty = false, MOST = 1000, EVERY_MS = 30}
local REC_HEAD = "t_ms,dt_ms,z,speed,vz,pitch,roll,wp,wy,wr,air,all,thr,brk,ly,lx,needle,spot,target,up,hdg,held"

local function recWrite()
  if not (REC.dirty and S.name) then return end
  REC.dirty = false
  local name = "draglog-" .. S.name:gsub("[^%w_%-]", "") .. ".csv"
  local good, err = pcall(vh.write_file, name, REC_HEAD .. "\n" .. table.concat(REC.rows, "\n") .. "\n")
  if not good and not REC.failed then
    REC.failed = true
    vh.log(TAG .. ": can't write " .. name .. ": " .. tostring(err))
  end
end

local function recTick(now, dt, pad, throttle, brake)
  if not cfg.record or REC.failed or now - (REC.rowAt or -1000) < REC.EVERY_MS then return end
  REC.rowAt, REC.dirty = now, true
  if #REC.rows >= REC.MOST + 200 then REC.rows = {table.unpack(REC.rows, 201)} end
  REC.rows[#REC.rows + 1] = string.format("%.0f,%.1f,%.2f,%.1f,%.2f,%.1f,%.1f,%.2f,%.2f,%.2f,%d,%d,%.2f,%.2f,%.2f," ..
    "%.2f,%s,%s,%s,%.3f,%.1f,%.1f", now, dt * 1000, S.pos and S.pos.z or 0, S.speed, S.vz, S.pitch / RAD,
    S.roll / RAD, S.w.p, S.w.y, S.w.r, S.inAir and 1 or 0, S.onAll and 1 or 0, throttle, brake,
    S.keys and -(S.keyLean or 0) or pad and tonumber(pad.ly) or 0, pad and tonumber(pad.lx) or 0,
    S.wh and S.wh.b and string.format("%.2f", S.wh.b) or "", S.wh and S.wh.c and string.format("%.2f", S.wh.c) or "",
    S.pc and string.format("%.1f", S.pc.target / RAD) or "", S.pushed or 0,
    S.prevO and math.atan(S.prevO.F.x, S.prevO.F.y) / RAD or 0, S.pc and S.pc.i or 0)
end

-- ---- the dial and the result ---------------------------------------------------------------------------------------

local WHITE, DIM, AMBER, GREEN, RED = 0xFFFFFFFF, 0xFFFFFFA0, 0xFFB300FF, 0x6CF08AFF, 0xFF3B30FF
local DIAL = {R = 30, SWEEP = 135 * RAD, styles = {}, made = 0}

-- The lettering: Impact (ViceHook's font 1) with a thin outline, so it reads over the sky and the road with no box
-- behind it. A style is made once for each size, colour and alignment and kept (ViceHook keeps no more than 256).
DIAL.OUTLINE = 0x06201CFF
function DIAL.write(text, x, y, size, color, align)
  align = align or 0
  if HAS.styled then
    local key = string.format("%.5f %d %d", size, color, align)
    local st = DIAL.styles[key]
    if st == nil and DIAL.made < 120 then
      DIAL.made = DIAL.made + 1
      st = vh.text_style({size = size, font = 1, color = color, align = align, outline = size * 0.07,
        outline_color = DIAL.OUTLINE}) or false
      DIAL.styles[key] = st
    end
    if st then return vh.draw.text_styled(text, x, y, 0, 0, st) end
  end
  vh.draw.text(text, x, y, size, color, align, 1)
end

local function geometry()
  local sw, sh = 1920, 1080
  if HAS.screen then
    local w, h = C.screen()
    if w and h and h > 0 then sw, sh = w, h end
  end
  local ar, k = sw / sh, cfg.dial_scale
  local g = {}
  function g.W(px) return px / 1080 * k / ar end
  function g.H(px) return px / 1080 * k end
  return g
end

-- The dial: small and round, to the right of the car: a dotted track round a circle, from DOWN at the lower left over
-- the top to OVER at the lower right, red at both ends. On the track sit the green spot and the needle, a small bright
-- dot: keep the dot in the green. In its middle, the metres. The track is drawn once into a layer, so a frame is that
-- layer, two dots and the metres.
function DIAL.dot(g, x, y, d, c)
  if HAS.gradient then
    vh.draw.gradient(x - g.W(d / 2), y - g.H(d / 2), g.W(d), g.H(d), c, c, false, g.H(d / 2))
  else
    vh.draw.rect(x - g.W(d / 2), y - g.H(d / 2), g.W(d), g.H(d), c)
  end
end
function DIAL.at(g, cx, cy, b)
  local a = b * DIAL.SWEEP
  return cx + g.W(DIAL.R) * math.sin(a), cy - g.H(DIAL.R) * math.cos(a)
end
function DIAL.back(g, cx, cy)
  local d = (DIAL.R + 16) * 2
  local x, y = cx - g.W(d / 2), cy - g.H(d / 2)
  if not cfg.dial_back then d = 0
  elseif HAS.gradient then
    vh.draw.gradient(x, y, g.W(d), g.H(d), 0x0A0A0ED8, 0x0A0A0E80, false, g.H(d / 2))
    vh.draw.gradient(x, y, g.W(d), g.H(d), 0xFFFFFF30, 0xFFFFFF10, false, g.H(d / 2), g.H(1.5))
  else
    vh.draw.rect(x, y, g.W(d), g.H(d), 0x0A0A0EB0)
  end
  for i = -12, 12 do
    local b = i / 12
    local tx, ty = DIAL.at(g, cx, cy, b)
    DIAL.dot(g, tx, ty, 4, math.abs(b) >= 0.64 and (d > 0 and 0xFF3B30D0 or 0xFF3B30FF) or
      (d > 0 and 0xFFFFFF40 or 0xFFFFFFB0))
  end
end

local function dialX() return math.min(cfg.dial_x, 0.95) end

local function drawBalance(g, now)
  local wh = S.wh
  local cx, cy = dialX(), cfg.dial_y
  if HAS.layers then
    local w1, h1 = g.W(1), g.H(1)
    if not DIAL.layer or DIAL.w1 ~= w1 or DIAL.h1 ~= h1 or DIAL.atX ~= cx or DIAL.atY ~= cy or
       DIAL.backed ~= cfg.dial_back then
      DIAL.backed = cfg.dial_back
      local layer = vh.layer_begin(DIAL.layer)
      if layer then
        DIAL.back(g, cx, cy)
        vh.layer_end()
        DIAL.layer, DIAL.w1, DIAL.h1, DIAL.atX, DIAL.atY = layer, w1, h1, cx, cy
      else
        HAS.layers = false
      end
    end
  end
  if HAS.layers then vh.draw.layer(DIAL.layer, 0, 0) else DIAL.back(g, cx, cy) end
  local spot, half = clamp(wh.c or wh.upC or 0, -0.9, 0.9), greenHalf()
  local x, y = DIAL.at(g, cx, cy, spot)
  DIAL.dot(g, x, y, 2 * DIAL.R * math.sin(half * DIAL.SWEEP), cfg.dial_back and 0x6CF08A90 or 0x6CF08AB0)
  local b = clamp(wh.b or wh.upB, -1, 1)
  local c = math.abs(b - spot) < half and WHITE or (math.abs(b) < 0.64 and AMBER or RED)
  if math.abs(b) >= 0.64 and (now // 90) % 2 == 0 then c = WHITE end
  x, y = DIAL.at(g, cx, cy, b)
  DIAL.dot(g, x, y, 10, c)
  local m = math.floor(wh.dist + 0.5)
  if DIAL.m ~= m then DIAL.m, DIAL.text = m, m .. " m" end
  DIAL.write(DIAL.text, cx, cy - g.H(9), g.H(18), WHITE, 1)
end

local function drawResult(now)
  local sh = S.shown
  if not sh then return end
  if now >= sh.untilAt then S.shown = nil return end
  if C.paused or C.faded or C.shy or not (cfg.wheelie_length and HAS.draw) then return end
  C.drew = true
  local g = geometry()
  local cx, y = dialX(), cfg.dial_y + g.H(DIAL.R + 24)
  if sh.lost then return DIAL.write(sh.lost, cx, y + g.H(8), g.H(24), RED, 1) end
  if not sh.big then
    sh.big = sh.m .. " m"
    sh.small = sh.best and "DRAG WHEELIE  NEW BEST" or "DRAG WHEELIE  BEST " .. sh.was .. " m"
  end
  DIAL.write(sh.big, cx, y + g.H(7), g.H(26), WHITE, 1)
  DIAL.write(sh.small, cx, y + g.H(45), g.H(14), sh.best and GREEN or DIM, 1)
end

local function hud(now)
  if not (HAS.draw and cfg.balance_dial) or C.faded or C.shy or not (S.wh and (S.wh.b or S.wh.upB)) then return end
  C.drew = true
  drawBalance(geometry(), now)
end

-- ---- the car: setting up, and each frame ---------------------------------------------------------------------------

local function setUp(car, me)
  SAVE.now()
  BUMPER.reset()
  local v = C.vehicle(car, me)
  S.name, S.can, S.drag = v.name, v.kind == "car" and v.sure and not v.skip, nil
  S.wh, S.setDown, S.loopOut, S.prevO, S.vz = nil, nil, nil, nil, 0
  S.vx, S.vy, S.steer, S.steerRest, S.w = 0, 0, nil, nil, {p = 0, y = 0, r = 0}
  S.pc, S.pcUsed, S.hag, S.restHag, S.rotStrikeAt, S.restFor = nil, false, nil, nil, nil, 0
  S.ready = true
end

local function debugLine(now)
  if not cfg.debug or now - S.dbgAt < 100 then return end
  S.dbgAt = now
  vh.log(string.format("%s debug: v %.1f vz %.1f pitch %.1f roll %.1f w %.2f/%.2f/%.2f air %s all %s needle %s",
    TAG, S.speed, S.vz, S.pitch / RAD, S.roll / RAD, S.w.p, S.w.y, S.w.r, tostring(S.inAir), tostring(S.onAll),
    S.wh and S.wh.b and string.format("%.2f", S.wh.b) or "-"))
end

local function motion(car, now, dt)
  local pos, F, R, U = orient(car)
  if not pos then return false end
  local speed = try("ENTITY::GET_ENTITY_SPEED", car) or 0
  if speed ~= speed or speed < 0 then speed = 0 end
  S.speed = speed
  local wWas = S.w
  if S.prevO and dt > 0 then
    local o = S.prevO
    local d = turned(o.F, o.R, o.U, F, R, U)
    S.w = {p = d.p / dt, y = d.y / dt, r = d.r / dt}
    local mx, my, mz = pos.x - o.pos.x, pos.y - o.pos.y, pos.z - o.pos.z
    local near = math.min(1, dt * 25)
    S.vz = S.vz + (mz / dt - S.vz) * near
    S.vx, S.vy = S.vx + (mx / dt - S.vx) * near, S.vy + (my / dt - S.vy) * near
    -- a jump in place far beyond the bike's speed: a respawn or a teleport, nothing to measure from
    if math.sqrt(mx * mx + my * my + mz * mz) > 6 + 2 * speed * dt then
      S.w, S.vz, wWas = {p = 0, y = 0, r = 0}, 0, nil
      S.vx, S.vy = 0, 0
      S.wh = nil
    end
  else
    S.w, wWas = {p = 0, y = 0, r = 0}, nil
  end
  S.prevO = {pos = pos, F = F, R = R, U = U}
  S.pos = pos
  S.pitch = math.asin(clamp(F.z, -1, 1))
  S.roll = math.asin(clamp(-R.z, -1, 1))
  local air = try("ENTITY::IS_ENTITY_IN_AIR", car)
  local hag = try("ENTITY::GET_ENTITY_HEIGHT_ABOVE_GROUND", car, false)
  S.hag = type(hag) == "number" and hag == hag and hag > -50 and hag < 2000 and hag or nil
  if air == nil then air = S.hag ~= nil and S.hag > (S.restHag or 0.6) + 1.0 end
  S.onAll = try("VEHICLE::IS_VEHICLE_ON_ALL_WHEELS", car) ~= false
  -- the height the game gives for the bike standing on its wheels: heights in the air are over this
  if S.hag and S.onAll and not air and math.abs(S.pitch) < 5 * RAD and math.abs(S.vz) < 0.5 then
    S.restHag = S.restHag and S.restHag + (S.hag - S.restHag) * 0.1 or S.hag
  end
  S.inAir = air == true
  pushCheck(car, wWas, now)
  return true
end

-- ---- the launch ----------------------------------------------------------------------------------------------------
-- S.drag: since (the pedals held since), armed, goAt (launched), up (the front came up), afterAt (it is down again).
-- C.drag tells the wheelie camera: "run" from the launch on, "after" for a moment as the view goes back. C.dragSet:
-- standing on both pedals before it. Waiting, a frame costs the pedals and no more.
local DRAG = {GAS = 0.8, BRAKE = 0.5, LET = 0.2, ARM_MS = 400, STILL = 2,
  CREEP = 5, FROM = 1.5, RATE = 50 * RAD, WEIGHT = 3.5, GIVE_MS = 3000, AFTER_MS = 1300}

local clock = C.clock()

-- standing on both pedals (or on the throttle with the clutch of the mod with the gears in), and then letting go: true
-- as the car is launched
function DRAG.launched(now, car, throttle, brake)
  local d = S.drag
  local held = brake > DRAG.BRAKE or C.clutchIn
  if d and d.armed and throttle >= 0.5 then
    if brake < DRAG.LET and not C.clutchIn then return true end
    -- (a strong car creeps on the full brake, and is off before a trigger let go slowly is all the way out: rolling
    -- with the brake on its way out it is launched too)
    local v = try("ENTITY::GET_ENTITY_SPEED", car) or 0
    if v > DRAG.STILL and brake < DRAG.BRAKE and not C.clutchIn then return true end
    if v > DRAG.CREEP then S.drag = nil end
    return false
  end
  if throttle <= DRAG.GAS or not held or (try("ENTITY::GET_ENTITY_SPEED", car) or 0) > DRAG.STILL then
    S.drag = nil
    return false
  end
  if not d then
    S.drag = {since = now}
    BUMPER.again()
  elseif now - d.since >= DRAG.ARM_MS then
    d.armed = true
  end
  return false
end

function DRAG.say(text, ...)
  if (DRAG.said or 0) >= 40 then return end
  DRAG.said = (DRAG.said or 0) + 1
  vh.log(TAG .. ": drag: " .. string.format(text, ...))
end

-- the front on its way up after the launch, until it is a wheelie
function DRAG.lift(now, dt, car, throttle, brake)
  local d = S.drag
  d.top = math.max(d.top or 0, S.pitch)
  local late = now - d.goAt > DRAG.GIVE_MS
  if throttle < 0.3 or brake > DRAG.BRAKE or late then
    d.afterAt = now
    DRAG.say("%s: the front didn't come up (%s; highest %.1f degrees, %.0f km/h, pushes %s)", S.name or "this car",
      late and "3 s gone" or "the throttle let go", d.top / RAD, S.speed * 3.6, S.noRot and "off" or "on")
    return
  end
  if S.inAir or S.speed < DRAG.FROM then return end
  if S.pitch > BUMPER.least(CAR.least * RAD) and not S.onAll then
    d.up = true
    DRAG.say("%s: launched, the front up after %.1f s at %.0f km/h", S.name or "this car", (now - d.goAt) / 1000,
      S.speed * 3.6)
    wheelieStart(now)
    return
  end
  local mid = balancePoint()
  -- (about what a car's own weight takes to hold: a launch is over before that share has built up from nothing)
  S.pc = S.pc or {i = DRAG.WEIGHT, target = S.pitch}
  pitchRamp(car, mid + liftNeedle() * meterSpan(mid), DRAG.RATE, dt)
end

function DRAG.tick(now, car)
  if not S.can then
    if S.drag then S.drag, S.wh, S.setDown, S.loopOut, S.pc = nil, nil, nil, nil, nil end
    return
  end
  local pad = C.pad()
  local throttle, brake = pedals(pad)
  if not (S.drag and S.drag.goAt) then
    if not DRAG.launched(now, car, throttle, brake) then
      C.dragSet = S.drag ~= nil
      if S.unsaved and S.drag then SAVE.now() end  -- (standing on both pedals: a write isn't felt)
      if S.drag and cfg.drag_bumper then BUMPER.measure(car, axes(car), S.name) end
      return
    end
    S.drag = {goAt = now}
    S.wh, S.setDown, S.loopOut, S.pc, S.pushed, S.steer, S.steerRest = nil, nil, nil, nil, nil, nil, nil
    S.prevO, S.vx, S.vy, S.vz, S.inAir = nil, 0, 0, 0, false
    S.restFor = 0
    clock.reset()
  end
  local d = S.drag
  if d.afterAt then
    BUMPER.finish()
    if now - d.afterAt >= DRAG.AFTER_MS then S.drag = nil recWrite() else C.drag = "after" end
    return
  end
  local dt = clock.dt(now)
  if not motion(car, now, dt) then return end
  C.drag = "run"
  BUMPER.look(now, dt, car, S.prevO, S.pitch, S.w.p)
  KEYS.tick(now, dt, pad, throttle)
  S.pcUsed = false
  -- (up, the wheelie has it in the same frame: a frame without a push would forget what holds the front)
  if not d.up then DRAG.lift(now, dt, car, throttle, brake) end
  if d.up and not afterWheelie(now, dt, car) then
    if S.wh then wheelieTick(now, dt, car, pad, throttle, brake)
    elseif not S.setDown then d.afterAt = now end
  end
  STEER.tick(now, dt, car, pad)
  C.wheelie = S.wh ~= nil
  if not S.pcUsed then S.pc = nil end
  hud(now)
  debugLine(now)
  recTick(now, dt, pad, throttle, brake)
end

local function leave()
  BUMPER.finish()
  S.ready, S.drag, C.drag, C.wheelie = false, nil, nil, false
  S.wh, S.setDown, S.loopOut, S.pc, S.pushed = nil, nil, nil, nil, nil
  SAVE.now()
  recWrite()
end

local function tick(now)
  if C.paused then return end
  if not cfg.mod_on or C.rival or C.stage then
    if S.ready then leave() end
    S.shown = nil
    return
  end
  if C.faded then S.shown = nil end  -- (a result from before the fade doesn't come back after it)
  local me, car, driving = C.seat()
  if car ~= S.car then
    leave()
    S.car = car
  end
  if not (car and driving) then
    if S.ready then leave() end
    return
  end
  if not S.ready then setUp(car, me) end
  DRAG.tick(now, car)
end

-- ---- for main.lua and the menu -------------------------------------------------------------------------------------

function M.frame(now)
  C.wheelie, C.drag, C.dragSet = false, nil, nil
  if C.shy and S.unsaved then SAVE.now() end  -- (the pause menu coming: the way out of the game is through it)
  tick(now)
  drawResult(now)
end

-- Everything back to the game (the mod reloaded, or stopped after an error)
function M.stop()
  pcall(SAVE.now)
  C.wheelie, C.drag, C.dragSet = false, nil, nil
end
function M.reset() S.ready = false end  -- (every setting back to config.lua's)

keys.on("key_lean_back", "lift the front")
keys.on("key_lean_forward", "drop the front")

M.S, M.keysSay = S, KEYS.says

-- What it is doing, for the menu, other mods and the offline tests: a copy, so nothing can change it from outside.
function M.state()
  local sh = S.shown
  return {
    drag = C.drag or S.drag and S.drag.armed and "armed" or nil,
    wheelie = S.wh ~= nil, needle = S.wh and S.wh.b, spot = S.wh and S.wh.c, distance = S.wh and S.wh.dist,
    hold = S.wh and S.wh.hold, dial = S.wh and (S.wh.b or S.wh.upB), target = S.pc and S.pc.target,
    bumper = BUMPER.stop, bumperGap = BUMPER.gap, scraping = BUMPER.touching,
    keys = S.keys == true, lean = S.keyLean, steering = S.steer and S.steer.want,
    shown = sh and {metres = sh.m, lost = sh.lost, best = sh.best == true}, best = S.best,
  }
end

return M
