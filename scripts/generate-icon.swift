#!/usr/bin/env swift
// Renders the Y2K app icon (chrome drive, holographic field, sparkles) into an .appiconset.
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

/// Four-pointed Y2K sparkle.
func sparkle(_ ctx: CGContext, at c: CGPoint, radius r: CGFloat, alpha: CGFloat = 1) {
    let path = CGMutablePath()
    let w = r * 0.18
    path.move(to: CGPoint(x: c.x, y: c.y + r))
    path.addQuadCurve(to: CGPoint(x: c.x + r, y: c.y), control: CGPoint(x: c.x + w, y: c.y + w))
    path.addQuadCurve(to: CGPoint(x: c.x, y: c.y - r), control: CGPoint(x: c.x + w, y: c.y - w))
    path.addQuadCurve(to: CGPoint(x: c.x - r, y: c.y), control: CGPoint(x: c.x - w, y: c.y - w))
    path.addQuadCurve(to: CGPoint(x: c.x, y: c.y + r), control: CGPoint(x: c.x - w, y: c.y + w))
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: r * 0.6, color: rgb(0xFFFFFF, 0.9 * alpha))
    ctx.addPath(path)
    ctx.setFillColor(rgb(0xFFFFFF, alpha))
    ctx.fillPath()
    ctx.restoreGState()
}

func draw(_ ctx: CGContext) {
    let s = canvas
    // macOS icon grid: 824 pt body, centred, continuous-ish corners.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let bodyPath = CGPath(roundedRect: body, cornerWidth: 186, cornerHeight: 186, transform: nil)

    // Drop shadow under the tile.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 34, color: rgb(0x000000, 0.35))
    ctx.addPath(bodyPath); ctx.setFillColor(rgb(0x1A0B3D)); ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(bodyPath); ctx.clip()

    // Deep violet field.
    ctx.drawLinearGradient(gradient([(0, rgb(0x2A0E5C)), (0.55, rgb(0x14082E)), (1, rgb(0x0A0618))]),
                           start: CGPoint(x: 0, y: s), end: CGPoint(x: 0, y: 0), options: [])
    // Holographic blooms.
    for (center, radius, color) in [(CGPoint(x: 250, y: 790), 430.0, rgb(0xFF5FD2, 0.55)),
                                    (CGPoint(x: 820, y: 650), 420.0, rgb(0x6EF3FF, 0.45)),
                                    (CGPoint(x: 560, y: 300), 380.0, rgb(0xB38CFF, 0.45))] {
        ctx.drawRadialGradient(gradient([(0, color), (1, color.copy(alpha: 0)!)]),
                               startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
    }

    // Perspective cyber-grid on the floor.
    ctx.saveGState()
    ctx.setLineWidth(2.2)
    let horizon: CGFloat = 400, vanish = CGPoint(x: s / 2, y: horizon)
    ctx.setStrokeColor(rgb(0xFF8AE2, 0.33))
    for i in stride(from: -10, through: 10, by: 1) {
        ctx.move(to: vanish)
        ctx.addLine(to: CGPoint(x: s / 2 + CGFloat(i) * 120, y: 0))
    }
    for k in 1...7 {
        let y = horizon - pow(CGFloat(k) / 7, 1.9) * horizon
        ctx.move(to: CGPoint(x: 0, y: y)); ctx.addLine(to: CGPoint(x: s, y: y))
    }
    ctx.strokePath()
    ctx.drawLinearGradient(gradient([(0, rgb(0x14082E, 0)), (1, rgb(0x14082E, 0.95))]),
                           start: CGPoint(x: 0, y: 120), end: CGPoint(x: 0, y: horizon + 10), options: [])
    ctx.restoreGState()

    // Chrome external drive.
    let drive = CGRect(x: 232, y: 300, width: 560, height: 400)
    let drivePath = CGPath(roundedRect: drive, cornerWidth: 112, cornerHeight: 112, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -22), blur: 40, color: rgb(0x05010F, 0.7))
    ctx.addPath(drivePath); ctx.setFillColor(rgb(0xBFC7DA)); ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(drivePath); ctx.clip()
    // Banded chrome: bright sky, dark horizon line, warm floor bounce — the classic Y2K metal.
    ctx.drawLinearGradient(gradient([
        (0.00, rgb(0x5B4B8A)), (0.18, rgb(0xC9C3E8)), (0.44, rgb(0xFFFFFF)),
        (0.50, rgb(0x6A7BA8)), (0.58, rgb(0x2B2F57)), (0.78, rgb(0x9FB4E6)), (1.00, rgb(0xF4F7FF)),
    ]), start: CGPoint(x: 0, y: drive.minY), end: CGPoint(x: 0, y: drive.maxY), options: [])
    // Iridescent film across the metal.
    ctx.setBlendMode(.softLight)
    ctx.drawLinearGradient(gradient([(0, rgb(0xFF6EC7, 0.9)), (0.5, rgb(0xB18CFF, 0.6)), (1, rgb(0x6EF3FF, 0.9))]),
                           start: CGPoint(x: drive.minX, y: drive.minY), end: CGPoint(x: drive.maxX, y: drive.maxY), options: [])
    ctx.setBlendMode(.normal)
    // Glossy top lip.
    let lip = CGPath(roundedRect: drive.insetBy(dx: 26, dy: 22).offsetBy(dx: 0, dy: 120).intersection(drive.insetBy(dx: 26, dy: 22)),
                     cornerWidth: 90, cornerHeight: 90, transform: nil)
    ctx.addPath(lip); ctx.clip()
    ctx.drawLinearGradient(gradient([(0, rgb(0xFFFFFF, 0.0)), (1, rgb(0xFFFFFF, 0.75))]),
                           start: CGPoint(x: 0, y: drive.midY), end: CGPoint(x: 0, y: drive.maxY), options: [])
    ctx.restoreGState()

    // Rim light.
    ctx.addPath(drivePath); ctx.setStrokeColor(rgb(0xFFFFFF, 0.85)); ctx.setLineWidth(5); ctx.strokePath()

    // Iridescent rounded "N" embossed on the face.
    let font = NSFont.systemFont(ofSize: 300, weight: .black)
    let rounded = NSFont(descriptor: font.fontDescriptor.withDesign(.rounded) ?? font.fontDescriptor, size: 300) ?? font
    let glyph = NSAttributedString(string: "N", attributes: [.font: rounded])
    let line = CTLineCreateWithAttributedString(glyph)
    let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
    let origin = CGPoint(x: drive.midX - bounds.width / 2 - bounds.minX, y: drive.midY - bounds.height / 2 - bounds.minY - 6)
    let glyphPath = CGMutablePath()
    for run in CTLineGetGlyphRuns(line) as! [CTRun] {
        let count = CTRunGetGlyphCount(run)
        var glyphs = [CGGlyph](repeating: 0, count: count), positions = [CGPoint](repeating: .zero, count: count)
        CTRunGetGlyphs(run, CFRange(), &glyphs); CTRunGetPositions(run, CFRange(), &positions)
        let runFont = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont
        for (g, p) in zip(glyphs, positions) {
            if let path = CTFontCreatePathForGlyph(runFont, g, nil) {
                glyphPath.addPath(path, transform: CGAffineTransform(translationX: origin.x + p.x, y: origin.y + p.y))
            }
        }
    }
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 10, color: rgb(0x1A0B3D, 0.55))
    ctx.addPath(glyphPath); ctx.setFillColor(rgb(0x1A0B3D)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(glyphPath); ctx.clip()
    ctx.drawLinearGradient(gradient([(0, rgb(0x6EF3FF)), (0.45, rgb(0xB18CFF)), (1, rgb(0xFF5FD2))]),
                           start: CGPoint(x: drive.minX + 150, y: drive.minY + 60), end: CGPoint(x: drive.maxX - 150, y: drive.maxY - 60), options: [])
    ctx.drawLinearGradient(gradient([(0, rgb(0xFFFFFF, 0)), (1, rgb(0xFFFFFF, 0.55))]),
                           start: CGPoint(x: 0, y: drive.midY), end: CGPoint(x: 0, y: drive.maxY - 40), options: [])
    ctx.restoreGState()
    ctx.addPath(glyphPath); ctx.setStrokeColor(rgb(0xFFFFFF, 0.9)); ctx.setLineWidth(4); ctx.strokePath()

    // Activity LED.
    let led = CGPoint(x: drive.maxX - 74, y: drive.minY + 62)
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 22, color: rgb(0xFF5FD2))
    ctx.setFillColor(rgb(0xFF9BE6))
    ctx.fillEllipse(in: CGRect(x: led.x - 13, y: led.y - 13, width: 26, height: 26))
    ctx.restoreGState()

    // Sparkles.
    sparkle(ctx, at: CGPoint(x: 260, y: 770), radius: 62)
    sparkle(ctx, at: CGPoint(x: 790, y: 770), radius: 38, alpha: 0.9)
    sparkle(ctx, at: CGPoint(x: 846, y: 395), radius: 28, alpha: 0.8)
    sparkle(ctx, at: CGPoint(x: 196, y: 330), radius: 22, alpha: 0.7)

    // Aqua gloss over the top half of the tile.
    let gloss = CGMutablePath()
    gloss.move(to: CGPoint(x: body.minX, y: body.maxY))
    gloss.addLine(to: CGPoint(x: body.minX, y: 640))
    gloss.addQuadCurve(to: CGPoint(x: body.maxX, y: 700), control: CGPoint(x: s / 2, y: 560))
    gloss.addLine(to: CGPoint(x: body.maxX, y: body.maxY))
    gloss.closeSubpath()
    ctx.addPath(gloss); ctx.clip()
    ctx.drawLinearGradient(gradient([(0, rgb(0xFFFFFF, 0.02)), (1, rgb(0xFFFFFF, 0.20))]),
                           start: CGPoint(x: 0, y: 600), end: CGPoint(x: 0, y: body.maxY), options: [])
    ctx.restoreGState()

    // Hairline edge.
    ctx.addPath(bodyPath); ctx.setStrokeColor(rgb(0xFFFFFF, 0.18)); ctx.setLineWidth(3); ctx.strokePath()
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
