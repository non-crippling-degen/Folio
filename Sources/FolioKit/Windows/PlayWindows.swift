// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import FolioCore

final class GameWindow: NSWindow {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { true }
}

/// The windows a running game is shown in.
///
/// Layout changes rebuild the windows around the same frame source, so the
/// game keeps running. Windows are ordinary resizable windows that letterbox
/// their content, which leaves placement to the user, macOS or a tiling
/// window manager.
///
/// Fullscreen is a borderless window covering one display rather than a
/// macOS fullscreen Space. With "Displays have separate Spaces" off, a native
/// fullscreen window blanks every other display, which would defeat showing
/// the two screens on two monitors. Each window can be fullscreen on its own
/// display independently.
final class PlayWindows: NSObject, NSWindowDelegate {
  private(set) var windows = [NSWindow]()
  let frames: FrameMemory
  /// Close button or Command-W on a game window.
  var onClose: (() -> Void)?
  /// Focus left the game windows.
  var onLoseFocus: (() -> Void)?

  private var game: Game?
  private var source: FrameSource?
  /// Frames to return to when leaving fullscreen.
  private var windowed = [ObjectIdentifier: NSRect]()
  /// Separate windows were replaced by one because a display went away.
  private var collapsed = false
  private static let style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]

  init(frames: FrameMemory) { self.frames = frames }

  var isShowing: Bool { !windows.isEmpty }
  func isFullscreen(_ window: NSWindow) -> Bool { windowed[ObjectIdentifier(window)] != nil }

  func show(_ game: Game, source: FrameSource) {
    self.game = game
    self.source = source
    collapsed = false
    arrange()
    if prefs.bool(forKey: "startFullscreen") { windows.forEach(toggleFullscreen) }
  }

  /// The user picked a layout. An explicit choice always wins over the
  /// automatic single-window fallback.
  func layoutChanged() {
    collapsed = false
    arrange()
  }

  /// Rebuilds the windows for the current layout and displays.
  func arrange() {
    guard let game, let source else { return }
    let fullscreen = windows.map(isFullscreen)
    close()
    var layout = Layout(rawValue: prefs.string(forKey: "layout") ?? "") ?? .stacked
    if layout == .split && collapsed { layout = .stacked }
    let system = game.system
    let gap = CGFloat(prefs.integer(forKey: "gap"))
    let arrangements = ScreenLayout.windows(layout, swap: prefs.bool(forKey: "swap"))
    // By default the first window goes to an external display and the second
    // stays on the other one.
    let screens = NSScreen.screens
    let external = screens.first { !Displays.isBuiltIn($0) } ?? screens.last
    let other = screens.first { $0 != external } ?? external
    for (index, arrangement) in arrangements.enumerated() {
      let split = arrangements.count > 1
      let title = split ? "\(game.title) · \(index == 0 ? "Primary" : "Secondary")" : game.title
      let id = "\(system.rawValue == "ds" ? "ds" : "3ds")" + (split ? "-split-\(index)" : layout.rawValue)
      let window = GameWindow(
        contentRect: NSRect(
          origin: .zero,
          size: ScreenLayout.contentSize(
            arrangement, sizes: source.sizes, gap: gap, scale: split ? 3 : 2)),
        styleMask: Self.style, backing: .buffered, defer: false)
      window.title = title
      window.identifier = NSUserInterfaceItemIdentifier(id)
      window.isReleasedWhenClosed = false
      window.isRestorable = false
      window.appearance = NSAppearance(named: .darkAqua)
      window.backgroundColor = .black
      window.contentMinSize = NSSize(width: 240, height: 176)
      window.contentView = ScreenView(system: system, source: source, arrangement: arrangement)
      window.delegate = self
      let known = frames.hasFrame(window)
      frames.restore(window, fallback: split ? (index == 0 ? external : other) : nil)
      if split, !known, screens.count == 1, let area = screens.first?.visibleFrame {
        // First time on a single display: put the two windows side by side.
        let width = min(window.frame.width, area.width / 2 - 14)
        let height = width * source.sizes[arrangement.screens[0]].height
          / source.sizes[arrangement.screens[0]].width + 32
        window.setFrame(
          NSRect(
            x: area.midX + (index == 0 ? -width - 5 : 5), y: area.midY - height / 2, width: width,
            height: height), display: true)
      }
      hookZoomButton(window)
      windows.append(window)
    }
    for (index, window) in windows.enumerated().reversed() {
      if index < fullscreen.count, fullscreen[index] { toggleFullscreen(window) }
      window.makeKeyAndOrderFront(nil)
    }
  }

  /// Closes the windows. The game is not affected.
  func close() {
    for window in windows {
      if !isFullscreen(window) { frames.remember(window) }
      frames.forget(window)
      window.delegate = nil
      window.orderOut(nil)
      window.contentView = nil
      window.close()
    }
    windows = []
    windowed.removeAll()
  }

  func end() {
    close()
    game = nil
    source = nil
  }

  // MARK: Fullscreen

  func toggleFullscreen(_ window: NSWindow) {
    let key = ObjectIdentifier(window)
    if let frame = windowed.removeValue(forKey: key) {
      window.level = .normal
      window.styleMask = Self.style
      window.setFrame(frame, display: true)
      hookZoomButton(window)
    } else if let screen = window.screen ?? NSScreen.main {
      frames.remember(window)
      windowed[key] = window.frame
      // Still resizable, so a tiling window manager that owns the window's
      // geometry can fit it to its tile instead of fighting over the frame.
      window.styleMask = [.borderless, .resizable]
      window.setFrame(screen.frame, display: true)
      raise(window)
    }
    window.makeKeyAndOrderFront(nil)
  }

  /// Fullscreen windows sit above the menu bar and Dock only while Folio is
  /// the active app, so switching to another app is never blocked.
  private func raise(_ window: NSWindow) {
    window.level =
      NSApp.isActive
      ? NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 1) : .normal
  }
  func activeChanged() { for window in windows where isFullscreen(window) { raise(window) } }

  /// The green button toggles Folio's fullscreen instead of a macOS Space.
  private func hookZoomButton(_ window: NSWindow) {
    let button = window.standardWindowButton(.zoomButton)
    button?.target = self
    button?.action = #selector(zoom(_:))
  }
  @objc private func zoom(_ sender: NSButton) { if let w = sender.window { toggleFullscreen(w) } }

  // MARK: Displays

  /// Displays were added, removed, rearranged or changed resolution.
  func displaysChanged(configurationChanged: Bool) {
    guard isShowing else { return }
    if configurationChanged {
      // If a display that held a game window is gone, fall back to a single
      // window. When it returns, the stored arrangement for that display set
      // applies again.
      let present = Set(NSScreen.screens.map(Displays.id))
      collapsed = windows.contains { window in
        frames.homes[ObjectIdentifier(window)].map { !present.contains($0) } ?? false
      }
      arrange()
    } else {
      // Same displays, new resolution or scaling: keep everything on screen.
      for window in windows {
        guard let screen = window.screen else { continue }
        window.setFrame(
          isFullscreen(window) ? screen.frame : FrameMemory.fit(window.frame, into: screen.visibleFrame),
          display: true)
      }
    }
  }

  // MARK: NSWindowDelegate

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    onClose?()
    return false
  }
  func windowDidMove(_ notification: Notification) {
    if let window = notification.object as? NSWindow, !isFullscreen(window) {
      frames.remember(window)
    }
  }
  func windowDidResize(_ notification: Notification) { windowDidMove(notification) }
  func windowDidResignKey(_ notification: Notification) {
    // Moving between the two game windows, for example by clicking the touch
    // screen, must not drop held keys. Only react when focus really left.
    DispatchQueue.main.async { [self] in
      if let key = NSApp.keyWindow, windows.contains(key) { return }
      onLoseFocus?()
    }
  }
}
