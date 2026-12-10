import SwiftUI

@main
struct JackdawApp: App {
    @State private var model: AppModel
    @State private var router = CaptureRouter.shared
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Create the router now: @State builds an Observable lazily, and the controls'
        // intents reach it by notification as soon as the app launches.
        _ = CaptureRouter.shared
        AppModel.resetForUITestsIfRequested()
        _model = State(initialValue: AppModel())
        #if DEBUG
        // Does what the dictaphone control does on a cold launch, for UI tests.
        if ProcessInfo.processInfo.arguments.contains("-JackdawStartDictaphone") {
            NotificationCenter.default.post(name: .jackdawStartDictaphone, object: nil)
        }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            CaptureScreen()
                .environment(model)
                .environment(router)
                .preferredColorScheme(.dark)
                // Ice steel for controls; green stays reserved for "intact".
                .tint(Theme.tint)
                // iOS saves a picture of the screen for the app switcher, on disk. Cover the
                // content whenever the app isn't active so captures never end up in it.
                .overlay { if scenePhase != .active { PrivacyCover() } }
                .task { await model.start() }
                .onOpenURL { url in
                    guard url.isFileURL else { return }
                    router.verifyURL = (try? ReceivedFile(copying: url).url) ?? url
                }
        }
    }
}

private struct PrivacyCover: View {
    var body: some View {
        Theme.ground.ignoresSafeArea()
    }
}
