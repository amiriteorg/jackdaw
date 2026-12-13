import Foundation
import MetricKit

/// Development builds only: keeps the hang and crash diagnostics iOS hands the app
/// (MetricKit) as JSON in Caches/Diagnostics, so a hang seen on a phone can be read off it
/// over the cable (`devicectl device copy from --domain-type appDataContainer`) with its call
/// stack, instead of guessed at. Nothing is sent anywhere; a wipe clears Caches.
///
/// App Store and TestFlight builds carry no embedded provisioning profile, so they never
/// subscribe.
final class HangReports: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {  // no stored state
    static let shared = HangReports()

    static var folder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Diagnostics", isDirectory: true)
    }

    func start() {
        guard Bundle.main.path(forResource: "embedded", ofType: "mobileprovision") != nil else { return }
        MXMetricManager.shared.add(self)
        // Hangs from before this launch that iOS still holds.
        save(MXMetricManager.shared.pastDiagnosticPayloads)
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        save(payloads)
    }

    private func save(_ payloads: [MXDiagnosticPayload]) {
        guard !payloads.isEmpty else { return }
        let folder = Self.folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for payload in payloads {
            let name = "diagnostic-\(Int(payload.timeStampEnd.timeIntervalSince1970))-\(UUID().uuidString.prefix(8)).json"
            try? payload.jsonRepresentation().write(to: folder.appendingPathComponent(name), options: .atomic)
        }
    }
}
