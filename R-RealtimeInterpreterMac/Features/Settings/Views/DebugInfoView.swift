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
        var content = "=== RealtimeInterpreter 日志导出 ===\n"
        content += "时间: \(Date())\n"
        if let deviceInfo = deviceInfo {
            content += "设备: \(deviceInfo.deviceModel)\n"
            content += "系统: macOS \(deviceInfo.systemVersion)\n"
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
            Section("实时状态") {
                StatusRow(title: "调试模式", value: logger.isDebugModeEnabled ? "已开启" : "已关闭", isEnabled: logger.isDebugModeEnabled)
                StatusRow(title: "日志条数", value: "\(logger.logs.count)", isEnabled: true)

                if let logPath = logger.getLogFilePath() {
                    StatusRow(title: "日志文件", value: logPath, isEnabled: true)
                }
            }

            // MARK: - 控制开关
            Section("调试选项") {
                Toggle("启用调试模式", isOn: $logger.isDebugModeEnabled)

                if logger.isDebugModeEnabled {
                    Text("调试模式开启后，会显示详细的连接和音频状态")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            // MARK: - 日志操作
            Section("日志操作") {
                // macOS: 显示日志内容供手动复制
                // 目的页在出现时才异步读文件：NavigationLink 的目的视图随本页 body 一起构建，
                // 而本页随每条新日志重绘
                NavigationLink("查看最近日志") {
                    LogContentView(title: "最近日志") { await Logger.shared.recentLogsContent(count: 100) }
                }

                NavigationLink("查看完整摘要") {
                    LogContentView(title: "调试摘要") { await Logger.shared.debugSummary() }
                }

                Button("导出日志内容...") {
                    Task { await exportLogs() }
                }

                Button("复制到剪贴板") {
                    Task { shareService?.copyToClipboard(await logger.debugSummary()) }
                }

                Button("清除所有日志", role: .destructive) {
                    showingClearConfirmation = true
                }
            }

            // MARK: - 实时日志（仅调试模式）
            if logger.isDebugModeEnabled {
                Section("实时日志（最近 50 条）") {
                    if logger.logs.isEmpty {
                        Text("暂无日志")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(logger.logs.suffix(50).reversed()) { entry in
                            LogRow(entry: entry)
                        }
                    }
                }
            }
        }
        .navigationTitle("调试信息")
        .alert("确认清除", isPresented: $showingClearConfirmation) {
            Button("取消", role: .cancel) {}
            Button("清除", role: .destructive) {
                logger.clearLogs()
            }
        } message: {
            Text("这将清除所有日志记录，无法恢复。确定要继续吗？")
        }
    }
}

// MARK: - Log Content View
/// 日志全文视图：出现时异步加载，不在父视图 body 中读文件
private struct LogContentView: View {
    let title: String
    let load: @MainActor () async -> String
    @State private var content = "加载中..."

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
    let title: String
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
