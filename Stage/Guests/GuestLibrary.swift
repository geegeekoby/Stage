import UIKit
import ZIPFoundation
import Zsign

struct GuestApp: Codable, Hashable {
    /// Unique per import. Older imports (one per bundle ID) use their bundle ID;
    /// another copy of an app already imported gets "<bundle ID>~2", "~3" and so on.
    /// Names the app's folder and its own data container.
    var id: String
    var bundleID: String
    var name: String
    var version: String
    var folder: String
    var prepared: Bool
    var supported: Bool

    enum CodingKeys: String, CodingKey {
        case id, bundleID, name, version, folder, prepared, supported
    }
}

extension GuestApp {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        bundleID = try container.decode(String.self, forKey: .bundleID)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? bundleID
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? bundleID
        version = try container.decodeIfPresent(String.self, forKey: .version) ?? ""
        folder = try container.decode(String.self, forKey: .folder)
        prepared = try container.decodeIfPresent(Bool.self, forKey: .prepared) ?? false
        // Every app gets a start attempt now (UIKit or SwiftUI App lifecycle);
        // a real failure is reported when it's opened.
        supported = true
    }
}

/// Imported apps: unzipped into Stage's private storage, then "prepared"
/// (executable patched into a loadable library and re-signed with the user's
/// certificate) so they can run inside a stage.
final class GuestLibrary {
    static let needsReprepare = Notification.Name("StageGuestNeedsReprepare")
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
    func dataURL(_ app: GuestApp) -> URL { Paths.guestData.appendingPathComponent(app.id, isDirectory: true) }

    /// A new id for another import of bundleID: never one already in the library
    /// or on disk, so an import can't overwrite an existing guest or its data.
    private func newID(for bundleID: String) -> String {
        lock.lock()
        let taken = Set(apps.map { $0.id })
        lock.unlock()
        let fileManager = FileManager.default
        func free(_ id: String) -> Bool {
            !taken.contains(id)
                && !fileManager.fileExists(atPath: Paths.guests.appendingPathComponent(id).path)
                && !fileManager.fileExists(atPath: Paths.guestData.appendingPathComponent(id).path)
        }
        if free(bundleID) { return bundleID }
        var number = 2
        while !free("\(bundleID)~\(number)") { number += 1 }
        return "\(bundleID)~\(number)"
    }

    /// The library id of a runtime guest.
    func appID(for guest: STGuest) -> String? {
        runtimeGuests.first(where: { $0.value === guest })?.key
    }

    /// Another imported copy of the same app that's already running. iOS can only
    /// load one copy of an executable per launch of Stage.
    func runningCopy(of app: GuestApp) -> GuestApp? {
        apps.first { $0.id != app.id && $0.bundleID == app.bundleID && runtimeGuests[$0.id]?.launched == true }
    }

    func importIPA(from url: URL) throws -> GuestApp {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let fileManager = FileManager.default
        let work = Paths.guests.appendingPathComponent(".import-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: work) }

        StageLog.durable("Import: unzipping \(url.lastPathComponent) to disk")
        try fileManager.unzipItem(at: url, to: work)
        StageLog.durable("Import: unzipped \(url.lastPathComponent)")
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
        let executableURL = appURL.appendingPathComponent(executable)
        let machInfo = try STMachO.inspect(path: executableURL.path)
        if machInfo.encrypted {
            throw StageError("\(name) is still encrypted (straight from the App Store). Import a decrypted IPA instead.")
        }

        // Each import gets its own folder and data container; an existing guest is never replaced.
        let id = newID(for: bundleID)
        let copies = apps.filter { $0.bundleID == bundleID }.count
        let destination = Paths.guests.appendingPathComponent(id, isDirectory: true)
        try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
        try fileManager.moveItem(at: appURL, to: destination.appendingPathComponent(appName, isDirectory: true))
        try? fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destination.appendingPathComponent(appName).appendingPathComponent(executable).path)
        GuestLibrary.removeUnstageable(in: destination.appendingPathComponent(appName, isDirectory: true))

        let app = GuestApp(id: id,
                           bundleID: bundleID,
                           name: copies > 0 ? "\(name) (\(copies + 1))" : name,
                           version: info["CFBundleShortVersionString"] as? String ?? "",
                           folder: "\(id)/\(appName)",
                           prepared: false,
                           supported: true)
        update { apps in
            apps.removeAll { $0.id == id }
            apps.append(app)
        }
        icons[id] = nil
        let lifecycle = machInfo.importsSwiftUIAppMain ? "SwiftUI App" : (machInfo.importsUIApplicationMain ? "UIKit" : "unknown")
        StageLog.write("Imported \(bundleID) \(app.version) as \(id) (lifecycle: \(lifecycle), UIApplicationMain: \(machInfo.importsUIApplicationMain), SwiftUI App.main: \(machInfo.importsSwiftUIAppMain))")
        return app
    }

    /// Extensions, watch apps and App Clips can't run inside a stage, and they'd only slow signing down.
    static func removeUnstageable(in bundle: URL) {
        let fileManager = FileManager.default
        for leftover in ["PlugIns", "Extensions", "Watch", "WatchKitSupport", "WatchKitSupport2", "com.apple.WatchPlaceholder", "AppClips", "SC_Info", "_CodeSignature"] {
            let url = bundle.appendingPathComponent(leftover)
            if fileManager.fileExists(atPath: url.path) {
                try? fileManager.removeItem(at: url)
            }
        }
    }

    /// Runs prepare on its own thread with a 32 MB stack (GCD threads only get
    /// 512 KB, and zsign recurses through big bundles). Progress and completion
    /// arrive on the main thread.
    func prepareInBackground(_ app: GuestApp, password: String, progress: @escaping (Double, String) -> Void, completion: @escaping (Error?) -> Void) {
        let thread = Thread {
            STCrashGuard.enableAltStackOnCurrentThread()
            var failure: Error?
            do {
                try self.prepare(app, password: password) { fraction, step in
                    DispatchQueue.main.async { progress(fraction, step) }
                }
            } catch {
                failure = error
                StageLog.durable("Prepare \(app.bundleID) failed: \(error.localizedDescription)")
            }
            STCrashGuard.setStep("idle")
            DispatchQueue.main.async { completion(failure) }
        }
        thread.name = "Stage prepare"
        thread.stackSize = 32 << 20
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    /// Patches the executable and re-signs the whole app with the user's certificate
    /// and Stage's own provisioning profile. Call it off the main thread.
    func prepare(_ app: GuestApp, password: String, progress: @escaping (Double, String) -> Void = { _, _ in }) throws {
        StageLog.durable("Prepare \(app.bundleID) \(app.version): start")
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
        progress(0.02, "removing extensions")
        StageLog.durable("Prepare \(app.bundleID): removing extensions and watch apps")
        GuestLibrary.removeUnstageable(in: bundle)
        StageLog.durable("Prepare \(app.bundleID): removed extensions")

        let executablePath = bundle.appendingPathComponent(executable).path
        progress(0.05, "patching")
        StageLog.durable("Prepare \(app.bundleID): patching \(executable) in place")
        try STMachO.patch(path: executablePath)
        let cleared = STCodeSign.clearPIE(inBundleAtPath: bundle.path)
        if !cleared.isEmpty { StageLog.durable("Prepare \(app.bundleID): cleared MH_PIE on \(cleared.joined(separator: ", "))") }
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executablePath)
        StageLog.durable("Prepare \(app.bundleID): patched")

        // Count what zsign will sign, so its own log lines can drive real progress.
        var total = 1
        if let walker = FileManager.default.enumerator(at: bundle, includingPropertiesForKeys: nil) {
            for case let url as URL in walker {
                let ext = url.pathExtension
                if ext == "framework" || ext == "dylib" || ext == "appex" || ext == "bundle" && FileManager.default.fileExists(atPath: url.appendingPathComponent("_CodeSignature").path) { total += 1 }
            }
        }
        StageLog.durable("Prepare \(app.bundleID): signing \(total) items with zsign")
        progress(0.1, "signing")

        let capture = ZsignOutputCapture { line in
            StageLog.durable("zsign: \(line)")
        } onItem: { done in
            progress(min(0.1 + 0.88 * Double(done) / Double(total), 0.98), "signing \(min(done, total))/\(total)")
        }
        capture.start()
        // zsign calls its completion block unconditionally, so it must never be nil
        // (a nil block is a NULL call and crashes Stage). That was 0.1.3's crash.
        var signed = Zsign.sign(appPath: bundle.path,
                                provisionPath: profile.path,
                                p12Path: CertificateStore.shared.p12URL.path,
                                p12Password: password,
                                entitlementsPath: "",
                                removeProvision: false,
                                completion: { _ in })
        capture.stop()
        StageLog.durable("Prepare \(app.bundleID): zsign returned \(signed)")
        // LiveContainer #1794: iOS rejects a signature whose LC_CODE_SIGNATURE
        // doesn't reach the end of the file. Changing that command changes signed
        // bytes, so repair first and sign once more.
        if signed, STCodeSign.repairBinary(atPath: executablePath).contains(where: { $0.hasPrefix("extended") }) {
            StageLog.durable("Prepare \(app.bundleID): LC_CODE_SIGNATURE didn't reach the end of the file; fixed it and signing again")
            capture.start()
            signed = Zsign.sign(appPath: bundle.path, provisionPath: profile.path, p12Path: CertificateStore.shared.p12URL.path,
                                p12Password: password, entitlementsPath: "", removeProvision: false, completion: { _ in })
            capture.stop()
            StageLog.durable("Prepare \(app.bundleID): second zsign returned \(signed)")
        }
        GuestLibrary.logSignatureDiagnosis(for: app, password: password)
        guard signed else {
            throw StageError("Signing failed. Make sure this is the certificate Assign used to install Stage, and that the password is right. Details are in View log.")
        }
        update { apps in
            if let index = apps.firstIndex(where: { $0.id == app.id }) { apps[index].prepared = true }
        }
        progress(1, "done")
        StageLog.durable("Prepared \(app.bundleID)")
    }

    /// Writes what Stage can tell about its own signature, the imported certificate
    /// and the guest's signature, so a failed load can be explained from the log.
    @discardableResult
    static func logSignatureDiagnosis(for app: GuestApp?, password: String?) -> String? {
        let own = Bundle.main.executablePath.flatMap { STCodeSign.inspectBinary(atPath: $0) } ?? [:]
        let ownSHA = own["leafSHA1"] as? String
        StageLog.durable("Signature check: Stage itself: cert \(ownSHA ?? "none") \(own["leafName"] as? String ?? "") team \(own["teamID"] as? String ?? "?") cms \(own["cms"] ?? "?")")
        var p12SHA: String?
        if let password = password, CertificateStore.shared.hasCertificate, let p12 = STCodeSign.inspectP12(atPath: CertificateStore.shared.p12URL.path, password: password) {
            p12SHA = p12["sha1"] as? String
            StageLog.durable("Signature check: imported .p12: cert \(p12SHA ?? "none") \(p12["name"] as? String ?? "")")
        } else {
            StageLog.durable("Signature check: imported .p12: not unlocked this session, can't compare")
        }
        var problem: String?
        if let ownSHA = ownSHA, let p12SHA = p12SHA, ownSHA != p12SHA {
            problem = "Stage itself is signed with \(own["leafName"] as? String ?? "another certificate"), but the certificate imported into Stage is \(CertificateStore.shared.summary ?? "a different one"). iOS only lets Stage load apps signed with the same certificate it was installed with."
            StageLog.durable("Signature check: MISMATCH between Stage's certificate and the imported .p12")
        } else if ownSHA != nil && p12SHA != nil {
            StageLog.durable("Signature check: Stage and the imported .p12 use the same certificate")
        }
        if let app = app {
            let bundle = GuestLibrary.shared.bundleURL(app)
            let executable = ((NSDictionary(contentsOf: bundle.appendingPathComponent("Info.plist")) as? [String: Any])?["CFBundleExecutable"] as? String) ?? ""
            let guest = STCodeSign.inspectBinary(atPath: bundle.appendingPathComponent(executable).path) ?? [:]
            let guestSHA = guest["leafSHA1"] as? String
            StageLog.durable("Signature check: \(app.bundleID): filetype \(guest["filetype"] ?? "?") flags \(guest["flags"] ?? "?") pie \(guest["pie"] ?? "?") signature \(guest["signatureOffset"] ?? "?")+\(guest["signatureSize"] ?? "?") end \(guest["signatureEnd"] ?? "?") slice end \(guest["sliceEnd"] ?? "?") cms \(guest["cms"] ?? "?") cert \(guestSHA ?? "none") team \(guest["teamID"] as? String ?? "?") id \(guest["identifier"] as? String ?? "?")")
            if let ownSHA = ownSHA, let guestSHA = guestSHA, ownSHA != guestSHA {
                problem = problem ?? "\(app.name) is signed with a different certificate from Stage itself. Prepare it again with the certificate Stage was installed with."
                StageLog.durable("Signature check: MISMATCH between Stage's certificate and \(app.bundleID)")
            }
            if (guest["cms"] as? Bool) == false {
                problem = problem ?? "\(app.name)'s signature has no certificate attached, so signing didn't finish properly. Prepare it again."
            }
        }
        return problem
    }

    /// True if this prepared guest was made by an older Stage that left MH_PIE on.
    func needsRepair(_ app: GuestApp) -> Bool {
        let bundle = bundleURL(app)
        let executable = ((NSDictionary(contentsOf: bundle.appendingPathComponent("Info.plist")) as? [String: Any])?["CFBundleExecutable"] as? String) ?? ""
        return (STCodeSign.inspectBinary(atPath: bundle.appendingPathComponent(executable).path)?["pie"] as? Bool) == true
    }

    func remove(_ app: GuestApp) {
        try? FileManager.default.removeItem(at: Paths.guests.appendingPathComponent(app.id, isDirectory: true))
        try? FileManager.default.removeItem(at: dataURL(app))
        icons[app.id] = nil
        update { apps in apps.removeAll { $0.id == app.id } }
    }

    func runtimeGuest(for app: GuestApp) -> STGuest {
        if let guest = runtimeGuests[app.id] { return guest }
        let guest = STGuest(bundlePath: bundleURL(app).path, dataPath: dataURL(app).path)
        runtimeGuests[app.id] = guest
        return guest
    }

    func icon(for app: GuestApp) -> UIImage? {
        if let cached = icons[app.id] { return cached }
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
                icons[app.id] = image
                return image
            }
            for suffix in ["@3x.png", "@2x.png", ".png"] {
                if let image = UIImage(contentsOfFile: url.appendingPathComponent(name + suffix).path) {
                    icons[app.id] = image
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

/// Sends zsign's printf output (stdout and stderr) to Stage's log line by line,
/// while signing runs, and counts the bundles and files it signs.
final class ZsignOutputCapture {
    private let onLine: (String) -> Void
    private let onItem: (Int) -> Void
    private let pipe = Pipe()
    private var savedOut: Int32 = -1
    private var savedErr: Int32 = -1
    private var partial = ""
    private var items = 0
    private let lock = NSLock()

    init(onLine: @escaping (String) -> Void, onItem: @escaping (Int) -> Void) {
        self.onLine = onLine
        self.onItem = onItem
    }

    func start() {
        fflush(stdout)
        fflush(stderr)
        savedOut = dup(STDOUT_FILENO)
        savedErr = dup(STDERR_FILENO)
        let writer = pipe.fileHandleForWriting.fileDescriptor
        guard savedOut >= 0, savedErr >= 0, dup2(writer, STDOUT_FILENO) >= 0, dup2(writer, STDERR_FILENO) >= 0 else {
            restore()
            return
        }
        setvbuf(stdout, nil, _IOLBF, 0)
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.consume(handle.availableData)
        }
    }

    func stop() {
        restore()
        try? pipe.fileHandleForWriting.close()
        Thread.sleep(forTimeInterval: 0.2)
        pipe.fileHandleForReading.readabilityHandler = nil
        lock.lock()
        let rest = partial
        partial = ""
        lock.unlock()
        if !rest.isEmpty { onLine(rest) }
    }

    private func restore() {
        fflush(stdout)
        fflush(stderr)
        if savedOut >= 0 { dup2(savedOut, STDOUT_FILENO); close(savedOut); savedOut = -1 }
        if savedErr >= 0 { dup2(savedErr, STDERR_FILENO); close(savedErr); savedErr = -1 }
    }

    private func consume(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.lock()
        partial += String(decoding: data, as: UTF8.self)
        var lines: [String] = []
        while let range = partial.range(of: "\n") {
            lines.append(String(partial[..<range.lowerBound]))
            partial.removeSubrange(..<range.upperBound)
        }
        lock.unlock()
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            onLine(line)
            if line.contains(">>> SignFolder") || line.contains(">>> SignFile") {
                items += 1
                onItem(items)
            }
        }
    }
}
