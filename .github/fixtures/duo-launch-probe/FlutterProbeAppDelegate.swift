import Flutter
import UIKit

let probeEngine = FlutterEngine(name: "DuoLaunchProbe", project: nil, allowHeadlessExecution: true)

@main
@objc class AppDelegate: FlutterAppDelegate {
    override func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        probeEngine.run()
        return super.application(application, didFinishLaunchingWithOptions: launchOptions)
    }
}
