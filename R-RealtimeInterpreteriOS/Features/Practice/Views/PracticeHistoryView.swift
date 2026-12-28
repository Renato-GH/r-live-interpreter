import SwiftUI
import SwiftData
import Combine
import AppCore

struct PracticeHistoryView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \PracticeSession.startTime, order: .reverse) private var allSessions: [PracticeSession]

    private var sessions: [PracticeSession] {
        allSessions.filter { !isEmptySession($0) }
    }

    var body: some View {
        NavigationStack {
            List {
                if sessions.isEmpty {
                    Text("No Practice Sessions Yet")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(sessions) { session in
                        NavigationLink {
                            PracticeSessionDetailView(session: session)
                        } label: {
                            PracticeSessionRow(session: session)
                        }
                    }
                }
            }
            .navigationTitle("Practice History")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .task {
                purgeEmptySessions()
            }
        }
    }

    private func isEmptySession(_ session: PracticeSession) -> Bool {
        session.messages?.isEmpty ?? true
    }

    private func purgeEmptySessions() {
        // 进行中的会话在第一条消息前不落库，这里只会清到旧版本留下的空记录；
        // 仍跳过被 VM 持有的记录作为兜底
        let registry = ActiveRecordRegistry.shared
        let emptySessions = allSessions.filter { isEmptySession($0) && !registry.contains($0) }
        guard !emptySessions.isEmpty else { return }

        for session in emptySessions {
            modelContext.delete(session)
        }
        do {
            try modelContext.save()
        } catch {
            logError("[PracticeHistoryView] Failed to save after purging empty sessions: \(error)")
        }
        logInfo("[PracticeHistoryView] Purged \(emptySessions.count) empty practice sessions")
    }
}

private struct PracticeSessionRow: View {
    let session: PracticeSession
    @Environment(\.modelContext) private var modelContext
    @State private var showDeleteConfirmation = false
    @State private var showActiveRecordNotice = false

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.xs) {
            HStack(spacing: AppSpacing.sm) {
                Text(session.type.localizedName)
                    .font(.headline)

                if let scenario = session.scenario {
                    Text("· \(scenario.localizedName)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)

                if let score = session.score {
                    Text("\(Int(score))")
                        .font(.callout)
                        .padding(.horizontal, AppSpacing.sm)
                        .padding(.vertical, AppSpacing.xs)
                        .background(Color.messageBubbleAI)
                        .clipShape(Capsule())
                }
            }

            HStack(spacing: AppSpacing.sm) {
                Text(session.startTime, style: .date)
                Text(session.startTime, style: .time)
                Spacer(minLength: 0)
                Text(durationText)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, AppSpacing.xs)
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
    }

    private var durationText: String {
        let seconds = Int(session.duration)
        if seconds < 60 { return "\(seconds)s" }
        return "\(seconds / 60)m\(seconds % 60)s"
    }
}

private struct PracticeSessionDetailView: View {
    let session: PracticeSession
    @EnvironmentObject private var settings: AppSettings
    @StateObject private var playbackState = HistoryPlaybackController(player: AudioPlayerIOS(), logScope: "PracticeSessionDetail")

    var body: some View {
        VStack(spacing: 0) {
            header
            messageList
        }
        .background(Color.chatBackground)
        .onDisappear {
            Task {
                await playbackState.cleanup()
            }
        }
    }

    private var header: some View {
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

    private var messageList: some View {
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
                    .id(messageId)
                }
            }
            .padding(.horizontal, AppSpacing.md)
            .padding(.vertical, AppSpacing.sm)
        }
    }

    /// 录制时的连接模式；旧记录没有该字段时退回当前设置
    private var isWebRTCRecording: Bool {
        ConnectionMode.isWebRTCRecording(session.connectionMode, fallback: settings.connectionMode)
    }
}

#Preview {
    PracticeHistoryView()
        .modelContainer(for: [PracticeSession.self, Message.self], inMemory: true)
}
