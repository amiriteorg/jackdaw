import AVKit
import JackdawKit
import SwiftUI

/// The whole capture surface: one screen, one shutter, three modes. The app opens here.
///
/// Professional tools stay out of the frame until touched: tap to focus, hold to lock,
/// drag for exposure, lenses above the modes, markers and discreet mode only while
/// recording, and the volume buttons as a shutter.
struct CaptureScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(CaptureRouter.self) private var router
    @Environment(\.scenePhase) private var scenePhase

    @State private var camera = CameraController()
    @State private var recorder = AudioRecorder()
    @State private var location = LocationProvider()
    @State private var sensors = SensorProvider()
    @State private var orientation = DeviceOrientation()
    /// The zoom when the current pinch began.
    @State private var pinchStart: Double?
    @State private var showLibrary = false
    @State private var showSettings = false
    @State private var pinFor: Gate?
    @State private var flash = false
    @State private var error: String?
    /// The alert's title for `error`; "Capture failed" when nil.
    @State private var errorTitle: String?
    @State private var focus: FocusMark?
    @State private var markers: [TimeInterval] = []
    @State private var discreet = false
    @State private var savedBrightness: CGFloat?
    @State private var toast: String?
    @State private var liveActivity = RecordingActivityController()
    /// The camera is configured but no frames have come for a while.
    @State private var stalled = false
    /// The manual controls are open, which dial is, and whether the focus dial is turning.
    @State private var showManual = false
    @State private var manualControl: ManualPanel.Control?
    @State private var focusing = false
    /// The photo just taken, shown beside the shutter at once, before it is signed.
    @State private var lastShot: UIImage?
    /// Recording tools: the recording under way is locked (only Stop ends it), and how far a
    /// swipe from the shutter towards locking has come.
    @State private var recordLocked = false
    @State private var lockProgress = 0.0
    /// The self-timer and intervalometer, for photos.
    @State private var timer = CaptureTimer()
    /// Frame guides, false colour, the re-take overlay and the lens check.
    @State private var aids = ViewfinderAids()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum Gate: String, Identifiable { case library, settings, retake; var id: String { rawValue } }

    struct FocusMark: Equatable {
        var point: CGPoint
        var locked: Bool
        var id = UUID()
    }

    private var mode: CaptureMode { router.mode }
    /// The settings that decide how the camera pipeline is built.
    private var formatKey: String {
        "\(model.settings.videoFormat.rawValue)|\(model.settings.photoFormat.rawValue)|\(model.settings.appleLog)|\(model.settings.videoFrameRate)"
    }
    private var busy: Bool { camera.isRecording || recorder.isRecording }
    private var sensorsWanted: Bool {
        model.settings.recordSensors && scenePhase == .active && !showLibrary && !showSettings && pinFor == nil
    }
    private var recordingStart: Date? { camera.recordingStarted ?? recorder.startedAt }

    /// The HUD row at the top and the three tiers of controls at the bottom: fixed heights, so
    /// nothing moves when what they hold changes. The tiers are the zoom stops or the manual
    /// band (52), the mode picker (44) and the shutter row (80), 6 apart, 4 above the edge.
    static let hudHeight: CGFloat = 44
    static let controlsHeight: CGFloat = 52 + 6 + 44 + 6 + 80 + 4

    var body: some View {
        GeometryReader { proxy in
            screen(in: proxy.size)
        }
        .statusBarHidden(discreet)
        .persistentSystemOverlays(discreet ? .hidden : .automatic)
        .modifier(RecordLockReset(recording: busy, locked: $recordLocked, progress: $lockProgress))
        .modifier(CaptureTimerGuard(timer: timer, mode: mode, scenePhase: scenePhase, say: { show(toast: $0) }))
        .modifier(SealWatch(items: model.items, conditions: sealConditions))
        .modifier(CaptureEventShutter(enabled: model.settings.volumeShutter && mode != .audio && camera.state == .ready,
                                      silent: discreet, action: shutter))
        .modifier(ViewfinderAidsHost(aids: aids, camera: camera, busy: busy,
                                     front: !showLibrary && !showSettings && pinFor == nil, showLibrary: $showLibrary))
        .sheet(isPresented: $showLibrary) { LibraryView() }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .sheet(item: $pinFor) { gate in
            PINPad(title: "Enter PIN", retryAt: { model.appLock.retryAt }) { pin in
                switch await model.appLock.check(pin) {
                case .wrong:
                    if model.settings.clearAfterFailedPINs, model.appLock.failedAttempts >= AppLock.maxFailedAttempts {
                        await model.panicWipe()
                        model.appLock.resetFailedAttempts()
                    }
                    return false
                case .duress:
                    await model.panicWipe()
                    model.appLock.promoteDuressPIN()
                    fallthrough
                case .unlocked:
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(350))
                        if gate == .library { showLibrary = true } else if gate == .retake { aids.showPicker = true } else { showSettings = true }
                    }
                    return true
                }
            }
        }
        .sheet(item: Binding(get: { router.verifyURL }, set: { router.verifyURL = $0 }), onDismiss: model.cleanUpTemporaryFiles) { url in
            VerifyFileView(url: url)
        }
        .alert(errorTitle ?? "Capture failed", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil; errorTitle = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(error ?? "") }
        .task(id: mode) { focus = nil; await configureForMode() }
        // A black viewfinder with no word is the worst outcome: after a moment without
        // frames, say so and offer a restart.
        .task(id: camera.isStreaming) {
            stalled = false
            guard !camera.isStreaming else { return }
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { stalled = !camera.isStreaming }
        }
        // Coming back from the library: make sure the camera is running.
        .onChange(of: showLibrary) { _, open in if !open { Task { await configureForMode() } } }
        #if DEBUG
        .task { await runSelfTestIfRequested() }
        #endif
        .onChange(of: model.settings.recordLocation, initial: true) { _, on in location.setEnabled(on) }
        // Sensors run only while their readings can be used: turned on, and the capture
        // screen in front. A recording in the background has its snapshot already.
        .onChange(of: sensorsWanted, initial: true) { _, on in
            sensors.setEnabled(on)
            location.setHeadingEnabled(on)
        }
        // A format change rebuilds the pipeline; RAW photos use the physical lenses, JPEG
        // the multi-lens camera. (One watcher: the chain is long for the type checker.)
        .onChange(of: formatKey) { _, _ in Task { await configureForMode() } }
        // Field tools: a walkthrough step closes the library onto the camera; the sound level
        // meter taking or giving back the microphone rebuilds the pipeline without or with it.
        .modifier(FieldToolsCameraHooks(showLibrary: $showLibrary) { Task { await configureForMode() } })
        // Photos and video are turned to how the phone is held; a recording keeps the angle
        // it started with.
        .onChange(of: orientation.captureAngle, initial: true) { _, angle in camera.captureAngle = angle }
        .onChange(of: scenePhase == .active && !showLibrary && !showSettings, initial: true) { _, front in
            orientation.setActive(front)
        }
        // Intents must not switch modes from the tap until the recording ends, including
        // while the dictaphone is still starting (asking for the microphone, setting up).
        .onChange(of: recorder.isStarting) { _, starting in router.isRecording = busy || starting }
        .onChange(of: busy) { _, recording in
            router.isRecording = recording || recorder.isStarting
            if recording {
                if model.settings.liveActivity, mode != .photo {
                    liveActivity.start(mode: mode == .video ? "Video" : "Audio", at: recordingStart ?? Date())
                }
            } else {
                setDiscreet(false)
                liveActivity.end()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .jackdawStopRecording)) { _ in
            if camera.isRecording { camera.stopRecording() } else if recorder.isRecording { recorder.stop() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .jackdawMarkRecording)) { _ in
            if busy { dropMarker() }
        }
        // Pre-roll listens only while the dictaphone is on screen, idle and in front.
        .task(id: preRollWanted) {
            if preRollWanted {
                // Let a recording that just stopped release the session first.
                try? await Task.sleep(for: .milliseconds(300))
                if !Task.isCancelled, !busy { recorder.armPreRoll(seconds: 10) }
            } else if !recorder.isRecording {
                recorder.disarmPreRoll()
            }
        }
        .onChange(of: router.startRequested, initial: true) { _, requested in
            guard requested else { return }
            // Always consume the request, or the next one wouldn't register as a change.
            router.startRequested = false
            if router.mode == .audio, !busy { startAudio() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                model.appLock.relock()
                showLibrary = false
                showSettings = false
                if !recorder.isRecording { camera.stop() }
            }
            if phase == .active { Task { await configureForMode(); await model.processInbox() } }
        }
    }

    private func screen(in size: CGSize) -> some View {
        ZStack {
            Theme.ground.ignoresSafeArea()
            stage(in: size)
            if flash { Color.white.opacity(0.55).ignoresSafeArea().allowsHitTesting(false) }
            VStack(spacing: 0) {
                hud
                // Recording tools: the timecode while video records.
                if mode == .video, camera.recordingStarted != nil {
                    HStack { TimecodeTag(rate: model.settings.videoFrameRate); Spacer() }
                        .padding(.horizontal, 16)
                }
                if showManual, mode == .photo, !discreet {
                    HStack { HistogramView(camera: camera); Spacer() }
                        .padding(.horizontal, 16)
                        .padding(.top, 4)
                        .transition(.opacity)
                }
                if model.settings.showGrid, model.settings.recordSensors, mode != .audio, !discreet {
                    // The overlay reads the providers itself, so a new fix or heading redraws
                    // the overlay alone, not the whole capture screen.
                    SolarOverlay(sensors: sensors, location: location, showSun: model.settings.recordLocation)
                    .padding(.top, 2)
                }
                ViewfinderAidsBar(aids: aids, mode: mode, falseColour: falseColourShown, discreet: discreet)
                Spacer()
                if let toast {
                    Text(toast)
                        .font(.footnote.monospacedDigit().weight(.medium))
                        .foregroundStyle(Theme.primary)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .glass(Capsule())
                        .transition(.opacity)
                        .padding(.bottom, 10)
                }
                controls
            }
            if busy, !discreet { RecordingRing() }
            if timer.isRunning, !discreet {
                TimerOverlay(timer: timer, cancel: { timer.cancel() })
                    .transition(.opacity)
            }
            // The hands-on first run, when it is running; never over discreet mode.
            if !discreet { FirstRunCoach(cameraAvailable: camera.state == .ready, busy: busy) }
            if discreet { DiscreetCover(since: recordingStart, onReveal: { setDiscreet(false) }) }
        }
    }

    /// The picture: the camera's frame where `CaptureLayout` puts it for the mode, or the
    /// dictaphone's face in the room between the HUD and the controls. A mode change animates
    /// the frame to its new shape and crossfades the faces (Motion.media; a crossfade with
    /// Reduce Motion).
    private func stage(in size: CGSize) -> some View {
        let picture = mode == .video
            ? CaptureLayout.centred(in: size, aspect: 16.0 / 9)
            : CaptureLayout.photo(in: size, aspect: 4.0 / 3, top: Self.hudHeight, bottom: Self.controlsHeight)
        let room = CGRect(x: 0, y: Self.hudHeight, width: size.width,
                          height: max(size.height - Self.hudHeight - Self.controlsHeight, 0))
        return ZStack {
            if mode == .audio {
                DictaphoneFace(recorder: recorder, markers: markers, stereo: model.settings.stereoAudio)
                    .frame(width: room.width, height: room.height)
                    .position(x: room.midX, y: room.midY)
                    .transition(.fadeUp)
            } else {
                cameraStage
                    .frame(width: picture.width, height: picture.height)
                    .position(x: picture.midX, y: picture.midY)
                    .transition(.opacity)
            }
        }
        .motion(.media, value: mode)
    }

    /// The camera's picture and what sits on it, in the picture's own coordinates.
    private var cameraStage: some View {
        ZStack {
            loupe
            LensSwitchCover(camera: camera)
            if model.settings.showGrid, camera.state == .ready, !discreet { HorizonLevel() }
            if let focus { FocusIndicator(mark: focus, camera: camera) }
            if stalled, camera.state == .ready, !busy {
                CameraStalled(reason: camera.interruption) { Task { await camera.recover() } }
            }
        }
    }

    /// Pre-roll listens only while the dictaphone is on screen, idle and in front. (A named
    /// property: inline, the condition was too much for the type checker in the body.)
    private var preRollWanted: Bool {
        guard model.settings.preRoll, mode == .audio, !busy else { return false }
        return !showLibrary && !showSettings && pinFor == nil && scenePhase == .active
    }

    /// What the seal moment may do now: nothing in discreet mode, no sound or haptic while a
    /// microphone is live (recording, starting or pre-roll).
    private var sealConditions: SealCue.Conditions {
        SealCue.Conditions(mode: model.settings.sealFeedback, discreet: discreet,
                           // Any holder of the microphone counts, the noise log included: it would
                           // record the phone's own tone and buzz.
                           microphoneLive: busy || recorder.isStarting || recorder.isPreRolling
                               || MicrophoneBroker.shared.holder != nil,
                           active: scenePhase == .active)
    }

    /// A thumbnail of a photo file, from the preview the file carries (JPEG and DNG both do).
    nonisolated static func preview(of file: URL) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 160
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    // MARK: - Viewfinder

    /// Zebras while a dial that changes exposure is open.
    private var zebrasWanted: Bool {
        guard showManual, mode == .photo, let control = manualControl, !falseColourShown else { return false }
        return [.shutter, .iso, .bias].contains(control)
    }

    /// The viewfinder, with focus peaking over it while the focus dial is open (magnified
    /// while that dial turns: a loupe, the capture itself is not zoomed) and zebras while an
    /// exposure dial is.
    private var loupe: some View {
        GeometryReader { proxy in
            ZStack {
                viewfinder
                #if DEBUG
                // Letterboxed, as the real viewfinder shows the frame whole.
                if CameraController.isFake {
                    FakeScene().allowsHitTesting(false)
                }
                #endif
                if manualControl == .focus, showManual, mode == .photo { PeakingOverlay(camera: camera) }
                if zebrasWanted { ZebraOverlay(camera: camera) }
                ViewfinderAidsOverlay(aids: aids, camera: camera, mode: mode, orientation: orientation, falseColour: falseColourShown)
            }
            // Magnified around the point last tapped, or the middle; with Reduce Motion, no
            // zoom (peaking still shows what is sharp).
            .scaleEffect(focusing && !reduceMotion ? Self.loupeScale : 1, anchor: loupeAnchor(in: proxy.size))
            .animation(.snappy(duration: 0.22), value: focusing)
        }
        .clipped()
        .onChange(of: manualWants, initial: true) { _, wants in
            camera.analysis = wants.analysis
            camera.readoutLive = wants.live
        }
    }

    /// The loupe magnifies about the point last tapped, or the picture's middle, kept far
    /// enough inside the picture that the band around it never shows.
    private func loupeAnchor(in size: CGSize) -> UnitPoint {
        guard size.width > 0, size.height > 0 else { return .center }
        // The viewfinder shows the frame whole: 3:4 for photos, 9:16 for video, upright.
        let picture = mode == .video
            ? FrameAnalysis.shown(frameWidth: 9, frameHeight: 16, in: size.width, size.height)
            : FrameAnalysis.shown(frameWidth: 3, frameHeight: 4, in: size.width, size.height)
        let point = focus?.point ?? CGPoint(x: picture.midX, y: picture.midY)
        let anchor = FrameAnalysis.loupeAnchor(point, picture: picture, in: size, scale: Self.loupeScale)
        return UnitPoint(x: anchor.x / size.width, y: anchor.y / size.height)
    }

    private static let loupeScale = 2.5

    /// What the manual controls need from the camera now.
    private struct ManualWants: Equatable {
        var analysis: FrameAnalyser.Wants
        var live: Bool
    }
    private var manualWants: ManualWants {
        let open = showManual && mode != .audio && scenePhase == .active && !showLibrary && !showSettings
        return ManualWants(analysis: .init(histogram: open && mode == .photo, peaking: open && mode == .photo && manualControl == .focus,
                                           zebras: open && zebrasWanted,
                                           falseColour: open && falseColourShown, frameTap: aids.wantsFrame && mode == .photo),
                           live: open)
    }

    @ViewBuilder private var viewfinder: some View {
        switch camera.state {
        case .ready, .idle:
            CameraPreview(
                session: camera.session,
                showGrid: model.settings.showGrid,
                onFocus: { devicePoint, viewPoint, lock in
                    camera.focus(at: devicePoint, lock: lock)
                    focus = FocusMark(point: viewPoint, locked: lock)
                    UIImpactFeedbackGenerator(style: lock ? .medium : .light).impactOccurred()
                },
                onExposureDrag: { delta in
                    guard focus != nil else { return }
                    // ±3 EV, as the EV dial and the Camera Control reach.
                    camera.setExposureBias(min(max(camera.exposureBias + Float(delta / 120), -3), 3))
                },
                onPinch: { scale, ended in
                    let start = pinchStart ?? camera.zoom
                    pinchStart = ended ? nil : start
                    if ended {
                        Task { await camera.setZoom(start * scale, final: true, forVideo: mode == .video, video: model.settings.videoFormat) }
                    } else {
                        camera.pinch(to: start * scale)
                    }
                }
            )
            .ignoresSafeArea(edges: .horizontal)
        case .unavailable(let message):
            Text(message).font(.callout).foregroundStyle(Theme.secondary).multilineTextAlignment(.center).padding(40)
        }
    }

    // MARK: - HUD

    private var hud: some View {
        HStack(spacing: 6) {
            // The dictaphone's face carries its own large clock, waveform and markers, so
            // the HUD doesn't repeat them.
            if let start = recordingStart, mode != .audio {
                RecordingClock(since: start)
                if mode == .video { LevelBar(camera: camera).frame(width: 46) }
                if !markers.isEmpty {
                    HUDTag("\(markers.count) MARK", tone: .attention)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(markers.count == 1 ? "1 marker" : "\(markers.count) markers")
                }
            } else if recordingStart == nil {
                specTags
            }
            // A walkthrough step files captures in its own folder, in place of the folder tag.
            FieldToolsTags(busy: busy) { open(.library) }
            if !model.settings.captureFolder.isEmpty, FieldTools.shared.captureTarget == nil { folderTag }
            Spacer(minLength: 4)
            if let storage = StorageEstimate.label(mode: mode, raw: rawActive, video: model.settings.videoFormat) {
                HUDTag(storage.replacingOccurrences(of: "≈ ", with: ""), symbol: mode == .photo ? "photo.stack" : "internaldrive",
                       tone: storage == "LOW" ? .warning : .plain)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(storage == "LOW" ? "Storage low" : (mode == .photo ? "Room for about \(storage.replacingOccurrences(of: "≈ ", with: "")) photos" : "Recording time left, about \(storage.replacingOccurrences(of: "≈ ", with: ""))"))
            }
            if !busy {
                Button { open(.settings) } label: {
                    Image(systemName: "slider.horizontal.3")
                        .upright(orientation)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.primary)
                        .frame(width: HUDTag.height + 6, height: HUDTag.height + 6)
                        .glass(Circle(), interactive: true)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Settings")
            }
        }
        .padding(.leading, 16)
        // The settings button's 44 pt hit area insets its circle by 8 pt; without it
        // (while recording), the last tag needs the full 16 pt to mirror the leading edge.
        .padding(.trailing, busy ? 16 : 8)
        .frame(height: Self.hudHeight)
    }

    private var rawActive: Bool { model.settings.photoFormat == .raw && camera.rawSupported }

    /// Where new captures are filed, while a folder is chosen; a tap changes or stops it.
    private var folderTag: some View {
        @Bindable var settings = model.settings
        return Menu {
            Picker("File new captures in", selection: $settings.captureFolder) {
                Text("No folder").tag("")
                ForEach(model.folders.contains(settings.captureFolder) ? model.folders : model.folders + [settings.captureFolder], id: \.self) {
                    Text($0).tag($0)
                }
            }
        } label: {
            QuickTag(HUDTag(settings.captureFolder, symbol: "folder", trailing: "chevron.down"))
                .frame(maxWidth: 120)
        }
        .disabled(busy)
        .accessibilityLabel("Filing new captures in \(settings.captureFolder)")
    }

    /// The state of the capture, each tag a control: format, location, focus lock and
    /// exposure change in a tap or two without leaving the viewfinder (or entering the PIN).
    @ViewBuilder private var specTags: some View {
        @Bindable var settings = model.settings
        switch mode {
        case .photo:
            Menu {
                Picker("Photo format", selection: $settings.photoFormat) {
                    ForEach(AppSettings.PhotoFormat.allCases) { format in
                        Text(format.label).tag(format)
                    }
                }
                .disabled(!camera.rawSupported)
                if !camera.rawSupported { Text("This camera has no RAW; photos are JPEG.") }
                Divider()
                Toggle("Grid and level", isOn: $settings.showGrid)
                ViewfinderAidsMenu(aids: aids, mode: .photo) { open(.retake) }
            } label: {
                QuickTag(HUDTag(rawActive ? "RAW" : "JPEG", trailing: "chevron.down"))
            }
            .accessibilityLabel("Photo format, \(rawActive ? "RAW" : "JPEG")")
            TimerTag(timer: timer)
        case .video:
            Menu {
                Picker("Video format", selection: $settings.videoFormat) {
                    ForEach(VideoFormat.allCases) { Text($0.label).tag($0) }
                }
                if settings.videoFormat == .proRes { Toggle("Apple Log", isOn: $settings.appleLog) }
                Picker("Frame rate", selection: $settings.videoFrameRate) {
                    ForEach(AppSettings.frameRates, id: \.self) { Text("\($0) fps").tag($0) }
                }
                Divider()
                Toggle("Grid and level", isOn: $settings.showGrid)
                ViewfinderAidsMenu(aids: aids, mode: .video) { open(.retake) }
            } label: {
                HStack(spacing: 6) {
                    QuickTag(HUDTag((camera.videoCodecLabel.isEmpty ? "VIDEO" : camera.videoCodecLabel.uppercased()) + " · \(settings.videoFrameRate)",
                                    trailing: "chevron.down"))
                    if camera.logActive { HUDTag("LOG") }
                }
            }
            .accessibilityLabel("Video format, \(camera.videoCodecLabel.isEmpty ? "video" : camera.videoCodecLabel)")
            if camera.microphoneOff {
                Menu {
                    Text("Microphone access is off: video records without sound.")
                    Button("Allow microphone in Settings…", systemImage: "gear") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                } label: {
                    QuickTag(HUDTag("NO SOUND", symbol: "mic.slash.fill", tone: .warning, trailing: "chevron.down"))
                }
                .accessibilityLabel("No sound. Microphone access is off, so video records without sound.")
            }
        case .audio:
            // The dictaphone's options behind its format tag, as photo and video keep theirs:
            // they apply from the next recording and stay in Settings too.
            Menu {
                Toggle("Stereo", isOn: $settings.stereoAudio)
                Toggle("Live transcript", isOn: $settings.liveTranscript)
                Toggle("Pre-roll", isOn: $settings.preRoll)
                Text("24-bit WAV, no processing")
            } label: {
                QuickTag(HUDTag("WAV 24/48", trailing: "chevron.down"))
            }
            .accessibilityLabel("Recording format, WAV 24-bit")
            .accessibilityHint("Stereo, live transcript and pre-roll")
        }
        if mode != .audio {
            ExposureTag(camera: camera) {
                camera.releaseFocus()
                focus = nil
                UISelectionFeedbackGenerator().selectionChanged()
            }
            // Something is set by hand: say so on the viewfinder, a tap opens the controls.
            if !camera.manual.isEmpty, !showManual {
                Button {
                    withMotion(.panel) { showManual = true }
                } label: {
                    QuickTag(HUDTag(ManualPanel.summary(camera), symbol: "dial.medium", tone: .accent))
                }
                .accessibilityLabel("Manual settings on")
                .accessibilityValue(ManualPanel.summary(camera))
                .accessibilityHint("Opens the manual controls")
            }
        }
        Menu {
            Toggle("Record location", isOn: $settings.recordLocation)
            Toggle("Environmental sensors", isOn: $settings.recordSensors)
            if settings.recordLocation, !location.allowed {
                Button("Allow location in Settings…", systemImage: "gear") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
            }
            Text("Signed into each file. Can't be removed later.")
        } label: {
            LocationTag(location: location, on: settings.recordLocation)
        }
        if model.identity == nil, model.identityError != nil {
            HUDTag("NOT SIGNING", tone: .warning)
        }
    }

    // MARK: - Controls

    /// The Camera Control's overlay fills the screen: the zoom, mode and manual controls step
    /// aside so the two don't overlap; the shutter row stays.
    private var underCameraControl: Bool { camera.cameraControlFullscreen }

    /// Three fixed tiers in the band below the photo (over the picture in video): the zoom
    /// stops or the manual band, then the mode picker, then the shutter row. Each keeps its
    /// height whatever it holds, so the mode picker never moves; no tier is text.
    private var controls: some View {
        VStack(spacing: 6) {
            // (a) The zoom stops, or the manual band in their place. Manual controls not while
            // recording, so the settings signed with a recording are the ones it was made with;
            // zoom stays while video records: a pinch still zooms (on the same lens).
            ZStack {
                if showManual, mode != .audio, !busy {
                    ManualPanel(camera: camera, selected: $manualControl, focusing: $focusing,
                                falseColour: mode == .photo ? $aids.falseColour : nil)
                        .padding(.horizontal, 12)
                        .transition(.panel)
                } else if mode != .audio, !camera.lenses.isEmpty, !recorder.isRecording {
                    ZoomStops(camera: camera, orientation: orientation, select: { stop in
                        Task { await camera.setZoom(stop, final: true, forVideo: mode == .video, video: model.settings.videoFormat) }
                    }, scrub: { zoom, ended in
                        if ended {
                            Task { await camera.setZoom(zoom, final: true, forVideo: mode == .video, video: model.settings.videoFormat) }
                        } else {
                            camera.pinch(to: zoom)
                        }
                    })
                    .transition(.panel)
                }
            }
            .frame(height: 52)
            .opacity(underCameraControl ? 0 : 1)
            // (b) The mode picker stays put: it dims while the manual band is open (a mode
            // tapped then closes the band) or a timer runs. While recording, the lock hint.
            ZStack {
                if busy {
                    RecordLockBar(locked: recordLocked, progress: lockProgress, orientation: orientation, stop: stopLockedRecording)
                        .transition(.pop)
                } else {
                    ModePicker(mode: Binding(get: { router.mode }, set: { new in
                        if showManual { showManual = false; manualControl = nil }
                        router.mode = new
                    }))
                    .opacity(modePickerDimmed ? 0.35 : 1)
                    .disabled(timer.isRunning)
                    .transition(.opacity)
                }
            }
            .frame(height: 44)
            .opacity(underCameraControl ? 0 : 1)
            // (c) The shutter row.
            HStack {
                leftSlot.frame(width: 64, height: 64)
                Spacer()
                Shutter(camera: camera, location: location, mode: mode, recording: busy || timer.isRunning,
                        locked: busy && recordLocked, action: shutter)
                    .highPriorityGesture(lockSwipe, including: busy && !recordLocked ? .all : .subviews)
                    .accessibilityActions {
                        if busy && !recordLocked { Button("Lock recording", action: lockRecording) }
                    }
                Spacer()
                rightSlot.frame(width: 64, height: 64)
            }
            .frame(height: 80)
            .padding(.horizontal, 26)
        }
        .motion(.panel, value: showManual)
        .motion(.panel, value: busy)
        .motion(.control, value: underCameraControl)
        .padding(.bottom, 4)
        .frame(height: Self.controlsHeight, alignment: .bottom)
        // Video runs under the controls: a scrim keeps them legible. Below a photo the band
        // is the ground already.
        .background {
            LinearGradient(colors: [.black.opacity(0), .black.opacity(0.7)], startPoint: .top, endPoint: .bottom)
                .padding(.top, -24)
                .ignoresSafeArea(edges: .bottom)
                .opacity(mode == .video ? 1 : 0)
                .allowsHitTesting(false)
        }
    }

    private var modePickerDimmed: Bool { (showManual && mode != .audio) || timer.isRunning }

    @ViewBuilder private var leftSlot: some View {
        if busy && mode != .photo {
            RoundTool(symbol: "flag.fill", label: "Mark", caption: "MARK", orientation: orientation) { dropMarker() }
        } else {
            LibraryButton(latest: model.appLock.needsPIN ? nil : model.items.first,
                          shot: model.appLock.needsPIN ? nil : lastShot,
                          pending: model.pendingCount) { open(.library) }
                .upright(orientation)
                // Once the photo is signed, the library's own thumbnail takes over.
                .onChange(of: model.items.first?.id) { _, _ in lastShot = nil }
        }
    }

    @ViewBuilder private var rightSlot: some View {
        if (busy && mode != .photo) || timer.isRunning {
            RoundTool(symbol: "eye.slash.fill", label: "Discreet mode", caption: "DARK", orientation: orientation) { setDiscreet(true) }
        } else if mode != .audio, !busy, camera.state == .ready {
            RoundTool(symbol: "dial.medium", label: "Manual controls", caption: "MANUAL",
                      on: showManual || !camera.manual.isEmpty,
                      hint: CaptureReadout.spoken(CaptureReadout.hint(forControl: "manual") ?? ""), orientation: orientation) {
                withMotion(.panel) {
                    showManual.toggle()
                    if !showManual { manualControl = nil }
                }
            }
        } else {
            Color.clear
        }
    }

    // MARK: - Actions

    private func open(_ gate: Gate) {
        if model.appLock.needsPIN {
            pinFor = gate
        } else if gate == .library {
            showLibrary = true
        } else if gate == .retake {
            aids.showPicker = true
        } else {
            showSettings = true
        }
    }

    private func configureForMode() async {
        // Returning from Control Center or a notification mid-recording must not rebuild
        // the pipeline under the movie being written.
        guard !camera.isRecording else { return }
        switch mode {
        case .photo: await camera.configure(forVideo: false, video: model.settings.videoFormat, rawPhotos: model.settings.photoFormat == .raw)
        // The sound level meter has the microphone, and a capture session with one would take
        // over the audio session: show the picture without it; recording waits (startVideo).
        case .video where MicrophoneBroker.shared.holder == .noiseMeter:
            await camera.configure(forVideo: false, video: model.settings.videoFormat, rawPhotos: false)
        case .video: await camera.configure(forVideo: true, video: model.settings.videoFormat, appleLog: model.settings.appleLog,
                                            frameRate: model.settings.videoFrameRate)
        case .audio: camera.stop()
        }
    }

    private func shutter() {
        // A locked recording ends only from its Stop control: the shutter, a volume button
        // or the Camera Control can't end it by accident. In discreet mode, without a word.
        if busy, recordLocked {
            if !discreet { show(toast: "Recording locked · tap Stop to end it") }
            return
        }
        // A running self-timer or series: the shutter stops it.
        if timer.isRunning { timer.cancel(); return }
        switch mode {
        case .photo: timer.plan == nil ? takePhoto() : startTimer()
        case .video: camera.isRecording ? camera.stopRecording() : startVideo()
        case .audio: recorder.isRecording ? recorder.stop() : startAudio()
        }
    }

    // MARK: Record lock

    /// A swipe up from the shutter while recording locks it.
    private var lockSwipe: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in lockProgress = RecordLockGesture.progress(dy: Double(value.translation.height)) }
            .onEnded { value in
                if RecordLockGesture.locks(dx: Double(value.translation.width), dy: Double(value.translation.height)) { lockRecording() }
                lockProgress = 0
            }
    }

    private func lockRecording() {
        guard busy, !recordLocked else { return }
        recordLocked = true
        // No haptic or announcement in discreet mode (it can't be locked from there now,
        // but nothing there may give the phone away).
        guard !discreet else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        AccessibilityNotification.Announcement("Recording locked. Use Stop recording to end it.").post()
    }

    private func stopLockedRecording() {
        if camera.isRecording { camera.stopRecording() } else if recorder.isRecording { recorder.stop() }
    }

    private func dropMarker() {
        let offset: TimeInterval
        if recorder.isRecording { offset = recorder.currentTime }
        else if let start = camera.recordingStarted { offset = Date().timeIntervalSince(start) }
        else { return }
        markers.append(offset)
        liveActivity.update(markers: markers.count)
        UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
        show(toast: "Marker \(markers.count) at \(Self.clock(offset))")
    }

    private func setDiscreet(_ on: Bool) {
        guard on != discreet else { return }
        discreet = on
        if on {
            savedBrightness = UIScreen.main.brightness
            UIScreen.main.brightness = 0
            // Discreet means nothing on the Lock Screen or in the Dynamic Island either.
            liveActivity.end()
        } else {
            if let saved = savedBrightness {
                UIScreen.main.brightness = saved
                savedBrightness = nil
            }
            if busy, model.settings.liveActivity, mode != .photo {
                liveActivity.start(mode: mode == .video ? "Video" : "Audio", at: recordingStart ?? Date())
                liveActivity.update(markers: markers.count)
            }
        }
    }

    private func show(toast text: String) {
        // Discreet mode shows and says nothing.
        guard !discreet else { return }
        withAnimation(.easeOut(duration: 0.12)) { toast = text }
        AccessibilityNotification.Announcement(text.replacingOccurrences(of: " · ", with: ", ")).post()
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            withAnimation(.easeIn(duration: 0.2)) { if toast == text { toast = nil } }
        }
    }

    /// Starts the self-timer or the series chosen; each photo signs its place in the series.
    private func startTimer() {
        timer.start(quiet: { discreet }, shoot: { series in takePhoto(series: series) }, finished: {
            if !busy { setDiscreet(false) }
        })
    }

    private func takePhoto(retried: Bool = false, series: [String: String] = [:]) {
        let capturedAt = Date()
        let fix = model.settings.recordLocation ? location.current : nil
        let env = model.settings.recordSensors ? sensors.snapshot(at: capturedAt, location: fix, heading: location.latestHeading) : nil
        let raw = model.settings.photoFormat == .raw
        // Taps faster than photos can be saved are dropped before any feedback, as the Camera
        // app does; the shutter stays quiet rather than promising a photo it won't take.
        guard camera.photoSlotFree(raw: raw) else { return }
        let aidNotes = aids.captureNotes(for: .photo)
        let url = model.newScratchURL(extension: raw && camera.rawSupported ? "dng" : "jpg")
        if !discreet { UIImpactFeedbackGenerator(style: .rigid).impactOccurred() }
        if model.settings.screenFlash, !discreet, !UIAccessibility.isReduceMotionEnabled, !UIAccessibility.prefersCrossFadeTransitions {
            flash = true
            Task { try? await Task.sleep(for: .milliseconds(70)); flash = false }
        }

        camera.capturePhoto(raw: raw, to: url) { result in
            if case .failure(let failure) = result, case CameraError.busy = failure { return }
            if case .failure(let failure) = result, case CameraError.notStreaming = failure, !retried {
                // Mid-rebuild (a lens or mode change): wait for it and try once more. Only a
                // camera that stopped on its own is rebuilt; rebuilding for every tap during a
                // change stacked rebuild after rebuild and stalled the app.
                Task {
                    if camera.isRebuilding {
                        await camera.rebuildsSettled()
                        takePhoto(retried: true, series: series)
                        return
                    }
                    await camera.recover()
                    if case .unavailable(let why) = camera.state { error = why } else { takePhoto(retried: true, series: series) }
                }
                return
            }
            switch result {
            case .success(let (file, format, settings)):
                let context = model.captureContext(at: capturedAt, location: fix, settings: settings.merging(series) { _, new in new }.merging(aidNotes) { own, _ in own }, environment: env)
                Task {
                    // A small preview from the file's own embedded thumbnail: a few
                    // milliseconds, off the main thread, before the file moves to the queue.
                    let preview = await Task.detached(priority: .userInitiated) { Self.preview(of: file) }.value
                    withAnimation(.snappy(duration: 0.25)) { lastShot = preview }
                    submit(file, kind: .photo, format: format, context: context, saved: "Photo saved · signing")
                }
            case .failure(let failure):
                #if DEBUG
                print("JACKDAW-ERROR", failure)
                #endif
                error = failure.localizedDescription
            }
        }
    }

    private func startVideo(retried: Bool = false) {
        if MicrophoneBroker.shared.holder == .noiseMeter {
            errorTitle = "Video not started"
            error = "The sound level meter is using the microphone. Stop the noise log to record video."
            return
        }
        let capturedAt = Date()
        let fix = model.settings.recordLocation ? location.current : nil
        let env = model.settings.recordSensors ? sensors.snapshot(at: capturedAt, location: fix, heading: location.latestHeading) : nil
        let url = model.newScratchURL(extension: "mov")
        let aidNotes = aids.captureNotes(for: .video)
        markers = []
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        camera.startRecording(to: url) { result in
            if case .failure(let failure) = result, case CameraError.notStreaming = failure, !retried {
                Task {
                    // Mid-rebuild: wait for it rather than starting another.
                    if camera.isRebuilding {
                        await camera.rebuildsSettled()
                        startVideo(retried: true)
                        return
                    }
                    await camera.recover()
                    if case .unavailable(let why) = camera.state { error = why } else { startVideo(retried: true) }
                }
                return
            }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            let marks = markers
            switch result {
            case .success(let (duration, settings)):
                let saved = settings["format_fallback"] != nil && CameraController.proStorageNeeded
                    ? "Saved as HEVC · set up Pro Video Storage for ProRes" : "Saved \(Self.clock(duration)) · signing"
                submit(url, kind: .video, format: .quickTime,
                       context: model.captureContext(at: capturedAt, location: fix, duration: duration,
                                                     settings: settings.merging(aidNotes) { own, _ in own }, markers: marks, environment: env),
                       saved: saved)
            case .failure(let failure):
                #if DEBUG
                print("JACKDAW-ERROR", failure)
                #endif
                keepPartial(url, kind: .video, format: .quickTime, capturedAt: capturedAt, location: fix, environment: env, markers: marks, failure: failure)
            }
        }
    }

    /// A recording that ends with an error keeps what was written: it's signed with a note
    /// saying how it ended, instead of waiting in the recording folder for the next launch.
    private func keepPartial(_ url: URL, kind: EvidenceItem.Kind, format: MediaFormat, capturedAt: Date,
                             location fix: CaptureLocation?, environment env: EnvironmentalContext? = nil, markers marks: [TimeInterval], failure: Error,
                             notes: DictaphoneNotes? = nil) {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size > 0 else {
            error = failure.localizedDescription
            return
        }
        var settings = RecordingEndedEarly.partialSettings(after: failure)
        var duration: TimeInterval?
        if format == .wav, let seconds = try? RecordingRecovery.repairWAV(at: url) {
            duration = seconds
            settings["recovery"] = "WAV header sizes rewritten to match the samples on disk; samples untouched"
        }
        let message = "The recording stopped early (\(failure.localizedDescription)). What was recorded is saved and being signed."
        var context = model.captureContext(at: capturedAt, location: fix, duration: duration, settings: settings, markers: marks, environment: env)
        notes?.apply(to: &context, markerCount: marks.count)
        submit(url, kind: kind, format: format, context: context,
               saved: nil, onQueued: { errorTitle = "Recording stopped"; error = message })
    }

    /// Hands a capture to the model. Says it is saved only once it is queued for signing, and
    /// says so plainly if it couldn't be (it stays on the phone and is queued again later).
    private func submit(_ url: URL, kind: EvidenceItem.Kind, format: MediaFormat, context: CaptureContext,
                        saved: String? = nil, onQueued: (() -> Void)? = nil) {
        model.submit(file: url, kind: kind, format: format, context: context) { failure in
            if let failure {
                lastShot = nil
                errorTitle = "Not queued for signing"
                error = "Saving it to the signing queue failed (\(failure.localizedDescription)). The capture is kept on this iPhone and Jackdaw will try again."
            } else if let onQueued {
                onQueued()
            } else if let saved {
                show(toast: saved)
            }
        }
    }

    private func startAudio() {
        // The last recording is still being handed over: its completion reads `markers`,
        // which a new recording would clear.
        guard !recorder.isFinishing else { return }
        let capturedAt = Date()
        let fix = model.settings.recordLocation ? location.current : nil
        let env = model.settings.recordSensors ? sensors.snapshot(at: capturedAt, location: fix, heading: location.latestHeading) : nil
        let url = model.newScratchURL(extension: "wav")
        markers = []
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        Task {
            await recorder.start(to: url) { result in
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                let marks = markers
                switch result {
                case .success(let (file, duration, settings)):
                    // Marker names and the live transcript go with it, kept apart from what is signed.
                    var context = model.captureContext(at: capturedAt, location: fix, duration: duration, settings: settings, markers: marks, environment: env)
                    recorder.lastNotes.apply(to: &context, markerCount: marks.count)
                    submit(file, kind: .audio, format: .wav, context: context,
                           saved: "Saved \(Self.clock(duration)) · signing")
                case .failure(let failure):
                    keepPartial(url, kind: .audio, format: .wav, capturedAt: capturedAt, location: fix, environment: env, markers: marks, failure: failure,
                                notes: recorder.lastNotes)
                }
            }
        }
    }

    #if DEBUG
    /// `-JackdawSelfTest` (debug builds only): record 4 s of video, take a photo and
    /// record 3 s of audio without touching the screen, so the real capture pipeline can be
    /// checked on a device from a connected Mac.
    private func runSelfTestIfRequested() async {
        guard ProcessInfo.processInfo.arguments.contains("-JackdawSelfTest") else { return }
        func waitReady() async {
            for _ in 0..<50 where camera.state != .ready { try? await Task.sleep(for: .milliseconds(200)) }
            try? await Task.sleep(for: .seconds(1))
        }
        router.mode = .video
        await waitReady()
        startVideo()
        try? await Task.sleep(for: .seconds(2))
        dropMarker()
        try? await Task.sleep(for: .seconds(2))
        camera.stopRecording()
        try? await Task.sleep(for: .seconds(3))
        router.mode = .photo
        await waitReady()
        takePhoto()
        try? await Task.sleep(for: .seconds(3))
        router.mode = .audio
        try? await Task.sleep(for: .seconds(1))
        startAudio()
        try? await Task.sleep(for: .seconds(3))
        recorder.stop()
    }
    #endif

    /// A length as VoiceOver should say it: "1 minute, 5 seconds", not "zero one zero five".
    static func spoken(_ seconds: TimeInterval) -> String {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute, .second]
        formatter.unitsStyle = .full
        return formatter.string(from: max(0, seconds.rounded(.down))) ?? clock(seconds)
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let s = Int(seconds)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%02d:%02d", s / 60, s % 60)
    }
}

// MARK: - Pieces

/// Location as it will be recorded: off, not allowed, searching, or on with the fix's
/// accuracy. Reads the provider itself, so a new fix redraws the tag alone.
private struct LocationTag: View {
    let location: LocationProvider
    let on: Bool

    var body: some View {
        // A fix goes stale after two minutes without a new one; look again every few seconds.
        TimelineView(.periodic(from: .now, by: 5)) { _ in
            let (tag, spoken) = state
            QuickTag(tag).accessibilityLabel(spoken)
        }
    }

    private var state: (HUDTag, String) {
        guard on else { return (HUDTag("NO GPS", tone: .dim, trailing: "chevron.down"), "Location off") }
        guard location.allowed else {
            return (HUDTag("GPS", symbol: "exclamationmark.triangle.fill", tone: .warning, trailing: "chevron.down"),
                    "Location not allowed. Captures are saved without it.")
        }
        guard let fix = location.current else {
            return (HUDTag("GPS …", tone: .attention, trailing: "chevron.down"), "Finding location. Captures until then are saved without it.")
        }
        let metres = Int(fix.horizontalAccuracy.rounded())
        if metres > 100 {
            return (HUDTag("GPS ±\(metres)M", tone: .attention, trailing: "chevron.down"), "Location on, accurate to \(metres) metres")
        }
        return (HUDTag("GPS", tone: .plain, trailing: "chevron.down"), "Location on, accurate to \(metres) metres")
    }
}

struct HUDTag: View {
    enum Tone { case plain, dim, accent, attention, warning }
    /// Every chip on the HUD shares this height, so the row aligns.
    static let height: CGFloat = 24
    let text: String
    var symbol: String?
    var tone: Tone = .plain
    /// A trailing glyph, such as the chevron on a tag that opens a menu.
    var trailing: String?

    init(_ text: String, symbol: String? = nil, tone: Tone = .plain, trailing: String? = nil) {
        self.text = text
        self.symbol = symbol
        self.tone = tone
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).accessibilityHidden(true) }
            Text(text).font(.system(size: 11, weight: .semibold, design: .monospaced))
            if let trailing { Image(systemName: trailing).font(.system(size: 8, weight: .bold)).opacity(0.7).accessibilityHidden(true) }
        }
        .lineLimit(1)
        .padding(.horizontal, 9)
        .frame(height: Self.height)
        .foregroundStyle(foreground)
        .modifier(Backing(tone: tone))
        // The viewfinder keeps a fixed size; at large text sizes a long press shows the tag
        // enlarged, as the system's Camera does.
        .accessibilityShowsLargeContentViewer {
            if let symbol { Image(systemName: symbol) }
            Text(text)
        }
    }

    private var foreground: Color {
        switch tone {
        case .plain: Theme.primary
        case .dim: Theme.secondary
        case .accent: Theme.onPale
        case .attention, .warning: .black
        }
    }

    /// Glass over the viewfinder; the pale of the eye for an active setting; state colours
    /// only for states.
    private struct Backing: ViewModifier {
        let tone: Tone
        func body(content: Content) -> some View {
            switch tone {
            case .plain, .dim: content.glass(Capsule())
            case .accent: content.background(Theme.eye, in: Capsule())
            case .attention: content.background(Theme.attention, in: Capsule())
            case .warning: content.background(Theme.live, in: Capsule())
            }
        }
    }
}

/// Shown over a viewfinder that has stopped delivering frames.
private struct CameraStalled: View {
    let reason: String?
    let restart: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "video.slash").font(.system(size: 26, weight: .light))
            Text("Camera stopped").font(.headline)
            Text(reason.map { "The camera is \($0)." } ?? "iOS stopped the camera. Recordings and photos already taken are safe.")
                .font(.footnote).foregroundStyle(Theme.secondary).multilineTextAlignment(.center)
            Button("Restart camera", action: restart)
                .buttonStyle(PillButtonStyle())
                .frame(maxWidth: 200)
        }
        .foregroundStyle(Theme.primary)
        .padding(24)
        .frame(maxWidth: 300)
        .glass(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
    }
}

/// A HUD tag that is also a control: the full 44 pt row height is its touch area.
private struct QuickTag: View {
    let tag: HUDTag
    init(_ tag: HUDTag) { self.tag = tag }
    var body: some View {
        tag.frame(minHeight: 44).contentShape(Rectangle()).accessibilityElement(children: .ignore)
    }
}

private struct RecordingClock: View {
    let since: Date
    var body: some View {
        TimelineView(.periodic(from: since, by: 1)) { context in
            HStack(spacing: 6) {
                Circle().fill(Theme.live).frame(width: 8, height: 8)
                Theme.clockText(CaptureScreen.clock(context.date.timeIntervalSince(since)), size: 20)
            }
            .foregroundStyle(Theme.primary)
            .padding(.horizontal, 10)
            .frame(height: HUDTag.height)
            .glass(Capsule())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Recording")
            .accessibilityValue(CaptureScreen.spoken(context.date.timeIntervalSince(since)))
        }
    }
}

/// A brief blur over the viewfinder while a physical lens change (RAW) swaps the camera and
/// the new lens settles. Reads the controller itself.
private struct LensSwitchCover: View {
    let camera: CameraController

    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial)
            Color.black.opacity(0.15)
        }
        .opacity(camera.switchingLens ? 1 : 0)
        .animation(.easeOut(duration: camera.switchingLens ? 0.06 : 0.22), value: camera.switchingLens)
        .allowsHitTesting(false)
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

/// Focus lock or exposure compensation, tap to release. Reads the controller itself, so
/// dragging exposure redraws this tag alone.
private struct ExposureTag: View {
    let camera: CameraController
    let release: () -> Void

    var body: some View {
        if camera.isLocked || camera.exposureBias != 0 {
            Button(action: release) {
                QuickTag(HUDTag(camera.isLocked ? "AE/AF LOCK" : String(format: "EV %+.1f", camera.exposureBias),
                                tone: .accent, trailing: "xmark"))
            }
            .accessibilityLabel(camera.isLocked ? "Focus and exposure locked" : "Exposure compensation")
            .accessibilityHint("Releases it")
        }
    }
}

/// Reads the level itself: it changes every 80 ms while recording.
private struct LevelBar: View {
    let camera: CameraController
    private var level: Float { camera.audioLevel }
    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Rectangle().fill(.white.opacity(0.18))
                Rectangle().fill(level > 0.92 ? Theme.live : level > 0.75 ? Theme.attention : Theme.intact)
                    .frame(width: proxy.size.width * CGFloat(level))
            }
        }
        .frame(height: 6)
        .clipShape(RoundedRectangle(cornerRadius: 1))
        .accessibilityLabel("Audio level")
    }
}

private struct FocusIndicator: View {
    let mark: CaptureScreen.FocusMark
    let camera: CameraController
    private var bias: Float { camera.exposureBias }
    @State private var visible = true
    /// How far the sun moves either way for the ±3 EV a drag reaches.
    private static let travel: CGFloat = 48

    var body: some View {
        Rectangle()
            .stroke(Theme.attention, lineWidth: 1.5)
            .frame(width: 72, height: 72)
            .accessibilityElement()
            .accessibilityLabel("Focus point")
            .accessibilityValue(mark.locked ? "Focus and exposure locked" : "")
            // The scale and the lock tag sit outside the box's layout, so the box itself is
            // centred on the point tapped.
            .overlay(alignment: .leading) { exposureScale.offset(x: 72 + 6) }
            .overlay(alignment: .topLeading) {
                if mark.locked { HUDTag("AE/AF LOCK", tone: .accent).fixedSize().offset(y: 78) }
            }
            .position(mark.point)
        .opacity(visible || mark.locked || bias != 0 ? 1 : 0.0)
        .allowsHitTesting(false)
        .task(id: mark.id) {
            visible = true
            try? await Task.sleep(for: .seconds(1.4))
            withAnimation(.easeOut(duration: 0.3)) { visible = false }
        }
    }

    /// Brightness, as in the Camera app: a sun on a line beside the box that rises as the
    /// picture brightens. Dragging up or down on the viewfinder moves it; the compensation
    /// shows beside the sun once it is off zero.
    private var exposureScale: some View {
        let sun: CGFloat = 22
        let height = Self.travel * 2 + sun
        // Up is brighter.
        let centre = height / 2 - CGFloat(min(max(bias, -3), 3)) / 3 * Self.travel
        return ZStack {
            Path { path in
                path.move(to: CGPoint(x: sun / 2, y: 0))
                path.addLine(to: CGPoint(x: sun / 2, y: max(0, centre - sun / 2 - 3)))
                path.move(to: CGPoint(x: sun / 2, y: min(height, centre + sun / 2 + 3)))
                path.addLine(to: CGPoint(x: sun / 2, y: height))
            }
            .stroke(Theme.attention, lineWidth: 1.5)
            Image(systemName: "sun.max.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.attention)
                .position(x: sun / 2, y: centre)
            if bias != 0 {
                Text(String(format: "%+.1f", bias))
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Theme.attention)
                    .fixedSize()
                    .position(x: sun / 2 + 26, y: centre)
            }
        }
        .frame(width: sun, height: height)
        // Legible over a bright scene.
        .shadow(color: .black.opacity(0.6), radius: 1.5)
        .accessibilityHidden(true)
    }
}

/// Zoom stops (each lens, plus 2× from the main lens), in the style of the Camera app: the
/// stop in use shows the exact zoom. Pinching the viewfinder zooms between them.
/// Reads the zoom from the controller itself, so a pinch redraws these buttons alone, not
/// the whole capture screen. A tick marks each stop the zoom passes.
/// Dragging along the stops opens the zoom dial in their place.
private struct ZoomStops: View {
    let camera: CameraController
    let orientation: DeviceOrientation
    let select: (Double) -> Void
    /// Dragging along the stops zooms smoothly on the dial; `true` at the end.
    let scrub: (Double, Bool) -> Void
    @State private var scrubStart: Double?
    @State private var rowWidth: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var lenses: [CameraController.Lens] { camera.lenses }
    private var zoom: Double { camera.zoom }
    /// The main lens's focal length times the zoom against it.
    private var millimetres: Double { (lenses.first { $0.factor == 1 }?.millimetres ?? 0) * zoom }
    private var scrubbing: Bool { scrubStart != nil }
    /// The dial spans the controls, less a margin each side.
    private var trackWidth: CGFloat { min(max(rowWidth - 32, 220), 420) }
    /// The bead's centre travels the track less the bead's own width.
    private var dial: ZoomDial { ZoomDial(range: camera.zoomRange, width: Double(trackWidth - ZoomDialView.bead)) }
    /// The step of the dial's scale the zoom is on, for a tick of feedback; nil when not dragging.
    private var dialStep: Int? {
        guard scrubbing else { return nil }
        return ZoomDialView.step(of: zoom, on: dial)
    }

    var body: some View {
        let stops = ZoomPlanner.stops(lenses.map(\.zoomLens))
        // The stop in use: the largest at or below the zoom.
        let active = stops.last { $0 <= zoom * 1.002 } ?? stops.first
        HStack(spacing: 10) {
            ForEach(stops, id: \.self) { stop in
                let on = stop == active
                Button { select(stop) } label: {
                    Text(on ? ZoomPlanner.label(zoom) + "×" : ZoomPlanner.label(stop))
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(on ? Theme.onPale : Theme.primary)
                        .fixedSize()
                        // Only the label turns: animating a turn of Liquid Glass makes it
                        // balloon mid-turn.
                        .upright(orientation)
                        .frame(width: 40, height: 40)
                        .modifier(StopBacking(on: on))
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel(Self.describe(stop, lenses: lenses))
                .accessibilityValue(on ? "Zoom \(ZoomPlanner.label(zoom))×, \(FocalLength.label(millimetres))" : "")
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        // While dragging, the stops give way to the dial. The buttons stay, unseen, so the
        // drag that opened the dial carries on.
        .opacity(scrubbing ? 0 : 1)
        .scaleEffect(scrubbing && !reduceMotion ? 0.9 : 1)
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { rowWidth = $0 }
        .overlay {
            if scrubbing {
                ZoomDialView(dial: dial, zoom: zoom, stops: stops, millimetres: millimetres, orientation: orientation)
                    .frame(width: trackWidth)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.85)))
                    .allowsHitTesting(false)
            }
        }
        .animation(.snappy(duration: 0.22), value: scrubbing)
        .contentShape(Rectangle())
        .simultaneousGesture(DragGesture(minimumDistance: 14).onChanged { value in
            let start = scrubStart ?? zoom
            scrubStart = start
            scrub(dial.dragged(from: start, by: Double(value.translation.width)), false)
        }.onEnded { value in
            let start = scrubStart ?? zoom
            scrubStart = nil
            scrub(dial.dragged(from: start, by: Double(value.translation.width)), true)
        })
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Zoom")
        .sensoryFeedback(.selection, trigger: stops.last { $0 <= zoom * 1.002 })
        // A light tick for each step of the scale the bead passes, as on a detented ring.
        .sensoryFeedback(trigger: dialStep) { old, new in
            old != nil && new != nil ? .impact(weight: .light, intensity: 0.5) : nil
        }
    }

    /// The stop in use is the pale of the eye; the others are glass.
    private struct StopBacking: ViewModifier {
        let on: Bool
        func body(content: Content) -> some View {
            if on { content.background(Theme.eye, in: Circle()) } else { content.glass(Circle(), interactive: true) }
        }
    }

    static func describe(_ stop: Double, lenses: [CameraController.Lens]) -> String {
        if let lens = lenses.first(where: { abs($0.factor - stop) < 0.01 }) { return "\(ZoomPlanner.label(stop))×, \(lens.name) lens" }
        return "\(ZoomPlanner.label(stop))×, crop of the main lens"
    }
}

/// The zoom dial, shown while dragging along the zoom stops: a glass track marked on a log
/// scale with the lenses named on it, and a bead of clear glass that carries the zoom and
/// slides with the finger. On iOS 26 bead and track are one piece of Liquid Glass: the bead
/// swells out of the track and the two flow together as it moves.
private struct ZoomDialView: View {
    static let bead: CGFloat = 54
    static let track: CGFloat = 38
    /// Scale marks per doubling of zoom.
    static let perDoubling = 4.0

    let dial: ZoomDial
    let zoom: Double
    let stops: [Double]
    let millimetres: Double
    let orientation: DeviceOrientation

    /// The mark of the scale nearest `zoom`.
    static func step(of zoom: Double, on dial: ZoomDial) -> Int {
        guard zoom > 0, dial.range.lowerBound > 0 else { return 0 }
        return Int((log2(zoom / dial.range.lowerBound) * perDoubling).rounded())
    }

    var body: some View {
        // The bead's centre, in the track's coordinates.
        let x = Self.bead / 2 + CGFloat(dial.position(of: zoom))
        ZStack(alignment: .leading) {
            GlassGroup(spacing: 18) {
                ZStack(alignment: .leading) {
                    // Tinted enough to read over a bright scene, light enough to stay glass.
                    Color.clear
                        .frame(height: Self.track)
                        .glass(Capsule(), tint: Theme.ground.opacity(0.55))
                    // The bead is frosted lighter than the track, so it reads as the part
                    // that moves.
                    Color.clear
                        .frame(width: Self.bead, height: Self.bead)
                        .glass(Circle(), tint: Theme.eye.opacity(0.22))
                        .offset(x: x - Self.bead / 2)
                }
            }
            scale(beadAt: x)
                .frame(height: Self.track)
            Text(ZoomPlanner.label(zoom) + "×")
                .font(.system(size: 14, weight: .semibold, design: .monospaced))
                .foregroundStyle(Theme.primary)
                .upright(orientation)
                .frame(width: Self.bead, height: Self.bead)
                .offset(x: x - Self.bead / 2)
        }
        .frame(height: Self.bead)
        // The focal length rides above the bead.
        .overlay(alignment: .topLeading) {
            if millimetres > 0 {
                Text(FocalLength.label(millimetres))
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Theme.primary)
                    .padding(.horizontal, 9)
                    .frame(height: 22)
                    .glass(Capsule(), tint: Theme.ground.opacity(0.55))
                    .fixedSize()
                    .frame(width: 96)
                    .offset(x: x - 48, y: -32)
            }
        }
        .accessibilityHidden(true)
    }

    /// Marks every quarter doubling, a longer mark and the name at each zoom stop. Marks the
    /// bead has passed are brighter; the bead's own room is kept clear.
    private func scale(beadAt x: CGFloat) -> some View {
        Canvas { context, size in
            let mid = size.height / 2
            let lower = dial.range.lowerBound
            guard lower > 0 else { return }
            /// Fades a mark out as the bead comes over it.
            func clearance(_ px: CGFloat) -> Double { min(max(Double(abs(px - x) - Self.bead / 2) / 10, 0), 1) }
            func mark(_ px: CGFloat, from top: CGFloat, to bottom: CGFloat, width: CGFloat, color: Color) {
                var path = Path()
                path.move(to: CGPoint(x: px, y: top))
                path.addLine(to: CGPoint(x: px, y: bottom))
                context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round))
            }
            let marks = Int((log2(dial.range.upperBound / lower) * Self.perDoubling).rounded(.down))
            for i in 0...max(marks, 0) {
                let px = Self.bead / 2 + CGFloat(dial.position(of: lower * pow(2, Double(i) / Self.perDoubling)))
                let tone = (px <= x ? Theme.primary : Theme.secondary).opacity(0.6 * clearance(px))
                mark(px, from: mid - 9, to: mid - 4, width: 1, color: tone)
            }
            for stop in stops where dial.range.contains(stop) {
                let px = Self.bead / 2 + CGFloat(dial.position(of: stop))
                let fade = clearance(px)
                guard fade > 0 else { continue }
                mark(px, from: mid - 11, to: mid - 2, width: 1.5, color: Theme.primary.opacity(fade))
                context.draw(Text(ZoomPlanner.label(stop))
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(Theme.primary.opacity(0.9 * fade)),
                             at: CGPoint(x: px, y: mid + 8))
            }
        }
    }
}

private struct ModePicker: View {
    @Binding var mode: CaptureMode

    var body: some View {
        HStack(spacing: 6) {
            ForEach(CaptureMode.allCases) { candidate in
                Button {
                    mode = candidate
                    UISelectionFeedbackGenerator().selectionChanged()
                } label: {
                    VStack(spacing: 5) {
                        Text(candidate.label)
                            .font(.system(size: 13, weight: .semibold))
                            .tracking(1.4)
                            .foregroundStyle(candidate == mode ? Theme.primary : Theme.tertiary)
                        Circle().fill(candidate == mode ? Theme.primary : .clear).frame(width: 4, height: 4)
                    }
                    .frame(minWidth: 72, minHeight: 44)
                }
                .accessibilityAddTraits(candidate == mode ? .isSelected : [])
                .accessibilityShowsLargeContentViewer { Text(candidate.label) }
            }
        }
        .padding(.horizontal, 6)
        .glass(Capsule())
        .gesture(DragGesture(minimumDistance: 30).onEnded { value in
            let all = CaptureMode.allCases
            guard let index = all.firstIndex(of: mode) else { return }
            if value.translation.width < 0, index < all.count - 1 { mode = all[index + 1] }
            if value.translation.width > 0, index > 0 { mode = all[index - 1] }
        })
    }
}

private struct RoundTool: View {
    let symbol: String
    let label: String
    let caption: String
    /// Pale when what it opens is on.
    var on = false
    /// What it does, for VoiceOver.
    var hint = ""
    /// The icon and caption turn with the phone; the glass behind them doesn't (animating a
    /// turn of Liquid Glass makes it balloon mid-turn).
    let orientation: DeviceOrientation
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 18, weight: .semibold))
                Text(caption).font(.system(size: 9, weight: .bold, design: .monospaced))
            }
            .foregroundStyle(on ? Theme.eye : Theme.primary)
            .upright(orientation)
            .frame(width: 60, height: 60)
            .modifier(RoundBacking(on: on))
        }
        .accessibilityLabel(label)
        .accessibilityHint(hint)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityShowsLargeContentViewer {
            Image(systemName: symbol)
            Text(label)
        }
    }
}

/// Glass; when on, ringed in the eye's pale (a filled pale disc beside the shutter would
/// compete with it).
private struct RoundBacking: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        content
            .glass(Circle(), interactive: true)
            .overlay { if on { Circle().strokeBorder(Theme.eye, lineWidth: 2) } }
    }
}

private struct LibraryButton: View {
    let latest: EvidenceItem?
    /// The photo just taken, before it is signed.
    var shot: UIImage?
    let pending: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if let shot {
                        Image(uiImage: shot).resizable().scaledToFill()
                            .transition(.scale(scale: 0.6).combined(with: .opacity))
                    } else {
                        Thumbnail(item: latest)
                    }
                }
                    .frame(width: 52, height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.rim, lineWidth: 1))
                    .overlay(SealMark(item: latest))
                if pending > 0 {
                    Text("\(pending)")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(Theme.onPale)
                        .padding(.horizontal, 5).frame(minWidth: 20, minHeight: 20)
                        .background(Theme.eye, in: Capsule())
                        .offset(x: 7, y: -7)
                }
            }
        }
        .accessibilityLabel(pending > 0 ? "Library, \(pending) signing" : "Library")
        .accessibilityValue(latest != nil && SealFeedback.shared.sealing?.id == latest?.id ? "Signed" : "")
    }
}

/// Black screen while recording, for low light or when the screen must not show.
/// Recording continues; a double tap brings the controls back.
private struct DiscreetCover: View {
    let since: Date?
    let onReveal: () -> Void

    var body: some View {
        Color.black
            .ignoresSafeArea()
            .overlay(alignment: .top) {
                HStack(spacing: 6) {
                    Circle().fill(Theme.live.opacity(0.5)).frame(width: 5, height: 5)
                    if let since {
                        TimelineView(.periodic(from: since, by: 1)) { context in
                            Text(CaptureScreen.clock(context.date.timeIntervalSince(since)))
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.18))
                        }
                    }
                }
                .padding(.top, 8)
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2, perform: onReveal)
            // One element: what the screen is, and that activating it shows the controls.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Screen dark, still recording")
            .accessibilityHint("Shows the controls")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, onReveal)
    }
}

#if DEBUG
/// The stand-in camera's view (debug builds, `-JackdawFakeCamera`): dusk over a few blocks.
private struct FakeScene: View {
    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)),
                         with: .linearGradient(Gradient(colors: [Color(red: 0.16, green: 0.2, blue: 0.3),
                                                                 Color(red: 0.86, green: 0.55, blue: 0.36)]),
                                               startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            let blocks: [(CGFloat, CGFloat, CGFloat)] = [(0.08, 0.55, 0.31), (0.35, 0.45, 0.54), (0.58, 0.61, 0.73), (0.77, 0.5, 0.94)]
            for (left, top, right) in blocks {
                let rect = CGRect(x: size.width * left, y: size.height * top, width: size.width * (right - left), height: size.height)
                context.fill(Path(rect), with: .color(Color(white: 0.06)))
                for row in stride(from: rect.minY + 18, to: size.height - 20, by: 30) {
                    for column in stride(from: rect.minX + 10, to: rect.maxX - 12, by: 18) {
                        context.fill(Path(CGRect(x: column, y: row, width: 8, height: 12)), with: .color(Color(red: 0.6, green: 0.5, blue: 0.3)))
                    }
                }
            }
        }
    }
}
#endif

// MARK: - Viewfinder aids

extension CaptureScreen {
    /// False colour is on and can be read: photo mode with the manual controls open, and
    /// not while the focus dial is (peaking is amber too, and owns the picture then).
    fileprivate var falseColourShown: Bool {
        aids.falseColour && showManual && mode == .photo && manualControl != .focus && !discreet
    }
}
