import SwiftUI
import SwiftData
import Combine
import AppCore

// MARK: - Practice History View (macOS)
/// macOS 练习记录视图 — 与 InterpreterHistoryView 风格一致
struct PracticeHistoryView: View {
    @Query(
        sort: \PracticeSession.startTime,
        order: .reverse
    ) private var sessions: [PracticeSession]

    var body: some View {
        VStack(spacing: 0) {
            if sessions.isEmpty {
                emptyStateView
            } else {
                sessionList
            }
        }
        .background(Color.chatBackground)
        .navigationTitle("") // 禁用 NavigationSplitView 自动注入的空工具栏
    }

    // MARK: - Empty State
    private var emptyStateView: some View {
        VStack(spacing: AppSpacing.lg) {
            Spacer()

            Image(systemName: "figure.martial.arts")
                .font(.system(size: 64))
                .foregroundStyle(.secondary.opacity(0.5))

            Text("No Practice Sessions Yet")
                .font(.messageSecondary)
                .foregroundStyle(.secondary)

            Text("Start practicing and your sessions will be saved here")
                .font(.callout)
                .foregroundStyle(.tertiary)

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Session List
    private var sessionList: some View {
        ScrollView {
            LazyVStack(spacing: AppSpacing.md) {
                ForEach(sessions) { session in
                    PracticeSessionRow(session: session)
                }
            }
            .padding(.horizontal, AppSpacing.md)
            .padding(.vertical, AppSpacing.sm)
        }
    }
}

// MARK: - Practice Session Row
private struct PracticeSessionRow: View {
    let session: PracticeSession
    @Environment(\.modelContext) private var modelContext
    @State private var selectedSessionId: SessionIdentifier?
    @State private var showDeleteConfirmation = false
    @State private var showActiveRecordNotice = false

    private struct SessionIdentifier: Identifiable {
        let id: UUID
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.sm) {
            // 头部信息
            HStack(spacing: AppSpacing.sm) {
                // 练习类型标识
                HStack(spacing: 4) {
                    Image(systemName: session.type.icon)
                    Text(session.type.localizedName)
                }
                .font(.callout)
                .padding(.horizontal, AppSpacing.sm)
                .padding(.vertical, AppSpacing.xs)
                .background(.ultraThinMaterial)
                .clipShape(Capsule())

                if let scenario = session.scenario {
                    Text(scenario.localizedName)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                // 评分
                if let score = session.score {
                    Text("\(Int(score))")
                        .font(.callout)
                        .padding(.horizontal, AppSpacing.sm)
                        .padding(.vertical, AppSpacing.xs)
                        .background(Color.messageBubbleAI)
                        .clipShape(Capsule())
                }
            }

            // 消息预览
            let messages = modelContext.previewMessages(forPracticeSession: session.id)
            if !messages.isEmpty {
                // 第一列按最长的标签定宽，中英文都放得下
                Grid(alignment: .leading, horizontalSpacing: AppSpacing.xs, verticalSpacing: AppSpacing.xs) {
                    ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                        if index > 0 {
                            Divider()
                                .padding(.vertical, 2)
                        }

                        GridRow {
                            Text(message.role == .user ? "You" : "AI")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize()
                                .frame(minWidth: 24, alignment: .leading)

                            Text(message.previewText)
                                .font(.callout)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    if messages.count > 2 {
                        Text("\(messages.count - 2) more messages…")
                            .font(.callout)
                            .foregroundStyle(.tertiary)
                            .padding(.top, 2)
                    }
                }
                .padding(.vertical, AppSpacing.xs)
            }

            // 底部信息
            HStack {
                Text(session.startTime, style: .date)
                    .font(.callout)
                    .foregroundStyle(.secondary)

                Text(session.startTime, style: .time)
                    .font(.callout)
                    .foregroundStyle(.secondary)

                Spacer()

                Text(durationText)
                    .font(.callout)
                    .foregroundStyle(.tertiary)

                // 音频标记
                if hasAudioMessages {
                    Image(systemName: "speaker.wave.2")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(AppSpacing.md)
        .background(Color.messageBubbleAI)
        .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.card))
        .shadow(color: .black.opacity(0.03), radius: 2, y: 1)
        .onTapGesture {
            selectedSessionId = SessionIdentifier(id: session.id)
        }
        .contextMenu {
            Button(role: .destructive) {
                showDeleteConfirmation = true
            } label: {
                Label("Delete This Record", systemImage: "trash")
            }
        }
        .alert("Delete This Record?", isPresented: $showDeleteConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                // 进行中的会话不删（删掉 VM 持有的记录会崩溃），连带删除音频
                Task {
                    let deleted = await RecordCleaner.deletePracticeSession(session, in: modelContext)
                    if !deleted { showActiveRecordNotice = true }
                }
            }
        } message: {
            Text("This deletes all messages and audio in the practice session. You can’t undo this.")
        }
        .alert("Can’t Delete", isPresented: $showActiveRecordNotice) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("This practice session is still in progress or open on the Practice page. End it first, then delete it.")
        }
        .sheet(item: $selectedSessionId) { identifier in
            PracticeSessionDetailView(sessionId: identifier.id)
        }
    }

    private var durationText: String {
        let seconds = Int(session.duration)
        if seconds < 60 { return "\(seconds)s" }
        return "\(seconds / 60)m\(seconds % 60)s"
    }

    private var hasAudioMessages: Bool {
        modelContext.hasAudioMessages(forPracticeSession: session.id)
    }
}

// MARK: - Practice Session Detail View
private struct PracticeSessionDetailView: View {
    let sessionId: UUID
    @EnvironmentObject private var settings: AppSettings
    // 只查询这一条会话：全表 @Query 会让任意会话变更都触发重查询与重渲染
    @Query private var sessions: [PracticeSession]

    init(sessionId: UUID) {
        self.sessionId = sessionId
        _sessions = Query(filter: #Predicate<PracticeSession> { $0.id == sessionId })
    }

    private var session: PracticeSession? {
        sessions.first
    }

    @StateObject private var playbackState = HistoryPlaybackController(player: AudioPlayerMacOS(), logScope: "PracticeSessionDetail")
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let session {
            NavigationStack {
                VStack(spacing: 0) {
                    // 头部信息
                    header(session: session)

                    Divider()

                    // 消息列表
                    messageList(session: session)
                }
                .background(Color.chatBackground)
                .onDisappear {
                    Task {
                        await playbackState.cleanup()
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") {
                            Task {
                                await playbackState.cleanup()
                            }
                            dismiss()
                        }
                    }
                }
            }
        }
    }

    // MARK: - Header
    private func header(session: PracticeSession) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.xs) {
            HStack {
                Text(session.type.localizedName)
                    .font(.appTitle)
                if let scenario = session.scenario {
                    Text("· \(scenario.localizedName)")
                        .font(.statusLabel)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if let score = session.score {
                    Text("Score \(Int(score))")
                        .font(.statusLabel)
                        .foregroundStyle(.secondary)
                }
            }

            if let feedback = session.feedback, !feedback.isEmpty {
                Text(feedback)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
        }
        .padding(.horizontal, AppSpacing.md)
        .padding(.vertical, AppSpacing.sm)
        .background(Color.chatBackground)
    }

    // MARK: - Message List
    private func messageList(session: PracticeSession) -> some View {
        let items = session.messages?.sorted { $0.timestamp < $1.timestamp } ?? []

        return ScrollView {
            LazyVStack(spacing: AppSpacing.md) {
                ForEach(items) { message in
                    let snapshot = MessageBubbleSnapshot(message: message)
                    let messageId = message.id
                    MessageBubble(
                        snapshot: snapshot,
                        onPlay: snapshot.hasAudio || snapshot.hasReadableText ? {
                            Task { @MainActor in
                                await playbackState.toggle(snapshot, isWebRTCRecording: isWebRTCRecording, settings: settings)
                            }
                        } : nil,
                        isPlaying: playbackState.isPlaying(messageId),
                        isPaused: playbackState.isPaused(messageId),
                        playbackSpeed: playbackState.playbackSpeed(for: messageId),
                        isSynthesizing: playbackState.isSynthesizing(messageId),
                        isSynthesisFailed: playbackState.isSynthesisFailed(messageId),
                        messageFontScale: settings.messageFontScale,
                        isWebRTCMode: isWebRTCRecording,
                        isCompactWidth: false
                    )
                }
            }
            .padding(.horizontal, AppSpacing.md)
            .padding(.vertical, AppSpacing.sm)
        }
    }

    /// 录制时的连接模式；旧记录没有该字段时退回当前设置
    private var isWebRTCRecording: Bool {
        ConnectionMode.isWebRTCRecording(session?.connectionMode, fallback: settings.connectionMode)
    }
}

// MARK: - Preview
#Preview {
    PracticeHistoryView()
        .modelContainer(for: [PracticeSession.self], inMemory: true)
}
