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

// Deep obsidian-to-indigo photographic studio backdrop
let bgColors = [
    CGColor(red: 0.082, green: 0.110, blue: 0.212, alpha: 1.0),
    CGColor(red: 0.039, green: 0.047, blue: 0.094, alpha: 1.0),
] as CFArray
if let bgGradient = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0]) {
    ctx.drawLinearGradient(
        bgGradient,
        start: CGPoint(x: 120, y: CGFloat(size)),
        end: CGPoint(x: CGFloat(size) - 120, y: 0),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )
}

// Soft coral left glow (delete direction) and emerald right glow (keep direction)
func drawRadialGlow(center: CGPoint, radius: CGFloat, r: CGFloat, g: CGFloat, b: CGFloat, alpha: CGFloat) {
    let colors = [
        CGColor(red: r, green: g, blue: b, alpha: alpha),
        CGColor(red: r, green: g, blue: b, alpha: 0.0),
    ] as CFArray
    if let glow = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0.0, 1.0]) {
        ctx.drawRadialGradient(
            glow,
            startCenter: center,
            startRadius: 0,
            endCenter: center,
            endRadius: radius,
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
    }
}

drawRadialGlow(center: CGPoint(x: 190, y: 500), radius: 460, r: 0.96, g: 0.26, b: 0.31, alpha: 0.25)
drawRadialGlow(center: CGPoint(x: 840, y: 540), radius: 470, r: 0.18, g: 0.80, b: 0.48, alpha: 0.24)

// Back stacked photo card (tilted slightly left)
ctx.saveGState()
ctx.translateBy(x: 492, y: 510)
ctx.rotate(by: -0.14)
let backCardRect = CGRect(x: -245, y: -295, width: 490, height: 590)
let backCardPath = CGPath(roundedRect: backCardRect, cornerWidth: 54, cornerHeight: 54, transform: nil)
ctx.setFillColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.17))
ctx.addPath(backCardPath)
ctx.fillPath()
ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.22))
ctx.setLineWidth(6)
ctx.addPath(backCardPath)
ctx.strokePath()
ctx.restoreGState()

// Front active photo card (tilted dynamically right mid-swipe)
ctx.saveGState()
ctx.translateBy(x: 534, y: 522)
ctx.rotate(by: 0.085)

let cardRect = CGRect(x: -258, y: -310, width: 516, height: 620)
let cardPath = CGPath(roundedRect: cardRect, cornerWidth: 58, cornerHeight: 58, transform: nil)
ctx.setShadow(offset: CGSize(width: 0, height: -24), blur: 52, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.55))
ctx.setFillColor(CGColor(red: 0.98, green: 0.985, blue: 0.995, alpha: 1.0))
ctx.addPath(cardPath)
ctx.fillPath()
ctx.setShadow(offset: .zero, blur: 0, color: nil)

// Inner scenic landscape photo frame
let photoRect = CGRect(x: -222, y: -176, width: 444, height: 448)
let photoPath = CGPath(roundedRect: photoRect, cornerWidth: 36, cornerHeight: 36, transform: nil)
ctx.saveGState()
ctx.addPath(photoPath)
ctx.clip()

let skyColors = [
    CGColor(red: 0.98, green: 0.54, blue: 0.28, alpha: 1.0),
    CGColor(red: 0.99, green: 0.78, blue: 0.43, alpha: 1.0),
    CGColor(red: 0.22, green: 0.34, blue: 0.67, alpha: 1.0),
] as CFArray
if let skyGrad = CGGradient(colorsSpace: colorSpace, colors: skyColors, locations: [0.0, 0.42, 1.0]) {
    ctx.drawLinearGradient(
        skyGrad,
        start: CGPoint(x: 0, y: photoRect.minY),
        end: CGPoint(x: 0, y: photoRect.maxY),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )
}

// Golden sun disc
ctx.setFillColor(CGColor(red: 1.0, green: 0.95, blue: 0.78, alpha: 0.95))
ctx.fillEllipse(in: CGRect(x: 56, y: 84, width: 102, height: 102))

// Distant mountain ridge
let backMtn = CGMutablePath()
backMtn.move(to: CGPoint(x: photoRect.minX, y: photoRect.minY))
backMtn.addLine(to: CGPoint(x: photoRect.minX, y: -20))
backMtn.addLine(to: CGPoint(x: -74, y: 98))
backMtn.addLine(to: CGPoint(x: 42, y: 8))
backMtn.addLine(to: CGPoint(x: 156, y: 76))
backMtn.addLine(to: CGPoint(x: photoRect.maxX, y: -12))
backMtn.addLine(to: CGPoint(x: photoRect.maxX, y: photoRect.minY))
backMtn.closeSubpath()
ctx.setFillColor(CGColor(red: 0.16, green: 0.20, blue: 0.38, alpha: 0.85))
ctx.addPath(backMtn)
ctx.fillPath()

// Foreground mountain silhouette
let frontMtn = CGMutablePath()
frontMtn.move(to: CGPoint(x: photoRect.minX, y: photoRect.minY))
frontMtn.addLine(to: CGPoint(x: photoRect.minX, y: -88))
frontMtn.addLine(to: CGPoint(x: -116, y: 24))
frontMtn.addLine(to: CGPoint(x: 18, y: -72))
frontMtn.addLine(to: CGPoint(x: 138, y: 12))
frontMtn.addLine(to: CGPoint(x: photoRect.maxX, y: -64))
frontMtn.addLine(to: CGPoint(x: photoRect.maxX, y: photoRect.minY))
frontMtn.closeSubpath()
ctx.setFillColor(CGColor(red: 0.08, green: 0.10, blue: 0.21, alpha: 0.96))
ctx.addPath(frontMtn)
ctx.fillPath()
ctx.restoreGState()

// Bottom card action pills (coral X on left, emerald check on right)
let leftDot = CGRect(x: -158, y: -272, width: 68, height: 68)
ctx.setFillColor(CGColor(red: 0.95, green: 0.24, blue: 0.29, alpha: 0.16))
ctx.fillEllipse(in: leftDot)

ctx.setStrokeColor(CGColor(red: 0.93, green: 0.22, blue: 0.27, alpha: 1.0))
ctx.setLineWidth(9)
ctx.setLineCap(.round)
ctx.move(to: CGPoint(x: leftDot.midX - 14, y: leftDot.midY - 14))
ctx.addLine(to: CGPoint(x: leftDot.midX + 14, y: leftDot.midY + 14))
ctx.move(to: CGPoint(x: leftDot.midX + 14, y: leftDot.midY - 14))
ctx.addLine(to: CGPoint(x: leftDot.midX - 14, y: leftDot.midY + 14))
ctx.strokePath()

let rightDot = CGRect(x: 90, y: -272, width: 68, height: 68)
ctx.setFillColor(CGColor(red: 0.14, green: 0.75, blue: 0.43, alpha: 1.0))
ctx.fillEllipse(in: rightDot)

ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0))
ctx.setLineWidth(9.5)
ctx.setLineCap(.round)
ctx.setLineJoin(.round)
ctx.move(to: CGPoint(x: rightDot.midX - 16, y: rightDot.midY - 2))
ctx.addLine(to: CGPoint(x: rightDot.midX - 4, y: rightDot.midY - 14))
ctx.addLine(to: CGPoint(x: rightDot.midX + 17, y: rightDot.midY + 12))
ctx.strokePath()

ctx.restoreGState()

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
