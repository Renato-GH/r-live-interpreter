import Foundation
import SwiftData

// MARK: - Record Cleaner
/// 设置页「清空翻译记录 / 清空练习记录」与历史页「删除此记录」的共用实现（iOS / Mac）。
///
/// - 跳过仍被 ViewModel 持有的会话（进行中、离页挂起保活、已载入的「继续上次」），
///   删掉它们会让 VM 下次读属性时因 backing data 丢失而崩溃
/// - 连带删除被删消息引用的 AudioAssetStore 音频，与确认文案「及其音频」一致；
///   TTS 缓存按文本生成确定性 ID，可能被保留的记录共用，这部分不删
@MainActor
public enum RecordCleaner {
    /// - Returns: 因进行中而保留的会话数
    @discardableResult
    public static func clearConversations(
        _ conversations: [Conversation],
        practiceSessions: [PracticeSession],
        in context: ModelContext
    ) async -> Int {
        await clear(
            conversations,
            messages: { $0.messages ?? [] },
            otherMessages: practiceSessions.flatMap { $0.messages ?? [] },
            in: context,
            label: "conversations"
        )
    }

    /// - Returns: 因进行中而保留的会话数
    @discardableResult
    public static func clearPracticeSessions(
        _ practiceSessions: [PracticeSession],
        conversations: [Conversation],
        in context: ModelContext
    ) async -> Int {
        // 先通知持有「继续上次」引用的视图放开未受保护的会话，再删除
        NotificationCenter.default.post(name: .practiceRecordsWillClear, object: nil)
        return await clear(
            practiceSessions,
            messages: { $0.messages ?? [] },
            otherMessages: conversations.flatMap { $0.messages ?? [] },
            in: context,
            label: "practice sessions"
        )
    }

    /// 历史页「删除此记录」：进行中的会话不删；连带删除只被这条记录引用的音频
    /// - Returns: false 表示会话仍在进行中，未删除
    @discardableResult
    public static func deleteConversation(_ conversation: Conversation, in context: ModelContext) async -> Bool {
        await deleteSingle(conversation, messages: conversation.messages ?? [], in: context, label: "conversation")
    }

    /// 历史页「删除此记录」：进行中 / 已载入「继续上次」的会话不删
    /// - Returns: false 表示会话仍在进行中，未删除
    @discardableResult
    public static func deletePracticeSession(_ session: PracticeSession, in context: ModelContext) async -> Bool {
        if !ActiveRecordRegistry.shared.contains(session) {
            // 与清空一致：先让持有「继续上次」引用的视图放开，否则 body 读已删除对象会崩溃
            NotificationCenter.default.post(name: .practiceRecordsWillClear, object: nil)
        }
        return await deleteSingle(session, messages: session.messages ?? [], in: context, label: "practice session")
    }

    private static func deleteSingle<Record: PersistentModel>(
        _ record: Record,
        messages: [Message],
        in context: ModelContext,
        label: String
    ) async -> Bool {
        guard !ActiveRecordRegistry.shared.contains(record) else {
            logInfo("[RecordCleaner] Skipped deleting active \(label)")
            return false
        }
        // 其余记录仍引用的音频要保留；查询失败时不删任何音频（宁可留孤儿文件）
        let deletingIds = Set(messages.map(\.persistentModelID))
        var descriptor = FetchDescriptor<Message>()
        descriptor.propertiesToFetch = [\.audioAssetId]
        let otherMessages: [Message]?
        do {
            otherMessages = try context.fetch(descriptor).filter { !deletingIds.contains($0.persistentModelID) }
        } catch {
            logError("[RecordCleaner] Failed to fetch messages before deleting \(label), keeping its audio: \(error)")
            otherMessages = nil
        }
        _ = await clear([record], messages: { _ in messages }, otherMessages: otherMessages, in: context, label: label)
        return true
    }

    /// - Parameter otherMessages: 不删除的其余消息；nil 表示无法确定引用关系，不删音频
    private static func clear<Record: PersistentModel>(
        _ records: [Record],
        messages: (Record) -> [Message],
        otherMessages: [Message]?,
        in context: ModelContext,
        label: String
    ) async -> Int {
        let registry = ActiveRecordRegistry.shared
        let kept = records.filter { registry.contains($0) }
        let deletable = records.filter { !registry.contains($0) }

        let assetIds: Set<String>
        if let otherMessages {
            let deletingAssetIds = Set(deletable.flatMap(messages).compactMap(\.audioAssetId))
            let retainedAssetIds = Set((kept.flatMap(messages) + otherMessages).compactMap(\.audioAssetId))
            assetIds = deletingAssetIds.subtracting(retainedAssetIds)
        } else {
            assetIds = []
        }

        for record in deletable {
            context.delete(record)
        }
        do {
            try context.save()
        } catch {
            logError("[RecordCleaner] Failed to save after clearing \(label): \(error)")
        }
        logInfo("[RecordCleaner] Cleared \(deletable.count) \(label), kept \(kept.count) active, removing \(assetIds.count) audio assets")

        await AudioAssetStore.shared.remove(assetIds)
        return kept.count
    }
}
