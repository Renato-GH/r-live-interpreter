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
            message: String(localized: "Save a valid OpenAI API key in Settings", bundle: .module),
            severity: .critical
        )
    }

    public static func quotaExceeded() -> AppError {
        AppError(
            code: .quotaExceeded,
            message: String(localized: "Your API quota is used up. Check the OpenAI dashboard.", bundle: .module),
            severity: .critical
        )
    }

    public static func microphonePermissionDenied() -> AppError {
        AppError(
            code: .microphonePermissionDenied,
            message: String(localized: "Microphone access is denied. Turn it on in your system settings.", bundle: .module),
            severity: .critical
        )
    }

    public static func connectionFailed(_ detail: String? = nil) -> AppError {
        AppError(
            code: .connectionFailed,
            message: detail.map { String(localized: "Couldn’t connect: \($0)", bundle: .module) } ?? String(localized: "Couldn’t reach the server. Check your network and try again.", bundle: .module),
            severity: .error,
            underlyingError: detail
        )
    }

    public static func networkTimeout() -> AppError {
        AppError(
            code: .networkTimeout,
            message: String(localized: "The request timed out. Check your network connection.", bundle: .module),
            severity: .warning
        )
    }

    public static func serverError(_ statusCode: Int? = nil) -> AppError {
        let message = statusCode.map { String(localized: "Server error (HTTP \($0))", bundle: .module) } ?? String(localized: "Server error. Try again later.", bundle: .module)
        return AppError(
            code: .serverError,
            message: message,
            severity: .error
        )
    }

    public static func audioInterrupted() -> AppError {
        AppError(
            code: .audioInterrupted,
            message: String(localized: "The system interrupted the audio, for example for a call. Start again.", bundle: .module),
            severity: .warning
        )
    }

    public static func playbackFailed(_ detail: String) -> AppError {
        AppError(
            code: .playbackFailed,
            message: String(localized: "Couldn’t play the audio: \(detail)", bundle: .module),
            severity: .warning,
            underlyingError: detail
        )
    }

    /// 朗读合成失败但文字已保存：只显示简短提示，原因写进 underlyingError 与日志
    public static func speechSynthesisFailed(_ detail: String) -> AppError {
        AppError(
            code: .playbackFailed,
            message: String(localized: "Couldn’t create speech. The text is saved. Use “Play” to try again.", bundle: .module),
            severity: .warning,
            underlyingError: detail
        )
    }

    public static func recordingFailed(_ detail: String) -> AppError {
        AppError(
            code: .recordingFailed,
            message: String(localized: "Couldn’t record: \(detail)", bundle: .module),
            severity: .error,
            underlyingError: detail
        )
    }

    public static func parseFailed(_ detail: String) -> AppError {
        AppError(
            code: .parseFailed,
            message: String(localized: "Couldn’t read the data. Try again.", bundle: .module),
            severity: .warning,
            underlyingError: detail
        )
    }

    public static func dataCorrupted(_ detail: String? = nil) -> AppError {
        AppError(
            code: .dataCorrupted,
            message: detail ?? String(localized: "The data is damaged", bundle: .module),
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
