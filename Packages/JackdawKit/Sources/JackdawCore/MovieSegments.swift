import CryptoKit
import Foundation

/// Per-segment SHA-256 digests of a QuickTime or MPEG-4 movie's media samples.
///
/// The video counterpart of the WAV chunk hashes: a list signed into the manifest that lets a
/// reader see which spans of a recording are exactly as captured, and pinpoint a span that
/// is not. A recording cut off early (the movie output writes fragments every couple of
/// seconds) is hashed as far as its fragments describe it, so its intact spans still check.
///
/// What is hashed is the samples, not byte ranges of the file. Signing embeds a C2PA box near
/// the start of the file and moves everything after it, rewriting the chunk and fragment
/// offsets to match; a digest of file offsets would break, a digest of the samples the
/// offsets point to does not. Each sample is found through the sample tables (`stsz`,
/// `stsc`, `stco`/`co64`, `stts`) of every track in the movie header, then through each
/// top-level movie fragment (`moof`: `tfhd`, `tfdt`, `trun`, with the `trex` defaults).
///
/// Segment *k* holds every sample whose decode time, in its own track's timescale, falls in
/// [k·s, (k+1)·s) for segment length *s*. Its digest is SHA-256 over the bytes of those
/// samples, track by track in the order the tracks appear in the movie header, each track's
/// samples in decode order. Spelled out so anyone can check the hashes without this code.
public enum MovieSegments {
    /// The span each digest covers; the camera writes fragments at the same interval.
    public static let defaultSegmentSeconds: Double = 2
    /// Names the hashing rule above; signed beside the digests.
    public static let scheme = "SHA-256 over the samples of each track (track order, then decode order) whose decode time falls in each segment"

    /// More samples than a day of 60 fps video with sound; a file claiming more is crafted.
    static let maxSamples = 12_000_000
    /// About four and a half days of 2-second segments.
    static let maxSegments = 200_000
    /// The movie header of an hour of video is a few megabytes; this is far beyond that.
    static let maxHeaderBytes: UInt64 = 128 << 20

    public enum Failure: Error, Equatable, Sendable {
        /// No movie header box: not a QuickTime or MPEG-4 movie.
        case notAMovie
        /// A box or table that can't be read as written.
        case malformed(String)
        /// More samples, segments or header than any recording has.
        case tooLarge
        /// A sample table points past the end of the file.
        case sampleOutsideFile
    }

    public enum Verification: Equatable, Sendable {
        case intact(segments: Int)
        case tampered(mismatchedSegments: [Int], totalSegments: Int)
        case segmentCountChanged(expected: Int, actual: Int)

        public var isIntact: Bool {
            if case .intact = self { return true }
            return false
        }
    }

    /// One lowercase hex SHA-256 per segment of `segmentSeconds`; empty for a movie with no
    /// samples. Throws ``Failure`` for a file that isn't a movie or whose tables can't be read.
    public static func segmentHashes(ofMovieAt url: URL, segmentSeconds: Double = defaultSegmentSeconds) throws -> [String] {
        guard segmentSeconds > 0, segmentSeconds.isFinite else { return [] }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let size = try file.seekToEnd()
        let movie = try Movie.read(file, size: size)
        let segments = try runs(of: movie, segmentSeconds: segmentSeconds)
        return try segments.map { try digest($0, in: file, size: size) }
    }

    /// Compares digests just taken with those signed.
    public static func compare(_ actual: [String], to expected: [String]) -> Verification {
        guard actual.count == expected.count else {
            return .segmentCountChanged(expected: expected.count, actual: actual.count)
        }
        let mismatched = actual.indices.filter { actual[$0] != expected[$0] }
        return mismatched.isEmpty ? .intact(segments: actual.count) : .tampered(mismatchedSegments: mismatched, totalSegments: actual.count)
    }

    // MARK: - Segments

    /// A stretch of bytes hashed as one read.
    struct Run: Equatable {
        var offset: UInt64
        var length: UInt64
    }

    /// The byte runs of each segment, in hashing order.
    static func runs(of movie: Movie, segmentSeconds: Double) throws -> [[Run]] {
        var segments: [[Run]] = []
        for track in movie.tracks where !track.samples.isEmpty {
            let ticks = max(1, UInt64((segmentSeconds * Double(track.timescale)).rounded()))
            for sample in track.samples where sample.size > 0 {
                let index = sample.time / ticks
                guard index < UInt64(maxSegments) else { throw Failure.tooLarge }
                let segment = Int(index)
                if segment >= segments.count { segments.append(contentsOf: Array(repeating: [], count: segment - segments.count + 1)) }
                // Neighbouring samples are read as one: the bytes hashed are the same.
                if let last = segments[segment].last, last.offset.addingReportingOverflow(last.length) == (sample.offset, false) {
                    segments[segment][segments[segment].count - 1].length += UInt64(sample.size)
                } else {
                    segments[segment].append(Run(offset: sample.offset, length: UInt64(sample.size)))
                }
            }
        }
        return segments
    }

    private static func digest(_ runs: [Run], in file: FileHandle, size: UInt64) throws -> String {
        var hasher = SHA256()
        for run in runs {
            guard run.offset <= size, run.length <= size - run.offset else { throw Failure.sampleOutsideFile }
            try file.seek(toOffset: run.offset)
            var left = run.length
            while left > 0 {
                let slice = Int(min(left, 1 << 20))
                guard let block = try file.read(upToCount: slice), block.count == slice else { throw Failure.sampleOutsideFile }
                hasher.update(data: block)
                left -= UInt64(slice)
            }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Movie structure

    struct Sample: Equatable {
        var offset: UInt64
        var size: UInt32
        /// Decode time in the track's timescale, from the start of the track's media.
        var time: UInt64
    }

    struct Track {
        var id: UInt32
        var timescale: UInt32
        var samples: [Sample] = []
        /// Decode time just after the last sample so far, where a fragment without `tfdt` starts.
        var end: UInt64 = 0
    }

    /// Defaults a track's fragments fall back on (`trex`).
    struct FragmentDefaults {
        var duration: UInt32 = 0
        var size: UInt32 = 0
    }

    struct Movie {
        var tracks: [Track]
        var defaults: [UInt32: FragmentDefaults] = [:]

        static func read(_ file: FileHandle, size: UInt64) throws -> Movie {
            var moov: [UInt8]?
            var moofs: [(offset: UInt64, bytes: [UInt8])] = []
            var offset: UInt64 = 0
            while size >= 8, offset <= size - 8 {
                try file.seek(toOffset: offset)
                guard let head = try file.read(upToCount: 16), head.count >= 8 else { break }
                let header = Array(head)
                var boxSize = UInt64(Bytes.u32(header, 0))
                let type = Bytes.fourCC(header, 4)
                var headerLength: UInt64 = 8
                if boxSize == 1 {
                    guard header.count == 16 else { break }
                    boxSize = Bytes.u64(header, 8)
                    headerLength = 16
                } else if boxSize == 0 {
                    boxSize = size - offset
                }
                // A box running past the end is the tail of a recording cut off mid-write:
                // nothing describes it, so nothing after it can be hashed.
                guard boxSize >= headerLength, boxSize <= size - offset else { break }
                if type == "moov" || type == "moof" {
                    guard boxSize <= maxHeaderBytes else { throw Failure.tooLarge }
                    try file.seek(toOffset: offset)
                    guard let body = try file.read(upToCount: Int(boxSize)), UInt64(body.count) == boxSize else { break }
                    if type == "moov" {
                        guard moov == nil else { throw Failure.malformed("two movie headers") }
                        moov = Array(body)
                    } else {
                        moofs.append((offset, Array(body)))
                    }
                }
                offset += boxSize
            }
            guard let moov else { throw Failure.notAMovie }
            var movie = try parseHeader(moov)
            for moof in moofs { try movie.addFragment(moof.bytes, at: moof.offset) }
            return movie
        }

        /// Tracks and their samples from the movie header, and the fragment defaults.
        static func parseHeader(_ moov: [UInt8]) throws -> Movie {
            var tracks: [Track] = []
            var defaults: [UInt32: FragmentDefaults] = [:]
            let top = try Bytes.children(moov, Bytes.payload(moov, 0..<moov.count))
            for box in top {
                switch box.type {
                case "trak": tracks.append(try parseTrack(moov, box.payload))
                case "mvex":
                    for trex in try Bytes.children(moov, box.payload) where trex.type == "trex" {
                        let p = trex.payload
                        guard p.count >= 24 else { throw Failure.malformed("trex") }
                        defaults[Bytes.u32(moov, p.lowerBound + 4)] = FragmentDefaults(
                            duration: Bytes.u32(moov, p.lowerBound + 12), size: Bytes.u32(moov, p.lowerBound + 16))
                    }
                default: break
                }
            }
            guard tracks.reduce(0, { $0 + $1.samples.count }) <= maxSamples else { throw Failure.tooLarge }
            return Movie(tracks: tracks, defaults: defaults)
        }

        private static func parseTrack(_ b: [UInt8], _ range: Range<Int>) throws -> Track {
            let boxes = try Bytes.children(b, range)
            guard let tkhd = boxes.first(where: { $0.type == "tkhd" })?.payload,
                  let mdia = boxes.first(where: { $0.type == "mdia" })?.payload else { throw Failure.malformed("track without tkhd or mdia") }
            guard tkhd.count >= 4 else { throw Failure.malformed("tkhd") }
            let idAt = tkhd.lowerBound + (b[tkhd.lowerBound] == 1 ? 20 : 12)
            guard idAt + 4 <= tkhd.upperBound else { throw Failure.malformed("tkhd") }
            let id = Bytes.u32(b, idAt)

            let media = try Bytes.children(b, mdia)
            guard let mdhd = media.first(where: { $0.type == "mdhd" })?.payload, mdhd.count >= 4 else { throw Failure.malformed("mdhd") }
            let scaleAt = mdhd.lowerBound + (b[mdhd.lowerBound] == 1 ? 20 : 12)
            guard scaleAt + 4 <= mdhd.upperBound else { throw Failure.malformed("mdhd") }
            let timescale = Bytes.u32(b, scaleAt)
            guard timescale > 0 else { throw Failure.malformed("timescale 0") }
            var track = Track(id: id, timescale: timescale)

            guard let minf = media.first(where: { $0.type == "minf" })?.payload,
                  let stbl = try Bytes.children(b, minf).first(where: { $0.type == "stbl" })?.payload else { return track }
            let tables = try Bytes.children(b, stbl)
            func table(_ type: String) -> Range<Int>? { tables.first { $0.type == type }?.payload }

            guard let stsz = table("stsz") else {
                if table("stz2") != nil { throw Failure.malformed("compact sample sizes (stz2) are not read") }
                return track
            }
            let sizes = try sampleSizes(b, stsz)
            guard !sizes.isEmpty else { return track }
            guard let stsc = table("stsc"), let stts = table("stts") else { throw Failure.malformed("sample table without stsc or stts") }
            let chunks: [UInt64]
            if let stco = table("stco") { chunks = try chunkOffsets(b, stco, wide: false) }
            else if let co64 = table("co64") { chunks = try chunkOffsets(b, co64, wide: true) }
            else { throw Failure.malformed("sample table without chunk offsets") }

            let offsets = try sampleOffsets(b, stsc, chunks: chunks, sizes: sizes)
            let times = try decodeTimes(b, stts, count: sizes.count)
            track.samples.reserveCapacity(sizes.count)
            for i in sizes.indices { track.samples.append(Sample(offset: offsets[i], size: sizes[i], time: times.starts[i])) }
            track.end = times.end
            return track
        }

        private static func fullBoxEntries(_ b: [UInt8], _ p: Range<Int>, skip: Int, entrySize: Int) throws -> (count: Int, first: Int) {
            guard p.count >= 4 + skip + 4 else { throw Failure.malformed("table header") }
            let count = Int(Bytes.u32(b, p.lowerBound + 4 + skip))
            let first = p.lowerBound + 8 + skip
            // The count must fit the box: a crafted count can't make the loops run away.
            guard count <= (p.upperBound - first) / max(entrySize, 1) else { throw Failure.malformed("table count larger than its box") }
            guard count <= maxSamples else { throw Failure.tooLarge }
            return (count, first)
        }

        private static func sampleSizes(_ b: [UInt8], _ p: Range<Int>) throws -> [UInt32] {
            guard p.count >= 12 else { throw Failure.malformed("stsz") }
            let constant = Bytes.u32(b, p.lowerBound + 4)
            let count = Int(Bytes.u32(b, p.lowerBound + 8))
            guard count <= maxSamples else { throw Failure.tooLarge }
            if constant != 0 { return Array(repeating: constant, count: count) }
            guard count <= (p.count - 12) / 4 else { throw Failure.malformed("stsz count larger than its box") }
            return (0..<count).map { Bytes.u32(b, p.lowerBound + 12 + $0 * 4) }
        }

        private static func chunkOffsets(_ b: [UInt8], _ p: Range<Int>, wide: Bool) throws -> [UInt64] {
            let width = wide ? 8 : 4
            let (count, first) = try fullBoxEntries(b, p, skip: 0, entrySize: width)
            return (0..<count).map { wide ? Bytes.u64(b, first + $0 * 8) : UInt64(Bytes.u32(b, first + $0 * 4)) }
        }

        /// Places each sample in its chunk, from the sample-to-chunk runs.
        private static func sampleOffsets(_ b: [UInt8], _ p: Range<Int>, chunks: [UInt64], sizes: [UInt32]) throws -> [UInt64] {
            let (count, first) = try fullBoxEntries(b, p, skip: 0, entrySize: 12)
            var offsets: [UInt64] = []
            offsets.reserveCapacity(sizes.count)
            for entry in 0..<count where offsets.count < sizes.count {
                let at = first + entry * 12
                let firstChunk = Int(Bytes.u32(b, at))
                let perChunk = Int(Bytes.u32(b, at + 4))
                let nextFirst = entry + 1 < count ? Int(Bytes.u32(b, at + 12)) : chunks.count + 1
                guard firstChunk >= 1, nextFirst > firstChunk, nextFirst <= chunks.count + 1 else { throw Failure.malformed("stsc runs") }
                for chunk in firstChunk..<nextFirst where offsets.count < sizes.count {
                    var offset = chunks[chunk - 1]
                    for _ in 0..<perChunk where offsets.count < sizes.count {
                        offsets.append(offset)
                        offset = try offset.adding(UInt64(sizes[offsets.count - 1]), "chunk offset past the end of the range")
                    }
                }
            }
            guard offsets.count == sizes.count else { throw Failure.malformed("chunks hold fewer samples than stsz lists") }
            return offsets
        }

        private static func decodeTimes(_ b: [UInt8], _ p: Range<Int>, count samples: Int) throws -> (starts: [UInt64], end: UInt64) {
            let (count, first) = try fullBoxEntries(b, p, skip: 0, entrySize: 8)
            var starts: [UInt64] = []
            starts.reserveCapacity(samples)
            var time: UInt64 = 0
            for entry in 0..<count where starts.count < samples {
                let run = Int(Bytes.u32(b, first + entry * 8))
                let delta = UInt64(Bytes.u32(b, first + entry * 8 + 4))
                for _ in 0..<min(run, samples - starts.count) {
                    starts.append(time)
                    time = try time.adding(delta, "sample times past the end of the range")
                }
            }
            guard starts.count == samples else { throw Failure.malformed("stts covers fewer samples than stsz lists") }
            return (starts, time)
        }

        /// Adds the samples one movie fragment describes. `moofOffset` is where the fragment
        /// starts in the file, which its data offsets may count from.
        mutating func addFragment(_ b: [UInt8], at moofOffset: UInt64) throws {
            var previousEnd: UInt64?
            for traf in try Bytes.children(b, Bytes.payload(b, 0..<b.count)) where traf.type == "traf" {
                let boxes = try Bytes.children(b, traf.payload)
                guard let tfhd = boxes.first(where: { $0.type == "tfhd" })?.payload, tfhd.count >= 8 else { throw Failure.malformed("traf without tfhd") }
                let flags = Bytes.u24(b, tfhd.lowerBound + 1)
                let trackID = Bytes.u32(b, tfhd.lowerBound + 4)
                guard let index = tracks.firstIndex(where: { $0.id == trackID }) else { throw Failure.malformed("fragment for an unknown track") }
                var cursor = tfhd.lowerBound + 8
                func field(_ bit: UInt32, _ width: Int) throws -> UInt64? {
                    guard flags & bit != 0 else { return nil }
                    guard cursor + width <= tfhd.upperBound else { throw Failure.malformed("tfhd") }
                    defer { cursor += width }
                    return width == 8 ? Bytes.u64(b, cursor) : UInt64(Bytes.u32(b, cursor))
                }
                let baseOffset = try field(0x1, 8)
                _ = try field(0x2, 4)                       // sample description index
                let defaultDuration = try field(0x8, 4).map { UInt32($0) } ?? defaults[trackID]?.duration ?? 0
                let defaultSize = try field(0x10, 4).map { UInt32($0) } ?? defaults[trackID]?.size ?? 0
                // The base the run offsets count from: given, the fragment's start, or (for a
                // second track in the same fragment) where the previous track's data ended.
                let base = baseOffset ?? (flags & 0x20000 != 0 ? moofOffset : previousEnd ?? moofOffset)

                var time = tracks[index].end
                if let tfdt = boxes.first(where: { $0.type == "tfdt" })?.payload {
                    guard tfdt.count >= 8 else { throw Failure.malformed("tfdt") }
                    if b[tfdt.lowerBound] == 1 {
                        guard tfdt.count >= 12 else { throw Failure.malformed("tfdt") }
                        time = Bytes.u64(b, tfdt.lowerBound + 4)
                    } else {
                        time = UInt64(Bytes.u32(b, tfdt.lowerBound + 4))
                    }
                }
                var data = base
                for trun in boxes where trun.type == "trun" {
                    let p = trun.payload
                    guard p.count >= 8 else { throw Failure.malformed("trun") }
                    let runFlags = Bytes.u24(b, p.lowerBound + 1)
                    let count = Int(Bytes.u32(b, p.lowerBound + 4))
                    var at = p.lowerBound + 8
                    if runFlags & 0x1 != 0 {
                        guard at + 4 <= p.upperBound else { throw Failure.malformed("trun") }
                        let relative = Int64(Int32(bitPattern: Bytes.u32(b, at)))
                        guard base <= UInt64(Int64.max) else { throw Failure.malformed("fragment base offset past the end of the range") }
                        let (start, overflow) = Int64(base).addingReportingOverflow(relative)
                        guard !overflow, start >= 0 else { throw Failure.malformed("trun data offset outside the file") }
                        data = UInt64(start)
                        at += 4
                    }
                    if runFlags & 0x4 != 0 { at += 4 }      // first sample flags
                    let perSample = [0x100, 0x200, 0x400, 0x800].filter { runFlags & UInt32($0) != 0 }.count * 4
                    guard at <= p.upperBound else { throw Failure.malformed("trun") }
                    // The count must fit the box; a run of samples that all take the defaults
                    // has no bytes per sample to bound it by, so it gets a fixed limit.
                    guard count <= (perSample > 0 ? (p.upperBound - at) / perSample : Self.maxSamplesPerRun)
                    else { throw Failure.malformed("trun count larger than its box") }
                    guard tracks.reduce(0, { $0 + $1.samples.count }) + count <= maxSamples else { throw Failure.tooLarge }
                    for _ in 0..<count {
                        var duration = defaultDuration, size = defaultSize
                        if runFlags & 0x100 != 0 { duration = Bytes.u32(b, at); at += 4 }
                        if runFlags & 0x200 != 0 { size = Bytes.u32(b, at); at += 4 }
                        if runFlags & 0x400 != 0 { at += 4 }
                        if runFlags & 0x800 != 0 { at += 4 }
                        tracks[index].samples.append(Sample(offset: data, size: size, time: time))
                        data = try data.adding(UInt64(size), "sample offset past the end of the range")
                        time = try time.adding(UInt64(duration), "sample times past the end of the range")
                    }
                }
                tracks[index].end = time
                previousEnd = data
            }
        }

        /// No camera writes more samples than this in one fragment.
        static let maxSamplesPerRun = 1_000_000
    }

    // MARK: - Bytes

    /// Big-endian reads and box walking over a box already in memory. Every read is
    /// bounds-checked by the walk that hands out the ranges.
    enum Bytes {
        static func u32(_ b: [UInt8], _ at: Int) -> UInt32 {
            UInt32(b[at]) << 24 | UInt32(b[at + 1]) << 16 | UInt32(b[at + 2]) << 8 | UInt32(b[at + 3])
        }
        static func u24(_ b: [UInt8], _ at: Int) -> UInt32 {
            UInt32(b[at]) << 16 | UInt32(b[at + 1]) << 8 | UInt32(b[at + 2])
        }
        static func u64(_ b: [UInt8], _ at: Int) -> UInt64 {
            UInt64(u32(b, at)) << 32 | UInt64(u32(b, at + 4))
        }
        static func fourCC(_ b: [UInt8], _ at: Int) -> String {
            String(decoding: b[at..<at + 4], as: UTF8.self)
        }

        /// The payload of the box that fills `range`.
        static func payload(_ b: [UInt8], _ range: Range<Int>) throws -> Range<Int> {
            guard range.count >= 8 else { throw Failure.malformed("box header") }
            let size = u32(b, range.lowerBound)
            if size == 1 {
                guard range.count >= 16 else { throw Failure.malformed("box header") }
                return range.lowerBound + 16..<range.upperBound
            }
            return range.lowerBound + 8..<range.upperBound
        }

        /// The boxes laid end to end in `range`.
        static func children(_ b: [UInt8], _ range: Range<Int>) throws -> [(type: String, payload: Range<Int>)] {
            var boxes: [(type: String, payload: Range<Int>)] = []
            var at = range.lowerBound
            // QuickTime may end a list with a 4-byte zero; fewer than 8 bytes is no box.
            while range.upperBound - at >= 8 {
                var size = Int(u32(b, at))
                var header = 8
                if size == 1 {
                    guard range.upperBound - at >= 16 else { throw Failure.malformed("box header") }
                    let wide = u64(b, at + 8)
                    guard wide <= UInt64(range.upperBound - at) else { throw Failure.malformed("box larger than its parent") }
                    size = Int(wide)
                    header = 16
                } else if size == 0 {
                    size = range.upperBound - at
                }
                guard size >= header, size <= range.upperBound - at else { throw Failure.malformed("box larger than its parent") }
                boxes.append((fourCC(b, at + 4), at + header..<at + size))
                at += size
            }
            return boxes
        }
    }
}

/// Sums of offsets, sizes and times read from a file: a crafted file can put them near the top
/// of their range, and an overflowing `+` traps, which would close the app from Verify.
extension UInt64 {
    fileprivate func adding(_ other: UInt64, _ what: String) throws -> UInt64 {
        let (sum, overflow) = addingReportingOverflow(other)
        guard !overflow else { throw MovieSegments.Failure.malformed(what) }
        return sum
    }
}
