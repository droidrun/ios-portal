import CoreGraphics
import Foundation
import ImageIO

/// Turns a screenshot file into the BGRA picture the session sends.
enum ScreenPicture {
    /// Decodes `image` scaled so its short edge is `shortEdge`. Nil when it isn't an image.
    static func decode(_ image: Data, shortEdge: Int, captureNs: Int64) -> RunnerClient.Frame? {
        guard let source = CGImageSourceCreateWithData(image as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let fullW = properties[kCGImagePropertyPixelWidth] as? Int, let fullH = properties[kCGImagePropertyPixelHeight] as? Int,
              fullW > 0, fullH > 0 else { return nil }
        let scale = min(1, Double(shortEdge) / Double(min(fullW, fullH)))
        let w = max(2, Int((Double(fullW) * scale).rounded())), h = max(2, Int((Double(fullH) * scale).rounded()))
        // Decoding straight to the small size is much cheaper than decoding whole and scaling.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: max(w, h),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let small = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        var pixels = Data(count: w * h * 4)
        let drawn = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { return false }
            context.interpolationQuality = .medium
            context.draw(small, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return drawn ? RunnerClient.Frame(pixels: pixels, width: w, height: h, stride: w * 4, captureNs: captureNs) : nil
    }
}
