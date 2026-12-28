import Foundation
import OSLog
import Combine

/// 统一日志系统
/// 支持：Console 输出、文件记录、UI 显示
@MainActor
public final class Logger: ObservableObject {
    public static let shared = Logger()

    // MARK: - Published Properties (供 UI 显示)
    @Published public var logs: [LogEntry] = []
    @Published public var isDebugModeEnabled = false

    // MARK: - Configuration
    private let maxLogsInMemory = 2000  // 增加上限以容纳更多诊断信息
    /// 单个日志文件上限：超过后轮转为 rotatedLogFileName（只保留一份旧文件）
    private static let maxLogFileSize: UInt64 = 10 * 1024 * 1024  // 10MB
    private static let logFileName = "app.log"
    private static let rotatedLogFileName = "app.1.log"
    /// 启动时只读日志尾部恢复内存日志，避免大文件整读进主线程
    private static let recentLogsTailBytes = 512 * 1024

    // MARK: - File Writer
    private let fileWriter = LogFileWriter()

    // MARK: - Device Info Provider
    private var deviceInfoProvider: DeviceInfoProvider?

    // MARK: - Log Entry
    public struct LogEntry: Identifiable, Equatable, Sendable {
        public let id = UUID()
        public let timestamp: Date
        public let level: LogLevel
        public let message: String
        public let file: String
        public let function: String
        public let line: Int

        /// 高频路径共用一个 formatter（此前每条日志新建，实时会话每秒数十次）
        private static let timeFormatter: DateFormatter = {
            let formatter = DateFormatter()
            formatter.dateFormat = "HH:mm:ss.SSS"
            return formatter
        }()

        public var formattedTime: String {
            Self.timeFormatter.string(from: timestamp)
        }

        public var displayString: String {
            "[\(formattedTime)] [\(level.rawValue)] \(message)"
        }
    }

    public enum LogLevel: String, CaseIterable, Sendable {
        case debug = "DEBUG"
        case info = "INFO"
        case warning = "WARN"
        case error = "ERROR"

        public var color: String {
            switch self {
            case .debug: return "🔍"
            case .info: return "ℹ️"
            case .warning: return "⚠️"
            case .error: return "❌"
            }
        }
    }

    // MARK: - Initialization
    private init() {
        setupLogFile()
    }

    /// 配置设备信息提供者
    public func configure(deviceInfoProvider: DeviceInfoProvider) {
        self.deviceInfoProvider = deviceInfoProvider
    }

    // MARK: - Log File Setup
    private func setupLogFile() {
        guard let logFileURL = Self.logFileURL(named: Self.logFileName),
              let rotatedURL = Self.logFileURL(named: Self.rotatedLogFileName) else {
            print("[Logger] Failed to get log file URL")
            return
        }

        print("[Logger] Log file path: \(logFileURL.path)")
        fileWriter.open(fileURL: logFileURL, rotatedURL: rotatedURL, maxFileSize: Self.maxLogFileSize)
        // 尾部读取排在写队列上、先于本次启动的任何写入，读到的只有历史日志，不会与内存日志重复
        loadRecentLogs()
        appendToFile("\n=== App Started at \(Date()) ===\n")
    }

    // MARK: - Log File Path
    private static func logFileURL(named fileName: String) -> URL? {
        #if targetEnvironment(simulator)
        // Simulator: 写入临时目录
        let logsDir = FileManager.default.temporaryDirectory.appendingPathComponent("RealtimeInterpreterLogs")
        return logsDir.appendingPathComponent(fileName)
        #else
        // 真机: 写入 App Documents/logs/
        let documentsPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        return documentsPath?.appendingPathComponent("logs/\(fileName)")
        #endif
    }

    // MARK: - Public Logging Methods
    public func debug(_ message: String, file: String = #file, function: String = #function, line: Int = #line) {
        log(message, level: .debug, file: file, function: function, line: line)
    }

    public func info(_ message: String, file: String = #file, function: String = #function, line: Int = #line) {
        log(message, level: .info, file: file, function: function, line: line)
    }

    public func warning(_ message: String, file: String = #file, function: String = #function, line: Int = #line) {
        log(message, level: .warning, file: file, function: function, line: line)
    }

    public func error(_ message: String, file: String = #file, function: String = #function, line: Int = #line) {
        log(message, level: .error, file: file, function: function, line: line)
    }

    // MARK: - Private Log Implementation
    private func log(_ message: String, level: LogLevel, file: String, function: String, line: Int) {
        let fileName = URL(fileURLWithPath: file).lastPathComponent
        let entry = LogEntry(
            timestamp: Date(),
            level: level,
            message: message,
            file: fileName,
            function: function,
            line: line
        )

        // 1. 输出到 Console（调试用）
        let consoleOutput = "[\(level.rawValue)] [\(fileName):\(line)] \(message)"
        print(consoleOutput)

        // 2. 添加到内存（供 UI 显示）
        logs.append(entry)
        if logs.count > maxLogsInMemory {
            logs.removeFirst(logs.count - maxLogsInMemory)
        }

        // 3. 写入文件
        let fileOutput = "[\(entry.formattedTime)] [\(level.rawValue)] [\(fileName):\(line)] \(function) - \(message)\n"
        appendToFile(fileOutput)
    }

    private func appendToFile(_ string: String) {
        guard let data = string.data(using: .utf8) else { return }
        fileWriter.append(data)
    }

    // MARK: - Load Recent Logs
    private func loadRecentLogs() {
        let tailBytes = Self.recentLogsTailBytes
        let limit = maxLogsInMemory
        Task { [fileWriter] in
            let entries = await fileWriter.read { fileURL, _ in
                guard let fileURL else { return [LogEntry]() }
                return Self.readTail(of: fileURL, maxBytes: tailBytes)
                    .components(separatedBy: .newlines)
                    .suffix(limit)
                    .compactMap(Self.parseLogLine)
            }
            // 历史日志排在启动后已产生的内存日志之前
            self.logs = Array((entries + self.logs).suffix(limit))
        }
    }

    // MARK: - Export Functions
    /// 获取日志文件路径（供导出使用）
    public func getLogFilePath() -> String? {
        Self.logFileURL(named: Self.logFileName)?.path
    }

    /// 日志文件统计（有效行数与大小）；读文件在写队列上执行，不占主线程
    public func persistedLogStats() async -> (lineCount: Int, sizeDescription: String) {
        await fileWriter.read { fileURL, _ in
            guard let fileURL else { return (0, String(localized: "Unknown", bundle: .module)) }
            let lineCount = Self.persistedLines(of: fileURL).count
            let size = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
            let sizeDescription = size.map {
                ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file)
            } ?? String(localized: "Unknown", bundle: .module)
            return (lineCount, sizeDescription)
        }
    }

    /// 获取最近的 N 行日志（用于查看 / 复制）
    public func recentLogsContent(count: Int = 200) async -> String {
        await fileWriter.read { fileURL, _ in
            guard let fileURL else { return String(localized: "Couldn’t read the log file", bundle: .module) }
            return Self.persistedLines(of: fileURL).suffix(count).joined(separator: "\n")
        }
    }

    /// 获取调试信息摘要（用于快速诊断）
    public func debugSummary() async -> String {
        let header = summaryHeader()
        let fallbackLines = logs.map(\.displayString)
        let body = await fileWriter.read { fileURL, _ in
            let persistedLines = fileURL.map(Self.persistedLines(of:)) ?? []
            let lines = persistedLines.isEmpty ? fallbackLines : persistedLines
            return Self.summaryBody(lines: lines)
        }
        return header + body
    }

    /// 获取适合导出的完整诊断内容（含轮转出的上一份日志）
    public func exportContent() async -> String {
        var content = await debugSummary()
        let fallback = logs.isEmpty ? String(localized: "No log entries yet", bundle: .module) : logs.map(\.displayString).joined(separator: "\n")
        let fullLog = await fileWriter.read { fileURL, rotatedURL in
            let rotated = rotatedURL.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
            let current = fileURL.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
            let combined = rotated + current
            return combined.isEmpty ? fallback : combined
        }
        content += "\n=== \(String(localized: "Full Saved Log", bundle: .module)) ===\n"
        content += fullLog
        if !content.hasSuffix("\n") {
            content += "\n"
        }
        return content
    }

    /// 清除日志（含轮转文件）
    public func clearLogs() {
        logs.removeAll()
        fileWriter.clear()
        appendToFile("\n=== Logs cleared at \(Date()) ===\n")
    }

    private func summaryHeader() -> String {
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd HH:mm:ss"

        var summary = "=== \(String(localized: "Debug Summary", bundle: .module)) ===\n"
        summary += "\(String(localized: "Created: \(dateFormatter.string(from: Date()))", bundle: .module))\n"

        if let deviceInfo = deviceInfoProvider {
            summary += "\(String(localized: "Device: \(deviceInfo.deviceModel)", bundle: .module))\n"
            summary += "\(String(localized: "System: \(deviceInfo.systemVersion)", bundle: .module))\n"
        } else {
            summary += "\(String(localized: "Device: unknown", bundle: .module))\n"
            summary += "\(String(localized: "System: unknown", bundle: .module))\n"
        }

        summary += "\(String(localized: "App version: \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? String(localized: "Unknown", bundle: .module))", bundle: .module))\n"
        summary += "\(String(localized: "Log file: \(getLogFilePath() ?? String(localized: "Unknown", bundle: .module))", bundle: .module))\n"
        summary += "\(String(localized: "Log entries in memory: \(logs.count)", bundle: .module))\n"
        return summary
    }

    private nonisolated static func summaryBody(lines: [String]) -> String {
        var summary = "\(String(localized: "Saved log lines: \(lines.count)", bundle: .module))\n\n"

        // 添加最近的错误
        let recentErrors = lines.compactMap(parseLogLine).filter { $0.level == .error }.suffix(10)
        if !recentErrors.isEmpty {
            summary += "=== \(String(localized: "Recent Errors", bundle: .module)) ===\n"
            for entry in recentErrors {
                summary += "[\(entry.formattedTime)] \(entry.message)\n"
            }
            summary += "\n"
        }

        summary += "=== \(String(localized: "Recent Log (up to 300 lines)", bundle: .module)) ===\n"
        summary += lines.suffix(300).joined(separator: "\n")
        if !summary.hasSuffix("\n") {
            summary += "\n"
        }
        return summary
    }

    private nonisolated static func persistedLines(of fileURL: URL) -> [String] {
        guard let content = try? String(contentsOf: fileURL, encoding: .utf8) else { return [] }
        return content
            .components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// 只读文件末尾 maxBytes；从中间截断时丢弃第一行残片
    private nonisolated static func readTail(of fileURL: URL, maxBytes: Int) -> String {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return "" }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return "" }
        let offset = size > UInt64(maxBytes) ? size - UInt64(maxBytes) : 0
        guard (try? handle.seek(toOffset: offset)) != nil,
              let data = try? handle.readToEnd() else { return "" }
        let text = String(decoding: data, as: UTF8.self)
        guard offset > 0, let firstNewline = text.firstIndex(of: "\n") else { return text }
        return String(text[text.index(after: firstNewline)...])
    }

    private nonisolated static let parseTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    private nonisolated static func parseLogLine(_ line: String) -> LogEntry? {
        guard line.hasPrefix("[") else { return nil }
        let parts = line.components(separatedBy: "] ")
        guard parts.count >= 3 else { return nil }

        let timePart = parts[0].dropFirst()
        let levelPart = parts[1].dropFirst()
        guard let level = LogLevel(rawValue: String(levelPart)) else { return nil }

        let remainder = parts.dropFirst(2).joined(separator: "] ")
        let message: String
        let fileName: String
        let lineNumber: Int

        if remainder.hasPrefix("["),
           let closeIndex = remainder.firstIndex(of: "]") {
            let filePart = String(remainder[remainder.index(after: remainder.startIndex)..<closeIndex])
            let restStart = remainder.index(closeIndex, offsetBy: 2, limitedBy: remainder.endIndex) ?? remainder.endIndex
            let rest = String(remainder[restStart...])
            let filePieces = filePart.split(separator: ":", maxSplits: 1).map(String.init)
            fileName = filePieces.first ?? "Logger"
            lineNumber = filePieces.count > 1 ? Int(filePieces[1]) ?? 0 : 0

            if let separatorRange = rest.range(of: " - ") {
                message = String(rest[separatorRange.upperBound...])
            } else {
                message = rest
            }
        } else {
            fileName = "Logger"
            lineNumber = 0
            message = remainder
        }

        let parsedTime = parseTimeFormatter.date(from: String(timePart)) ?? Date()

        return LogEntry(
            timestamp: parsedTime,
            level: level,
            message: message,
            file: fileName,
            function: "",
            line: lineNumber
        )
    }
}

// MARK: - Log File Writer
/// 日志文件写入器：句柄、大小计数、轮转与读取全部限定在私有串行队列上，
/// 与写入天然有序（清空后再读不会读到旧内容），且不占主线程
private final class LogFileWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.realtimeinterpreter.logger")
    private var handle: FileHandle?
    private var fileURL: URL?
    private var rotatedURL: URL?
    private var maxFileSize: UInt64 = 0
    private var currentSize: UInt64 = 0

    func open(fileURL: URL, rotatedURL: URL, maxFileSize: UInt64) {
        queue.async { [self] in
            self.fileURL = fileURL
            self.rotatedURL = rotatedURL
            self.maxFileSize = maxFileSize
            openHandle()
        }
    }

    /// 不再逐行 fsync：write 已进入内核页缓存，App 崩溃不会丢；只在轮转前同步一次
    func append(_ data: Data) {
        queue.async { [self] in
            guard let handle else { return }
            // 可抛错版本：句柄已关闭或磁盘写满时旧式 write 抛 ObjC 异常无法捕获
            guard (try? handle.write(contentsOf: data)) != nil else { return }
            currentSize += UInt64(data.count)
            if maxFileSize > 0, currentSize >= maxFileSize {
                rotate()
            }
        }
    }

    func clear() {
        queue.async { [self] in
            closeHandle()
            if let rotatedURL {
                try? FileManager.default.removeItem(at: rotatedURL)
            }
            if let fileURL {
                try? Data().write(to: fileURL)
            }
            openHandle()
        }
    }

    func read<T: Sendable>(_ body: @escaping @Sendable (_ fileURL: URL?, _ rotatedURL: URL?) -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                continuation.resume(returning: body(fileURL, rotatedURL))
            }
        }
    }

    private func openHandle() {
        guard let fileURL else { return }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            print("[Logger] Failed to create directory: \(error)")
            return
        }
        if !fm.fileExists(atPath: fileURL.path) {
            fm.createFile(atPath: fileURL.path, contents: nil)
        }
        do {
            let handle = try FileHandle(forWritingTo: fileURL)
            currentSize = try handle.seekToEnd()
            self.handle = handle
        } catch {
            print("[Logger] Failed to open log file: \(error)")
        }
    }

    private func closeHandle() {
        try? handle?.synchronize()
        try? handle?.close()
        handle = nil
        currentSize = 0
    }

    private func rotate() {
        guard let fileURL, let rotatedURL else { return }
        closeHandle()
        let fm = FileManager.default
        try? fm.removeItem(at: rotatedURL)
        try? fm.moveItem(at: fileURL, to: rotatedURL)
        openHandle()
    }
}

// MARK: - Content Redaction
/// 对话原文（转写、译文、含原文的服务端 JSON）写日志前都经过这里：DEBUG 构建保留原文
/// 便于调试；Release 只记长度，避免明文进入 Documents 日志、设备备份与导出文件
public func loggableContent(_ text: some StringProtocol) -> String {
    #if DEBUG
    return String(text)
    #else
    return "<\(text.count) chars>"
    #endif
}

// MARK: - Global Helper Functions
/// 全局日志函数，支持从任何上下文调用（包括非 MainActor）
/// 内部使用 Task 切换到 MainActor 处理
@MainActor
public func logDebug(_ message: String, file: String = #file, function: String = #function, line: Int = #line) {
    Logger.shared.debug(message, file: file, function: function, line: line)
}

@MainActor
public func logInfo(_ message: String, file: String = #file, function: String = #function, line: Int = #line) {
    Logger.shared.info(message, file: file, function: function, line: line)
}

@MainActor
public func logWarning(_ message: String, file: String = #file, function: String = #function, line: Int = #line) {
    Logger.shared.warning(message, file: file, function: function, line: line)
}

@MainActor
public func logError(_ message: String, file: String = #file, function: String = #function, line: Int = #line) {
    Logger.shared.error(message, file: file, function: function, line: line)
}
