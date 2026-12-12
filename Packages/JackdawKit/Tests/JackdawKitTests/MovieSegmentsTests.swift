import CryptoKit
import Foundation
import Testing
@testable import JackdawCore

/// Builds QuickTime/MPEG-4 files box by box, so the segment hashes are checked against
/// layouts written on purpose: plain, moved by an inserted box (as C2PA signing does),
/// fragmented the way AVFoundation writes it, and cut off mid-fragment.
enum SyntheticMovie {
    struct Sample {
        var bytes: [UInt8]
        var duration: UInt32
    }

    struct Track {
        var id: UInt32
        var timescale: UInt32
        /// Samples in the movie header's own tables.
        var samples: [Sample]
        /// Samples in each later fragment.
        var fragments: [[Sample]] = []
    }

    static func u32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8(v >> 16 & 0xff), UInt8(v >> 8 & 0xff), UInt8(v & 0xff)] }
    static func u64(_ v: UInt64) -> [UInt8] { u32(UInt32(v >> 32)) + u32(UInt32(v & 0xffff_ffff)) }
    static func box(_ type: String, _ payload: [UInt8]) -> [UInt8] { u32(UInt32(8 + payload.count)) + Array(type.utf8) + payload }
    static func full(_ type: String, version: UInt8 = 0, flags: UInt32 = 0, _ payload: [UInt8]) -> [UInt8] {
        box(type, [version] + Array(u32(flags).dropFirst()) + payload)
    }

    static let ftyp = box("ftyp", Array("qt  ".utf8) + u32(0) + Array("qt  ".utf8))
    /// Stands in for the C2PA manifest box signing puts after `ftyp`.
    static func manifestBox(_ size: Int) -> [UInt8] { box("uuid", [UInt8](repeating: 0xC2, count: size - 8)) }

    static func moov(_ tracks: [Track], offsets: [[UInt64]], wide: Bool, fragmented: Bool, perChunk: Int) -> [UInt8] {
        var traks: [UInt8] = []
        for (track, chunkOffsets) in zip(tracks, offsets) {
            let samples = track.samples
            let stsz = full("stsz", u32(0) + u32(UInt32(samples.count)) + samples.flatMap { u32(UInt32($0.bytes.count)) })
            let stts = full("stts", u32(UInt32(samples.count)) + samples.flatMap { u32(1) + u32($0.duration) })
            let stsc = samples.isEmpty ? full("stsc", u32(0)) : full("stsc", u32(1) + u32(1) + u32(UInt32(perChunk)) + u32(1))
            let stco = wide
                ? full("co64", u32(UInt32(chunkOffsets.count)) + chunkOffsets.flatMap { u64($0) })
                : full("stco", u32(UInt32(chunkOffsets.count)) + chunkOffsets.flatMap { u32(UInt32($0)) })
            let stbl = box("stbl", full("stsd", u32(0)) + stts + stsc + stsz + stco)
            let mdhd = full("mdhd", u32(0) + u32(0) + u32(track.timescale) + u32(0) + u32(0))
            let tkhd = full("tkhd", flags: 3, u32(0) + u32(0) + u32(track.id) + [UInt8](repeating: 0, count: 68))
            traks += box("trak", tkhd + box("mdia", mdhd + box("minf", stbl)))
        }
        let mvex = fragmented ? box("mvex", tracks.flatMap { full("trex", u32($0.id) + u32(1) + u32(0) + u32(0) + u32(0)) }) : []
        return box("moov", full("mvhd", [UInt8](repeating: 0, count: 96)) + traks + mvex)
    }

    /// A finished movie: one `mdat` holding every track's samples, then the header. Chunks of
    /// `perChunk` samples, each track's chunks together. `prefix` goes after `ftyp`.
    static func plain(_ tracks: [Track], prefix: [UInt8] = [], wide: Bool = false, perChunk: Int = 4) -> [UInt8] {
        let payload = tracks.flatMap { $0.samples.flatMap(\.bytes) }
        var at = UInt64(ftyp.count + prefix.count + 8)
        var offsets: [[UInt64]] = []
        for track in tracks {
            var chunks: [UInt64] = []
            for (i, sample) in track.samples.enumerated() {
                if i % perChunk == 0 { chunks.append(at) }
                at += UInt64(sample.bytes.count)
            }
            offsets.append(chunks)
        }
        return ftyp + prefix + box("mdat", payload) + moov(tracks, offsets: offsets, wide: wide, fragmented: false, perChunk: perChunk)
    }

    /// AVFoundation's fragmented layout: the first stretch's data, the header describing it,
    /// then for each fragment its data followed by the `moof` describing it, with absolute
    /// base offsets. `cutTail` adds a last `mdat` whose `moof` was never written and whose
    /// size runs past the end, as when a recording is cut off.
    static func fragmented(_ tracks: [Track], prefix: [UInt8] = [], cutTail: Bool = false) -> [UInt8] {
        var file = ftyp + prefix
        var at = UInt64(file.count + 8)
        var offsets: [[UInt64]] = []
        for track in tracks {
            var chunks: [UInt64] = []
            for (i, sample) in track.samples.enumerated() {
                if i % 4 == 0 { chunks.append(at) }
                at += UInt64(sample.bytes.count)
            }
            offsets.append(chunks)
        }
        file += box("mdat", tracks.flatMap { $0.samples.flatMap(\.bytes) })
        file += moov(tracks, offsets: offsets, wide: false, fragmented: true, perChunk: 4)
        let count = tracks.map(\.fragments.count).max() ?? 0
        for f in 0..<count {
            let mdatStart = UInt64(file.count)
            var data: [UInt8] = []
            var trafs: [UInt8] = []
            for track in tracks where f < track.fragments.count {
                let samples = track.fragments[f]
                let base = mdatStart + 8 + UInt64(data.count)
                data += samples.flatMap(\.bytes)
                let tfhd = full("tfhd", flags: 0x1, u32(track.id) + u64(base))
                let trun = full("trun", flags: 0x301, u32(UInt32(samples.count)) + u32(0) + samples.flatMap { u32($0.duration) + u32(UInt32($0.bytes.count)) })
                trafs += box("traf", tfhd + trun)
            }
            file += box("mdat", data)
            file += box("moof", full("mfhd", u32(UInt32(f + 1))) + trafs)
        }
        if cutTail {
            file += u32(1_000_000) + Array("mdat".utf8) + [UInt8](repeating: 0x5A, count: 300)
        }
        return file
    }

    /// The standard fragmented layout: `moof` before its `mdat`, offsets counted from the
    /// `moof` (default-base-is-moof) and each fragment's decode time given in `tfdt`.
    static func moofRelative(_ tracks: [Track]) -> [UInt8] {
        var file = ftyp + moov(tracks, offsets: tracks.map { _ in [] }, wide: false, fragmented: true, perChunk: 1)
        var times = [UInt64](repeating: 0, count: tracks.count)
        let count = tracks.map(\.fragments.count).max() ?? 0
        for f in 0..<count {
            // Two passes: the moof's size decides where its data starts.
            func build(dataStart: Int) -> ([UInt8], [UInt8]) {
                var trafs: [UInt8] = []
                var data: [UInt8] = []
                for (t, track) in tracks.enumerated() where f < track.fragments.count {
                    let samples = track.fragments[f]
                    let tfhd = full("tfhd", flags: 0x20000, u32(track.id))
                    let tfdt = full("tfdt", version: 1, u64(times[t]))
                    let trun = full("trun", flags: 0x301, u32(UInt32(samples.count)) + u32(UInt32(dataStart + data.count))
                                    + samples.flatMap { u32($0.duration) + u32(UInt32($0.bytes.count)) })
                    trafs += box("traf", tfhd + tfdt + trun)
                    data += samples.flatMap(\.bytes)
                }
                return (box("moof", full("mfhd", u32(UInt32(f + 1))) + trafs), data)
            }
            let size = build(dataStart: 0).0.count
            let (moof, data) = build(dataStart: size + 8)
            file += moof + box("mdat", data)
            for (t, track) in tracks.enumerated() where f < track.fragments.count {
                times[t] += track.fragments[f].reduce(0) { $0 + UInt64($1.duration) }
            }
        }
        return file
    }

    /// Samples with distinct bytes: `count` of them, each `duration` long.
    static func samples(_ count: Int, duration: UInt32, size: Int, seed: UInt8) -> [Sample] {
        (0..<count).map { i in Sample(bytes: (0..<(size + i % 5)).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ i &* 7) ^ seed }, duration: duration) }
    }

    /// What the hashes must be, worked out from the samples rather than the file: per segment,
    /// SHA-256 over each track's samples in that span, track by track.
    static func expected(_ tracks: [Track], seconds: Double = 2) -> [String] {
        var segments: [[UInt8]] = []
        for track in tracks {
            var time: UInt64 = 0
            let ticks = UInt64(seconds * Double(track.timescale))
            for sample in track.samples + track.fragments.flatMap({ $0 }) {
                let index = Int(time / ticks)
                while segments.count <= index { segments.append([]) }
                segments[index] += sample.bytes
                time += UInt64(sample.duration)
            }
        }
        return segments.map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() }
    }

    static func write(_ bytes: [UInt8], in dir: URL, _ name: String) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try Data(bytes).write(to: url)
        return url
    }
}

@Suite("Video segment integrity")
struct MovieSegmentsTests {
    let dir: URL
    init() throws { dir = try Fixtures.tempDirectory() }

    /// 5 s of 30 fps video (timescale 600) and 48 kHz AAC-sized packets (1024 per packet).
    var tracks: [SyntheticMovie.Track] {
        [SyntheticMovie.Track(id: 1, timescale: 600, samples: SyntheticMovie.samples(150, duration: 20, size: 40, seed: 0x11)),
         SyntheticMovie.Track(id: 2, timescale: 48_000, samples: SyntheticMovie.samples(235, duration: 1024, size: 12, seed: 0x22))]
    }

    /// The same, as a first stretch of 1 s plus two 2-second fragments.
    var fragmentedTracks: [SyntheticMovie.Track] {
        let video = SyntheticMovie.samples(150, duration: 20, size: 40, seed: 0x11)
        let audio = SyntheticMovie.samples(234, duration: 1024, size: 12, seed: 0x22)
        return [SyntheticMovie.Track(id: 1, timescale: 600, samples: Array(video[0..<30]),
                                     fragments: [Array(video[30..<90]), Array(video[90..<150])]),
                SyntheticMovie.Track(id: 2, timescale: 48_000, samples: Array(audio[0..<47]),
                                     fragments: [Array(audio[47..<141]), Array(audio[141..<234])])]
    }

    @Test("Each segment hashes every track's samples in its span, track by track")
    func plainMovie() throws {
        let url = try SyntheticMovie.write(SyntheticMovie.plain(tracks), in: dir, "plain.mov")
        let hashes = try MovieSegments.segmentHashes(ofMovieAt: url)
        #expect(hashes.count == 3)
        #expect(hashes == SyntheticMovie.expected(tracks))
    }

    @Test("Moving the media behind an inserted box, as signing does, keeps every hash")
    func survivesInsertedBox() throws {
        let before = try MovieSegments.segmentHashes(ofMovieAt: SyntheticMovie.write(SyntheticMovie.plain(tracks), in: dir, "a.mov"))
        let moved = SyntheticMovie.plain(tracks, prefix: SyntheticMovie.manifestBox(14_083))
        #expect(try MovieSegments.segmentHashes(ofMovieAt: SyntheticMovie.write(moved, in: dir, "b.mov")) == before)
        // 64-bit chunk offsets and other chunking read the same samples.
        let wide = SyntheticMovie.plain(tracks, prefix: SyntheticMovie.manifestBox(64), wide: true, perChunk: 7)
        #expect(try MovieSegments.segmentHashes(ofMovieAt: SyntheticMovie.write(wide, in: dir, "c.mov")) == before)
    }

    @Test("A fragmented recording hashes its first stretch and every fragment, and survives signing")
    func fragmented() throws {
        let url = try SyntheticMovie.write(SyntheticMovie.fragmented(fragmentedTracks), in: dir, "frag.mov")
        let hashes = try MovieSegments.segmentHashes(ofMovieAt: url)
        #expect(hashes == SyntheticMovie.expected(fragmentedTracks))
        #expect(hashes.count == 3)
        let moved = SyntheticMovie.fragmented(fragmentedTracks, prefix: SyntheticMovie.manifestBox(14_083))
        #expect(try MovieSegments.segmentHashes(ofMovieAt: SyntheticMovie.write(moved, in: dir, "frag2.mov")) == hashes)
    }

    @Test("A recording cut off mid-fragment hashes what its fragments describe")
    func cutOff() throws {
        let url = try SyntheticMovie.write(SyntheticMovie.fragmented(fragmentedTracks, cutTail: true), in: dir, "cut.mov")
        #expect(try MovieSegments.segmentHashes(ofMovieAt: url) == SyntheticMovie.expected(fragmentedTracks))
    }

    @Test("Fragments that count from their moof and carry their decode time read the same")
    func moofRelative() throws {
        var tracks = fragmentedTracks
        // All of it in fragments: the header describes no samples.
        for i in tracks.indices { tracks[i].fragments.insert(tracks[i].samples, at: 0); tracks[i].samples = [] }
        let url = try SyntheticMovie.write(SyntheticMovie.moofRelative(tracks), in: dir, "rel.mp4")
        #expect(try MovieSegments.segmentHashes(ofMovieAt: url) == SyntheticMovie.expected(tracks))
    }

    @Test("One changed byte names its segment and no other")
    func tamperLocated() throws {
        var bytes = SyntheticMovie.plain(tracks)
        let url = try SyntheticMovie.write(bytes, in: dir, "t.mov")
        let signed = try MovieSegments.segmentHashes(ofMovieAt: url)
        // Video sample 70 (2.33 s) sits in the second segment.
        let offset = SyntheticMovie.ftyp.count + 8 + tracks[0].samples[0..<70].reduce(0) { $0 + $1.bytes.count } + 3
        bytes[offset] ^= 0xFF
        let changed = try MovieSegments.segmentHashes(ofMovieAt: SyntheticMovie.write(bytes, in: dir, "t2.mov"))
        #expect(MovieSegments.compare(changed, to: signed) == .tampered(mismatchedSegments: [1], totalSegments: 3))
        #expect(MovieSegments.compare(signed, to: signed) == .intact(segments: 3))
        #expect(MovieSegments.compare(Array(signed.prefix(2)), to: signed) == .segmentCountChanged(expected: 3, actual: 2))
    }

    @Test("Files that aren't movies, or whose tables lie, are refused rather than trusted")
    func crafted() throws {
        let notMovie = try SyntheticMovie.write(SyntheticMovie.ftyp + SyntheticMovie.box("mdat", [1, 2, 3]), in: dir, "n.mov")
        #expect(throws: MovieSegments.Failure.notAMovie) { try MovieSegments.segmentHashes(ofMovieAt: notMovie) }
        let empty = try SyntheticMovie.write([], in: dir, "e.mov")
        #expect(throws: MovieSegments.Failure.notAMovie) { try MovieSegments.segmentHashes(ofMovieAt: empty) }

        // A sample table that points past the end of the file.
        var track = tracks[0]
        track.samples = Array(track.samples.prefix(10))
        var bytes = SyntheticMovie.plain([track])
        let stco = bytes.indices.first { bytes[$0..<min($0 + 4, bytes.count)] == ArraySlice("stco".utf8) }!
        bytes.replaceSubrange(stco + 12..<stco + 16, with: SyntheticMovie.u32(0x7fff_0000))
        let outside = try SyntheticMovie.write(bytes, in: dir, "o.mov")
        #expect(throws: MovieSegments.Failure.sampleOutsideFile) { try MovieSegments.segmentHashes(ofMovieAt: outside) }

        // A sample count far larger than the table that should hold it.
        var lying = SyntheticMovie.plain([track])
        let stsz = lying.indices.first { lying[$0..<min($0 + 4, lying.count)] == ArraySlice("stsz".utf8) }!
        lying.replaceSubrange(stsz + 12..<stsz + 16, with: SyntheticMovie.u32(4_000_000))
        let huge = try SyntheticMovie.write(lying, in: dir, "h.mov")
        #expect(throws: MovieSegments.Failure.self) { try MovieSegments.segmentHashes(ofMovieAt: huge) }

        // A child box that claims to be larger than the header around it.
        var nested = SyntheticMovie.plain([track])
        let trak = nested.indices.first { nested[$0..<min($0 + 4, nested.count)] == ArraySlice("trak".utf8) }!
        nested.replaceSubrange(trak - 4..<trak, with: SyntheticMovie.u32(0x00ff_ffff))
        let broken = try SyntheticMovie.write(nested, in: dir, "b.mov")
        #expect(throws: MovieSegments.Failure.malformed("box larger than its parent")) { try MovieSegments.segmentHashes(ofMovieAt: broken) }

        // Offsets and times from the file near the top of their range: refused, not a crash
        // (the sums used to overflow and trap, closing the app from Verify).
        func patched(_ bytes: [UInt8], _ type: String, at offset: Int, _ value: [UInt8]) -> [UInt8] {
            var out = bytes
            let found = out.indices.first { out[$0..<min($0 + 4, out.count)] == ArraySlice(type.utf8) }!
            out.replaceSubrange(found + offset..<found + offset + value.count, with: value)
            return out
        }
        let fragments = SyntheticMovie.fragmented(fragmentedTracks)
        // tfhd base-data-offset (after version/flags and the track id) near UInt64.max, and a
        // positive trun data offset on top of it.
        let farBase = patched(patched(fragments, "tfhd", at: 12, SyntheticMovie.u64(0xFFFF_FFFF_FFFF_FFF0)),
                              "trun", at: 12, SyntheticMovie.u32(0x100))
        #expect(throws: MovieSegments.Failure.self) {
            try MovieSegments.segmentHashes(ofMovieAt: SyntheticMovie.write(farBase, in: dir, "far.mov"))
        }
        // A tfdt (version 1) decode time near UInt64.max, so adding sample durations overflows.
        let late = patched(SyntheticMovie.moofRelative(fragmentedTracks), "tfdt", at: 8, SyntheticMovie.u64(UInt64.max - 5))
        #expect(throws: MovieSegments.Failure.self) {
            try MovieSegments.segmentHashes(ofMovieAt: SyntheticMovie.write(late, in: dir, "late.mov"))
        }

        // A movie with no samples has no segments.
        var silent = tracks[0]
        silent.samples = []
        #expect(try MovieSegments.segmentHashes(ofMovieAt: SyntheticMovie.write(SyntheticMovie.plain([silent]), in: dir, "s.mov")).isEmpty)
    }
}
