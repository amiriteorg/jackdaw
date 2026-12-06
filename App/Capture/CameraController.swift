@preconcurrency import AVFoundation
import MoriartyKit
import Observation
import UIKit

/// Drives the camera for photo and video evidence.
///
/// The pipeline is set up to keep as much of the original signal as the hardware allows:
/// the physical wide camera rather than a virtual multi-camera, Bayer RAW (not ProRAW,
/// which is computational) when available, no flash, no distortion correction, no video
/// stabilization (it crops and warps frames), and ProRes when the device offers it.
@MainActor @Observable
final class CameraController {
    enum State: Equatable { case idle, unavailable(String), ready }

    private(set) var state: State = .idle
    private(set) var isRecording = false
    private(set) var recordingStarted: Date?
    private(set) var rawSupported = false
    private(set) var videoCodecLabel = ""

    nonisolated let session = AVCaptureSession()
    private let worker = CameraWorker()

    func configure(forVideo: Bool, preferProRes: Bool) async {
        guard await Self.authorize(.video) else {
            state = .unavailable("Camera access is off. Turn it on in Settings › Moriarty.")
            return
        }
        if forVideo { _ = await Self.authorize(.audio) }
        let session = session
        let result = await worker.configure(session: session, forVideo: forVideo, preferProRes: preferProRes)
        switch result {
        case .failure(let message):
            state = .unavailable(message)
        case .success(let info):
            rawSupported = info.rawSupported
            videoCodecLabel = info.codec
            state = .ready
        }
    }

    func stop() {
        let session = session
        worker.queue.async { if session.isRunning { session.stopRunning() } }
    }

    /// Takes a photo. `completion` gets the unsigned file, its format and a description
    /// of the capture settings, or an error.
    func capturePhoto(raw: Bool, to url: URL, completion: @escaping @MainActor @Sendable (Result<(MediaFormat, [String: String]), Error>) -> Void) {
        worker.capturePhoto(raw: raw, to: url) { result in
            Task { @MainActor in completion(result) }
        }
    }

    func startRecording(to url: URL, completion: @escaping @MainActor @Sendable (Result<(TimeInterval, [String: String]), Error>) -> Void) {
        isRecording = true
        recordingStarted = Date()
        worker.startRecording(to: url) { [weak self] result in
            Task { @MainActor in
                self?.isRecording = false
                self?.recordingStarted = nil
                completion(result)
            }
        }
    }

    func stopRecording() {
        worker.stopRecording()
    }

    static func authorize(_ media: AVMediaType) async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: media) {
        case .authorized: true
        case .notDetermined: await AVCaptureDevice.requestAccess(for: media)
        default: false
        }
    }
}

/// Owns the capture outputs and does all session work on one serial queue.
private final class CameraWorker: NSObject, @unchecked Sendable {
    // @unchecked: every mutable property is touched only on `queue`.
    struct Info: Sendable { var rawSupported: Bool; var codec: String }
    enum ConfigureResult: Sendable { case success(Info), failure(String) }

    let queue = DispatchQueue(label: "com.amiriteorg.moriarty.camera")
    private let photoOutput = AVCapturePhotoOutput()
    private let movieOutput = AVCaptureMovieFileOutput()
    private var videoInput: AVCaptureDeviceInput?
    private var audioInput: AVCaptureDeviceInput?
    private var photoHandlers: [Int64: PhotoHandler] = [:]
    private var movieHandler: ((Result<(TimeInterval, [String: String]), Error>) -> Void)?
    private var movieSettings: [String: String] = [:]
    private var configuredForVideo: Bool?

    func configure(session: AVCaptureSession, forVideo: Bool, preferProRes: Bool) async -> ConfigureResult {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: self.configureOnQueue(session: session, forVideo: forVideo, preferProRes: preferProRes))
            }
        }
    }

    private func configureOnQueue(session: AVCaptureSession, forVideo: Bool, preferProRes: Bool) -> ConfigureResult {
        if configuredForVideo == forVideo {
            if !session.isRunning { session.startRunning() }
            return .success(Info(rawSupported: rawFormat != nil, codec: codecLabel))
        }
        guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
            return .failure("No camera on this device. The dictaphone still works.")
        }

        session.beginConfiguration()
        defer { session.commitConfiguration() }

        if videoInput == nil {
            guard let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input) else {
                return .failure("The camera could not be opened.")
            }
            session.addInput(input)
            videoInput = input
        }

        if forVideo {
            session.sessionPreset = session.canSetSessionPreset(.hd4K3840x2160) ? .hd4K3840x2160 : .high
            if session.outputs.contains(photoOutput) { session.removeOutput(photoOutput) }
            if !session.outputs.contains(movieOutput), session.canAddOutput(movieOutput) { session.addOutput(movieOutput) }
            if audioInput == nil, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
               let mic = AVCaptureDevice.default(for: .audio),
               let input = try? AVCaptureDeviceInput(device: mic), session.canAddInput(input) {
                session.addInput(input)
                audioInput = input
            }
            if let connection = movieOutput.connection(with: .video) {
                if connection.isVideoStabilizationSupported { connection.preferredVideoStabilizationMode = .off }
                let available = movieOutput.availableVideoCodecTypes
                let codec: AVVideoCodecType? = preferProRes && available.contains(.proRes422HQ) ? .proRes422HQ
                    : preferProRes && available.contains(.proRes422) ? .proRes422
                    : available.contains(.hevc) ? .hevc : nil
                if let codec { movieOutput.setOutputSettings([AVVideoCodecKey: codec], for: connection) }
            }
        } else {
            session.sessionPreset = .photo
            if session.outputs.contains(movieOutput) { session.removeOutput(movieOutput) }
            if let audioInput { session.removeInput(audioInput); self.audioInput = nil }
            if !session.outputs.contains(photoOutput), session.canAddOutput(photoOutput) { session.addOutput(photoOutput) }
            photoOutput.maxPhotoQualityPrioritization = .quality
            if photoOutput.isAutoDeferredPhotoDeliverySupported { photoOutput.isAutoDeferredPhotoDeliveryEnabled = false }
        }
        configuredForVideo = forVideo
        if !session.isRunning { session.startRunning() }
        return .success(Info(rawSupported: rawFormat != nil, codec: codecLabel))
    }

    /// Bayer RAW only: Apple ProRAW is excluded because it is the output of the
    /// computational pipeline, not the sensor.
    private var rawFormat: OSType? {
        photoOutput.availableRawPhotoPixelFormatTypes.first { !AVCapturePhotoOutput.isAppleProRAWPixelFormat($0) }
    }

    private var codecLabel: String {
        guard let connection = movieOutput.connection(with: .video),
              let codec = movieOutput.outputSettings(for: connection)[AVVideoCodecKey] as? String else { return "" }
        switch AVVideoCodecType(rawValue: codec) {
        case .proRes422HQ: return "ProRes 422 HQ"
        case .proRes422: return "ProRes 422"
        case .hevc: return "HEVC"
        case .h264: return "H.264"
        default: return codec
        }
    }

    func capturePhoto(raw: Bool, to url: URL, completion: @escaping @Sendable (Result<(MediaFormat, [String: String]), Error>) -> Void) {
        queue.async {
            let settings: AVCapturePhotoSettings
            var described: [String: String] = ["camera": "back wide (physical)", "flash": "off"]
            let format: MediaFormat
            if raw, let rawType = self.rawFormat {
                settings = AVCapturePhotoSettings(rawPixelFormatType: rawType)
                described["pipeline"] = "Bayer RAW sensor data, no computational processing"
                format = .dng
            } else {
                settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
                // .speed skips multi-frame fusion (Deep Fusion, Smart HDR), so the
                // image is closer to a single exposure.
                settings.photoQualityPrioritization = .speed
                described["pipeline"] = "single-exposure JPEG, multi-frame fusion off"
                format = .jpeg
            }
            settings.flashMode = .off
            if self.photoOutput.isContentAwareDistortionCorrectionSupported {
                settings.isAutoContentAwareDistortionCorrectionEnabled = false
                described["distortion_correction"] = "off"
            }
            if let device = self.videoInput?.device {
                described["exposure_duration_s"] = String(format: "%.5f", device.exposureDuration.seconds)
                described["iso"] = String(format: "%.0f", device.iso)
                described["lens_position"] = String(format: "%.3f", device.lensPosition)
            }
            let handler = PhotoHandler(url: url, format: format, settings: described) { id, result in
                self.queue.async { self.photoHandlers[id] = nil }
                completion(result)
            }
            self.photoHandlers[settings.uniqueID] = handler
            self.photoOutput.capturePhoto(with: settings, delegate: handler)
        }
    }

    func startRecording(to url: URL, completion: @escaping @Sendable (Result<(TimeInterval, [String: String]), Error>) -> Void) {
        queue.async {
            self.movieHandler = completion
            var described: [String: String] = [
                "camera": "back wide (physical)",
                "stabilization": "off",
                "codec": self.codecLabel
            ]
            if let format = self.videoInput?.device.activeFormat {
                let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
                described["resolution"] = "\(dims.width)x\(dims.height)"
            }
            self.movieSettings = described
            self.movieOutput.startRecording(to: url, recordingDelegate: self)
        }
    }

    func stopRecording() {
        queue.async { if self.movieOutput.isRecording { self.movieOutput.stopRecording() } }
    }
}

extension CameraWorker: AVCaptureFileOutputRecordingDelegate {
    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo url: URL, from connections: [AVCaptureConnection], error: Error?) {
        let duration = output.recordedDuration.seconds
        queue.async {
            let handler = self.movieHandler
            self.movieHandler = nil
            // A recording stopped by an interruption still finishes successfully.
            let finished = (error as NSError?)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool
            if let error, finished != true {
                handler?(.failure(error))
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
    let completion: @Sendable (Int64, Result<(MediaFormat, [String: String]), Error>) -> Void
    private var result: Result<(MediaFormat, [String: String]), Error>?

    init(url: URL, format: MediaFormat, settings: [String: String],
         completion: @escaping @Sendable (Int64, Result<(MediaFormat, [String: String]), Error>) -> Void) {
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
            result = .success((format, settings))
        } catch {
            result = .failure(error)
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        completion(resolvedSettings.uniqueID, result ?? .failure(error ?? CocoaError(.fileWriteUnknown)))
    }
}
