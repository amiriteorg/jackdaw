@preconcurrency import AVFoundation
import JackdawCore
import Observation
import UIKit

/// Drives the camera for photo and video evidence.
///
/// The pipeline is set up to keep as much of the original signal as the hardware allows:
/// one physical lens at a time rather than a virtual multi-camera that switches and fuses,
/// Bayer RAW (not ProRAW, which is computational) when available, no flash, no distortion
/// correction, no video stabilization (it crops and warps frames), and ProRes when the
/// device offers it.
@MainActor @Observable
final class CameraController {
    enum State: Equatable { case idle, unavailable(String), ready }

    /// A physical back camera.
    struct Lens: Identifiable, Equatable, Sendable {
        let id: String          // AVCaptureDevice.uniqueID
        let label: String       // ".5", "1", "3"
        let name: String        // "Ultra Wide", "Wide", "Telephoto"
    }

    private(set) var state: State = .idle
    private(set) var isRecording = false
    private(set) var recordingStarted: Date?
    private(set) var rawSupported = false
    private(set) var videoCodecLabel = ""
    private(set) var lenses: [Lens] = []
    private(set) var currentLensID: String?
    /// Focus and exposure are held at the point last long-pressed.
    private(set) var isLocked = false
    private(set) var exposureBias: Float = 0
    private(set) var biasRange: ClosedRange<Float> = -2...2
    /// Average input level while recording video, 0…1.
    private(set) var audioLevel: Float = 0

    nonisolated let session = AVCaptureSession()
    private let worker = CameraWorker()
    private var meterTask: Task<Void, Never>?

    func configure(forVideo: Bool, preferProRes: Bool) async {
        guard await Self.authorize(.video) else {
            state = .unavailable("Camera access is off. Turn it on in Settings › Jackdaw.")
            return
        }
        if forVideo { _ = await Self.authorize(.audio) }
        let result = await worker.configure(session: session, forVideo: forVideo, preferProRes: preferProRes, lensID: currentLensID)
        apply(result)
    }

    func selectLens(_ lens: Lens, forVideo: Bool, preferProRes: Bool) async {
        guard lens.id != currentLensID, !isRecording else { return }
        currentLensID = lens.id
        let result = await worker.configure(session: session, forVideo: forVideo, preferProRes: preferProRes, lensID: lens.id, force: true)
        apply(result)
    }

    private func apply(_ result: CameraWorker.ConfigureResult) {
        switch result {
        case .failure(let message):
            state = .unavailable(message)
        case .success(let info):
            rawSupported = info.rawSupported
            videoCodecLabel = info.codec
            lenses = info.lenses
            currentLensID = info.lensID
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

    func setExposureBias(_ bias: Float) {
        let clamped = min(max(bias, biasRange.lowerBound), biasRange.upperBound)
        exposureBias = clamped
        worker.setExposureBias(clamped)
    }

    /// Takes a photo. `completion` gets the unsigned file's format and a description of the
    /// capture settings, or an error.
    func capturePhoto(raw: Bool, to url: URL, completion: @escaping @MainActor @Sendable (Result<(MediaFormat, [String: String]), Error>) -> Void) {
        worker.capturePhoto(raw: raw, to: url) { result in
            Task { @MainActor in completion(result) }
        }
    }

    func startRecording(to url: URL, completion: @escaping @MainActor @Sendable (Result<(TimeInterval, [String: String]), Error>) -> Void) {
        isRecording = true
        recordingStarted = Date()
        startMetering()
        worker.startRecording(to: url) { [weak self] result in
            Task { @MainActor in
                self?.isRecording = false
                self?.recordingStarted = nil
                self?.meterTask?.cancel()
                self?.audioLevel = 0
                completion(result)
            }
        }
    }

    func stopRecording() {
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

/// Owns the capture outputs and does all session work on one serial queue.
private final class CameraWorker: NSObject, @unchecked Sendable {
    // @unchecked: every mutable property is touched only on `queue`.
    struct Info: Sendable {
        var rawSupported: Bool
        var codec: String
        var lenses: [CameraController.Lens]
        var lensID: String
        var biasRange: ClosedRange<Float>
    }
    enum ConfigureResult: Sendable { case success(Info), failure(String) }

    let queue = DispatchQueue(label: "org.amirite.jackdaw.camera")
    private let photoOutput = AVCapturePhotoOutput()
    private let movieOutput = AVCaptureMovieFileOutput()
    private var videoInput: AVCaptureDeviceInput?
    private var audioInput: AVCaptureDeviceInput?
    private var photoHandlers: [Int64: PhotoHandler] = [:]
    private var movieHandler: ((Result<(TimeInterval, [String: String]), Error>) -> Void)?
    private var movieSettings: [String: String] = [:]
    private var configuredForVideo: Bool?

    private static let physicalTypes: [AVCaptureDevice.DeviceType] = [.builtInUltraWideCamera, .builtInWideAngleCamera, .builtInTelephotoCamera]

    func configure(session: AVCaptureSession, forVideo: Bool, preferProRes: Bool, lensID: String?, force: Bool = false) async -> ConfigureResult {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: self.configureOnQueue(session: session, forVideo: forVideo, preferProRes: preferProRes, lensID: lensID, force: force))
            }
        }
    }

    private func availableLenses() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: Self.physicalTypes, mediaType: .video, position: .back).devices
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
            return CameraController.Lens(id: device.uniqueID, label: label, name: name)
        }
    }

    private func configureOnQueue(session: AVCaptureSession, forVideo: Bool, preferProRes: Bool, lensID: String?, force: Bool) -> ConfigureResult {
        let devices = availableLenses()
        if configuredForVideo == forVideo, !force, let current = videoInput?.device {
            if !session.isRunning { session.startRunning() }
            return .success(info(devices: devices, current: current))
        }
        guard let camera = devices.first(where: { $0.uniqueID == lensID })
                ?? devices.first(where: { $0.deviceType == .builtInWideAngleCamera }) else {
            return .failure("No camera on this device. The dictaphone still works.")
        }

        // Configure inside one begin/commit pair, and start running only after the commit:
        // startRunning() between beginConfiguration() and commitConfiguration() throws.
        session.beginConfiguration()
        let failure = applyConfiguration(session: session, camera: camera, forVideo: forVideo, preferProRes: preferProRes)
        session.commitConfiguration()
        if let failure { return .failure(failure) }

        resetFocus(camera)
        configuredForVideo = forVideo
        if !session.isRunning { session.startRunning() }
        return .success(info(devices: devices, current: camera))
    }

    /// Changes inputs and outputs. Call between beginConfiguration and commitConfiguration.
    /// Returns an error message, or nil on success.
    private func applyConfiguration(session: AVCaptureSession, camera: AVCaptureDevice, forVideo: Bool, preferProRes: Bool) -> String? {
        if videoInput?.device.uniqueID != camera.uniqueID {
            if let old = videoInput { session.removeInput(old); videoInput = nil }
            guard let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input) else {
                return "The camera could not be opened."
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
        return nil
    }

    private func info(devices: [AVCaptureDevice], current: AVCaptureDevice) -> Info {
        Info(rawSupported: rawFormat != nil, codec: codecLabel, lenses: lensInfo(devices), lensID: current.uniqueID,
             biasRange: current.minExposureTargetBias...current.maxExposureTargetBias)
    }

    // MARK: Focus and exposure

    private func resetFocus(_ device: AVCaptureDevice) {
        guard (try? device.lockForConfiguration()) != nil else { return }
        if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
        if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
        device.setExposureTargetBias(0)
        device.unlockForConfiguration()
    }

    func focus(at point: CGPoint, lock: Bool) {
        queue.async {
            guard let device = self.videoInput?.device, (try? device.lockForConfiguration()) != nil else { return }
            if device.isFocusPointOfInterestSupported { device.focusPointOfInterest = point }
            if device.isExposurePointOfInterestSupported { device.exposurePointOfInterest = point }
            // Lock by focusing once at the point and then holding (.autoFocus / .autoExpose
            // settle and stay); unlocked, keep tracking continuously from that point.
            let focus: AVCaptureDevice.FocusMode = lock ? .autoFocus : .continuousAutoFocus
            let exposure: AVCaptureDevice.ExposureMode = lock ? .autoExpose : .continuousAutoExposure
            if device.isFocusModeSupported(focus) { device.focusMode = focus }
            if device.isExposureModeSupported(exposure) { device.exposureMode = exposure }
            device.setExposureTargetBias(0)
            device.unlockForConfiguration()
        }
    }

    func setExposureBias(_ bias: Float) {
        queue.async {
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
        case .proRes422HQ: return "ProRes 422 HQ"
        case .proRes422: return "ProRes 422"
        case .hevc: return "HEVC"
        case .h264: return "H.264"
        default: return codec
        }
    }

    private func describe(_ device: AVCaptureDevice?) -> [String: String] {
        guard let device else { return [:] }
        var out: [String: String] = [
            "camera": "\(device.localizedName) (physical)",
            "exposure_duration_s": String(format: "%.5f", device.exposureDuration.seconds),
            "iso": String(format: "%.0f", device.iso),
            "lens_position": String(format: "%.3f", device.lensPosition),
            "focus_exposure": device.focusMode == .continuousAutoFocus ? "auto" : "locked at point"
        ]
        if device.exposureTargetBias != 0 { out["exposure_bias_ev"] = String(format: "%+.1f", device.exposureTargetBias) }
        return out
    }

    func capturePhoto(raw: Bool, to url: URL, completion: @escaping @Sendable (Result<(MediaFormat, [String: String]), Error>) -> Void) {
        queue.async {
            let settings: AVCapturePhotoSettings
            var described = self.describe(self.videoInput?.device)
            described["flash"] = "off"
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
            var described = self.describe(self.videoInput?.device)
            described["stabilization"] = "off"
            described["codec"] = self.codecLabel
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
