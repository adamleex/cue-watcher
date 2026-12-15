import AppKit

let root = URL(fileURLWithPath: CommandLine.arguments[1])
let set = root.appendingPathComponent("CueWatch.iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
let canvas = NSImage(size: NSSize(width: 1024, height: 1024))
canvas.lockFocus()
let tile = NSBezierPath(roundedRect: NSRect(x: 80, y: 80, width: 864, height: 864), xRadius: 195, yRadius: 195)
NSGradient(colors: [NSColor(srgbRed: 0.04, green: 0.70, blue: 0.73, alpha: 1), NSColor(srgbRed: 0.13, green: 0.31, blue: 0.77, alpha: 1)])!.draw(in: tile, angle: -60)
// Original geometric artwork, independent of system-symbol artwork.
NSColor.white.setStroke()
let ear = NSBezierPath()
ear.lineWidth = 48; ear.lineCapStyle = .round; ear.lineJoinStyle = .round
ear.move(to: NSPoint(x: 654, y: 552))
ear.curve(to: NSPoint(x: 370, y: 700), controlPoint1: NSPoint(x: 735, y: 810), controlPoint2: NSPoint(x: 411, y: 859))
ear.curve(to: NSPoint(x: 415, y: 367), controlPoint1: NSPoint(x: 318, y: 563), controlPoint2: NSPoint(x: 418, y: 471))
ear.curve(to: NSPoint(x: 547, y: 318), controlPoint1: NSPoint(x: 415, y: 277), controlPoint2: NSPoint(x: 504, y: 261))
ear.stroke()
let inner = NSBezierPath()
inner.lineWidth = 42; inner.lineCapStyle = .round
inner.move(to: NSPoint(x: 558, y: 594))
inner.curve(to: NSPoint(x: 454, y: 625), controlPoint1: NSPoint(x: 591, y: 695), controlPoint2: NSPoint(x: 452, y: 716))
inner.curve(to: NSPoint(x: 511, y: 528), controlPoint1: NSPoint(x: 449, y: 569), controlPoint2: NSPoint(x: 518, y: 582))
inner.curve(to: NSPoint(x: 481, y: 475), controlPoint1: NSPoint(x: 510, y: 502), controlPoint2: NSPoint(x: 483, y: 497))
inner.stroke()
NSColor(srgbRed: 0.55, green: 1, blue: 0.88, alpha: 1).setFill()
for (x, height) in [(620.0, 86.0), (689.0, 176.0), (758.0, 110.0)] {
    NSBezierPath(roundedRect: NSRect(x: x, y: 340-height/2, width: 38, height: height), xRadius: 19, yRadius: 19).fill()
}
canvas.unlockFocus()
func png(_ pixels: Int) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSGraphicsContext.current!.imageInterpolation = .high
    canvas.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}
for size in [16,32,128,256,512] {
    try png(size).write(to: set.appendingPathComponent("icon_\(size)x\(size).png"))
    try png(size*2).write(to: set.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
try png(1024).write(to: root.appendingPathComponent("CueWatch.png"))
