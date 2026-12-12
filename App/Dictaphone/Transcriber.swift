import Foundation
import JackdawKit
@preconcurrency import Speech

/// On-device transcription. Refuses rather than fall back to Apple's servers: a source's
/// voice must not leave the phone.
enum Transcriber {
    enum TranscriberError: LocalizedError {
        case notAuthorized, onDeviceUnavailable(String), noResult
        var errorDescription: String? {
            switch self {
            case .notAuthorized: "Speech recognition is off. Turn it on in Settings › Jackdaw."
            case .onDeviceUnavailable(let locale):
                "On-device transcription is not available for \(locale). Download the language in Settings › General › Keyboard › Dictation Languages. Audio is never sent to a server."
            case .noResult: "No speech was recognised."
            }
        }
    }

    static func transcribe(fileAt url: URL, sourceSHA256: String, locale: Locale = .current) async throws -> Transcript {
        let status = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard status == .authorized else { throw TranscriberError.notAuthorized }
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.supportsOnDeviceRecognition else {
            throw TranscriberError.onDeviceUnavailable(locale.identifier)
        }

        // A stereo recording is mixed to a temporary mono file for the recogniser, which wants
        // one voice channel; the recording itself is only read. The "export-" prefix puts the
        // temporary file under launch clean-up if this is cut short.
        var source = url
        if (AudioDownmix.channels(of: url) ?? 1) > 1 {
            let mono = FileManager.default.temporaryDirectory.appendingPathComponent("export-transcribe-\(UUID().uuidString).wav")
            try AudioDownmix.mono(from: url, to: mono)
            source = mono
        }
        defer { if source != url { try? FileManager.default.removeItem(at: source) } }

        let request = SFSpeechURLRecognitionRequest(url: source)
        request.requiresOnDeviceRecognition = true
        request.addsPunctuation = true
        request.shouldReportPartialResults = false
        request.taskHint = .dictation

        // Copy what we need out of the (non-Sendable) result inside the callback.
        let recognised: Recognised = try await withCheckedThrowingContinuation { continuation in
            let once = ResumeOnce(continuation)
            recognizer.recognitionTask(with: request) { result, error in
                if let result, result.isFinal {
                    let best = result.bestTranscription
                    once.resume(.success(Recognised(
                        text: best.formattedString,
                        segments: best.segments.map {
                            Transcript.Segment(text: $0.substring, start: $0.timestamp, duration: $0.duration, confidence: $0.confidence)
                        }
                    )))
                } else if let error {
                    once.resume(.failure(error))
                }
            }
        }

        guard !recognised.text.isEmpty else { throw TranscriberError.noResult }
        return Transcript(
            text: recognised.text,
            localeIdentifier: locale.identifier,
            createdAt: Date(),
            onDevice: true,
            sourceSHA256: sourceSHA256,
            segments: recognised.segments
        )
    }

    private struct Recognised: Sendable {
        var text: String
        var segments: [Transcript.Segment]
    }
}

/// Resumes a continuation exactly once, whichever callback arrives first.
private final class ResumeOnce<T: Sendable>: @unchecked Sendable {
    // @unchecked: `continuation` is read and cleared only under `lock`.
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?

    init(_ continuation: CheckedContinuation<T, Error>) { self.continuation = continuation }

    func resume(_ result: Result<T, Error>) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(with: result)
    }
}
