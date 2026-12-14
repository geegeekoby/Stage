import Foundation
import Security

/// The signing certificate Stage uses to re-sign imported apps. It must be the
/// same certificate Assign used to install Stage, so iOS lets Stage load the code.
/// The .p12 file is kept in Stage's private storage. Its password is held in
/// memory only, for this session, and is never written to disk or logged.
final class CertificateStore {
    static let shared = CertificateStore()

    var p12URL: URL { Paths.support.appendingPathComponent("signing.p12") }
    var hasCertificate: Bool { FileManager.default.fileExists(atPath: p12URL.path) }
    private(set) var sessionPassword: String?
    var summary: String? { UserDefaults.standard.string(forKey: "stage.certificateSummary") }

    @discardableResult
    func importP12(data: Data, password: String) throws -> String {
        let summary = try validate(data: data, password: password)
        try data.write(to: p12URL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        UserDefaults.standard.set(summary, forKey: "stage.certificateSummary")
        sessionPassword = password
        return summary
    }

    func unlock(password: String) throws {
        let data = try Data(contentsOf: p12URL)
        _ = try validate(data: data, password: password)
        sessionPassword = password
    }

    func remove() {
        try? FileManager.default.removeItem(at: p12URL)
        UserDefaults.standard.removeObject(forKey: "stage.certificateSummary")
        sessionPassword = nil
    }

    private func validate(data: Data, password: String) throws -> String {
        var items: CFArray?
        let options = [kSecImportExportPassphrase as String: password] as CFDictionary
        let status = SecPKCS12Import(data as CFData, options, &items)
        if status == errSecAuthFailed { throw StageError("That password doesn't unlock this certificate.") }
        guard status == errSecSuccess, let list = items as? [[String: Any]], let first = list.first else {
            throw StageError("Stage couldn't read that certificate (error \(status)).")
        }
        if let value = first[kSecImportItemIdentity as String] {
            let identity = value as! SecIdentity
            var certificate: SecCertificate?
            if SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess, let certificate = certificate,
               let name = SecCertificateCopySubjectSummary(certificate) as String? {
                return name
            }
        }
        return "Signing certificate"
    }
}
