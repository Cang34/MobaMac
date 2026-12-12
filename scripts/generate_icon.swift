#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate_icon.swift <output-icns-path>\n", stderr)
    exit(1)
}

let outputICNS = URL(fileURLWithPath: CommandLine.arguments[1])
let fm = FileManager.default
let tempIconset = fm.temporaryDirectory.appendingPathComponent("MobaMac-\(UUID().uuidString).iconset", isDirectory: true)
try fm.createDirectory(at: tempIconset, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: tempIconset) }

func renderIcon(size: Int) -> Data? {
    let s = CGFloat(size)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { return nil }

    NSGraphicsContext.saveGraphicsState()
    guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
    NSGraphicsContext.current = ctx
    let cg = ctx.cgContext

    cg.setAllowsAntialiasing(true)
    cg.setShouldAntialias(true)

    // macOS squircle inset (approx 8.5% margin)
    let inset = s * 0.085
    let cardRect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let cornerRadius = cardRect.width * 0.225
    let cardPath = CGPath(roundedRect: cardRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    // Subtle outer shadow
    cg.saveGState()
    cg.setShadow(offset: CGSize(width: 0, height: -s * 0.018), blur: s * 0.035, color: NSColor.black.withAlphaComponent(0.32).cgColor)
    cg.addPath(cardPath)
    cg.setFillColor(NSColor(srgbRed: 0.11, green: 0.14, blue: 0.24, alpha: 1).cgColor)
    cg.fillPath()
    cg.restoreGState()

    // Background gradient inside squircle
    cg.saveGState()
    cg.addPath(cardPath)
    cg.clip()

    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bgColors = [
        NSColor(srgbRed: 0.10, green: 0.13, blue: 0.23, alpha: 1).cgColor,
        NSColor(srgbRed: 0.13, green: 0.20, blue: 0.36, alpha: 1).cgColor,
        NSColor(srgbRed: 0.17, green: 0.28, blue: 0.49, alpha: 1).cgColor
    ] as CFArray
    if let grad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 0.55, 1.0]) {
        cg.drawLinearGradient(
            grad,
            start: CGPoint(x: cardRect.minX, y: cardRect.minY),
            end: CGPoint(x: cardRect.maxX, y: cardRect.maxY),
            options: []
        )
    }

    // Subtle cyan top-right radial glow
    let glowColors = [
        NSColor(srgbRed: 0.28, green: 0.78, blue: 0.96, alpha: 0.32).cgColor,
        NSColor(srgbRed: 0.28, green: 0.78, blue: 0.96, alpha: 0.0).cgColor
    ] as CFArray
    if let glow = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0, 1]) {
        cg.drawRadialGradient(
            glow,
            startCenter: CGPoint(x: cardRect.maxX * 0.85, y: cardRect.maxY * 0.88),
            startRadius: 0,
            endCenter: CGPoint(x: cardRect.maxX * 0.85, y: cardRect.maxY * 0.88),
            endRadius: cardRect.width * 0.7,
            options: []
        )
    }

    // Top subtle macOS traffic dots inside terminal frame
    let dotY = cardRect.maxY - cardRect.height * 0.15
    let dotR = cardRect.width * 0.032
    let dotStartX = cardRect.minX + cardRect.width * 0.14
    let dotColors: [NSColor] = [
        NSColor(srgbRed: 1.0, green: 0.37, blue: 0.34, alpha: 0.95),
        NSColor(srgbRed: 1.0, green: 0.74, blue: 0.18, alpha: 0.95),
        NSColor(srgbRed: 0.16, green: 0.80, blue: 0.35, alpha: 0.95)
    ]
    for (idx, col) in dotColors.enumerated() {
        let cx = dotStartX + CGFloat(idx) * (dotR * 3.1)
        cg.setFillColor(col.cgColor)
        cg.fillEllipse(in: CGRect(x: cx - dotR, y: dotY - dotR, width: dotR * 2, height: dotR * 2))
    }

    // Terminal chevron `>` with vibrant cyan-mint gradient stroke
    let strokeW = max(1.5, cardRect.width * 0.072)
    cg.setLineCap(.round)
    cg.setLineJoin(.round)
    cg.setLineWidth(strokeW)

    let chevLeft = cardRect.minX + cardRect.width * 0.22
    let chevMidX = cardRect.minX + cardRect.width * 0.44
    let chevCenterY = cardRect.midY - cardRect.height * 0.04
    let chevHalfH = cardRect.height * 0.16

    cg.setStrokeColor(NSColor(srgbRed: 0.36, green: 0.90, blue: 0.98, alpha: 1.0).cgColor)
    cg.beginPath()
    cg.move(to: CGPoint(x: chevLeft, y: chevCenterY + chevHalfH))
    cg.addLine(to: CGPoint(x: chevMidX, y: chevCenterY))
    cg.addLine(to: CGPoint(x: chevLeft, y: chevCenterY - chevHalfH))
    cg.strokePath()

    // Prompt underscore `_` in bright white
    cg.setStrokeColor(NSColor.white.withAlphaComponent(0.95).cgColor)
    cg.beginPath()
    cg.move(to: CGPoint(x: cardRect.minX + cardRect.width * 0.54, y: chevCenterY - chevHalfH))
    cg.addLine(to: CGPoint(x: cardRect.minX + cardRect.width * 0.78, y: chevCenterY - chevHalfH))
    cg.strokePath()

    // Subtle glass inner border
    cg.addPath(cardPath)
    cg.setStrokeColor(NSColor.white.withAlphaComponent(0.18).cgColor)
    cg.setLineWidth(max(1.0, s * 0.008))
    cg.strokePath()
    cg.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

let specs: [(name: String, px: Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for spec in specs {
    guard let png = renderIcon(size: spec.px) else {
        fputs("Failed to render \(spec.name)\n", stderr)
        exit(1)
    }
    try png.write(to: tempIconset.appendingPathComponent(spec.name))
}

let parentDir = outputICNS.deletingLastPathComponent()
try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)

let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", tempIconset.path, "-o", outputICNS.path]
try proc.run()
proc.waitUntilExit()

if proc.terminationStatus != 0 {
    fputs("iconutil failed with status \(proc.terminationStatus)\n", stderr)
    exit(proc.terminationStatus)
}

print("Generated icon at \(outputICNS.path)")
