// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import FolioCore
import GameController

/// Buttons held right now, for the live controller diagram in Settings. Kept
/// apart from `Input` and only updated while Settings wants it, so button
/// presses during play never invalidate SwiftUI views.
final class InputMonitor: ObservableObject {
  @Published var pressed = Set<Control>()
  var watching = false
}

/// Turns keyboard and game controller input into console input. Main thread.
///
/// Controllers are read through GameController's generic physical input
/// profile, so anything macOS recognises works: Switch Pro and Joy-Con,
/// Xbox, DualShock and DualSense, 8BitDo in any mode, MFi and generic HID
/// pads. Every connected controller drives the one console, which suits a
/// single-player handheld and needs no selection step. State is pushed to
/// the core as events arrive rather than polled.
final class Input: ObservableObject {
  enum Listening: Equatable {
    case key(Control)
    case pad(Control)
  }

  /// "No controller", a controller name, or "2 controllers".
  @Published private(set) var controllerName = "No controller"
  /// The binding being changed in Settings.
  @Published var listening: Listening?
  @Published private(set) var keys = Control.defaultKeys
  /// Bindings of the most recently used controller, for display.
  @Published private(set) var padBindings = [Control: String]()
  let monitor = InputMonitor()

  /// Whether input currently goes to the game. False while another window has
  /// focus, so typing in the library never presses buttons.
  var gameHasFocus: () -> Bool = { false }
  /// The running system has an analog stick. Without one the left stick
  /// doubles as the D-pad.
  var analog: () -> Bool = { false }
  /// Controls newly pressed on a controller while the game does not have
  /// focus, for navigating the library.
  var onNavigate: ((Set<Control>) -> Void)?

  private var heldKeys = Set<UInt16>()
  private var padControls = Set<Control>()
  private var current: GCController?
  private var observers = [NSObjectProtocol]()

  init() {
    if let stored = prefs.dictionary(forKey: "keys") as? [String: Int] {
      for (name, code) in stored {
        if let control = Int(name).flatMap(Control.init) { keys[control] = UInt16(code) }
      }
    }
    let center = NotificationCenter.default
    for name in [Notification.Name.GCControllerDidConnect, .GCControllerDidDisconnect] {
      observers.append(
        center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
          self?.controllersChanged()
        })
    }
    // Focus moving to or from the game changes where input goes.
    for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
      observers.append(
        center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
          DispatchQueue.main.async { self?.send() }
        })
    }
    controllersChanged()
  }

  // MARK: Keyboard

  /// Handles a key event. Returns true when the event was consumed.
  func key(_ code: UInt16, down: Bool) -> Bool {
    if case .key(let control) = listening {
      if down { bind(key: code, to: control) }
      return true
    }
    guard gameHasFocus(), keys.values.contains(code) else { return false }
    if down { heldKeys.insert(code) } else { heldKeys.remove(code) }
    send()
    return true
  }

  private func bind(key code: UInt16, to control: Control) {
    // A key does one thing: whatever used it before takes this control's old key.
    if let other = keys.first(where: { $0.value == code && $0.key != control })?.key {
      keys[other] = keys[control]
    }
    keys[control] = code
    saveKeys()
    listening = nil
  }
  func resetKeys() {
    keys = Control.defaultKeys
    saveKeys()
    listening = nil
  }
  private func saveKeys() {
    prefs.set(
      Dictionary(uniqueKeysWithValues: keys.map { (String($0.key.rawValue), Int($0.value)) }),
      forKey: "keys")
  }

  /// Lets go of everything, for example when Folio loses focus mid-press.
  func release() {
    heldKeys.removeAll()
    folioSetTouch(-1, -1)
    send()
  }

  // MARK: Controllers

  private func controllersChanged() {
    let controllers = GCController.controllers()
    for controller in controllers {
      controller.physicalInputProfile.valueDidChangeHandler = { [weak self, weak controller] _, _ in
        guard let self, let controller else { return }
        if self.current !== controller {
          self.current = controller
          self.padBindings = Self.bindings(for: controller)
        }
        self.padChanged()
      }
    }
    if current.map({ c in !controllers.contains { $0 === c } }) ?? true {
      current = controllers.first
      padBindings = current.map(Self.bindings) ?? [:]
    }
    controllerName =
      switch controllers.count {
      case 0: "No controller"
      case 1: Self.name(controllers[0])
      default: "\(controllers.count) controllers"
      }
    padChanged()
  }

  static func name(_ controller: GCController) -> String {
    controller.vendorName ?? controller.productCategory
  }

  /// Names of the physical elements held on a controller. D-pad directions
  /// are named "<pad name> Up" and so on.
  private static func held(_ profile: GCPhysicalInputProfile) -> Set<String> {
    var names = Set(profile.buttons.filter { $0.value.isPressed }.keys)
    if let pad = profile.dpads[GCInputDirectionPad] {
      if pad.up.isPressed { names.insert(dpad(.up)) }
      if pad.down.isPressed { names.insert(dpad(.down)) }
      if pad.left.isPressed { names.insert(dpad(.left)) }
      if pad.right.isPressed { names.insert(dpad(.right)) }
    }
    return names
  }
  private static func dpad(_ control: Control) -> String { "\(GCInputDirectionPad) \(control.label)" }

  private func padChanged() {
    var controls = Set<Control>()
    var elements = Set<String>()
    var left = CGPoint.zero, right = CGPoint.zero
    for controller in GCController.controllers() {
      let profile = controller.physicalInputProfile
      let held = Self.held(profile)
      let bindings = controller === current ? padBindings : Self.bindings(for: controller)
      controls.formUnion(bindings.filter { held.contains($0.value) }.keys)
      if controller === current { elements = held }
      // With several controllers, the stick pushed furthest wins.
      func strongest(_ name: String, _ best: inout CGPoint) {
        guard let stick = profile.dpads[name] else { return }
        let point = CGPoint(x: CGFloat(stick.xAxis.value), y: CGFloat(stick.yAxis.value))
        if hypot(point.x, point.y) > hypot(best.x, best.y) { best = point }
      }
      strongest(GCInputLeftThumbstick, &left)
      strongest(GCInputRightThumbstick, &right)
    }

    if case .pad(let control) = listening, let element = elements.subtracting(lastElements).first {
      bind(element: element, to: control)
    }
    lastElements = elements

    if !analog() {
      if left.x > 0.55 { controls.insert(.right) }
      if left.x < -0.55 { controls.insert(.left) }
      if left.y > 0.55 { controls.insert(.up) }
      if left.y < -0.55 { controls.insert(.down) }
    }
    let fresh = controls.subtracting(padControls)
    padControls = controls
    sticks = (left, right)
    send()
    if !fresh.isEmpty, listening == nil, !gameHasFocus() { onNavigate?(fresh) }
  }
  private var lastElements = Set<String>()
  private var sticks = (left: CGPoint.zero, right: CGPoint.zero)

  /// Pushes the combined keyboard and controller state to the core.
  private func send() {
    var controls = Set<Control>()
    if gameHasFocus() {
      controls = padControls
      for (control, code) in keys where heldKeys.contains(code) { controls.insert(control) }
    }
    if monitor.watching, monitor.pressed != controls.union(padControls) {
      monitor.pressed = controls.union(padControls)
    }
    var mask: UInt32 = 0
    for control in controls { if let bit = control.joypadBit { mask |= 1 << bit } }
    folioSetButtons(mask)

    var left = gameHasFocus() ? sticks.left : .zero
    let right = gameHasFocus() ? sticks.right : .zero
    let x: CGFloat = (controls.contains(.circleRight) ? 1 : 0) - (controls.contains(.circleLeft) ? 1 : 0)
    let y: CGFloat = (controls.contains(.circleUp) ? 1 : 0) - (controls.contains(.circleDown) ? 1 : 0)
    if x != 0 || y != 0 {
      let length = hypot(x, y)
      left = CGPoint(x: x / length, y: y / length)
    }
    // Libretro's y axis points down.
    folioSetSticks(
      Int32(left.x * 32767), Int32(-left.y * 32767), Int32(right.x * 32767),
      Int32(-right.y * 32767))
  }

  // MARK: Controller bindings

  private static func storageKey(_ controller: GCController) -> String {
    "pad." + controller.productCategory
  }

  /// Which physical element triggers each button on this kind of controller.
  static func bindings(for controller: GCController) -> [Control: String] {
    var bindings = defaults(for: controller)
    if let stored = prefs.dictionary(forKey: storageKey(controller)) as? [String: String] {
      for (name, element) in stored {
        if let control = Int(name).flatMap(Control.init) { bindings[control] = element }
      }
    } else if let legacy = prefs.array(forKey: "map") as? [Int], legacy.count == Control.buttons.count {
      // Before per-controller bindings there was one global remap: entry i
      // named the button whose physical control should trigger button i.
      let original = bindings
      for (index, source) in legacy.enumerated() {
        if let control = Control(rawValue: index), let from = Control(rawValue: source) {
          bindings[control] = original[from]
        }
      }
    }
    return bindings
  }

  /// Sensible bindings for a controller nobody has configured.
  ///
  /// GameController names face buttons by position: A is the bottom one, B
  /// the right. Nintendo prints A on the right. When the controller reports
  /// what is printed on its buttons, the button labelled A is A. Otherwise
  /// Nintendo-style hardware is matched by position, and everything else
  /// uses the Xbox convention of A at the bottom.
  static func defaults(for controller: GCController) -> [Control: String] {
    let profile = controller.physicalInputProfile
    let faces = [GCInputButtonA, GCInputButtonB, GCInputButtonX, GCInputButtonY]
    var bindings: [Control: String] = [
      .select: GCInputButtonOptions, .start: GCInputButtonMenu, .l: GCInputLeftShoulder,
      .r: GCInputRightShoulder, .zl: GCInputLeftTrigger, .zr: GCInputRightTrigger,
      .up: dpad(.up), .down: dpad(.down), .left: dpad(.left), .right: dpad(.right),
    ]
    var printed = [String: String]()
    for face in faces {
      if let symbol = profile.buttons[face]?.sfSymbolsName?.prefix(1).uppercased() {
        printed[symbol] = face
      }
    }
    let description = "\(name(controller)) \(controller.productCategory)".lowercased()
    let nintendoStyle =
      description.range(
        of: "switch|nintendo|joy-con|pro controller|8bitdo", options: .regularExpression) != nil
    if let a = printed["A"], let b = printed["B"], let x = printed["X"], let y = printed["Y"] {
      bindings[.a] = a
      bindings[.b] = b
      bindings[.x] = x
      bindings[.y] = y
    } else if nintendoStyle {
      bindings[.a] = GCInputButtonB
      bindings[.b] = GCInputButtonA
      bindings[.x] = GCInputButtonY
      bindings[.y] = GCInputButtonX
    } else {
      bindings[.a] = GCInputButtonA
      bindings[.b] = GCInputButtonB
      bindings[.x] = GCInputButtonX
      bindings[.y] = GCInputButtonY
    }
    return bindings
  }

  private func bind(element: String, to control: Control) {
    guard let controller = current else { return }
    if let other = padBindings.first(where: { $0.value == element && $0.key != control })?.key {
      padBindings[other] = padBindings[control]
    }
    padBindings[control] = element
    prefs.set(
      Dictionary(uniqueKeysWithValues: padBindings.map { (String($0.key.rawValue), $0.value) }),
      forKey: Self.storageKey(controller))
    listening = nil
  }

  func resetPad() {
    guard let controller = current else { return }
    prefs.removeObject(forKey: Self.storageKey(controller))
    prefs.removeObject(forKey: "map")
    padBindings = Self.defaults(for: controller)
    listening = nil
  }

  /// A short name for a physical element, for Settings.
  static func display(_ element: String?) -> String {
    guard let element else { return "—" }
    return
      element
      .replacingOccurrences(of: "Direction Pad", with: "D-pad")
      .replacingOccurrences(of: "Button ", with: "")
      .replacingOccurrences(of: "Thumbstick", with: "Stick")
  }
}
