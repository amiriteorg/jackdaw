import JackdawKit
import SwiftUI

/// PIN entry. Gives the same response for the real and the duress PIN, so someone
/// watching can't tell which was entered.
struct PINPad: View {
    let title: String
    /// When the next PIN may be tried, after too many wrong ones; nil when now.
    var retryAt: () -> Date? = { nil }
    let onSubmit: (String) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var pin = ""
    @State private var wrong = 0
    @State private var checking = false
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 28) {
                Spacer()
                Image(systemName: "lock.fill").font(.largeTitle).foregroundStyle(Theme.secondary)
                    .accessibilityHidden(true)
                Text(title).font(.headline).foregroundStyle(Theme.primary)
                HStack(spacing: 14) {
                    ForEach(0..<max(4, pin.count), id: \.self) { index in
                        Circle()
                            .strokeBorder(Theme.secondary, lineWidth: 1.5)
                            .background(Circle().fill(index < pin.count ? Theme.eye : .clear))
                            .frame(width: 14, height: 14)
                    }
                }
                .modifier(Shake(attempts: wrong))
                .accessibilityElement()
                .accessibilityLabel(pin.isEmpty ? "No digits entered" : "\(pin.count) digits entered")
                SecureField("PIN", text: $pin)
                    .keyboardType(.numberPad)
                    .textContentType(.oneTimeCode)
                    .focused($focused)
                    .frame(width: 1, height: 1).opacity(0.01)
                    .accessibilityLabel("PIN")
                    // Digits only, of any script; the check reads them as 0–9.
                    .onChange(of: pin) { _, value in pin = String(value.filter { PINLock.normalized(String($0)) != nil }.prefix(12)) }
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let until = retryAt()
                    VStack(spacing: 12) {
                        Button(checking ? "Checking…" : "Unlock") { submit() }
                            .buttonStyle(PillButtonStyle())
                            .frame(maxWidth: 240)
                            .disabled(pin.count < 4 || checking || until != nil)
                        if let until {
                            Text("Too many wrong PINs. Try again in \(Self.remaining(until.timeIntervalSince(context.date))).")
                                .font(.footnote)
                                .foregroundStyle(Theme.secondary)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 32)
                        }
                    }
                }
                Spacer()
                Spacer()
            }
            .frame(maxWidth: .infinity)
            .background(Theme.ground.ignoresSafeArea())
            .contentShape(Rectangle())
            .onTapGesture { focused = true }
            .onAppear { focused = true }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .presentationBackground(Theme.ground)
    }

    static func remaining(_ seconds: TimeInterval) -> String {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = seconds >= 60 ? [.hour, .minute] : [.second]
        formatter.unitsStyle = .full
        formatter.maximumUnitCount = 2
        // Round up so "0 minutes" never shows while a wait is still running.
        let shown = seconds >= 60 ? (seconds / 60).rounded(.up) * 60 : max(1, seconds.rounded(.up))
        return formatter.string(from: shown) ?? ""
    }

    private func submit() {
        guard retryAt() == nil else { return }
        checking = true
        let entered = pin
        Task {
            let ok = await onSubmit(entered)
            checking = false
            if ok {
                dismiss()
            } else {
                pin = ""
                withAnimation(.default) { wrong += 1 }
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            }
        }
    }
}

private struct Shake: GeometryEffect {
    var attempts: Int
    var animatableData: CGFloat {
        get { CGFloat(attempts) }
        set { attempts = Int(newValue); progress = newValue }
    }
    private var progress: CGFloat = 0

    init(attempts: Int) {
        self.attempts = attempts
        progress = CGFloat(attempts)
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 10 * sin(progress * .pi * 4), y: 0))
    }
}

/// Sets a new PIN: enter twice.
struct NewPINView: View {
    let title: String
    /// Returns an error message when the PIN can't be used.
    var validate: (String) -> String? = { _ in nil }
    let onSet: (String) async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var first = ""
    @State private var second = ""
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section {
                        SecureField("New PIN (4–12 digits)", text: $first).keyboardType(.numberPad)
                        SecureField("Repeat PIN", text: $second).keyboardType(.numberPad)
                    } footer: {
                        if let error { Text(error).foregroundStyle(Theme.live) }
                    }
                }
                .listRowBackground(Theme.surface)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard first.count >= 4, first.count <= 12, PINLock.normalized(first) != nil else {
                            error = "Use 4 to 12 digits."; return
                        }
                        guard first == second else { error = "The PINs don't match."; return }
                        if let message = validate(first) { error = message; return }
                        Task { await onSet(first); dismiss() }
                    }
                }
            }
        }
    }
}
