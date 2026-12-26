import Foundation

/// 设备信息提供协议
/// 平台特定实现：iOS 使用 UIDevice，macOS 使用 ProcessInfo 和系统调用
public protocol DeviceInfoProvider {
    /// 设备型号名称
    var deviceModel: String { get }

    /// 系统版本
    var systemVersion: String { get }

    /// 应用版本
    var appVersion: String { get }

    /// 构建版本
    var buildVersion: String { get }
}
