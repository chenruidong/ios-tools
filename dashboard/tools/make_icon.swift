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

// Deep slate-blue gradient background (iOS applies the icon squircle mask automatically)
let bgColors = [
    CGColor(red: 0.118, green: 0.173, blue: 0.286, alpha: 1.0),
    CGColor(red: 0.067, green: 0.094, blue: 0.165, alpha: 1.0),
] as CFArray
if let bgGradient = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0]) {
    ctx.drawLinearGradient(
        bgGradient,
        start: CGPoint(x: 0, y: CGFloat(size)),
        end: CGPoint(x: CGFloat(size), y: 0),
        options: []
    )
}

// Subtle radial highlight at top-left
let glowColors = [
    CGColor(red: 0.251, green: 0.518, blue: 0.969, alpha: 0.24),
    CGColor(red: 0.251, green: 0.518, blue: 0.969, alpha: 0.0),
] as CFArray
if let glow = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 1.0]) {
    ctx.drawRadialGradient(
        glow,
        startCenter: CGPoint(x: 240, y: 820),
        startRadius: 20,
        endCenter: CGPoint(x: 240, y: 820),
        endRadius: 680,
        options: []
    )
}

func fillRoundedRect(_ rect: CGRect, radius: CGFloat, color: CGColor) {
    let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    ctx.setFillColor(color)
    ctx.addPath(path)
    ctx.fillPath()
}

func strokeRoundedRect(_ rect: CGRect, radius: CGFloat, color: CGColor, lineWidth: CGFloat) {
    let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    ctx.setStrokeColor(color)
    ctx.setLineWidth(lineWidth)
    ctx.addPath(path)
    ctx.strokePath()
}

// 2x2 dashboard cards grid
let margin: CGFloat = 154
let gap: CGFloat = 56
let cardSize: CGFloat = (CGFloat(size) - margin * 2 - gap) / 2
let cardRadius: CGFloat = 62

// Top-left (primary active card), Top-right, Bottom-left, Bottom-right
let cards: [(CGRect, CGColor, CGColor, CGColor)] = [
    // (rect, fill, accentBar, statusDot)
    (
        CGRect(x: margin, y: CGFloat(size) - margin - cardSize, width: cardSize, height: cardSize),
        CGColor(red: 0.98, green: 0.99, blue: 1.00, alpha: 0.97),
        CGColor(red: 0.145, green: 0.435, blue: 0.855, alpha: 0.92),
        CGColor(red: 0.184, green: 0.725, blue: 0.349, alpha: 1.0)
    ),
    (
        CGRect(x: margin + cardSize + gap, y: CGFloat(size) - margin - cardSize, width: cardSize, height: cardSize),
        CGColor(red: 0.96, green: 0.975, blue: 0.995, alpha: 0.20),
        CGColor(red: 0.65, green: 0.76, blue: 0.95, alpha: 0.55),
        CGColor(red: 0.318, green: 0.812, blue: 0.400, alpha: 0.95)
    ),
    (
        CGRect(x: margin, y: margin, width: cardSize, height: cardSize),
        CGColor(red: 0.96, green: 0.975, blue: 0.995, alpha: 0.20),
        CGColor(red: 0.65, green: 0.76, blue: 0.95, alpha: 0.55),
        CGColor(red: 0.318, green: 0.812, blue: 0.400, alpha: 0.95)
    ),
    (
        CGRect(x: margin + cardSize + gap, y: margin, width: cardSize, height: cardSize),
        CGColor(red: 0.96, green: 0.975, blue: 0.995, alpha: 0.14),
        CGColor(red: 0.65, green: 0.76, blue: 0.95, alpha: 0.40),
        CGColor(red: 0.95, green: 0.65, blue: 0.28, alpha: 0.95)
    ),
]

for (index, item) in cards.enumerated() {
    let (rect, fill, barColor, dotColor) = item
    fillRoundedRect(rect, radius: cardRadius, color: fill)
    if index > 0 {
        strokeRoundedRect(
            rect.insetBy(dx: 3, dy: 3),
            radius: cardRadius - 2,
            color: CGColor(red: 1, green: 1, blue: 1, alpha: 0.16),
            lineWidth: 5
        )
    }

    // Status dot in top-right of card
    let dotDiameter: CGFloat = 54
    let dotRect = CGRect(
        x: rect.maxX - 42 - dotDiameter,
        y: rect.maxY - 42 - dotDiameter,
        width: dotDiameter,
        height: dotDiameter
    )
    if index == 0 {
        // Subtle green halo on primary card
        let haloRect = dotRect.insetBy(dx: -14, dy: -14)
        ctx.setFillColor(CGColor(red: 0.184, green: 0.725, blue: 0.349, alpha: 0.20))
        ctx.fillEllipse(in: haloRect)
    }
    ctx.setFillColor(dotColor)
    ctx.fillEllipse(in: dotRect)

    // Title & detail bars inside each card
    let padX: CGFloat = 44
    fillRoundedRect(
        CGRect(x: rect.minX + padX, y: rect.minY + 120, width: rect.width - padX * 2 - 42, height: 28),
        radius: 14,
        color: barColor
    )
    fillRoundedRect(
        CGRect(x: rect.minX + padX, y: rect.minY + 62, width: rect.width - padX * 2 - 96, height: 22),
        radius: 11,
        color: index == 0
            ? CGColor(red: 0.36, green: 0.42, blue: 0.50, alpha: 0.38)
            : CGColor(red: 0.85, green: 0.90, blue: 0.98, alpha: 0.28)
    )
}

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
