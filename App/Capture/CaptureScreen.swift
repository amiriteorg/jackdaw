import MoriartyKit
import SwiftUI

/// The whole capture surface: one screen, one shutter, three modes. The app opens here.
struct CaptureScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(CaptureRouter.self) private var router
    @Environment(\.scenePhase) private var scenePhase

    @State private var camera = CameraController()
    @State private var recorder = AudioRecorder()
    @State private var location = LocationProvider()
    @State private var showLibrary = false
    @State private var showSettings = false
    @State private var pinFor: Gate?

    enum Gate: String, Identifiable { case library, settings; var id: String { rawValue } }
    @State private var flash = false
    @State private var error: String?

    private var mode: CaptureMode { router.mode }
    private var busy: Bool { camera.isRecording || recorder.isRecording }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            viewfinder
            if flash { Color.white.opacity(0.6).ignoresSafeArea().allowsHitTesting(false) }
            VStack(spacing: 0) {
                StatusBar(mode: mode, camera: camera, recorder: recorder, onSettings: { open(.settings) })
                Spacer()
                controls
            }
        }
        .sheet(isPresented: $showLibrary) { LibraryView() }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .sheet(item: $pinFor) { gate in
            PINPad(title: "Enter PIN") { pin in
                switch await model.appLock.check(pin) {
                case .wrong:
                    return false
                case .duress:
                    await model.panicWipe()
                    fallthrough
                case .unlocked:
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(350))
                        if gate == .library { showLibrary = true } else { showSettings = true }
                    }
                    return true
                }
            }
        }
        .sheet(item: Binding(get: { router.verifyURL }, set: { router.verifyURL = $0 })) { url in
            VerifyFileView(url: url)
        }
        .alert("Capture failed", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(error ?? "") }
        .task(id: mode) { await configureForMode() }
        .onChange(of: model.settings.recordLocation, initial: true) { _, on in location.setEnabled(on) }
        .onChange(of: model.settings.preferProRes) { _, _ in Task { await configureForMode() } }
        .onChange(of: router.startRequested) { _, requested in
            if requested, router.mode == .audio, !recorder.isRecording {
                router.startRequested = false
                startAudio()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            // Keep the dictaphone running in the background; release the camera.
            if phase == .background {
                model.appLock.relock()
                showLibrary = false
                showSettings = false
                if !recorder.isRecording { camera.stop() }
            }
            if phase == .active { Task { await configureForMode(); await model.processInbox() } }
        }
    }

    // MARK: - Viewfinder

    @ViewBuilder private var viewfinder: some View {
        switch mode {
        case .photo, .video:
            switch camera.state {
            case .ready, .idle:
                CameraPreview(session: camera.session).ignoresSafeArea(edges: .horizontal)
            case .unavailable(let message):
                Text(message).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(40)
            }
        case .audio:
            AudioMeterView(recorder: recorder)
        }
    }

    // MARK: - Controls

    private var controls: some View {
        VStack(spacing: 18) {
            if !busy {
                ModePicker(mode: Binding(get: { router.mode }, set: { router.mode = $0 }))
            }
            HStack {
                LibraryButton(latest: model.appLock.needsPIN ? nil : model.items.first, pending: model.pendingCount) { open(.library) }
                    .opacity(busy ? 0 : 1)
                Spacer()
                ShutterButton(mode: mode, recording: busy, action: shutter)
                Spacer()
                Color.clear.frame(width: 52, height: 52)
            }
            .padding(.horizontal, 28)
        }
        .padding(.bottom, 24)
        .padding(.top, 16)
        .background(.black.opacity(0.55))
    }

    private func open(_ gate: Gate) {
        if model.appLock.needsPIN {
            pinFor = gate
        } else if gate == .library {
            showLibrary = true
        } else {
            showSettings = true
        }
    }

    private func configureForMode() async {
        switch mode {
        case .photo: await camera.configure(forVideo: false, preferProRes: model.settings.preferProRes)
        case .video: await camera.configure(forVideo: true, preferProRes: model.settings.preferProRes)
        case .audio: camera.stop()
        }
    }

    private func shutter() {
        switch mode {
        case .photo: takePhoto()
        case .video: camera.isRecording ? camera.stopRecording() : startVideo()
        case .audio: recorder.isRecording ? recorder.stop() : startAudio()
        }
    }

    private func takePhoto() {
        let capturedAt = Date()
        let fix = model.settings.recordLocation ? location.current : nil
        let raw = model.settings.photoFormat == .raw
        let url = model.newScratchURL(extension: raw && camera.rawSupported ? "dng" : "jpg")
        UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
        withAnimation(.easeOut(duration: 0.08)) { flash = true }
        Task { try? await Task.sleep(for: .milliseconds(90)); withAnimation { flash = false } }

        camera.capturePhoto(raw: raw, to: url) { result in
            switch result {
            case .success(let (format, settings)):
                model.submit(file: url, kind: .photo, format: format,
                             context: model.captureContext(at: capturedAt, location: fix, settings: settings))
            case .failure(let failure):
                error = failure.localizedDescription
            }
        }
    }

    private func startVideo() {
        let capturedAt = Date()
        let fix = model.settings.recordLocation ? location.current : nil
        let url = model.newScratchURL(extension: "mov")
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        camera.startRecording(to: url) { result in
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            switch result {
            case .success(let (duration, settings)):
                model.submit(file: url, kind: .video, format: .quickTime,
                             context: model.captureContext(at: capturedAt, location: fix, duration: duration, settings: settings))
            case .failure(let failure):
                error = failure.localizedDescription
            }
        }
    }

    private func startAudio() {
        let capturedAt = Date()
        let fix = model.settings.recordLocation ? location.current : nil
        let url = model.newScratchURL(extension: "wav")
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        Task {
            await recorder.start(to: url) { result in
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                switch result {
                case .success(let (file, duration, settings)):
                    model.submit(file: file, kind: .audio, format: .wav,
                                 context: model.captureContext(at: capturedAt, location: fix, duration: duration, settings: settings))
                case .failure(let failure):
                    error = failure.localizedDescription
                }
            }
        }
    }
}

// MARK: - Pieces

private struct StatusBar: View {
    @Environment(AppModel.self) private var model
    let mode: CaptureMode
    let camera: CameraController
    let recorder: AudioRecorder
    let onSettings: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            if let started = camera.recordingStarted ?? recorder.startedAt {
                RecordingClock(since: started)
            } else {
                chips
            }
            Spacer()
            if !(camera.isRecording || recorder.isRecording) {
                Button(action: onSettings) {
                    Image(systemName: "gearshape").font(.system(size: 18, weight: .medium))
                        .frame(width: 44, height: 44)
                }
                .tint(.white)
                .accessibilityLabel("Settings")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
    }

    @ViewBuilder private var chips: some View {
        switch mode {
        case .photo:
            Chip(text: model.settings.photoFormat == .raw && camera.rawSupported ? "RAW" : "JPEG")
        case .video:
            if !camera.videoCodecLabel.isEmpty { Chip(text: camera.videoCodecLabel) }
            Chip(text: "STAB OFF")
        case .audio:
            Chip(text: "PCM 24/48")
        }
        Chip(text: model.settings.recordLocation ? "GPS" : "NO GPS", dim: !model.settings.recordLocation)
        if let identity = model.identity {
            Chip(text: identity.isHardwareBacked ? "C2PA · SE" : "C2PA", dim: false)
        } else if model.identityError != nil {
            Chip(text: "UNSIGNED", warning: true)
        }
    }
}

private struct Chip: View {
    let text: String
    var dim = false
    var warning = false

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold, design: .monospaced))
            .padding(.horizontal, 7).padding(.vertical, 4)
            .foregroundStyle(warning ? .black : dim ? .white.opacity(0.45) : .white)
            .background(warning ? Color.yellow : Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
    }
}

private struct RecordingClock: View {
    let since: Date
    var body: some View {
        TimelineView(.periodic(from: since, by: 1)) { context in
            let seconds = Int(context.date.timeIntervalSince(since))
            HStack(spacing: 6) {
                Circle().fill(.red).frame(width: 8, height: 8)
                Text(String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60))
                    .font(.system(size: 15, weight: .semibold, design: .monospaced))
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(.red.opacity(0.25), in: Capsule())
        }
    }
}

private struct ModePicker: View {
    @Binding var mode: CaptureMode

    var body: some View {
        HStack(spacing: 28) {
            ForEach(CaptureMode.allCases) { candidate in
                Button {
                    mode = candidate
                    UISelectionFeedbackGenerator().selectionChanged()
                } label: {
                    Text(candidate.label)
                        .font(.system(size: 13, weight: .semibold))
                        .tracking(1.2)
                        .foregroundStyle(candidate == mode ? Color.accentColor : .white.opacity(0.7))
                }
            }
        }
        .gesture(DragGesture(minimumDistance: 30).onEnded { value in
            let all = CaptureMode.allCases
            guard let index = all.firstIndex(of: mode) else { return }
            if value.translation.width < 0, index < all.count - 1 { mode = all[index + 1] }
            if value.translation.width > 0, index > 0 { mode = all[index - 1] }
        })
    }
}

private struct ShutterButton: View {
    let mode: CaptureMode
    let recording: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().stroke(.white, lineWidth: 4).frame(width: 78, height: 78)
                if recording {
                    RoundedRectangle(cornerRadius: 6).fill(.red).frame(width: 30, height: 30)
                } else {
                    Circle().fill(mode == .photo ? Color.white : Color.red).frame(width: 64, height: 64)
                }
            }
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(recording ? "Stop" : mode == .photo ? "Take photo" : "Record")
    }
}

private struct LibraryButton: View {
    let latest: EvidenceItem?
    let pending: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .topTrailing) {
                RoundedRectangle(cornerRadius: 8)
                    .fill(.white.opacity(0.12))
                    .frame(width: 52, height: 52)
                    .overlay {
                        Image(systemName: latest.map(Self.symbol) ?? "tray")
                            .font(.system(size: 20))
                            .foregroundStyle(.white)
                    }
                if pending > 0 {
                    Text("\(pending)")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .padding(4).frame(minWidth: 20)
                        .background(Color.accentColor, in: Capsule())
                        .offset(x: 6, y: -6)
                }
            }
        }
        .accessibilityLabel(pending > 0 ? "Evidence, \(pending) signing" : "Evidence")
    }

    static func symbol(_ item: EvidenceItem) -> String {
        switch item.kind {
        case .photo: "photo"
        case .video: "video"
        case .audio: "waveform"
        }
    }
}

private struct AudioMeterView: View {
    let recorder: AudioRecorder

    var body: some View {
        VStack(spacing: 24) {
            Spacer()
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.1))
                    Capsule().fill(recorder.level > 0.9 ? Color.red : Color.accentColor)
                        .frame(width: proxy.size.width * CGFloat(recorder.level))
                        .animation(.linear(duration: 0.05), value: recorder.level)
                }
            }
            .frame(height: 10)
            .padding(.horizontal, 40)
            Text(recorder.isRecording ? (recorder.inputName.isEmpty ? "Recording" : recorder.inputName) : "Uncompressed WAV · no gain control · keeps recording when locked")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
            Spacer()
        }
    }
}
