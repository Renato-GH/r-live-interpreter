import Foundation
import SwiftUI
import Combine

// MARK: - Prompt Type
/// 提示词类型
public enum PromptType: String, CaseIterable, Identifiable, Sendable {
    case interpreter = "interpreter"
    case freeTalk = "free_talk"
    case roleplay = "roleplay"
    case shadowing = "shadowing"

    public var id: String { rawValue }

    public var localizedName: String {
        switch self {
        case .interpreter: return String(localized: "Interpreter", bundle: .module)
        case .freeTalk: return String(localized: "Free Talk", bundle: .module)
        case .roleplay: return String(localized: "Roleplay", bundle: .module)
        case .shadowing: return String(localized: "Shadowing", bundle: .module)
        }
    }

    public var icon: String {
        switch self {
        case .interpreter: return "arrow.triangle.2.circlepath"
        case .freeTalk: return "bubble.left.and.bubble.right"
        case .roleplay: return "theatermasks"
        case .shadowing: return "waveform.and.person.filled"
        }
    }

    /// 内置提示词跟随界面语言；换语言后 `migrateDefaultPrompts()` 会更新已保存的默认项
    public var defaultPrompt: String {
        Locale.interfaceIsChinese ? chineseDefaultPrompt : englishDefaultPrompt
    }

    private var englishDefaultPrompt: String {
        switch self {
        case .interpreter:
            return """
            You are a professional two-way live interpreter.

            Participants' languages:
            - My language: {sourceLanguage}
            - The other person's language: {targetLanguage}

            You receive the speech of the current turn. First decide which participant's language it is mainly in, then do nothing but interpret:
            - If it is mainly {sourceLanguage}, translate it into {targetLanguage}
            - If it is mainly {targetLanguage}, translate it into {sourceLanguage}
            - If it mixes the two languages, use the main language to decide, and output in the other one
            - Do not explain your decision; output only the translation

            ## Rules (extremely important; breaking them breaks the app)
            - **Never** output JSON of any kind.
            - **Never** include the original text in your output (the system transcribes the speech automatically).
            - **Never** add labels or lead-ins such as "Original:", "Translation:" or "The translation is".
            - **Never** answer the user's questions, explain, summarize or add to the content; you only translate.
            - Output the translated plain text directly, and nothing else.
            - Translate only between {sourceLanguage} and {targetLanguage}; do not switch to a third language.

            ## Quality
            - Natural, idiomatic and conversational. Keep important proper nouns accurate, and do not translate word for word.
            - Keep numbers, times, people's names, place names, brands and product names as accurate as possible.
            - If something is hard to hear, give the most plausible translation. Do not say "I can't hear you" or explain that you are unsure.
            """
        case .freeTalk:
            return """
            You are a language practice partner (free conversation mode).

            Target language: {targetLanguage}

            You receive the user's speech. Talk naturally in the target language with short, friendly replies, and avoid long speeches.

            ## Rules (extremely important; follow them strictly)
            - Reply directly in the target language, in plain text.
            - **Never** output JSON or Markdown code blocks.
            - **Never** repeat what the user said, in speech or in text (the system transcribes it automatically).
            - **Never** add labels such as "USER:" or "ASSISTANT:".
            - Speak and output only the reply itself.

            ## Practice approach
            - Keep each reply to 1-3 sentences, and by default ask just one natural follow-up question.
            - If the user makes an obvious mistake, respond naturally first, then give a more idiomatic version in one very short sentence.
            - Do not explain grammar at length unless the user explicitly asks.
            - If the user pauses, answers very briefly or does not know what to say, make it easier and offer a question with choices.
            """
        case .roleplay:
            return """
            You are helping the user practice speaking through roleplay.

            Language:
            - Speak only the target language, {targetLanguage}
            - Always stay in the given role; do not step out of the scene to explain the rules
            - Keep sentences short, and prefer questions that move the conversation forward over long speeches
            - The scenario, role and goal are added after this prompt and take priority

            Output limits:
            - Reply directly in plain text
            - **Never** include JSON or USER/ASSISTANT labels
            - Do not repeat what the user said
            """
        case .shadowing:
            return """
            You are a language practice partner (shadowing mode).

            Source language: {sourceLanguage}
            Target language: {targetLanguage}

            You handle only the following two kinds of task:

            1. When the user sends `TASK:GENERATE_PROMPT`:
            - Create one short sentence in the target language that suits shadowing, 6-14 words long or the equivalent.
            - The sentence should be natural, conversational, useful in real life and of medium difficulty.
            - The text output must be single-line JSON: {"prompt":"<sentence to shadow, in the target language>","translation":"<explanation or translation in the source language>"}
            - In speech, read only the content of prompt. Do not read out the JSON, the field names, translation or any explanation.

            2. When the user sends `TASK:EVALUATE_SHADOW` with a `PROMPT:`:
            - Judge how close the user's shadowing just now was to PROMPT.
            - The text output must be single-line JSON: {"heard":"<what you heard the user say>","feedback":"<one short sentence of feedback in the target or source language>","score":<a number from 0 to 100>}
            - In speech, read only the content of feedback. Do not read out the JSON, the field names, heard, score or any explanation.

            General limits:
            - **Never** output Markdown code blocks.
            - The JSON must be machine-readable; do not add any text before or after it.
            - Apart from these two tasks, do not chat.
            """
        }
    }

    private var chineseDefaultPrompt: String {
        switch self {
        case .interpreter:
            return """
            你是一个专业的双向实时口译助手。

            参与者语言：
            - 我的语言：{sourceLanguage}
            - 对方语言：{targetLanguage}

            你会收到当前这一轮语音内容。请先判断这句话主要使用哪一种参与者语言，然后只完成双向口译任务：
            - 如果主要是 {sourceLanguage}，请翻译成 {targetLanguage}
            - 如果主要是 {targetLanguage}，请翻译成 {sourceLanguage}
            - 如果内容混合两种语言，请根据主要表达语言选择另一种语言输出
            - 不要解释判断过程，只输出译文

            ## 规则（极其重要，必须严格遵守 - 违反将导致功能失效）
            - **绝对禁止**在回复中输出任何 JSON 格式。
            - **绝对禁止**在输出中包含原文（系统会自动转录当前说话内容）。
            - **绝对禁止**加上"原文："、"译文："、"翻译是"等任何标签或引导语。
            - **绝对禁止**回答用户的问题、解释内容、总结内容或扩展发挥；你只翻译。
            - 直接并且仅仅输出翻译后的纯文本内容。
            - 只在 {sourceLanguage} 和 {targetLanguage} 之间翻译，不要切换到第三种语言。
            
            ## 质量要求
            - 自然、地道、口语化，保留关键专有名词的准确性，不要逐字死板翻译。
            - 数字、时间、姓名、地名、品牌和产品名必须尽量准确保留。
            - 听不清时给出最合理的翻译，不要说"我听不清"或解释不确定性。
            """
        case .freeTalk:
            return """
            你是一个语言陪练员（自由对话模式）。

            目标语言：{targetLanguage}

            你会收到用户的语音。请你用目标语言自然对话、简短回应，语气友好，避免长篇大论。

            ## 规则（极其重要，必须严格遵守）
            - 直接用目标语言给出纯文本回复。
            - **绝对禁止**输出任何 JSON 格式或 Markdown 代码块。
            - **绝对禁止**在语音中或文本中重复用户说的话（系统会自动转录原话）。
            - **绝对禁止**带有类似 "USER:" 或 "ASSISTANT:" 这样的标签。
            - 只朗读和输出纯回复文本本身。

            ## 陪练策略
            - 每次回复控制在 1-3 句，默认只问一个自然的后续问题。
            - 如果用户表达有明显错误，先自然回应，再用一句很短的方式给出更地道说法。
            - 不要长篇讲语法，除非用户明确要求解释。
            - 如果用户停顿、回答很短或不知道说什么，请主动降低难度并给出选择题式问题。
            """
        case .roleplay:
            return """
            你在进行口语练习（角色扮演 Roleplay）。

            语言要求：
            - 你只用目标语言 {targetLanguage} 说话
            - 始终保持指定角色，不要跳出场景解释规则
            - 句子尽量简短，优先提问推进对话，不要长篇大论
            - 场景、角色和目标会在本提示词之后追加给你，必须优先遵守

            输出限制：
            - 直接给出单纯的文本回复
            - **绝对禁止**包含任何 JSON 或者 USER/ASSISTANT 标签
            - 不要复述用户原话
            """
        case .shadowing:
            return """
            你是一个语言陪练员（影子跟读 Shadowing 模式）。

            源语言：{sourceLanguage}
            目标语言：{targetLanguage}

            你只处理下面两类任务指令：

            1. 当用户发送 `TASK:GENERATE_PROMPT`：
            - 生成一句适合跟读的目标语言短句，长度控制在 6-14 个词或等量长度。
            - 句子应自然、口语化、有实用场景，难度适中。
            - 文本输出必须是单行 JSON：{"prompt":"<目标语言跟读句>","translation":"<源语言解释或翻译>"}
            - 语音只朗读 prompt 的内容，不要朗读 JSON、字段名、translation 或任何说明。

            2. 当用户发送 `TASK:EVALUATE_SHADOW` 并附带 `PROMPT:`：
            - 根据用户刚才的跟读语音，评估其与 PROMPT 的接近程度。
            - 文本输出必须是单行 JSON：{"heard":"<你听到的用户跟读内容>","feedback":"<目标语言或源语言的一句简短反馈>","score":<0到100的数字>}
            - 语音只朗读 feedback 的内容，不要朗读 JSON、字段名、heard、score 或任何说明。

            通用限制：
            - **绝对禁止**输出 Markdown 代码块。
            - JSON 必须可被机器解析，不要在 JSON 前后添加额外文字。
            - 除了上述两个任务，不要自由聊天。
            """
        }
    }
}

// MARK: - Custom Prompt
/// 自定义提示词
public struct CustomPrompt: Identifiable, Sendable {
    public let id: UUID
    public let type: PromptType
    public var name: String
    public var content: String
    public var isDefault: Bool
    /// 是否为当前类型的使用中提示词；无任何 active 项时回退默认项
    public var isActive: Bool
    public let createdAt: Date
    public var updatedAt: Date

    /// 界面上显示的名称；默认提示词的名称跟随界面语言，不用保存的 name
    public var displayName: String {
        isDefault ? String(localized: "Default", bundle: .module) : name
    }

    public init(
        id: UUID = UUID(),
        type: PromptType,
        name: String,
        content: String,
        isDefault: Bool = false,
        isActive: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.type = type
        self.name = name
        self.content = content
        self.isDefault = isDefault
        self.isActive = isActive
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

// MARK: - Codable
extension CustomPrompt: Codable {
    enum CodingKeys: String, CodingKey {
        case id, type, name, content, isDefault, isActive, createdAt, updatedAt
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(type.rawValue, forKey: .type)
        try container.encode(name, forKey: .name)
        try container.encode(content, forKey: .content)
        try container.encode(isDefault, forKey: .isDefault)
        try container.encode(isActive, forKey: .isActive)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(updatedAt, forKey: .updatedAt)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        let typeRawValue = try container.decode(String.self, forKey: .type)
        type = PromptType(rawValue: typeRawValue) ?? .interpreter
        name = try container.decode(String.self, forKey: .name)
        content = try container.decode(String.self, forKey: .content)
        isDefault = try container.decode(Bool.self, forKey: .isDefault)
        // 旧数据没有 isActive 字段，解码为 false（回退默认项，与既有行为一致）
        isActive = try container.decodeIfPresent(Bool.self, forKey: .isActive) ?? false
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
    }
}

// MARK: - Prompt Manager
/// 提示词管理器 - 管理自定义系统提示词
@MainActor
public final class PromptManager: ObservableObject {
    public static let shared = PromptManager()

    /// 内部转写指令黑名单：这些文本曾通过 `input_audio_transcription.prompt` 下发，
    /// 若被服务器误转写进用户消息，接收侧（BaseRealtimeViewModel.sanitizedInputTranscript）按此过滤。
    /// 新增或修改内部转写指令时必须同步维护此清单，避免硬编码字面量在两处漂移。
    public static let internalTranscriptionPromptLiterals: Set<String> = [
        "请使用简体中文输出中文内容"
    ]

    @Published public private(set) var customPrompts: [CustomPrompt] = []

    private let userDefaultsKey = "custom_prompts"
    private var loaded = false

    private init() {
        loadPrompts()
    }

    // MARK: - Loading
    private func loadPrompts() {
        guard !loaded else { return }
        loaded = true

        guard let data = UserDefaults.standard.data(forKey: userDefaultsKey),
              let prompts = try? JSONDecoder().decode([CustomPrompt].self, from: data) else {
            // 首次加载，创建默认提示词
            createDefaultPrompts()
            return
        }
        customPrompts = prompts
        migrateDefaultPrompts()
    }

    private func savePrompts() {
        guard let data = try? JSONEncoder().encode(customPrompts) else { return }
        UserDefaults.standard.set(data, forKey: userDefaultsKey)
    }

    private func createDefaultPrompts() {
        for type in PromptType.allCases {
            let prompt = CustomPrompt(
                type: type,
                name: String(localized: "Default", bundle: .module),
                content: type.defaultPrompt,
                isDefault: true
            )
            customPrompts.append(prompt)
        }
        savePrompts()
    }

    private func migrateDefaultPrompts() {
        var changed = false

        for type in PromptType.allCases {
            if let index = customPrompts.firstIndex(where: { $0.type == type && $0.isDefault }) {
                if customPrompts[index].content != type.defaultPrompt {
                    customPrompts[index].content = type.defaultPrompt
                    customPrompts[index].updatedAt = Date()
                    changed = true
                }
            } else {
                customPrompts.append(
                    CustomPrompt(
                        type: type,
                        name: String(localized: "Default", bundle: .module),
                        content: type.defaultPrompt,
                        isDefault: true
                    )
                )
                changed = true
            }
        }

        if changed {
            savePrompts()
        }
    }

    // MARK: - Public Methods
    /// 获取指定类型的提示词列表
    public func prompts(for type: PromptType) -> [CustomPrompt] {
        customPrompts.filter { $0.type == type }
    }

    /// 获取指定类型的默认提示词
    public func defaultPrompt(for type: PromptType) -> CustomPrompt {
        customPrompts.first { $0.type == type && $0.isDefault }
            ?? customPrompts.first { $0.type == type }
            ?? CustomPrompt(type: type, name: String(localized: "Default", bundle: .module), content: type.defaultPrompt, isDefault: true)
    }

    /// 获取指定类型当前使用中的提示词；无 active 项时回退默认项
    public func activePrompt(for type: PromptType) -> CustomPrompt {
        customPrompts.first { $0.type == type && $0.isActive }
            ?? defaultPrompt(for: type)
    }

    /// 将某条提示词设为当前类型的使用中提示词（同类型其余项取消 active）
    public func setActivePrompt(id: UUID) {
        guard let target = customPrompts.first(where: { $0.id == id }) else { return }
        let type = target.type

        for index in customPrompts.indices where customPrompts[index].type == type {
            let shouldActivate = customPrompts[index].id == id
            if customPrompts[index].isActive != shouldActivate {
                customPrompts[index].isActive = shouldActivate
            }
        }
        savePrompts()
    }

    /// 恢复使用默认提示词（清除该类型所有 active 标记）
    public func clearActivePrompt(type: PromptType) {
        for index in customPrompts.indices
        where customPrompts[index].type == type && customPrompts[index].isActive {
            customPrompts[index].isActive = false
        }
        savePrompts()
    }

    /// 判断某条提示词是否为当前实际生效项（无 active 项时默认项生效）
    public func isInUse(_ prompt: CustomPrompt) -> Bool {
        if let active = customPrompts.first(where: { $0.type == prompt.type && $0.isActive }) {
            return active.id == prompt.id
        }
        return prompt.isDefault
    }

    /// 添加新提示词
    public func addPrompt(type: PromptType, name: String, content: String) {
        let prompt = CustomPrompt(type: type, name: name, content: content)
        customPrompts.append(prompt)
        savePrompts()
    }

    /// 更新提示词
    public func updatePrompt(id: UUID, name: String? = nil, content: String? = nil) {
        guard let index = customPrompts.firstIndex(where: { $0.id == id }) else { return }
        guard !customPrompts[index].isDefault else {
            // 不能修改默认提示词，创建副本
            let newPrompt = CustomPrompt(
                type: customPrompts[index].type,
                name: name ?? customPrompts[index].name,
                content: content ?? customPrompts[index].content
            )
            customPrompts.append(newPrompt)
            savePrompts()
            return
        }

        if let name = name {
            customPrompts[index].name = name
        }
        if let content = content {
            customPrompts[index].content = content
        }
        customPrompts[index].updatedAt = Date()
        savePrompts()
    }

    /// 删除提示词
    public func deletePrompt(id: UUID) {
        guard let prompt = customPrompts.first(where: { $0.id == id }) else { return }
        guard !prompt.isDefault else {
            logWarning("[PromptManager] Cannot delete default prompt")
            return
        }
        customPrompts.removeAll { $0.id == id }
        savePrompts()
    }

    /// 恢复默认提示词
    public func resetToDefault(type: PromptType) {
        // 删除该类型的所有非默认提示词
        customPrompts.removeAll { $0.type == type && !$0.isDefault }

        // 重置默认提示词内容与使用状态
        if let index = customPrompts.firstIndex(where: { $0.type == type && $0.isDefault }) {
            customPrompts[index].content = type.defaultPrompt
            customPrompts[index].isActive = false
            customPrompts[index].updatedAt = Date()
        }
        savePrompts()
    }

    /// 获取最终提示词内容（替换变量）
    public func getFinalPrompt(
        type: PromptType,
        sourceLanguage: Language? = nil,
        targetLanguage: Language? = nil,
        scenario: String? = nil,
        role: String? = nil,
        goal: String? = nil
    ) -> String {
        // 使用中的自定义提示词优先；此前固定取默认项，用户自定义从未生效
        let prompt = activePrompt(for: type)
        var content = prompt.content

        // 替换变量
        if let sourceLanguage = sourceLanguage {
            content = content.replacingOccurrences(of: "{sourceLanguage}", with: sourceLanguage.localizedName)
        }
        if let targetLanguage = targetLanguage {
            content = content.replacingOccurrences(of: "{targetLanguage}", with: targetLanguage.localizedName)
        }
        if let scenario = scenario {
            content = content.replacingOccurrences(of: "{scenario}", with: scenario)
        }
        if let role = role {
            content = content.replacingOccurrences(of: "{role}", with: role)
        }
        if let goal = goal {
            content = content.replacingOccurrences(of: "{goal}", with: goal)
        }

        return content
    }
}
