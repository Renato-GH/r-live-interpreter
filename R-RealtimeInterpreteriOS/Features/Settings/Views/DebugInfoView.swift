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
    @State private var persistedLineCountText = "计算中..."
    @State private var logSizeText = "计算中..."

    /// 复制到剪贴板的日志只留在本机（不进 Universal Clipboard），并在此时长后过期
    private static let pasteboardExpiration: TimeInterval = 10 * 60
    private static let exportDirectoryName = "LogExports"

    // MARK: - Export Logs
    @MainActor
    private func exportLogs() async {
        var content = "=== RealtimeInterpreter 日志导出 ===\n"
        content += "时间: \(Date())\n"
        content += "设备: \(UIDevice.current.model)\n"
        content += "系统: iOS \(UIDevice.current.systemVersion)\n"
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
        persistedLineCountText = "\(stats.lineCount) 行"
        logSizeText = stats.sizeDescription
    }

    var body: some View {
        List {
            // MARK: - 实时状态
            Section("实时状态") {
                StatusRow(title: "调试模式", value: logger.isDebugModeEnabled ? "已开启" : "已关闭", isEnabled: logger.isDebugModeEnabled)
                StatusRow(title: "持久化日志", value: persistedLineCountText, isEnabled: true)
                StatusRow(title: "内存日志", value: "\(logger.logs.count) 条", isEnabled: true)
                StatusRow(title: "日志大小", value: logSizeText, isEnabled: true)

                if let logPath = logger.getLogFilePath() {
                    StatusRow(title: "日志文件", value: logPath, isEnabled: true)
                }
            }
            
            // MARK: - 日志操作
            Section("日志操作") {
                Button("复制最近日志") {
                    Task { copyToPasteboard(await logger.recentLogsContent(count: 300)) }
                }

                Button("复制完整摘要") {
                    Task { copyToPasteboard(await logger.debugSummary()) }
                }

                Button("导出日志内容...") {
                    Task { await exportLogs() }
                }

                Button("清除所有日志", role: .destructive) {
                    showingClearConfirmation = true
                }
            }

            // MARK: - Log Preview
            Section("日志预览") {
                Toggle("显示实时日志", isOn: $logger.isDebugModeEnabled)

                Text("日志始终会写入文件。此开关只控制是否在本页面下方显示最近 50 条日志，便于现场观察。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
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
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task {
            await refreshStats()
        }
        .sheet(isPresented: $showingShareSheet, onDismiss: removeExportFile) {
            ShareSheet(items: [shareContent])
        }
        .alert("确认清除", isPresented: $showingClearConfirmation) {
            Button("取消", role: .cancel) {}
            Button("清除", role: .destructive) {
                logger.clearLogs()
                Task { await refreshStats() }
            }
        } message: {
            Text("这将清除所有日志记录，无法恢复。确定要继续吗？")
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
        Text("请复制日志内容")
    }
}
#endif

// MARK: - Preview
#Preview {
    NavigationView {
        DebugInfoView()
    }
}
