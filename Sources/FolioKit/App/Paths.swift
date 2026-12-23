// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

let prefs = UserDefaults.standard
let files = FileManager.default

/// Where Folio keeps its data. Everything is under the standard per-user
/// macOS directories.
enum Paths {
  private static func user(_ directory: FileManager.SearchPathDirectory) -> URL {
    files.urls(for: directory, in: .userDomainMask)[0]
  }
  private static func made(_ url: URL) -> URL {
    try? files.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }
  /// ~/Library/Application Support/Folio: library database, cores, custom
  /// covers and the cores' own data.
  static let support = made(
    user(.applicationSupportDirectory).appendingPathComponent("Folio", isDirectory: true))
  static let cores = made(support.appendingPathComponent("Cores", isDirectory: true))
  static let covers = made(support.appendingPathComponent("Covers", isDirectory: true))
  /// Saves for games whose own folder cannot be written to.
  static let saves = made(support.appendingPathComponent("Saves", isDirectory: true))
  /// ~/Library/Caches/Folio: downloaded box art. Safe to delete.
  static let boxArt = made(
    user(.cachesDirectory).appendingPathComponent("Folio/BoxArt", isDirectory: true))
  /// ~/Library/Logs/Folio
  static let logs = made(
    user(.libraryDirectory).appendingPathComponent("Logs/Folio", isDirectory: true))
  static let coreLog = logs.appendingPathComponent("Core.log")
  static let library = support.appendingPathComponent("Library.json")
}
