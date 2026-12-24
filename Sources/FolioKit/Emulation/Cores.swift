// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit

/// Installs the emulator cores. They are downloaded on request or chosen
/// from disk, never bundled.
final class Cores: ObservableObject {
  static let shared = Cores()
  static let source = "https://buildbot.libretro.com/nightly/apple/osx/arm64/latest/"

  @Published private(set) var installed = Set(System.allCases.filter { $0.core.isInstalled })
  @Published private(set) var busy: System?
  @Published var message = ""
  /// Cores loaded into this process. A replaced file is only picked up after
  /// a restart, since cores are never unloaded.
  var loaded = Set<System>()

  struct Failure: LocalizedError {
    var errorDescription: String?
  }

  func installedDate(_ system: System) -> Date? {
    (try? files.attributesOfItem(atPath: system.core.url.path))?[.modificationDate] as? Date
  }

  /// Downloads the core from the Libretro build server.
  func download(_ system: System) {
    run(system) {
      let core = system.core
      let (zip, response) = try await URLSession.shared.download(
        from: URL(string: Self.source + core.file + ".zip")!)
      defer { try? files.removeItem(at: zip) }
      guard let http = response as? HTTPURLResponse, http.statusCode == 200,
        http.url?.host == "buildbot.libretro.com", http.url?.scheme == "https"
      else { throw Failure(errorDescription: "The download failed. Check your connection and try again.") }
      let extracted = Paths.cores.appendingPathComponent(UUID().uuidString)
      defer { try? files.removeItem(at: extracted) }
      try Self.process("/usr/bin/unzip", ["-p", zip.path, core.file], output: extracted)
      try Self.install(extracted, as: core)
    }
  }

  /// Installs a core file the user built or downloaded themselves.
  func chooseFile(_ system: System) {
    let panel = NSOpenPanel()
    panel.message = "Choose \(system.core.file), built for Apple Silicon."
    panel.allowedContentTypes = [.init(filenameExtension: "dylib")].compactMap { $0 }
    guard panel.runModal() == .OK, let url = panel.url else { return }
    run(system) {
      let copy = Paths.cores.appendingPathComponent(UUID().uuidString)
      defer { try? files.removeItem(at: copy) }
      try files.copyItem(at: url, to: copy)
      try Self.install(copy, as: system.core)
    }
  }

  private func run(_ system: System, _ work: @escaping () async throws -> Void) {
    guard busy == nil else { return }
    busy = system
    message = ""
    Task { @MainActor in
      do {
        try await work()
        installed.insert(system)
        if loaded.contains(system) { message = "Quit and reopen Folio to use the new core." }
      } catch { message = error.localizedDescription }
      busy = nil
    }
  }

  /// Checks that the file is an arm64 library, signs it for this Mac and
  /// moves it into place.
  private static func install(_ file: URL, as core: CoreProfile) throws {
    do { try process("/usr/bin/lipo", ["-verify_arch", "arm64", file.path]) } catch {
      throw Failure(errorDescription: "That file is not an Apple Silicon core.")
    }
    try process("/usr/bin/codesign", ["--force", "--sign", "-", file.path])
    _ = try? files.removeItem(at: core.url)
    try files.moveItem(at: file, to: core.url)
  }

  private static func process(_ path: String, _ arguments: [String], output: URL? = nil) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.standardError = FileHandle.nullDevice
    var handle: FileHandle?
    if let output {
      files.createFile(atPath: output.path, contents: nil)
      handle = try FileHandle(forWritingTo: output)
      process.standardOutput = handle
    } else {
      process.standardOutput = FileHandle.nullDevice
    }
    defer { try? handle?.close() }
    try process.run()
    process.waitUntilExit()
    if process.terminationStatus != 0 {
      throw Failure(errorDescription: "The core could not be installed.")
    }
  }
}
