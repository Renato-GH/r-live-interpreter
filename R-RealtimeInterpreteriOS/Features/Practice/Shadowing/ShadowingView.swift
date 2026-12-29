import SwiftUI
import SwiftData
import AppCore

struct ShadowingView: View {
    let resumeRequest: PracticeResumeRequest?

    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var settings: AppSettings

    @State private var viewModel: ShadowingViewModel?
    @State private var showConnectionAlert = false
    /// 已消费的「继续」请求，回到页面不重复自动连接
    @State private var consumedResumeId: UUID?

    init(resumeRequest: PracticeResumeRequest? = nil) {
        self.resumeRequest = resumeRequest
    }

    var body: some View {
        ZStack {
            if let viewModel {
                ShadowingScreen(viewModel: viewModel)
            } else {
                loadingView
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
            Button("Retry") { Task { await viewModel?.connect() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Couldn’t reach the server. Check your network connection and try again.")
        }
    }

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
                await vm.connect()
                if vm.connectionState == .disconnected {
                    showConnectionAlert = true
                }
            }
            return
        }
        if let viewModel, viewModel.connectionState != .disconnected { return }
        viewModel = makeViewModel(existingSession: nil)
    }

    private func makeViewModel(existingSession: PracticeSession?) -> ShadowingViewModel {
        ShadowingViewModel(
            audioRecorder: AudioRecorderIOS(),
            audioPlayer: AudioPlayerIOS(),
            modelContext: modelContext,
            settings: settings,
            existingSession: existingSession
        )
    }
}

private struct ShadowingScreen: View {
    @ObservedObject var viewModel: ShadowingViewModel
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        VStack(spacing: 0) {
            header
            if let appError = viewModel.appError {
                AppErrorBanner(
                    error: appError,
                    onRetry: appError.showsRetry ? { Task { await viewModel.connect() } } : nil,
                    onDismiss: { viewModel.dismissError() }
                )
                .transition(.opacity)
            }
            promptArea
            messageList
            Spacer()
            SessionControlBar(
                isConnected: viewModel.isConnected,
                isConnecting: viewModel.connectionState == .connecting || viewModel.connectionState == .reconnecting,
                onStart: { Task { await viewModel.connect() } },
                onEnd: { Task { await viewModel.endSession() } }
            )
            if viewModel.isConnected {
                microphoneControl
            }
        }
        .background(Color.chatBackground)
        .onAppear {
            if viewModel.isConnected, viewModel.messages.isEmpty {
                Task { await viewModel.generatePrompt() }
            }
        }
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

    private var promptArea: some View {
        let promptSnapshot = viewModel.promptSnapshot
        let promptText = promptSnapshot?.originalText.trimmingCharacters(in: .whitespacesAndNewlines) ?? String(localized: "(Waiting for an example)")
        let translationText = promptSnapshot?.translatedText?.trimmingCharacters(in: .whitespacesAndNewlines)

        return VStack(spacing: AppSpacing.md) {
            RecordingWaveformView()
                .frame(height: 50)
                .opacity(viewModel.vadState == .speaking ? 1 : 0.3)

            Text(promptText)
                .font(.title2.bold())
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true) // 屏幕较矮时不能把例句截断

            if let translationText, !translationText.isEmpty {
                Text(translationText)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // 播放进度条（绑定 Base 的 activePlayback*）
            if viewModel.activePlaybackIsPlaying || viewModel.activePlaybackProgress.progress > 0 {
                VStack(spacing: AppSpacing.xs) {
                    ProgressView(value: viewModel.activePlaybackProgress.progress)
                        .progressViewStyle(LinearProgressViewStyle(tint: .brand))

                    HStack {
                        Text(formatTime(viewModel.activePlaybackProgress.currentTime))
                            .font(.statusLabel2)
                            .foregroundStyle(.tertiary)
                        Spacer()
                        Text(formatTime(viewModel.activePlaybackProgress.duration))
                            .font(.statusLabel2)
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.top, AppSpacing.sm)
            }

            HStack(spacing: AppSpacing.sm) {
                Button(isPromptPlaying ? "Stop" : "Listen") {
                    guard let promptSnapshot else { return }
                    Task { await viewModel.playSnapshot(promptSnapshot) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(promptSnapshot == nil)

                Button("Next Sentence") {
                    Task { await viewModel.generatePrompt() }
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(AppSpacing.lg)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .topTrailing) { scoreBadge }
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.card))
        .padding(.horizontal, AppSpacing.lg)
        .padding(.top, AppSpacing.md)
    }

    private var isPromptPlaying: Bool {
        guard let promptId = viewModel.promptSnapshot?.id else { return false }
        return viewModel.activePlaybackMessageId == promptId && viewModel.activePlaybackIsPlaying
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

    /// 评分放在例句卡片右上角：放在麦克风上方会占掉小屏幕上大半的消息列表
    @ViewBuilder
    private var scoreBadge: some View {
        if let score = viewModel.pronunciationScore {
            VStack(spacing: AppSpacing.xs) {
                ZStack {
                    Circle()
                        .stroke(scoreColor(score).opacity(0.2), lineWidth: 5)

                    Circle()
                        .trim(from: 0, to: min(max(score, 0), 100) / 100)
                        .stroke(scoreColor(score), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.spring(response: 0.6, dampingFraction: 0.7), value: score)

                    Text("\(Int(score))")
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                        .foregroundStyle(scoreColor(score))
                }
                .frame(width: 44, height: 44)

                Text("Similarity")
                    .font(.statusLabel2)
                    .foregroundStyle(.secondary)
            }
            .padding(AppSpacing.md)
        }
    }

    private func scoreColor(_ score: Double) -> Color {
        if score >= 80 { return .success }
        if score >= 60 { return .processing }
        return .recording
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
        }
        .padding(.bottom, AppSpacing.md)
    }

    private func formatTime(_ time: TimeInterval) -> String {
        let seconds = Int(time) % 60
        let minutes = Int(time) / 60
        return String(format: "%d:%02d", minutes, seconds)
    }
}

#Preview {
    ShadowingView()
        .modelContainer(for: [PracticeSession.self, Message.self, Conversation.self], inMemory: true)
        .environmentObject(AppSettings())
}
