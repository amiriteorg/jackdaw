import SwiftUI
import UIKit

// The design system's named values: motion, spacing, radii, type and haptics. A value not
// named here is not used; DESIGN.md lists the same names.

extension Theme {
    /// Six curves for everything that moves. Each falls back to a short crossfade-length ease
    /// with Reduce Motion, and the transitions below fall back to a plain fade, so a call site
    /// that goes through `.motion(_:value:)`, `withMotion(_:_:)` or these transitions can't
    /// forget it.
    enum Motion {
        /// Controls: chips, toggles, zoom stop selection, the shutter's pupil, the mode dot.
        case control
        /// Panels: the manual band and zoom stops swapping, strip and dial, the lock hint.
        case panel
        /// Media: the viewfinder's aspect, the mode crossfade, the dictaphone face.
        case media
        /// Feedback: press states, the focus box landing, a toast coming in.
        case feedback
        /// Quiet exits: a toast, the focus box and a cover fading out.
        case exit
        /// The one celebratory moment: the seal settling on the library thumbnail.
        case seal

        var animation: Animation {
            switch self {
            case .control: .snappy(duration: 0.22, extraBounce: 0)
            case .panel: .spring(duration: 0.38, bounce: 0.12)
            case .media: .spring(duration: 0.45, bounce: 0)
            case .feedback: .snappy(duration: 0.14)
            case .exit: .easeOut(duration: 0.25)
            case .seal: .spring(duration: 0.5, bounce: 0.25)
            }
        }

        /// How long the curve takes, for work timed to it (a cover held until a change lands).
        var duration: TimeInterval {
            switch self {
            case .control: 0.22
            case .panel: 0.38
            case .media: 0.45
            case .feedback: 0.14
            case .exit: 0.25
            case .seal: 0.5
            }
        }

        /// The crossfade every token becomes with Reduce Motion.
        static let reduced = Animation.easeInOut(duration: 0.18)

        func resolved(reduceMotion: Bool) -> Animation { reduceMotion ? Self.reduced : animation }

        /// The system setting, for code outside a view's environment (actions, transitions).
        @MainActor static var reduceMotion: Bool { UIAccessibility.isReduceMotionEnabled }
    }

    /// A 4 pt grid. A 1 pt hairline is a stroke, not spacing.
    enum Space {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
    }

    /// Corner radii. Capsules and circles are shapes, not numbers.
    enum Radius {
        static let thumb: CGFloat = 6
        static let inset: CGFloat = 12
        static let card: CGFloat = 18
        /// The stop square inside the shutter.
        static let stop: CGFloat = 6
    }

    /// The type scale. Everything but the HUD uses text styles, so it follows Dynamic Type;
    /// the HUD's fixed sizes keep the large-content viewer instead. Clocks use `ClockText`.
    enum TypeScale {
        static let title = Font.title3.weight(.semibold)
        static let headline = Font.headline
        static let body = Font.subheadline
        /// One supporting line under a control or card; at most two lines.
        static let support = Font.footnote
        static let label = Font.footnote.weight(.semibold)
        static let data = Theme.mono(.subheadline)
        /// HUD chips and values over media: mono, fixed.
        static let hudTag = Font.system(size: 11, weight: .semibold, design: .monospaced)
        /// Chip captions and round-tool captions: SF, fixed.
        static let hudCaption = Font.system(size: 11, weight: .semibold)
        /// A dial's value, the zoom readout: mono, fixed.
        static let hudValue = Font.system(size: 15, weight: .medium, design: .monospaced)
    }

    /// Five haptics, one meaning each.
    enum Haptic {
        /// A mode, a zoom stop, a dial detent, a tag released.
        case selection
        /// The shutter, and a marker dropped.
        case shutter
        case recordStart
        case recordStop
        /// A lock (recording, focus) and the seal.
        case success
        /// A wrong PIN.
        case error

        @MainActor func play() {
            switch self {
            case .selection: UISelectionFeedbackGenerator().selectionChanged()
            case .shutter: UIImpactFeedbackGenerator(style: .rigid).impactOccurred(intensity: 0.7)
            case .recordStart: UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
            case .recordStop: UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            case .success: UINotificationFeedbackGenerator().notificationOccurred(.success)
            case .error: UINotificationFeedbackGenerator().notificationOccurred(.error)
            }
        }

        /// The same haptic for `sensoryFeedback`.
        var feedback: SensoryFeedback {
            switch self {
            case .selection: .selection
            case .shutter: .impact(flexibility: .rigid, intensity: 0.7)
            case .recordStart: .impact(weight: .heavy)
            case .recordStop: .impact(weight: .medium)
            case .success: .success
            case .error: .error
            }
        }
    }
}

extension View {
    /// Animates changes to `value` with a motion token, or the Reduce Motion crossfade.
    func motion<V: Equatable>(_ motion: Theme.Motion, value: V) -> some View {
        modifier(MotionModifier(motion: motion, value: value))
    }
}

private struct MotionModifier<V: Equatable>: ViewModifier {
    let motion: Theme.Motion
    let value: V
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.animation(motion.resolved(reduceMotion: reduceMotion), value: value)
    }
}

/// `withAnimation` with a motion token, or the Reduce Motion crossfade.
@MainActor @discardableResult
func withMotion<Result>(_ motion: Theme.Motion, _ body: () throws -> Result) rethrows -> Result {
    try withAnimation(motion.resolved(reduceMotion: Theme.Motion.reduceMotion), body)
}

@MainActor extension AnyTransition {
    /// A panel rising into its place: the manual band, the zoom stops. A fade with Reduce Motion.
    static var panel: AnyTransition {
        Theme.Motion.reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8))
    }
    /// A small control appearing where it will stay: the zoom dial, the lock hint.
    static var pop: AnyTransition {
        Theme.Motion.reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.92))
    }
    /// A face coming up from black: the dictaphone. A fade with Reduce Motion.
    static var fadeUp: AnyTransition {
        Theme.Motion.reduceMotion ? .opacity
            : .asymmetric(insertion: .opacity.combined(with: .offset(y: 12)), removal: .opacity)
    }
}
