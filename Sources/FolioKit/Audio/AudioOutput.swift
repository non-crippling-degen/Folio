// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import FolioCore

/// Plays the running core's audio. Main thread only.
///
/// The source node pulls from the host's ring buffer on the audio render
/// thread. The host stretches playback slightly to hold its buffer level, so
/// the emulation clock and the sound hardware clock never drift apart.
final class AudioOutput {
  private let engine = AVAudioEngine()
  private var node: AVAudioSourceNode?
  private var format: AVAudioFormat?
  private var observer: NSObjectProtocol?

  func start(sampleRate: Double) throws {
    stop()
    guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else {
      throw NSError(
        domain: "Folio", code: 1,
        userInfo: [NSLocalizedDescriptionKey: "Unsupported sample rate \(sampleRate)."])
    }
    let node = AVAudioSourceNode(format: format) { _, _, count, buffers in
      let list = UnsafeMutableAudioBufferListPointer(buffers)
      guard list.count >= 2, let left = list[0].mData, let right = list[1].mData else {
        return noErr
      }
      _ = folioAudioRead(
        left.assumingMemoryBound(to: Float.self), right.assumingMemoryBound(to: Float.self),
        Int32(count))
      return noErr
    }
    self.node = node
    self.format = format
    engine.attach(node)
    engine.connect(node, to: engine.mainMixerNode, format: format)
    // The engine stops itself when the output device changes, for example
    // when headphones connect. Rebuild the route and carry on.
    observer = NotificationCenter.default.addObserver(
      forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
    ) { [weak self] _ in self?.restart() }
    try engine.start()
  }

  private func restart() {
    guard let node, let format else { return }
    engine.connect(node, to: engine.mainMixerNode, format: format)
    do { try engine.start() } catch {
      log.error("Audio restart failed: \(error.localizedDescription, privacy: .public)")
    }
  }

  func stop() {
    if let observer { NotificationCenter.default.removeObserver(observer) }
    observer = nil
    engine.stop()
    if let node { engine.detach(node) }
    node = nil
    format = nil
  }
}
