import SwiftUI

/// Shown once, on the first launch: what the app does with a capture, what it keeps to
/// itself, and how to send a file so it can still be checked. Start leads into the hands-on
/// walkthrough (`FirstRunCoach`) on the capture screen.
struct IntroView: View {
    @Environment(\.dismiss) private var dismiss

    static let seenKey = "introSeen"

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("Photos, video and sound that show where they came from")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(Theme.primary)
                VStack(alignment: .leading, spacing: 16) {
                    point("checkmark.seal", "Signed when taken",
                          "Each capture is signed on this iPhone the moment it is taken, so anyone can later check it hasn't changed.")
                    point("location.slash", "Location is off",
                          "Turn it on from the GPS tag when a place matters. What you turn on is signed into the file.")
                    point("lock", "Nothing leaves the phone",
                          "No account and no uploads. A PIN for the library is optional, in Settings.")
                    point("paperplane", "Send as a file",
                          "Share with AirDrop, Files or Mail. Messaging and social apps often re-encode media and drop its signature.")
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .safeAreaInset(edge: .bottom) {
            Button("Start") {
                UserDefaults.standard.set(true, forKey: Self.seenKey)
                // Then a short hands-on run on the camera itself; it asks first and can be
                // skipped, and Settings starts it again.
                FirstRunGuide.shared.begin()
                dismiss()
            }
            .buttonStyle(PillButtonStyle())
            .padding(.horizontal, 24)
            .padding(.bottom, 12)
        }
        .background(Theme.ground)
        .interactiveDismissDisabled()
    }

    private func point(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(Theme.tint)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline).foregroundStyle(Theme.primary)
                Text(text).font(.subheadline).foregroundStyle(Theme.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
