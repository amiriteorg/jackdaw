import SwiftUI
import UIKit

/// Jackdaw's visual system, taken from the icon: a frosted-glass jackdaw on black.
///
/// Night-black ground. Content sits on steel-glass panes lit at the top edge; controls that
/// float over the viewfinder or a photo are real glass (Liquid Glass on iOS 26, the system's
/// thin material before). Frost-white values over steel keys, mono for anything a person
/// might compare or cite, and a dot-matrix face for clocks and counters, the halftone dots
/// inside the icon's glass. Colour is reserved for state: red is live, green is intact,
/// amber needs attention. The main action is a pale glass pill; the shutter is the icon's
/// pale ringed eye.
enum Theme {
    static let ground = Color(red: 0.020, green: 0.024, blue: 0.031)        // #050608
    /// Solid steel, for rows and backings that can't take the pane's light.
    static let surface = Color(red: 0.094, green: 0.110, blue: 0.133)       // #181C22
    static let raised = Color(red: 0.125, green: 0.145, blue: 0.176)        // #20252D
    static let hairline = Color.white.opacity(0.09)
    static let primary = Color(red: 0.933, green: 0.941, blue: 0.953)       // #EEF0F3 frost
    static let secondary = Color(red: 0.639, green: 0.667, blue: 0.706)     // #A3AAB4 steel
    /// Dim steel: still 4.5:1 on the lightest pane, under its sheen, so it can carry text.
    static let tertiary = Color(red: 0.584, green: 0.616, blue: 0.659)      // #959DA8
    /// The app's tint: ice steel, the light side of the icon's glass.
    static let tint = Color(red: 0.765, green: 0.800, blue: 0.847)          // #C3CCD8
    /// The pale of the icon's eye: the shutter and selected controls.
    static let eye = Color(red: 0.902, green: 0.914, blue: 0.933)           // #E6E9EE
    /// Text on the pale glass pill and eye.
    static let onPale = Color(red: 0.043, green: 0.051, blue: 0.063)        // #0B0D10
    static let live = Color(red: 1.0, green: 0.271, blue: 0.227)            // #FF453A
    static let intact = Color(red: 0.204, green: 0.780, blue: 0.349)        // #34C759
    static let attention = Color(red: 1.0, green: 0.690, blue: 0.125)       // #FFB020

    /// Steel glass for content panes: lighter at the top, where the light falls.
    static let pane = LinearGradient(colors: [Color(red: 0.133, green: 0.157, blue: 0.192),   // #222831
                                              Color(red: 0.067, green: 0.082, blue: 0.102)],  // #11151A
                                     startPoint: .top, endPoint: .bottom)
    /// A pane set into another: one step lighter.
    static let inset = LinearGradient(colors: [Color(red: 0.153, green: 0.176, blue: 0.212),  // #272D36
                                               Color(red: 0.102, green: 0.122, blue: 0.149)], // #1A1F26
                                      startPoint: .top, endPoint: .bottom)
    /// The broad soft sheen across the top of the glass.
    static let sheen = LinearGradient(stops: [.init(color: .white.opacity(0.05), location: 0),
                                              .init(color: .white.opacity(0), location: 0.4)],
                                      startPoint: .top, endPoint: .bottom)
    /// The halftone screen inside the icon's glass: 1.5 pt dots on a 4 pt pitch, drawn
    /// faintly and fading downward by `pane`.
    @MainActor static let halftone: ImagePaint = {
        let tile = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { context in
            UIColor.white.setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 1.25, y: 1.25, width: 1.5, height: 1.5))
        }
        return ImagePaint(image: Image(uiImage: tile))
    }()
    /// The specular edge of glass: bright where the light catches the top, gone below.
    static let rim = LinearGradient(colors: [.white.opacity(0.22), .white.opacity(0.06), .white.opacity(0.03)],
                                    startPoint: .top, endPoint: .bottom)
    /// The main action: pale glass, lit from above.
    static let palePill = LinearGradient(colors: [Color(red: 0.902, green: 0.918, blue: 0.937),  // #E6EAEF
                                                  Color(red: 0.737, green: 0.769, blue: 0.812)], // #BCC4CF
                                         startPoint: .top, endPoint: .bottom)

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

extension View {
    /// A steel-glass content pane: the lit body, the sheen across its top and the halftone
    /// screen inside it fading downward (both left out for a pane set into another, which
    /// stays flat so dim text keeps its contrast), and the lit rim.
    func pane<S: InsettableShape>(_ shape: S, fill: LinearGradient = Theme.pane, texture: Bool = true) -> some View {
        background {
            ZStack {
                shape.fill(fill)
                if texture {
                    shape.fill(Theme.halftone)
                        .opacity(0.05)
                        .mask(LinearGradient(colors: [.white, .clear], startPoint: .top, endPoint: .center))
                    shape.fill(Theme.sheen)
                }
            }
            .accessibilityHidden(true)
        }
        .overlay(shape.strokeBorder(Theme.rim, lineWidth: 1))
    }

    /// Real glass for a control that floats over the viewfinder, a photo or a video: Liquid
    /// Glass on iOS 26, the system's thin material with a lit rim before. Content panes use
    /// `pane` instead: glass is for the layer above the content.
    @ViewBuilder
    func glass<S: InsettableShape>(_ shape: S, tint: Color? = nil, interactive: Bool = false) -> some View {
        if #available(iOS 26.0, *) {
            glassEffect(Glass.regular.tint(tint).interactive(interactive), in: shape)
        } else {
            background((tint ?? .clear).opacity(0.35), in: shape)
                .background(.ultraThinMaterial, in: shape)
                .overlay(shape.strokeBorder(Theme.rim, lineWidth: 1))
        }
    }
}

/// Glass shapes that sit close together render as one: on iOS 26 they blend where they
/// meet, like drops of liquid. Before iOS 26, the content as it is.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 12
    @ViewBuilder var content: Content

    var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

/// A steel-glass card.
struct Card<Content: View>: View {
    var padding: CGFloat = 16
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .pane(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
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
        .pane(RoundedRectangle(cornerRadius: 12, style: .continuous), fill: Theme.inset, texture: false)
    }
}

/// The main action is a pale glass pill with near-black text; the others are steel glass.
struct PillButtonStyle: ButtonStyle {
    var prominent = true
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(prominent ? Theme.onPale : Theme.primary)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(prominent ? AnyShapeStyle(Theme.palePill) : AnyShapeStyle(Theme.inset), in: Capsule())
            .overlay(Capsule().strokeBorder(prominent ? AnyShapeStyle(Color.white.opacity(0.5)) : AnyShapeStyle(Theme.rim), lineWidth: 1))
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// A card's section label, or the qualifier beside it ("on device", "signed").
struct Eyebrow: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.footnote.weight(.semibold))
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
