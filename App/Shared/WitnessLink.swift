import Foundation
import JackdawKit
import MultipeerConnectivity
import Observation

/// A direct, encrypted link between two phones running Jackdaw, for a witness to
/// countersign a capture. Owner-approved exception to "no network": it uses
/// MultipeerConnectivity on the local radios only (peer-to-peer Wi-Fi, Bluetooth or the same
/// Wi-Fi network), never the internet, and only while a witness sheet is open: nothing
/// advertises or browses before `start` or after `stop`.
@MainActor @Observable
final class WitnessLink: NSObject {
    enum Role { case requester, witness }

    struct Peer: Identifiable, Hashable {
        let id: String
        var name: String { id }
    }

    enum Phase: Equatable {
        case idle
        /// Requester: looking for phones with the witness sheet open. Witness: waiting to be asked.
        case searching
        case connecting(String)
        /// Requester: the request is out, the other person is deciding.
        case waitingForAnswer
        /// Witness: a request is being shown.
        case asked(WitnessRequest)
        case finished
        case failed(String)
    }

    let role: Role
    /// How this phone appears to the other: a random name, never the phone's own name.
    let displayName: String
    private(set) var peers: [Peer] = []
    private(set) var phase: Phase = .idle
    /// Requester: the witness's answer.
    var onReply: ((WitnessReply) -> Void)?

    @ObservationIgnored private let peerID: MCPeerID
    @ObservationIgnored private var session: MCSession?
    @ObservationIgnored private var advertiser: MCNearbyServiceAdvertiser?
    @ObservationIgnored private var browser: MCNearbyServiceBrowser?
    @ObservationIgnored private var found: [String: MCPeerID] = [:]
    @ObservationIgnored private var connected: MCPeerID?
    @ObservationIgnored private var outgoing: Data?

    init(role: Role) {
        self.role = role
        var bytes = [UInt8](repeating: 0, count: 2)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        displayName = "Jackdaw " + bytes.map { String(format: "%02X", $0) }.joined()
        peerID = MCPeerID(displayName: displayName)
        super.init()
    }

    func start() {
        guard phase == .idle else { return }
        let session = MCSession(peer: peerID, securityIdentity: nil, encryptionPreference: .required)
        session.delegate = self
        self.session = session
        switch role {
        case .witness:
            let advertiser = MCNearbyServiceAdvertiser(peer: peerID, discoveryInfo: nil, serviceType: Witness.serviceType)
            advertiser.delegate = self
            advertiser.startAdvertisingPeer()
            self.advertiser = advertiser
        case .requester:
            let browser = MCNearbyServiceBrowser(peer: peerID, serviceType: Witness.serviceType)
            browser.delegate = self
            browser.startBrowsingForPeers()
            self.browser = browser
        }
        phase = .searching
    }

    /// Stops advertising, browsing and the session. Called when the sheet closes.
    func stop() {
        advertiser?.stopAdvertisingPeer()
        advertiser?.delegate = nil
        browser?.stopBrowsingForPeers()
        browser?.delegate = nil
        session?.disconnect()
        session?.delegate = nil
        advertiser = nil
        browser = nil
        session = nil
        connected = nil
        found = [:]
        peers = []
        outgoing = nil
        phase = .idle
    }

    /// Requester: connects to `peer` and sends `request` once connected.
    func ask(_ peer: Peer, request: WitnessRequest) {
        guard let session, let browser, let target = found[peer.id], let data = try? Witness.encode(request) else { return }
        outgoing = data
        connected = target
        phase = .connecting(peer.name)
        browser.invitePeer(target, to: session, withContext: nil, timeout: 30)
    }

    /// Witness: sends the answer to the request being shown.
    func answer(_ reply: WitnessReply) {
        guard let session, let connected, let data = try? Witness.encode(reply) else { return }
        do {
            try session.send(data, toPeers: [connected], with: .reliable)
            phase = .finished
        } catch {
            phase = .failed("The answer couldn't be sent: \(error.localizedDescription)")
        }
    }

    // MARK: Events, on the main actor

    private func peerFound(_ peer: MCPeerID) {
        found[peer.displayName] = peer
        if !peers.contains(where: { $0.id == peer.displayName }) { peers.append(Peer(id: peer.displayName)) }
    }

    private func peerLost(_ name: String) {
        found[name] = nil
        peers.removeAll { $0.id == name }
    }

    private func invited(by peer: MCPeerID, accept: @escaping (Bool, MCSession?) -> Void) {
        // One request at a time, and only while waiting for one.
        guard role == .witness, phase == .searching, connected == nil, let session else { accept(false, nil); return }
        connected = peer
        phase = .connecting(peer.displayName)
        accept(true, session)
    }

    private func stateChanged(_ peer: MCPeerID, _ state: MCSessionState) {
        guard peer == connected else { return }
        switch state {
        case .connected:
            if role == .requester, let outgoing, let session {
                do {
                    try session.send(outgoing, toPeers: [peer], with: .reliable)
                    phase = .waitingForAnswer
                } catch {
                    phase = .failed("The request couldn't be sent: \(error.localizedDescription)")
                }
                self.outgoing = nil
            }
        case .notConnected:
            switch phase {
            case .finished, .failed, .idle: break
            case .asked: break  // the request stays on screen; the answer will fail to send
            default:
                connected = nil
                phase = role == .witness ? .searching : .failed("The other phone disconnected.")
            }
        case .connecting: break
        @unknown default: break
        }
    }

    private func received(_ data: Data, from peer: MCPeerID) {
        guard peer == connected, data.count <= Witness.maxMessageBytes else { return }
        switch role {
        case .witness:
            guard case .connecting = phase else { return }
            guard let request = try? Witness.decode(WitnessRequest.self, from: data), request.isWellFormed else {
                phase = .failed("The request couldn't be read, so nothing was signed.")
                return
            }
            phase = .asked(request)
        case .requester:
            guard phase == .waitingForAnswer, let reply = try? Witness.decode(WitnessReply.self, from: data) else { return }
            phase = .finished
            onReply?(reply)
        }
    }

    private func failedToStart(_ message: String) {
        phase = .failed(message)
    }
}

/// Carries a value the radio framework hands over on its own queue to the main actor. The
/// objects are only used there.
private struct Handoff<T>: @unchecked Sendable { let value: T }

extension WitnessLink: MCSessionDelegate, MCNearbyServiceAdvertiserDelegate, MCNearbyServiceBrowserDelegate {
    nonisolated func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        let peer = Handoff(value: peerID)
        Task { @MainActor in self.stateChanged(peer.value, state) }
    }

    nonisolated func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        let peer = Handoff(value: peerID)
        Task { @MainActor in self.received(data, from: peer.value) }
    }

    nonisolated func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {
        // Not used: requests and answers are single messages.
        stream.close()
    }

    nonisolated func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID,
                             with progress: Progress) {
        progress.cancel()
    }

    nonisolated func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID,
                             at localURL: URL?, withError error: Error?) {
        if let localURL { try? FileManager.default.removeItem(at: localURL) }
    }

    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peerID: MCPeerID,
                                withContext context: Data?, invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        let handoff = Handoff(value: (peerID, invitationHandler))
        Task { @MainActor in self.invited(by: handoff.value.0, accept: handoff.value.1) }
    }

    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error) {
        let message = "This phone couldn't be made visible nearby: \(error.localizedDescription)"
        Task { @MainActor in self.failedToStart(message) }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String: String]?) {
        let peer = Handoff(value: peerID)
        Task { @MainActor in self.peerFound(peer.value) }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
        let name = peerID.displayName
        Task { @MainActor in self.peerLost(name) }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error) {
        let message = "Couldn't look for phones nearby: \(error.localizedDescription)"
        Task { @MainActor in self.failedToStart(message) }
    }
}
