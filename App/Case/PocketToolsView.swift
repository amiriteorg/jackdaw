import JackdawKit
import SwiftUI
import UIKit

/// Small offline tools: clean a link, read a phone number, find names and numbers in text.
/// Nothing typed here is stored, sent or looked up.
struct PocketToolsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""
    @State private var phone = ""
    @State private var text = ""
    /// The field tools open on this stack (also from the camera's tags and the library's menu).
    @State private var path: [FieldToolsDestination] = []

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                Group {
                    FieldToolsSection()
                    linkSection
                    phoneSection
                    textSection
                    Section {
                    } footer: {
                        Text("These tools work offline. Nothing you type is stored, sent or looked up, and links are never opened.")
                    }
                }
                .listRowBackground(Theme.surface)
            }
            .scrollContentBackground(.hidden)
            .background(Theme.ground)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Pocket tools")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .navigationDestination(for: FieldToolsDestination.self) { FieldToolsScreen(destination: $0, path: $path) }
            .onAppear { if case let pending = FieldTools.shared.takePending(), !pending.isEmpty { path = pending } }
        }
    }

    // MARK: Link

    @ViewBuilder private var linkSection: some View {
        Section {
            TextField("Paste a link", text: $link, axis: .vertical)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(Theme.mono(.subheadline))
                .accessibilityLabel("Link to clean")
            if !link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if let result = LinkCleaner.clean(link) {
                    ResultRow(title: result.changed ? "Cleaned" : "Already clean", value: result.url.absoluteString)
                    if !result.unwrapped.isEmpty {
                        LabeledContent("Unwrapped", value: result.unwrapped.joined(separator: " → "))
                            .font(.caption)
                    }
                    if !result.removed.isEmpty {
                        LabeledContent("Removed", value: result.removed.joined(separator: ", "))
                            .font(.caption)
                    }
                } else {
                    Text("That isn't a web link (http or https).").font(.footnote).foregroundStyle(Theme.attention)
                }
            }
        } header: {
            Text("Clean a link")
        } footer: {
            Text("Unwraps the redirect wrappers mail and social apps put around links, and drops the parameters that track who shared or clicked it.")
        }
    }

    // MARK: Phone

    @ViewBuilder private var phoneSection: some View {
        Section {
            TextField("+44 20 7946 0958", text: $phone)
                .keyboardType(.phonePad)
                .font(Theme.mono(.subheadline))
                .accessibilityLabel("Phone number to read")
            if !phone.trimmingCharacters(in: .whitespaces).isEmpty {
                if let number = PhoneNumber.parse(phone, defaultRegion: Locale.current.region?.identifier) {
                    ResultRow(title: "International", value: number.e164)
                    LabeledContent("Country code", value: "+" + number.callingCode)
                        .font(.caption)
                    LabeledContent("Used in", value: regions(number))
                        .font(.caption)
                } else {
                    Text("Not a well-formed number. Numbers without a + or 00 are read as \(Locale.current.localizedString(forRegionCode: Locale.current.region?.identifier ?? "") ?? "local") numbers.")
                        .font(.footnote)
                        .foregroundStyle(Theme.attention)
                }
            }
        } header: {
            Text("Read a phone number")
        } footer: {
            Text("Gives the number in international form and where its country code is used. A well-formed number isn't proof that it exists.")
        }
    }

    private func regions(_ number: PhoneNumber) -> String {
        number.regions.prefix(4).map { code in
            code == "001" ? "International service" : (Locale.current.localizedString(forRegionCode: code) ?? code)
        }.joined(separator: ", ") + (number.regions.count > 4 ? ", …" : "")
    }

    // MARK: Text

    @ViewBuilder private var textSection: some View {
        Section {
            TextField("Paste text from a message, post or page", text: $text, axis: .vertical)
                .lineLimit(3...8)
                .accessibilityLabel("Text to search")
            let found = EntityExtractor.extract(from: text, defaultRegion: Locale.current.region?.identifier)
            if !text.isEmpty && found.isEmpty {
                Text("Nothing found.").font(.footnote).foregroundStyle(Theme.secondary)
            }
            ForEach(Entity.Kind.listed, id: \.self) { kind in
                ForEach(found.filter { $0.kind == kind }) { entity in
                    EntityRow(entity: entity)
                }
            }
        } header: {
            Text("Find names and numbers")
        } footer: {
            Text("Finds people, organizations, places, phone numbers, email addresses, links, IP addresses and crypto wallets (checked by checksum), using Apple's on-device detectors.")
        }
    }
}

/// A result with a copy button.
private struct ResultRow: View {
    let title: String
    let value: String
    @State private var copied = false

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption).foregroundStyle(Theme.secondary)
                Text(value)
                    .font(Theme.mono(.subheadline))
                    .foregroundStyle(Theme.primary)
                    .textSelection(.enabled)
            }
            Spacer()
            Button {
                Clipboard.copy(value)
                copied = true
                Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc").frame(width: 44, height: 44)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(copied ? "Copied" : "Copy \(title.lowercased()) value")
        }
        .accessibilityElement(children: .contain)
    }
}
