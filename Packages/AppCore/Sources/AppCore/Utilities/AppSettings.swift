import Foundation
import Combine
import SwiftUI

@MainActor
public final class AppSettings: ObservableObject {
    @AppStorage("settings.qualityMode") private var qualityModeRaw: String = AppConfig.defaultQualityMode
    @AppStorage("settings.autoPlayEnabled") private var autoPlayEnabledRaw: Bool = AppConfig.defaultAutoPlay
    @AppStorage("settings.sourceLanguage") private var sourceLanguageRaw: String = AppConfig.defaultSourceLanguage
    @AppStorage("settings.targetLanguage") private var targetLanguageRaw: String = AppConfig.defaultTargetLanguage
    @AppStorage("settings.appRoute") private var appRouteRaw: String = AppRoute.realtime.rawValue
    @AppStorage("settings.interpreterRealtimeSessionKind") private var interpreterRealtimeSessionKindRaw: String = RealtimeSessionKind.translation.rawValue
    @AppStorage("settings.connectionMode") private var connectionModeRaw: String = ConnectionMode.webRTC.rawValue
    @AppStorage("settings.selectedVoice") private var selectedVoiceRaw: String = VoiceOption.marin.rawValue
    @AppStorage("settings.maxTokens") private var maxTokensRaw: Int = 150
    @AppStorage("settings.vadAutoMode") private var vadAutoModeRaw: Bool = true
    @AppStorage("settings.speechSpeed") private var speechSpeedRaw: Double = 1.0
    @AppStorage("settings.messageFontScale") private var messageFontScaleRaw: Double = 1.0
    @AppStorage("settings.noiseReduction") private var noiseReductionRaw: String = NoiseReduction.farField.rawValue
    @AppStorage("settings.turnDetectionMode") private var turnDetectionModeRaw: String = TurnDetectionMode.serverVad.rawValue
    @AppStorage("settings.turnDetectionThreshold") private var turnDetectionThresholdRaw: Double = 0.5
    @AppStorage("settings.prefixPaddingMs") private var prefixPaddingMsRaw: Int = 300
    @AppStorage("settings.silenceDurationMs") private var silenceDurationMsRaw: Int = 500
    // 默认改为 OpenAI gpt-6-luna。换新 key，旧 key 里存的 deepseek 不再沿用
    @AppStorage("settings.textProvider.v2") private var textFallbackProviderRaw: String = AIProvider.openAI.rawValue
    @AppStorage("settings.textReasoning.openai") private var openAITextReasoningRaw: String = AIProvider.openAI.defaultTextReasoningLevel.rawValue
    @AppStorage("settings.textReasoning.deepseek") private var deepSeekTextReasoningRaw: String = AIProvider.deepSeek.defaultTextReasoningLevel.rawValue
    @AppStorage("settings.textReasoning.inception") private var inceptionTextReasoningRaw: String = AIProvider.inception.defaultTextReasoningLevel.rawValue
    @Published public private(set) var routeRevision: Int = 0

    public var qualityMode: QualityMode {
        get { QualityMode(rawValue: qualityModeRaw) ?? .realtime21Mini }
        set {
            qualityModeRaw = newValue.rawValue
            objectWillChange.send()
        }
    }

    public var autoPlayEnabled: Bool {
        get { autoPlayEnabledRaw }
        set {
            autoPlayEnabledRaw = newValue
            objectWillChange.send()
        }
    }

    public var sourceLanguage: Language {
        get { Language(rawValue: sourceLanguageRaw) ?? .chinese }
        set {
            sourceLanguageRaw = newValue.rawValue
            objectWillChange.send()
        }
    }

    public var targetLanguage: Language {
        get { Language(rawValue: targetLanguageRaw) ?? .italian }
        set {
            targetLanguageRaw = newValue.rawValue
            objectWillChange.send()
        }
    }

    public var realtimeModel: SupportedModel {
        switch qualityMode {
        case .realtime21Mini:
            return .realtime21Mini
        case .realtime21:
            return .realtime21
        }
    }

    public var interpreterRealtimeSessionKind: RealtimeSessionKind {
        get {
            switch effectiveAppRoute {
            case .realtime:
                return .voiceAgent
            case .realtimeTranslate:
                return .translation
            case .nonRealtime:
                return RealtimeSessionKind(rawValue: interpreterRealtimeSessionKindRaw) ?? .translation
            }
        }
        set {
            interpreterRealtimeSessionKindRaw = newValue.rawValue
            objectWillChange.send()
        }
    }

    public var interpreterRealtimeModel: SupportedModel {
        effectiveAppRoute == .realtimeTranslate ? .realtimeTranslate : realtimeModel
    }

    // MARK: - App Route
    public var appRoute: AppRoute {
        get { effectiveAppRoute }
        set {
            guard appRoute != newValue else { return }
            appRouteRaw = newValue.rawValue
            switch newValue {
            case .realtime:
                interpreterRealtimeSessionKindRaw = RealtimeSessionKind.voiceAgent.rawValue
            case .realtimeTranslate:
                interpreterRealtimeSessionKindRaw = RealtimeSessionKind.translation.rawValue
            case .nonRealtime:
                break
            }
            routeRevision += 1
            objectWillChange.send()
        }
    }

    private var effectiveAppRoute: AppRoute {
        let storedRoute = AppRoute(rawValue: appRouteRaw) ?? .realtime
        if storedRoute == .realtime,
           RealtimeSessionKind(rawValue: interpreterRealtimeSessionKindRaw) == .translation {
            return .realtimeTranslate
        }
        return storedRoute
    }

    public var connectionMode: ConnectionMode {
        get { ConnectionMode(rawValue: connectionModeRaw) ?? .webRTC }
        set {
            guard connectionModeRaw != newValue.rawValue else { return }
            connectionModeRaw = newValue.rawValue
            objectWillChange.send()
        }
    }

    /// 当前连接模式描述（与 ConnectionMode.localizedName 保持同源，避免两处文案漂移）
    public var connectionModeDescription: String {
        connectionMode.localizedName
    }

    /// 当前会话的 AI 音频是否经 WebRTC remote track 直播（不可捕获、禁止 TTS 补合成）。
    /// 非实时线路不走 WebRTC，不受连接模式设置影响
    public var isLiveWebRTCAudio: Bool {
        effectiveAppRoute != .nonRealtime && connectionMode == .webRTC
    }

    // MARK: - VAD Sensitivity
    // vadSensitivity 已移除：无任何网络/音频层读取它（摆设设置），
    // 实际生效的服务端 VAD 阈值是 turnDetectionThreshold

    // MARK: - Voice Selection
    public var selectedVoice: VoiceOption {
        get { VoiceOption(rawValue: selectedVoiceRaw) ?? .marin }
        set {
            selectedVoiceRaw = newValue.rawValue
            objectWillChange.send()
        }
    }

    // MARK: - Active Practice Mode
    @AppStorage("settings.activePracticeMode") private var activePracticeModeRaw: String = "freeTalk"

    /// 陪练页当前子模式（重启后恢复练习页选中的模式）
    public var activePracticeMode: SessionMode {
        get {
            switch activePracticeModeRaw {
            case "roleplay": return .roleplay
            case "shadowing": return .shadowing
            default: return .freeTalk
            }
        }
        set {
            switch newValue {
            case .freeTalk: activePracticeModeRaw = "freeTalk"
            case .roleplay: activePracticeModeRaw = "roleplay"
            case .shadowing: activePracticeModeRaw = "shadowing"
            case .interpreter: break
            }
            objectWillChange.send()
        }
    }

    // MARK: - Max Tokens (Answer Length)
    public var maxTokens: Int {
        get { maxTokensRaw }
        set {
            maxTokensRaw = max(50, min(500, newValue))
            objectWillChange.send()
        }
    }

    /// 回答长度描述（含数值）
    public var maxTokensDescription: String {
        let label: String
        switch maxTokens {
        case ..<100:
            label = String(localized: "Short", bundle: .module)
        case 100..<200:
            label = String(localized: "Standard", bundle: .module)
        default:
            label = String(localized: "Detailed", bundle: .module)
        }
        return "\(maxTokens) tokens · \(label)"
    }

    // MARK: - VAD Auto Mode
    /// VAD 自动模式开关 - true为自动检测语音，false为手动按住说话
    public var vadAutoMode: Bool {
        get { vadAutoModeRaw }
        set {
            vadAutoModeRaw = newValue
            objectWillChange.send()
        }
    }

    /// VAD 模式描述
    public var vadModeDescription: String {
        vadAutoMode ? String(localized: "Detect Speech Automatically", bundle: .module) : String(localized: "Hold to Talk", bundle: .module)
    }

    // MARK: - Speech Speed
    /// Realtime API 接受的语速范围，超出会被服务端拒绝
    public static let speechSpeedRange: ClosedRange<Double> = 0.25...1.5

    /// 语音播放速度 (0.25 - 1.50, 默认 1.0)。旧版本可能存过更大的值，读取时一并收进范围
    public var speechSpeed: Double {
        get { min(max(speechSpeedRaw, Self.speechSpeedRange.lowerBound), Self.speechSpeedRange.upperBound) }
        set {
            speechSpeedRaw = min(max(newValue, Self.speechSpeedRange.lowerBound), Self.speechSpeedRange.upperBound)
            objectWillChange.send()
        }
    }

    /// 速度描述
    public var speechSpeedDescription: String {
        switch speechSpeed {
        case ..<0.8:
            return String(localized: "Slow", bundle: .module)
        case 0.8..<1.15:
            return String(localized: "Standard", bundle: .module)
        default:
            return String(localized: "Fast", bundle: .module)
        }
    }

    // MARK: - Message Font Scale
    /// 消息字体缩放比例 (0.8 - 1.5, 默认 1.0)
    public var messageFontScale: Double {
        get { messageFontScaleRaw }
        set {
            messageFontScaleRaw = max(0.8, min(1.5, newValue))
            objectWillChange.send()
        }
    }

    /// 增加字体大小
    public func increaseFontScale() {
        messageFontScale = min(1.5, messageFontScale + 0.1)
    }

    /// 减小字体大小
    public func decreaseFontScale() {
        messageFontScale = max(0.8, messageFontScale - 0.1)
    }

    /// 重置字体大小
    public func resetFontScale() {
        messageFontScale = 1.0
    }

    /// 字体缩放描述
    public var messageFontScaleDescription: String {
        let percentage = Int(messageFontScale * 100)
        switch percentage {
        case ..<100:
            return String(localized: "\(percentage)% (Small)", bundle: .module)
        case 100:
            return String(localized: "\(percentage)% (Standard)", bundle: .module)
        default:
            return String(localized: "\(percentage)% (Large)", bundle: .module)
        }
    }

    // MARK: - Provider Strategy
    /// 非实时文本推理首选服务商（其余按固定顺序作为备用）；不影响 OpenAI Realtime 主链路。
    public var textFallbackProvider: AIProvider {
        get {
            AIProvider(rawValue: textFallbackProviderRaw) ?? .openAI
        }
        set {
            textFallbackProviderRaw = newValue.rawValue
            objectWillChange.send()
        }
    }

    public var textFallbackModel: SupportedModel {
        textFallbackModel(for: textFallbackProvider)
    }

    public var textFallbackProviderChain: [AIProvider] {
        fallbackChain(startingWith: textFallbackProvider, canonical: [.openAI, .deepSeek, .inception])
    }

    public var textFallbackDescription: String {
        textFallbackProviderChain
            .map { "\($0.localizedName) (\(textFallbackModel(for: $0).rawValue))" }
            .joined(separator: " -> ")
    }

    public func textFallbackModel(for provider: AIProvider) -> SupportedModel {
        switch provider {
        case .deepSeek:
            return .deepSeekFlash
        case .inception:
            return .mercury3
        case .openAI:
            return .gpt6Luna
        }
    }

    /// 各服务商的推理档位分开存；存值不在该服务商支持范围内时回落到项目默认
    public func textReasoningLevel(for provider: AIProvider) -> TextReasoningLevel {
        let raw: String
        switch provider {
        case .openAI: raw = openAITextReasoningRaw
        case .deepSeek: raw = deepSeekTextReasoningRaw
        case .inception: raw = inceptionTextReasoningRaw
        }
        guard let level = TextReasoningLevel(rawValue: raw), provider.textReasoningLevels.contains(level) else {
            return provider.defaultTextReasoningLevel
        }
        return level
    }

    public func setTextReasoningLevel(_ level: TextReasoningLevel, for provider: AIProvider) {
        guard provider.textReasoningLevels.contains(level) else { return }
        switch provider {
        case .openAI: openAITextReasoningRaw = level.rawValue
        case .deepSeek: deepSeekTextReasoningRaw = level.rawValue
        case .inception: inceptionTextReasoningRaw = level.rawValue
        }
        objectWillChange.send()
    }

    public func textReasoningLevelBinding(for provider: AIProvider) -> Binding<TextReasoningLevel> {
        Binding(
            get: { self.textReasoningLevel(for: provider) },
            set: { self.setTextReasoningLevel($0, for: provider) }
        )
    }

    private func fallbackChain<T: Equatable>(startingWith primary: T, canonical: [T]) -> [T] {
        guard canonical.contains(primary) else {
            return canonical
        }
        return [primary] + canonical.filter { $0 != primary }
    }

    // MARK: - Noise Reduction
    /// 噪声抑制模式
    public var noiseReduction: NoiseReduction {
        get { NoiseReduction(rawValue: noiseReductionRaw) ?? .farField }
        set {
            noiseReductionRaw = newValue.rawValue
            objectWillChange.send()
        }
    }

    /// 噪声抑制描述
    public var noiseReductionDescription: String {
        noiseReduction.description
    }

    // MARK: - Turn Detection
    /// 轮次检测模式
    public var turnDetectionMode: TurnDetectionMode {
        get { TurnDetectionMode(rawValue: turnDetectionModeRaw) ?? .serverVad }
        set {
            turnDetectionModeRaw = newValue.rawValue
            objectWillChange.send()
        }
    }

    /// 检测阈值（0.0 - 1.0）
    public var turnDetectionThreshold: Double {
        get { turnDetectionThresholdRaw }
        set {
            turnDetectionThresholdRaw = max(0.0, min(1.0, newValue))
            objectWillChange.send()
        }
    }

    /// 前缀填充（毫秒，0 - 1000）
    public var prefixPaddingMs: Int {
        get { prefixPaddingMsRaw }
        set {
            prefixPaddingMsRaw = max(0, min(1000, newValue))
            objectWillChange.send()
        }
    }

    /// 静默时长（毫秒，100 - 2000）
    public var silenceDurationMs: Int {
        get { silenceDurationMsRaw }
        set {
            silenceDurationMsRaw = max(100, min(2000, newValue))
            objectWillChange.send()
        }
    }

    // MARK: - API Format Helpers
    /// 获取噪声抑制的 API 参数值（nil 表示关闭）
    public var noiseReductionAPIValue: String? {
        switch noiseReduction {
        case .disabled: return nil
        case .nearField: return "near_field"
        case .farField: return "far_field"
        }
    }

    /// 获取轮次检测的 API 参数值（nil 表示关闭）
    public var turnDetectionAPIValue: String? {
        switch turnDetectionMode {
        case .disabled: return nil
        case .serverVad: return "server_vad"
        case .semanticVad: return "semantic_vad"
        }
    }

    /// 实际下发给 voiceAgent 会话的 turn_detection（nil 编码为 null，即关闭服务端 VAD）。
    /// - 手动提交：必须关闭，由客户端 commit + response.create 驱动轮次
    /// - 自动检测：依赖服务端 VAD 判断轮次，「关闭」在此模式下无从触发回复，回退标准检测
    public var effectiveTurnDetectionAPIValue: String? {
        guard vadAutoMode else { return nil }
        return turnDetectionAPIValue ?? TurnDetectionMode.serverVad.rawValue
    }

    public init() {}
}
