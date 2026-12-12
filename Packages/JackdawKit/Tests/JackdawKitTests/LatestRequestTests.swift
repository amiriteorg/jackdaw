import Testing
@testable import JackdawCore

/// Taps that each ask for a camera rebuild (mode, lens, recovery) must not queue a rebuild
/// apiece: each costs the camera about a second, so five quick taps stalled it for five.
@Suite("Latest request")
@MainActor
struct LatestRequestTests {
    /// Records what ran; each run waits until `release` lets it finish.
    final class Recorder {
        var ran: [Int] = []
        var gates: [CheckedContinuation<Void, Never>] = []
        func release() { if !gates.isEmpty { gates.removeFirst().resume() } }
    }

    @Test("Requests made while one runs collapse into the latest")
    func collapses() async {
        let recorder = Recorder()
        let latest = LatestRequest<Int> { value in
            recorder.ran.append(value)
            await withCheckedContinuation { recorder.gates.append($0) }
        }
        let first = Task { await latest.submit(1) }
        while recorder.ran.isEmpty { await Task.yield() }
        #expect(latest.isBusy)
        // Four more taps while the first rebuild runs.
        let others = (2...5).map { value in Task { await latest.submit(value) } }
        for _ in 0..<20 { await Task.yield() }
        recorder.release()
        while recorder.ran.count < 2 { await Task.yield() }
        recorder.release()
        await first.value
        for other in others { await other.value }
        #expect(recorder.ran == [1, 5])
        #expect(!latest.isBusy)
    }

    @Test("Every caller returns only once the camera has settled on the latest request")
    func callersWaitForTheLatest() async {
        let recorder = Recorder()
        let latest = LatestRequest<Int> { value in
            recorder.ran.append(value)
            await withCheckedContinuation { recorder.gates.append($0) }
        }
        var returned: [Int] = []
        let first = Task { await latest.submit(1); returned.append(1) }
        while recorder.ran.isEmpty { await Task.yield() }
        let second = Task { await latest.submit(2); returned.append(2) }
        for _ in 0..<20 { await Task.yield() }
        recorder.release()
        for _ in 0..<20 { await Task.yield() }
        #expect(returned.isEmpty, "a caller returned before the latest request had run")
        recorder.release()
        await first.value
        await second.value
        #expect(Set(returned) == [1, 2])
        #expect(recorder.ran == [1, 2])
    }

    @Test("Requests apart in time each run")
    func sequential() async {
        var ran: [Int] = []
        let latest = LatestRequest<Int> { ran.append($0) }
        await latest.submit(1)
        await latest.submit(2)
        await latest.idle()
        #expect(ran == [1, 2])
    }
}
