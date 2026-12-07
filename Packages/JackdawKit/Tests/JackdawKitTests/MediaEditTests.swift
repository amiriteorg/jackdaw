import AVFoundation
import Foundation
import Testing
@testable import JackdawKit

@Suite("Trimmed, muted and clean copies")
struct MediaEditTests {
    /// A 16-bit mono WAV at 1 kHz: sample i holds i + 1 (never 0), with a LIST chunk ahead of
    /// the data, standing in for metadata that must not reach the copy.
    func wav(seconds: Int, at url: URL) throws {
        let frames = seconds * 1000
        var samples = Data()
        for i in 0..<frames { withUnsafeBytes(of: Int16(i % 30_000 + 1).littleEndian) { samples.append(contentsOf: $0) } }
        func u32(_ v: Int) -> Data { withUnsafeBytes(of: UInt32(v).littleEndian) { Data($0) } }
        func u16(_ v: Int) -> Data { withUnsafeBytes(of: UInt16(v).littleEndian) { Data($0) } }
        let fmt = u16(1) + u16(1) + u32(1000) + u32(2000) + u16(2) + u16(16)
        let list = Data("INFOICMT".utf8) + u32(8) + Data("secret!!".utf8)
        var body = Data("WAVE".utf8)
        body += Data("fmt ".utf8) + u32(fmt.count) + fmt
        body += Data("LIST".utf8) + u32(list.count) + list
        body += Data("data".utf8) + u32(samples.count) + samples
        try (Data("RIFF".utf8) + u32(body.count) + body).write(to: url)
    }

    func samples(_ url: URL) throws -> [Int16] {
        let data = try Data(contentsOf: url)
        let range = try #require(data.range(of: Data("data".utf8)))
        let start = range.upperBound + 4
        return stride(from: start, to: data.count - 1, by: 2).map {
            Int16(bitPattern: UInt16(data[$0]) | UInt16(data[$0 + 1]) << 8)
        }
    }

    @Test("A WAV copy keeps only the chosen stretch, and only fmt and data chunks")
    func trim() throws {
        let dir = try Fixtures.tempDirectory()
        let source = dir.appendingPathComponent("in.wav"), copy = dir.appendingPathComponent("out.wav")
        try wav(seconds: 10, at: source)
        let length = try AudioEditor.copyWAV(from: source, to: copy, keep: 2.0..<5.5)
        #expect(abs(length - 3.5) < 0.001)
        let out = try samples(copy)
        #expect(out.count == 3500)
        #expect(out.first == 2001)
        #expect(out.last == 5500)
        let bytes = try Data(contentsOf: copy)
        #expect(bytes.range(of: Data("LIST".utf8)) == nil)
        #expect(bytes.range(of: Data("secret".utf8)) == nil)
        // A player reads it as 3.5 s.
        let file = try AVAudioFile(forReading: copy)
        #expect(file.length == 3500)
    }

    @Test("Muted stretches are silence; the rest is untouched")
    func mute() throws {
        let dir = try Fixtures.tempDirectory()
        let source = dir.appendingPathComponent("in.wav"), copy = dir.appendingPathComponent("out.wav")
        try wav(seconds: 4, at: source)
        let length = try AudioEditor.copyWAV(from: source, to: copy, keep: nil, mute: [1.0..<1.5, 3.9..<9])
        #expect(abs(length - 4) < 0.001)
        let out = try samples(copy)
        #expect(out.count == 4000)
        #expect(out[999] == 1000 && out[1000] == 0 && out[1499] == 0 && out[1500] == 1501)
        #expect(out[3899] == 3900 && out[3900] == 0 && out[3999] == 0)
    }

    @Test("Two WAVs in the same format join into one: the first's samples, then the second's")
    func join() throws {
        let dir = try Fixtures.tempDirectory()
        let a = dir.appendingPathComponent("a.wav"), b = dir.appendingPathComponent("b.wav"), out = dir.appendingPathComponent("ab.wav")
        try wav(seconds: 2, at: a)
        try wav(seconds: 3, at: b)
        let length = try AudioEditor.joinWAV(a, b, to: out)
        #expect(abs(length - 5) < 0.001)
        let samples = try samples(out)
        #expect(samples.count == 5000)
        #expect(samples[1999] == 2000 && samples[2000] == 1 && samples[4999] == 3000)
        #expect(try AVAudioFile(forReading: out).length == 5000)
    }

    @Test("WAVs in different formats are not joined")
    func joinMismatch() throws {
        let dir = try Fixtures.tempDirectory()
        let a = dir.appendingPathComponent("a.wav"), b = dir.appendingPathComponent("b.wav")
        try wav(seconds: 1, at: a)
        try Fixtures.wav(at: b)  // 48 kHz 24-bit
        #expect(throws: AudioEditor.EditError.formatsDiffer) {
            try AudioEditor.joinWAV(a, b, to: dir.appendingPathComponent("ab.wav"))
        }
    }

    @Test("Ranges outside the recording are refused")
    func badRange() throws {
        let dir = try Fixtures.tempDirectory()
        let source = dir.appendingPathComponent("in.wav")
        try wav(seconds: 2, at: source)
        #expect(throws: AudioEditor.EditError.emptyRange) {
            try AudioEditor.copyWAV(from: source, to: dir.appendingPathComponent("a.wav"), keep: 3..<4)
        }
        #expect(throws: AudioEditor.EditError.emptyRange) {
            try AudioEditor.copyWAV(from: source, to: dir.appendingPathComponent("b.wav"), keep: 1..<1)
        }
    }

    /// A 3 s H.264 movie at 10 fps carrying a location, as a camera would write it.
    func movie(at url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let location = AVMutableMetadataItem()
        location.identifier = .quickTimeMetadataLocationISO6709
        location.value = "+52.5200+013.4050/" as NSString
        location.dataType = kCMMetadataBaseDataType_UTF8 as String
        writer.metadata = [location]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 64
        ])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for i in 0..<30 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
            adaptor.append(buffer!, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 10))
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: 30, timescale: 10))
        await writer.finishWriting()
        #expect(writer.status == .completed)
    }

    @Test("A movie copy keeps the chosen stretch and drops the location")
    func movieCopy() async throws {
        let dir = try Fixtures.tempDirectory()
        let source = dir.appendingPathComponent("in.mov"), copy = dir.appendingPathComponent("out.mov")
        try await movie(at: source)
        let before = try await AVURLAsset(url: source).load(.metadata)
        #expect(before.contains { $0.identifier == .quickTimeMetadataLocationISO6709 })

        let length = try await VideoEditor.copyMovie(from: source, to: copy, keep: 1.0..<2.5)
        #expect(length > 1.2 && length < 1.8)  // passthrough cuts on frames, so close to 1.5 s
        let after = try await AVURLAsset(url: copy).load(.metadata)
        #expect(!after.contains { $0.identifier == .quickTimeMetadataLocationISO6709 })
        #expect(try Data(contentsOf: copy).range(of: Data("+52.5200".utf8)) == nil)
    }
}
