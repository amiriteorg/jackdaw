import Foundation
import Testing
@testable import JackdawCore

@Suite("Manual capture")
struct ManualCaptureTests {
    @Test("Shutter speeds read as on a dial")
    func shutterLabels() {
        #expect(ManualExposure.shutterLabel(1.0 / 250) == "1/250")
        #expect(ManualExposure.shutterLabel(1.0 / 8000) == "1/8000")
        #expect(ManualExposure.shutterLabel(1.0 / 4) == "1/4")
        #expect(ManualExposure.shutterLabel(0.5) == "0.5\"")
        #expect(ManualExposure.shutterLabel(1) == "1\"")
        #expect(ManualExposure.kelvinLabel(5600) == "5600K")
    }

    @Test("A device's range limits the scale, and its own ends stay reachable")
    func ranges() {
        // An iPhone main camera: about 1/45000 s to 1 s, ISO about 32 to 3072.
        let speeds = ManualExposure.values(ManualExposure.shutterSpeeds, within: (1.0 / 45000)...1)
        #expect(speeds.first == 1.0 / 45000)
        #expect(speeds.last == 1)
        let iso = ManualExposure.values(ManualExposure.isoValues, within: 32...3072)
        #expect(iso.first == 32)
        #expect(iso.last == 3072)
        #expect(iso.contains(100) && !iso.contains(25) && !iso.contains(3200))
        #expect(ManualExposure.nearest(1.0 / 240, in: speeds) == speeds.firstIndex(of: 1.0 / 250))
    }

    @Test("Changing ISO or shutter alone keeps the exposure, within the device's limits")
    func equivalence() {
        #expect(ManualExposure.equivalentDuration(1.0 / 100, fromISO: 100, toISO: 400, within: (1.0 / 8000)...1) == 1.0 / 400)
        #expect(ManualExposure.equivalentISO(100, fromDuration: 1.0 / 100, toDuration: 1.0 / 400, within: 32...3072) == 400)
        #expect(ManualExposure.equivalentISO(1000, fromDuration: 1.0 / 30, toDuration: 1.0 / 4000, within: 32...3072) == 3072)
    }

    @Test("Shutter or ISO priority keeps the metered brightness; both set is full manual")
    func priority() throws {
        let metered = (duration: 1.0 / 100, iso: 200.0)
        let d = (1.0 / 8000)...1.0, i = 32.0...3072
        #expect(ManualExposure.resolve(shutter: nil, iso: nil, metered: metered, durations: d, isos: i) == nil)
        let shutter = try #require(ManualExposure.resolve(shutter: 1.0 / 400, iso: nil, metered: metered, durations: d, isos: i))
        #expect(shutter.duration == 1.0 / 400 && shutter.iso == 800)
        let iso = try #require(ManualExposure.resolve(shutter: nil, iso: 50, metered: metered, durations: d, isos: i))
        #expect(iso.iso == 50 && iso.duration == 1.0 / 25)
        let both = try #require(ManualExposure.resolve(shutter: 2, iso: 10, metered: metered, durations: d, isos: i))
        #expect(both.duration == 1 && both.iso == 32)
    }

    @Test("Compensation in a priority mode moves the value that follows, by stops")
    func priorityCompensation() throws {
        let metered = (duration: 1.0 / 100, iso: 200.0)
        let d = (1.0 / 8000)...1.0, i = 32.0...3072
        let brighter = try #require(ManualExposure.resolve(shutter: 1.0 / 400, iso: nil, metered: metered, durations: d, isos: i, bias: 1))
        #expect(brighter.duration == 1.0 / 400 && brighter.iso == 1600)
        let darker = try #require(ManualExposure.resolve(shutter: nil, iso: 200, metered: metered, durations: d, isos: i, bias: -1))
        #expect(darker.iso == 200 && darker.duration == 1.0 / 200)
        let both = try #require(ManualExposure.resolve(shutter: 1.0 / 400, iso: 800, metered: metered, durations: d, isos: i, bias: 2))
        #expect(both.duration == 1.0 / 400 && both.iso == 800)
    }

    @Test("Focal lengths: an iPhone main lens (about 73.5° across) is 24 mm")
    func focalLengths() {
        #expect(FocalLength.label(FocalLength.equivalent(horizontalFieldOfView: 73.5)) == "24 mm")
        #expect(FocalLength.label(FocalLength.equivalent(horizontalFieldOfView: 73.5, zoom: 2)) == "48 mm")
        #expect(FocalLength.equivalent(horizontalFieldOfView: 0) == 0)
    }

    /// A luma plane: left half black, right half white, with `edge` sharp or blurred.
    func plane(width: Int = 64, height: Int = 48, blurred: Bool = false) -> [UInt8] {
        var p = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let v: Int
                if blurred { v = min(255, max(0, (x - width / 2 + 16) * 255 / 32)) } else { v = x < width / 2 ? 0 : 255 }
                p[y * width + x] = UInt8(v)
            }
        }
        return p
    }

    @Test("The histogram counts brightness and clipping")
    func histogram() {
        let p = plane()
        let h = p.withUnsafeBytes { FrameAnalysis.histogram(luma: $0, width: 64, height: 48, rowBytes: 64, bins: 4, step: 1) }
        #expect(h.bins == [0.5, 0, 0, 0.5])
        #expect(h.clippedHighlights == 0.5)
        #expect(h.clippedShadows == 0.5)
        let short = [UInt8](repeating: 0, count: 10)
        #expect(short.withUnsafeBytes { FrameAnalysis.histogram(luma: $0, width: 64, height: 48, rowBytes: 64) } == .empty)
    }

    @Test("Peaking marks a sharp edge and not a soft one")
    func peaking() {
        let sharp = plane().withUnsafeBytes { FrameAnalysis.peaking(luma: $0, width: 64, height: 48, rowBytes: 64, columns: 8, rows: 6) }
        let soft = plane(blurred: true).withUnsafeBytes { FrameAnalysis.peaking(luma: $0, width: 64, height: 48, rowBytes: 64, columns: 8, rows: 6) }
        // The edge runs down the middle: columns 3 and 4 hold it.
        #expect((0..<6).allSatisfy { sharp[$0 * 8 + 3] == 255 || sharp[$0 * 8 + 4] == 255 })
        #expect(sharp.filter { $0 == 255 }.count <= 12)
        #expect(soft.allSatisfy { $0 == 0 })
    }

    @Test("Zebras mark the cells about to clip to white, and only those")
    func zebras() {
        // Left half blown out (250), right half bright but holding detail (230).
        let width = 64, height = 48
        var bytes = [UInt8](repeating: 230, count: width * height)
        for y in 0..<height { for x in 0..<(width / 2) { bytes[y * width + x] = 250 } }
        let mask = bytes.withUnsafeBytes { FrameAnalysis.zebra(luma: $0, width: width, height: height, rowBytes: width, columns: 8, rows: 6) }
        #expect(mask.count == 48)
        for row in 0..<6 {
            #expect((0..<4).allSatisfy { mask[row * 8 + $0] == 255 }, "row \(row) left")
            #expect((4..<8).allSatisfy { mask[row * 8 + $0] == 0 }, "row \(row) right")
        }
        // Rows padded past the width are read by rowBytes, not width.
        var padded = [UInt8](repeating: 0, count: 80 * height)
        for y in 0..<height { for x in 0..<width { padded[y * 80 + x] = 252 } }
        let full = padded.withUnsafeBytes { FrameAnalysis.zebra(luma: $0, width: width, height: height, rowBytes: 80, columns: 8, rows: 6) }
        #expect(full.allSatisfy { $0 == 255 })
        // Too small a buffer for the size given: nothing, rather than a read past the end.
        let short = [UInt8](repeating: 255, count: 10).withUnsafeBytes { FrameAnalysis.zebra(luma: $0, width: width, height: height, rowBytes: width, columns: 8, rows: 6) }
        #expect(short.isEmpty)
    }

    @Test("Overlays from a frame land on the picture, which the viewfinder shows whole")
    func overlayPlacement() {
        // A 3:4 photo frame on a 402 × 874 point screen: letterboxed, full width, centred.
        let shown = FrameAnalysis.shown(frameWidth: 3024, frameHeight: 4032, in: 402, 874)
        #expect(abs(shown.minX) < 0.001 && abs(shown.width - 402) < 0.001)
        #expect(abs(shown.height - 536) < 0.001 && abs(shown.minY - 169) < 0.001)
        // A 16:9 video frame on a wide view: pillarboxed, full height.
        let video = FrameAnalysis.shown(frameWidth: 1920, frameHeight: 1080, in: 1000, 400)
        #expect(abs(video.height - 400) < 0.001 && abs(video.midX - 500) < 0.001)
        #expect(abs(video.width - 400 * 16 / 9) < 0.001)
        #expect(FrameAnalysis.shown(frameWidth: 0, frameHeight: 4, in: 10, 10) == .zero)
    }

    @Test("The focus loupe stays on the picture, never on the band around it")
    func loupeStaysOnThePicture() {
        let size = CGSize(width: 402, height: 874)
        let picture = FrameAnalysis.shown(frameWidth: 3, frameHeight: 4, in: 402, 874)  // y 169…705
        func covered(_ anchor: CGPoint) -> Bool {
            // Magnified about the anchor, the picture must still cover the whole view.
            let top = anchor.y + 2.5 * (picture.minY - anchor.y), bottom = anchor.y + 2.5 * (picture.maxY - anchor.y)
            let left = anchor.x + 2.5 * (picture.minX - anchor.x), right = anchor.x + 2.5 * (picture.maxX - anchor.x)
            return top <= 0.001 && bottom >= size.height - 0.001 && left <= 0.001 && right >= size.width - 0.001
        }
        // A tap near the picture's top edge, as on the lamp in the field report.
        let nearTop = FrameAnalysis.loupeAnchor(CGPoint(x: 200, y: 180), picture: picture, in: size, scale: 2.5)
        #expect(covered(nearTop))
        #expect(covered(FrameAnalysis.loupeAnchor(CGPoint(x: 5, y: 700), picture: picture, in: size, scale: 2.5)))
        // In the middle the loupe stays where it was asked.
        let middle = FrameAnalysis.loupeAnchor(CGPoint(x: 150, y: 430), picture: picture, in: size, scale: 2.5)
        #expect(middle == CGPoint(x: 150, y: 430))
    }
}
