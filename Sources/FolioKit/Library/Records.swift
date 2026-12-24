// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// A folder the user added to the library.
struct FolderRecord: Codable, Identifiable, Equatable {
  var id = UUID()
  var path: String
  /// Follows the folder when it is renamed or moved.
  var bookmark: Data?
  var recursive = false
}

/// What Folio remembers about one game file. Records outlive the file being
/// unavailable, so a game on an unplugged drive keeps its title and cover.
struct GameRecord: Codable, Identifiable, Equatable {
  var id = UUID().uuidString
  var path: String
  var size: Int64 = 0
  var modified: Double = 0
  /// Content fingerprint, used to recognise the file after it moves.
  var fingerprint = ""
  /// The user's own title, if they renamed the game.
  var title: String?
  /// When an online box art lookup last found nothing.
  var artChecked: Double?
}

struct LibraryFile: Codable, Equatable {
  var version = 1
  var folders = [FolderRecord]()
  var games = [GameRecord]()

  static func load(_ url: URL) -> LibraryFile {
    guard let data = try? Data(contentsOf: url),
      let file = try? JSONDecoder().decode(LibraryFile.self, from: data)
    else { return LibraryFile() }
    return file
  }
  func save(_ url: URL) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    do { try encoder.encode(self).write(to: url, options: .atomic) } catch {
      log.error("Could not save the library: \(error.localizedDescription, privacy: .public)")
    }
  }
}

/// A game that is present in the library right now.
struct Game: Identifiable, Hashable {
  /// The record identifier. Stays the same when the file moves.
  let id: String
  let url: URL
  let system: System
  let title: String

  /// File name without its extension.
  var base: String { url.deletingPathExtension().lastPathComponent }
  var key: String { id }

  static func == (a: Game, b: Game) -> Bool { a.id == b.id }
  func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
