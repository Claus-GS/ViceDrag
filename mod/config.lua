-- ViceDrag's settings. Change a value and save: in the running game the mod loads itself again.
-- What you change in the menu (F3, or R1 + D-pad left held) is kept beside this file in store.json and goes over the
-- value here, until you edit its line here again.
return {
  mod_on = true,             -- the whole mod
  key_menu = "F3",           -- the key that opens the menu ("" for none)
  pad_menu = "rb+left",      -- the pad buttons that open it, held together for half a second (rb is R1 / RB)

  -- The wheelie. Stand still, hold the brake and the throttle, then let the brake go: the car launches with its front
  -- up. Keep the bright dot in the green on the dial: throttle = up, brake = down (the save when it is going over), and
  -- the left stick trims it (back = up, forward = down).
  drag_difficulty = 4,       -- how hard it is to keep, 1 (holds itself on the throttle) to 10 (all yours)
  drag_angle = 14,           -- the angle at the middle of the dial (degrees nose up, 8 to 45). On a car whose
                             -- bumper would be in the road there it is less
  drag_steering = 1,         -- how much the car is helped round a bend with its front up (0 to 2)
  drag_flip = false,         -- true: too far back and the car goes over. false: the front only drops
  drag_bumper = true,        -- the back bumper stops on the road: the nose goes no higher than that, and a car
                             -- that sits low has its dial turned down to fit. Needs ViceHook 0.32 or newer
  drag_bumper_height = 0,    -- metres (-0.15 to 0.3): raise it if the bumper still goes into the road, lower it if the
                             -- car stops short of it
  drag_damage = true,        -- a hard hit on the bumper, or leaning on it, costs the car body health
  soft_set_down = true,      -- the front is set down after a wheelie, not dropped
  invert_stick = false,      -- the stick the other way round
  key_lean_back = "Z",       -- on the keyboard: lifts the front
  key_lean_forward = "T",    -- on the keyboard: drops the front

  -- The wheelie camera: low and from the side, from the launch until the front is down again
  drag_cam = true,
  drag_cam_angle = 30,       -- how far round to the side it looks from (degrees, -90 to 90; 0 straight behind, under 0
                             -- the car's left side)
  drag_cam_distance = 5.5,   -- metres from the car (3 to 12)
  drag_cam_height = 0.5,     -- metres up (0 to 3)
  cam_fit = true,            -- the distance and the height go with the car's size: further back and higher on a truck.
                             -- The two numbers above are for a normal car
  cam_walls = true,          -- the camera keeps out of walls, the ground, roofs and big things. Lamp posts and people
                             -- don't move it. Needs ViceHook 0.32 or newer

  -- What is shown
  balance_dial = true,       -- the round dial while the front is up
  wheelie_length = true,     -- when a wheelie is over, its length and your longest so far, under where the dial was
  dial_x = 0.68,             -- where the dial sits: its middle, 0 to 1 across the screen
  dial_y = 0.58,             -- and down it
  dial_scale = 1.0,          -- how big it is (0.5 to 2)
  dial_back = false,         -- true puts a dark disc behind the dial (easier to read over bright ground)

  -- Which cars. Names as in ViceHook.log, for example {"banshee", "ruiner"}
  skip_models = {},          -- these are left alone
  car_models = {},           -- cars the mod isn't sure of (no doors and two seats, on none of its lists)
  bike_models = {},          -- motorbikes it takes for a car
  quad_models = {},          -- quads it takes for a car
  unknown_models = true,     -- false: vehicles ViceHook's lists don't name are left alone

  -- For reports
  record = false,            -- true writes each run to draglog-<car>.csv in this folder
  debug = false,             -- true writes the car's motion to ViceHook.log ten times a second
}
