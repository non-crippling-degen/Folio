// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Brings data written by older versions of Folio up to date. Each step runs
/// once, in order, and is safe on a fresh install. Bump `current` and add a
/// step whenever stored data changes shape.
enum Migration {
  static let current = 2

  static func run() {
    prefs.register(
      defaults: ["boxArt": true, "tile": 158.0, "gap": 0, "hardware": true, "scale": 1])
    let from = prefs.integer(forKey: "dataVersion")
    if from < 1 { moveCores() }
    if from < 2 { buildLibrary() }
    prefs.set(current, forKey: "dataVersion")
  }

  /// Version 0 kept downloaded cores directly in Application Support/Folio.
  private static func moveCores() {
    for system in System.allCases {
      let old = Paths.support.appendingPathComponent(system.core.file)
      if files.fileExists(atPath: old.path), !system.core.isInstalled {
        try? files.moveItem(at: old, to: system.core.url)
      }
    }
  }

  /// Versions 0 and 1 kept folders and renamed titles in preferences, keyed
  /// by path. They move into the library database, where games have stable
  /// identifiers. Covers from those versions are adopted during scanning.
  private static func buildLibrary() {
    guard !files.fileExists(atPath: Paths.library.path) else { return }
    let file = library(from: prefs.dictionaryRepresentation())
    if !file.folders.isEmpty || !file.games.isEmpty {
      file.save(Paths.library)
      // Someone who already set Folio up does not need the welcome screens.
      prefs.set(true, forKey: "onboarded")
    }
    for key in prefs.dictionaryRepresentation().keys
    where key == "folders" || key == "selected" || key.hasPrefix("title/") {
      prefs.removeObject(forKey: key)
    }
  }

  static func library(from old: [String: Any]) -> LibraryFile {
    var file = LibraryFile()
    for path in old["folders"] as? [String] ?? [] {
      file.folders.append(
        FolderRecord(path: path, bookmark: try? URL(fileURLWithPath: path).bookmarkData()))
    }
    // Keys were "title" followed by the absolute path.
    for (key, value) in old.sorted(by: { $0.key < $1.key }) where key.hasPrefix("title/") {
      if let title = value as? String {
        file.games.append(GameRecord(path: String(key.dropFirst(5)), title: title))
      }
    }
    return file
  }
}
