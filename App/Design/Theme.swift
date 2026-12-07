import SwiftUI

/// Jackdaw's visual system. Near-black ground, graphite cards with hairline edges,
/// grey keys over white values, mono for anything a person might compare or cite, and a
/// dot-matrix face for clocks and counters. Colour is reserved for state: red is live,
/// green is intact, amber needs attention. The primary action is a white pill.
enum Theme {
    static let ground = Color(red: 0.039, green: 0.039, blue: 0.043)        // #0A0A0B
    static let surface = Color(red: 0.078, green: 0.078, blue: 0.086)       // #141416
    static let raised = Color(red: 0.110, green: 0.110, blue: 0.122)        // #1C1C1F
    static let hairline = Color.white.opacity(0.08)
    static let primary = Color(red: 0.949, green: 0.949, blue: 0.953)       // #F2F2F3
    static let secondary = Color(red: 0.604, green: 0.604, blue: 0.627)     // #9A9AA0
    static let tertiary = Color(red: 0.361, green: 0.361, blue: 0.388)      // #5C5C63
    static let live = Color(red: 1.0, green: 0.271, blue: 0.227)            // #FF453A
    static let intact = Color(red: 0.204, green: 0.780, blue: 0.349)        // #34C759
    static let attention = Color(red: 1.0, green: 0.690, blue: 0.125)       // #FFB020

    static let cardRadius: CGFloat = 18

    /// Dot-matrix display face for clocks and counters (Doto, SIL OFL; App/Fonts).
    /// Dot-matrix digits for a time or counter. Doto draws its colon as a cross, so the
    /// colons are drawn as two dots sized to match the font's own dot pitch.
    static func dotText(_ value: String, size: CGFloat) -> DotClock {
        DotClock(value: value, size: size)
    }

    /// 24-hour "HH:mm:ss", independent of locale separators, for clock faces.
    static func clockTime(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute, .second], from: date)
        return String(format: "%02d:%02d:%02d", c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
    }

    static func dots(_ size: CGFloat, weight: Font.Weight = .medium) -> Font {
        // Doto is a variable font: address the family and let the weight axis do the rest
        // (its named instances are not registered under their own PostScript names).
        .custom("Doto", size: size, relativeTo: .largeTitle).weight(weight)
    }

    static func mono(_ style: Font.TextStyle = .caption, weight: Font.Weight = .medium) -> Font {
        .system(style, design: .monospaced).weight(weight)
    }
}

/// A graphite card with a hairline edge.
struct Card<Content: View>: View {
    var padding: CGFloat = 16
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).stroke(Theme.hairline))
    }
}

/// Rows of grey keys and white values in an inset group, as on a boarding pass.
struct FactTable: View {
    let rows: [(String, String)]
    var monoValues = false

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(row.0).foregroundStyle(Theme.secondary)
                    Spacer(minLength: 8)
                    Text(row.1)
                        .font(monoValues ? Theme.mono(.subheadline) : .subheadline)
                        .foregroundStyle(Theme.primary)
                        .multilineTextAlignment(.trailing)
                        .textSelection(.enabled)
                }
                .font(.subheadline)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                if index < rows.count - 1 { Rectangle().fill(Theme.hairline).frame(height: 1) }
            }
        }
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// The primary action: a white pill with black text.
struct PillButtonStyle: ButtonStyle {
    var prominent = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(prominent ? Color.black : Theme.primary)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(prominent ? Theme.primary : Theme.raised, in: Capsule())
            .overlay(Capsule().stroke(prominent ? .clear : Theme.hairline))
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

/// Small uppercase mono label, used above values and on the capture HUD.
struct Eyebrow: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 11, weight: .semibold, design: .monospaced))
            .tracking(0.6)
            .foregroundStyle(Theme.secondary)
    }
}

struct DotClock: View {
    let value: String
    let size: CGFloat
    /// The digits grow with Dynamic Type (the font is relative to .largeTitle); the drawn
    /// colons grow with them.
    @ScaledMetric(relativeTo: .largeTitle) private var scale: CGFloat = 1

    var body: some View {
        HStack(alignment: .center, spacing: size * 0.06 * scale) {
            ForEach(Array(value.split(separator: ":", omittingEmptySubsequences: false).enumerated()), id: \.offset) { index, part in
                if index > 0 { colon }
                Text(String(part)).font(Theme.dots(size)).lineLimit(1)
            }
        }
        // A clock never wraps inside itself.
        .fixedSize()
        .accessibilityElement()
        .accessibilityLabel(value)
    }

    /// Two dots, one cell apart, centred on the digits' x-height band.
    private var colon: some View {
        let dot = size * 0.075 * scale
        return VStack(spacing: dot * 1.6) {
            Rectangle().frame(width: dot, height: dot)
            Rectangle().frame(width: dot, height: dot)
        }
        .padding(.horizontal, dot * 0.3)
        .offset(y: size * 0.04 * scale)
    }
}
