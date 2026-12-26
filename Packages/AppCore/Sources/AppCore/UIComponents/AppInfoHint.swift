import SwiftUI

// MARK: - App Info Hint
/// 非错误类一次性信息提示（如返回会话页后的「麦克风已恢复」）；
/// 由 ViewModel 侧 infoHint 驱动并自动消失，无需手动关闭
public struct AppInfoHint: View {
    private let text: String

    public init(text: String) {
        self.text = text
    }

    public var body: some View {
        HStack(spacing: AppSpacing.md) {
            Image(systemName: "info.circle.fill")
                .font(.title3)
                .foregroundStyle(Color.accentColor)

            Text(text)
                .font(.subheadline)
                .foregroundStyle(.primary)

            Spacer(minLength: 0)
        }
        .padding(AppSpacing.md)
        .background(backgroundColor)
        .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.card))
        .shadow(color: .black.opacity(0.1), radius: 4, y: 2)
        .padding(.horizontal, AppSpacing.md)
    }

    private var backgroundColor: Color {
        #if os(macOS)
        Color(nsColor: .controlBackgroundColor).opacity(0.9)
        #else
        Color(uiColor: .secondarySystemGroupedBackground)
        #endif
    }
}
