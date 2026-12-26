import SwiftUI

// MARK: - Semantic Colors
extension Color {
    /// 品牌色 - 使用系统强调色，跟随用户主题设置
    public static var brand: Color { .accentColor }

    /// 强调色 - 使用系统强调色
    public static var accent: Color { .accentColor }

    /// 录音中状态色
    public static var recording: Color { Color(.systemRed) }

    /// 处理中状态色
    public static var processing: Color { Color(.systemOrange) }

    /// 警告状态色
    public static var warning: Color { Color(.systemYellow) }

    /// 成功状态色
    public static var success: Color { Color(.systemGreen) }

    /// 思考中状态色
    public static var thinking: Color { Color(.systemIndigo) }

    /// 严重错误色（错误横幅 critical 级别）
    public static var critical: Color { Color(.systemPurple) }

    /// 聊天背景色
    public static var chatBackground: Color {
        #if os(macOS)
        return Color(nsColor: .windowBackgroundColor)
        #else
        return Color(uiColor: .systemGroupedBackground)
        #endif
    }

    /// 分组背景色
    public static var groupedBackground: Color {
        #if os(macOS)
        return Color(nsColor: .controlBackgroundColor)
        #else
        return Color(uiColor: .secondarySystemGroupedBackground)
        #endif
    }

    /// 用户消息气泡色 - 使用系统强调色
    public static var messageBubbleUser: Color { .accentColor }

    /// AI 消息气泡色
    public static var messageBubbleAI: Color {
        #if os(macOS)
        return Color(nsColor: .controlBackgroundColor)
        #else
        return Color(uiColor: .secondarySystemGroupedBackground)
        #endif
    }

    /// 毛玻璃特效颜色（浅色）
    public static var glass: Color { Color.white.opacity(0.15) }

    /// 毛玻璃特效颜色（深色）
    public static var glassDark: Color { Color.black.opacity(0.1) }

    /// 麦克风空闲状态色 - 灰色（麦克风关闭）
    public static var micIdle: Color { Color(.systemGray) }

    /// 麦克风激活状态色 - 绿色（VAD自动模式下麦克风开启）
    public static var micActive: Color { Color(.systemGreen) }

    /// 麦克风控件状态色 - 保持向后兼容
    public static var micListening: Color { Color(.systemGreen) }

    /// 麦克风处理状态色
    public static var micProcessing: Color { Color(.systemOrange) }

    /// 麦克风错误状态色
    public static var micError: Color { Color(.systemRed) }
}
