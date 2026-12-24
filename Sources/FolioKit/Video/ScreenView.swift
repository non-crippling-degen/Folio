// SPDX-License-Identifier: GPL-3.0-or-later
import FolioCore
import MetalKit

/// Draws one or both console screens and turns clicks on the touch screen
/// into touch input.
///
/// A display link tied to the screen the view is on asks for a redraw at that
/// display's refresh rate. The view only draws when the core has produced a
/// new frame or its own geometry changed, so a 120 Hz display shows each frame
/// at the next refresh, and nothing is drawn while the window is hidden.
/// Emulation timing never depends on this.
final class ScreenView: MTKView {
  let system: System
  let source: FrameSource
  var arrangement: Arrangement { didSet { stale = true } }
  private var link: CADisplayLink?
  private var drawn: Int32 = -1
  private var stale = true
  private var touching = false
  private var observer: NSObjectProtocol?

  init(system: System, source: FrameSource, arrangement: Arrangement) {
    self.system = system
    self.source = source
    self.arrangement = arrangement
    super.init(frame: .zero, device: Renderer.shared.device)
    colorPixelFormat = .bgra8Unorm
    clearColor = MTLClearColorMake(0, 0, 0, 1)
    framebufferOnly = true
    isPaused = true
    enableSetNeedsDisplay = false
    (layer as? CAMetalLayer)?.maximumDrawableCount = 2
    setAccessibilityElement(true)
    setAccessibilityRole(.image)
    setAccessibilityLabel(
      arrangement.screens.map { $0 == 0 ? "Top screen" : "Touch screen" }.joined(separator: " and "))
    // Display settings live in user defaults. Redraw when they change even
    // if the picture has not.
    observer = NotificationCenter.default.addObserver(
      forName: UserDefaults.didChangeNotification, object: nil, queue: .main
    ) { [weak self] _ in self?.stale = true }
  }
  required init(coder: NSCoder) { fatalError() }
  deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { false }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    link?.invalidate()
    link = nil
    if window != nil {
      link = displayLink(target: self, selector: #selector(tick))
      link?.add(to: .main, forMode: .common)
      stale = true
    }
  }
  override func setFrameSize(_ size: NSSize) {
    super.setFrameSize(size)
    stale = true
  }
  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    stale = true
  }

  @objc private func tick() {
    guard let window, window.occlusionState.contains(.visible) else { return }
    if stale || source.latest()?.serial != drawn { draw() }
  }

  /// Screen rectangles in drawable pixels.
  private var frames: [(screen: Int, frame: CGRect)] {
    ScreenLayout.frames(
      arrangement, sizes: source.sizes, in: drawableSize,
      gap: CGFloat(prefs.integer(forKey: "gap")), integer: prefs.bool(forKey: "integer"))
  }

  override func draw(_ dirtyRect: NSRect) {
    let renderer = Renderer.shared
    guard window != nil, let pipeline = renderer.pipeline,
      let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
      let commands = renderer.queue?.makeCommandBuffer(),
      let encoder = commands.makeRenderCommandEncoder(descriptor: pass)
    else { return }
    if let frame = source.latest() {
      encoder.setRenderPipelineState(pipeline)
      let smooth = prefs.bool(forKey: "smooth")
      for (screen, rect) in frames {
        // A picture drawn above native resolution and shown smaller than it
        // was drawn would shimmer if pixels were skipped.
        let width = frame.textures[screen].width
        let shrunk = width > Int(source.sizes[screen].width) && CGFloat(width) > rect.width
        encoder.setFragmentSamplerState(
          smooth || shrunk ? renderer.linear : renderer.nearest, index: 0)
        encoder.setViewport(
          MTLViewport(
            originX: rect.minX, originY: rect.minY, width: rect.width, height: rect.height,
            znear: 0, zfar: 1))
        encoder.setFragmentTexture(frame.textures[screen], index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
      }
      drawn = frame.serial
    }
    encoder.endEncoding()
    commands.present(drawable)
    commands.commit()
    stale = false
  }

  // MARK: Touch

  private func touch(_ event: NSEvent, began: Bool) {
    let screen = Int(system.core.touchScreen)
    guard bounds.width > 0, bounds.height > 0,
      let frame = frames.first(where: { $0.screen == screen })?.frame
    else { return }
    let p = convert(event.locationInWindow, from: nil)
    let point = CGPoint(
      x: p.x * drawableSize.width / bounds.width, y: p.y * drawableSize.height / bounds.height)
    // A press must start on the screen. Once down, the stylus follows the
    // pointer and stops at the screen edge, as it would on the console.
    guard
      let pixel = ScreenLayout.pixel(
        at: point, in: frame, native: source.sizes[screen], clamped: !began)
    else { return }
    touching = true
    folioSetTouch(pixel.x, pixel.y)
  }
  override func mouseDown(with event: NSEvent) { touch(event, began: true) }
  override func mouseDragged(with event: NSEvent) { if touching { touch(event, began: false) } }
  override func mouseUp(with event: NSEvent) {
    if touching { folioSetTouch(-1, -1) }
    touching = false
  }
}
