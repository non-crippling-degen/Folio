// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import FolioCore
import GameController
import SwiftUI

let app = AppDelegate()

public func runFolio() {
  let application = NSApplication.shared
  application.setActivationPolicy(.regular)
  application.delegate = app
  application.run()
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
  let m: Library = {
    Migration.run()
    return Library()
  }()
  let input = Input()
  let frames = FrameMemory()
  lazy var play = PlayWindows(frames: frames)
  var main: NSWindow!
  var settingsWindow: NSWindow?
  /// The running game and its session. Both are set once the core has loaded.
  var game: Game?
  var session: Session?
  /// A game is loading.
  var busy = false
  private var statsTimer: Timer?
  private var displayChange: DispatchWorkItem?
  private var stats = false
  private var statsTime = 0.0
  private var statsFrames: UInt64 = 0

  // MARK: Launch

  func applicationDidFinishLaunching(_ note: Notification) {
    buildMenu()
    m.reload()
    main = makeWindow(
      "Folio", id: "library", size: NSSize(width: 1090, height: 735),
      view: NSHostingView(rootView: LibraryView(m: m, input: input).ignoresSafeArea()))
    play.onClose = { [weak self] in self?.stop() }
    play.onLoseFocus = { [weak self] in self?.input.release() }
    input.gameHasFocus = { [weak self] in
      guard let self, self.game != nil, NSApp.isActive, let key = NSApp.keyWindow else {
        return false
      }
      return self.play.windows.contains(key)
    }
    input.analog = { [weak self] in self?.game?.system == .threeDS }
    input.onNavigate = { [weak self] in self?.navigate($0) }
    showLibrary()
    NSApp.activate(ignoringOtherApps: true)
    // A game that was still marked as running means the last launch ended
    // inside a core. Cartridge saves are written about once a second, so
    // little can have been lost.
    if CommandLine.arguments.contains("--check-ui") { prefs.removeObject(forKey: "playing") }
    if let title = prefs.string(forKey: "playing") {
      prefs.removeObject(forKey: "playing")
      m.failure =
        "Folio quit unexpectedly while playing \(title). Progress up to the last in-game save was kept. See \(Paths.coreLog.path) for details."
    }
    NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
      guard let self else { return event }
      return self.key(event)
    }
    if CommandLine.arguments.contains("--check-ui") {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.checkUI() }
    }
  }

  /// Opens the windows once and quits. Used by the build script as a smoke
  /// test that the app launches and Metal is usable.
  private func checkUI() {
    print(
      "Renderer: \(Renderer.shared.problem ?? "ready"). Library games: \(m.games.count). Displays: \(NSScreen.screens.count)."
    )
    settings()
    NSApp.terminate(nil)
  }

  // MARK: Menu

  private func buildMenu() {
    let bar = NSMenu()
    func add(_ title: String, _ rows: [(String, String, Selector?, Any?)]) -> NSMenu {
      let menu = NSMenu(title: title)
      for (title, key, action, value) in rows {
        guard let action else {
          menu.addItem(.separator())
          continue
        }
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
        item.representedObject = value
        // Standard actions travel the responder chain. Folio's own go here.
        if responds(to: action) { item.target = self }
      }
      let item = NSMenuItem()
      item.submenu = menu
      bar.addItem(item)
      return menu
    }
    _ = add(
      "Folio",
      [
        ("About Folio", "", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), nil),
        ("", "", nil, nil),
        ("Settings…", ",", #selector(settings), nil),
        ("", "", nil, nil),
        ("Hide Folio", "h", #selector(NSApplication.hide(_:)), nil),
        ("Hide Others", "", #selector(NSApplication.hideOtherApplications(_:)), nil),
        ("Show All", "", #selector(NSApplication.unhideAllApplications(_:)), nil),
        ("", "", nil, nil),
        ("Quit Folio", "q", #selector(NSApplication.terminate(_:)), nil),
      ])
    _ = add(
      "File",
      [
        ("Add Folder…", "o", #selector(addFolder), nil),
        ("Rescan", "r", #selector(rescan), nil),
        ("", "", nil, nil),
        ("Stop Game", ".", #selector(stop), nil),
        ("Close Window", "w", #selector(closeWindow), nil),
      ])
    _ = add(
      "Edit",
      [
        ("Cut", "x", #selector(NSText.cut(_:)), nil),
        ("Copy", "c", #selector(NSText.copy(_:)), nil),
        ("Paste", "v", #selector(NSText.paste(_:)), nil),
        ("Select All", "a", #selector(NSText.selectAll(_:)), nil),
      ])
    let view = add(
      "View",
      Layout.allCases.enumerated().map {
        ($1.rawValue, "\($0 + 1)", #selector(chooseLayout(_:)), $1.rawValue as Any?)
      } + [
        ("", "", nil, nil),
        ("Swap Screens", "s", #selector(swapScreens), nil),
        ("Show Performance", "i", #selector(togglePerformance), nil),
        ("", "", nil, nil),
        ("Toggle Fullscreen", "f", #selector(toggleFullscreen), nil),
      ])
    view.items.last?.keyEquivalentModifierMask = [.command, .control]
    let window = add(
      "Window",
      [
        ("Minimize", "m", #selector(NSWindow.performMiniaturize(_:)), nil),
        ("Zoom", "", #selector(NSWindow.performZoom(_:)), nil),
        ("", "", nil, nil),
        ("Library", "0", #selector(showLibrary), nil),
        ("", "", nil, nil),
        ("Bring All to Front", "", #selector(NSApplication.arrangeInFront(_:)), nil),
      ])
    NSApp.mainMenu = bar
    NSApp.windowsMenu = window
  }

  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    switch item.action {
    case #selector(chooseLayout(_:)):
      item.state = item.representedObject as? String == m.layout.rawValue ? .on : .off
    case #selector(swapScreens):
      item.state = prefs.bool(forKey: "swap") ? .on : .off
    case #selector(togglePerformance):
      item.state = stats ? .on : .off
    case #selector(stop):
      return game != nil
    default: break
    }
    return true
  }

  @objc func addFolder() { m.add() }
  @objc func rescan() { m.reload() }
  @objc func showLibrary() { main.makeKeyAndOrderFront(nil) }
  @objc func closeWindow() {
    if let window = NSApp.keyWindow, play.windows.contains(window) {
      stop()
    } else {
      NSApp.keyWindow?.performClose(nil)
    }
  }
  @objc func chooseLayout(_ item: NSMenuItem) {
    guard let layout = (item.representedObject as? String).flatMap(Layout.init) else { return }
    if m.layout == layout { play.layoutChanged() } else { m.layout = layout }
  }
  @objc func swapScreens() {
    prefs.set(!prefs.bool(forKey: "swap"), forKey: "swap")
    play.arrange()
  }
  @objc func toggleFullscreen() {
    guard let window = NSApp.keyWindow else { return }
    if play.windows.contains(window) {
      play.toggleFullscreen(window)
    } else {
      window.toggleFullScreen(nil)
    }
  }
  @objc func togglePerformance() {
    stats.toggle()
    for window in play.windows { window.title = window.title.components(separatedBy: "  |  ")[0] }
    statsTimer?.invalidate()
    statsTimer = nil
    if stats {
      statsTime = ProcessInfo.processInfo.systemUptime
      statsFrames = folioFrameCount()
      let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.updateStats() }
      RunLoop.main.add(timer, forMode: .common)
      statsTimer = timer
    }
  }

  private func updateStats() {
    let now = ProcessInfo.processInfo.systemUptime
    guard stats, game != nil, now > statsTime else { return }
    let frames = folioFrameCount()
    let rate = Double(frames &- statsFrames) / (now - statsTime)
    for window in play.windows {
      window.title =
        window.title.components(separatedBy: "  |  ")[0]
        + String(
          format: "  |  %.1f FPS · %@ · %llu audio underruns", rate, session?.renderer ?? "",
          folioAudioUnderruns())
    }
    statsFrames = frames
    statsTime = now
  }

  // MARK: Windows

  func makeWindow(_ title: String, id: String, size: NSSize, view: NSView) -> NSWindow {
    let window = GameWindow(
      contentRect: NSRect(origin: .zero, size: size),
      styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered,
      defer: false)
    window.title = title
    window.identifier = NSUserInterfaceItemIdentifier(id)
    window.isReleasedWhenClosed = false
    window.isRestorable = false
    window.appearance = NSAppearance(named: .darkAqua)
    window.contentView = view
    window.backgroundColor = .black
    if id == "library" {
      window.styleMask.insert(.fullSizeContentView)
      window.titleVisibility = .hidden
      window.titlebarAppearsTransparent = true
      window.contentMinSize = NSSize(width: 710, height: 460)
    } else {
      window.contentMinSize = NSSize(width: 480, height: 410)
    }
    frames.restore(window)
    window.delegate = self
    return window
  }

  @objc func settings() {
    if settingsWindow == nil {
      settingsWindow = makeWindow(
        "Settings", id: "settings", size: NSSize(width: 562, height: 604),
        view: NSHostingView(rootView: SettingsView(m: m, input: input)))
    }
    settingsWindow?.makeKeyAndOrderFront(nil)
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if sender == settingsWindow {
      input.listening = nil
      input.monitor.watching = false
      frames.remember(sender)
      settingsWindow = nil
    }
    return true
  }
  func windowDidMove(_ notification: Notification) {
    if let window = notification.object as? NSWindow { frames.remember(window) }
  }
  func windowDidResize(_ notification: Notification) { windowDidMove(notification) }

  func applicationDidBecomeActive(_ notification: Notification) {
    play.activeChanged()
    m.reloadIfStale()
  }
  func applicationDidResignActive(_ notification: Notification) {
    play.activeChanged()
    input.release()
  }

  func applicationDidChangeScreenParameters(_ notification: Notification) {
    // Displays come and go in several steps, notably on wake. Act once they
    // have settled.
    displayChange?.cancel()
    let task = DispatchWorkItem { [weak self] in
      guard let self, self.main != nil else { return }
      let changed = self.frames.signature != Displays.signature
      self.frames.restoring = true
      self.frames.signature = Displays.signature
      for window in [self.main, self.settingsWindow].compactMap({ $0 })
      where !window.styleMask.contains(.fullScreen) {
        if changed {
          self.frames.restore(window)
        } else if let screen = window.screen {
          window.setFrame(FrameMemory.fit(window.frame, into: screen.visibleFrame), display: true)
        }
      }
      self.play.displaysChanged(configurationChanged: changed)
      self.frames.restoring = false
    }
    displayChange = task
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: task)
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    showLibrary()
    return true
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    if busy { return .terminateCancel }
    stop()
    if game != nil { return .terminateCancel }
    frames.remember(main)
    if let settingsWindow { frames.remember(settingsWindow) }
    return .terminateNow
  }

  // MARK: Playing

  func play(_ g: Game) {
    if busy { return }
    if game == g {
      play.windows.first?.makeKeyAndOrderFront(nil)
      return
    }
    if game != nil {
      stop()
      if game != nil { return }
    }
    guard g.system.core.isInstalled else {
      settings()
      m.failure = "Install the \(g.system.core.name) core in Settings to play \(g.system.name) games."
      return
    }
    guard Renderer.shared.problem == nil, let source = FrameSource(system: g.system) else {
      m.failure = Renderer.shared.problem ?? "The picture could not be set up."
      return
    }
    busy = true
    m.selected = g
    let session = Session(game: g)
    session.onHalt = { [weak self, weak session] message in
      guard let self, let session, self.session === session else { return }
      self.stop()
      if let message, self.game == nil {
        self.m.failure = "\(message) See \(Paths.coreLog.path) for details."
      }
    }
    main.title = "Loading " + g.title
    session.boot { [self] failure in
      busy = false
      main.title = "Folio"
      if let failure {
        m.failure = failure
        return
      }
      self.session = session
      game = g
      prefs.set(g.title, forKey: "playing")
      statsTime = ProcessInfo.processInfo.systemUptime
      statsFrames = 0
      play.show(g, source: source)
    }
  }

  @objc func stop() {
    guard game != nil, let session else { return }
    if !session.shutdown() {
      let alert = NSAlert()
      alert.messageText = "The save could not be written"
      alert.informativeText =
        "The save file was changed by something else, or its folder is unavailable. Restore access and try again, or discard the progress made since the last successful save."
      alert.addButton(withTitle: "Keep Open")
      alert.addButton(withTitle: "Discard Changes")
      if alert.runModal() != .alertSecondButtonReturn { return }
      _ = session.shutdown(discard: true)
    }
    play.end()
    input.release()
    self.session = nil
    game = nil
    prefs.removeObject(forKey: "playing")
    showLibrary()
  }

  // MARK: Keyboard and controller navigation

  private func key(_ e: NSEvent) -> NSEvent? {
    guard let w = NSApp.keyWindow else { return e }
    let down = e.type == .keyDown
    if e.keyCode == 53 && down {
      if input.listening != nil {
        input.listening = nil
      } else if play.isFullscreen(w) {
        play.toggleFullscreen(w)
      } else if w == main, m.detail != nil {
        m.detail = nil
      } else {
        return e
      }
      return nil
    }
    if e.modifierFlags.contains(.command) { return e }
    if input.key(e.keyCode, down: down) { return nil }
    if w == main, down, m.onboarded, !(w.firstResponder is NSTextView), let g = m.selected {
      switch e.keyCode {
      case 36: play(g)
      case 49: m.detail = g
      case 123: m.move(by: -1)
      case 124: m.move(by: 1)
      case 125: m.move(by: m.columns(width: main.frame.width))
      case 126: m.move(by: -m.columns(width: main.frame.width))
      default: return e
      }
      return nil
    }
    return e
  }

  /// Controller buttons pressed while the library has focus.
  private func navigate(_ pressed: Set<Control>) {
    guard main.isKeyWindow, m.onboarded, let g = m.selected else { return }
    if pressed.contains(.a) {
      play(g)
    } else if pressed.contains(.b) {
      m.detail = nil
    } else if pressed.contains(.right) {
      m.move(by: 1)
    } else if pressed.contains(.left) {
      m.move(by: -1)
    } else if pressed.contains(.down) {
      m.move(by: m.columns(width: main.frame.width))
    } else if pressed.contains(.up) {
      m.move(by: -m.columns(width: main.frame.width))
    }
  }
}
