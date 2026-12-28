import SwiftUI
import SwiftData
import Combine
import AppCore

// MARK: - Interpreter History View (macOS)
/// macOS 翻译官历史记录视图
struct InterpreterHistoryView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(
        sort: \Conversation.timestamp,
        order: .reverse
    ) private var allConversations: [Conversation]

    var conversations: [Conversation] {
        allConversations.filter { $0.mode == .interpreter && !isEmptyConversation($0) }
    }

    var body: some View {
        VStack(spacing: 0) {
            if conversations.isEmpty {
                emptyStateView
            } else {
                conversationList
            }
        }
        .background(Color.chatBackground)
        .navigationTitle("") // 禁用 NavigationSplitView 自动注入的空工具栏
        .task {
            purgeEmptyConversations()
        }
    }

    private func isEmptyConversation(_ conversation: Conversation) -> Bool {
        conversation.messages?.isEmpty ?? true
    }

    /// 与 iOS 版对齐：中断产生的空会话在打开历史页时物理删除，避免幽灵行
    private func purgeEmptyConversations() {
        // 进行中的会话在第一条消息前不落库，这里只会清到旧版本留下的空记录；
        // 仍跳过被 VM 持有的记录作为兜底
        let registry = ActiveRecordRegistry.shared
        let emptyConversations = allConversations.filter {
            $0.mode == .interpreter && isEmptyConversation($0) && !registry.contains($0)
        }
        guard !emptyConversations.isEmpty else { return }

        for conversation in emptyConversations {
            modelContext.delete(conversation)
        }
        do {
            try modelContext.save()
        } catch {
            logError("[InterpreterHistoryView] Failed to save after purging empty conversations: \(error)")
        }
        logInfo("[InterpreterHistoryView] Purged \(emptyConversations.count) empty conversations")
    }

    private var emptyStateView: some View {
        VStack(spacing: AppSpacing.lg) {
            Spacer()

            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 64))
                .foregroundStyle(.secondary.opacity(0.5))

            Text("No Translations Yet")
                .font(.messageSecondary)
                .foregroundStyle(.secondary)

            Text("Start a conversation and it will be saved here")
                .font(.callout)
                .foregroundStyle(.tertiary)

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var conversationList: some View {
        ScrollView {
            LazyVStack(spacing: AppSpacing.md) {
                ForEach(conversations) { conversation in
                    ConversationRow(conversation: conversation)
                }
            }
            .padding(.horizontal, AppSpacing.md)
            .padding(.vertical, AppSpacing.sm)
        }
    }
}

// MARK: - Conversation Row
private struct ConversationRow: View {
    let conversation: Conversation
    @Environment(\.modelContext) private var modelContext
    @State private var showDeleteConfirmation = false
    @State private var showActiveRecordNotice = false
    @State private var showDetail = false

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.sm) {
            // 头部信息
            HStack(spacing: AppSpacing.sm) {
                // 语言标识
                HStack(spacing: 4) {
                    Text(sourceLanguage.flag)
                    Image(systemName: "arrow.right")
                        .font(.callout)
                    Text(targetLanguage.flag)
                }
                .font(.callout)
                .padding(.horizontal, AppSpacing.sm)
                .padding(.vertical, AppSpacing.xs)
                .background(.ultraThinMaterial)
                .clipShape(Capsule())

                Spacer()

                // 日期时间
                Text(conversation.timestamp, style: .date)
                    .font(.callout)
                    .foregroundStyle(.secondary)

                Text(conversation.timestamp, style: .time)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            // 消息预览
            let messages = modelContext.previewMessages(forConversation: conversation.id)
            if !messages.isEmpty {
                // 第一列按最长的标签定宽，中英文都放得下
                Grid(alignment: .leading, horizontalSpacing: AppSpacing.xs, verticalSpacing: AppSpacing.xs) {
                    ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                        if index > 0 {
                            Divider()
                                .padding(.vertical, 2)
                        }

                        GridRow {
                            Text(message.role == .user ? "Original" : "Translation")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize()
                                .frame(minWidth: 36, alignment: .leading)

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
                Text("\(conversation.messages?.count ?? 0) messages")
                    .font(.callout)
                    .foregroundStyle(.tertiary)

                Spacer()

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
        .contentShape(Rectangle())
        .onTapGesture {
            showDetail = true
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
                    let deleted = await RecordCleaner.deleteConversation(conversation, in: modelContext)
                    if !deleted { showActiveRecordNotice = true }
                }
            }
        } message: {
            Text("This deletes all messages and audio in the conversation. You can’t undo this.")
        }
        .alert("Can’t Delete", isPresented: $showActiveRecordNotice) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("This conversation is still in progress. End it first, then delete it.")
        }
        .sheet(isPresented: $showDetail) {
            ConversationDetailView(conversation: conversation)
        }
    }

    private var sourceLanguage: Language {
        Language(rawValue: conversation.sourceLanguage) ?? .chinese
    }

    private var targetLanguage: Language {
        Language(rawValue: conversation.targetLanguage) ?? .italian
    }

    private var hasAudioMessages: Bool {
        modelContext.hasAudioMessages(forConversation: conversation.id)
    }
}

// MARK: - Conversation Detail View
private struct ConversationDetailView: View {
    let conversation: Conversation
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    @StateObject private var playbackState = HistoryPlaybackController(player: AudioPlayerMacOS(), logScope: "ConversationDetail")

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: AppSpacing.md) {
                    if let messages = conversation.messages {
                        ForEach(messages.sorted(by: { $0.timestamp < $1.timestamp })) { message in
                            let snapshot = MessageBubbleSnapshot(message: message)
                            let messageId = message.id
                            MessageBubble(
                                snapshot: snapshot,
                                onPlay: snapshot.hasAudio || snapshot.hasReadableText ? {
                                    Task { @MainActor in
                                        await playbackState.toggle(snapshot, isWebRTCRecording: ConnectionMode.isWebRTCRecording(conversation.connectionMode, fallback: settings.connectionMode), settings: settings)
                                    }
                                } : nil,
                                isPlaying: playbackState.isPlaying(messageId),
                                isPaused: playbackState.isPaused(messageId),
                                playbackSpeed: playbackState.playbackSpeed(for: messageId),
                                isSynthesizing: playbackState.isSynthesizing(messageId),
                                isSynthesisFailed: playbackState.isSynthesisFailed(messageId),
                                messageFontScale: settings.messageFontScale,
                                isWebRTCMode: ConnectionMode.isWebRTCRecording(conversation.connectionMode, fallback: settings.connectionMode),
                                isCompactWidth: false
                            )
                        }
                    }
                }
                .padding(.horizontal, AppSpacing.md)
                .padding(.vertical, AppSpacing.sm)
            }
            .background(Color.chatBackground)
            .navigationTitle("Conversation Details")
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

// MARK: - Preview
#Preview {
    InterpreterHistoryView()
        .modelContainer(for: [Conversation.self, Message.self], inMemory: true)
}
