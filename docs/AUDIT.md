# Audit

An audit of Folio as it stood at the first commit, what was done about each
finding, and what is still open. File names in the Finding column are the
original ones. `docs/ARCHITECTURE.md` describes the result.

Severity: **Critical** can lose data or crash. **High** breaks the app for
people other than its first user. **Medium** degrades it. **Low** is polish or
debt.

Status: **Fixed** means changed and checked as described under
[Verification](#verification). **Open** means not done.

## Critical

| # | Finding | Resolution | Status |
| --- | --- | --- | --- |
| C1 | A crash inside a core takes the whole app down, with nothing said on the next launch. Both cores are large JIT emulators running in Folio's process. | Not preventable in-process. Folio records which game is running and says so on the next launch, with the log path. Cartridge saves are written about once a second, so little can be lost. Process isolation is evaluated in `docs/ARCHITECTURE.md`. | Mitigated |
| C2 | `Bridge.cpp` `coreFlush`: a save was written with a single `write` call. A short or interrupted write counted as a failed save, and a failed save stops the game. | `writeAll` loops until every byte is written. The write still goes to a sibling temporary file, is fsynced and renamed over the save, and the checks that refuse to overwrite a save changed by something else are kept. | Fixed |
| C3 | Nothing checked the save path against a real core after a change to the host. The only save test used hand-made buffers. | `folio-bench` can run a real core against a copy of a save and write the screens out. Loading, an in-game save and reloading were checked that way, see Verification. | Fixed |

## High

| # | Finding | Resolution | Status |
| --- | --- | --- | --- |
| H1 | `main.swift`: controller support assumed one controller. Face buttons were chosen by a name match that listed one brand, bindings were one global permutation, and the keyboard map was a fixed table. | Controllers are read through GameController's generic physical input profile. Bindings are stored per kind of controller, keyboard bindings are editable, and every connected controller works at once. Face button defaults follow the labels the controller reports, then the Nintendo or Xbox convention. | Fixed. Button presses on real hardware are not verified, see below. |
| H2 | `main.swift`: a 60 Hz timer polled controllers and pushed input whether or not anything changed. It cost idle CPU and added up to a frame of latency. | Input is pushed when GameController reports a change. No timer runs. | Fixed |
| H3 | `Library.swift`: game folders, renamed titles and the selection lived in preferences keyed by absolute path, covers were named after a hash of the path, and folders were only scanned one level deep. Moving or renaming a game or a folder lost its title and cover. | `Library.json` holds folders and games with stable identifiers. Folders are followed by bookmark, can be scanned recursively, and may be unavailable without losing anything. A moved or renamed game is recognised by a content fingerprint. | Fixed |
| H4 | `Library.swift`: scanning ran on the main thread. A slow or sleeping external drive froze the window, and a game in play. | Scanning and fingerprinting run on a background task at utility priority. | Fixed |
| H5 | `main.swift`, `Library.swift`: cores, covers and emulator data all sat loose in `~/Library/Application Support/Folio`. Downloaded box art, which is a cache, was mixed with the user's own covers. | Standard directories: Application Support for data, Caches for box art, Logs for the core log. A versioned migration moves data from earlier versions. | Fixed |
| H6 | No first-launch experience. A new user saw an empty grid and had to find Settings to install a core. | Onboarding covers what Folio is, game folders, cores and controls. | Fixed |
| H7 | `main.swift` `toggle`: a fullscreen game window stayed above the menu bar and Dock after switching to another app. | The raised window level applies only while Folio is active. | Fixed |
| H8 | `Bridge.cpp`: core options were hard-coded inside the environment callback, and options that change the frame layout or input were left at the cores' defaults: the melonDS DS microphone, console mode, layout indicator and secondary screen scale, and Azahar's right-stick pointer mode and motion input. | Every option Folio depends on was checked against the cores' sources and is data in `System.swift`. See `docs/CORES.md`. | Fixed |
| H9 | `Bridge.cpp` `present`: the 3DS path sampled the frame with nearest-neighbour arithmetic on every pixel even at native size, and both paths took a mutex the UI thread also took for a second copy. | Native-size frames are copied by row. Frames go into a rotation of buffers handed over with atomics. No lock is shared with the UI. | Fixed |
| H10 | `jit.plist`, `build.sh`: the app was signed without the hardened runtime, so a notarized build would have been the first one to run under it. | Local builds use the hardened runtime. Loading user-installed cores under it needs `disable-library-validation`, which was added after measuring that the core fails to load without it. | Fixed |
| H11 | The build was a shell script compiling loose files, and the two C++ test programs were not run by anything. | A Swift package with library, executable, benchmark and test targets. `Scripts/test.sh` runs 49 tests. | Fixed |

## Medium

| # | Finding | Resolution | Status |
| --- | --- | --- | --- |
| M1 | `Display.swift`: the emulation thread slept with `Thread.sleep`. Measured on this hardware, an ordinary thread wakes 2 to 3 ms after a frame deadline, with jitter of several milliseconds. | Absolute deadlines with `mach_wait_until` on a time-constraint thread: mean 16 µs late, 99th percentile 43 µs. | Fixed |
| M2 | `Bridge.cpp` `sound`/`coreAudio`: audio went through a ring buffer with no rate control. The emulated console and the sound hardware run on different clocks, so the buffer slowly emptied or overflowed, and overflow silently dropped samples. | Dynamic rate control holds the buffer near 45 ms by stretching playback up to 0.5 percent. Underruns are counted and shown in the performance readout. | Fixed |
| M3 | `Display.swift` `Panel.draw`: each view copied its screen out of the host under a lock, then copied it again into a texture, on every tick of a 60 Hz timer, whether or not the picture had changed. | Host buffers are wrapped as Metal textures that share their memory, so there is one copy per frame, made by the host. Views draw only when there is a new frame or their geometry changed. | Fixed |
| M4 | `Display.swift`: views were redrawn with `setNeedsDisplay` from the 60 Hz input timer, so a 120 Hz display showed frames up to a refresh late and timing depended on the main run loop. | Each view has a display link for the display it is on. | Fixed |
| M5 | `main.swift` `applicationDidChangeScreenParameters`: a change of resolution or scaling with the same displays connected was ignored, which could leave a window partly off screen. | Every display change fits windows into the visible area of their display. Only a change to the set of displays restores stored frames. | Fixed. Not exercised by changing a resolution. |
| M6 | `main.swift`: separate windows fell back to one window whenever fewer than two displays remained, decided from the display count and not from where the windows were. With three displays, losing the one that held a game window did nothing. | The fall back happens when the display a game window was on goes away, and the stored arrangement returns with it. | Fixed. Not exercised with a real disconnect. |
| M7 | Layouts were stacked, side by side and separate windows only. No single-screen layouts, no large-and-small layout, no gap, no screen swap. | Six layouts, swap, a gap in native pixels, integer scaling and optional smoothing. Layout maths is one pure function with tests. | Fixed |
| M8 | `Display.swift`, `main.swift`: a drag that left the touch screen lifted the stylus, a tap shorter than a frame depended on timing, and clicking the touch screen's window released every held key because the other window lost focus. | A press must start on the touch screen. A drag follows the pointer and stops at the edge. Taps are latched until a frame has seen them. Keys are released only when focus leaves the game's windows altogether. | Fixed |
| M9 | `Bridge.cpp` `env`: environment calls both cores make were unanswered, among them `SET_CORE_OPTIONS` (v1), `SET_VARIABLES`, `GET_CURRENT_SOFTWARE_FRAMEBUFFER`, `SET_MESSAGE`, `GET_FASTFORWARDING`, `GET_AUDIO_VIDEO_ENABLE`, `GET_INPUT_DEVICE_CAPABILITIES` and `SET_ROTATION`. `SET_SYSTEM_AV_INFO` updated the sample rate but not the frame rate. | Implemented or deliberately answered. The full list is in `docs/ARCHITECTURE.md`. | Fixed |
| M10 | `Bridge.cpp`: core messages below warning level were discarded and the rest went to stderr, which a Finder-launched app does not have. A failed load showed a fixed sentence. | The core log is a file in `~/Library/Logs/Folio`. The core's own error message is shown when a game fails to load. | Fixed |
| M11 | `Bridge.cpp` `coreOpen`: a `dlopen` failure returned the whole of `dlerror()`, a paragraph listing every path tried, as the message shown to the user. | The message is shortened and the detail goes to the log. | Fixed |
| M12 | `Bridge.cpp`: the game was read into memory and kept for the whole session even though melonDS DS copies it. | The buffer is freed after load. | Fixed |
| M13 | `Library.swift`: cover images were decoded at full size on the main thread while scrolling. | Thumbnails are decoded off the main thread and cached in memory. | Fixed |
| M14 | Core downloads over HTTPS are not pinned to a digest. | Open. The build server publishes no signed digests. Folio checks the host, the architecture and re-signs locally. A user can install a core they built instead. | Open |
| M15 | Software rendering only. Azahar's software renderer is too slow for demanding 3DS games. | The host serves Azahar's Vulkan renderer through MoltenVK and shows its frames as Metal textures without reading them back, at 1 to 10 times native resolution. Software remains, by choice in Settings and automatically when Vulkan cannot start. See `docs/CORES.md`. | Built. Checked with a test picture, not yet with a game, see below. |

## Low

| # | Finding | Resolution | Status |
| --- | --- | --- | --- |
| L0 | `Bridge.cpp`: hardening. `GET_VARIABLE` dereferenced the key without a null check, a new save took `mkstemp`'s 0600 mode instead of keeping the file's own, host state was a set of globals reset by hand, and nothing refused a second open. Azahar also logs from its own thread. | Null checks, the save keeps its mode, the host has one open state and refuses a second open, and log state sits behind a mutex. | Fixed |
| L1 | `.gitignore` covered build output, common game images, saves and cores, but not DSi images, archives, other save formats, signing material or editor folders. | Widened. | Fixed |
| L2 | `README.md` carried a personal test record naming the developer's games. | Rewritten, and the record was taken out of the seven early commits that carried it, see below. | Fixed |
| L3 | No accessibility labels on covers, screens or icon buttons. | Labels and actions on the library grid, toolbar buttons and game views. | Fixed. Not tested with VoiceOver. |
| L4 | `Info.plist` had no usage descriptions for protected and external folders, so the first read of a game on an external drive showed an unexplained prompt. | Added, with a category and copyright line. | Fixed |
| L5 | The bundle identifier is the placeholder `local.folio.player`. | Open. Changing it moves preferences and needs a decision on the final name. | Open |
| L6 | `Folio.icns` has no recorded origin. | It is original work, drawn by code: two gradients and five paths. The script is now `Scripts/draw-icon.swift`, and its output matches the icon pixel for pixel. | Fixed |
| L7 | `AppDelegate` still owns menus, window bookkeeping and the play lifecycle in one 450-line class. | Open. It works and is readable. Split when it next grows. | Open |
| L8 | Interface text is English only and not set up for localisation. | Open. | Open |
| L9 | Game records are never pruned from `Library.json`. | Open. Records are about 300 bytes each. | Open |

## Licensing and distribution

- Folio is GPL-3.0-or-later. melonDS DS and Azahar are GPL too and are not
  distributed with Folio. They are loaded as plug-ins the user installs.
- The vendored `libretro.h` is MIT. Its notice is kept in the file and in
  `Sources/FolioCore/vendor/LICENSE`, and is copied into the app bundle.
- Box art comes from the Libretro thumbnail collection on request and belongs
  to its rights holders. Nothing is redistributed.
- Folio contains no Nintendo code, keys, firmware or BIOS files. melonDS DS
  runs with its built-in replacements.
- The seven earliest commits carried the old README with a personal test
  record. History was rewritten once, before any publication, to take that
  record out of them. Nothing else in any commit changed. A host that kept
  the earlier history can still serve the old commits by their hashes, so a
  public copy should start from a repository that never held them.
- The app is ad-hoc signed and not notarized. A public release needs a
  Developer ID and notarization.

## Verification

What was actually run, on an Apple Silicon Mac with a built-in and an external
display, macOS 27.

- `Scripts/test.sh`: 49 tests, 0 failures. 16 drive the host through a
  deterministic stub core: frame cutting, input, touch mapping, audio rate
  control, save round trip, conflict detection, repeated launches. 33 cover
  layout maths, window frame memory, scanning, move detection, migration and
  bindings.
- `folio-bench` with melonDS DS 1.4.0, software renderer, JIT on, unthrottled:
  873 fps, 14.6 times real time, frame time mean 1.14 ms and 99th percentile
  2.4 ms. The original host measured 926 fps with a harness that did not
  drain audio, so the two are not directly comparable. Both leave an order of
  magnitude of headroom.
- The same benchmark under the hardened runtime with the shipped
  entitlements: 871 fps. Without `disable-library-validation` the core does
  not load.
- A cartridge save, on copies: a real 512 KiB save loaded and the game resumed
  from it. After 2400 frames the file was byte-identical. A scripted in-game
  save rewrote it, and the rewritten file loaded again. The originals were
  never opened for writing.
- The app itself: migration from the previous version's data, the library,
  settings and onboarding screens, a game running at a steady 60 FPS with 0
  audio underruns over two minutes, four layouts switched during play,
  fullscreen, and stop. Idle CPU with the library open: 0.0 percent.
- Both cores reject a corrupt file with their own message and leave the app
  usable.
- Hardware rendering, with Azahar 2127.1.1, MoltenVK 1.4.2 from Homebrew and
  `Tools/test-pattern`, a homebrew program written for the purpose that
  draws a picture whose every pixel is known. The picture, touch and frame
  time checks in `folio-bench` were repeated with the MoltenVK release that
  `Scripts/fetch-moltenvk.sh` fetches, with the same results, and an app built
  with it ran the program with Vulkan from its own `Frameworks` folder:
  - `folio-bench` read both screens back from the Metal textures. At native
    resolution and at 3x every pixel of the fixed part of the picture
    matched, on both screens. A screen cut one pixel off would have lost its
    outline.
  - With the stylus held on four pixels of the touch screen, two of them
    corners, the program marked exactly that pixel at 1x, 2x and 5x.
  - In the app, all six layouts showed both screens the right way round and
    in the right place at 60.0 FPS with 0 audio underruns. A click on the
    touch screen at 3x was marked under the pointer.
  - With the setting off the game ran in software. With `FOLIO_MOLTENVK`
    pointing at a file that is not a library, the game started in software
    and Folio said why.
  - Starting, stopping and starting the same game again with Vulkan in one
    run of the app worked.
  - A DS game, a copy with no save, ran in the app as before, and
    `folio-bench` measured melonDS DS at 916 fps afterwards.
  - Frame times are in `docs/CORES.md`.

Not verified:

- Any commercial 3DS game, with either renderer. The test picture is drawn
  by the processor into the framebuffer, so it exercises everything between
  the core's output image and the screen but none of the core's 3D drawing,
  and it says nothing about how much faster a real game is with Vulkan.
- Controller and keyboard presses reaching a game through the window. A
  controller was detected and its bindings shown, and the host's input path is
  tested, but nobody pressed a button.
- Display disconnect and reconnect, sleep and wake, and both settings of
  "Displays have separate Spaces".
- Listening to the audio. The underrun counter stayed at zero.
- VoiceOver.
