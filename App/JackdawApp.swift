import SwiftUI

@main
struct JackdawApp: App {
    @State private var model: AppModel
    @State private var router = CaptureRouter.shared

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
                .task { await model.start() }
                .onOpenURL { url in
                    guard url.isFileURL else { return }
                    router.verifyURL = (try? ReceivedFile(copying: url).url) ?? url
                }
        }
    }
}
