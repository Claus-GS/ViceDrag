# ViceDrag

Launch a car, get its front wheels in the air and keep them there. It's for GTA VI story mode on PC and runs on
[ViceHook](https://github.com/0x000NULL/vicehook).

These are the drag wheelies from ViceUnleashed as a mod of their own, for people who only want those. **Already have
ViceUnleashed? Then you don't need this one.** They're built in there, under Cars > Drag racing, and ViceDrag stays off
while ViceUnleashed is installed.

## What you need

- **GTA VI**, PC build 1.0.2.1.
- **[ViceHook](https://github.com/0x000NULL/vicehook/releases)** 0.24.0 or newer (0.32 for Avoid walls), with `ViceLua.asi` (its `install.bat`
  puts that in) or ViceMenu.
- A controller or a keyboard.
- **SDL3, if you play with a PlayStation controller under VODKA. This is required.**
  1. In VODKA's launcher, install **SDL3** under *System > Runtimes*.
  2. Set *Controls > Controller > PlayStation controller input* to **SDL**.
  3. Start the game again.

Everything else is in the zip.

## Install

Close the game first. From a command prompt in ViceHook's folder:

```
install.bat -Mod path\to\ViceDrag-1.2.0.zip
```

By hand: copy `asi\ViceDrag.asi` into the mods folder (the one with `ViceHook.dll`), and the folder `scripts\vicedrag` into
that folder's `scripts`.

To take it out: `install.bat -RemoveMod vicedrag`, or delete those two.

## How to do it

1. Stand still in a car.
2. Hold the brake and the throttle together for about half a second.
3. Let the brake go and stay on the throttle. The front comes up.
4. Keep the bright dot in the green on the dial.

| | Controller | Keyboard |
|---|---|---|
| Front up | Throttle, left stick back | W, Z |
| Front down | Brake, left stick forward | S, T |
| Steer | Left stick left and right | A, D |
| Menu | R1 + D-pad left, held half a second (RB on Xbox) | F3 |

Let the throttle go and the front comes down. Then you see how many metres you got and your best so far.

It works in any car, not on bikes or quads. Cars with front-wheel drive have a hard time: their driven wheels are in the
air.

## The menu

- **Difficulty**, 1 to 10. At 1 it nearly holds itself. Start low.
- **Wheelie angle**: how high the nose rides. A car whose bumper would be in the road rides lower.
- **Wheelie steering**: how well the car turns with its front up.
- **Flip over when too far back**: off when you install it. On, the car can go right over.
- **The bumper**: nothing to set. The mod finds the lowest point at the back of the car as you hold both pedals, and the
  nose goes no higher than where that point meets the road. A hard hit or a long scrape costs body health.
- **Wheelie bars**: a car that has them rolls on their little wheel. Nothing to set: the mod finds them as you hold both
  pedals, and the nose rides low on them.
- **Wheelie camera**: on or off, distance, height and angle. **Fit to vehicle** sits it further back and higher on a
  truck, and **Avoid walls** keeps it out of walls, roofs and the ground.
- **Balance dial** and **Wheelie length**: what is shown on the screen.

The keys, the dial's place and a few more things are in `config.lua`. Save it and the mod loads itself again.

## With other mods

- **ViceUnleashed**: ViceDrag does nothing beside it and tells you so.
- **ViceShift**: the wheelies work. From version 1.8.0 ViceShift places the wheelie camera too, with your settings from
  this menu, and letting its clutch go launches the car as well. With an older one the wheelie camera stays off, because
  ViceShift has a car camera of its own.
- **ViceDriftCam**: works beside it. While its drift camera or its in-car view is on you keep that view. Switch to the
  game's own camera there (F11, or D-pad up held) and the wheelie camera shows.
- **ViceWheelie**: works beside it. That one is for bikes, this one is for cars.

## If something is wrong

- **Nothing happens at the launch:** the car has to stand still, and both pedals have to be down for about half a second. The top line of
  the menu says what the mod is waiting for.
- **No wheelie camera:** `ViceDrag.asi` is missing from the mods folder, or the game isn't build 1.0.2.1. The wheelies work
  without it.
- **F3 or R1 + D-pad left opens something else too:** change `key_menu` or `pad_menu` in `config.lua`.
- Anything else: look for the lines with `ViceDrag` in `ViceHook.log`.

Version 1.2.0 passes its tests outside the game. Its new bumper has been driven in the game as part of ViceUnleashed, which
has the same code; this separate mod hasn't yet.

ViceDrag is MIT licensed (`LICENSE`). Fonts and other people's work: `NOTICE.md`. It is a fan-made mod, not made or
endorsed by Rockstar Games or Take-Two Interactive.

## Building it

`scripts/build.sh` checks, tests and builds everything into `dist/`. It needs Lua 5.4, luacheck, a MinGW-w64 cross
compiler, g++ and zip. The tests run without the game.
