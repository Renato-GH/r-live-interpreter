import Foundation
import NaturalLanguage
import SwiftData

// MARK: - Language (inline definition for SwiftData)
public enum Language: String, CaseIterable, Identifiable, Sendable {
    case chinese = "zh"
    case english = "en"
    case italian = "it"
    case japanese = "ja"
    case korean = "ko"
    case spanish = "es"
    case french = "fr"
    case german = "de"

    public var id: String { rawValue }

    public var localizedName: String {
        switch self {
        case .chinese: return "中文"
        case .english: return "English"
        case .italian: return "Italiano"
        case .japanese: return "日本語"
        case .korean: return "한국어"
        case .spanish: return "Español"
        case .french: return "Français"
        case .german: return "Deutsch"
        }
    }

    public var flag: String {
        switch self {
        case .chinese: return "🇨🇳"
        case .english: return "🇬🇧"
        case .italian: return "🇮🇹"
        case .japanese: return "🇯🇵"
        case .korean: return "🇰🇷"
        case .spanish: return "🇪🇸"
        case .french: return "🇫🇷"
        case .german: return "🇩🇪"
        }
    }

    public static func normalizedCode(from code: String?) -> String? {
        guard let code = code?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !code.isEmpty,
              code != "auto" else { return nil }

        if let exact = Language(rawValue: code) {
            return exact.rawValue
        }

        let prefix = code.split(separator: "-").first.map(String.init) ?? code
        return Language(rawValue: prefix)?.rawValue
    }

    public static func detectedCode(in text: String, fallback: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fallback }

        let recognizer = NLLanguageRecognizer()
        recognizer.processString(trimmed)

        if let dominant = recognizer.dominantLanguage?.rawValue,
           let normalized = normalizedCode(from: dominant) {
            return normalized
        }

        return fallback
    }

    public var locale: Locale {
        switch self {
        case .chinese: return Locale(identifier: "zh_CN")
        case .english: return Locale(identifier: "en_US")
        case .italian: return Locale(identifier: "it_IT")
        case .japanese: return Locale(identifier: "ja_JP")
        case .korean: return Locale(identifier: "ko_KR")
        case .spanish: return Locale(identifier: "es_ES")
        case .french: return Locale(identifier: "fr_FR")
        case .german: return Locale(identifier: "de_DE")
        }
    }
}

// MARK: - Session Mode
public enum SessionMode: Equatable, Sendable {
    case interpreter
    case freeTalk
    case roleplay
    case shadowing

    /// 会话的 `output_modalities`（text 和 audio 不能同时要）。
    /// 语音输出时的文字只是所念内容的字幕，没法「文字给全、只念其中一句」，
    /// 所以跟读只收文字，要念的那一句另外合成
    var outputModalities: [String] {
        self == .shadowing ? ["text"] : ["audio"]
    }
}

// MARK: - Quality Mode (inline definition for SwiftData)
/// 普通 Realtime 模型档位。
/// 会话记录里存的是 rawValue 字符串，旧记录保留当时的旧模型名（`gpt-realtime-1.5` 等），读取时不需要能解析
public enum QualityMode: String, CaseIterable, Identifiable, Sendable {
    case realtime21Mini = "gpt-realtime-2.1-mini"
    case realtime21 = "gpt-realtime-2.1"

    public var id: String { rawValue }

    public var localizedName: String {
        switch self {
        case .realtime21Mini: return String(localized: "Default", bundle: .module)
        case .realtime21: return String(localized: "High Quality", bundle: .module)
        }
    }

    public var description: String {
        switch self {
        case .realtime21Mini: return String(localized: "Default. Uses gpt-realtime-2.1-mini and costs about a third of High Quality", bundle: .module)
        case .realtime21: return String(localized: "High Quality. Uses gpt-realtime-2.1", bundle: .module)
        }
    }
}

// 以下 @Model 是当前 schema 版本（AppSchemaV2）。改字段 / 类型 / 关系前先按 AppSchema.swift 顶部的规则新增版本

// MARK: - Conversation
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
        id: UUID = UUID(),
        timestamp: Date = Date(),
        mode: ConversationMode = .interpreter,
        sourceLanguage: String = Language.chinese.rawValue,
        targetLanguage: String = Language.italian.rawValue,
        qualityMode: String = AppConfig.defaultQualityMode,
        connectionMode: String? = nil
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

// MARK: - Conversation Mode
public enum ConversationMode: String, Codable, CaseIterable, Sendable {
    case interpreter = "interpreter"
    case practice = "practice"

    public var localizedName: String {
        switch self {
        case .interpreter: return String(localized: "Translation", bundle: .module)
        case .practice: return String(localized: "Practice", bundle: .module)
        }
    }

    public var icon: String {
        switch self {
        case .interpreter: return "arrow.triangle.2.circlepath"
        case .practice: return "bubble.left.and.bubble.right"
        }
    }
}

// MARK: - Message
@Model
public final class Message {
    public var id: UUID
    public var role: MessageRole
    public var originalText: String
    public var translatedText: String?
    public var audioData: Data?
    public var audioAssetId: String?  // Realtime API 返回的 audio asset ID
    public var timestamp: Date
    public var sourceLanguage: String
    public var targetLanguage: String
    public var conversation: Conversation?
    public var practiceSession: PracticeSession?

    public init(
        id: UUID = UUID(),
        role: MessageRole,
        originalText: String,
        translatedText: String? = nil,
        audioData: Data? = nil,
        audioAssetId: String? = nil,
        timestamp: Date = Date(),
        sourceLanguage: String,
        targetLanguage: String,
        conversation: Conversation? = nil,
        practiceSession: PracticeSession? = nil
    ) {
        self.id = id
        self.role = role
        self.originalText = originalText
        self.translatedText = translatedText
        self.audioData = audioData
        self.audioAssetId = audioAssetId
        self.timestamp = timestamp
        self.sourceLanguage = sourceLanguage
        self.targetLanguage = targetLanguage
        self.conversation = conversation
        self.practiceSession = practiceSession
    }

    /// 是否为用户消息
    nonisolated public var isUser: Bool {
        role == .user
    }

    /// 是否有音频资产
    nonisolated public var hasAudio: Bool {
        audioData != nil || audioAssetId != nil
    }

    /// 获取显示用的语言标签
    nonisolated public var languageFlag: String {
        Language(rawValue: sourceLanguage)?.flag ?? "?"
    }

    /// 预览文本（用于历史记录列表显示）
    nonisolated public var previewText: String {
        if let translated = translatedText, !translated.isEmpty {
            return translated
        }
        return originalText
    }
}

// MARK: - Message Role
public enum MessageRole: String, Codable, Sendable {
    case user = "user"
    case assistant = "assistant"
    case system = "system"

    public var localizedName: String {
        switch self {
        case .user: return String(localized: "You", bundle: .module)
        case .assistant: return "AI"
        case .system: return String(localized: "System", bundle: .module)
        }
    }
}

// MARK: - Vocabulary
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
        id: UUID = UUID(),
        word: String,
        translation: String,
        context: String,
        sourceLanguage: String,
        targetLanguage: String,
        createdAt: Date = Date()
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

// MARK: - Practice Session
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
    /// 录制时的连接模式（AppSchemaV2 新增）；旧记录为 nil，回放时退回当前设置
    public var connectionMode: String?

    public init(
        id: UUID = UUID(),
        type: PracticeType,
        scenario: PracticeScenario? = nil,
        sourceLanguage: String = Language.chinese.rawValue,
        targetLanguage: String = Language.italian.rawValue,
        qualityMode: String = AppConfig.defaultQualityMode,
        startTime: Date = Date(),
        endTime: Date? = nil,
        score: Double? = nil,
        feedback: String? = nil,
        connectionMode: String? = nil
    ) {
        self.id = id
        self.type = type
        self.scenario = scenario
        self.sourceLanguage = sourceLanguage
        self.targetLanguage = targetLanguage
        self.qualityMode = qualityMode
        self.startTime = startTime
        self.endTime = endTime
        self.score = score
        self.feedback = feedback
        self.connectionMode = connectionMode
        self.messages = []
    }

    /// 会话持续时间（秒）
    public var duration: TimeInterval {
        let end = endTime ?? Date()
        return end.timeIntervalSince(startTime)
    }

    /// 判断会话是否可恢复（「继续上次」）：最近 2 小时内还在进行、且有消息。
    /// 离页 cleanup / 结束都会写入结束时间，所以按最后活动时间判断而不要求未结束；
    /// 继续时由 ViewModel 重新打开这条记录
    public var isResumable: Bool {
        // 最后活动（结束时间，进行中则为开始时间）在 2 小时内，避免恢复很久以前的会话
        let twoHoursAgo = Date().addingTimeInterval(-2 * 60 * 60)
        guard (endTime ?? startTime) > twoHoursAgo else { return false }

        // 至少有一条消息（说明会话确实开始了）
        guard let messages = messages, !messages.isEmpty else { return false }

        return true
    }
}

extension PracticeSession {
    /// AI 语音是否走 WebRTC 远端音轨（没有缓存、也不补合成）。跟读的语音都是单独合成的，不算
    public func isWebRTCRecording(fallback: ConnectionMode) -> Bool {
        type != .shadowing && ConnectionMode.isWebRTCRecording(connectionMode, fallback: fallback)
    }
}

// MARK: - Practice Type
public enum PracticeType: String, Codable, CaseIterable, Sendable {
    case freeTalk = "free_talk"
    case roleplay = "roleplay"
    case shadowing = "shadowing"

    public var localizedName: String {
        switch self {
        case .freeTalk: return String(localized: "Free Talk", bundle: .module)
        case .roleplay: return String(localized: "Roleplay", bundle: .module)
        case .shadowing: return String(localized: "Shadowing", bundle: .module)
        }
    }

    public var icon: String {
        switch self {
        case .freeTalk: return "bubble.right"
        case .roleplay: return "theatermasks"
        case .shadowing: return "waveform.and.person.filled"
        }
    }

    public var description: String {
        switch self {
        case .freeTalk: return String(localized: "Practice speaking freely on any topic", bundle: .module)
        case .roleplay: return String(localized: "Play a role in a preset scenario", bundle: .module)
        case .shadowing: return String(localized: "The AI reads aloud, you repeat it and get feedback", bundle: .module)
        }
    }
}

// MARK: - Practice Scenario
public enum PracticeScenario: String, Codable, CaseIterable, Identifiable, Sendable {
    case restaurant = "restaurant"
    case trainTicket = "train_ticket"
    case hotel = "hotel"
    case shopping = "shopping"
    case directions = "directions"
    case coffee = "coffee"

    public var id: String { rawValue }

    public var localizedName: String {
        switch self {
        case .restaurant: return String(localized: "Restaurant", bundle: .module)
        case .trainTicket: return String(localized: "Train Ticket", bundle: .module)
        case .hotel: return String(localized: "Hotel Check-in", bundle: .module)
        case .shopping: return String(localized: "Shopping", bundle: .module)
        case .directions: return String(localized: "Directions", bundle: .module)
        case .coffee: return String(localized: "Coffee Shop", bundle: .module)
        }
    }

    public var subtitle: String {
        switch self {
        case .restaurant: return "Per favore, il menu..."
        case .trainTicket: return "Un biglietto per..."
        case .hotel: return "Ho una prenotazione..."
        case .shopping: return "Quanto costa..."
        case .directions: return "Scusi, come arrivare a..."
        case .coffee: return "Vorrei un caffè..."
        }
    }

    public var icon: String {
        switch self {
        case .restaurant: return "fork.knife"
        case .trainTicket: return "train.side.front.car"
        case .hotel: return "bed.double"
        case .shopping: return "bag"
        case .directions: return "signpost.right"
        case .coffee: return "mug"
        }
    }

    /// 写进角色扮演提示词的场景名，和提示词用同一种语言
    var promptName: String {
        guard Locale.interfaceIsChinese else {
            switch self {
            case .restaurant: return "Ordering at a restaurant"
            case .trainTicket: return "Buying a train ticket"
            case .hotel: return "Checking in at a hotel"
            case .shopping: return "Shopping"
            case .directions: return "Asking for directions"
            case .coffee: return "At a coffee shop"
            }
        }
        switch self {
        case .restaurant: return "餐厅点餐"
        case .trainTicket: return "购买火车票"
        case .hotel: return "酒店入住"
        case .shopping: return "购物"
        case .directions: return "问路"
        case .coffee: return "咖啡店"
        }
    }

    public var difficulty: Difficulty {
        switch self {
        case .restaurant, .coffee: return .beginner
        case .trainTicket, .directions: return .intermediate
        case .hotel, .shopping: return .advanced
        }
    }

    // MARK: - Roleplay Configuration
    /// 角色扮演系统指令配置
    public var roleplayInstructions: (role: String, goal: String) {
        guard Locale.interfaceIsChinese else {
            switch self {
            case .restaurant:
                return (role: "You play the waiter", goal: "help the user order, and confirm preferences, allergies, drinks and how they will pay")
            case .trainTicket:
                return (role: "You play the ticket clerk", goal: "help the user buy a ticket, and confirm the date, time, number of passengers, seat preference and whether they need a return ticket")
            case .hotel:
                return (role: "You play the receptionist", goal: "check the user in, and confirm the name on the booking, number of nights, ID and whether they want breakfast")
            case .shopping:
                return (role: "You play the shop assistant", goal: "help the user choose, and confirm the size, color, price and return policy")
            case .directions:
                return (role: "You play a passer-by", goal: "give directions in clear steps, and confirm where the user is now and where they want to go")
            case .coffee:
                return (role: "You play the barista", goal: "take the user's order, and confirm the cup size, sweetness, temperature and payment method")
            }
        }
        switch self {
        case .restaurant:
            return (role: "你扮演服务员", goal: "帮用户点餐并确认偏好、过敏信息、饮料与结账方式")
        case .trainTicket:
            return (role: "你扮演售票员", goal: "帮用户买票并确认日期、时间、人数、座位偏好与返程需求")
        case .hotel:
            return (role: "你扮演前台", goal: "帮用户办理入住并确认预订姓名、入住晚数、证件与早餐需求")
        case .shopping:
            return (role: "你扮演店员", goal: "帮用户选购并确认尺码、颜色、价格与退换政策")
        case .directions:
            return (role: "你扮演路人", goal: "用清晰步骤给出路线并确认用户当前所在位置与目的地")
        case .coffee:
            return (role: "你扮演咖啡店员", goal: "帮用户点单并确认杯型、糖度、温度与支付方式")
        }
    }
}

// MARK: - Difficulty
public enum Difficulty: String, Codable, Sendable {
    case beginner = "beginner"
    case intermediate = "intermediate"
    case advanced = "advanced"

    public var localizedName: String {
        switch self {
        case .beginner: return String(localized: "Beginner", bundle: .module)
        case .intermediate: return String(localized: "Intermediate", bundle: .module)
        case .advanced: return String(localized: "Advanced", bundle: .module)
        }
    }
}

// MARK: - History Row Queries
/// 历史列表行用的轻量查询：直接遍历 to-many 关系会把每条消息（含内联 audioData）整行载入内存，
/// 且关系数组无序；这里用带谓词 / 排序 / 上限的 FetchDescriptor 只取需要的行
public extension ModelContext {
    func previewMessages(forConversation conversationId: UUID, limit: Int = 2) -> [Message] {
        var descriptor = FetchDescriptor<Message>(
            predicate: #Predicate { $0.conversation?.id == conversationId },
            sortBy: [SortDescriptor(\.timestamp)]
        )
        descriptor.fetchLimit = limit
        return (try? fetch(descriptor)) ?? []
    }

    func previewMessages(forPracticeSession sessionId: UUID, limit: Int = 2) -> [Message] {
        var descriptor = FetchDescriptor<Message>(
            predicate: #Predicate { $0.practiceSession?.id == sessionId },
            sortBy: [SortDescriptor(\.timestamp)]
        )
        descriptor.fetchLimit = limit
        return (try? fetch(descriptor)) ?? []
    }

    func hasAudioMessages(forConversation conversationId: UUID) -> Bool {
        var descriptor = FetchDescriptor<Message>(
            predicate: #Predicate {
                $0.conversation?.id == conversationId && ($0.audioAssetId != nil || $0.audioData != nil)
            }
        )
        descriptor.fetchLimit = 1
        return ((try? fetchCount(descriptor)) ?? 0) > 0
    }

    func hasAudioMessages(forPracticeSession sessionId: UUID) -> Bool {
        var descriptor = FetchDescriptor<Message>(
            predicate: #Predicate {
                $0.practiceSession?.id == sessionId && ($0.audioAssetId != nil || $0.audioData != nil)
            }
        )
        descriptor.fetchLimit = 1
        return ((try? fetchCount(descriptor)) ?? 0) > 0
    }
}
