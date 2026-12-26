import SwiftUI

// MARK: - App Spacing
/// 应用间距常量
public struct AppSpacing {
    public static let xs: CGFloat = 4
    public static let sm: CGFloat = 8
    public static let md: CGFloat = 16
    public static let lg: CGFloat = 24
    public static let xl: CGFloat = 32
    public static let xxl: CGFloat = 48
    /// sm 与 md 之间的一档（横幅、按钮内边距）
    public static let ms: CGFloat = 12
}

// MARK: - App Layout
/// 组件尺寸常量（固定像素的控件尺寸集中在这里，不在视图里写数字）
public struct AppLayout {
    /// 消息气泡最大宽度：macOS / iOS 窄屏 / iOS 常规宽度
    public static let messageBubbleMaxWidthMac: CGFloat = 520
    public static let messageBubbleMaxWidthCompact: CGFloat = 280
    public static let messageBubbleMaxWidthRegular: CGFloat = 400
    /// macOS 消息气泡播放按钮
    public static let messagePlayButtonSize = CGSize(width: 74, height: 32)
    /// 胶囊按钮里图标与文字的间距
    public static let capsuleIconSpacing: CGFloat = 5
    /// 麦克风主按钮直径：iOS / macOS
    public static let micButtonDiameterIOS: CGFloat = 72
    public static let micButtonDiameterMac: CGFloat = 64
    /// 麦克风聆听波纹的布局直径：麦克风位固定按它占位，状态切换时两侧按钮不跟着移动
    public static let micRippleDiameter: CGFloat = 104
    /// 沉浸模式底部圆形按钮（旋转 / 退出）直径
    public static let immersiveControlButtonSize: CGFloat = 50
    /// macOS 会话开始 / 结束胶囊按钮高度
    public static let sessionButtonHeight: CGFloat = 38
}

// MARK: - App Corner Radius
/// 应用圆角常量
public struct AppCornerRadius {
    public static let button: CGFloat = 12
    public static let bubble: CGFloat = 18
    public static let card: CGFloat = 16
}

// MARK: - CGFloat Extensions
extension CGFloat {
    public static var xs: CGFloat { 4 }
    public static var sm: CGFloat { 8 }
    public static var md: CGFloat { 16 }
    public static var lg: CGFloat { 24 }
    public static var xl: CGFloat { 32 }
    public static var xxl: CGFloat { 48 }
}

// MARK: - Font Extensions
/// 应用字体规范 - 所有字体跟随系统设置，最小不小于14pt
/// 
/// 使用建议：
/// - appLargeTitle: 大标题（约26-34pt，依系统设置）
/// - appTitle: 页面标题（约22-28pt）
/// - title2: 次级标题（约18-24pt）
/// - title3: 小标题（约16-20pt）
/// - body: 正文内容（约14-18pt）
/// - messagePrimary: 消息气泡主文本（约15-19pt）
/// - messageSecondary: 消息气泡次文本（约14-17pt）
/// - buttonPrimary: 主要按钮（约15-18pt）
/// - buttonSecondary: 次要按钮（约14-16pt）
/// - statusLabel: 状态标签（约13-16pt，最小13pt）
/// - statusLabelSmall: 小状态标签（约12-15pt，最小12pt，仅用于空间受限区域）
/// - label: 表单标签（约14-16pt）
/// - caption: 说明文字（约13-15pt，最小13pt）
extension Font {
    /// 大标题（自动跟随系统设置）
    public static var appLargeTitle: Font { .largeTitle.bold() }
    
    /// 页面标题（自动跟随系统设置）
    public static var appTitle: Font { .title.bold() }
    
    /// 次级标题（自动跟随系统设置）
    public static var appTitle2: Font { .title2.bold() }
    
    /// 小标题（自动跟随系统设置）
    public static var appTitle3: Font { .title3 }
    
    /// 正文（自动跟随系统设置，最小约14pt）
    public static var appBody: Font { .body }
    
    /// 消息气泡主文本（比body略大，确保可读性）
    public static var messagePrimary: Font { .body }
    
    /// 消息气泡次文本（译文等）
    public static var messageSecondary: Font { .callout }
    
    /// 主要按钮文字
    public static var buttonPrimary: Font { .headline }
    
    /// 次要按钮文字
    public static var buttonSecondary: Font { .subheadline }
    
    /// 状态标签（连接状态、麦克风状态等）
    /// 使用 body + smaller 缩放，确保不小于13pt
    public static var statusLabel: Font { .callout }
    
    /// 小状态标签（空间受限时使用）
    /// 使用callout，确保不小于12pt
    public static var statusLabel2: Font { .callout.weight(.medium) }
    
    /// 表单标签
    public static var label: Font { .body.weight(.medium) }
    
    /// 说明文字/提示（不再使用caption，改用callout）
    public static var caption: Font { .callout }
    
    /// 最小字体（仅用于极端受限空间，不小于12pt）
    /// 警告：仅在确实需要时使用
    public static var minimum: Font { .footnote }
    
    /// 固定大小字体（用于图标或特殊展示）
    /// 这些不跟随系统设置，用于特定视觉元素
    public static func fixedSize(_ size: CGFloat) -> Font {
        .system(size: size)
    }
}

// MARK: - 动态字体大小帮助函数（跨平台）
#if os(iOS)
import UIKit

/// 返回随系统设置缩放的字体大小，但保证不小于最小值
/// - Parameters:
///   - baseSize: 基础字体大小（标准系统设置下）
///   - minSize: 最小字体大小（默认14）
/// - Returns: 缩放后的字体大小
public func scaledFontSize(_ baseSize: CGFloat, minSize: CGFloat = 14) -> CGFloat {
    let metrics = UIFontMetrics(forTextStyle: .body)
    let scaledSize = metrics.scaledValue(for: baseSize)
    return max(scaledSize, minSize)
}
#elseif os(macOS)
import AppKit

/// macOS 字体大小计算
/// 注意：macOS 上 SwiftUI 字体会自动跟随系统设置，这里只保证最小值
public func scaledFontSize(_ baseSize: CGFloat, minSize: CGFloat = 14) -> CGFloat {
    // macOS 上使用系统字体缩放
    let font = NSFont.systemFont(ofSize: baseSize)
    let scaledSize = font.pointSize
    return max(scaledSize, minSize)
}
#endif

// MARK: - 消息气泡字体缩放帮助函数
/// 根据缩放比例计算字体大小
/// - Parameters:
///   - baseSize: 基础字体大小
///   - scale: 用户设置的缩放比例 (0.8 - 1.5)
///   - minSize: 最小字体大小（默认14）
/// - Returns: 缩放后的字体大小
public func scaledMessageFontSize(_ baseSize: CGFloat, scale: Double, minSize: CGFloat = 14) -> CGFloat {
    let scaledSize = baseSize * scale
    return max(scaledSize, minSize)
}
