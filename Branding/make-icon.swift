#!/usr/bin/env swift
// Clarity artwork. Run: swift Branding/make-icon.swift
// All geometry is vector-drawn; no downloaded artwork, fonts, or dependencies.
import AppKit
import CoreGraphics
import Foundation

let output = URL(fileURLWithPath: #filePath).standardizedFileURL.deletingLastPathComponent()
let fm = FileManager.default
let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: colorSpace, components: [CGFloat((hex >> 16) & 255) / 255,
        CGFloat((hex >> 8) & 255) / 255, CGFloat(hex & 255) / 255, alpha])!
}

func gradient(_ colors: [CGColor], _ stops: [CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: colorSpace, colors: colors as CFArray, locations: stops)!
}

func radial(_ c: CGContext, at center: CGPoint, radius: CGFloat,
            colors: [CGColor], stops: [CGFloat]) {
    c.drawRadialGradient(gradient(colors, stops), startCenter: center, startRadius: 0,
                         endCenter: center, endRadius: radius, options: [])
}

// Squarer than a circular rounded rectangle, with a calm, continuous-looking corner.
func tilePath() -> CGPath {
    let p = CGMutablePath()
    let lo: CGFloat = 100, hi: CGFloat = 924, r: CGFloat = 185, k: CGFloat = 0.66
    p.move(to: CGPoint(x: lo + r, y: lo))
    p.addLine(to: CGPoint(x: hi - r, y: lo))
    p.addCurve(to: CGPoint(x: hi, y: lo + r), control1: CGPoint(x: hi - r + r*k, y: lo), control2: CGPoint(x: hi, y: lo + r - r*k))
    p.addLine(to: CGPoint(x: hi, y: hi - r))
    p.addCurve(to: CGPoint(x: hi - r, y: hi), control1: CGPoint(x: hi, y: hi - r + r*k), control2: CGPoint(x: hi - r + r*k, y: hi))
    p.addLine(to: CGPoint(x: lo + r, y: hi))
    p.addCurve(to: CGPoint(x: lo, y: hi - r), control1: CGPoint(x: lo + r - r*k, y: hi), control2: CGPoint(x: lo, y: hi - r + r*k))
    p.addLine(to: CGPoint(x: lo, y: lo + r))
    p.addCurve(to: CGPoint(x: lo + r, y: lo), control1: CGPoint(x: lo, y: lo + r - r*k), control2: CGPoint(x: lo + r - r*k, y: lo))
    p.closeSubpath()
    return p
}

func line(_ c: CGContext, _ points: [CGPoint], width: CGFloat, color: CGColor) {
    c.setStrokeColor(color)
    c.setLineWidth(width)
    c.setLineCap(.round)
    c.setLineJoin(.round)
    c.beginPath()
    c.addLines(between: points)
    c.strokePath()
}

func sparkle(_ c: CGContext, x: CGFloat, y: CGFloat, radius: CGFloat, color: CGColor) {
    let p = CGMutablePath()
    p.move(to: CGPoint(x: x, y: y + radius))
    p.addQuadCurve(to: CGPoint(x: x + radius * 0.72, y: y), control: CGPoint(x: x + radius * 0.12, y: y + radius * 0.12))
    p.addQuadCurve(to: CGPoint(x: x, y: y - radius), control: CGPoint(x: x + radius * 0.12, y: y - radius * 0.12))
    p.addQuadCurve(to: CGPoint(x: x - radius * 0.72, y: y), control: CGPoint(x: x - radius * 0.12, y: y - radius * 0.12))
    p.addQuadCurve(to: CGPoint(x: x, y: y + radius), control: CGPoint(x: x - radius * 0.12, y: y + radius * 0.12))
    p.closeSubpath()
    c.setFillColor(color)
    c.addPath(p)
    c.fillPath()
}

func appIcon(_ c: CGContext, pixels: Int) {
    let small = pixels <= 32
    let medium = pixels > 32 && pixels <= 64
    let tile = tilePath()
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -13), blur: 30, color: color(0x070A22, 0.40))
    c.addPath(tile)
    c.setFillColor(color(0x261C71))
    c.fillPath()
    c.restoreGState()

    c.saveGState()
    c.addPath(tile)
    c.clip()
    c.drawLinearGradient(gradient([color(0x0B1B4D), color(0x3A1C8C), color(0x6B2BD9)], [0, 0.53, 1]),
        start: CGPoint(x: 160, y: 900), end: CGPoint(x: 900, y: 100), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    radial(c, at: CGPoint(x: 225, y: 855), radius: 750,
           colors: [color(0x3476C3, 0.25), color(0x3476C3, 0)], stops: [0, 1])
    // Broad atmospheric bloom spills beyond the screen without losing the bezel.
    radial(c, at: CGPoint(x: 512, y: 565), radius: 350,
           colors: [color(0x75DCFF, 0.40), color(0x52AEFF, 0.20), color(0x9AA8FF, 0)], stops: [0, 0.48, 1])

    let screen = CGRect(x: 246, y: 390, width: 532, height: 354)
    let bezel = CGPath(roundedRect: screen, cornerWidth: 37, cornerHeight: 37, transform: nil)
    c.saveGState()
    c.addPath(bezel)
    c.clip()
    c.drawLinearGradient(gradient([color(0x345CC5, 0.54), color(0x8870E9, 0.54)], [0, 1]),
        start: CGPoint(x: 300, y: 720), end: CGPoint(x: 720, y: 390), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    radial(c, at: CGPoint(x: 503, y: 552), radius: 300,
           colors: [color(0xEDFCFF, 0.93), color(0x9AEFFF, 0.78), color(0x72CFFF, 0.20), color(0x9BA6FF, 0)],
           stops: [0, 0.18, 0.67, 1])
    c.restoreGState()

    let ink = color(0xF4F8FF)
    let stroke: CGFloat = pixels <= 16 ? 56 : small ? 40 : medium ? 34 : 24
    c.setStrokeColor(ink)
    c.setLineWidth(stroke)
    c.setLineJoin(.round)
    c.addPath(bezel)
    c.strokePath()
    line(c, [CGPoint(x: 512, y: 382), CGPoint(x: 512, y: 301)], width: stroke, color: ink)
    line(c, [CGPoint(x: 430, y: 292), CGPoint(x: 594, y: 292)], width: stroke, color: ink)

    if !small {
        sparkle(c, x: 709, y: 678, radius: medium ? 28 : 25, color: color(0xFFFFFF, 0.98))
    }
    c.restoreGState()

    if pixels > 64 {
        c.saveGState()
        c.addPath(tile)
        c.clip()
        c.addPath(tile)
        c.setLineWidth(3)
        c.setStrokeColor(color(0xC9D8FF, 0.16))
        c.strokePath()
        c.restoreGState()
    }
}

func menuIcon(_ c: CGContext) {
    let ink = color(0x000000)
    let frame = CGPath(roundedRect: CGRect(x: 2.25, y: 5.75, width: 13.5, height: 9.5), cornerWidth: 1.5, cornerHeight: 1.5, transform: nil)
    c.setLineWidth(1.5)
    c.setStrokeColor(ink)
    c.addPath(frame)
    c.strokePath()
    line(c, [CGPoint(x: 9, y: 5.25), CGPoint(x: 9, y: 3.25)], width: 1.5, color: ink)
    line(c, [CGPoint(x: 6.25, y: 2.75), CGPoint(x: 11.75, y: 2.75)], width: 1.5, color: ink)
    sparkle(c, x: 12.25, y: 11.75, radius: 2.0, color: ink)
}

func centeredText(_ text: String, y: CGFloat, font: NSFont, color hex: UInt32,
                  alpha: CGFloat = 1, tracking: CGFloat = 0) {
    let attributes: [NSAttributedString.Key: Any] = [
        .font: font, .foregroundColor: NSColor(cgColor: color(hex, alpha))!, .kern: tracking
    ]
    let string = NSAttributedString(string: text, attributes: attributes)
    let size = string.size()
    string.draw(at: CGPoint(x: (660 - size.width) / 2, y: y))
}

func dmgBackground(_ c: CGContext) {
    c.drawLinearGradient(gradient([color(0x0B1534), color(0x211744), color(0x382064)], [0, 0.55, 1]),
        start: CGPoint(x: 0, y: 400), end: CGPoint(x: 660, y: 0), options: [])
    radial(c, at: CGPoint(x: 170, y: 220), radius: 255,
        colors: [color(0x3668C4, 0.20), color(0x3668C4, 0)], stops: [0, 1])
    radial(c, at: CGPoint(x: 490, y: 205), radius: 300,
        colors: [color(0x8755CC, 0.13), color(0x8755CC, 0)], stops: [0, 1])
    let shelf = CGPath(roundedRect: CGRect(x: 48, y: 95, width: 564, height: 179),
        cornerWidth: 28, cornerHeight: 28, transform: nil)
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -5), blur: 18, color: color(0x05091B, 0.35))
    c.addPath(shelf)
    c.setFillColor(color(0x8C91AA))
    c.fillPath()
    c.restoreGState()
    c.saveGState()
    c.addPath(shelf)
    c.clip()
    c.drawLinearGradient(gradient([color(0xA2A9BE), color(0x8589A4)], [0, 1]),
        start: CGPoint(x: 48, y: 274), end: CGPoint(x: 612, y: 95), options: [])
    c.restoreGState()
    centeredText("Clarity", y: 309, font: .systemFont(ofSize: 35, weight: .medium), color: 0xF4F8FF, tracking: -1.1)
    // Finder icon centers: (170, 200), (490, 200), measured from top-left.
    line(c, [CGPoint(x: 300, y: 200), CGPoint(x: 358, y: 200)], width: 1.6, color: color(0x30395F, 0.8))
    line(c, [CGPoint(x: 349, y: 208), CGPoint(x: 358, y: 200), CGPoint(x: 349, y: 192)], width: 1.6, color: color(0x30395F, 0.8))
    centeredText("Drag Clarity to Applications", y: 59, font: .systemFont(ofSize: 13, weight: .regular), color: 0xBCC5E7)
}

func bitmap(width: Int, height: Int, logicalWidth: CGFloat, logicalHeight: CGFloat,
            draw: (CGContext) -> Void) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let graphics = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = graphics
    let c = graphics.cgContext
    c.setAllowsAntialiasing(true)
    c.setShouldAntialias(true)
    c.scaleBy(x: CGFloat(width) / logicalWidth, y: CGFloat(height) / logicalHeight)
    draw(c)
    NSGraphicsContext.restoreGraphicsState()
    // Set point size after rendering: AppKit otherwise adds its own backing scale.
    rep.size = NSSize(width: logicalWidth, height: logicalHeight)
    // Embed the standard sRGB profile in every PNG.
    rep.setProperty(.colorSyncProfileData, withValue: colorSpace.copyICCData()! as Data)
    return rep
}

func png(_ name: String, width: Int, height: Int, logicalWidth: CGFloat, logicalHeight: CGFloat, pointSize: NSSize? = nil,
         draw: (CGContext) -> Void) throws {
    let rep = bitmap(width: width, height: height, logicalWidth: logicalWidth, logicalHeight: logicalHeight, draw: draw)
    if let pointSize = pointSize { rep.size = pointSize }
    let data = rep.representation(using: .png, properties: [:])!
    try data.write(to: output.appendingPathComponent(name), options: .atomic)
    print("Wrote \(name) (\(width) × \(height))")
}

func run(_ executable: String, _ args: [String]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = args
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw NSError(domain: "ClarityBranding", code: Int(process.terminationStatus),
            userInfo: [NSLocalizedDescriptionKey: "\(executable) failed"])
    }
}

do {
    try fm.createDirectory(at: output.appendingPathComponent("AppIcon.iconset"), withIntermediateDirectories: true)
    for points in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let pixels = points * scale
            let suffix = scale == 2 ? "@2x" : ""
            try png("AppIcon.iconset/icon_\(points)x\(points)\(suffix).png", width: pixels, height: pixels,
                logicalWidth: 1024, logicalHeight: 1024, pointSize: NSSize(width: points, height: points)) { appIcon($0, pixels: pixels) }
        }
    }
    // The preview and the largest iconset representation are byte-identical.
    let preview = output.appendingPathComponent("AppIcon-1024.png")
    try Data(contentsOf: output.appendingPathComponent("AppIcon.iconset/icon_512x512@2x.png")).write(to: preview, options: .atomic)
    try run("/usr/bin/iconutil", ["-c", "icns", output.appendingPathComponent("AppIcon.iconset").path,
        "-o", output.appendingPathComponent("AppIcon.icns").path])

    for scale in [1, 2] {
        let suffix = scale == 2 ? "@2x" : ""
        try png("MenuBarIcon\(suffix).png", width: 18 * scale, height: 18 * scale,
            logicalWidth: 18, logicalHeight: 18, draw: menuIcon)
        try png("dmg-background\(suffix).png", width: 660 * scale, height: 400 * scale,
            logicalWidth: 660, logicalHeight: 400, draw: dmgBackground)
    }

    var mediaBox = CGRect(x: 0, y: 0, width: 18, height: 18)
    let consumer = CGDataConsumer(url: output.appendingPathComponent("MenuBarIcon.pdf") as CFURL)!
    let pdf = CGContext(consumer: consumer, mediaBox: &mediaBox, nil)!
    pdf.beginPDFPage(nil)
    menuIcon(pdf)
    pdf.endPDFPage()
    pdf.closePDF()

    // The @2x filename is significant: tiffutil uses it to set the Retina DPI.
    try run("/usr/bin/tiffutil", ["-cathidpicheck", output.appendingPathComponent("dmg-background.png").path,
        output.appendingPathComponent("dmg-background@2x.png").path, "-out", output.appendingPathComponent("dmg-background.tiff").path])

    // A neutral inspection sheet: native pixels above, nearest-neighbor enlargement below.
    try png("SmallSizePreview.png", width: 720, height: 300, logicalWidth: 720, logicalHeight: 300) { c in
        c.setFillColor(color(0xF0F1F5))
        c.fill(CGRect(x: 0, y: 0, width: 720, height: 300))
        let samples: [(String, String, Int)] = [
            ("16 px app icon", "AppIcon.iconset/icon_16x16.png", 16),
            ("32 px app icon", "AppIcon.iconset/icon_32x32.png", 32),
            ("18 px template", "MenuBarIcon.png", 18),
            ("36 px template", "MenuBarIcon@2x.png", 36)
        ]
        for (index, sample) in samples.enumerated() {
            let center = CGFloat(index) * 180 + 90
            let title = NSAttributedString(string: sample.0, attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                .foregroundColor: NSColor(cgColor: color(0x333A50))!
            ])
            title.draw(at: CGPoint(x: center - title.size().width / 2, y: 271))
            let source = NSBitmapImageRep(data: try! Data(contentsOf: output.appendingPathComponent(sample.1)))!.cgImage!
            c.interpolationQuality = .none
            let size = CGFloat(sample.2)
            c.draw(source, in: CGRect(x: center - size / 2, y: 226 - size / 2, width: size, height: size))
            let enlarged = size * (sample.2 > 18 ? 4 : 8)
            c.draw(source, in: CGRect(x: center - enlarged / 2, y: 105 - enlarged / 2, width: enlarged, height: enlarged))
        }
    }
    print("Generated Clarity assets in \(output.path)")
} catch {
    fputs("Branding generation failed: \(error)\n", stderr)
    exit(1)
}
