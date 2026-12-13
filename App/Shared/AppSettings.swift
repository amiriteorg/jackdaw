import Foundation
import JackdawKit
import Observation

/// User preferences. Defaults favour raw data and the journalist's safety: location is
/// off until turned on, and the signing certificate names no one.
@MainActor @Observable
final class AppSettings {
    enum PhotoFormat: String, CaseIterable, Identifiable {
        case raw, jpeg
        var id: String { rawValue }
        var label: String { self == .raw ? "RAW (DNG)" : "JPEG" }
    }

    private let defaults: UserDefaults
    /// Settings that can identify the journalist (the certificate's name, organization and
    /// country, and a timestamp server of their choosing) are kept in this file in Jackdaw's
    /// Application Support folder, which is excluded from backup. UserDefaults would put them
    /// in iCloud and computer backups.
    private let identifyingFile: URL
    private var identifying: [String: String]
    static let identifyingKeys = ["timestampURL", "signerName", "signerOrganization", "signerCountry", "captureFolder"]

    var photoFormat: PhotoFormat { didSet { defaults.set(photoFormat.rawValue, forKey: "photoFormat") } }
    var videoFormat: VideoFormat { didSet { defaults.set(videoFormat.rawValue, forKey: "videoFormat") } }
    var showGrid: Bool { didSet { defaults.set(showGrid, forKey: "showGrid") } }
    /// Clear the library and signing key after AppLock.maxFailedAttempts wrong PINs in a row.
    var clearAfterFailedPINs: Bool { didSet { defaults.set(clearAfterFailedPINs, forKey: "clearAfterFailedPINs") } }
    /// Record ProRes 422 in Apple Log (flat, for grading). ProRes RAW is always log.
    var appleLog: Bool { didSet { defaults.set(appleLog, forKey: "appleLog") } }
    /// Video frames per second: 24 (film), 25 (PAL regions) or 30.
    var videoFrameRate: Int { didSet { defaults.set(videoFrameRate, forKey: "videoFrameRate") } }
    static let frameRates = [24, 25, 30]
    /// Show an active recording in the Dynamic Island and on the Lock Screen.
    var liveActivity: Bool { didSet { defaults.set(liveActivity, forKey: "liveActivity") } }
    /// A thin red edge round the screen while recording. Off: the red clock and the red stop
    /// square already say it is recording.
    var recordingEdge: Bool { didSet { defaults.set(recordingEdge, forKey: "recordingEdge") } }
    /// The volume buttons work as the shutter (also with gloves, and when the screen is dark).
    var volumeShutter: Bool { didSet { defaults.set(volumeShutter, forKey: "volumeShutter") } }
    /// Keep the last 10 seconds in memory while the dictaphone is open, and start recordings
    /// with them. The microphone runs meanwhile, so it is off until turned on.
    var preRoll: Bool { didSet { defaults.set(preRoll, forKey: "preRoll") } }
    /// Dictaphone: a transcript while recording, made on the device. Off until turned on.
    var liveTranscript: Bool { didSet { defaults.set(liveTranscript, forKey: DictaphoneOptions.liveTranscriptKey) } }
    /// Dictaphone: two channels where the built-in microphones can. Mono until turned on.
    var stereoAudio: Bool { didSet { defaults.set(stereoAudio, forKey: DictaphoneOptions.stereoKey) } }
    var recordLocation: Bool { didSet { defaults.set(recordLocation, forKey: "recordLocation") } }
    /// Record barometric pressure, compass heading and 6-axis device tilt in an RFC 8785
    /// canonical sensor sidecar signed into each capture. Off until turned on.
    var recordSensors: Bool { didSet { defaults.set(recordSensors, forKey: "recordSensors") } }
    var useTimestamp: Bool { didSet { defaults.set(useTimestamp, forKey: "useTimestamp") } }
    var timestampURL: String { didSet { storeIdentifying(timestampURL, "timestampURL") } }
    var signerName: String { didSet { storeIdentifying(signerName, "signerName") } }
    var signerOrganization: String { didSet { storeIdentifying(signerOrganization, "signerOrganization") } }
    var signerCountry: String { didSet { storeIdentifying(signerCountry, "signerCountry") } }
    /// The library folder new captures are filed under; empty for none. Folder names can be
    /// telling, so this is kept with the identifying settings, out of backups.
    var captureFolder: String { didSet { storeIdentifying(captureFolder, "captureFolder") } }
    /// A brief white flash on the screen when a photo is taken. Off for discretion: it
    /// lights the face of whoever holds the phone.
    var screenFlash: Bool { didSet { defaults.set(screenFlash, forKey: "screenFlash") } }
    /// What marks a capture being signed: a soft tone and a haptic, the haptic alone, or
    /// neither. The library thumbnail shows the seal in every case, except in discreet mode.
    var sealFeedback: SealCue.Mode { didSet { defaults.set(sealFeedback.rawValue, forKey: "sealFeedback") } }

    static let defaultTimestampURL = TimestampServer.defaultURL

    static var defaultIdentifyingFile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Jackdaw", isDirectory: true)
            .appendingPathComponent("settings.json")
    }

    init(defaults: UserDefaults = .standard, identifyingFile: URL = AppSettings.defaultIdentifyingFile) {
        self.defaults = defaults
        self.identifyingFile = identifyingFile
        let anon = SigningIdentity.SubjectInfo.anonymous
        let fileExists = FileManager.default.fileExists(atPath: identifyingFile.path)
        let stored = (try? Data(contentsOf: identifyingFile)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) }
        var identifying = stored ?? [:]
        // Earlier versions kept these in UserDefaults: move them over, then out of there.
        // Not while an existing file can't be read, which would overwrite it.
        if stored != nil || !fileExists {
            let legacy = Self.identifyingKeys.filter { identifying[$0] == nil && defaults.string(forKey: $0) != nil }
            for key in legacy { identifying[key] = defaults.string(forKey: key) }
            if legacy.isEmpty || Self.write(identifying, to: identifyingFile) {
                for key in Self.identifyingKeys { defaults.removeObject(forKey: key) }
            }
        }
        self.identifying = identifying
        photoFormat = PhotoFormat(rawValue: defaults.string(forKey: "photoFormat") ?? "") ?? .raw
        // Earlier builds stored a ProRes on/off switch.
        let legacyProRes = defaults.object(forKey: "preferProRes") as? Bool ?? true
        videoFormat = VideoFormat(rawValue: defaults.string(forKey: "videoFormat") ?? "") ?? (legacyProRes ? .proRes : .hevc)
        showGrid = defaults.object(forKey: "showGrid") as? Bool ?? false
        clearAfterFailedPINs = defaults.object(forKey: "clearAfterFailedPINs") as? Bool ?? false
        appleLog = defaults.object(forKey: "appleLog") as? Bool ?? false
        videoFrameRate = (defaults.object(forKey: "videoFrameRate") as? Int).flatMap { Self.frameRates.contains($0) ? $0 : nil } ?? 30
        liveActivity = defaults.object(forKey: "liveActivity") as? Bool ?? true
        recordingEdge = defaults.bool(forKey: "recordingEdge")
        volumeShutter = defaults.object(forKey: "volumeShutter") as? Bool ?? true
        recordLocation = defaults.object(forKey: "recordLocation") as? Bool ?? false
        recordSensors = defaults.object(forKey: "recordSensors") as? Bool ?? false
        preRoll = defaults.object(forKey: "preRoll") as? Bool ?? false
        liveTranscript = defaults.object(forKey: DictaphoneOptions.liveTranscriptKey) as? Bool ?? false
        stereoAudio = defaults.object(forKey: DictaphoneOptions.stereoKey) as? Bool ?? false
        useTimestamp = defaults.object(forKey: "useTimestamp") as? Bool ?? true
        // Earlier versions defaulted to a plain-HTTP server; move anyone still on it.
        let storedServer = identifying["timestampURL"]
        let server = TimestampServer.migrated(storedServer)
        timestampURL = server
        signerName = identifying["signerName"] ?? anon.commonName
        signerOrganization = identifying["signerOrganization"] ?? anon.organization
        signerCountry = identifying["signerCountry"] ?? anon.country
        captureFolder = identifying["captureFolder"] ?? ""
        screenFlash = defaults.object(forKey: "screenFlash") as? Bool ?? true
        sealFeedback = SealCue.Mode(rawValue: defaults.string(forKey: "sealFeedback") ?? "") ?? .soundAndHaptic
        if let storedServer, storedServer != server { storeIdentifying(server, "timestampURL") }
    }

    /// Back to the defaults for everything that can identify the journalist: the
    /// certificate's name, organization and country, the timestamp server, and the folder
    /// new captures go into.
    func resetIdentifying() {
        let anon = SigningIdentity.SubjectInfo.anonymous
        signerName = anon.commonName
        signerOrganization = anon.organization
        signerCountry = anon.country
        timestampURL = Self.defaultTimestampURL
        captureFolder = ""
        identifying = [:]
        try? FileManager.default.removeItem(at: identifyingFile)
    }

    private func storeIdentifying(_ value: String, _ key: String) {
        identifying[key] = value
        _ = Self.write(identifying, to: identifyingFile)
    }

    /// Writes atomically and marks the file itself excluded from backup too.
    private static func write(_ values: [String: String], to file: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(values).write(to: file, options: .atomic)
            var url = file
            var resource = URLResourceValues()
            resource.isExcludedFromBackup = true
            try? url.setResourceValues(resource)
            return true
        } catch {
            return false
        }
    }

    var subject: SigningIdentity.SubjectInfo {
        SigningIdentity.SubjectInfo(
            commonName: signerName.trimmingCharacters(in: .whitespaces).isEmpty ? "Jackdaw Field Device" : signerName,
            organization: signerOrganization.trimmingCharacters(in: .whitespaces).isEmpty ? "Jackdaw" : signerOrganization,
            country: String(signerCountry.uppercased().prefix(2))
        )
    }

    var timestampAuthority: URL? {
        guard useTimestamp else { return nil }
        return TimestampServer.url(timestampURL)
    }
}
