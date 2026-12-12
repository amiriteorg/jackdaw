import Foundation

/// A transcript as lines a person reads along with playback: words grouped up to the end of
/// a sentence (or `maxWords`), each with the stretch of the recording it covers.
public struct TranscriptLine: Identifiable, Hashable, Sendable {
    public let id: Int
    public let start: TimeInterval
    public let end: TimeInterval
    public let text: String
    /// The words' own timings, for lighting the word being played.
    public let words: [Transcript.Segment]
}

public enum TranscriptReader {
    public static func lines(of transcript: Transcript, maxWords: Int = 14) -> [TranscriptLine] {
        var result: [TranscriptLine] = []
        var words: [Transcript.Segment] = []
        func flush() {
            guard let first = words.first, let last = words.last else { return }
            result.append(TranscriptLine(id: result.count, start: first.start, end: last.start + last.duration,
                                         text: words.map(\.text).joined(separator: " "), words: words))
            words.removeAll()
        }
        for segment in transcript.segments.sorted(by: { $0.start < $1.start }) {
            words.append(segment)
            let ends = segment.text.last.map { ".?!".contains($0) } ?? false
            if ends || words.count >= maxWords { flush() }
        }
        flush()
        return result
    }

    /// The line being played at `time`: the last one that has started, until the next one
    /// starts (so the pause after a sentence keeps it lit). Nil before the first line.
    public static func lineIndex(at time: TimeInterval, in lines: [TranscriptLine]) -> Int? {
        var low = 0, high = lines.count - 1, found: Int?
        while low <= high {
            let mid = (low + high) / 2
            if lines[mid].start <= time { found = mid; low = mid + 1 } else { high = mid - 1 }
        }
        return found
    }

    /// The word being played within `line`, if any.
    public static func wordIndex(at time: TimeInterval, in line: TranscriptLine) -> Int? {
        line.words.lastIndex { $0.start <= time && time < $0.start + max($0.duration, 0.05) + 0.25 }
    }

    /// Lines holding `query`, ignoring case and accents. An empty query matches nothing.
    public static func search(_ query: String, in lines: [TranscriptLine]) -> [Int] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return [] }
        return lines.indices.filter {
            lines[$0].text.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }
}

/// The scrolling waveform on the dictaphone: the most recent input levels, oldest first,
/// at a fixed rate, and where markers fall on it.
public struct LevelHistory: Sendable, Equatable {
    public let capacity: Int
    /// Levels per second.
    public let rate: Double
    public private(set) var levels: [Float] = []

    public init(seconds: Double, rate: Double) {
        self.rate = rate
        capacity = max(1, Int((seconds * rate).rounded()))
    }

    public var seconds: Double { Double(capacity) / rate }

    public mutating func append(_ level: Float) {
        levels.append(max(0, min(1, level)))
        if levels.count > capacity { levels.removeFirst(levels.count - capacity) }
    }

    public mutating func reset() { levels.removeAll() }

    /// Where a marker dropped at `marker` seconds into the recording sits across the window
    /// (0 the left edge, 1 now), with the recording at `now`; nil once it has scrolled off.
    public func position(of marker: TimeInterval, now: TimeInterval) -> Double? {
        let age = now - marker
        guard age >= 0, age <= seconds else { return nil }
        return 1 - age / seconds
    }
}

extension EvidenceItem {
    /// The name given to marker `index`, or nil when it has none.
    public func markerName(_ index: Int) -> String? {
        guard let names = markerNames, names.indices.contains(index) else { return nil }
        let name = names[index].trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    /// Names marker `index` (an empty name clears it). Markers that don't exist are ignored.
    public mutating func setMarkerName(_ name: String, at index: Int) {
        guard let markers, markers.indices.contains(index) else { return }
        var names = markerNames ?? []
        if names.count < markers.count { names += Array(repeating: "", count: markers.count - names.count) }
        names[index] = name.trimmingCharacters(in: .whitespacesAndNewlines)
        markerNames = names.allSatisfy(\.isEmpty) ? nil : names
    }
}
