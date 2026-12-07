import SwiftUI

/// A SHA-256 drawn as a row of bars: each nibble sets a bar's width and gap. Two people
/// comparing a file can match the pattern at a glance before reading the hex. Same hash,
/// same bars, on every device.
struct HashBars: View {
    let hex: String
    var height: CGFloat = 18
    var color: Color = Theme.primary

    var body: some View {
        Canvas { context, size in
            let nibbles = hex.compactMap { $0.hexDigitValue }
            guard !nibbles.isEmpty else { return }
            // Pairs of nibbles: bar width (1…4 units) then gap (1…2 units).
            var units: [(bar: CGFloat, gap: CGFloat)] = []
            for i in stride(from: 0, to: nibbles.count - 1, by: 2) {
                units.append((CGFloat(nibbles[i] % 4 + 1), CGFloat(nibbles[i + 1] % 2 + 1)))
            }
            let total = units.reduce(0) { $0 + $1.bar + $1.gap }
            let scale = size.width / total
            var x: CGFloat = 0
            for unit in units {
                context.fill(Path(CGRect(x: x, y: 0, width: unit.bar * scale, height: size.height)), with: .color(color))
                x += (unit.bar + unit.gap) * scale
            }
        }
        .frame(height: height)
        .accessibilityLabel("Hash pattern")
        .accessibilityValue(hex.prefix(16))
    }
}
