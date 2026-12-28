// Draws the app icon: swift scripts/icon.swift out.iconset
import AppKit
let out = CommandLine.arguments[1]
try! FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
func draw(_ px: Int) -> Data {
    let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
    let t = NSAffineTransform(); t.scale(by: CGFloat(px) / 1024); t.concat()
    func c(_ v: Int) -> NSColor { NSColor(srgbRed: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255, alpha: 1) }
    let plate = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
    c(0xEDF3F3).setFill(); plate.fill(); plate.addClip()
    let body = NSBezierPath(); body.lineJoinStyle = .round
    body.move(to: NSPoint(x: 330, y: 330)); body.line(to: NSPoint(x: 440, y: 680)); body.line(to: NSPoint(x: 584, y: 680)); body.line(to: NSPoint(x: 694, y: 330)); body.close()
    c(0x6B4A9C).setFill(); body.fill()
    NSGraphicsContext.saveGraphicsState(); body.addClip()
    c(0xFFFFFF).setFill(); NSRect(x: 300, y: 500, width: 424, height: 80).fill()
    NSGraphicsContext.restoreGraphicsState()
    c(0xF2B957).setFill(); NSBezierPath(ovalIn: NSRect(x: 447, y: 700, width: 130, height: 130)).fill()
    let sea = NSBezierPath(); sea.move(to: NSPoint(x: 100, y: 100)); sea.line(to: NSPoint(x: 100, y: 420))
    sea.curve(to: NSPoint(x: 512, y: 420), controlPoint1: NSPoint(x: 240, y: 510), controlPoint2: NSPoint(x: 372, y: 330))
    sea.curve(to: NSPoint(x: 924, y: 420), controlPoint1: NSPoint(x: 652, y: 510), controlPoint2: NSPoint(x: 784, y: 330))
    sea.line(to: NSPoint(x: 924, y: 100)); sea.close(); c(0x0B6670).setFill(); sea.fill()
    return r.representation(using: .png, properties: [:])!
}
for s in [16, 32, 128, 256, 512] {
    try! draw(s).write(to: URL(fileURLWithPath: "\(out)/icon_\(s)x\(s).png"))
    try! draw(s * 2).write(to: URL(fileURLWithPath: "\(out)/icon_\(s)x\(s)@2x.png"))
}
