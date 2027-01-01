-- The menu. One short first page with all there is to a drag wheelie, the wheelie camera's page and the options.
-- Worked with the arrows, the D-pad or the mouse; Escape or Circle goes back a page. The line at the foot says what the
-- row under the cursor does. What is set once and left (positions, the keys) is in config.lua only. panel.lua draws it.
local C = require("core")
local SET = require("settings")
local keys = require("keys")
local panel = require("panel")
local cfg, HAS = SET.cfg, C.HAS
local TAG = C.TAG

local M = {}
local D, V  -- the wheelies (drag.lua) and their camera (camera.lua): given by main.lua, nil if one failed

local DIM, GOOD, WARN, BAD, SUN = 0xE8BFD4FF, 0x7DF5B0FF, 0xFFB000FF, 0xFF6B5BFF, 0xFFD45AFF

local PAGES = {}        -- every page by its name (below)
local page = nil        -- the page shown (nil: the first one)
local closing = false   -- a row asked for the menu to close
local from = {}         -- the row each page was opened from

-- ---- the rows ------------------------------------------------------------------------------------------------------

local STEP = {drag_bumper_height = 0.01,
  drag_angle = 1, drag_difficulty = 1, drag_cam_angle = 5, drag_cam_distance = 0.25, drag_cam_height = 0.1}
local UNIT = {drag_bumper_height = " m",
  drag_angle = "\u{B0}", drag_cam_angle = "\u{B0}", drag_cam_distance = " m", drag_cam_height = " m"}

local function clamp(x, a, b) if x < a then return a elseif x > b then return b end return x end
local function number(v)
  if math.type(v) == "integer" then return tostring(v) end
  local t = string.format("%.2f", v):gsub("0+$", ""):gsub("%.$", "")
  return t == "-0" and "0" or t
end

local row = {}

-- Words that no cursor stands on; VALUE at their right
function row.label(text, color, value) panel.row({kind = "label", text = text, color = color, value = value}) end
-- Something that is done at once, but it asks once more first: WARNING is what is lost
function row.sure(id, text, tip, warning)
  local r = {kind = "action", text = text, tip = tip}
  local done = panel.sure(id, (panel.row(r)))
  if panel.asks(id) and r.i == panel.hot then r.text, r.tip = "Sure? Press again", warning end
  return done
end
-- A setting's switch, kept as it changes. True if it was changed.
function row.switch(key, text, tip)
  local r = {kind = "switch", text = text, tip = tip, on = cfg[key]}
  if panel.row(r) then r.on = not r.on end
  return SET.keep(key, r.on)
end
-- A slider over any value, from LOW to HIGH in steps; it stops at both ends
function row.slide(text, v, low, high, step, tip, unit)
  local r = {kind = "slider", text = text, tip = tip}
  local _, way = panel.row(r)
  if way ~= 0 then
    v = clamp(low + math.floor((v - low) / step + 0.5 + way) * step, low, high)
    if math.type(step) == "integer" then v = math.floor(v + 0.5)
    else v = tonumber(string.format("%.4f", v)) + 0.0 end
  end
  r.value, r.part = number(v) .. (unit or ""), (v - low) / (high - low)
  return v, way ~= 0
end
-- A setting's, over its whole range. A value is only kept when the player moved it, never because the menu was opened.
function row.slider(key, text, tip)
  local r = SET.RANGES[key]
  local got, moved = row.slide(text, cfg[key], r[1], r[2], STEP[key], tip, UNIT[key])
  if moved then SET.keep(key, got) end
end
-- The same for a share, in percent
function row.percent(key, text, tip)
  local r = SET.RANGES[key]
  local got, moved = row.slide(text, math.floor(cfg[key] * 100 + 0.5), r[1] * 100, r[2] * 100, 5, tip, " %")
  if moved then SET.keep(key, got / 100) end
end
-- Into a page, the cursor on its top row. VALUE: how that part stands
function row.page(name, text, tip, value)
  if panel.row({kind = "page", text = text, tip = tip, value = value}) then M.go(name) end
end

-- ---- the pages -----------------------------------------------------------------------------------------------------

local OFF = "Everything is off: the game as it comes"

-- One line at the top: what is wrong if anything is, else what to do next
local function status()
  if not cfg.mod_on then return OFF, SUN end
  if C.rival then return "Off: " .. C.rival .. " has this built in", BAD end
  if not D then return "Stopped after an error: see ViceHook.log", BAD end
  local _, car, driving = C.seat()
  if not (car and driving) then return "Get in a car and hold brake + throttle", DIM end
  local v = C.vehicle(car, C.me)
  local name = v.name or "This car"
  if v.skip then return name .. ": left alone (config.lua)", DIM end
  if v.kind ~= "car" then return "Not a car: left alone", DIM end
  if not v.sure then return name .. ": car or bike? Left alone", WARN end
  if D.S.noRot then return "The game takes the pushes wrongly: see the log", BAD end
  local st = D.state()
  if st.drag == "armed" then return name .. ": let the brake go", SUN end
  return name .. ": brake + throttle, then let the brake go", GOOD
end

local function cameraStands() return V and V.why() and "Resting" or cfg.drag_cam and "On" or "Off" end

PAGES.camera = {title = "Wheelie camera", draw = function()
  row.switch("drag_cam", "Wheelie camera", "Low and from the side while the front is up")
  if not cfg.drag_cam then return end
  local why = V and V.why()
  if not V then row.label("Stopped after an error: see ViceHook.log", BAD)
  elseif why then row.label("Resting: " .. why, WARN) end
  row.slider("drag_cam_distance", "Distance", "How far from the car the camera sits")
  row.slider("drag_cam_height", "Height", "How high above the car the camera sits")
  row.slider("drag_cam_angle", "Angle", "0: straight behind. Minus: the car's left side")
  row.switch("cam_fit", "Fit to vehicle", "Further back and higher on a truck. The sliders are for a normal car")
  local tip, info = "The camera stays out of walls, roofs and the ground", C.pluginInfo
  if cfg.cam_walls and C.plugin == true and info.walls == nil then
    tip = "Start the game again for this: an older ViceDrag.asi is loaded"
  elseif cfg.cam_walls and C.plugin == true and info.walls == false then
    tip = "Needs ViceHook 0.32 or newer"
  end
  row.switch("cam_walls", "Avoid walls", tip)
end}

PAGES.bumper = {title = "Bumper and flip", draw = function()
  row.switch("drag_flip", "Flip over when too far back", "Off: the front only drops, the car never flips")
  row.switch("drag_bumper", "Bumper hits the road", "The nose stops where the bumper touches")
  if not cfg.drag_bumper then return end
  row.switch("drag_damage", "Bumper damage", "A hard hit or a long scrape hurts the car's body")
  row.slider("drag_bumper_height", "Bumper height", "Still in the road: up. Stops too early: down")
end}

PAGES.options = {title = "Options", draw = function()
  if row.switch("mod_on", TAG, "The whole mod, on or off") then
    C.note(cfg.mod_on and TAG .. " ON" or TAG .. " OFF: the game as it comes")
  end
  if not cfg.mod_on then return end
  if row.sure("all", "Reset all settings", "Every setting back to the config file's value",
     "What you set in this menu will be lost") then
    SET.reset()
    if D then D.reset() end
    keys.bind()
    C.note(TAG .. ": every setting is back at its default")
  end
end}

local FIRST = {title = TAG, status = status, draw = function()
  if not cfg.mod_on then return row.page("options", "Options", "Turn the mod back on here", "Mod is off") end
  row.slider("drag_difficulty", "Difficulty", "Now: " .. SET.LEVEL_NAME[cfg.drag_difficulty])
  row.slider("drag_angle", "Wheelie angle", "How high the nose rides, as far as the bumper lets it")
  row.percent("drag_steering", "Wheelie steering", "How well you turn with the front up. 0: as in the game")
  row.page("bumper", "Bumper and flip", "The bumper on the road, damage, flipping over")
  row.page("camera", "Wheelie camera", "Low and from the side while the front is up", cameraStands())
  row.switch("balance_dial", "Balance dial", "The round dial while the front is up")
  row.switch("wheelie_length", "Wheelie length", "Its metres and your best, as a wheelie ends")
  row.page("options", "Options", "Mod on or off, reset")
end, foot = function()
  -- (on the keyboard: what its two lean keys do, in the place of the angle's line)
  local says = D and D.S.keys and panel.hot == 1 and D.keysSay()
  if says then return says end
end}

-- ---- the window ----------------------------------------------------------------------------------------------------

-- To another page, the cursor on its top row
function M.go(name)
  if not PAGES[name] or name == page then return end
  from[name] = panel.hot
  page = name
  panel.to(1)
end
local function back()
  local was = page
  if not was then closing = true return end
  page = nil
  panel.to(from[was] or 1)
end

-- Are the menu's own buttons being pressed (all but its arrow)? Then the arrow moves nothing in it.
local ARROW = {up = true, down = true, left = true, right = true}
local function combing()
  local pad, combo = C.pad(), cfg.menu_combo
  if not (pad and combo) then return false end
  local arrow = false
  for _, b in ipairs(combo) do
    if ARROW[b] then arrow = true elseif pad[b] ~= true then return false end
  end
  return arrow
end

function M.draw()
  if not C.menuOpen then return end
  if page and page ~= "options" and not cfg.mod_on then page = nil panel.to(1) end
  local function how()
    local p = page and PAGES[page] or FIRST
    local says, color
    if p.status then says, color = p.status() end
    return {title = p.title, status = says, status_color = color, home = page == nil, mute = combing()}
  end
  panel.begin(how())
  if panel.wantsBack() then
    back()
    if closing then return M.shut() end
    panel.again(how())
  end
  for _ = 1, 3 do  -- (a row that leads to another page: that one is drawn in the same frame)
    local was = page
    local p = was and PAGES[was] or FIRST
    p.draw()
    if closing then return M.shut() end
    if page == was then break end
    panel.again(how())
  end
  C.drew = true
  local p = page and PAGES[page] or FIRST
  panel.finish(p.foot and p.foot() or nil)
end

-- ---- opening and closing -------------------------------------------------------------------------------------------

local CAN = HAS.draw and vh.has("draw.text") and vh.has("draw.poly") and vh.has("key_pressed")

function M.shut()
  if not C.menuOpen then return end
  C.menuOpen, closing, page = false, false, nil
end

function M.toggle()
  if not CAN then return vh.notify(TAG .. ": this ViceHook can't draw its menu (needs 0.24 or newer)") end
  if C.menuOpen then return M.shut() end
  if C.paused or C.shy or C.stage or C.otherMenu then return end  -- (not over the game's or another mod's menu)
  C.menuOpen, closing, page, from = true, false, nil, {}
  panel.open()
  panel.to(1)
end

-- From the pad: pad_menu's buttons held together for half a second open it, and close it again, once for each hold.
-- Closing it so, the combo's arrow works the open menu as well and moves the row under the cursor. So the settings are
-- noted as the first of the combo's buttons that work the menu goes down, before the menu sees it, and put back when
-- the combo closes the menu.
local HOLD_MS = 500
local WORKS = {up = true, down = true, left = true, right = true, a = true, b = true}
local since, done, kept
function M.combo(now)
  local combo = cfg.menu_combo
  local pad = combo and not C.paused and C.pad() or nil
  local all, works = pad ~= nil, false
  if pad then
    for _, b in ipairs(combo) do
      all = all and pad[b] == true
      works = works or (pad[b] == true and WORKS[b] == true)
    end
  end
  if not (works or all) then kept = nil
  elseif C.menuOpen and not kept and not done then kept = SET.snapshot() end
  if not all then
    since, done = nil, false
    return
  end
  -- (with the phone out the arrows are the phone's; beside a mod that has all this built in the buttons are its own)
  if not C.menuOpen and (C.rival or C.phoneOpen()) then since, done = nil, true return end
  since = since or now
  if done or now - since < HOLD_MS then return end
  done = true
  local was = C.menuOpen and kept
  M.toggle()
  if was and SET.restore(was) then SET.check() end
  kept = nil
end

function M.use(drag, camera) D, V = drag, camera end

keys.on("key_menu", "menu", M.toggle)
keys.pad("pad_menu", "menu")

return M
