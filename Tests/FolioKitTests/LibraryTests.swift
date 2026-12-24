// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest

@testable import FolioKit

/// The temporary directory by its real path, as directory listings report it.
func realTemporaryDirectory() -> URL {
  let real = realpath(FileManager.default.temporaryDirectory.path, nil)!
  defer { free(real) }
  return URL(fileURLWithPath: String(cString: real), isDirectory: true)
}

final class ScannerTests: XCTestCase {
  var root: URL!

  override func setUpWithError() throws {
    root = realTemporaryDirectory().appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  }
  override func tearDown() { try? FileManager.default.removeItem(at: root) }

  @discardableResult
  func write(_ path: String, _ byte: UInt8 = 1, count: Int = 2048) throws -> URL {
    let url = root.appendingPathComponent(path)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(repeating: byte, count: count).write(to: url)
    return url
  }
  func scan(_ records: [GameRecord], recursive: Bool = true) -> (
    records: [GameRecord], present: Set<String>
  ) {
    Scanner.reconcile(
      records: records, found: Scanner.games(in: root, recursive: recursive) ?? [],
      fingerprint: Scanner.fingerprint)
  }

  func testFindsGamesByExtensionOnly() throws {
    try write("Mario.nds")
    try write("Zelda.3DS")
    try write("Homebrew.3dsx")
    try write("notes.txt")
    try write("Mario.sav")
    try write(".hidden.nds")
    let names = Set(
      (Scanner.games(in: root, recursive: false) ?? []).map {
        URL(fileURLWithPath: $0.path).lastPathComponent
      })
    XCTAssertEqual(names, ["Mario.nds", "Zelda.3DS", "Homebrew.3dsx"])
  }

  func testRecursionIsOptional() throws {
    try write("Top.nds")
    try write("Sub/Deep/Nested.nds")
    XCTAssertEqual(Scanner.games(in: root, recursive: false)?.count, 1)
    XCTAssertEqual(Scanner.games(in: root, recursive: true)?.count, 2)
  }

  func testMissingFolderIsReportedNotEmpty() {
    let gone = root.appendingPathComponent("Unplugged Drive")
    XCTAssertNil(Scanner.games(in: gone, recursive: false))
    XCTAssertNil(Scanner.games(in: gone, recursive: true))
    XCTAssertEqual(Scanner.games(in: root, recursive: true), [])
  }

  func testFingerprintDependsOnContentNotName() throws {
    let a = try write("a.nds", 1)
    let b = try write("b.nds", 1)
    let c = try write("c.nds", 2)
    let d = try write("d.nds", 1, count: 4096)
    XCTAssertEqual(Scanner.fingerprint(a.path), Scanner.fingerprint(b.path))
    XCTAssertNotEqual(Scanner.fingerprint(a.path), Scanner.fingerprint(c.path))
    XCTAssertNotEqual(Scanner.fingerprint(a.path), Scanner.fingerprint(d.path))
    XCTAssertNil(Scanner.fingerprint(root.appendingPathComponent("none.nds").path))
  }

  func testFingerprintSamplesLargeFiles() throws {
    // Larger than the sampled total, differing only at the very end.
    var data = Data(repeating: 0, count: 2 << 20)
    let a = root.appendingPathComponent("a.3ds"), b = root.appendingPathComponent("b.3ds")
    try data.write(to: a)
    data[data.count - 1] = 9
    try data.write(to: b)
    XCTAssertNotEqual(Scanner.fingerprint(a.path), Scanner.fingerprint(b.path))
  }

  func testRenamedAndMovedGamesKeepTheirRecord() throws {
    let original = try write("Game (USA).nds", 7)
    try write("Other.nds", 8)
    var (records, present) = scan([])
    XCTAssertEqual(records.count, 2)
    XCTAssertEqual(present.count, 2)
    let index = records.firstIndex { $0.path == original.path }!
    records[index].title = "My Favourite"
    let id = records[index].id

    // Renamed and moved into a subfolder.
    let moved = root.appendingPathComponent("Sorted/Game.nds")
    try FileManager.default.createDirectory(
      at: moved.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.moveItem(at: original, to: moved)
    (records, present) = scan(records)
    XCTAssertEqual(records.count, 2, "A move must not create a new record")
    let record = records.first { $0.id == id }!
    XCTAssertEqual(record.path, moved.path)
    XCTAssertEqual(record.title, "My Favourite")
    XCTAssertTrue(present.contains(id))
  }

  func testCopyOfAPresentGameIsANewGame() throws {
    let original = try write("Game.nds", 7)
    var (records, _) = scan([])
    try FileManager.default.copyItem(at: original, to: root.appendingPathComponent("Copy.nds"))
    let present: Set<String>
    (records, present) = scan(records)
    XCTAssertEqual(records.count, 2)
    XCTAssertEqual(present.count, 2)
    XCTAssertEqual(Set(records.map(\.path)).count, 2)
  }

  func testGamesThatDisappearKeepTheirRecord() throws {
    let url = try write("Game.nds")
    var (records, present) = scan([])
    records[0].title = "Kept"
    try FileManager.default.removeItem(at: url)
    (records, present) = scan(records)
    XCTAssertEqual(records.map(\.title), ["Kept"])
    XCTAssertTrue(present.isEmpty)
    // And it is recognised when it comes back.
    try write("Game.nds")
    (records, present) = scan(records)
    XCTAssertEqual(records.count, 1)
    XCTAssertEqual(present, [records[0].id])
  }

  func testReplacedFileAtSamePathKeepsRecordAndRefreshesFingerprint() throws {
    let url = try write("Game.nds", 1)
    var (records, _) = scan([])
    let before = records[0]
    try Data(repeating: 2, count: 5000).write(to: url)
    (records, _) = scan(records)
    XCTAssertEqual(records.count, 1)
    XCTAssertEqual(records[0].id, before.id)
    XCTAssertNotEqual(records[0].fingerprint, before.fingerprint)
  }

  func testFolderListedTwiceDoesNotDuplicateGames() throws {
    try write("Game.nds")
    let found = (Scanner.games(in: root, recursive: true) ?? [])
    let result = Scanner.reconcile(
      records: [], found: found + found, fingerprint: Scanner.fingerprint)
    XCTAssertEqual(result.records.count, 1)
  }
}

final class LibraryModelTests: XCTestCase {
  var root: URL!

  override func setUpWithError() throws {
    root = realTemporaryDirectory().appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent("Games"), withIntermediateDirectories: true)
  }
  override func tearDown() { try? FileManager.default.removeItem(at: root) }

  func waitForScan(_ library: Library) {
    let done = expectation(description: "scan")
    func poll() {
      if library.scanning {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02, execute: poll)
      } else {
        done.fulfill()
      }
    }
    DispatchQueue.main.async(execute: poll)
    wait(for: [done], timeout: 10)
  }

  func testAddScanPersistAndSurviveMissingFolder() throws {
    let games = root.appendingPathComponent("Games")
    try Data(repeating: 1, count: 2048).write(to: games.appendingPathComponent("B Game.nds"))
    try Data(repeating: 2, count: 2048).write(to: games.appendingPathComponent("a game.3ds"))
    let database = root.appendingPathComponent("Library.json")

    let library = Library(url: database)
    XCTAssertTrue(library.games.isEmpty)
    library.add([games])
    waitForScan(library)
    XCTAssertEqual(library.results.map(\.title), ["a game", "B Game"])
    XCTAssertEqual(library.results.map(\.system), [.threeDS, .ds])
    XCTAssertEqual(library.folders.map(\.games), [2])
    XCTAssertEqual(library.selected?.title, "a game")
    library.query = "b g"
    XCTAssertEqual(library.results.map(\.title), ["B Game"])
    library.query = ""
    library.reverse = true
    XCTAssertEqual(library.results.map(\.title), ["B Game", "a game"])
    library.reverse = false
    let ids = Set(library.games.map(\.id))

    // The folder is renamed: the bookmark follows it and games keep their identity.
    let renamed = root.appendingPathComponent("Renamed Games")
    try FileManager.default.moveItem(at: games, to: renamed)
    let reopened = Library(url: database)
    reopened.reload()
    waitForScan(reopened)
    XCTAssertEqual(reopened.folders.first?.record.path, renamed.path)
    XCTAssertEqual(reopened.folders.first?.available, true)
    XCTAssertEqual(Set(reopened.games.map(\.id)), ids)

    // The folder goes away, as an unplugged drive would.
    let parked = root.appendingPathComponent("Parked")
    try FileManager.default.moveItem(at: renamed, to: parked)
    try FileManager.default.removeItem(at: parked)
    reopened.reload()
    waitForScan(reopened)
    XCTAssertTrue(reopened.games.isEmpty)
    XCTAssertEqual(reopened.unavailableFolders.count, 1)
    XCTAssertEqual(
      Set(LibraryFile.load(database).games.map(\.id)), ids,
      "Records of unavailable games must be kept")
  }

  func testColumnsNeverZero() {
    let library = Library(url: root.appendingPathComponent("Library.json"))
    XCTAssertGreaterThanOrEqual(library.columns(width: 10), 1)
  }
}

final class MigrationTests: XCTestCase {
  func testVersionZeroPreferencesBecomeALibrary() {
    let file = Migration.library(from: [
      "folders": ["/Volumes/Games/nds", "/Users/someone/Roms"],
      "title/Volumes/Games/nds/Mario (USA).nds": "Mario",
      "layout": "Separate Windows", "tile": 180.0,
      "selected": "/Volumes/Games/nds/Mario (USA).nds",
    ])
    XCTAssertEqual(file.folders.map(\.path), ["/Volumes/Games/nds", "/Users/someone/Roms"])
    XCTAssertEqual(file.folders.map(\.recursive), [false, false])
    XCTAssertEqual(file.games.map(\.path), ["/Volumes/Games/nds/Mario (USA).nds"])
    XCTAssertEqual(file.games.map(\.title), ["Mario"])
  }

  func testMigratedTitleSurvivesFirstScan() throws {
    let root = realTemporaryDirectory().appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let game = root.appendingPathComponent("Mario (USA).nds")
    try Data(repeating: 3, count: 4096).write(to: game)
    let file = Migration.library(from: ["folders": [root.path], "title" + game.path: "Mario"])
    let result = Scanner.reconcile(
      records: file.games, found: Scanner.games(in: root, recursive: false) ?? [],
      fingerprint: Scanner.fingerprint)
    XCTAssertEqual(result.records.count, 1)
    XCTAssertEqual(result.records[0].title, "Mario")
    XCTAssertFalse(result.records[0].fingerprint.isEmpty)
    XCTAssertEqual(result.present, [result.records[0].id])
  }

  func testLibraryFileRoundTrip() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString + ".json")
    defer { try? FileManager.default.removeItem(at: url) }
    var file = LibraryFile()
    file.folders = [FolderRecord(path: "/a", recursive: true)]
    file.games = [GameRecord(path: "/a/b.nds", size: 5, fingerprint: "5:ab", title: "B")]
    file.save(url)
    XCTAssertEqual(LibraryFile.load(url), file)
    XCTAssertEqual(LibraryFile.load(url.appendingPathExtension("missing")), LibraryFile())
  }
}

final class ControlTests: XCTestCase {
  func testEveryButtonHasADistinctJoypadBit() {
    let bits = Control.buttons.compactMap(\.joypadBit)
    XCTAssertEqual(bits.count, 14)
    XCTAssertEqual(Set(bits).count, 14)
    XCTAssertTrue(bits.allSatisfy { (0...13).contains($0) })
    // Stored remappings from older versions rely on this order.
    XCTAssertEqual(
      Control.buttons.map(\.label),
      ["A", "B", "Select", "Start", "Right", "Left", "Up", "Down", "R", "L", "X", "Y", "ZL", "ZR"])
  }

  func testDefaultKeysAreCompleteAndDistinct() {
    XCTAssertEqual(Set(Control.defaultKeys.keys), Set(Control.allCases))
    XCTAssertEqual(Set(Control.defaultKeys.values).count, Control.allCases.count)
  }

  func testSystemsAreRecognisedByExtension() {
    XCTAssertEqual(System.of(URL(fileURLWithPath: "/x/Game.NDS")), .ds)
    XCTAssertEqual(System.of(URL(fileURLWithPath: "/x/Game.cci")), .threeDS)
    XCTAssertNil(System.of(URL(fileURLWithPath: "/x/Game.sav")))
    for system in System.allCases {
      XCTAssertEqual(system.core.screens.count, 2)
      for screen in system.core.screens {
        XCTAssertLessThanOrEqual(screen.x + screen.width, system.core.reference.width)
        XCTAssertLessThanOrEqual(screen.y + screen.height, system.core.reference.height)
      }
    }
  }
}
