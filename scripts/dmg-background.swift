import AppKit

// Two pixels per point. Finder draws the real app and Applications icons and their labels.
let image = NSImage(size: NSSize(width: 560, height: 280))
let bitmap = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: 1120, pixelsHigh: 560,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
    bytesPerRow: 0, bitsPerPixel: 0)!
bitmap.size = image.size
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
NSColor(white: 0.51, alpha: 0.08).setFill()
NSRect(origin: .zero, size: image.size).fill()
let ink = NSColor(white: 0.51, alpha: 1)
let title = "Drag Whole to Applications" as NSString
let font = NSFont.systemFont(ofSize: 19, weight: .semibold)
let attributes: [NSAttributedString.Key: Any] = [
    .font: NSFont(descriptor: font.fontDescriptor.withDesign(.rounded)!, size: 19)!, .foregroundColor: ink,
]
title.draw(at: NSPoint(x: (560 - title.size(withAttributes: attributes).width) / 2, y: 222), withAttributes: attributes)
let arrow = NSBezierPath()
arrow.lineWidth = 4
arrow.lineCapStyle = .round
arrow.lineJoinStyle = .round
arrow.move(to: NSPoint(x: 251, y: 145))
arrow.line(to: NSPoint(x: 309, y: 145))
arrow.move(to: NSPoint(x: 296, y: 158))
arrow.line(to: NSPoint(x: 309, y: 145))
arrow.line(to: NSPoint(x: 296, y: 132))
ink.setStroke()
arrow.stroke()
NSGraphicsContext.restoreGraphicsState()
try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
