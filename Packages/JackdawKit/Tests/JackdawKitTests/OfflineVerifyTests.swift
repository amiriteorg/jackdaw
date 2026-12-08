import C2PA
import Foundation
import Synchronization
import Testing
import UniformTypeIdentifiers
@testable import JackdawKit

/// Records the URLs the SDK asks for, and refuses every one.
final class RequestLog: Sendable {
    let urls = Mutex<[URL]>([])
    var resolver: @Sendable (HTTPRequest) throws -> HTTPResponse {
        { request in
            self.urls.withLock { $0.append(request.url) }
            throw URLError(.notConnectedToInternet)
        }
    }
    var count: Int { urls.withLock { $0.count } }
}

@Suite("Verify stays offline")
struct OfflineVerifyTests {
    /// A JPEG whose manifest isn't embedded: the file only points to it on a server.
    func remoteManifestFile() throws -> URL {
        let dir = try Fixtures.tempDirectory()
        let source = dir.appendingPathComponent("in.jpg"), signed = dir.appendingPathComponent("remote.jpg")
        try Fixtures.image(type: .jpeg, at: source)
        let builder = try Builder(manifestJSON: #"{"claim_generator_info":[{"name":"test"}],"assertions":[{"label":"c2pa.actions","data":{"actions":[{"action":"c2pa.created","digitalSourceType":"http://cv.iptc.org/newscodes/digitalsourcetype/digitalCapture"}]}}]}"#)
        builder.setNoEmbed()
        try builder.setRemote(url: URL(string: "https://manifests.example/remote.c2pa")!)
        _ = try builder.sign(format: "image/jpeg", source: try Stream(readFrom: source), destination: try Stream(writeTo: signed),
                             signer: try SigningIdentity.ephemeral().makeSigner(timestampAuthority: nil))
        return signed
    }

    @Test("With the SDK's defaults, reading such a file asks for the remote manifest")
    func defaultsFetch() throws {
        let file = try remoteManifestFile()
        let log = RequestLog()
        _ = try? Reader(context: C2PAContext(httpResolver: log.resolver), format: "image/jpeg", stream: try Stream(readFrom: file)).json()
        #expect(log.count > 0, "the SDK did not try to fetch; the check below proves nothing")
    }

    @Test("Verify never asks the network for anything")
    func verifyIsOffline() throws {
        let file = try remoteManifestFile()
        let log = RequestLog()
        let report = try? ProvenanceVerifier.verify(fileAt: file, mimeType: "image/jpeg", httpResolver: log.resolver)
        #expect(log.count == 0, "requested \(log.urls.withLock { $0 })")
        #expect(report?.isIntact != true)
    }
}
