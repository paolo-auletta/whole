import AppKit

// Two pixels per point. Keep the canvas transparent so it blends into Finder in both appearances.
let size = NSSize(width: 500, height: 238)
let bitmap = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
    bytesPerRow: 0, bitsPerPixel: 0)!
bitmap.size = size
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)

// The website installer's 120 × 44 dragArrow, centered between Finder's two real icons.
let context = NSGraphicsContext.current!.cgContext
context.saveGState()
context.translateBy(x: size.width / 2 - 60, y: size.height - 92 + 22)
context.scaleBy(x: 1, y: -1)
context.setStrokeColor(NSColor(srgbRed: 0x43 / 255, green: 0x8e / 255, blue: 0xe6 / 255, alpha: 1).cgColor)
context.setLineWidth(4.2)
context.setLineCap(.round)
context.setLineJoin(.round)
context.move(to: CGPoint(x: 5, y: 25))
context.addCurve(to: CGPoint(x: 108, y: 24), control1: CGPoint(x: 30, y: 9), control2: CGPoint(x: 72, y: 8))
context.move(to: CGPoint(x: 92, y: 11))
context.addQuadCurve(to: CGPoint(x: 109, y: 24.5), control: CGPoint(x: 101, y: 17))
context.addQuadCurve(to: CGPoint(x: 89, y: 33), control: CGPoint(x: 98, y: 27))
context.strokePath()
context.restoreGState()

let title = "Drag Whole to Applications" as NSString
let font = NSFont.systemFont(ofSize: 16, weight: .medium)
let attributes: [NSAttributedString.Key: Any] = [
    .font: NSFont(descriptor: font.fontDescriptor.withDesign(.rounded)!, size: 16)!,
    .foregroundColor: NSColor(white: 0.48, alpha: 1),
]
title.draw(
    at: NSPoint(x: (size.width - title.size(withAttributes: attributes).width) / 2, y: 26), withAttributes: attributes)
NSGraphicsContext.restoreGraphicsState()
try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
