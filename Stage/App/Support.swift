import UIKit

enum Brand {
    static let accent = UIColor(red: 1.0, green: 0.42, blue: 0.29, alpha: 1)
    static let accentDeep = UIColor(red: 0.42, green: 0.20, blue: 0.85, alpha: 1)
    static let chip = UIColor(red: 0.12, green: 0.11, blue: 0.19, alpha: 1)
}

enum AppInfo {
    static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }
}

enum Paths {
    static let support: URL = {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Stage", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()
    static var guests: URL { folder("Guests") }
    static var guestData: URL { folder("GuestData") }

    private static func folder(_ name: String) -> URL {
        let url = support.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

enum Acknowledgements {
    static var text: String {
        guard let url = Bundle.main.url(forResource: "Acknowledgements", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return text
    }
}

enum StageLog {
    private static let queue = DispatchQueue(label: "com.geegeekoby.stage.log")
    private static var lines: [String] = []
    private static let formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .current
        return formatter
    }()

    static var fileURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("stage-log.txt")
    }

    static func write(_ message: String) {
        let date = Date()
        queue.async { append(message, date: date) }
    }

    static func writeNow(_ message: String) {
        let date = Date()
        queue.sync { append(message, date: date) }
    }

    /// Writes the line and fsyncs it before returning, and records it as the
    /// current step for the crash guard, so a crash shows exactly where it stopped.
    static func durable(_ message: String) {
        let date = Date()
        STCrashGuard.setStep(message)
        queue.sync {
            let line = "\(formatter.string(from: date)) \(message)\n"
            lines.append(line)
            if lines.count > 400 { lines.removeFirst(lines.count - 400) }
            let fd = open(fileURL.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
            guard fd >= 0 else { return }
            line.utf8CString.withUnsafeBufferPointer { buffer in
                _ = Darwin.write(fd, buffer.baseAddress, max(buffer.count - 1, 0))
            }
            fsync(fd)
            close(fd)
        }
    }

    static func snapshot() -> String {
        queue.sync { lines.joined() }
    }

    private static func append(_ message: String, date: Date) {
        let line = "\(formatter.string(from: date)) \(message)\n"
        lines.append(line)
        if lines.count > 400 { lines.removeFirst(lines.count - 400) }
        guard let data = line.data(using: .utf8) else { return }
        let url = fileURL
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }
}

struct StageError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

extension UIImage {
    func stageThumbnail(side: CGFloat) -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side))
        return renderer.image { _ in
            let rect = CGRect(x: 0, y: 0, width: side, height: side)
            UIBezierPath(roundedRect: rect, cornerRadius: side * 0.225).addClip()
            draw(in: rect)
        }
    }
}
