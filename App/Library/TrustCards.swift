import JackdawKit
import SwiftUI

/// A capture signed offline: whether its timestamp is waiting, was added later, or couldn't
/// be added. Hidden when it was timestamped at signing or never asked for one.
struct LaterTimestampCard: View {
    let item: EvidenceItem
    @Environment(AppModel.self) private var model

    var body: some View {
        if let state = model.trust.laterTimestamp(for: item), state != .atSigning {
            Card {
                HStack {
                    Eyebrow("Timestamp")
                    Spacer()
                    Eyebrow(qualifier(state))
                }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Circle().fill(color(state)).frame(width: 8, height: 8).accessibilityHidden(true)
                    Text(headline(state)).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.primary)
                }
                .accessibilityElement(children: .combine)
                Text(explanation(state)).font(.footnote).foregroundStyle(Theme.secondary)
                if case .waiting(let lastError?) = state {
                    Text("Last try: \(lastError)").font(.caption).foregroundStyle(Theme.tertiary)
                }
                if case .waiting = state, model.trust.networkAvailable {
                    Button {
                        Task { await model.trust.runIfPossible(ignoreBackoff: true) }
                    } label: {
                        if model.trust.running { ProgressView() } else { Text("Try now") }
                    }
                    .buttonStyle(PillButtonStyle(prominent: false))
                    .disabled(model.trust.running)
                }
            }
            .accessibilityIdentifier("laterTimestampCard")
        }
    }

    private func headline(_ state: LaterTimestamp.State) -> String {
        switch state {
        case .atSigning: "Timestamped at signing"
        case .waiting: "Waiting for a connection"
        case .timestampingOff: "Not added: timestamping is off"
        case .added(let time, _): "Added later at \(time.formatted(date: .abbreviated, time: .standard))"
        case .failed(let reason): "Couldn't be added: \(reason)"
        }
    }

    private func explanation(_ state: LaterTimestamp.State) -> String {
        switch state {
        case .atSigning, .failed:
            "The capture is signed and unchanged; it has no trusted timestamp."
        case .waiting:
            "Signed while the timestamp server couldn't be reached. When the phone is online and Jackdaw is open, the server timestamps the file's hash. The file itself doesn't change."
        case .timestampingOff:
            "Signed while the timestamp server couldn't be reached. Turn on Trusted timestamp in Settings to add one over the file's hash."
        case .added(_, let authority):
            "By \(authority ?? "the timestamp server"), over the file's SHA-256, after it was signed offline. The file is unchanged; the token is kept beside it and exported as timestamp.tsr."
        }
    }

    private func qualifier(_ state: LaterTimestamp.State) -> String {
        switch state {
        case .added: "RFC 3161"
        case .waiting: "queued"
        default: "none"
        }
    }

    private func color(_ state: LaterTimestamp.State) -> Color {
        switch state {
        case .added, .atSigning: Theme.primary
        case .waiting: Theme.secondary
        case .timestampingOff, .failed: Theme.attention
        }
    }
}

/// Notes as an append-only signed history: each save signs a new entry; earlier ones stay.
struct SignedNotesCard: View {
    let item: EvidenceItem
    @Environment(AppModel.self) private var model
    @State private var draft = ""
    @State private var loaded: (history: NoteHistory, checks: [SignedNotes.Check])?
    @State private var saving = false
    @State private var error: String?
    @FocusState private var editing: Bool

    var body: some View {
        Card {
            HStack {
                Eyebrow("Notes")
                Spacer()
                FolderMenu(ids: [item.id]) {
                    HStack(spacing: 5) {
                        Image(systemName: item.folder == nil ? "folder" : "folder.fill")
                        Text(item.folder ?? "Add to folder").lineLimit(1)
                    }
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(item.folder == nil ? Theme.secondary : Theme.primary)
                }
            }
            TextField("Notes…", text: $draft, axis: .vertical)
                .lineLimit(3...12)
                .focused($editing)
                .foregroundStyle(Theme.primary)
                .accessibilityIdentifier("notesField")
            if draft != item.notes {
                Button {
                    Task { await save() }
                } label: {
                    if saving { ProgressView().tint(Theme.onPale) } else { Text("Sign and save note") }
                }
                .buttonStyle(PillButtonStyle())
                .disabled(saving)
            }
            if let error { Text(error).font(.caption).foregroundStyle(Theme.live) }
            if let loaded, !loaded.history.entries.isEmpty {
                history(loaded.history, checks: loaded.checks)
            }
            Text("Each save adds an entry signed with this phone's key; earlier entries are kept as they were. Not part of the signed file; exported as notes.json.")
                .font(.caption).foregroundStyle(Theme.tertiary)
        }
        .task(id: "\(item.notes)|\(model.trust.revision)") {
            if !editing { draft = item.notes }
            loaded = await model.trust.noteHistory(for: item)
        }
    }

    private func history(_ history: NoteHistory, checks: [SignedNotes.Check]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(Array(zip(history.entries, checks).enumerated()).reversed()), id: \.offset) { index, pair in
                let (entry, check) = pair
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Entry \(index + 1)").font(.caption.weight(.semibold)).foregroundStyle(Theme.secondary)
                        Spacer()
                        Text(entry.fields?.createdAt.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "time not recorded")
                            .font(Theme.mono(.caption2)).foregroundStyle(Theme.secondary)
                    }
                    Text((entry.fields?.note).map { $0.isEmpty ? "(note cleared)" : $0 } ?? "(unreadable)")
                        .font(.subheadline).foregroundStyle(index == history.entries.count - 1 ? Theme.primary : Theme.secondary)
                        .textSelection(.enabled)
                    HStack(spacing: 6) {
                        Circle().fill(color(check)).frame(width: 6, height: 6).accessibilityHidden(true)
                        Text(label(check)).font(.caption2).foregroundStyle(color(check) == Theme.live ? Theme.live : Theme.secondary)
                        if let stamp = model.trust.noteTimestamp(item: item, entry: entry) {
                            Text("· \(stamp)").font(.caption2).foregroundStyle(Theme.tertiary)
                        }
                    }
                }
                .padding(.vertical, 8)
                .accessibilityElement(children: .combine)
                if index > 0 { Rectangle().fill(Theme.hairline).frame(height: 1) }
            }
        }
        .padding(.horizontal, 12)
        .pane(RoundedRectangle(cornerRadius: 12, style: .continuous), fill: Theme.inset, texture: false)
    }

    private func label(_ check: SignedNotes.Check) -> String {
        switch check {
        case .signed(let key, _): "Signed · key \(key.map { String($0.prefix(8)).uppercased() } ?? "unknown")"
        case .unsigned(let reason): reason.prefix(1).uppercased() + reason.dropFirst()
        case .badSignature: "Signature doesn't match"
        case .brokenChain: "Doesn't follow the entry before it"
        case .otherCapture: "About another file"
        case .unreadable: "Can't be read"
        }
    }

    private func color(_ check: SignedNotes.Check) -> Color {
        switch check {
        case .signed: Theme.intact
        case .unsigned: Theme.tertiary
        default: Theme.live
        }
    }

    private func save() async {
        saving = true
        error = nil
        defer { saving = false }
        do {
            try await model.trust.appendNote(draft, to: item)
            editing = false
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Countersignatures from witnesses nearby, and the way to ask for one.
struct WitnessCard: View {
    let item: EvidenceItem
    @Environment(AppModel.self) private var model
    @State private var witnesses: [(WitnessCountersignature, Witness.Verification)] = []
    @State private var asking = false

    var body: some View {
        Card {
            HStack {
                Eyebrow("Witnesses")
                Spacer()
                if !witnesses.isEmpty { Eyebrow("countersigned") }
            }
            if witnesses.isEmpty {
                Text("Someone nearby with Jackdaw can countersign this capture's fingerprint over a direct link between the two phones. Nothing goes over the internet.")
                    .font(.footnote).foregroundStyle(Theme.secondary)
            }
            ForEach(Array(witnesses.enumerated()), id: \.offset) { _, pair in
                let check = pair.1
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Circle().fill(check.valid ? Theme.intact : Theme.live).frame(width: 7, height: 7).accessibilityHidden(true)
                        Text(check.statement.map { "Witnessed by \(check.witnessName) at \($0.witnessTime.formatted(date: .abbreviated, time: .standard))" }
                             ?? "A countersignature that can't be read")
                            .font(.subheadline).foregroundStyle(Theme.primary)
                    }
                    Text(check.valid
                         ? "Signature checks out · key \(check.witnessKeySHA256.map { String($0.prefix(8)).uppercased() } ?? "unknown")"
                         : (check.problem ?? "Doesn't check out"))
                        .font(.caption2).foregroundStyle(check.valid ? Theme.secondary : Theme.live)
                    if let place = check.statement?.location {
                        Text(String(format: "Witness's place: %.5f, %.5f", place.latitude, place.longitude))
                            .font(Theme.mono(.caption2)).foregroundStyle(Theme.secondary).textSelection(.enabled)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            Button { asking = true } label: { Label("Ask a witness", systemImage: "person.2.wave.2") }
                .buttonStyle(PillButtonStyle(prominent: false))
        }
        .task(id: "\(item.id)|\(model.trust.revision)") { witnesses = await model.trust.witnesses(for: item) }
        .sheet(isPresented: $asking) { AskWitnessSheet(item: item) }
    }
}
