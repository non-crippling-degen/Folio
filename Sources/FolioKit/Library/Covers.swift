// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CryptoKit
import ImageIO

/// Cover art. A cover the user chose is their data and lives in Application
/// Support. Downloaded box art can be fetched again and lives in Caches.
enum Covers {
  private static let memory: NSCache<NSString, NSImage> = {
    let cache = NSCache<NSString, NSImage>()
    cache.countLimit = 400
    return cache
  }()

  static func custom(_ id: String) -> URL { Paths.covers.appendingPathComponent(id) }
  static func boxArt(_ id: String) -> URL { Paths.boxArt.appendingPathComponent(id + ".png") }

  /// The game's cover scaled for display, decoded off the main thread.
  static func image(for game: Game) async -> NSImage? {
    if let cached = memory.object(forKey: game.id as NSString) { return cached }
    let id = game.id
    let image = await Task.detached(priority: .userInitiated) { () -> NSImage? in
      for url in [custom(id), boxArt(id)] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let thumbnail = CGImageSourceCreateThumbnailAtIndex(
            source, 0,
            [
              kCGImageSourceCreateThumbnailFromImageAlways: true,
              kCGImageSourceCreateThumbnailWithTransform: true,
              kCGImageSourceThumbnailMaxPixelSize: 720,
            ] as CFDictionary)
        else { continue }
        return NSImage(cgImage: thumbnail, size: .zero)
      }
      return nil
    }.value
    if let image { memory.setObject(image, forKey: id as NSString) }
    return image
  }

  static func setCustom(_ source: URL, for game: Game) throws {
    let data = try Data(contentsOf: source)
    guard NSImage(data: data) != nil else {
      throw NSError(
        domain: "Folio", code: 2,
        userInfo: [NSLocalizedDescriptionKey: "That file is not an image Folio can read."])
    }
    try data.write(to: custom(game.id), options: .atomic)
    memory.removeObject(forKey: game.id as NSString)
  }

  static func removeCustom(for game: Game) {
    try? files.removeItem(at: custom(game.id))
    memory.removeObject(forKey: game.id as NSString)
  }

  /// Looks the game up in the Libretro thumbnail collection by file name.
  /// Only names in the No-Intro style, "Title (Region)", can match. Returns
  /// whether art was saved.
  static func fetchBoxArt(for game: Game) async -> Bool {
    guard game.base.contains(" (") else { return false }
    let set = game.system == .ds ? "Nintendo - Nintendo DS" : "Nintendo - Nintendo 3DS"
    let name = game.base.components(separatedBy: CharacterSet(charactersIn: "&*/:`<>?\\|"))
      .joined(separator: "_")
    let names =
      name.contains("(USA)")
      ? [name, name.replacingOccurrences(of: "(USA)", with: "(USA, Australia)")] : [name]
    for candidate in names {
      for base in [
        URL(string: "https://raw.githubusercontent.com/libretro-thumbnails/")!
          .appendingPathComponent(set.replacingOccurrences(of: " ", with: "_"))
          .appendingPathComponent("master"),
        URL(string: "https://thumbnails.libretro.com")!.appendingPathComponent(set),
      ] {
        if Task.isCancelled { return false }
        let url = base.appendingPathComponent("Named_Boxarts").appendingPathComponent(
          candidate + ".png")
        guard let (data, response) = try? await URLSession.shared.data(from: url),
          (response as? HTTPURLResponse)?.statusCode == 200, NSImage(data: data) != nil
        else { continue }
        try? data.write(to: boxArt(game.id), options: .atomic)
        return true
      }
    }
    return false
  }

  /// Versions before the library database named covers after a hash of the
  /// game's path, directly in Application Support. Moves any such files to
  /// where this game's covers now live.
  static func adoptLegacy(path: String, id: String) {
    let hash = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
    for (suffix, destination) in [(".custom", custom(id)), (".box", boxArt(id))] {
      let old = Paths.support.appendingPathComponent(hash + suffix)
      guard files.fileExists(atPath: old.path) else { continue }
      if files.fileExists(atPath: destination.path) {
        try? files.removeItem(at: old)
      } else {
        try? files.moveItem(at: old, to: destination)
      }
    }
  }
  static var hasLegacyFiles: Bool {
    ((try? files.contentsOfDirectory(atPath: Paths.support.path)) ?? []).contains {
      $0.hasSuffix(".box") || $0.hasSuffix(".custom")
    }
  }
}
