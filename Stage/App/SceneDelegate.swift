import UIKit

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        STGuestRuntime.shared.logHandler = { line in StageLog.write(line) }
        STGuestRuntime.shared.install(hostScene: windowScene, options: connectionOptions)
        SwiftUIGuestHost.install()
        StageManager.shared.attach(scene: windowScene)

        let window = HostMainWindow(windowScene: windowScene)
        window.tintColor = Brand.accent
        window.rootViewController = StageNavigationController(rootViewController: LibraryViewController())
        window.makeKeyAndVisible()
        self.window = window
        StageManager.shared.installHotCorner(on: window)

        IncomingFiles.receive(connectionOptions.urlContexts.map { $0.url })
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        IncomingFiles.receive(URLContexts.map { $0.url })
    }

    func sceneWillEnterForeground(_ scene: UIScene) { STGuestRuntime.shared.forwardLifecycle("foreground") }
    func sceneDidBecomeActive(_ scene: UIScene) { STGuestRuntime.shared.forwardLifecycle("active") }
    func sceneWillResignActive(_ scene: UIScene) { STGuestRuntime.shared.forwardLifecycle("resign") }
    func sceneDidEnterBackground(_ scene: UIScene) { STGuestRuntime.shared.forwardLifecycle("background") }
}

/// Files handed to Stage from the share sheet ("Open in Stage") or Files.
enum IncomingFiles {
    static let notification = Notification.Name("StageIncomingFiles")
    private static var pending: [URL] = []

    static func receive(_ urls: [URL]) {
        let files = urls.filter { $0.isFileURL }
        guard !files.isEmpty else { return }
        pending.append(contentsOf: files)
        NotificationCenter.default.post(name: notification, object: nil)
    }

    static func drain() -> [URL] {
        let files = pending
        pending.removeAll()
        return files
    }
}
