// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Brings data written by older versions of Folio up to date. Each step runs
/// once, in order, and must be safe to run on a fresh install.
enum Migration {
  static let current = 1

  static func run() {
    let from = prefs.integer(forKey: "dataVersion")
    if from < 1 { moveCores() }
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
}
