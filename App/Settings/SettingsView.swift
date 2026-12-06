import MoriartyKit
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var reissuing = false
    @State private var pinSheet: PINSheet?
    @State private var confirmErase = false
    @State private var wipeReport: PanicWipe.Report?

    enum PINSheet: String, Identifiable { case set, duress; var id: String { rawValue } }

    var body: some View {
        @Bindable var settings = model.settings
        NavigationStack {
            Form {
                Section {
                    Picker("Photo format", selection: $settings.photoFormat) {
                        ForEach(AppSettings.PhotoFormat.allCases) { Text($0.label).tag($0) }
                    }
                    Toggle("ProRes video when available", isOn: $settings.preferProRes)
                } header: {
                    Text("Capture")
                } footer: {
                    Text("RAW keeps the camera sensor's Bayer data with no computational processing. Devices without it fall back to single-exposure JPEG. Video stabilization is always off, so frames are not cropped or warped.")
                }

                Section {
                    Toggle("Record location", isOn: $settings.recordLocation)
                } footer: {
                    Text("Off by default. When on, coordinates are written into each file's signed Content Credentials and can't be removed without breaking the signature. Consider who could identify you or a source from them.")
                }

                Section {
                    Toggle("Trusted timestamp", isOn: $settings.useTimestamp)
                    if settings.useTimestamp {
                        TextField("Timestamp authority", text: $settings.timestampURL)
                            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .font(.callout.monospaced())
                    }
                } header: {
                    Text("Timestamp")
                } footer: {
                    Text("An RFC 3161 authority countersigns the time of signing, which proves the file existed then. It sends only a hash, never the media. Offline captures are signed without one, and the custody log records that.")
                }

                Section {
                    TextField("Name on certificate", text: $settings.signerName)
                    TextField("Organization", text: $settings.signerOrganization)
                    TextField("Country (2 letters)", text: $settings.signerCountry)
                        .textInputAutocapitalization(.characters)
                    Button {
                        Task { reissuing = true; await model.reissueCertificate(); reissuing = false }
                    } label: {
                        if reissuing { ProgressView() } else { Text("Reissue certificate") }
                    }
                    if let identity = model.identity {
                        LabeledContent("Key", value: identity.isHardwareBacked ? "Secure Enclave" : "Software (no Secure Enclave)")
                        LabeledContent("Fingerprint") {
                            Text(identity.fingerprint.prefix(24) + "…").font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }
                    if let error = model.identityError {
                        Text(error).font(.caption).foregroundStyle(.red)
                    }
                } header: {
                    Text("Signing identity")
                } footer: {
                    Text("The certificate is embedded in every file you sign, so anything you put here travels with your evidence. The default names no one. The key never leaves this device. The certificate is self-issued, so validators show the signer as untrusted until a certificate from a C2PA trust-list authority is installed.")
                }

                Section {
                    if model.appLock.isEnabled {
                        Button("Change PIN") { pinSheet = .set }
                        Button(model.appLock.hasDuress ? "Change duress PIN" : "Set duress PIN") { pinSheet = .duress }
                        if model.appLock.hasDuress {
                            Button("Remove duress PIN", role: .destructive) { Task { await model.appLock.setDuressPIN(nil) } }
                        }
                        Button("Remove PIN", role: .destructive) { model.appLock.removePIN() }
                    } else {
                        Button("Set app PIN") { pinSheet = .set }
                    }
                    Button("Erase everything now", role: .destructive) { confirmErase = true }
                } header: {
                    Text("Protection")
                } footer: {
                    Text("The PIN guards the evidence list, export and settings. The camera and dictaphone stay one tap away without it. Entering the duress PIN unlocks normally but first erases every capture and the signing key, without any sign that it did. Erasing can't be undone; bundles already exported are not affected.")
                }

                Section("About") {
                    LabeledContent("Version", value: model.appVersion)
                    Link("Verify a file at contentcredentials.org", destination: URL(string: "https://contentcredentials.org/verify")!)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(item: $pinSheet) { sheet in
                switch sheet {
                case .set:
                    NewPINView(title: "App PIN", validate: { pin in
                        model.appLock.lock.duress.map { PINLock(unlock: $0).check(pin) == .unlocked } == true
                            ? "Must differ from the duress PIN." : nil
                    }) { await model.appLock.setPIN($0) }
                case .duress:
                    NewPINView(title: "Duress PIN", validate: { pin in
                        model.appLock.lock.check(pin) == .unlocked ? "Must differ from the app PIN." : nil
                    }) { await model.appLock.setDuressPIN($0) }
                }
            }
            .confirmationDialog("Erase every capture, the capture queue and the signing key? This can't be undone.",
                                isPresented: $confirmErase, titleVisibility: .visible) {
                Button("Erase everything", role: .destructive) {
                    Task { wipeReport = await model.panicWipe() }
                }
            }
            .alert("Erased", isPresented: Binding(get: { wipeReport != nil }, set: { if !$0 { wipeReport = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                if let report = wipeReport {
                    Text(report.failures.isEmpty
                         ? "Removed \(report.removedItems) items and destroyed the signing key. A new key is in place."
                         : "Removed \(report.removedItems) items. Not removed: \(report.failures.joined(separator: "; "))")
                }
            }
        }
    }
}
