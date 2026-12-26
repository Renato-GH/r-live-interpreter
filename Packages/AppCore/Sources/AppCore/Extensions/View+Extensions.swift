import SwiftUI

// MARK: - View Extensions
extension View {
    /// 消息气泡入场动画
    public func messageBubbleAnimation(isUser: Bool) -> some View {
        self
            .offset(x: isUser ? 50 : -50)
            .opacity(0)
            .animation(
                .spring(response: 0.4, dampingFraction: 0.8),
                value: isUser
            )
    }

    /// 条件修饰符
    @ViewBuilder
    public func `if`<Content: View>(
        _ condition: Bool,
        transform: (Self) -> Content
    ) -> some View {
        if condition {
            transform(self)
        } else {
            self
        }
    }
}
