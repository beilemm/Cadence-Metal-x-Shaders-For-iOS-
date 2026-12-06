# Cadence Metal x Shaders for iOS

Build tooling that turns the official [Cadence](https://github.com/BattledGamerCF/Cadence) Fabric mod jar
(a native Apple Metal renderer for Minecraft) into a jar that loads on **iOS**, so Minecraft Java Edition
can run with Cadence and Cadence Shaders on an iPhone/iPad launcher.

This is an **unofficial** community project. It is not affiliated with or endorsed by the Cadence authors,
mcopt, Mojang or Microsoft.

## What it does

Cadence ships a macOS native library (`natives/libmcmetal.dylib`). iOS cannot load it as is. The Codemagic
workflow in [`codemagic.yaml`](codemagic.yaml) fixes that:

1. Builds `libmcshim.dylib` from [`shim/mcshim.mm`](shim/mcshim.mm). It replaces the macOS-only APIs that
   `libmcmetal` imports (AppKit, IOKit, CVDisplayLink, CoreGraphics display calls) with iOS equivalents.
2. Retargets `libmcmetal.dylib` from macOS to iOS and points it at the shim
   ([`src/patch_cadence_jar.sh`](src/patch_cadence_jar.sh)).
3. Removes the duplicate `LC_LOAD_DYLIB` entries that step 2 creates. iOS dyld rejects them with
   `duplicate linked dylib`. The import ordinals are remapped, then the library is ad-hoc re-signed.
4. Adds a small Fabric `preLaunch` class (`dev.cadence.ios.ShimInstaller`) that copies `libmcshim.dylib` to the
   app's `Documents` folder at startup, so the jar is the only file you have to install.
5. Exports the patched jar and `libmcmetal.dylib` as build artifacts.

## Usage

1. Put the official Cadence jar in `jar/` (for example `jar/cadence-0.4.0-beta.3.jar`).
2. Connect the repository to [Codemagic](https://codemagic.io) and run the `cadence-ios-jar` workflow.
3. Download `*-ios.jar` from the build artifacts and put it in the `mods` folder of your iOS launcher.
   Use it **instead of** the original Cadence jar.
4. Do not install `mcopt-metal` next to it. Cadence is a fork of mcopt and both patch the same game code,
   which causes `Critical injection failure` crashes.

Verified: Minecraft 26.3 (Fabric Loader 0.20.1) starts with Cadence and Cadence Shaders and renders a shader
pack (Bliss) on an iPhone with an Apple A17 Pro GPU.

## Known limits

- **Shader packs.** Cadence lists these as working: BSL, Complementary Reimagined, Complementary Unbound,
  Bliss, MakeUp UltraFast, I Like Vanilla, Insanity, Sildur's Vibrant, Sildur's Enhanced Default, VanillaEX,
  Pegasus. Other packs are untested and may fail or render incorrectly.
- **Physics Mod** crashes with `MetalDevice cannot be cast to GlDevice`: it assumes the OpenGL backend that
  Cadence replaces. This cannot be fixed from this repository.
- **Chunk loading** can be slower while a shader pack is active, because Cadence hands terrain rendering back
  to the game's own code in that case.
- Nothing here changes Cadence's renderer or shader translation. Those live in Cadence's compiled library
  and mod jars.

## Repository layout

| Path | Purpose |
| --- | --- |
| `codemagic.yaml` | CI workflow that produces the iOS jar |
| `shim/mcshim.mm` | iOS replacements for the macOS APIs `libmcmetal` needs |
| `src/patch_cadence_jar.sh` | Retargets the Mach-O library to iOS and repacks the jar |
| `src/host.mm`, `include/mcm.h`, `shaders/` | Early experimental iOS host layer and Metal shader files. Not used by the workflow |
| `jar/` | Input: official Cadence jar |
| `LICENSE`, `NOTICE`, `LICENSE-MIT-shader-loader` | License texts and notices |

## License

This repository is licensed under the **Apache License, Version 2.0**, the same license as Cadence.
See [`LICENSE`](LICENSE).

- **Cadence** is Copyright 2026 the Cadence authors, Apache-2.0. It is a modified version of **mcopt** by
  Noah Dunnagan (Apache-2.0). See [`NOTICE`](NOTICE).
- The Cadence Shaders module includes code adapted from **minecraft-metal-renderer** by Kausik Velaga
  (MIT License). See [`LICENSE-MIT-shader-loader`](LICENSE-MIT-shader-loader).
- Minecraft, Fabric, Fabric API, Sodium and shader packs are **not** part of this repository and keep their
  own licenses.

### Changes made to Cadence (Apache-2.0, section 4)

The patched jar produced by this project differs from the official Cadence jar as follows:

- `natives/libmcmetal.dylib` is retargeted from macOS to iOS (Mach-O build version), its dependency paths are
  changed to `libmcshim.dylib`, duplicate dependency entries are removed, and it is re-signed.
- `natives/libmcshim.dylib` is added.
- The class `dev.cadence.ios.ShimInstaller` is added and registered as a `preLaunch` entrypoint in
  `fabric.mod.json`.

All other Cadence files are unchanged. Keep `LICENSE` and `NOTICE` with any copy or redistribution of the
patched jar. This section is a description of the changes and is not legal advice.
