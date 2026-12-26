import SwiftUI

// MARK: - App Error Banner
/// 应用错误横幅组件
public struct AppErrorBanner: View {
    public let error: AppError
    public let onRetry: (() -> Void)?
    public let onDismiss: () -> Void

    public init(error: AppError, onRetry: (() -> Void)? = nil, onDismiss: @escaping () -> Void) {
        self.error = error
        self.onRetry = onRetry
        self.onDismiss = onDismiss
    }

    public var body: some View {
        VStack(spacing: AppSpacing.sm) {
            HStack(spacing: AppSpacing.md) {
                Image(systemName: iconName)
                    .font(.title3)
                    .foregroundStyle(iconColor)

                VStack(alignment: .leading, spacing: AppSpacing.xs) {
                    Text(error.message)
                        .font(.subheadline)
                        .foregroundStyle(.primary)

                    if let recovery = recoverySuggestion {
                        Text(recovery)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                if error.showsRetry, let onRetry = onRetry {
                    Button(action: onRetry) {
                        Image(systemName: "arrow.clockwise")
                            .font(.callout)
                    }
                    .buttonStyle(.bordered)
                }

                Button(action: onDismiss) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(AppSpacing.md)
        .background(backgroundColor)
        .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.card))
        .shadow(color: .black.opacity(0.1), radius: 4, y: 2)
        .padding(.horizontal, AppSpacing.md)
    }

    private var iconName: String {
        switch error.code {
        case .connectionFailed, .networkTimeout:
            return "wifi.slash"
        case .serverError:
            return "server.rack"
        case .invalidAPIKey, .quotaExceeded:
            return "lock.fill"
        case .microphonePermissionDenied, .recordingFailed:
            return "mic.slash.fill"
        case .playbackFailed:
            return "speaker.slash.fill"
        case .parseFailed, .dataCorrupted:
            return "exclamationmark.triangle.fill"
        case .audioInterrupted:
            return "phone.fill"
        case .unknown:
            return "exclamationmark.circle.fill"
        }
    }

    private var iconColor: Color {
        switch error.severity {
        case .info:
            return .accentColor
        case .warning:
            return .processing
        case .error:
            return .recording
        case .critical:
            return .critical
        }
    }

    private var recoverySuggestion: String? {
        switch error.code {
        case .connectionFailed, .networkTimeout:
            return "请检查网络连接"
        case .serverError:
            return "服务器暂时不可用，请稍后重试"
        case .invalidAPIKey, .quotaExceeded:
            return "请检查 API Key 设置"
        case .microphonePermissionDenied:
            return "请检查麦克风权限"
        default:
            return nil
        }
    }

    private var backgroundColor: Color {
        #if os(macOS)
        Color(nsColor: .controlBackgroundColor).opacity(0.9)
        #else
        Color(uiColor: .secondarySystemGroupedBackground)
        #endif
    }
}
