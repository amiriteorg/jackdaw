import Foundation

/// What the next capture will sign, in the order a photographer reads a camera's top display
/// ("RAW · 24 mm · location on · timestamp"): the shutter's VoiceOver value, and shown above
/// the shutter while it is held. Also what each manual control does, for VoiceOver.
public enum CaptureReadout {
    /// Whether the next capture will carry a place, said as plainly as the location tag does.
    public enum Location: Equatable, Sendable {
        case off, notAllowed, searching, on

        var words: String {
            switch self {
            case .off: "location off"
            case .notAllowed: "location not allowed"
            case .searching: "finding location"
            case .on: "location on"
            }
        }
    }

    /// What the next capture carries.
    public struct Spec: Equatable, Sendable {
        /// "RAW", "JPEG", "HEVC · 30 fps", "WAV 24/48".
        public var format: String
        /// 35 mm-equivalent focal length; 0 when there is none (audio) or it isn't known yet.
        public var millimetres: Double
        public var location: Location
        public var sensors: Bool
        public var timestamp: Bool
        /// The values set by hand ("1/250 · ISO 100"), nil when the camera chooses them all.
        public var manual: String?

        public init(format: String, millimetres: Double = 0, location: Location, sensors: Bool = false,
                    timestamp: Bool, manual: String? = nil) {
            self.format = format
            self.millimetres = millimetres
            self.location = location
            self.sensors = sensors
            self.timestamp = timestamp
            self.manual = manual
        }
    }

    public static func line(_ spec: Spec) -> String {
        var parts = [spec.format]
        if spec.millimetres > 0 { parts.append(FocalLength.label(spec.millimetres)) }
        if let manual = spec.manual, !manual.isEmpty { parts.append(manual) }
        parts.append(spec.location.words)
        if spec.sensors { parts.append("sensors") }
        parts.append(spec.timestamp ? "timestamp" : "no timestamp")
        return parts.joined(separator: " · ")
    }

    /// Whether a change is worth showing. The focal length or a hand-set value alone isn't:
    /// the zoom and the manual dials have their own readouts, and the line would flicker
    /// through every millimetre of a pinch and every stop of a dial.
    public static func shouldShow(from old: Spec?, to new: Spec) -> Bool {
        guard var old else { return true }
        old.millimetres = new.millimetres
        old.manual = new.manual
        return old != new
    }

    /// What a control does, for its VoiceOver hint. Keys are the manual controls'
    /// identifiers, and "manual" for the panel itself.
    public static func hint(forControl key: String) -> String? {
        switch key {
        case "manual": "Manual · what you set by hand is signed with each capture"
        case "focus": "Focus · where the lens is set"
        case "shutter": "Shutter · how long the sensor gathers light"
        case "iso": "ISO · how much the sensor's signal is amplified"
        case "whiteBalance": "White balance · the colour the light is taken to be"
        case "bias": "EV · brighter or darker than the camera's meter"
        default: nil
        }
    }

    /// A line VoiceOver can say: "RAW, 24 millimetres, location on, timestamp".
    public static func spoken(_ text: String) -> String {
        text.replacingOccurrences(of: " · ", with: ", ")
            .replacingOccurrences(of: " mm", with: " millimetres")
    }
}
