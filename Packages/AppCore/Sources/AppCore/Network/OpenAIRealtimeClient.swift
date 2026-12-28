import Foundation
import Combine

// MARK: - OpenAI Realtime API Client
///
/// 负责 OpenAI Realtime API 的连接和消息处理
/// 支持 WebSocket 和 WebRTC 两种连接模式
///
@MainActor
public final class OpenAIRealtimeClient: ObservableObject {
    
    // MARK: - Published Properties
    @Published public var connectionState: ConnectionState = .disconnected
    @Published public var errorMessage: String?
    @Published public var currentMode: ConnectionMode = .default
    
    // MARK: - Private Properties
    private var webSocketClient: WebSocketRealtimeClient?
    private var webRTCManager: WebRTCManager?
    private var isConnecting = false
    /// 连接代次：每次 connect / disconnect 自增。进行中的 connect 被取代后
    /// 立即中止，不发 session.update、不写错误、不改状态
    private var connectionGeneration: UInt64 = 0
    /// 传输层连接放在独立 Task 中，disconnect 时取消，让 token / SDP 请求和等待循环立即返回
    private var connectAttemptTask: Task<Void, Error>?
    private var lastConnectConfig: ConnectConfig?
    private var isResponseInProgress = false
    private var isTranslationSegmentActive = false
    private var didFinishTranslationSegment = false
    private var translationOutputAudioReceived = false
    private var translationOutputAudioDone = false
    private var translationOutputTranscriptDone = false
    private var translationSegmentTimeoutTask: Task<Void, Never>?
    private static let translationSegmentTimeoutInterval: TimeInterval = 2.0
    /// 最近一次发送的完整 session.update（降级重发的底稿，类型化保存）
    private var lastSessionUpdate: SessionUpdateDraft?
    /// session.update 降级重发次数（防止字段连环被拒导致无限重发）
    private var sessionUpdateDegradationCount = 0
    private static let maxSessionUpdateDegradations = 3
    public private(set) var currentSessionKind: RealtimeSessionKind = .voiceAgent
    
    // MARK: - Callbacks
    public var onAudioReceived: ((Data) async -> Void)?
    /// 输入转录增量（session.input_transcript.delta，translation 专线）
    public var onTranscriptDelta: ((String, String) async -> Void)?
    /// 完整输入转录（conversation.item.input_audio_transcription.completed，全量替换语义）
    public var onTranscriptCompleted: ((String, String) async -> Void)?
    /// 翻译输出转录增量（session.output_transcript.delta / response.audio_transcript.delta）
    public var onTranslationDelta: ((String, String) async -> Void)?
    /// 响应输出文本增量（response.output_text.delta）
    public var onTextDelta: ((String) async -> Void)?
    public var onResponseStart: (() async -> Void)?
    public var onResponseDone: (() async -> Void)?
    public var onSpeechStarted: (() async -> Void)?
    public var onSpeechStopped: (() async -> Void)?
    
    // MARK: - Connection State
public    enum ConnectionState: Equatable {
        case disconnected
        case connecting
        case connected
        case reconnecting
        
        public var localizedName: String {
            switch self {
            case .disconnected: return String(localized: "Not connected", bundle: .module)
            case .connecting: return String(localized: "Connecting…", bundle: .module)
            case .connected: return String(localized: "Connected", bundle: .module)
            case .reconnecting: return String(localized: "Reconnecting…", bundle: .module)
            }
        }
    }
    
    // MARK: - Initialization
    public init(mode: ConnectionMode = .default) {
        self.currentMode = mode
        setupMode(mode)
    }
    
    private func setupMode(_ mode: ConnectionMode) {
        switch mode {
        case .webSocket:
            webSocketClient = WebSocketRealtimeClient()
            setupWebSocketCallbacks()
        case .webRTC:
            webRTCManager = WebRTCManager()
            setupWebRTCCallbacks()
        }
    }

    /// 切换 transport；仅未连接时允许，已连接会话由调用方先 restart 再 connect
    public func setConnectionMode(_ mode: ConnectionMode) {
        guard currentMode != mode else { return }
        guard connectionState == .disconnected else {
            logInfo("[RealtimeClient] setConnectionMode ignored, state=\(connectionState)")
            return
        }
        webSocketClient = nil
        webRTCManager = nil
        cancellables.removeAll()
        currentMode = mode
        setupMode(mode)
        logInfo("[RealtimeClient] Connection mode set to: \(mode.localizedName)")
    }
    
    // MARK: - Callback Setup
    private func setupWebSocketCallbacks() {
        guard let client = webSocketClient else { return }
        
        client.$connectionState
            .sink { [weak self] state in
                self?.connectionState = state
            }
            .store(in: &cancellables)
        
        // 存入 cancellables：setConnectionMode 清空时一并取消，旧客户端订阅不残留
        client.$errorMessage
            .compactMap { $0 }
            .sink { [weak self] message in
                self?.errorMessage = message
            }
            .store(in: &cancellables)
        
        client.onAudioReceived = { [weak self] data in
            await self?.handleAudioReceived(data)
        }
        
        client.onTranscriptDelta = { [weak self] delta, lang in
            await self?.onTranscriptDelta?(delta, lang)
        }

        client.onTranscriptCompleted = { [weak self] text, lang in
            await self?.onTranscriptCompleted?(text, lang)
        }

        client.onTranslationDelta = { [weak self] delta, lang in
            await self?.onTranslationDelta?(delta, lang)
        }

        client.onTextDelta = { [weak self] delta in
            await self?.onTextDelta?(delta)
        }

        client.onSpeechStarted = { [weak self] in
            await self?.onSpeechStarted?()
        }

        client.onSpeechStopped = { [weak self] in
            await self?.onSpeechStopped?()
        }

        client.onResponseStart = { [weak self] in
            await self?.handleResponseStart()
        }

        client.onResponseDone = { [weak self] in
            await self?.handleResponseDone()
        }

        client.onServerErrorEvent = { [weak self] message, param in
            await self?.handleServerErrorEvent(message: message, param: param) ?? false
        }
    }
    
    private func setupWebRTCCallbacks() {
        guard let manager = webRTCManager else { return }
        
        // manager 在 MainActor 上回调，直接同步赋值：再经 Task 中转会让断开前排队的
        // .connected 在 disconnect 之后才落地，把状态改回已连接
        manager.onConnectionStateChange = { [weak self] state in
            switch state {
            case .connected:
                self?.connectionState = .connected
            case .connecting:
                self?.connectionState = .connecting
            case .disconnected:
                self?.connectionState = .disconnected
            case .reconnecting:
                self?.connectionState = .reconnecting
            case .failed(let reason):
                self?.errorMessage = reason
                self?.connectionState = .disconnected
            }
        }
        
        manager.onDataChannelMessage = { [weak self] message in
            guard let self else { return }
            // 派发时记下代次，执行时核对：断开后才轮到的迟到消息直接丢弃
            let generation = self.connectionGeneration
            Task { @MainActor [weak self] in
                guard let self, generation == self.connectionGeneration else { return }
                await self.handleIncomingMessage(message)
            }
        }
    }
    
    private var cancellables = Set<AnyCancellable>()
    
    // MARK: - Connect
    public func connect(
        model: SupportedModel = .realtime21Mini,
        sourceLanguage: Language = .chinese,
        targetLanguage: Language = .italian,
        mode: SessionMode = .interpreter,
        sessionKind: RealtimeSessionKind = .voiceAgent,
        extraInstructions: String? = nil,
        apiKey: String? = nil,
        voice: String = "marin",
        speed: Double = 1.0,
        transcribeModel: TranscribeModel = .realtimeInput,
        noiseReductionType: String? = "far_field",
        turnDetectionType: String? = "server_vad",
        turnDetectionThreshold: Double? = 0.5,
        prefixPaddingMs: Int? = 300,
        silenceDurationMs: Int? = 500
    ) async throws {
        guard !isConnecting else {
            logDebug("[RealtimeClient] Already connecting, skipping")
            return
        }

        guard connectionState != .connected else {
            logDebug("[RealtimeClient] Already connected")
            return
        }

        let key = apiKey ?? APIConfig.apiKey
        guard !key.isEmpty else {
            logError("[RealtimeClient] API Key is empty")
            throw RealtimeError.invalidAPIKey
        }

        logInfo("[RealtimeClient] Starting connection with mode: \(currentMode.localizedName), session: \(sessionKind.localizedName)")
        connectionGeneration &+= 1
        let generation = connectionGeneration
        isConnecting = true
        currentSessionKind = sessionKind

        defer {
            // 被取代的旧 connect 不得复位新一次 connect 的标志
            if generation == connectionGeneration {
                isConnecting = false
                connectAttemptTask = nil
            }
        }

        // 开发模式
        if APIConfig.isDevelopmentMode {
            logInfo("[RealtimeClient] DEV MODE: Simulating connection...")
            connectionState = .connected
            errorMessage = nil
            try await Task.sleep(nanoseconds: 500_000_000)
            logInfo("[RealtimeClient] DEV MODE: Connection simulated")
            return
        }

        lastSessionUpdate = nil
        sessionUpdateDegradationCount = 0
        lastConnectConfig = ConnectConfig(
            model: model,
            sourceLanguage: sourceLanguage,
            targetLanguage: targetLanguage,
            mode: mode,
            sessionKind: sessionKind,
            extraInstructions: extraInstructions,
            apiKey: key,
            voice: voice,
            speed: speed,
            transcribeModel: transcribeModel,
            noiseReductionType: noiseReductionType,
            turnDetectionType: turnDetectionType,
            turnDetectionThreshold: turnDetectionThreshold,
            prefixPaddingMs: prefixPaddingMs,
            silenceDurationMs: silenceDurationMs
        )

        connectionState = .connecting

        let transportMode = currentMode
        let attempt = Task { @MainActor [weak self] in
            guard let self else { throw CancellationError() }
            switch transportMode {
            case .webSocket:
                try await self.connectWebSocket(
                    model: model,
                    sourceLanguage: sourceLanguage,
                    targetLanguage: targetLanguage,
                    mode: mode,
                    sessionKind: sessionKind,
                    extraInstructions: extraInstructions,
                    apiKey: key,
                    voice: voice,
                    speed: speed,
                    transcribeModel: transcribeModel,
                    noiseReductionType: noiseReductionType,
                    turnDetectionType: turnDetectionType,
                    turnDetectionThreshold: turnDetectionThreshold,
                    prefixPaddingMs: prefixPaddingMs,
                    silenceDurationMs: silenceDurationMs,
                    generation: generation
                )
            case .webRTC:
                try await self.connectWebRTC(
                    model: model,
                    sourceLanguage: sourceLanguage,
                    targetLanguage: targetLanguage,
                    mode: mode,
                    sessionKind: sessionKind,
                    extraInstructions: extraInstructions,
                    apiKey: key,
                    voice: voice,
                    speed: speed,
                    transcribeModel: transcribeModel,
                    noiseReductionType: noiseReductionType,
                    turnDetectionType: turnDetectionType,
                    turnDetectionThreshold: turnDetectionThreshold,
                    prefixPaddingMs: prefixPaddingMs,
                    silenceDurationMs: silenceDurationMs,
                    generation: generation
                )
            }
        }
        connectAttemptTask = attempt

        do {
            try await attempt.value
            try ensureCurrentAttempt(generation)

            errorMessage = nil
            logInfo("[RealtimeClient] Connected successfully")

        } catch {
            // 被 disconnect / 新连接取代：传输层可能抛出 URLError.cancelled 等任意类型，
            // 一律以代次为准；不断开传输层（可能已属于新连接）、不写错误、不改状态
            guard generation == connectionGeneration else {
                logInfo("[RealtimeClient] Connect attempt superseded, aborting silently")
                throw CancellationError()
            }
            logError("[RealtimeClient] Connection failed: \(error)")
            // WebRTC 的 token / SDP 请求 401 与 WebSocket 握手 401 一样，归一成「无效的 API Key」以带设置引导
            var error = error
            if case WebRTCError.signalingFailed(statusCode: 401, _) = error {
                error = RealtimeError.invalidAPIKey
            }
            switch currentMode {
            case .webSocket:
                await webSocketClient?.disconnect()
            case .webRTC:
                await webRTCManager?.disconnect()
            }
            isResponseInProgress = false
            connectionState = .disconnected
            errorMessage = error.localizedDescription
            throw error
        }
    }
    
    // MARK: - WebSocket Connection
    private func connectWebSocket(
        model: SupportedModel,
        sourceLanguage: Language,
        targetLanguage: Language,
        mode: SessionMode,
        sessionKind: RealtimeSessionKind,
        extraInstructions: String?,
        apiKey: String,
        voice: String,
        speed: Double = 1.0,
        transcribeModel: TranscribeModel,
        noiseReductionType: String? = "far_field",
        turnDetectionType: String? = "server_vad",
        turnDetectionThreshold: Double? = 0.5,
        prefixPaddingMs: Int? = 300,
        silenceDurationMs: Int? = 500,
        generation: UInt64
    ) async throws {
        guard let client = webSocketClient else {
            throw RealtimeError.connectionFailed(underlying: NSError(domain: "OpenAIRealtimeClient", code: -1, userInfo: [NSLocalizedDescriptionKey: "WebSocket client not initialized"]))
        }

        // 只建立 WebSocket 连接，不发送 session 配置
        try await client.connect(
            model: model,
            sessionKind: sessionKind,
            apiKey: apiKey
        )
        try ensureCurrentAttempt(generation)

        if sessionKind == .translation {
            try await sendTranslationSessionUpdate(
                targetLanguage: targetLanguage,
                transcribeModel: "gpt-realtime-whisper",
                noiseReductionType: noiseReductionType
            )
            logInfo("[RealtimeClient] WebSocket translation session.update sent")
            return
        }

        // 连接成功后，发送普通 Realtime session.update
        let instructions = systemInstruction(
            sourceLanguage: sourceLanguage,
            targetLanguage: targetLanguage,
            mode: mode,
            extraInstructions: extraInstructions
        )

        let sessionUpdate = SessionUpdateMessage(
            model: model.rawValue,
            modalities: ["audio"],
            instructions: instructions,
            voice: voice,
            speed: speed,
            transcribeModel: transcribeModel.rawValue,
            maxOutputTokens: 2048,
            noiseReductionType: noiseReductionType,
            turnDetectionType: turnDetectionType,
            turnDetectionThreshold: turnDetectionThreshold,
            prefixPaddingMs: prefixPaddingMs,
            silenceDurationMs: silenceDurationMs
        )
        let data = try recordSessionUpdate(sessionUpdate)
        try await client.sendSessionUpdate(data)
        logInfo("[RealtimeClient] WebSocket session.update sent")
    }
    
    // MARK: - WebRTC Connection
    private func connectWebRTC(
        model: SupportedModel,
        sourceLanguage: Language,
        targetLanguage: Language,
        mode: SessionMode,
        sessionKind: RealtimeSessionKind,
        extraInstructions: String?,
        apiKey: String,
        voice: String,
        speed: Double = 1.0,
        transcribeModel: TranscribeModel,
        noiseReductionType: String? = "far_field",
        turnDetectionType: String? = "server_vad",
        turnDetectionThreshold: Double? = 0.5,
        prefixPaddingMs: Int? = 300,
        silenceDurationMs: Int? = 500,
        generation: UInt64
    ) async throws {
        guard let manager = webRTCManager else {
            throw RealtimeError.connectionFailed(underlying: NSError(domain: "OpenAIRealtimeClient", code: -1, userInfo: [NSLocalizedDescriptionKey: "WebRTC manager not initialized"]))
        }

        let instructions = systemInstruction(
            sourceLanguage: sourceLanguage,
            targetLanguage: targetLanguage,
            mode: mode,
            extraInstructions: extraInstructions
        )

        let config = WebRTCConnectionConfig(
            apiKey: apiKey,
            model: model.rawValue,
            sessionKind: sessionKind,
            targetLanguage: targetLanguage.rawValue,
            transcribeModel: transcribeModel.rawValue,
            noiseReductionType: noiseReductionType,
            voice: voice,
            instructions: instructions,
            modalities: ["audio"],
            speed: speed
        )

        // manager.connect 返回时 DataChannel 已确认 open（等待 open 回调，而非固定延迟）
        try await manager.connect(config: config)
        try ensureCurrentAttempt(generation)

        guard sessionKind == .voiceAgent else {
            logInfo("[RealtimeClient] WebRTC translation connected; no response.create lifecycle or voice-agent session.update")
            return
        }

        logInfo("[RealtimeClient] Sending session.update to configure modalities...")
        let sessionUpdate = SessionUpdateMessage(
            model: model.rawValue,
            modalities: ["audio"],
            instructions: instructions,
            voice: voice,
            speed: speed,
            transcribeModel: transcribeModel.rawValue,
            maxOutputTokens: 2048,
            noiseReductionType: noiseReductionType,
            turnDetectionType: turnDetectionType,
            turnDetectionThreshold: turnDetectionThreshold,
            prefixPaddingMs: prefixPaddingMs,
            silenceDurationMs: silenceDurationMs
        )
        let data = try recordSessionUpdate(sessionUpdate)
        try await manager.sendData(data)
        logInfo("[RealtimeClient] session.update sent")
    }
    
    /// 本次 connect 已被 disconnect 或新的 connect 取代时抛 CancellationError
    private func ensureCurrentAttempt(_ generation: UInt64) throws {
        guard generation == connectionGeneration else { throw CancellationError() }
    }

    // MARK: - System Instruction
    private func systemInstruction(
        sourceLanguage: Language,
        targetLanguage: Language,
        mode: SessionMode,
        extraInstructions: String?
    ) -> String {
        // 使用 PromptManager 获取提示词
        let promptType: PromptType
        switch mode {
        case .interpreter:
            promptType = .interpreter
        case .freeTalk:
            promptType = .freeTalk
        case .roleplay:
            promptType = .roleplay
        case .shadowing:
            promptType = .shadowing
        }

        var base = PromptManager.shared.getFinalPrompt(
            type: promptType,
            sourceLanguage: sourceLanguage,
            targetLanguage: targetLanguage
        )

        let extra = (extraInstructions ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !extra.isEmpty {
            base = base + "\n\n" + extra
        }
        return base
    }

    private func sendTranslationSessionUpdate(
        targetLanguage: Language,
        transcribeModel: String,
        noiseReductionType: String?
    ) async throws {
        let draft = SessionUpdateDraft.translation(TranslationSessionUpdateMessage(
            transcribeModel: transcribeModel,
            noiseReductionType: noiseReductionType,
            outputLanguage: targetLanguage.rawValue
        ))
        let data = try draft.encoded()
        lastSessionUpdate = draft

        switch currentMode {
        case .webSocket:
            if let json = String(data: data, encoding: .utf8) {
                try await webSocketClient?.sendJSON(json)
            }
        case .webRTC:
            try await webRTCManager?.sendData(data)
        }
    }

    // MARK: - Session Update Degradation
    /// session.update 被服务器拒绝时（如 "Unknown parameter: 'session.xxx'"），服务器拒绝的是
    /// 整个请求——提示词/转写/VAD 等全部配置会一起失效。这里在类型化配置上剔除被拒字段后
    /// 重新编码重发，保证会话配置不因单个字段被拒而整体落空。字段本身的问题由日志暴露，另行修复。
    private enum SessionUpdateDraft {
        case voiceAgent(SessionUpdateMessage)
        case translation(TranslationSessionUpdateMessage)

        mutating func removeField(at keyPath: [String]) -> Bool {
            switch self {
            case .voiceAgent(var message):
                guard message.removeField(at: keyPath) else { return false }
                self = .voiceAgent(message)
            case .translation(var message):
                guard message.removeField(at: keyPath) else { return false }
                self = .translation(message)
            }
            return true
        }

        func encoded() throws -> Data {
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            switch self {
            case .voiceAgent(let message):
                return try encoder.encode(OutgoingMessage.sessionUpdate(message))
            case .translation(let message):
                return try encoder.encode(message)
            }
        }
    }

    /// 记下完整的普通 Realtime session.update 作为降级底稿，返回待发送的编码结果
    private func recordSessionUpdate(_ message: SessionUpdateMessage) throws -> Data {
        let draft = SessionUpdateDraft.voiceAgent(message)
        let data = try draft.encoded()
        lastSessionUpdate = draft
        return data
    }

    /// 服务器 error 事件的降级入口。返回 true 表示已处理（降级重发或噪音过滤），
    /// 调用方不应再展示错误横幅。
    private func handleServerErrorEvent(message: String, param: String?) async -> Bool {
        // 服务端 VAD 自动打断的内部 truncate 竞态错误降级为日志——
        // 本 App 从不发送 conversation.item.truncate（git log -S 核实），
        // 该错误是服务端自动截断已被打断的上一条回复时 audio_end_ms 超过
        // 实际音频时长所致，紧跟 output_audio_buffer.cleared 之后到达，
        // 会话不受影响，弹横幅纯属噪音
        if Self.isBenignServerNoise(message) {
            logWarning("[RealtimeClient] Ignored benign server error: \(message)")
            return true
        }

        guard let keyPath = Self.rejectedSessionFieldKeyPath(message: message, param: param),
              var draft = lastSessionUpdate else { return false }

        guard sessionUpdateDegradationCount < Self.maxSessionUpdateDegradations else {
            logError("[RealtimeClient] session.update degradation limit reached, surfacing error: \(message)")
            return false
        }

        guard draft.removeField(at: keyPath) else {
            logError("[RealtimeClient] session.update rejected at '\(keyPath.joined(separator: "."))', field cannot be dropped: \(message)")
            return false
        }
        guard let data = try? draft.encoded() else { return false }

        sessionUpdateDegradationCount += 1
        lastSessionUpdate = draft

        do {
            switch currentMode {
            case .webSocket:
                try await webSocketClient?.sendSessionUpdate(data)
            case .webRTC:
                try await webRTCManager?.sendData(data)
            }
            logWarning("[RealtimeClient] session.update rejected at '\(keyPath.joined(separator: "."))', resent without it (\(sessionUpdateDegradationCount)/\(Self.maxSessionUpdateDegradations)): \(message)")
            return true
        } catch {
            logError("[RealtimeClient] Failed to resend degraded session.update: \(error)")
            return false
        }
    }

    /// 服务端自动 truncate 竞态噪音：形如
    /// "Audio content of 15550ms is already shorter than 19340ms"
    /// 双条件匹配避免误伤其他音频错误
    private static func isBenignServerNoise(_ message: String) -> Bool {
        if message.contains("Audio content of") && message.contains("already shorter than") {
            return true
        }
        // 取消旧话轮回复时回复恰好已结束
        return message.localizedCaseInsensitiveContains("no active response")
    }

    /// 从错误信息中提取被拒的 session 字段路径。
    /// 匹配 "Unknown parameter: 'session.xxx.yyy'" 形态；param 字段为同名路径时优先使用。
    private static func rejectedSessionFieldKeyPath(message: String, param: String?) -> [String]? {
        guard message.contains("Unknown parameter") else { return nil }

        var candidates: [String] = []
        if let param, !param.isEmpty { candidates.append(param) }
        if let start = message.firstIndex(of: "'"),
           let end = message[message.index(after: start)...].firstIndex(of: "'") {
            let quoted = String(message[message.index(after: start)..<end])
            if quoted.hasPrefix("session."), !quoted.contains(where: { $0.isWhitespace }) {
                candidates.append(quoted)
            }
        }

        for candidate in candidates {
            let components = candidate.split(separator: ".").map(String.init)
            // 首段必须是 "session"（session.update 的 session 对象），其余段为字段路径
            guard components.first == "session", components.count > 1 else { continue }
            return Array(components.dropFirst())
        }
        return nil
    }

    // MARK: - Update Session
    public func updateSession(
        model: SupportedModel,
        sourceLanguage: Language,
        targetLanguage: Language,
        mode: SessionMode = .interpreter,
        extraInstructions: String? = nil,
        voice: String? = nil
    ) async throws {
        guard connectionState == .connected else { return }

        if currentSessionKind == .translation {
            try await sendTranslationSessionUpdate(
                targetLanguage: targetLanguage,
                transcribeModel: "gpt-realtime-whisper",
                noiseReductionType: lastConnectConfig?.noiseReductionType
            )
            return
        }

        let instructions = systemInstruction(
            sourceLanguage: sourceLanguage,
            targetLanguage: targetLanguage,
            mode: mode,
            extraInstructions: extraInstructions
        )

        // 使用传入的 voice，如果没有则使用 lastConnectConfig 中的 voice，默认为 "marin"
        let voiceToUse = voice ?? lastConnectConfig?.voice ?? "marin"

        // speed/降噪/VAD 等参数在会话中不可变（无 onChange 触发 updateSession），
        // 当前生效值即连接时的值，必须从 lastConnectConfig 恢复而非落到 init 默认值，
        // 否则会话中改语言等操作会把它们静默重置
        let message = SessionUpdateMessage(
            model: model.rawValue,
            modalities: ["audio"],  // 官方文档：不能同时请求 text 和 audio
            instructions: instructions,
            voice: voiceToUse,
            speed: lastConnectConfig?.speed ?? 1.0,
            transcribeModel: (lastConnectConfig?.transcribeModel ?? .realtimeInput).rawValue,
            noiseReductionType: lastConnectConfig?.noiseReductionType ?? "far_field",
            // nil 是有效值（手动提交 / 关闭），不能用 ?? 兜底成 server_vad
            turnDetectionType: lastConnectConfig.map { $0.turnDetectionType } ?? "server_vad",
            turnDetectionThreshold: lastConnectConfig?.turnDetectionThreshold ?? 0.5,
            prefixPaddingMs: lastConnectConfig?.prefixPaddingMs ?? 300,
            silenceDurationMs: lastConnectConfig?.silenceDurationMs ?? 500
        )
        let data = try recordSessionUpdate(message)

        switch currentMode {
        case .webSocket:
            if let json = String(data: data, encoding: .utf8) {
                try await webSocketClient?.sendJSON(json)
            }

        case .webRTC:
            try await webRTCManager?.sendData(data)
        }
    }

    // MARK: - Disconnect
    public func disconnect() async {
        logInfo("[RealtimeClient] Disconnecting...")
        // 作废进行中的 connect：代次自增让其在下一个 await 后中止，
        // cancel 让 token / SDP 请求与等待循环立即返回
        connectionGeneration &+= 1
        connectAttemptTask?.cancel()
        connectAttemptTask = nil
        isConnecting = false

        // Finalize any in-progress translation segment before disconnecting
        if currentSessionKind == .translation {
            switch currentMode {
            case .webRTC:
                translationSegmentTimeoutTask?.cancel()
                translationSegmentTimeoutTask = nil
                if isTranslationSegmentActive && !didFinishTranslationSegment {
                    didFinishTranslationSegment = true
                    await handleResponseDone()
                }
            case .webSocket:
                await webSocketClient?.finalizeTranslationSegment()
            }
        }

        switch currentMode {
        case .webSocket:
            await webSocketClient?.disconnect()
        case .webRTC:
            await webRTCManager?.disconnect()
        }

        isResponseInProgress = false
        connectionState = .disconnected
        errorMessage = nil
        logInfo("[RealtimeClient] Disconnected")
    }
    
    // MARK: - Send Audio
    public func sendAudio(_ audioData: Data) async throws {
        switch currentMode {
        case .webSocket:
            try await webSocketClient?.sendAudio(audioData)
        case .webRTC:
            // WebRTC 通过 MediaStream 自动发送音频
            // 这里可以添加额外的处理逻辑
            logDebug("[RealtimeClient] WebRTC audio sent via MediaStream")
        }
    }
    
    public func commitAudioBuffer() async throws {
        switch currentMode {
        case .webSocket:
            try await webSocketClient?.commitAudioBuffer()
        case .webRTC:
            // 服务端 VAD 开启时由服务端自动提交；关闭（手动提交）时必须经 DataChannel 显式提交
            guard isWebRTCManualTurnDetection else {
                logDebug("[RealtimeClient] WebRTC audio committed by server VAD")
                return
            }
            try await sendWebRTCEvent(.audioCommit)
            logDebug("[RealtimeClient] WebRTC input_audio_buffer.commit sent")
        }
    }
    
    /// 清空服务端输入缓冲。返回是否真的发出了 clear（WebRTC 服务端 VAD 由服务端管理，不发送；
    /// 翻译专线没有 clear 生命周期）
    @discardableResult
    public func clearAudioBuffer() async throws -> Bool {
        switch currentMode {
        case .webSocket:
            return try await webSocketClient?.clearAudioBuffer() ?? false
        case .webRTC:
            // 手动提交模式下按下时清掉残留输入，避免上一段音频混入本轮
            guard isWebRTCManualTurnDetection else {
                logDebug("[RealtimeClient] WebRTC audio buffer managed by server VAD")
                return false
            }
            try await sendWebRTCEvent(.audioClear)
            logDebug("[RealtimeClient] WebRTC input_audio_buffer.clear sent")
            return true
        }
    }

    /// 取消服务端正在生成的回复（关麦前的旧话轮在再开麦后才收尾时触发的回复）。
    /// 回复已结束时服务端会回 "no active response" 错误，按噪音处理
    public func cancelResponse() async throws {
        guard currentSessionKind == .voiceAgent else { return }
        let data = Data(#"{"type":"response.cancel"}"#.utf8)
        switch currentMode {
        case .webSocket:
            try await webSocketClient?.sendClientEvent(data)
        case .webRTC:
            try await webRTCManager?.sendData(data)
        }
        logInfo("[RealtimeClient] response.cancel sent")
    }

    /// WebRTC voiceAgent 会话且服务端 VAD 已关闭
    private var isWebRTCManualTurnDetection: Bool {
        guard currentSessionKind == .voiceAgent, let lastConnectConfig else { return false }
        return lastConnectConfig.turnDetectionType == nil
    }

    private func sendWebRTCEvent(_ message: OutgoingMessage) async throws {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let data = try encoder.encode(message)
        try await webRTCManager?.sendData(data)
    }

    /// 会话中切换 turn_detection（输入模式在自动检测 / 手动提交间切换时）。
    /// 只发送 audio.input.turn_detection 的局部 session.update，不触碰提示词、语言等其余配置；
    /// 值未变化时不发送
    public func applyTurnDetection(_ type: String?) async throws {
        guard connectionState == .connected,
              currentSessionKind == .voiceAgent,
              var config = lastConnectConfig,
              config.turnDetectionType != type else { return }

        // 优先用降级底稿里的值：某个 VAD 参数已被服务端拒绝剔除时，局部更新也不能再带上它
        var message: SessionUpdateMessage
        if case .voiceAgent(let draftMessage) = lastSessionUpdate {
            message = draftMessage
        } else {
            message = SessionUpdateMessage(
                model: config.model.rawValue,
                instructions: "",
                turnDetectionType: type,
                turnDetectionThreshold: config.turnDetectionThreshold,
                prefixPaddingMs: config.prefixPaddingMs,
                silenceDurationMs: config.silenceDurationMs
            )
        }
        message.turnDetectionType = type

        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let data = try encoder.encode(TurnDetectionSessionUpdate(turnDetection: message.turnDetection))

        switch currentMode {
        case .webSocket:
            try await webSocketClient?.sendSessionUpdate(data)
        case .webRTC:
            try await webRTCManager?.sendData(data)
        }

        config.turnDetectionType = type
        lastConnectConfig = config
        // 降级重发用的完整配置同步新值，避免某字段被拒后重发时把 VAD 改回去
        if case .voiceAgent = lastSessionUpdate {
            lastSessionUpdate = .voiceAgent(message)
        }
        logInfo("[RealtimeClient] turn_detection updated to \(type ?? "null")")
    }
    
    // MARK: - Send Text
    public func sendText(_ text: String) async throws {
        guard currentSessionKind == .voiceAgent else {
            throw RealtimeError.modeNotSupported
        }
        switch currentMode {
        case .webSocket:
            try await webSocketClient?.sendText(text)
        case .webRTC:
            let message = OutgoingMessage.conversationItemCreate(
                ConversationItemCreateMessage(item: .inputText(TextInputItem(text: text)))
            )
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            let data = try encoder.encode(message)
            try await webRTCManager?.sendData(data)
        }
    }

    /// 发送文本并触发模型回复。传输差异（WebSocket 需显式 response.create，WebRTC 文本输入自动响应）在此收口，调用方无需感知连接模式。
    public func sendTextAndRespond(_ text: String) async throws {
        try await sendText(text)
        if currentMode == .webSocket {
            try await createResponse()
        }
    }
    
    // MARK: - Create Response
    public func createResponse() async throws {
        guard currentSessionKind == .voiceAgent else {
            logDebug("[RealtimeClient] Translation session does not use response.create")
            return
        }
        switch currentMode {
        case .webSocket:
            try await webSocketClient?.createResponse()
        case .webRTC:
            let message = OutgoingMessage.responseCreate(ResponseCreateMessage())
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            let data = try encoder.encode(message)
            try await webRTCManager?.sendData(data)
        }
    }
    
    // MARK: - Audio Control
    /// 启用/禁用本地音频（麦克风开关）
    public func setLocalAudioEnabled(_ enabled: Bool) {
        switch currentMode {
        case .webSocket:
            // WebSocket 模式下由 AudioRecorder 控制
            break
        case .webRTC:
            webRTCManager?.setLocalAudioEnabled(enabled)
        }
    }
    
    /// 离页挂起 / 返回时停止或恢复传输层自带的音频 I/O（仅 WebRTC 有，WebSocket 由 AudioRecorder 控制）
    public func setAudioIOSuspended(_ suspended: Bool) {
        guard currentMode == .webRTC else { return }
        webRTCManager?.setAudioIOSuspended(suspended)
    }
    
    // MARK: - Handle Incoming Messages
    private func handleIncomingMessage(_ text: String) async {
        guard let data = text.data(using: .utf8) else { return }
        
        if await handleTranslationSessionEvent(text) {
            return
        }

        // 检查是否是 response.done 消息，如果是失败状态则记录完整消息
        let shouldLogFull = text.contains("\"type\":\"response.done\"") && text.contains("\"status\":\"failed\"")
        if shouldLogFull {
            logError("[RealtimeClient] Received response.done (failed) - FULL MESSAGE: \(loggableContent(text))")
        } else if text.contains("input_audio_transcription.completed") {
            // 特别记录转录完成消息用于调试
            logInfo("[RealtimeClient] Received input_audio_transcription.completed: \(loggableContent(text))")
        } else {
            logDebug("[RealtimeClient] Received: \(loggableContent(text.prefix(200)))...")
        }
        
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        
        do {
            let incoming = try decoder.decode(IncomingMessage.self, from: data)
            
            switch incoming {
            case .sessionUpdated, .sessionCreated:
                logInfo("[RealtimeClient] Session ready")
                
            case .inputAudioBufferSpeechStarted:
                logInfo("[RealtimeClient] Speech started")
                await onSpeechStarted?()
                
            case .inputAudioBufferSpeechStopped:
                logInfo("[RealtimeClient] Speech stopped")
                await onSpeechStopped?()
                
            case .conversationItemInputAudioTranscriptionCompleted(let message):
                logInfo("[RealtimeClient] ✅ Input audio transcription completed: '\(loggableContent(message.transcript))', itemId: \(message.itemId)")
                // 官方文档中此事件没有 language 字段，使用 "auto" 表示自动检测
                await onTranscriptCompleted?(message.transcript, "auto")
                
            case .unknown:
                // 检查是否是转录完成消息（调试用途）
                if text.contains("input_audio_transcription.completed") {
                    logError("[RealtimeClient] ❌ input_audio_transcription.completed decoded as UNKNOWN")
                }
                
            case .responseAudioDelta(let message):
                await handleAudioDelta(message.delta)
                
            case .responseAudioTranscriptDelta(let message):
                await handleTranscriptDelta(message.delta)
                
            case .responseOutputTextDelta(let message):
                await handleOutputTextDelta(message.delta)
                
            case .responseCreated, .responseInProgress:
                await handleResponseStart()
                
            case .responseDone(let message):
                // 记录详细的响应状态，帮助诊断问题
                let statusDisplay = message.status ?? "completed"
                logInfo("[RealtimeClient] Response done received - status: \(statusDisplay)")
                if message.status == "failed" {
                    // 构建用户友好的错误信息
                    var errorDetails: [String] = []
                    if let details = message.statusDetails {
                        if let type = details.type { errorDetails.append(String(localized: "Type: \(type)", bundle: .module)) }
                        if let error = details.error {
                            if let code = error.code { errorDetails.append(String(localized: "Code: \(code)", bundle: .module)) }
                            if let msg = error.message { errorDetails.append(String(localized: "Details: \(msg)", bundle: .module)) }
                        }
                    }
                    let userErrorMessage = errorDetails.isEmpty 
                        ? String(localized: "The server failed to respond. Try again later.", bundle: .module)
                        : String(localized: "The request failed: \(errorDetails.joined(separator: ", "))", bundle: .module)
                    
                    // 同时记录到日志和显示给用户
                    logError("[RealtimeClient] Response failed - \(userErrorMessage)")
                    errorMessage = userErrorMessage
                }
                await handleResponseDone()
                
            case .error(let message):
                if await handleServerErrorEvent(message: message.error.message, param: message.error.param) {
                    break
                }
                logError("[RealtimeClient] Error: \(message.error.message)")
                errorMessage = message.error.message
                
            default:
                break
            }
            
        } catch {
            logError("[RealtimeClient] Decode error: \(error)")
        }
    }

    private func handleTranslationSessionEvent(_ text: String) async -> Bool {
        guard currentSessionKind == .translation,
              let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String else {
            return false
        }

        switch type {
        case "session.output_audio.delta":
            await beginTranslationSegmentIfNeeded()
            translationOutputAudioReceived = true
            // 音频尾流常晚于文本尾到达，音频增量同样要重置段超时，
            // 否则段被提前收尾、剩余音频触发虚假新片段
            resetTranslationSegmentTimeout()
            if let delta = json["delta"] as? String {
                await handleAudioDelta(delta)
            }
            return true

        case "session.output_audio.done", "session.output_transcript.done":
            await markTranslationSegmentDone(eventType: type)
            return true

        case "session.output_transcript.delta":
            if let delta = json["delta"] as? String {
                await beginTranslationSegmentIfNeeded()
                await onTranslationDelta?(delta, "auto")
                resetTranslationSegmentTimeout()
            }
            return true

        case "session.input_transcript.delta":
            if let delta = json["delta"] as? String {
                await onTranscriptDelta?(delta, "auto")
                // 原文还在增长说明说话人没说完，译文只是落后；进行中的段同样续命，
                // 否则译文停顿超过 2 秒就把一句话切成两段。不开新段，静音时照常超时收尾
                if isTranslationSegmentActive, !didFinishTranslationSegment {
                    resetTranslationSegmentTimeout()
                }
            }
            return true

        case "session.updated", "session.created":
            logInfo("[RealtimeClient] Translation session ready")
            return true

        case "error":
            if let error = json["error"] as? [String: Any],
               let message = error["message"] as? String {
                if await handleServerErrorEvent(message: message, param: error["param"] as? String) {
                    return true
                }
                logError("[RealtimeClient] Translation error: \(message)")
                errorMessage = message
            }
            return true

        default:
            return false
        }
    }
    
    // MARK: - Message Handlers
    private func handleTranscriptDelta(_ delta: String) async {
        // 音频转录文本的语言与目标语言相同，使用 "auto" 表示自动检测
        await onTranslationDelta?(delta, "auto")
    }

    private func handleOutputTextDelta(_ delta: String) async {
        await onTextDelta?(delta)
    }
    
    private func handleAudioDelta(_ delta: String) async {
        guard let audioData = Data(base64Encoded: delta) else { return }
        await onAudioReceived?(audioData)
    }
    
    private func handleResponseStart() async {
        guard !isResponseInProgress else { return }
        isResponseInProgress = true
        await onResponseStart?()
    }
    
    private func handleResponseDone() async {
        isResponseInProgress = false
        // 先复位段状态再回调：VM 收尾 await 期间到达的下一段增量要能开启新段，
        // 而不是追加进正在收尾的段；VM 在首个 await 之前已同步取走本段缓冲
        resetTranslationSegmentState()
        await onResponseDone?()
    }

    private func beginTranslationSegmentIfNeeded() async {
        guard !isTranslationSegmentActive else { return }
        isTranslationSegmentActive = true
        didFinishTranslationSegment = false
        translationOutputAudioReceived = false
        translationOutputAudioDone = false
        translationOutputTranscriptDone = false
        await handleResponseStart()
        // 段开始即武装超时：纯音频段（无 transcript delta）此前永不启动计时器，
        // isTranslationSegmentActive 会卡死并抑制后续段的 start/done 配对
        resetTranslationSegmentTimeout()
    }

    private func markTranslationSegmentDone(eventType: String) async {
        switch eventType {
        case "session.output_audio.done":
            translationOutputAudioDone = true
        case "session.output_transcript.done":
            translationOutputTranscriptDone = true
        default:
            break
        }

        guard shouldFinishTranslationSegment else {
            logDebug("[RealtimeClient] Translation segment waiting for paired done event after \(eventType)")
            return
        }

        guard isTranslationSegmentActive, !didFinishTranslationSegment else {
            logDebug("[RealtimeClient] Ignored duplicate translation done: \(eventType)")
            return
        }

        didFinishTranslationSegment = true
        translationSegmentTimeoutTask?.cancel()
        translationSegmentTimeoutTask = nil
        logInfo("[RealtimeClient] Translation segment done: \(eventType)")
        await handleResponseDone()
    }

    private var shouldFinishTranslationSegment: Bool {
        guard translationOutputTranscriptDone else { return false }
        return !translationOutputAudioReceived || translationOutputAudioDone
    }

    private func resetTranslationSegmentState() {
        isTranslationSegmentActive = false
        didFinishTranslationSegment = false
        translationOutputAudioReceived = false
        translationOutputAudioDone = false
        translationOutputTranscriptDone = false
        translationSegmentTimeoutTask?.cancel()
        translationSegmentTimeoutTask = nil
    }

    /// Translation API is a continuous stream; .done events may not arrive reliably.
    /// This timer finalizes the current segment after output deltas stop for N seconds.
    private func resetTranslationSegmentTimeout() {
        translationSegmentTimeoutTask?.cancel()
        translationSegmentTimeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.translationSegmentTimeoutInterval * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            await self.timeoutTranslationSegment()
        }
    }

    private func timeoutTranslationSegment() async {
        guard isTranslationSegmentActive, !didFinishTranslationSegment else { return }
        logInfo("[RealtimeClient] Translation segment timeout, finalizing")
        didFinishTranslationSegment = true
        translationSegmentTimeoutTask = nil
        await handleResponseDone()
    }

    /// Finalize any pending translation segment (call before disconnect or mic disable).
    /// - Returns: 是否真的收尾了一个活动段（无活动段时不会触发 response done 回调）
    @discardableResult
    public func finalizeTranslationSegment() async -> Bool {
        switch currentMode {
        case .webRTC:
            translationSegmentTimeoutTask?.cancel()
            translationSegmentTimeoutTask = nil
            guard isTranslationSegmentActive, !didFinishTranslationSegment else { return false }
            logInfo("[RealtimeClient] Finalizing pending translation segment")
            didFinishTranslationSegment = true
            await handleResponseDone()
            return true
        case .webSocket:
            return await webSocketClient?.finalizeTranslationSegment() ?? false
        }
    }
    
    private func handleAudioReceived(_ data: Data) async {
        await onAudioReceived?(data)
    }
    
    // MARK: - Configuration
    private struct ConnectConfig {
        let model: SupportedModel
        let sourceLanguage: Language
        let targetLanguage: Language
        let mode: SessionMode
        let sessionKind: RealtimeSessionKind
        let extraInstructions: String?
        let apiKey: String
        let voice: String
        let speed: Double
        let transcribeModel: TranscribeModel
        let noiseReductionType: String?
        /// 会话中可随输入模式切换（applyTurnDetection），其余字段连接后不变
        var turnDetectionType: String?
        let turnDetectionThreshold: Double?
        let prefixPaddingMs: Int?
        let silenceDurationMs: Int?
    }
}

// MARK: - Realtime Errors
public enum RealtimeError: LocalizedError {
    case invalidAPIKey
    case notConnected
    case connectionFailed(underlying: Error)
    case sendFailed(underlying: Error)
    case receiveFailed(underlying: Error)
    case modeNotSupported
    
    public var errorDescription: String? {
        switch self {
        case .invalidAPIKey:
            return String(localized: "Invalid API key", bundle: .module)
        case .notConnected:
            return String(localized: "Not connected to the server", bundle: .module)
        case .connectionFailed(let error):
            return error.localizedDescription
        case .sendFailed(let error):
            return error.localizedDescription
        case .receiveFailed(let error):
            return error.localizedDescription
        case .modeNotSupported:
            return String(localized: "This connection mode isn’t supported", bundle: .module)
        }
    }
}

// Note: Language enum is defined in Models.swift
