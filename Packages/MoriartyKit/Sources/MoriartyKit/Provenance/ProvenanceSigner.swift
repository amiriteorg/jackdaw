import C2PA
import Foundation

public struct SigningOutcome: Sendable, Hashable {
    public var timestamped: Bool
    /// Set when a timestamp was asked for but the authority could not be reached, so the
    /// file was signed without one. Recorded in the custody log.
    public var timestampError: String?
}

/// Embeds a signed C2PA manifest into a media file.
public struct ProvenanceSigner: Sendable {
    public let identity: SigningIdentity
    public let timestampAuthority: URL?

    public init(identity: SigningIdentity, timestampAuthority: URL?) {
        self.identity = identity
        self.timestampAuthority = timestampAuthority
    }

    /// Signs `source` into `destination`. If a timestamp authority is configured and
    /// signing with it fails, signs again without it rather than lose the capture.
    public func sign(source: URL, destination: URL, mimeType: String, manifestJSON: String) throws -> SigningOutcome {
        guard let tsa = timestampAuthority else {
            try sign(source: source, destination: destination, mimeType: mimeType, manifestJSON: manifestJSON, tsa: nil)
            return SigningOutcome(timestamped: false, timestampError: nil)
        }
        do {
            try sign(source: source, destination: destination, mimeType: mimeType, manifestJSON: manifestJSON, tsa: tsa)
            return SigningOutcome(timestamped: true, timestampError: nil)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            try sign(source: source, destination: destination, mimeType: mimeType, manifestJSON: manifestJSON, tsa: nil)
            return SigningOutcome(timestamped: false, timestampError: error.localizedDescription)
        }
    }

    private func sign(source: URL, destination: URL, mimeType: String, manifestJSON: String, tsa: URL?) throws {
        let builder = try Builder(manifestJSON: manifestJSON)
        let signer = try identity.makeSigner(timestampAuthority: tsa)
        let input = try Stream(readFrom: source)
        let output = try Stream(writeTo: destination)
        try builder.sign(format: mimeType, source: input, destination: output, signer: signer)
    }
}
