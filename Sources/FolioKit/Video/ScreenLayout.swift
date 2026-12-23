// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics

/// How the two console screens are presented. Raw values are stored in
/// preferences and window frame keys.
enum Layout: String, CaseIterable {
  case stacked = "Stacked"
  case side = "Side by Side"
  case focus = "Large and Small"
  case split = "Separate Windows"
  case top = "Top Screen Only"
  case bottom = "Bottom Screen Only"
}

/// What one window shows. Screen 0 is the top screen and 1 the bottom.
enum Arrangement: Equatable {
  case single(Int)
  case stacked(Int, Int)
  case side(Int, Int)
  /// A large screen with a small one beside it.
  case focus(Int, Int)

  var screens: [Int] {
    switch self {
    case .single(let a): [a]
    case .stacked(let a, let b), .side(let a, let b), .focus(let a, let b): [a, b]
    }
  }
}

enum ScreenLayout {
  /// Scale of the small screen relative to the large one in `.focus`.
  static let focusRatio: CGFloat = 1.0 / 3

  /// The arrangement of each window a layout needs.
  static func windows(_ layout: Layout, swap: Bool) -> [Arrangement] {
    let (a, b) = swap ? (1, 0) : (0, 1)
    switch layout {
    case .stacked: return [.stacked(a, b)]
    case .side: return [.side(a, b)]
    case .focus: return [.focus(a, b)]
    case .split: return [.single(a), .single(b)]
    case .top: return [.single(0)]
    case .bottom: return [.single(1)]
    }
  }

  /// Where each screen is drawn inside `bounds`, origin at the top left.
  /// Aspect ratios are always kept and both screens share one scale, except
  /// the small screen in `.focus`. `gap` is in native pixels and scales with
  /// the picture. With `integer`, scales of 1 or more are whole numbers.
  static func frames(
    _ arrangement: Arrangement, sizes: [CGSize], in bounds: CGSize, gap: CGFloat = 0,
    integer: Bool = false
  ) -> [(screen: Int, frame: CGRect)] {
    let width = bounds.width, height = bounds.height
    guard width > 0, height > 0 else { return [] }
    func whole(_ scale: CGFloat) -> CGFloat { integer && scale >= 1 ? floor(scale) : scale }
    func scaled(_ size: CGSize, _ scale: CGFloat) -> CGSize {
      CGSize(width: floor(size.width * scale), height: floor(size.height * scale))
    }
    switch arrangement {
    case .single(let a):
      let size = scaled(sizes[a], whole(min(width / sizes[a].width, height / sizes[a].height)))
      return [
        (
          a,
          CGRect(
            x: floor((width - size.width) / 2), y: floor((height - size.height) / 2),
            width: size.width, height: size.height)
        )
      ]
    case .stacked(let a, let b):
      let scale = whole(
        min(
          width / max(sizes[a].width, sizes[b].width),
          height / (sizes[a].height + sizes[b].height + gap)))
      let first = scaled(sizes[a], scale), second = scaled(sizes[b], scale)
      let space = floor(gap * scale)
      let y = floor((height - first.height - space - second.height) / 2)
      return [
        (
          a,
          CGRect(
            x: floor((width - first.width) / 2), y: y, width: first.width, height: first.height)
        ),
        (
          b,
          CGRect(
            x: floor((width - second.width) / 2), y: y + first.height + space,
            width: second.width, height: second.height)
        ),
      ]
    case .side(let a, let b):
      let scale = whole(
        min(
          width / (sizes[a].width + sizes[b].width + gap),
          height / max(sizes[a].height, sizes[b].height)))
      let first = scaled(sizes[a], scale), second = scaled(sizes[b], scale)
      let space = floor(gap * scale)
      let x = floor((width - first.width - space - second.width) / 2)
      return [
        (
          a,
          CGRect(
            x: x, y: floor((height - first.height) / 2), width: first.width,
            height: first.height)
        ),
        (
          b,
          CGRect(
            x: x + first.width + space, y: floor((height - second.height) / 2),
            width: second.width, height: second.height)
        ),
      ]
    case .focus(let a, let b):
      func place(_ large: CGFloat, _ small: CGFloat) -> [(screen: Int, frame: CGRect)]? {
        let first = scaled(sizes[a], large), second = scaled(sizes[b], small)
        let space = floor(gap * large)
        let total = first.width + space + second.width
        guard total <= width else { return nil }
        let x = floor((width - total) / 2), y = floor((height - first.height) / 2)
        return [
          (a, CGRect(x: x, y: y, width: first.width, height: first.height)),
          (
            b,
            CGRect(
              x: x + first.width + space, y: y + first.height - second.height,
              width: second.width, height: second.height)
          ),
        ]
      }
      let fit = min(
        height / sizes[a].height, width / (sizes[a].width + gap + sizes[b].width * focusRatio))
      if integer, fit >= 1, let frames = place(floor(fit), max(1, floor(floor(fit) * focusRatio))) {
        return frames
      }
      return place(fit, fit * focusRatio) ?? []
    }
  }

  /// Content size that shows the arrangement at a whole `scale`.
  static func contentSize(
    _ arrangement: Arrangement, sizes: [CGSize], gap: CGFloat, scale: CGFloat
  ) -> CGSize {
    var size: CGSize
    switch arrangement {
    case .single(let a): size = sizes[a]
    case .stacked(let a, let b):
      size = CGSize(
        width: max(sizes[a].width, sizes[b].width),
        height: sizes[a].height + sizes[b].height + gap)
    case .side(let a, let b):
      size = CGSize(
        width: sizes[a].width + sizes[b].width + gap,
        height: max(sizes[a].height, sizes[b].height))
    case .focus(let a, let b):
      size = CGSize(
        width: sizes[a].width + gap + ceil(sizes[b].width * focusRatio), height: sizes[a].height)
    }
    size.width *= scale
    size.height *= scale
    return size
  }

  /// The native pixel of `screen` under `point`, or nil when the point is
  /// outside it. With `clamped`, points outside snap to the nearest edge.
  static func pixel(
    at point: CGPoint, in frame: CGRect, native: CGSize, clamped: Bool
  ) -> (x: Int32, y: Int32)? {
    guard frame.width > 0, frame.height > 0, clamped || frame.contains(point) else { return nil }
    let x = (point.x - frame.minX) / frame.width * native.width
    let y = (point.y - frame.minY) / frame.height * native.height
    return (
      Int32(max(0, min(native.width - 1, floor(x)))),
      Int32(max(0, min(native.height - 1, floor(y))))
    )
  }
}
