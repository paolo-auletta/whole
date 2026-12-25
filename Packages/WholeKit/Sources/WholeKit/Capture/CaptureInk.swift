import CoreGraphics

/// The page in gray, to tell ink from background.
struct CaptureInk {
    let pixels: [UInt8]
    let width: Int
    let height: Int
    let background: UInt8

    init?(_ image: CGImage) {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0, width <= 32_000_000 / height else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { bytes in
            guard
                let context = CGContext(
                    data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        var counts = [Int](repeating: 0, count: 256)
        for index in stride(from: 0, to: pixels.count, by: 7) { counts[Int(pixels[index])] += 1 }
        background = UInt8(counts.indices.max { counts[$0] < counts[$1] } ?? 255)
        self.pixels = pixels
        self.width = width
        self.height = height
    }

    /// The ink in `rect`, followed to the right until `reach` empty pixels: a line can be longer than the block.
    func bounds(in rect: CGRect, reach: CGFloat) -> CGRect? {
        guard var box = bounds(in: rect) else { return nil }
        while box.maxX + reach > rect.maxX,
            let more = bounds(in: CGRect(x: box.maxX, y: rect.minY, width: reach, height: rect.height))
        {
            box = box.union(more)
        }
        return box
    }

    /// The most common gray in `rect`: a table's header or every other row can have its own.
    func background(in rect: CGRect) -> UInt8 {
        let area = rect.integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard !area.isNull, area.width > 0, area.height > 0 else { return background }
        var counts = [Int](repeating: 0, count: 256)
        for y in Int(area.minY)..<Int(area.maxY) {
            for x in Int(area.minX)..<Int(area.maxX) { counts[Int(pixels[y * width + x])] += 1 }
        }
        return UInt8(counts.indices.max { counts[$0] < counts[$1] } ?? 255)
    }

    func bounds(in rect: CGRect, background: UInt8? = nil) -> CGRect? {
        let background = background ?? self.background
        let area = rect.integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard !area.isNull, area.width > 0, area.height > 0 else { return nil }
        var low = (x: Int.max, y: Int.max)
        var high = (x: -1, y: -1)
        for y in Int(area.minY)..<Int(area.maxY) {
            for x in Int(area.minX)..<Int(area.maxX)
            where abs(Int(pixels[y * width + x]) - Int(background)) > 48 {
                low = (min(low.x, x), min(low.y, y))
                high = (max(high.x, x), max(high.y, y))
            }
        }
        guard high.x >= 0 else { return nil }
        return CGRect(x: low.x, y: low.y, width: high.x - low.x + 1, height: high.y - low.y + 1)
    }
}
