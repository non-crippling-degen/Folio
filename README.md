# Folio

A native Nintendo DS and Nintendo 3DS emulator frontend for Apple Silicon
Macs, built with SwiftUI, AppKit, Metal and Libretro.

Folio's speciality is the two screens. Put them in one window or in two, on
one display or on two, each fullscreen on its own monitor if you like. Folio
remembers where everything was for each set of displays you connect.

It runs the [melonDS DS](https://github.com/libretro/melonds-ds) and
[Azahar](https://github.com/azahar-emu/azahar) Libretro cores inside the app.
RetroArch is not needed.

Folio is not affiliated with or endorsed by Nintendo. It contains no games,
firmware, BIOS files or keys.

## Requirements

- An Apple Silicon Mac
- macOS 14 or later
- Games you have dumped yourself. 3DS games must be decrypted.

## Getting started

The first launch walks through three things:

1. **Game folders.** Add as many as you like, with or without subfolders.
   External drives are fine: their games reappear when the drive does. Folio
   only reads these folders, apart from the save it keeps beside each DS game.
2. **Cores.** Folio downloads the official Apple Silicon builds from the
   Libretro build server, or you can choose a core you built yourself.
3. **Controls.** Any controller macOS recognises works: Switch Pro and
   Joy-Con, Xbox, DualShock and DualSense, 8BitDo, and generic pads. So do
   the keyboard and mouse.

Then double-click a game.

Renaming a game in Folio changes only its title in the library. Drop an image
on a game to give it a cover. With cover downloads on, Folio looks each game
up in the Libretro thumbnail collection by file name. Moving or renaming a
game file keeps its title and cover.

## Screens

| Layout | Shortcut |
| --- | --- |
| Stacked | Command-1 |
| Side by Side | Command-2 |
| Large and Small | Command-3 |
| Separate Windows | Command-4 |
| Top Screen Only | Command-5 |
| Bottom Screen Only | Command-6 |

Layouts switch while the game runs. Settings has screen swapping, a gap
between the screens, integer scaling and smoothing. Sharp pixels are the
default.

With Separate Windows, drag each window to the display you want. The green
button or Control-Command-F fills that window's display without affecting the
other window. Escape leaves fullscreen. If a display holding a game window is
disconnected, Folio falls back to one window and returns to two when the
display comes back.

Click or drag on the lower screen to use the stylus.

Folio's windows are ordinary windows and work with tiling window managers.
Under one, a fullscreen game window fills its tile: use the manager's own
fullscreen command to cover the display.

## Controls

| Console | Keyboard |
| --- | --- |
| D-pad | Arrow keys |
| A, B | Z, X |
| X, Y | A, S |
| L, R | Q, E |
| ZL, ZR | D, F |
| Start, Select | Return, Space |
| Circle Pad | I, J, K, L |

Everything can be rebound in Settings, for the keyboard and for each kind of
controller. On a controller the left stick is the Circle Pad on 3DS and
doubles as the D-pad on DS. The right stick is the C-Stick.

| Shortcut | Action |
| --- | --- |
| Command-S | Swap screens |
| Command-I | Show frame rate and audio underruns in the window title |
| Command-period | Stop the game |
| Command-0 | Show the library |
| Command-O | Add a game folder |
| Command-R | Rescan folders |
| Command-comma | Settings |

In the library, the arrow keys or a controller's D-pad move the selection,
Return or A plays, and Space shows details.

## Saves

A DS game's save is a raw `.sav` file beside the game, the same file other
emulators and flash carts use. Folio writes it about once a second while it
changes, through a temporary file, so a crash cannot leave half a save. If
another program changes the save while a game is running, Folio refuses to
overwrite it and asks what to do. If the game's folder is read-only, the save
is kept in Application Support instead.

3DS saves are kept by the core in `~/Library/Application Support/Folio/Azahar`.

Back up saves you care about before trying any new emulator, and do not run
the same game in two emulators at once.

## Limits

- 3DS games are drawn by the graphics card, through Azahar's Vulkan renderer
  and MoltenVK, at up to ten times the console's resolution. This has been
  checked with a test picture and not yet with a commercial game. Settings >
  Display switches to the slower software renderer. DS games are drawn in
  software and run at full speed with a wide margin. See `docs/CORES.md`.
- No save states, fast forward, cheats, microphone, DSi mode, local wireless
  or online play.
- Core downloads use HTTPS but are not pinned to a digest. Install only cores
  and games you trust.
- The app is signed locally and not notarized. macOS blocks a copy downloaded
  from elsewhere until you allow it in System Settings.

## Building

Xcode 15 or later, or the Swift toolchain with the macOS SDK.

```sh
Scripts/build-app.sh    # builds Folio.app and Folio.zip
Scripts/test.sh         # builds everything and runs the tests
```

The first `build-app.sh` downloads MoltenVK 1.4.2 from its GitHub release,
about 60 MB, checks it against a pinned SHA-256 and keeps it in `.build`. To
use a copy you already have, set `FOLIO_MOLTENVK` to its `libMoltenVK.dylib`.

The tests need no cores or games. They drive the host through a stub core
built from `Tests/StubCore`.

`folio-bench` runs a real core without a window:

```sh
swift build -c release --product folio-bench
"$(swift build -c release --show-bin-path)/folio-bench" run \
  ~/Library/Application\ Support/Folio/Cores/melondsds_libretro.dylib ds game.nds
```

It reports emulation speed and frame times. Given a save path it uses that
file as the app would, so point it at a copy. Given a picture path it writes
the last frame of both screens. With `FOLIO_MOLTENVK` set, the 3DS core draws
with Vulkan.

`Tools/test-pattern/build.sh` builds a small 3DS program that draws a known
picture on both screens and marks where the touch screen is pressed. It needs
only Xcode, and gives the 3DS side something to be checked against.

## Documentation

- `docs/ARCHITECTURE.md`: how Folio is put together, and why
- `docs/CORES.md`: what Folio relies on in each core, and the state of
  hardware rendering
- `docs/AUDIT.md`: the audit this version came out of, and what is still open

## Licence

Folio is free software under the GNU General Public License, version 3 or
later. See `LICENSE` and `THIRD_PARTY_NOTICES.md`.
