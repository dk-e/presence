// Renders the app icon and the DMG window background from code, so they can
// be tweaked and regenerated rather than living as opaque binaries.
//
//   swift design/render.swift
//
// Writes Resources/AppIcon.icns and Resources/dmg-background.tiff (1x + 2x).
// Both are committed, so building the app never needs this script.

import AppKit
import CoreText

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let resources = root.appendingPathComponent("Resources")
let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("presence-design-\(getpid())")
try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)

// MARK: - Palette

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: alpha
    )
}

let ink = rgb(0x0E1120)
let inkTop = rgb(0x262B45)
let signal = rgb(0x34E07F)
let signalLight = rgb(0xA6FFC9)
let signalDeep = rgb(0x0FA855)

// MARK: - Drawing helpers

func bitmap(_ width: Int, _ height: Int, _ draw: (CGContext) -> Void) -> CGImage {
    let ctx = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high
    draw(ctx)
    return ctx.makeImage()!
}

func gradient(_ colors: [CGColor], _ locations: [CGFloat]? = nil) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: locations)!
}

/// Apple's icon shape is a superellipse, not a rounded rectangle — the corners
/// ease into the sides instead of meeting them at a visible seam.
func squircle(in rect: CGRect, exponent n: CGFloat = 5) -> CGPath {
    let path = CGMutablePath()
    let a = rect.width / 2, b = rect.height / 2
    let steps = 720
    for i in 0...steps {
        let t = CGFloat(i) / CGFloat(steps) * 2 * .pi
        let c = cos(t), s = sin(t)
        let x = pow(abs(c), 2 / n) * a * (c < 0 ? -1 : 1)
        let y = pow(abs(s), 2 / n) * b * (s < 0 ? -1 : 1)
        let p = CGPoint(x: rect.midX + x, y: rect.midY + y)
        i == 0 ? path.move(to: p) : path.addLine(to: p)
    }
    path.closeSubpath()
    return path
}

func write(_ image: CGImage, to url: URL) {
    let rep = NSBitmapImageRep(cgImage: image)
    try! rep.representation(using: .png, properties: [:])!.write(to: url)
}

// MARK: - Icon
//
// A status dot broadcasting outwards: the one thing the app does. Dark body so
// it reads in a light menu or Finder window, green because green is "online"
// everywhere.

func icon(size: Int) -> CGImage {
    bitmap(size, size) { ctx in
        let s = CGFloat(size) / 1024
        ctx.scaleBy(x: s, y: s)

        // Apple's grid: an 824pt body centred on a 1024pt canvas, leaving room
        // for the shadow.
        let body = CGRect(x: 100, y: 100, width: 824, height: 824)
        let shape = squircle(in: body)
        let centre = CGPoint(x: 512, y: 512)

        // Drop shadow.
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 36, color: rgb(0x000000, 0.35))
        ctx.addPath(shape)
        ctx.setFillColor(ink)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(shape)
        ctx.clip()

        // Body: deep navy, lifting towards the top.
        ctx.drawLinearGradient(
            gradient([inkTop, ink]),
            start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: []
        )

        // Green bloom behind the signal.
        ctx.drawRadialGradient(
            gradient([rgb(0x34E07F, 0.30), rgb(0x34E07F, 0)]),
            startCenter: centre, startRadius: 0, endCenter: centre, endRadius: 420, options: []
        )

        // Rings: the broadcast, fading as it travels.
        let rings: [(radius: CGFloat, alpha: CGFloat, width: CGFloat)] = [
            (168, 0.85, 22), (262, 0.50, 18), (356, 0.24, 14),
        ]
        for ring in rings {
            ctx.setStrokeColor(rgb(0x34E07F, ring.alpha))
            ctx.setLineWidth(ring.width)
            ctx.addEllipse(in: CGRect(x: centre.x - ring.radius, y: centre.y - ring.radius,
                                      width: ring.radius * 2, height: ring.radius * 2))
            ctx.strokePath()
        }

        // The dot, glowing.
        let dot: CGFloat = 104
        let dotRect = CGRect(x: centre.x - dot, y: centre.y - dot, width: dot * 2, height: dot * 2)
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 80, color: rgb(0x34E07F, 0.9))
        ctx.setFillColor(signal)
        ctx.fillEllipse(in: dotRect)
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addEllipse(in: dotRect)
        ctx.clip()
        ctx.drawRadialGradient(
            gradient([signalLight, signal, signalDeep], [0, 0.55, 1]),
            startCenter: CGPoint(x: centre.x - 34, y: centre.y + 40), startRadius: 0,
            endCenter: centre, endRadius: dot, options: [.drawsAfterEndLocation]
        )
        ctx.restoreGState()

        // Glass sheen across the top half.
        ctx.drawLinearGradient(
            gradient([rgb(0xFFFFFF, 0.10), rgb(0xFFFFFF, 0)]),
            start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 560), options: []
        )
        ctx.restoreGState()

        // Hairline rim so the edge holds on dark backgrounds.
        ctx.addPath(shape)
        ctx.setStrokeColor(rgb(0xFFFFFF, 0.12))
        ctx.setLineWidth(3)
        ctx.strokePath()
    }
}

let iconset = scratch.appendingPathComponent("AppIcon.iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    write(icon(size: base), to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    write(icon(size: base * 2), to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
write(icon(size: 1024), to: root.appendingPathComponent("design/icon-preview.png"))

func run(_ tool: String, _ args: [String]) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: tool)
    p.arguments = args
    try! p.run()
    p.waitUntilExit()
    precondition(p.terminationStatus == 0, "\(tool) failed")
}

run("/usr/bin/iconutil", ["-c", "icns", iconset.path, "-o", resources.appendingPathComponent("AppIcon.icns").path])

// MARK: - DMG background
//
// 640×420pt window. Light, so Finder's black icon labels stay readable in
// either system appearance. Icons sit at (180, 172) and (460, 172) — keep in
// step with scripts/dmg-settings.py.
//
// Everything that matters sits in the top ~320pt: Finder's path and status
// bars are a global preference many people have on, and they eat the bottom
// of the window whatever the image asks for.

let window = CGSize(width: 640, height: 420)
let appAt = CGPoint(x: 180, y: 172)
let appsAt = CGPoint(x: 460, y: 172)

func text(_ ctx: CGContext, _ string: String, size: CGFloat, weight: NSFont.Weight, color: CGColor,
          centreX: CGFloat, baselineFromTop: CGFloat, tracking: CGFloat = 0) {
    let font = NSFont.systemFont(ofSize: size, weight: weight)
    let attributed = NSAttributedString(string: string, attributes: [
        .font: font,
        .foregroundColor: NSColor(cgColor: color)!,
        .kern: tracking,
    ])
    let line = CTLineCreateWithAttributedString(attributed)
    let width = CTLineGetTypographicBounds(line, nil, nil, nil)
    ctx.textPosition = CGPoint(x: centreX - width / 2, y: window.height - baselineFromTop)
    CTLineDraw(line, ctx)
}

func background(scale: CGFloat) -> CGImage {
    bitmap(Int(window.width * scale), Int(window.height * scale)) { ctx in
        ctx.scaleBy(x: scale, y: scale)

        // Soft off-white, cooler at the bottom.
        ctx.drawLinearGradient(
            gradient([rgb(0xFBFCFE), rgb(0xECEFF5)]),
            start: CGPoint(x: 0, y: window.height), end: .zero, options: []
        )

        // Faint rings echoing the icon, radiating from the app's slot.
        let origin = CGPoint(x: appAt.x, y: window.height - appAt.y)
        for (i, radius) in stride(from: 120.0, through: 560.0, by: 88.0).enumerated() {
            ctx.setStrokeColor(rgb(0x34E07F, 0.10 - CGFloat(i) * 0.016))
            ctx.setLineWidth(1.5)
            ctx.addEllipse(in: CGRect(x: origin.x - radius, y: origin.y - radius, width: radius * 2, height: radius * 2))
            ctx.strokePath()
        }

        // Soft wells under each icon.
        for slot in [appAt, appsAt] {
            let c = CGPoint(x: slot.x, y: window.height - slot.y)
            ctx.drawRadialGradient(
                gradient([rgb(0x0E1120, 0.035), rgb(0x0E1120, 0)]),
                startCenter: c, startRadius: 0, endCenter: c, endRadius: 90, options: []
            )
        }

        text(ctx, "Presence", size: 30, weight: .bold, color: ink, centreX: window.width / 2, baselineFromTop: 54, tracking: -0.4)
        text(ctx, "Drag to Applications to install", size: 14, weight: .regular, color: rgb(0x5B6175),
             centreX: window.width / 2, baselineFromTop: 78)

        // Arrow between the slots: dashed shaft, solid head.
        let y = window.height - appAt.y
        let from = appAt.x + 86, to = appsAt.x - 92
        ctx.setStrokeColor(rgb(0x1FBF68))
        ctx.setLineWidth(3.5)
        ctx.setLineCap(.round)
        ctx.setLineDash(phase: 0, lengths: [1, 10])
        ctx.move(to: CGPoint(x: from, y: y))
        ctx.addLine(to: CGPoint(x: to - 10, y: y))
        ctx.strokePath()

        ctx.setLineDash(phase: 0, lengths: [])
        ctx.setLineJoin(.round)
        ctx.move(to: CGPoint(x: to - 14, y: y + 12))
        ctx.addLine(to: CGPoint(x: to, y: y))
        ctx.addLine(to: CGPoint(x: to - 14, y: y - 12))
        ctx.strokePath()

        // The one thing people trip on with an unnotarised app. Since macOS 15
        // right-click → Open no longer gets past Gatekeeper; this does.
        text(ctx, "Blocked on first launch?", size: 12, weight: .semibold, color: rgb(0x6E7488),
             centreX: window.width / 2, baselineFromTop: 298)
        text(ctx, "System Settings → Privacy & Security → Open Anyway", size: 12, weight: .regular,
             color: rgb(0x8A90A2), centreX: window.width / 2, baselineFromTop: 315)
    }
}

let bg1 = scratch.appendingPathComponent("bg.png")
let bg2 = scratch.appendingPathComponent("bg@2x.png")
write(background(scale: 1), to: bg1)
write(background(scale: 2), to: bg2)
write(background(scale: 2), to: root.appendingPathComponent("design/dmg-preview.png"))

// One TIFF holding both resolutions; Finder picks the right one per display.
run("/usr/bin/tiffutil", ["-cathidpicheck", bg1.path, bg2.path, "-out",
                          resources.appendingPathComponent("dmg-background.tiff").path])

try? FileManager.default.removeItem(at: scratch)
print("Wrote Resources/AppIcon.icns and Resources/dmg-background.tiff")
