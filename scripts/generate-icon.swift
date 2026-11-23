#!/usr/bin/env swift
// Renders the app icon (a chrome-and-black NTFS drive on glass graphite) into an .appiconset.
// Usage: swift scripts/generate-icon.swift <AppIcon.appiconset> [preview.png]
import AppKit

let args = CommandLine.arguments
guard args.count >= 2 else { print("usage: generate-icon.swift <appiconset> [preview.png]"); exit(1) }
let output = URL(fileURLWithPath: args[1], isDirectory: true)
let canvas: CGFloat = 1024

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}
func grad(_ stops: [(CGFloat, CGColor)]) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: stops.map(\.1) as CFArray, locations: stops.map(\.0))!
}
func textPath(_ text: String, size: CGFloat, weight: NSFont.Weight, kern: CGFloat, center: CGPoint, rounded: Bool = false) -> CGPath {
    var font = NSFont.systemFont(ofSize: size, weight: weight)
    if rounded, let d = font.fontDescriptor.withDesign(.rounded) { font = NSFont(descriptor: d, size: size) ?? font }
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font, .kern: kern]))
    let b = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
    let o = CGPoint(x: center.x - b.width / 2 - b.minX, y: center.y - b.height / 2 - b.minY)
    let path = CGMutablePath()
    for run in CTLineGetGlyphRuns(line) as! [CTRun] {
        let n = CTRunGetGlyphCount(run)
        var g = [CGGlyph](repeating: 0, count: n), p = [CGPoint](repeating: .zero, count: n)
        CTRunGetGlyphs(run, CFRange(), &g); CTRunGetPositions(run, CFRange(), &p)
        let f = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont
        for (gl, pt) in zip(g, p) { if let gp = CTFontCreatePathForGlyph(f, gl, nil) { path.addPath(gp, transform: .init(translationX: o.x + pt.x, y: o.y + pt.y)) } }
    }
    return path
}
struct Finish {
    var name: String
    var top: [(CGFloat, CGColor)]        // front edge → back edge
    var front: [(CGFloat, CGColor)]      // bottom → top
    var text: CGColor
    var textEdge: CGColor                // the lit lower lip of the engraving
    var led: CGColor = rgb(0x34C759)
    var back: [(CGFloat, CGColor)] = [(0, rgb(0x101114)), (0.5, rgb(0x24262B)), (1, rgb(0x4B4E57))]
    var glow: CGFloat = 0.22, sheen: CGFloat = 0.06, rim: CGFloat = 0.5, reflection: CGFloat = 0.16
}

func rounded(_ poly: [CGPoint], _ r: CGFloat) -> CGPath {
    let p = CGMutablePath()
    let n = poly.count
    let start = CGPoint(x: (poly[0].x + poly[n - 1].x) / 2, y: (poly[0].y + poly[n - 1].y) / 2)
    p.move(to: start)
    for i in 0..<n { p.addArc(tangent1End: poly[i], tangent2End: poly[(i + 1) % n], radius: r) }
    p.closeSubpath()
    return p
}

func draw(_ ctx: CGContext, _ f: Finish) {
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = CGPath(roundedRect: tile, cornerWidth: 186, cornerHeight: 186, transform: nil)
    ctx.saveGState(); ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 30, color: rgb(0, 0.45))
    ctx.addPath(tilePath); ctx.setFillColor(rgb(0x1E1F23)); ctx.fillPath(); ctx.restoreGState()

    // Glass graphite: smoky, deep in the middle, lit from above, with a soft diagonal sheen.
    ctx.saveGState(); ctx.addPath(tilePath); ctx.clip()
    ctx.drawLinearGradient(grad(f.back),
                           start: CGPoint(x: 0, y: tile.minY), end: CGPoint(x: 0, y: tile.maxY), options: [])
    ctx.drawRadialGradient(grad([(0, rgb(0xB8C4D8, f.glow)), (1, rgb(0xB8C4D8, 0))]), startCenter: CGPoint(x: 512, y: 940), startRadius: 0,
                           endCenter: CGPoint(x: 512, y: 940), endRadius: 520, options: [])
    let sheen = CGMutablePath()
    sheen.move(to: CGPoint(x: 100, y: 780)); sheen.addLine(to: CGPoint(x: 100, y: 924)); sheen.addLine(to: CGPoint(x: 600, y: 924))
    sheen.addQuadCurve(to: CGPoint(x: 100, y: 780), control: CGPoint(x: 260, y: 820)); sheen.closeSubpath()
    ctx.addPath(sheen); ctx.setFillColor(rgb(0xFFFFFF, f.sheen)); ctx.fillPath()

    // The drive: a front panel and a top face receding away, rounded.
    let fl: CGFloat = 236, fr: CGFloat = 788, fb: CGFloat = 304, ft: CGFloat = 476, back: CGFloat = 700, narrow: CGFloat = 74
    let r: CGFloat = 34
    let body = rounded([CGPoint(x: fl, y: fb), CGPoint(x: fr, y: fb), CGPoint(x: fr, y: ft), CGPoint(x: fr - narrow, y: back),
                        CGPoint(x: fl + narrow, y: back), CGPoint(x: fl, y: ft)], r)
    let edgeY = ft

    // Reflection on the glass below: the front panel, flipped and fading.
    ctx.saveGState()
    ctx.translateBy(x: 0, y: 2 * fb - 8); ctx.scaleBy(x: 1, y: -1)
    ctx.addPath(body); ctx.clip()
    ctx.clip(to: CGRect(x: 0, y: fb, width: 1024, height: edgeY - fb))
    ctx.drawLinearGradient(grad([(0, rgb(0xFFFFFF, 0.0)), (1, rgb(0xFFFFFF, f.reflection))]),
                           start: CGPoint(x: 0, y: edgeY - 60), end: CGPoint(x: 0, y: fb), options: [])
    ctx.restoreGState()

    // Contact shadow.
    ctx.saveGState(); ctx.setShadow(offset: CGSize(width: 0, height: -30), blur: 50, color: rgb(0, 0.75))
    ctx.addPath(body); ctx.setFillColor(rgb(0x000000)); ctx.fillPath(); ctx.restoreGState()

    ctx.saveGState(); ctx.addPath(body); ctx.clip()
    // Top face.
    ctx.drawLinearGradient(grad(f.top), start: CGPoint(x: 0, y: edgeY), end: CGPoint(x: 0, y: back), options: [])
    // A glossy diagonal reflection across the top.
    let band = CGMutablePath()
    band.move(to: CGPoint(x: 430, y: edgeY)); band.addLine(to: CGPoint(x: 560, y: edgeY))
    band.addLine(to: CGPoint(x: 690, y: back)); band.addLine(to: CGPoint(x: 600, y: back)); band.closeSubpath()
    ctx.saveGState(); ctx.clip(to: CGRect(x: 0, y: edgeY, width: 1024, height: 400))
    ctx.addPath(band); ctx.setFillColor(rgb(0xFFFFFF, 0.16)); ctx.fillPath(); ctx.restoreGState()
    // Front panel.
    ctx.clip(to: CGRect(x: 0, y: 0, width: 1024, height: edgeY))
    ctx.drawLinearGradient(grad(f.front), start: CGPoint(x: 0, y: fb), end: CGPoint(x: 0, y: edgeY), options: [])
    ctx.restoreGState()

    // The crease where top meets front: a bright line over a dark one.
    ctx.saveGState(); ctx.addPath(body); ctx.clip()
    ctx.setFillColor(rgb(0x000000, 0.35)); ctx.fill(CGRect(x: 0, y: edgeY - 3, width: 1024, height: 3))
    ctx.setFillColor(rgb(0xFFFFFF, 0.55)); ctx.fill(CGRect(x: 0, y: edgeY, width: 1024, height: 2.5))
    // Front details: vent grooves on the left, a light bar on the right.
    for i in 0..<5 {
        let y = fb + 34 + CGFloat(i) * 24
        ctx.setFillColor(rgb(0x000000, 0.45)); ctx.fill(CGRect(x: fl + 44, y: y, width: 150, height: 7))
        ctx.setFillColor(rgb(0xFFFFFF, 0.12)); ctx.fill(CGRect(x: fl + 44, y: y - 2, width: 150, height: 2))
    }
    ctx.restoreGState()
    let bar = CGRect(x: fr - 176, y: fb + 76, width: 120, height: 18)
    ctx.saveGState(); ctx.setShadow(offset: .zero, blur: 22, color: f.led)
    ctx.addPath(CGPath(roundedRect: bar, cornerWidth: 9, cornerHeight: 9, transform: nil)); ctx.setFillColor(f.led); ctx.fillPath()
    ctx.restoreGState()
    ctx.addPath(CGPath(roundedRect: bar.insetBy(dx: 4, dy: 4).offsetBy(dx: 0, dy: 3), cornerWidth: 5, cornerHeight: 5, transform: nil))
    ctx.setFillColor(rgb(0xFFFFFF, 0.55)); ctx.fillPath()

    // NTFS engraved into the top face, lying flat with it.
    ctx.saveGState()
    ctx.translateBy(x: 512, y: 586); ctx.scaleBy(x: 1, y: 0.58)
    let label = textPath("NTFS", size: 124, weight: .heavy, kern: 12, center: .zero)
    ctx.saveGState(); ctx.translateBy(x: 0, y: -5); ctx.addPath(label); ctx.setFillColor(f.textEdge); ctx.fillPath(); ctx.restoreGState()
    ctx.addPath(label); ctx.setFillColor(f.text); ctx.fillPath()
    ctx.restoreGState()

    // Rim light around the drive's top.
    ctx.saveGState(); ctx.addPath(body); ctx.setLineWidth(3); ctx.replacePathWithStrokedPath(); ctx.clip()
    ctx.drawLinearGradient(grad([(0, rgb(0xFFFFFF, 0)), (1, rgb(0xFFFFFF, 0.8))]), start: CGPoint(x: 0, y: ft), end: CGPoint(x: 0, y: back), options: [])
    ctx.restoreGState()
    ctx.restoreGState()

    // Glass edge: bright along the top, fading down.
    ctx.saveGState(); ctx.addPath(tilePath.copy(using: nil)!); ctx.setLineWidth(5); ctx.replacePathWithStrokedPath(); ctx.clip()
    ctx.drawLinearGradient(grad([(0, rgb(0xFFFFFF, 0.04)), (1, rgb(0xFFFFFF, f.rim))]), start: CGPoint(x: 0, y: 100), end: CGPoint(x: 0, y: 924), options: [])
    ctx.restoreGState()
}

/// Chrome top, glossy black front, green light; soft glass graphite with a faint reflection.
let finish = Finish(name: "Chrome and black",
                    top: [(0, rgb(0x8C929C)), (0.45, rgb(0xD5D9E0)), (1, rgb(0xFAFBFC))],
                    front: [(0, rgb(0x08090B)), (1, rgb(0x2A2C31))],
                    text: rgb(0x5E646E), textEdge: rgb(0xFFFFFF, 0.85),
                    back: [(0, rgb(0x1E1F23)), (0.5, rgb(0x2A2C31)), (1, rgb(0x3A3C43))],
                    glow: 0.10, sheen: 0.025, rim: 0.28, reflection: 0.06)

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
    draw(cg, finish)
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
