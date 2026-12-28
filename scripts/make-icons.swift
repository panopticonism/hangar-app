// Draws Resources/AppIcon.icns and menubar.png: swift scripts/make-icons.swift
import AppKit

/// A closed hangar with a prompt in its door, on a 24-unit square. The extension's is an open outline.
func mark(_ s: CGFloat) -> NSBezierPath {
    let p = NSBezierPath()
    p.move(to: .init(x: 2, y: 4))
    p.line(to: .init(x: 2, y: 11))
    p.curve(to: .init(x: 22, y: 11), controlPoint1: .init(x: 2, y: 23.4), controlPoint2: .init(x: 22, y: 23.4))
    p.line(to: .init(x: 22, y: 4))
    p.curve(to: .init(x: 20.5, y: 2.5), controlPoint1: .init(x: 22, y: 3.2), controlPoint2: .init(x: 21.3, y: 2.5))
    p.line(to: .init(x: 3.5, y: 2.5))
    p.curve(to: .init(x: 2, y: 4), controlPoint1: .init(x: 2.7, y: 2.5), controlPoint2: .init(x: 2, y: 3.2))
    p.close()
    p.transform(using: AffineTransform(scale: s / 24))
    return p
}
func prompt(_ s: CGFloat) -> NSBezierPath {
    let p = NSBezierPath()
    p.move(to: .init(x: 7, y: 13.6)); p.line(to: .init(x: 10.8, y: 10)); p.line(to: .init(x: 7, y: 6.4))
    p.move(to: .init(x: 13, y: 6.4)); p.line(to: .init(x: 17, y: 6.4))
    p.lineWidth = 2.2; p.lineCapStyle = .round; p.lineJoinStyle = .round
    p.transform(using: AffineTransform(scale: s / 24))
    p.lineWidth = 2.2 * s / 24
    return p
}
func png(_ px: Int, _ draw: (CGFloat) -> Void) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    draw(CGFloat(px))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}
func glyph(_ s: CGFloat, _ color: NSColor) {
    color.set()
    mark(s).fill()
    NSGraphicsContext.current!.compositingOperation = .destinationOut
    prompt(s).stroke()
    NSGraphicsContext.current!.compositingOperation = .sourceOver
}
func appIcon(_ s: CGFloat) {
    // Apple's margin around the tile
    let box = NSRect(x: 0, y: 0, width: s, height: s).insetBy(dx: s * 0.098, dy: s * 0.098)
    NSGradient(starting: NSColor(srgbRed: 0.62, green: 0.47, blue: 0.98, alpha: 1), ending: NSColor(srgbRed: 0.33, green: 0.2, blue: 0.72, alpha: 1))!
        .draw(in: NSBezierPath(roundedRect: box, xRadius: box.width * 0.225, yRadius: box.width * 0.225), angle: -90)
    let g = box.width * 0.62
    let image = NSImage(size: .init(width: g, height: g), flipped: false) { _ in glyph(g, .white); return true }
    image.draw(in: NSRect(x: s / 2 - g / 2, y: s / 2 - g / 2, width: g, height: g))
}

let set = FileManager.default.temporaryDirectory.appending(path: "Hangar.iconset")
try? FileManager.default.removeItem(at: set)
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for n in [16, 32, 128, 256, 512] {
    try png(n, appIcon).write(to: set.appending(path: "icon_\(n)x\(n).png"))
    try png(n * 2, appIcon).write(to: set.appending(path: "icon_\(n)x\(n)@2x.png"))
}
let tool = try Process.run(URL(filePath: "/usr/bin/iconutil"), arguments: ["-c", "icns", set.path, "-o", "Resources/AppIcon.icns"])
tool.waitUntilExit()
try png(36) { glyph($0, .black) }.write(to: URL(filePath: "Resources/menubar.png"))
