import Foundation
import SwiftData

// MARK: - Versioned Schema
// 规则：改任何 @Model 前，先把当前版本的模型原样冻结成 AppSchemaVn 的嵌套类型，
// 再新建 Vn+1 指向顶层模型，并在 AppMigrationPlan 里加一个 stage。
// 冻结副本只保留存储属性与关系，必须与当时的线上模型逐字段一致，否则版本哈希对不上、
// 旧库会被判为未知版本（AppModelContainer 会备份后重建）。

/// V1：引入版本化之前的线上模型，PracticeSession 尚无 connectionMode
public enum AppSchemaV1: VersionedSchema {
    public static let versionIdentifier = Schema.Version(1, 0, 0)

    public static var models: [any PersistentModel.Type] {
        [Conversation.self, Message.self, PracticeSession.self, Vocabulary.self]
    }

    @Model
    public final class Conversation {
        public var id: UUID
        public var timestamp: Date
        public var mode: ConversationMode
        public var sourceLanguage: String
        public var targetLanguage: String
        public var qualityMode: String
        public var connectionMode: String?
        @Relationship(deleteRule: .cascade) public var messages: [Message]?

        public init(
            id: UUID,
            timestamp: Date,
            mode: ConversationMode,
            sourceLanguage: String,
            targetLanguage: String,
            qualityMode: String,
            connectionMode: String?
        ) {
            self.id = id
            self.timestamp = timestamp
            self.mode = mode
            self.sourceLanguage = sourceLanguage
            self.targetLanguage = targetLanguage
            self.qualityMode = qualityMode
            self.connectionMode = connectionMode
            self.messages = []
        }
    }

    @Model
    public final class Message {
        public var id: UUID
        public var role: MessageRole
        public var originalText: String
        public var translatedText: String?
        public var audioData: Data?
        public var audioAssetId: String?
        public var timestamp: Date
        public var sourceLanguage: String
        public var targetLanguage: String
        public var conversation: Conversation?
        public var practiceSession: PracticeSession?

        public init(
            id: UUID,
            role: MessageRole,
            originalText: String,
            timestamp: Date,
            sourceLanguage: String,
            targetLanguage: String
        ) {
            self.id = id
            self.role = role
            self.originalText = originalText
            self.timestamp = timestamp
            self.sourceLanguage = sourceLanguage
            self.targetLanguage = targetLanguage
        }
    }

    @Model
    public final class Vocabulary {
        public var id: UUID
        public var word: String
        public var translation: String
        public var context: String
        public var sourceLanguage: String
        public var targetLanguage: String
        public var createdAt: Date
        public var conversation: Conversation?

        public init(
            id: UUID,
            word: String,
            translation: String,
            context: String,
            sourceLanguage: String,
            targetLanguage: String,
            createdAt: Date
        ) {
            self.id = id
            self.word = word
            self.translation = translation
            self.context = context
            self.sourceLanguage = sourceLanguage
            self.targetLanguage = targetLanguage
            self.createdAt = createdAt
        }
    }

    @Model
    public final class PracticeSession {
        public var id: UUID
        public var type: PracticeType
        public var scenario: PracticeScenario?
        public var sourceLanguage: String
        public var targetLanguage: String
        public var qualityMode: String
        public var startTime: Date
        public var endTime: Date?
        public var score: Double?
        @Relationship(deleteRule: .cascade) public var messages: [Message]?
        public var feedback: String?

        public init(
            id: UUID,
            type: PracticeType,
            sourceLanguage: String,
            targetLanguage: String,
            qualityMode: String,
            startTime: Date
        ) {
            self.id = id
            self.type = type
            self.sourceLanguage = sourceLanguage
            self.targetLanguage = targetLanguage
            self.qualityMode = qualityMode
            self.startTime = startTime
            self.messages = []
        }
    }
}

/// V2：PracticeSession 增加可选的 connectionMode。当前版本，直接指向顶层模型
public enum AppSchemaV2: VersionedSchema {
    public static let versionIdentifier = Schema.Version(2, 0, 0)

    public static var models: [any PersistentModel.Type] {
        [Conversation.self, Message.self, PracticeSession.self, Vocabulary.self]
    }
}

/// 迁移计划：目前只有轻量迁移（新增可选字段）；需要转换数据时改用 .custom stage
public enum AppMigrationPlan: SchemaMigrationPlan {
    public static var schemas: [any VersionedSchema.Type] {
        [AppSchemaV1.self, AppSchemaV2.self]
    }

    public static var stages: [MigrationStage] {
        [.lightweight(fromVersion: AppSchemaV1.self, toVersion: AppSchemaV2.self)]
    }
}

// MARK: - Container 创建

/// 创建 App 的 ModelContainer。打不开旧库时不再 fatalError：先把旧库文件移到备份目录再新建空库，
/// 仍失败则退回内存存储（本次运行不落盘）。recoveryMessage 非空时由 App 弹窗告知用户
@MainActor
public enum AppModelContainer {
    public struct Result {
        public let container: ModelContainer
        public let recoveryMessage: String?
    }

    public static func make() -> Result {
        let schema = Schema(versionedSchema: AppSchemaV2.self)
        let configuration = ModelConfiguration(schema: schema)

        do {
            let container = try ModelContainer(
                for: schema,
                migrationPlan: AppMigrationPlan.self,
                configurations: [configuration]
            )
            return Result(container: container, recoveryMessage: nil)
        } catch {
            logError("[AppModelContainer] Failed to open store: \(error)")
        }

        let backupURL = backUpStore(at: configuration.url)
        do {
            let container = try ModelContainer(
                for: schema,
                migrationPlan: AppMigrationPlan.self,
                configurations: [configuration]
            )
            logInfo("[AppModelContainer] Recreated empty store, backup: \(backupURL?.path ?? "none")")
            // 完整路径只进日志，提示里给 App 数据目录下的相对位置
            let backupNote = backupURL.map {
                String(localized: "Your old data was backed up to StoreBackups/\($0.lastPathComponent) in the app’s data folder.", bundle: .module)
            } ?? String(localized: "Your old data couldn’t be backed up.", bundle: .module)
            return Result(
                container: container,
                recoveryMessage: String(localized: "The history database couldn’t be opened, so a new empty one was created. \(backupNote)", bundle: .module)
            )
        } catch {
            logError("[AppModelContainer] Failed to recreate store: \(error)")
        }

        do {
            let memoryConfiguration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
            let container = try ModelContainer(for: schema, configurations: [memoryConfiguration])
            return Result(
                container: container,
                recoveryMessage: String(localized: "The history database couldn’t be opened. Records from this session won’t be saved. Restart the app and try again.", bundle: .module)
            )
        } catch {
            fatalError("Failed to create in-memory ModelContainer: \(error)")
        }
    }

    /// 把 store 及其 -shm / -wal / 外部存储目录移到 Application Support/StoreBackups/<时间>/
    private static func backUpStore(at storeURL: URL) -> URL? {
        let fileManager = FileManager.default
        let directory = storeURL.deletingLastPathComponent()
        let name = storeURL.lastPathComponent
        let candidates = [
            name,
            name + "-shm",
            name + "-wal",
            "." + storeURL.deletingPathExtension().lastPathComponent + "_SUPPORT"
        ]
        .map { directory.appendingPathComponent($0) }
        .filter { fileManager.fileExists(atPath: $0.path) }
        guard !candidates.isEmpty else { return nil }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let backupDirectory = directory
            .appendingPathComponent("StoreBackups", isDirectory: true)
            .appendingPathComponent(formatter.string(from: Date()), isDirectory: true)

        do {
            try fileManager.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
            for url in candidates {
                try fileManager.moveItem(at: url, to: backupDirectory.appendingPathComponent(url.lastPathComponent))
            }
            return backupDirectory
        } catch {
            logError("[AppModelContainer] Failed to back up store: \(error)")
            return nil
        }
    }
}
