import SwiftUI

/// The one chip: a 28 pt capsule with a value, an optional symbol before it and an optional
/// glyph after it (the chevron on a chip that opens a menu). Over media it is glass; over
/// content it is an inset pane. Its touch area is always at least 44 pt tall.
///
/// Tones: neutral (Frost on glass), quiet (Steel on glass, a setting that is off), selected
/// (On Pale on Eye Pale, an active setting), and the three state colours. Over media a state
/// is the colour itself with black text, which reads over any scene; over content it is the
/// colour at 14 % with the colour as text.
struct Chip: View {
    enum Tone { case neutral, quiet, selected, intact, attention, live }
    enum Surface { case media, content }

    static let height: CGFloat = 28

    let text: String
    var symbol: String?
    var tone: Tone = .neutral
    var trailing: String?
    var surface: Surface = .media
    /// Values are mono (the Compared-Data rule); a word that isn't a value is SF.
    var mono = true

    init(_ text: String, symbol: String? = nil, tone: Tone = .neutral, trailing: String? = nil,
         surface: Surface = .media, mono: Bool = true) {
        self.text = text
        self.symbol = symbol
        self.trailing = trailing
        self.tone = tone
        self.surface = surface
        self.mono = mono
    }

    var body: some View {
        face
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
            // The HUD keeps a fixed size; at large text sizes a long press shows the chip
            // enlarged, as the system's Camera does.
            .accessibilityShowsLargeContentViewer {
                if let symbol { Image(systemName: symbol) }
                Text(text)
            }
    }

    /// The capsule alone, for a chip laid inside something else (the focus box's lock).
    var face: some View {
        HStack(spacing: Theme.Space.xs) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).accessibilityHidden(true)
            }
            if !text.isEmpty {
                Text(text).font(mono ? Theme.TypeScale.hudTag : Theme.TypeScale.hudCaption)
            }
            if let trailing {
                Image(systemName: trailing).font(.system(size: 8, weight: .bold)).opacity(0.7).accessibilityHidden(true)
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 10)
        .frame(height: Self.height)
        .foregroundStyle(foreground)
        .modifier(Backing(tone: tone, surface: surface))
    }

    private var stateColour: Color? {
        switch tone {
        case .intact: Theme.intact
        case .attention: Theme.attention
        case .live: Theme.live
        default: nil
        }
    }

    private var foreground: Color {
        switch tone {
        case .neutral: Theme.primary
        case .quiet: Theme.secondary
        case .selected: Theme.onPale
        case .intact, .attention, .live: surface == .media ? .black : stateColour ?? Theme.primary
        }
    }

    private struct Backing: ViewModifier {
        let tone: Tone
        let surface: Surface

        func body(content: Content) -> some View {
            switch (tone, surface) {
            case (.selected, _): content.background(Theme.eye, in: Capsule())
            case (.neutral, .media), (.quiet, .media): content.glass(Capsule())
            case (.neutral, .content), (.quiet, .content):
                content.pane(Capsule(), fill: Theme.inset, texture: false)
            case (_, .media): content.background(colour, in: Capsule())
            case (_, .content): content.background(colour.opacity(0.14), in: Capsule())
            }
        }

        private var colour: Color {
            switch tone {
            case .intact: Theme.intact
            case .live: Theme.live
            default: Theme.attention
            }
        }
    }
}

/// A round icon control: interactive glass over media. 44 pt by default; the capture HUD's
/// settings is chip height (28 pt) inside the same 44 pt touch area.
struct IconButton: View {
    let symbol: String
    let label: String
    var diameter: CGFloat = 44
    /// On the capture screen the symbol turns with the phone; the glass never does (an
    /// animated turn of Liquid Glass balloons it).
    var orientation: DeviceOrientation?
    let action: () -> Void

    init(symbol: String, label: String, diameter: CGFloat = 44, orientation: DeviceOrientation? = nil,
         action: @escaping () -> Void) {
        self.symbol = symbol
        self.label = label
        self.diameter = diameter
        self.orientation = orientation
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: diameter < 40 ? 13 : 15, weight: .semibold))
                .foregroundStyle(Theme.primary)
                .modifier(UprightIfTurning(orientation: orientation))
                .frame(width: diameter, height: diameter)
                .glass(Circle(), interactive: true)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
        .accessibilityShowsLargeContentViewer {
            Image(systemName: symbol)
            Text(label)
        }
    }
}

/// `upright` when there is an orientation to follow.
private struct UprightIfTurning: ViewModifier {
    let orientation: DeviceOrientation?
    func body(content: Content) -> some View {
        if let orientation { content.upright(orientation) } else { content }
    }
}
