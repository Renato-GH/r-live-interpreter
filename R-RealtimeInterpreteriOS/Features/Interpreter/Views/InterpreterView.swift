import SwiftUI
import SwiftData
import AppCore

// MARK: - Interpreter View
/// 翻译模式主视图
struct InterpreterView: View {
    // MARK: - Environment
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var settings: AppSettings

    // MARK: - State
    @State private var viewModel: InterpreterViewModel?
    @State private var showImmersiveMode = false

    // MARK: - Body
    var body: some View {
        ZStack {
            if let viewModel = viewModel {
                InterpreterScreen(
                    viewModel: viewModel,
                    showImmersiveMode: $showImmersiveMode
                )
                .fullScreenCover(isPresented: $showImmersiveMode) {
                    ImmersiveTranslationView(viewModel: viewModel)
                }
            } else {
                loadingView
            }
        }
        .onAppear {
            setupViewModel()
            // 从其他 Tab/设置页返回——恢复采集并提示（未挂起时为空操作）；
            // 带上当前 scenePhase，隐藏 Tab 漏收的前后台变化在此校正
            viewModel?.setPresence(pageVisible: true, sceneActive: scenePhase != .background)
        }
        .onDisappear {
            // iOS 上 present fullScreenCover 也会触发本视图的 onDisappear；
            // 沉浸模式打开期间不能清理会话（cleanup 会断开正在进行的连接），
            // 仅在真正离开页面（cover 已关闭）时处理
            guard !showImmersiveMode else { return }
            // 离开页面改为停采集+保连接（超时兜底自动结束），
            // 切设置/切 Tab 不再断连会话；未连接/Non-RT 仍走完整清理
            viewModel?.setPageVisible(false)
        }
        .onChange(of: scenePhase) { _, phase in
            // 不支持后台翻译，进后台按离页挂起处理；.inactive（控制中心、来电横幅）不挂起
            guard phase != .inactive else { return }
            viewModel?.setSceneActive(phase == .active)
        }
    }

    // MARK: - Loading View
    private var loadingView: some View {
        VStack(spacing: AppSpacing.lg) {
            ProgressView()
                .scaleEffect(1.5)

            Text("Starting up…")
                .font(.messagePrimary)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.chatBackground)
    }

    // MARK: - Setup
    private func setupViewModel() {
        // fullScreenCover 弹出/关闭会再次触发 onAppear；已有 ViewModel 时不得
        // 重建，否则正在进行的会话与消息列表被整体丢弃
        guard viewModel == nil else { return }
        let vm = InterpreterViewModel(
            audioRecorder: AudioRecorderIOS(),
            audioPlayer: AudioPlayerIOS(),
            modelContext: modelContext,
            settings: settings
        )
        self.viewModel = vm
    }
}

private struct InterpreterScreen: View {
    @ObservedObject var viewModel: InterpreterViewModel
    @EnvironmentObject private var settings: AppSettings
    @Binding var showImmersiveMode: Bool
    @State private var showSideDrawer = false
    @State private var showHistory = false

    /// 消息列表底部透明滚动锚点高度：为底部会话控制/麦克风区预留，
    /// 与 macOS Interpreter 的底部 120pt 预留语义一致
    private static let bottomScrollClearance: CGFloat = 120

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                header

                AIContentNotice()

                if let appError = viewModel.appError {
                    AppErrorBanner(
                        error: appError,
                        onRetry: appError.showsRetry ? { Task { await viewModel.startSession() } } : nil,
                        onDismiss: { viewModel.dismissError() }
                    )
                    .transition(.opacity)
                }

                if let infoHint = viewModel.infoHint {
                    AppInfoHint(text: infoHint)
                        .transition(.opacity)
                }

                // 消息列表或空状态
                if viewModel.connectionState == .connected {
                    messageList
                } else {
                    emptyStateView
                }

                Spacer()

                // 会话控制栏
                SessionControlBar(
                    isConnected: viewModel.connectionState == .connected,
                    isConnecting: viewModel.connectionState == .connecting || viewModel.connectionState == .reconnecting,
                    onStart: { Task { await viewModel.startSession() } },
                    onEnd: { Task { await viewModel.endSession() } }
                )

                // 麦克风控制（仅在连接状态下显示）
                if viewModel.connectionState == .connected {
                    microphoneControl
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .background(Color.chatBackground)
            .sideDrawerGesture(isPresented: $showSideDrawer)

            SideDrawerView(
                isPresented: $showSideDrawer,
                interpreterViewModel: viewModel,
                practiceSessions: nil,
                onShowHistory: { showHistory = true },
                onResumeSession: nil,
                onReconnect: { Task { await viewModel.restartSession() } },
                onImmersiveMode: viewModel.connectionState == .connected ? { showImmersiveMode = true } : nil
            )
        }
        .sheet(isPresented: $showHistory) {
            NavigationStack {
                InterpreterHistoryView()
            }
        }
        .onDisappear {
            // 抽屉是临时浮层，切 Tab / 进沉浸模式离开页面时收起，回来不再保持展开
            showSideDrawer = false
        }
    }

    private var emptyStateView: some View {
        EmptySessionView(
            title: String(localized: "Interpreter"),
            subtitle: String(localized: "Live two-way translation with voice input and speech\nTap the button below to start"),
            icon: "arrow.triangle.2.circlepath"
        )
    }

    private var header: some View {
        HStack(spacing: AppSpacing.sm) {
            Button(action: { withAnimation { showSideDrawer = true } }) {
                Image(systemName: "sidebar.leading")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)

            Spacer()

            HStack(spacing: AppSpacing.xs) {
                Circle()
                    .fill(connectionStatusColor)
                    .frame(width: 8, height: 8)

                Text(viewModel.connectionState.localizedName)
                    .font(.statusLabel)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, AppSpacing.md)
        .padding(.vertical, AppSpacing.sm)
        .background(Color.chatBackground)
    }

    private var connectionStatusColor: Color {
        switch viewModel.connectionState {
        case .connected: return .success
        case .connecting, .reconnecting: return .processing
        case .disconnected: return .secondary
        }
    }

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: AppSpacing.md) {
                    ForEach(viewModel.messageSnapshots) { snapshot in
                        messageBubble(for: snapshot, proxy: proxy)
                    }

                    // 底部留白（与 macOS 一致）：滚到底时最新消息停在底部控件上方
                    Color.clear
                        .frame(height: Self.bottomScrollClearance)
                }
                .padding(.horizontal, AppSpacing.md)
                .padding(.vertical, AppSpacing.sm)
            }
            // 新消息 append 在视口外时行 onAppear 永不触发——改由消息数
            // 变化驱动滚动（与 macOS 陪练三模式一致），行级 onAppear 滚动移除；最后一条长高时也滚
            .messageListAutoScroll(snapshots: viewModel.messageSnapshots)
        }
    }

    private var microphoneControl: some View {
        VStack(spacing: AppSpacing.sm) {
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
            .padding(.vertical, AppSpacing.lg)

            Text(viewModel.vadState.statusText)
                .font(.statusLabel)
                .foregroundStyle(.secondary)

            if let conversation = viewModel.currentConversation {
                HStack(spacing: AppSpacing.xs) {
                    Text(Language(rawValue: conversation.sourceLanguage)?.localizedName ?? String(localized: "My Language"))
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.callout)
                    Text(Language(rawValue: conversation.targetLanguage)?.localizedName ?? String(localized: "Other Person’s Language"))
                }
                .font(.statusLabel2)
                .foregroundStyle(.tertiary)
                .padding(.bottom, AppSpacing.md)
            }
        }
        .padding(.bottom, AppSpacing.md)
    }

    // MARK: - Message Bubble Helper
    /// 列表只用值类型快照；播放时才按 id 取 `Message`（走 playStoredMessage，保留按会话录制模式判断 TTS）
    private func messageBubble(for snapshot: MessageBubbleSnapshot, proxy: ScrollViewProxy) -> some View {
        let messageId = snapshot.id

        return MessageBubble(
            snapshot: snapshot,
            onPlay: snapshot.hasAudio ? {
                Task { @MainActor in
                    guard let msg = viewModel.messages.first(where: { $0.id == messageId }) else { return }
                    await viewModel.playMessage(msg)
                }
            } : nil,
            isPlaying: viewModel.activePlaybackMessageId == messageId && viewModel.activePlaybackIsPlaying,
            isPaused: viewModel.activePlaybackMessageId == messageId && viewModel.activePlaybackIsPaused,
            playbackSpeed: viewModel.activePlaybackMessageId == messageId ? (viewModel.activePlaybackIsPlaying ? viewModel.activePlaybackSpeed : viewModel.activePlaybackSpeed.toggle()) : .normal,
            messageFontScale: settings.messageFontScale,
            isWebRTCMode: settings.isLiveWebRTCAudio,
            isCompactWidth: false
        )
        .id(messageId)
    }
}

// MARK: - Preview
#Preview {
    InterpreterView()
        .modelContainer(for: [Conversation.self, Message.self], inMemory: true)
        .environmentObject(AppSettings())
}
