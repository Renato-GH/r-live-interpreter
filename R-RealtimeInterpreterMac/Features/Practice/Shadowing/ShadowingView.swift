import SwiftUI
import SwiftData
import AppCore
import AppKit

// MARK: - Shadowing View (macOS)
/// macOS 影子跟读练习视图
struct ShadowingView: View {
    let resumeRequest: PracticeResumeRequest?

    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var settings: AppSettings

    @State private var viewModel: ShadowingViewModel?
    @State private var showConnectionAlert = false
    /// 已消费的「继续」请求，回到页面不重复自动连接
    @State private var consumedResumeId: UUID?

    init(resumeRequest: PracticeResumeRequest? = nil) {
        self.resumeRequest = resumeRequest
    }

    var body: some View {
        Group {
            if let viewModel {
                ShadowingScreen(viewModel: viewModel)
            } else {
                // ViewModel 初始化中
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.chatBackground)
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
            Button("Retry") { Task { await viewModel?.connect() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Couldn’t reach the server. Check your network connection and try again.")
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
            audioRecorder: AudioRecorderMacOS(),
            audioPlayer: AudioPlayerMacOS(),
            modelContext: modelContext,
            settings: settings,
            existingSession: existingSession
        )
    }
}

// MARK: - Shadowing Screen
private struct ShadowingScreen: View {
    @ObservedObject var viewModel: ShadowingViewModel
    @EnvironmentObject private var settings: AppSettings
    private let bottomScrollAnchorID = "shadowingBottomScrollAnchor"

    var body: some View {
        VStack(spacing: 0) {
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
            scoreArea

            if !viewModel.isConnected {
                SessionControlBar(
                    isConnected: false,
                    isConnecting: viewModel.connectionState == .connecting || viewModel.connectionState == .reconnecting,
                    onStart: { Task { await viewModel.connect() } },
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
        .onAppear {
            if viewModel.isConnected, viewModel.messageSnapshots.isEmpty {
                Task { await viewModel.generatePrompt() }
            }
        }
    }

    private var promptArea: some View {
        let promptSnapshot = promptSnapshot
        let promptText = promptSnapshot?.originalText.trimmingCharacters(in: .whitespacesAndNewlines) ?? String(localized: "(Waiting for an example)")
        let translationText = promptSnapshot?.translatedText?.trimmingCharacters(in: .whitespacesAndNewlines)

        return VStack(spacing: AppSpacing.md) {
            // 音频波形动画区域
            HStack(spacing: 4) {
                ForEach(0..<20) { index in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color.brand.opacity(viewModel.vadState == .speaking ? 0.8 : 0.3))
                        .frame(width: 4, height: 20 + CGFloat.random(in: 0...20))
                        .animation(
                            .easeInOut(duration: 0.3)
                            .repeatForever(autoreverses: true)
                            .delay(Double(index) * 0.02),
                            value: viewModel.vadState == .speaking
                        )
                }
            }
            .frame(height: 60)

            Text(promptText)
                .font(.title2.bold())
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true) // 默认窗口较矮，不能把例句截断

            if let translationText, !translationText.isEmpty {
                Text(translationText)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // 播放进度条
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
                MacOSActionButton(
                    title: promptButtonTitle(for: promptSnapshot),
                    systemImageName: promptButtonIcon(for: promptSnapshot),
                    fontSize: 14,
                    foregroundColor: .alternateSelectedControlTextColor,
                    action: {
                        guard let promptSnapshot else { return }
                        Task { @MainActor in
                            await viewModel.playSnapshot(promptSnapshot)
                        }
                    }
                )
                .frame(width: 92, height: 32)
                .background(promptSnapshot == nil ? Color.secondary.opacity(0.45) : Color.accentColor)
                .overlay {
                    HStack(spacing: 5) {
                        Image(systemName: promptButtonIcon(for: promptSnapshot))
                            .font(.system(size: 14, weight: .semibold))
                        Text(promptButtonTitle(for: promptSnapshot))
                            .font(.system(size: 14, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .allowsHitTesting(false)
                }
                .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.button))
                .disabled(promptSnapshot == nil)

                Button("Next Sentence") {
                    Task { await viewModel.generatePrompt() }
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(AppSpacing.lg)
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.card))
        .padding(.horizontal, AppSpacing.lg)
        .padding(.top, AppSpacing.md)
    }

    private var promptSnapshot: MessageBubbleSnapshot? {
        viewModel.promptSnapshot
    }

    private func promptButtonTitle(for snapshot: MessageBubbleSnapshot?) -> String {
        guard let snapshot else { return String(localized: "Listen") }
        if viewModel.activePlaybackMessageId == snapshot.id && viewModel.activePlaybackIsPlaying {
            return String(localized: "Stop")
        }
        return viewModel.activePlaybackMessageId == snapshot.id && viewModel.activePlaybackSpeed == .slow ? String(localized: "Slow") : String(localized: "Listen")
    }

    private func promptButtonIcon(for snapshot: MessageBubbleSnapshot?) -> String {
        guard let snapshot else { return "speaker.slash.fill" }
        return viewModel.activePlaybackMessageId == snapshot.id && viewModel.activePlaybackIsPlaying ? "stop.fill" : "play.fill"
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
        .frame(minHeight: 0, maxHeight: .infinity) // 填充剩余空间，空间不足时可压缩
    }

    private var scoreArea: some View {
        Group {
            if let score = viewModel.pronunciationScore {
                VStack(spacing: AppSpacing.sm) {
                    Text("Similarity")
                        .font(.callout)
                        .foregroundStyle(.secondary)

                    ZStack {
                        Circle()
                            .stroke(scoreColor(score).opacity(0.2), lineWidth: 12)
                            .frame(width: 110, height: 110)

                        Circle()
                            .trim(from: 0, to: min(max(score, 0), 100) / 100)
                            .stroke(scoreColor(score), style: StrokeStyle(lineWidth: 12, lineCap: .round))
                            .frame(width: 110, height: 110)
                            .rotationEffect(.degrees(-90))
                            .animation(.spring(response: 0.6, dampingFraction: 0.7), value: score)

                        Text("\(Int(score))")
                            .font(.system(size: 28, weight: .bold, design: .rounded))
                            .foregroundStyle(scoreColor(score))
                    }
                }
                .padding(.bottom, AppSpacing.sm)
            }
        }
    }

    private func scoreColor(_ score: Double) -> Color {
        if score >= 80 { return .success }
        if score >= 60 { return .processing }
        return .recording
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

    private func formatTime(_ time: TimeInterval) -> String {
        let seconds = Int(time) % 60
        let minutes = Int(time) / 60
        return String(format: "%d:%02d", minutes, seconds)
    }
}

// MARK: - Preview
#Preview {
    ShadowingView()
        .modelContainer(for: [PracticeSession.self, Message.self, Conversation.self], inMemory: true)
        .environmentObject(AppSettings())
}
