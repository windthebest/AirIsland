import AppKit
import SwiftUI

/// Extracts a vibrant Apple Music-style accent color from album artwork for waveform & ambient glow tinting.
enum ArtworkColorExtractor {
    static let defaultAccent = Color(red: 0.98, green: 0.34, blue: 0.52)

    static func dominantAccent(from image: NSImage?) -> Color {
        guard let image,
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return defaultAccent
        }

        let size = 12
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return defaultAccent
        }

        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))

        var bestScore: Double = -1
        var bestR: Double = 0.98
        var bestG: Double = 0.34
        var bestB: Double = 0.52

        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = Double(pixels[i]) / 255.0
            let g = Double(pixels[i + 1]) / 255.0
            let b = Double(pixels[i + 2]) / 255.0
            let a = Double(pixels[i + 3]) / 255.0
            guard a > 0.5 else { continue }

            let maxC = max(r, max(g, b))
            let minC = min(r, min(g, b))
            let sat = maxC > 0 ? (maxC - minC) / maxC : 0
            let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b

            // Prefer saturated, luminous colors that read crisply on pure OLED black
            let score = sat * 2.2 + (lum > 0.25 && lum < 0.88 ? 0.8 : 0.1)
            if score > bestScore {
                bestScore = score
                bestR = r
                bestG = g
                bestB = b
            }
        }

        // Lift brightness slightly if the dominant art color is dark so waveforms pop on pure black
        let ns = NSColor(srgbRed: bestR, green: bestG, blue: bestB, alpha: 1.0)
        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, alpha: CGFloat = 0
        ns.getHue(&h, saturation: &s, brightness: &v, alpha: &alpha)
        let lifted = NSColor(
            hue: h,
            saturation: min(1.0, max(s, 0.45)),
            brightness: min(1.0, max(v, 0.78)),
            alpha: 1.0
        )
        return Color(nsColor: lifted)
    }
}
