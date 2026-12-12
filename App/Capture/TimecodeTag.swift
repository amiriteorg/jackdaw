import JackdawKit
import SwiftUI

/// The time of day as a timecode, HH:MM:SS:FF, while video records: what an editor lines
/// clips up by. The first frame's timecode is signed with the recording.
///
/// It reads the phone's clock, as the signed timecode does. A tag of its own, so its ticking
/// redraws nothing else; with Reduce Motion it moves once a second instead of every frame.
struct TimecodeTag: View {
    let rate: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.periodic(from: .now, by: reduceMotion ? 1 : 1 / Double(max(rate, 1)))) { context in
            let code = Timecode(timeOfDay: context.date, rate: rate)
            HUDTag("TC \(code)")
                .fixedSize()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Timecode")
                .accessibilityValue("\(code.spoken), \(rate) frames per second")
        }
    }
}
