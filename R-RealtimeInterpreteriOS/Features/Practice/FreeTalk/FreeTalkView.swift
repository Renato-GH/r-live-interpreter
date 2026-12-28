import SwiftUI
import SwiftData
import AppCore

struct FreeTalkView: View {
    let resumeRequest: PracticeResumeRequest?

    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var settings: AppSettings

    @State private var viewModel: FreeTalkViewModel?
    @State private var showConnectionAlert = false
    /// 已消费的「继续」请求，回到页面不重复自动连接
    @State private var consumedResumeId: UUID?

    init(resumeRequest: PracticeResumeRequest? = nil) {
        self.resumeRequest = resumeRequest
    }

    var body: some View {
        ZStack {
            if let viewModel {
                FreeTalkScreen(viewModel: viewModel)
            } else {
                emptyStateView
            }
        }
        .onAppear {
            setupViewModel()
            viewModel?.setPresence(pageVisible: true, sceneActive: scenePhase != .background)
        }
        .onChange(of: resumeRequest?.id) { _, newId in
            // 当前已是该模式时点「继续」，子视图不会重新 onAppear
            guard newId != nil else { return }
            setupViewModel()
        }
        .onChange(of: scenePhase) { _, phase in
            // 进后台按离页挂起处理，回前台恢复；.inactive 不挂起
            guard phase != .inactive else { return }
            viewModel?.setSceneActive(phase == .active)
        }
        .onDisappear {
            Task { await viewModel?.cleanup() }
        }
        .alert("Connection Error", isPresented: $showConnectionAlert) {
            Button("Retry") { Task { await viewModel?.startSession() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Couldn’t reach the server. Check your network connection and try again.")
        }
    }

    private var emptyStateView: some View {
        VStack(spacing: 0) {
            EmptySessionView(
                title: String(localized: "Free Talk"),
                subtitle: String(localized: "Choose a target language to practice speaking\nUse the button below to start"),
                icon: "bubble.left.and.bubble.right"
            )

            Spacer()

            // 未连接时显示开始按钮
            SessionControlBar(
                isConnected: false,
                isConnecting: false,
                onStart: { setupViewModelAndConnect() },
                onEnd: {}
            )
        }
    }

    /// 每个「继续」请求只消费一次（收尾当前 VM、载入该会话、自动连接一次）；
    /// 回到页面一律是新的空会话页且不自动连接；仍连着（或正在连）的 VM 不重建，避免孤儿连接
    private func setupViewModel() {
        if let resumeRequest, resumeRequest.id != consumedResumeId {
            consumedResumeId = resumeRequest.id
            let previous = viewModel
            let vm = makeViewModel(existingSession: resumeRequest.session)
            viewModel = vm
            Task {
                await previous?.cleanup()
                await vm.startSession()
                if vm.connectionState == .disconnected {
                    showConnectionAlert = true
                }
            }
            return
        }
        if let viewModel, viewModel.connectionState != .disconnected { return }
        viewModel = makeViewModel(existingSession: nil)
    }

    private func makeViewModel(existingSession: PracticeSession?) -> FreeTalkViewModel {
        FreeTalkViewModel(
            audioRecorder: AudioRecorderIOS(),
            audioPlayer: AudioPlayerIOS(),
            modelContext: modelContext,
            settings: settings,
            existingSession: existingSession
        )
    }

    private func setupViewModelAndConnect() {
        let vm = makeViewModel(existingSession: nil)
        viewModel = vm
        Task {
            await vm.startSession()
            if vm.connectionState == .disconnected {
                showConnectionAlert = true
            }
        }
    }
}

private struct FreeTalkScreen: View {
    @ObservedObject var viewModel: FreeTalkViewModel
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        VStack(spacing: 0) {
            header

            if let appError = viewModel.appError {
                AppErrorBanner(
                    error: appError,
                    onRetry: appError.showsRetry ? { Task { await viewModel.startSession() } } : nil,
                    onDismiss: { viewModel.dismissError() }
                )
                .transition(.opacity)
            }

            // 消息列表或空状态
            if viewModel.isConnected {
                messageList
            } else {
                emptyStateView
            }

            Spacer()

            // 会话控制栏
            SessionControlBar(
                isConnected: viewModel.isConnected,
                isConnecting: viewModel.connectionState == .connecting || viewModel.connectionState == .reconnecting,
                onStart: { Task { await viewModel.startSession() } },
                onEnd: { Task { await viewModel.endSession() } }
            )

            // 麦克风控制（仅在连接状态下显示）
            if viewModel.isConnected {
                microphoneControl
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .background(Color.chatBackground)
    }

    private var emptyStateView: some View {
        EmptySessionView(
            title: String(localized: "Free Talk"),
            subtitle: String(localized: "Choose a target language to practice speaking\nUse the button below to start"),
            icon: "bubble.left.and.bubble.right"
        )
    }

    private var header: some View {
        HStack(spacing: AppSpacing.sm) {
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
                        let messageId = snapshot.id
                        MessageBubble(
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
                            isWebRTCMode: viewModel.isWebRTCAudioSession,
                            isCompactWidth: false
                        )
                        .id(messageId)
                    }
                }
                .padding(.horizontal, AppSpacing.md)
                .padding(.vertical, AppSpacing.sm)
            }
            // LazyVStack 视口外的行不会触发 onAppear；滚到尾部锚点，气泡长高后再滚一次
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
            .padding(.vertical, AppSpacing.sm)

            Text(viewModel.vadState.statusText)
                .font(.statusLabel)
                .foregroundStyle(.secondary)

            if let session = viewModel.currentSession {
                HStack(spacing: AppSpacing.xs) {
                    Text(Language(rawValue: session.targetLanguage)?.localizedName ?? String(localized: "Target language"))
                    Image(systemName: "bubble.left.and.bubble.right")
                        .font(.callout)
                }
                .font(.statusLabel2)
                .foregroundStyle(.tertiary)
                .padding(.bottom, AppSpacing.md)
            }
        }
        .padding(.bottom, AppSpacing.md)
    }
}

#Preview {
    FreeTalkView()
        .modelContainer(for: [PracticeSession.self, Message.self, Conversation.self], inMemory: true)
        .environmentObject(AppSettings())
}
