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

// MARK: - Practice View (macOS)
/// macOS 练习模式主视图 - 包含自由对话、角色扮演、影子跟读三种模式
struct PracticeView: View {
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var settings: AppSettings

    @State private var selectedMode: PracticeMode = .freeTalk
    @State private var resumeRequest: PracticeResumeRequest?
    @State private var showResumeBanner = false
    @State private var practiceSessions: [PracticeSession] = []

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

        var sessionMode: SessionMode {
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
        VStack(spacing: 0) {
            // WebSocket 推荐横幅（仅在 WebRTC 模式下显示）
            PracticeModeWebSocketBanner(style: .compact, isHidden: selectedMode == .shadowing)

            // 模式切换器 + 菜单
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

            // === 内容区（填充剩余空间）===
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
            .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            .layoutPriority(1) // 优先占用剩余高度
        }
        .background(Color.chatBackground)
        .onAppear {
            // 恢复上次选中的子模式
            switch settings.activePracticeMode {
            case .roleplay: selectedMode = .roleplay
            case .shadowing: selectedMode = .shadowing
            case .freeTalk, .interpreter: selectedMode = .freeTalk
            }
            refreshPracticeSessions()
            showResumeBanner = lastResumableSession != nil
        }
        .onReceive(NotificationCenter.default.publisher(for: .practiceSessionDidEnd)) { _ in
            // 原地结束 / 离页收尾后刷新「继续」横幅（列表是手动抓取的，先刷新再判断）
            refreshPracticeSessions()
            showResumeBanner = lastResumableSession != nil
        }
        .onReceive(NotificationCenter.default.publisher(for: .practiceRecordsWillClear)) { _ in
            // 设置页清空练习记录前：放开即将被删除的引用（手动 fetch 的列表不会自动刷新），
            // 否则 body 读已删除对象的属性会崩溃；被 VM 持有的会话不会被删除
            let registry = ActiveRecordRegistry.shared
            if let resumeRequest, !registry.contains(resumeRequest.session) {
                self.resumeRequest = nil
            }
            practiceSessions = practiceSessions.filter { registry.contains($0) }
            showResumeBanner = showResumeBanner && lastResumableSession != nil
        }
    }

    // MARK: - Mode Selector（紧凑 Picker + 菜单）
    private var modeSelector: some View {
        HStack(spacing: AppSpacing.sm) {
            Picker("", selection: $selectedMode) {
                ForEach(PracticeMode.allCases, id: \.self) { mode in
                    Label(mode.practiceType.localizedName, systemImage: mode.icon).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            Menu {
                Button(action: { resumeLastSession() }) {
                    Label("Resume Last Session", systemImage: "arrow.counterclockwise")
                }
                .disabled(lastResumableSession == nil)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, AppSpacing.md)
        .padding(.vertical, AppSpacing.xs)
        .background(Color.chatBackground)
        .onChange(of: selectedMode) { _, newMode in
            // 「继续」触发的模式切换要保留请求，交给新模式的子视图消费；
            // 只有切到与请求无关的模式才清空（不依赖 onChange 与子视图 onAppear 的先后）
            if resumeRequest?.session.type != newMode.practiceType {
                resumeRequest = nil
            }
            // 同步到 AppSettings：重启后恢复当前练习子模式
            settings.activePracticeMode = selectedMode.sessionMode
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
        // 列表只在 onAppear 时抓取，继续前刷新一次，按最新的结束时间判断
        refreshPracticeSessions()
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

    private func refreshPracticeSessions() {
        do {
            var descriptor = FetchDescriptor<PracticeSession>(
                sortBy: [SortDescriptor(\.startTime, order: .reverse)]
            )
            descriptor.fetchLimit = 20
            practiceSessions = try modelContext.fetch(descriptor)
        } catch {
            logWarning("[PracticeView] Failed to refresh practice sessions: \(error.localizedDescription)")
            practiceSessions = []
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

// MARK: - Preview
#Preview {
    PracticeView()
        .modelContainer(for: [PracticeSession.self], inMemory: true)
        .environmentObject(AppSettings())
}
