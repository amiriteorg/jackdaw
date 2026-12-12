import Foundation
import JackdawKit
import Observation
import UIKit

/// The walkthroughs, in one JSON file in Jackdaw's Application Support folder (excluded
/// from backup, like the library). Step names and notes can say where someone lives, so
/// the file is protected like the captures and goes in a wipe.
@MainActor @Observable
final class WalkthroughStore {
    static let shared = WalkthroughStore()

    static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Jackdaw", isDirectory: true)
            .appendingPathComponent("Walkthroughs", isDirectory: true)
    }

    private static var file: URL { directory.appendingPathComponent("walkthroughs.json") }

    private(set) var walkthroughs: [Walkthrough] = []
    /// Set when the file exists but couldn't be read: nothing is written over it then.
    private(set) var problem: String?
    private var loaded = false

    /// Reads the file once it can be read (not while the phone is locked).
    func loadIfNeeded() {
        guard !loaded, UIApplication.shared.isProtectedDataAvailable else { return }
        let file = Self.file
        guard FileManager.default.fileExists(atPath: file.path) else {
            loaded = true
            return
        }
        do {
            walkthroughs = try JSONDecoder.walkthroughs.decode([Walkthrough].self, from: Data(contentsOf: file))
            problem = nil
            loaded = true
        } catch {
            problem = "Your walkthroughs couldn't be read (\(error.localizedDescription)). Nothing has been changed."
        }
    }

    func walkthrough(_ id: UUID) -> Walkthrough? { walkthroughs.first { $0.id == id } }

    func add(_ walkthrough: Walkthrough) {
        loadIfNeeded()
        walkthroughs.append(walkthrough)
        save()
    }

    func update(_ id: UUID, _ change: (inout Walkthrough) -> Void) {
        guard let index = walkthroughs.firstIndex(where: { $0.id == id }) else { return }
        change(&walkthroughs[index])
        save()
    }

    func delete(_ id: UUID) {
        walkthroughs.removeAll { $0.id == id }
        // Others that compared with it compare with nothing now.
        for index in walkthroughs.indices where walkthroughs[index].comparesTo == id { walkthroughs[index].comparesTo = nil }
        save()
    }

    /// After a wipe has removed the folder: forget what was read from it.
    func forget() {
        walkthroughs = []
        problem = nil
        loaded = false
    }

    private func save() {
        guard loaded, problem == nil else { return }
        do {
            try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
            let data = try JSONEncoder.walkthroughs.encode(walkthroughs)
            try data.write(to: Self.file, options: [.atomic, .completeFileProtectionUnlessOpen])
        } catch {
            problem = "Your walkthroughs couldn't be saved (\(error.localizedDescription))."
        }
    }
}

private extension JSONEncoder {
    static var walkthroughs: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}

private extension JSONDecoder {
    static var walkthroughs: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

extension AppModel {
    /// The captures made for `step`, oldest first.
    func captures(for step: UUID) -> [EvidenceItem] {
        items.filter { $0.walkthroughStep == step }.sorted { $0.createdAt < $1.createdAt }
    }

    /// How many captures each step of `walkthrough` has.
    func captureCounts(_ walkthrough: Walkthrough) -> [UUID: Int] {
        let ids = Set(walkthrough.steps.map(\.id))
        var counts: [UUID: Int] = [:]
        for item in items { if let step = item.walkthroughStep, ids.contains(step) { counts[step, default: 0] += 1 } }
        return counts
    }
}
