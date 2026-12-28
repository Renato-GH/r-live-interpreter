import SwiftUI
import SwiftData
import AppKit
import AppCore

// MARK: - Interpreter View (macOS)
/// macOS 翻译模式主视图 - 移除了 iOS 特有的沉浸模式
struct InterpreterView: View {
    // MARK: - Environment
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var settings: AppSettings

    // MARK: - State
    /// 由 ContentView（每个窗口一份）持有：侧栏切走时本视图被销毁，
    /// VM 须继续存活，离页挂起和 3 分钟兜底才有人接管
    @Binding var viewModel: InterpreterViewModel?

    // MARK: - Body
    var body: some View {
        ZStack {
            if let viewModel = viewModel {
                InterpreterScreen(viewModel: viewModel)
            } else {
                loadingView
            }
        }
        .onAppear {
            setupViewModel()
            // 从侧栏其他页面返回——恢复采集并提示（未挂起时为空操作）
            viewModel?.setPageVisible(true)
        }
        .onDisappear {
            // 离开会话页改为停采集+保连接（超时兜底自动结束），
            // 侧栏切换不再断连会话；未连接/Non-RT 仍走完整清理
            viewModel?.setPageVisible(false)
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
        .navigationTitle("") // 禁用 NavigationSplitView 自动注入的空工具栏（自定义 header 已在内容内）
    }

    // MARK: - Setup
    private func setupViewModel() {
        guard viewModel == nil else { return }
        let vm = InterpreterViewModel(
            audioRecorder: AudioRecorderMacOS(),
            audioPlayer: AudioPlayerMacOS(),
            modelContext: modelContext,
            settings: settings
        )
        self.viewModel = vm
    }
}

private struct InterpreterScreen: View {
    @ObservedObject var viewModel: InterpreterViewModel
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        VStack(spacing: 0) {
            // 错误提示
            errorBanner

            AIContentNotice()

            // 消息列表或空状态
            Group {
                if viewModel.messageSnapshots.isEmpty {
                    emptyStateView
                } else {
                    messageList
                }
            }
            // 麦克风不再悬浮盖在消息上，固定在消息区底部并预留空间；
            // 滚动内容按它让出底部，最新消息停在麦克风上方
            .safeAreaInset(edge: .bottom, spacing: 0) {
                floatingMicrophone
                    .padding(.vertical, AppSpacing.md)
                    .frame(maxWidth: .infinity)
                    .background(Color.chatBackground)
            }

            // 分割线
            Divider()
                .padding(.horizontal, AppSpacing.md)

            // 底部控制栏
            bottomControlBar
                .padding(.horizontal, AppSpacing.md)
                .padding(.vertical, AppSpacing.sm)
        }
        .background(Color.chatBackground)
    }

    // MARK: - 错误提示栏
    private var errorBanner: some View {
        Group {
            // 连接模式横幅
            ConnectionModeBanner()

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
        }
    }

    // MARK: - 悬浮麦克风
    private var floatingMicrophone: some View {
        VStack(spacing: AppSpacing.xs) {
            // 麦克风按钮
            // 手动提交模式改按压手势（按住录音、松开发送），自动模式保持 AppKit 点击
            if settings.vadAutoMode == false && settings.appRoute != .nonRealtime {
                ZStack {
                    Circle()
                        .fill(microphoneBackgroundColor)
                        .frame(width: 64, height: 64)

                    Image(systemName: microphoneIconName)
                        .font(.system(size: 28))
                        .foregroundStyle(.white)
                }
                .clipShape(Circle())
                .contentShape(Circle())
                .onLongPressGesture(minimumDuration: MicrophoneStatusView.holdMinimumDuration, perform: {}) { pressing in
                    viewModel.setManualRecordingActive(pressing)
                }
                .disabled(viewModel.vadState == .processing || viewModel.vadState == .speaking)
                .opacity(viewModel.connectionState == .connected ? 1.0 : 0.5)
            } else {
                MacOSActionButton(
                    title: "",
                    systemImageName: microphoneIconName,
                    fontSize: 28,
                    foregroundColor: .white,
                    isEnabled: viewModel.connectionState == .connected
                ) {
                    Task { await viewModel.toggleRecording() }
                }
                .frame(width: 64, height: 64)
                .background(Circle().fill(microphoneBackgroundColor))
                .clipShape(Circle())
                .opacity(viewModel.connectionState == .connected ? 1.0 : 0.5)
            }

            // 状态文字（根据连接状态和消息数量动态显示）
            Text(microphoneStatusText)
                .font(.statusLabel)
                .foregroundStyle(.secondary)

            // 语言方向（仅在有消息且已连接时显示）
            if viewModel.connectionState == .connected, !viewModel.messageSnapshots.isEmpty {
                HStack(spacing: AppSpacing.xs) {
                    Text(Language(rawValue: viewModel.sessionSourceLanguage)?.localizedName ?? String(localized: "My Language"))
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.statusLabel2)
                    Text(Language(rawValue: viewModel.sessionTargetLanguage)?.localizedName ?? String(localized: "Other Person’s Language"))
                }
                .font(.statusLabel2)
                .foregroundStyle(.tertiary)
            }
        }
    }

    // 麦克风状态文字（整合所有引导提示）
    private var microphoneStatusText: String {
        if viewModel.connectionState != .connected {
            // 未连接：引导用户点击连接按钮
            return String(localized: "Click below to connect to the server")
        } else if viewModel.vadState != .idle {
            // 录音/处理时优先显示真实状态，避免 Non-Realtime 无消息阶段提示不准确
            return viewModel.vadState.statusText
        } else if viewModel.messageSnapshots.isEmpty {
            // 已连接但无消息：引导用户开始录音
            return String(localized: "Click the microphone and start speaking")
        } else {
            // 已连接且有消息：显示VAD状态
            return viewModel.vadState.statusText
        }
    }

    private var microphoneBackgroundColor: Color {
        guard viewModel.connectionState == .connected else {
            return .gray.opacity(0.3)
        }
        switch viewModel.vadState {
        case .idle:
            return .gray
        case .listening, .recording:
            return .success
        case .processing, .awaitingConfirmation:
            return .processing
        case .speaking:
            return .brand
        case .error:
            return .gray
        }
    }

    private var microphoneIconName: String {
        switch viewModel.vadState {
        case .idle:
            return "mic.slash.fill"
        case .listening:
            return "mic.fill"
        case .recording:
            return "stop.fill"
        case .processing:
            return "waveform"
        case .awaitingConfirmation:
            return "checkmark.circle"
        case .speaking:
            return "speaker.wave.2.fill"
        case .error:
            return "exclamationmark.triangle.fill"
        }
    }

    // MARK: - 空状态（简化，所有引导整合到麦克风区域）
    private var emptyStateView: some View {
        // 空状态不再显示任何内容，所有引导都在麦克风区域
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 底部控制栏（连接按钮 + 状态 + 断开按钮）
    private var bottomControlBar: some View {
        HStack(spacing: AppSpacing.sm) {
            // 左侧：连接按钮
            connectButton
                .frame(maxWidth: .infinity, alignment: .leading)

            // 中间：连接状态
            connectionStatus
                .frame(maxWidth: .infinity, alignment: .center)

            // 右侧：断开按钮
            disconnectButton
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .frame(height: 50)
    }

    // MARK: - 连接按钮
    private var connectButton: some View {
        Group {
            HStack(spacing: 8) {
                if viewModel.connectionState == .connecting || viewModel.connectionState == .reconnecting {
                    ProgressView()
                        .scaleEffect(0.7)
                        .tint(viewModel.connectionState == .connected ? .gray : .white)
                    Text("Connecting…")
                        .font(.statusLabel2)
                        .foregroundStyle(.white)
                } else {
                    MacOSActionButton(
                        title: String(localized: "Connect\nStart Session"),
                        systemImageName: "play.fill",
                        fontSize: 14,
                        foregroundColor: viewModel.connectionState == .connected ? .secondaryLabelColor : .white,
                        isEnabled: viewModel.connectionState != .connected
                            && viewModel.connectionState != .connecting
                            && viewModel.connectionState != .reconnecting
                    ) {
                        Task { await viewModel.startSession() }
                    }
                }
            }
        }
        .frame(width: 140, height: 44)
        .background(viewModel.connectionState == .connected ? Color.micIdle.opacity(0.3) : Color.success)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - 连接状态显示
    private var connectionStatus: some View {
        VStack(spacing: 4) {
            HStack(spacing: AppSpacing.xs) {
                Circle()
                    .fill(connectionStatusColor)
                    .frame(width: 8, height: 8)

                Text(viewModel.connectionState.localizedName)
                    .font(.callout)
                    .foregroundStyle(.primary)
            }

            // 重新连接按钮（仅在未连接时显示）
            if viewModel.connectionState != .connected && viewModel.connectionState != .connecting && viewModel.connectionState != .reconnecting {
                MacOSActionButton(
                    title: String(localized: "Retry"),
                    systemImageName: "arrow.clockwise",
                    fontSize: 14,
                    foregroundColor: .controlAccentColor
                ) {
                    Task { await viewModel.restartSession() }
                }
                .fixedSize()
            }
        }
    }

    private var connectionStatusColor: Color {
        switch viewModel.connectionState {
        case .connected: return .success
        case .connecting, .reconnecting: return .processing
        case .disconnected: return .secondary
        }
    }

    // MARK: - 断开按钮
    private var disconnectButton: some View {
        MacOSActionButton(
            title: String(localized: "Disconnect\nSave Session"),
            systemImageName: "stop.fill",
            fontSize: 14,
            foregroundColor: viewModel.connectionState == .connected ? .white : .secondaryLabelColor,
            isEnabled: viewModel.connectionState == .connected
        ) {
            Task { await viewModel.endSession() }
        }
        .frame(width: 140, height: 44)
        .background(viewModel.connectionState == .connected ? Color.recording : Color.micIdle.opacity(0.3))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - 消息列表
    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: AppSpacing.md) {
                    ForEach(viewModel.messageSnapshots) { snapshot in
                        MessageBubble(
                            snapshot: snapshot,
                            onPlay: snapshot.hasAudio ? {
                                Task { @MainActor in
                                    await viewModel.playSnapshot(snapshot)
                                }
                            } : nil,
                            isPlaying: viewModel.activePlaybackMessageId == snapshot.id && viewModel.activePlaybackIsPlaying,
                            isPaused: viewModel.activePlaybackMessageId == snapshot.id && viewModel.activePlaybackIsPaused,
                            playbackSpeed: viewModel.activePlaybackMessageId == snapshot.id ? (viewModel.activePlaybackIsPlaying ? viewModel.activePlaybackSpeed : viewModel.activePlaybackSpeed.toggle()) : .normal,
                            messageFontScale: settings.messageFontScale,
                            isWebRTCMode: settings.isLiveWebRTCAudio,
                            isCompactWidth: false
                        )
                        .id(snapshot.id)
                    }
                }
                .padding(.horizontal, AppSpacing.md)
                .padding(.vertical, AppSpacing.sm)
            }
            // 行级 onAppear 只在最后一行进入视口时触发，新消息在视口外时不滚
            .messageListAutoScroll(snapshots: viewModel.messageSnapshots)
        }
    }
}
