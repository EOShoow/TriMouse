// generate-icon.swift — TriMouse application icon, drawn from scratch with CoreGraphics.
//
// Usage:
//     swift scripts/generate-icon.swift Resources/AppIcon
//
// Outputs:
//     Resources/AppIcon.icns
//     Resources/AppIcon-preview.png (512x512 preview)

import AppKit
import CoreGraphics
import Foundation

// MARK: - Palette (Tri family: Cobalt-Indigo body + Warm Coral scroll accent)

let deepIndigo = CGColor(srgbRed: 0.082, green: 0.125, blue: 0.255, alpha: 1.0)
let midCobalt  = CGColor(srgbRed: 0.118, green: 0.345, blue: 0.720, alpha: 1.0)
let brightBlue = CGColor(srgbRed: 0.185, green: 0.560, blue: 0.960, alpha: 1.0)

let mouseTop   = CGColor(srgbRed: 0.985, green: 0.992, blue: 1.000, alpha: 1.0)
let mouseBot   = CGColor(srgbRed: 0.875, green: 0.915, blue: 0.975, alpha: 1.0)
let dividerCol = CGColor(srgbRed: 0.118, green: 0.245, blue: 0.510, alpha: 0.34)
let sideBtnCol = CGColor(srgbRed: 1.000, green: 0.560, blue: 0.390, alpha: 0.95)
let coralTop   = CGColor(srgbRed: 1.000, green: 0.485, blue: 0.355, alpha: 1.0)
let coralBot   = CGColor(srgbRed: 0.945, green: 0.295, blue: 0.265, alpha: 1.0)
let triDotMain = CGColor(srgbRed: 0.130, green: 0.330, blue: 0.700, alpha: 0.82)
let triDotSide = CGColor(srgbRed: 0.130, green: 0.330, blue: 0.700, alpha: 0.42)

func drawIcon(size: CGFloat) -> CGImage? {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    guard let ctx = CGContext(
        data: nil,
        width: Int(size),
        height: Int(size),
        bitsPerComponent: 8,
        bytesPerRow: Int(size) * 4,
        space: cs,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    ) else { return nil }

    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    // 1. macOS squircle background (10% inset, 22.5% corner radius)
    let inset = size * 0.10
    let body = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let cr = body.width * 0.225
    let bodyPath = CGPath(roundedRect: body, cornerWidth: cr, cornerHeight: cr, transform: nil)

    // Subtle drop shadow under squircle (skipped at tiny sizes)
    if size >= 64 {
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -size * 0.014),
            blur: size * 0.028,
            color: CGColor(srgbRed: 0.02, green: 0.05, blue: 0.14, alpha: 0.38)
        )
        ctx.addPath(bodyPath)
        ctx.setFillColor(deepIndigo)
        ctx.fillPath()
        ctx.restoreGState()
    }

    // Background gradient fill
    ctx.saveGState()
    ctx.addPath(bodyPath)
    ctx.clip()
    if let grad = CGGradient(
        colorsSpace: cs,
        colors: [deepIndigo, midCobalt, brightBlue] as CFArray,
        locations: [0.0, 0.55, 1.0]
    ) {
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: body.midX, y: body.maxY),
            end: CGPoint(x: body.midX, y: body.minY),
            options: []
        )
    }

    // Soft radial glow behind the mouse
    if let glow = CGGradient(
        colorsSpace: cs,
        colors: [
            CGColor(srgbRed: 0.45, green: 0.78, blue: 1.0, alpha: 0.28),
            CGColor(srgbRed: 0.45, green: 0.78, blue: 1.0, alpha: 0.0)
        ] as CFArray,
        locations: [0.0, 1.0]
    ) {
        ctx.drawRadialGradient(
            glow,
            startCenter: CGPoint(x: body.midX, y: body.midY + body.height * 0.06),
            startRadius: 0,
            endCenter: CGPoint(x: body.midX, y: body.midY + body.height * 0.06),
            endRadius: body.width * 0.52,
            options: []
        )
    }

    // Subtle inner top specular rim
    if size >= 64 {
        let rim = body.insetBy(dx: size * 0.006, dy: size * 0.006)
        let rimPath = CGPath(roundedRect: rim, cornerWidth: cr - size * 0.004, cornerHeight: cr - size * 0.004, transform: nil)
        ctx.addPath(rimPath)
        ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.20))
        ctx.setLineWidth(max(1.0, size * 0.008))
        ctx.strokePath()
    }
    ctx.restoreGState()

    // 2. Side button accents (left flank of mouse — signature of TriMouse side buttons 3 & 4)
    let mouseW = body.width * 0.45
    let mouseH = body.height * 0.64
    let mouseRect = CGRect(
        x: body.midX - mouseW / 2,
        y: body.midY - mouseH / 2,
        width: mouseW,
        height: mouseH
    )
    let mouseRadius = mouseW * 0.48
    let mousePath = CGPath(roundedRect: mouseRect, cornerWidth: mouseRadius, cornerHeight: mouseRadius, transform: nil)

    if size >= 32 {
        let btnW = max(2.0, body.width * 0.042)
        let btnH = body.height * 0.095
        let btnX = mouseRect.minX - btnW * 0.58
        let btn1 = CGRect(x: btnX, y: mouseRect.midY + body.height * 0.025, width: btnW, height: btnH)
        let btn2 = CGRect(x: btnX, y: mouseRect.midY - body.height * 0.025 - btnH, width: btnW, height: btnH)
        ctx.saveGState()
        ctx.setFillColor(sideBtnCol)
        ctx.addPath(CGPath(roundedRect: btn1, cornerWidth: btnW * 0.5, cornerHeight: btnW * 0.5, transform: nil))
        ctx.addPath(CGPath(roundedRect: btn2, cornerWidth: btnW * 0.5, cornerHeight: btnW * 0.5, transform: nil))
        ctx.fillPath()
        ctx.restoreGState()
    }

    // 3. Mouse body with soft elevation shadow
    if size >= 32 {
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -size * 0.018),
            blur: size * 0.042,
            color: CGColor(srgbRed: 0.02, green: 0.07, blue: 0.20, alpha: 0.42)
        )
        ctx.addPath(mousePath)
        ctx.setFillColor(mouseTop)
        ctx.fillPath()
        ctx.restoreGState()
    }

    ctx.saveGState()
    ctx.addPath(mousePath)
    ctx.clip()
    if let mGrad = CGGradient(
        colorsSpace: cs,
        colors: [mouseTop, mouseBot] as CFArray,
        locations: [0.0, 1.0]
    ) {
        ctx.drawLinearGradient(
            mGrad,
            start: CGPoint(x: mouseRect.midX, y: mouseRect.maxY),
            end: CGPoint(x: mouseRect.midX, y: mouseRect.minY),
            options: []
        )
    }

    // Subtle horizontal seam & center top split line (L/R mouse buttons)
    let seamY = mouseRect.minY + mouseRect.height * 0.58
    let strokeW = max(1.0, size * 0.012)
    ctx.setStrokeColor(dividerCol)
    ctx.setLineWidth(strokeW)

    // Horizontal arc / line separating upper buttons from palm rest
    ctx.beginPath()
    ctx.move(to: CGPoint(x: mouseRect.minX, y: seamY))
    ctx.addQuadCurve(
        to: CGPoint(x: mouseRect.maxX, y: seamY),
        control: CGPoint(x: mouseRect.midX, y: seamY - mouseRect.height * 0.04)
    )
    ctx.strokePath()

    // Vertical split between left and right button
    ctx.beginPath()
    ctx.move(to: CGPoint(x: mouseRect.midX, y: mouseRect.maxY))
    ctx.addLine(to: CGPoint(x: mouseRect.midX, y: seamY - mouseRect.height * 0.018))
    ctx.strokePath()
    ctx.restoreGState()

    // 4. Vibrant coral scroll wheel pill
    let wheelW = max(2.2, mouseW * 0.21)
    let wheelH = mouseH * 0.22
    let wheelRect = CGRect(
        x: mouseRect.midX - wheelW / 2,
        y: seamY + (mouseRect.maxY - seamY - wheelH) * 0.46,
        width: wheelW,
        height: wheelH
    )
    let wheelPath = CGPath(roundedRect: wheelRect, cornerWidth: wheelW / 2, cornerHeight: wheelW / 2, transform: nil)

    ctx.saveGState()
    if size >= 64 {
        ctx.setShadow(
            offset: CGSize(width: 0, height: -size * 0.005),
            blur: size * 0.016,
            color: CGColor(srgbRed: 0.90, green: 0.25, blue: 0.18, alpha: 0.35)
        )
    }
    ctx.addPath(wheelPath)
    ctx.setFillColor(coralTop)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(wheelPath)
    ctx.clip()
    if let wGrad = CGGradient(
        colorsSpace: cs,
        colors: [coralTop, coralBot] as CFArray,
        locations: [0.0, 1.0]
    ) {
        ctx.drawLinearGradient(
            wGrad,
            start: CGPoint(x: wheelRect.midX, y: wheelRect.maxY),
            end: CGPoint(x: wheelRect.midX, y: wheelRect.minY),
            options: []
        )
    }
    ctx.restoreGState()

    // 5. Three subtle "Tri" dots on the palm rest (echoing TriCap / TriNote family)
    if size >= 48 {
        let dotR = max(1.6, mouseW * 0.056)
        let dotSpacing = mouseW * 0.20
        let dotY = mouseRect.minY + mouseRect.height * 0.24
        let centers = [
            (mouseRect.midX - dotSpacing, triDotSide),
            (mouseRect.midX,              triDotMain),
            (mouseRect.midX + dotSpacing, triDotSide),
        ]
        for (cx, col) in centers {
            ctx.setFillColor(col)
            ctx.fillEllipse(in: CGRect(x: cx - dotR, y: dotY - dotR, width: dotR * 2, height: dotR * 2))
        }
    }

    return ctx.makeImage()
}

func savePNG(_ image: CGImage, to url: URL) throws {
    let rep = NSBitmapImageRep(cgImage: image)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "TriMouseIcon", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
    }
    try data.write(to: url)
}

let args = CommandLine.arguments
let outBase = args.count > 1 ? args[1] : "Resources/AppIcon"
let baseURL = URL(fileURLWithPath: outBase)
let parentDir = baseURL.deletingLastPathComponent()
let iconsetURL = URL(fileURLWithPath: outBase + ".iconset")
let icnsURL = URL(fileURLWithPath: outBase + ".icns")
let previewURL = URL(fileURLWithPath: outBase + "-preview.png")

try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
try? FileManager.default.removeItem(at: iconsetURL)
try FileManager.default.createDirectory(at: iconsetURL, withIntermediateDirectories: true)

let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

for (name, px) in specs {
    guard let img = drawIcon(size: CGFloat(px)) else {
        fputs("Failed to render \(name)\n", stderr)
        exit(1)
    }
    try savePNG(img, to: iconsetURL.appendingPathComponent(name))
    if name == "icon_512x512.png" {
        try savePNG(img, to: previewURL)
    }
}

let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", iconsetURL.path, "-o", icnsURL.path]
try proc.run()
proc.waitUntilExit()
guard proc.terminationStatus == 0 else {
    fputs("iconutil failed with status \(proc.terminationStatus)\n", stderr)
    exit(proc.terminationStatus)
}

try? FileManager.default.removeItem(at: iconsetURL)
print("Generated \(icnsURL.path) and \(previewURL.path)")
