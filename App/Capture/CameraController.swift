@preconcurrency import AVFoundation
import JackdawCore
import Observation
import Synchronization
import UIKit

/// Drives the camera for photo and video evidence.
///
/// The pipeline is set up to keep as much of the original signal as the hardware allows:
/// Bayer RAW (not ProRAW, which is computational) when available, no flash, no distortion
/// correction, no video stabilization (it crops and warps frames), and ProRes when the
/// device offers it.
///
/// Lenses: for JPEG photos and for video, the virtual multi-lens camera, so zoom moves
/// smoothly from lens to lens as in the Camera app. Each frame still comes from one physical
/// lens (no fusion of lenses, no automatic fallback to another lens for focus or light), the
/// lens used is recorded with each capture, and it is held for the whole of a recording.
/// Bayer RAW exists only on the physical lenses, so for RAW photos the camera switches
/// physical lenses itself as the zoom crosses them, under a brief blur.
@MainActor @Observable
final class CameraController {
    enum State: Equatable { case idle, unavailable(String), ready }

    /// A physical back camera.
    struct Lens: Identifiable, Equatable, Sendable {
        let id: String          // AVCaptureDevice.uniqueID
        let label: String       // ".5", "1", "3"
        let name: String        // "Ultra Wide", "Wide", "Telephoto"
        /// Field of view against the main lens: 0.5, 1, 4…
        var factor: Double = 1
        /// The most digital zoom the lens allows.
        var maxDigital: Double = 1
        /// 35 mm-equivalent focal length, from the lens's field of view.
        var millimetres: Double = 0

        var zoomLens: ZoomPlanner.Lens { ZoomPlanner.Lens(id: id, factor: factor, maxDigital: maxDigital) }
    }

    private(set) var state: State = .idle
    private(set) var isRecording = false
    /// When the first frame of the recording under way was captured; nil until the movie
    /// output has started writing, so the clock and markers count from the file's start.
    private(set) var recordingStarted: Date?
    private(set) var rawSupported = false
    /// The camera in use can take a Bayer RAW photo now. False on the multi-lens camera
    /// (JPEG photos), even where `rawSupported` says a physical lens could.
    private(set) var rawAvailable = false
    /// Microphone access is off, so video records without sound.
    private(set) var microphoneOff = false
    private(set) var videoCodecLabel = ""
    /// Set when ProRes could not start because Pro Video Storage isn't set up; Settings shows it.
    nonisolated(unsafe) static var proStorageNeeded = false
    /// The video pipeline is recording Apple Log (flat, ungraded).
    private(set) var logActive = false
    private(set) var lenses: [Lens] = []
    private(set) var currentLensID: String? {
        didSet {
            // The same lens position focuses at another distance on another lens: hand
            // focus back rather than silently focus somewhere else.
            if currentLensID != oldValue, oldValue != nil, manual.lensPosition != nil { setLensPosition(nil) }
        }
    }
    /// Set while the virtual multi-lens camera is in use (JPEG photos and video).
    private(set) var virtualZoom: VirtualZoom?
    /// The virtual camera's lenses (their ids), widest first.
    private var virtualLensIDs: [String] = []
    /// The virtual camera's lens held for the recording under way.
    private var recordingLensIndex: Int?
    /// A physical lens change is under way; the viewfinder is blurred over it.
    private(set) var switchingLens = false
    /// The latest zoom asked for during a lens change, applied once it is done; `final` when
    /// it came from the end of a pinch or a tapped stop, so it may still move to the best lens.
    private var pendingPinch: (zoom: Double, final: Bool)?
    /// Zoom against the main lens (0.5 … 20): the lens's own factor times its digital zoom.
    private(set) var zoom: Double = 1 {
        didSet { if zoom != oldValue { worker.showZoomOnControl(zoom) } }
    }
    /// How the next photo or recording is turned, in degrees (90 = portrait for the back
    /// camera, 0 and 180 = landscape). Set from the phone's orientation.
    var captureAngle: CGFloat = 90
    /// Focus and exposure are held at the point last long-pressed.
    private(set) var isLocked = false
    private(set) var exposureBias: Float = 0 {
        // The Camera Control's exposure slider shows the same compensation.
        didSet { if exposureBias != oldValue { worker.showBiasOnControl(exposureBias) } }
    }
    private(set) var biasRange: ClosedRange<Float> = -2...2
    /// Average input level while recording video, 0…1.
    private(set) var audioLevel: Float = 0

    /// What is set by hand; empty is fully automatic.
    private(set) var manual = ManualSettings()
    /// Exposure, focus and white balance now, refreshed while `readoutLive` is on.
    private(set) var readout: CameraReadout?
    /// Brightness of the latest analysed frame, while the histogram is wanted.
    private(set) var histogram: FrameAnalysis.Histogram = .empty
    /// Sharp edges in the latest analysed frame, while peaking is wanted.
    private(set) var peaking: MaskGrid?
    /// Highlights about to clip to white in the latest analysed frame, while zebras are wanted.
    private(set) var zebras: MaskGrid?
    /// Brightness bands of the latest analysed frame, while false colour is wanted
    /// (viewfinder aids, ViewfinderAids.swift).
    private(set) var falseColour: MaskGrid?
    private var readoutTask: Task<Void, Never>?
    /// Live values for the manual controls, a few times a second while they are on screen.
    var readoutLive = false {
        didSet {
            guard readoutLive != oldValue else { return }
            readoutTask?.cancel()
            guard readoutLive else { return }
            readoutTask = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }
                    #if DEBUG
                    if Self.isFake { return }
                    #endif
                    let now = await self.worker.readout()
                    if now != self.readout { self.readout = now }
                    try? await Task.sleep(for: .milliseconds(200))
                }
            }
        }
    }
    /// Which frame overlays are wanted; frames are analysed only while one is.
    var analysis = FrameAnalyser.Wants() {
        didSet {
            guard analysis != oldValue else { return }
            worker.setAnalysis(analysis)
            if !analysis.histogram { histogram = .empty }
            if !analysis.peaking { peaking = nil }
            if !analysis.zebras { zebras = nil }
            if !analysis.falseColour { falseColour = nil }
            #if DEBUG
            if Self.isFake { fakeAnalysis() }
            #endif
        }
    }

    /// Frames are flowing. False while iOS has interrupted the camera (another app, memory or
    /// heat pressure, a call) or after the capture service failed, even though `state` stays
    /// ready; the capture screen offers a restart when this stays false.
    private(set) var isStreaming = false
    /// The Camera Control's overlay fills the screen; on-screen controls under it step aside.
    private(set) var cameraControlFullscreen = false
    /// Why the camera is interrupted, when iOS says.
    private(set) var interruption: String?

    nonisolated let session = AVCaptureSession()
    private let worker = CameraWorker()
    private var meterTask: Task<Void, Never>?
    private var appleLog = false
    /// The last configuration asked for, so the camera can be rebuilt as it was.
    private var lastRequest: (forVideo: Bool, video: VideoFormat, rawPhotos: Bool)?
    private var observers: [NSObjectProtocol] = []
    private var recoveryAttempts = 0
    /// One camera rebuild at a time; taps that ask for more while one runs collapse into the
    /// latest (LatestRequest). Each rebuild holds the camera for about a second.
    @ObservationIgnored private var rebuilds: LatestRequest<Rebuild>!
    /// A rebuild is running or waiting: photos wait for it rather than starting another.
    var isRebuilding: Bool { rebuilds.isBusy }
    /// Photos taken but not yet handed back. Fast tapping can't stack more than a few: each
    /// RAW holds tens of megabytes until it is written.
    private(set) var photosInFlight = 0

    struct Rebuild {
        var forVideo: Bool
        var video: VideoFormat
        var appleLog: Bool
        var rawPhotos: Bool
        var lensID: String?
        var force: Bool
        var userZoom: Double?
    }

    init() {
        rebuilds = nil
        let center = NotificationCenter.default
        let session = session
        // Handlers get the interruption reason, the only part of a note they read.
        func on(_ name: Notification.Name, _ handle: @escaping @MainActor (Int?) -> Void) {
            observers.append(center.addObserver(forName: name, object: session, queue: .main) { note in
                let reason = note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int
                MainActor.assumeIsolated { handle(reason) }
            })
        }
        // A forced rebuild (a lens switch, a recovery) replaced by a plain one stays forced:
        // otherwise the plain one finds the same mode and keeps the old camera.
        rebuilds = LatestRequest(merge: { waiting, new in
            var merged = new
            merged.force = waiting.force || new.force
            return merged
        }) { [weak self] request in await self?.performRebuild(request) }
        worker.setControlHandlers(.init(zoom: { [weak self] wanted in
            self?.cameraControlZoom(to: wanted)
        }, settled: { [weak self] in
            self?.cameraControlSettled()
        }, bias: { [weak self] bias in
            Task { @MainActor in self?.setExposureBias(bias) }
        }, fullscreen: { [weak self] full in
            Task { @MainActor in self?.cameraControlFullscreen = full }
        }))
        worker.analyser.onResult { [weak self] histogram, peaking, zebras in
            Task { @MainActor in
                guard let self else { return }
                if let histogram, self.analysis.histogram { self.histogram = histogram }
                if let peaking, self.analysis.peaking { self.peaking = peaking }
                if let zebras, self.analysis.zebras { self.zebras = zebras }
            }
        }
        worker.analyser.onFalseColour { [weak self] grid in
            Task { @MainActor in
                guard let self, self.analysis.falseColour else { return }
                self.falseColour = grid
            }
        }
        on(AVCaptureSession.didStartRunningNotification) { [weak self] _ in
            self?.isStreaming = true
            self?.interruption = nil
            self?.recoveryAttempts = 0
        }
        on(AVCaptureSession.didStopRunningNotification) { [weak self] _ in self?.isStreaming = false }
        on(AVCaptureSession.wasInterruptedNotification) { [weak self] raw in
            self?.isStreaming = false
            self?.interruption = raw.flatMap(AVCaptureSession.InterruptionReason.init).map(Self.describe)
        }
        on(AVCaptureSession.interruptionEndedNotification) { [weak self] _ in
            self?.interruption = nil
            // Asked on the camera queue: reading the session here waits on its lock.
            Task { @MainActor in
                guard let self else { return }
                self.isStreaming = await self.worker.sessionRunning()
            }
        }
        on(AVCaptureSession.runtimeErrorNotification) { [weak self] _ in
            // The capture service failed or was reset (for example under memory pressure).
            // The worker tries to start the session again at once; if frames don't come
            // back, rebuild it, a few times with growing pauses.
            self?.isStreaming = false
            self?.scheduleRecovery()
        }
    }

    private func scheduleRecovery() {
        guard recoveryAttempts < 3 else { return }
        recoveryAttempts += 1
        let delay = Double(1 << (recoveryAttempts - 1))
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !self.isStreaming, !self.isRecording else { return }
            await self.recover()
        }
    }

    /// Rebuilds the capture pipeline with the last configuration: inputs, outputs and all.
    func recover() async {
        guard let last = lastRequest, !isRecording else { return }
        // A camera the user turned off can't be rebuilt: keep saying why, rather than the
        // "could not be opened" that trying would give.
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
            state = .unavailable(Self.cameraOff)
            return
        }
        await rebuilds.submit(Rebuild(forVideo: last.forVideo, video: last.video, appleLog: appleLog,
                                      rawPhotos: last.rawPhotos, lensID: currentLensID, force: true, userZoom: zoom))
        await restoreZoom()
        if await worker.sessionRunning() { isStreaming = true }
    }

    static let cameraOff = "Camera access is off. Turn it on in Settings › Jackdaw."

    private static func describe(_ reason: AVCaptureSession.InterruptionReason) -> String {
        switch reason {
        case .videoDeviceNotAvailableInBackground: "in the background"
        case .audioDeviceInUseByAnotherClient, .videoDeviceInUseByAnotherClient: "in use by another app"
        case .videoDeviceNotAvailableWithMultipleForegroundApps: "not available while another app is on screen"
        case .videoDeviceNotAvailableDueToSystemPressure: "paused by iOS: the phone is too hot or busy"
        default: "paused by iOS"
        }
    }

    func configure(forVideo: Bool, video: VideoFormat, appleLog: Bool = false, rawPhotos: Bool = false, frameRate: Int = 30) async {
        self.appleLog = appleLog
        worker.setFrameRate(frameRate)
        lastRequest = (forVideo, video, rawPhotos)
        #if DEBUG
        if Self.isFake { configureFake(); return }
        #endif
        guard await Self.authorize(.video) else {
            state = .unavailable(Self.cameraOff)
            return
        }
        if forVideo { microphoneOff = !(await Self.authorize(.audio)) }
        await rebuilds.submit(Rebuild(forVideo: forVideo, video: video, appleLog: appleLog,
                                      rawPhotos: rawPhotos, lensID: currentLensID, force: false, userZoom: zoom))
        await restoreZoom()
        isStreaming = await worker.sessionRunning() && interruption == nil
    }

    /// A new format or camera resets the zoom; put back what the user chose.
    private func restoreZoom() async {
        guard case .ready = state else { return }
        if let virtualZoom {
            zoom = Self.clamp(zoom, virtualZoom.range)
            noteVirtualLens()
            await worker.setZoom(virtualZoom.deviceZoom(for: zoom), rate: nil)
        } else if let lens = currentLens {
            let plan = ZoomPlanner.plan(zoom: zoom, on: lens.zoomLens)
            zoom = plan.zoom
            await worker.setZoom(plan.deviceZoom, rate: nil)
        }
    }

    private static func clamp(_ value: Double, _ range: ClosedRange<Double>) -> Double {
        min(max(value, range.lowerBound), range.upperBound)
    }

    /// The zoom range the virtual camera allows now: all lenses, or while recording the one
    /// held for the take.
    private func virtualRange(_ v: VirtualZoom) -> ClosedRange<Double> {
        guard isRecording, let index = recordingLensIndex else { return v.range }
        return v.range(onLens: index)
    }

    /// Keeps `currentLensID` on the virtual camera's lens for the zoom.
    private func noteVirtualLens() {
        guard let v = virtualZoom else { return }
        let index = recordingLensIndex ?? v.lensIndex(forDevice: v.deviceZoom(for: zoom))
        if virtualLensIDs.indices.contains(index) { currentLensID = virtualLensIDs[index] }
    }

    /// The Camera Control is zooming: as a pinch does, crossing lenses as it goes.
    private var cameraControlZooming = false

    private func cameraControlZoom(to wanted: Double) {
        cameraControlZooming = true
        pinch(to: wanted)
    }

    /// The Camera Control was let go: settle on the best lens for the zoom, as at the end of
    /// a pinch.
    private func cameraControlSettled() {
        guard cameraControlZooming else { return }
        cameraControlZooming = false
        guard let request = lastRequest else { return }
        Task { await setZoom(zoom, final: true, forVideo: request.forVideo, video: request.video) }
    }

    func selectLens(_ lens: Lens, forVideo: Bool, video: VideoFormat) async {
        await setZoom(lens.factor, final: true, forVideo: forVideo, video: video)
    }

    private var currentLens: Lens? { lenses.first { $0.id == currentLensID } }

    /// The zoom range the lenses cover now: the virtual camera's (one lens while recording),
    /// or the physical lenses'.
    var zoomRange: ClosedRange<Double> {
        if let virtualZoom { return virtualRange(virtualZoom) }
        return ZoomPlanner.range(lenses.map(\.zoomLens))
    }

    /// Follows a pinch. Requests are merged on the camera queue and eased in, so the picture
    /// tracks the fingers; the caller doesn't wait. On the virtual camera the zoom simply
    /// moves across its lenses. On physical lenses (RAW) the lens changes as the zoom crosses
    /// it, with a margin so a resting hand doesn't flick between two; never while recording.
    func pinch(to wanted: Double) {
        if let v = virtualZoom {
            zoom = Self.clamp(wanted, virtualRange(v))
            noteVirtualLens()
            worker.requestZoom(v.deviceZoom(for: zoom))
            return
        }
        guard let current = currentLens else { return }
        let all = lenses.map(\.zoomLens)
        let range = ZoomPlanner.range(all)
        if switchingLens {
            zoom = Self.clamp(wanted, range)
            // A pinch step doesn't replace a final zoom still waiting.
            if pendingPinch?.final != true { pendingPinch = (zoom, false) }
            return
        }
        if !isRecording, let request = lastRequest {
            let target = ZoomPlanner.pinchLens(zoom: wanted, current: current.zoomLens, lenses: all)
            if target.id != current.id {
                zoom = Self.clamp(wanted, range)
                // Marked now, not when the task starts, so the next pinch event waits for it.
                switchingLens = true
                Task { await switchLens(to: target.id, zoom: zoom, forVideo: request.forVideo, video: request.video) }
                return
            }
        }
        let plan = ZoomPlanner.plan(zoom: wanted, on: current.zoomLens)
        zoom = plan.zoom
        worker.requestZoom(plan.deviceZoom)
    }

    /// Moves to another physical lens with its crop already set, so its first frame shows the
    /// same framing, under a brief blur that covers the swap and the new lens settling.
    private func switchLens(to id: String, zoom wanted: Double, forVideo: Bool, video: VideoFormat) async {
        guard let lens = lenses.first(where: { $0.id == id }) else { return }
        switchingLens = true
        let plan = ZoomPlanner.plan(zoom: wanted, on: lens.zoomLens)
        currentLensID = lens.id
        let bias = exposureBias
        await rebuilds.submit(Rebuild(forVideo: forVideo, video: video, appleLog: appleLog,
                                      rawPhotos: lastRequest?.rawPhotos ?? true, lensID: lens.id, force: true,
                                      userZoom: plan.zoom))
        // A later request (a mode change, another lens) may have replaced this one; the
        // zoom and exposure then belong to it.
        if currentLensID == lens.id {
            // Exposure compensation carries over; a focus lock belongs to the old lens.
            if bias != 0, case .ready = state { setExposureBias(bias) }
            zoom = plan.zoom
        }
        try? await Task.sleep(for: .milliseconds(150))
        switchingLens = false
        // Catch up with a pinch that went on during the change; it may cross another lens.
        // A final one (the pinch ended, or a stop was tapped) settles on the best lens.
        if let pending = pendingPinch {
            pendingPinch = nil
            if pending.final {
                await setZoom(pending.zoom, final: true, forVideo: forVideo, video: video)
            } else {
                pinch(to: pending.zoom)
            }
        }
    }

    /// Zooms to `zoom` (against the main lens). While a pinch is under way (`final` false) it
    /// stays on the current lens and crops; when the pinch ends, or a zoom stop is tapped, it
    /// moves to the longest lens that reaches the zoom, so as much as possible is optical.
    /// While recording the lens never changes: that would cut the take.
    func setZoom(_ wanted: Double, final: Bool, forVideo: Bool, video: VideoFormat) async {
        if let v = virtualZoom {
            zoom = Self.clamp(wanted, virtualRange(v))
            noteVirtualLens()
            // A tap on a stop glides there; the end of a pinch is already there.
            await worker.setZoom(v.deviceZoom(for: zoom), rate: final ? 8 : nil)
            return
        }
        if switchingLens {
            pendingPinch = (wanted, final)
            return
        }
        guard let current = currentLens else { return }
        let lenses = self.lenses.map(\.zoomLens)
        let best = ZoomPlanner.plan(zoom: wanted, lenses: lenses)
        let switching = final && !isRecording && best.map { $0.lens.id != current.id } == true
        if switching, let best {
            await switchLens(to: best.lens.id, zoom: best.zoom, forVideo: forVideo, video: video)
            return
        }
        let plan = ZoomPlanner.plan(zoom: wanted, on: current.zoomLens)
        // During a pinch show what was asked for, so the gesture feels continuous even where
        // this lens can't follow; the lens change at the end delivers it.
        zoom = final || isRecording ? plan.zoom : min(max(wanted, ZoomPlanner.range(lenses).lowerBound), ZoomPlanner.range(lenses).upperBound)
        await worker.setZoom(plan.deviceZoom, rate: final && !isRecording ? 6 : nil)
    }

    private func performRebuild(_ request: Rebuild) async {
        let result = await worker.configure(session: session, forVideo: request.forVideo, video: request.video,
                                            appleLog: request.appleLog, rawPhotos: request.rawPhotos, lensID: request.lensID,
                                            force: request.force, userZoom: request.userZoom)
        apply(result)
    }

    /// Waits for any camera rebuild under way (and the latest one asked for) to finish.
    func rebuildsSettled() async { await rebuilds.idle() }

    private func apply(_ result: CameraWorker.ConfigureResult) {
        switch result {
        case .failure(let message):
            state = .unavailable(message)
        case .success(let info):
            rawSupported = info.rawSupported
            rawAvailable = info.rawAvailable
            videoCodecLabel = info.codec
            logActive = info.logActive
            lenses = info.lenses
            currentLensID = info.lensID
            virtualZoom = info.virtualZoom
            virtualLensIDs = info.virtualLensIDs
            biasRange = info.biasRange
            exposureBias = 0
            isLocked = false
            state = .ready
        }
    }

    func stop() {
        let session = session
        worker.queue.async { if session.isRunning { session.stopRunning() } }
    }

    /// Focuses and meters at `point` (device coordinates, 0…1). With `lock`, holds focus and
    /// exposure there until the next tap.
    func focus(at point: CGPoint, lock: Bool) {
        isLocked = lock
        exposureBias = 0
        worker.focus(at: point, lock: lock)
    }

    /// Back to continuous focus and exposure across the frame, with no compensation.
    func releaseFocus() {
        isLocked = false
        exposureBias = 0
        worker.releaseFocus()
    }

    // MARK: Manual

    /// A shutter speed in seconds, or nil for automatic.
    func setShutter(_ seconds: Double?) { updateManual { $0.shutter = seconds } }
    /// An ISO, or nil for automatic.
    func setISO(_ iso: Double?) { updateManual { $0.iso = iso } }
    /// A lens position, 0 (nearest) to 1 (farthest), or nil for autofocus.
    func setLensPosition(_ position: Float?) { updateManual { $0.lensPosition = position } }
    /// White balance in Kelvin, or nil for automatic.
    func setWhiteBalance(_ kelvin: Double?) { updateManual { $0.kelvin = kelvin } }
    /// Everything back to automatic.
    func resetManual() { updateManual { $0 = ManualSettings() } }

    private func updateManual(_ change: (inout ManualSettings) -> Void) {
        var next = manual
        let wasManual = next.exposureIsManual
        change(&next)
        if next.exposureIsManual, !wasManual {
            // Shutter or ISO priority starts from the exposure the camera had chosen, its
            // compensation included; compensation then counts from there.
            if let readout { next.metered = .init(duration: readout.duration, iso: readout.iso) }
            exposureBias = 0
            worker.setExposureBias(0)
        }
        if !next.exposureIsManual {
            next.metered = nil
            // Back to automatic: the camera's own compensation is what is shown.
            if wasManual { worker.setExposureBias(exposureBias) }
        }
        manual = next
        pushManual()
    }

    /// Sends what is set by hand to the camera, resolved against the metered exposure and,
    /// in a priority mode, the compensation.
    private func pushManual() {
        let next = manual
        var exposure: (duration: Double, iso: Double)?
        if let readout, let metered = next.metered {
            exposure = ManualExposure.resolve(shutter: next.shutter, iso: next.iso, metered: (metered.duration, metered.iso),
                                              durations: readout.durations, isos: readout.isos, bias: Double(exposureBias))
        }
        worker.setManual(.init(exposure: exposure, lensPosition: next.lensPosition, kelvin: next.kelvin))
        #if DEBUG
        if Self.isFake, var shown = readout {
            if let exposure { shown.duration = exposure.duration; shown.iso = exposure.iso }
            if let position = next.lensPosition { shown.lensPosition = position }
            readout = shown
        }
        #endif
    }

    #if DEBUG
    /// `-JackdawFakeCamera` (debug builds only): a stand-in camera for the Simulator, which
    /// has none, so the controls can be seen, tested and photographed. Nothing is captured:
    /// photos and recordings are generated pictures (`FakeCapture`), labelled as such.
    static let isFake = ProcessInfo.processInfo.arguments.contains("-JackdawFakeCamera")

    private func configureFake() {
        lenses = [Lens(id: "ultra", label: ".5", name: "Ultra Wide", factor: 0.5, maxDigital: 2, millimetres: 13),
                  Lens(id: "wide", label: "1", name: "Wide", factor: 1, maxDigital: 4, millimetres: 24),
                  Lens(id: "tele", label: "4", name: "Telephoto", factor: 4, maxDigital: 5, millimetres: 100)]
        currentLensID = "wide"
        rawSupported = true
        rawAvailable = true
        biasRange = -8...8
        if readout == nil {
            readout = CameraReadout(duration: 1.0 / 120, iso: 64, lensPosition: 0.62, kelvin: 5200,
                                    durations: (1.0 / 45000)...1, isos: 32...3072,
                                    canFocusManually: true, canExposeManually: true, canLockWhiteBalance: true)
        }
        state = .ready
        isStreaming = true
    }

    /// The stand-in recording under way: where its movie goes and who hears when it stops.
    private var fakeRecording: (url: URL, completion: @MainActor @Sendable (Result<(TimeInterval, [String: String]), Error>) -> Void)?

    /// The stand-in camera "records": the clock runs, and stopping writes a short generated
    /// movie (`FakeCapture`), so the recording controls and signing can be tested.
    private func startFakeRecording(to url: URL, completion: @escaping @MainActor @Sendable (Result<(TimeInterval, [String: String]), Error>) -> Void) {
        isRecording = true
        recordingStarted = Date()
        fakeRecording = (url, completion)
    }

    private func stopFakeRecording() {
        guard let recording = fakeRecording, let started = recordingStarted else { return }
        fakeRecording = nil
        let duration = Date().timeIntervalSince(started)
        Task {
            let result: Result<(TimeInterval, [String: String]), Error>
            do {
                try await FakeCapture.movie(to: recording.url, seconds: min(duration, 6))
                result = .success((min(duration, 6), FakeCapture.settings))
            } catch {
                result = .failure(error)
            }
            isRecording = false
            recordingStarted = nil
            recording.completion(result)
        }
    }

    /// A plausible histogram (a dusk scene) and peaking along the stand-in scene's edges.
    private func fakeAnalysis() {
        if analysis.histogram {
            let bins = (0..<64).map { i -> Float in
                let x = Float(i) / 63
                return 0.6 * exp(-pow((x - 0.18) / 0.08, 2)) + 0.35 * exp(-pow((x - 0.55) / 0.18, 2)) + 0.004
            }
            let sum = bins.reduce(0, +)
            histogram = .init(bins: bins.map { $0 / sum }, clippedHighlights: 0.02, clippedShadows: 0)
        }
        if analysis.peaking {
            let columns = 96, rows = 128
            var mask = [UInt8](repeating: 0, count: columns * rows)
            for (left, top, right) in [(8, 70, 30), (34, 58, 52), (56, 78, 70), (74, 64, 90)] {
                for x in left...right { mask[top * columns + x] = 255 }
                for y in top..<rows { mask[y * columns + left] = 255; mask[y * columns + right] = 255 }
            }
            peaking = MaskGrid(columns: columns, rows: rows, mask: mask, frameWidth: 3024, frameHeight: 4032)
        }
        if analysis.zebras {
            // A patch of bright sky over the right-hand towers.
            let columns = 96, rows = 128
            var mask = [UInt8](repeating: 0, count: columns * rows)
            for y in 18..<40 { for x in 58..<88 where (x - 73) * (x - 73) + (y - 29) * (y - 29) * 2 < 200 { mask[y * columns + x] = 255 } }
            zebras = MaskGrid(columns: columns, rows: rows, mask: mask, frameWidth: 3024, frameHeight: 4032)
        }
        if analysis.falseColour {
            // The same sky at white, its rim near white, and the towers' faces at mid grey.
            let columns = 96, rows = 128
            var bands = [UInt8](repeating: LumaBand.other.rawValue, count: columns * rows)
            for y in 14..<44 { for x in 54..<92 {
                let d = (x - 73) * (x - 73) + (y - 29) * (y - 29) * 2
                if d < 200 { bands[y * columns + x] = LumaBand.clippedHighlights.rawValue }
                else if d < 420 { bands[y * columns + x] = LumaBand.nearHighlights.rawValue }
            } }
            for y in 80..<rows { for x in 36..<50 { bands[y * columns + x] = LumaBand.midGrey.rawValue } }
            for y in 118..<rows { for x in 0..<columns where bands[y * columns + x] == 0 { bands[y * columns + x] = LumaBand.clippedShadows.rawValue } }
            falseColour = MaskGrid(columns: columns, rows: rows, mask: bands, frameWidth: 3024, frameHeight: 4032)
        }
    }
    #endif

    func setExposureBias(_ bias: Float) {
        let clamped = min(max(bias, biasRange.lowerBound), biasRange.upperBound)
        if manual.exposureIsManual {
            // Priority mode: compensation moves the value that follows. Both set by hand: none.
            guard manual.shutter == nil || manual.iso == nil else { return }
            exposureBias = clamped
            pushManual()
            return
        }
        exposureBias = clamped
        worker.setExposureBias(clamped)
    }

    /// Hears each analysed frame, on the analysis queue, while `analysis.frameTap` is on: for
    /// checks that read a whole frame (the lens-smudge check, ViewfinderAids.swift).
    func setFrameTap(_ tap: FrameAnalyser.FrameTap?) { worker.analyser.setFrameTap(tap) }

    /// Takes a photo. `completion` gets the unsigned file (named for the format actually
    /// captured, which may not be the extension of `url`), its format and a description of
    /// the capture settings, or an error.
    /// Two RAW photos or four others at a time: each holds its full-size buffers until it is
    /// written, and stacking more made the phone run short of memory.
    func photoSlotFree(raw: Bool) -> Bool { photosInFlight < (raw ? 2 : 4) }

    func capturePhoto(raw: Bool, to url: URL, completion: @escaping @MainActor @Sendable (Result<(URL, MediaFormat, [String: String]), Error>) -> Void) {
        #if DEBUG
        if Self.isFake {
            // Completes on a later turn of the main actor, as a real capture does.
            let result = Result { (try FakeCapture.photo(to: url), MediaFormat.jpeg, FakeCapture.settings) }
            Task { @MainActor in completion(result) }
            return
        }
        #endif
        guard photoSlotFree(raw: raw) else {
            completion(.failure(CameraError.busy))
            return
        }
        photosInFlight += 1
        worker.capturePhoto(raw: raw, to: url, angle: captureAngle) { result in
            Task { @MainActor in
                self.photosInFlight -= 1
                completion(result)
            }
        }
    }

    func startRecording(to url: URL, completion: @escaping @MainActor @Sendable (Result<(TimeInterval, [String: String]), Error>) -> Void) {
        #if DEBUG
        if Self.isFake { startFakeRecording(to: url, completion: completion); return }
        #endif
        // The virtual camera holds its current lens for the take (the movie output enforces it).
        recordingLensIndex = virtualZoom.map { $0.lensIndex(forDevice: $0.deviceZoom(for: zoom)) }
        isRecording = true
        recordingStarted = nil
        startMetering()
        worker.startRecording(to: url, angle: captureAngle, started: { [weak self] started, codec, log in
            Task { @MainActor in
                guard let self, self.isRecording else { return }
                self.recordingStarted = started
                // A fallback just before the start may have changed the format: show what records.
                self.videoCodecLabel = codec
                self.logActive = log
            }
        }) { [weak self] result in
            Task { @MainActor in
                self?.isRecording = false
                self?.recordingLensIndex = nil
                self?.recordingStarted = nil
                self?.meterTask?.cancel()
                self?.audioLevel = 0
                completion(result)
            }
        }
    }

    func stopRecording() {
        #if DEBUG
        if Self.isFake { stopFakeRecording(); return }
        #endif
        worker.stopRecording()
    }

    private func startMetering() {
        meterTask?.cancel()
        meterTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let db = await self.worker.audioPower()
                self.audioLevel = db.map { max(0, min(1, ($0 + 60) / 60)) } ?? 0
                try? await Task.sleep(for: .milliseconds(80))
            }
        }
    }

    static func authorize(_ media: AVMediaType) async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: media) {
        case .authorized: true
        case .notDetermined: await AVCaptureDevice.requestAccess(for: media)
        default: false
        }
    }
}

/// Exposure, focus and white balance as they are now, and what the camera allows.
struct CameraReadout: Equatable, Sendable {
    var duration: Double
    var iso: Double
    var lensPosition: Float
    var kelvin: Double
    var durations: ClosedRange<Double>
    var isos: ClosedRange<Double>
    var canFocusManually: Bool
    var canExposeManually: Bool
    var canLockWhiteBalance: Bool
}

/// What the photographer set by hand; nil is automatic. With only one of shutter and ISO
/// set, the other follows from `metered`, the camera's exposure when manual began.
struct ManualSettings: Equatable, Sendable {
    struct Metered: Equatable, Sendable { var duration: Double; var iso: Double }
    var shutter: Double?
    var iso: Double?
    var lensPosition: Float?
    var kelvin: Double?
    var metered: Metered?

    var exposureIsManual: Bool { shutter != nil || iso != nil }
    var isEmpty: Bool { !exposureIsManual && lensPosition == nil && kelvin == nil }
}

/// A coarse grid over the latest analysed frame: 255 marks a cell (sharp for peaking,
/// clipping for zebras).
struct MaskGrid: Equatable, Sendable {
    var columns: Int
    var rows: Int
    var mask: [UInt8]
    /// The analysed frame's size, for where the grid lies on the viewfinder.
    var frameWidth: Int
    var frameHeight: Int
}

/// Reads frames from a video data output, a few times a second, for the histogram, focus
/// peaking and zebras. Only while something on screen wants them.
final class FrameAnalyser: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, Sendable {
    struct Wants: Equatable, Sendable {
        var histogram = false
        var peaking = false
        var zebras = false
        /// Viewfinder aids (ViewfinderAids.swift): false colour, and frames for the lens check.
        var falseColour = false
        var frameTap = false
        var any: Bool { histogram || peaking || zebras || falseColour || frameTap }
    }
    typealias Delivery = @Sendable (FrameAnalysis.Histogram?, MaskGrid?, MaskGrid?) -> Void

    private let state = Mutex<(wants: Wants, last: UInt64)>((Wants(), 0))
    private let delivery = Mutex<Delivery?>(nil)
    /// About eight analyses a second: smooth enough to read, light on the battery.
    private static let interval: UInt64 = 120_000_000

    var wants: Wants { state.withLock { $0.wants } }
    func set(_ wants: Wants) { state.withLock { $0.wants = wants } }
    func onResult(_ deliver: @escaping Delivery) { delivery.withLock { $0 = deliver } }

    // Viewfinder aids, delivered on their own beside the overlays above.
    typealias FrameTap = @Sendable (CVPixelBuffer) -> Void
    private let falseColourDelivery = Mutex<(@Sendable (MaskGrid) -> Void)?>(nil)
    private let frameTap = Mutex<FrameTap?>(nil)
    func onFalseColour(_ deliver: @escaping @Sendable (MaskGrid) -> Void) { falseColourDelivery.withLock { $0 = deliver } }
    func setFrameTap(_ tap: FrameTap?) { frameTap.withLock { $0 = tap } }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = DispatchTime.now().uptimeNanoseconds
        guard let wants = state.withLock({ s -> Wants? in
            guard s.wants.any, now &- s.last >= Self.interval else { return nil }
            s.last = now
            return s.wants
        }), let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        let planar = CVPixelBufferIsPlanar(pixels)
        guard let base = planar ? CVPixelBufferGetBaseAddressOfPlane(pixels, 0) : CVPixelBufferGetBaseAddress(pixels) else { return }
        let width = planar ? CVPixelBufferGetWidthOfPlane(pixels, 0) : CVPixelBufferGetWidth(pixels)
        let height = planar ? CVPixelBufferGetHeightOfPlane(pixels, 0) : CVPixelBufferGetHeight(pixels)
        let rowBytes = planar ? CVPixelBufferGetBytesPerRowOfPlane(pixels, 0) : CVPixelBufferGetBytesPerRow(pixels)
        let luma = UnsafeRawBufferPointer(start: base, count: rowBytes * height)
        let histogram = wants.histogram
            ? FrameAnalysis.histogram(luma: luma, width: width, height: height, rowBytes: rowBytes, step: max(2, width / 240))
            : nil
        var peaking: MaskGrid?
        if wants.peaking {
            // Finer than the zebras: peaking traces edges, drawn as lines.
            let (columns, rows) = width >= height ? (192, 144) : (144, 192)
            peaking = MaskGrid(columns: columns, rows: rows,
                               mask: FrameAnalysis.peaking(luma: luma, width: width, height: height, rowBytes: rowBytes,
                                                           columns: columns, rows: rows),
                               frameWidth: width, frameHeight: height)
        }
        var zebras: MaskGrid?
        if wants.zebras {
            let (columns, rows) = width >= height ? (128, 96) : (96, 128)
            zebras = MaskGrid(columns: columns, rows: rows,
                              mask: FrameAnalysis.zebra(luma: luma, width: width, height: height, rowBytes: rowBytes,
                                                        columns: columns, rows: rows),
                              frameWidth: width, frameHeight: height)
        }
        delivery.withLock { $0 }?(histogram, peaking, zebras)
        if wants.falseColour, let deliver = falseColourDelivery.withLock({ $0 }) {
            // As fine as peaking: bands follow the scene's shapes.
            let (columns, rows) = width >= height ? (192, 144) : (144, 192)
            deliver(MaskGrid(columns: columns, rows: rows,
                             mask: FrameAnalysis.falseColour(luma: luma, width: width, height: height, rowBytes: rowBytes,
                                                             columns: columns, rows: rows),
                             frameWidth: width, frameHeight: height))
        }
        if wants.frameTap, let tap = frameTap.withLock({ $0 }) { tap(pixels) }
    }
}

enum CameraError: LocalizedError {
    case notStreaming
    case rejected(String)
    /// Too many photos still being processed; the tap is dropped, as the Camera app does.
    case busy
    var errorDescription: String? {
        switch self {
        case .busy: "Still saving the last photos."
        case .rejected(let reason): "The camera refused this photo's settings (\(reason)). Try JPEG, or zoom back to a lens."
        case .notStreaming: "The camera isn't delivering frames. Restarting it didn't help; close Jackdaw and open it again. If it happens with ProRes, try HEVC."
        }
    }
}

/// Owns the capture outputs and does all session work on one serial queue.
private final class CameraWorker: NSObject, @unchecked Sendable {
    // @unchecked: every mutable property is touched only on `queue`.
    struct Info: Sendable {
        var rawSupported: Bool
        var rawAvailable: Bool
        var codec: String
        var lenses: [CameraController.Lens]
        var lensID: String
        var biasRange: ClosedRange<Float>
        var logActive: Bool
        var virtualZoom: VirtualZoom?
        var virtualLensIDs: [String]
    }
    enum ConfigureResult: Sendable { case success(Info), failure(String) }

    let queue = DispatchQueue(label: "org.amirite.jackdaw.camera")
    private let photoOutput = AVCapturePhotoOutput()
    private let movieOutput = AVCaptureMovieFileOutput()
    /// Frames for the histogram and focus peaking, in photo mode.
    private let analysisOutput = AVCaptureVideoDataOutput()
    private let analysisQueue = DispatchQueue(label: "org.amirite.jackdaw.analysis", qos: .userInitiated)
    let analyser = FrameAnalyser()
    /// Exposure, focus and white balance set by hand, already resolved; held across rebuilds.
    struct ManualApply: Sendable {
        var exposure: (duration: Double, iso: Double)?
        var lensPosition: Float?
        var kelvin: Double?
    }
    private var manualApply = ManualApply()
    /// The latest manual change not yet applied; one apply is queued at a time.
    private let pendingManual = Mutex<ManualApply?>(nil)
    private var videoInput: AVCaptureDeviceInput?
    private var audioInput: AVCaptureDeviceInput?
    private var photoHandlers: [Int64: PhotoHandler] = [:]
    private var movieHandler: ((Result<(TimeInterval, [String: String]), Error>) -> Void)?
    /// Hears when the first frame was captured, and the codec and log state recording.
    private var movieStarted: (@Sendable (Date, String, Bool) -> Void)?
    private var movieSettings: [String: String] = [:]
    private var configuredForVideo: Bool?
    /// The session this worker configures; set on first configure.
    private(set) var session: AVCaptureSession?
    private var runtimeObserver: NSObjectProtocol?
    private var configuredOptions: (video: VideoFormat, log: Bool, fps: Int)?
    /// Video frames per second: 24, 25 or 30.
    private var frameRate = 30
    func setFrameRate(_ fps: Int) { queue.async { self.frameRate = fps } }
    /// Set when the requested video format could not stream and HEVC was used instead.
    private var fallbackNote: String?
    /// The digital zoom asked for on the current lens.
    private var requestedZoom: CGFloat = 1
    /// The latest pinch zoom not yet applied; one apply is queued at a time.
    private let pendingZoom = Mutex<CGFloat?>(nil)
    /// The back lenses; they don't change while the app runs.
    private var lensDevices: [AVCaptureDevice]?
    /// The virtual multi-lens camera, looked for once (nil inside when the phone has none).
    private var virtualCamera: AVCaptureDevice??
    /// Whether the physical main lens offers Bayer RAW, known once it has been used.
    private var physicalRaw: Bool?

    private static let physicalTypes: [AVCaptureDevice.DeviceType] = [.builtInUltraWideCamera, .builtInWideAngleCamera, .builtInTelephotoCamera]

    /// `userZoom` (against the main lens) is turned into the chosen camera's own zoom before
    /// its first frame, so it opens at the framing the user had.
    /// Whether the session runs, read on the camera queue. The main thread never asks the
    /// session directly: while this queue commits a configuration, that read blocks.
    func sessionRunning() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.session?.isRunning == true) }
        }
    }

    func configure(session: AVCaptureSession, forVideo: Bool, video: VideoFormat, appleLog: Bool, rawPhotos: Bool, lensID: String?,
                   force: Bool = false, userZoom: Double? = nil) async -> ConfigureResult {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: self.configureOnQueue(session: session, forVideo: forVideo, video: video, appleLog: appleLog,
                                                                     rawPhotos: rawPhotos, lensID: lensID, force: force, userZoom: userZoom))
            }
        }
    }

    private func availableLenses() -> [AVCaptureDevice] {
        if let lensDevices { return lensDevices }
        let found = AVCaptureDevice.DiscoverySession(deviceTypes: Self.physicalTypes, mediaType: .video, position: .back).devices
        if !found.isEmpty { lensDevices = found }
        return found
    }

    /// The virtual multi-lens camera to use for this configuration, or nil for a physical lens:
    /// none on this phone, RAW photos (Bayer RAW exists only on physical lenses), or a video
    /// format the virtual camera doesn't offer.
    private func seamlessCamera(forVideo: Bool, video: VideoFormat, rawPhotos: Bool) -> AVCaptureDevice? {
        if virtualCamera == nil {
            let preferred: [AVCaptureDevice.DeviceType] = [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera]
            let found = AVCaptureDevice.DiscoverySession(deviceTypes: preferred, mediaType: .video, position: .back).devices
            let device = preferred.lazy.compactMap { type in found.first { $0.deviceType == type } }.first
            virtualCamera = .some(device.flatMap { Self.virtualZoom(of: $0) != nil ? $0 : nil })
        }
        guard let virtual = virtualCamera ?? nil else { return nil }
        if forVideo { return video == .hevc || Self.captureFormat(virtual, for: video) != nil ? virtual : nil }
        return rawPhotos ? nil : virtual
    }

    /// How zoom maps onto a virtual camera's lenses, or nil when it can't be worked out.
    static func virtualZoom(of device: AVCaptureDevice) -> VirtualZoom? {
        guard device.isVirtualDevice, device.primaryConstituentDeviceSwitchingBehavior != .unsupported,
              let wide = device.constituentDevices.firstIndex(where: { $0.deviceType == .builtInWideAngleCamera }) else { return nil }
        return VirtualZoom(switchOvers: device.virtualDeviceSwitchOverVideoZoomFactors.map(\.doubleValue), wideIndex: wide,
                           maxDeviceZoom: Double(device.maxAvailableVideoZoomFactor))
    }

    private func lensInfo(_ devices: [AVCaptureDevice]) -> [CameraController.Lens] {
        guard let wide = devices.first(where: { $0.deviceType == .builtInWideAngleCamera }) else { return [] }
        let wideFOV = Double(wide.activeFormat.videoFieldOfView)
        return devices.map { device in
            let factor = wideFOV / Double(device.activeFormat.videoFieldOfView)
            let label: String
            switch device.deviceType {
            case .builtInUltraWideCamera: label = ".5"
            case .builtInWideAngleCamera: label = "1"
            default: label = factor.rounded() >= 2 ? String(Int(factor.rounded())) : String(format: "%.1f", factor)
            }
            let name = device.deviceType == .builtInUltraWideCamera ? "Ultra Wide"
                : device.deviceType == .builtInTelephotoCamera ? "Telephoto" : "Wide"
            // The factor the label names, so zoom stops land exactly on lenses.
            let nominal: Double = switch device.deviceType {
            case .builtInUltraWideCamera: 0.5
            case .builtInWideAngleCamera: 1
            default: factor.rounded() >= 2 ? factor.rounded() : (factor * 10).rounded() / 10
            }
            return CameraController.Lens(id: device.uniqueID, label: label, name: name, factor: nominal,
                                         maxDigital: Double(device.maxAvailableVideoZoomFactor),
                                         millimetres: FocalLength.equivalent(horizontalFieldOfView: Double(device.activeFormat.videoFieldOfView)))
        }
    }

    private func configureOnQueue(session: AVCaptureSession, forVideo: Bool, video: VideoFormat, appleLog: Bool, rawPhotos: Bool = false,
                                  lensID: String?, force: Bool, userZoom: Double? = nil) -> ConfigureResult {
        if self.session == nil {
            self.session = session
            runtimeObserver = NotificationCenter.default.addObserver(
                forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil
            ) { [weak self] note in
                let error = note.userInfo?[AVCaptureSessionErrorKey] as? NSError
                #if DEBUG
                print("JACKDAW-RUNTIME-ERROR", error as Any)
                #endif
                // Media services reset or a transient fault: try to start again.
                self?.queue.async { if !session.isRunning { session.startRunning() } }
            }
        }
        let devices = availableLenses()
        let seamless = seamlessCamera(forVideo: forVideo, video: video, rawPhotos: rawPhotos)
        let sameOptions = configuredOptions.map { $0.video == video && $0.log == appleLog && (!forVideo || $0.fps == frameRate) } ?? false
        let sameKind = (seamless != nil) == (videoInput?.device.isVirtualDevice == true)
        if configuredForVideo == forVideo, sameOptions, sameKind, !force, let current = videoInput?.device {
            // Microphone access given since the pipeline was built: add the microphone now.
            if forVideo, audioInput == nil, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized {
                session.beginConfiguration()
                addAudioInput(to: session)
                session.commitConfiguration()
            }
            if !session.isRunning { session.startRunning() }
            let described = info(devices: devices, current: current)
            installControls(session: session, camera: current, info: described)
            return .success(described)
        }
        guard let camera = seamless
                ?? devices.first(where: { $0.uniqueID == lensID })
                ?? devices.first(where: { $0.deviceType == .builtInWideAngleCamera }) else {
            return .failure("No camera on this device. The dictaphone still works.")
        }
        if let userZoom {
            if camera.isVirtualDevice, let virtual = Self.virtualZoom(of: camera) {
                requestedZoom = CGFloat(virtual.deviceZoom(for: userZoom))
            } else if let lens = lensInfo(devices).first(where: { $0.id == camera.uniqueID }) {
                requestedZoom = CGFloat(ZoomPlanner.plan(zoom: userZoom, on: lens.zoomLens).deviceZoom)
            }
        }

        // Configure inside one begin/commit pair, and start running only after the commit:
        // startRunning() between beginConfiguration() and commitConfiguration() throws.
        session.beginConfiguration()
        let failure = applyConfiguration(session: session, camera: camera, forVideo: forVideo, video: video, appleLog: appleLog)
        // Before the commit, so the first frame from a new lens is already at its zoom.
        if failure == nil { applyZoom() }
        session.commitConfiguration()
        if let failure { return .failure(failure) }
        // The movie output lists ProRes, and accepts audio settings, only once the new
        // format and connections are committed; choosing them earlier silently falls back
        // to HEVC and AAC.
        if forVideo {
            applyMovieSettings(video: video)
            // A 4:2:2 or Bayer format offers only ProRes codecs, and the output's default
            // codec can't encode it; one more configuration pass rebuilds the pipeline with
            // the codec just chosen.
            session.beginConfiguration()
            session.commitConfiguration()
        }

        // Adding an input or changing the preset resets the frame rate; set it again now
        // the configuration is committed.
        if forVideo, (try? camera.lockForConfiguration()) != nil {
            setFrameDuration(camera)
            camera.unlockForConfiguration()
        }
        resetFocus(camera)
        configuredForVideo = forVideo
        configuredOptions = (video, appleLog, frameRate)
        if !session.isRunning { session.startRunning() }
        if !forVideo { preparePhotoSettings(raw: rawPhotos) }

        // Some ProRes configurations are accepted but never stream. Never leave the user
        // with a camera that can't record: fall back to HEVC and say so.
        if forVideo, video != .hevc {
            let connection = movieOutput.connection(with: .video)
            if !(session.isRunning && connection?.isActive == true && connection?.isEnabled == true) {
                #if DEBUG
                print("JACKDAW-FALLBACK \(video) did not stream; running:", session.isRunning, "active:", connection?.isActive ?? false)
                #endif
                fallbackNote = "\(video.label) unavailable on this camera right now; recorded HEVC"
                return configureOnQueue(session: session, forVideo: true, video: .hevc, appleLog: false, lensID: camera.uniqueID, force: true)
            }
        }
        if forVideo, video == configuredOptions?.video, video != .hevc { fallbackNote = nil }
        let described = info(devices: devices, current: camera)
        installControls(session: session, camera: camera, info: described)
        return .success(described)
    }

    /// Changes inputs and outputs. Call between beginConfiguration and commitConfiguration.
    /// Returns an error message, or nil on success.
    private func applyConfiguration(session: AVCaptureSession, camera: AVCaptureDevice, forVideo: Bool, video: VideoFormat, appleLog: Bool) -> String? {
        if videoInput?.device.uniqueID != camera.uniqueID {
            if let old = videoInput { session.removeInput(old); videoInput = nil }
            guard let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input) else {
                return "The camera could not be opened."
            }
            session.addInput(input)
            videoInput = input
            if camera.isVirtualDevice, (try? camera.lockForConfiguration()) != nil {
                // Lenses change only to reach the zoom asked for: never on their own for
                // focus or low light, so the lens recorded is the lens chosen.
                _ = JDCatchException { camera.setPrimaryConstituentDeviceSwitchingBehavior(.restricted, restrictedSwitchingBehaviorConditions: []) }
                camera.unlockForConfiguration()
            }
        }

        if forVideo {
            // ProRes is offered only on 10-bit 4:2:2 formats, and ProRes RAW only on the Bayer
            // formats; no session preset selects either, so choose the format explicitly.
            if let format = Self.captureFormat(camera, for: video) {
                session.sessionPreset = .inputPriority
                // Choose the colour space ourselves: left automatic, 10-bit formats turn on
                // HLG HDR, a tone curve applied to the picture. Log if asked (RAW is log by
                // nature), otherwise plain Rec.709 / sRGB.
                session.automaticallyConfiguresCaptureDeviceForWideColor = false
                if (try? camera.lockForConfiguration()) != nil {
                    camera.activeFormat = format
                    setFrameDuration(camera)
                    let spaces = format.supportedColorSpaces
                    if (appleLog || video == .proResRaw), spaces.contains(.appleLog) { camera.activeColorSpace = .appleLog }
                    else if spaces.contains(.sRGB) { camera.activeColorSpace = .sRGB }
                    camera.unlockForConfiguration()
                }
            } else {
                session.automaticallyConfiguresCaptureDeviceForWideColor = true
                session.sessionPreset = session.canSetSessionPreset(.hd4K3840x2160) ? .hd4K3840x2160 : .high
                if (try? camera.lockForConfiguration()) != nil {
                    setFrameDuration(camera)
                    camera.unlockForConfiguration()
                }
            }
            if session.outputs.contains(photoOutput) { session.removeOutput(photoOutput) }
            // The movie output is the only frame consumer while recording video.
            if session.outputs.contains(analysisOutput) { session.removeOutput(analysisOutput) }
            if !session.outputs.contains(movieOutput), session.canAddOutput(movieOutput) { session.addOutput(movieOutput) }
            if audioInput == nil, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized {
                addAudioInput(to: session)
            }

        } else {
            session.automaticallyConfiguresCaptureDeviceForWideColor = true
            session.sessionPreset = .photo
            if session.outputs.contains(movieOutput) { session.removeOutput(movieOutput) }
            if let audioInput { session.removeInput(audioInput); self.audioInput = nil }
            if !session.outputs.contains(photoOutput), session.canAddOutput(photoOutput) { session.addOutput(photoOutput) }
            photoOutput.maxPhotoQualityPrioritization = .quality
            if photoOutput.isAutoDeferredPhotoDeliverySupported { photoOutput.isAutoDeferredPhotoDeliveryEnabled = false }
            // The histogram and peaking read the brightness plane, so only with a format that
            // has one. (With the photo preset the buffers are preview-sized already.)
            if !session.outputs.contains(analysisOutput),
               analysisOutput.availableVideoPixelFormatTypes.contains(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange),
               session.canAddOutput(analysisOutput) {
                analysisOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
                analysisOutput.alwaysDiscardsLateVideoFrames = true
                analysisOutput.setSampleBufferDelegate(analyser, queue: analysisQueue)
                session.addOutput(analysisOutput)
            }
            if let connection = analysisOutput.connection(with: .video) {
                if connection.isVideoRotationAngleSupported(90) { connection.videoRotationAngle = 90 }
                connection.isEnabled = analyser.wants.any
            }
        }
        return nil
    }

    /// Holds the chosen frame rate, or 30 fps where the format can't do it. Call with the
    /// camera locked for configuration.
    private func setFrameDuration(_ camera: AVCaptureDevice) {
        let wanted = Double(frameRate)
        let supported = camera.activeFormat.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= wanted && wanted <= $0.maxFrameRate }
        let fps = supported ? frameRate : 30
        let frame = CMTime(value: 1, timescale: CMTimeScale(fps))
        camera.activeVideoMinFrameDuration = frame
        camera.activeVideoMaxFrameDuration = frame
    }

    /// Adds the microphone. Call between beginConfiguration and commitConfiguration, with
    /// microphone access given.
    private func addAudioInput(to session: AVCaptureSession) {
        guard let mic = AVCaptureDevice.default(for: .audio),
              let input = try? AVCaptureDeviceInput(device: mic), session.canAddInput(input) else { return }
        session.addInput(input)
        audioInput = input
    }

#if compiler(>=6.4)  // Pro Video Storage API: iOS 27 SDK (Xcode 27)
    /// Why Pro Video Storage can't take a recording now, or nil when it can.
    @available(iOS 27.0, *)
    static func proStorageProblem() -> String? {
        guard let storage = AVProVideoStorage.shared else { return "unavailable" }
        if storage.initialCapacity <= 0 { return "not set up in Settings › Camera" }
        if !storage.busyReasons.isEmpty { return "busy" }
        if storage.remainingCapacity < 2_000_000_000 { return "under 2 GB left" }
        return nil
    }
#endif

    /// Blocks the camera queue up to ~1.5 s until the video connection is live again.
    private func waitForStream() {
        for _ in 0..<30 {
            if session?.isRunning == true, movieOutput.connection(with: .video)?.isActive == true { return }
            usleep(50_000)
        }
    }

    /// Codec for the movie output. Call after commitConfiguration: the output lists ProRes
    /// only once a ProRes-capable format is committed.
    /// (Audio stays AAC: on iOS the movie file output accepts no audio settings; uncompressed
    /// audio in video would need an AVAssetWriter pipeline.)
    private func applyMovieSettings(video: VideoFormat) {
        guard let connection = movieOutput.connection(with: .video) else { return }
        if connection.isVideoStabilizationSupported { connection.preferredVideoStabilizationMode = .off }
        // A fragment every 2 s (the default is 10): a recording cut off by a crash, a full
        // disk or a dead battery keeps every complete fragment, and the segment hashes signed
        // with it cover the same spans.
        movieOutput.movieFragmentInterval = CMTime(seconds: MovieSegments.defaultSegmentSeconds, preferredTimescale: 600)
        let available = movieOutput.availableVideoCodecTypes
        let wanted: [AVVideoCodecType]
        switch video {
        case .proResRaw: wanted = [AVVideoCodecType(rawValue: "aprh"), AVVideoCodecType(rawValue: "aprn"), .proRes422HQ, .hevc]
        case .proRes: wanted = [.proRes422HQ, .proRes422, .hevc]
        case .hevc: wanted = [.hevc, .h264]
        }
        if let codec = wanted.first(where: available.contains) {
            movieOutput.setOutputSettings([AVVideoCodecKey: codec], for: connection)
        }
        // On the virtual camera, hold one lens for the whole recording.
        if videoInput?.device.isVirtualDevice == true {
            _ = JDCatchException {
                self.movieOutput.isPrimaryConstituentDeviceSwitchingBehaviorForRecordingEnabled = true
                self.movieOutput.setPrimaryConstituentDeviceSwitchingBehaviorForRecording(.locked, restrictedSwitchingBehaviorConditions: [])
            }
        } else if movieOutput.isPrimaryConstituentDeviceSwitchingBehaviorForRecordingEnabled {
            _ = JDCatchException { self.movieOutput.isPrimaryConstituentDeviceSwitchingBehaviorForRecordingEnabled = false }
        }
        // On newer iPhones ProRes must be written to Pro Video Storage, space the user
        // reserves in Settings › Camera; starting without it throws.
#if compiler(>=6.4)  // Pro Video Storage API: iOS 27 SDK (Xcode 27)
        if #available(iOS 27.0, *) {
            let wantsPro = video != .hevc
            if movieOutput.isProVideoStorageSupported || !wantsPro {
                _ = JDCatchException { self.movieOutput.usesProVideoStorage = wantsPro && self.movieOutput.isProVideoStorageSupported }
            }
        }
#endif
    }

    private func info(devices: [AVCaptureDevice], current: AVCaptureDevice) -> Info {
        let virtual = current.isVirtualDevice ? Self.virtualZoom(of: current) : nil
        let lensIDs = virtual == nil ? [] : current.constituentDevices.map(\.uniqueID)
        let lensID = virtual == nil ? current.uniqueID
            : (current.activePrimaryConstituent ?? current.constituentDevices.first { $0.deviceType == .builtInWideAngleCamera })?.uniqueID ?? current.uniqueID
        // The virtual camera has no Bayer RAW; whether the physical lenses do is known once
        // one has been used, and assumed until then (a RAW request falls back to JPEG).
        if virtual == nil, configuredForVideo == false { physicalRaw = rawFormat != nil }
        return Info(rawSupported: physicalRaw ?? true,
                    rawAvailable: configuredForVideo == false && virtual == nil && rawFormat != nil,
                    codec: codecLabel, lenses: lensInfo(devices), lensID: lensID,
                    biasRange: current.minExposureTargetBias...current.maxExposureTargetBias,
                    logActive: configuredForVideo == true && Self.isLog(current.activeColorSpace),
                    virtualZoom: virtual, virtualLensIDs: lensIDs)
    }

    static func isLog(_ space: AVCaptureColorSpace) -> Bool {
        if space == .appleLog { return true }
        if #available(iOS 26.0, *) { return space == .appleLog2 }
        return false
    }

    static func fourCC(_ format: AVCaptureDevice.Format) -> String {
        let sub = CMFormatDescriptionGetMediaSubType(format.formatDescription)
        return String(bytes: [24, 16, 8, 0].map { UInt8((sub >> $0) & 0xFF) }, encoding: .ascii) ?? ""
    }

    /// The capture format for a video choice at 30 fps, or nil to use the session preset.
    /// ProRes: 4K 10-bit 4:2:2 ('x422'), preferring a 30 fps-only format (no binning).
    /// ProRes RAW: the Bayer format ('btp2'), largest frame first.
    static func captureFormat(_ device: AVCaptureDevice, for video: VideoFormat) -> AVCaptureDevice.Format? {
        let at30 = device.formats.filter { format in format.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= 30 && $0.maxFrameRate >= 30 } }
        switch video {
        case .hevc:
            return nil
        case .proRes:
            let fourK = at30.filter {
                let dims = CMVideoFormatDescriptionGetDimensions($0.formatDescription)
                return fourCC($0) == "x422" && dims.width == 3840 && dims.height == 2160
            }
            return fourK.min { a, b in
                (a.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0) < (b.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0)
            }
        case .proResRaw:
            return at30.filter { fourCC($0) == "btp2" }.max { a, b in
                let da = CMVideoFormatDescriptionGetDimensions(a.formatDescription), db = CMVideoFormatDescriptionGetDimensions(b.formatDescription)
                return Int(da.width) * Int(da.height) < Int(db.width) * Int(db.height)
            }
        }
    }

    // MARK: Focus and exposure

    /// Focus and exposure as the user set them: the point last tapped, whether it is held,
    /// and the compensation. A rebuild for a fallback puts them back.
    struct HeldFocus {
        var point: CGPoint?
        var locked = false
        var bias: Float = 0
        var lensPosition: Float = 0
    }
    private var userFocus = HeldFocus()

    private func heldFocus(_ device: AVCaptureDevice) -> HeldFocus {
        var held = userFocus
        held.lensPosition = device.lensPosition
        return held
    }

    /// Puts back focus and exposure after the pipeline was rebuilt under them.
    private func restoreFocus(_ held: HeldFocus) {
        guard let device = videoInput?.device, held.point != nil || held.bias != 0,
              (try? device.lockForConfiguration()) != nil else { return }
        if let point = held.point {
            if device.isFocusPointOfInterestSupported { device.focusPointOfInterest = point }
            if device.isExposurePointOfInterestSupported { device.exposurePointOfInterest = point }
            if held.locked {
                // The lens stays where the user locked it; exposure meters once there and holds.
                if device.isLockingFocusWithCustomLensPositionSupported {
                    device.setFocusModeLocked(lensPosition: held.lensPosition)
                } else if device.isFocusModeSupported(.autoFocus) {
                    device.focusMode = .autoFocus
                }
                if device.isExposureModeSupported(.autoExpose) { device.exposureMode = .autoExpose }
            } else {
                if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
                if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
            }
        }
        device.setExposureTargetBias(min(max(held.bias, device.minExposureTargetBias), device.maxExposureTargetBias))
        device.unlockForConfiguration()
        userFocus = held
        applyManual()
    }

    // MARK: Manual exposure, focus and white balance

    /// Keeps only the latest change and applies it on the next queue turn, so a dial turned
    /// fast never queues up stale values.
    func setManual(_ manual: ManualApply) {
        let idle = pendingManual.withLock { pending -> Bool in
            defer { pending = manual }
            return pending == nil
        }
        guard idle else { return }
        queue.async {
            guard let latest = self.pendingManual.withLock({ pending -> ManualApply? in
                defer { pending = nil }
                return pending
            }) else { return }
            self.manualApply = latest
            self.applyManual()
        }
    }

    /// Holds what is set by hand on the current camera, within what it can do; hands back to
    /// automatic what isn't. On `queue`.
    private func applyManual() {
        guard let device = videoInput?.device, (try? device.lockForConfiguration()) != nil else { return }
        defer { device.unlockForConfiguration() }
        let format = device.activeFormat
        if let exposure = manualApply.exposure, exposure.duration.isFinite, exposure.duration > 0, exposure.iso.isFinite,
           device.isExposureModeSupported(.custom) {
            // Clamped as times, not seconds: a rounded double can land a nanosecond outside
            // the range, which throws. In video the shutter stays within one frame, so a long
            // exposure can't drag the frame rate down.
            var longest = format.maxExposureDuration
            if configuredForVideo == true { longest = CMTimeMinimum(longest, CMTime(value: 1, timescale: CMTimeScale(frameRate))) }
            let wanted = CMTime(seconds: exposure.duration, preferredTimescale: 1_000_000_000)
            let duration = CMTimeMaximum(format.minExposureDuration, CMTimeMinimum(longest, wanted))
            let iso = min(max(Float(exposure.iso), format.minISO), format.maxISO)
            // A longer exposure than the frame lengthens the frame, and a shorter one doesn't
            // shorten it again: put the frame back first.
            restoreFrameDuration(device)
            // The device raises (an Objective-C exception, which would end the app) for values
            // it won't take, which a lens or format change mid-gesture can cause: hand back to
            // automatic exposure instead.
            if JDCatchException({ device.setExposureModeCustom(duration: duration, iso: iso) }) != nil,
               device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposureMode = .continuousAutoExposure
            }
        } else if device.exposureMode == .custom {
            let mode: AVCaptureDevice.ExposureMode = userFocus.locked ? .autoExpose : .continuousAutoExposure
            if device.isExposureModeSupported(mode) { device.exposureMode = mode }
            restoreFrameDuration(device)
        }
        if let position = manualApply.lensPosition, device.isLockingFocusWithCustomLensPositionSupported {
            if JDCatchException({ device.setFocusModeLocked(lensPosition: min(max(position, 0), 1)) }) != nil,
               device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusMode = .continuousAutoFocus
            }
        } else if device.focusMode == .locked, !userFocus.locked, device.isFocusModeSupported(.continuousAutoFocus) {
            device.focusMode = .continuousAutoFocus
        }
        if let kelvin = manualApply.kelvin, device.isLockingWhiteBalanceWithCustomDeviceGainsSupported,
           let gains = Self.clamped(device.deviceWhiteBalanceGains(for: .init(temperature: Float(kelvin), tint: 0)), device) {
            if JDCatchException({ device.setWhiteBalanceModeLocked(with: gains) }) != nil,
               device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                device.whiteBalanceMode = .continuousAutoWhiteBalance
            }
        } else if device.whiteBalanceMode == .locked, device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
            device.whiteBalanceMode = .continuousAutoWhiteBalance
        }
    }

    /// Each gain within 1…max, or nil if any isn't a number (the setters throw on either).
    private static func clamped(_ gains: AVCaptureDevice.WhiteBalanceGains, _ device: AVCaptureDevice) -> AVCaptureDevice.WhiteBalanceGains? {
        guard gains.redGain.isFinite, gains.greenGain.isFinite, gains.blueGain.isFinite else { return nil }
        let top = device.maxWhiteBalanceGain
        var out = gains
        out.redGain = min(max(gains.redGain, 1), top)
        out.greenGain = min(max(gains.greenGain, 1), top)
        out.blueGain = min(max(gains.blueGain, 1), top)
        return out
    }

    /// The frame duration as configured: the chosen rate in video, the format's own in photo.
    /// Call with the device locked.
    private func restoreFrameDuration(_ device: AVCaptureDevice) {
        if configuredForVideo == true {
            setFrameDuration(device)
        } else {
            device.activeVideoMaxFrameDuration = .invalid
        }
    }

    /// The camera's exposure, focus and white balance now.
    func readout() async -> CameraReadout? {
        await withCheckedContinuation { continuation in
            queue.async {
                guard let device = self.videoInput?.device else { return continuation.resume(returning: nil) }
                let format = device.activeFormat
                let lens = device.isVirtualDevice ? (device.activePrimaryConstituent ?? device) : device
                // Converting gains outside 1…max throws; clamp them first.
                let kelvin = Self.clamped(device.deviceWhiteBalanceGains, device)
                    .map { Double(device.temperatureAndTintValues(for: $0).temperature) } ?? .nan
                // In video the shutter goes no longer than one frame.
                var longest = format.maxExposureDuration
                if self.configuredForVideo == true { longest = CMTimeMinimum(longest, CMTime(value: 1, timescale: CMTimeScale(self.frameRate))) }
                let low = format.minExposureDuration.seconds, high = longest.seconds
                continuation.resume(returning: CameraReadout(
                    duration: lens.exposureDuration.seconds, iso: Double(lens.iso), lensPosition: lens.lensPosition,
                    kelvin: kelvin.isFinite ? kelvin : 5500,
                    durations: low...max(low, high), isos: Double(format.minISO)...Double(max(format.minISO, format.maxISO)),
                    canFocusManually: device.isLockingFocusWithCustomLensPositionSupported,
                    canExposeManually: device.isExposureModeSupported(.custom),
                    canLockWhiteBalance: device.isLockingWhiteBalanceWithCustomDeviceGainsSupported
                ))
            }
        }
    }

    /// Turns frame analysis on or off; its connection runs only while something reads it.
    func setAnalysis(_ wants: FrameAnalyser.Wants) {
        analyser.set(wants)
        queue.async { self.analysisOutput.connection(with: .video)?.isEnabled = wants.any }
    }

    /// Readies the photo pipeline for the kind of shot coming next, built exactly as the
    /// capture builds it, so the first press after opening the camera isn't slower.
    private func preparePhotoSettings(raw: Bool) {
        guard photoOutput.connection(with: .video) != nil else { return }
        photoOutput.setPreparedPhotoSettingsArray([photoSettings(raw: raw).settings]) { _, _ in }
    }

    /// The settings for one photo: Bayer RAW when asked for and available, otherwise JPEG;
    /// both single-exposure (speed priority, which also makes manual exposure hold for the
    /// photo), flash off, distortion correction off.
    private func photoSettings(raw: Bool) -> (settings: AVCapturePhotoSettings, format: MediaFormat, described: [String: String]) {
        var described: [String: String] = ["flash": "off"]
        let settings: AVCapturePhotoSettings
        let format: MediaFormat
        if raw, let rawType = rawFormat {
            settings = AVCapturePhotoSettings(rawPixelFormatType: rawType)
            described["pipeline"] = "Bayer RAW sensor data, no computational processing"
            format = .dng
        } else {
            settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
            described["pipeline"] = "single-exposure JPEG, multi-frame fusion off"
            format = .jpeg
        }
        // .speed skips multi-frame fusion (Deep Fusion, Smart HDR), so the image is one
        // exposure; Bayer RAW requires it, and it keeps a manual exposure for the photo.
        settings.photoQualityPrioritization = .speed
        settings.flashMode = .off
        if photoOutput.isContentAwareDistortionCorrectionSupported {
            settings.isAutoContentAwareDistortionCorrectionEnabled = false
            described["distortion_correction"] = "off"
        }
        return (settings, format, described)
    }

    private func resetFocus(_ device: AVCaptureDevice) {
        userFocus = HeldFocus()
        guard (try? device.lockForConfiguration()) != nil else { return }
        if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
        if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
        device.setExposureTargetBias(0)
        device.unlockForConfiguration()
        applyManual()
    }

    func releaseFocus() {
        queue.async {
            self.userFocus = HeldFocus()
            guard let device = self.videoInput?.device else { return }
            if (try? device.lockForConfiguration()) != nil {
                if device.isFocusPointOfInterestSupported { device.focusPointOfInterest = CGPoint(x: 0.5, y: 0.5) }
                if device.isExposurePointOfInterestSupported { device.exposurePointOfInterest = CGPoint(x: 0.5, y: 0.5) }
                device.unlockForConfiguration()
            }
            self.resetFocus(device)
        }
    }

    func focus(at point: CGPoint, lock: Bool) {
        queue.async {
            self.userFocus = HeldFocus(point: point, locked: lock)
            guard let device = self.videoInput?.device, (try? device.lockForConfiguration()) != nil else { return }
            if device.isFocusPointOfInterestSupported { device.focusPointOfInterest = point }
            if device.isExposurePointOfInterestSupported { device.exposurePointOfInterest = point }
            // Lock by focusing once at the point and then holding (.autoFocus / .autoExpose
            // settle and stay); unlocked, keep tracking continuously from that point.
            // What is set by hand stays: a tap then only places the other.
            let focus: AVCaptureDevice.FocusMode = lock ? .autoFocus : .continuousAutoFocus
            let exposure: AVCaptureDevice.ExposureMode = lock ? .autoExpose : .continuousAutoExposure
            if self.manualApply.lensPosition == nil, device.isFocusModeSupported(focus) { device.focusMode = focus }
            if self.manualApply.exposure == nil {
                if device.isExposureModeSupported(exposure) { device.exposureMode = exposure }
                device.setExposureTargetBias(0)
            }
            device.unlockForConfiguration()
        }
    }

    func setExposureBias(_ bias: Float) {
        queue.async {
            self.userFocus.bias = bias
            guard let device = self.videoInput?.device, (try? device.lockForConfiguration()) != nil else { return }
            device.setExposureTargetBias(bias)
            device.unlockForConfiguration()
        }
    }

    func audioPower() async -> Float? {
        await withCheckedContinuation { continuation in
            queue.async {
                let channel = self.movieOutput.connection(with: .audio)?.audioChannels.first
                continuation.resume(returning: channel?.averagePowerLevel)
            }
        }
    }

    // MARK: Camera Control

    /// What the Camera Control's controls report back to the controller.
    struct ControlHandlers: Sendable {
        /// The zoom picker asked for a zoom (against the main lens).
        var zoom: @MainActor @Sendable (Double) -> Void
        /// The Camera Control was let go.
        var settled: @MainActor @Sendable () -> Void
        /// The exposure slider was moved.
        var bias: @Sendable (Float) -> Void
        /// The Camera Control's overlay filled the screen (true) or went back (false).
        var fullscreen: @Sendable (Bool) -> Void
    }
    private var controlHandlers: ControlHandlers?
    private var biasControl: AVCaptureSlider?
    private var zoomControl: AVCaptureIndexPicker?
    /// The zooms the picker offers, smallest first; it lists them largest first.
    private var controlZooms: [Double] = []
    /// What the installed controls were built from, so they're rebuilt only when it changes
    /// (not when a pinch moves to another lens of the same set).
    private var controlsKey: String?
    /// A finger is on the Camera Control: the picker isn't moved from here meanwhile.
    private var controlsActive = false

    func setControlHandlers(_ handlers: ControlHandlers) { queue.async { self.controlHandlers = handlers } }

    /// The Camera Control (iPhone 16 and later): zoom across the lenses, and exposure
    /// compensation in third stops. On `queue`.
    ///
    /// Zoom is Jackdaw's own picker, not the system zoom slider: the system slider runs like
    /// any slider, larger values the other way from the Camera app's zoom, which puts the
    /// longer zooms to the left as Jackdaw's own zoom dial does. Listing the zooms largest
    /// first makes the same slide zoom the same way as in the Camera app.
    private func installControls(session: AVCaptureSession, camera: AVCaptureDevice, info: Info) {
        guard session.supportsControls, let handlers = controlHandlers else { return }
        let lenses = info.lenses.map(\.zoomLens)
        let range = info.virtualZoom?.range ?? ZoomPlanner.range(lenses)
        let zooms = ZoomPlanner.controlStops(range: range, marks: ZoomPlanner.stops(lenses))
        // The same third stops, within ±3, as the EV dial on screen.
        let low = max(camera.minExposureTargetBias, -3), high = min(camera.maxExposureTargetBias, 3)
        let thirds = stride(from: (low * 3).rounded(.up), through: (high * 3).rounded(.down), by: 1).map { $0 / 3 }
        let key = "\(zooms) \(thirds)"
        guard !zooms.isEmpty, controlsKey != key else { return }
        controlsKey = key
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.setControlsDelegate(self, queue: queue)
        for control in session.controls { session.removeControl(control) }

        let zoom = AVCaptureIndexPicker("Zoom", symbolName: "plus.magnifyingglass",
                                        localizedIndexTitles: zooms.reversed().map { ZoomPlanner.label($0) + "×" })
        controlZooms = zooms
        let factor = Double(camera.videoZoomFactor)
        let now = info.virtualZoom.map { $0.zoom(forDevice: factor) }
            ?? (info.lenses.first { $0.id == camera.uniqueID }?.factor ?? 1) * factor
        zoom.selectedIndex = controlIndex(of: now)
        zoom.setActionQueue(queue) { [weak self] index in
            guard let self, self.controlZooms.indices.contains(self.controlZooms.count - 1 - index) else { return }
            let wanted = self.controlZooms[self.controlZooms.count - 1 - index]
            DispatchQueue.main.async { MainActor.assumeIsolated { handlers.zoom(wanted) } }
        }
        zoomControl = zoom

        let bias = AVCaptureSlider("Exposure", symbolName: "plusminus.circle", values: thirds)
        bias.prominentValues = [0]
        bias.value = thirds.min { abs($0 - userFocus.bias) < abs($1 - userFocus.bias) } ?? 0
        bias.setActionQueue(queue) { value in handlers.bias(value) }
        biasControl = bias
        for control in [zoom, bias] as [AVCaptureControl] where session.canAddControl(control) {
            session.addControl(control)
        }
    }

    /// The picker's index for the zoom nearest `zoom` (largest first).
    private func controlIndex(of zoom: Double) -> Int {
        guard let nearest = controlZooms.indices.min(by: { abs(log(controlZooms[$0] / zoom)) < abs(log(controlZooms[$1] / zoom)) })
        else { return 0 }
        return controlZooms.count - 1 - nearest
    }

    /// Shows a zoom set elsewhere (a pinch, a zoom stop) on the picker, unless a finger is on
    /// the Camera Control.
    func showZoomOnControl(_ zoom: Double) {
        queue.async {
            guard let control = self.zoomControl, !self.controlsActive, zoom > 0 else { return }
            let index = self.controlIndex(of: zoom)
            if control.selectedIndex != index { control.selectedIndex = index }
        }
    }

    /// Shows compensation set elsewhere (the EV dial, a tap that resets it) on the slider.
    func showBiasOnControl(_ bias: Float) {
        queue.async {
            guard let control = self.biasControl, control.value != bias else { return }
            control.value = bias
        }
    }

    // MARK: Capture

    /// Bayer RAW only: Apple ProRAW is excluded because it is the output of the
    /// computational pipeline, not the sensor.
    private var rawFormat: OSType? {
        photoOutput.availableRawPhotoPixelFormatTypes.first { !AVCapturePhotoOutput.isAppleProRAWPixelFormat($0) }
    }

    private var codecLabel: String {
        guard let connection = movieOutput.connection(with: .video),
              let codec = movieOutput.outputSettings(for: connection)[AVVideoCodecKey] as? String else { return "" }
        switch AVVideoCodecType(rawValue: codec) {
        case AVVideoCodecType(rawValue: "aprh"): return "ProRes RAW HQ"
        case AVVideoCodecType(rawValue: "aprn"): return "ProRes RAW"
        case .proRes422HQ: return "ProRes 422 HQ"
        case .proRes422: return "ProRes 422"
        case .hevc: return "HEVC"
        case .h264: return "H.264"
        default: return codec
        }
    }

    /// Sets the digital zoom on the current lens; with a `rate` (powers of two per second) it
    /// eases into it.
    func setZoom(_ factor: Double, rate: Float?) async {
        pendingZoom.withLock { $0 = nil }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                self.requestedZoom = CGFloat(factor)
                self.applyZoom(rate: rate)
                continuation.resume()
            }
        }
    }

    /// A pinch step: keeps only the latest request and applies it on the next queue turn,
    /// eased fast enough to settle within a frame or two. Never waits.
    func requestZoom(_ factor: Double) {
        let idle = pendingZoom.withLock { pending -> Bool in
            defer { pending = CGFloat(factor) }
            return pending == nil
        }
        guard idle else { return }
        queue.async {
            guard let target = self.pendingZoom.withLock({ pending -> CGFloat? in
                defer { pending = nil }
                return pending
            }) else { return }
            self.requestedZoom = target
            self.applyZoom(rate: 12)
        }
    }

    /// Applies `requestedZoom` to the current lens. On `queue`; also after a format change,
    /// which resets the lens's zoom.
    private func applyZoom(rate: Float? = nil) {
        guard let device = videoInput?.device, (try? device.lockForConfiguration()) != nil else { return }
        let clamped = min(max(requestedZoom, device.minAvailableVideoZoomFactor), device.maxAvailableVideoZoomFactor)
        if let rate { device.ramp(toVideoZoomFactor: clamped, withRate: rate) } else {
            if device.isRampingVideoZoom { device.cancelVideoZoomRamp() }
            device.videoZoomFactor = clamped
        }
        device.unlockForConfiguration()
    }

    /// Turns the output's picture for the phone's orientation; returns how it was held.
    private func orient(_ connection: AVCaptureConnection?, angle: CGFloat) -> String {
        if let connection, connection.isVideoRotationAngleSupported(angle) { connection.videoRotationAngle = angle }
        return angle == 0 || angle == 180 ? "landscape" : "portrait"
    }

    private func describe(_ device: AVCaptureDevice?) -> [String: String] {
        guard let device else { return [:] }
        // On the virtual camera, the physical lens delivering frames now, and the crop of it.
        let lens = device.isVirtualDevice ? (device.activePrimaryConstituent ?? device) : device
        var crop = Double(device.videoZoomFactor)
        if device.isVirtualDevice, let virtual = Self.virtualZoom(of: device),
           let index = device.constituentDevices.firstIndex(where: { $0.uniqueID == lens.uniqueID }) {
            crop /= index == 0 ? 1 : virtual.switchOvers[index - 1]
        }
        var out: [String: String] = [
            "camera": device.isVirtualDevice ? "\(lens.localizedName) (physical lens of the multi-lens camera)" : "\(device.localizedName) (physical)",
            "exposure_duration_s": String(format: "%.5f", lens.exposureDuration.seconds),
            "iso": String(format: "%.0f", lens.iso),
            "lens_position": String(format: "%.3f", lens.lensPosition),
            "focus_exposure": device.focusMode == .continuousAutoFocus ? "auto" : "locked at point"
        ]
        if abs(device.exposureTargetBias) >= 0.05, device.exposureMode != .custom {
            out["exposure_bias_ev"] = String(format: "%+.1f", device.exposureTargetBias)
        }
        // What was set by hand, so the file says which values were the photographer's.
        if device.exposureMode == .custom { out["exposure_mode"] = "manual (shutter speed and ISO set by hand)" }
        if manualApply.lensPosition != nil, device.focusMode == .locked { out["focus_mode"] = "manual (lens position set by hand)" }
        if let kelvin = manualApply.kelvin, device.whiteBalanceMode == .locked {
            out["white_balance"] = "locked at \(Int(kelvin)) K"
        } else {
            out["white_balance"] = "auto"
        }
        // Digital zoom enlarges a crop of the sensor; say so, since it is not optical.
        if crop > 1.005 { out["digital_zoom"] = String(format: "%.2fx crop of this lens", crop) }
        return out
    }

    func capturePhoto(raw: Bool, to url: URL, angle: CGFloat, completion: @escaping @Sendable (Result<(URL, MediaFormat, [String: String]), Error>) -> Void) {
        queue.async {
            // Bayer RAW needs the lens at 1x; zoomed in digitally, take a JPEG and say why.
            let zoomed = (self.videoInput?.device.videoZoomFactor ?? 1) > 1.001
            let built = self.photoSettings(raw: raw && !zoomed)
            let settings = built.settings, format = built.format
            var described = self.describe(self.videoInput?.device)
            if raw, zoomed, self.rawFormat != nil {
                described["format_fallback"] = "RAW needs the lens unzoomed; captured JPEG at this digital zoom"
            }
            described["orientation"] = self.orient(self.photoOutput.connection(with: .video), angle: angle)
            described.merge(built.described) { _, new in new }
            // The name follows what is captured: RAW asked for on a camera without it is JPEG.
            let file = url.deletingPathExtension().appendingPathExtension(format.fileExtension)
            let handler = PhotoHandler(url: file, format: format, settings: described) { id, result in
                self.queue.async { self.photoHandlers[id] = nil }
                completion(result)
            }
            guard self.session?.isRunning == true, self.photoOutput.connection(with: .video)?.isActive == true else {
                completion(.failure(CameraError.notStreaming))
                return
            }
            self.photoHandlers[settings.uniqueID] = handler
            // The photo output throws for settings it rejects; turn that into an error.
            if let exception = JDCatchException({ self.photoOutput.capturePhoto(with: settings, delegate: handler) }) {
                self.photoHandlers[settings.uniqueID] = nil
                completion(.failure(CameraError.rejected(exception.reason ?? exception.name.rawValue)))
            }
        }
    }

    /// `started` hears when the first frame written was captured, and the codec and whether
    /// it is Apple Log, which a fallback may have changed.
    func startRecording(to url: URL, angle: CGFloat, started: @escaping @Sendable (Date, String, Bool) -> Void,
                        completion: @escaping @Sendable (Result<(TimeInterval, [String: String]), Error>) -> Void) {
        queue.async {
            self.movieHandler = completion
            self.movieStarted = started
            _ = self.orient(self.movieOutput.connection(with: .video), angle: angle)
            self.movieSettings = self.describeMovie(angle: angle)
            // ProRes on Pro Video Storage fails mid-recording (and loses the file) when the
            // reserved space isn't set up or is nearly used. Check first; record HEVC if so.
#if compiler(>=6.4)  // Pro Video Storage API: iOS 27 SDK (Xcode 27)
            if #available(iOS 27.0, *), self.movieOutput.usesProVideoStorage, let reason = Self.proStorageProblem() {
                DispatchQueue.main.async { CameraController.proStorageNeeded = true }
                self.fallBackToHEVC(note: "ProRes needs Pro Video Storage (\(reason)); recorded HEVC", angle: angle)
            }
#endif
            // startRecording throws (and takes the app down) when the output has no live
            // video connection, for example when the session stopped on a runtime error.
            // Check first and report a normal failure instead.
            let connection = self.movieOutput.connection(with: .video)
            // A fallback above may have rebuilt the session: turn and zoom the picture again.
            _ = self.orient(connection, angle: angle)
            self.applyZoom()
            #if DEBUG
#if compiler(>=6.4)  // Pro Video Storage API: iOS 27 SDK (Xcode 27)
            if #available(iOS 27.0, *), let storage = AVProVideoStorage.shared {
                print("JACKDAW-PVS initial", storage.initialCapacity, "remaining", storage.remainingCapacity,
                      "busy", storage.busyReasons, "outputSupports", self.movieOutput.isProVideoStorageSupported, "uses", self.movieOutput.usesProVideoStorage)
            }
#endif
            print("JACKDAW-REC", self.movieSettings, "running:", self.session?.isRunning ?? false,
                  "active:", connection?.isActive ?? false, "enabled:", connection?.isEnabled ?? false,
                  "codecs:", self.movieOutput.availableVideoCodecTypes.map(\.rawValue))
            #endif
            guard self.session?.isRunning == true, let connection, connection.isActive, connection.isEnabled else {
                self.movieHandler = nil
                completion(.failure(CameraError.notStreaming))
                return
            }
            if let exception = JDCatchException({ self.movieOutput.startRecording(to: url, recordingDelegate: self) }) {
                #if DEBUG
                print("JACKDAW-EXCEPTION", exception.name.rawValue, exception.reason ?? "")
                #endif
                // Fall back to HEVC once, so the moment is still recorded.
                if self.configuredOptions?.video != .hevc {
                    let needsStorage = (exception.reason ?? "").contains("Pro Video Storage")
                    DispatchQueue.main.async { CameraController.proStorageNeeded = needsStorage }
                    self.fallBackToHEVC(note: needsStorage
                        ? "ProRes needs Pro Video Storage (Settings › Camera); recorded HEVC"
                        : "recording in \(self.configuredOptions?.video.label ?? "the chosen format") failed to start; recorded HEVC",
                        angle: angle)
                    if JDCatchException({ self.movieOutput.startRecording(to: url, recordingDelegate: self) }) == nil { return }
                }
                self.movieHandler = nil
                completion(.failure(CameraError.notStreaming))
            }
        }
    }

    /// Rebuilds the pipeline for HEVC just before a recording, as the user had it: the
    /// same lens, zoom, orientation, focus or exposure lock and compensation. The settings
    /// signed with the recording are described again from the new pipeline.
    private func fallBackToHEVC(note: String, angle: CGFloat) {
        guard let session, let camera = videoInput?.device else { return }
        fallbackNote = note
        let held = heldFocus(camera)
        _ = configureOnQueue(session: session, forVideo: true, video: .hevc, appleLog: false, lensID: camera.uniqueID, force: true)
        waitForStream()
        restoreFocus(held)
        _ = orient(movieOutput.connection(with: .video), angle: angle)
        applyZoom()
        movieSettings = describeMovie(angle: angle)
    }

    /// The settings signed with a recording, read from the pipeline as it is now.
    private func describeMovie(angle: CGFloat) -> [String: String] {
        var described = describe(videoInput?.device)
        described["orientation"] = angle == 0 || angle == 180 ? "landscape" : "portrait"
        described["stabilization"] = "off"
        described["codec"] = codecLabel
        if let device = videoInput?.device {
            switch Self.fourCC(device.activeFormat) {
            case "btp2": described["sampling"] = "Bayer RAW (sensor data)"
            case "x422": described["sampling"] = "10-bit 4:2:2"
            case "x420": described["sampling"] = "10-bit 4:2:0"
            default: described["sampling"] = "8-bit 4:2:0"
            }
            switch device.activeColorSpace {
            case _ where Self.isLog(device.activeColorSpace): described["color"] = "Apple Log (ungraded)"
            case .HLG_BT2020: described["color"] = "HLG BT.2020 (HDR)"
            case .P3_D65: described["color"] = "Display P3"
            default: described["color"] = "Rec.709 / sRGB"
            }
            let dims = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
            described["resolution"] = "\(dims.width)x\(dims.height)"
            let frame = device.activeVideoMinFrameDuration
            if frame.isValid, frame.seconds > 0 { described["frame_rate"] = "\(Int((1 / frame.seconds).rounded())) fps" }
        }
        // No microphone input (access off, or none): the movie has no sound track, so say none.
        described["audio"] = audioInput != nil && movieOutput.connection(with: .audio)?.isEnabled == true
            ? "AAC 48 kHz (system default for movie files)" : "none (no microphone input: access off or no microphone)"
        if let note = fallbackNote { described["format_fallback"] = note }
        return described
    }

    func stopRecording() {
        queue.async { if self.movieOutput.isRecording { self.movieOutput.stopRecording() } }
    }
}

extension CameraWorker: AVCaptureFileOutputRecordingDelegate {
    func fileOutput(_ output: AVCaptureFileOutput, didStartRecordingTo fileURL: URL, startPTS: CMTime,
                    from connections: [AVCaptureConnection]) {
        let told = Date()
        let hostNow = CMClockGetTime(CMClockGetHostTimeClock())
        queue.async {
            // The first frame was captured a little before this call: count from it.
            var started = told
            var fromFirstFrame = false
            if startPTS.isValid, let clock = self.session?.synchronizationClock {
                let lag = (hostNow - CMSyncConvertTime(startPTS, from: clock, to: CMClockGetHostTimeClock())).seconds
                if lag.isFinite, (0..<2).contains(lag) { started = told.addingTimeInterval(-lag); fromFirstFrame = true }
            }
            // The first frame's time of day as a timecode, signed with the recording (a
            // recording that ends early carries these settings too).
            let frame = self.videoInput?.device.activeVideoMinFrameDuration
            let rate = frame.flatMap { $0.isValid && $0.seconds > 0 ? Int((1 / $0.seconds).rounded()) : nil } ?? self.frameRate
            self.movieSettings.merge(Timecode.startSettings(at: started, rate: rate, fromFirstFrame: fromFirstFrame)) { _, new in new }
            let log = self.videoInput.map { Self.isLog($0.device.activeColorSpace) } ?? false
            self.movieStarted?(started, self.codecLabel, log)
            self.movieStarted = nil
        }
    }

    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo url: URL, from connections: [AVCaptureConnection], error: Error?) {
        let duration = output.recordedDuration.seconds
        queue.async {
            let handler = self.movieHandler
            self.movieHandler = nil
            self.movieStarted = nil
            // A recording stopped by an interruption still finishes successfully.
            let finished = (error as NSError?)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool
#if compiler(>=6.4)  // Pro Video Storage API: iOS 27 SDK (Xcode 27)
            if #available(iOS 27.0, *), self.movieOutput.usesProVideoStorage {
                AVProVideoStorage.shared?.replenishCapacity(completionHandler: nil)
            }
#endif
            if let error, finished != true {
                // With the settings it was recorded with, so a partial is signed with them.
                handler?(.failure(RecordingEndedEarly(reason: error.localizedDescription, settings: self.movieSettings)))
            } else {
                handler?(.success((duration, self.movieSettings)))
            }
        }
    }
}

private final class PhotoHandler: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    let url: URL
    let format: MediaFormat
    let settings: [String: String]
    let completion: @Sendable (Int64, Result<(URL, MediaFormat, [String: String]), Error>) -> Void
    private var result: Result<(URL, MediaFormat, [String: String]), Error>?

    init(url: URL, format: MediaFormat, settings: [String: String],
         completion: @escaping @Sendable (Int64, Result<(URL, MediaFormat, [String: String]), Error>) -> Void) {
        self.url = url
        self.format = format
        self.settings = settings
        self.completion = completion
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        if let error { result = .failure(error); return }
        guard let data = photo.fileDataRepresentation() else {
            result = .failure(CocoaError(.fileWriteUnknown))
            return
        }
        do {
            try data.write(to: url, options: .atomic)
            result = .success((url, format, settings))
        } catch {
            result = .failure(error)
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        completion(resolvedSettings.uniqueID, result ?? .failure(error ?? CocoaError(.fileWriteUnknown)))
    }
}

extension CameraWorker: AVCaptureSessionControlsDelegate {
    func sessionControlsDidBecomeActive(_ session: AVCaptureSession) {
        controlsActive = true
    }

    func sessionControlsWillEnterFullscreenAppearance(_ session: AVCaptureSession) {
        controlHandlers?.fullscreen(true)
    }

    func sessionControlsWillExitFullscreenAppearance(_ session: AVCaptureSession) {
        controlHandlers?.fullscreen(false)
    }

    func sessionControlsDidBecomeInactive(_ session: AVCaptureSession) {
        controlsActive = false
        controlHandlers?.fullscreen(false)
        if let settled = controlHandlers?.settled { DispatchQueue.main.async { MainActor.assumeIsolated { settled() } } }
    }
}
