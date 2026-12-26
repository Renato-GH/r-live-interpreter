import Foundation
import UIKit
import AppCore

// MARK: - iOS Device Info
/// iOS 平台设备信息实现
@MainActor
public final class DeviceInfoIOS: DeviceInfoProvider {

    public init() {}

    /// 设备型号名称
    public var deviceModel: String {
        UIDevice.current.model
    }

    /// 系统版本
    public var systemVersion: String {
        UIDevice.current.systemVersion
    }

    /// 应用版本
    public var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Unknown"
    }

    /// 构建版本
    public var buildVersion: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "Unknown"
    }
}
