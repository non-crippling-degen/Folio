// SPDX-License-Identifier: GPL-3.0-or-later
import FolioCore
import Foundation

/// One running game. Owns the emulation thread.
///
/// Core initialisation, every frame and teardown happen on one dedicated OS
/// thread. Apple Silicon JIT write protection is per thread, and an earlier
/// build that ran the core on a dispatch queue crashed when the queue moved
/// between threads. Nothing else may call the core.
final class Session {
  let game: Game
  /// Where the cartridge save is read and written, for cores that leave saves
  /// to the host.
  let saveURL: URL?
  /// Called on the main thread when the game stops by itself. The message is
  /// nil when the reason is a save that could not be written.
  var onHalt: ((String?) -> Void)?
  /// How the core is drawing, for the performance readout. Set by the time
  /// `boot` reports.
  private(set) var renderer = "Software"
  /// Why the game is drawn in software although Vulkan was wanted.
  private(set) var fallback: String?

  private let audio = AudioOutput()
  private let gate = NSCondition()
  private var closing = false, discard = false, finished = false
  private var activity: NSObjectProtocol?

  init(game: Game) {
    self.game = game
    saveURL = game.system.core.hostManagedSave ? Self.saveURL(for: game) : nil
  }

  /// Where a game's cartridge save is, without creating anything. Saves live
  /// next to the game, as other emulators expect. When that folder is
  /// read-only the save is kept in Application Support instead.
  static func saveLocation(for game: Game) -> URL {
    let beside = game.url.deletingPathExtension().appendingPathExtension("sav")
    let fallback = Paths.saves.appendingPathComponent("\(game.base) [\(game.key.prefix(8))].sav")
    if files.fileExists(atPath: fallback.path) { return fallback }
    return files.isWritableFile(atPath: game.url.deletingLastPathComponent().path)
      ? beside : fallback
  }

  private static func saveURL(for game: Game) -> URL {
    let url = saveLocation(for: game)
    let beside = game.url.deletingPathExtension().appendingPathExtension("sav")
    if url != beside, !files.fileExists(atPath: url.path), files.fileExists(atPath: beside.path) {
      // Continue from the read-only save without touching it.
      try? files.copyItem(at: beside, to: url)
    }
    return url
  }

  /// Starts the game. `ready` runs on the main thread with nil, or with the
  /// reason the game could not start.
  func boot(ready: @escaping (String?) -> Void) {
    let thread = Thread { [self] in
      let failure = open()
      DispatchQueue.main.async {
        if failure == nil { self.started() }
        ready(failure)
      }
      if failure == nil { run() }
    }
    thread.name = "Folio.Core"
    thread.stackSize = 8 << 20
    thread.qualityOfService = .userInteractive
    thread.start()
  }

  /// Saves and closes the game. Returns false, leaving the game halted, when
  /// the save could not be written and `discard` is false. Main thread.
  func shutdown(discard: Bool = false) -> Bool {
    audio.stop()
    gate.lock()
    defer { gate.unlock() }
    self.discard = discard
    closing = true
    gate.signal()
    while closing && !finished { gate.wait() }
    if finished, let activity {
      ProcessInfo.processInfo.endActivity(activity)
      self.activity = nil
    }
    return finished
  }

  private func started() {
    // Keeps timers precise and the display awake: controller input does not
    // count as user activity to macOS.
    activity = ProcessInfo.processInfo.beginActivity(
      options: [.userInitiated, .latencyCritical, .idleDisplaySleepDisabled],
      reason: "Playing a game")
    Cores.shared.loaded.insert(game.system)
    do { try audio.start(sampleRate: folioSampleRate()) } catch {
      app.m.failure = "Sound is unavailable. \(error.localizedDescription)"
    }
    if let fallback {
      app.m.failure =
        "Vulkan rendering could not start, so this game is using the slower software renderer.\n\n\(fallback)"
    }
  }

  /// Opens the game with the core's Vulkan renderer when the core has one,
  /// the user wants it and MoltenVK is present. If that fails for any reason
  /// the game is opened again in software, which also reports a game the core
  /// cannot load at all.
  private func open() -> String? {
    let core = game.system.core
    guard let hardware = core.hardware, prefs.bool(forKey: "hardware"),
      let library = Paths.moltenVK
    else { return open(core.options, vulkan: nil) }
    let scale = min(max(prefs.integer(forKey: "scale"), 1), hardware.maxScale)
    var options = core.options.merging(hardware.options) { $1 }
    options[hardware.scale] = String(scale)
    guard let failure = open(options, vulkan: library) else {
      renderer = "Vulkan \(scale)x"
      return nil
    }
    log.notice("Vulkan rendering failed, trying software. \(failure, privacy: .public)")
    let second = open(core.options, vulkan: nil)
    // The last paragraph is what the core or the host said went wrong.
    if second == nil { fallback = failure.components(separatedBy: "\n\n").last }
    return second
  }

  private func open(_ settings: [String: String], vulkan: URL?) -> String? {
    let core = game.system.core
    for (name, value) in core.environment { setenv(name, value, 1) }
    var owned = [UnsafeMutablePointer<CChar>]()
    defer { owned.forEach { free($0) } }
    func c(_ string: String) -> UnsafePointer<CChar> {
      owned.append(strdup(string))
      return UnsafePointer(owned.last!)
    }
    let pairs = settings.flatMap { [$0.key, $0.value] }
    let options = UnsafeMutablePointer<UnsafePointer<CChar>?>.allocate(capacity: pairs.count + 1)
    defer { options.deallocate() }
    for (i, text) in pairs.enumerated() { options[i] = c(text) }
    options[pairs.count] = nil

    var config = FolioConfig()
    config.corePath = c(core.url.path)
    config.nameMatch = c(core.nameMatch)
    config.gamePath = c(game.url.path)
    config.systemDirectory = c(core.dataFolder.path)
    config.saveDirectory = c(core.dataFolder.path)
    config.sramPath = saveURL.map { c($0.path) }
    config.logPath = c(Paths.coreLog.path)
    config.options = UnsafePointer(options)
    config.referenceWidth = core.reference.width
    config.referenceHeight = core.reference.height
    config.screenCount = Int32(core.screens.count)
    config.screens.0 = core.screens[0]
    if core.screens.count > 1 { config.screens.1 = core.screens[1] }
    config.touchScreen = core.touchScreen
    config.vulkanLibrary = vulkan.map { c($0.path) }
    return folioOpen(&config).map { String(cString: $0) }
  }

  /// Asks the scheduler to wake this thread on time. Measured with
  /// `folio-bench timers`: an ordinary thread wakes 2 to 3 ms after a frame
  /// deadline with several milliseconds of jitter, a time-constraint thread
  /// within about 50 µs, without spinning.
  private static func makeRealTime(frame: UInt64) {
    var policy = thread_time_constraint_policy_data_t(
      period: UInt32(frame), computation: UInt32(frame / 2), constraint: UInt32(frame),
      preemptible: 1)
    let count = mach_msg_type_number_t(
      MemoryLayout<thread_time_constraint_policy_data_t>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &policy) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        thread_policy_set(
          pthread_mach_thread_np(pthread_self()),
          thread_policy_flavor_t(THREAD_TIME_CONSTRAINT_POLICY), $0, count)
      }
    }
    if result != KERN_SUCCESS { log.notice("Real-time scheduling unavailable (\(result)).") }
  }

  private func run() {
    var timebase = mach_timebase_info_data_t()
    mach_timebase_info(&timebase)
    let ticksPerSecond = 1e9 * Double(timebase.denom) / Double(timebase.numer)
    Self.makeRealTime(frame: UInt64(ticksPerSecond / folioFrameRate()))
    var next = mach_absolute_time()
    var halted = false
    while true {
      gate.lock()
      while halted && !closing { gate.wait() }
      if closing {
        if discard || folioFlushSave() {
          folioClose()
          finished = true
          gate.broadcast()
          gate.unlock()
          return
        }
        // The save could not be written. Stay loaded so it can be retried.
        closing = false
        halted = true
        gate.broadcast()
        gate.unlock()
        continue
      }
      gate.unlock()

      let status = folioRunFrame()
      if status != FolioRunning {
        halted = true
        let message: String? =
          switch status {
          case FolioSaveFailed: nil
          case FolioVideoUnsupported: "The core produced a picture Folio cannot display."
          default: "The core stopped the game."
          }
        DispatchQueue.main.async { self.onHalt?(message) }
        continue
      }

      // Pace to the core's own frame rate, independent of any display.
      let frame = UInt64(ticksPerSecond / folioFrameRate())
      next += frame
      let now = mach_absolute_time()
      if next > now {
        mach_wait_until(next)
      } else if now - next > frame * 3 {
        next = now  // Fell behind, for example after sleep. Do not sprint.
      }
    }
  }
}
