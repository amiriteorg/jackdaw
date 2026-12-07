import SwiftUI

@main
struct JackdawApp: App {
    @State private var model: AppModel
    @State private var router = CaptureRouter.shared
    @Environment(\.scenePhase) private var scenePhase

    init() {
        AppModel.resetForUITestsIfRequested()
        _model = State(initialValue: AppModel())
    }

    var body: some Scene {
        WindowGroup {
            CaptureScreen()
                .environment(model)
                .environment(router)
                .preferredColorScheme(.dark)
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
