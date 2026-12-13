import JackdawKit
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var pinSheet: PINSheet?
    @State private var wipeReport: PanicWipe.Report?

    enum PINSheet: String, Identifiable { case set, duress; var id: String { rawValue } }

    var body: some View {
        @Bindable var settings = model.settings
        NavigationStack {
            Form {
                Group {
                    Section {
                        CaptureFolderPicker()
                        Picker("Photo", selection: $settings.photoFormat) {
                            ForEach(AppSettings.PhotoFormat.allCases) { Text($0.label).tag($0) }
                        }
                        Picker("Video", selection: $settings.videoFormat) {
                            ForEach(VideoFormat.allCases) { Text($0.label).tag($0) }
                        }
                        if settings.videoFormat == .proRes {
                            Toggle("Apple Log", isOn: $settings.appleLog)
                        }
                        Picker("Frame rate", selection: $settings.videoFrameRate) {
                            ForEach(AppSettings.frameRates, id: \.self) { Text("\($0) fps").tag($0) }
                        }
                        if settings.videoFormat != .hevc {
                            ProVideoStorageRow()
                        }
                        Toggle("Volume buttons and Camera Control take the shot", isOn: $settings.volumeShutter)
                        Toggle("Grid and level", isOn: $settings.showGrid)
                        Toggle("Flash the screen on a photo", isOn: $settings.screenFlash)
                        Picker("Seal feedback", selection: $settings.sealFeedback) {
                            ForEach(SealCue.Mode.allCases) { Text($0.label).tag($0) }
                        }
                    } header: {
                        Text("Capture")
                    } footer: {
                        Text("New captures are filed in the folder chosen here; the folder's name stays in the library and is never signed into the file. RAW is the sensor's own data. Stabilization is always off. Formats a camera can't record fall back to JPEG or HEVC, and the file says so. Seal feedback marks the moment a capture is signed; the sound follows the ring/silent switch, and neither plays while the microphone is on or in discreet mode.")
                    }

                    Section {
                        Toggle("Show on Lock Screen", isOn: $settings.liveActivity)
                        Toggle("Dictaphone pre-roll", isOn: $settings.preRoll)
                        Toggle("Red edge while recording", isOn: $settings.recordingEdge)
                    } header: {
                        Text("Recording")
                    } footer: {
                        Text("Lock Screen: a red dot, the time, and Mark and Stop in the Dynamic Island. Pre-roll: while the dictaphone is open, the last 10 seconds are kept in memory and start the recording when you press Record. The microphone is on meanwhile, and iOS shows that it is.")
                    }

                    DictaphoneSettingsSection()

                    Section {
                        Toggle("Record location", isOn: $settings.recordLocation)
                        Toggle("Environmental sensors", isOn: $settings.recordSensors)
                        AppIconPicker()
                    } header: {
                        Text("Privacy")
                    } footer: {
                        Text("Location (with speed and direction of travel when moving) and environmental sensors (air pressure, compass heading and phone tilt) are signed into each file when turned on and can't be removed later without breaking the signature.")
                    }

                    Section("Signing") {
                        NavigationLink {
                            SigningIdentityView()
                        } label: {
                            LabeledContent("Identity", value: model.settings.subject.commonName)
                        }
                        NavigationLink {
                            TimestampView()
                        } label: {
                            LabeledContent("Trusted timestamp", value: settings.useTimestamp ? (URL(string: settings.timestampURL)?.host() ?? "on") : "Off")
                        }
                    }

                    Section {
                        if model.appLock.isEnabled {
                            Button("Change PIN") { pinSheet = .set }
                            Button(model.appLock.hasDuress ? "Change second PIN" : "Set second PIN") { pinSheet = .duress }
                            Toggle("Clear after \(AppLock.maxFailedAttempts) wrong PINs", isOn: $settings.clearAfterFailedPINs)
                            if model.appLock.hasDuress {
                                Button("Remove second PIN", role: .destructive) { Task { await model.appLock.setDuressPIN(nil) } }
                            }
                            Button("Remove PIN", role: .destructive) { model.appLock.removePIN() }
                        } else {
                            Button("Set app PIN") { pinSheet = .set }
                        }
                        HoldToConfirm(title: "Hold to clear everything", confirmLabel: "Clear everything") {
                            Task { wipeReport = await model.panicWipe() }
                        }
                        .listRowInsets(EdgeInsets())
                    } header: {
                        Text("Protection")
                    } footer: {
                        Text("The PIN guards the library and settings, never the camera. The second PIN opens the app already cleared, and from then on it is the only PIN.")
                    }

                    Section("About") {
                        LabeledContent("Version", value: model.appVersion)
                        Button("Hands-on walkthrough") {
                            FirstRunGuide.shared.begin()
                            dismiss()
                        }
                        .accessibilityHint("Closes Settings and walks through taking, sealing and checking a photo")
                        Link(destination: URL(string: "https://contentcredentials.org/verify")!) {
                            LabeledContent("Verify online", value: "contentcredentials.org")
                        }
                        NavigationLink("Acknowledgements") { AcknowledgementsView() }
                    }
                }
                .listRowBackground(Theme.surface)
            }
            .scrollContentBackground(.hidden)
            .background(Theme.ground)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(item: $pinSheet) { sheet in
                switch sheet {
                case .set:
                    NewPINView(title: "App PIN", validate: { pin in
                        model.appLock.lock.duress.map { PINLock(unlock: $0).check(pin) == .unlocked } == true
                            ? "Must differ from the second PIN." : nil
                    }) { await model.appLock.setPIN($0) }
                case .duress:
                    NewPINView(title: "Second PIN", validate: { pin in
                        model.appLock.lock.check(pin) == .unlocked ? "Must differ from the app PIN." : nil
                    }) { await model.appLock.setDuressPIN($0) }
                }
            }
            .alert("Cleared", isPresented: Binding(get: { wipeReport != nil }, set: { if !$0 { wipeReport = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                if let report = wipeReport {
                    Text(report.failures.isEmpty
                         ? "Removed \(report.removedItems) items and the signing key. A new key is in place."
                         : "Removed \(report.removedItems) items. Not removed: \(report.failures.joined(separator: "; "))")
                }
            }
        }
        // Closing settings locks them (and the library) again.
        .onDisappear { model.appLock.relock() }
    }
}

/// The certificate's details and the device key.
private struct SigningIdentityView: View {
    @Environment(AppModel.self) private var model
    @State private var reissuing = false

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Group {
                Section {
                    field("Name", text: $settings.signerName, prompt: "Jackdaw Field Device")
                    field("Organization", text: $settings.signerOrganization, prompt: "Jackdaw")
                    field("Country", text: $settings.signerCountry, prompt: "ZZ")
                        .textInputAutocapitalization(.characters)
                    Button {
                        Task { reissuing = true; await model.reissueCertificate(); reissuing = false }
                    } label: {
                        HStack {
                            Text("Reissue certificate")
                            Spacer()
                            if reissuing { ProgressView() }
                        }
                    }
                } header: {
                    Text("Certificate")
                } footer: {
                    Text("Travels inside every file you sign. The default names no one. Reissue after changing these.")
                }

                if let identity = model.identity {
                    Section {
                        LabeledContent("Stored in", value: identity.isHardwareBacked ? "Secure Enclave" : "Software key")
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Fingerprint").foregroundStyle(Theme.primary)
                            Text(Self.grouped(identity.fingerprint))
                                .font(Theme.mono(.footnote))
                                .foregroundStyle(Theme.secondary)
                                .textSelection(.enabled)
                            HashBars(hex: identity.fingerprint, height: 14, color: Theme.secondary)
                        }
                        .padding(.vertical, 4)
                    } header: {
                        Text("Key")
                    } footer: {
                        Text("The key never leaves this device. Validators show the signer as not on a trust list until a trust-list certificate replaces this self-issued one.")
                    }
                }
                if let error = model.identityError {
                    Section { Text(error).font(.caption).foregroundStyle(Theme.live) }
                }
            }
            .listRowBackground(Theme.surface)
        }
        .scrollContentBackground(.hidden)
        .background(Theme.ground)
        .navigationTitle("Signing identity")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func field(_ label: String, text: Binding<String>, prompt: String) -> some View {
        LabeledContent(label) {
            TextField(label, text: text, prompt: Text(prompt))
                .multilineTextAlignment(.trailing)
                .foregroundStyle(Theme.secondary)
        }
    }

    /// "AB12 CD34 …" in groups of four for reading aloud.
    static func grouped(_ hex: String) -> String {
        stride(from: 0, to: hex.count, by: 4).map { i -> String in
            let start = hex.index(hex.startIndex, offsetBy: i)
            return String(hex[start..<(hex.index(start, offsetBy: 4, limitedBy: hex.endIndex) ?? hex.endIndex)]).uppercased()
        }.joined(separator: " ")
    }
}

private struct TimestampView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Group {
                Section {
                    Toggle("Trusted timestamp", isOn: $settings.useTimestamp)
                    if settings.useTimestamp {
                        LabeledContent("Server") {
                            TextField("Server", text: $settings.timestampURL)
                                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                                .multilineTextAlignment(.trailing)
                                .font(Theme.mono(.subheadline))
                                .foregroundStyle(Theme.secondary)
                        }
                        if TimestampServer.url(settings.timestampURL) == nil {
                            Text("Only https:// servers are used. Until this is one, captures are signed without a timestamp.")
                                .font(.footnote)
                                .foregroundStyle(Theme.attention)
                        }
                        if settings.timestampURL != AppSettings.defaultTimestampURL {
                            Button("Use default (\(TimestampServer.defaultName))") { settings.timestampURL = AppSettings.defaultTimestampURL }
                        }
                    }
                } footer: {
                    Text("An RFC 3161 server countersigns the moment of signing, proving the file existed then. It receives only a hash, never the media, over an encrypted connection. Offline, captures are signed without it, and the timestamp is added over the file's hash once the phone is online and Jackdaw is open; the file isn't changed.")
                }
            }
            .listRowBackground(Theme.surface)
        }
        .scrollContentBackground(.hidden)
        .background(Theme.ground)
        .navigationTitle("Trusted timestamp")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Switch between the Jackdaw icon and a plain one that says nothing about the app.
private struct AppIconPicker: View {
    @State private var plain = UIApplication.shared.alternateIconName == "AppIcon-Plain"

    var body: some View {
        Picker("Home screen icon", selection: $plain) {
            Text("Jackdaw").tag(false)
            Text("Plain").tag(true)
        }
        .onChange(of: plain) { _, value in
            UIApplication.shared.setAlternateIconName(value ? "AppIcon-Plain" : nil)
        }
    }
}

private struct AcknowledgementsView: View {
    var body: some View {
        List {
            Group {
                Section {
                    Text("c2pa-rs and c2pa-swift, by the Content Authenticity Initiative. MIT / Apache 2.0.")
                    Text("swift-certificates, swift-asn1 and swift-crypto, by Apple. Apache 2.0.")
                }
                .font(.footnote)
                .foregroundStyle(Theme.secondary)
            }
            .listRowBackground(Theme.surface)
        }
        .scrollContentBackground(.hidden)
        .background(Theme.ground)
        .navigationTitle("Acknowledgements")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The folder new captures are filed under: an existing one, a new name, or none.
struct CaptureFolderPicker: View {
    @Environment(AppModel.self) private var model
    @State private var naming = false
    @State private var name = ""

    var body: some View {
        @Bindable var settings = model.settings
        Picker("File new captures in", selection: $settings.captureFolder) {
            Text("No folder").tag("")
            ForEach(choices, id: \.self) { Text($0).tag($0) }
        }
        Button("New folder for captures…") { name = ""; naming = true }
            .alert("New folder", isPresented: $naming) {
                TextField("Name", text: $name)
                Button("Use") {
                    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { model.settings.captureFolder = trimmed }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("New photos, videos and recordings go into this folder until you change it.")
            }
    }

    private var choices: [String] {
        var folders = model.folders
        let current = model.settings.captureFolder
        if !current.isEmpty, !folders.contains(current) { folders.append(current) }
        return folders
    }
}
