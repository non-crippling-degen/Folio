// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit

enum Displays {
  /// A stable identifier that survives reboots and reconnection.
  static func id(_ screen: NSScreen) -> String {
    let number =
      (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
      .uint32Value ?? 0
    if let uuid = CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue() {
      return CFUUIDCreateString(nil, uuid) as String
    }
    return screen.localizedName
  }
  static func isBuiltIn(_ screen: NSScreen) -> Bool {
    let number =
      (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
      .uint32Value ?? 0
    return CGDisplayIsBuiltin(number) != 0
  }
  /// Identifies the set of connected displays.
  static var signature: String { NSScreen.screens.map(id).sorted().joined(separator: "_") }
  static func screen(_ id: String) -> NSScreen? { NSScreen.screens.first { self.id($0) == id } }
}

/// Remembers where windows were, separately for every set of connected
/// displays, as a display identifier plus a frame relative to that display.
final class FrameMemory {
  /// The display set frames are currently stored under.
  var signature = Displays.signature
  /// Set while windows are being moved programmatically.
  var restoring = false
  /// The display each window was last seen on.
  private(set) var homes = [ObjectIdentifier: String]()

  func key(_ window: NSWindow) -> String {
    "frame.\(signature).\(window.identifier?.rawValue ?? "")"
  }
  func hasFrame(_ window: NSWindow) -> Bool { prefs.object(forKey: key(window)) != nil }
  func forget(_ window: NSWindow) { homes[ObjectIdentifier(window)] = nil }

  func remember(_ window: NSWindow) {
    // While displays are changing macOS moves windows around by itself.
    // Those frames must not replace the ones the user chose.
    guard !restoring, !window.styleMask.contains(.fullScreen), let screen = window.screen,
      signature == Displays.signature
    else { return }
    let frame = window.frame.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
    prefs.set([Displays.id(screen), NSStringFromRect(frame)], forKey: key(window))
    homes[ObjectIdentifier(window)] = Displays.id(screen)
  }

  /// Puts the window back where it was for the current displays, or centres
  /// it on `fallback`. The result is always fully on a connected display.
  func restore(_ window: NSWindow, fallback: NSScreen? = nil) {
    let stored = prefs.stringArray(forKey: key(window))
    guard
      let screen = stored?.first.flatMap(Displays.screen) ?? fallback ?? NSScreen.main
        ?? NSScreen.screens.first
    else { return }
    var frame = window.frame
    frame.origin = CGPoint(
      x: screen.visibleFrame.midX - frame.width / 2, y: screen.visibleFrame.midY - frame.height / 2)
    if let stored, stored.count == 2, Displays.screen(stored[0]) != nil {
      frame = NSRectFromString(stored[1]).offsetBy(dx: screen.frame.minX, dy: screen.frame.minY)
    }
    window.setFrame(Self.fit(frame, into: screen.visibleFrame), display: true)
    homes[ObjectIdentifier(window)] = Displays.id(screen)
  }

  /// Shrinks and moves `frame` as little as needed to lie inside `area`.
  static func fit(_ frame: NSRect, into area: NSRect) -> NSRect {
    var r = frame
    r.size.width = min(area.width, r.width)
    r.size.height = min(area.height, r.height)
    r.origin.x = max(area.minX, min(area.maxX - r.width, r.minX))
    r.origin.y = max(area.minY, min(area.maxY - r.height, r.minY))
    return r
  }
}
