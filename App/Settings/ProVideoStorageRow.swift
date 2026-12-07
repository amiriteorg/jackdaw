import AVFoundation
import SwiftUI

/// Status of Pro Video Storage, the space iOS reserves for ProRes recording, with a way to
/// set it up. Shown when a ProRes format is chosen.
struct ProVideoStorageRow: View {
    @State private var status = ""
    @State private var configured = true

    var body: some View {
#if compiler(>=6.4)  // Pro Video Storage API: iOS 27 SDK (Xcode 27)
        if #available(iOS 27.0, *), AVProVideoStorage.isSupported {
            VStack(alignment: .leading, spacing: 6) {
                LabeledContent("Pro Video Storage", value: status)
                if !configured {
                    Text("ProRes records into space reserved in Settings › Camera › Pro Video Storage. Without it, video is recorded in HEVC.")
                        .font(.caption).foregroundStyle(Theme.attention)
                }
                Button(configured ? "Adjust Pro Video Storage" : "Set up Pro Video Storage") {
                    AVProVideoStorage.shared?.openSettings()
                }
            }
            .task { refresh() }
            .onAppear { refresh() }
        }
#endif
    }

#if compiler(>=6.4)  // Pro Video Storage API: iOS 27 SDK (Xcode 27)
    @available(iOS 27.0, *)
    private func refresh() {
        guard let storage = AVProVideoStorage.shared else { status = "unavailable"; configured = false; return }
        let initial = storage.initialCapacity, remaining = storage.remainingCapacity
        configured = initial > 0
        if initial <= 0 { status = "not set up" } else {
            status = "\(ByteCountFormatter.string(fromByteCount: Int64(max(0, remaining)), countStyle: .file)) of \(ByteCountFormatter.string(fromByteCount: Int64(initial), countStyle: .file)) free"
        }
    }
#endif
}
