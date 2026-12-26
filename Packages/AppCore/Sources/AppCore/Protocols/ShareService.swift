import Foundation

/// 分享服务协议
/// 平台特定实现：iOS 使用 UIActivityViewController，macOS 使用 NSSharingServicePicker
public protocol ShareService {
    /// 分享内容
    /// - Parameters:
    ///   - content: 文本内容
    ///   - fileURL: 可选的文件附件
    func share(content: String, fileURL: URL?) async

    /// 复制到剪贴板
    /// - Parameter content: 要复制的内容
    func copyToClipboard(_ content: String)
}
