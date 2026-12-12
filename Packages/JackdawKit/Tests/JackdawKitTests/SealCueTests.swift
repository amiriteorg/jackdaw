import Foundation
import Testing
@testable import JackdawKit

@Suite("Seal feedback rules")
struct SealCueTests {
    @Test("Discreet mode and the background allow nothing, not even the thumbnail")
    func discreetIsSilentAndInvisible() {
        for mode in SealCue.Mode.allCases {
            #expect(SealCue.channels(for: .init(mode: mode, discreet: true)) == .none)
            #expect(SealCue.channels(for: .init(mode: mode, discreet: true, microphoneLive: true)) == .none)
            #expect(SealCue.channels(for: .init(mode: mode, active: false)) == .none)
        }
    }

    @Test("A live microphone hears neither sound nor haptic, whatever the setting")
    func microphoneKeepsItQuiet() {
        for mode in SealCue.Mode.allCases {
            let channels = SealCue.channels(for: .init(mode: mode, microphoneLive: true))
            #expect(!channels.sound && !channels.haptic)
            #expect(channels.visual)
        }
    }

    @Test("The setting picks the channels; the thumbnail shows the seal in every mode")
    func settingPicksChannels() {
        #expect(SealCue.channels(for: .init(mode: .soundAndHaptic)) == .init(sound: true, haptic: true, visual: true))
        #expect(SealCue.channels(for: .init(mode: .hapticOnly)) == .init(sound: false, haptic: true, visual: true))
        #expect(SealCue.channels(for: .init(mode: .off)) == .init(sound: false, haptic: false, visual: true))
        #expect(SealCue.Mode.allCases.map(\.label) == ["Sound and haptic", "Haptic only", "Off"])
    }

    func item(signedAt: Date, derived: Bool = false) -> EvidenceItem {
        let id = UUID()
        return EvidenceItem(
            id: id, kind: .photo, createdAt: signedAt, fileName: "\(id).jpg", mimeType: "image/jpeg",
            sha256: String(repeating: "a", count: 64), byteCount: 10,
            signature: SignatureRecord(signedAt: signedAt, timestamped: false, timestampAuthority: nil,
                                       signerFingerprint: "f", manifestLabel: nil),
            title: "t",
            derivedFrom: derived ? DerivedSource(sourceID: UUID(), sourceSHA256: "b", edit: "Covered") : nil
        )
    }

    @Test("Only captures signed just now and new since the last look are sealed again")
    func justSealed() {
        let now = Date()
        let fresh = item(signedAt: now.addingTimeInterval(-2))
        let old = item(signedAt: now.addingTimeInterval(-3600))
        let copy = item(signedAt: now, derived: true)
        let seen = item(signedAt: now.addingTimeInterval(-1))
        let sealed = SealCue.justSealed([fresh, old, copy, seen], previous: [seen.id], now: now)
        #expect(sealed.map(\.id) == [fresh.id])
        // A library read at launch holds nothing signed in the last moments: no seal.
        #expect(SealCue.justSealed([old], previous: [], now: now).isEmpty)
    }
}
