// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import FolioCore
import MetalKit

final class Metal {
  static let shared = Metal()
  var problem: String?
  let gpu = MTLCreateSystemDefaultDevice()!
  var pipeline: MTLRenderPipelineState!
  let queue: MTLCommandQueue
  init() {
    queue = gpu.makeCommandQueue()!
    let source = """
      #include <metal_stdlib>
      using namespace metal;
      struct Out { float4 p [[position]]; float2 uv; };
      vertex Out folioVertex(uint i [[vertex_id]]) {
      float2 uv=float2(i&1,i>>1);
      return {float4(uv*float2(2,-2)+float2(-1,1),0,1),uv};
      }
      fragment float4 folioFragment(Out v [[stage_in]],texture2d<float> img [[texture(0)]],constant int &useLinear [[buffer(0)]]) {
      constexpr sampler crisp(filter::nearest);
      constexpr sampler soft(filter::linear);
      float4 c=useLinear ? img.sample(soft,v.uv):img.sample(crisp,v.uv);
      return float4(c.rgb,1.0);
      }
      """
    do {
      let lib = try gpu.makeLibrary(source: source, options: nil)
      let p = MTLRenderPipelineDescriptor()
      p.vertexFunction = lib.makeFunction(name: "folioVertex")
      p.fragmentFunction = lib.makeFunction(name: "folioFragment")
      p.colorAttachments[0].pixelFormat = .bgra8Unorm
      pipeline = try gpu.makeRenderPipelineState(descriptor: p)
    } catch { problem = error.localizedDescription }
  }
}
final class Panel: MTKView {
  let index: Int32
  let az: Bool
  let w: Int, h: Int
  let texture: MTLTexture
  let buffer: MTLBuffer
  init(_ i: Int, _ is3D: Bool) {
    index = Int32(i)
    az = is3D
    w = az ? (i == 0 ? 400 : 320) : 256
    h = az ? 240 : 192
    let gpu = Metal.shared.gpu
    let spec = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
    spec.storageMode = .shared
    texture = gpu.makeTexture(descriptor: spec)!
    buffer = gpu.makeBuffer(length: w * h * 4, options: .storageModeShared)!
    super.init(frame: .zero, device: gpu)
    clearColor = MTLClearColorMake(0, 0, 0, 1)
    isPaused = true
    enableSetNeedsDisplay = true
  }
  required init(coder: NSCoder) { fatalError() }
  override var isFlipped: Bool { true }
  func viewport(_ size: CGSize) -> CGRect {
    var s = min(size.width / CGFloat(w), size.height / CGFloat(h))
    if prefs.bool(forKey: "integer") && s >= 1 { s = floor(s) }
    let a = floor(CGFloat(w) * s)
    let b = floor(CGFloat(h) * s)
    return CGRect(
      x: floor((size.width - a) / 2), y: floor((size.height - b) / 2), width: a, height: b)
  }
  override func draw(_ dirtyRect: NSRect) {
    guard window != nil, let pass = currentRenderPassDescriptor, let surface = currentDrawable,
      let command = Metal.shared.queue.makeCommandBuffer(),
      let render = command.makeRenderCommandEncoder(descriptor: pass)
    else { return }
    let v = viewport(drawableSize)
    corePixels(buffer.contents(), index)
    texture.replace(
      region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: buffer.contents(),
      bytesPerRow: w * 4)
    render.setViewport(
      MTLViewport(
        originX: v.minX, originY: v.minY, width: v.width, height: v.height, znear: 0, zfar: 1))
    render.setRenderPipelineState(Metal.shared.pipeline)
    render.setFragmentTexture(texture, index: 0)
    var smooth: Int32 = prefs.bool(forKey: "smooth") ? 1 : 0
    render.setFragmentBytes(&smooth, length: 4, index: 0)
    render.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    render.endEncoding()
    command.present(surface)
    command.commit()
  }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func mouseDown(with event: NSEvent) { mouseDragged(with: event) }
  override func mouseDragged(with event: NSEvent) {
    guard index == 1, bounds.width > 0, bounds.height > 0 else { return }
    let p = convert(event.locationInWindow, from: nil)
    let point = CGPoint(
      x: p.x * drawableSize.width / bounds.width, y: p.y * drawableSize.height / bounds.height)
    let v = viewport(drawableSize)
    guard v.contains(point) else {
      mouseUp(with: event)
      return
    }
    let x = Int32((point.x - v.minX) / v.width * CGFloat(w))
    let y = Int32((point.y - v.minY) / v.height * CGFloat(h))
    coreTouch(x, y)
  }
  override func mouseUp(with event: NSEvent) { if index == 1 { coreTouch(-1, -1) } }
}
final class Pair: NSView {
  let panels: [Panel]
  let mode: Layout
  init(_ items: [Panel], _ mode: Layout) {
    panels = items
    self.mode = mode
    super.init(frame: .zero)
    wantsLayer = true
    layer?.backgroundColor = NSColor.black.cgColor
    for view in items {
      view.removeFromSuperview()
      addSubview(view)
    }
  }
  required init?(coder: NSCoder) { fatalError() }
  override func layout() {
    super.layout()
    if panels.count == 1 {
      panels[0].frame = bounds
      return
    }
    if mode == .stacked {
      let mid = floor(bounds.height / 2)
      panels[0].frame = NSRect(x: 0, y: mid, width: bounds.width, height: bounds.height - mid)
      panels[1].frame = NSRect(x: 0, y: 0, width: bounds.width, height: mid)
    } else {
      let mid = floor(bounds.width * CGFloat(panels[0].w) / CGFloat(panels[0].w + panels[1].w))
      panels[0].frame = NSRect(x: 0, y: 0, width: mid, height: bounds.height)
      panels[1].frame = NSRect(x: mid, y: 0, width: bounds.width - mid, height: bounds.height)
    }
  }
}
final class Engine {
  let audio = AVAudioEngine()
  // Initialization, JIT execution and deinitialization must stay on one OS thread.
  private let gate = NSCondition()
  private var closing = false, discard = false, finished = false
  func boot(_ g: Game, ready: @escaping (String?) -> Void) {
    let worker = Thread { [self] in
      if let message = initialize(g) {
        ready(message)
        return
      }
      ready(nil)
      let interval = 1.0 / coreFPS()
      var next = ProcessInfo.processInfo.systemUptime
      var halted = false
      while true {
        gate.lock()
        while halted && !closing { gate.wait() }
        if closing {
          if discard || coreFlush() {
            audio.stop()
            coreClose()
            finished = true
            gate.broadcast()
            gate.unlock()
            return
          }
          closing = false
          halted = true
          gate.broadcast()
          gate.unlock()
          continue
        }
        gate.unlock()
        if !coreFrame() {
          halted = true
          DispatchQueue.main.async {
            if app.engine === self && app.game != nil {
              app.stop()
              app.m.failure = "The core stopped. Check the game and save directory."
            }
          }
          continue
        }
        next += interval
        let now = ProcessInfo.processInfo.systemUptime
        if next > now {
          Thread.sleep(forTimeInterval: next - now)
        } else if now - next > interval * 3 {
          next = now
        }
      }
    }
    worker.name = "Folio.Core"
    worker.stackSize = 8 * 1024 * 1024
    worker.qualityOfService = .userInteractive
    worker.start()
  }
  func shutdown(discard: Bool = false) -> Bool {
    gate.lock()
    defer { gate.unlock() }
    self.discard = discard
    closing = true
    gate.signal()
    while closing && !finished { gate.wait() }
    return finished
  }
  private func initialize(_ g: Game) -> String? {
    let az = g.az
    let folder = support.appendingPathComponent(az ? "Azahar" : "melonDS DS")
    try? files.createDirectory(at: folder, withIntermediateDirectories: true)
    if let e = coreOpen(g.id, (az ? coreURL : dsURL).path, folder.path, g.save.path, az) {
      return String(cString: e)
    }
    let format = AVAudioFormat(standardFormatWithSampleRate: coreRate(), channels: 2)!
    let node = AVAudioSourceNode(format: format) { _, _, count, buffers in
      let b = UnsafeMutableAudioBufferListPointer(buffers)
      guard b.count >= 2, let l = b[0].mData, let r = b[1].mData else { return noErr }
      _ = coreAudio(
        l.assumingMemoryBound(to: Float.self), r.assumingMemoryBound(to: Float.self), Int32(count))
      return noErr
    }

    audio.attach(node)
    audio.connect(node, to: audio.mainMixerNode, format: format)
    do { try audio.start() } catch {
      DispatchQueue.main.async {
        app.m.failure = "Sound unavailable. " + error.localizedDescription
      }
    }
    return nil
  }
}
