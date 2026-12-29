# Third-party material

ViceDrag's own code is MIT (`LICENSE`). It is made from [ViceUnleashed](https://github.com/Claus-GS/ViceUnleashed), by Claus
and MIT too. The menu's picture (`banner.png`) is its own.

The menu's letters are two fonts, unchanged, each with its licence beside it:

- **Yellowtail** (`Yellowtail-Regular.ttf`), Apache License 2.0: `Yellowtail-LICENSE.txt`.
- **Barlow Semi Condensed** (`BarlowSemiCondensed-Medium.ttf`, `-SemiBold.ttf`), SIL Open Font License 1.1:
  `Barlow-OFL.txt`.

The source also holds these, for the offline tests (`tools/`), from ViceHook's Lua template (`tools/fake-game.lua` has a
small change, so a mod of several files can be tested):

- `tools/fake-game.lua`, `tools/test.lua`, `tools/vh.lua` and `tools/vh.d.lua` come from
  [ViceHook](https://github.com/0x000NULL/vicehook) (Copyright (c) 2026 Ethan Aldrich, MIT).
- `tools/natives.lua` and the native names in `tools/vh.d.lua` list GTA VI natives with their argument types.
  ViceHook makes them from its `sdk/inc/natives.h`, which is adapted from the GTA VI NativeDB of ScriptHook VI,
  licensed under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). The licence grants nothing over GTA VI or
  other Rockstar Games / Take-Two material.

What the plugin knows about the game's third-person camera (where it is finished in build 1.0.2.1, its fields, the
view's component) was found by these projects, all MIT; the code that uses it is our own:

- [fp-drivecam](https://github.com/reqlay/fp-drivecam)
- [FirstPersonRealism](https://github.com/watafoki/FirstPersonRealism)
- [ViceHook](https://github.com/0x000NULL/vicehook)

ViceDrag is a fan-made mod. It is not made by, endorsed by or affiliated with Rockstar Games or Take-Two Interactive.
Grand Theft Auto and GTA are their trademarks. The mod holds no game data.
