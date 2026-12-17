import UIKit
import SwiftUI

/// Starts guests built on SwiftUI's App lifecycle (an @main struct that conforms to
/// App, with no UIApplicationDelegate class of its own).
///
/// The runtime runs the guest's real entry point (LC_MAIN). Its main() calls
/// SwiftUI's App.main(), which Stage rebinds inside the guest's images, so instead
/// of SwiftUI taking over the process Stage gets the guest's App type back. Here
/// Stage creates that App, runs its UIApplicationDelegateAdaptor delegate if it has
/// one, finds the content of its window scene (the WindowGroup's view) and hosts it
/// in a window on Stage's own window scene.
enum SwiftUIGuestHost {
    static func install() {
        STGuestRuntime.shared.swiftUIAppStarter = { guest, metadata, witness, scene, failure in
            var windows: [UIWindow]?
            MainActor.assumeIsolated {
                windows = start(guest: guest, metadata: metadata, witness: witness, scene: scene, failure: failure)
            }
            return windows
        }
    }

    @MainActor
    private static func start(guest: STGuest, metadata: UnsafeRawPointer, witness: UnsafeRawPointer, scene: UIWindowScene, failure: NSMutableString) -> [UIWindow]? {
        // An existential metatype (any App.Type) is laid out as the type's metadata
        // followed by its App witness table, exactly what App.main() was handed.
        let appType = unsafeBitCast((metadata, witness), to: (any App.Type).self)
        StageLog.write("\(guest.bundleIdentifier): SwiftUI App type \(String(reflecting: appType))")
        STCrashGuard.setStep("starting SwiftUI app \(guest.bundleIdentifier)")
        defer { STCrashGuard.setStep("idle") }
        return run(appType, guest: guest, scene: scene, failure: failure)
    }

    @MainActor
    private static func run<A: App>(_ type: A.Type, guest: STGuest, scene: UIWindowScene, failure: NSMutableString) -> [UIWindow]? {
        let app = A()
        StageLog.write("\(guest.bundleIdentifier): created \(String(reflecting: A.self))")

        if let delegateClass = adaptorDelegateClass(in: app) {
            StageLog.write("\(guest.bundleIdentifier): UIApplicationDelegateAdaptor \(NSStringFromClass(delegateClass))")
            let delegate = delegateClass.init()
            guest.appDelegate = delegate
            if let appDelegate = delegate as? UIApplicationDelegate {
                let application = UIApplication.shared
                _ = appDelegate.application?(application, willFinishLaunchingWithOptions: [:])
                _ = appDelegate.application?(application, didFinishLaunchingWithOptions: [:])
            }
        }

        let body = app.body
        let sceneType = String(reflecting: Swift.type(of: body))
        StageLog.write("\(guest.bundleIdentifier): scene \(sceneType)")
        guard let content = firstView(in: body, depth: 0) else {
            failure.append("Stage couldn't find a window in the app's SwiftUI scene (\(sceneType)).")
            return nil
        }
        StageLog.write("\(guest.bundleIdentifier): hosting \(content.1)")

        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: content.0)
        window.isHidden = false
        return [window]
    }

    /// The class named by an @UIApplicationDelegateAdaptor property on the App struct.
    private static func adaptorDelegateClass(in app: Any) -> NSObject.Type? {
        for child in Mirror(reflecting: app).children {
            let typeName = String(reflecting: Swift.type(of: child.value))
            guard typeName.contains("UIApplicationDelegateAdaptor<"), typeName.hasSuffix(">"),
                  let open = typeName.firstIndex(of: "<") else { continue }
            let inner = String(typeName[typeName.index(after: open)..<typeName.index(before: typeName.endIndex)])
            if let cls = NSClassFromString(inner) as? NSObject.Type { return cls }
            StageLog.write("SwiftUI guest: delegate class \(inner) not found")
        }
        return nil
    }

    /// Depth-first search of the scene (WindowGroup, scene modifiers, groups of
    /// scenes) for the first SwiftUI view, which is the window's content.
    @MainActor
    private static func firstView(in value: Any, depth: Int) -> (AnyView, String)? {
        if let view = value as? any View {
            return (AnyView(view), String(reflecting: Swift.type(of: value)))
        }
        guard depth < 10 else { return nil }
        for child in Mirror(reflecting: value).children {
            if let found = firstView(in: child.value, depth: depth + 1) { return found }
        }
        return nil
    }
}
