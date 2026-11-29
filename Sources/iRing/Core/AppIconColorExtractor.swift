import AppKit
import CoreGraphics
import Foundation

public struct RGBColorComponents: Equatable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }
}

public struct AdaptiveColorPair: Equatable, Sendable {
    public var primary: RGBColorComponents
    public var secondary: RGBColorComponents

    public init(primary: RGBColorComponents, secondary: RGBColorComponents) {
        self.primary = primary
        self.secondary = secondary
    }

    public static let neutralSlate = AdaptiveColorPair(
        primary: RGBColorComponents(red: 0.42, green: 0.44, blue: 0.48),
        secondary: RGBColorComponents(red: 0.28, green: 0.30, blue: 0.34)
    )
}

/// Extracts a vivid, balanced primary/secondary color pair from an app icon, with thread-safe caching.
public final class AppIconColorExtractor: @unchecked Sendable {
    public static let shared = AppIconColorExtractor()

    private let lock = NSLock()
    private var cache: [String: AdaptiveColorPair] = [:]

    public init() {}

    public func palette(for icon: NSImage, cacheKey: String? = nil) -> AdaptiveColorPair {
        if let key = cacheKey, !key.isEmpty {
            lock.lock()
            let cached = cache[key]
            lock.unlock()
            if let cached {
                return cached
            }
            let extracted = Self.extractPalette(from: icon)
            lock.lock()
            cache[key] = extracted
            lock.unlock()
            return extracted
        }
        return Self.extractPalette(from: icon)
    }

    public func clearCache() {
        lock.lock()
        cache.removeAll()
        lock.unlock()
    }

    public static func extractPalette(from image: NSImage) -> AdaptiveColorPair {
        let side = 32
        let bytesPerPixel = 4
        let bytesPerRow = side * bytesPerPixel
        var pixels = [UInt8](repeating: 0, count: side * side * bytesPerPixel)

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: &pixels,
                  width: side,
                  height: side,
                  bitsPerComponent: 8,
                  bytesPerRow: bytesPerRow,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else {
            return .neutralSlate
        }

        ctx.interpolationQuality = .medium
        let targetRect = CGRect(x: 0, y: 0, width: side, height: side)
        var proposedRect = NSRect(origin: .zero, size: NSSize(width: side, height: side))
        if let cgImage = image.cgImage(forProposedRect: &proposedRect, context: nil, hints: nil) {
            ctx.draw(cgImage, in: targetRect)
        } else {
            NSGraphicsContext.saveGraphicsState()
            let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
            NSGraphicsContext.current = nsCtx
            image.draw(
                in: NSRect(origin: .zero, size: NSSize(width: side, height: side)),
                from: .zero,
                operation: .sourceOver,
                fraction: 1.0
            )
            NSGraphicsContext.restoreGraphicsState()
        }

        let binCount = 24
        var binWeight = [Double](repeating: 0, count: binCount)
        var binSin = [Double](repeating: 0, count: binCount)
        var binCos = [Double](repeating: 0, count: binCount)
        var binSat = [Double](repeating: 0, count: binCount)
        var binBri = [Double](repeating: 0, count: binCount)

        var opaqueCount = 0
        var totalChromaticWeight = 0.0

        for idx in 0..<(side * side) {
            let offset = idx * bytesPerPixel
            let alpha = Double(pixels[offset + 3]) / 255.0
            guard alpha >= 0.35 else { continue }
            opaqueCount += 1

            let r = min(1.0, (Double(pixels[offset]) / 255.0) / alpha)
            let g = min(1.0, (Double(pixels[offset + 1]) / 255.0) / alpha)
            let b = min(1.0, (Double(pixels[offset + 2]) / 255.0) / alpha)

            let (hue, sat, bri) = rgbToHSB(r: r, g: g, b: b)
            guard sat >= 0.18 && bri >= 0.12 && !(sat < 0.24 && bri > 0.92) else {
                continue
            }

            let nearWhitePenalty = bri > 0.92 ? max(0.2, 1.0 - (bri - 0.92) * 8.0) : 1.0
            let weight = alpha * pow(sat, 1.35) * (0.35 + 0.65 * bri) * nearWhitePenalty

            let bin = min(binCount - 1, max(0, Int(hue * Double(binCount))))
            let angle = hue * 2.0 * Double.pi
            binWeight[bin] += weight
            binSin[bin] += sin(angle) * weight
            binCos[bin] += cos(angle) * weight
            binSat[bin] += sat * weight
            binBri[bin] += bri * weight
            totalChromaticWeight += weight
        }

        guard opaqueCount > 0, totalChromaticWeight >= max(1.5, Double(opaqueCount) * 0.012) else {
            return .neutralSlate
        }

        var bestBin = 0
        var bestSmoothScore = -1.0
        for bin in 0..<binCount {
            let prev = (bin - 1 + binCount) % binCount
            let next = (bin + 1) % binCount
            let smooth = 0.5 * binWeight[prev] + binWeight[bin] + 0.5 * binWeight[next]
            if smooth > bestSmoothScore {
                bestSmoothScore = smooth
                bestBin = bin
            }
        }

        let clusterBins = [
            (bestBin - 1 + binCount) % binCount,
            bestBin,
            (bestBin + 1) % binCount
        ]
        var clusterWeight = 0.0
        var clusterSin = 0.0
        var clusterCos = 0.0
        var clusterSat = 0.0
        var clusterBri = 0.0
        for b in clusterBins {
            clusterWeight += binWeight[b]
            clusterSin += binSin[b]
            clusterCos += binCos[b]
            clusterSat += binSat[b]
            clusterBri += binBri[b]
        }

        guard clusterWeight > 0 else {
            return .neutralSlate
        }

        var meanAngle = atan2(clusterSin, clusterCos)
        if meanAngle < 0 {
            meanAngle += 2.0 * Double.pi
        }
        let finalHue = meanAngle / (2.0 * Double.pi)
        let avgSat = clusterSat / clusterWeight
        let avgBri = clusterBri / clusterWeight

        let primarySat = min(0.95, max(0.56, avgSat * 1.04))
        let maxBri = (finalHue >= 0.11 && finalHue <= 0.24) ? 0.84 : 0.92
        let primaryBri = min(maxBri, max(0.52, avgBri))

        let secondarySat = min(1.0, primarySat * 1.06)
        let secondaryBri = max(0.22, primaryBri * 0.68)

        return AdaptiveColorPair(
            primary: hsbToRGB(h: finalHue, s: primarySat, b: primaryBri),
            secondary: hsbToRGB(h: finalHue, s: secondarySat, b: secondaryBri)
        )
    }

    private static func rgbToHSB(r: Double, g: Double, b: Double) -> (h: Double, s: Double, b: Double) {
        let maxVal = max(r, max(g, b))
        let minVal = min(r, min(g, b))
        let delta = maxVal - minVal

        let brightness = maxVal
        let saturation = maxVal > 0 ? (delta / maxVal) : 0

        var hue = 0.0
        if delta > 1e-6 {
            if maxVal == r {
                hue = ((g - b) / delta).truncatingRemainder(dividingBy: 6.0)
            } else if maxVal == g {
                hue = ((b - r) / delta) + 2.0
            } else {
                hue = ((r - g) / delta) + 4.0
            }
            hue /= 6.0
            if hue < 0 {
                hue += 1.0
            }
        }
        return (hue, saturation, brightness)
    }

    private static func hsbToRGB(h: Double, s: Double, b: Double) -> RGBColorComponents {
        let wrappedH = ((h.truncatingRemainder(dividingBy: 1.0)) + 1.0).truncatingRemainder(dividingBy: 1.0)
        let c = b * s
        let sector = wrappedH * 6.0
        let x = c * (1.0 - abs(sector.truncatingRemainder(dividingBy: 2.0) - 1.0))
        let m = b - c

        let (rp, gp, bp): (Double, Double, Double)
        switch sector {
        case 0..<1: (rp, gp, bp) = (c, x, 0)
        case 1..<2: (rp, gp, bp) = (x, c, 0)
        case 2..<3: (rp, gp, bp) = (0, c, x)
        case 3..<4: (rp, gp, bp) = (0, x, c)
        case 4..<5: (rp, gp, bp) = (x, 0, c)
        default: (rp, gp, bp) = (c, 0, x)
        }
        return RGBColorComponents(red: rp + m, green: gp + m, blue: bp + m)
    }
}
