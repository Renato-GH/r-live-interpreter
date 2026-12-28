import SwiftUI
import SwiftData
import AppCore

// MARK: - Practice Resume Request
/// 「继续上次」请求：每次点击生成新的 id，子视图按 id 只消费一次。
/// 同一条会话再次继续时 id 也会变化，不会因参数未变而被忽略
struct PracticeResumeRequest: Equatable {
    let id = UUID()
    let session: PracticeSession

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

// MARK: - Practice View
/// 练习模式主视图 - 包含自由对话、角色扮演、影子跟读三种模式
struct PracticeView: View {
    // MARK: - Environment
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var settings: AppSettings

    // MARK: - State
    @State private var selectedMode: PracticeMode = .freeTalk
    @State private var showHistory = false
    @State private var resumeRequest: PracticeResumeRequest?
    @State private var showResumeBanner = false
    @State private var showSideDrawer = false
    @Query(sort: \PracticeSession.startTime, order: .reverse) private var practiceSessions: [PracticeSession]

    enum PracticeMode: CaseIterable {
        case freeTalk
        case roleplay
        case shadowing

        var practiceType: PracticeType {
            switch self {
            case .freeTalk: return .freeTalk
            case .roleplay: return .roleplay
            case .shadowing: return .shadowing
            }
        }

        var icon: String {
            switch self {
            case .freeTalk: return "bubble.right"
            case .roleplay: return "theatermasks"
            case .shadowing: return "waveform.and.person.filled"
            }
        }

        var description: String {
            switch self {
            case .freeTalk: return String(localized: "Practice speaking freely on any topic")
            case .roleplay: return String(localized: "Play a role in a preset scenario")
            case .shadowing: return String(localized: "The AI reads aloud, you repeat it and get feedback")
            }
        }
    }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                // 模式选择器 + 侧边栏按钮
                modeSelector

                AIContentNotice()

                Divider()

                // 恢复会话提示条（仅有可恢复会话时显示）
                if showResumeBanner, let lastSession = lastResumableSession {
                    ResumeSessionBanner(
                        session: lastSession,
                        onResume: {
                            resumeLastSession()
                            showResumeBanner = false
                        },
                        onDismiss: {
                            showResumeBanner = false
                        }
                    )
                }

                // 当前模式内容
                Group {
                    switch selectedMode {
                    case .freeTalk:
                        FreeTalkView(resumeRequest: pendingResume(for: .freeTalk))
                    case .roleplay:
                        RoleplayView(resumeRequest: pendingResume(for: .roleplay))
                    case .shadowing:
                        ShadowingView(resumeRequest: pendingResume(for: .shadowing))
                    }
                }
            }
            .background(Color.chatBackground)
            .sideDrawerGesture(isPresented: $showSideDrawer)

            SideDrawerView(
                isPresented: $showSideDrawer,
                interpreterViewModel: nil,
                practiceSessions: practiceSessions,
                onShowHistory: { showHistory = true },
                onResumeSession: lastResumableSession == nil ? nil : { resumeLastSession() },
                onReconnect: nil,
                onImmersiveMode: nil
            )
        }
        .sheet(isPresented: $showHistory) {
            PracticeHistoryView()
        }
        .onAppear {
            showResumeBanner = lastResumableSession != nil
        }
        .onDisappear {
            // 抽屉是临时浮层，切 Tab 离开页面时收起，回来不再保持展开
            showSideDrawer = false
        }
        .onReceive(NotificationCenter.default.publisher(for: .practiceSessionDidEnd)) { _ in
            // 原地结束 / 离页收尾后刷新「继续」横幅
            showResumeBanner = lastResumableSession != nil
        }
        .onReceive(NotificationCenter.default.publisher(for: .practiceRecordsWillClear)) { _ in
            // 设置页清空练习记录前：放开未被任何 VM 持有的「继续上次」引用，
            // 否则 body 读已删除对象的 type 会崩溃（被持有的会话不会被删除）
            if let resumeRequest, !ActiveRecordRegistry.shared.contains(resumeRequest.session) {
                self.resumeRequest = nil
            }
        }
    }

    // MARK: - Mode Selector（紧凑 Picker + 侧边栏按钮）
    private var modeSelector: some View {
        HStack(spacing: AppSpacing.sm) {
            Button(action: { withAnimation { showSideDrawer = true } }) {
                Image(systemName: "sidebar.leading")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)

            Picker("", selection: $selectedMode) {
                ForEach(PracticeMode.allCases, id: \.self) { mode in
                    Label(mode.practiceType.localizedName, systemImage: mode.icon).tag(mode)
                }
            }
            .pickerStyle(.segmented)
        }
        .padding(.horizontal, AppSpacing.md)
        .padding(.vertical, AppSpacing.sm)
        .background(Color.chatBackground)
        .onChange(of: selectedMode) { _, newMode in
            // 「继续」触发的模式切换要保留请求，交给新模式的子视图消费；
            // 只有切到与请求无关的模式才清空（不依赖 onChange 与子视图 onAppear 的先后）
            if resumeRequest?.session.type != newMode.practiceType {
                resumeRequest = nil
            }
        }
    }

    // MARK: - Resume Logic

    /// 最近 2 小时内可继续的会话；正被 ViewModel 持有且还在进行中的不算。
    /// 已写入结束时间的照样算：离页收尾后 VM 还拿着这条记录（角色扮演页回来仍显示它），
    /// 只看持有关系会让续接过的会话结束后横幅再也不出现
    private var lastResumableSession: PracticeSession? {
        let registry = ActiveRecordRegistry.shared
        return practiceSessions.first { $0.isResumable && ($0.endTime != nil || !registry.contains($0)) }
    }

    private func pendingResume(for type: PracticeType) -> PracticeResumeRequest? {
        resumeRequest?.session.type == type ? resumeRequest : nil
    }

    private func resumeLastSession() {
        guard let candidate = lastResumableSession else { return }

        resumeRequest = PracticeResumeRequest(session: candidate)
        switch candidate.type {
        case .freeTalk:
            selectedMode = .freeTalk
        case .roleplay:
            selectedMode = .roleplay
        case .shadowing:
            selectedMode = .shadowing
        }
    }
}

// MARK: - Resume Session Banner
/// iMessage 风格的恢复会话提示条
private struct ResumeSessionBanner: View {
    let session: PracticeSession
    let onResume: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: AppSpacing.sm) {
            Image(systemName: session.type.icon)
                .foregroundStyle(Color.brand)
                .font(.callout)

            VStack(alignment: .leading, spacing: 2) {
                Text(session.type.localizedName)
                    .font(.callout)
                    .fontWeight(.medium)

                Text(timeAgoString(from: session.startTime))
                    .font(.statusLabel2)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button("Continue", action: onResume)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .foregroundStyle(.secondary)
                    .font(.callout)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, AppSpacing.md)
        .padding(.vertical, AppSpacing.sm)
        .background(Color.brand.opacity(0.06))
        .background(.ultraThinMaterial)
    }

    private func timeAgoString(from date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = .interface
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}

// MARK: - Roleplay View
/// 角色扮演模式 - 在预设场景中扮演角色对话
struct RoleplayView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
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
        .onAppear {
            consumeResumeRequestIfNeeded()
            viewModel?.setPresence(pageVisible: true, sceneActive: scenePhase != .background)
        }
        .onChange(of: resumeRequest?.id) { _, _ in
            // 当前已是角色扮演时点「继续」，子视图不会重新 onAppear
            consumeResumeRequestIfNeeded()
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
        // 「开始角色扮演」不放在滚动内容末尾——「继续」横幅出现后它会被挤到 Tab 栏下面点不到。
        // 固定在滚动区底部的安全区里，始终在 Tab 栏上方，场景卡片可以滚到它后面
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let selectedScenario {
                Button(action: { setupViewModel(scenario: selectedScenario) }) {
                    Label("Start Roleplay", systemImage: "play.fill")
                        .font(.buttonPrimary)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(AppSpacing.md)
                        .background(Color.brand)
                        .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.button))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, AppSpacing.md)
                .padding(.vertical, AppSpacing.sm)
                .background(Color.chatBackground)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    private func setupViewModel(scenario: PracticeScenario) {
        let vm = RoleplayViewModel(
            scenario: scenario,
            audioRecorder: AudioRecorderIOS(),
            audioPlayer: AudioPlayerIOS(),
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
            audioRecorder: AudioRecorderIOS(),
            audioPlayer: AudioPlayerIOS(),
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

private struct RoleplayScreen: View {
    @ObservedObject var viewModel: RoleplayViewModel
    @EnvironmentObject private var settings: AppSettings
    let onExit: () -> Void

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

                SessionControlBar(
                    isConnected: viewModel.isConnected,
                    isConnecting: viewModel.connectionState == .connecting || viewModel.connectionState == .reconnecting,
                    onStart: { Task { await viewModel.startSession() } },
                    onEnd: { Task { await viewModel.endSession() } }
                )
            }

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
            title: String(localized: "Roleplay"),
            subtitle: String(localized: "Scenario: \(viewModel.scenario.localizedName)\nUse the button below to start practicing"),
            icon: "theatermasks"
        )
    }

    private var header: some View {
        HStack(spacing: AppSpacing.sm) {
            Text(viewModel.scenario.localizedName)
                .font(.statusLabel)
                .foregroundStyle(.secondary)

            Spacer()

            HStack(spacing: AppSpacing.xs) {
                Circle()
                    .fill(connectionStatusColor)
                    .frame(width: AppSpacing.sm, height: AppSpacing.sm)

                Text(viewModel.isConnected ? String(localized: "In progress") : viewModel.connectionState.localizedName)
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
                    Image(systemName: "theatermasks")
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

// MARK: - Scenario Card
/// 场景卡片组件
struct ScenarioCard: View {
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
    PracticeView()
        .modelContainer(for: [PracticeSession.self, Message.self, Conversation.self], inMemory: true)
        .environmentObject(AppSettings())
}
