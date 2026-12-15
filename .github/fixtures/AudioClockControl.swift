import AVFoundation
import UIKit

@main
final class AudioClockAppDelegate: UIResponder, UIApplicationDelegate {}

@MainActor
@objc(AudioClockSceneDelegate)
final class AudioClockSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var started = false
    private let resultLabel = UILabel()

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let controller = UIViewController()
        controller.view.backgroundColor = .systemBackground
        resultLabel.accessibilityIdentifier = "audio-control-result"
        resultLabel.text = "Measuring audio"
        resultLabel.translatesAutoresizingMaskIntoConstraints = false
        controller.view.addSubview(resultLabel)
        NSLayoutConstraint.activate([
            resultLabel.centerXAnchor.constraint(equalTo: controller.view.centerXAnchor),
            resultLabel.centerYAnchor.constraint(equalTo: controller.view.centerYAnchor),
        ])
        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = controller
        self.window = window
        window.makeKeyAndVisible()
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        guard !started else { return }
        started = true
        let mode = CommandLine.arguments.contains("--queue-control") ? "queue" : "reference"
        Task { @MainActor in
            resultLabel.text = await runAudioClock(mode: mode)
        }
    }
}

private func errorInfo(_ error: Error?) -> [String: Any]? {
    guard let error else { return nil }
    let native = error as NSError
    return ["domain": native.domain, "code": native.code, "description": native.localizedDescription]
}

private func seconds(_ time: CMTime) -> Double? {
    let value = time.seconds
    return value.isFinite ? value : nil
}

@MainActor
private func runAudioClock(mode: String) async -> String {
    let session = AVAudioSession.sharedInstance()
    var report: [String: Any] = ["mode": mode, "iOS": UIDevice.current.systemVersion]
    do {
        guard let url = Bundle.main.url(forResource: "harbor", withExtension: "m4a") else {
            throw NSError(domain: "AudioClockControl", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "The AAC fixture was missing."])
        }
        let queueMode = mode == "queue"
        try session.setCategory(.playback, mode: queueMode ? .spokenAudio : .default,
                                policy: queueMode ? .longFormAudio : .default, options: [])
        try session.setActive(true)
        report["session"] = [
            "category": session.category.rawValue, "mode": session.mode.rawValue,
            "policy": session.routeSharingPolicy.rawValue, "sampleRate": session.sampleRate,
            "outputs": session.currentRoute.outputs.map { $0.portType.rawValue },
        ]

        let asset = AVURLAsset(url: url)
        let duration = seconds(try await asset.load(.duration))
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard let duration, duration > 0, !tracks.isEmpty else {
            throw NSError(domain: "AudioClockControl", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "The fixture had no playable audio track."])
        }
        report["duration"] = duration
        report["audioTracks"] = tracks.count
        let item = AVPlayerItem(asset: asset)
        let player: AVPlayer
        if queueMode {
            let queue = AVQueuePlayer()
            queue.automaticallyWaitsToMinimizeStalling = false
            queue.allowsExternalPlayback = false
            item.audioTimePitchAlgorithm = .timeDomain
            queue.insert(item, after: nil)
            player = queue
        } else {
            player = AVPlayer(playerItem: item)
        }
        let start = seconds(player.currentTime()) ?? 0
        let startUptime = ProcessInfo.processInfo.systemUptime
        player.play()
        if queueMode { player.rate = 1 }

        var samples: [[String: Any]] = []
        var advanced = false
        for _ in 0..<16 {
            try await Task.sleep(nanoseconds: 500_000_000)
            let position = seconds(player.currentTime())
            var sample: [String: Any] = [
                "elapsedS": ProcessInfo.processInfo.systemUptime - startUptime,
                "rate": player.rate, "timeControlStatus": player.timeControlStatus.rawValue,
                "playerStatus": player.status.rawValue, "itemStatus": item.status.rawValue,
                "bufferEmpty": item.isPlaybackBufferEmpty,
                "likelyToKeepUp": item.isPlaybackLikelyToKeepUp,
                "foreground": UIApplication.shared.applicationState == .active,
            ]
            if let position { sample["seconds"] = position }
            if let reason = player.reasonForWaitingToPlay { sample["waitingReason"] = reason.rawValue }
            if let error = errorInfo(player.error) { sample["playerError"] = error }
            if let error = errorInfo(item.error) { sample["itemError"] = error }
            samples.append(sample)
            if let position, position - start >= 1 {
                advanced = true
                break
            }
            if player.status == .failed || item.status == .failed { break }
        }
        player.pause()
        report["samples"] = samples
        report["outcome"] = advanced ? "advanced" : "did-not-advance"
        try? session.setActive(false)
    } catch {
        report["outcome"] = "setup-error"
        if let error = errorInfo(error) { report["error"] = error }
    }

    do {
        let caches = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask,
                                                 appropriateFor: nil, create: true)
        let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: caches.appendingPathComponent("audio-clock-\(mode).json"), options: .atomic)
        return "\(mode): \(report["outcome"] ?? "setup-error")"
    } catch {
        NSLog("Audio-clock evidence could not be written: %@", error.localizedDescription)
        return "\(mode): setup-error"
    }
}
