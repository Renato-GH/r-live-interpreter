import Foundation

/// 应用错误类型
/// 提供统一的错误处理和用户友好的错误信息
public struct AppError: Identifiable, Equatable, Sendable {
    /// 错误代码分类
    public enum Code: String, Equatable, Sendable {
        // 认证相关
        case invalidAPIKey
        case quotaExceeded

        // 权限相关
        case microphonePermissionDenied

        // 网络相关
        case connectionFailed
        case networkTimeout
        case serverError

        // 音频相关
        case audioInterrupted
        case playbackFailed
        case recordingFailed

        // 数据相关
        case parseFailed
        case dataCorrupted

        // 未知错误
        case unknown
    }

    /// 错误级别
    public enum Severity: String, Sendable {
        case info     // 信息性，不需要用户操作
        case warning  // 警告，可能需要用户注意
        case error    // 错误，需要用户处理
        case critical // 严重，阻止应用正常使用
    }

    public let id = UUID()
    public let code: Code
    public let message: String
    public let severity: Severity
    public let underlyingError: String?

    public init(code: Code, message: String, severity: Severity = .error, underlyingError: String? = nil) {
        self.code = code
        self.message = message
        self.severity = severity
        self.underlyingError = underlyingError
    }

    // MARK: - 用户操作提示

    /// 是否显示重试按钮
    public var showsRetry: Bool {
        switch code {
        case .connectionFailed, .networkTimeout, .serverError, .audioInterrupted:
            return true
        case .invalidAPIKey, .microphonePermissionDenied, .quotaExceeded:
            return false
        case .playbackFailed, .recordingFailed, .parseFailed, .dataCorrupted:
            return false
        case .unknown:
            return false
        }
    }

    /// 是否显示打开系统设置按钮
    public var showsOpenSystemSettings: Bool {
        code == .microphonePermissionDenied
    }

    /// 是否显示跳转到应用设置按钮
    public var showsNavigateToAppSettings: Bool {
        code == .invalidAPIKey || code == .quotaExceeded
    }

    /// 是否为网络错误（可重试）
    public var isNetworkError: Bool {
        switch code {
        case .connectionFailed, .networkTimeout, .serverError:
            return true
        default:
            return false
        }
    }

    /// 是否为权限错误（需要用户手动开启）
    public var isPermissionError: Bool {
        code == .microphonePermissionDenied
    }

    /// 是否为认证错误（需要用户配置）
    public var isAuthenticationError: Bool {
        code == .invalidAPIKey || code == .quotaExceeded
    }

    // MARK: - 工厂方法

    public static func invalidAPIKey() -> AppError {
        AppError(
            code: .invalidAPIKey,
            message: "请在设置中保存有效的 OpenAI API Key",
            severity: .critical
        )
    }

    public static func quotaExceeded() -> AppError {
        AppError(
            code: .quotaExceeded,
            message: "API 配额已用完，请在 OpenAI 控制台检查",
            severity: .critical
        )
    }

    public static func microphonePermissionDenied() -> AppError {
        AppError(
            code: .microphonePermissionDenied,
            message: "麦克风权限被拒绝，请到系统设置中开启",
            severity: .critical
        )
    }

    public static func connectionFailed(_ detail: String? = nil) -> AppError {
        AppError(
            code: .connectionFailed,
            message: detail.map { "连接失败: \($0)" } ?? "无法连接到服务器，请检查网络后重试",
            severity: .error,
            underlyingError: detail
        )
    }

    public static func networkTimeout() -> AppError {
        AppError(
            code: .networkTimeout,
            message: "网络请求超时，请检查网络连接",
            severity: .warning
        )
    }

    public static func serverError(_ statusCode: Int? = nil) -> AppError {
        let message = statusCode.map { "服务器错误 (HTTP \($0))" } ?? "服务器错误，请稍后重试"
        return AppError(
            code: .serverError,
            message: message,
            severity: .error
        )
    }

    public static func audioInterrupted() -> AppError {
        AppError(
            code: .audioInterrupted,
            message: "音频被系统中断（如来电），请重新开始",
            severity: .warning
        )
    }

    public static func playbackFailed(_ detail: String) -> AppError {
        AppError(
            code: .playbackFailed,
            message: "播放失败: \(detail)",
            severity: .warning,
            underlyingError: detail
        )
    }

    /// 朗读合成失败但文字已保存：只显示简短提示，原因写进 underlyingError 与日志
    public static func speechSynthesisFailed(_ detail: String) -> AppError {
        AppError(
            code: .playbackFailed,
            message: "朗读合成失败，文字已保存，可点「朗读」重试",
            severity: .warning,
            underlyingError: detail
        )
    }

    public static func recordingFailed(_ detail: String) -> AppError {
        AppError(
            code: .recordingFailed,
            message: "录音失败: \(detail)",
            severity: .error,
            underlyingError: detail
        )
    }

    public static func parseFailed(_ detail: String) -> AppError {
        AppError(
            code: .parseFailed,
            message: "数据解析失败，请重试",
            severity: .warning,
            underlyingError: detail
        )
    }

    public static func dataCorrupted(_ detail: String? = nil) -> AppError {
        AppError(
            code: .dataCorrupted,
            message: detail ?? "数据已损坏",
            severity: .error,
            underlyingError: detail
        )
    }

    public static func unknown(_ detail: String) -> AppError {
        AppError(
            code: .unknown,
            message: detail,
            severity: .error,
            underlyingError: detail
        )
    }
}
