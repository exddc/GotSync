import GotSync
import SwiftUI
import UIKit

@main
struct AccountlessSyncApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        WindowGroup {
            ContentView(session: delegate.session)
        }
    }
}

/// Creates the engine, which registers its background tasks, before the launch ends. The system
/// accepts no registration after that.
@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {
    private(set) lazy var session = SyncSession()

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        let model = session.model
        if application.applicationState == .background {
            model?.applicationDidEnterBackground()
        }
        return true
    }
}
