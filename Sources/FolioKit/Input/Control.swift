// SPDX-License-Identifier: GPL-3.0-or-later
import Carbon.HIToolbox
import Foundation

/// An input on the emulated console. The first fourteen are buttons, in the
/// order older versions stored remappings in. The last four push the Circle
/// Pad fully in one direction, so a keyboard can drive it.
enum Control: Int, CaseIterable, Codable, Hashable {
  case a, b, select, start, right, left, up, down, r, l, x, y, zl, zr
  case circleUp, circleDown, circleLeft, circleRight

  static let buttons = Array(allCases.prefix(14))

  var label: String {
    switch self {
    case .a: "A"
    case .b: "B"
    case .select: "Select"
    case .start: "Start"
    case .right: "Right"
    case .left: "Left"
    case .up: "Up"
    case .down: "Down"
    case .r: "R"
    case .l: "L"
    case .x: "X"
    case .y: "Y"
    case .zl: "ZL"
    case .zr: "ZR"
    case .circleUp: "Circle Pad Up"
    case .circleDown: "Circle Pad Down"
    case .circleLeft: "Circle Pad Left"
    case .circleRight: "Circle Pad Right"
    }
  }

  /// The RETRO_DEVICE_ID_JOYPAD bit, for buttons.
  var joypadBit: Int? {
    switch self {
    case .b: 0
    case .y: 1
    case .select: 2
    case .start: 3
    case .up: 4
    case .down: 5
    case .left: 6
    case .right: 7
    case .a: 8
    case .x: 9
    case .l: 10
    case .r: 11
    case .zl: 12
    case .zr: 13
    default: nil
    }
  }

  /// Default keyboard layout, by physical key position.
  static let defaultKeys: [Control: UInt16] = [
    .a: UInt16(kVK_ANSI_Z), .b: UInt16(kVK_ANSI_X), .x: UInt16(kVK_ANSI_A),
    .y: UInt16(kVK_ANSI_S), .l: UInt16(kVK_ANSI_Q), .r: UInt16(kVK_ANSI_E),
    .zl: UInt16(kVK_ANSI_D), .zr: UInt16(kVK_ANSI_F), .start: UInt16(kVK_Return),
    .select: UInt16(kVK_Space), .up: UInt16(kVK_UpArrow), .down: UInt16(kVK_DownArrow),
    .left: UInt16(kVK_LeftArrow), .right: UInt16(kVK_RightArrow),
    .circleUp: UInt16(kVK_ANSI_I), .circleDown: UInt16(kVK_ANSI_K),
    .circleLeft: UInt16(kVK_ANSI_J), .circleRight: UInt16(kVK_ANSI_L),
  ]
}

enum KeyNames {
  private static let special: [Int: String] = [
    kVK_Return: "Return", kVK_Space: "Space", kVK_Tab: "Tab", kVK_Delete: "Delete",
    kVK_ForwardDelete: "Fwd Delete", kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_LeftArrow: "←",
    kVK_RightArrow: "→", kVK_Home: "Home", kVK_End: "End", kVK_PageUp: "Page Up",
    kVK_PageDown: "Page Down", kVK_ANSI_KeypadEnter: "Enter", kVK_F1: "F1", kVK_F2: "F2",
    kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8",
    kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
  ]

  /// What the key at this position is called in the current keyboard layout.
  static func name(_ code: UInt16) -> String {
    if let name = special[Int(code)] { return name }
    guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
      let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
    else { return "Key \(code)" }
    let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
    var dead: UInt32 = 0
    var length = 0
    var characters = [UniChar](repeating: 0, count: 4)
    let status = data.withUnsafeBytes { bytes in
      UCKeyTranslate(
        bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress, code, UInt16(kUCKeyActionDisplay),
        0, UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &length,
        &characters)
    }
    guard status == noErr, length > 0 else { return "Key \(code)" }
    return String(utf16CodeUnits: characters, count: length).uppercased()
  }
}
