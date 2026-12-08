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

    var photoFormat: PhotoFormat { didSet { defaults.set(photoFormat.rawValue, forKey: "photoFormat") } }
    var videoFormat: VideoFormat { didSet { defaults.set(videoFormat.rawValue, forKey: "videoFormat") } }
    var showGrid: Bool { didSet { defaults.set(showGrid, forKey: "showGrid") } }
    /// Clear the library and signing key after AppLock.maxFailedAttempts wrong PINs in a row.
    var clearAfterFailedPINs: Bool { didSet { defaults.set(clearAfterFailedPINs, forKey: "clearAfterFailedPINs") } }
    /// Record ProRes 422 in Apple Log (flat, for grading). ProRes RAW is always log.
    var appleLog: Bool { didSet { defaults.set(appleLog, forKey: "appleLog") } }
    /// Show an active recording in the Dynamic Island and on the Lock Screen.
    var liveActivity: Bool { didSet { defaults.set(liveActivity, forKey: "liveActivity") } }
    /// The volume buttons work as the shutter (also with gloves, and when the screen is dark).
    var volumeShutter: Bool { didSet { defaults.set(volumeShutter, forKey: "volumeShutter") } }
    /// Keep the last 10 seconds in memory while the dictaphone is open, and start recordings
    /// with them. The microphone runs meanwhile, so it is off until turned on.
    var preRoll: Bool { didSet { defaults.set(preRoll, forKey: "preRoll") } }
    var recordLocation: Bool { didSet { defaults.set(recordLocation, forKey: "recordLocation") } }
    /// Record barometric pressure, compass heading and 6-axis device tilt in an RFC 8785
    /// canonical sensor sidecar signed into each capture. Off until turned on.
    var recordSensors: Bool { didSet { defaults.set(recordSensors, forKey: "recordSensors") } }
    var useTimestamp: Bool { didSet { defaults.set(useTimestamp, forKey: "useTimestamp") } }
    var timestampURL: String { didSet { defaults.set(timestampURL, forKey: "timestampURL") } }
    var signerName: String { didSet { defaults.set(signerName, forKey: "signerName") } }
    var signerOrganization: String { didSet { defaults.set(signerOrganization, forKey: "signerOrganization") } }
    var signerCountry: String { didSet { defaults.set(signerCountry, forKey: "signerCountry") } }

    static let defaultTimestampURL = TimestampServer.defaultURL

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let anon = SigningIdentity.SubjectInfo.anonymous
        photoFormat = PhotoFormat(rawValue: defaults.string(forKey: "photoFormat") ?? "") ?? .raw
        // Earlier builds stored a ProRes on/off switch.
        let legacyProRes = defaults.object(forKey: "preferProRes") as? Bool ?? true
        videoFormat = VideoFormat(rawValue: defaults.string(forKey: "videoFormat") ?? "") ?? (legacyProRes ? .proRes : .hevc)
        showGrid = defaults.object(forKey: "showGrid") as? Bool ?? false
        clearAfterFailedPINs = defaults.object(forKey: "clearAfterFailedPINs") as? Bool ?? false
        appleLog = defaults.object(forKey: "appleLog") as? Bool ?? false
        liveActivity = defaults.object(forKey: "liveActivity") as? Bool ?? true
        volumeShutter = defaults.object(forKey: "volumeShutter") as? Bool ?? true
        recordLocation = defaults.object(forKey: "recordLocation") as? Bool ?? false
        recordSensors = defaults.object(forKey: "recordSensors") as? Bool ?? false
        preRoll = defaults.object(forKey: "preRoll") as? Bool ?? false
        useTimestamp = defaults.object(forKey: "useTimestamp") as? Bool ?? true
        // Earlier versions defaulted to a plain-HTTP server; move anyone still on it.
        let stored = defaults.string(forKey: "timestampURL")
        let server = TimestampServer.migrated(stored)
        if let stored, stored != server { defaults.set(server, forKey: "timestampURL") }
        timestampURL = server
        signerName = defaults.string(forKey: "signerName") ?? anon.commonName
        signerOrganization = defaults.string(forKey: "signerOrganization") ?? anon.organization
        signerCountry = defaults.string(forKey: "signerCountry") ?? anon.country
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
