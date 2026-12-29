import Foundation
import OSLog

public final class DiagnosticsLogger: @unchecked Sendable {
    public static let shared = DiagnosticsLogger()

    public let logFileURL: URL
    private let osLogger = Logger(subsystem: "com.autopower.app", category: "runtime")
    private let queue = DispatchQueue(label: "com.autopower.logger", qos: .utility)
    private let maxBytes: UInt64 = 512 * 1024 // 512 KB
    private let dateFormatter: ISO8601DateFormatter

    public init(logDirectory: URL? = nil) {
        let baseDir: URL
        if let logDirectory {
            baseDir = logDirectory
        } else {
            let libraryLogs = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library")
            baseDir = libraryLogs.appendingPathComponent("Logs/AutoPower", isDirectory: true)
        }
        self.logFileURL = baseDir.appendingPathComponent("autopower.log")
        self.dateFormatter = ISO8601DateFormatter()
        self.dateFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    }

    public func info(_ message: String) {
        osLogger.info("\(message, privacy: .public)")
        appendToFile(level: "INFO", message: message)
    }

    public func warning(_ message: String) {
        osLogger.warning("\(message, privacy: .public)")
        appendToFile(level: "WARN", message: message)
    }

    public func error(_ message: String) {
        osLogger.error("\(message, privacy: .public)")
        appendToFile(level: "ERROR", message: message)
    }

    private func appendToFile(level: String, message: String) {
        queue.async { [weak self] in
            guard let self else { return }
            let fm = FileManager.default
            let dir = self.logFileURL.deletingLastPathComponent()
            do {
                if !fm.fileExists(atPath: dir.path) {
                    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                }
                self.rotateIfNeeded(fileManager: fm)
                let timestamp = self.dateFormatter.string(from: Date())
                let line = "[\(timestamp)] [\(level)] \(message)\n"
                guard let data = line.data(using: .utf8) else { return }

                if fm.fileExists(atPath: self.logFileURL.path) {
                    let handle = try FileHandle(forWritingTo: self.logFileURL)
                    defer { try? handle.close() }
                    try handle.seekToEnd()
                    try handle.write(contentsOf: data)
                } else {
                    try data.write(to: self.logFileURL, options: .atomic)
                }
            } catch {
                self.osLogger.error("Failed writing diagnostic log: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func rotateIfNeeded(fileManager: FileManager) {
        guard let attrs = try? fileManager.attributesOfItem(atPath: logFileURL.path),
              let size = attrs[.size] as? UInt64,
              size >= maxBytes else {
            return
        }
        let backupURL = logFileURL.deletingPathExtension().appendingPathExtension("previous.log")
        try? fileManager.removeItem(at: backupURL)
        try? fileManager.moveItem(at: logFileURL, to: backupURL)
    }
}
