#!/usr/bin/env swift
// Renders SpectraEQ.icns from code so the build has no binary art assets to track.
//
// Usage: swift make_icon.swift <output-directory>

import AppKit
import CoreGraphics
import Foundation

let outputDirectory = CommandLine.arguments.count > 1
    ? URL(fileURLWithPath: CommandLine.arguments[1])
    : URL(fileURLWithPath: FileManager.default.currentDirectoryPath)

let iconset = outputDirectory.appendingPathComponent("SpectraEQ.iconset", isDirectory: true)
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

/// A peaking-filter magnitude response, used as the icon's signature curve.
func curveValue(_ x: Double) -> Double {
    // Two bumps and a dip across the normalised width, loosely a smile EQ curve.
    let a = 0.55 * exp(-pow((x - 0.18) / 0.13, 2))
    let b = -0.42 * exp(-pow((x - 0.47) / 0.15, 2))
    let c = 0.62 * exp(-pow((x - 0.79) / 0.14, 2))
    return a + b + c
}

func drawIcon(size: Int) -> CGImage? {
    let dimension = CGFloat(size)
    guard let context = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }

    context.interpolationQuality = .high
    context.setAllowsAntialiasing(true)

    // Rounded-rectangle background with a deep blue gradient, matching the Midnight theme.
    let inset = dimension * 0.055
    let rect = CGRect(x: inset, y: inset, width: dimension - inset * 2, height: dimension - inset * 2)
    let radius = rect.width * 0.2237 // Apple's squircle-ish corner ratio
    let background = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

    context.saveGState()
    context.addPath(background)
    context.clip()

    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let gradient = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            CGColor(srgbRed: 0.075, green: 0.094, blue: 0.200, alpha: 1),
            CGColor(srgbRed: 0.043, green: 0.180, blue: 0.333, alpha: 1),
            CGColor(srgbRed: 0.106, green: 0.063, blue: 0.251, alpha: 1),
        ] as CFArray,
        locations: [0.0, 0.55, 1.0]
    )!
    context.drawLinearGradient(
        gradient,
        start: CGPoint(x: rect.minX, y: rect.maxY),
        end: CGPoint(x: rect.maxX, y: rect.minY),
        options: []
    )

    // Spectrum bars behind the curve.
    let barCount = max(9, size / 44)
    let usableWidth = rect.width * 0.82
    let barSpacing = usableWidth / CGFloat(barCount)
    let barWidth = barSpacing * 0.52
    let originX = rect.minX + (rect.width - usableWidth) / 2 + (barSpacing - barWidth) / 2

    for index in 0..<barCount {
        let t = Double(index) / Double(max(barCount - 1, 1))
        // A plausible spectrum shape: loud lows, falling highs, with some variation.
        let envelope = 0.34 + 0.46 * exp(-pow((t - 0.22) / 0.42, 2))
            + 0.16 * sin(t * 7.3) * (1 - t)
        let height = rect.height * CGFloat(max(0.1, min(envelope, 0.78))) * 0.72
        let barRect = CGRect(
            x: originX + CGFloat(index) * barSpacing,
            y: rect.minY + rect.height * 0.14,
            width: barWidth,
            height: height
        )
        let shade = 0.35 + 0.45 * t
        context.setFillColor(CGColor(srgbRed: 0.35 * shade, green: 0.72 * shade, blue: 0.95 * shade, alpha: 0.46))
        let barPath = CGPath(
            roundedRect: barRect,
            cornerWidth: min(barWidth / 2, dimension * 0.012),
            cornerHeight: min(barWidth / 2, dimension * 0.012),
            transform: nil
        )
        context.addPath(barPath)
        context.fillPath()
    }

    // The EQ response curve.
    let curvePath = CGMutablePath()
    let steps = max(64, size)
    let curveLeft = rect.minX + rect.width * 0.09
    let curveWidth = rect.width * 0.82
    let midY = rect.minY + rect.height * 0.48
    let amplitude = rect.height * 0.28

    for step in 0...steps {
        let t = Double(step) / Double(steps)
        let point = CGPoint(
            x: curveLeft + curveWidth * CGFloat(t),
            y: midY + amplitude * CGFloat(curveValue(t))
        )
        if step == 0 { curvePath.move(to: point) } else { curvePath.addLine(to: point) }
    }

    // Soft glow under the stroke.
    context.setStrokeColor(CGColor(srgbRed: 0.49, green: 0.98, blue: 0.85, alpha: 0.28))
    context.setLineWidth(max(1, dimension * 0.055))
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.addPath(curvePath)
    context.strokePath()

    context.setStrokeColor(CGColor(srgbRed: 0.55, green: 0.97, blue: 1.0, alpha: 1.0))
    context.setLineWidth(max(1, dimension * 0.028))
    context.addPath(curvePath)
    context.strokePath()

    // Band handles on the curve's extremes.
    if size >= 32 {
        for t in [0.18, 0.47, 0.79] {
            let center = CGPoint(
                x: curveLeft + curveWidth * CGFloat(t),
                y: midY + amplitude * CGFloat(curveValue(t))
            )
            let handleRadius = dimension * 0.042
            context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.95))
            context.fillEllipse(in: CGRect(
                x: center.x - handleRadius, y: center.y - handleRadius,
                width: handleRadius * 2, height: handleRadius * 2
            ))
            context.setFillColor(CGColor(srgbRed: 0.35, green: 0.78, blue: 0.98, alpha: 1))
            let inner = handleRadius * 0.48
            context.fillEllipse(in: CGRect(
                x: center.x - inner, y: center.y - inner,
                width: inner * 2, height: inner * 2
            ))
        }
    }

    context.restoreGState()

    // Hairline edge so the icon reads on light backgrounds.
    context.addPath(background)
    context.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.14))
    context.setLineWidth(max(1, dimension * 0.006))
    context.strokePath()

    return context.makeImage()
}

func write(_ image: CGImage, to url: URL) throws {
    let representation = NSBitmapImageRep(cgImage: image)
    representation.size = NSSize(width: image.width, height: image.height)
    guard let data = representation.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "make_icon", code: 1, userInfo: [NSLocalizedDescriptionKey: "PNG encoding failed"])
    }
    try data.write(to: url)
}

// The sizes `iconutil` expects in an iconset.
let variants: [(name: String, size: Int)] = [
    ("icon_16x16", 16),
    ("icon_16x16@2x", 32),
    ("icon_32x32", 32),
    ("icon_32x32@2x", 64),
    ("icon_128x128", 128),
    ("icon_128x128@2x", 256),
    ("icon_256x256", 256),
    ("icon_256x256@2x", 512),
    ("icon_512x512", 512),
    ("icon_512x512@2x", 1024),
]

for variant in variants {
    guard let image = drawIcon(size: variant.size) else {
        FileHandle.standardError.write("failed to render \(variant.name)\n".data(using: .utf8)!)
        exit(1)
    }
    try write(image, to: iconset.appendingPathComponent("\(variant.name).png"))
}

print("wrote \(iconset.path)")
