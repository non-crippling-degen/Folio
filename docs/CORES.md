# Cores

What Folio relies on in each core, checked against the cores' sources:
melonDS DS 1.4.0 and the Azahar libretro core as built by the Libretro build
server. Recheck this page when updating to a new core version.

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
| Frame | 400 x 480 XRGB8888 with the software renderer: top screen 400 x 240, bottom screen 320 x 240 at (40, 240) |
| Timing | 60 fps reported, 32728 Hz |
| Game | Opened by path. Folio lists `3ds`, `3dsx`, `cci`, `cxi`, `zcci`, `zcxi` and `z3dsx`. The core also accepts `app`, `axf`, `bcci`, `bcxi` and `elf`. |
| Save | Kept by the core in `Azahar/` under its save directory. No `SAVE_RAM`. |

Option names keep the `citra_` prefix.

| Option | Value | Reason |
| --- | --- | --- |
| `citra_graphics_api` | `Software` | The only renderer Folio can host. See below. |
| `citra_layout_option` | `default` | Top above bottom |
| `citra_swap_screen` | `Top` | Swapping is Folio's job |
| `citra_resolution_factor` | `1` | Native size |
| `citra_use_cpu_jit` | `enabled` | |
| `citra_enable_touch_touchscreen` | `enabled` | Pointer device drives the touch screen |
| `citra_enable_mouse_touchscreen` | `disabled` | |
| `citra_analog_function` | `c_stick` | Otherwise the right stick moves a pointer and R3 presses the touch screen |
| `citra_enable_motion` | `disabled` | |
| `citra_input_type` | `none` | |

Behaviour worth knowing:

- Encrypted games are refused: the core sends a message and `retro_load_game`
  returns false. Folio shows that message.
- The core's log callback is called from its own thread, with the finished
  message as the format string.
- L3 is the Home button and also swaps screens inside the core.
- The CPU JIT, dynarmic, sets a process-wide Mach exception port.

## Hardware rendering

Both cores are forced to their software renderers. That was a decision made
from the cores' sources, not an assumption.

**Azahar.** The macOS build has no OpenGL renderer. `citra_graphics_api`
accepts `Auto`, `Vulkan` and `Software`, and `Auto` means Vulkan. With Vulkan
the core calls `RETRO_ENVIRONMENT_SET_HW_RENDER` for
`RETRO_HW_CONTEXT_VULKAN` and fails to load if that is refused. There is no
fallback unless the option is exactly `Software`. The core is compiled
against Vulkan headers but links no loader, so the frontend must supply:

- A Vulkan loader and MoltenVK, bundled with the app. MoltenVK is Apache-2.0,
  which GPL-3.0 allows.
- `retro_hw_render_context_negotiation_interface_vulkan`. The core uses
  version 1 and `create_device`.
- `retro_hw_render_interface_vulkan`: the instance, device, queue and its
  index, `set_image`, the sync index calls, the queue lock and
  `set_command_buffers`.
- Presentation of the `VkImage` the core hands over. On macOS that means a
  second Vulkan swapchain on a `CAMetalLayer`, or exporting the image as a
  Metal texture through MoltenVK and drawing it with the existing renderer.

The game loads inside `context_reset`, so load errors arrive late. This is
the work that would make demanding 3DS games playable, and it is the largest
open item. It also changes the frame path from shared CPU memory to GPU
images, which is why process isolation waits for it.

**melonDS DS.** Its OpenGL renderer asks for `RETRO_HW_CONTEXT_OPENGL_CORE`
3.2 and needs `get_proc_address`, because the library does not link OpenGL
itself. Hosting it means creating a CGL 3.2 core context, rendering into an
`IOSurface`-backed framebuffer and sharing that with Metal. OpenGL is
deprecated on macOS. The compute renderer is compiled out on Apple platforms.
The software renderer runs at about fourteen times real time on Apple
Silicon, so the gain would be higher internal resolution, not speed. If
`SET_HW_RENDER` is refused the core falls back to software by itself.

Internal resolution above native, shader caches and per-game renderer
settings all depend on one of the above and are not implemented.

## Measured

`folio-bench run <core> ds <game> 3600`, melonDS DS 1.4.0, software renderer,
JIT on, Apple Silicon, unthrottled:

| | |
| --- | --- |
| Speed | 873 fps, 14.6 times real time |
| Frame time | mean 1.14 ms, median 1.11 ms, 99th percentile 2.41 ms, worst 12.6 ms |
| Under the hardened runtime | 871 fps |

No 3DS game has been measured.
