// Generates round "glass button" app icons that match Finder's native toolbar
// buttons (macOS 26+/27). Glyphs are drawn with CoreGraphics paths, no SF Symbols.
//
// Usage: swift scripts/toolbar-icons/make-icons.swift [output-dir]
// Writes <name>.iconset/ and <name>.icns for OpenInTerminal-Lite and OpenInEditor-Lite.
// Colours sampled from a native Finder toolbar: fill ~#F7F7F7, border ~#D0D0D0.
import AppKit
import Foundation

let outDir = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : URL(fileURLWithPath: #filePath).deletingLastPathComponent().path

let glyphGrey = CGColor(gray: 0.40, alpha: 1)
let borderGrey = CGColor(gray: 0.80, alpha: 1)

func terminalGlyph(_ c: CGContext, _ s: CGFloat) {
    let w = s * 0.46, h = s * 0.35
    let r = CGRect(x: (s - w) / 2, y: (s - h) / 2, width: w, height: h)
    c.addPath(CGPath(roundedRect: r, cornerWidth: s * 0.07, cornerHeight: s * 0.07, transform: nil))
    c.strokePath()
    // ">" chevron
    let cx = r.minX + w * 0.28, cy = r.midY + h * 0.06
    let a = h * 0.17
    c.move(to: CGPoint(x: cx - a * 0.6, y: cy + a))
    c.addLine(to: CGPoint(x: cx + a * 0.6, y: cy))
    c.addLine(to: CGPoint(x: cx - a * 0.6, y: cy - a))
    c.strokePath()
    // "_" cursor
    c.move(to: CGPoint(x: r.minX + w * 0.50, y: cy - a))
    c.addLine(to: CGPoint(x: r.minX + w * 0.73, y: cy - a))
    c.strokePath()
}

func editorGlyph(_ c: CGContext, _ s: CGFloat) {
    // Pencil drawn along +x with tip at the right, then rotated 45 degrees.
    let len = s * 0.46, half = s * 0.06, tip = s * 0.10
    c.saveGState()
    c.translateBy(x: s / 2, y: s / 2)
    c.rotate(by: .pi / 4)
    let x0 = -len / 2, x1 = len / 2
    // outline: back cap, body, pointed tip
    c.move(to: CGPoint(x: x0, y: half))
    c.addLine(to: CGPoint(x: x1 - tip, y: half))
    c.addLine(to: CGPoint(x: x1, y: 0))
    c.addLine(to: CGPoint(x: x1 - tip, y: -half))
    c.addLine(to: CGPoint(x: x0, y: -half))
    c.closePath()
    c.strokePath()
    // ferrule line and tip line
    c.move(to: CGPoint(x: x1 - tip, y: half)); c.addLine(to: CGPoint(x: x1 - tip, y: -half))
    c.move(to: CGPoint(x: x0 + len * 0.17, y: half)); c.addLine(to: CGPoint(x: x0 + len * 0.17, y: -half))
    c.strokePath()
    c.restoreGState()
}

func render(_ px: Int, glyph: (CGContext, CGFloat) -> Void) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    let c = ctx.cgContext
    let s = CGFloat(px)
    c.setAllowsAntialiasing(true); c.setShouldAntialias(true)
    c.interpolationQuality = .high

    let bw = max(1, s * 0.012)
    let inset = s * 0.03 + bw / 2
    let circle = CGRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)

    // soft shadow for depth, like the glass buttons
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -s * 0.008), blur: s * 0.02,
                color: CGColor(gray: 0, alpha: 0.18))
    c.setFillColor(CGColor(gray: 0.97, alpha: 1))
    c.fillEllipse(in: circle)
    c.restoreGState()

    // light vertical gradient fill
    c.saveGState()
    c.addEllipse(in: circle); c.clip()
    let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [
        CGColor(gray: 0.995, alpha: 1), CGColor(gray: 0.955, alpha: 1)] as CFArray, locations: [0, 1])!
    c.drawLinearGradient(g, start: CGPoint(x: 0, y: s), end: CGPoint(x: 0, y: 0), options: [])
    c.restoreGState()

    c.setStrokeColor(borderGrey); c.setLineWidth(bw)
    c.strokeEllipse(in: circle)

    // glyph
    c.setStrokeColor(glyphGrey)
    c.setLineWidth(max(1, s * 0.030))
    c.setLineCap(.round); c.setLineJoin(.round)
    glyph(c, s)

    return rep.representation(using: .png, properties: [:])!
}

let sizes: [(String, Int)] = [
    ("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64),
    ("128x128", 128), ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512),
    ("512x512", 512), ("512x512@2x", 1024)]

let fm = FileManager.default
for (name, glyph) in [("OpenInTerminal-Lite", terminalGlyph), ("OpenInEditor-Lite", editorGlyph)] {
    let iconset = "\(outDir)/\(name).iconset"
    try? fm.removeItem(atPath: iconset)
    try fm.createDirectory(atPath: iconset, withIntermediateDirectories: true)
    for (suffix, px) in sizes {
        try render(px, glyph: glyph).write(to: URL(fileURLWithPath: "\(iconset)/icon_\(suffix).png"))
    }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    p.arguments = ["-c", "icns", iconset, "-o", "\(outDir)/\(name).icns"]
    try p.run(); p.waitUntilExit()
    try fm.removeItem(atPath: iconset)
    print("wrote \(outDir)/\(name).icns")
}
