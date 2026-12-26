import Foundation
import AVFoundation

// MARK: - API Configuration
public enum APIConfig {
    /// 开发模式 - 使用模拟 API，不产生真实费用
    /// 设为 true 时，连接会假装成功，返回模拟数据
    #if DEBUG
    public static var isDevelopmentMode: Bool {
        // 可通过环境变量控制
        ProcessInfo.processInfo.environment["DEV_MODE"] == "1"
    }
    #else
    public static let isDevelopmentMode = false
    #endif

    /// OpenAI API Key (从环境变量或 Keychain 获取)
    @MainActor
    public static var apiKey: String {
        apiKey(for: .openAI)
    }

    @MainActor
    public static var hasAPIKey: Bool {
        !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @MainActor
    public static func saveAPIKey(_ key: String) throws {
        try saveAPIKey(key, for: .openAI)
    }

    @MainActor
    public static func deleteAPIKey() throws {
        try deleteAPIKey(for: .openAI)
    }

    @MainActor
    public static func apiKey(for provider: AIProvider) -> String {
        if let key = KeychainStore.readString(account: provider.keychainAccount), !key.isEmpty {
            return key
        }
        return ProcessInfo.processInfo.environment[provider.environmentVariable] ?? ""
    }

    @MainActor
    public static func hasAPIKey(for provider: AIProvider) -> Bool {
        !apiKey(for: provider).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @MainActor
    public static func saveAPIKey(_ key: String, for provider: AIProvider) throws {
        try KeychainStore.writeString(key, account: provider.keychainAccount)
    }

    @MainActor
    public static func deleteAPIKey(for provider: AIProvider) throws {
        try KeychainStore.delete(account: provider.keychainAccount)
    }

    /// Realtime API WebSocket URL
    public static let realtimeAPIURL = "wss://api.openai.com/v1/realtime"

    /// Realtime Translation WebSocket URL
    public static let realtimeTranslationAPIURL = "wss://api.openai.com/v1/realtime/translations"

    /// Realtime API WebRTC 信令 URL (用于 SDP 交换)
    public static let realtimeWebRTCURL = "https://api.openai.com/v1/realtime/calls"

    /// Realtime Translation WebRTC 信令 URL (用于 SDP 交换)
    /// Translation 使用专用 endpoint: `/v1/realtime/translations/calls`
    public static let realtimeTranslationWebRTCURL = "https://api.openai.com/v1/realtime/translations/calls"

    /// Realtime API Ephemeral Token URL
    public static let realtimeTokenURL = "https://api.openai.com/v1/realtime/client_secrets"

    /// Realtime Translation Ephemeral Token URL
    public static let realtimeTranslationTokenURL = "https://api.openai.com/v1/realtime/translations/client_secrets"

}

// MARK: - Audio Configuration
public enum AudioConfig {
    /// 采样率 (Hz) - Realtime API 支持 8000, 16000, 24000
    /// 使用 16kHz：用于语音识别，兼顾识别准确性与传输效率
    public static let sampleRate: Double = 16000

    /// 声道数
    public static let channels: UInt32 = 1

    /// 缓冲区大小 (帧数) - 200ms @ 16kHz
    public static let bufferSize: AVAudioFrameCount = 3200

    /// AI 输出音频与 TTS 音频的采样率（Realtime 输出和 TTS 都是 24kHz PCM16）
    public static let outputSampleRate: Double = 24000

    /// 回放已存音频用的采样率：用户录音 16kHz；AI 音频与 TTS 资产（`tts_` 前缀）24kHz
    public static func playbackSampleRate(isUser: Bool, assetId: String? = nil) -> Double {
        if assetId?.hasPrefix("tts_") == true { return outputSampleRate }
        return isUser ? sampleRate : outputSampleRate
    }
}

// MARK: - App Configuration
public enum AppConfig {
    /// 应用版本
    public static let version = "1.0.0"

    /// 应用名称
    public static let appName = "RealtimeInterpreter"

    /// 默认源语言
    public static let defaultSourceLanguage = "zh"

    /// 默认目标语言
    public static let defaultTargetLanguage = "it"

    /// 默认自动播放
    public static let defaultAutoPlay = true

    /// 默认质量模式：gpt-realtime-2.1-mini
    public static let defaultQualityMode = QualityMode.realtime21Mini.rawValue
}

// MARK: - Supported Models
/// App 使用的模型池
public enum SupportedModel: String, CaseIterable, Identifiable, Sendable {
    // Realtime Models (GA API)
    case realtime21Mini = "gpt-realtime-2.1-mini"
    case realtime21 = "gpt-realtime-2.1"
    case realtimeTranslate = "gpt-realtime-translate"

    // Text Models (用于非实时场景)
    case gpt6Luna = "gpt-6-luna"
    case deepSeekFlash = "deepseek-flash"
    case mercury3 = "mercury-3"

    public var id: String { rawValue }

    public var localizedName: String {
        switch self {
        case .realtime21Mini: return "Realtime 2.1 Mini"
        case .realtime21: return "Realtime 2.1"
        case .realtimeTranslate: return "Realtime Translate"
        case .gpt6Luna: return "GPT-6 Luna"
        case .deepSeekFlash: return "DeepSeek Flash"
        case .mercury3: return "Mercury 3"
        }
    }

    public var category: ModelCategory {
        switch self {
        case .realtime21Mini, .realtime21, .realtimeTranslate:
            return .realtime
        case .gpt6Luna, .deepSeekFlash, .mercury3:
            return .text
        }
    }
}

// MARK: - TTS Models
/// 补充朗读模型：用 Realtime 会话做一次性朗读（旧 TTS 模型 2027-01-06 停用）。
/// 只用于 Realtime 未生成音频的文本朗读；固定按 `fallbackChain` 顺序尝试，不提供选择
public enum TTSModel: String, CaseIterable, Identifiable, Sendable {
    case realtime21Mini = "gpt-realtime-2.1-mini"
    case realtime21 = "gpt-realtime-2.1"

    public var id: String { rawValue }

    public static let fallbackChain: [TTSModel] = [.realtime21Mini, .realtime21]

    public static var fallbackDescription: String {
        fallbackChain.map(\.rawValue).joined(separator: " -> ")
    }
}

// MARK: - Transcribe Models
/// 输入音频转写模型
public enum TranscribeModel: String, CaseIterable, Identifiable, Sendable {
    case transcribe = "gpt-transcribe"
    /// 2027-02-26 停用。只作非实时 STT 的过渡期备用
    case legacyMini = "gpt-4o-mini-transcribe"
    /// 普通 Realtime 会话内的输入转写：WebSocket / WebRTC 都支持，边说边出增量。
    /// `gpt-transcribe` 在会话内只支持 WebSocket 提交轮次，项目默认 WebRTC，所以不用它；
    /// 用量按时长计（usage.type = "duration"）
    case live = "gpt-live-transcribe"

    public var id: String { rawValue }

    /// 非实时录音转写：固定按此顺序尝试，不提供选择
    public static let nonRealtimeFallbackChain: [TranscribeModel] = [.transcribe, .legacyMini]

    /// 普通 Realtime 会话内的输入转写模型
    public static let realtimeInput: TranscribeModel = .live

    public static var nonRealtimeFallbackDescription: String {
        nonRealtimeFallbackChain.map(\.rawValue).joined(separator: " -> ")
    }
}

public enum ModelCategory: Sendable {
    case realtime
    case text
}

// MARK: - Realtime Session Kind
/// Realtime 会话类型。普通 voice-agent session 与 translation session 使用不同端点和生命周期。
public enum RealtimeSessionKind: String, CaseIterable, Identifiable, Sendable {
    case voiceAgent = "voice_agent"
    case translation = "translation"

    public var id: String { rawValue }

    public var localizedName: String {
        switch self {
        case .voiceAgent: return "普通 Realtime"
        case .translation: return "Realtime Translate"
        }
    }

    public var description: String {
        switch self {
        case .voiceAgent:
            return "普通语音会话，使用 response.create 与 assistant turn 生命周期"
        case .translation:
            return "翻译专线，使用 /v1/realtime/translations 连续翻译音频"
        }
    }
}

// MARK: - App Route
/// App 使用线路：实时语音主链路或录音式非实时备用链路。
public enum AppRoute: String, CaseIterable, Identifiable, Sendable {
    case realtime = "realtime"
    case realtimeTranslate = "realtime_translate"
    case nonRealtime = "non_realtime"

    public var id: String { rawValue }

    public var localizedName: String {
        switch self {
        case .realtime: return "Realtime"
        case .realtimeTranslate: return "Realtime Translate"
        case .nonRealtime: return "Non-Realtime"
        }
    }

    public var description: String {
        switch self {
        case .realtime:
            return "普通语音会话，可选择 gpt-realtime-2.1-mini / gpt-realtime-2.1"
        case .realtimeTranslate:
            return "翻译官专线，固定使用 gpt-realtime-translate"
        case .nonRealtime:
            return "录音提交后转写、文本推理、再朗读"
        }
    }

    public var isRealtime: Bool {
        self == .realtime || self == .realtimeTranslate
    }
}

// MARK: - AI Providers
/// 服务商只定义配置边界；当前实时语音主链路仍固定使用 OpenAI Realtime。
public enum AIProvider: String, CaseIterable, Identifiable, Sendable {
    case openAI = "openai"
    case deepSeek = "deepseek"
    case inception = "inception"

    public var id: String { rawValue }

    public var localizedName: String {
        switch self {
        case .openAI: return "OpenAI"
        case .deepSeek: return "DeepSeek"
        case .inception: return "Inception"
        }
    }

    public var keychainAccount: String {
        switch self {
        case .openAI: return "openai.api_key"
        case .deepSeek: return "deepseek.api_key"
        case .inception: return "inception.api_key"
        }
    }

    public var environmentVariable: String {
        switch self {
        case .openAI: return "OPENAI_API_KEY"
        case .deepSeek: return "DEEPSEEK_API_KEY"
        case .inception: return "INCEPTION_API_KEY"
        }
    }

    public var usageDescription: String {
        switch self {
        case .openAI:
            return "实时语音、转写、朗读与非实时文本默认（gpt-6-luna）"
        case .deepSeek:
            return "非实时文本推理备用：deepseek-flash"
        case .inception:
            return "非实时文本推理备用：mercury-3"
        }
    }

    public var supportsRealtimeVoice: Bool {
        self == .openAI
    }

    /// 非实时文本推理可选档位，三家不通用（2026-10-20 按官方文档核实）：
    /// - gpt-6-luna：`reasoning_effort` none / low / medium（官方默认）/ high / xhigh / max，none 即不思考
    /// - deepseek-flash：`thinking` 开关（官方默认开）+ `reasoning_effort` low / high（官方默认）/ max
    /// - mercury-3：`reasoning_effort` instant / low（官方默认）/ medium / high，不能关闭思考
    public var textReasoningLevels: [TextReasoningLevel] {
        switch self {
        case .openAI: return [.off, .low, .medium, .high, .xhigh, .max]
        case .deepSeek: return [.off, .low, .high, .max]
        case .inception: return [.instant, .low, .medium, .high]
        }
    }

    /// 本项目默认档位（压延迟），不是官方默认
    public var defaultTextReasoningLevel: TextReasoningLevel {
        switch self {
        case .openAI: return .low
        case .deepSeek: return .off
        case .inception: return .low
        }
    }
}

// MARK: - Text Reasoning Level
/// 非实时文本推理档位。各服务商支持哪些档位见 `AIProvider.textReasoningLevels`
public enum TextReasoningLevel: String, CaseIterable, Identifiable, Sendable {
    /// 不思考：OpenAI 发 `reasoning_effort: none`，DeepSeek 发 `thinking.type: disabled`
    case off
    case instant
    case low
    case medium
    case high
    case xhigh
    case max

    public var id: String { rawValue }

    public var localizedName: String {
        self == .off ? "不思考" : rawValue
    }

    /// 推理 token 计入 completion 预算，档位越高预留越多，避免正文被挤空
    public var reasoningTokenReserve: Int {
        switch self {
        case .off, .instant, .low: return 2048
        case .medium: return 4096
        case .high: return 8192
        case .xhigh, .max: return 16384
        }
    }
}

// MARK: - Noise Reduction
/// 噪声抑制模式（对应 API 字段 audio.input.noise_reduction.type）
public enum NoiseReduction: String, CaseIterable, Identifiable, Sendable {
    case disabled = "disabled"
    case nearField = "near_field"
    case farField = "far_field"

    public var id: String { rawValue }

    public var localizedName: String {
        switch self {
        case .disabled: return "关闭"
        case .nearField: return "近场模式"
        case .farField: return "远场模式"
        }
    }

    public var description: String {
        switch self {
        case .disabled: return "不进行降噪处理"
        case .nearField: return "适合手机贴耳、耳麦等近距离使用"
        case .farField: return "适合桌面、会议室等远距离使用"
        }
    }
}

// MARK: - Turn Detection Mode
/// 轮次检测模式（对应 API 字段 audio.input.turn_detection.type）
public enum TurnDetectionMode: String, CaseIterable, Identifiable, Sendable {
    case serverVad = "server_vad"
    case semanticVad = "semantic_vad"
    case disabled = "disabled"

    public var id: String { rawValue }

    public var localizedName: String {
        switch self {
        case .serverVad: return "标准检测"
        case .semanticVad: return "语义检测"
        case .disabled: return "关闭"
        }
    }

    public var description: String {
        switch self {
        case .serverVad: return "基于音量检测，可调节阈值和静默时长"
        case .semanticVad: return "基于语义理解，更智能地判断说话结束"
        case .disabled: return "关闭自动检测，需手动触发"
        }
    }
}

// MARK: - Voice Options
/// Realtime API 支持的音色选项（基于官方 OpenAI Playground）
public enum VoiceOption: String, CaseIterable, Identifiable, Sendable {
    case alloy = "alloy"
    case ash = "ash"
    case ballad = "ballad"
    case cedar = "cedar"
    case coral = "coral"
    case echo = "echo"
    case marin = "marin"
    case sage = "sage"
    case shimmer = "shimmer"
    case verse = "verse"

    public var id: String { rawValue }

    public var localizedName: String {
        switch self {
        case .alloy: return "Alloy"
        case .ash: return "Ash"
        case .ballad: return "Ballad"
        case .cedar: return "Cedar"
        case .coral: return "Coral"
        case .echo: return "Echo"
        case .marin: return "Marin"
        case .sage: return "Sage"
        case .shimmer: return "Shimmer"
        case .verse: return "Verse"
        }
    }

    public var description: String {
        switch self {
        case .alloy: return "中性、平衡"
        case .ash: return "温和、专业"
        case .ballad: return "讲故事风格"
        case .cedar: return "温暖、亲切"
        case .coral: return "清晰、友好"
        case .echo: return "沉稳、成熟"
        case .marin: return "自然、平衡"
        case .sage: return "沉稳、权威"
        case .shimmer: return "明亮、活泼"
        case .verse: return "富有表现力"
        }
    }

    public var isDefault: Bool {
        self == .marin
    }
}

// MARK: - Connection Mode
public enum ConnectionMode: String, CaseIterable, Identifiable, Sendable {
    case webRTC = "webrtc"
    case webSocket = "websocket"

    public var id: String { rawValue }

    public var localizedName: String {
        switch self {
        case .webSocket: return "WebSocket (兼容)"
        case .webRTC: return "WebRTC (推荐)"
        }
    }

    public var description: String {
        switch self {
        case .webSocket:
            return "兼容性更好，但延迟较高"
        case .webRTC:
            return "延迟更低，移动端首选"
        }
    }

    public static let `default`: ConnectionMode = .webRTC

    /// 非实时线路（录音→STT→文本推理→TTS）的会话不走 WebRTC / WebSocket，
    /// 记录里用这个值代替连接模式
    public static let nonRealtimeRecordValue = "nonrealtime"

    /// 历史记录是否按 WebRTC 规则处理（AI 音频经 remote track 播放、不可捕获，禁止 TTS 补合成）。
    /// 非实时会话不受限；旧记录没有该字段时退回当前设置
    public static func isWebRTCRecording(_ recorded: String?, fallback: ConnectionMode) -> Bool {
        if recorded == nonRealtimeRecordValue { return false }
        return (recorded.flatMap(ConnectionMode.init(rawValue:)) ?? fallback) == .webRTC
    }
}
