# Folio

A macOS 14+ Apple Silicon frontend for the melonDS DS and Azahar Libretro cores. Folio uses SwiftUI, AppKit, Metal, AVAudioEngine and GameController. It runs one game at a time. The cores run inside Folio. RetroArch is not required.

## First run

Open Folio.app. Open Settings with Command-comma, choose Library and install each core. Folio downloads the official macOS arm64 nightly from Libretro, checks its architecture and ad-hoc signs the library. The downloads use HTTPS and are not pinned to a digest. Use only trusted cores and game files. The app itself is locally signed and not notarized.

Add a folder using the folder button or Command-O. Folio checks that folder's immediate contents for .nds, .3ds, .cci, .cxi, .3dsx, .zcci and .zcxi images. Use supported decrypted 3DS dumps. Remove a folder from Settings to stop listing it. Removing it does not delete its contents.

Click a game and choose Play, or double-click it. Space opens game details when the search field does not have focus. Rename and cover overrides apply to the exact ROM path. Drag an image file onto the cover or use its contextual menu. For retail-style filenames, the app requests matching art from the Libretro thumbnails project on GitHub and thumbnails.libretro.com. Filenames, excluding folder paths, are part of those requests. USA titles also try the combined USA, Australia naming variant.

## Playing

| Shortcut | Action |
| --- | --- |
| Command-1 / 2 / 3 | Stacked / Side by Side / Separate Windows |
| Control-Command-F | Toggle fullscreen for the active window |
| Escape | Exit play fullscreen |
| Command-I | Toggle core frame rate and audio activity in window titles |
| Command-period | Stop game |
| Command-0 | Show library |
| Command-R | Rescan folders |
| Command-comma | Settings |

The play windows use borderless fullscreen within a display to avoid switching macOS Spaces. They launch windowed. The top screen defaults to an external display when available. If it disconnects during split play, Folio falls back to stacked. Reconnecting restores the split arrangement. A tiling window manager can override frame restoration. Float Folio windows if this happens.

Click and drag on the lower display to use the stylus. Sharp nearest-neighbor filtering is the default. Integer scaling uses physical pixels and falls back to fitting if there is less than 1x room. Settings lets you remap buttons by selecting the assignment and pressing its replacement. The previous assignment swaps to avoid duplicates.

Keyboard defaults use arrows for the D-pad, Z/X for A/B, A/S for X/Y, Q/E for L/R, D/F for ZL/ZR, Return for Start and Space for Select. The 3DS Circle Pad and C-stick use the controller's two thumbsticks.

## Storage and architecture

DS cartridge RAM loads from the matching raw .sav beside the .nds. The host checks the RAM once every 60 frames and at stop. Changed data goes to a sibling temporary file, then replaces the original atomically. Unexpected lengths, links and conflicting edits stop the write. Back up important saves before using a new emulator. Do not run the same game in two emulators at once. 3DS saves use the core's own emulated storage under ~/Library/Application Support/Folio/Azahar. Folio uses its own settings and storage, independent of RetroArch.

Bridge.cpp hosts the Libretro ABI. Both cores render a stacked software frame. The bridge splits it into separate buffers and maps stylus input back to the combined source. Metal presents each view independently. Core initialization, frame execution and teardown share a dedicated OS thread. The Apple JIT entitlement and core options enable JIT where supported. The frame counter counts core calls, not display refreshes. Audio means nonzero samples have been consumed in the session. The microphone and multiplayer are not implemented. Azahar uses software rendering and demanding 3DS games may run slowly.

## Build and test

Use Xcode with the macOS SDK. Run these commands from the source directory.

```sh
./build.sh
clang++ -std=c++17 AdapterTests.cpp -o .build/adapter-tests
.build/adapter-tests
```

The build produces Folio.app and Folio.zip. The zip preserves the signed bundle in cloud-synced folders. Smoke.cpp is a separate DS harness. Use CORE and SYSTEM environment variables pointing to the installed melonDS DS core and a writable temporary system directory. Pass a test ROM path, a disposable save path, and an optional frame count. The harness sends simulated A presses and can write the supplied save. Launching a graphical app and shared memory for melonDS require a normal macOS session.

## Licensing

Folio is GPL-3.0-or-later. See LICENSE. The vendored Libretro API header retains its own license. The separately installed emulator cores are not part of this distribution.

- [Libretro header](https://github.com/libretro/RetroArch/blob/master/libretro-common/include/libretro.h)
- [melonDS DS](https://github.com/libretro/melonds-ds)
- [Azahar](https://github.com/azahar-emu/azahar)
- [Official arm64 core builds](https://buildbot.libretro.com/nightly/apple/osx/arm64/latest/)

