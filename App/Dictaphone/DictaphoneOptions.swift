import Foundation
import JackdawKit

/// The dictaphone's settings as the recorder reads them when a recording starts. Read from
/// the defaults AppSettings writes, so a recording started from the Lock Screen or the Action
/// button, before any view has appeared, still gets them.
enum DictaphoneOptions {
    static let stereoKey = "stereoAudio"
    static let liveTranscriptKey = "liveTranscript"

    static var stereo: Bool { UserDefaults.standard.bool(forKey: stereoKey) }
    static var liveTranscript: Bool { UserDefaults.standard.bool(forKey: liveTranscriptKey) }
}

/// What the person added while recording: marker names and the live transcript. Kept in the
/// library with the recording, never signed into it.
struct DictaphoneNotes {
    var markerNames: [Int: String] = [:]
    var transcript: Transcript?

    func apply(to context: inout CaptureContext, markerCount: Int) {
        let names = (0..<markerCount).map { markerNames[$0] ?? "" }
        context.markerNames = names.allSatisfy(\.isEmpty) ? nil : names
        context.transcript = transcript
    }
}
