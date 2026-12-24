# Cores

What Folio relies on in each core, checked against the cores' sources:
melonDS DS 1.4.0 and the Azahar libretro core as built by the Libretro build
server, which reports itself as Azahar 2127.1.1. Recheck this page when
updating to a new core version.

Cores are installed by the user from Settings, either downloaded from
`https://buildbot.libretro.com/nightly/apple/osx/arm64/latest/` or chosen from
disk. Folio verifies that the file is an arm64 library and signs it ad hoc so
macOS will load it. Cores are not part of Folio and are not in this
repository.

## melonDS DS

| | |
| --- | --- |
| File | `melondsds_libretro.dylib` |
| Licence | GPL-3.0-or-later |
| Frame | 256 x 384 XRGB8888, top screen above bottom, with the options below |
| Timing | 59.8261 fps, 32728.498 Hz |
| Game | Read into memory by the host. The core copies it. |
| Save | `RETRO_MEMORY_SAVE_RAM`, managed by the host |

Options Folio sets, and why:

| Option | Value | Reason |
| --- | --- | --- |
| `melonds_screen_layout1` | `top-bottom` | One fixed frame Folio can cut in two |
| `melonds_number_of_screen_layouts` | `1` | Stops R3 cycling to a layout Folio does not expect |
| `melonds_screen_gap` | `0` | The gap is Folio's to draw |
| `melonds_secondary_screen_scale` | `100` | Keeps both screens native size |
| `melonds_show_current_layout` | `disabled` | No overlay in the picture |
| `melonds_show_cursor` | `disabled` | The Mac pointer is the stylus |
| `melonds_render_mode` | `software` | See Hardware rendering |
| `melonds_jit_enable` | `enabled` | |
| `melonds_touch_mode` | `touch` | Pointer input only, no joystick cursor |
| `melonds_console_mode` | `ds` | DSi mode needs firmware files |
| `melonds_boot_mode` | `direct` | Skips the firmware menu |
| `melonds_sysfile_mode` | `builtin` | No BIOS files needed |
| `melonds_show_bios_warnings` | `disabled` | |
| `melonds_homebrew_sdcard` | `disabled` | |
| `melonds_network_mode` | `disabled` | |
| `melonds_mic_input` | `silence` | Folio does not capture the microphone |

Behaviour worth knowing:

- The save buffer is installed into the emulated cartridge on the first
  `retro_run`. The host fills it between load and that first run, and asks
  for the pointer again on every flush.
- The pointer device spans the whole 256 x 384 frame and clamps, so a press
  above the bottom screen would land on its top edge. Folio only sends
  presses that start on the touch screen.
- Configuration problems, such as an encrypted game, are drawn as an error
  screen while `retro_load_game` returns true. The environment variable
  `MELONDSDS_SKIP_ERROR_SCREEN` makes the load fail with a message instead,
  and Folio sets it.
- When the frontend offers the message interface extension, the core sends a
  status message every frame. Folio does not offer it.
- The core installs SIGSEGV and SIGBUS handlers for its JIT.
- L2 with Y closes and opens the lid. L3 is the microphone button.
- It writes `wfcsettings.bin` in its folder under Application Support.

## Azahar

| | |
| --- | --- |
| File | `azahar_libretro.dylib` |
| Licence | GPL-3.0-or-later |
| Frame | Top screen 400 x 240, bottom screen 320 x 240 at (40, 240). In software, one 400 x 480 XRGB8888 frame. With Vulkan, one image of that arrangement multiplied by the internal resolution. |
| Timing | 60 fps reported, 32728 Hz |
| Game | Opened by path. Folio lists `3ds`, `3dsx`, `cci`, `cxi`, `zcci`, `zcxi` and `z3dsx`. The core also accepts `app`, `axf`, `bcci`, `bcxi` and `elf`. |
| Save | Kept by the core in `Azahar/` under its save directory. No `SAVE_RAM`. |

Option names keep the `citra_` prefix.

| Option | Value | Reason |
| --- | --- | --- |
| `citra_graphics_api` | `Vulkan`, or `Software` | Vulkan when MoltenVK is present and the setting is on. See Hardware rendering. |
| `citra_layout_option` | `default` | Top above bottom |
| `citra_swap_screen` | `Top` | Swapping is Folio's job |
| `citra_resolution_factor` | `1` to `10` | The internal resolution setting, with Vulkan. Always `1` in software. |
| `citra_use_cpu_jit` | `enabled` | |
| `citra_enable_touch_touchscreen` | `enabled` | Pointer device drives the touch screen |
| `citra_enable_mouse_touchscreen` | `disabled` | |
| `citra_analog_function` | `c_stick` | Otherwise the right stick moves a pointer and R3 presses the touch screen |
| `citra_enable_motion` | `disabled` | |
| `citra_input_type` | `none` | |

Behaviour worth knowing:

- Encrypted games are refused: the core sends a message and `retro_load_game`
  returns false. Folio shows that message.
- With Vulkan the game is not loaded by `retro_load_game` but inside
  `context_reset`, which has no return value. The only sign of a failure
  there is the message the core sends, so the host treats a message during
  `context_reset` as a failed load.
- The software renderer draws both screens one row too low: the top row of
  each screen is drawn twice and the bottom row is lost. Measured with
  `Tools/test-pattern`. The Vulkan renderer does not do this.
- The core's log callback is called from its own thread, with the finished
  message as the format string.
- L3 is the Home button and also swaps screens inside the core.
- The CPU JIT, dynarmic, sets a process-wide Mach exception port.

## Hardware rendering

**Azahar** draws with Vulkan when it can, and in software otherwise. melonDS
DS always draws in software.

The macOS build of Azahar has no OpenGL renderer. `citra_graphics_api`
accepts `Auto`, `Vulkan` and `Software`, and anything but `Software` means
Vulkan. With Vulkan the core calls `RETRO_ENVIRONMENT_SET_HW_RENDER` for
`RETRO_HW_CONTEXT_VULKAN` and fails to load if that is refused. It is
compiled against the Vulkan headers but links no Vulkan library, so the
frontend supplies one.

What Folio supplies:

- **MoltenVK, without the Vulkan loader.** MoltenVK exports
  `vkGetInstanceProcAddr` itself, which is all the core and the host need. The
  loader would add a second library and a manifest file to find one driver,
  and nothing Folio uses. MoltenVK is Apache-2.0, which GPL-3.0 allows.
- **It is fetched at build time, not committed.** `Scripts/fetch-moltenvk.sh`
  downloads the official 1.4.2 release once, checks it against a pinned
  SHA-256 and `Scripts/build-app.sh` puts the library in the app's
  `Frameworks` folder. A build is then the same for everyone and the app
  needs nothing installed. Asking each user to install MoltenVK would make
  the fast renderer something most people never get. `FOLIO_MOLTENVK` names
  another copy for the build script, for `folio-bench` and for the app. A
  build run without one, `swift run` for example, uses Homebrew's if it is
  there. With no MoltenVK at all, 3DS games are drawn in software.
- **Context negotiation, version 1.** The host creates the instance with the
  application info the core gives, and the core's `create_device` creates the
  device, so the core enables the extensions and features its renderer wants.
  The host asks it to add `VK_EXT_metal_objects`. The core fills in version 2
  of the structure but only the version 1 entries, and the host does not
  answer `GET_HW_RENDER_CONTEXT_NEGOTIATION_INTERFACE_SUPPORT`, which by the
  interface's rules means version 1.
- **`retro_hw_render_interface_vulkan`, version 5.** Instance, device, queue
  and its family, `set_image`, `set_command_buffers`, `set_signal_semaphore`
  and the queue lock are real. There is one sync index and
  `wait_sync_index` returns at once, because the host has finished with a
  frame before the core's video callback returns.

How a frame gets to the screen:

1. The core draws both screens into one image of its own and calls
   `set_image`, then the video callback. It has a single output image and
   draws the next frame into the same one.
2. The host copies each screen out of that image into an image of its own
   with `vkCmdCopyImage`. It keeps one image per screen in a rotation of
   four, the same rotation software frames use, and created them with
   `VkExportMetalObjectCreateInfoEXT`.
3. The host waits for that copy on a fence, then publishes the buffer.
4. The app takes each image's `MTLTexture` with `vkExportMetalObjectsEXT`
   and draws it with the renderer it uses for software frames.

Nothing is read back to the CPU. The copy is there for two reasons. Folio's
views draw on the main thread whenever a display refreshes, independent of
emulation, so they cannot be handed an image the core is about to draw over.
And exporting the core's own image as a texture is only defined for an image
created for export, which the core's is not. The wait is there because the
app draws with its own Metal queue, and Metal does not order one queue
against another.

Touch is unaffected by the internal resolution. The host still describes the
stylus as a position in the whole frame, and the core scales that to whatever
size it is drawing at.

If Vulkan cannot start, because MoltenVK is missing or broken, the device
cannot be created or the core's renderer fails, Folio opens the game again
with the software renderer and says that it did. A game the core cannot load
at all fails both times and its own message is shown.

Not built: negotiation version 2, the `SET_VIDEO_VIEWS` call newer Azahar
sources use to tell the frontend where the screens are, a change of internal
resolution while a game runs, shader cache management and per-game settings.

**melonDS DS.** Its OpenGL renderer asks for `RETRO_HW_CONTEXT_OPENGL_CORE`
3.2 and needs `get_proc_address`, because the library does not link OpenGL
itself. Hosting it means creating a CGL 3.2 core context, rendering into an
`IOSurface`-backed framebuffer and sharing that with Metal. OpenGL is
deprecated on macOS. The compute renderer is compiled out on Apple platforms.
The software renderer runs at about fourteen times real time on Apple
Silicon, so the gain would be higher internal resolution, not speed. The host
refuses `SET_HW_RENDER` for anything but Vulkan and the core falls back to
software by itself.

## Measured

`folio-bench run <core> ds <game> 3600`, melonDS DS 1.4.0, software renderer,
JIT on, Apple Silicon, unthrottled:

| | |
| --- | --- |
| Speed | 873 fps, 14.6 times real time |
| Frame time | mean 1.14 ms, median 1.11 ms, 99th percentile 2.41 ms, worst 12.6 ms |
| Under the hardened runtime | 871 fps |

`folio-bench run <core> 3ds TestPattern.3dsx 3600`, Azahar 2127.1.1,
MoltenVK 1.4.2 as installed by Homebrew, release build, unthrottled. The
official release the build fetches measured the same within noise: 2252 fps
native and 2695 fps at 3x. The
program is `Tools/test-pattern`, which draws a fixed picture and no 3D, so
these numbers are the cost of getting a frame from the core to a texture and
not the speed of a game:

| Renderer | Speed | Frame time: mean, median, 99th percentile |
| --- | --- | --- |
| Software | 1584 fps | 630, 564, 593 µs |
| Vulkan, native | 2089 fps | 477, 383, 523 µs |
| Vulkan, 3x | 2615 fps | 381, 316, 499 µs |
| Vulkan, 5x | 2680 fps | 372, 282, 516 µs |
| Vulkan, 10x | 1765 fps | 565, 476, 740 µs |

The Vulkan frame time includes the copy into the host's images and the wait
for the GPU.

No commercial 3DS game has been run or measured, with either renderer. The
reason for the Vulkan renderer is games that are too slow in software, and
that gain is not yet a measured number.
