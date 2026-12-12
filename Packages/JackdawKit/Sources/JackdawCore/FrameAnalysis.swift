import CoreGraphics
import Foundation

/// What the viewfinder overlays read from a frame's brightness (luma) plane: a histogram
/// with clipping, and focus peaking. Both sample the frame sparsely, so they cost little
/// enough to run several times a second beside the camera.
public enum FrameAnalysis {
    public struct Histogram: Equatable, Sendable {
        /// Share of sampled pixels in each of `bins` brightness bins, darkest first; sums to 1.
        public var bins: [Float]
        /// Share of sampled pixels at full white (crushed highlights) and full black.
        public var clippedHighlights: Float
        public var clippedShadows: Float

        public init(bins: [Float], clippedHighlights: Float, clippedShadows: Float) {
            self.bins = bins
            self.clippedHighlights = clippedHighlights
            self.clippedShadows = clippedShadows
        }

        public static let empty = Histogram(bins: [], clippedHighlights: 0, clippedShadows: 0)
    }

    /// A histogram of an 8-bit luma plane, sampling every `step`th pixel in both directions.
    public static func histogram(luma: UnsafeRawBufferPointer, width: Int, height: Int, rowBytes: Int,
                                 bins: Int = 64, step: Int = 4) -> Histogram {
        guard width > 0, height > 0, bins > 0, step > 0, rowBytes >= width, luma.count >= rowBytes * (height - 1) + width
        else { return .empty }
        var counts = [Int](repeating: 0, count: bins)
        var white = 0, black = 0, total = 0
        for y in stride(from: 0, to: height, by: step) {
            let row = y * rowBytes
            for x in stride(from: 0, to: width, by: step) {
                let v = Int(luma[row + x])
                counts[v * bins / 256] += 1
                if v >= 250 { white += 1 } else if v <= 5 { black += 1 }
                total += 1
            }
        }
        let n = Float(max(total, 1))
        return Histogram(bins: counts.map { Float($0) / n }, clippedHighlights: Float(white) / n, clippedShadows: Float(black) / n)
    }

    /// Where a frame of `frameWidth` × `frameHeight` shows in a viewfinder of `width` ×
    /// `height`, so overlays drawn from the frame (peaking, zebras) land on the picture. The
    /// viewfinder shows the frame whole (letterboxed, as the Camera app does), so it fits.
    public static func shown(frameWidth: Double, frameHeight: Double, in width: Double, _ height: Double) -> CGRect {
        guard frameWidth > 0, frameHeight > 0, width > 0, height > 0 else { return .zero }
        let scale = min(width / frameWidth, height / frameHeight)
        let size = CGSize(width: frameWidth * scale, height: frameHeight * scale)
        return CGRect(x: (width - size.width) / 2, y: (height - size.height) / 2, width: size.width, height: size.height)
    }

    /// The point to magnify the viewfinder of `size` about, `scale` times, for a loupe on
    /// `point`: the point itself, moved only as far as keeps the magnified `picture` covering
    /// the whole view, so the band around a letterboxed picture never shows in the loupe.
    public static func loupeAnchor(_ point: CGPoint, picture: CGRect, in size: CGSize, scale: Double) -> CGPoint {
        guard scale > 1, !picture.isEmpty else { return point }
        // Magnified about `a`, an edge at `e` lands at a + scale (e - a).
        func axis(_ value: Double, low: Double, high: Double, length: Double) -> Double {
            let least = scale * low / (scale - 1), most = (scale * high - length) / (scale - 1)
            return least <= most ? min(max(value, least), most) : (low + high) / 2
        }
        return CGPoint(x: axis(point.x, low: picture.minX, high: picture.maxX, length: size.width),
                       y: axis(point.y, low: picture.minY, high: picture.maxY, length: size.height))
    }

    /// Focus peaking: a `columns` × `rows` grid of the frame where 255 marks a cell whose
    /// sharpest edge is above `threshold` (difference between neighbouring pixels, 0…255),
    /// and 0 the rest. In-focus detail has hard edges; out-of-focus detail doesn't.
    public static func peaking(luma: UnsafeRawBufferPointer, width: Int, height: Int, rowBytes: Int,
                               columns: Int, rows: Int, threshold: Int = 40) -> [UInt8] {
        guard width > 2, height > 2, columns > 0, rows > 0, rowBytes >= width,
              luma.count >= rowBytes * (height - 1) + width else { return [] }
        var mask = [UInt8](repeating: 0, count: columns * rows)
        let cellW = max(1, width / columns), cellH = max(1, height / rows)
        // A few sample lines per cell, both ways, so thin edges in any direction are seen.
        let samples = 3
        for r in 0..<rows {
            for c in 0..<columns {
                let x0 = c * cellW, y0 = r * cellH
                var peak = 0
                outer: for s in 0..<samples {
                    let y = min(height - 2, y0 + (s * 2 + 1) * cellH / (samples * 2))
                    let x = min(width - 2, x0 + (s * 2 + 1) * cellW / (samples * 2))
                    // Along a row of the cell.
                    var px = x0
                    while px < min(width - 1, x0 + cellW) {
                        let d = abs(Int(luma[y * rowBytes + px + 1]) - Int(luma[y * rowBytes + px]))
                        if d > peak { peak = d; if peak > threshold { break outer } }
                        px += 1
                    }
                    // Down a column of the cell.
                    var py = y0
                    while py < min(height - 1, y0 + cellH) {
                        let d = abs(Int(luma[(py + 1) * rowBytes + x]) - Int(luma[py * rowBytes + x]))
                        if d > peak { peak = d; if peak > threshold { break outer } }
                        py += 1
                    }
                }
                if peak > threshold { mask[r * columns + c] = 255 }
            }
        }
        return mask
    }

    /// Zebras: a `columns` × `rows` grid of the frame where 255 marks a cell in which at least
    /// `share` of the sampled pixels are at or above `threshold` (full-range luma, 0…255):
    /// highlights about to clip to white. 0 the rest.
    public static func zebra(luma: UnsafeRawBufferPointer, width: Int, height: Int, rowBytes: Int,
                             columns: Int, rows: Int, threshold: UInt8 = 245, share: Double = 0.3) -> [UInt8] {
        guard width > 0, height > 0, columns > 0, rows > 0, rowBytes >= width,
              luma.count >= rowBytes * (height - 1) + width else { return [] }
        var mask = [UInt8](repeating: 0, count: columns * rows)
        let cellW = max(1, width / columns), cellH = max(1, height / rows)
        // A 4 × 4 lattice of samples in each cell.
        let samples = 4
        let needed = Int((Double(samples * samples) * share).rounded(.up))
        for r in 0..<rows {
            for c in 0..<columns {
                var bright = 0
                for sy in 0..<samples {
                    let y = min(height - 1, r * cellH + (sy * 2 + 1) * cellH / (samples * 2))
                    for sx in 0..<samples {
                        let x = min(width - 1, c * cellW + (sx * 2 + 1) * cellW / (samples * 2))
                        if luma[y * rowBytes + x] >= threshold { bright += 1 }
                    }
                }
                if bright >= needed { mask[r * columns + c] = 255 }
            }
        }
        return mask
    }
}
