import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        STCrashGuard.install(withLogPath: StageLog.fileURL.path)
        NSSetUncaughtExceptionHandler { exception in
            STCrashGuard.setStep("uncaught exception \(exception.name.rawValue)")
            let stack = exception.callStackSymbols.prefix(30).joined(separator: "\n")
            StageLog.writeNow("Uncaught exception \(exception.name.rawValue): \(exception.reason ?? "")\n\(stack)")
        }
        StageLog.write("Stage \(AppInfo.version) started")
        return true
    }

    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: "Stage", sessionRole: connectingSceneSession.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }
}
