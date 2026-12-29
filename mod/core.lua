-- What the rest of the mod stands on: natives that may be missing, one question a frame, what the player is driving,
-- the notes, when to keep off the screen, the menu's buttons on the pad, and the other mods it lives beside.
local SET = require("settings")
local keys = require("keys")
local cfg = SET.cfg

local C = {
  TAG = "ViceDrag", VERSION = SET.VERSION, PROTOCOL = 1, EV = "vicedrag:",
  -- the plugin: nil still asked for, true there, false not there; and what it said of itself
  plugin = nil, pluginInfo = nil, hellos = 0, helloAt = 0,
  paused = false, faded = false, shy = false, menuOpen = false, otherMenu = false, drew = false,
  nav = nil, navLook = nil, menuDrain = nil,
  drag = nil,       -- "run" from a launch until its front is down, "after" for a moment more (drag.lua says)
  dragSet = nil,    -- standing on both pedals before a launch
  wheelie = false,  -- the front is up
  padUsedAt = nil,  -- when the controller was last in the player's hands
  padKind = nil,    -- which pad it is, from the plugin: 1 Xbox, 2 PlayStation, 3 another
  rival = nil,      -- a mod that has all this built in: this one does nothing beside it
  driftCam = false, -- Vice Drift Cam shows a camera of its own just now: the wheelie camera rests
  camOwner = nil,   -- a mod that places the car's camera: this one's wheelie camera rests beside it
  gears = nil,      -- what the mod with the gears says: {by, cams = it places the wheelie camera, clutch, at}
  clutchIn = false, -- its clutch is held
  stage = false,    -- a rally stage is on: no launch, and the menu stays shut
}
local TAG = C.TAG

local HAS = {
  draw = vh.has("draw.rect"), gradient = vh.has("draw.gradient"), layers = vh.has("layer_begin"),
  phone = vh.has("phone.is_open"), pad = vh.has("pad"), screen = vh.has("screen"), game_time = vh.has("game_time"),
  key_down = vh.has("key_down"), styled = vh.has("text_style") and vh.has("draw.text_styled"),
  block = vh.has("block_input"),
}
C.HAS = HAS

-- ---- natives -------------------------------------------------------------------------------------------------------

-- A native that may be missing on this game build or runner: three failures in a row stop it for this run (logged
-- once), never the mod.
local failures = {}
C.broken = {}
function C.try(name, ...)
  if C.broken[name] then return nil end
  local ok, r = pcall(vh.native, name, ...)
  if ok then failures[name] = nil return r end
  local n = (failures[name] or 0) + 1
  failures[name] = n
  if n == 1 then vh.log(TAG .. ": " .. name .. " failed: " .. tostring(r)) end
  if n >= 3 then
    C.broken[name] = true
    vh.log(TAG .. ": " .. name .. " is not used again this run")
  end
  return nil
end
-- A native whose failure only matters to the caller
function C.call(name, ...)
  local ok, r = pcall(vh.native, name, ...)
  return ok, r
end
local try = C.try

-- ---- one question a frame ------------------------------------------------------------------------------------------

-- Outside a frame (a key, a timer) each is asked afresh.
local F = {on = false}
function C.pad()
  if not HAS.pad then return nil end
  if not F.on then return vh.pad() end
  if F.pad == nil then F.pad = vh.pad() or false end
  return F.pad or nil
end
function C.phoneOpen()
  if not HAS.phone then return false end
  if not F.on then return vh.phone.is_open() == true end
  if F.phone == nil then F.phone = vh.phone.is_open() == true end
  return F.phone
end
function C.gameTime()
  if not HAS.game_time then return nil end
  if not F.on then return vh.game_time() end
  if not F.gtAsked then F.gtAsked, F.gt = true, vh.game_time() end
  return F.gt
end
-- Who the player is, the vehicle he is using (nil: none) and whether he is at its wheel
function C.seat()
  if not (F.on and F.seated) then
    F.me = vh.native("PLAYER::PLAYER_PED_ID")
    F.car = F.me and vh.native("PED::GET_VEHICLE_PED_IS_USING", F.me, false) or nil
    F.at = F.car ~= nil and try("VEHICLE::GET_PED_IN_VEHICLE_SEAT", F.car, -1) or nil  -- (who is at its wheel)
    F.driving = F.car ~= nil and F.at == F.me
    F.seated = true
    C.me = F.me
  end
  return F.me, F.car, F.driving, F.at
end
function C.frameTime()
  if not F.on then return try("MISC::GET_FRAME_TIME") end
  if not F.ftAsked then F.ftAsked, F.ft = true, try("MISC::GET_FRAME_TIME") end
  return F.ft
end
function C.screen()
  if not F.on then return vh.screen() end
  if not F.swAsked then
    F.swAsked = true
    F.sw, F.sh = vh.screen()
  end
  return F.sw, F.sh
end

-- A clock for a part that isn't run on every frame. The game draws frames the mod isn't run on, and the game's frame
-- time is only the last frame's: so the frames since the last tick are counted by the game's timer, and the tick is
-- that many frame times long. dt(now) gives it in seconds; reset() after a break.
function C.clock()
  local lastNow, lastGt
  local clock = {}
  function clock.reset() lastNow, lastGt = nil, nil end
  function clock.dt(now)
    local step = math.max(0.001, math.min(0.1, ((lastNow and now - lastNow) or 16) / 1000))
    lastNow = now
    local ft = C.frameTime()
    ft = type(ft) == "number" and ft == ft and ft > 0.002 and ft < 0.25 and ft or nil
    local gt = C.gameTime()
    local gms = type(gt) == "number" and type(lastGt) == "number" and gt - lastGt or nil
    lastGt = gt
    if gms and (gms <= 2 or gms >= 250) then gms = nil end
    if ft and gms then
      local frames = math.max(1, math.floor(gms / (ft * 1000) + 0.5))
      if frames <= 6 then return ft * frames end
      return step
    end
    return ft or (gms and gms / 1000) or step
  end
  return clock
end

-- ---- notes ---------------------------------------------------------------------------------------------------------

-- One line at the top of the screen for a few seconds, drawn by the mod itself so that it can be taken back.
C.NOTE_MS = 4500
C.noteY = 0.05
function C.note(text)
  if not HAS.draw then return vh.notify(text) end
  C.said = {text = text, at = vh.ticks()}
end
local noteStyle, noteSize
function C.drawNote(now)
  local n = C.said
  if not n then return end
  if now - n.at >= C.NOTE_MS then C.said = nil return end
  if C.shy or C.paused or C.faded then return end
  C.drew = true
  local size = 24 / 1080
  local x = C.menuOpen and C.menuRight and (1 + C.menuRight) / 2 or 0.5  -- (beside the open menu, not across it)
  if HAS.styled then
    if noteSize ~= size then
      noteSize = size
      noteStyle = vh.text_style({size = size, font = 1, color = 0xFFFFFFFF, align = 1, outline = size * 0.07,
        outline_color = 0x12061AFF}) or false
    end
    if noteStyle then return vh.draw.text_styled(n.text, x, C.noteY, 0, 0, noteStyle) end
  end
  vh.draw.text(n.text, x, C.noteY, size, 0xFFFFFFFF, 1, 1)
end

-- ---- what the player is on -----------------------------------------------------------------------------------------

local function set(list)
  local s = {}
  for n in list:gmatch("%S+") do s[n] = true end
  return s
end
-- The models' names, from ViceHook's spawn lists (GTA VI 1.0.2.1)
local BICYCLES = set("bmx cruiser crusher eboost erode lombike scorcher tribike")
local MOTORBIKES = set([[akuma alvinov1 aphid avarus bagger bati bati2 bf400 carbonrs chimera cliffhanger daemon
  daemon2 defiler diablous diablous2 double enduro esskey faggio faggio2 faggio3 fcr fcr2 gargoyle hakuchou hakuchou2
  hexer innovation lectro manchez manchez2 manchez3 nemesis nightblade nightblade2 nimbe pcj powersurge pulsebike ragno
  ratbike reever rrocket ruffian sanchez sanchez2 sanctus sfb1000 shinobi shotaro sovereign sovereign107 stryder thrust
  vader vindicator vortex wolfsbane zombiea zombieb]])
local QUADS = set("blazer blazer2 blazer3 blazer4 blazer5 verus")
-- boats, aircraft, trains and what else is no car and no bike
local OTHER = set([[mobilityscooter wheelchair
  cretacean fortune hemming inflatableflamingo inflatabletowring kayak marquis bombora dinghy lurepredator skivvy tao
  blade500 clarion nepa rhode speeder700gt squalo azure seashark sedna airgator seacab flatdeck pontoon calder dibnah
  seaenchantress shasa torlan yakuruna
  216cstreamer buzzard cargobob crake dodo duster duster2 dzy dzy200 dzy80 jet jet2 lazer mallard mammatus maverick
  nimbus polmav seasparrow shamal supervolito swift valkyrie volatus
  airmule freight freightcar freightgrain metromule metrotrain2 tankercar train traincar2]])
-- side-by-sides: a steering wheel, two seats next to each other and no doors
local CARS = set("blast")
for list, names in pairs({[MOTORBIKES] = cfg.bike_models, [QUADS] = cfg.quad_models, [CARS] = cfg.car_models}) do
  for _, n in ipairs(names) do
    if type(n) == "string" then
      if list ~= CARS then CARS[n:lower()] = nil end  -- (the player's word goes over the mod's)
      list[n:lower()] = true
    end
  end
end
local SKIP = {}
for _, n in ipairs(cfg.skip_models) do if type(n) == "string" then SKIP[n:lower()] = true end end

local known  -- the vehicle asked about last

-- What a vehicle that no list names looks like. Doors or more than two seats: a car. Neither: its wheels say, as a car
-- has a front left and a front right one and no handlebars. SURE false: it could be a buggy or a motorbike, and it is
-- left alone (car_models in config.lua settles it).
local function lookOver(car)
  local model = try("ENTITY::GET_ENTITY_MODEL", car)
  local seats = model and try("VEHICLE::GET_VEHICLE_MODEL_NUMBER_OF_SEATS", model)
  local doors = try("VEHICLE::GET_NUMBER_OF_VEHICLE_DOORS", car)
  local boat = model and try("VEHICLE::IS_THIS_MODEL_A_BOAT", model) == true
  local train = model and not boat and try("VEHICLE::IS_THIS_MODEL_A_TRAIN", model) == true
  if boat or train then return "other", true, false, boat and "a boat" or "a train" end
  if type(seats) == "number" and seats > 2 then return "car", true, false, "its seats" end
  if type(doors) == "number" and doors > 0 then return "car", true, false, "its doors" end
  if type(seats) ~= "number" and type(doors) ~= "number" then return "car", true, true, "nothing says otherwise" end
  local function bone(n)
    local i = try("ENTITY::GET_ENTITY_BONE_INDEX_BY_NAME", car, vh.joaat(n))  -- (GTA VI takes the name's hash)
    return type(i) == "number" and i >= 0
  end
  if bone("wheel_lf") and bone("wheel_rf") and not bone("handlebars") then
    return "car", true, true, "its four wheels"
  end
  return "car", false, true, "not sure"
end

-- What the player is on: {car, name, kind, sure, skip}. KIND: "car", "motorbike", "quad", "bicycle" or "other".
function C.vehicle(car, me)
  if known and known.car == car then return known end
  local key = vh.model_key and vh.model_key(car)
  local name = key and vh.model_name and vh.model_name(key)
  local v = {car = car, name = name, sure = true}
  if name and CARS[name] then v.kind = "car"
  elseif name and OTHER[name] then v.kind = "other"
  elseif name and QUADS[name] then v.kind = "quad"
  elseif name and BICYCLES[name] then v.kind = "bicycle"
  elseif name and MOTORBIKES[name] then v.kind = "motorbike"
  elseif try("PED::IS_PED_ON_ANY_BIKE", me) == true then v.kind = "motorbike"
  else v.kind, v.sure = lookOver(car) end
  v.skip = (name and SKIP[name] == true) or (not name and not cfg.unknown_models) or false
  if not v.sure and not v.skip then
    vh.log(string.format("%s: %s has no doors, two seats at most and no name on the mod's lists: a buggy or a " ..
      "motorbike. It is left alone. (car_models in config.lua settles it)", TAG, name or "this vehicle"))
  end
  known = v
  return v
end

-- What opens the menu, for a note: its key, or with none the pad's buttons (nil: nothing does).
function C.opener()
  if cfg.key_menu ~= "" and not (cfg.menu_combo and C.onPad()) then return cfg.key_menu end
  if not cfg.menu_combo then return nil end
  return C.buttons(table.concat(cfg.menu_combo, "+"))
end

function C.button(b)
  return (C.padKind == 1 or C.padKind == 3) and SET.XBOX_NAME[b] or SET.PAD_NAME[b] or b
end
function C.buttons(text)
  if text == "" then return "none" end
  return (text:gsub("%s", ""):gsub("[^+]+", C.button):gsub("%+", " + "))
end
function C.onPad() return C.pad() ~= nil and vh.ticks() - (C.padUsedAt or -1e9) <= 15000 end

-- ---- the plugin ----------------------------------------------------------------------------------------------------

local function hello(now)
  -- the plugin answers a hello; ask every 2 s for half a minute, as either side may start first
  if C.plugin ~= nil or now - C.helloAt <= 2000 then return end
  C.hellos, C.helloAt = C.hellos + 1, now
  vh.emit(C.EV .. "hello", {})
  if C.hellos >= 15 then
    C.plugin = false
    vh.log(TAG .. ": ViceDrag.asi didn't answer: no wheelie camera, the wheelies work all the same. Is it in the " ..
      "mods folder next to ViceHook.dll?")
  end
end

-- ---- the game's own screens ----------------------------------------------------------------------------------------

-- Nothing of the mod's lies over the game's own screens and menus. The pause menu and the map hold the game's scripts,
-- so no frame of the mod's runs while one is up and its last picture would stay on the screen: from the frame that
-- Options, Share, Escape or V is seen down the menu is shut and nothing is drawn, until MS after it was last down (no
-- screen came after all) or until frames that stopped for GAP come again (one did). The D-pad's arrows down, left and
-- right are the game's hold menus: nothing is drawn while one is held, and TAIL at most after it.
local SHY = {MS = 2000, GAP = 400, BUTTONS = {"start", "back"}, ESC = "ESCAPE", MAP = "V",
  ARROWS = {"down", "left", "right"}, TAIL = 500}

local function key(name)
  if not HAS.key_down or not name then return false end
  local ok, down = pcall(vh.key_down, name)
  return ok and down == true
end

local ARROW = {up = true, down = true, left = true, right = true}
-- The menu's buttons on the pad: ALL of them held, and the ones that are no arrow (LEAD)
local function comboHeld(pad)
  local combo = cfg.menu_combo
  if not (combo and pad) then return false, false end
  local all, lead, some = true, true, false
  for _, b in ipairs(combo) do
    if ARROW[b] then all = all and pad[b] == true
    else
      some = true
      if pad[b] ~= true then all, lead = false, false end
    end
  end
  return all, lead and some
end

local function shyTick(now, pad)
  local gap = C.frameAt and now - C.frameAt or 0
  C.frameAt = now
  -- the arrows (not in the mod's menu, and not as part of its buttons)
  local held = false
  if pad and not C.menuOpen and not C.menuDrain then
    local _, lead = comboHeld(pad)
    for _, b in ipairs(SHY.ARROWS) do held = held or (pad[b] == true and not lead) end
  end
  if held then SHY.since = SHY.since or now
  elseif SHY.since then
    SHY.tail = now + math.min(SHY.TAIL, now - SHY.since)
    SHY.since = nil
  end
  local arrows = held or (SHY.tail ~= nil and now < SHY.tail)
  -- the pause menu and the map
  local down = false
  if pad then for _, b in ipairs(SHY.BUTTONS) do down = down or pad[b] == true end end
  local esc = key(SHY.ESC)
  -- (a press that began in the mod's menu is that menu's until the key is let go)
  if not esc then SHY.escMenu = false elseif C.menuOpen then SHY.escMenu = true end
  down = down or (esc and not SHY.escMenu)
  down = down or ((C.drewLast or C.shy) and not C.menuOpen and not keys.mine(SHY.MAP) and key(SHY.MAP))
  if gap > SHY.GAP then SHY.till, SHY.wait = nil, down end
  -- (the press that closed the screen, still down: it counts for nothing until it is let go)
  if SHY.wait then
    if down then return arrows end
    SHY.wait = false
  end
  if down then SHY.till = now + SHY.MS
  elseif SHY.till and now >= SHY.till then SHY.till = nil end
  return SHY.till ~= nil or arrows
end

-- Whose L1, R1, R3 and right stick are while an arrow is held: the game's Quick Navigation uses them, so then they
-- don't turn the wheelie camera. L1 held before the arrow is the weapon wheel's.
local navFree
local function navTick(pad)
  if C.menuOpen then pad = nil end
  local down = pad ~= nil and pad.down == true
  local side = pad ~= nil and (pad.left == true or pad.right == true)
  if not (down or side) then navFree = nil
  elseif navFree == nil then navFree = pad.lb ~= true end
  C.nav = navFree == true or nil
  C.navLook = C.nav or side or nil
end

-- The game's clock stops while it is paused. Trusted once it has been seen to move.
local gtWas, gtAt, gtMoves = nil, 0, 0
local function pausedNow(now)
  local gt = C.gameTime()
  if type(gt) ~= "number" then return false end
  if gt ~= gtWas then
    if gtWas then gtMoves = math.min(gtMoves + 1, 10) end
    gtWas, gtAt = gt, now
  end
  return gtMoves >= 3 and now - gtAt > 150
end

-- ---- the menu's buttons on the pad ---------------------------------------------------------------------------------

-- The D-pad's arrows alone are the game's: up its phone, left and right its hold menus. While the other buttons of the
-- menu's pair are held (R1) the phone isn't to be opened by it, and what ViceHook can keep from the game (the D-pad,
-- Cross and Circle) is kept from it: from the moment the pair is held, or before that in a standing car, until its
-- arrow is let go. After the menu was shut by a button, until that button is up.
local MENU_BUTTONS = {"up", "down", "left", "right", "a", "b"}
local PHONE = vh.joaat("INPUT_PHONE")
local PHONE_PAIR = false
for _, b in ipairs(cfg.menu_combo or {}) do PHONE_PAIR = PHONE_PAIR or b == "up" end
local guarding = false
local gearsTick, sayAll  -- (below)
local function guard(pad)
  if C.menuOpen or C.paused then return end  -- (panel.lua keeps them all from the game while the menu is open)
  if C.menuDrain and HAS.block then vh.block_input("pad") end
  local all, lead = comboHeld(pad)
  local arrow = false
  if pad then for _, b in ipairs(cfg.menu_combo or {}) do arrow = arrow or (ARROW[b] == true and pad[b] == true) end end
  if not arrow then guarding = false end
  if (not lead and not guarding) or C.stage or C.otherMenu or C.phoneOpen() then return end
  if PHONE_PAIR then
    for i = 0, 2 do try("PAD::DISABLE_CONTROL_ACTION", i, PHONE, true) end
  end
  if all then guarding = true end
  local still = false
  if lead and not guarding then
    local _, car, driving = C.seat()
    still = driving and (try("ENTITY::GET_ENTITY_SPEED", car) or 99) < 2
  end
  if (guarding or still) and HAS.block then vh.block_input("pad") end
end

-- ---- what the other Vice mods are told, and what they say ----------------------------------------------------------

-- The mod with the gears (Vice Shift, or the rally mod without it) says once a second whether it places the wheelie
-- camera and whether its clutch is held. Its word holds for five seconds in which this mod was run: not over a pause.
local GEARS_MS, DRIFT_MS = 5000, 500
function gearsTick(now)
  local g = C.gears
  local step = C.gearsAt and now - C.gearsAt or 0
  C.gearsAt = now
  if g and not C.paused then
    g.age = g.age + math.min(step, 250)
    if g.age > GEARS_MS then g, C.gears = nil, nil end
  end
  C.clutchIn = g ~= nil and g.clutch
  -- Vice Drift Cam speaks on every frame one of its cameras is on. Counted the same way.
  if C.driftAge and not C.paused then
    C.driftAge = C.driftAge + math.min(step, 250)
    if C.driftAge > DRIFT_MS then C.driftAge = nil end
  end
  C.driftCam = C.driftAge ~= nil
end
local function driftHeard(v, field)
  if type(v) == "table" and (tonumber(v[field]) or 0) > 0 then C.driftAge, C.driftCam = 0, true end
end
vh.on("vicedriftcam:chase", function(_, v) driftHeard(v, "on") end)
vh.on("vicedriftcam:neck", function(_, v) driftHeard(v, "in") end)
-- The mod that places the wheelie camera for this one, if one does
function C.camsBy() return C.gears and C.gears.cams and C.gears.by or nil end

local MENU_HIDE = 0
for _, b in ipairs({"up", "down", "left", "right", "a", "b", "x", "y"}) do
  MENU_HIDE = MENU_HIDE | 1 << SET.SDL_BUTTON[b]
end
-- The pair's arrow, and the bits of its other buttons (0, 0: no such pair, or a trigger is in it)
local PAIR, PAIR_WITH = nil, 0
for _, b in ipairs(cfg.menu_combo or {}) do
  local n = SET.SDL_BUTTON[b]
  if not n then PAIR, PAIR_WITH = nil, 0 break end
  if ARROW[b] and not PAIR then PAIR = b else PAIR_WITH = PAIR_WITH | 1 << n end
end
local arrowWas, arrowMine = false, false

-- The buttons to keep from the game: the open menu's, and the pair's arrow once its other buttons are held. A press of
-- the arrow that was the game's before them stays the game's. WAIT, WITH: a fresh press of the arrow is held back for a
-- moment, to see whether WITH comes along.
local function buttonBits()
  if C.paused or C.rival then arrowWas, arrowMine = false, false return 0, 0, 0 end
  local pad = C.pad()
  local hide = (C.menuOpen or C.menuDrain) and MENU_HIDE or 0
  if not (pad and PAIR and PAIR_WITH ~= 0) then arrowWas, arrowMine = false, false return hide, 0, 0 end
  local bit = 1 << SET.SDL_BUTTON[PAIR]
  local _, lead = comboHeld(pad)
  local down = pad[PAIR] == true
  local free = not (C.stage or C.otherMenu or C.phoneOpen())
  if not down then arrowMine = false
  elseif not arrowWas then arrowMine = C.menuOpen or (free and lead) end
  arrowWas = down
  if arrowMine or (free and lead and not down) then hide = hide | bit end
  if free and not C.menuOpen and (not down or arrowMine) then return hide, bit, PAIR_WITH end
  return hide, 0, 0
end

-- "vicedrag:state" is for the plugins of the others, which keep these buttons from the game; it ends 0.4 s after the
-- last word. "vicemods:drag" is what the mod with the cameras goes by: the launch, and the wheelie camera's settings.
local said = {hide = 0, wait = 0, with = 0, at = -1e9}
local dragSaid, dragAt = nil, -1e9
function sayAll(now, over)
  if C.rival and not dragSaid then return end
  local hide, wait, with = 0, 0, 0
  if not over then hide, wait, with = buttonBits() end
  if hide ~= said.hide or wait ~= said.wait or with ~= said.with or
     ((hide ~= 0 or wait ~= 0) and now - said.at >= 200) then
    said.hide, said.wait, said.with, said.at = hide, wait, with, now
    pcall(vh.emit, C.EV .. "state", {hide = hide, wait = wait, with = with})
  end
  local on = cfg.mod_on and not C.rival and not over
  local m = {by = "vicedrag", drag = on and C.drag or "", set = on and C.dragSet == true, up = on and C.wheelie == true,
    cam = on and cfg.drag_cam == true, angle = cfg.drag_cam_angle, distance = cfg.drag_cam_distance,
    height = cfg.drag_cam_height}
  local changed = not dragSaid
  for k, v in pairs(m) do changed = changed or dragSaid[k] ~= v end
  if changed or (now - dragAt >= 1000 and not C.rival) then
    dragSaid, dragAt = m, now
    pcall(vh.emit, "vicemods:drag", m)
  end
end
-- The mod goes, or stopped after an error: nothing of it is left with the others
function C.goodbye() sayAll(vh.ticks(), true) end

vh.on("vicemods:gears", function(_, v)
  if type(v) ~= "table" then return end
  C.gears = {by = type(v.by) == "string" and v.by or "?", cams = v.cams == true, clutch = v.clutch == true, age = 0}
end)
-- A stage is on in every state but these
local NO_STAGE = {idle = true, done = true, travel = true}
vh.on("vicerally:state", function(_, v)
  if type(v) ~= "table" or type(v.state) ~= "string" then return end
  C.stage = not NO_STAGE[v.state]
end)

-- ---- the frame -----------------------------------------------------------------------------------------------------

-- Is the controller in the player's hands: a button down, a trigger pressed or a stick moved?
local AXES = {"lx", "ly", "rx", "ry", "lt", "rt"}
local function touched(pad)
  if (pad.buttons or 0) ~= 0 then return true end
  for b in pairs(SET.PAD_READ) do if pad[b] == true then return true end end
  for _, a in ipairs(AXES) do
    local v = pad[a]
    if type(v) == "number" and math.abs(v) > 0.3 then return true end
  end
  return false
end

function C.begin(now)
  F.on, F.pad, F.phone, F.gtAsked, F.swAsked = true, nil, nil, false, false
  F.seated, F.ftAsked = false, false
  C.lookAround(now)
  C.drew, C.now = false, now
  local pad = C.pad()
  if pad and now - (C.padUsedAt or -1e9) >= 250 and touched(pad) then C.padUsedAt = now end
  C.shy = shyTick(now, pad)
  navTick(pad)
  C.paused = pausedNow(now)
  if not C.paused then hello(now) end
  if cfg.mod_on and now - (C.fadeAt or -1e9) >= 150 then
    C.fadeAt = now
    C.faded = try("CAM::IS_SCREEN_FADED_OUT") == true
  end
  gearsTick(now)
  if not C.rival then guard(pad) end
end
function C.finish()
  sayAll(C.now)
  C.drewLast = C.drew
  F.on = false
end

-- ---- other mods' menus --------------------------------------------------------------------------------------------

-- A button in one mod's menu must do nothing in another mod. So a mod says as its menu opens and closes ("menu_opened",
-- "menu_closed", with its name BY), and the others keep their hands still in between. Two rules: a mod whose menu is
-- still open says so again when it hears another's "menu_closed" or that a mod was loaded; and ViceMenu alone doesn't
-- say it again, so with ViceMenu open this mod's "closed" waits for ViceMenu's.
local MENUS = {open = {}, told = false, owed = false}
local ME = "vicedrag"
local GIVES_WAY = {["vice-shift"] = true, ["vice-rally"] = true, ["vice-wheelie"] = true,
  ["vice-manual"] = true}
-- Is a menu open that this mod's must not open over? Shift, Rally, Manual and Wheelie shut theirs when another opens
-- (the older ones, which don't give their version, stay open); Vice Drift Cam's and ViceMenu's stay.
local shuts = {}
local camMenu  -- when Vice Drift Cam's was last seen open (nil: it isn't). Another mod's "closed" doesn't end it
local function walled()
  if camMenu then return true end
  for by in pairs(MENUS.open) do
    if not shuts[by] then return true end
  end
  return false
end
local function lookShuts(by)
  if not GIVES_WAY[by] or shuts[by] then return end
  local ok, st = pcall(function() return vh.import(by).state() end)
  shuts[by] = ok and type(st) == "table" and st.version ~= nil or nil
end
local function menuSay(open) pcall(vh.emit, open and "menu_opened" or "menu_closed", {by = ME}) end
-- Once a frame, after the menu. FORCE: the mod is going, whatever is held.
function C.menuTold(force)
  if C.camMenuTick then C.camMenuTick() end
  if C.menuOpen then C.menuDrain = true
  elseif C.menuDrain then
    local pad, down = not force and C.pad() or nil, false
    if pad and not (C.paused or C.shy) then
      for _, b in ipairs(MENU_BUTTONS) do down = down or pad[b] == true end
    end
    C.menuDrain = down or nil
  end
  local open = C.menuOpen or C.menuDrain == true
  if MENUS.told == open then return end
  MENUS.told, MENUS.owed = open, false
  pcall(vh.emit, C.EV .. "menu", {open = open})
  if open or not MENUS.open.ViceMenu then menuSay(open) else MENUS.owed = true end
end
local function menuHeard(v, open)
  local by = type(v) == "table" and type(v.by) == "string" and v.by or "ViceMenu"
  if by == ME then return end
  if open and GIVES_WAY[by] and C.menuOpen then C.menuYield = true end  -- (one menu at a time)
  if open then
    lookShuts(by)
    MENUS.open[by] = true
  else
    MENUS.open = by ~= "ViceMenu" and MENUS.open.ViceMenu and {ViceMenu = true} or {}
  end
  C.otherMenu = walled()
  if open then return end
  if MENUS.told then
    menuSay(true)
  elseif MENUS.owed and not MENUS.open.ViceMenu then
    MENUS.owed = false
    menuSay(false)
  end
end
-- Vice Drift Cam says nothing of its menu: that is open while it keeps all of a menu's buttons from the game.
local CAM_MENU = 1 << 11 | 1 << 12 | 1 << 13 | 1 << 14 | 1 << 0 | 1 << 1  -- (the arrows, Cross, Circle)
local function camMenuIs(open)
  if (camMenu ~= nil) == open then return end
  camMenu = open and vh.ticks() or nil
  if open and C.menuOpen then C.menuYield = true end
  C.otherMenu = walled()
end
vh.on("vicedriftcam:state", function(_, v)
  local open = type(v) == "table" and math.type(v.hide) == "integer" and v.hide & CAM_MENU == CAM_MENU
  camMenuIs(open)
  if open then camMenu = vh.ticks() end
end)
-- (once a frame: it may go with its menu open)
function C.camMenuTick() if camMenu and vh.ticks() - camMenu > 1000 then camMenuIs(false) end end
vh.on("menu_opened", function(_, v) menuHeard(v, true) end)
vh.on("menu_closed", function(_, v) menuHeard(v, false) end)
vh.on("mod_loaded", function() if MENUS.told then menuSay(true) end end)

vh.on(C.EV .. "plugin", function(_, v)
  local info = type(v) == "table" and v or {}
  local first = C.plugin ~= true
  C.plugin, C.pluginInfo = true, info
  C.padKind = tonumber(info.pad) or C.padKind
  -- (a stand-in for ViceHook may lack some of its drawing, which vh.has can't tell: plain drawing then)
  if info.gradient == false then HAS.gradient = false end
  if info.styled == false then HAS.styled = false end
  if first then
    vh.log(TAG .. ": ViceDrag.asi" .. (type(info.build) == "string" and " " .. info.build or "") .. " is there")
    if (tonumber(info.version) or 0) < C.PROTOCOL then
      vh.log(TAG .. ": ViceDrag.asi is older than these scripts: copy in the one from the same zip")
    end
  end
  for _, f in ipairs(C.onPlugin) do f(first) end
end)
C.onPlugin = {}  -- told when the plugin says hello: (is it the first time)

-- ---- the mods it lives beside --------------------------------------------------------------------------------------

-- ViceUnleashed has these wheelies built in: two of them would push one car twice, so this one does nothing beside it.
-- Vice Shift has a camera for cars of its own, at the same place in the game: the wheelies work beside it, and this
-- mod's wheelie camera rests. Both are known by what they say, and by ViceHook's list of the mods that run.
local function beside(name)
  if C.rival then return end
  C.rival = name
  vh.log(TAG .. ": " .. name .. " is installed too. Drag wheelies are built in there, so " .. TAG .. " does nothing " ..
    "until one of the two is taken out and the game is started again")
  C.note(TAG .. " is off: " .. name .. " has it built in (Cars, Drag racing)")
end
local function camera(name)
  if C.camOwner then return end
  C.camOwner = name
  vh.log(TAG .. ": " .. name .. " is installed too and places the car's camera: the wheelie camera rests, the " ..
    "wheelies work")
end
local looks, lookAt = 0, -1e9
function C.lookAround(now)
  if looks >= 30 or now - lookAt < 2000 then return end
  looks, lookAt = looks + 1, now
  local ok, list = pcall(vh.imports)
  if not ok or type(list) ~= "table" then return end
  if list["viceunleashed"] then beside("ViceUnleashed") elseif list["vice-throttle"] then beside("Vice Throttle") end
  if list["vice-shift"] then camera("Vice Shift") end
end
for _, word in ipairs({"hello", "state", "shown", "chase"}) do
  vh.on("viceunleashed:" .. word, function() beside("ViceUnleashed") end)
  vh.on("vicethrottle:" .. word, function() beside("Vice Throttle") end)
  vh.on("viceshift:" .. word, function() camera("Vice Shift") end)
end

C.helloAt = vh.ticks()
vh.emit(C.EV .. "hello", {})
-- ViceHook sets its screen hooks up at a mod's first question about the phone, and that takes about half a second.
-- Asked here it falls in the game's loading and not in the first seconds of a drive.
if HAS.phone and cfg.mod_on then pcall(vh.phone.is_open) end
if SET.trouble then C.note(SET.trouble) end

return C
