import Flutter
import UIKit

@available(iOS 13.0, *)
class SceneDelegate: UIResponder, UIWindowSceneDelegate {
  var window: UIWindow?

  // Stash a cold-launch shortcut so we can fire it once Dart is ready (in
  // sceneDidBecomeActive). Forwarding straight from willConnectTo would race
  // the Flutter engine before the QuickActionsService listener is set up.
  private var pendingShortcut: UIApplicationShortcutItem?

  func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
             options connectionOptions: UIScene.ConnectionOptions) {
    guard let windowScene = scene as? UIWindowScene else { return }
    DuoLaunchTrace.shared.record("Scene connected, storyboard window \(window != nil)")
    let application = UIApplication.shared
    (application.delegate as? AppDelegate)?.startDeferredFlutterIfNeeded(application)
    // The phone scene uses the shared Flutter engine and creates its own
    // window. If UIKit supplied one for a restored scene, keep that window.
    let sceneWindow = window ?? UIWindow(windowScene: windowScene)
    window = sceneWindow
    let controller = DuoLaunchTraceController(engine: flutterEngine, nibName: nil, bundle: nil)
    controller.loadDefaultSplashScreenView()
    let splash = controller.splashScreenView
    DuoLaunchTrace.shared.markSplash(splash)
    controller.setFlutterViewDidRenderCallback { [weak controller, weak splash] in
      let splashAttached = splash?.superview != nil
      let windowIsKey = controller?.viewIfLoaded?.window?.isKeyWindow == true
      DuoLaunchTrace.shared.record("Flutter render callback, splash attached \(splashAttached), key \(windowIsKey)")
      controller?.showLaunchTraceButton()
    }
    sceneWindow.rootViewController = controller
    sceneWindow.makeKeyAndVisible()
    DuoLaunchTrace.shared.record("Window shown, key \(sceneWindow.isKeyWindow), scene windows \(windowScene.windows.count)")

    // Forward any cold-launch URL (e.g. from a home screen widget tap) to the
    // AppDelegate so registered Flutter plugins like home_widget can receive it.
    if let url = connectionOptions.urlContexts.first?.url {
      _ = application.delegate?.application?(application, open: url, options: [:])
    }

    // Cold-launch via app-icon long-press shortcut. iOS delivers it here for
    // scene-based apps, NOT through the app delegate's launchOptions. Stash
    // it and play it back in sceneDidBecomeActive so the Flutter engine is
    // ready by the time we forward to plugins.
    if let shortcut = connectionOptions.shortcutItem {
      pendingShortcut = shortcut
    }
  }

  func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
    guard let url = URLContexts.first?.url else { return }
    _ = UIApplication.shared.delegate?.application?(UIApplication.shared, open: url, options: [:])
  }

  func sceneDidBecomeActive(_ scene: UIScene) {
    DuoLaunchTrace.shared.record("Scene became active")
    if let shortcut = pendingShortcut {
      pendingShortcut = nil
      forwardShortcut(shortcut)
    }

    // This scene is now the foreground process. Claim audio ownership and tell
    // any background process (e.g. one a widget play intent launched) to stop,
    // so two streams can't overlap (#285).
    (UIApplication.shared.delegate as? AppDelegate)?.claimAudioOwnershipAndNotifyOthers()
  }

  // Warm-launch via shortcut. iOS 13+ scene-based apps get the shortcut here
  // rather than on the app delegate.
  func windowScene(_ windowScene: UIWindowScene,
                   performActionFor shortcutItem: UIApplicationShortcutItem,
                   completionHandler: @escaping (Bool) -> Void) {
    forwardShortcut(shortcutItem)
    completionHandler(true)
  }

  /// Forward a shortcut tap to the AppDelegate so its registered Flutter
  /// plugins (notably quick_actions_ios) can pick it up. iOS only calls
  /// this method on the actual scene delegate, so the plugin's own scene
  /// handler never fires unless we relay it here.
  private func forwardShortcut(_ shortcut: UIApplicationShortcutItem) {
    _ = UIApplication.shared.delegate?.application?(
      UIApplication.shared,
      performActionFor: shortcut,
      completionHandler: { _ in }
    )
  }
}


/// Diagnostic builds record only fixed startup events and display measurements.
final class DuoLaunchTrace {
  static let shared = DuoLaunchTrace()
  private static let latestKey = "AbsorbDuoBootTraceLatest"
  private static let dartSteps: Set<String> = [
    "Dart binding ready", "Dart orientation complete", "Dart preferences read",
    "Dart splash released", "Dart runApp", "Dart framework frame"
  ]
  private let started = ProcessInfo.processInfo.systemUptime
  private let writer = DispatchQueue(label: "com.absorb.launch-trace")
  private let lastLaunch = UserDefaults.standard.stringArray(forKey: DuoLaunchTrace.latestKey) ?? []
  private var entries: [String] = []
  private weak var splashLabel: UILabel?
  private var activationObserver: NSObjectProtocol?

  private init() {}

  func start() {
    activationObserver = NotificationCenter.default.addObserver(
      forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
    ) { _ in
      DuoLaunchTrace.shared.record("Application became active")
    }
    record("App delegate entered, iOS \(UIDevice.current.systemVersion)")
  }

  func attachDart(to messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "com.absorb.duo-launch-trace", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard Self.dartSteps.contains(call.method) else {
        result(FlutterMethodNotImplemented)
        return
      }
      self?.record(call.method)
      result(nil)
    }
  }

  func record(_ step: String) {
    guard entries.count < 28 else { return }
    let elapsed = ProcessInfo.processInfo.systemUptime - started
    let line = String(format: "%.2fs", elapsed) + " " + step
    entries.append(line)
    NSLog("[DuoLaunch] %@", line)
    splashLabel?.text = "Absorb launch trace\n" + entries.suffix(3).joined(separator: "\n")
    let snapshot = entries
    writer.async {
      UserDefaults.standard.set(snapshot, forKey: Self.latestKey)
    }
  }

  func markSplash(_ splash: UIView?) {
    guard let splash else { return }
    let label = UILabel()
    label.translatesAutoresizingMaskIntoConstraints = false
    label.textColor = .white
    label.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
    label.textAlignment = .center
    label.numberOfLines = 0
    label.isUserInteractionEnabled = false
    splash.addSubview(label)
    NSLayoutConstraint.activate([
      label.centerXAnchor.constraint(equalTo: splash.centerXAnchor),
      label.centerYAnchor.constraint(equalTo: splash.centerYAnchor, constant: 105),
      label.widthAnchor.constraint(lessThanOrEqualTo: splash.widthAnchor, multiplier: 0.85)
    ])
    splashLabel = label
    label.text = "Absorb launch trace"
  }

  var report: String {
    let current = entries.joined(separator: "\n")
    guard !lastLaunch.isEmpty else { return current }
    return current + "\n\nPrevious launch\n" + lastLaunch.joined(separator: "\n")
  }
}

private final class DuoLaunchTraceController: FlutterViewController {
  private var lastGeometry: String?
  private var hasTraceButton = false

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    guard let window = view.window, let scene = window.windowScene else { return }
    let size = view.bounds.size
    let scale = scene.screen.scale
    let points = String(format: "%.3f × %.3f pt", size.width, size.height)
    let pixels = String(format: "%.3f × %.3f px", size.width * scale, size.height * scale)
    let traitScale = view.traitCollection.displayScale
    let state = "scale \(scale)/\(traitScale), scene \(scene.activationState.rawValue), app \(UIApplication.shared.applicationState.rawValue)"
    let geometry = "Layout \(points), \(pixels), \(state)"
    if geometry != lastGeometry {
      lastGeometry = geometry
      DuoLaunchTrace.shared.record(geometry)
    }
  }

  func showLaunchTraceButton() {
    guard !hasTraceButton, let window = view.window else { return }
    hasTraceButton = true
    let button = UIButton(type: .system)
    button.setTitle("Launch trace", for: .normal)
    button.setTitleColor(.white, for: .normal)
    button.backgroundColor = UIColor.black.withAlphaComponent(0.85)
    button.layer.cornerRadius = 8
    button.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
    button.addTarget(self, action: #selector(presentLaunchTrace), for: .touchUpInside)
    button.translatesAutoresizingMaskIntoConstraints = false
    window.addSubview(button)
    NSLayoutConstraint.activate([
      button.centerXAnchor.constraint(equalTo: window.safeAreaLayoutGuide.centerXAnchor),
      button.bottomAnchor.constraint(equalTo: window.safeAreaLayoutGuide.bottomAnchor, constant: -5),
      button.widthAnchor.constraint(equalToConstant: 100),
      button.heightAnchor.constraint(equalToConstant: 44)
    ])
  }

  @objc private func presentLaunchTrace() {
    let report = DuoLaunchTrace.shared.report
    let alert = UIAlertController(title: "Launch trace", message: report, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "Close", style: .cancel))
    alert.addAction(UIAlertAction(title: "Copy trace", style: .default) { _ in
      UIPasteboard.general.string = report
    })
    present(alert, animated: true)
  }
}
