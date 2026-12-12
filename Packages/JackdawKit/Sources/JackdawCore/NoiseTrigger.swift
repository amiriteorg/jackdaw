import Foundation

/// Decides when a noise log saves a clip: once the level has stayed at or above a threshold
/// for `holdSeconds` in a row, and until it has stayed below it for `releaseSeconds` (or the
/// clip reaches `maxClipSeconds`). Fed one level per second.
public struct NoiseTrigger: Sendable, Hashable {
    public enum Event: Sendable, Hashable {
        /// Start a clip. The loud stretch began `loudFor` seconds ago, so the clip should
        /// reach back that far, plus whatever lead-in is kept.
        case start(loudFor: Int)
        /// End the clip.
        case stop
    }

    public var threshold: Double
    public var holdSeconds: Int
    public var releaseSeconds: Int
    public var maxClipSeconds: Int

    private var loudRun = 0
    private var quietRun = 0
    /// Seconds into the current clip after its start; nil while no clip is being made.
    public private(set) var clipSeconds: Int?

    public init(threshold: Double, holdSeconds: Int, releaseSeconds: Int = 5, maxClipSeconds: Int = 120) {
        self.threshold = threshold
        self.holdSeconds = max(1, holdSeconds)
        self.releaseSeconds = max(1, releaseSeconds)
        self.maxClipSeconds = max(1, maxClipSeconds)
    }

    public var isClipping: Bool { clipSeconds != nil }

    public mutating func feed(_ level: Double) -> Event? {
        let loud = level >= threshold
        if let seconds = clipSeconds {
            clipSeconds = seconds + 1
            quietRun = loud ? 0 : quietRun + 1
            if quietRun >= releaseSeconds || seconds + 1 >= maxClipSeconds {
                clipSeconds = nil
                quietRun = 0
                loudRun = 0
                return .stop
            }
            return nil
        }
        loudRun = loud ? loudRun + 1 : 0
        guard loudRun >= holdSeconds else { return nil }
        let loudFor = loudRun
        loudRun = 0
        quietRun = 0
        clipSeconds = 0
        return .start(loudFor: loudFor)
    }
}
