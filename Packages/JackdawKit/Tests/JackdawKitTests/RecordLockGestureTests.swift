import Foundation
import Testing
@testable import JackdawCore

@Suite("Record lock")
struct RecordLockGestureTests {
    @Test("Only a deliberate swipe up from the shutter locks")
    func locks() {
        #expect(RecordLockGesture.locks(dx: 0, dy: -60))
        #expect(RecordLockGesture.locks(dx: 30, dy: -60))
        #expect(!RecordLockGesture.locks(dx: 0, dy: -40))        // not far enough
        #expect(!RecordLockGesture.locks(dx: 0, dy: 80))         // downward
        #expect(!RecordLockGesture.locks(dx: 90, dy: -60))       // mostly sideways, towards Mark or Dark
        #expect(!RecordLockGesture.locks(dx: .nan, dy: -100))
        #expect(RecordLockGesture.progress(dy: -28) == 0.5)
        #expect(RecordLockGesture.progress(dy: 20) == 0)
        #expect(RecordLockGesture.progress(dy: -200) == 1)
    }
}
