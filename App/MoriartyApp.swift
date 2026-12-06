import SwiftUI

@main
struct MoriartyApp: App {
    @State private var model = AppModel()
    @State private var router = CaptureRouter.shared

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
