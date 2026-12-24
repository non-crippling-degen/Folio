// SPDX-License-Identifier: GPL-3.0-or-later
import CryptoKit
import Foundation

struct FoundFile: Equatable {
  var path: String
  var size: Int64
  var modified: Double
}

enum Scanner {
  /// Game files in a folder, or nil when the folder cannot be read: missing,
  /// on an unmounted drive, or access was denied.
  static func games(in folder: URL, recursive: Bool) -> [FoundFile]? {
    let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
    var urls = [URL]()
    if recursive {
      var failed = false
      guard
        let walker = FileManager.default.enumerator(
          at: folder, includingPropertiesForKeys: keys,
          options: [.skipsHiddenFiles, .skipsPackageDescendants],
          errorHandler: { url, _ in
            // An unreadable subfolder is skipped. An unreadable root fails.
            if url.standardizedFileURL == folder.standardizedFileURL { failed = true }
            return true
          })
      else { return nil }
      for case let url as URL in walker where System.of(url) != nil { urls.append(url) }
      if failed || !FileManager.default.fileExists(atPath: folder.path) { return nil }
    } else {
      guard
        let contents = try? FileManager.default.contentsOfDirectory(
          at: folder, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)
      else { return nil }
      urls = contents.filter { System.of($0) != nil }
    }
    return urls.compactMap { url in
      guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true
      else { return nil }
      return FoundFile(
        path: url.path, size: Int64(values.fileSize ?? 0),
        modified: values.contentModificationDate?.timeIntervalSince1970 ?? 0)
    }
  }

  /// Identifies a file by its size and a hash of nine 64 KiB samples spread
  /// across it. Hashing whole multi-gigabyte 3DS images on every new file
  /// would make adding a library slow, especially from external drives.
  static func fingerprint(_ path: String) -> String? {
    guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
    defer { try? handle.close() }
    guard let size = try? handle.seekToEnd() else { return nil }
    let block: UInt64 = 64 << 10, samples: UInt64 = 9
    var hash = SHA256()
    do {
      if size <= block * samples {
        try handle.seek(toOffset: 0)
        hash.update(data: try handle.readToEnd() ?? Data())
      } else {
        for i in 0..<samples {
          try handle.seek(toOffset: (size - block) / (samples - 1) * i)
          hash.update(data: try handle.read(upToCount: Int(block)) ?? Data())
        }
      }
    } catch { return nil }
    let digest = hash.finalize().prefix(16).map { String(format: "%02x", $0) }.joined()
    return "\(size):\(digest)"
  }

  /// Matches the files found on disk against the known records.
  ///
  /// A file at a known path keeps its record. A file at a new path takes over
  /// the record of a game that is no longer where it was and has the same
  /// content, so titles and covers follow games that are moved or renamed.
  /// Anything else gets a new record. Records without a file are kept.
  /// Returns the records and the identifiers of those with a file.
  static func reconcile(
    records: [GameRecord], found: [FoundFile], fingerprint: (String) -> String?
  ) -> (records: [GameRecord], present: Set<String>) {
    var records = records
    var present = Set<String>()
    var byPath = [String: Int]()
    for (index, record) in records.enumerated() { byPath[record.path] = index }
    var unmatched = [FoundFile]()
    var seen = Set<String>()
    for file in found where seen.insert(file.path).inserted {
      guard let index = byPath[file.path] else {
        unmatched.append(file)
        continue
      }
      if records[index].size != file.size || records[index].modified != file.modified
        || records[index].fingerprint.isEmpty
      {
        records[index].size = file.size
        records[index].modified = file.modified
        records[index].fingerprint = fingerprint(file.path) ?? records[index].fingerprint
      }
      present.insert(records[index].id)
    }
    var missing = [String: [Int]]()
    for (index, record) in records.enumerated()
    where !present.contains(record.id) && !record.fingerprint.isEmpty {
      missing[record.fingerprint, default: []].append(index)
    }
    for file in unmatched {
      let print = fingerprint(file.path) ?? ""
      if let index = missing[print]?.first {
        missing[print]?.removeFirst()
        records[index].path = file.path
        records[index].size = file.size
        records[index].modified = file.modified
        present.insert(records[index].id)
      } else {
        let record = GameRecord(
          path: file.path, size: file.size, modified: file.modified, fingerprint: print)
        records.append(record)
        present.insert(record.id)
      }
    }
    return (records, present)
  }
}
