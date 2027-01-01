-- Every setting of the mod in one place: the values it starts with, what each may be, and which ones the menu keeps.
-- One table (settings.cfg) is shared by the whole mod. It is filled from three layers: the defaults here, then
-- config.lua, then what the player changed in the menu (store.json, "menu").
local M = {}

local TAG = "ViceDrag"
M.VERSION = "1.1.0"

M.DEFAULTS = {
  mod_on = true, key_menu = "F3", pad_menu = "rb+left",
  -- the wheelie
  drag_angle = 14, drag_difficulty = 4, drag_steering = 1.0, drag_flip = false, soft_set_down = true,
  drag_bumper = true, drag_bumper_height = 0, drag_damage = true,
  invert_stick = false, key_lean_back = "Z", key_lean_forward = "T",
  -- the wheelie camera
  drag_cam = true, drag_cam_angle = 30, drag_cam_distance = 5.5, drag_cam_height = 0.5,
  cam_fit = true, cam_walls = true,
  -- what is shown
  balance_dial = true, wheelie_length = true, dial_x = 0.68, dial_y = 0.58, dial_scale = 1.0, dial_back = false,
  -- which cars
  skip_models = {}, car_models = {}, bike_models = {}, quad_models = {}, unknown_models = true,
  -- for reports
  record = false, debug = false,
}

-- What each number may be. The menu's sliders use the same, so opening the menu never changes a value by itself.
M.RANGES = {
  drag_angle = {8, 45}, drag_difficulty = {1, 10}, drag_steering = {0, 2}, drag_cam_angle = {-90, 90},
  drag_cam_distance = {3, 12}, drag_cam_height = {0, 3}, drag_bumper_height = {-0.15, 0.3},
  dial_scale = {0.5, 2}, dial_x = {0.05, 0.95}, dial_y = {0.05, 0.95},
}
local WHOLE = {"drag_difficulty"}

-- What the menu changes and store.json keeps. Anything else in the store's "menu" is passed over.
M.MENU_KEYS = {}
for k in ([[mod_on drag_angle drag_difficulty drag_steering drag_flip drag_bumper drag_bumper_height drag_damage
  drag_cam drag_cam_angle drag_cam_distance
  drag_cam_height cam_fit cam_walls balance_dial wheelie_length]]):gmatch("%S+") do
  M.MENU_KEYS[k] = true
end

-- the buttons vh.pad() reads
M.SDL_BUTTON = {a = 0, b = 1, x = 2, y = 3, back = 4, start = 6, ls = 7, rs = 8, lb = 9, rb = 10, up = 11,
  down = 12, left = 13, right = 14}
M.PAD_READ = {a = true, b = true, x = true, y = true, lb = true, rb = true, ls = true, rs = true, up = true,
  down = true, left = true, right = true}
M.PAD_NAME = {a = "Cross", b = "Circle", x = "Square", y = "Triangle", lb = "L1", rb = "R1", up = "D-pad up",
  down = "D-pad down", left = "D-pad left", right = "D-pad right", start = "Options", back = "Share", ls = "L3",
  rs = "R3"}
-- (an Xbox pad's own words for them; which pad it is the plugin says: C.padKind)
M.XBOX_NAME = {a = "A", b = "B", x = "X", y = "Y", lb = "LB", rb = "RB", ls = "LS", rs = "RS"}

-- The difficulty, 1 (holds itself on the throttle) to 10 (all the driver's), and the two things under it: how much of
-- the balancing the mod does (%) and how lively the needle is.
local LEVELS = {{100, 0.3}, {70, 0.3}, {45, 0.3}, {35, 0.6}, {30, 1.0}, {20, 1.2}, {10, 1.5}, {5, 1.8}, {0, 2.1},
  {0, 2.5}}
M.LEVELS = LEVELS
M.LEVEL_NAME = {"holds itself on the throttle", "very easy", "easy", "fairly easy", "normal", "tricky", "hard",
  "very hard", "expert", "all yours, and lively"}

M.cfg = {}
local cfg = M.cfg
M.trouble = nil  -- (config.lua has a mistake: said on the screen once the mod can)

local function accept(k, v, from)
  local d = M.DEFAULTS[k]
  if d == nil then
    vh.log(TAG .. ": " .. from .. ": unknown setting " .. tostring(k) .. " (ignored)")
  elseif type(v) ~= type(d) then
    vh.log(TAG .. ": " .. from .. ": " .. k .. " should be a " .. type(d) .. " (ignored)")
  elseif v ~= v then
    vh.log(TAG .. ": " .. from .. ": " .. k .. " is not a number (ignored)")
  else
    local r = M.RANGES[k]
    if r then v = math.max(r[1], math.min(r[2], v)) end
    cfg[k] = v
    return true
  end
  return false
end

local function menuStore()
  local t = vh.store.get("menu", {})
  return type(t) == "table" and t or {}
end

-- The menu's buttons and the lean keys: a name that isn't one goes back to what the mod comes with. What the rest of
-- the mod reads is made here: menu_combo (nil: none), and keys, the lean keys as lists of names.
local function checkButtons()
  local combo, good = {}, true
  for b in cfg.pad_menu:gmatch("[^+%s]+") do
    combo[#combo + 1] = b
    good = good and M.PAD_READ[b] == true
  end
  if cfg.pad_menu ~= "" and not (good and #combo >= 2) then
    vh.log(TAG .. ": pad_menu \"" .. cfg.pad_menu .. "\" isn't two or more pad buttons with + between them " ..
      "(rb+left, ls+rs, ...): back to R1 + D-pad left")
    cfg.pad_menu, combo = M.DEFAULTS.pad_menu, {"rb", "left"}
  end
  cfg.menu_combo = cfg.pad_menu ~= "" and combo or nil
  cfg.keys = {}
  for _, k in ipairs({"key_lean_back", "key_lean_forward"}) do
    local names = {}
    for name in cfg[k]:gmatch("[^,%s]+") do
      if vh.key_down and pcall(vh.key_down, name) then names[#names + 1] = name:upper()
      else vh.log(TAG .. ": " .. k .. ": can't use key " .. name .. " (ignored)") end
    end
    cfg.keys[k] = names
  end
end

-- What config.lua says of each setting, as a text ("-" below: no line for it), and beside a value the menu keeps (T:
-- the store's "menu") what it said then: so a line edited later is told, and wins.
local lines = {}
local function lineText(v)
  local ty = type(v)
  if ty == "number" then return "n:" .. string.format("%.14g", v) end
  if ty == "boolean" or ty == "string" then return ty:sub(1, 1) .. ":" .. tostring(v) end
  return "?:" .. ty
end
local function noteLine(t, key)
  if type(t._file) ~= "table" then t._file = {} end
  t._file[key], t._version = lines[key] or "-", M.VERSION
end

-- The menu's values, over the file's. Of a setting whose line in config.lua was edited since the menu kept a value,
-- the menu's is let go, and the log and a note say so. Nothing is taken for an edit on the first run of a version: an
-- update's zip brings its own config.lua.
local function menuOver()
  local menu = menuStore()
  local fresh = type(menu._file) ~= "table" or menu._version ~= M.VERSION
  local was, wrote, won = fresh and {} or menu._file, false, {}
  for k in pairs(M.MENU_KEYS) do
    local v = menu[k]
    if v ~= nil then
      local line = lines[k] or "-"
      if was[k] == nil then
        was[k], wrote = line, true
      elseif was[k] ~= line then
        local function says(l) return l:sub(3) == "" and "nothing" or l:sub(3) end
        vh.log(string.format("%s: config.lua's %s was changed since the menu set it (it says %s now, %s then): the " ..
          "file's value is used, and the menu's (%s) is let go", TAG, k, says(line), says(was[k]), tostring(v)))
        menu[k], was[k], wrote, v = nil, nil, true, nil
        won[#won + 1] = k
      end
      if v ~= nil then accept(k, v, "menu") end
    end
  end
  if wrote then
    menu._file, menu._version = was, M.VERSION
    vh.store.set("menu", menu)
  end
  if #won > 0 then
    table.sort(won)
    M.trouble = M.trouble or TAG .. ": config.lua's new " .. table.concat(won, ", ", 1, math.min(#won, 3)) ..
      (#won > 3 and " and " .. (#won - 3) .. " more" or "") .. (#won > 1 and " are used" or " is used")
  end
end

function M.load()
  for k in pairs(cfg) do cfg[k] = nil end
  for k, v in pairs(M.DEFAULTS) do cfg[k] = v end
  lines = {}
  local text = vh.read_file("config.lua")
  if text then
    local chunk, err = load(text, "=config.lua", "t", {math = math})
    local ok, t = false, err
    if chunk then ok, t = pcall(chunk) end
    if ok and type(t) == "table" then
      for k, v in pairs(t) do
        accept(k, v, "config.lua")
        lines[k] = lineText(v)
      end
    else
      M.trouble = TAG .. ": config.lua has a mistake, using the defaults"
      vh.log(TAG .. ": config.lua: " .. tostring(t))
    end
  end
  menuOver()
  for _, k in ipairs(WHOLE) do cfg[k] = math.floor(cfg[k] + 0.5) end
  checkButtons()
end

-- A setting changed in the menu: in force at once, and kept. Says whether it changed anything.
function M.keep(k, value)
  if cfg[k] == value then return false end
  cfg[k] = value
  local t = menuStore()
  t[k] = value
  noteLine(t, k)
  vh.store.set("menu", t)
  return true
end

-- The settings as they are, to be put back (closing the menu with the pad's buttons moves the row under the cursor)
function M.snapshot()
  local c, menu = {}, {}
  for k, v in pairs(cfg) do if type(v) ~= "table" then c[k] = v end end
  for k, v in pairs(menuStore()) do menu[k] = v end
  if type(menu._file) == "table" then
    local file = {}
    for k, v in pairs(menu._file) do file[k] = v end
    menu._file = file
  end
  return {cfg = c, menu = menu}
end
function M.restore(was)
  local moved = false
  for k, v in pairs(was.cfg) do
    if cfg[k] ~= v then cfg[k], moved = v, true end
  end
  if moved then vh.store.set("menu", was.menu) end
  return moved
end
function M.reset()
  vh.store.delete("menu")
  M.load()
end

M.load()
return M
