import SwiftUI
import SwiftData
import AppCore

// MARK: - Roleplay View (macOS)
/// macOS 角色扮演练习视图
struct RoleplayView: View {
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var settings: AppSettings

    let resumeRequest: PracticeResumeRequest?

    @State private var selectedScenario: PracticeScenario?
    @State private var viewModel: RoleplayViewModel?
    @State private var showConnectionAlert = false
    /// 已消费的「继续」请求，回到页面不重复自动连接
    @State private var consumedResumeId: UUID?

    init(resumeRequest: PracticeResumeRequest? = nil) {
        self.resumeRequest = resumeRequest
    }

    var body: some View {
        ZStack {
            if let viewModel {
                RoleplayScreen(viewModel: viewModel) {
                    Task {
                        await viewModel.cleanup()
                        self.viewModel = nil
                    }
                }
            } else {
                scenarioPicker
            }
        }
        .navigationTitle("") // 禁用 NavigationSplitView 自动注入的空工具栏
        .onAppear { consumeResumeRequestIfNeeded() }
        .onChange(of: resumeRequest?.id) { _, _ in
            // 当前已是角色扮演时点「继续」，子视图不会重新 onAppear
            consumeResumeRequestIfNeeded()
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

    private var scenarioPicker: some View {
        ScrollView {
            VStack(spacing: AppSpacing.md) {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: AppSpacing.md) {
                    ForEach(PracticeScenario.allCases) { scenario in
                        ScenarioCard(
                            scenario: scenario,
                            isSelected: selectedScenario == scenario
                        ) {
                            withAnimation(.spring(response: 0.3)) {
                                selectedScenario = scenario
                            }
                        }
                    }
                }
                .padding(.horizontal, AppSpacing.md)
            }
            .padding(.vertical, AppSpacing.md)
        }
        // 「开始角色扮演」放在滚动区外（底部 safeAreaInset）：窗口较矮或「继续」横幅出现时，
        // 放在网格末尾会被挤到可视区下面，看起来像选中了场景却没有按钮（10-12 17:53）
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let selectedScenario {
                startButton(for: selectedScenario)
            }
        }
    }

    private func startButton(for selectedScenario: PracticeScenario) -> some View {
        Button(action: { setupViewModel(scenario: selectedScenario) }) {
            HStack(spacing: 7) {
                Image(systemName: "play.fill")
                    .font(.system(size: 14, weight: .semibold))
                Text("Start Roleplay")
                    .font(.system(size: 16, weight: .semibold))
            }
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .frame(height: 38)
                .background(Color.brand)
                .clipShape(Capsule())
                .shadow(color: Color.brand.opacity(0.18), radius: 8, y: 3)
        }
        .buttonStyle(.plain)
        .fixedSize()
        .frame(maxWidth: .infinity)
        .padding(.horizontal, AppSpacing.md)
        .padding(.vertical, AppSpacing.md)
        .background(Color.chatBackground)
    }

    private func setupViewModel(scenario: PracticeScenario) {
        let vm = RoleplayViewModel(
            scenario: scenario,
            audioRecorder: AudioRecorderMacOS(),
            audioPlayer: AudioPlayerMacOS(),
            modelContext: modelContext,
            settings: settings
        )
        viewModel = vm

        Task {
            await vm.startSession()
            if vm.connectionState == .disconnected {
                showConnectionAlert = true
            }
        }
    }

    /// 每个「继续」请求只消费一次：先收尾当前 VM，再载入该会话并自动连接一次
    private func consumeResumeRequestIfNeeded() {
        guard let resumeRequest, resumeRequest.id != consumedResumeId else { return }
        consumedResumeId = resumeRequest.id
        setupViewModel(session: resumeRequest.session, replacing: viewModel)
    }

    private func setupViewModel(session: PracticeSession, replacing previous: RoleplayViewModel? = nil) {
        guard let scenario = session.scenario else { return }
        selectedScenario = scenario

        let vm = RoleplayViewModel(
            scenario: scenario,
            audioRecorder: AudioRecorderMacOS(),
            audioPlayer: AudioPlayerMacOS(),
            modelContext: modelContext,
            settings: settings,
            existingSession: session
        )
        viewModel = vm

        Task {
            await previous?.cleanup()
            await vm.startSession()
            if vm.connectionState == .disconnected {
                showConnectionAlert = true
            }
        }
    }
}

// MARK: - Roleplay Screen
private struct RoleplayScreen: View {
    @ObservedObject var viewModel: RoleplayViewModel
    @EnvironmentObject private var settings: AppSettings
    let onExit: () -> Void
    private let bottomScrollAnchorID = "roleplayBottomScrollAnchor"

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
            }

            // 会话控制栏（带菜单）
            HStack(spacing: AppSpacing.sm) {
                Menu {
                    Button(action: { onExit() }) {
                        Label("Leave Scenario", systemImage: "arrow.left.circle")
                    }

                    Divider()

                    Button(action: { Task { await viewModel.restartSession() } }) {
                        Label("Start Over", systemImage: "arrow.counterclockwise")
                    }
                    .disabled(!viewModel.isConnected)
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)

                if !viewModel.isConnected {
                    SessionControlBar(
                        isConnected: false,
                        isConnecting: viewModel.connectionState == .connecting || viewModel.connectionState == .reconnecting,
                        onStart: { Task { await viewModel.startSession() } },
                        onEnd: {}
                    )
                }
            }
            .padding(.horizontal, AppSpacing.md)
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
            title: String(localized: "Roleplay"),
            subtitle: String(localized: "Scenario: \(viewModel.scenario.localizedName)\nUse the button below to start practicing"),
            icon: "theatermasks"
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
}

// MARK: - Scenario Card
private struct ScenarioCard: View {
    let scenario: PracticeScenario
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: AppSpacing.sm) {
                HStack {
                    Image(systemName: scenario.icon)
                        .font(.title3)
                        .foregroundStyle(Color.brand)
                    Spacer()
                    // 难度标签
                    Text(scenario.difficulty.localizedName)
                        .font(.callout)
                        .foregroundStyle(.white)
                        .padding(.horizontal, AppSpacing.sm)
                        .padding(.vertical, AppSpacing.xs)
                        .background(difficultyColor)
                        .clipShape(Capsule())
                }

                Text(scenario.localizedName)
                    .font(.buttonPrimary)
                    .foregroundStyle(.primary)

                Text(scenario.subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)

                Spacer()

                // 语言标签
                HStack(spacing: AppSpacing.xs) {
                    Image(systemName: "globe")
                        .font(.callout)
                    Text("Multilingual")
                        .font(.callout)
                }
                .foregroundStyle(.secondary)
            }
            .frame(height: 140, alignment: .leading)
            .padding(AppSpacing.md)
            .background(isSelected ? Color.brand.opacity(0.1) : Color.messageBubbleAI)
            .overlay(
                RoundedRectangle(cornerRadius: AppCornerRadius.card)
                    .stroke(isSelected ? Color.brand : Color.clear, lineWidth: 2)
            )
            .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.card))
        }
        .buttonStyle(.plain)
    }

    var difficultyColor: Color {
        switch scenario.difficulty {
        case .beginner: return .success
        case .intermediate: return .processing
        case .advanced: return .recording
        }
    }
}

// MARK: - Preview
#Preview {
    RoleplayView()
        .modelContainer(for: [PracticeSession.self, Message.self, Conversation.self], inMemory: true)
        .environmentObject(AppSettings())
}
