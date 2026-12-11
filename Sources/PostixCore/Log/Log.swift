import Foundation
import os

public enum LogLevel: String, Sendable {
    case debug = "DEBUG", info = "INFO", error = "ERROR"
}

extension ISO8601DateFormatter {
    /// 2026-11-20T18:50:58.123+05:00
    public static let withFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        f.timeZone = .current
        return f
    }()
}

/// A plain-text log file with rotation: `postix.log`, then `postix.1.log` … `postix.<keep>.log`.
/// One line per event: `<ISO 8601 time> [LEVEL] [category] message`. Writes happen on a background queue.
public final class LogFile: @unchecked Sendable {
    public let directory: URL
    public let maxBytes: Int
    public let keep: Int
    private let queue = DispatchQueue(label: "postix.log")
    private var handle: FileHandle?
    private var size = 0

    public static var defaultDirectory: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs/Postix")
    }

    public init(directory: URL = LogFile.defaultDirectory, maxBytes: Int = 5 * 1024 * 1024, keep: Int = 3) {
        self.directory = directory; self.maxBytes = maxBytes; self.keep = keep
    }

    public var current: URL { directory.appendingPathComponent("postix.log") }

    private func rotated(_ i: Int) -> URL { directory.appendingPathComponent("postix.\(i).log") }

    public func write(_ level: LogLevel, _ category: String, _ message: String) {
        let text = message.replacingOccurrences(of: "\r", with: "\\r").replacingOccurrences(of: "\n", with: "\\n")
        let line = "\(ISO8601DateFormatter.withFraction.string(from: Date())) [\(level.rawValue)] [\(category)] \(text)\n"
        queue.async { self.append(Data(line.utf8)) }
    }

    /// Waits until everything written so far is on disk.
    public func flush() {
        queue.sync { try? handle?.synchronize() }
    }

    private func append(_ data: Data) {
        if handle == nil { open() }
        if size > 0 && size + data.count > maxBytes { rotate() }
        guard let handle else { return }
        do {
            try handle.write(contentsOf: data)
            size += data.count
        } catch {
            self.handle = nil
        }
    }

    private func open() {
        let fm = FileManager.default
        try? SecureFile.makeDirectory(directory)
        if !fm.fileExists(atPath: current.path) { fm.createFile(atPath: current.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
        handle = try? FileHandle(forWritingTo: current)
        size = Int((try? handle?.seekToEnd()) ?? 0)
    }

    private func rotate() {
        try? handle?.close()
        handle = nil
        let fm = FileManager.default
        try? fm.removeItem(at: rotated(keep))
        if keep > 1 {
            for i in stride(from: keep - 1, through: 1, by: -1) where fm.fileExists(atPath: rotated(i).path) {
                try? fm.moveItem(at: rotated(i), to: rotated(i + 1))
            }
        }
        try? fm.moveItem(at: current, to: rotated(1))
        open()
    }
}

/// The app's log: the unified system log (Console.app, subsystem `com.umid.postix`) and, once turned on, a file.
/// Never logs request bodies, header values or variable values — only methods, URLs, statuses, timings and errors.
public enum Log {
    public static let subsystem = "com.umid.postix"
    nonisolated(unsafe) public private(set) static var file: LogFile?

    /// Turns on the file log (the app does this at launch).
    public static func enableFile(_ log: LogFile = LogFile()) { file = log }

    public static func debug(_ category: String, _ message: String) { write(.debug, category, message) }
    public static func info(_ category: String, _ message: String) { write(.info, category, message) }
    public static func error(_ category: String, _ message: String) { write(.error, category, message) }

    public static func write(_ level: LogLevel, _ category: String, _ message: String) {
        let logger = Logger(subsystem: subsystem, category: category)
        switch level {
        case .debug: logger.debug("\(message, privacy: .public)")
        case .info: logger.info("\(message, privacy: .public)")
        case .error: logger.error("\(message, privacy: .public)")
        }
        file?.write(level, category, message)
    }
}
