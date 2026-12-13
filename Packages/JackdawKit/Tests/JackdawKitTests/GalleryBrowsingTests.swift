import CoreGraphics
import Foundation
import Testing
@testable import JackdawCore

@Suite("Gallery: filters, video scrubbing, capture facts, crops, noise log charts")
struct GalleryBrowsingTests {
    static let start = Date(timeIntervalSince1970: 1_797_000_000)

    static func item(_ kind: EvidenceItem.Kind, minutes: Double = 0, folder: String? = nil, starred: Bool = false,
                     notes: String = "", sha: String = String(repeating: "a", count: 64)) -> EvidenceItem {
        var item = EvidenceItem(
            id: UUID(), kind: kind, createdAt: start.addingTimeInterval(minutes * 60), fileName: "f", mimeType: "x",
            sha256: sha, byteCount: 10,
            signature: SignatureRecord(signedAt: start, timestamped: false, timestampAuthority: nil, signerFingerprint: "k", manifestLabel: nil),
            title: "", notes: notes, folder: folder, starred: starred
        )
        item.appendCustody(CustodyEvent(.captured, at: start))
        return item
    }

    // MARK: Filters

    @Test("No filter shows everything, newest first")
    func noFilter() {
        let a = Self.item(.photo, minutes: 1), b = Self.item(.audio, minutes: 3), c = Self.item(.video, minutes: 2)
        let shown = GalleryFilter().apply([a, b, c], states: [:])
        #expect(shown.map(\.id) == [b.id, c.id, a.id])
        #expect(!GalleryFilter().isActive)
    }

    @Test("Kind, folder and star narrow together")
    func combined() {
        let a = Self.item(.photo, folder: "Flat", starred: true)
        let b = Self.item(.photo, folder: "Flat")
        let c = Self.item(.video, folder: "Flat", starred: true)
        let d = Self.item(.photo, starred: true)
        let filter = GalleryFilter(kinds: [.photo], folder: "Flat", starredOnly: true)
        #expect(filter.apply([a, b, c, d], states: [:]).map(\.id) == [a.id])
        #expect(filter.activeCount == 3)
        let photosOrVideo = GalleryFilter(kinds: [.photo, .video])
        #expect(Set(photosOrVideo.apply([a, b, c, d, Self.item(.audio)], states: [:]).map(\.id)) == [a.id, b.id, c.id, d.id])
    }

    @Test("A signature filter shows only items checked to that state; unchecked ones wait")
    func signature() {
        let intact = Self.item(.photo), altered = Self.item(.photo), unchecked = Self.item(.photo)
        let states: [UUID: GalleryFilter.Signature] = [intact.id: .intact, altered.id: .needsALook]
        #expect(GalleryFilter(signature: .intact).apply([intact, altered, unchecked], states: states).map(\.id) == [intact.id])
        #expect(GalleryFilter(signature: .needsALook).apply([intact, altered, unchecked], states: states).map(\.id) == [altered.id])
        #expect(GalleryFilter(signature: nil).apply([intact, altered, unchecked], states: states).count == 3)
    }

    @Test("Search reads notes, hash and folder, ignoring case and outer spaces")
    func search() {
        let note = Self.item(.photo, notes: "Water damage under the sink")
        let hash = Self.item(.photo, sha: "9f" + String(repeating: "0", count: 62))
        let folder = Self.item(.audio, folder: "Harbour")
        let other = Self.item(.photo)
        let items = [note, hash, folder, other]
        #expect(GalleryFilter(query: "  SINK ").apply(items, states: [:]).map(\.id) == [note.id])
        #expect(GalleryFilter(query: "9F00").apply(items, states: [:]).map(\.id) == [hash.id])
        #expect(GalleryFilter(query: "harb").apply(items, states: [:]).map(\.id) == [folder.id])
        #expect(GalleryFilter(query: "   ").activeCount == 0)
    }

    @Test("The item on screen stays even when it stops matching")
    func keepsCurrent() {
        let photo = Self.item(.photo), audio = Self.item(.audio, minutes: 1)
        let shown = GalleryFilter(kinds: [.audio]).apply([photo, audio], states: [:], keep: [photo.id])
        #expect(shown.map(\.id) == [audio.id, photo.id])
    }

    // MARK: Video

    @Test("Frames: index at a time, start of a frame, and the last one")
    func frames() {
        #expect(VideoScrub.frameIndex(at: 0, fps: 30) == 0)
        #expect(VideoScrub.frameIndex(at: 1.0 / 30, fps: 30) == 1)
        #expect(VideoScrub.frameIndex(at: 0.999, fps: 30) == 29)
        #expect(VideoScrub.frameIndex(at: 2, fps: 29.97) == 59)
        #expect(VideoScrub.frameIndex(at: -1, fps: 30) == 0)
        #expect(VideoScrub.frameIndex(at: 5, fps: 0) == 0)
        #expect(abs(VideoScrub.time(ofFrame: 45, fps: 30) - 1.5) < 1e-9)
        #expect(VideoScrub.lastFrame(duration: 4, fps: 30) == 119)
        #expect(VideoScrub.lastFrame(duration: 0, fps: 30) == 0)
    }

    @Test("Stepping moves whole frames and stays inside the video")
    func stepping() {
        #expect(VideoScrub.stepped(from: 1.0, by: 1, fps: 30, duration: 4) == 31)
        #expect(VideoScrub.stepped(from: 1.0, by: -1, fps: 30, duration: 4) == 29)
        #expect(VideoScrub.stepped(from: 0, by: -1, fps: 30, duration: 4) == 0)
        #expect(VideoScrub.stepped(from: 3.99, by: 5, fps: 30, duration: 4) == 119)
        #expect(VideoScrub.stepped(from: 1.0, by: 10, fps: 60, duration: 4) == 70)
    }

    @Test("Scrubbing maps a finger across the strip to a time and back")
    func scrub() {
        #expect(VideoScrub.time(atX: 150, width: 300, duration: 8) == 4)
        #expect(VideoScrub.time(atX: -20, width: 300, duration: 8) == 0)
        #expect(VideoScrub.time(atX: 400, width: 300, duration: 8) == 8)
        #expect(VideoScrub.time(atX: 10, width: 0, duration: 8) == 0)
        #expect(VideoScrub.x(at: 2, width: 300, duration: 8) == 75)
        #expect(VideoScrub.x(at: 20, width: 300, duration: 8) == 300)
    }

    @Test("The filmstrip takes a thumbnail from the middle of each stretch")
    func filmstrip() {
        #expect(VideoScrub.thumbnailTimes(duration: 8, count: 4) == [1, 3, 5, 7])
        #expect(VideoScrub.thumbnailTimes(duration: 0, count: 4).isEmpty)
        #expect(VideoScrub.thumbnailCount(width: 320, height: 40, aspect: 16.0 / 9) == 5)
        #expect(VideoScrub.thumbnailCount(width: 320, height: 40, aspect: 9.0 / 16) == 15)
        #expect(VideoScrub.thumbnailCount(width: 4000, height: 40, aspect: 1) == 16)
        #expect(VideoScrub.thumbnailCount(width: 0, height: 40, aspect: 1) == 1)
    }

    @Test("Markers: next and previous from the playhead")
    func markers() {
        let marks = [9.5, 3.2, 6.0]
        #expect(VideoScrub.nextMarker(after: 0, in: marks) == 3.2)
        #expect(VideoScrub.nextMarker(after: 3.2, in: marks) == 6.0)
        #expect(VideoScrub.nextMarker(after: 9.5, in: marks) == nil)
        #expect(VideoScrub.previousMarker(before: 6.5, in: marks) == 3.2)
        #expect(VideoScrub.previousMarker(before: 7.5, in: marks) == 6.0)
        #expect(VideoScrub.previousMarker(before: 3.5, in: marks) == nil)
    }

    @Test("Speeds and timecodes")
    func labels() {
        #expect(VideoScrub.speeds.first == 0.25 && VideoScrub.speeds.last == 2)
        #expect(VideoScrub.speedLabel(1) == "1×")
        #expect(VideoScrub.speedLabel(0.25) == "0.25×")
        #expect(VideoScrub.speedLabel(1.5) == "1.5×")
        #expect(VideoScrub.timecode(0, fps: 30) == "00:00.00")
        #expect(VideoScrub.timecode(62.5, fps: 30) == "01:02.15")
        #expect(VideoScrub.timecode(3725.0, fps: 25) == "1:02:05.00")
        #expect(VideoScrub.timecode(1.9999, fps: 30) == "00:01.29")
    }

    // MARK: Capture facts

    @Test("Signed capture settings win over the file's own metadata, and say so")
    func cameraFacts() {
        let signed = ["camera": "Back Wide Camera (physical)", "exposure_duration_s": "0.00833", "iso": "64",
                      "white_balance": "locked at 5600 K", "exposure_bias_ev": "+0.7"]
        let photo = CaptureFacts.PhotoMetadata(pixelWidth: 4032, pixelHeight: 3024, fNumber: 1.78, focalLength35mm: 24,
                                               exposureTime: 0.5, iso: 800, whiteBalance: 0, lensModel: "Other lens")
        let facts = CaptureFacts.camera(signed: signed, photo: photo)
        #expect(facts.map(\.label) == ["Lens", "Focal length", "Exposure", "ISO", "White balance", "Resolution"])
        #expect(facts[0] == .init("Lens", "Back Wide Camera", .signed))
        #expect(facts[1] == .init("Focal length", "24 mm · ƒ/1.8", .file))
        #expect(facts[2] == .init("Exposure", "1/120 s · +0.7 EV", .signed))
        #expect(facts[3] == .init("ISO", "64", .signed))
        #expect(facts[4] == .init("White balance", "Locked at 5600 K", .signed))
        #expect(facts[5] == .init("Resolution", "4032 × 3024 · 12.2 MP", .file))
    }

    @Test("Without signed settings the file's metadata is used, labelled as such")
    func fileFacts() {
        let photo = CaptureFacts.PhotoMetadata(pixelWidth: 100, pixelHeight: 50, exposureTime: 2, iso: 800, whiteBalance: 1,
                                               lensModel: "iPhone back camera")
        let facts = CaptureFacts.camera(signed: [:], photo: photo)
        #expect(facts.allSatisfy { $0.source == .file })
        #expect(facts.map(\.value) == ["iPhone back camera", "2.0 s", "800", "Set by hand", "100 × 50 · 0.0 MP"])
        #expect(CaptureFacts.camera(signed: [:], photo: nil).isEmpty)
    }

    @Test("Clock source and coordinates are written plainly")
    func clockAndPlace() {
        #expect(CaptureFacts.Clock.phone.label == "Phone clock")
        #expect(CaptureFacts.Clock.trustedAtSigning(authority: "timestamp.sectigo.com").label == "Trusted timestamp (timestamp.sectigo.com)")
        #expect(CaptureFacts.Clock.trustedLater.label.hasPrefix("Phone clock"))
        #expect(CaptureFacts.coordinates(latitude: 52.516275, longitude: 13.377704, accuracy: 8) == "52.516275, 13.377704 · ±8 m")
        #expect(CaptureFacts.shutter(0) == nil)
    }

    // MARK: Rotate and crop

    @Test("Quarter turns swap the sides; crops land on whole pixels inside the picture")
    func crop() {
        #expect(CropGeometry.normalisedTurns(-1) == 3)
        #expect(CropGeometry.normalisedTurns(5) == 1)
        #expect(CropGeometry.rotatedSize(CGSize(width: 400, height: 300), turns: 1) == CGSize(width: 300, height: 400))
        #expect(CropGeometry.rotatedSize(CGSize(width: 400, height: 300), turns: 2) == CGSize(width: 400, height: 300))
        let rect = CropGeometry.pixelRect(normalised: CGRect(x: 0.1, y: 0.25, width: 0.5, height: 0.5), in: CGSize(width: 400, height: 300))
        #expect(rect == CGRect(x: 40, y: 75, width: 200, height: 150))
        let outside = CropGeometry.pixelRect(normalised: CGRect(x: -0.5, y: 0.9, width: 2, height: 0.5), in: CGSize(width: 400, height: 300))
        #expect(outside == CGRect(x: 0, y: 270, width: 400, height: 30))
    }

    @Test("Aspect presets centre the largest crop; an untouched edit is no edit")
    func presets() {
        let square = CropGeometry.centred(aspect: 1, in: CGSize(width: 400, height: 200))
        #expect(abs(square.minX - 0.25) < 1e-9 && abs(square.width - 0.5) < 1e-9 && square.height == 1)
        let tall = CropGeometry.centred(aspect: 0.5, in: CGSize(width: 100, height: 100))
        #expect(abs(tall.width - 0.5) < 1e-9)
        let wide = CropGeometry.centred(aspect: 2, in: CGSize(width: 100, height: 100))
        #expect(abs(wide.minY - 0.25) < 1e-9 && abs(wide.height - 0.5) < 1e-9)
        #expect(CropGeometry.centred(aspect: nil, in: CGSize(width: 1, height: 1)) == CGRect(x: 0, y: 0, width: 1, height: 1))
        #expect(!CropGeometry.isEdit(turns: 4, crop: CGRect(x: 0, y: 0, width: 1, height: 1)))
        #expect(CropGeometry.isEdit(turns: 1, crop: CGRect(x: 0, y: 0, width: 1, height: 1)))
        #expect(CropGeometry.isEdit(turns: 0, crop: CGRect(x: 0.1, y: 0, width: 0.9, height: 1)))
        #expect(CropGeometry.describe(turns: 1, cropPixels: CGSize(width: 300, height: 200)) == "Rotated 90° right; cropped to 300 × 200")
        #expect(CropGeometry.describe(turns: 0, cropPixels: CGSize(width: 300, height: 200)) == "Cropped to 300 × 200")
    }

    // MARK: Swipe up

    @Test("A mostly upward drag starts the info swipe; a short or slow one doesn't open it")
    func infoSwipe() {
        #expect(ViewerInfoSwipe.starts(dx: 2, dy: -8))
        #expect(!ViewerInfoSwipe.starts(dx: 10, dy: -8))
        #expect(!ViewerInfoSwipe.starts(dx: 0, dy: 8))
        #expect(ViewerInfoSwipe.opens(dy: -80, velocityY: 0))
        #expect(ViewerInfoSwipe.opens(dy: -20, velocityY: -900))
        #expect(!ViewerInfoSwipe.opens(dy: -20, velocityY: -100))
        #expect(!ViewerInfoSwipe.opens(dy: .nan, velocityY: -900))
    }

    // MARK: Noise log chart

    static func log(seconds: Int = 20) -> NoiseLog {
        let readings = (0..<seconds).map { NoiseLog.rounded(NoiseReading(second: $0, leq: 40 + Double($0 % 5), lmax: 50 + Double($0 % 7))) }
        return NoiseLog(startedAt: start, endedAt: start.addingTimeInterval(Double(seconds)), timeZone: "UTC",
                        calibrationOffset: 0, sampleRate: 48_000, deviceModel: "iPhone17,1", systemVersion: "iOS 26.2",
                        appVersion: "1.6", input: "iPhone microphone", threshold: 75, holdSeconds: 5, readings: readings)
    }

    @Test("The chart reads the signed SVG's JSON block, every reading")
    func chartFromJSON() throws {
        let log = Self.log()
        let chart = try #require(NoiseLogChartData.read(svg: Data(log.svg().utf8)))
        #expect(chart.source == .json)
        #expect(chart.readings == log.readings)
        #expect(chart.log?.threshold == 75)
        #expect(chart.levelRange() == 30...90)
    }

    @Test("Without the JSON block, the CSV block gives the readings")
    func chartFromCSV() throws {
        let log = Self.log(seconds: 5)
        let svg = log.svg().replacingOccurrences(of: NoiseLog.jsonElementID, with: "removed")
        let chart = try #require(NoiseLogChartData.read(svg: Data(svg.utf8)))
        #expect(chart.source == .csv)
        #expect(chart.log == nil)
        #expect(chart.readings == log.readings)
        #expect(NoiseLogChartData.read(svg: Data("<svg/>".utf8)) == nil)
    }

    @Test("CSV rows that don't parse are skipped")
    func csvRows() {
        let readings = NoiseLogChartData.readings(csv: "second,time_utc,laeq_1s_db,lafmax_db\n0,t,41.5,50.0\nbad,row\n2,t,nan,1\n3,t,42.0,51.5\n")
        #expect(readings == [NoiseReading(second: 0, leq: 41.5, lmax: 50), NoiseReading(second: 3, leq: 42, lmax: 51.5)])
    }

    @Test("Selecting a point finds the nearest second")
    func nearest() throws {
        let chart = try #require(NoiseLogChartData.read(svg: Data(Self.log(seconds: 10).svg().utf8)))
        #expect(chart.reading(nearest: 3.4)?.second == 3)
        #expect(chart.reading(nearest: 3.6)?.second == 4)
        #expect(chart.reading(nearest: -5)?.second == 0)
        #expect(chart.reading(nearest: 99)?.second == 9)
        #expect(chart.points(count: 4).count <= 4)
    }
}
