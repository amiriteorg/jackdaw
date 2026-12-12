import JackdawKit
import SwiftUI

/// The requester's side: shows what will be sent, finds phones nearby with the witness
/// sheet open, sends the request to the one chosen, and keeps the countersignature.
struct AskWitnessSheet: View {
    let item: EvidenceItem
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var link = WitnessLink(role: .requester)
    @State private var request: WitnessRequest?
    @State private var requestError: String?
    @State private var outcome: String?
    @State private var outcomeIsError = false

    var body: some View {
        NavigationStack {
            List {
                Group {
                    Section {
                        if let request {
                            LabeledContent("Fingerprint") { mono(request.sha256.prefix(16).uppercased() + "…") }
                            LabeledContent("Taken") { Text(request.capturedAt.formatted(date: .abbreviated, time: .standard)) }
                            LabeledContent("Signing key") { mono(request.requesterKeySHA256.prefix(16).uppercased() + "…") }
                        } else if let requestError {
                            Text(requestError).foregroundStyle(Theme.attention)
                        } else {
                            ProgressView()
                        }
                    } header: {
                        Text("What is sent")
                    } footer: {
                        Text("Only these: the capture's SHA-256, when it was taken and the key that signed it. Not the photo or recording, its place or notes.")
                    }
                    Section {
                        status
                    } header: {
                        Text("Phones nearby")
                    } footer: {
                        Text("The other person opens Library › Case tools › Be a witness. The phones talk directly and encrypted, over Wi-Fi or Bluetooth, never the internet, and only while this sheet is open.")
                    }
                }
                .listRowBackground(Theme.surface)
            }
            .scrollContentBackground(.hidden)
            .background(Theme.ground)
            .navigationTitle("Ask a witness")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button(outcome == nil ? "Cancel" : "Done") { dismiss() } }
            }
            .task {
                request = await model.trust.witnessRequest(for: item)
                if request == nil {
                    requestError = "This capture's signature couldn't be read, so there is nothing to countersign."
                    return
                }
                link.onReply = { reply in Task { await keep(reply) } }
                link.start()
            }
            .onDisappear { link.stop() }
        }
    }

    @ViewBuilder private var status: some View {
        if let outcome {
            Label(outcome, systemImage: outcomeIsError ? "exclamationmark.triangle" : "checkmark.seal")
                .foregroundStyle(outcomeIsError ? Theme.attention : Theme.primary)
        } else {
            switch link.phase {
            case .idle, .searching:
                if link.peers.isEmpty {
                    HStack(spacing: 10) { ProgressView(); Text("Looking for phones nearby…").foregroundStyle(Theme.secondary) }
                }
                ForEach(link.peers) { peer in
                    Button {
                        if let request { link.ask(peer, request: request) }
                    } label: {
                        Label(peer.name, systemImage: "iphone.radiowaves.left.and.right")
                    }
                    .accessibilityHint("Asks this phone to countersign")
                }
            case .connecting(let name):
                HStack(spacing: 10) { ProgressView(); Text("Connecting to \(name)…").foregroundStyle(Theme.secondary) }
            case .waitingForAnswer, .asked:
                HStack(spacing: 10) { ProgressView(); Text("Waiting for the other person to accept…").foregroundStyle(Theme.secondary) }
            case .finished:
                ProgressView()
            case .failed(let message):
                Text(message).foregroundStyle(Theme.attention)
            }
        }
    }

    private func mono(_ text: String) -> some View {
        Text(text).font(Theme.mono(.subheadline)).foregroundStyle(Theme.secondary)
    }

    private func keep(_ reply: WitnessReply) async {
        guard let request, reply.requestID == request.requestID else {
            outcome = "The answer was for another request; nothing was kept."
            outcomeIsError = true
            return
        }
        guard let countersignature = reply.countersignature else {
            outcome = "The other person declined."
            outcomeIsError = true
            return
        }
        do {
            let check = try await model.trust.addWitness(countersignature, to: item, request: request)
            let when = check.statement?.witnessTime.formatted(date: .abbreviated, time: .standard) ?? ""
            outcome = "Witnessed by \(check.witnessName) at \(when)"
            outcomeIsError = false
        } catch {
            outcome = "Not kept: \(error.localizedDescription)"
            outcomeIsError = true
        }
        link.stop()
    }
}

/// The witness's side: visible to phones nearby while open; shows exactly what it is asked
/// to countersign, and signs only when its person accepts.
struct BeWitnessSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var link = WitnessLink(role: .witness)
    @State private var includeLocation = false
    @State private var location: LocationProvider?
    @State private var signError: String?

    var body: some View {
        NavigationStack {
            List {
                Group {
                    switch link.phase {
                    case .asked(let request):
                        asked(request)
                    case .finished:
                        Section { Label("Countersigned and sent.", systemImage: "checkmark.seal").foregroundStyle(Theme.primary) }
                    case .failed(let message):
                        Section { Text(message).foregroundStyle(Theme.attention) }
                    case .connecting(let name):
                        Section { HStack(spacing: 10) { ProgressView(); Text("\(name) is connecting…").foregroundStyle(Theme.secondary) } }
                    default:
                        Section {
                            HStack(spacing: 10) { ProgressView(); Text("Waiting to be asked…").foregroundStyle(Theme.secondary) }
                            LabeledContent("This phone shows as") { Text(link.displayName).font(Theme.mono(.subheadline)) }
                        } footer: {
                            Text("Phones nearby running Jackdaw can see this phone only while this sheet is open, under that name, never your phone's own name. Nothing is signed until you accept.")
                        }
                    }
                }
                .listRowBackground(Theme.surface)
            }
            .scrollContentBackground(.hidden)
            .background(Theme.ground)
            .navigationTitle("Be a witness")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button(link.phase == .finished ? "Done" : "Close") { dismiss() } }
            }
            .task { link.start() }
            .onDisappear {
                link.stop()
                location?.setEnabled(false)
            }
            .onChange(of: includeLocation) { _, on in
                if on, location == nil { location = LocationProvider() }
                location?.setEnabled(on)
            }
        }
    }

    @ViewBuilder private func asked(_ request: WitnessRequest) -> some View {
        Section {
            LabeledContent("SHA-256") {
                Text(Self.grouped(request.sha256)).font(Theme.mono(.caption)).multilineTextAlignment(.trailing).textSelection(.enabled)
            }
            LabeledContent("Their key") {
                Text(Self.grouped(request.requesterKeySHA256)).font(Theme.mono(.caption)).multilineTextAlignment(.trailing).textSelection(.enabled)
            }
            LabeledContent("They say it was taken") { Text(request.capturedAt.formatted(date: .abbreviated, time: .standard)) }
        } header: {
            Text("You're asked to countersign")
        } footer: {
            Text("You sign that you saw this fingerprint and key, at this phone's time now. You don't see the photo or recording, and signing doesn't say what it shows or when it was really taken.")
        }
        Section {
            Toggle("Add my location", isOn: $includeLocation)
            if includeLocation, location?.current == nil {
                Text(location?.allowed == false ? "Location isn't allowed for Jackdaw." : "Finding your location…")
                    .font(.footnote).foregroundStyle(Theme.secondary)
            }
            LabeledContent("Signed as") { Text(Witness.displayName(commonName: model.settings.subject.commonName)) }
        } footer: {
            Text("Your signing certificate goes with the signature, with the name set in Settings › Identity. Your location is added only if you turn it on.")
        }
        Section {
            Button("Countersign") { countersign(request) }
                .buttonStyle(PillButtonStyle())
                .disabled(includeLocation && location?.current == nil)
                .listRowBackground(Color.clear)
            Button("Decline", role: .cancel) { link.answer(WitnessReply(requestID: request.requestID, countersignature: nil)) }
                .buttonStyle(PillButtonStyle(prominent: false))
                .listRowBackground(Color.clear)
            if let signError { Text(signError).font(.footnote).foregroundStyle(Theme.live) }
        }
    }

    private func countersign(_ request: WitnessRequest) {
        guard let identity = model.identity else {
            signError = SigningKeyUnavailable(reason: model.identityError).localizedDescription
            return
        }
        do {
            let signed = try Witness.countersign(request, identity: identity, location: includeLocation ? location?.current : nil)
            link.answer(WitnessReply(requestID: request.requestID, countersignature: signed))
        } catch {
            signError = error.localizedDescription
        }
    }

    static func grouped(_ hex: String) -> String {
        stride(from: 0, to: hex.count, by: 8).map { i in
            let start = hex.index(hex.startIndex, offsetBy: i)
            return String(hex[start..<(hex.index(start, offsetBy: 8, limitedBy: hex.endIndex) ?? hex.endIndex)]).uppercased()
        }.joined(separator: " ")
    }
}
