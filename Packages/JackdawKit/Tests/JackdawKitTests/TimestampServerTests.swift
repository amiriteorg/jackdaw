import Testing
@testable import JackdawCore

@Suite("Timestamp server")
struct TimestampServerTests {
    @Test("Only HTTPS addresses with a host are used")
    func httpsOnly() {
        #expect(TimestampServer.url("https://timestamp.sectigo.com")?.host() == "timestamp.sectigo.com")
        #expect(TimestampServer.url(" https://tsa.example/rfc3161 ") != nil)
        #expect(TimestampServer.url("HTTPS://tsa.example") != nil)
        #expect(TimestampServer.url("http://timestamp.digicert.com") == nil)
        #expect(TimestampServer.url("https://") == nil)
        #expect(TimestampServer.url("ftp://tsa.example") == nil)
        #expect(TimestampServer.url("") == nil)
    }

    @Test("The old plain-HTTP default moves to the new one; a server the user chose stays")
    func migration() {
        #expect(TimestampServer.migrated(nil) == TimestampServer.defaultURL)
        #expect(TimestampServer.migrated("http://timestamp.digicert.com") == TimestampServer.defaultURL)
        #expect(TimestampServer.migrated("https://tsa.example") == "https://tsa.example")
        #expect(TimestampServer.url(TimestampServer.defaultURL) != nil)
    }
}
