import JackdawKit
import SwiftUI

/// The media inspector's segment check for a video: each 2-second span of its samples hashed
/// again and compared with the hashes signed into its Content Credentials, listed like the
/// audio spans.
///
/// It reads the signed list itself, offline. The list is used when the manifest checks out,
/// or when the only failure is the media's own hash: then the list is still the one signed,
/// and it shows which spans changed.
struct VideoSegmentsCard: View {
    let url: URL

    @State private var computed: [String] = []
    @State private var verification: MovieSegments.Verification?
    /// The signature as a whole fails, but the signed list still stands.
    @State private var mediaHashFailed = false
    @State private var seconds = MovieSegments.defaultSegmentSeconds
    @State private var unreadable = false
    @State private var loading = true

    /// Spans listed before the rest are summed up.
    private static let listed = 60

    var body: some View {
        Card {
            HStack {
                Eyebrow("Segment integrity (\(CaptureSeries.label(seconds: Int(seconds))) spans)")
                Spacer()
                if loading { ProgressView().controlSize(.small) }
            }
            if let verification {
                switch verification {
                case .intact(let segments):
                    Label("All \(segments) segments match the hashes signed in this file's Content Credentials.", systemImage: "checkmark.seal.fill")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Theme.intact)
                case .tampered(let mismatched, let total):
                    Label("Changed segment\(mismatched.count == 1 ? "" : "s"): \(mismatched.map { "#\($0 + 1)" }.joined(separator: ", ")) of \(total).", systemImage: "xmark.seal.fill")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Theme.live)
                case .segmentCountChanged(let expected, let actual):
                    Label("Length changed: \(expected) segments signed, \(actual) found.", systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Theme.live)
                }
                if mediaHashFailed {
                    Text("The file no longer matches its signature. The segment list itself is still as signed, so it shows where the media differs.")
                        .font(.footnote)
                        .foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if unreadable {
                Text("This file's sample tables couldn't be read, so its segments can't be checked.")
                    .font(.footnote)
                    .foregroundStyle(Theme.secondary)
            } else if !computed.isEmpty {
                Text("Computed \(computed.count) segment hash\(computed.count == 1 ? "" : "es"). There are no verified signed hashes to compare them with.")
                    .font(.footnote)
                    .foregroundStyle(Theme.secondary)
            } else if !loading {
                Text("No media samples found to hash.")
                    .font(.footnote)
                    .foregroundStyle(Theme.secondary)
            }

            if !computed.isEmpty {
                FactTable(
                    rows: computed.prefix(Self.listed).enumerated().map { index, hash in
                        let start = Double(index) * seconds
                        let label = index == computed.count - 1
                            ? "From \(CaptureScreen.clock(start))"
                            : "\(CaptureScreen.clock(start))–\(CaptureScreen.clock(start + seconds))"
                        return (label, String(hash.prefix(20)).uppercased())
                    },
                    monoValues: true
                )
                if computed.count > Self.listed {
                    Text("And \(computed.count - Self.listed) more segments.")
                        .font(.caption)
                        .foregroundStyle(Theme.secondary)
                }
            }
            Text("Each segment's hash covers the video and sound samples in that span, wherever they sit in the file, so it still checks after the Content Credentials were added. A recording that stopped early is checked as far as it was written.")
                .font(.caption)
                .foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .task { await load() }
    }

    private func load() async {
        let fileURL = url
        let result = await Task.detached(priority: .userInitiated) { () -> Loaded in
            let report = ProvenanceVerifier.format(forFileAt: fileURL).flatMap { try? ProvenanceVerifier.verify(fileAt: fileURL, mimeType: $0) }
            let signedSeconds = report?.signedVideoSegmentSeconds ?? MovieSegments.defaultSegmentSeconds
            let seconds = signedSeconds > 0 && signedSeconds.isFinite ? signedSeconds : MovieSegments.defaultSegmentSeconds
            do {
                let hashes = try MovieSegments.segmentHashes(ofMovieAt: fileURL, segmentSeconds: seconds)
                return Loaded(hashes: hashes, expected: report?.trustedVideoSegmentHashes, mediaHashFailed: report.map { !$0.isIntact } ?? false,
                              seconds: seconds, unreadable: false)
            } catch {
                return Loaded(hashes: [], expected: nil, mediaHashFailed: false, seconds: seconds, unreadable: true)
            }
        }.value
        guard !Task.isCancelled else { return }
        computed = result.hashes
        seconds = result.seconds
        unreadable = result.unreadable
        if let expected = result.expected, !result.unreadable {
            verification = MovieSegments.compare(result.hashes, to: expected)
            mediaHashFailed = result.mediaHashFailed
        }
        loading = false
    }

    private struct Loaded: Sendable {
        var hashes: [String]
        var expected: [String]?
        var mediaHashFailed: Bool
        var seconds: Double
        var unreadable: Bool
    }
}
