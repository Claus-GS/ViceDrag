-- The wheelie camera: low and from the side, from the launch until the front is down again.
--
-- It is the game's own third-person camera, placed by ViceDrag.asi on every frame the game draws, so nothing is cut or
-- blended between two cameras. This side says whether it may show, where it should be, how the road slopes and where
-- the player looks; the plugin works out the rest from the car's place on each frame (plugin/chasefx.h). The same swing
-- is worked out here as well, on the frames this script is run on: the plugin's begins where this one is. Without the
-- plugin the game's own camera stays, and the wheelies work all the same.

local C = require("core")
local SET = require("settings")
local cfg, call, try = SET.cfg, C.call, C.try
local TAG = C.TAG

local M = {}

local function clamp(x, a, b) if x < a then return a elseif x > b then return b end return x end
local function wrap(a) return (a + math.pi) % (2 * math.pi) - math.pi end

local S = {
  car = nil, ready = false, camOk = false, name = nil, speed = 0, tvx = 0, tvy = 0, onWheels = true,
  one = nil,                    -- the camera is on (or being asked for)
  swing = nil, easedAim = nil,  -- this side's own swing: {y = yaw, v = its turning speed}, and the aim it follows
  snap = nil, lookS = nil,      -- the look on top of it (behind, a side, the wheelie's angle), and its pace
  lookSoft = nil,               -- it is the look behind, or the way back from there
  clicked = nil, pushed = 0,    -- seconds left of the way back after R3, and how long the stick has been pushed over
  grade = nil, ride = nil,      -- the road's slope, and how high this car sits
}

-- How the view behaves: the same numbers plugin/chasefx.h was built with
local SWING, LAG, FOV = 0.9, 5.0, 62.0
local H = {
  FAR = math.rad(120),  -- the swing is never further behind its aim than this
  DRAG_S = 1.3,         -- seconds the camera takes to swing round to its place, and back
  EASE_AIM = 8,         -- the aim is eased into the spring: a lag of an eighth of a second
  -- the camera holds still while the car only wobbles: up to DEAD off where it last rested; then it makes the angle
  -- up over DEAD_IN seconds, and rests again once the car has settled for DEAD_STILL seconds
  DEAD = math.rad(8), DEAD_IN = 0.8, DEAD_STILL = 0.7, DEAD_QUIET = math.rad(2.5), DEAD_TURN = math.rad(8),
  DEAD_SLIDE = math.rad(6), DEAD_STRAIGHT = math.rad(1), DEAD_OFF = math.rad(1),
  -- a look to the side with the right stick: its angle, and the stick past
  SIDE = math.rad(90), SIDE_IN = 0.6, SIDE_OUT = 0.35,
  LOOK_S = 0.3,                -- seconds a look to a side takes
  -- the look behind, and the way back: as ViceUnleashed has them, whose plugin lets them take hold bit by bit too
  -- ("soft": plugin/chasefx.h). After the way back the stick is the player's again HOME_S later, or once it has been
  -- pushed over for PUSH_S
  BEHIND_S = 0.79, AHEAD_S = 0.67, HOME_S = 0.25, PUSH_S = 0.25,
  REAR = 1.3,                  -- metres from a car's middle to its back axle, about
  -- a launch teaches no slope up to the first of these speeds (m/s; the car sinks on its springs), all of it from the
  -- second
  GRADE_OFF = 6, GRADE_ON = 12, GRADE_FAST = 1,
}
local RESPAWN_FAR = 6              -- metres, further than this beyond what the car's speed explains
local RESPAWN_TURN = math.rad(50)  -- or turned this far in one tick, standing

-- The camera let go: the plugin eases the view back to the game's own
local function camOff()
  S.swing, S.easedAim, S.prevNose, S.snap, S.lookS, S.dragLook, S.clicked = nil, nil, nil, nil, nil, nil, nil
  if S.one then
    S.one = nil
    pcall(vh.emit, C.EV .. "chase", {on = 0})
  end
end

-- The same picture on every car: the camera's height is kept above the road, not above the car's middle, which sits
-- higher or lower from car to car. The ride height is measured on the car's wheels under 8 m/s, as the median of sixty
-- ticks to the nearest 5 cm, and then held. It is remembered for each model (store.json, "ride").
local RIDE = 0.45  -- the usual height of a car's middle above the road, that cam_height is from
local RIDES = nil
local function rideKnown(name)
  if not RIDES then
    local t = vh.store.get("ride", {})
    RIDES = type(t) == "table" and t or {}
  end
  local h = name and RIDES[name]
  return type(h) == "number" and h == h and h >= 0.1 and h <= 2.5 and h or nil
end
local function rideTick()
  if S.rideDone or not S.car or not S.onWheels or S.speed > 8 then return end
  local h = try("ENTITY::GET_ENTITY_HEIGHT_ABOVE_GROUND", S.car, true)
  if type(h) ~= "number" or h ~= h or h < 0.1 or h > 2.5 then return end
  S.rideAt = S.rideAt or {}
  S.rideAt[#S.rideAt + 1] = h
  if #S.rideAt >= 60 then
    table.sort(S.rideAt)
    local ride, known = math.floor(S.rideAt[30] * 20 + 0.5) / 20, rideKnown(S.name)
    S.rideDone, S.rideAt = true, nil
    if known and math.abs(ride - known) < 0.075 then return end  -- as remembered, or as good as
    S.ride = ride
    if S.name then
      RIDES[S.name] = ride
      vh.store.set("ride", RIDES)
    end
    vh.log(string.format("%s: %s sits %.2f m up: the camera is %.2f m %s for the same view", TAG, S.name or "this car",
      S.ride, math.abs(RIDE - S.ride), S.ride < RIDE and "higher on it" or "lower on it"))
  end
end

-- The same view of every vehicle (cam_fit). The distance and the height set are for a usual car, and any car within
-- these usual sizes has exactly those. Past them the camera goes with the size:
--   back   how much further the back bumper is from the middle, which the distance is from, and the room left behind it
--   up     the height over the road, and the point looked at, as many times bigger as the roof is higher
--          as many times bigger as the vehicle looks (its width and height taken together)
-- The game says a vehicle's box. It is asked as the camera comes on, at a launch: the doors are shut by then (an open
-- one is in the box). No answer, or an odd one: the camera as set.
local FIT = {TAIL = 2.3, TAIL_MIN = 2.0, TAIL_MAX = 2.5,  -- metres from a usual car's middle to its back bumper
  ROOF_MIN = 1.15, ROOF_MAX = 1.5,                        -- metres from the road to its roof
  LOOK_MIN = 1.5, LOOK_MAX = 1.75,                        -- the root of its width times its height
  LEAST = 0.85, MOST = 3}                                 -- how many times nearer or further at most
local function measure(car)
  S.box = nil
  FIT.a, FIT.b = FIT.a or vh.buffer(16), FIT.b or vh.buffer(16)
  local a, b = FIT.a, FIT.b
  if not call("ENTITY::VI_GET_ENTITY_BOUNDING_BOX", car, a, b) then return end
  local wide, long, tail = b:f32(0) - a:f32(0), b:f32(4) - a:f32(4), -a:f32(4)
  local low, top = a:f32(8), b:f32(8)
  -- (a box round the vehicle's own middle, and of a vehicle's size: every comparison is false for a NaN)
  if wide > 0.8 and wide < 12 and long > 1.5 and long < 60 and tail > long * 0.2 and tail < long * 0.8 and
     low < 0.5 and low > -5 and top > 0 and top - low > 0.5 and top < 25 then
    S.box = {wide = wide, tail = tail, low = low, top = top}
  end
end
-- How the camera goes with the car driven: {back, look, roof}, or nil for a usual car and with cam_fit off
local function fit()
  local box = cfg.cam_fit and S.box
  if not box then return nil end
  local function past(x, least, most) return x < least and x / least or x > most and x / most or 1 end
  local roof, tail = math.max(box.top + (S.ride or -box.low), 0.5), box.tail
  return {back = tail > FIT.TAIL_MAX and tail - FIT.TAIL_MAX or tail < FIT.TAIL_MIN and tail - FIT.TAIL_MIN or 0,
    look = clamp(past(math.sqrt(box.wide * roof), FIT.LOOK_MIN, FIT.LOOK_MAX), FIT.LEAST, FIT.MOST),
    roof = clamp(past(roof, FIT.ROOF_MIN, FIT.ROOF_MAX), FIT.LEAST, FIT.MOST)}
end
-- The camera's distance, its height and the point looked at, from the car's middle
local function place()
  local f, ride = fit(), S.ride or RIDE
  local d, up = cfg.drag_cam_distance, f and f.roof or 1
  if f then d = math.max(FIT.TAIL + f.back + (d - FIT.TAIL) * f.look, 1.5) end
  return d, (cfg.drag_cam_height + RIDE) * up - ride, (0.7 + RIDE) * up - ride
end

-- A critically damped spring on an angle: at Y with speed V, pulled towards TARGET for DT seconds at stiffness K.
-- Solved exactly, so a long frame can't make it overshoot.
local function spring(y, v, target, k, dt)
  local x = wrap(y - target)
  local e = math.exp(-k * dt)
  local c = v + k * x
  return wrap(target + (x + c * dt) * e), (v - k * c * dt) * e
end

-- The road's slope: its rise for each metre east and north (S.grade), learnt from where the car itself goes, so that
-- the camera's height goes with the road. Each step corrects the slope along the way driven, over about GRADE_LEN
-- metres (and no quicker than GRADE_RATE), so a bump doesn't reach the view; across it, what was learnt fades over
-- GRADE_FADE metres; nothing is learnt with a wheel off the ground.
local GRADE_LEN, GRADE_RATE, GRADE_FADE = 4, 3, 30  -- metres, a second, metres
local GRADE_MAX = 0.6                                -- (31 degrees)

local function gradeTick(pos, dt, fv)
  if type(pos.z) ~= "number" then S.grade = nil return end
  local G = S.grade
  local rear = C.drag == "run" and fv ~= nil
  if rear then
    pos = {x = pos.x - H.REAR * fv.x, y = pos.y - H.REAR * fv.y, z = pos.z - H.REAR * (fv.z or 0)}
  end
  if G and G.rear ~= rear then
    G.rear, G.at, G.t = rear, {x = pos.x, y = pos.y, z = pos.z}, 0
    return
  end
  if not G then
    S.grade = {rear = rear, x = 0, y = 0, at = {x = pos.x, y = pos.y, z = pos.z}, t = 0}
    return
  end
  G.t = G.t + dt
  local dx, dy, dz = pos.x - G.at.x, pos.y - G.at.y, pos.z - G.at.z
  local d2 = dx * dx + dy * dy
  local far = 5 + (S.speed or 0) * 1.0
  if not (S.onWheels or (rear and C.wheelie)) or d2 > far * far then
    G.at, G.t = {x = pos.x, y = pos.y, z = pos.z}, 0
    if d2 > far * far then G.x, G.y = 0, 0 end
    return
  end
  local learn = 1
  if C.dragSet then learn = 0  -- (on both pedals before a launch: it sinks as well, and creeps)
  elseif C.drag then learn = clamp(((S.speed or 0) - H.GRADE_OFF) / (H.GRADE_ON - H.GRADE_OFF), 0, 1) end
  if learn == 0 then G.at, G.t = {x = pos.x, y = pos.y, z = pos.z}, 0 return end
  if d2 < 0.01 then return end  -- a tenth of a metre at a time
  local d = math.sqrt(d2)
  local rate = GRADE_RATE + (H.GRADE_FAST - GRADE_RATE) * clamp(((S.speed or 0) - 20) / 10, 0, 1)
  local a = learn * (1 - math.exp(-math.min(d / GRADE_LEN, G.t * rate)))
  local e = clamp(dz, -d, d) - (G.x * dx + G.y * dy)
  local gx, gy = G.x + a * e * dx / d2, G.y + a * e * dy / d2
  local ux, uy = dx / d, dy / d
  local along = gx * ux + gy * uy
  local k = math.exp(-d / GRADE_FADE)
  G.x = clamp(along * ux + (gx - along * ux) * k, -GRADE_MAX, GRADE_MAX)
  G.y = clamp(along * uy + (gy - along * uy) * k, -GRADE_MAX, GRADE_MAX)
  G.at, G.t = {x = pos.x, y = pos.y, z = pos.z}, 0
end

-- Where the camera looks along, from the car's nose and its travel (VX, VY): behind where the car is going in a slide.
-- The swing fades in with speed, and out as the car turns past sideways. Also gives the slide angle (radians).
local function swingTarget(nose, vx, vy)
  local v = math.sqrt(vx * vx + vy * vy)
  if v < 0.5 then return nose, 0 end
  local slide = wrap(math.atan(vy, vx) - nose)
  local ws = clamp((v - 4) / 8, 0, 1)
  ws = ws * ws * (3 - 2 * ws)
  local wd = clamp((2.62 - math.abs(slide)) / 1.22, 0, 1)  -- all of it to 80 degrees, none past 150
  return wrap(nose + clamp(slide, -1.4, 1.4) * SWING * ws * wd), slide
end

-- The camera holding still up to a dead point (H.DEAD). SETTLED: no slide to speak of, the nose hardly turning.
local function dead(aim, dt, settled)
  if not S.one or not S.holdAt then
    S.holdAt, S.holdT, S.holdRef, S.holdStill = aim, nil, aim, 0
  end
  if not S.holdT then
    local off = wrap(aim - S.holdAt)
    if math.abs(off) <= H.DEAD then
      if not settled or math.abs(off) <= H.DEAD_OFF or math.abs(wrap(aim - S.holdRef)) > H.DEAD_STRAIGHT then
        S.holdRef, S.holdStill = aim, 0
        return S.holdAt
      end
      S.holdStill = S.holdStill + dt
      if S.holdStill < H.DEAD_STILL then return S.holdAt end
    end
    S.holdT, S.holdOff, S.holdRef, S.holdStill = 0, off, aim, 0
  end
  S.holdT = S.holdT + dt
  if not settled or math.abs(wrap(aim - S.holdRef)) > H.DEAD_QUIET then
    S.holdRef, S.holdStill = aim, 0
  else
    S.holdStill = S.holdStill + dt
  end
  local u = clamp(S.holdT / H.DEAD_IN, 0, 1)
  if u >= 1 and S.holdStill >= H.DEAD_STILL then
    S.holdAt, S.holdT = aim, nil
    return aim
  end
  return wrap(aim - S.holdOff * (1 - u * u * (3 - 2 * u)))
end

-- May the camera start now? Not while another camera shows (a cutscene's), when the game says so.
local function camAllowed(now)
  if S.camWait and now < S.camWait then return false end
  if S.gameplayKnown then
    local ok, g = call("CAM::IS_GAMEPLAY_CAM_RENDERING")
    if ok and g == false then S.camWait = now + 100 return false end  -- asked again soon: back as soon as it can
  elseif S.gameplayKnown == nil then
    local ok, g = call("CAM::IS_GAMEPLAY_CAM_RENDERING")
    if ok and g == false and not S.askedOut then
      S.askSince = S.askSince or now
      if now - S.askSince < 1500 then
        S.camWait = now + 50
        return false
      end
    end
    S.askedOut = S.askSince ~= nil
    S.gameplayBefore = ok and g == true
  end
  S.camWait = nil
  return true
end

-- ---- the word to the plugin ----------------------------------------------------------------------------------------

local ONE = {WAIT = 2000, GAP = 400,
  -- what of the word stays as it is from frame to frame
  STAY = {"looks", "soft", "glide", "dist", "height", "aim", "fov", "swing", "lag", "ease", "far", "dead", "din",
    "still", "quiet", "turn", "dslide", "straight", "doff", "walls", "top"}}

-- Why the camera isn't placed: in a few words for the menu, and in full for the log. Nothing when it is placed, or
-- when nothing is known against it yet.
function M.why()
  if C.camsBy() then return nil end  -- (it shows: that mod places it)
  if C.camOwner then return C.camOwner .. " has the camera", C.camOwner .. " places the car's camera" end
  if C.driftCam then return "ViceDriftCam has it", "ViceDriftCam shows a camera of its own" end
  if C.plugin == nil then return nil end
  if C.plugin == false then return "needs ViceDrag.asi", "ViceDrag.asi is missing" end
  if C.pluginInfo.rule ~= true then
    return "restart the game", "the ViceDrag.asi in the game's memory is an older one: start the game again"
  end
  if ONE.dead then return "not on this game", ONE.dead end
  if ONE.cant then return "see ViceHook.log", ONE.cant end
end

-- SW: this side's swing (its yaw and turning speed); SNAP: the look's angle on top of it, or nil.
local function word(now, sw, snap)
  local O = ONE
  if C.plugin ~= true or C.pluginInfo.rule ~= true or O.dead then
    if S.one then camOff() end
    local _, why = M.why()
    if why and O.told ~= why then
      O.told = why
      vh.log(TAG .. ": no wheelie camera (" .. why .. "): the game's own camera shows")
    end
    return
  end
  if not S.one then
    measure(S.car)
    S.one, O.since, O.heard, O.idle, O.why, O.cant, O.lost = true, now, nil, 0, nil, nil, nil
  elseif now - (O.ran or now) > O.GAP then  -- (this side wasn't run: the plugin is waited for anew)
    O.since, O.heard, O.idle = now, nil, 0
  end
  O.ran = now
  local G = S.grade
  if sw ~= O.sw then O.sw, O.anew = sw, (O.anew or 0) % 1000 + 1 end  -- (this side's swing begun anew)
  local m = O.word  -- (one table, filled anew on every frame)
  if not m then
    m, O.moves, O.sent = {on = 1, rule = 1}, {on = 1, part = 1}, {}
    O.word = m
  end
  m.yaw, m.rate, m.look, m.anew = wrap(sw.y + (snap or 0)), sw.v, snap or 0, O.anew
  m.looks, m.glide = S.lookS or H.LOOK_S, H.DRAG_S  -- (seconds to swing round to a look; to a new distance or height)
  m.soft = S.lookSoft and 1 or 0  -- (the look behind, and back from there: it takes hold bit by bit)
  m.dist, m.height, m.aim = place()
  m.fov = FOV
  m.walls, m.top = cfg.cam_walls and 1 or 0, S.box and clamp(S.box.top, 0.3, 12) or 0
  m.gx, m.gy, m.tvx, m.tvy = G and G.x or 0, G and G.y or 0, S.tvx, S.tvy
  m.swing, m.lag, m.ease, m.far = SWING, LAG, H.EASE_AIM, H.FAR
  m.dead, m.din, m.still, m.quiet = H.DEAD, H.DEAD_IN, H.DEAD_STILL, H.DEAD_QUIET
  m.turn, m.dslide, m.straight, m.doff = H.DEAD_TURN, H.DEAD_SLIDE, H.DEAD_STRAIGHT, H.DEAD_OFF
  -- The whole word goes out as the camera comes on, when one of its settings has changed and twice a second; on the
  -- frames between only what moves, and the plugin keeps the rest.
  local info = C.pluginInfo
  local whole = not (info and info.brief) or O.since == now or now - (O.wholeAt or -1e9) >= 500 or info ~= O.toldTo
  local was = O.sent
  for i = 1, #O.STAY do
    local k = O.STAY[i]
    if was[k] ~= m[k] then was[k], whole = m[k], true end
  end
  if whole then
    O.wholeAt, O.toldTo = now, info
    vh.emit(C.EV .. "chase", m)
  else
    local q = O.moves
    q.yaw, q.rate, q.look, q.anew, q.gx, q.gy, q.tvx, q.tvy = m.yaw, m.rate, m.look, m.anew, m.gx, m.gy, m.tvx, m.tvy
    vh.emit(C.EV .. "chase", q)
  end
  -- Not placed? The plugin's own word that it can't (the game's code isn't the build it knows) ends it until a plugin
  -- says hello again. Else it is said once, with why, and tried on.
  if O.why then
    O.dead = O.why
    vh.log(TAG .. ": no wheelie camera (" .. O.why .. "): the game's own camera shows")
    camOff()
    return
  end
  local why
  if now - O.since >= O.WAIT then
    if not O.heard or now - O.heard > 1500 then
      why = "ViceDrag.asi doesn't answer"
    elseif O.idle >= 4 then
      -- (no frame placed for two seconds. Another camera of the game's showing is no fault: asked twice a second)
      if now - (O.askedAt or -1000) >= 500 then
        O.askedAt = now
        local ok, g = call("CAM::IS_GAMEPLAY_CAM_RENDERING")
        if ok and g == false then
          O.idle, O.lost = 0, nil
        else
          O.lost = string.format("the game's own camera wasn't reached: %s of its frames seen, %s too far off",
            tostring(O.calls or "?"), tostring(O.far or "?"))
        end
      end
      why = O.lost
    else
      O.lost = nil
    end
  end
  if why ~= O.cant then
    O.cant = why
    vh.log(TAG .. (why and ": the wheelie camera can't be placed (" .. why .. "): the game's own camera shows " ..
      "until it can" or ": the wheelie camera is placed again"))
  end
end

-- ---- each frame ----------------------------------------------------------------------------------------------------

local function camTick(fv, dt, pad, now)
  local drag = cfg.drag_cam and C.drag or nil
  if not drag then
    if S.one then camOff() end
    return
  end
  -- The phone and the game's weapon wheel (L1 held) want the game's own camera: stand aside while they're open.
  local wheel = pad and pad.lb == true and not C.nav
  if wheel then S.wheelSince = S.wheelSince or now else S.wheelSince = nil end
  if C.phoneOpen() or (S.wheelSince and now - S.wheelSince >= 150) then
    if S.one then camOff() end
    S.aside = true
    return
  elseif S.aside then
    S.aside, S.camWait = false, nil  -- straight back
  end
  local fl = math.sqrt(fv.x * fv.x + fv.y * fv.y)
  if fl < 0.1 then return end
  local fx, fy = fv.x / fl, fv.y / fl
  local nose = math.atan(fy, fx)
  if S.prevNose and dt > 0 then  -- how fast the nose turns
    local rate = clamp(wrap(nose - S.prevNose) / dt, -6, 6)
    S.noseRate = (S.noseRate or 0) + (rate - (S.noseRate or 0)) * math.min(1, dt * 10)
  end
  S.prevNose = nose
  -- R3 looks behind, and the right stick straight left or right (an arrow held: both are the game's). R3 is clicked
  -- with the thumb that has the stick, which isn't still as it is let go of: until the view is ahead again the stick
  -- does nothing, unless it is pushed over and held there.
  local behind = pad ~= nil and pad.rs == true and not C.navLook
  local sx = pad and not C.navLook and tonumber(pad.rx) or 0
  if behind then
    S.clicked, S.pushed = H.AHEAD_S + H.HOME_S, 0
  elseif S.clicked then
    S.clicked, S.pushed = S.clicked - dt, math.abs(sx) >= H.SIDE_IN and S.pushed + dt or 0
    if S.clicked <= 0 or S.pushed >= H.PUSH_S then S.clicked = nil else sx = 0 end
  end
  if math.abs(sx) >= H.SIDE_IN then S.side = sx > 0 and -1 or 1 elseif math.abs(sx) < H.SIDE_OUT then S.side = 0 end
  if not S.one and not camAllowed(now) then return end
  -- where to look from
  local tw, slide = swingTarget(nose, S.tvx, S.tvy)
  tw = dead(tw, dt, math.abs(slide) < H.DEAD_SLIDE and math.abs(S.noseRate or 0) < H.DEAD_TURN)
  local tv = math.sqrt(S.tvx * S.tvx + S.tvy * S.tvy)
  -- A look is an angle added to where the camera looks from, which the plugin swings round to and back from: behind
  -- wins over a side; with neither, the wheelie camera's own place to the car's side, a slow one.
  local snap = behind and math.pi or (S.side or 0) ~= 0 and S.side * H.SIDE or nil
  local round = drag == "run" and cfg.drag_cam_angle ~= 0 and math.rad(cfg.drag_cam_angle) or nil
  local slow = not snap and (round or S.dragLook) ~= nil and (S.snap == nil or S.snap == S.dragLook)
  if not snap then snap, S.dragLook = round, round end
  if snap ~= S.snap or not S.lookS then
    S.lookSoft = behind or S.snap == math.pi
    S.lookS = S.lookSoft and (behind and H.BEHIND_S or H.AHEAD_S) or slow and H.DRAG_S or H.LOOK_S
    S.snap = snap
  end
  -- at speed the aim is eased into the spring, so a swing starts and ends softly
  local sw = S.swing
  if not S.one or not sw or not S.easedAim then
    S.easedAim = tw
  else
    S.easedAim = wrap(S.easedAim + wrap(tw - S.easedAim) * (1 - math.exp(-dt * H.EASE_AIM)))
  end
  local ease = clamp((tv - 4) / 8, 0, 1)
  ease = ease * ease * (3 - 2 * ease)
  tw = wrap(tw + wrap(S.easedAim - tw) * ease)
  if not S.one or not sw then
    sw = {y = tw, v = 0}
    S.swing = sw
  else
    sw.y, sw.v = spring(sw.y, sw.v, tw, LAG, dt)
    local far = wrap(tw - sw.y)  -- (H.FAR: carried along from there)
    if math.abs(far) > H.FAR then sw.y = wrap(tw - (far > 0 and H.FAR or -H.FAR)) end
  end
  word(now, sw, snap)
end

local clock = C.clock()

local function setUp(car, me)
  local v = C.vehicle(car, me)
  S.name, S.camOk = v.name, v.kind == "car" and v.sure and not v.skip
  S.ride, S.rideDone, S.rideAt = rideKnown(v.name), false, nil
  S.prevPos, S.posAt, S.speedWas, S.yawWas, S.grade = nil, nil, nil, nil, nil
  S.tvx, S.tvy, S.prevNose, S.noseRate, S.side = 0, 0, nil, 0, 0
  S.holdAt, S.holdT, S.wheelSince, S.camWait = nil, nil, nil, nil
  S.gameplayKnown, S.askedOut, S.askSince = nil, nil, nil
  clock.reset()
  S.ready = true
end

local function leave()
  camOff()
  S.ready = false
end

function M.frame(now)
  if C.paused then return end
  if not (cfg.mod_on and cfg.drag_cam) or C.rival or C.camOwner or C.camsBy() or C.driftCam then
    if S.ready then leave() end
    if S.one then camOff() end
    return
  end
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
  if not S.camOk then return end
  local dt = clock.dt(now)

  -- how the car goes: looked at all along, so that the slope and the travel are known as a launch comes
  local speed = try("ENTITY::GET_ENTITY_SPEED", car) or 0
  if speed ~= speed or speed < 0 then speed = 0 end
  local pos = try("ENTITY::GET_ENTITY_COORDS", car, true)
  local fv = try("ENTITY::GET_ENTITY_FORWARD_VECTOR", car)
  if not (pos and fv) then return camOff() end
  S.speed = speed
  local yaw = fv.x * fv.x + fv.y * fv.y > 0.25 and math.atan(fv.y, fv.x) or nil  -- (not of a car on its nose)
  local was = S.prevPos
  if was then
    -- the way it moved since the last tick, at the game's own speed: ticks come unevenly, so the distance only gives
    -- the direction
    local mx, my = pos.x - was.x, pos.y - was.y
    local moved, hspeed = math.sqrt(mx * mx + my * my), math.min(speed, 200)
    if moved > 0.02 and moved < (hspeed + 5) * 0.25 then
      local near = math.min(1, dt * 20)
      S.tvx = S.tvx + (mx / moved * hspeed - S.tvx) * near
      S.tvy = S.tvy + (my / moved * hspeed - S.tvy) * near
    elseif speed < 0.5 then
      S.tvx, S.tvy = 0, 0
    end
    -- put somewhere else (a respawn): the travel begins anew
    local since = math.max(now - (S.posAt or now), 16) / 1000
    local dz = (pos.z or 0) - (was.z or 0)
    local turned = yaw and S.yawWas and math.abs(wrap(yaw - S.yawWas)) or 0
    if math.sqrt(moved * moved + dz * dz) > RESPAWN_FAR + 2 * math.max(speed, S.speedWas or 0) * since or
       (turned > RESPAWN_TURN and since <= 0.1 and speed < 3) then
      S.tvx, S.tvy = 0, 0
    end
  end
  S.prevPos, S.posAt, S.speedWas, S.yawWas = pos, now, speed, yaw
  S.onWheels = try("VEHICLE::IS_VEHICLE_ON_ALL_WHEELS", car) ~= false
  gradeTick(pos, dt, fv)
  if C.faded then return camOff() end
  rideTick()
  camTick(fv, dt, C.pad(), now)
end

function M.stop() leave() end

C.onPlugin[#C.onPlugin + 1] = function(first)
  if first then ONE.dead, ONE.told = nil, nil end  -- (a plugin just loaded: the camera is tried again)
end
vh.on(C.EV .. "chased", function(_, v)
  local O = ONE
  if type(v) ~= "table" or not S.one then return end
  O.heard = vh.ticks()
  if v.ok ~= true then O.why = tostring(v.why or "?") return end
  O.calls, O.far = tonumber(v.calls), tonumber(v.far)
  if (tonumber(v.frames) or 0) > 0 or v.first == true then O.idle = 0 else O.idle = (O.idle or 0) + 1 end
end)

M.S = S
return M
