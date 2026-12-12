import Foundation
import JackdawCore
import JackdawKit
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Writes a short summary and action items from a recording's transcript, on the iPhone.
///
/// With Apple Intelligence available (iOS 26), Apple's on-device language model writes it.
/// Otherwise, or when the model can't (the transcript is longer than it reads at once, or it
/// declines), the transcript's own key sentences are picked instead, and the summary says
/// which way it was made. Either way it is generated, not signed, and not part of the
/// recording.
enum Summariser {
    /// Whether Apple's on-device model can be used now.
    static var modelAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26, *) { return SystemLanguageModel.default.isAvailable }
        #endif
        return false
    }

    /// More than this and the transcript, with the instructions, may not fit the on-device
    /// model's context; such transcripts get the key-sentence summary.
    static let modelCharacterLimit = 9_000

    static func summarise(_ transcript: JackdawCore.Transcript) async -> GeneratedSummary {
        #if canImport(FoundationModels)
        if #available(iOS 26, *), modelAvailable, transcript.text.count <= modelCharacterLimit,
           let written = try? await ModelSummariser.summarise(transcript.text) {
            return GeneratedSummary(summary: written.summary, actionItems: written.actionItems, method: .onDeviceModel,
                                    createdAt: Date(), sourceSHA256: transcript.sourceSHA256)
        }
        #endif
        let picked = ExtractiveSummarizer.summarize(transcript.text)
        return GeneratedSummary(summary: picked.keySentences.joined(separator: " "), actionItems: picked.actionItems,
                                method: .keySentences, createdAt: Date(), sourceSHA256: transcript.sourceSHA256)
    }
}

#if canImport(FoundationModels)
@available(iOS 26, *)
@Generable
struct ModelSummary {
    @Guide(description: "Two to four plain sentences saying what was discussed, using only what the transcript says.")
    var summary: String
    @Guide(description: "Things someone said they or others would do or must do, each a short sentence; empty if there are none.")
    var actionItems: [String]
}

@available(iOS 26, *)
enum ModelSummariser {
    static func summarise(_ text: String) async throws -> ModelSummary {
        let session = LanguageModelSession(instructions: """
            You summarise machine transcripts of spoken recordings. Use only what the transcript \
            says. Do not add facts, names, dates or opinions. The transcript may contain recognition \
            errors; do not correct or guess. Write in the transcript's language.
            """)
        let response = try await session.respond(to: "Transcript:\n\(text)", generating: ModelSummary.self)
        let summary = response.content
        guard !summary.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CocoaError(.featureUnsupported)
        }
        return summary
    }
}
#endif
