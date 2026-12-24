// SPDX-License-Identifier: GPL-3.0-or-later
import FolioCore
import Foundation

/// Everything Folio needs to know about one Libretro core. Core-specific
/// behaviour lives here as data, so the host and the frontend stay generic.
struct CoreProfile {
  let name: String
  /// File name on the Libretro build server and in the Cores folder.
  let file: String
  /// Substring the core's reported library name must contain.
  let nameMatch: String
  /// Folder under Application Support given to the core as its system and
  /// save directory.
  let folder: String
  /// The frame the core draws at native resolution and where each console
  /// screen sits inside it.
  let reference: (width: Int32, height: Int32)
  let screens: [FolioRect]
  let touchScreen: Int32
  /// The host loads and writes a raw cartridge save. Otherwise the core keeps
  /// saves in its own directory.
  let hostManagedSave: Bool
  let options: [String: String]
  /// For a core Folio can run with its Vulkan renderer: the options that
  /// select it in place of those in `options`, and the option that holds the
  /// internal resolution as a whole multiple of native, up to `maxScale`.
  let hardware: (options: [String: String], scale: String, maxScale: Int)?
  /// Environment variables set before the core loads.
  let environment: [String: String]

  var url: URL { Paths.cores.appendingPathComponent(file) }
  var isInstalled: Bool { files.fileExists(atPath: url.path) }
  var dataFolder: URL {
    let url = Paths.support.appendingPathComponent(folder, isDirectory: true)
    try? files.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }
}

enum System: String, CaseIterable, Codable {
  case ds, threeDS

  var name: String { self == .ds ? "Nintendo DS" : "Nintendo 3DS" }
  var short: String { self == .ds ? "DS" : "3DS" }
  var extensions: [String] {
    self == .ds ? ["nds", "dsi", "ids"] : ["3ds", "cci", "cxi", "3dsx", "zcci", "zcxi", "z3dsx"]
  }
  static func of(_ url: URL) -> System? {
    let ext = url.pathExtension.lowercased()
    return allCases.first { $0.extensions.contains(ext) }
  }

  /// Native size of each screen in pixels, top first.
  var screens: [CGSize] {
    core.screens.map { CGSize(width: Int($0.width), height: Int($0.height)) }
  }

  var core: CoreProfile { self == .ds ? Self.melonDS : Self.azahar }

  // Option keys and values below were checked against melonDS DS 1.4.0 and
  // the Azahar libretro core (retroarch-live). See docs/CORES.md.
  private static let melonDS = CoreProfile(
    name: "melonDS DS", file: "melondsds_libretro.dylib", nameMatch: "melonds",
    folder: "melonDS DS", reference: (256, 384),
    screens: [
      FolioRect(x: 0, y: 0, width: 256, height: 192),
      FolioRect(x: 0, y: 192, width: 256, height: 192),
    ],
    touchScreen: 1, hostManagedSave: true,
    options: [
      // One fixed stacked frame that Folio cuts into two screens.
      "melonds_screen_layout1": "top-bottom",
      "melonds_number_of_screen_layouts": "1",
      "melonds_screen_gap": "0",
      "melonds_secondary_screen_scale": "100",
      "melonds_show_current_layout": "disabled",
      "melonds_render_mode": "software",
      "melonds_jit_enable": "enabled",
      "melonds_touch_mode": "touch",
      "melonds_show_cursor": "disabled",
      "melonds_console_mode": "ds",
      "melonds_boot_mode": "direct",
      "melonds_sysfile_mode": "builtin",
      "melonds_show_bios_warnings": "disabled",
      "melonds_homebrew_sdcard": "disabled",
      "melonds_network_mode": "disabled",
      "melonds_mic_input": "silence",
    ],
    hardware: nil,
    // Makes problems such as an encrypted ROM fail the load with a message
    // instead of drawing an error screen Folio cannot tell from a game.
    environment: ["MELONDSDS_SKIP_ERROR_SCREEN": "1"])

  private static let azahar = CoreProfile(
    name: "Azahar", file: "azahar_libretro.dylib", nameMatch: "azahar", folder: "Azahar",
    reference: (400, 480),
    screens: [
      FolioRect(x: 0, y: 0, width: 400, height: 240),
      FolioRect(x: 40, y: 240, width: 320, height: 240),
    ],
    touchScreen: 1, hostManagedSave: false,
    options: [
      // The macOS build has no OpenGL renderer. Any value other than
      // "Software" selects Vulkan, and the load then fails unless the host
      // provides it. `hardware` below is what a session uses when it can.
      "citra_graphics_api": "Software",
      "citra_layout_option": "default",
      "citra_swap_screen": "Top",
      "citra_resolution_factor": "1",
      "citra_use_cpu_jit": "enabled",
      "citra_enable_touch_touchscreen": "enabled",
      "citra_enable_mouse_touchscreen": "disabled",
      // Keeps the right stick a plain C-Stick. Otherwise it moves a pointer
      // and R3 presses the touch screen.
      "citra_analog_function": "c_stick",
      "citra_enable_motion": "disabled",
      "citra_input_type": "none",
    ],
    hardware: (["citra_graphics_api": "Vulkan"], "citra_resolution_factor", 10),
    environment: [:])
}
