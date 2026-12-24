# Architecture

Folio is a SwiftUI and AppKit application that hosts Libretro cores in its own
process and presents their output with Metal. It runs one game at a time.

## Layout of the source

| Target | Path | What it is |
| --- | --- | --- |
| `FolioCore` | `Sources/FolioCore` | The Libretro host. C++17 behind a small C API, `include/FolioCore.h`. Knows nothing about any particular core. |
| `FolioKit` | `Sources/FolioKit` | Everything else, as a Swift library so tests can reach it. |
| `Folio` | `Sources/Folio` | The executable. Four lines. |
| `folio-bench` | `Tools/folio-bench` | Headless benchmark and smoke test for the host with a real core. |
| `StubCore` | `Tests/StubCore` | A deterministic fake Libretro core the host tests load. |
| | `Tools/test-pattern` | A 3DS homebrew program that draws a known picture, built with Xcode's clang alone. |

Inside `FolioKit`:

| Folder | Responsibility |
| --- | --- |
| `App` | Application delegate, menus, paths, data migration. |
| `Emulation` | `System` and `CoreProfile` (what each core needs, as data), `Session` (the emulation thread), `Cores` (installing cores). |
| `Video` | `ScreenLayout` (pure layout maths), `Renderer` and `FrameSource` (Metal), `ScreenView`. |
| `Audio` | `AudioOutput`. |
| `Input` | `Control`, `Input` (keyboard and controllers). |
| `Windows` | `PlayWindows` (game windows and fullscreen), `FrameMemory` (window positions per display set). |
| `Library` | Records, scanner, covers, and the library model. |
| `UI` | SwiftUI views. |

Core-specific behaviour is confined to the two `CoreProfile` values in
`Emulation/System.swift`: the core's file, its options, the frame it draws and
where each console screen sits in that frame. Adding a core that draws a
software frame, or one that draws with Vulkan the way Azahar does, means
adding a profile. The host and the rest of the frontend are generic.
`FolioCore/Vulkan.cpp` is the part of the host that serves a Vulkan core.

## Threads

Four threads matter. They share no locks on any path that runs per frame.

**Emulation thread** (`Folio.Core`, created by `Session`). Loads the core, runs
every frame and unloads it. Every call into a core happens here, from
`retro_init` to `retro_deinit`, including the Vulkan device negotiation and
`context_reset`. This is a requirement and not a preference:
on Apple Silicon a JIT toggles write protection of its code pages per thread
with `pthread_jit_write_protect_np`, so a core that is initialised on one
thread and run on another crashes. A dispatch queue does not guarantee a
thread, a dedicated `Thread` does. The thread uses the time-constraint
scheduling policy so it wakes on time, see Pacing.

**Main thread.** UI, windows, input, and drawing. It talks to the host only
through atomics: `folioSetButtons`, `folioSetSticks`, `folioSetTouch` and
`folioVideoAcquire`. It also reads, once per game, the textures a Vulkan core
draws into.

**Audio render thread** (owned by AVAudioEngine). Calls `folioAudioRead`,
which reads the lock-free ring buffer and never blocks.

**Background tasks.** Library scanning and cover decoding at utility priority.
They never touch the host.

Cores also start threads of their own. Azahar logs from one, which is why the
host's log state is the one thing behind a mutex.

Stopping a game is a handshake: the main thread asks, the emulation thread
writes the save, unloads the core and reports back. If the save cannot be
written the core stays loaded and the user chooses between retrying and
discarding. Cores are never `dlclose`d. JIT cores install signal handlers and
exception ports that outlive `retro_deinit`, so unloading the library would
leave dangling handlers. An updated core takes effect after a restart, and the
interface says so.

## Frame path

1. The core calls the video callback with one frame holding both screens.
2. The host cuts it into one buffer per screen. This is the only copy.
   Buffers come from a rotation of four, allocated once as page-aligned
   memory.
3. The index of the newest buffer is published with an atomic store.
4. `FrameSource` wraps each buffer in a Metal texture that shares its memory
   (`makeBuffer(bytesNoCopy:)` then `makeTexture`). If the device does not
   allow that, it falls back to one `replace(region:)` per new frame.
5. Each `ScreenView` has a display link for the display it is on. On a tick
   it draws only if there is a new frame or its geometry changed, and never
   while its window is occluded.

A view takes the newest buffer and holds it until it takes the next. The
rotation is sized so the core always has a buffer no view is holding. Nothing
is allocated per frame, and emulation never waits for a display.

A core that draws with Vulkan changes steps 1, 2 and 4 and nothing else. It
hands the host an image on the GPU. The host copies each screen out of it, on
the GPU, into one image per screen from the same rotation of four, waits for
the copy, and publishes the buffer index as before. Those images are Metal
textures as well, exported through MoltenVK, and `FrameSource` hands them to
the views in place of the textures that share CPU memory. They are as large
as the core's internal resolution, while layout and touch keep working in
native pixels. A view samples them with smoothing whenever it shows them
smaller than they were drawn. `docs/CORES.md` explains the copy and the
wait.

## Pacing

Emulation runs at the core's own frame rate, 59.8261 Hz for the DS, against
absolute deadlines. It is independent of every display's refresh rate, which
is what makes 60 Hz, 120 Hz and mixed setups behave the same.

`folio-bench timers` measures how late a thread wakes after a deadline, over
600 deadlines with 2 ms of work between them:

| Method | Mean | 99th percentile |
| --- | --- | --- |
| Relative sleep | 2306 µs | 3653 µs |
| `mach_wait_until`, ordinary thread | 2441 µs | 5854 µs |
| `mach_wait_until` plus 1 ms of spinning | 1588 µs | not recorded |
| `mach_wait_until` plus 4 ms of spinning | 29 µs | 339 µs |
| `mach_wait_until`, time-constraint thread | 16 µs | 43 µs |

The time-constraint policy is as accurate as spinning without burning a core,
so that is what `Session` uses. If the thread falls more than three frames
behind, after sleep for example, it starts again from now instead of
sprinting.

## Audio

Cores produce audio at the console's rate, about 32728 Hz for both systems, timed
by the emulation clock. The sound hardware has its own clock. Left alone the
two drift until the buffer runs dry or overflows.

The host keeps a single-producer single-consumer ring of 16384 frames and
resamples on the way out. It aims to keep 45 ms buffered and stretches
playback by up to 0.5 percent toward that, which is far below what is audible.
Playback starts once the target is reached. If the buffer ever exceeds three
times the target, the excess is dropped to bound latency. Underruns are
counted and shown by View > Show Performance.

`AudioOutput` restarts the engine when the output device changes.

## Input

`Input` combines the keyboard and every connected controller into one set of
console buttons and pushes it to the host when something changes. Nothing
polls.

Controllers are read through `GCController.physicalInputProfile`, so
whatever macOS recognises works without per-device code. Bindings are stored
per `productCategory`. For a controller nobody has configured, face buttons
follow the labels the controller reports. When it reports none, hardware that
identifies as Nintendo-style gets A on the right and everything else gets A
at the bottom.

Input reaches the game only while a game window has focus. Outside a game the
controller navigates the library.

Touch is a click or drag on the touch screen. `ScreenLayout.pixel` maps the
pointer to a native pixel in every layout. A press must begin on the screen,
a drag is clamped to it, and the host latches a tap until a frame has sampled
it.

## Windows and displays

Game windows are ordinary resizable windows that letterbox their content.
Placement belongs to the user, to macOS, or to a tiling window manager.
Nothing in Folio depends on a particular one.

`FrameMemory` stores each window's frame under a key made of the set of
connected displays, each identified by the UUID from
`CGDisplayCreateUUIDFromDisplayID`, relative to the display the window was
on. A frame is always fitted into a display's visible area when restored, so
a window is never restored off screen.

When the set of displays changes, stored frames for the new set are applied.
If the display that held a game window is gone, Separate Windows falls back
to one window, and returns when the display does. When only resolution or
scaling changes, windows are moved as little as needed to stay visible. A
layout change rebuilds windows around the same frame source, so the game
keeps running.

### Fullscreen

Fullscreen is a borderless window covering one display, raised above the menu
bar only while Folio is active. The alternative is a macOS fullscreen Space.

| | Borderless | Native Space |
| --- | --- | --- |
| "Displays have separate Spaces" off | Each window fills its own display | The other displays go black |
| Two screens fullscreen on two displays | Yes, independently | Only with separate Spaces on |
| Transition | Instant | Animated, about a second |
| Mission Control, swipe between Spaces | Window stays on its desktop | Gets its own Space |
| Tiling window managers | Window stays resizable, so the manager fits it to its tile | Managers generally leave native fullscreen alone |

Showing two screens on two monitors is the point of the app, and the first
row rules native Spaces out for game windows. The library window uses native
fullscreen.

Under a tiling window manager a fullscreen game window fills its tile and not
the display, because the manager owns the geometry. Use the manager's own
fullscreen command for the whole display.

## Libretro environment

The host answers these environment calls. Everything else returns false,
which cores treat as unsupported.

| Call | Answer |
| --- | --- |
| `GET_SYSTEM_DIRECTORY`, `GET_SAVE_DIRECTORY`, `GET_CORE_ASSETS_DIRECTORY` | The core's folder under Application Support |
| `SET_PIXEL_FORMAT` | Accepts XRGB8888 only |
| `SET_ROTATION` | Accepts 0 only |
| `GET_CAN_DUPE`, `GET_JIT_CAPABLE` | True |
| `GET_VARIABLE_UPDATE`, `GET_FASTFORWARDING` | False |
| `GET_AUDIO_VIDEO_ENABLE` | Video and audio both on |
| `GET_CORE_OPTIONS_VERSION` | 2 |
| `SET_CORE_OPTIONS_V2`, `_V2_INTL`, `SET_CORE_OPTIONS`, `_INTL`, `SET_VARIABLES` | Records the defaults. Folio's own values win. |
| `GET_VARIABLE` | Folio's value, else the core's default |
| `GET_LOG_INTERFACE` | Writes to the core log |
| `GET_INPUT_BITMASKS`, `GET_INPUT_DEVICE_CAPABILITIES`, `GET_INPUT_MAX_USERS` | Joypad, analog and pointer for one user |
| `GET_LANGUAGE` | English |
| `SET_MESSAGE` | Logged and kept as the reason if the load then fails |
| `GET_CURRENT_SOFTWARE_FRAMEBUFFER` | A buffer of the reference frame size |
| `SET_SYSTEM_AV_INFO` | Updates the frame and sample rates |
| `SHUTDOWN` | Stops the session |
| `SET_HW_RENDER` | Accepted for Vulkan when a Vulkan library was given and loads. Refused otherwise, and always for OpenGL. |
| `SET_HW_RENDER_CONTEXT_NEGOTIATION_INTERFACE` | Kept, if it is the Vulkan one. Version 1 is used. |
| `GET_HW_RENDER_INTERFACE` | The Vulkan interface, once the device exists |
| `SET_GEOMETRY`, `SET_INPUT_DESCRIPTORS`, `SET_CONTROLLER_INFO`, `SET_SUPPORT_NO_GAME`, `SET_PERFORMANCE_LEVEL`, `SET_CORE_OPTIONS_DISPLAY`, `SET_CORE_OPTIONS_UPDATE_DISPLAY_CALLBACK`, `SET_SUPPORT_ACHIEVEMENTS`, `SET_SERIALIZATION_QUIRKS`, `SET_MINIMUM_AUDIO_LATENCY` | Accepted, nothing to do |

Deliberately unsupported: OpenGL contexts (see `docs/CORES.md`),
`SET_MEMORY_MAPS` (only cheats and achievements use it), the message
interface extension (melonDS DS sends a status message every frame when it is
available), rumble, sensors, the microphone, disk control and save states.

## Saves

The DS core exposes cartridge memory and the host owns the file, a raw `.sav`
beside the game, which is the format other emulators and flash carts use. If
the game's folder is read-only the save goes to
`Application Support/Folio/Saves` and an existing save beside the game is
copied there first.

- The file is read between `retro_load_game` and the first `retro_run`,
  which is when cores expect it.
- About once a second and at stop, the memory is compared with what was last
  written. If it changed, it is written to a temporary file in the same
  folder, fsynced and renamed over the save. A crash or a full disk cannot
  leave a partial save.
- Before replacing the file the host checks that it is the same file, with the
  same size and modification time, as when it was read. If something else
  changed it, Folio refuses to overwrite and asks.
- A save whose size is not what the game expects is left untouched and the
  game does not start.

Azahar manages 3DS saves itself, inside its folder under Application Support.

## Process isolation

Running each core in a helper process would contain core crashes, and would
allow a hung core to be killed. It was evaluated and not built.

What it would take: the host already keeps all cross-thread state in plain
atomics and fixed buffers, so the state could move into shared memory with
little change. The helper would be the same executable started in a host
mode, which keeps a single signed binary with the JIT entitlement. Frames
would be shared memory or an `IOSurface`, audio a shared ring, input a few
atomics. Control messages could be XPC or a pipe.

What it costs:

- Frame hand-off needs a cross-process wake-up or an `IOSurface`, where there
  is an atomic store today.
- Two processes to launch, monitor and tear down, and a new class of failure
  where they disagree.
- The time-constraint thread, App Nap and display-sleep assertions have to be
  held by the right process.
- XPC services are designed for bundled, sandboxed helpers. A re-exec of the
  main binary with shared memory fits better than `NSXPCConnection`.

Why not yet: there are now two kinds of frame to carry. Software frames are
CPU buffers. Frames from a Vulkan core are Metal textures that belong to the
process that made them, so a helper would have to draw into `IOSurface`s,
which `VK_EXT_metal_objects` can import, and the app would wrap the same
surfaces as textures. That is a contained change to `Vulkan.cpp` and
`FrameSource`, but it has not been built or measured. The in-process
mitigation is described in `docs/AUDIT.md`, finding C1.

## Data on disk

| Path | Contents |
| --- | --- |
| `~/Library/Application Support/Folio/Library.json` | Folders and game records |
| `~/Library/Application Support/Folio/Cores` | Installed cores |
| `~/Library/Application Support/Folio/Covers` | Covers the user chose |
| `~/Library/Application Support/Folio/Saves` | Saves for games in read-only folders |
| `~/Library/Application Support/Folio/melonDS DS`, `Azahar` | Each core's own data |
| `~/Library/Caches/Folio/BoxArt` | Downloaded box art, safe to delete |
| `~/Library/Logs/Folio/Core.log` | Log of the most recent game |
| `Folio.app/Contents/Frameworks/libMoltenVK.dylib` | MoltenVK, for the 3DS core's Vulkan renderer |
| Preferences, `local.folio.player` | Settings, bindings and window frames |

`App/Migration.swift` holds a data version and one step per change in stored
data. Steps run once, in order, and do nothing on a fresh install.

### Library identity

A game record has a random identifier, its path, size, modification time and
a fingerprint: the file size plus a SHA-256 of nine 64 KiB samples spread
across the file. Hashing whole multi-gigabyte images would make adding a
library on an external drive slow.

On each scan a file at a known path keeps its record. A file at a new path
takes over the record of a missing game with the same fingerprint, so titles
and covers follow games that are moved or renamed. A copy of a game that is
still present is a new game. Records without a file are kept, so a game on an
unplugged drive keeps its title and cover.
