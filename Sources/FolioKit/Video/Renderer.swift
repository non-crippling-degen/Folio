// SPDX-License-Identifier: GPL-3.0-or-later
import FolioCore
import Metal

/// Metal objects shared by every screen view. Built once.
final class Renderer {
  static let shared = Renderer()
  let device: MTLDevice?
  let queue: MTLCommandQueue?
  private(set) var pipeline: MTLRenderPipelineState?
  private(set) var nearest: MTLSamplerState?
  private(set) var linear: MTLSamplerState?
  /// Why rendering is unavailable, if it is.
  private(set) var problem: String?

  private static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    struct Out { float4 position [[position]]; float2 uv; };
    vertex Out folioVertex(uint i [[vertex_id]]) {
      float2 uv = float2(i & 1, i >> 1);
      return { float4(uv * float2(2, -2) + float2(-1, 1), 0, 1), uv };
    }
    fragment float4 folioFragment(Out in [[stage_in]], texture2d<float> image [[texture(0)]],
                                  sampler filter [[sampler(0)]]) {
      return float4(image.sample(filter, in.uv).rgb, 1);
    }
    """

  private init() {
    device = MTLCreateSystemDefaultDevice()
    queue = device?.makeCommandQueue()
    guard let device, queue != nil else {
      problem = "This Mac has no Metal graphics device."
      return
    }
    do {
      let library = try device.makeLibrary(source: Self.shader, options: nil)
      let descriptor = MTLRenderPipelineDescriptor()
      descriptor.vertexFunction = library.makeFunction(name: "folioVertex")
      descriptor.fragmentFunction = library.makeFunction(name: "folioFragment")
      descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
      pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
    } catch { problem = error.localizedDescription }
    let sampler = MTLSamplerDescriptor()
    nearest = device.makeSamplerState(descriptor: sampler)
    sampler.minFilter = .linear
    sampler.magFilter = .linear
    linear = device.makeSamplerState(descriptor: sampler)
  }
}

/// The running game's picture as Metal textures.
///
/// The host keeps a few frame buffers in page-aligned memory. Each is wrapped
/// in a texture that shares that memory, so a frame goes from the core to the
/// GPU with the single copy the host makes when it cuts the core's frame into
/// screens. A core that renders with Vulkan fills textures of the host's
/// instead, at its internal resolution, and those are used as they are. Main
/// thread only.
final class FrameSource {
  let sizes: [CGSize]
  /// `[buffer][screen]`, sharing memory with the host.
  private var shared = [[MTLTexture]]()
  /// Used when shared textures are unavailable: one texture per screen,
  /// refilled when a new frame arrives.
  private var copies = [MTLTexture]()
  private var copied: Int32 = -1
  private var askedHost = false

  init?(system: System) {
    guard let device = Renderer.shared.device else { return nil }
    sizes = system.screens
    let descriptors = sizes.map { size -> MTLTextureDescriptor in
      let d = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .bgra8Unorm, width: Int(size.width), height: Int(size.height),
        mipmapped: false)
      d.storageMode = .shared
      d.usage = .shaderRead
      return d
    }
    let alignment = device.minimumLinearTextureAlignment(for: .bgra8Unorm)
    build: for buffer in 0..<FOLIO_VIDEO_BUFFERS {
      var row = [MTLTexture]()
      for (screen, descriptor) in descriptors.enumerated() {
        let bytesPerRow = descriptor.width * 4
        guard bytesPerRow % alignment == 0,
          let memory = folioVideoStorage(buffer, Int32(screen)),
          let storage = device.makeBuffer(
            bytesNoCopy: memory, length: Int(FOLIO_SCREEN_BYTES), options: .storageModeShared,
            deallocator: nil),
          let texture = storage.makeTexture(
            descriptor: descriptor, offset: 0, bytesPerRow: bytesPerRow)
        else {
          shared = []
          break build
        }
        row.append(texture)
      }
      shared.append(row)
    }
    if shared.isEmpty {
      log.notice("Shared frame textures unavailable. Copying frames instead.")
      copies = descriptors.compactMap { device.makeTexture(descriptor: $0) }
      guard copies.count == sizes.count else { return nil }
    }
  }

  /// The newest frame, or nil before the core has drawn one. `serial` changes
  /// whenever the picture does.
  func latest() -> (serial: Int32, textures: [MTLTexture])? {
    let buffer = folioVideoAcquire()
    guard buffer >= 0 else { return nil }
    if !askedHost {
      // The host makes all of a game's textures before it publishes the
      // first frame, and they live until the game closes. Taking them once,
      // here, keeps them alive for as long as a view may draw them.
      askedHost = true
      let drawn = (0..<FOLIO_VIDEO_BUFFERS).map { buffer in
        sizes.indices.compactMap { screen in
          folioVideoTexture(buffer, Int32(screen)).map {
            Unmanaged<AnyObject>.fromOpaque($0).takeUnretainedValue() as! MTLTexture
          }
        }
      }
      if drawn.allSatisfy({ $0.count == sizes.count }) { shared = drawn }
    }
    if !shared.isEmpty { return (buffer, shared[Int(buffer)]) }
    if buffer != copied {
      for (screen, texture) in copies.enumerated() {
        guard let memory = folioVideoStorage(buffer, Int32(screen)) else { continue }
        texture.replace(
          region: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0,
          withBytes: memory, bytesPerRow: texture.width * 4)
      }
      copied = buffer
    }
    return (buffer, copies)
  }
}
