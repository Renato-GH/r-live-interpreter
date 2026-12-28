import SwiftUI
import UniformTypeIdentifiers
import AppKit
import AppCore

// MARK: - Debug Info View (macOS)
/// macOS 调试信息面板 - 使用 macOS 原生分享服务
struct DebugInfoView: View {
    @StateObject private var logger = Logger.shared
    @State private var showingClearConfirmation = false
    @Environment(\.shareService) private var shareService
    @Environment(\.deviceInfo) private var deviceInfo

    // MARK: - Export Logs
    /// 由用户在保存面板中选择位置写出；不再在 Documents/temp 留下无人清理的副本，也不再整份进剪贴板
    @MainActor
    private func exportLogs() async {
        var content = "=== \(String(localized: "RealtimeInterpreter Log Export")) ===\n"
        content += "\(String(localized: "Time: \(String(describing: Date()))"))\n"
        if let deviceInfo = deviceInfo {
            content += "\(String(localized: "Device: \(deviceInfo.deviceModel)"))\n"
            content += "\(String(localized: "System: macOS \(deviceInfo.systemVersion)"))\n"
        }
        content += "\n"

        // 与 iOS 一致：导出内容包含全量持久化日志
        content += await logger.exportContent()

        logInfo("[DebugInfoView] Exporting logs: \(content.count) characters")
        removeLegacyExports()

        let panel = NSSavePanel()
        panel.nameFieldStringValue = "RealtimeInterpreter_Logs_\(Int(Date().timeIntervalSince1970)).txt"
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            try content.write(to: url, atomically: true, encoding: .utf8)
            logInfo("[DebugInfoView] Exported logs to user-selected location")
        } catch {
            logError("[DebugInfoView] Failed to write file: \(error)")
        }
    }

    /// 旧版本每次导出都在 Documents/temp 留一份日志副本且从不清理
    private func removeLegacyExports() {
        let fm = FileManager.default
        guard let documentsDir = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let tempDir = documentsDir.appendingPathComponent("temp", isDirectory: true)
        guard let files = try? fm.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil) else { return }
        for file in files where file.lastPathComponent.hasPrefix("RealtimeInterpreter_Logs_") {
            try? fm.removeItem(at: file)
        }
    }

    var body: some View {
        List {
            // MARK: - 实时状态
            Section("Live Status") {
                StatusRow(title: "Debug Mode", value: logger.isDebugModeEnabled ? String(localized: "On") : String(localized: "Off"), isEnabled: logger.isDebugModeEnabled)
                StatusRow(title: "Log Entries", value: "\(logger.logs.count)", isEnabled: true)

                if let logPath = logger.getLogFilePath() {
                    StatusRow(title: "Log File", value: logPath, isEnabled: true)
                }
            }

            // MARK: - 控制开关
            Section("Debug Options") {
                Toggle("Turn On Debug Mode", isOn: $logger.isDebugModeEnabled)

                if logger.isDebugModeEnabled {
                    Text("Debug mode shows detailed connection and audio status")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            // MARK: - 日志操作
            Section("Log Actions") {
                // macOS: 显示日志内容供手动复制
                // 目的页在出现时才异步读文件：NavigationLink 的目的视图随本页 body 一起构建，
                // 而本页随每条新日志重绘
                NavigationLink("View Recent Log") {
                    LogContentView(title: "Recent Log") { await Logger.shared.recentLogsContent(count: 100) }
                }

                NavigationLink("View Full Summary") {
                    LogContentView(title: "Debug Summary") { await Logger.shared.debugSummary() }
                }

                Button("Export Log…") {
                    Task { await exportLogs() }
                }

                Button("Copy to Clipboard") {
                    Task { shareService?.copyToClipboard(await logger.debugSummary()) }
                }

                Button("Clear All Logs", role: .destructive) {
                    showingClearConfirmation = true
                }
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
        .alert("Clear All Logs?", isPresented: $showingClearConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Clear", role: .destructive) {
                logger.clearLogs()
            }
        } message: {
            Text("This deletes all log entries. You can’t undo this. Continue?")
        }
    }
}

// MARK: - Log Content View
/// 日志全文视图：出现时异步加载，不在父视图 body 中读文件
private struct LogContentView: View {
    let title: LocalizedStringKey
    let load: @MainActor () async -> String
    @State private var content = String(localized: "Loading…")

    var body: some View {
        ScrollView {
            Text(content)
                .font(.system(.body, design: .monospaced))
                .padding()
                .textSelection(.enabled)
        }
        .navigationTitle(title)
        .task {
            content = await load()
        }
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

// MARK: - Preview
#Preview {
    NavigationView {
        DebugInfoView()
    }
}
