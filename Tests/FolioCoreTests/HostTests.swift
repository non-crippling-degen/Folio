// SPDX-License-Identifier: GPL-3.0-or-later
import FolioCore
import XCTest

/// Exercises the Libretro host against the stub core. XCTest runs these on one
/// thread, which is what the host requires.
final class HostTests: XCTestCase {
  var folder: URL!
  var game: URL!
  var strings = [UnsafeMutablePointer<CChar>]()

  static let stub: URL = {
    Bundle(for: HostTests.self).bundleURL.deletingLastPathComponent()
      .appendingPathComponent("libStubCore.dylib")
  }()

  override func setUpWithError() throws {
    try XCTSkipUnless(
      FileManager.default.fileExists(atPath: Self.stub.path),
      "Build the package first so libStubCore.dylib exists.")
    folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    game = folder.appendingPathComponent("game.stub")
    try Data(repeating: 1, count: 1024).write(to: game)
  }

  override func tearDown() {
    folioClose()
    strings.forEach { free($0) }
    strings = []
    if let folder { try? FileManager.default.removeItem(at: folder) }
  }

  func c(_ s: String) -> UnsafePointer<CChar> {
    let p = strdup(s)!
    strings.append(p)
    return UnsafePointer(p)
  }

  func open(
    match: String = "stub", save: URL? = nil, options: [String] = [], game other: URL? = nil
  ) -> String? {
    let list = UnsafeMutablePointer<UnsafePointer<CChar>?>.allocate(capacity: options.count + 1)
    defer { list.deallocate() }
    for (i, o) in options.enumerated() { list[i] = c(o) }
    list[options.count] = nil
    var config = FolioConfig()
    config.corePath = c(Self.stub.path)
    config.nameMatch = c(match)
    config.gamePath = c((other ?? game).path)
    config.systemDirectory = c(folder.path)
    config.saveDirectory = c(folder.path)
    config.sramPath = save.map { c($0.path) }
    config.options = UnsafePointer(list)
    config.referenceWidth = 256
    config.referenceHeight = 384
    config.screenCount = 2
    config.screens = (
      FolioRect(x: 0, y: 0, width: 256, height: 192),
      FolioRect(x: 0, y: 192, width: 256, height: 192)
    )
    config.touchScreen = 1
    return folioOpen(&config).map { String(cString: $0) }
  }

  func pixel(_ buffer: Int32, _ screen: Int32, _ x: Int, _ y: Int) -> UInt32 {
    folioVideoStorage(buffer, screen)!.assumingMemoryBound(to: UInt32.self)[y * 256 + x]
  }

  func testRejectsUnexpectedCore() {
    XCTAssertEqual(open(match: "melonds"), "This is not the expected Libretro core.")
  }

  func testReportsMissingCore() throws {
    var config = FolioConfig()
    config.corePath = c(folder.appendingPathComponent("missing.dylib").path)
    config.nameMatch = c("stub")
    config.gamePath = c(game.path)
    config.systemDirectory = c(folder.path)
    config.saveDirectory = c(folder.path)
    config.referenceWidth = 256
    config.referenceHeight = 384
    config.screenCount = 1
    config.screens.0 = FolioRect(x: 0, y: 0, width: 256, height: 192)
    let message = try XCTUnwrap(folioOpen(&config).map { String(cString: $0) })
    XCTAssertTrue(message.hasPrefix("The core could not be loaded."), message)
  }

  func testLoadFailureIncludesCoreMessage() throws {
    let bad = folder.appendingPathComponent("bad.stub")
    try Data(repeating: UInt8(ascii: "F"), count: 1024).write(to: bad)
    let message = try XCTUnwrap(open(game: bad))
    XCTAssertTrue(message.contains("The stub refuses this game."), message)
    // A failed load must leave the host ready for the next game.
    XCTAssertNil(open())
  }

  func testSplitsScreensAndDeliversInput() {
    XCTAssertNil(open())
    XCTAssertEqual(folioVideoAcquire(), -1)
    folioSetButtons(0x0101)
    folioSetSticks(1234, 0, 0, 0)
    folioSetTouch(10, 20)
    XCTAssertEqual(folioRunFrame(), FolioRunning)
    let b = folioVideoAcquire()
    XCTAssertGreaterThanOrEqual(b, 0)
    XCTAssertEqual(pixel(b, 0, 0, 0), 0x0101)
    XCTAssertEqual(pixel(b, 0, 1, 0), 1234)
    XCTAssertEqual(pixel(b, 0, 5, 7), 0xff00_0705)
    XCTAssertEqual(pixel(b, 0, 255, 191), 0xff00_bfff)
    // Bottom screen row 7 is frame row 199.
    XCTAssertEqual(pixel(b, 1, 5, 7), 0xff00_c705)
    XCTAssertEqual(pixel(b, 1, 0, 0), 0x8000_0000 | 10 << 12 | 20)
  }

  func testTouchCornersAndRelease() {
    XCTAssertNil(open())
    for (x, y) in [(0, 0), (255, 191), (128, 96), (1, 190)] {
      folioSetTouch(Int32(x), Int32(y))
      _ = folioRunFrame()
      XCTAssertEqual(
        pixel(folioVideoAcquire(), 1, 0, 0), 0x8000_0000 | UInt32(x) << 12 | UInt32(y))
    }
    folioSetTouch(-1, -1)
    _ = folioRunFrame()
    XCTAssertEqual(pixel(folioVideoAcquire(), 1, 0, 0), 0)
  }

  func testTapShorterThanAFrameIsDelivered() {
    XCTAssertNil(open())
    folioSetTouch(30, 40)
    folioSetTouch(-1, -1)
    _ = folioRunFrame()
    XCTAssertEqual(pixel(folioVideoAcquire(), 1, 0, 0), 0x8000_0000 | 30 << 12 | 40)
    _ = folioRunFrame()
    XCTAssertEqual(pixel(folioVideoAcquire(), 1, 0, 0), 0)
  }

  func testScaledFramesAreSampledToNative() {
    XCTAssertNil(open(options: ["stub_scale", "2"]))
    _ = folioRunFrame()
    let b = folioVideoAcquire()
    XCTAssertEqual(pixel(b, 0, 5, 7), 0xff00_0705)
    XCTAssertEqual(pixel(b, 1, 200, 100), 0xff00_24c8)
  }

  func testAcquiredBuffersAreNotOverwritten() {
    XCTAssertNil(open())
    _ = folioRunFrame()
    let first = folioVideoAcquire()
    _ = folioRunFrame()
    let second = folioVideoAcquire()
    XCTAssertNotEqual(first, second)
    // The renderer may still be drawing `first` and `second` while the core
    // runs ahead without anyone acquiring.
    for _ in 0..<10 { _ = folioRunFrame() }
    XCTAssertEqual(pixel(first, 0, 5, 7), 0xff00_0705)
    XCTAssertEqual(pixel(second, 0, 5, 7), 0xff01_0705)
    let latest = folioVideoAcquire()
    XCTAssertEqual(pixel(latest, 0, 5, 7), 0xff0b_0705)
    XCTAssertEqual(folioVideoAcquire(), latest)
  }

  func testAudioHoldsItsLevelWhenClocksDisagree() {
    XCTAssertNil(open())
    var left = [Float](repeating: 0, count: 512)
    var right = left
    // The stub makes 533 frames of audio per video frame. Read 0.3% faster
    // than that, as a sound card running fast would.
    var owed = 0.0
    var read = 0
    for frame in 0..<1800 {
      _ = folioRunFrame()
      owed += 533 * 1.003
      while owed >= 256 {
        read += Int(folioAudioRead(&left, &right, 256))
        owed -= 256
      }
      if frame == 60 { XCTAssertGreaterThan(read, 0, "Playback never started") }
    }
    // One underrun is allowed while the level settles after the start.
    XCTAssertLessThanOrEqual(folioAudioUnderruns(), 1)
    XCTAssertGreaterThan(read, 1700 * 533)
  }

  func testAudioIsSilentBeforeBufferFills() {
    XCTAssertNil(open())
    var left = [Float](repeating: 1, count: 64)
    var right = left
    XCTAssertEqual(folioAudioRead(&left, &right, 64), 0)
    XCTAssertEqual(left, [Float](repeating: 0, count: 64))
    XCTAssertEqual(folioAudioUnderruns(), 0)
  }

  func testSaveRoundTripAndConflict() throws {
    let save = folder.appendingPathComponent("game.sav")
    try Data(repeating: 7, count: 64).write(to: save)
    XCTAssertNil(open(save: save))
    folioSetButtons(1 << 8)
    _ = folioRunFrame()
    XCTAssertTrue(folioFlushSave())
    var data = try Data(contentsOf: save)
    XCTAssertEqual(data.count, 64)
    XCTAssertEqual(data[0], 7)
    XCTAssertEqual(data[1], 8)
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(),
      ["game.sav", "game.stub"], "No temporary files may be left behind")

    // Someone else changes the file: the host must refuse to replace it.
    data[5] = 99
    try data.write(to: save)
    _ = folioRunFrame()
    XCTAssertFalse(folioFlushSave())
    XCTAssertEqual(try Data(contentsOf: save)[5], 99)
  }

  func testCreatesSaveWhenNoneExists() throws {
    let save = folder.appendingPathComponent("new.sav")
    XCTAssertNil(open(save: save))
    _ = folioRunFrame()
    XCTAssertTrue(folioFlushSave())
    XCTAssertFalse(FileManager.default.fileExists(atPath: save.path), "Unchanged saves stay unwritten")
    folioSetButtons(1 << 8)
    _ = folioRunFrame()
    XCTAssertTrue(folioFlushSave())
    XCTAssertEqual(try Data(contentsOf: save)[1], 1)
  }

  func testRefusesSaveOfUnexpectedSize() throws {
    let save = folder.appendingPathComponent("game.sav")
    try Data(repeating: 7, count: 100).write(to: save)
    let message = try XCTUnwrap(open(save: save))
    XCTAssertTrue(message.contains("left untouched"), message)
    XCTAssertEqual(try Data(contentsOf: save), Data(repeating: 7, count: 100))
    XCTAssertNil(open())
  }

  func testPeriodicFlushWritesWithoutAnExplicitCall() throws {
    let save = folder.appendingPathComponent("game.sav")
    XCTAssertNil(open(save: save))
    folioSetButtons(1 << 8)
    for _ in 0..<60 { XCTAssertEqual(folioRunFrame(), FolioRunning) }
    XCTAssertEqual(try Data(contentsOf: save)[1], 60)
  }

  func testRepeatedLaunches() {
    for i in 0..<25 {
      XCTAssertNil(open())
      XCTAssertEqual(folioFrameCount(), 0)
      for _ in 0...i { XCTAssertEqual(folioRunFrame(), FolioRunning) }
      XCTAssertEqual(folioFrameCount(), UInt64(i + 1))
      XCTAssertEqual(String(cString: folioCoreDescription()), "Folio Stub 1")
      folioClose()
    }
  }

  func testSecondOpenIsRefusedWhileRunning() {
    XCTAssertNil(open())
    XCTAssertEqual(open(), "A game is already running.")
  }
}
