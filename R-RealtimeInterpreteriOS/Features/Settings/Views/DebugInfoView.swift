import SwiftUI
import UniformTypeIdentifiers
import AppCore
#if os(iOS)
import UIKit
#endif

// MARK: - Debug Info View
/// 调试信息面板 - 显示实时状态和日志
struct DebugInfoView: View {
    @StateObject private var logger = Logger.shared
    @State private var showingShareSheet = false
    @State private var showingClearConfirmation = false
    @State private var shareContent: Any = ""
    /// 本次导出的临时文件，分享面板关闭后删除
    @State private var exportFileURL: URL?
    /// 日志文件统计异步读取后缓存：body 随每条新日志重绘，不能在其中读文件
    @State private var persistedLineCountText = String(localized: "Calculating…")
    @State private var logSizeText = String(localized: "Calculating…")

    /// 复制到剪贴板的日志只留在本机（不进 Universal Clipboard），并在此时长后过期
    private static let pasteboardExpiration: TimeInterval = 10 * 60
    private static let exportDirectoryName = "LogExports"

    // MARK: - Export Logs
    @MainActor
    private func exportLogs() async {
        var content = "=== \(String(localized: "RealtimeInterpreter Log Export")) ===\n"
        content += "\(String(localized: "Time: \(String(describing: Date()))"))\n"
        content += "\(String(localized: "Device: \(UIDevice.current.model)"))\n"
        content += "\(String(localized: "System: iOS \(UIDevice.current.systemVersion)"))\n"
        content += "\n"
        content += await logger.exportContent()

        logInfo("[DebugInfoView] Exporting logs: \(content.count) characters")
        removeLegacyExports()

        // 导出写到 tmp（不进备份），分享面板关闭后删除
        let exportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent(Self.exportDirectoryName, isDirectory: true)
        let fileName = "RealtimeInterpreter_Logs_\(Self.exportTimestamp()).txt"
        let exportFile = exportDir.appendingPathComponent(fileName)

        do {
            try FileManager.default.createDirectory(at: exportDir, withIntermediateDirectories: true)
            try content.write(to: exportFile, atomically: true, encoding: .utf8)
            exportFileURL = exportFile
            shareContent = exportFile
        } catch {
            logError("[DebugInfoView] Failed to write file: \(error)")
            shareContent = content
        }
        showingShareSheet = true
    }

    private func removeExportFile() {
        guard let exportFileURL else { return }
        try? FileManager.default.removeItem(at: exportFileURL)
        self.exportFileURL = nil
        shareContent = ""
    }

    /// 旧版本把导出文件留在 Documents/logs/exports（会进备份且从不清理）
    private func removeLegacyExports() {
        guard let documentsDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        try? FileManager.default.removeItem(at: documentsDir.appendingPathComponent("logs/exports", isDirectory: true))
    }

    private func copyToPasteboard(_ content: String) {
        UIPasteboard.general.setItems(
            [[UTType.utf8PlainText.identifier: content]],
            options: [
                .localOnly: true,
                .expirationDate: Date().addingTimeInterval(Self.pasteboardExpiration)
            ]
        )
    }

    private func refreshStats() async {
        let stats = await logger.persistedLogStats()
        persistedLineCountText = String(localized: "\(stats.lineCount) lines")
        logSizeText = stats.sizeDescription
    }

    var body: some View {
        List {
            // MARK: - 实时状态
            Section("Live Status") {
                StatusRow(title: "Debug Mode", value: logger.isDebugModeEnabled ? String(localized: "On") : String(localized: "Off"), isEnabled: logger.isDebugModeEnabled)
                StatusRow(title: "Saved Log", value: persistedLineCountText, isEnabled: true)
                StatusRow(title: "Log in Memory", value: String(localized: "\(logger.logs.count) entries"), isEnabled: true)
                StatusRow(title: "Log Size", value: logSizeText, isEnabled: true)

                if let logPath = logger.getLogFilePath() {
                    StatusRow(title: "Log File", value: logPath, isEnabled: true)
                }
            }
            
            // MARK: - 日志操作
            Section("Log Actions") {
                Button("Copy Recent Log") {
                    Task { copyToPasteboard(await logger.recentLogsContent(count: 300)) }
                }

                Button("Copy Full Summary") {
                    Task { copyToPasteboard(await logger.debugSummary()) }
                }

                Button("Export Log…") {
                    Task { await exportLogs() }
                }

                Button("Clear All Logs", role: .destructive) {
                    showingClearConfirmation = true
                }
            }

            // MARK: - Log Preview
            Section("Log Preview") {
                Toggle("Show Live Log", isOn: $logger.isDebugModeEnabled)

                Text("The log is always written to a file. This switch only controls whether the last 50 entries are shown below.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            
            // MARK: - 实时日志（仅调试模式）
            if logger.isDebugModeEnabled {
                Section("Live Log (Last 50 Entries)") {
                    if logger.logs.isEmpty {
                        Text("No Log Entries Yet")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(logger.logs.suffix(50).reversed()) { entry in
                            LogRow(entry: entry)
                        }
                    }
                }
            }
        }
        .navigationTitle("Debug Info")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task {
            await refreshStats()
        }
        .sheet(isPresented: $showingShareSheet, onDismiss: removeExportFile) {
            ShareSheet(items: [shareContent])
        }
        .alert("Clear All Logs?", isPresented: $showingClearConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Clear", role: .destructive) {
                logger.clearLogs()
                Task { await refreshStats() }
            }
        } message: {
            Text("This deletes all log entries. You can’t undo this. Continue?")
        }
    }

    private static func exportTimestamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        return formatter.string(from: Date())
    }
}

// MARK: - Status Row
private struct StatusRow: View {
    let title: LocalizedStringKey
    let value: String
    let isEnabled: Bool
    
    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

// MARK: - Log Row
private struct LogRow: View {
    let entry: Logger.LogEntry
    
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(entry.level.color)
                    .font(.callout)
                Text(entry.formattedTime)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            
            Text(entry.message)
                .font(.system(.callout, design: .monospaced))
                .lineLimit(2)
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Share Sheet
#if os(iOS)
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        // 排除某些不合适的分享选项
        controller.excludedActivityTypes = [.addToReadingList, .assignToContact]
        return controller
    }
    
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
#else
// macOS 使用 NSSharingServicePicker
struct ShareSheet: View {
    let items: [Any]
    
    var body: some View {
        // macOS 暂不实现分享功能
        Text("Copy the log text")
    }
}
#endif

// MARK: - Preview
#Preview {
    NavigationView {
        DebugInfoView()
    }
}
