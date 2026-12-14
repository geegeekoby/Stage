import UIKit
import ZIPFoundation
import Zsign

struct GuestApp: Codable, Hashable {
    var bundleID: String
    var name: String
    var version: String
    var folder: String
    var prepared: Bool
    var supported: Bool
}

/// Imported apps: unzipped into Stage's private storage, then "prepared"
/// (executable patched into a loadable library and re-signed with the user's
/// certificate) so they can run inside a stage.
final class GuestLibrary {
    static let shared = GuestLibrary()
    static let didChange = Notification.Name("StageGuestLibraryDidChange")

    private(set) var apps: [GuestApp] = []
    private var runtimeGuests: [String: STGuest] = [:]
    private var icons: [String: UIImage] = [:]
    private let lock = NSLock()

    private var indexURL: URL { Paths.guests.appendingPathComponent("library.json") }

    init() {
        if let data = try? Data(contentsOf: indexURL), let saved = try? JSONDecoder().decode([GuestApp].self, from: data) {
            apps = saved
        }
    }

    func bundleURL(_ app: GuestApp) -> URL { Paths.guests.appendingPathComponent(app.folder, isDirectory: true) }
    func dataURL(_ app: GuestApp) -> URL { Paths.guestData.appendingPathComponent(app.bundleID, isDirectory: true) }

    func importIPA(from url: URL) throws -> GuestApp {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let fileManager = FileManager.default
        let work = Paths.guests.appendingPathComponent(".import-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: work) }

        try fileManager.unzipItem(at: url, to: work)
        let payload = work.appendingPathComponent("Payload", isDirectory: true)
        guard let appName = (try? fileManager.contentsOfDirectory(atPath: payload.path))?.first(where: { $0.hasSuffix(".app") }) else {
            throw StageError("That file doesn't contain an app (no Payload/*.app inside).")
        }
        let appURL = payload.appendingPathComponent(appName, isDirectory: true)
        guard let info = NSDictionary(contentsOf: appURL.appendingPathComponent("Info.plist")) as? [String: Any],
              let bundleID = info["CFBundleIdentifier"] as? String,
              let executable = info["CFBundleExecutable"] as? String else {
            throw StageError("The app's Info.plist is missing or damaged.")
        }
        let name = info["CFBundleDisplayName"] as? String ?? info["CFBundleName"] as? String ?? bundleID
        if runtimeGuests[bundleID]?.launched == true {
            throw StageError("\(name) is running in a stage. Close Stage fully, reopen it, then import again.")
        }
        let executableURL = appURL.appendingPathComponent(executable)
        let machInfo = try STMachO.inspect(path: executableURL.path)
        if machInfo.encrypted {
            throw StageError("\(name) is still encrypted (straight from the App Store). Import a decrypted IPA instead.")
        }

        let destination = Paths.guests.appendingPathComponent(bundleID, isDirectory: true)
        try? fileManager.removeItem(at: destination)
        try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
        try fileManager.moveItem(at: appURL, to: destination.appendingPathComponent(appName, isDirectory: true))
        try? fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destination.appendingPathComponent(appName).appendingPathComponent(executable).path)

        let app = GuestApp(bundleID: bundleID,
                           name: name,
                           version: info["CFBundleShortVersionString"] as? String ?? "",
                           folder: "\(bundleID)/\(appName)",
                           prepared: false,
                           supported: machInfo.importsUIApplicationMain)
        update { apps in
            apps.removeAll { $0.bundleID == bundleID }
            apps.append(app)
        }
        icons[bundleID] = nil
        StageLog.write("Imported \(bundleID) \(app.version) (UIApplicationMain: \(machInfo.importsUIApplicationMain))")
        return app
    }

    /// Patches the executable and re-signs the whole app with the user's certificate
    /// and Stage's own provisioning profile. Runs off the main thread.
    func prepare(_ app: GuestApp, password: String) throws {
        guard CertificateStore.shared.hasCertificate else {
            throw StageError("Import your signing certificate (.p12 from Assign) first.")
        }
        guard let profile = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision") else {
            throw StageError("Stage has no signing profile. Install Stage with Assign, then try again.")
        }
        let bundle = bundleURL(app)
        guard let info = NSDictionary(contentsOf: bundle.appendingPathComponent("Info.plist")) as? [String: Any],
              let executable = info["CFBundleExecutable"] as? String else {
            throw StageError("The app's Info.plist is missing.")
        }
        let fileManager = FileManager.default
        // Extensions and watch apps can't run inside a stage, and they'd only slow signing down.
        for leftover in ["PlugIns", "Extensions", "Watch", "WatchKitSupport", "WatchKitSupport2", "com.apple.WatchPlaceholder", "SC_Info"] {
            try? fileManager.removeItem(at: bundle.appendingPathComponent(leftover))
        }
        let executablePath = bundle.appendingPathComponent(executable).path
        try STMachO.patch(path: executablePath)
        try? fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executablePath)
        StageLog.write("Patched \(app.bundleID); signing")

        let signed = Zsign.sign(appPath: bundle.path,
                                provisionPath: profile.path,
                                p12Path: CertificateStore.shared.p12URL.path,
                                p12Password: password,
                                entitlementsPath: "",
                                removeProvision: false)
        guard signed else {
            StageLog.write("Signing \(app.bundleID) failed")
            throw StageError("Signing failed. Make sure this is the certificate Assign used to install Stage, and that the password is right.")
        }
        update { apps in
            if let index = apps.firstIndex(where: { $0.bundleID == app.bundleID }) { apps[index].prepared = true }
        }
        StageLog.write("Prepared \(app.bundleID)")
    }

    func remove(_ app: GuestApp) {
        try? FileManager.default.removeItem(at: Paths.guests.appendingPathComponent(app.bundleID, isDirectory: true))
        try? FileManager.default.removeItem(at: dataURL(app))
        icons[app.bundleID] = nil
        update { apps in apps.removeAll { $0.bundleID == app.bundleID } }
    }

    func runtimeGuest(for app: GuestApp) -> STGuest {
        if let guest = runtimeGuests[app.bundleID] { return guest }
        let guest = STGuest(bundlePath: bundleURL(app).path, dataPath: dataURL(app).path)
        runtimeGuests[app.bundleID] = guest
        return guest
    }

    func icon(for app: GuestApp) -> UIImage? {
        if let cached = icons[app.bundleID] { return cached }
        let url = bundleURL(app)
        guard let info = NSDictionary(contentsOf: url.appendingPathComponent("Info.plist")) as? [String: Any] else { return nil }
        let bundle = Bundle(url: url)
        var names: [String] = []
        if let iconsInfo = info["CFBundleIcons"] as? [String: Any], let primary = iconsInfo["CFBundlePrimaryIcon"] as? [String: Any] {
            if let name = primary["CFBundleIconName"] as? String { names.append(name) }
            if let files = primary["CFBundleIconFiles"] as? [String] { names.append(contentsOf: files.reversed()) }
        }
        if let files = info["CFBundleIconFiles"] as? [String] { names.append(contentsOf: files.reversed()) }
        for name in names {
            if let bundle = bundle, let image = UIImage(named: name, in: bundle, compatibleWith: nil) {
                icons[app.bundleID] = image
                return image
            }
            for suffix in ["@3x.png", "@2x.png", ".png"] {
                if let image = UIImage(contentsOfFile: url.appendingPathComponent(name + suffix).path) {
                    icons[app.bundleID] = image
                    return image
                }
            }
        }
        return nil
    }

    private func update(_ change: (inout [GuestApp]) -> Void) {
        lock.lock()
        change(&apps)
        let snapshot = apps
        lock.unlock()
        if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: indexURL, options: .atomic) }
        DispatchQueue.main.async { NotificationCenter.default.post(name: GuestLibrary.didChange, object: nil) }
    }
}
