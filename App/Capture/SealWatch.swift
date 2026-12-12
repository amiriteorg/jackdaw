import JackdawKit
import SwiftUI

/// The capture screen's hook into the seal moment: keeps `SealFeedback` told what it may do
/// right now, and plays the seal when a capture lands in the library signed. The library
/// changes only after the signing queue has run (`AppModel.processInbox` reloads it), so a
/// new, freshly signed item here is the signature completing.
struct SealWatch: ViewModifier {
    let items: [EvidenceItem]
    let conditions: SealCue.Conditions
    /// The items already seen; nil until the first look.
    @State private var known: Set<UUID>?

    func body(content: Content) -> some View {
        content
            .onChange(of: conditions, initial: true) { _, now in SealFeedback.shared.conditions = now }
            .onChange(of: items.map(\.id), initial: true) { _, ids in
                let sealed = SealCue.justSealed(items, previous: known ?? [])
                known = Set(ids)
                guard !sealed.isEmpty else { return }
                // One moment for a pass that signed several; the thumbnail marks the newest.
                let newest = items.first.flatMap { first in sealed.contains { $0.id == first.id } ? first.id : nil }
                SealFeedback.play(kind: .sealed, item: newest)
            }
    }
}
