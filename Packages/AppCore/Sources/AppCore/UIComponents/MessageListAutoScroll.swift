import SwiftUI

// MARK: - Message List Auto Scroll
/// 消息列表贴底：打开时停在底部；新消息出现、或最后一条长高（音频资产到达后出现播放按钮）时滚到内容末端。
/// 原来用 ScrollViewProxy.scrollTo(最后一条 id) 按 LazyVStack 的估算高度定位，12 mini 上实测总停在离底部
/// 四十点左右，最后一条被下面的「结束对话」按钮区截掉一截。scrollTo(edge:) 按真实内容末端滚动
private struct MessageListAutoScroll: ViewModifier {
    let snapshots: [MessageBubbleSnapshot]
    @State private var position = ScrollPosition(edge: .bottom)

    func body(content: Content) -> some View {
        content
            .scrollPosition($position)
            // 停在底部时内容长高（新行量好真实高度）后仍保持贴底
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
            .onChange(of: snapshots.count) { _, _ in
                scrollToBottom()
            }
            .onChange(of: snapshots.last?.hasAudio) { _, _ in
                scrollToBottom()
            }
    }

    private func scrollToBottom() {
        guard !snapshots.isEmpty else { return }
        // 等下一轮布局：新行进入列表后再滚
        Task { @MainActor in
            withAnimation(.easeInOut(duration: 0.3)) {
                position.scrollTo(edge: .bottom)
            }
        }
    }
}

extension View {
    /// 加在消息列表的 ScrollView 上
    public func messageListAutoScroll(snapshots: [MessageBubbleSnapshot]) -> some View {
        modifier(MessageListAutoScroll(snapshots: snapshots))
    }
}
