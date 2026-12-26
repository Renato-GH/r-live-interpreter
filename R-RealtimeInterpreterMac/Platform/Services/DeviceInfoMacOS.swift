import Foundation
import AppCore

// MARK: - macOS Device Info
/// macOS 平台设备信息实现
public final class DeviceInfoMacOS: DeviceInfoProvider, Sendable {

    public init() {}

    /// 设备型号名称
    public var deviceModel: String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var model = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.model", &model, &size, nil, 0)
        // 截断 null 终止符后使用现代 API
        let data = model.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
        return String(decoding: data, as: UTF8.self)
    }

    /// 系统版本
    public var systemVersion: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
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

// 导入 sysctl
import Darwin
