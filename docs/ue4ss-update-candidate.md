# UE4SS and game compatibility candidate

UE4SS: v4.0.0
Asset: 741668054, updated 11/13/2026 00:38:23
Release: https://github.com/KintaroModding/ue4ss/releases/tag/v4.0.0
Public Steam build: 26367565
Reviewed Steam build: 26367565
Changes: ue4ss_asset_changed

Candidate build and installation checks: success.
Game startup, UE4SS loading and physical input: pending verification.

Follow [the adaptation procedure](../skills/phantom-blade-zero-save-modding/references/runtime-updates.md) before publishing compatibility claims.

## Upstream release notes

The official UE4SS release `v4.0.0` (2026-11-12, commit
[`30afe5ff`](https://github.com/UE4SS-RE/RE-UE4SS/commit/30afe5fff94a94c2313e220b2002059a080da9a0)), republished
unchanged, with a ready package for Phantom Blade Zero. Since 2026-11-15 also a package for Wuchang: Fallen Feathers,
on the older official build 934, and an **experimental** package for Stellar Blade, a community build (below).

What is new for Phantom Blade Zero:

- **UE4SS 4.0.0, the first official UE4SS release since 2024.** For this game it is the build 1195 of our last
  release plus the UE4SS team's fixes of the last weeks: in a game install only `dwmapi.dll`, `ue4ss\UE4SS.dll` and
  BPModLoaderMod's `main.lua` change. See the [UE4SS release notes](https://github.com/UE4SS-RE/RE-UE4SS/releases/tag/v4.0.0)
  for everything new, and the UE4SS upgrade guide if you write mods.
- **Our config is now part of UE4SS.** The UE4SS team merged our Phantom Blade Zero config
  ([UE4SS-RE/RE-UE4SS#1484](https://github.com/UE4SS-RE/RE-UE4SS/pull/1484)) on 2026-11-12, a few hours after the
  v4.0.0 release, so the official v4.0.0 zip does not contain it yet. This package adds it; the files are the same.
  The next official UE4SS release will include it.
- **Tested in game (2026-11-13, Steam build 26367565):** game start, save load, our two signatures found their
  functions, a UE4SS C++ mod and a script pak mod worked. The only error lines are the known ones (below).

Files:

- `phantombladezero_ue4ss_v4.0.0.zip`: for Phantom Blade Zero. Unpack it into `platform\steam\`, next to the large
  `PBZ.exe` (not `steam\`, not `ProjectPBZ\Binaries\Win64\`). The official UE4SS v4.0.0 zip with our config for the
  game in `ue4ss\`: two signature files from the UE4SS team's own configs and `MemberVariableLayout.ini` (the game's
  own layout of several engine structures). To update from an earlier package, unpack it over the old files; the old
  `ue4ss\Mods\mods.json` is no longer used and can stay.
- `wuchang_ue4ss_v3.0.1-934-gcac01ee2.zip` (added 2026-11-15): for Wuchang: Fallen Feathers. Unpack it into
  `Project_Plague\Binaries\Win64\`, next to `Project_Plague-Win64-Shipping.exe`. Byte for byte the files of the
  community package "UE4SS for WFF" 1.79 (Nexus Mods): the official UE4SS build 934 (2026-02-18) with that
  package's settings (`HookInitGameState = 0` against a crash at the game's start,
  [UE4SS-RE/RE-UE4SS#1177](https://github.com/UE4SS-RE/RE-UE4SS/issues/1177); the UE4SS console windows on), mods
  list, Blueprint mod loader script and developer config files. Build 934 because every later build, also v4.0.0,
  leaves the gamepad without input at boot in this game until you switch windows
  ([UE4SS-RE/RE-UE4SS#1499](https://github.com/UE4SS-RE/RE-UE4SS/issues/1499)). Not tested here yet.
- `stellarblade_ue4ss_sb-ue4ss-1.3.zip` (added 2026-11-15, **experimental**): for Stellar Blade. Unpack it into
  `SB\Binaries\Win64\`, next to the game's exe. The community build
  [SB-UE4SS 1.3](https://github.com/Rev-OG-UwU/SB-UE4SS/releases/tag/1.3) by Rev-OG-UwU (2026-05-24), not an official
  UE4SS build: its 30 files byte for byte, moved to the top of the zip, plus UE4SS's MIT license. Its settings as the
  author ships them: `HookBeginPlay = 0`, so Lua mods that hook `BeginPlay` need `1` in `ue4ss\UE4SS-settings.ini`;
  with `1`, players report a crash when Eve lets go of a movable crate. Not tested here; please report how it works.
- `dawnwalker_ue4ss_v3.0.1-1181-g83330635.zip`, `expedition33_ue4ss_v3.0.1-1181-g83330635.zip`,
  `mortalshell2_ue4ss_v3.0.1-1181-g83330635.zip`: unchanged from the release `v3.0.1-1181-g83330635`.
- `UE4SS_v4.0.0.zip`, `UE4SS_v3.0.1-1181-g83330635.zip`, `UE4SS_v3.0.1-934-gcac01ee2.zip` and
  `zCustomGameConfigs.zip` (of v4.0.0): the official files, unchanged. `SB.UE4SS.1.3.zip`: the original SB-UE4SS 1.3
  zip, unchanged.
- `SHA256SUMS.txt`: the SHA-256 of the zips.

Known issues in Phantom Blade Zero: UE4SS could not hook `ProcessConsoleExec` (console commands that UE4SS mods add
may not work, not tested). A real Blueprint mod is still not tested.

UE4SS is made by the UE4SS-RE team and its contributors (MIT license): https://github.com/UE4SS-RE/RE-UE4SS. Report
problems with UE4SS itself there. What this fork adds: `FORK.md`; how to install and use it: `openmods.md`.

