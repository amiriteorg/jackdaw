import CoreGraphics
import Foundation

/// Where the capture screen puts the picture. A photo sits in the room between the HUD and the
/// controls, so the controls are in a black band below it, as in the Camera app; on a phone too
/// short for that, it sits just under the HUD and the controls overlap its foot. Video is shown
/// whole, centred, with the HUD and controls over it.
public enum CaptureLayout {
    /// The photo frame in a screen of `size`, `aspect` (height over width) tall, with `top`
    /// taken by the HUD and `bottom` by the controls.
    public static func photo(in size: CGSize, aspect: Double, top: Double, bottom: Double) -> CGRect {
        guard size.width > 0, size.height > 0, aspect > 0 else { return .zero }
        var width = Double(size.width)
        var height = width * aspect
        let room = Double(size.height) - top - bottom
        if height <= room {
            return CGRect(x: 0, y: top + (room - height) / 2, width: width, height: height)
        }
        let below = max(Double(size.height) - top, 0)
        if height > below {
            height = below
            width = height / aspect
        }
        return CGRect(x: (Double(size.width) - width) / 2, y: top, width: width, height: height)
    }

    /// A frame `aspect` tall shown whole and centred in `size`.
    public static func centred(in size: CGSize, aspect: Double) -> CGRect {
        guard aspect > 0 else { return .zero }
        return FrameAnalysis.shown(frameWidth: 1, frameHeight: aspect, in: Double(size.width), Double(size.height))
    }
}
