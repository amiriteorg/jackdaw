import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

struct RecordingLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RecordingAttributes.self) { context in
            // Lock Screen
            HStack(spacing: 12) {
                Circle().fill(.red).frame(width: 10, height: 10)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Recording").font(.subheadline.weight(.semibold))
                    Text(context.attributes.mode + (context.state.markers > 0 ? " · \(context.state.markers) marks" : ""))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(timerInterval: context.state.startedAt...Date.distantFuture, countsDown: false)
                    .font(.title2.monospacedDigit().weight(.medium))
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 110)
                Button(intent: StopRecordingIntent()) { Image(systemName: "stop.fill") }
                    .tint(.red)
            }
            .padding(16)
            .activityBackgroundTint(.black)
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(context.attributes.mode, systemImage: context.attributes.mode == "Video" ? "video.fill" : "waveform")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.red)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(timerInterval: context.state.startedAt...Date.distantFuture, countsDown: false)
                        .font(.title3.monospacedDigit())
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: 90)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack(spacing: 12) {
                        Button(intent: MarkRecordingIntent()) {
                            Label(context.state.markers > 0 ? "Mark (\(context.state.markers))" : "Mark", systemImage: "flag.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .tint(.orange)
                        Button(intent: StopRecordingIntent()) {
                            Label("Stop", systemImage: "stop.fill").frame(maxWidth: .infinity)
                        }
                        .tint(.red)
                    }
                    .font(.subheadline.weight(.semibold))
                }
            } compactLeading: {
                Circle().fill(.red).frame(width: 8, height: 8)
            } compactTrailing: {
                Text(timerInterval: context.state.startedAt...Date.distantFuture, countsDown: false)
                    .monospacedDigit()
                    .frame(maxWidth: 46)
            } minimal: {
                Circle().fill(.red).frame(width: 8, height: 8)
            }
        }
    }
}
