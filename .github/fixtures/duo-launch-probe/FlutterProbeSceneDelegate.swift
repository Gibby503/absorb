import Flutter
import UIKit

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: windowScene)
        let controller = FlutterViewController(engine: probeEngine, nibName: nil, bundle: nil)
        controller.loadDefaultSplashScreenView()
        window.rootViewController = controller
        self.window = window
        window.makeKeyAndVisible()
    }
}
