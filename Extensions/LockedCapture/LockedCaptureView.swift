import JackdawCore
import LockedCameraCapture
import SwiftUI
import UIKit

struct LockedCaptureView: View {
    let session: LockedCameraCaptureSession
    @State private var camera = CameraController()
    @State private var video = false
    @State private var count = 0
    @State private var flash = false
    @State private var error: String?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch camera.state {
            case .ready, .idle:
                CameraPreview(session: camera.session).ignoresSafeArea(edges: .horizontal)
            case .unavailable(let message):
                Text(message).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(40)
            }
            if flash { Color.white.opacity(0.6).ignoresSafeArea().allowsHitTesting(false) }
            VStack {
                HStack(spacing: 8) {
                    if let started = camera.recordingStarted {
                        TimelineView(.periodic(from: started, by: 1)) { context in
                            let s = Int(context.date.timeIntervalSince(started))
                            Text(String(format: "● %02d:%02d", s / 60, s % 60))
                                .font(.system(size: 15, weight: .semibold, design: .monospaced)).foregroundStyle(.red)
                        }
                    } else {
                        // What the camera in use will capture: the multi-lens camera has no RAW.
                        Text(video ? "VIDEO · STAB OFF" : (camera.rawAvailable ? "RAW" : "JPEG"))
                        Text("SIGNED AT UNLOCK")
                    }
                    Spacer()
                    if count > 0 { Text("\(count) SAVED") }
                }
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.8))
                .padding(.horizontal, 16).padding(.top, 8)
                Spacer()
                if let error { Text(error).font(.caption).foregroundStyle(.yellow).padding(.horizontal) }
                HStack {
                    Button(video ? "PHOTO" : "VIDEO") { video.toggle() }
                        .font(.system(size: 13, weight: .semibold)).tint(.white)
                        .opacity(camera.isRecording ? 0 : 1)
                        .frame(width: 80)
                    Spacer()
                    Button(action: shutter) {
                        ZStack {
                            Circle().stroke(.white, lineWidth: 4).frame(width: 78, height: 78)
                            if camera.isRecording {
                                RoundedRectangle(cornerRadius: 6).fill(.red).frame(width: 30, height: 30)
                            } else {
                                Circle().fill(video ? Color.red : .white).frame(width: 64, height: 64)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(camera.isRecording ? "Stop" : video ? "Record" : "Take photo")
                    Spacer()
                    Color.clear.frame(width: 80, height: 1)
                }
                .padding(.horizontal, 20).padding(.bottom, 30)
            }
        }
        .task(id: video) { await camera.configure(forVideo: video, video: .proRes) }
    }

    private func shutter() {
        error = nil
        let capturedAt = Date()
        let folder = session.sessionContentURL
        if video {
            if camera.isRecording { camera.stopRecording(); return }
            let name = "video-\(UUID().uuidString).mov"
            let url = folder.appendingPathComponent(name)
            UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
            camera.startRecording(to: url) { result in
                switch result {
                case .success(let (duration, settings)):
                    save(kind: .video, format: .quickTime, url: url, at: capturedAt, duration: duration, settings: settings)
                case .failure(let failure):
                    // Keep what was written, with a note, rather than leave it unrecorded.
                    let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    if size > 0 {
                        save(kind: .video, format: .quickTime, url: url, at: capturedAt, duration: nil,
                             settings: ["ended": "recording stopped early: \(failure.localizedDescription)"])
                    }
                    error = failure.localizedDescription
                }
            }
        } else {
            let raw = camera.rawAvailable
            let url = folder.appendingPathComponent("photo-\(UUID().uuidString).\(raw ? "dng" : "jpg")")
            UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
            withAnimation(.easeOut(duration: 0.08)) { flash = true }
            Task { try? await Task.sleep(for: .milliseconds(90)); withAnimation { flash = false } }
            camera.capturePhoto(raw: raw, to: url) { result in
                switch result {
                case .success(let (file, format, settings)):
                    save(kind: .photo, format: format, url: file, at: capturedAt, duration: nil, settings: settings)
                case .failure(let failure):
                    error = failure.localizedDescription
                }
            }
        }
    }

    private func save(kind: EvidenceItem.Kind, format: MediaFormat, url: URL, at date: Date, duration: TimeInterval?, settings: [String: String]) {
        do {
            let record = LockedCaptureRecord(
                kind: kind, format: format, fileName: url.lastPathComponent, capturedAt: date,
                sha256AtCapture: try Hashing.sha256Hex(ofFileAt: url), duration: duration,
                deviceModel: DeviceInfo.modelIdentifier,
                systemVersion: "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)",
                appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0",
                captureSettings: settings
            )
            try record.write(to: session.sessionContentURL)
            count += 1
        } catch {
            self.error = "Not saved: \(error.localizedDescription)"
        }
    }
}
