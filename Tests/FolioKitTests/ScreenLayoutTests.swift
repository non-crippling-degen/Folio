// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest

@testable import FolioKit

final class ScreenLayoutTests: XCTestCase {
  let ds = System.ds.screens
  let n3ds = System.threeDS.screens

  func frames(
    _ a: Arrangement, _ sizes: [CGSize], _ w: CGFloat, _ h: CGFloat, gap: CGFloat = 0,
    integer: Bool = false
  ) -> [Int: CGRect] {
    Dictionary(
      uniqueKeysWithValues: ScreenLayout.frames(
        a, sizes: sizes, in: CGSize(width: w, height: h), gap: gap, integer: integer
      ).map { ($0.screen, $0.frame) })
  }

  func testNativeSizes() {
    XCTAssertEqual(ds, [CGSize(width: 256, height: 192), CGSize(width: 256, height: 192)])
    XCTAssertEqual(n3ds, [CGSize(width: 400, height: 240), CGSize(width: 320, height: 240)])
  }

  func testSingleScreenKeepsAspectAndCentres() {
    let f = frames(.single(0), ds, 1024, 1000)
    XCTAssertEqual(f[0], CGRect(x: 0, y: 116, width: 1024, height: 768))
    let g = frames(.single(1), n3ds, 1000, 240)
    XCTAssertEqual(g[1], CGRect(x: 340, y: 0, width: 320, height: 240))
  }

  func testStackedSharesOneScale() {
    // 3DS: the narrower touch screen must use the top screen's scale.
    let f = frames(.stacked(0, 1), n3ds, 800, 960)
    XCTAssertEqual(f[0], CGRect(x: 0, y: 0, width: 800, height: 480))
    XCTAssertEqual(f[1], CGRect(x: 80, y: 480, width: 640, height: 480))
  }

  func testSwapPutsTouchScreenFirst() {
    XCTAssertEqual(ScreenLayout.windows(.stacked, swap: true), [.stacked(1, 0)])
    XCTAssertEqual(ScreenLayout.windows(.split, swap: true), [.single(1), .single(0)])
    XCTAssertEqual(ScreenLayout.windows(.top, swap: true), [.single(0)])
    XCTAssertEqual(ScreenLayout.windows(.bottom, swap: false), [.single(1)])
    let f = frames(.stacked(1, 0), ds, 256, 384)
    XCTAssertEqual(f[1]?.minY, 0)
    XCTAssertEqual(f[0]?.minY, 192)
  }

  func testGapScalesWithThePicture() {
    let f = frames(.stacked(0, 1), ds, 512, 2 * (192 + 192 + 64), gap: 64)
    XCTAssertEqual(f[0], CGRect(x: 0, y: 0, width: 512, height: 384))
    XCTAssertEqual(f[1], CGRect(x: 0, y: 384 + 128, width: 512, height: 384))
    let s = frames(.side(0, 1), ds, 2 * (256 + 256 + 10), 384, gap: 10)
    XCTAssertEqual(s[1]?.minX, 512 + 20)
  }

  func testIntegerScaling() {
    let f = frames(.single(0), ds, 1000, 700, integer: true)
    XCTAssertEqual(f[0], CGRect(x: 116, y: 62, width: 768, height: 576))
    // Below 1x there is no whole scale to use, so the picture just fits.
    let small = frames(.single(0), ds, 128, 96, integer: true)
    XCTAssertEqual(small[0], CGRect(x: 0, y: 0, width: 128, height: 96))
  }

  func testSideBySide() {
    let f = frames(.side(0, 1), n3ds, 1440, 480)
    XCTAssertEqual(f[0], CGRect(x: 0, y: 0, width: 800, height: 480))
    XCTAssertEqual(f[1], CGRect(x: 800, y: 0, width: 640, height: 480))
  }

  func testFocusMakesSecondScreenSmallerAndKeepsBothVisible() {
    for integer in [false, true] {
      for (w, h) in [(1600.0, 900.0), (500.0, 900.0), (3000.0, 400.0), (300.0, 200.0)] {
        let f = frames(.focus(0, 1), n3ds, w, h, gap: 8, integer: integer)
        guard let large = f[0], let small = f[1] else { return XCTFail("\(w)x\(h)") }
        let bounds = CGRect(x: 0, y: 0, width: w, height: h)
        XCTAssertTrue(bounds.contains(large) && bounds.contains(small), "\(w)x\(h) \(integer)")
        XCTAssertGreaterThan(large.width, small.width)
        XCTAssertFalse(large.intersects(small))
        XCTAssertEqual(small.maxY, large.maxY)
        XCTAssertEqual(large.width / large.height, 400.0 / 240, accuracy: 0.02)
        XCTAssertEqual(small.width / small.height, 320.0 / 240, accuracy: 0.03)
      }
    }
  }

  func testEveryLayoutFitsAnyWindowAndKeepsAspect() {
    for sizes in [ds, n3ds] {
      for layout in Layout.allCases {
        for swap in [false, true] {
          for arrangement in ScreenLayout.windows(layout, swap: swap) {
            for (w, h) in [(240.0, 176.0), (1280.0, 720.0), (3024.0, 1964.0), (900.0, 2000.0)] {
              for integer in [false, true] {
                let bounds = CGRect(x: 0, y: 0, width: w, height: h)
                let f = frames(arrangement, sizes, w, h, gap: 16, integer: integer)
                XCTAssertEqual(Set(f.keys), Set(arrangement.screens))
                for (screen, frame) in f {
                  XCTAssertTrue(bounds.contains(frame), "\(layout) \(w)x\(h) \(frame)")
                  XCTAssertGreaterThan(frame.width, 0)
                  let native = sizes[screen]
                  XCTAssertEqual(
                    frame.width / frame.height, native.width / native.height, accuracy: 0.05,
                    "\(layout) \(w)x\(h)")
                  XCTAssertEqual(frame, frame.integral)
                }
              }
            }
          }
        }
      }
    }
  }

  func testEmptyBoundsDrawNothing() {
    XCTAssertTrue(frames(.stacked(0, 1), ds, 0, 100).isEmpty)
  }

  func testContentSize() {
    XCTAssertEqual(
      ScreenLayout.contentSize(.stacked(0, 1), sizes: ds, gap: 0, scale: 2),
      CGSize(width: 512, height: 768))
    XCTAssertEqual(
      ScreenLayout.contentSize(.side(0, 1), sizes: n3ds, gap: 10, scale: 1),
      CGSize(width: 730, height: 240))
  }

  // MARK: Touch mapping

  func testTouchMapsEveryNativePixelAtAnyScale() {
    let native = CGSize(width: 320, height: 240)
    for frame in [
      CGRect(x: 0, y: 0, width: 320, height: 240), CGRect(x: 37, y: 91, width: 960, height: 720),
      CGRect(x: 5, y: 5, width: 427, height: 320), CGRect(x: 0, y: 0, width: 160, height: 120),
    ] {
      for (x, y) in [(0, 0), (319, 239), (160, 120), (1, 238)] {
        // The centre of where that pixel is drawn.
        let point = CGPoint(
          x: frame.minX + (CGFloat(x) + 0.5) * frame.width / 320,
          y: frame.minY + (CGFloat(y) + 0.5) * frame.height / 240)
        let p = ScreenLayout.pixel(at: point, in: frame, native: native, clamped: false)
        XCTAssertEqual(p?.x, Int32(x), "\(frame)")
        XCTAssertEqual(p?.y, Int32(y), "\(frame)")
      }
    }
  }

  func testClicksInLetterboxAreIgnored() {
    let frame = CGRect(x: 100, y: 50, width: 512, height: 384)
    let native = CGSize(width: 256, height: 192)
    for point in [
      CGPoint(x: 99, y: 100), CGPoint(x: 612, y: 100), CGPoint(x: 300, y: 49),
      CGPoint(x: 300, y: 434),
    ] {
      XCTAssertNil(ScreenLayout.pixel(at: point, in: frame, native: native, clamped: false))
    }
  }

  func testDragsOutsideStopAtTheEdge() {
    let frame = CGRect(x: 100, y: 50, width: 512, height: 384)
    let native = CGSize(width: 256, height: 192)
    let p = ScreenLayout.pixel(
      at: CGPoint(x: 5000, y: -20), in: frame, native: native, clamped: true)
    XCTAssertEqual(p?.x, 255)
    XCTAssertEqual(p?.y, 0)
  }
}

final class FrameMemoryTests: XCTestCase {
  func testWindowsAreNeverRestoredOffScreen() {
    let area = CGRect(x: 0, y: 0, width: 1440, height: 875)
    // Remembered on a display that was to the right and is now gone.
    XCTAssertEqual(
      FrameMemory.fit(CGRect(x: 3000, y: 200, width: 800, height: 600), into: area),
      CGRect(x: 640, y: 200, width: 800, height: 600))
    // Larger than the display it lands on.
    XCTAssertEqual(
      FrameMemory.fit(CGRect(x: -500, y: -500, width: 4000, height: 3000), into: area), area)
    // Already fine: untouched.
    let inside = CGRect(x: 10, y: 20, width: 300, height: 200)
    XCTAssertEqual(FrameMemory.fit(inside, into: area), inside)
    // A display with a negative origin, left of the main one.
    let left = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
    XCTAssertTrue(
      left.contains(FrameMemory.fit(CGRect(x: 100, y: 100, width: 500, height: 400), into: left)))
  }
}
