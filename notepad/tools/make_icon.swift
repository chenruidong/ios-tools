#!/usr/bin/env swift
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

func drawNotepadArtwork(in ctx: CGContext, rect: CGRect, colorSpace: CGColorSpace) {
    let w = rect.width
    let h = rect.height
    let ox = rect.minX
    let oy = rect.minY
    let scale = w / 1024.0

    // Warm cream paper background
    let bgColors = [
        CGColor(red: 0.996, green: 0.976, blue: 0.918, alpha: 1.0),
        CGColor(red: 0.976, green: 0.945, blue: 0.855, alpha: 1.0),
    ] as CFArray
    if let bgGradient = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            bgGradient,
            start: CGPoint(x: ox, y: oy + h),
            end: CGPoint(x: ox, y: oy),
            options: []
        )
    }

    // Top amber binding header band
    let headerHeight: CGFloat = 250.0 * scale
    let headerColors = [
        CGColor(red: 0.957, green: 0.659, blue: 0.149, alpha: 1.0),
        CGColor(red: 0.875, green: 0.525, blue: 0.098, alpha: 1.0),
    ] as CFArray
    ctx.saveGState()
    ctx.clip(to: CGRect(x: ox, y: oy + h - headerHeight, width: w, height: headerHeight))
    if let headerGradient = CGGradient(colorsSpace: colorSpace, colors: headerColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            headerGradient,
            start: CGPoint(x: ox, y: oy + h),
            end: CGPoint(x: ox, y: oy + h - headerHeight),
            options: []
        )
    }
    ctx.restoreGState()

    // Subtle separator line below header
    ctx.setFillColor(CGColor(red: 0.78, green: 0.45, blue: 0.08, alpha: 0.45))
    ctx.fill(CGRect(x: ox, y: oy + h - headerHeight - 8 * scale, width: w, height: 8 * scale))

    // Clean horizontal ruled notepad lines
    ctx.setFillColor(CGColor(red: 0.82, green: 0.77, blue: 0.68, alpha: 0.55))
    let lineStartX: CGFloat = ox + 112 * scale
    let lineWidth: CGFloat = w - 224 * scale
    for i in 0..<5 {
        let y = oy + h - headerHeight - (135 + CGFloat(i) * 124) * scale
        let path = CGPath(
            roundedRect: CGRect(x: lineStartX, y: y, width: lineWidth, height: 10 * scale),
            cornerWidth: 5 * scale,
            cornerHeight: 5 * scale,
            transform: nil
        )
        ctx.addPath(path)
        ctx.fillPath()
    }

    // Minimal ink strokes on the top lines
    ctx.setFillColor(CGColor(red: 0.22, green: 0.20, blue: 0.18, alpha: 0.88))
    let stroke1 = CGPath(
        roundedRect: CGRect(x: lineStartX, y: oy + h - headerHeight - 108 * scale, width: 520 * scale, height: 34 * scale),
        cornerWidth: 17 * scale,
        cornerHeight: 17 * scale,
        transform: nil
    )
    ctx.addPath(stroke1)
    ctx.fillPath()

    ctx.setFillColor(CGColor(red: 0.22, green: 0.20, blue: 0.18, alpha: 0.58))
    let stroke2 = CGPath(
        roundedRect: CGRect(x: lineStartX, y: oy + h - headerHeight - 232 * scale, width: 690 * scale, height: 30 * scale),
        cornerWidth: 15 * scale,
        cornerHeight: 15 * scale,
        transform: nil
    )
    ctx.addPath(stroke2)
    ctx.fillPath()

    let stroke3 = CGPath(
        roundedRect: CGRect(x: lineStartX, y: oy + h - headerHeight - 356 * scale, width: 410 * scale, height: 30 * scale),
        cornerWidth: 15 * scale,
        cornerHeight: 15 * scale,
        transform: nil
    )
    ctx.addPath(stroke3)
    ctx.fillPath()
}

func renderIcon(pixelSize: Int, macSquircle: Bool) -> CGImage {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: pixelSize,
        height: pixelSize,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        fputs("Failed to create CGContext\n", stderr)
        exit(1)
    }

    let full = CGRect(x: 0, y: 0, width: pixelSize, height: pixelSize)
    if !macSquircle {
        drawNotepadArtwork(in: ctx, rect: full, colorSpace: colorSpace)
    } else {
        let inset = CGFloat(pixelSize) * 0.0975
        let card = full.insetBy(dx: inset, dy: inset)
        let radius = card.width * 0.225
        let rounded = CGPath(roundedRect: card, cornerWidth: radius, cornerHeight: radius, transform: nil)

        // Subtle drop shadow matching macOS icon grid
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -CGFloat(pixelSize) * 0.015),
            blur: CGFloat(pixelSize) * 0.032,
            color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.26)
        )
        ctx.addPath(rounded)
        ctx.setFillColor(CGColor(red: 0.99, green: 0.96, blue: 0.89, alpha: 1.0))
        ctx.fillPath()
        ctx.restoreGState()

        // Clipped artwork inside squircle
        ctx.saveGState()
        ctx.addPath(rounded)
        ctx.clip()
        drawNotepadArtwork(in: ctx, rect: card, colorSpace: colorSpace)
        ctx.restoreGState()

        // Crisp subtle rim highlight
        ctx.saveGState()
        ctx.addPath(rounded)
        ctx.setStrokeColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.08))
        ctx.setLineWidth(max(1.0, CGFloat(pixelSize) / 512.0))
        ctx.strokePath()
        ctx.restoreGState()
    }

    guard let cgImage = ctx.makeImage() else {
        fputs("Failed to render image\n", stderr)
        exit(1)
    }
    return cgImage
}

func writePNG(_ image: CGImage, to url: URL) {
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        fputs("Failed to create PNG destination: \(url.path)\n", stderr)
        exit(1)
    }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else {
        fputs("Failed to write PNG: \(url.path)\n", stderr)
        exit(1)
    }
}

let outputDir: URL
if CommandLine.arguments.count > 1 {
    let arg = URL(fileURLWithPath: CommandLine.arguments[1])
    outputDir = arg.pathExtension.lowercased() == "png" ? arg.deletingLastPathComponent() : arg
} else {
    outputDir = URL(fileURLWithPath: "App/Assets.xcassets/AppIcon.appiconset")
}

try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

// iOS 1024x1024 full-bleed icon
writePNG(renderIcon(pixelSize: 1024, macSquircle: false), to: outputDir.appendingPathComponent("AppIcon.png"))

// macOS icon sizes with native squircle padding
let macSizes: [(Int, String)] = [
    (16, "AppIcon-mac-16.png"),
    (32, "AppIcon-mac-32.png"),
    (64, "AppIcon-mac-64.png"),
    (128, "AppIcon-mac-128.png"),
    (256, "AppIcon-mac-256.png"),
    (512, "AppIcon-mac-512.png"),
    (1024, "AppIcon-mac-1024.png"),
]
for (px, filename) in macSizes {
    writePNG(renderIcon(pixelSize: px, macSquircle: true), to: outputDir.appendingPathComponent(filename))
}
print("Wrote iOS and macOS AppIcon assets into \(outputDir.path)")
