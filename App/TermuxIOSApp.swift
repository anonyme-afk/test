import SwiftUI
import TermuxCore

@main
struct TermuxIOSApp: App {
    @StateObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Registration has to happen before the app finishes launching, or the
        // system never delivers the refresh.
        BackgroundScheduler.register()
        BackgroundScheduler.schedule()
        _model = StateObject(wrappedValue: AppModel())
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .preferredColorScheme(model.theme.colorScheme)
                .task {
                    model.bootstrap()
                    AppModel.shared = model
                }
                // A toish:// link from another app, Shortcuts or a widget.
                .onOpenURL { url in
                    if url.isFileURL {
                        model.openDocument(at: url)
                    } else {
                        model.handle(url: url)
                    }
                }
        }
        .onChange(of: scenePhase) { _, phase in
            // Sessions are written to disk on the way out and restored on the
            // way back, which is the only persistence iOS guarantees.
            switch phase {
            case .background, .inactive:
                model.persistAllSessions()
            case .active:
                model.reloadFromDisk()
            @unknown default:
                break
            }
        }
    }
}
