/// Runs one request at a time and, while one runs, keeps only the latest of those that
/// arrive. Rebuilding the camera for a mode, a lens or a recovery holds it for about a
/// second; queued one per tap, quick taps stalled the camera for seconds on end. Collapsed,
/// any burst of taps costs at most the rebuild under way and one more.
///
/// Every `submit` returns once the camera has settled: the run under way and the latest
/// request after it have finished.
@MainActor
public final class LatestRequest<Request> {
    private let perform: @MainActor (Request) async -> Void
    /// Combines a waiting request with the one replacing it, so what the waiting one needed
    /// isn't lost (a rebuild asked to be forced stays forced). By default the new one wins.
    private let merge: @MainActor (Request, Request) -> Request
    private var pending: Request?
    private var running: Task<Void, Never>?

    public init(merge: @escaping @MainActor (_ waiting: Request, _ new: Request) -> Request = { _, new in new },
                perform: @escaping @MainActor (Request) async -> Void) {
        self.merge = merge
        self.perform = perform
    }

    /// A run is under way, or waiting to start.
    public var isBusy: Bool { running != nil }

    public func submit(_ request: Request) async {
        pending = pending.map { merge($0, request) } ?? request
        if running == nil {
            running = Task { [weak self] in
                // On the main actor throughout: taking `pending` and clearing `running`
                // happen without a suspension between them, so no request is missed.
                while let self, let next = self.pending {
                    self.pending = nil
                    await self.perform(next)
                }
                self?.running = nil
            }
        }
        await idle()
    }

    /// Waits until nothing runs or waits to run.
    public func idle() async {
        while let running { await running.value }
    }
}
