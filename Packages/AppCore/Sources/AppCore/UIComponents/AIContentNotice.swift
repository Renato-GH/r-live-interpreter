import SwiftUI

// MARK: - AI Content Notice
/// 会话页常驻的一行小字，说明译文和语音由 AI 生成
public struct AIContentNotice: View {
    public init() {}

    public var body: some View {
        if LocalDefaults.shared.hidesAIContentNotice != true {
            Text(String(localized: "AI translations and speech may contain mistakes", bundle: .module))
                .font(.statusLabel)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, AppSpacing.md)
                .padding(.vertical, AppSpacing.xs)
                .frame(maxWidth: .infinity)
        }
    }
}
