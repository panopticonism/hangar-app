// Draws Resources/AppIcon.icns, menubar.png and menubar-lit.png: swift scripts/make-icons.swift
import AppKit

/// Looking into a hangar: arches inside each other, on a 24-unit square.
func mark(_ size: CGFloat, ink: String, light: String, empty: Bool = false) -> NSImage {
    // Small, the gap in the innermost arch would only blur
    let inner = size < 40 ? "<path d='M9.9 21.5v-7.6a2.1 2.1 0 0 1 4.2 0v7.6z' fill='\(light)'/>"
        : "<path d='M10.5 20.5v-7a1.5 1.5 0 0 1 3 0v7' stroke='\(light)'/>"
    // And at 16 pixels there's only room for two
    let middle = size < 12 ? "" : "<path d='M6.5 20.5v-7.6a5.5 5.5 0 0 1 11 0v7.6' stroke='\(ink)' opacity='.75'/>"
    let inside = empty ? "" : middle + inner
    let svg = """
    <svg xmlns='http://www.w3.org/2000/svg' width='\(size)' height='\(size)' viewBox='0 0 24 24'>
    <g fill='none' stroke-width='2' stroke-linecap='round'>
    <path d='M2.5 20.5V12.5a9.5 9.5 0 0 1 19 0v8' stroke='\(ink)'/>
    \(inside)</g></svg>
    """
    return NSImage(data: Data(svg.utf8))!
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
func appIcon(_ s: CGFloat) {
    // Apple's margin around the tile
    let box = NSRect(x: 0, y: 0, width: s, height: s).insetBy(dx: s * 0.098, dy: s * 0.098)
    let tile = NSBezierPath(roundedRect: box, xRadius: box.width * 0.225, yRadius: box.width * 0.225)
    NSGradient(starting: NSColor(srgbRed: 0.09, green: 0.25, blue: 0.28, alpha: 1), ending: NSColor(srgbRed: 0.04, green: 0.11, blue: 0.13, alpha: 1))!
        .draw(in: tile, angle: -90)
    // Keeps its edge on a dark background
    NSColor.white.withAlphaComponent(0.12).setStroke()
    tile.lineWidth = max(s / 256, 0.5)
    tile.stroke()
    let g = box.width * 0.62
    mark(g, ink: "#FFFFFF", light: "#5EEAD4").draw(in: NSRect(x: s / 2 - g / 2, y: s / 2 - g / 2, width: g, height: g))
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
try png(36) { mark($0, ink: "#000", light: "#000").draw(in: NSRect(x: 0, y: 0, width: $0, height: $0)) }.write(to: URL(filePath: "Resources/menubar.png"))
// The app draws the lit door in it
try png(36) { mark($0, ink: "#000", light: "#000", empty: true).draw(in: NSRect(x: 0, y: 0, width: $0, height: $0)) }.write(to: URL(filePath: "Resources/menubar-lit.png"))
