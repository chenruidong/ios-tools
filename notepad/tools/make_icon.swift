#!/usr/bin/env swift
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let size = 1024
let colorSpace = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(
    data: nil,
    width: size,
    height: size,
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: colorSpace,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else {
    fputs("Failed to create CGContext\n", stderr)
    exit(1)
}

let rect = CGRect(x: 0, y: 0, width: size, height: size)

// Warm cream paper background (iOS masks icon corners automatically)
let bgColors = [
    CGColor(red: 0.996, green: 0.976, blue: 0.918, alpha: 1.0),
    CGColor(red: 0.976, green: 0.945, blue: 0.855, alpha: 1.0),
] as CFArray
if let bgGradient = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0]) {
    ctx.drawLinearGradient(
        bgGradient,
        start: CGPoint(x: 0, y: CGFloat(size)),
        end: CGPoint(x: 0, y: 0),
        options: []
    )
}

// Top amber binding header band
let headerHeight: CGFloat = 250
let headerColors = [
    CGColor(red: 0.957, green: 0.659, blue: 0.149, alpha: 1.0),
    CGColor(red: 0.875, green: 0.525, blue: 0.098, alpha: 1.0),
] as CFArray
ctx.saveGState()
ctx.clip(to: CGRect(x: 0, y: CGFloat(size) - headerHeight, width: CGFloat(size), height: headerHeight))
if let headerGradient = CGGradient(colorsSpace: colorSpace, colors: headerColors, locations: [0.0, 1.0]) {
    ctx.drawLinearGradient(
        headerGradient,
        start: CGPoint(x: 0, y: CGFloat(size)),
        end: CGPoint(x: 0, y: CGFloat(size) - headerHeight),
        options: []
    )
}
ctx.restoreGState()

// Subtle separator line below header
ctx.setFillColor(CGColor(red: 0.78, green: 0.45, blue: 0.08, alpha: 0.45))
ctx.fill(CGRect(x: 0, y: CGFloat(size) - headerHeight - 8, width: CGFloat(size), height: 8))

// Clean horizontal ruled notepad lines
ctx.setFillColor(CGColor(red: 0.82, green: 0.77, blue: 0.68, alpha: 0.55))
let lineStartX: CGFloat = 112
let lineWidth: CGFloat = CGFloat(size) - lineStartX * 2
for i in 0..<5 {
    let y = CGFloat(size) - headerHeight - 135 - CGFloat(i) * 124
    let path = CGPath(roundedRect: CGRect(x: lineStartX, y: y, width: lineWidth, height: 10), cornerWidth: 5, cornerHeight: 5, transform: nil)
    ctx.addPath(path)
    ctx.fillPath()
}

// Minimal ink strokes on the top two lines to suggest quick notes
ctx.setFillColor(CGColor(red: 0.22, green: 0.20, blue: 0.18, alpha: 0.88))
let stroke1 = CGPath(roundedRect: CGRect(x: lineStartX, y: CGFloat(size) - headerHeight - 108, width: 520, height: 34), cornerWidth: 17, cornerHeight: 17, transform: nil)
ctx.addPath(stroke1)
ctx.fillPath()

ctx.setFillColor(CGColor(red: 0.22, green: 0.20, blue: 0.18, alpha: 0.58))
let stroke2 = CGPath(roundedRect: CGRect(x: lineStartX, y: CGFloat(size) - headerHeight - 232, width: 690, height: 30), cornerWidth: 15, cornerHeight: 15, transform: nil)
ctx.addPath(stroke2)
ctx.fillPath()

let stroke3 = CGPath(roundedRect: CGRect(x: lineStartX, y: CGFloat(size) - headerHeight - 356, width: 410, height: 30), cornerWidth: 15, cornerHeight: 15, transform: nil)
ctx.addPath(stroke3)
ctx.fillPath()

guard let cgImage = ctx.makeImage() else {
    fputs("Failed to render image\n", stderr)
    exit(1)
}

let outputPath = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : "App/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
let outputURL = URL(fileURLWithPath: outputPath)
guard let dest = CGImageDestinationCreateWithURL(outputURL as CFURL, UTType.png.identifier as CFString, 1, nil) else {
    fputs("Failed to create PNG destination\n", stderr)
    exit(1)
}
CGImageDestinationAddImage(dest, cgImage, nil)
guard CGImageDestinationFinalize(dest) else {
    fputs("Failed to write PNG\n", stderr)
    exit(1)
}
print("Wrote \(outputPath)")
