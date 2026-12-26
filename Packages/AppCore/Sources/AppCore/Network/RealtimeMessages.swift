import Foundation

// MARK: - Outgoing Message
/// 发送给 Realtime API 的消息（GA API 格式）
public enum OutgoingMessage: Encodable {
    case sessionUpdate(SessionUpdateMessage)
    case audioAppend(AudioAppendMessage)  // WebRTC 不再手动发送音频，保留用于兼容性
    case audioCommit                      // WebRTC 自动处理，保留用于兼容性
    case audioClear                       // WebRTC 自动处理，保留用于兼容性
    case conversationItemCreate(ConversationItemCreateMessage)
    case conversationItemTruncate(ConversationItemTruncateMessage)
    case responseCreate(ResponseCreateMessage)
    case responseCancel(ResponseCancelMessage)
    
public    var eventType: String {
        switch self {
        case .sessionUpdate: return "session.update"
        case .audioAppend: return "input_audio_buffer.append"
        case .audioCommit: return "input_audio_buffer.commit"
        case .audioClear: return "input_audio_buffer.clear"
        case .conversationItemCreate: return "conversation.item.create"
        case .conversationItemTruncate: return "conversation.item.truncate"
        case .responseCreate: return "response.create"
        case .responseCancel: return "response.cancel"
        }
    }
    
public    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(eventType, forKey: .type)
        
        switch self {
        case .sessionUpdate(let message):
            // GA API 格式：session 嵌套结构
            // 官方文档: https://developers.openai.com/api/docs/guides/realtime-conversations
            var sessionContainer = container.nestedContainer(keyedBy: SessionCodingKeys.self, forKey: .session)
            try sessionContainer.encode("realtime", forKey: .type)
            try sessionContainer.encode(message.model, forKey: .model)
            // 以下字段可能被降级重发剔除（removeField），剔除后为 nil 即不编码
            try sessionContainer.encodeIfPresent(message.modalities, forKey: .outputModalities)
            try sessionContainer.encodeIfPresent(message.instructions, forKey: .instructions)
            try sessionContainer.encodeIfPresent(message.maxOutputTokens, forKey: .maxOutputTokens)
            // temperature 不编码：GA Realtime session schema（RealtimeSessionCreateRequestGA）无此字段，
            // 服务器会拒绝整个 session.update（两次实测确认）

            // Noise reduction（API 不接受 "disabled"，关闭时应为 nil）
            let noiseReduction: NoiseReductionGA?
            if let nrType = message.noiseReductionType, nrType != "disabled" {
                noiseReduction = NoiseReductionGA(type: nrType)
            } else {
                noiseReduction = nil
            }

            // GA API 音频配置格式
            let audioConfig = AudioConfigGA(
                input: AudioInputConfigGA(
                    format: AudioFormatGA(type: "audio/pcm", rate: 24000),
                    noiseReduction: noiseReduction,
                    turnDetection: message.turnDetection,
                    transcription: message.transcribeModel.map {
                        AudioTranscriptionGA(model: $0, language: nil, prompt: nil)
                    }
                ),
                output: AudioOutputConfigGA(
                    format: AudioFormatGA(type: "audio/pcm", rate: 24000),
                    voice: message.voice,
                    speed: message.speed
                )
            )
            try sessionContainer.encode(audioConfig, forKey: .audio)
            
        case .audioAppend(let message):
            // 直接编码 base64 字符串，不要嵌套对象
            try container.encode(message.audioData, forKey: .audio)
            
        case .audioCommit:
            break
            
        case .audioClear:
            break
            
        case .conversationItemCreate(let message):
            try container.encode(message, forKey: .item)
            
        case .conversationItemTruncate(let message):
            try container.encode(message, forKey: .truncate)
            
        case .responseCreate(let message):
            // GA API: response.create 直接编码 message 到 response 字段
            var responseContainer = container.nestedContainer(keyedBy: ResponseCodingKeys.self, forKey: .response)
            if let modalities = message.modalities {
                try responseContainer.encode(modalities, forKey: .modalities)
            }
            
        case .responseCancel(let message):
            try container.encode(message, forKey: .cancel)
        }
    }
    
    enum CodingKeys: String, CodingKey {
        case type
        case session
        case audio
        case item
        case truncate
        case response
        case cancel
    }
    
    enum SessionCodingKeys: String, CodingKey {
        case type
        case model
        case outputModalities = "output_modalities"
        case instructions
        case audio
        case voice
        case maxOutputTokens = "max_output_tokens"
    }
    
    enum InputAudioTranscriptionKeys: String, CodingKey {
        case model
    }
    
    enum ResponseCodingKeys: String, CodingKey {
        case modalities
    }
}

// MARK: - GA API Audio Config Structures
public struct AudioConfigGA: Encodable {
    let input: AudioInputConfigGA
    let output: AudioOutputConfigGA
}

public struct AudioInputConfigGA: Encodable {
    let format: AudioFormatGA
    let noiseReduction: NoiseReductionGA?
    let turnDetection: TurnDetectionGA?
    let transcription: AudioTranscriptionGA?

    enum CodingKeys: String, CodingKey {
        case format
        case noiseReduction
        case turnDetection
        case transcription
    }

    // turn_detection 为 nil 时必须显式编码 null：合成实现走 encodeIfPresent 会省略该键，
    // 服务端随即保留默认 server_vad，「关闭」/手动提交形同虚设
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(format, forKey: .format)
        try container.encodeIfPresent(noiseReduction, forKey: .noiseReduction)
        if let turnDetection {
            try container.encode(turnDetection, forKey: .turnDetection)
        } else {
            try container.encodeNil(forKey: .turnDetection)
        }
        try container.encodeIfPresent(transcription, forKey: .transcription)
    }
}

public struct AudioTranscriptionGA: Encodable {
    let model: String
    let language: String?
    let prompt: String?
    
    public init(model: String, language: String? = nil, prompt: String? = nil) {
        self.model = model
        self.language = language
        self.prompt = prompt
    }
}

public struct AudioOutputConfigGA: Encodable {
    let format: AudioFormatGA
    let voice: String?
    let speed: Double?
}

public struct AudioFormatGA: Encodable {
    let type: String
    // 修复：只有 input format 需要 rate，output format 不需要
    // 官方文档: output.format 只有 type 字段
    let rate: Int?
    
public    init(type: String, rate: Int? = nil) {
        self.type = type
        self.rate = rate
    }
}

public struct TurnDetectionGA: Encodable {
    let type: String
    let threshold: Double?
    let prefixPaddingMs: Int?
    let silenceDurationMs: Int?
    let createResponse: Bool?
    let interruptResponse: Bool?

    enum CodingKeys: String, CodingKey {
        case type
        case threshold
        case prefixPaddingMs
        case silenceDurationMs
        case createResponse
        case interruptResponse
    }

    public init(
        type: String,
        threshold: Double? = nil,
        prefixPaddingMs: Int? = nil,
        silenceDurationMs: Int? = nil,
        createResponse: Bool? = nil,
        interruptResponse: Bool? = nil
    ) {
        self.type = type
        self.threshold = threshold
        self.prefixPaddingMs = prefixPaddingMs
        self.silenceDurationMs = silenceDurationMs
        self.createResponse = createResponse
        self.interruptResponse = interruptResponse
    }
}

extension TurnDetectionGA {
    /// 按轮次检测类型组装：semantic_vad 只接受 eagerness / create_response / interrupt_response，
    /// threshold / prefix_padding_ms / silence_duration_ms 是 server_vad 专属，
    /// 发给 semantic_vad 会被逐个以 Unknown parameter 拒绝
    static func make(
        type: String,
        threshold: Double?,
        prefixPaddingMs: Int?,
        silenceDurationMs: Int?,
        createResponse: Bool?,
        interruptResponse: Bool?
    ) -> TurnDetectionGA {
        let usesServerVADParameters = type == TurnDetectionMode.serverVad.rawValue
        return TurnDetectionGA(
            type: type,
            threshold: usesServerVADParameters ? threshold.map(roundedToHundredths) : nil,
            prefixPaddingMs: usesServerVADParameters ? prefixPaddingMs : nil,
            silenceDurationMs: usesServerVADParameters ? silenceDurationMs : nil,
            createResponse: createResponse,
            interruptResponse: interruptResponse
        )
    }
}

/// 服务端对部分小数字段限制小数位（如 audio.output.speed 最多 2 位），
/// 滑块值（0.8 / 0.7 这类二进制浮点）发送前统一保留两位
func roundedToHundredths(_ value: Double) -> Double {
    (value * 100).rounded() / 100
}

public struct NoiseReductionGA: Encodable {
    let type: String

    enum CodingKeys: String, CodingKey {
        case type
    }
}

// MARK: - Session Update (GA API Format)
/// 普通 Realtime 的 session.update 配置。降级重发（字段被服务端拒绝）时直接改这里的字段再重新编码，
/// 不经 JSONSerialization 来回转换——后者会把 0.8 编成 0.80000000000000004
public struct SessionUpdateMessage: Encodable {
    let model: String
    var modalities: [String]?
    var instructions: String?
    var voice: String?
    var speed: Double?
    var transcribeModel: String?
    var maxOutputTokens: Int?
    var noiseReductionType: String?
    var turnDetectionType: String?
    var turnDetectionThreshold: Double?
    var prefixPaddingMs: Int?
    var silenceDurationMs: Int?
    var turnDetectionCreateResponse: Bool? = true
    var turnDetectionInterruptResponse: Bool? = true

public    init(
        model: String,
        modalities: [String] = ["audio"],
        instructions: String,
        voice: String = "alloy",
        speed: Double = 1.0,
        transcribeModel: String = TranscribeModel.realtimeInput.rawValue,
        maxOutputTokens: Int = 2048,
        noiseReductionType: String? = "far_field",
        turnDetectionType: String? = "server_vad",
        turnDetectionThreshold: Double? = 0.5,
        prefixPaddingMs: Int? = 300,
        silenceDurationMs: Int? = 500
    ) {
        self.model = model
        self.modalities = modalities
        self.instructions = instructions
        self.voice = voice
        self.speed = roundedToHundredths(speed)
        self.transcribeModel = transcribeModel
        self.maxOutputTokens = maxOutputTokens
        self.noiseReductionType = noiseReductionType
        self.turnDetectionType = turnDetectionType
        self.turnDetectionThreshold = turnDetectionThreshold
        self.prefixPaddingMs = prefixPaddingMs
        self.silenceDurationMs = silenceDurationMs
    }

    /// nil = 关闭（编码为 null）
    var turnDetection: TurnDetectionGA? {
        turnDetectionType.map {
            TurnDetectionGA.make(
                type: $0,
                threshold: turnDetectionThreshold,
                prefixPaddingMs: prefixPaddingMs,
                silenceDurationMs: silenceDurationMs,
                createResponse: turnDetectionCreateResponse,
                interruptResponse: turnDetectionInterruptResponse
            )
        }
    }

    /// 剔除被服务端拒绝的字段（keyPath 不含开头的 "session"）。
    /// 返回 false 表示路径不认识、字段不能省略或已经剔除过，调用方应把错误展示出来
    mutating func removeField(at keyPath: [String]) -> Bool {
        func clear<T>(_ field: inout T?) -> Bool {
            guard field != nil else { return false }
            field = nil
            return true
        }

        switch keyPath.first {
        case "output_modalities": return clear(&modalities)
        case "instructions": return clear(&instructions)
        case "max_output_tokens": return clear(&maxOutputTokens)
        case "audio":
            break
        default:
            return false
        }

        let audioPath = Array(keyPath.dropFirst())
        switch (audioPath.first, audioPath.dropFirst().first) {
        case ("output", "voice"): return clear(&voice)
        case ("output", "speed"): return clear(&speed)
        case ("input", "transcription"): return clear(&transcribeModel)
        case ("input", "noise_reduction"): return clear(&noiseReductionType)
        case ("input", "turn_detection"):
            // 整个 turn_detection 不能省略：nil 编码成 null 表示「关闭」，语义会变
            switch audioPath.dropFirst(2).first {
            case "threshold": return clear(&turnDetectionThreshold)
            case "prefix_padding_ms": return clear(&prefixPaddingMs)
            case "silence_duration_ms": return clear(&silenceDurationMs)
            case "create_response": return clear(&turnDetectionCreateResponse)
            case "interrupt_response": return clear(&turnDetectionInterruptResponse)
            default: return false
            }
        default:
            return false
        }
    }
}

/// 会话中只切换 turn_detection 的局部 session.update（输入模式在自动检测 / 手动提交间切换）
public struct TurnDetectionSessionUpdate: Encodable {
    let turnDetection: TurnDetectionGA?

    enum CodingKeys: String, CodingKey { case type, session }
    enum SessionKeys: String, CodingKey { case type, audio }
    enum AudioKeys: String, CodingKey { case input }
    enum InputKeys: String, CodingKey { case turnDetection = "turn_detection" }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode("session.update", forKey: .type)
        var session = container.nestedContainer(keyedBy: SessionKeys.self, forKey: .session)
        try session.encode("realtime", forKey: .type)
        var audio = session.nestedContainer(keyedBy: AudioKeys.self, forKey: .audio)
        var input = audio.nestedContainer(keyedBy: InputKeys.self, forKey: .input)
        if let turnDetection {
            try input.encode(turnDetection, forKey: .turnDetection)
        } else {
            try input.encodeNil(forKey: .turnDetection)
        }
    }
}

/// 翻译专线（gpt-realtime-translate）的 session.update。只有转写、降噪、目标语言三项可配；
/// 不能带 voice（dynamic voice adaptation）
public struct TranslationSessionUpdateMessage: Encodable {
    var transcribeModel: String?
    /// nil 或 "disabled" 编码为 null（关闭降噪）
    var noiseReductionType: String?
    /// 降噪字段被服务端拒绝后整项省略
    var includesNoiseReduction = true
    var outputLanguage: String?

    public init(transcribeModel: String?, noiseReductionType: String?, outputLanguage: String?) {
        self.transcribeModel = transcribeModel
        self.noiseReductionType = noiseReductionType
        self.outputLanguage = outputLanguage
    }

    mutating func removeField(at keyPath: [String]) -> Bool {
        guard keyPath.first == "audio" else { return false }
        switch (keyPath.dropFirst().first, keyPath.dropFirst(2).first) {
        case ("input", "transcription"):
            guard transcribeModel != nil else { return false }
            transcribeModel = nil
            return true
        case ("input", "noise_reduction"):
            guard includesNoiseReduction else { return false }
            includesNoiseReduction = false
            return true
        case ("output", "language"):
            guard outputLanguage != nil else { return false }
            outputLanguage = nil
            return true
        default:
            return false
        }
    }

    enum CodingKeys: String, CodingKey { case type, session }
    enum SessionKeys: String, CodingKey { case audio }
    enum AudioKeys: String, CodingKey { case input, output }
    enum InputKeys: String, CodingKey {
        case transcription
        case noiseReduction = "noise_reduction"
    }
    enum OutputKeys: String, CodingKey { case language }
    enum ModelKeys: String, CodingKey { case model }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode("session.update", forKey: .type)
        var session = container.nestedContainer(keyedBy: SessionKeys.self, forKey: .session)
        var audio = session.nestedContainer(keyedBy: AudioKeys.self, forKey: .audio)

        var input = audio.nestedContainer(keyedBy: InputKeys.self, forKey: .input)
        if let transcribeModel {
            var transcription = input.nestedContainer(keyedBy: ModelKeys.self, forKey: .transcription)
            try transcription.encode(transcribeModel, forKey: .model)
        }
        if includesNoiseReduction {
            if let noiseReductionType, noiseReductionType != "disabled" {
                try input.encode(NoiseReductionGA(type: noiseReductionType), forKey: .noiseReduction)
            } else {
                try input.encodeNil(forKey: .noiseReduction)
            }
        }

        if let outputLanguage {
            var output = audio.nestedContainer(keyedBy: OutputKeys.self, forKey: .output)
            try output.encode(outputLanguage, forKey: .language)
        }
    }
}

// MARK: - Audio Append
public struct AudioAppendMessage: Encodable {
    let audioData: String
    
    enum CodingKeys: String, CodingKey {
        case audioData
    }
}

// MARK: - Conversation Item Create
public struct ConversationItemCreateMessage: Encodable {
    let item: ConversationItem
    
    enum CodingKeys: String, CodingKey {
        case item
    }
    
public    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        let encodableItem = EncodableConversationItem(item)
        try container.encode(encodableItem, forKey: .item)
    }
}

// MARK: - Conversation Item Truncate
public struct ConversationItemTruncateMessage: Encodable {
    let itemId: String
    let contentIndex: Int
    let audioEndMs: Int
    
    enum CodingKeys: String, CodingKey {
        case itemId
        case contentIndex
        case audioEndMs
    }
}

// MARK: - Response Create
public struct ResponseCreateMessage: Encodable {
    let modalities: [String]?
    
public    init(modalities: [String]? = nil) {
        self.modalities = modalities
    }
    
    // GA API 格式：直接编码 response 字段内容，不嵌套
public    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if let modalities = modalities {
            try container.encode(modalities, forKey: .modalities)
        }
    }
    
    enum CodingKeys: String, CodingKey {
        case modalities
    }
}

// MARK: - Response Cancel
public struct ResponseCancelMessage: Encodable {
public    init() {}
    
public    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode([String: String](), forKey: .cancel)
    }
    
    enum CodingKeys: String, CodingKey {
        case cancel
    }
}

// MARK: - Conversation Item
public enum ConversationItem {
    case inputText(TextInputItem)
    case inputAudio(AudioInputItem)
    case systemText(SystemTextItem)
    case outputText(OutputTextItem)
    case outputAudio(OutputAudioItem)
}

// MARK: - Encodable Helpers
public struct EncodableConversationItem: Encodable {
    let type: String
    let id: String
    let status: String?
    let content: [EncodableContent]
    let role: String?

public    init(_ item: ConversationItem) {
        switch item {
        case .inputText(let textItem):
            // 条目级 type 必须是 "message"；"input_text" 是 content[].type 的值
            type = "message"
            id = textItem.id
            status = textItem.status
            content = textItem.content.map { EncodableContent($0) }
            role = "user"

        case .inputAudio(let audioItem):
            type = "message"
            id = audioItem.id
            status = audioItem.status
            content = audioItem.content.map { EncodableContent($0) }
            role = "user"

        case .systemText(let textItem):
            type = "message"
            id = textItem.id
            status = nil
            content = textItem.content.map { EncodableContent($0) }
            role = "system"

        case .outputText(let textItem):
            type = "message"
            id = textItem.id
            status = textItem.status
            content = textItem.content.map { EncodableContent($0) }
            role = "assistant"

        case .outputAudio(let audioItem):
            type = "message"
            id = audioItem.id
            status = audioItem.status
            content = audioItem.content.map { EncodableContent($0) }
            role = "assistant"
        }
    }
    
    enum CodingKeys: String, CodingKey {
        case type
        case id
        case status
        case content
        case role
    }
}

public struct EncodableContent: Encodable {
    let type: String
    let text: String?
    let transcript: String?
    let audioData: String?
    
public    init(_ textContent: TextContent) {
        self.type = textContent.type
        self.text = textContent.text
        self.transcript = nil
        self.audioData = nil
    }
    
public    init(_ audioContent: AudioContent) {
        self.type = audioContent.type
        self.text = nil
        self.transcript = audioContent.transcript
        self.audioData = audioContent.audioData
    }
}

// MARK: - Text Content
public struct TextContent {
    let type: String
    let text: String
}

// MARK: - Audio Content
public struct AudioContent {
    let type: String
    let transcript: String?
    let audioData: String?
}

// MARK: - Input Items
public struct TextInputItem {
    let id: String
    let status: String?
    let content: [TextContent]
    
public    init(text: String) {
        self.id = UUID().uuidString
        self.status = "completed"
        self.content = [TextContent(type: "input_text", text: text)]
    }
}

public struct AudioInputItem {
    let id: String
    let status: String?
    let content: [AudioContent]
}

public struct SystemTextItem {
    let id: String
    let content: [TextContent]
}

public struct OutputTextItem {
    let id: String
    let status: String?
    let content: [TextContent]
}

public struct OutputAudioItem {
    let id: String
    let status: String?
    let content: [AudioContent]
}

// MARK: - Incoming Message
/// 从 Realtime API 接收的消息
public enum IncomingMessage: Decodable {
    case sessionUpdated(SessionUpdatedMessage)
    case sessionCreated(SessionCreatedMessage)
    case inputAudioBufferCommitted(InputAudioBufferCommittedMessage)
    case inputAudioBufferCleared
    case inputAudioBufferSpeechStarted(InputAudioBufferSpeechStartedMessage)
    case inputAudioBufferSpeechStopped(InputAudioBufferSpeechStoppedMessage)
    case conversationItemCreated(ConversationItemCreatedMessage)
    case conversationItemInputAudioTranscriptionCompleted(ConversationItemInputAudioTranscriptionCompletedMessage)
    case conversationItemInputAudioTranscriptionFailed(ConversationItemInputAudioTranscriptionFailedMessage)
    case responseCreated(ResponseCreatedMessage)
    case responseInProgress(ResponseInProgressMessage)
    case responseOutputItemAdded(ResponseOutputItemAddedMessage)
    case responseContentPartAdded(ResponseContentPartAddedMessage)
    case responseOutputItemDone(ResponseOutputItemDoneMessage)
    case responseAudioDelta(ResponseAudioDeltaMessage)
    case responseAudioDone(ResponseAudioDoneMessage)
    case responseAudioTranscriptDelta(ResponseAudioTranscriptDeltaMessage)
    case responseAudioTranscriptDone(ResponseAudioTranscriptDoneMessage)
    case responseOutputTextDelta(ResponseOutputTextDeltaMessage)
    case responseOutputTextDone(ResponseOutputTextDoneMessage)
    case responseFunctionCallArgumentsDelta(ResponseFunctionCallArgumentsDeltaMessage)
    case responseFunctionCallDone(ResponseFunctionCallDoneMessage)
    case responseContentPartDone(ResponseContentPartDoneMessage)
    case responseDone(ResponseDoneMessage)
    case error(ErrorMessage)
    case rateLimitsUpdated(RateLimitsUpdatedMessage)
    case unknown
    
public    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        
        switch type {
        case "session.updated":
            if let message = try? SessionUpdatedMessage(from: decoder) {
                self = .sessionUpdated(message)
            } else {
                self = .unknown
            }
            
        case "session.created":
            if let message = try? SessionCreatedMessage(from: decoder) {
                self = .sessionCreated(message)
            } else {
                self = .unknown
            }
            
        case "input_audio_buffer.committed":
            if let message = try? InputAudioBufferCommittedMessage(from: decoder) {
                self = .inputAudioBufferCommitted(message)
            } else {
                self = .unknown
            }
            
        case "input_audio_buffer.cleared":
            self = .inputAudioBufferCleared
            
        case "input_audio_buffer.speech_started":
            if let message = try? InputAudioBufferSpeechStartedMessage(from: decoder) {
                self = .inputAudioBufferSpeechStarted(message)
            } else {
                self = .unknown
            }
            
        case "input_audio_buffer.speech_stopped":
            if let message = try? InputAudioBufferSpeechStoppedMessage(from: decoder) {
                self = .inputAudioBufferSpeechStopped(message)
            } else {
                self = .unknown
            }
            
        case "conversation.item.created":
            if let message = try? ConversationItemCreatedMessage(from: decoder) {
                self = .conversationItemCreated(message)
            } else {
                self = .unknown
            }
            
        case "conversation.item.input_audio_transcription.completed":
            do {
                let message = try ConversationItemInputAudioTranscriptionCompletedMessage(from: decoder)
                self = .conversationItemInputAudioTranscriptionCompleted(message)
            } catch {
                Task { @MainActor in
                    logError("[RealtimeMessages] Failed to decode input_audio_transcription.completed: \(error)")
                }
                self = .unknown
            }
            
        case "conversation.item.input_audio_transcription.failed":
            if let message = try? ConversationItemInputAudioTranscriptionFailedMessage(from: decoder) {
                self = .conversationItemInputAudioTranscriptionFailed(message)
            } else {
                self = .unknown
            }
            
        case "response.created":
            if let message = try? ResponseCreatedMessage(from: decoder) {
                self = .responseCreated(message)
            } else {
                self = .unknown
            }
            
        case "response.in_progress":
            if let message = try? ResponseInProgressMessage(from: decoder) {
                self = .responseInProgress(message)
            } else {
                self = .unknown
            }
            
        case "response.output_item.added":
            if let message = try? ResponseOutputItemAddedMessage(from: decoder) {
                self = .responseOutputItemAdded(message)
            } else {
                self = .unknown
            }
            
        case "response.content_part.added":
            if let message = try? ResponseContentPartAddedMessage(from: decoder) {
                self = .responseContentPartAdded(message)
            } else {
                self = .unknown
            }
            
        case "response.output_item.done":
            if let message = try? ResponseOutputItemDoneMessage(from: decoder) {
                self = .responseOutputItemDone(message)
            } else {
                self = .unknown
            }
            
        case "response.audio.delta", "response.output_audio.delta":
            if let message = try? ResponseAudioDeltaMessage(from: decoder) {
                self = .responseAudioDelta(message)
            } else {
                self = .unknown
            }
            
        case "response.audio.done", "response.output_audio.done":
            if let message = try? ResponseAudioDoneMessage(from: decoder) {
                self = .responseAudioDone(message)
            } else {
                self = .unknown
            }
            
        case "response.audio_transcript.delta", "response.output_audio_transcript.delta":
            if let message = try? ResponseAudioTranscriptDeltaMessage(from: decoder) {
                self = .responseAudioTranscriptDelta(message)
            } else {
                self = .unknown
            }
            
        case "response.audio_transcript.done", "response.output_audio_transcript.done":
            if let message = try? ResponseAudioTranscriptDoneMessage(from: decoder) {
                self = .responseAudioTranscriptDone(message)
            } else {
                self = .unknown
            }
            
        case "response.text.delta", "response.output_text.delta":
            if let message = try? ResponseOutputTextDeltaMessage(from: decoder) {
                self = .responseOutputTextDelta(message)
            } else {
                self = .unknown
            }
            
        case "response.text.done", "response.output_text.done":
            if let message = try? ResponseOutputTextDoneMessage(from: decoder) {
                self = .responseOutputTextDone(message)
            } else {
                self = .unknown
            }
            
        case "response.function_call.arguments.delta":
            if let message = try? ResponseFunctionCallArgumentsDeltaMessage(from: decoder) {
                self = .responseFunctionCallArgumentsDelta(message)
            } else {
                self = .unknown
            }
            
        case "response.function_call.done":
            if let message = try? ResponseFunctionCallDoneMessage(from: decoder) {
                self = .responseFunctionCallDone(message)
            } else {
                self = .unknown
            }
            
        case "response.content_part.done":
            if let message = try? ResponseContentPartDoneMessage(from: decoder) {
                self = .responseContentPartDone(message)
            } else {
                self = .unknown
            }
            
        case "response.done":
            if let message = try? ResponseDoneMessage(from: decoder) {
                self = .responseDone(message)
            } else {
                Task { @MainActor in
                    logError("[RealtimeMessages] Failed to decode response.done, falling back to unknown")
                }
                self = .unknown
            }
            
        case "error":
            if let message = try? ErrorMessage(from: decoder) {
                self = .error(message)
            } else {
                self = .unknown
            }
            
        case "rate_limits.updated":
            if let message = try? RateLimitsUpdatedMessage(from: decoder) {
                self = .rateLimitsUpdated(message)
            } else {
                self = .unknown
            }
            
        default:
            self = .unknown
        }
    }
    
    enum CodingKeys: String, CodingKey {
        case type
    }
}

// MARK: - Message Structures
public struct SessionUpdatedMessage: Decodable {
    let session: SessionInfo
}

public struct SessionCreatedMessage: Decodable {
    let session: SessionInfo
}

public struct SessionInfo: Decodable {
    let id: String
    let model: String
    let modalities: [String]?
    let outputModalities: [String]?  // GA API 使用 output_modalities
    let instructions: String?
    let voice: String?
    let audio: AudioInfo?
    let turnDetection: TurnDetectionInfo?
    
    enum CodingKeys: String, CodingKey {
        case id
        case model
        case modalities
        case outputModalities
        case instructions
        case voice
        case audio
        case turnDetection
    }
}

public struct AudioInfo: Decodable {
    let input: AudioInputInfo?
    let output: AudioOutputInfo?
}

public struct AudioInputInfo: Decodable {
    let format: AudioFormatInfo?
    let turnDetection: TurnDetectionInfo?
    
    enum CodingKeys: String, CodingKey {
        case format
        case turnDetection
    }
}

public struct AudioOutputInfo: Decodable {
    let format: AudioFormatInfo?
    let voice: String?
}

public struct AudioFormatInfo: Decodable {
    let type: String?
    let rate: Int?
}

public struct TurnDetectionInfo: Decodable {
    let type: String
}

public struct InputAudioBufferCommittedMessage: Decodable {
    let itemId: String
    let previousItemId: String?
    
    enum CodingKeys: String, CodingKey {
        case itemId
        case previousItemId
    }
}

public struct InputAudioBufferSpeechStartedMessage: Decodable {
    let audioStartMs: Int
    let itemId: String
    
    enum CodingKeys: String, CodingKey {
        case audioStartMs
        case itemId
    }
}

public struct InputAudioBufferSpeechStoppedMessage: Decodable {
    let audioEndMs: Int
    let itemId: String
    
    enum CodingKeys: String, CodingKey {
        case audioEndMs
        case itemId
    }
}

public struct ConversationItemCreatedMessage: Decodable {
    let item: ConversationItemDecoded
    let previousItemId: String?
    
    enum CodingKeys: String, CodingKey {
        case item
        case previousItemId
    }
}

public struct ConversationItemDecoded: Decodable {
    let id: String
    let type: String
    let role: String?
    let content: [ContentPartDecoded]?
}

public struct ContentPartDecoded: Decodable {
    let type: String
    let text: String?
    let transcript: String?
    let audio: String?
}

// 宽松的转录完成消息解码
/// conversation.item.input_audio_transcription.completed 事件
/// 官方文档: https://developers.openai.com/api/reference/resources/realtime/server-events/#conversation.item.input_audio_transcription.completed
public struct ConversationItemInputAudioTranscriptionCompletedMessage: Decodable {
    // 核心字段（按官方文档顺序）
    let eventId: String           // 服务器事件的唯一 ID
    let itemId: String            // 包含音频的 item ID
    let contentIndex: Int         // 音频内容部分的索引
    let transcript: String        // 转录文本
    let type: String              // 事件类型，必须是 "conversation.item.input_audio_transcription.completed"
    let usage: TranscriptionUsage? // 转录的使用统计（计费相关）
    let logprobs: [LogprobInfo]?  // 转录的 log probabilities（可选）
    
    enum CodingKeys: String, CodingKey {
        case eventId
        case itemId
        case contentIndex
        case transcript
        case type
        case usage
        case logprobs
    }
}

/// 转录使用统计：按 token 计（`type: "tokens"`，如 gpt-4o-mini-transcribe）或按时长计
/// （`type: "duration"` + `seconds`，如 gpt-live-transcribe），两种字段都按可选解码，
/// 否则一种格式缺字段会让整条转写完成事件解码失败、转写丢失
public struct TranscriptionUsage: Decodable {
    let type: String
    let totalTokens: Int?
    let inputTokens: Int?
    let outputTokens: Int?
    let inputTokenDetails: TokenDetails?
    let seconds: Double?

    enum CodingKeys: String, CodingKey {
        case type
        case totalTokens
        case inputTokens
        case outputTokens
        case inputTokenDetails
        case seconds
    }
}

/// Token 详情
public struct TokenDetails: Decodable {
    let textTokens: Int
    let audioTokens: Int
    
    enum CodingKeys: String, CodingKey {
        case textTokens
        case audioTokens
    }
}

/// Log probability 信息
public struct LogprobInfo: Decodable {
    let token: String
    let logprob: Double
    let bytes: [Int]?
}

public struct ConversationItemInputAudioTranscriptionFailedMessage: Decodable {
    let itemId: String
    let error: ErrorInfo
    
    enum CodingKeys: String, CodingKey {
        case itemId
        case error
    }
}

public struct ResponseCreatedMessage: Decodable {
    let id: String?
    let status: String?
}

public struct ResponseInProgressMessage: Decodable {
    let id: String?
    let status: String?
}

public struct ResponseOutputItemAddedMessage: Decodable {
    let outputIndex: Int
    let item: ConversationItemDecoded
    
    enum CodingKeys: String, CodingKey {
        case outputIndex
        case item
    }
}

public struct ResponseContentPartAddedMessage: Decodable {
    let outputIndex: Int
    let contentIndex: Int
    let part: ContentPartInfo
    
    enum CodingKeys: String, CodingKey {
        case outputIndex
        case contentIndex
        case part
    }
}

public struct ContentPartInfo: Decodable {
    let type: String
}

public struct ResponseOutputItemDoneMessage: Decodable {
    let outputIndex: Int
    let item: ConversationItemDecoded
    
    enum CodingKeys: String, CodingKey {
        case outputIndex
        case item
    }
}

public struct ResponseAudioDeltaMessage: Decodable {
    let itemId: String
    let outputIndex: Int
    let contentIndex: Int
    let delta: String
    
    enum CodingKeys: String, CodingKey {
        case itemId
        case outputIndex
        case contentIndex
        case delta
    }
}

public struct ResponseAudioDoneMessage: Decodable {
    let itemId: String
    let outputIndex: Int
    let contentIndex: Int
    
    enum CodingKeys: String, CodingKey {
        case itemId
        case outputIndex
        case contentIndex
    }
}

public struct ResponseAudioTranscriptDeltaMessage: Decodable {
    let delta: String
}

public struct ResponseAudioTranscriptDoneMessage: Decodable {
    let transcript: String
}

public struct ResponseOutputTextDeltaMessage: Decodable {
    let delta: String
}

public struct ResponseOutputTextDoneMessage: Decodable {
    let text: String?
}

public struct ResponseFunctionCallArgumentsDeltaMessage: Decodable {
    let delta: String
}

public struct ResponseFunctionCallDoneMessage: Decodable {
    let outputIndex: Int
    let itemId: String
    
    enum CodingKeys: String, CodingKey {
        case outputIndex
        case itemId
    }
}

public struct ResponseContentPartDoneMessage: Decodable {
    let outputIndex: Int
    let contentIndex: Int
    
    enum CodingKeys: String, CodingKey {
        case outputIndex
        case contentIndex
    }
}

public struct ResponseDoneMessage: Decodable {
    // Realtime API 的 response.done 把响应对象嵌套在顶层 "response" 字段内
    let response: ResponseObject?

    struct ResponseObject: Decodable {
        let id: String?
        let status: String?
        let statusDetails: ResponseStatusDetails?
        let output: [ResponseOutput]?
    }

    // 便捷访问：调用方无需感知嵌套层级
    var id: String? { response?.id }
    var status: String? { response?.status }
    var statusDetails: ResponseStatusDetails? { response?.statusDetails }
    var output: [ResponseOutput]? { response?.output }

    struct ResponseStatusDetails: Decodable {
        let type: String?
        let error: ResponseErrorInfo?
    }

    struct ResponseErrorInfo: Decodable {
        let type: String?
        let code: String?
        let message: String?
        let param: String?
    }

    struct ResponseOutput: Decodable {
        let id: String?
        let type: String?
        let status: String?
        let role: String?
        let content: [ResponseContent]?
    }

    struct ResponseContent: Decodable {
        let type: String?
        let text: String?
        let transcript: String?
    }

    enum CodingKeys: String, CodingKey {
        case response
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        response = try container.decodeIfPresent(ResponseObject.self, forKey: .response)
    }
}

public struct ErrorMessage: Decodable {
    let error: ErrorInfo
}

public struct ErrorInfo: Decodable {
    let type: String?
    let code: String?
    let message: String
    let param: String?
    let eventId: String?
    
    enum CodingKeys: String, CodingKey {
        case type
        case code
        case message
        case param
        case eventId
    }
}

public struct RateLimitsUpdatedMessage: Decodable {
    let rateLimits: [RateLimitInfo]
    
    enum CodingKeys: String, CodingKey {
        case rateLimits
    }
}

public struct RateLimitInfo: Decodable {
    let name: String
    let limit: Int
    let remaining: Int
    let resetSeconds: Double
    
    enum CodingKeys: String, CodingKey {
        case name
        case limit
        case remaining
        case resetSeconds
    }
}
