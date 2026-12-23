// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import FolioCore
import GameController
import SwiftUI

let dsURL = support.appendingPathComponent("melondsds_libretro.dylib")
let app = App()
final class App: NSObject, NSApplicationDelegate, NSWindowDelegate {
  let m = Library()
  var main: NSWindow!
  var settingsWindow: NSWindow?
  var game: Game?
  var engine = Engine()
  var panels = [Panel]()
  var windows = [NSWindow]()
  var keyboard = Set<Int>()
  var signature = ""
  var refresh: Timer?
  var changes: DispatchWorkItem?
  var busy = false
  var fallback = false
  var stats = false
  var lastCheck = 0.0
  var previousFrames: UInt64 = 0
  var restoring = false
  var normal = [ObjectIdentifier: NSRect]()

  var screens: [NSScreen] { NSScreen.screens }
  func display(_ s: NSScreen) -> String {
    let n =
      (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    if let uuid = CGDisplayCreateUUIDFromDisplayID(n)?.takeRetainedValue() {
      return CFUUIDCreateString(nil, uuid) as String
    }
    return s.localizedName
  }
  func signatureNow() -> String { screens.map(display).sorted().joined(separator: "_") }
  func menu() {
    let bar = NSMenu()
    func group(_ name: String, _ rows: [(String, String, Selector)]) {
      let sub = NSMenu(title: name)
      for (title, key, sel) in rows {
        let item = sub.addItem(withTitle: title, action: sel, keyEquivalent: key)
        item.target = self
      }
      let item = NSMenuItem()
      item.submenu = sub
      bar.addItem(item)
    }
    group("Folio", [("Settings…", ",", #selector(settings)), ("Quit Folio", "q", #selector(quit))])
    group(
      "File",
      [
        ("Add Folder…", "o", #selector(add)), ("Rescan", "r", #selector(reload)),
        ("Show Library", "0", #selector(show)), ("Stop Game", ".", #selector(stop)),
        ("Close Window", "w", #selector(closeKey)),
      ])
    let edit = NSMenu(title: "Edit")
    for (t, k, a) in [
      ("Cut", "x", "cut:"), ("Copy", "c", "copy:"), ("Paste", "v", "paste:"),
      ("Select All", "a", "selectAll:"),
    ] { edit.addItem(withTitle: t, action: NSSelectorFromString(a), keyEquivalent: k) }
    let e = NSMenuItem()
    e.submenu = edit
    bar.addItem(e)
    group(
      "View",
      [
        ("Stacked", "1", #selector(stacked)), ("Side by Side", "2", #selector(side)),
        ("Separate Windows", "3", #selector(split)), ("Performance", "i", #selector(performance)),
        ("Toggle Fullscreen", "f", #selector(full)),
      ])
    bar.items.last?.submenu?.items.last?.keyEquivalentModifierMask = [.command, .control]
    NSApp.mainMenu = bar
  }
  @objc func add() { m.add() }
  @objc func reload() { m.reload() }
  @objc func show() { main.makeKeyAndOrderFront(nil) }
  @objc func quit() { NSApp.terminate(nil) }
  @objc func closeKey() {
    if let w = NSApp.keyWindow, windows.contains(w) {
      stop()
    } else {
      NSApp.keyWindow?.performClose(nil)
    }
  }
  @objc func stacked() { m.layout = .stacked }
  @objc func side() { m.layout = .side }
  @objc func split() {
    fallback = false
    if m.layout == .split { arrange() } else { m.layout = .split }
  }
  @objc func performance() {
    stats.toggle()
    for w in windows { w.title = w.title.components(separatedBy: "  |  ")[0] }
  }
  func updateStats() {
    let now = ProcessInfo.processInfo.systemUptime
    if stats && game != nil && now - lastCheck >= 1 {
      let frames = coreFrames()
      let rate = Double(frames &- previousFrames) / (now - lastCheck)
      for w in windows {
        w.title =
          w.title.components(separatedBy: "  |  ")[0]
          + String(format: "  |  %.1f FPS · %@", rate, coreAudible() ? "Audio" : "Silent")
      }
      previousFrames = frames
      lastCheck = now
    }
  }
  @objc func full() { if let w = NSApp.keyWindow { toggle(w) } }
  @objc func green(_ button: NSButton) { if let w = button.window { toggle(w) } }
  func toggle(_ w: NSWindow) {
    guard windows.contains(w), let screen = w.screen else {
      w.toggleFullScreen(nil)
      return
    }
    let key = ObjectIdentifier(w)
    if let frame = normal[key] {
      w.level = .normal
      w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
      w.setFrame(frame, display: true)
      greenButton(w)
      normal.removeValue(forKey: key)
    } else {
      remember(w)
      normal[key] = w.frame
      w.styleMask = [.borderless, .resizable]
      w.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 1)
      w.setFrame(screen.frame, display: true)
    }
    w.makeKeyAndOrderFront(nil)
  }
  func greenButton(_ w: NSWindow) {
    let b = w.standardWindowButton(.zoomButton)
    b?.target = self
    b?.action = #selector(green(_:))
  }
  func make(_ title: String, _ id: String, _ size: NSSize, _ screen: NSScreen?, _ view: NSView)
    -> NSWindow
  {
    let w = GameWindow(
      contentRect: NSRect(origin: .zero, size: size),
      styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false
    )
    w.title = title
    w.identifier = NSUserInterfaceItemIdentifier(id)
    w.isReleasedWhenClosed = false
    w.isRestorable = false
    w.appearance = NSAppearance(named: .darkAqua)
    w.contentView = view
    w.backgroundColor = .black
    w.contentMinSize = NSSize(width: 240, height: 176)
    if id == "library" {
      w.styleMask.insert(.fullSizeContentView)
      w.titleVisibility = .hidden
      w.titlebarAppearsTransparent = true
      w.contentMinSize = NSSize(width: 710, height: 460)
    }
    if id == "settings" { w.contentMinSize = NSSize(width: 480, height: 410) }
    restore(w, screen)
    w.delegate = self
    return w
  }
  func storage(_ w: NSWindow) -> String {
    "frame." + signature + "." + (w.identifier?.rawValue ?? "")
  }
  func remember(_ w: NSWindow) {
    guard !restoring, !w.styleMask.contains(.fullScreen), normal[ObjectIdentifier(w)] == nil,
      let s = w.screen, signature == signatureNow()
    else { return }
    let r = w.frame.offsetBy(dx: -s.frame.minX, dy: -s.frame.minY)
    prefs.set([display(s), NSStringFromRect(r)], forKey: storage(w))
  }
  func restore(_ w: NSWindow, _ target: NSScreen?) {
    let info = prefs.stringArray(forKey: storage(w))
    let s = screens.first(where: { display($0) == info?.first }) ?? target ?? NSScreen.main
    guard let s else { return }
    let area = s.visibleFrame
    var r = w.frame
    r.origin = CGPoint(x: area.midX - r.width / 2, y: area.midY - r.height / 2)
    if let info, info.count == 2 {
      r = NSRectFromString(info[1]).offsetBy(dx: s.frame.minX, dy: s.frame.minY)
    }
    r.size.width = min(area.width, r.width)
    r.size.height = min(area.height, r.height)
    r.origin.x = max(area.minX, min(area.maxX - r.width, r.minX))
    r.origin.y = max(area.minY, min(area.maxY - r.height, r.minY))
    w.setFrame(r, display: true)
  }
  func applicationDidFinishLaunching(_ note: Notification) {
    try? files.createDirectory(at: support, withIntermediateDirectories: true)
    signature = signatureNow()
    menu()
    m.reload()
    main = make(
      "Folio", "library", NSSize(width: 1090, height: 735), nil,
      NSHostingView(rootView: LibraryView(m: m).ignoresSafeArea()))
    show()
    NSApp.activate(ignoringOtherApps: true)
    let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in
      guard let self else { return }
      self.poll()
      self.updateStats()
      for v in self.panels where v.window?.occlusionState.contains(.visible) == true {
        v.needsDisplay = true
      }
    }
    refresh = timer
    RunLoop.main.add(timer, forMode: .common)
    NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] e in
      self?.key(e) ?? (self == nil ? e : nil)
    }
    if CommandLine.arguments.contains("--check-ui") {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.checkUI() }
    }
  }
  func checkUI() {
    let a = Panel(0, false)
    let b = Panel(1, true)
    precondition(a.viewport(CGSize(width: 1024, height: 768)).width == 1024)
    precondition(b.viewport(CGSize(width: 640, height: 480)).height == 480)
    print("Metal pipeline compiled. Library games: \(m.games.count). Displays: \(screens.count).")
    settings()
    NSApp.terminate(nil)
  }
  func key(_ e: NSEvent) -> NSEvent? {
    guard let w = NSApp.keyWindow else { return e }
    if e.keyCode == 53 && e.type == .keyDown {
      if normal[ObjectIdentifier(w)] != nil {
        toggle(w)
      } else if w == main {
        m.detail = nil
      } else {
        m.listening = nil
      }
      return nil
    }
    if e.modifierFlags.contains(.command) { return e }
    if windows.contains(w) {
      let map: [UInt16: Int] = [
        6: 0, 7: 1, 49: 2, 36: 3, 124: 4, 123: 5, 126: 6, 125: 7, 14: 8, 12: 9, 0: 10, 1: 11, 2: 12,
        3: 13,
      ]
      if let k = map[e.keyCode] {
        if e.type == .keyDown { keyboard.insert(k) } else { keyboard.remove(k) }
        return nil
      }
    } else if w == main, e.type == .keyDown, !(w.firstResponder is NSTextView), let g = m.selected {
      if e.keyCode == 36 {
        play(g)
        return nil
      }
      if e.keyCode == 49 {
        m.detail = g
        return nil
      }
      if let i = m.results.firstIndex(of: g), [123, 124, 125, 126].contains(e.keyCode) {
        let cols =
          prefs.bool(forKey: "list")
          ? 1
          : max(
            1,
            Int(
              (main.frame.width - 34)
                / ((prefs.double(forKey: "tile") == 0 ? 158 : prefs.double(forKey: "tile")) + 18)))
        let delta = [123: -1, 124: 1, 125: cols, 126: -cols][Int(e.keyCode)]!
        m.selected = m.results[max(0, min(i + delta, m.results.count - 1))]
        return nil
      }
    }
    return e
  }
  @objc func settings() {
    if settingsWindow == nil {
      settingsWindow = make(
        "Settings", "settings", NSSize(width: 562, height: 604), nil,
        NSHostingView(rootView: SettingsView(m: m)))
    }
    settingsWindow?.makeKeyAndOrderFront(nil)
  }
  func play(_ g: Game) {
    if busy { return }
    if game == g {
      windows.first?.makeKeyAndOrderFront(nil)
      return
    }
    if game != nil {
      stop()
      if game != nil { return }
    }
    if !files.fileExists(atPath: (g.az ? coreURL : dsURL).path) {
      settings()
      return
    }
    if !g.az && !files.isWritableFile(atPath: g.url.deletingLastPathComponent().path) {
      m.failure = "The ROM folder must be writable to save next to the game."
      return
    }
    if let problem = Metal.shared.problem {
      m.failure = problem
      return
    }
    busy = true
    m.selected = g
    panels = [Panel(0, g.az), Panel(1, g.az)]
    engine = Engine()
    let current = engine
    main.title = "Loading " + g.title
    current.boot(g) { error in
      DispatchQueue.main.async {
        self.busy = false
        self.main.title = "Folio"
        if let error {
          self.panels = []
          self.m.failure = error
          return
        }
        self.game = g
        self.lastCheck = ProcessInfo.processInfo.systemUptime
        self.previousFrames = 0
        self.arrange()
      }
    }
  }
  func dismissPlay() {
    for w in windows {
      remember(w)
      w.delegate = nil
      w.orderOut(nil)
      w.contentView = nil
      w.close()
    }
    windows = []
    normal.removeAll()
    keyboard.removeAll()
    coreTouch(-1, -1)
  }
  func arrange() {
    guard let g = game, panels.count == 2 else { return }
    dismissPlay()
    let mode: Layout = m.layout == .split && fallback && screens.count < 2 ? .stacked : m.layout
    let wide = g.az ? 400 : 256
    let high = g.az ? 240 : 192
    let small = g.az ? 320 : 256
    let name = g.az ? "3ds" : "ds"
    if mode == .split {
      let external =
        screens.first(where: {
          CGDisplayIsBuiltin(
            (($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
              .uint32Value ?? 0)) == 0
        }) ?? screens.last
      let bottom = screens.first(where: { $0 != external })
      for i in 0...1 {
        let title = g.title + (i == 0 ? " · Top" : " · Touch")
        let w = make(
          title, name + "-split-\(i)", NSSize(width: (i == 0 ? wide : small) * 3, height: high * 3),
          i == 0 ? external : bottom, Pair([panels[i]], mode))
        if screens.count == 1, let area = screens.first?.visibleFrame,
          prefs.object(forKey: storage(w)) == nil
        {
          let width = min(w.frame.width, area.width / 2 - 14)
          w.setFrame(
            NSRect(
              x: area.midX + (i == 0 ? -width - 5 : 5), y: area.midY - width * 0.38, width: width,
              height: width * 0.75 + 32), display: true)
        }
        windows.append(w)
      }
    } else {
      let size =
        mode == .stacked
        ? NSSize(width: wide * 2, height: high * 4)
        : NSSize(width: (wide + small) * 2, height: high * 2)
      windows = [make(g.title, name + mode.rawValue, size, nil, Pair(panels, mode))]
    }
    for w in windows.reversed() {
      greenButton(w)
      w.makeKeyAndOrderFront(nil)
    }
  }
  @objc func stop() {
    guard game != nil else { return }
    if !engine.shutdown() {
      let a = NSAlert()
      a.messageText = "Save could not be written"
      a.informativeText =
        "The file changed outside Folio or its folder is unavailable. Restore access and retry, or discard unsaved changes."
      a.addButton(withTitle: "Keep Open")
      a.addButton(withTitle: "Discard Changes")
      if a.runModal() != .alertSecondButtonReturn { return }
      _ = engine.shutdown(discard: true)
    }
    dismissPlay()
    panels = []
    game = nil
    show()
  }
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if windows.contains(sender) {
      stop()
      return false
    }
    if sender == settingsWindow {
      m.listening = nil
      settingsWindow = nil
    }
    return true
  }
  func windowDidMove(_ n: Notification) { if let w = n.object as? NSWindow { remember(w) } }
  func windowDidResize(_ n: Notification) { windowDidMove(n) }
  func windowDidResignKey(_ n: Notification) {
    keyboard.removeAll()
    coreTouch(-1, -1)
  }
  func applicationDidChangeScreenParameters(_ n: Notification) {
    changes?.cancel()
    let task = DispatchWorkItem { [weak self] in
      guard let self, self.main != nil, self.signature != self.signatureNow() else { return }
      self.restoring = true
      self.fallback = self.screens.count < 2
      self.signature = self.signatureNow()
      for w in [self.main, self.settingsWindow].compactMap({ $0 })
      where !w.styleMask.contains(.fullScreen) { self.restore(w, nil) }
      self.arrange()
      self.restoring = false
    }
    changes = task
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: task)
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    show()
    return true
  }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    if busy { return .terminateCancel }
    stop()
    if game != nil { return .terminateCancel }
    remember(main)
    if let w = settingsWindow { remember(w) }
    return .terminateNow
  }
}
final class GameWindow: NSWindow {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { true }
}
public func runFolio() {
  let application = NSApplication.shared
  application.setActivationPolicy(.regular)
  application.delegate = app
  application.run()
}
