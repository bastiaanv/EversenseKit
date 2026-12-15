import Combine
import LoopKit
import OSLog

class EversenseLogger {
    private let logger: Logger
    private let writer = EversenseLogWriter.shared

    /// The manager whose delegate receives device log entries. Assigned once by
    /// `EversenseCGMManager.init` but read from every logging thread, so access
    /// is serialized here instead of relying on the write happening first.
    private static let cgmManagerLock = NSLock()
    private static var _cgmManager: EversenseCGMManager?

    public static var cgmManager: EversenseCGMManager? {
        get {
            cgmManagerLock.lock()
            defer { cgmManagerLock.unlock() }
            return _cgmManager
        }
        set {
            cgmManagerLock.lock()
            defer { cgmManagerLock.unlock() }
            _cgmManager = newValue
        }
    }

    init(category: String) {
        logger = Logger(subsystem: "org.nightscout.EversenseKit", category: category)
    }

    // MARK: - Test seam

    /// Captures emitted messages so tests can assert that redacted log output
    /// contains no secrets. Inert unless `isCapturing` is enabled; only tests
    /// enable it, and captured entries are dropped when capture is turned off.
    private static let captureLock = NSLock()
    private static var _isCapturing = false
    private static var _capturedMessages: [String] = []

    static var isCapturing: Bool {
        get {
            captureLock.lock()
            defer { captureLock.unlock() }
            return _isCapturing
        }
        set {
            captureLock.lock()
            defer { captureLock.unlock() }
            _isCapturing = newValue
            if !newValue {
                _capturedMessages = []
            }
        }
    }

    static var capturedMessages: [String] {
        captureLock.lock()
        defer { captureLock.unlock() }
        return _capturedMessages
    }

    private static func capture(_ message: String) {
        captureLock.lock()
        defer { captureLock.unlock() }
        guard _isCapturing else {
            return
        }
        _capturedMessages.append(message)
    }

    // MARK: - Logging

    public func debug(
        _ msg: String,
        file: String = #file,
        _ function: String = #function,
        _ line: Int = #line,
        type: DeviceLogEntryType = .delegate
    ) {
        let message = "\(file.file) - \(function)#\(line): \(msg)"
        // Messages carry dynamic, potentially sensitive content: keep them out
        // of unified-logging collection unless a device user explicitly allows
        // private data.
        logger.debug("\(message, privacy: .private)")
        Self.capture(message)
        writeToFile(message, .debug)
        writeToCgmManager(message, .debug, type: type)
    }

    public func info(
        _ msg: String,
        file: String = #file,
        _ function: String = #function,
        _ line: Int = #line,
        type: DeviceLogEntryType = .delegate
    ) {
        let message = "\(file.file) - \(function)#\(line): \(msg)"
        logger.info("\(message, privacy: .private)")
        Self.capture(message)
        writeToFile(message, .info)
        writeToCgmManager(message, .info, type: type)
    }

    public func warning(
        _ msg: String,
        file: String = #file,
        _ function: String = #function,
        _ line: Int = #line,
        type: DeviceLogEntryType = .delegate
    ) {
        let message = "\(file.file) - \(function)#\(line): \(msg)"
        logger.warning("\(message, privacy: .private)")
        Self.capture(message)
        writeToFile(message, .notice)
        writeToCgmManager(message, .notice, type: type)
    }

    public func error(
        _ msg: String,
        file: String = #file,
        _ function: String = #function,
        _ line: Int = #line,
        type: DeviceLogEntryType = .delegate
    ) {
        let message = "\(file.file) - \(function)#\(line): \(msg)"
        logger.error("\(message, privacy: .private)")
        Self.capture(message)
        writeToFile(message, .error)
        writeToCgmManager(message, .error, type: type)
    }

    func getDebugLogs() -> [URL] {
        writer.debugLogs()
    }

    private func writeToFile(_ msg: String, _ type: OSLogEntryLog.Level) {
        writer.append(msg, level: getLevel(type))
    }

    private func writeToCgmManager(_ msg: String, _ level: OSLogEntryLog.Level, type: DeviceLogEntryType) {
        guard let cgmManager = Self.cgmManager else {
            return
        }

        cgmManager.delegate.notify { delegate in
            guard let delegate else {
                return
            }

            delegate.deviceManager(
                cgmManager,
                logEventForDeviceIdentifier: cgmManager.state.bleNameString ?? "",
                type: type,
                message: "[\(self.getLevel(level))] \(msg)",
            ) { error in
                if let error {
                    // Out-of-band logger: routing through EversenseLogger would
                    // recurse (log -> deliver -> fail -> log ...).
                    fallbackLogger.error("Device log delivery failed: \(error.localizedDescription, privacy: .private)")
                }
            }
        }
    }

    private func getLevel(_ type: OSLogEntryLog.Level) -> String {
        switch type {
        case .info:
            return "INFO"
        case .notice:
            return "WARNING"
        case .error:
            return "ERROR"
        case .fault:
            return "FAULT"
        case .debug:
            return "DEBUG"
        default:
            return "UNKNOWN"
        }
    }
}

private final class EversenseLogWriter {
    static let shared = EversenseLogWriter()

    private let queue = DispatchQueue(label: "com.bastiaanv.EversenseKit.logWriter", qos: .utility)
    private let fileManager = FileManager.default
    private let dateFormatter: DateFormatter

    private let logDir: URL
    private let logFile: URL
    private let logFilePrev: URL

    /// Only accessed from `queue`
    private var fileHandle: FileHandle?
    private var fileCreatedAt: Date?

    private init() {
        // Logs live in Caches, not Documents: the Caches directory is excluded
        // from device backups, so the plaintext log file is not exposed to
        // backup extraction. The system may purge it under storage pressure;
        // that is acceptable for diagnostics.
        let cachesDirectory = fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        logDir = cachesDirectory.appendingPathComponent("eversense")
        logFile = logDir.appendingPathComponent("eversense_log.txt")
        logFilePrev = logDir.appendingPathComponent("eversense_log_prev.txt")

        dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ssZ"
    }

    /// Queues the entry to be appended to the log file. The timestamp is taken here, so it reflects
    /// when the event happened instead of when it got written
    func append(_ msg: String, level: String) {
        let timestamp = Date()

        queue.async {
            guard let fileHandle = self.openLogFile() else {
                return
            }

            let logEntry = "[\(self.dateFormatter.string(from: timestamp)) \(level)] \(msg)\n"
            guard let data = logEntry.data(using: .utf8) else {
                return
            }

            fileHandle.seekToEndOfFile()
            fileHandle.write(data)
        }
    }

    func debugLogs() -> [URL] {
        // Make sure everything which has been logged so far is on disk before it gets shared
        queue.sync {
            try? self.fileHandle?.synchronize()
        }

        var items: [URL] = []

        if fileManager.fileExists(atPath: logFile.path) {
            items.append(logFile)
        }

        if fileManager.fileExists(atPath: logFilePrev.path) {
            items.append(logFilePrev)
        }

        return items
    }

    /// Returns the handle to write to, rotating the log file when it is from a previous day
    private func openLogFile() -> FileHandle? {
        let startOfDay = Calendar.current.startOfDay(for: Date())

        if let fileHandle = fileHandle, let fileCreatedAt = fileCreatedAt, fileCreatedAt >= startOfDay {
            return fileHandle
        }

        try? fileHandle?.close()
        fileHandle = nil
        fileCreatedAt = nil

        if !fileManager.fileExists(atPath: logDir.path) {
            try? fileManager.createDirectory(at: logDir, withIntermediateDirectories: false, attributes: nil)
        }

        let createdAt = (try? fileManager.attributesOfItem(atPath: logFile.path))?[.creationDate] as? Date
        if createdAt == nil {
            createFile(at: startOfDay)
        } else if createdAt! < startOfDay {
            try? fileManager.removeItem(at: logFilePrev)
            try? fileManager.moveItem(at: logFile, to: logFilePrev)
            createFile(at: startOfDay)
        }

        guard let fileHandle = try? FileHandle(forWritingTo: logFile) else {
            return nil
        }

        self.fileHandle = fileHandle
        fileCreatedAt = max(createdAt ?? startOfDay, startOfDay)

        return fileHandle
    }

    private func createFile(at date: Date) {
        if !fileManager.createFile(atPath: logFile.path, contents: nil, attributes: [.creationDate: date]) {
            // Out-of-band logger: routing through EversenseLogger would recurse
            // back into the writer.
            fallbackLogger.error("Could not create log file - \(self.logFile.lastPathComponent, privacy: .private)")
        }
    }
}

/// Logger for failures inside the logging machinery itself; kept out of the
/// EversenseLogger pipeline to avoid recursion.
private let fallbackLogger = Logger(subsystem: "org.nightscout.EversenseKit", category: "LogWriter")

private extension String {
    var file: String { components(separatedBy: "/").last ?? "" }
}
