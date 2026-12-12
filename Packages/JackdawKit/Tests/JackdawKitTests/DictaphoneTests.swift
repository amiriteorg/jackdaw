import AVFoundation
import Foundation
import Testing
@testable import JackdawKit

/// Generated audio for the dictaphone tests: a sine per channel, 24-bit integer PCM.
enum DictaphoneFixtures {
    static func tone(at url: URL, seconds: Double, channels: Int = 1, frequencies: [Double] = [440, 660],
                     amplitude: Float = 0.5, sampleRate: Double = 48_000) throws {
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false
        ])
        let format = file.processingFormat
        let frames = AVAudioFrameCount(sampleRate * seconds)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        for channel in 0..<channels {
            let samples = buffer.floatChannelData![channel]
            let f = frequencies[channel % frequencies.count]
            for i in 0..<Int(frames) { samples[i] = Float(sin(2 * .pi * f * Double(i) / sampleRate)) * amplitude }
        }
        try file.write(from: buffer)
        file.close()
    }

    /// Channel samples of an audio file, as floats.
    static func read(_ url: URL) throws -> (channels: [[Float]], format: AVAudioFormat, fileFormat: AVAudioFormat) {
        let file = try AVAudioFile(forReading: url)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 65_536))
        var channels = Array(repeating: [Float](), count: Int(file.processingFormat.channelCount))
        // One read can return fewer frames than asked for: read until the end.
        while file.framePosition < file.length {
            try file.read(into: buffer)
            guard buffer.frameLength > 0 else { break }
            for c in channels.indices {
                channels[c] += UnsafeBufferPointer(start: buffer.floatChannelData![c], count: Int(buffer.frameLength))
            }
        }
        return (channels, file.processingFormat, file.fileFormat)
    }

    /// Frequency estimated from rising zero crossings, over the middle of the signal.
    static func frequency(_ samples: [Float], sampleRate: Double) -> Double {
        let middle = samples[samples.count / 4..<samples.count * 3 / 4]
        var crossings = 0
        var previous = middle.first ?? 0
        for sample in middle.dropFirst() {
            if previous < 0, sample >= 0 { crossings += 1 }
            previous = sample
        }
        return Double(crossings) / (Double(middle.count) / sampleRate)
    }

    static func rms(_ samples: [Float]) -> Float {
        (samples.reduce(0) { $0 + $1 * $1 } / Float(max(1, samples.count))).squareRoot()
    }
}

@Suite("On-device summary fallback")
struct SummaryTests {
    let transcript = """
    We met the landlord at the flat this morning. The landlord said the boiler was replaced last year. \
    The weather was grey and it rained a little. The boiler makes a loud noise and the boiler pressure drops every night. \
    We need to send the landlord photos of the boiler. Call the plumber about the boiler pressure. \
    The next inspection is on 14 March at 10 am. The neighbour has a cat.
    """

    @Test("Key sentences are the ones about what recurs, in spoken order, never new words")
    func keySentences() {
        let result = ExtractiveSummarizer.summarize(transcript, maxSentences: 3)
        #expect(result.keySentences.count == 3)
        #expect(result.keySentences.allSatisfy { transcript.contains($0) })
        #expect(result.keySentences.allSatisfy { $0.localizedCaseInsensitiveContains("boiler") })
        #expect(!result.keySentences.contains("The neighbour has a cat."))
        let positions = result.keySentences.compactMap { transcript.range(of: $0)?.lowerBound }
        #expect(positions == positions.sorted())
    }

    @Test("Action items: obligations, sentences that start with an action verb, dates and times")
    func actionItems() {
        let actions = ExtractiveSummarizer.summarize(transcript).actionItems
        #expect(actions.contains("We need to send the landlord photos of the boiler."))
        #expect(actions.contains("Call the plumber about the boiler pressure."))
        #expect(actions.contains("The next inspection is on 14 March at 10 am."))
        #expect(!actions.contains("The weather was grey and it rained a little."))
        #expect(!actions.contains("The neighbour has a cat."))
    }

    @Test("A short transcript is all key sentences; an empty one gives nothing")
    func shortAndEmpty() {
        #expect(ExtractiveSummarizer.summarize("One thing happened. Then another.").keySentences
                == ["One thing happened.", "Then another."])
        #expect(ExtractiveSummarizer.summarize("   ") == .init(keySentences: [], actionItems: []))
    }

    @Test("A summary is stored with the item, and older records without one still read")
    func storedWithItem() throws {
        let summary = GeneratedSummary(summary: "Boiler.", actionItems: ["Call the plumber."], method: .keySentences,
                                       createdAt: Date(timeIntervalSince1970: 0), sourceSHA256: "ab")
        var item = Self.item()
        item.summary = summary
        let data = try JSONCoding.encoder().encode(item)
        #expect(try JSONCoding.decoder().decode(EvidenceItem.self, from: data).summary == summary)

        var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "summary")
        object.removeValue(forKey: "markerNames")
        let old = try JSONSerialization.data(withJSONObject: object)
        let decoded = try JSONCoding.decoder().decode(EvidenceItem.self, from: old)
        #expect(decoded.summary == nil && decoded.markerNames == nil)
        #expect(summary.methodDescription.contains("picked"))
    }

    static func item(markers: [TimeInterval]? = nil) -> EvidenceItem {
        EvidenceItem(id: UUID(), kind: .audio, createdAt: Date(timeIntervalSince1970: 0), fileName: "a.wav",
                     mimeType: "audio/wav", sha256: "ab", byteCount: 1, markers: markers,
                     signature: SignatureRecord(signedAt: Date(timeIntervalSince1970: 0), timestamped: false,
                                                timestampAuthority: nil, signerFingerprint: "f", manifestLabel: nil),
                     title: "t")
    }
}

@Suite("Transcript reading, markers and the live waveform")
struct RecordingReadingTests {
    func transcript() -> Transcript {
        let words: [(String, Double)] = [("Hello", 0), ("there.", 0.5), ("The", 2), ("boiler", 2.4), ("is", 2.9),
                                         ("broken.", 3.1), ("Café", 6), ("closed.", 6.5)]
        return Transcript(text: words.map(\.0).joined(separator: " "), localeIdentifier: "en_GB", createdAt: Date(),
                          onDevice: true, sourceSHA256: "ab",
                          segments: words.map { .init(text: $0.0, start: $0.1, duration: 0.4, confidence: 0.9) })
    }

    @Test("Lines end at sentences; the line played stays lit until the next starts")
    func lines() {
        let lines = TranscriptReader.lines(of: transcript())
        #expect(lines.map(\.text) == ["Hello there.", "The boiler is broken.", "Café closed."])
        #expect(lines[1].start == 2 && abs(lines[1].end - 3.5) < 0.001)
        #expect(TranscriptReader.lineIndex(at: -1, in: lines) == nil)
        #expect(TranscriptReader.lineIndex(at: 0.2, in: lines) == 0)
        #expect(TranscriptReader.lineIndex(at: 1.9, in: lines) == 0)
        #expect(TranscriptReader.lineIndex(at: 4.5, in: lines) == 1)
        #expect(TranscriptReader.lineIndex(at: 99, in: lines) == 2)
        #expect(TranscriptReader.wordIndex(at: 2.5, in: lines[1]) == 1)
    }

    @Test("Search ignores case and accents; an empty query finds nothing")
    func search() {
        let lines = TranscriptReader.lines(of: transcript())
        #expect(TranscriptReader.search("BOILER", in: lines) == [1])
        #expect(TranscriptReader.search("cafe", in: lines) == [2])
        #expect(TranscriptReader.search("  ", in: lines).isEmpty)
        #expect(TranscriptReader.search("lease", in: lines).isEmpty)
    }

    @Test("Marker names are kept by index and cleared when empty; marker times are untouched")
    func markerNames() {
        var item = SummaryTests.item(markers: [3.2, 9.5, 12])
        #expect(item.markerName(0) == nil)
        item.setMarkerName("  Question 2 ", at: 1)
        #expect(item.markerName(1) == "Question 2")
        #expect(item.markerNames == ["", "Question 2", ""])
        item.setMarkerName("x", at: 7)
        #expect(item.markerNames?.count == 3)
        item.setMarkerName("", at: 1)
        #expect(item.markerNames == nil)
        #expect(item.markers == [3.2, 9.5, 12])
    }

    @Test("The waveform keeps the last window of levels and places markers on it")
    func levelHistory() {
        var history = LevelHistory(seconds: 2, rate: 10)
        #expect(history.capacity == 20)
        for i in 0..<25 { history.append(Float(i) / 10) }
        #expect(history.levels.count == 20)
        #expect(history.levels.last == 1)  // clamped
        #expect(history.position(of: 10, now: 10) == 1)
        #expect(history.position(of: 9, now: 10) == 0.5)
        #expect(history.position(of: 7.9, now: 10) == nil)
        #expect(history.position(of: 11, now: 10) == nil)
    }
}

@Suite("Dictaphone: stereo, notes kept apart from the signature, and derived audio")
struct DictaphoneAudioTests {
    let dir: URL
    let store: EvidenceStore
    let ingestor: EvidenceIngestor

    init() throws {
        dir = try Fixtures.tempDirectory()
        store = try EvidenceStore(root: dir.appendingPathComponent("store"))
        ingestor = EvidenceIngestor(store: store, signer: ProvenanceSigner(identity: try SigningIdentity.ephemeral(), timestampAuthority: nil))
    }

    @Test("Stereo: the channel layout is signed, chunk hashes cover both channels and find a change in one")
    func stereoSignedAndHashed() async throws {
        let raw = dir.appendingPathComponent("stereo.wav")
        try DictaphoneFixtures.tone(at: raw, seconds: 11, channels: 2)
        let settings = ["channels": "2", "channel_layout": "stereo (left, right) from the built-in microphones"]
        let item = try await ingestor.ingest(
            unsignedFile: raw, kind: .audio, format: .wav,
            context: CaptureContext(capturedAt: Date(), deviceModel: "Test", systemVersion: "1", appVersion: "0.1.0",
                                    duration: 11, captureSettings: settings)
        )
        let url = store.mediaURL(for: item)
        let report = try ProvenanceVerifier.verify(fileAt: url, mimeType: item.mimeType)
        #expect(report.isIntact)
        #expect(report.signedCaptureSettings["channel_layout"] == settings["channel_layout"])
        #expect(report.signedCaptureSettings["channels"] == "2")
        // 11 s in 5 s spans: three hashes, signed, and matching the file.
        let hashes = try #require(item.audioChunkHashes)
        #expect(hashes.count == 3)
        #expect(report.signedAudioChunkHashes == hashes)
        #expect(try AcousticIntegrity.verify(wavAt: url, expectedHashes: hashes) == .intact(chunks: 3))

        // Change one right-channel sample at 7 s: only the second span differs.
        let altered = dir.appendingPathComponent("altered.wav")
        try FileManager.default.copyItem(at: url, to: altered)
        let data = try Data(contentsOf: altered)
        let dataStart = try #require(data.range(of: Data("data".utf8))).upperBound + 4
        let offset = dataStart + 7 * 48_000 * 6 + 3  // frame at 7 s, second channel (3 bytes in)
        let handle = try FileHandle(forWritingTo: altered)
        try handle.seek(toOffset: UInt64(offset))
        try handle.write(contentsOf: Data([data[offset] ^ 0x40]))
        try handle.close()
        #expect(try AcousticIntegrity.verify(wavAt: altered, expectedHashes: hashes) == .tampered(mismatchedChunks: [1], totalChunks: 3))
    }

    @Test("Stereo trims keep both channels, and the mono downmix for speech recognition averages them")
    func stereoCopiesAndDownmix() throws {
        let source = dir.appendingPathComponent("s.wav")
        try DictaphoneFixtures.tone(at: source, seconds: 2, channels: 2)
        let trimmed = dir.appendingPathComponent("t.wav")
        #expect(abs(try AudioEditor.copyWAV(from: source, to: trimmed, keep: 0.5..<1.5) - 1) < 0.001)
        #expect(try DictaphoneFixtures.read(trimmed).fileFormat.channelCount == 2)

        #expect(AudioDownmix.channels(of: source) == 2)
        let mono = dir.appendingPathComponent("m.wav")
        try AudioDownmix.mono(from: source, to: mono)
        let (inChannels, _, _) = try DictaphoneFixtures.read(source)
        let (outChannels, format, _) = try DictaphoneFixtures.read(mono)
        #expect(format.channelCount == 1)
        #expect(outChannels[0].count == inChannels[0].count, "\(outChannels[0].count) vs \(inChannels[0].count)")
        #expect(abs(outChannels[0][1234] - (inChannels[0][1234] + inChannels[1][1234]) / 2) < 0.0001)
    }

    @Test("Marker names and the live transcript are kept with the item, bound to its hash, and never signed")
    func notesNotSigned() async throws {
        let raw = dir.appendingPathComponent("notes.wav")
        try Fixtures.wav(at: raw)
        var context = CaptureContext(capturedAt: Date(), deviceModel: "Test", systemVersion: "1", appVersion: "0.1.0",
                                     duration: 1, markers: [0.25, 0.75])
        context.markerNames = ["Rent arrears", ""]
        context.transcript = Transcript(text: "Pineapple question", localeIdentifier: "en_GB", createdAt: Date(), onDevice: true,
                                        sourceSHA256: "", segments: [.init(text: "Pineapple", start: 0.1, duration: 0.3, confidence: 0.8)])
        let item = try await ingestor.ingest(unsignedFile: raw, kind: .audio, format: .wav, context: context)
        #expect(item.markerName(0) == "Rent arrears")
        #expect(item.markerName(1) == nil)
        #expect(item.transcript?.sourceSHA256 == item.sha256)
        #expect(item.custody.contains { $0.action == .transcribed && $0.detail.contains("live while recording") })
        let report = try ProvenanceVerifier.verify(fileAt: store.mediaURL(for: item), mimeType: item.mimeType)
        #expect(report.isIntact)
        #expect(!report.rawJSON.contains("Rent arrears"))
        #expect(!report.rawJSON.contains("Pineapple"))
        #expect(report.rawJSON.contains("markers_seconds"))
    }

    @Test("Disguised voice: pitch moves, length, rate, depth and channels stay, the source is untouched")
    func disguise() throws {
        let source = dir.appendingPathComponent("voice.wav")
        try DictaphoneFixtures.tone(at: source, seconds: 2, channels: 2, frequencies: [440, 440])
        let before = try Hashing.sha256Hex(ofFileAt: source)
        let copy = dir.appendingPathComponent("disguised.wav")
        let length = try VoiceDisguise.render(from: source, to: copy, semitones: 7)
        #expect(abs(length - 2) < 0.001)
        #expect(try Hashing.sha256Hex(ofFileAt: source) == before)

        let (channels, _, fileFormat) = try DictaphoneFixtures.read(copy)
        #expect(fileFormat.channelCount == 2)
        #expect(fileFormat.sampleRate == 48_000)
        #expect(fileFormat.settings[AVLinearPCMBitDepthKey] as? Int == 24)
        #expect(channels[0].count == 96_000)
        let shifted = DictaphoneFixtures.frequency(channels[0], sampleRate: 48_000)
        #expect(abs(shifted - 440 * pow(2, 7.0 / 12)) < 25, "a fifth up from 440 Hz, got \(shifted)")
        // Only the sound: fmt and data chunks, nothing else.
        let bytes = try Data(contentsOf: copy)
        #expect(bytes.range(of: Data("LIST".utf8)) == nil && bytes.range(of: Data("FLLR".utf8)) == nil)

        let down = dir.appendingPathComponent("down.wav")
        try VoiceDisguise.render(from: source, to: down, semitones: -5)
        let lower = DictaphoneFixtures.frequency(try DictaphoneFixtures.read(down).channels[1], sampleRate: 48_000)
        #expect(abs(lower - 440 * pow(2, -5.0 / 12)) < 20, "five semitones down, got \(lower)")

        #expect(throws: VoiceDisguise.DisguiseError.noShift) { try VoiceDisguise.render(from: source, to: copy, semitones: 0) }
        #expect(throws: VoiceDisguise.DisguiseError.outOfRange) { try VoiceDisguise.render(from: source, to: copy, semitones: 20) }
    }

    @Test("A disguised copy is signed as a copy that names the original by hash and says how it was made")
    func disguisedCopySigned() async throws {
        let raw = dir.appendingPathComponent("orig.wav")
        try DictaphoneFixtures.tone(at: raw, seconds: 1)
        let original = try await ingestor.ingest(
            unsignedFile: raw, kind: .audio, format: .wav,
            context: CaptureContext(capturedAt: Date(), deviceModel: "Test", systemVersion: "1", appVersion: "0.1.0", duration: 1)
        )
        let rendered = dir.appendingPathComponent("render-out.wav")
        let length = try VoiceDisguise.render(from: store.mediaURL(for: original), to: rendered, semitones: -4)
        let copy = try await ingestor.ingestDerived(
            unsignedFile: rendered, format: .wav, source: original, edit: "Voice pitch shifted down 4 semitones", regions: 0,
            appVersion: "0.1.0", duration: length, method: ManifestFactory.DerivedMethod.pitch,
            details: ["pitch_shift_semitones": "-4"]
        )
        let report = try ProvenanceVerifier.verify(fileAt: store.mediaURL(for: copy), mimeType: copy.mimeType)
        #expect(report.isIntact)
        #expect(report.rawJSON.contains(original.sha256))
        #expect(report.rawJSON.contains("AVAudioUnitTimePitch"))
        #expect(report.rawJSON.contains("pitch_shift_semitones"))
        #expect(copy.derivedFrom?.sourceSHA256 == original.sha256)
        #expect(try Hashing.sha256Hex(ofFileAt: store.mediaURL(for: original)) == original.sha256)
    }

    @Test("Voice boost lifts a quiet voice in what is played, and the file is only read")
    func voiceBoost() throws {
        let source = dir.appendingPathComponent("quiet.wav")
        try DictaphoneFixtures.tone(at: source, seconds: 1, frequencies: [1_500], amplitude: 0.02)
        let before = try Hashing.sha256Hex(ofFileAt: source)
        func render(boost: Bool) throws -> Float {
            let file = try AVAudioFile(forReading: source)
            let engine = AVAudioEngine(), player = AVAudioPlayerNode()
            let eq = VoiceBoost.makeEQ(), compressor = VoiceBoost.makeCompressor()
            VoiceBoost.set(boost, eq: eq, compressor: compressor)
            [player, eq, compressor].forEach(engine.attach)
            engine.connect(player, to: eq, format: file.processingFormat)
            engine.connect(eq, to: compressor, format: file.processingFormat)
            engine.connect(compressor, to: engine.mainMixerNode, format: file.processingFormat)
            try engine.enableManualRenderingMode(.offline, format: file.processingFormat, maximumFrameCount: 4096)
            try engine.start()
            player.scheduleFile(file, at: nil)
            player.play()
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4096))
            var samples: [Float] = []
            while engine.manualRenderingSampleTime < file.length {
                guard try engine.renderOffline(4096, to: buffer) == .success else { continue }
                samples += UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))
            }
            engine.stop()
            return DictaphoneFixtures.rms(Array(samples.dropFirst(4800)))
        }
        let plain = try render(boost: false), boosted = try render(boost: true)
        #expect(boosted > plain * 2, "boost \(boosted) vs plain \(plain)")
        #expect(try Hashing.sha256Hex(ofFileAt: source) == before)
    }
}
