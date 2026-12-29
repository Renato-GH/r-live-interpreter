import SwiftUI
import SwiftData
#if os(macOS)
import AppKit
#endif

public struct MessageBubbleSnapshot: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let isUser: Bool
    public let originalText: String
    public let translatedText: String?
    public let audioData: Data?
    public let audioAssetId: String?
    public let languageFlag: String
    public let timestamp: Date
    /// 点「朗读」要念的文字：有译文念译文；跟读念例句 / 反馈本身，不念翻译和分数
    public let speechText: String

    public var hasAudio: Bool {
        audioData != nil || audioAssetId != nil
    }

    public var hasReadableText: Bool {
        if let translatedText, !translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        return !originalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public init(
        id: UUID,
        isUser: Bool,
        originalText: String,
        translatedText: String?,
        audioData: Data?,
        audioAssetId: String?,
        languageFlag: String,
        timestamp: Date,
        speechText: String? = nil
    ) {
        self.id = id
        self.isUser = isUser
        self.originalText = originalText
        self.translatedText = translatedText
        self.audioData = audioData
        self.audioAssetId = audioAssetId
        self.languageFlag = languageFlag
        self.timestamp = timestamp
        let translated = (translatedText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        self.speechText = speechText
            ?? (translated.isEmpty ? originalText.trimmingCharacters(in: .whitespacesAndNewlines) : translated)
    }

    /// `audioData`：刚合成、不写进 `Message` 的音频
    public init(message: Message, audioData: Data? = nil) {
        self.init(
            id: message.id,
            isUser: message.isUser,
            originalText: message.originalText,
            translatedText: message.translatedText,
            audioData: audioData ?? message.audioData,
            audioAssetId: message.audioAssetId,
            languageFlag: message.languageFlag,
            timestamp: message.timestamp,
            speechText: message.practiceSession?.type == .shadowing ? message.originalText : nil
        )
    }
}

// MARK: - Message Bubble
/// 消息气泡组件
/// 注意：渲染层只持有 MessageBubbleSnapshot 这样的值类型快照，避免 SwiftData `@Model`
/// 直接进入按钮与重绘路径后，在 macOS 26 + Swift 6 的事务刷新阶段触发隔离检查崩溃。
public struct MessageBubble: View {
    private let snapshot: MessageBubbleSnapshot
    public let onPlay: (() -> Void)?
    public let isPlaying: Bool
    public let isPaused: Bool
    public let playbackSpeed: PlaybackSpeed
    /// 正在补合成朗读（历史详情）
    public let isSynthesizing: Bool
    /// 上一次补合成失败，按钮显示「重试」
    public let isSynthesisFailed: Bool

    // 从外部传入的设置值（init 时提取，避免 @EnvironmentObject 触发 actor isolation 检查）
    private let messageFontScale: Double
    private let isWebRTCMode: Bool
    private let isCompactWidth: Bool

    // MARK: - Initialization
    public init(
        snapshot: MessageBubbleSnapshot,
        onPlay: (() -> Void)? = nil,
        isPlaying: Bool = false,
        isPaused: Bool = false,
        playbackSpeed: PlaybackSpeed = .normal,
        isSynthesizing: Bool = false,
        isSynthesisFailed: Bool = false,
        messageFontScale: Double = 1.0,
        isWebRTCMode: Bool = false,
        isCompactWidth: Bool = false
    ) {
        self.snapshot = snapshot
        self.onPlay = onPlay
        self.isPlaying = isPlaying
        self.isPaused = isPaused
        self.playbackSpeed = playbackSpeed
        self.isSynthesizing = isSynthesizing
        self.isSynthesisFailed = isSynthesisFailed
        self.messageFontScale = messageFontScale
        self.isWebRTCMode = isWebRTCMode
        self.isCompactWidth = isCompactWidth
    }

    public init(
        message: Message,
        onPlay: (() -> Void)? = nil,
        isPlaying: Bool = false,
        isPaused: Bool = false,
        playbackSpeed: PlaybackSpeed = .normal,
        isSynthesizing: Bool = false,
        isSynthesisFailed: Bool = false,
        messageFontScale: Double = 1.0,
        isWebRTCMode: Bool = false,
        isCompactWidth: Bool = false
    ) {
        self.init(
            snapshot: MessageBubbleSnapshot(message: message),
            onPlay: onPlay,
            isPlaying: isPlaying,
            isPaused: isPaused,
            playbackSpeed: playbackSpeed,
            isSynthesizing: isSynthesizing,
            isSynthesisFailed: isSynthesisFailed,
            messageFontScale: messageFontScale,
            isWebRTCMode: isWebRTCMode,
            isCompactWidth: isCompactWidth
        )
    }

    // MARK: - Body
    public var body: some View {
        HStack(alignment: .bottom, spacing: AppSpacing.sm) {
            if snapshot.isUser { Spacer() }

            VStack(alignment: snapshot.isUser ? .trailing : .leading, spacing: AppSpacing.xs) {
                // 原文
                if !snapshot.originalText.isEmpty {
                    Text(snapshot.originalText)
                        .font(.system(size: scaledMessageFontSize(16, scale: messageFontScale)))
                        .foregroundStyle(textForegroundColor)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, AppSpacing.md)
                        .padding(.top, AppSpacing.md)
                }

                // 分隔线
                if !snapshot.originalText.isEmpty && snapshot.translatedText != nil {
                    HStack(spacing: AppSpacing.xs) {
                        Rectangle()
                            .fill(separatorColor)
                            .frame(height: 1)

                        Text(String(localized: "Translated Text", bundle: .module))
                            .font(.system(size: scaledMessageFontSize(14, scale: messageFontScale)))
                            .foregroundStyle(.secondary)

                        Rectangle()
                            .fill(separatorColor)
                            .frame(height: 1)
                    }
                    .padding(.horizontal, AppSpacing.md)
                    .padding(.vertical, AppSpacing.xs)
                }

                // 译文
                if let translatedText = snapshot.translatedText {
                    Text(translatedText)
                        .font(.system(size: scaledMessageFontSize(14, scale: messageFontScale)))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, AppSpacing.md)
                        .padding(.bottom, AppSpacing.md)
                }

                // 底部工具栏
                HStack(spacing: AppSpacing.sm) {
                    if snapshot.hasAudio || canGenerateSpeech {
                        playButton
                    } else if !snapshot.isUser && isWebRTCMode {
                        unavailablePlayButton
                    }

                    messageMetadata
                }
                .padding(.horizontal, AppSpacing.md)
                .padding(.bottom, AppSpacing.sm)
            }
            .background(bubbleBackgroundColor)
            .clipShape(RoundedRectangle(cornerRadius: bubbleCornerRadius))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: maxWidth, alignment: snapshot.isUser ? .trailing : .leading)
            .shadow(color: .black.opacity(0.05), radius: 4, y: 2)

            if !snapshot.isUser { Spacer() }
        }
    }

    private var messageMetadata: some View {
        HStack(spacing: AppSpacing.xs) {
            Text(snapshot.languageFlag)
                .font(.system(size: scaledMessageFontSize(14, scale: messageFontScale)))
                .padding(.horizontal, AppSpacing.sm)
                .padding(.vertical, AppSpacing.xs)
                .background(.ultraThinMaterial)
                .clipShape(Capsule())

            Text(snapshot.timestamp, style: .time)
                .font(.system(size: scaledMessageFontSize(14, scale: messageFontScale)))
                .foregroundStyle(.secondary.opacity(0.7))
        }
    }

    // MARK: - Computed Properties (nonisolated 避免 MainActor.assumeIsolated 检查)
    nonisolated private var textForegroundColor: Color {
        .primary
    }

    nonisolated private var separatorColor: Color {
        .secondary.opacity(0.2)
    }

    nonisolated private var bubbleBackgroundColor: Color {
        .messageBubbleAI
    }

    nonisolated private var bubbleCornerRadius: CGFloat {
        AppCornerRadius.bubble
    }

    nonisolated private var maxWidth: CGFloat {
        #if os(macOS)
        return AppLayout.messageBubbleMaxWidthMac
        #else
        return isCompactWidth ? AppLayout.messageBubbleMaxWidthCompact : AppLayout.messageBubbleMaxWidthRegular
        #endif
    }

    nonisolated private var playButtonColor: Color {
        .white
    }

    nonisolated private var canGenerateSpeech: Bool {
        snapshot.hasReadableText && !(isWebRTCMode && !snapshot.isUser)
    }

    /// 播放按钮图标
    nonisolated private var playButtonIcon: String {
        if isSynthesizing { return "hourglass" }
        if isPlaying { return "stop.fill" }
        return isSynthesisFailed ? "arrow.clockwise" : "play.fill"
    }

    /// 播放按钮文字
    nonisolated private var playButtonText: String {
        if isSynthesizing {
            return String(localized: "Wait…", bundle: .module)
        } else if isPlaying {
            return String(localized: "Stop", bundle: .module)
        } else if isSynthesisFailed {
            return String(localized: "Retry", bundle: .module)
        } else if isPaused {
            return String(localized: "Paused", bundle: .module)
        } else {
            return playbackSpeed == .slow ? String(localized: "Slow", bundle: .module) : String(localized: "Play", bundle: .module)
        }
    }

    @ViewBuilder
    private var playButton: some View {
        #if os(macOS)
        MacOSMessageBubbleActionButton(
            title: playButtonText,
            systemImageName: playButtonIcon,
            fontSize: scaledMessageFontSize(14, scale: messageFontScale),
            foregroundColor: .alternateSelectedControlTextColor,
            action: {
                onPlay?()
            }
        )
        .frame(width: AppLayout.messagePlayButtonSize.width, height: AppLayout.messagePlayButtonSize.height)
        .background(playButtonBackground)
        .overlay {
            HStack(spacing: AppLayout.capsuleIconSpacing) {
                Image(systemName: playButtonIcon)
                    .font(.system(size: scaledMessageFontSize(13, scale: messageFontScale), weight: .semibold))
                Text(playButtonText)
                    .font(.system(size: scaledMessageFontSize(14, scale: messageFontScale), weight: .semibold))
            }
            .foregroundStyle(.white)
            .allowsHitTesting(false)
        }
        .overlay(
            Capsule()
                .stroke(Color.primary.opacity(0.10), lineWidth: 1)
        )
        .clipShape(Capsule())
        .shadow(color: playButtonBackground.opacity(0.16), radius: 5, y: 2)
        .help(String(localized: "Play or stop this message’s audio", bundle: .module))
        #else
        Button {
            onPlay?()
        } label: {
            HStack(spacing: AppSpacing.xs) {
                Image(systemName: playButtonIcon)
                    .font(.system(size: scaledMessageFontSize(14, scale: messageFontScale)))
                Text(playButtonText)
                    .font(.system(size: scaledMessageFontSize(14, scale: messageFontScale)))
            }
            .foregroundStyle(playButtonColor)
            .padding(.horizontal, AppSpacing.md)
            .padding(.vertical, AppSpacing.sm)
            .background(playButtonBackground)
            .overlay(
                Capsule()
                    .stroke(Color.primary.opacity(0.12), lineWidth: 1)
            )
            .clipShape(Capsule())
        }
        .buttonStyle(.borderless)
        #endif
    }

    private var unavailablePlayButton: some View {
        HStack(spacing: AppSpacing.xs) {
            Image(systemName: "speaker.slash.fill")
                .font(.system(size: scaledMessageFontSize(14, scale: messageFontScale)))
            Text(String(localized: "Can’t play", bundle: .module))
                .font(.system(size: scaledMessageFontSize(14, scale: messageFontScale)))
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, AppSpacing.md)
        .padding(.vertical, AppSpacing.sm)
        .background(Color.secondary.opacity(0.12))
        .clipShape(Capsule())
        #if os(macOS)
        .help(String(localized: "In WebRTC mode the server plays AI audio directly, so it can’t be saved or replayed", bundle: .module))
        #endif
    }

    nonisolated private var playButtonBackground: Color {
        isPlaying ? .recording : .accentColor
    }
}

#if os(macOS)
private struct MacOSMessageBubbleActionButton: NSViewRepresentable {
    let title: String
    let systemImageName: String
    let fontSize: CGFloat
    let foregroundColor: NSColor
    let action: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(action: action)
    }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: title, target: context.coordinator, action: #selector(Coordinator.performAction(_:)))
        button.isBordered = false
        button.isTransparent = true
        button.bezelStyle = .regularSquare
        button.setButtonType(.momentaryPushIn)
        button.imagePosition = .imageLeading
        button.alignment = .center
        button.focusRingType = .none
        button.toolTip = String(localized: "Play or stop this message’s audio", bundle: .module)
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        update(button)
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.action = action
        update(button)
    }

    private func update(_ button: NSButton) {
        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        button.font = font
        button.attributedTitle = NSAttributedString(
            string: title,
            attributes: [
                .font: font,
                .foregroundColor: foregroundColor
            ]
        )

        let image = NSImage(systemSymbolName: systemImageName, accessibilityDescription: title)
        image?.isTemplate = true
        button.image = image
        button.contentTintColor = foregroundColor
    }

    final class Coordinator: NSObject {
        var action: () -> Void

        init(action: @escaping () -> Void) {
            self.action = action
        }

        @objc func performAction(_ sender: NSButton) {
            action()
        }
    }
}
#endif
