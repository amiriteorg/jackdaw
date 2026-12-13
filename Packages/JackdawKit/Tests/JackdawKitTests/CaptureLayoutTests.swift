import CoreGraphics
import Testing
@testable import JackdawKit

@Suite("Capture layout")
struct CaptureLayoutTests {
    // iPhone 17 Pro's safe area, portrait; the HUD row and the three tiers of controls.
    let pro = CGSize(width: 402, height: 778)
    let hud = 44.0, controls = 192.0

    @Test("A photo sits between the HUD and the controls, full width, clear of both")
    func photoBetween() {
        let frame = CaptureLayout.photo(in: pro, aspect: 4.0 / 3, top: hud, bottom: controls)
        #expect(frame.width == 402)
        #expect(abs(frame.height - 536) < 0.001)
        #expect(frame.minY >= hud)
        #expect(frame.maxY <= pro.height - controls)
    }

    @Test("On a short phone the photo sits under the HUD and the controls overlap its foot")
    func photoShort() {
        let se = CGSize(width: 375, height: 647)
        let frame = CaptureLayout.photo(in: se, aspect: 4.0 / 3, top: hud, bottom: controls)
        #expect(abs(Double(frame.minY) - hud) < 0.001)
        #expect(frame.width == 375)
        #expect(frame.maxY > se.height - controls)
        #expect(frame.maxY <= se.height)
    }

    @Test("A frame too tall for the screen is fitted by its height, centred across")
    func photoTooTall() {
        let frame = CaptureLayout.photo(in: CGSize(width: 400, height: 300), aspect: 4.0 / 3, top: hud, bottom: controls)
        #expect(abs(frame.height - 256) < 0.001)
        #expect(abs(frame.midX - 200) < 0.001)
    }

    @Test("Video is shown whole and centred")
    func video() {
        let frame = CaptureLayout.centred(in: pro, aspect: 16.0 / 9)
        #expect(frame.width == 402)
        #expect(abs(frame.midY - pro.height / 2) < 0.001)
        #expect(frame.height <= pro.height)
    }
}
