import MoriartyKit
import SwiftUI

/// PIN entry. Gives the same response for the real and the duress PIN, so someone
/// watching can't tell which was entered.
struct PINPad: View {
    let title: String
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
                Image(systemName: "lock.fill").font(.system(size: 34)).foregroundStyle(.secondary)
                Text(title).font(.headline)
                HStack(spacing: 14) {
                    ForEach(0..<max(4, pin.count), id: \.self) { index in
                        Circle()
                            .strokeBorder(.white.opacity(0.6), lineWidth: 1.5)
                            .background(Circle().fill(index < pin.count ? Color.white : .clear))
                            .frame(width: 14, height: 14)
                    }
                }
                .modifier(Shake(attempts: wrong))
                SecureField("", text: $pin)
                    .keyboardType(.numberPad)
                    .textContentType(.oneTimeCode)
                    .focused($focused)
                    .frame(width: 1, height: 1).opacity(0.01)
                    .onChange(of: pin) { _, value in pin = String(value.filter(\.isNumber).prefix(12)) }
                Button(checking ? "Checking…" : "Unlock") { submit() }
                    .buttonStyle(.borderedProminent)
                    .disabled(pin.count < 4 || checking)
                Spacer()
                Spacer()
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .onTapGesture { focused = true }
            .onAppear { focused = true }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }

    private func submit() {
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
                Section {
                    SecureField("New PIN (4–12 digits)", text: $first).keyboardType(.numberPad)
                    SecureField("Repeat PIN", text: $second).keyboardType(.numberPad)
                } footer: {
                    if let error { Text(error).foregroundStyle(.red) }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard first.count >= 4, first.count <= 12, first.allSatisfy(\.isNumber) else {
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
