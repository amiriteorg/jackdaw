import SwiftUI

@main
struct JackdawApp: App {
    @State private var model: AppModel
    @State private var router = CaptureRouter.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var showIntro = false

    init() {
        // Create the router now: @State builds an Observable lazily, and the controls'
        // intents reach it by notification as soon as the app launches.
        _ = CaptureRouter.shared
        AppModel.resetForUITestsIfRequested()
        // UI tests skip the first-run screen, also when they relaunch without the reset.
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-JackdawUITestReset"), !arguments.contains("-JackdawShowIntro") {
            UserDefaults.standard.set(true, forKey: IntroView.seenKey)
        }
        _model = State(initialValue: AppModel())
        // Development builds keep iOS's hang reports on the phone (HangReports).
        HangReports.shared.start()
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
                .task {
                    await model.start()
                    // Once, on a first launch the person opened themselves: not over a
                    // recording started from a control.
                    if !UserDefaults.standard.bool(forKey: IntroView.seenKey), model.items.isEmpty, !router.isRecording {
                        showIntro = true
                    }
                }
                .sheet(isPresented: $showIntro) { IntroView().preferredColorScheme(.dark) }
                .onOpenURL { url in
                    guard url.isFileURL else { return }
                    router.verifyURL = (try? ReceivedFile(copying: url).url) ?? url
                }
        }
        // Timestamps owed by captures signed offline, when iOS gives the app a moment.
        .backgroundTask(.appRefresh(TrustCenter.refreshTaskID)) { [model] in
            await model.trust.backgroundRefresh()
        }
    }
}

private struct PrivacyCover: View {
    var body: some View {
        Theme.ground.ignoresSafeArea()
    }
}
