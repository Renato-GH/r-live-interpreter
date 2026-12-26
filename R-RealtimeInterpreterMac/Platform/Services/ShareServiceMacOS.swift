import Foundation
import AppKit
import AppCore

// MARK: - macOS Share Service
/// macOS 平台分享服务实现
public final class ShareServiceMacOS: ShareService, Sendable {

    public init() {}

    /// 分享内容
    public func share(content: String, fileURL: URL?) async {
        await MainActor.run {
            let picker = NSSharingServicePicker(items: [content])

            // 获取当前窗口的第一响应者
            if let window = NSApplication.shared.keyWindow,
               let contentView = window.contentView {
                picker.show(relativeTo: .zero, of: contentView, preferredEdge: .minY)
            }
        }
    }

    /// 复制到剪贴板
    public func copyToClipboard(_ content: String) {
        let pasteboard = NSPasteboard.general
        // 仅限本机，不经 Universal Clipboard 同步到其他设备（同 iOS 的 localOnly）
        pasteboard.prepareForNewContents(with: [.currentHostOnly])
        pasteboard.setString(content, forType: .string)
    }
}
