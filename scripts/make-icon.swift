import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

func drawIcon(pixels: Int) -> Data {
  let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
  let s = CGFloat(pixels) / 1024

  let tile = NSBezierPath(roundedRect: NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s), xRadius: 185 * s, yRadius: 185 * s)
  NSGradient(
    starting: NSColor(red: 0.16, green: 0.18, blue: 0.24, alpha: 1),
    ending: NSColor(red: 0.07, green: 0.08, blue: 0.11, alpha: 1))!.draw(in: tile, angle: -90)

  let shadow = NSShadow()
  shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
  shadow.shadowBlurRadius = 24 * s
  shadow.shadowOffset = NSSize(width: 0, height: -10 * s)
  NSGraphicsContext.saveGraphicsState()
  shadow.set()
  let page = NSBezierPath(roundedRect: NSRect(x: 262 * s, y: 214 * s, width: 500 * s, height: 596 * s), xRadius: 54 * s, yRadius: 54 * s)
  NSColor(red: 0.98, green: 0.96, blue: 0.91, alpha: 1).setFill()
  page.fill()
  NSGraphicsContext.restoreGraphicsState()

  NSColor(red: 0.86, green: 0.34, blue: 0.22, alpha: 1).setFill()
  NSBezierPath(roundedRect: NSRect(x: 352 * s, y: 270 * s, width: 22 * s, height: 484 * s), xRadius: 11 * s, yRadius: 11 * s).fill()

  NSColor(red: 0.62, green: 0.60, blue: 0.56, alpha: 1).setFill()
  for (index, width) in [260, 300, 210, 270].enumerated() {
    let y = (650 - CGFloat(index) * 104) * s
    NSBezierPath(roundedRect: NSRect(x: 426 * s, y: y, width: CGFloat(width) * s, height: 34 * s), xRadius: 17 * s, yRadius: 17 * s).fill()
  }

  NSGraphicsContext.restoreGraphicsState()
  return rep.representation(using: .png, properties: [:])!
}

for points in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let name = scale == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
    try drawIcon(pixels: points * scale).write(to: output.appending(path: name))
  }
}
