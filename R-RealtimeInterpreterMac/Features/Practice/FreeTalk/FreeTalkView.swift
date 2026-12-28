import SwiftUI
import SwiftData
import AppCore

// MARK: - FreeTalk View (macOS)
/// macOS 自由对话练习视图
struct FreeTalkView: View {
    let resumeRequest: PracticeResumeRequest?

    @Environment(\.modelContext) private var modelContext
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
        .navigationTitle("") // 禁用 NavigationSplitView 自动注入的空工具栏
        .onAppear { setupViewModel() }
        .onChange(of: resumeRequest?.id) { _, newId in
            // 当前已是该模式时点「继续」，子视图不会重新 onAppear
            guard newId != nil else { return }
            setupViewModel()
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
            audioRecorder: AudioRecorderMacOS(),
            audioPlayer: AudioPlayerMacOS(),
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

// MARK: - FreeTalk Screen
private struct FreeTalkScreen: View {
    @ObservedObject var viewModel: FreeTalkViewModel
    @EnvironmentObject private var settings: AppSettings
    private let bottomScrollAnchorID = "freeTalkBottomScrollAnchor"

    var body: some View {
        VStack(spacing: 0) {
            if let appError = viewModel.appError {
                AppErrorBanner(
                    error: appError,
                    onRetry: appError.showsRetry ? { Task { await viewModel.startSession() } } : nil,
                    onDismiss: { viewModel.dismissError() }
                )
                .transition(.opacity)
            }

            // 消息列表或空状态 - 填充剩余空间
            if viewModel.isConnected {
                messageList
            } else {
                emptyStateView
                    .frame(maxHeight: .infinity)
                SessionControlBar(
                    isConnected: false,
                    isConnecting: viewModel.connectionState == .connecting || viewModel.connectionState == .reconnecting,
                    onStart: { Task { await viewModel.startSession() } },
                    onEnd: {}
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.chatBackground)
        .overlay(alignment: .bottom) {
            if viewModel.isConnected {
                connectedControls
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    private var emptyStateView: some View {
        EmptySessionView(
            title: String(localized: "Free Talk"),
            subtitle: String(localized: "Choose a target language to practice speaking\nUse the button below to start"),
            icon: "bubble.left.and.bubble.right"
        )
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
                                    await viewModel.playSnapshot(snapshot)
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
                        .onAppear {
                            if messageId == viewModel.messageSnapshots.last?.id {
                                withAnimation(.easeInOut(duration: 0.3)) {
                                    proxy.scrollTo(bottomScrollAnchorID, anchor: .bottom)
                                }
                            }
                        }
                    }

                    Color.clear
                        .frame(height: 98)
                        .id(bottomScrollAnchorID)
                }
                .padding(.horizontal, AppSpacing.md)
                .padding(.vertical, AppSpacing.sm)
            }
            .onChange(of: viewModel.messageSnapshots.count) { _, _ in
                guard !viewModel.messageSnapshots.isEmpty else { return }
                withAnimation(.easeInOut(duration: 0.25)) {
                    proxy.scrollTo(bottomScrollAnchorID, anchor: .bottom)
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var microphoneControl: some View {
        VStack(spacing: AppSpacing.xs) {
            ZStack {
                if viewModel.vadState.shouldShowRipple {
                    VoiceRippleView()
                        .frame(width: 96, height: 96)
                }

                // 手动提交模式改按压手势（按住录音、松开发送），自动模式保持点击
                if settings.vadAutoMode == false && settings.appRoute != .nonRealtime {
                    ZStack {
                        Circle()
                            .fill(microphoneButtonColor(for: viewModel.vadState))
                            .frame(width: 64, height: 64)
                            .shadow(color: .black.opacity(0.2), radius: 8, y: 4)

                        Image(systemName: microphoneIcon(for: viewModel.vadState))
                            .font(.system(size: 28))
                            .foregroundStyle(.white)
                    }
                    .contentShape(Circle())
                    .onLongPressGesture(minimumDuration: MicrophoneStatusView.holdMinimumDuration, perform: {}) { pressing in
                        viewModel.setManualRecordingActive(pressing)
                    }
                    .disabled(viewModel.vadState == .processing || viewModel.vadState == .speaking)
                    .scaleEffect(viewModel.vadState == .recording ? 1.05 : 1)
                    .animation(.spring(response: 0.3, dampingFraction: 0.7), value: viewModel.vadState)
                } else {
                    Button(action: { Task { await viewModel.toggleRecording() } }) {
                        ZStack {
                            Circle()
                                .fill(microphoneButtonColor(for: viewModel.vadState))
                                .frame(width: 64, height: 64)
                                .shadow(color: .black.opacity(0.2), radius: 8, y: 4)

                            Image(systemName: microphoneIcon(for: viewModel.vadState))
                                .font(.system(size: 28))
                                .foregroundStyle(.white)
                        }
                    }
                    .buttonStyle(.plain)
                    .scaleEffect(viewModel.vadState == .recording ? 1.05 : 1)
                    .animation(.spring(response: 0.3, dampingFraction: 0.7), value: viewModel.vadState)
                }
            }

            Text(viewModel.vadState.statusText)
                .font(.statusLabel)
                .foregroundStyle(.secondary)
        }
        .frame(height: 100)
    }

    private var connectedControls: some View {
        ZStack {
            microphoneControl
                .frame(maxWidth: .infinity)

            HStack {
                Spacer(minLength: 0)
                SessionControlBar(
                    isConnected: true,
                    isConnecting: false,
                    onStart: {},
                    onEnd: { Task { await viewModel.endSession() } }
                )
                .fixedSize()
                .padding(.trailing, AppSpacing.sm)
            }
        }
        .padding(.horizontal, AppSpacing.md)
        .frame(height: 112, alignment: .center)
    }

    private func microphoneButtonColor(for state: VADState) -> Color {
        switch state {
        case .recording: return .recording
        case .listening: return .brand
        case .processing, .speaking, .awaitingConfirmation: return .processing
        case .idle: return .brand
        case .error: return .recording
        }
    }

    private func microphoneIcon(for state: VADState) -> String {
        switch state {
        case .idle: return "mic.fill"
        case .listening: return "waveform"
        case .processing: return "ellipsis"
        case .recording: return "stop.fill"
        case .awaitingConfirmation: return "checkmark.circle"
        case .speaking: return "speaker.wave.3.fill"
        case .error: return "exclamationmark.triangle.fill"
        }
    }
}

// MARK: - Preview
#Preview {
    FreeTalkView()
        .modelContainer(for: [PracticeSession.self, Message.self, Conversation.self], inMemory: true)
        .environmentObject(AppSettings())
}
