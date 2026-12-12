import AVFoundation
import Foundation
import Testing
@testable import JackdawCore
@testable import JackdawKit

extension Fixtures {
    /// Seven seconds of H.264 in 2-second movie fragments, written by AVFoundation as the
    /// camera's movie output writes them. `cutCopy` gets a copy of the file taken mid-write,
    /// once at least one fragment is on disk: a recording as it is left when cut off.
    static func fragmentedMov(at url: URL, cutCopy: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.movieFragmentInterval = CMTime(seconds: MovieSegments.defaultSegmentSeconds, preferredTimescale: 600)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64
        ])
        input.expectsMediaDataInRealTime = true
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 64
        ])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        var copied = false
        for frame in 0..<210 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
            CVPixelBufferLockBaseAddress(buffer!, [])
            let base = CVPixelBufferGetBaseAddress(buffer!)!.assumingMemoryBound(to: UInt8.self)
            for i in 0..<CVPixelBufferGetDataSize(buffer!) { base[i] = UInt8(truncatingIfNeeded: i &* 7 &+ frame &* 13) }
            CVPixelBufferUnlockBaseAddress(buffer!, [])
            adaptor.append(buffer!, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30))
            // At 5 s the first fragment has been handed over; wait for it to reach the disk.
            if frame == 150 {
                for _ in 0..<200 where !copied {
                    try? FileManager.default.removeItem(at: cutCopy)
                    try FileManager.default.copyItem(at: url, to: cutCopy)
                    copied = ((try? MovieSegments.segmentHashes(ofMovieAt: cutCopy))?.count ?? 0) >= 2
                    if !copied { try await Task.sleep(for: .milliseconds(20)) }
                }
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        if let error = writer.error { throw error }
        guard copied else { throw CocoaError(.fileReadCorruptFile) }
    }
}

@Suite("Video segments signed with the recording")
struct VideoSegmentSigningTests {
    @Test("A finished and a cut-off recording both sign their segment hashes, which still check after signing")
    func signedSegments() async throws {
        let dir = try Fixtures.tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let full = dir.appendingPathComponent("full.mov")
        let cut = dir.appendingPathComponent("cut.mov")
        try await Fixtures.fragmentedMov(at: full, cutCopy: cut)

        let fullHashes = try MovieSegments.segmentHashes(ofMovieAt: full)
        let cutHashes = try MovieSegments.segmentHashes(ofMovieAt: cut)
        #expect(fullHashes.count == 4)              // 7 s in 2 s segments
        #expect(cutHashes.count >= 2 && cutHashes.count < 4)
        // The intact segments of the cut copy are the same media as the finished file's.
        #expect(Array(fullHashes.prefix(cutHashes.count - 1)) == Array(cutHashes.dropLast()))

        let store = try EvidenceStore(root: dir.appendingPathComponent("store"))
        let ingestor = EvidenceIngestor(store: store, signer: ProvenanceSigner(identity: try .ephemeral(), timestampAuthority: nil))
        for (file, hashes, partial) in [(full, fullHashes, false), (cut, cutHashes, true)] {
            let settings = partial ? RecordingEndedEarly.partialSettings(after: RecordingEndedEarly(reason: "Disk full", settings: ["codec": "H.264"])) : [:]
            let context = CaptureContext(capturedAt: Date(), deviceModel: "Test", systemVersion: "macOS", appVersion: "1.6", captureSettings: settings)
            let item = try await ingestor.ingest(unsignedFile: file, kind: .video, format: .quickTime, context: context)
            let signed = store.mediaURL(for: item)
            let report = try ProvenanceVerifier.verify(fileAt: signed, mimeType: item.mimeType)
            #expect(report.isIntact, "failures: \(report.failures)")
            #expect(report.rawJSON.contains(ManifestFactory.videoSegmentsAssertionLabel))
            #expect(report.signedVideoSegmentHashes == hashes)
            #expect(report.signedVideoSegmentSeconds == MovieSegments.defaultSegmentSeconds)
            // Signing moved every sample (the manifest box sits in front of them); the
            // samples themselves hash the same.
            let after = try MovieSegments.segmentHashes(ofMovieAt: signed)
            #expect(MovieSegments.compare(after, to: report.signedVideoSegmentHashes) == .intact(segments: hashes.count))

            // A changed byte in the second segment's media is pinned to that segment.
            let handle = try FileHandle(forReadingFrom: signed)
            let movie = try MovieSegments.Movie.read(handle, size: try handle.seekToEnd())
            try handle.close()
            let video = try #require(movie.tracks.first { !$0.samples.isEmpty })
            let sample = try #require(video.samples.first { $0.time / UInt64(2 * Double(video.timescale)) == 1 && $0.size > 8 })
            var bytes = try Data(contentsOf: signed)
            bytes[Int(sample.offset) + 4] ^= 0xFF
            let tampered = dir.appendingPathComponent("tampered-\(partial).mov")
            try bytes.write(to: tampered)
            let changed = try MovieSegments.segmentHashes(ofMovieAt: tampered)
            #expect(MovieSegments.compare(changed, to: report.signedVideoSegmentHashes) == .tampered(mismatchedSegments: [1], totalSegments: hashes.count))

            // The signature fails on the changed media, but the signed list still stands, so
            // the inspector can say which span changed.
            let tamperedReport = try ProvenanceVerifier.verify(fileAt: tampered, mimeType: item.mimeType)
            #expect(!tamperedReport.isIntact)
            #expect(tamperedReport.trustedVideoSegmentHashes == hashes, "failures: \(tamperedReport.failures.map(\.code))")
        }
    }

    @Test("A segment list is relied on only when nothing but the media's hash failed")
    func trustedList() {
        var report = VerificationReport(state: .valid, failures: [], informational: [], rawJSON: "")
        #expect(report.trustedVideoSegmentHashes == nil)
        report.signedVideoSegmentHashes = ["aa", "bb"]
        #expect(report.trustedVideoSegmentHashes == ["aa", "bb"])
        report.state = .invalid
        report.failures = [.init(code: "assertion.bmffHash.mismatch")]
        #expect(report.trustedVideoSegmentHashes == ["aa", "bb"])
        report.failures.append(.init(code: "claimSignature.mismatch"))
        #expect(report.trustedVideoSegmentHashes == nil)
        report.failures = [.init(code: "assertion.hashedURI.mismatch")]
        #expect(report.trustedVideoSegmentHashes == nil)
        report.failures = []
        #expect(report.trustedVideoSegmentHashes == nil)
    }

    @Test("Photos and audio carry no video segment assertion")
    func onlyVideo() throws {
        let context = CaptureContext(capturedAt: Date(), deviceModel: "T", systemVersion: "1", appVersion: "1")
        let manifest = try ManifestFactory.manifestJSON(kind: .photo, format: .jpeg, title: "t", context: context)
        #expect(!manifest.contains(ManifestFactory.videoSegmentsAssertionLabel))
    }
}
