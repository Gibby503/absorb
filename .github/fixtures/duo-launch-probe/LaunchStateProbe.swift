import UIKit
import Foundation

@main
final class ProbeAppDelegate: UIResponder, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        let model = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"]
        UserDefaults.standard.set([
            "model": model ?? "absent",
            "appState": String(application.applicationState.rawValue),
            "launchOptionCount": String(options?.count ?? 0),
        ], forKey: "LaunchPolicy")
        return true
    }
}

final class ProbeSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: windowScene)
        let controller = UIViewController()
        controller.view.backgroundColor = .systemBlue
        window.rootViewController = controller
        self.window = window
        window.makeKeyAndVisible()
    }
}
