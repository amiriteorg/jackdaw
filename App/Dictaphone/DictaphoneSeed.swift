#if DEBUG
import Foundation
import JackdawKit

/// `-JackdawSeedTranscript` with `-JackdawSeed` (debug builds only): gives the seeded
/// recording a transcript and a named marker, so the player's transcript, search, markers and
/// summary can be checked in the Simulator, which can't transcribe on the device.
enum DictaphoneSeed {
    @MainActor
    static func transcript(_ model: AppModel) async {
        for _ in 0..<240 where !model.items.contains(where: { $0.kind == .audio }) {
            try? await Task.sleep(for: .milliseconds(250))
        }
        guard let item = model.items.first(where: { $0.kind == .audio }) else { return }
        let lines: [(TimeInterval, String)] = [
            (0.4, "We met the landlord at the flat this morning."),
            (3.0, "The boiler makes a loud noise and the boiler pressure drops every night."),
            (6.2, "We need to send the landlord photos of the boiler."),
            (9.0, "Call the plumber about the boiler pressure."),
            (11.5, "The next inspection is on 14 March at 10 am.")
        ]
        var segments: [Transcript.Segment] = []
        for (start, line) in lines {
            let words = line.split(separator: " ")
            for (i, word) in words.enumerated() {
                segments.append(.init(text: String(word), start: start + Double(i) * 0.3, duration: 0.25, confidence: 0.9))
            }
        }
        let transcript = Transcript(text: lines.map(\.1).joined(separator: " "), localeIdentifier: "en_GB", createdAt: Date(),
                                    onDevice: true, sourceSHA256: item.sha256, segments: segments)
        try? await model.update(item.id) {
            $0.transcript = transcript
            $0.setMarkerName("Boiler noise", at: 0)
        }
    }
}
#endif
