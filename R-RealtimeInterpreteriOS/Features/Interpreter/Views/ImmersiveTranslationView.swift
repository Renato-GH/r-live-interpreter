import SwiftUI
import AppCore

// MARK: - Immersive Translation View
/// 面对面沉浸翻译视图 - 屏幕上下平分，上半部分 180 度翻转
/// 适用于户外现场翻译场景
#if os(iOS)
struct ImmersiveTranslationView: View {
    @ObservedObject var viewModel: InterpreterViewModel
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss

    // MARK: - State
    @State private var isFlipped = true  // 上半部分默认翻转
    @State private var showExitConfirmation = false
    /// 底部悬浮控制栏实际高度：下半屏滚动内容按它留出底部空间，最新原文不被挡住
    @State private var controlBarHeight: CGFloat = 0

    var body: some View {
        GeometryReader { geometry in
            let halfHeight = geometry.size.height / 2

            ZStack {
                // 上半部分（翻转给对方看）
                VStack(spacing: 0) {
                    ImmersiveHalfView(
                        messages: viewModel.messageSnapshots,
                        isTopHalf: true,
                        sourceLanguage: viewModel.currentConversation?.targetLanguage ?? "it",
                        targetLanguage: viewModel.currentConversation?.sourceLanguage ?? "zh"
                    )
                    .frame(height: halfHeight)
                    .rotationEffect(.degrees(isFlipped ? 180 : 0))
                    .background(Color(.systemBackground))

                    // 分隔线
                    Divider()
                        .background(Color.secondary.opacity(0.2))

                    // 下半部分（给自己看）
                    ImmersiveHalfView(
                        messages: viewModel.messageSnapshots,
                        isTopHalf: false,
                        sourceLanguage: viewModel.currentConversation?.sourceLanguage ?? "zh",
                        targetLanguage: viewModel.currentConversation?.targetLanguage ?? "it",
                        bottomClearance: controlBarHeight + AppSpacing.xl
                    )
                    .frame(height: halfHeight)
                    // 放在列表顶部原有的留白里，不占额外高度
                    .overlay(alignment: .top) {
                        AIContentNotice()
                            .background(Color(.systemGroupedBackground))
                            .allowsHitTesting(false)
                    }
                    .background(Color(.systemGroupedBackground))
                }

                // 悬浮控制栏
                VStack {
                    Spacer()

                    HStack(spacing: AppSpacing.md) {
                        // 翻转切换按钮
                        Button(action: { withAnimation { isFlipped.toggle() } }) {
                            controlButtonLabel(systemName: "rotate.left")
                        }
                        .buttonStyle(.plain)

                        // 麦克风状态
                        MicrophoneStatusView(
                            state: viewModel.vadState,
                            onTap: {
                                Task {
                                    await viewModel.toggleRecording()
                                }
                            },
                            onPressHold: (settings.vadAutoMode || settings.appRoute == .nonRealtime) ? nil : { pressing in
                                // 手动提交：按住录音、松开发送
                                viewModel.setManualRecordingActive(pressing)
                            }
                        )
                        // 麦克风位按波纹直径固定占位，聆听 / 处理状态切换时两侧按钮不再左右跳动
                        .frame(width: AppLayout.micRippleDiameter, height: AppLayout.micRippleDiameter)

                        // 退出按钮
                        Button(action: { showExitConfirmation = true }) {
                            controlButtonLabel(systemName: "xmark")
                        }
                        .buttonStyle(.plain)
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { controlBarHeight = $0 }
                    .padding(.bottom, AppSpacing.xl)
                }
            }
        }
        .ignoresSafeArea()
        .alert("Leave Immersive Mode", isPresented: $showExitConfirmation) {
            // 退出沉浸 ≠ 结束对话——仅收起全屏沉浸层，会话与麦克风状态
            // 原样保留（fullScreenCover 消失触发的是 onAppear，无挂起路径介入）
            Button("Leave and Keep Conversation") {
                dismiss()
            }
            Button("End Conversation", role: .destructive) {
                Task {
                    await viewModel.endSession()
                    dismiss()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Leaving immersive mode takes you back to the normal view and keeps the session. Ending the conversation saves this translation.")
        }
    }

    /// 旋转 / 退出按钮外观：图标用 .primary，浅色模式下不再是白底白字
    private func controlButtonLabel(systemName: String) -> some View {
        Image(systemName: systemName)
            .font(.title3)
            .foregroundStyle(.primary)
            .frame(width: AppLayout.immersiveControlButtonSize, height: AppLayout.immersiveControlButtonSize)
            .background(.ultraThinMaterial)
            .clipShape(Circle())
            .contentShape(Circle())
    }
}

// MARK: - Immersive Half View
/// 只接收值类型快照，SwiftData `Message` 不进视图树
private struct ImmersiveHalfView: View {
    let messages: [MessageBubbleSnapshot]
    let isTopHalf: Bool
    let sourceLanguage: String
    let targetLanguage: String
    /// 底部被悬浮控制栏覆盖的高度（只有下半屏有）
    var bottomClearance: CGFloat = 0

    var filteredMessages: [MessageBubbleSnapshot] {
        if isTopHalf {
            // 上半部分显示 AI 回复（译文）
            return messages.filter { !$0.isUser }
        } else {
            // 下半部分显示用户消息（原文）
            return messages.filter { $0.isUser }
        }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: AppSpacing.md) {
                    if filteredMessages.isEmpty {
                        EmptyPlaceholderView(
                            isTopHalf: isTopHalf,
                            sourceLanguage: sourceLanguage,
                            targetLanguage: targetLanguage
                        )
                    } else {
                        ForEach(filteredMessages) { message in
                            ImmersiveMessageBubble(message: message)
                                .id(message.id)
                        }

                        // 底部留白：下半屏让出悬浮控制栏的高度，滚到底时最新原文停在控制栏上方
                        Color.clear
                            .frame(height: max(AppSpacing.xl, bottomClearance))
                            .id("bottom")
                    }
                }
                .padding(.horizontal, AppSpacing.lg)
                .padding(.top, AppSpacing.xl)
            }
            .onChange(of: filteredMessages.count) { _, _ in
                withAnimation {
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            }
        }
    }
}

// MARK: - Empty Placeholder View
private struct EmptyPlaceholderView: View {
    let isTopHalf: Bool
    let sourceLanguage: String
    let targetLanguage: String

    var body: some View {
        VStack(spacing: AppSpacing.lg) {
            Spacer()

            Image(systemName: isTopHalf ? "bubble.right.fill" : "mic.fill")
                .font(.system(size: 48))
                .foregroundStyle(.secondary.opacity(0.5))

            VStack(spacing: AppSpacing.xs) {
                Text(isTopHalf ? "The other person sees the translation here" : "Hold the microphone to talk")
                    .font(.title3)
                    .foregroundStyle(.secondary)

                HStack(spacing: AppSpacing.sm) {
                    LanguageBadge(language: sourceLanguage)
                    Image(systemName: "arrow.right")
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                    LanguageBadge(language: targetLanguage)
                }
            }

            Spacer()
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, AppSpacing.xxl)
    }
}

// MARK: - Language Badge
private struct LanguageBadge: View {
    let language: String

    var body: some View {
        HStack(spacing: 4) {
            Text(Language(rawValue: language)?.flag ?? "🌐")
            Text(Language(rawValue: language)?.localizedName ?? language)
                .font(.callout)
        }
        .padding(.horizontal, AppSpacing.sm)
        .padding(.vertical, AppSpacing.xs)
        .background(.ultraThinMaterial)
        .clipShape(Capsule())
    }
}

// MARK: - Immersive Message Bubble
private struct ImmersiveMessageBubble: View {
    let message: MessageBubbleSnapshot

    var body: some View {
        HStack {
            if message.isUser { Spacer() }

            VStack(alignment: .leading, spacing: AppSpacing.xs) {
                if !message.originalText.isEmpty {
                    Text(message.originalText)
                        .font(.title3)
                        .foregroundStyle(.primary)
                }

                if let translated = message.translatedText, !translated.isEmpty {
                    Text(translated)
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .padding(.top, AppSpacing.xs)
                }
            }
            .padding(AppSpacing.md)
            .background(
                message.isUser
                ? Color.brand.opacity(0.15)
                : Color.secondary.opacity(0.1)
            )
            .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.bubble))
            .frame(maxWidth: .infinity, alignment: message.isUser ? .trailing : .leading)

            if !message.isUser { Spacer() }
        }
    }
}

#endif

// MARK: - Preview
#if os(iOS)
import SwiftData

#Preview("Immersive View") {
    let modelContext = try! ModelContext(ModelContainer(for: Conversation.self, PracticeSession.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true)))
    let settings = AppSettings()
    let audioRecorder = AudioRecorderIOS()
    let audioPlayer = AudioPlayerIOS()

    return ImmersiveTranslationView(viewModel: InterpreterViewModel(
        audioRecorder: audioRecorder,
        audioPlayer: audioPlayer,
        modelContext: modelContext,
        settings: settings
    ))
}
#endif
