-- Beside other mods, in the menu, and with settings that make no sense.
local H = dofile("tests/support/bikesim.lua")
local PLUGIN = '{"version":1,"build":"1.0.0","chase":true,"rule":true,"looks":true,"brief":true,"glides":true}'
local function sim(t, opts)
  opts = opts or {}
  opts.config, opts.pluginJson = opts.config or H.with(t or {}), PLUGIN
  local w = H.sim(opts)
  fake.pad_state = {lx = 0, ly = 0}
  w.step(30, 0, 0)
  function w.cams()
    local n = 0
    for _, e in ipairs(fake.emitted) do if e.name == "vicedrag:chase" and e.json:find('"on":1') then n = n + 1 end end
    return n
  end
  return w
end
local function state() return fake.mod_vh.exports.state() end
local function launch(w)
  w.step(40, 1, 1)
  w.step(120, 1, 0)
end

test("ViceUnleashed there too: this mod pushes nothing, places no camera and says why", function()
  for _, how in ipairs({"imports", "event"}) do
    fake.reset()
    if how == "imports" then fake.imports["viceunleashed"] = {state = function() end} end
    local w = sim()
    if how == "event" then fake.event("viceunleashed:hello", "{}") end
    w.step(300, 0, 0)
    eq(state().aside, "ViceUnleashed", how)
    launch(w)
    eq(w.st.turnPushes, 0, how)
    eq(w.cams(), 0, how)
    ok(w.logged("ViceUnleashed is installed too"), "said in the log")
  end
end)

test("ViceUnleashed heard in the middle of a wheelie: let go at once", function()
  local w = sim()
  launch(w)
  ok(w.st.turnPushes > 0 and w.cams() > 0, "up")
  fake.event("viceunleashed:hello", "{}")
  w.step(2, 1, 0)
  local pushes, cams = w.st.turnPushes, w.cams()
  w.step(60, 1, 0)
  eq(w.st.turnPushes, pushes)
  eq(w.cams(), cams)
end)

test("ViceShift there too: the wheelies work, the wheelie camera rests", function()
  fake.imports["vice-shift"] = {}
  local w = sim()
  launch(w)
  ok(w.st.turnPushes > 0 and state().bike.wheelie, "up")
  eq(w.cams(), 0)
  eq(state().camOwner, "ViceShift")
  fake.pad_state = {}
  w.step(400, 0, 1)
  fake.press("F3")
  w.step(3, 0, 0)
  ok(w.label("Wheelie camera: Resting"), table.concat(w.rows(), " | "))
end)

test("ViceWheelie there too: nothing changes", function()
  fake.imports["vice-wheelie"] = {}
  local w = sim()
  launch(w)
  ok(w.st.turnPushes > 0 and w.cams() > 0)
  eq(state().aside, nil)
end)

test("no plugin: the wheelies work, and the log says what is missing", function()
  local w = sim(nil, {plugin = false})
  launch(w)
  ok(w.st.turnPushes > 0 and state().bike.wheelie, "up")
  w.step(60 * 40, 0, 0)
  ok(w.logged("ViceDrag.asi didn't answer"))
end)

test("the menu: F3 and R1 + D-pad left, every page, and a slider that is kept", function()
  local w = sim()
  fake.press("F3")
  w.step(3, 0, 0)
  ok(w.menuUp(), "F3 opens it")
  for _, r in ipairs({"Difficulty", "Wheelie angle", "Wheelie steering", "Bumper and flip", "Wheelie camera",
      "Balance dial", "Wheelie length", "Options"}) do ok(w.label(r), "row " .. r .. ": " .. table.concat(w.rows(), " | ")) end
  w.key("DOWN")
  w.key("RIGHT")
  ok(w.label("Wheelie angle: 15\u{B0}"), "a step: " .. table.concat(w.rows(), " | "))
  ok(w.go("Wheelie camera") and w.label("Distance: 5.5 m"), "the camera's page: " .. table.concat(w.rows(), " | "))
  ok(w.go("Bumper and flip") and w.label("Bumper height: 0 m") and w.label("Flip over when too far back"),
    "the bumper's page: " .. table.concat(w.rows(), " | "))
  ok(w.go("Options") and w.label("Reset all settings"), "the options")
  w.click("Reset all settings")
  w.click("Sure? Press again")
  w.home()
  ok(w.label("Wheelie angle: 14\u{B0}"), "reset: " .. table.concat(w.rows(), " | "))
  fake.press("F3")
  w.step(3, 0, 0)
  ok(not w.menuUp(), "and shuts it")
  fake.pad_state = {rb = true, left = true}
  w.step(40, 0, 0)
  fake.pad_state = {}
  w.step(3, 0, 0)
  ok(w.menuUp(), "the pad opens it")
end)

test("switched off in the menu: nothing is pushed; on again it works", function()
  local w = sim({mod_on = false})
  launch(w)
  eq(w.st.turnPushes, 0)
  eq(w.cams(), 0)
  w.step(400, 0, 1)
  fake.press("F3")
  w.step(3, 0, 0)
  ok(w.go("Options"), "the way back on")
  w.click("ViceDrag")
  fake.press("F3")
  w.step(3, 0, 0)
  launch(w)
  ok(w.st.turnPushes > 0)
end)

test("a config.lua that can't be read or says nonsense: the mod runs on what it knows", function()
  for name, text in pairs({broken = "return {", empty = "return {}", no_table = "return 5",
      nonsense = 'return {drag_angle = "high", drag_difficulty = 99, drag_steering = 0/0, dial_x = {}, key_menu = 7,' ..
        ' pad_menu = "nothing", skip_models = "banshee", drag_cam = "yes"}'}) do
    fake.reset()
    local w = sim(nil, {config = text})
    launch(w)
    ok(w.st.turnPushes > 0 and not state().stopped, name)
  end
end)

test("a native the pushes need is gone: no error, and the car is the game's", function()
  local w = sim()
  fake.natives["ENTITY::APPLY_FORCE_TO_ENTITY"] = function() error("not on this build") end
  launch(w)
  w.step(300, 1, 0)
  ok(not state().stopped)
end)

test("out of the car in the middle of a wheelie, the pause menu, the phone: nothing goes on", function()
  local w = sim()
  launch(w)
  fake.enter(nil)
  w.step(3, 1, 0)
  local n, c = w.st.turnPushes, w.cams()
  w.step(60, 1, 0)
  eq(w.st.turnPushes, n)
  eq(w.cams(), c)
end)

local function last(name)
  local m
  for _, e in ipairs(fake.emitted) do if e.name == name then m = e.json end end
  return m or ""
end
local function count(name)
  local n = 0
  for _, e in ipairs(fake.emitted) do if e.name == name then n = n + 1 end end
  return n
end
-- the mod with the gears, once a second as W runs
local function gears(cams, clutch)
  fake.event("vicemods:gears", string.format('{"by":"vice-shift","cams":%s,"clutch":%s}', cams, clutch or false))
end

test("the others are told of the launch, the wheelie and the wheelie camera's settings", function()
  local w = sim({drag_cam_angle = 45})
  local m = last("vicemods:drag")
  ok(m:find('"drag":""', 1, true) and m:find('"set":false', 1, true) and m:find('"by":"vicedrag"', 1, true), m)
  ok(m:find('"angle":45', 1, true) and m:find('"distance":5.5', 1, true) and m:find('"cam":true', 1, true), m)
  local n = count("vicemods:drag")
  w.step(300, 0, 0)
  n = count("vicemods:drag") - n
  ok(n >= 4 and n <= 6, "once a second: " .. n .. " in five")
  w.step(40, 1, 1)
  ok(last("vicemods:drag"):find('"set":true', 1, true), "on both pedals")
  w.step(1, 1, 0)
  ok(last("vicemods:drag"):find('"drag":"run"', 1, true), "launched, said in the same frame")
  w.step(80, 1, 0)
  ok(last("vicemods:drag"):find('"up":true', 1, true), "up")
  local after
  for _ = 1, 400 do w.step(1, 0, 0) after = after or last("vicemods:drag"):find('"drag":"after"', 1, true) end
  ok(after and last("vicemods:drag"):find('"drag":""', 1, true), "down, and over")
end)

test("another mod places the wheelie camera: this one doesn't, until that mod is silent for five seconds", function()
  fake.imports["vice-shift"] = {}
  local w = sim()
  gears(true)
  w.step(5, 0, 0)
  eq(state().camsBy, "vice-shift")
  w.step(40, 1, 1)
  for _ = 1, 4 do gears(true) w.step(60, 1, 0) end
  eq(w.cams(), 0)
  ok(state().bike.wheelie and w.st.turnPushes > 0, "up")
  fake.reset()
  w = sim()
  gears(true)
  w.step(200, 0, 0)
  eq(state().camsBy, "vice-shift", "still, after three")
  w.step(200, 0, 0)
  eq(state().camsBy, nil, "silent for six")
  launch(w)
  ok(w.cams() > 0, "its own again")
end)

test("the other mod's camera comes in the middle of a wheelie: this one lets go at once", function()
  local w = sim()
  launch(w)
  ok(w.cams() > 0)
  gears(true)
  w.step(2, 1, 0)
  ok(last("vicedrag:chase"):find('"on":0', 1, true), last("vicedrag:chase"))
end)

test("cams false: an older ViceShift's rule stays, alone this mod's own camera", function()
  local w = sim()
  gears(false)
  launch(w)
  ok(w.cams() > 0)
  fake.reset()
  fake.imports["vice-shift"] = {}
  w = sim()
  gears(false)
  launch(w)
  eq(w.cams(), 0)
end)

test("a launch off the other mod's clutch", function()
  local w = sim()
  local power = w.st.accel
  w.st.accel = 0
  gears(true, true)
  w.step(40, 1, 0)
  eq(state().bike.drag, "armed")
  gears(true, false)
  w.st.accel = power
  w.step(90, 1, 0)
  ok(state().bike.wheelie, "up")
end)

test("a rally stage: no launch and no menu; after it both", function()
  local w = sim()
  fake.press("F3")
  w.step(3, 0, 0)
  ok(w.menuUp())
  fake.event("vicerally:state", '{"state":"countdown"}')
  w.step(3, 0, 0)
  ok(not w.menuUp(), "shut as the stage comes")
  fake.press("F3")
  w.step(3, 0, 0)
  ok(not w.menuUp(), "and stays shut")
  launch(w)
  eq(w.st.turnPushes, 0)
  ok(last("vicemods:drag"):find('"set":false', 1, true))
  for _, s in ipairs({"travel", "done", "idle"}) do
    fake.event("vicerally:state", '{"state":"run"}')
    w.step(1, 0, 1)
    ok(state().stage)
    fake.event("vicerally:state", '{"state":"' .. s .. '"}')
    w.step(1, 0, 1)
    ok(not state().stage, s)
  end
  w.step(500, 0, 1)
  launch(w)
  ok(w.st.turnPushes > 0)
end)

test("a stage that starts in the middle of a wheelie ends it", function()
  local w = sim()
  launch(w)
  fake.event("vicerally:state", '{"state":"countdown"}')
  w.step(2, 1, 0)
  local n = w.st.turnPushes
  w.step(60, 1, 0)
  eq(w.st.turnPushes, n)
  ok(last("vicemods:drag"):find('"drag":""', 1, true))
  ok(last("vicedrag:chase"):find('"on":0', 1, true))
end)

test("one menu at a time: another Vice mod's opens and this one shuts, and it doesn't open over it", function()
  for _, by in ipairs({"vice-shift", "vice-rally", "vice-wheelie", "vice-manual"}) do
    fake.reset()
    local w = sim()
    fake.press("F3")
    w.step(3, 0, 0)
    ok(w.menuUp())
    fake.event("menu_opened", '{"by":"' .. by .. '"}')
    w.step(3, 0, 0)
    ok(not w.menuUp(), by)
    ok(last("menu_closed"):find("vicedrag", 1, true), "and says so")
    fake.press("F3")
    w.step(3, 0, 0)
    ok(not w.menuUp(), "not over an older " .. by .. "'s, which stays open")
    fake.event("menu_closed", '{"by":"' .. by .. '"}')
    w.step(1, 0, 0)
    fake.press("F3")
    w.step(3, 0, 0)
    ok(w.menuUp(), "after it")
  end
end)

test("the buttons the others' plugins keep from the game: the open menu's, and the arrow once R1 is held", function()
  local w = sim()
  local function said(k) return tonumber(last("vicedrag:state"):match('"' .. k .. '":(%d+)')) end
  local LEFT, R1 = 1 << 13, 1 << 10
  eq(said("hide"), 0)
  eq(said("wait"), LEFT)
  eq(said("with"), R1)
  fake.pad_state = {rb = true}
  w.step(1, 0, 0)
  eq(said("hide"), LEFT, "R1 held")
  fake.pad_state = {rb = true, left = true}
  w.step(5, 0, 0)
  fake.pad_state = {left = true}
  w.step(5, 0, 0)
  eq(said("hide"), LEFT, "kept until the arrow is let go")
  fake.pad_state = {}
  w.step(1, 0, 0)
  eq(said("hide"), 0)
  fake.pad_state = {left = true}
  w.step(2, 0, 0)
  eq(said("wait"), 0, "the arrow first: the game's")
  fake.pad_state = {left = true, rb = true}
  w.step(2, 0, 0)
  eq(said("hide"), 0, "and it stays the game's")
  fake.pad_state = {}
  w.step(60, 0, 0)  -- (the game's hold menu is off the screen)
  fake.press("F3")
  w.step(3, 0, 0)
  eq(said("hide") & (LEFT | 1 | 2), LEFT | 1 | 2, "the open menu's")
  local n = count("vicedrag:state")
  w.step(60, 0, 0)
  n = count("vicedrag:state") - n
  ok(n >= 4 and n <= 6, "five times a second: " .. n)
end)

test("beside ViceUnleashed nothing is said to the others", function()
  fake.imports["viceunleashed"] = {}
  local w = sim()
  w.step(200, 0, 0)
  local a, b = count("vicemods:drag"), count("vicedrag:state")
  w.step(300, 0, 0)
  eq(count("vicemods:drag"), a)
  eq(count("vicedrag:state"), b)
end)

test("ViceDriftCam's drift camera or in-car view on: this mod's camera rests, and shows once it is off", function()
  for name, words in pairs({chase = {'{"on":1}', '{"on":0}'}, neck = {'{"in":1,"look":0}', '{"in":0,"look":0}'}}) do
    fake.reset()
    local w = sim()
    w.each = nil
    local on = true
    local function run(n, gas, brake)
      for _ = 1, n do
        if on then fake.event("vicedriftcam:" .. name, words[1]) end
        w.step(1, gas, brake)
      end
    end
    run(40, 1, 1)
    run(90, 1, 0)
    ok(state().bike.wheelie and w.st.turnPushes > 0, "the wheelie works: " .. name)
    eq(w.cams(), 0, name)
    on = false
    fake.event("vicedriftcam:" .. name, words[2])
    run(20, 0.6, 0)
    eq(w.cams(), 0, "a third of a second after, still resting")
    run(40, 0.6, 0)
    ok(w.cams() > 0 or not state().bike.drag, "off: this one shows")
    on = true
    run(3, 0.6, 0)
    ok(last("vicedrag:chase"):find('"on":0', 1, true), "on again: this one is off at once")
  end
end)

test("ViceDriftCam there with the game's own camera on: this mod's camera shows", function()
  local w = sim()
  fake.event("vicedriftcam:state", '{"hide":0,"up":1}')
  fake.event("vicedriftcam:chase", '{"on":0}')
  launch(w)
  ok(w.cams() > 0)
end)

test("beside ViceManual: its clutch launches, and this mod's own camera shows", function()
  local w = sim()
  local power = w.st.accel
  local function manual(clutch) fake.event("vicemods:gears", '{"by":"vice-manual","cams":false,"clutch":' .. clutch .. '}') end
  w.st.accel = 0
  manual("true")
  w.step(40, 1, 0)
  eq(state().bike.drag, "armed")
  manual("false")
  w.st.accel = power
  w.step(90, 1, 0)
  ok(state().bike.wheelie and w.cams() > 0, "up, with the camera")
end)

test("a mod whose menu shuts for another's: this one opens over it", function()
  fake.imports["vice-shift"] = {state = function() return {version = "1.8.0"} end}
  local w = sim()
  fake.event("menu_opened", '{"by":"vice-shift"}')
  w.step(3, 0, 0)
  fake.press("F3")
  w.step(3, 0, 0)
  ok(w.menuUp())
  fake.event("menu_opened", '{"by":"ViceMenu"}')
  fake.event("menu_closed", '{"by":"vice-shift"}')
  w.step(1, 0, 0)
  fake.press("F3")
  w.step(3, 0, 0)
  fake.press("F3")
  w.step(3, 0, 0)
  ok(not w.menuUp(), "not over ViceMenu's")
end)

test("ViceDriftCam's menu, which says nothing: this one shuts for it and stays shut until it has gone", function()
  local w = sim()
  local function cam(hide) fake.event("vicedriftcam:state", '{"hide":' .. hide .. ',"up":1}') end
  local ALL = 1 << 11 | 1 << 12 | 1 << 13 | 1 << 14 | 3
  local function press() fake.press("F3") w.step(3, 0, 0) end
  cam(1 << 11)
  press()
  ok(w.menuUp(), "one button kept from the game is no menu")
  cam(ALL)
  w.step(3, 0, 0)
  ok(not w.menuUp(), "shut")
  press()
  ok(not w.menuUp(), "not over it")
  fake.event("menu_closed", '{"by":"vice-shift"}')
  w.step(1, 0, 0)
  press()
  ok(not w.menuUp(), "another mod's closed: ViceDriftCam's is still there")
  cam(0)
  w.step(1, 0, 0)
  press()
  ok(w.menuUp(), "gone")
  press()
  cam(ALL)
  w.step(100, 0, 0)
  press()
  ok(w.menuUp(), "or silent for more than a second")
end)
