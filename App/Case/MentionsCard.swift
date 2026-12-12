import JackdawKit
import SwiftUI
import UIKit

extension Entity.Kind {
    var symbol: String {
        switch self {
        case .person: "person"
        case .organization: "building.2"
        case .place: "mappin.and.ellipse"
        case .email: "envelope"
        case .phone: "phone"
        case .link: "link"
        case .domain: "globe"
        case .ipAddress: "network"
        case .wallet: "bitcoinsign.circle"
        }
    }

    /// Order the kinds are listed in: the ways to reach someone first.
    static let listed: [Entity.Kind] = [.phone, .email, .person, .organization, .place, .link, .domain, .ipAddress, .wallet]
}

/// One name, number or address, with a button that copies it. Nothing is opened or looked up.
struct EntityRow: View {
    let entity: Entity
    /// How many other captures mention it; nil to leave the count out.
    var others: Int?
    @State private var copied = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: entity.kind.symbol)
                .foregroundStyle(Theme.secondary)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(shown)
                    .font(Theme.mono(.subheadline))
                    .foregroundStyle(Theme.primary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                if let others, others > 0 {
                    Text("Also in \(others) other capture\(others == 1 ? "" : "s")")
                        .font(.caption)
                        .foregroundStyle(Theme.attention)
                }
            }
            Spacer(minLength: 4)
            Button {
                Clipboard.copy(copyValue)
                copied = true
                Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(copied ? "Copied" : "Copy \(shown)")
        }
        .accessibilityElement(children: .contain)
    }

    /// Phones show in international form; links show cleaned; names as written.
    private var shown: String {
        switch entity.kind {
        case .phone, .link, .email, .domain, .ipAddress, .wallet: entity.value
        case .person, .organization, .place: entity.display
        }
    }

    private var copyValue: String { shown }
}

/// The names, numbers and links found in one capture, and the other captures that share them.
struct MentionsCard: View {
    let item: EvidenceItem
    let index: CaseIndex?

    var body: some View {
        Card {
            HStack {
                Eyebrow("Mentioned")
                Spacer()
                Eyebrow("on device")
            }
            if let index {
                let ids = index.entitiesByItem[item.id] ?? []
                let entities = ids.compactMap { index.entities[$0] }
                if entities.isEmpty {
                    Text("No names, numbers, addresses or links found in the title, notes, transcript or text read from the photo.")
                        .font(.footnote)
                        .foregroundStyle(Theme.secondary)
                } else {
                    ForEach(Entity.Kind.listed, id: \.self) { kind in
                        let group = entities.filter { $0.kind == kind }
                        if !group.isEmpty {
                            Text(kind.title).font(.caption).foregroundStyle(Theme.secondary)
                            ForEach(group) { entity in
                                EntityRow(entity: entity, others: (index.itemsByEntity[entity.id]?.count ?? 1) - 1)
                            }
                        }
                    }
                }
                let connections = index.connections(of: item.id)
                if !connections.isEmpty {
                    Rectangle().fill(Theme.hairline).frame(height: 1)
                    Text("Connected captures").font(.caption).foregroundStyle(Theme.secondary)
                    ForEach(connections, id: \.item) { connection in
                        NavigationLink(value: connection.item) {
                            ConnectionRow(id: connection.item, through: connection.through)
                        }
                        .buttonStyle(.plain)
                    }
                }
                Text("Found by Apple's on-device language and data detectors; a machine aid that can miss or misread things.")
                    .font(.caption2)
                    .foregroundStyle(Theme.tertiary)
            } else {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Reading…").font(.footnote).foregroundStyle(Theme.secondary)
                }
            }
        }
    }
}

/// Another capture, named by kind and time, with what it shares.
struct ConnectionRow: View {
    let id: UUID
    let through: [Entity]
    @Environment(AppModel.self) private var model

    var body: some View {
        let item = model.items.first { $0.id == id }
        HStack(spacing: 10) {
            Image(systemName: item.map(Self.symbol) ?? "questionmark")
                .foregroundStyle(Theme.secondary)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.map { "\($0.kind.rawValue.capitalized) · \($0.createdAt.formatted(date: .abbreviated, time: .shortened))" } ?? "Deleted")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.primary)
                Text("Shares " + through.map { $0.kind == .phone || $0.kind == .email ? $0.value : $0.display }.joined(separator: ", "))
                    .font(.caption)
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(2)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(Theme.tertiary)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }

    static func symbol(_ item: EvidenceItem) -> String {
        switch item.kind {
        case .photo: "photo"
        case .video: "video"
        case .audio: "waveform"
        case .log: "chart.xyaxis.line"
        }
    }
}
