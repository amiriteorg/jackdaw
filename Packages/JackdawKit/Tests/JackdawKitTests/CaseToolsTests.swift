import CoreGraphics
import CoreText
import Foundation
import ImageIO
import Testing
@testable import JackdawKit

@Suite("Link cleaner")
struct LinkCleanerTests {
    @Test("Google's redirect is unwrapped and campaign tags dropped; real parameters stay")
    func googleRedirect() throws {
        let wrapped = "https://www.google.com/url?q=https%3A%2F%2Fexample.com%2Fa%3Futm_source%3Dx%26id%3D3&sa=D&ust=1"
        let result = try #require(LinkCleaner.clean(wrapped))
        #expect(result.url.absoluteString == "https://example.com/a?id=3")
        #expect(result.unwrapped == ["www.google.com"])
        #expect(result.removed == ["utm_source"])
    }

    @Test("Outlook safe links and nested wrappers unwrap; click ids go")
    func nested() throws {
        let inner = "https://l.facebook.com/l.php?u=https%3A%2F%2Fexample.org%2Fpage%3Ffbclid%3D1%26p%3D2&h=x"
        let outer = "https://eur01.safelinks.protection.outlook.com/?url=\(inner.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)&data=abc"
        let result = try #require(LinkCleaner.clean(outer))
        #expect(result.url.absoluteString == "https://example.org/page?p=2")
        #expect(result.unwrapped == ["eur01.safelinks.protection.outlook.com", "l.facebook.com"])
        #expect(result.removed == ["fbclid"])
    }

    @Test("Site-specific share ids go only on their own site")
    func siteSpecific() throws {
        #expect(LinkCleaner.clean("https://youtu.be/abc?si=XYZ&t=30")?.url.absoluteString == "https://youtu.be/abc?t=30")
        #expect(LinkCleaner.clean("https://m.youtube.com/watch?v=abc&si=1")?.url.absoluteString == "https://m.youtube.com/watch?v=abc")
        let other = try #require(LinkCleaner.clean("https://example.com/?si=keep"))
        #expect(!other.changed)
        #expect(other.url.absoluteString == "https://example.com/?si=keep")
    }

    @Test("Look-alike hosts are not treated as wrappers")
    func lookalikes() throws {
        for link in ["https://notgoogle.com/url?q=https://evil.example", "https://google.evil.com/url?q=https://evil.example",
                     "https://google.com.evil.io/url?q=https://evil.example"] {
            let result = try #require(LinkCleaner.clean(link))
            #expect(result.unwrapped.isEmpty, "\(link)")
        }
        #expect(LinkCleaner.clean("https://www.google.co.uk/url?q=https://example.com")?.url.absoluteString == "https://example.com")
    }

    @Test("Highlighted-text fragments go; non-links are refused")
    func fragmentsAndNonLinks() throws {
        #expect(LinkCleaner.clean("https://example.com/p#:~:text=hello")?.url.absoluteString == "https://example.com/p")
        #expect(LinkCleaner.clean("https://example.com/p#section")?.url.absoluteString == "https://example.com/p#section")
        #expect(LinkCleaner.clean("hello there") == nil)
        #expect(LinkCleaner.clean("ftp://example.com/x") == nil)
        #expect(LinkCleaner.clean("javascript:alert(1)") == nil)
    }

    @Test("A highlighted-text directive after an element id goes; the id stays")
    func fragmentDirectiveAfterAnchor() throws {
        let result = try #require(LinkCleaner.clean("https://example.com/p#section:~:text=hello"))
        #expect(result.url.absoluteString == "https://example.com/p#section")
        #expect(result.removed == ["#:~:text"])
        #expect(LinkCleaner.clean("https://example.com/p#top:~:text=a&text=b")?.url.absoluteString == "https://example.com/p#top")
    }
}

@Suite("Phone numbers")
struct PhoneNumberTests {
    @Test("International forms read the same", arguments: ["+44 20 7946 0958", "0044 20 7946 0958", "+44 (0)20 7946 0958", "+44-20-7946-0958"])
    func international(_ written: String) throws {
        let number = try #require(PhoneNumber.parse(written))
        #expect(number.e164 == "+442079460958")
        #expect(number.regions.first == "GB")
    }

    @Test("National numbers use the default region and drop the trunk prefix")
    func national() throws {
        #expect(PhoneNumber.parse("020 7946 0958", defaultRegion: "GB")?.e164 == "+442079460958")
        #expect(PhoneNumber.parse("(415) 555-0132", defaultRegion: "US")?.e164 == "+14155550132")
        #expect(PhoneNumber.parse("1-415-555-0132", defaultRegion: "us")?.e164 == "+14155550132")
        #expect(PhoneNumber.parse("011 44 20 7946 0958", defaultRegion: "US")?.e164 == "+442079460958")
        #expect(PhoneNumber.parse("06 1234 5678", defaultRegion: "IT")?.e164 == "+390612345678")
        #expect(PhoneNumber.parse("030 1234567", defaultRegion: "DE")?.e164 == "+49301234567")
        #expect(PhoneNumber.parse("555 0132 x 12", defaultRegion: nil) == nil, "no region, no prefix")
    }

    @Test("North American numbers name the country by area code")
    func northAmerica() throws {
        #expect(PhoneNumber.parse("+1 416 555 0199")?.regions.first == "CA")
        #expect(PhoneNumber.parse("+1 876 555 0199")?.regions.first == "JM")
        #expect(PhoneNumber.parse("+1 212 555 0199")?.regions.first == "US")
        #expect(PhoneNumber.parse("+1 112 555 0199") == nil, "area codes don't start with 1")
        #expect(PhoneNumber.parse("+1 212 555 019") == nil, "nine digits")
    }

    @Test("Malformed numbers are refused")
    func refused() {
        for text in ["12345", "+999 1234 5678", "+44 0", "call me", "+44 20 7946 0958 1234 5678", "+1 (212) 555-0199 abc"] {
            #expect(PhoneNumber.parse(text) == nil, "\(text)")
        }
        #expect(PhoneNumber.parse("+1 212 555 0199 ext. 42")?.e164 == "+12125550199")
    }
}

@Suite("Entity extraction")
struct EntityExtractorTests {
    func values(_ text: String, _ kind: Entity.Kind, region: String? = "GB") -> [String] {
        EntityExtractor.extract(from: text, defaultRegion: region).filter { $0.kind == kind }.map(\.value)
    }

    @Test("Emails, phones, links and domains are found and normalized")
    func contacts() {
        let text = "Write to Tips@Example.ORG or call 020 7946 0958. Leak at https://www.leaks.example.net/doc?id=4&utm_medium=x and see bit.ly too."
        #expect(values(text, .email) == ["tips@example.org"])
        #expect(values(text, .phone) == ["+442079460958"])
        #expect(values(text, .link) == ["https://www.leaks.example.net/doc?id=4"])
        #expect(Set(values(text, .domain)) == ["leaks.example.net", "bit.ly"])
    }

    @Test("IP addresses: v4 and v6, but not times, versions or dates")
    func ipAddresses() {
        let text = "Seen from 203.0.113.7 and 2001:DB8:0:0::1, at 12:30:45 on 2026.12.08, app 1.2.3.4.5, not 999.1.1.1."
        #expect(values(text, .ipAddress) == ["203.0.113.7", "2001:db8::1"])
    }

    @Test("Wallets are found only when their checksum is right")
    func wallets() {
        let good = "Pay 1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa, 3J98t1WpEZ73CNmQviecrnyiWrnqRhWNLy, bc1qar0srrr7xfkvy5l643lydnw9re59gtzzwf5mdq, bc1p5d7rjq7g6rdk2yhzks9smlaqtedr4dekq08ge8ztwac72sfr9rusxg3297 or 0x52908400098527886E0F7030069857D2E4169EE7."
        #expect(values(good, .wallet) == [
            "0x52908400098527886e0f7030069857d2e4169ee7",
            "1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa",
            "3J98t1WpEZ73CNmQviecrnyiWrnqRhWNLy",
            "bc1qar0srrr7xfkvy5l643lydnw9re59gtzzwf5mdq",
            "bc1p5d7rjq7g6rdk2yhzks9smlaqtedr4dekq08ge8ztwac72sfr9rusxg3297",
        ])
        let bad = "Typos: 1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNb and bc1qar0srrr7xfkvy5l643lydnw9re59gtzzwf5mdr."
        #expect(values(bad, .wallet).isEmpty)
    }

    @Test("Names of people, organizations and places come from the on-device tagger")
    func names() {
        let found = EntityExtractor.extract(from: "Angela Merkel met executives from Microsoft in London on Tuesday.")
        #expect(found.contains { $0.kind == .person && $0.value == "angela merkel" })
        #expect(found.contains { $0.kind == .organization && $0.value == "microsoft" })
        #expect(found.contains { $0.kind == .place && $0.value == "london" })
        #expect(EntityExtractor.extract(from: "Angela Merkel", names: false).isEmpty)
    }

    @Test("Each entity is listed once however often it appears")
    func dedupe() {
        let found = EntityExtractor.extract(from: "a@b.io, A@B.io and a@b.io again", names: false)
        #expect(found.filter { $0.kind == .email }.count == 1)
    }
}

@Suite("Case index and graph")
struct CaseGraphTests {
    @Test("Captures that name the same number in different forms are connected")
    func connections() throws {
        let a = UUID(), b = UUID(), c = UUID()
        let index = CaseIndex.build(texts: [
            (a, "Caller gave +44 20 7946 0958 and tips@example.org"),
            (b, "Same number: 020 7946 0958"),
            (c, "Nothing to see"),
        ], defaultRegion: "GB")
        #expect(index.shared.map(\.value) == ["+442079460958"])
        let linked = index.connections(of: b)
        #expect(linked.count == 1)
        #expect(linked.first?.item == a)
        #expect(linked.first?.through.map(\.kind) == [.phone])
        #expect(index.connections(of: c).isEmpty)
        #expect(index.itemsByEntity["phone:+442079460958"] == [a, b], "kept in the order given")
    }

    @Test("The layout is deterministic, fits the unit square, and keeps linked nodes closer")
    func layout() {
        let nodes = (0..<12).map { "n\($0)" }
        let edges = [("n0", "n1"), ("n1", "n2"), ("n2", "n0"), ("n5", "n6"), ("n6", "n7"), ("n7", "n5")]
        let first = ForceLayout.layout(nodes: nodes, edges: edges)
        let second = ForceLayout.layout(nodes: nodes, edges: edges)
        #expect(first == second)
        #expect(first.count == 12)
        for point in first.values {
            #expect((0...1).contains(point.x) && (0...1).contains(point.y))
        }
        func distance(_ a: String, _ b: String) -> Double {
            let p = first[a]!, q = first[b]!
            return ((p.x - q.x) * (p.x - q.x) + (p.y - q.y) * (p.y - q.y)).squareRoot()
        }
        let linked = edges.map { distance($0.0, $0.1) }.reduce(0, +) / Double(edges.count)
        let unlinked = [("n0", "n5"), ("n1", "n9"), ("n3", "n7"), ("n2", "n11")].map { distance($0.0, $0.1) }.reduce(0, +) / 4
        #expect(linked < unlinked)
        #expect(ForceLayout.layout(nodes: ["solo"], edges: [])["solo"] == ForceLayout.Point(x: 0.5, y: 0.5))
        #expect(ForceLayout.layout(nodes: [], edges: []).isEmpty)
    }
}

@Suite("Text in photos")
struct TextRecognizerTests {
    @Test("Printed text in a photo is read on the device")
    func recognize() throws {
        let width = 1200, height = 300
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let font = CTFontCreateWithName("Helvetica" as CFString, 64, nil)
        let text = NSAttributedString(string: "CALL 020 7946 0958", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 0, green: 0, blue: 0, alpha: 1),
        ])
        context.textPosition = CGPoint(x: 40, y: 120)
        CTLineDraw(CTLineCreateWithAttributedString(text), context)
        let image = try #require(context.makeImage())

        let dir = try Fixtures.tempDirectory()
        let url = dir.appendingPathComponent("sign.png")
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))

        let read = try TextRecognizer.recognize(imageAt: url)
        #expect(read.contains("020 7946 0958"), "read: \(read)")
        #expect(throws: TextRecognizer.Failure.self) { try TextRecognizer.recognize(imageAt: dir.appendingPathComponent("missing.png")) }
    }

    @Test("Recognized text is exported beside the photo and joins the case text")
    func export() async throws {
        let dir = try Fixtures.tempDirectory()
        let store = try EvidenceStore(root: dir.appendingPathComponent("store"))
        let identity = try SigningIdentity.ephemeral()
        let ingestor = EvidenceIngestor(store: store, signer: ProvenanceSigner(identity: identity, timestampAuthority: nil))
        let raw = dir.appendingPathComponent("raw.jpg")
        try Fixtures.image(type: .jpeg, at: raw)
        var item = try await ingestor.ingest(
            unsignedFile: raw, kind: .photo, format: .jpeg,
            context: CaptureContext(capturedAt: Date(), deviceModel: "Test", systemVersion: "1", appVersion: "0.1.0")
        )
        item = try await store.update(id: item.id) {
            $0.recognizedText = RecognizedText(text: "EXIT 12", createdAt: Date(), sourceSHA256: $0.sha256)
        }
        #expect(item.caseText.contains("EXIT 12"))

        let exporter = EvidenceBundleExporter(store: store, signerChainPEM: identity.certificateChainPEM, appVersion: "0.1.0")
        let bundle = try await exporter.makeBundle(items: [item], in: dir.appendingPathComponent("out"))
        let sums = try String(contentsOf: bundle.appendingPathComponent("SHA256SUMS"), encoding: .utf8)
        let line = try #require(sums.split(separator: "\n").first { $0.hasSuffix("recognized-text.txt") })
        let path = String(line.split(separator: " ", maxSplits: 1)[1]).trimmingCharacters(in: .whitespaces)
        let text = try String(contentsOf: bundle.appendingPathComponent(path), encoding: .utf8)
        #expect(text.contains("EXIT 12"))
        #expect(text.contains(item.sha256))
    }

    @Test("Records saved before this field existed still load")
    func olderRecords() throws {
        let item = EvidenceItem(
            id: UUID(), kind: .photo, createdAt: Date(timeIntervalSince1970: 0), fileName: "a.jpg", mimeType: "image/jpeg",
            sha256: "00", byteCount: 1,
            signature: SignatureRecord(signedAt: Date(timeIntervalSince1970: 0), timestamped: false, timestampAuthority: nil, signerFingerprint: "ff", manifestLabel: nil),
            title: "t"
        )
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(item)) as! [String: Any]
        json.removeValue(forKey: "recognizedText")
        let decoded = try JSONDecoder().decode(EvidenceItem.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(decoded.recognizedText == nil)
        #expect(decoded == item)
    }
}
