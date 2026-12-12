import JackdawKit
import SwiftUI

/// The field tools' rows at the top of Pocket tools.
struct FieldToolsSection: View {
    private var meter: NoiseMeter { NoiseMeter.shared }

    var body: some View {
        Section {
            NavigationLink(value: FieldToolsDestination.walkthroughs) {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Walkthroughs")
                        Text("Move-in, move-out, rental car, claim, sale").font(.caption).foregroundStyle(Theme.secondary)
                    }
                } icon: { Image(systemName: "checklist") }
            }
            NavigationLink(value: FieldToolsDestination.soundLevel) {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Sound level")
                        Text(meter.isLogging ? "Noise log running" : "Approximate dBA, and a signed noise log")
                            .font(.caption).foregroundStyle(meter.isLogging ? Theme.live : Theme.secondary)
                    }
                } icon: { Image(systemName: "waveform.badge.magnifyingglass") }
            }
        } header: {
            Text("Field tools")
        }
    }
}

/// A field tool pushed on the Pocket tools stack.
struct FieldToolsScreen: View {
    let destination: FieldToolsDestination
    @Binding var path: [FieldToolsDestination]

    var body: some View {
        switch destination {
        case .soundLevel: NoiseMeterView()
        case .walkthroughs: WalkthroughsView(path: $path)
        case .walkthrough(let id): WalkthroughDetailView(id: id)
        }
    }
}
