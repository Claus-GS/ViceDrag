-- ViceDrag: launch any car into a wheelie and keep its front up, for GTA VI story mode (MIT licence).
--
--   settings.lua  every setting, one table for all of them
--   core.lua      natives, the pad, what the player is driving, when to keep off the screen, other mods beside this one
--   drag.lua      the launch, the balance and its dial, the steering, the result
--   camera.lua    the wheelie camera, with ViceDrag.asi
--   menu.lua      the menu (panel.lua draws it, letters.lua has its fonts)
--   keys.lua      the keys and the buttons, bound and said in one place
-- A part that fails is stopped, gives back what it held and is said to be off; the other goes on.
--
-- A ViceHook Lua mod (it runs under ViceLua or ViceMenu), with a small native plugin, ViceDrag.asi.
local C = require("core")
local SET = require("settings")
local keys = require("keys")
local cfg, try = SET.cfg, C.try
local TAG = C.TAG

-- The parts, in the order of a frame: the wheelie first, as it says when its camera is wanted
local PARTS = {{file = "drag", what = "the drag wheelies"}, {file = "camera", what = "the wheelie camera"}}

local function off(part, err)
  if part.mod then pcall(part.mod.stop) end
  part.mod = nil
  vh.log(string.format("%s: %s stopped after an error: %s", TAG, part.what, tostring(err)))
  C.note(string.format("%s: %s stopped after an error (see ViceHook.log)", TAG, part.what))
end

for _, part in ipairs(PARTS) do
  local ok, mod = pcall(require, part.file)
  if ok and type(mod) == "table" and type(mod.frame) == "function" then part.mod = mod else off(part, mod) end
end
local menu = require("menu")
local function tellMenu() menu.use(PARTS[1].mod, PARTS[2].mod) end
tellMenu()
keys.bind()

-- Switched off in its menu the mod does nothing at all. Once in a run it says so, the first time the player is then
-- seen getting into something: nothing else would ever say why nothing works.
local foot, looked, said = false, -1e9, false
local function offNote(now)
  if cfg.mod_on or C.rival then foot = false return end
  if said or now - looked < 1000 then return end
  looked = now
  local me = try("PLAYER::PLAYER_PED_ID")
  local car = me and try("PED::GET_VEHICLE_PED_IS_USING", me, false)
  if not car or car == 0 then foot = true return end
  if not foot then return end
  said = true
  local with = C.opener()
  C.note(TAG .. " is switched off" .. (with and ": " .. with .. " opens its menu" or ""))
end

local failed = false
local function frame()
  local now = vh.ticks()
  C.begin(now)
  menu.combo(now)
  if not C.paused then offNote(now) end
  for _, part in ipairs(PARTS) do
    if part.mod then
      local ok, err = pcall(part.mod.frame, now)
      if not ok then
        off(part, err)
        tellMenu()
      end
    end
  end
  if C.paused or C.shy or C.stage or C.menuYield then menu.shut() end
  C.menuYield = nil
  menu.draw()
  C.menuTold()
  C.drawNote(now)
  C.finish()
end

vh.on_frame(function()
  if failed then return end
  local ok, err = pcall(frame)
  if ok then return end
  failed = true
  for _, part in ipairs(PARTS) do if part.mod then pcall(part.mod.stop) end end
  pcall(menu.shut)
  pcall(C.menuTold, true)
  pcall(C.goodbye)
  C.stopped = true
  vh.log(TAG .. ": stopped after an error: " .. tostring(err))
  vh.notify(TAG .. " stopped after an error (see ViceHook.log). Save config.lua to start it again.")
end)

vh.on_unload(function()
  for _, part in ipairs(PARTS) do if part.mod then pcall(part.mod.stop) end end
  pcall(menu.shut)
  pcall(C.menuTold, true)
  pcall(C.goodbye)
  pcall(keys.free)
end)

-- What the mod is doing, for other mods and the offline tests: a copy, so nothing can change it from outside.
vh.exports.state = function()
  local D = PARTS[1].mod
  return {version = C.VERSION, bike = D and D.state(), menu = C.menuOpen, drew = C.drewLast == true,
    stopped = C.stopped, note = C.said and C.said.text, noteAt = C.said and C.said.at, aside = C.rival,
    camOwner = C.camOwner, camsBy = C.camsBy(), driftCam = C.driftCam, stage = C.stage, clutch = C.clutchIn}
end

vh.log(string.format("%s %s loaded: menu on %s", TAG, C.VERSION, C.opener() or "nothing"))
