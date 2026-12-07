import ActivityKit
import Foundation

/// Starts, updates and ends the recording Live Activity.
@MainActor
final class RecordingActivityController {
    private var activity: Activity<RecordingAttributes>?

    /// A recording Live Activity left by a run that ended mid-recording (killed, crashed)
    /// would show "Recording" with a running clock and dead buttons. Call at launch.
    nonisolated static func endLeftovers() {
        Task.detached {
            for leftover in Activity<RecordingAttributes>.activities {
                await leftover.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    func start(mode: String, at date: Date) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        end()
        let state = RecordingAttributes.ContentState(startedAt: date, markers: 0)
        activity = try? Activity.request(attributes: RecordingAttributes(mode: mode), content: .init(state: state, staleDate: nil))
    }

    // Activity is not Sendable, so the tasks look it up by id instead of capturing it.
    func update(markers: Int) {
        guard let activity else { return }
        let id = activity.id
        let state = RecordingAttributes.ContentState(startedAt: activity.content.state.startedAt, markers: markers)
        Task.detached {
            for current in Activity<RecordingAttributes>.activities where current.id == id {
                await current.update(.init(state: state, staleDate: nil))
            }
        }
    }

    func end() {
        guard let activity else { return }
        let id = activity.id
        self.activity = nil
        Task.detached {
            for current in Activity<RecordingAttributes>.activities where current.id == id {
                await current.end(nil, dismissalPolicy: .immediate)
            }
        }
    }
}
