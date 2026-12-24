// SPDX-License-Identifier: GPL-3.0-or-later
//
// Draws Folio's icon: two lime bars on a dark rounded square. This is where
// Resources/Folio.icns comes from. To rebuild it:
//   swift Scripts/draw-icon.swift Folio.iconset
//   iconutil -c icns Folio.iconset -o Resources/Folio.icns
import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "Folio.iconset")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let side = points * scale
    let image = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
      bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
    // Drawn on a 1024 point canvas.
    NSGraphicsContext.current!.cgContext.scaleBy(x: CGFloat(side) / 1024, y: CGFloat(side) / 1024)
    let tile = NSBezierPath(
      roundedRect: NSRect(x: 90, y: 90, width: 844, height: 844), xRadius: 195, yRadius: 195)
    NSGradient(
      starting: NSColor(calibratedWhite: 0.22, alpha: 1),
      ending: NSColor(calibratedWhite: 0.055, alpha: 1))!.draw(in: tile, angle: -90)
    NSColor(white: 0.4, alpha: 0.65).setStroke()
    tile.lineWidth = 5
    tile.stroke()
    for x in [CGFloat(202), 447] {
      let bar = NSBezierPath()
      bar.move(to: NSPoint(x: x, y: 302))
      bar.line(to: NSPoint(x: x + 184, y: 302))
      bar.line(to: NSPoint(x: x + 375, y: 722))
      bar.line(to: NSPoint(x: x + 191, y: 722))
      bar.close()
      NSGradient(
        starting: NSColor(red: 0.87, green: 1, blue: 0.42, alpha: 1),
        ending: NSColor(red: 0.7, green: 0.93, blue: 0.19, alpha: 1))!.draw(in: bar, angle: -90)
    }
    let name = "icon_\(points)x\(points)" + (scale == 2 ? "@2x" : "") + ".png"
    try image.representation(using: .png, properties: [:])!.write(
      to: folder.appendingPathComponent(name))
  }
}
