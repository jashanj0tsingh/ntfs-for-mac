#!/usr/bin/env swift
// Renders the app icon (an aluminium drive engraved NTFS on a system-blue tile) into an .appiconset.
// Usage: swift scripts/generate-icon.swift <AppIcon.appiconset> [preview.png]
import AppKit

let args = CommandLine.arguments
guard args.count >= 2 else { print("usage: generate-icon.swift <appiconset> [preview.png]"); exit(1) }
let output = URL(fileURLWithPath: args[1], isDirectory: true)
let canvas: CGFloat = 1024

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

func gradient(_ stops: [(CGFloat, CGColor)]) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: stops.map(\.1) as CFArray, locations: stops.map(\.0))!
}

/// A text path, centred on `center`, for engraving.
func textPath(_ text: String, size: CGFloat, weight: NSFont.Weight, kern: CGFloat, center: CGPoint) -> CGPath {
    let font = NSFont.systemFont(ofSize: size, weight: weight)
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font, .kern: kern]))
    let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
    let origin = CGPoint(x: center.x - bounds.width / 2 - bounds.minX, y: center.y - bounds.height / 2 - bounds.minY)
    let path = CGMutablePath()
    for run in CTLineGetGlyphRuns(line) as! [CTRun] {
        let count = CTRunGetGlyphCount(run)
        var glyphs = [CGGlyph](repeating: 0, count: count), positions = [CGPoint](repeating: .zero, count: count)
        CTRunGetGlyphs(run, CFRange(), &glyphs); CTRunGetPositions(run, CFRange(), &positions)
        let runFont = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont
        for (g, p) in zip(glyphs, positions) {
            if let glyph = CTFontCreatePathForGlyph(runFont, g, nil) {
                path.addPath(glyph, transform: CGAffineTransform(translationX: origin.x + p.x, y: origin.y + p.y))
            }
        }
    }
    return path
}

func draw(_ ctx: CGContext) {
    // macOS icon grid: 824 pt body, centred.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let bodyPath = CGPath(roundedRect: body, cornerWidth: 186, cornerHeight: 186, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: rgb(0x000000, 0.28))
    ctx.addPath(bodyPath); ctx.setFillColor(rgb(0x0A64E0)); ctx.fillPath()
    ctx.restoreGState()

    // System-blue tile, lighter at the top, with a soft light from above.
    ctx.saveGState()
    ctx.addPath(bodyPath); ctx.clip()
    ctx.drawLinearGradient(gradient([(0, rgb(0x0B5FD4)), (1, rgb(0x3E95FF))]),
                           start: CGPoint(x: 0, y: body.minY), end: CGPoint(x: 0, y: body.maxY), options: [])
    ctx.drawRadialGradient(gradient([(0, rgb(0xFFFFFF, 0.22)), (1, rgb(0xFFFFFF, 0))]),
                           startCenter: CGPoint(x: 512, y: 900), startRadius: 0,
                           endCenter: CGPoint(x: 512, y: 900), endRadius: 560, options: [])
    ctx.restoreGState()

    // Aluminium external drive.
    let drive = CGRect(x: 222, y: 318, width: 580, height: 388)
    let drivePath = CGPath(roundedRect: drive, cornerWidth: 72, cornerHeight: 72, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -24), blur: 44, color: rgb(0x002A6B, 0.55))
    ctx.addPath(drivePath); ctx.setFillColor(rgb(0xD5D9E0)); ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(drivePath); ctx.clip()
    ctx.drawLinearGradient(gradient([(0, rgb(0xB9BFC9)), (0.12, rgb(0xD9DDE3)), (0.7, rgb(0xEEF0F3)), (1, rgb(0xFAFBFC))]),
                           start: CGPoint(x: 0, y: drive.minY), end: CGPoint(x: 0, y: drive.maxY), options: [])
    // Faint brushed sheen across the face.
    ctx.setBlendMode(.overlay)
    ctx.drawLinearGradient(gradient([(0, rgb(0xFFFFFF, 0)), (0.5, rgb(0xFFFFFF, 0.35)), (1, rgb(0xFFFFFF, 0))]),
                           start: CGPoint(x: drive.minX, y: drive.maxY), end: CGPoint(x: drive.maxX, y: drive.minY), options: [])
    ctx.setBlendMode(.normal)
    // The front lip: a darker band along the bottom edge.
    let lip = CGRect(x: drive.minX, y: drive.minY, width: drive.width, height: 74)
    ctx.drawLinearGradient(gradient([(0, rgb(0x8E959F)), (1, rgb(0xB6BCC5))]),
                           start: CGPoint(x: 0, y: lip.minY), end: CGPoint(x: 0, y: lip.maxY), options: [])
    ctx.setFillColor(rgb(0xFFFFFF, 0.55))
    ctx.fill(CGRect(x: drive.minX, y: lip.maxY - 2, width: drive.width, height: 2))
    ctx.restoreGState()
    ctx.addPath(drivePath); ctx.setStrokeColor(rgb(0xFFFFFF, 0.7)); ctx.setLineWidth(3); ctx.strokePath()

    // "NTFS", engraved: a white highlight just below, the dark letters on top.
    let label = textPath("NTFS", size: 132, weight: .semibold, kern: 10, center: CGPoint(x: drive.midX, y: drive.midY + 34))
    ctx.saveGState()
    ctx.translateBy(x: 0, y: -3)
    ctx.addPath(label); ctx.setFillColor(rgb(0xFFFFFF, 0.9)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(label); ctx.clip()
    ctx.drawLinearGradient(gradient([(0, rgb(0x7A818C)), (1, rgb(0x5A616C))]),
                           start: CGPoint(x: 0, y: drive.midY - 40), end: CGPoint(x: 0, y: drive.midY + 110), options: [])
    ctx.restoreGState()

    // Activity light, green: the drive is writable.
    let led = CGPoint(x: drive.maxX - 64, y: drive.minY + 37)
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 16, color: rgb(0x34C759, 0.9))
    ctx.setFillColor(rgb(0x34C759))
    ctx.fillEllipse(in: CGRect(x: led.x - 11, y: led.y - 11, width: 22, height: 22))
    ctx.restoreGState()

    // Hairline edge.
    ctx.addPath(bodyPath); ctx.setStrokeColor(rgb(0xFFFFFF, 0.16)); ctx.setLineWidth(3); ctx.strokePath()
}

func render(size: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ctx
    let cg = ctx.cgContext
    cg.interpolationQuality = .high
    cg.scaleBy(x: CGFloat(size) / canvas, y: CGFloat(size) / canvas)
    draw(cg)
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try render(size: points * scale).write(to: output.appendingPathComponent(name))
    }
}
if args.count >= 3 { try render(size: 1024).write(to: URL(fileURLWithPath: args[2])) }
print("icon written to \(output.path)")
