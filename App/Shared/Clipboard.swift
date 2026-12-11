import UIKit
import UniformTypeIdentifiers

/// Copies text for pasting a moment later, in this phone only. Case details (coordinates,
/// names, numbers) shouldn't sit on the clipboard for good or reach the owner's other
/// devices through Universal Clipboard: the copy stays local and expires.
enum Clipboard {
    /// Long enough to switch app and paste.
    static let lifetime: TimeInterval = 120

    @MainActor static func copy(_ text: String) {
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: text]],
                                      options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(lifetime)])
    }
}
