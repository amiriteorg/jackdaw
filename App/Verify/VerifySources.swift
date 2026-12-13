import CoreTransferable
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// A file handed to the app for checking, copied into a private temporary folder so it
/// can be read after the picker or the sending app lets go of it.
struct ReceivedFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { try ReceivedFile(copying: $0.file) }
        FileRepresentation(importedContentType: .movie) { try ReceivedFile(copying: $0.file) }
        FileRepresentation(importedContentType: .item) { try ReceivedFile(copying: $0.file) }
    }

    init(copying source: URL) throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("received/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appendingPathComponent(source.lastPathComponent)
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        try FileManager.default.copyItem(at: source, to: destination)
        url = destination
        // A file opened in Jackdaw from another app arrives in Documents/Inbox, which is
        // backed up and outlives the app's own copy; the copy is all that's needed.
        if Self.isHandedOver(source) { try? FileManager.default.removeItem(at: source) }
    }

    /// Inside this app's Documents/Inbox, where iOS puts files other apps open in it.
    static func isHandedOver(_ url: URL) -> Bool {
        let inbox = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Inbox", isDirectory: true).standardizedFileURL.resolvingSymlinksInPath().path
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        return path.hasPrefix(inbox + "/")
    }
}

/// Where a file to verify comes from: Files or Photos. Photos hands over the original bytes
/// (`.current` encoding), not a transcoded copy that would have lost its credentials.
/// The two items sit inside another menu (the library's Review menu); the pickers they open
/// hang off the screen itself, through `verifySources`, since a menu item can't present.
struct VerifyMenuItems: View {
    @Binding var importing: Bool
    @Binding var showPhotos: Bool

    var body: some View {
        Menu {
            Button { importing = true } label: { Label("From Files", systemImage: "folder") }
            Button { showPhotos = true } label: { Label("From Photos", systemImage: "photo.on.rectangle") }
        } label: {
            Label("Verify a file", systemImage: "checkmark.shield")
        }
    }
}

extension View {
    /// The Files and Photos pickers for `VerifyMenuItems`; the chosen file lands in `target`.
    func verifySources(importing: Binding<Bool>, showPhotos: Binding<Bool>, target: Binding<URL?>) -> some View {
        modifier(VerifySources(importing: importing, showPhotos: showPhotos, target: target))
    }
}

private struct VerifySources: ViewModifier {
    @Binding var importing: Bool
    @Binding var showPhotos: Bool
    @Binding var target: URL?
    @State private var photo: PhotosPickerItem?
    @State private var error: String?

    func body(content: Content) -> some View {
        content
            .fileImporter(isPresented: $importing, allowedContentTypes: [.item]) { result in
                switch result {
                case .success(let url):
                    do { target = try ReceivedFile(copying: url).url } catch { self.error = error.localizedDescription }
                case .failure(let failure):
                    error = failure.localizedDescription
                }
            }
            .photosPicker(isPresented: $showPhotos, selection: $photo, matching: .any(of: [.images, .videos]),
                          preferredItemEncoding: .current)
            .onChange(of: photo) { _, item in
                guard let item else { return }
                Task {
                    do { target = try await item.loadTransferable(type: ReceivedFile.self)?.url }
                    catch { self.error = error.localizedDescription }
                    photo = nil
                }
            }
            .alert("Could not open the file", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(error ?? "") }
    }
}
