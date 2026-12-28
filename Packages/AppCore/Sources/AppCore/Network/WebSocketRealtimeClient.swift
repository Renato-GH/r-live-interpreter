import Foundation
import Combine

// MARK: - URLSession Delegate Helper
/// 独立的 delegate 类，避免 @MainActor 冲突
/// 回调都带上来源 task，由客户端校验是否属于当前连接
private final class URLSessionDelegateHelper: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    let onWebSocketOpened: (@MainActor (URLSessionWebSocketTask) -> Void)?
    let onWebSocketClosed: (@MainActor (URLSessionWebSocketTask, URLSessionWebSocketTask.CloseCode) async -> Void)?
    let onTaskCompleted: (@MainActor (URLSessionTask, Error?, Int?) -> Void)?
    
    init(
        onWebSocketOpened: (@MainActor (URLSessionWebSocketTask) -> Void)? = nil,
        onWebSocketClosed: (@MainActor (URLSessionWebSocketTask, URLSessionWebSocketTask.CloseCode) async -> Void)? = nil,
        onTaskCompleted: (@MainActor (URLSessionTask, Error?, Int?) -> Void)? = nil
    ) {
        self.onWebSocketOpened = onWebSocketOpened
        self.onWebSocketClosed = onWebSocketClosed
        self.onTaskCompleted = onTaskCompleted
        super.init()
    }
    
    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        Task { @MainActor in
            logInfo("[WebSocketClient] WebSocket did open")
            onWebSocketOpened?(webSocketTask)
        }
    }
    
    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        Task { @MainActor in
            logInfo("[WebSocketClient] WebSocket did close: \(closeCode.rawValue)")
            await onWebSocketClosed?(webSocketTask, closeCode)
        }
    }

    /// 握手失败（401、网络错误等）只走这里，不会有 didOpen / didClose
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        let statusCode = (task.response as? HTTPURLResponse)?.statusCode
        Task { @MainActor in
            onTaskCompleted?(task, error, statusCode)
        }
    }
}

// MARK: - WebSocket Realtime Client
/// WebSocket 实现的 Realtime 客户端
@MainActor
public final class WebSocketRealtimeClient: ObservableObject {
    
    // MARK: - Published Properties
    @Published public var connectionState: OpenAIRealtimeClient.ConnectionState = .disconnected
    @Published public var errorMessage: String?
    
    // MARK: - Private Properties
    private var webSocketTask: URLSessionWebSocketTask?
    private var urlSession: URLSession?
    private var delegateHelper: URLSessionDelegateHelper?
    private var isConnecting = false
    /// 连接代次：每次 connect / disconnect 自增，进行中的 connect 被取代后立即中止
    private var connectionGeneration: UInt64 = 0
    /// 握手阶段 didCompleteWithError 带回的真实失败原因，waitForConnection 据此提前结束
    private var connectFailure: Error?
    private var outputAudioChunkCount = 0
    private var outputAudioByteCount = 0
    private var sessionKind: RealtimeSessionKind = .voiceAgent
    private var isTranslationSegmentActive = false
    private var didFinishTranslationSegment = false
    private var translationOutputAudioReceived = false
    private var translationOutputAudioDone = false
    private var translationOutputTranscriptDone = false
    private var translationSegmentTimeoutTask: Task<Void, Never>?
    private static let translationSegmentTimeoutInterval: TimeInterval = 2.0
    /// 段外丢弃的静音音频块数（翻译专线服务端无语音时也持续推静音）
    private var droppedSilentTranslationChunks = 0
    /// PCM16 峰值低于此值视为静音（约 -54 dBFS）
    private static let translationSilencePeakThreshold: UInt16 = 64
    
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
    public var onSpeechStarted: (() async -> Void)?
    public var onSpeechStopped: (() async -> Void)?
    public var onResponseStart: (() async -> Void)?
    public var onResponseDone: (() async -> Void)?
    /// 服务器 error 事件拦截器：返回 true 表示上层已处理（如 session.update 降级重发），不再置错误横幅
    public var onServerErrorEvent: ((_ message: String, _ param: String?) async -> Bool)?
    
    // MARK: - Initialization
    public init() {
        if !APIConfig.isDevelopmentMode {
            setupURLSession()
        }
    }

    /// URLSession 强引用 delegate，不 invalidate 会让 session + helper + queue 随每个客户端实例泄漏
    isolated deinit {
        urlSession?.invalidateAndCancel()
    }
    
    private func setupURLSession() {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 300
        
        let helper = URLSessionDelegateHelper(
            onWebSocketOpened: { [weak self] task in
                self?.handleWebSocketOpened(task: task)
            },
            onWebSocketClosed: { [weak self] task, code in
                await self?.handleDisconnection(task: task, code: code)
            },
            onTaskCompleted: { [weak self] task, error, statusCode in
                self?.handleTaskCompleted(task: task, error: error, statusCode: statusCode)
            }
        )
        delegateHelper = helper
        
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        self.urlSession = Foundation.URLSession(configuration: configuration, delegate: helper, delegateQueue: queue)
    }
    
    // MARK: - Connect
    /// 建立 WebSocket 连接（session 配置由外部统一发送）
    public func connect(
        model: SupportedModel = .realtime21Mini,
        sessionKind: RealtimeSessionKind = .voiceAgent,
        apiKey: String? = nil
    ) async throws {
        guard !isConnecting else { return }
        guard connectionState != .connected else { return }

        let key = apiKey ?? APIConfig.apiKey
        guard !key.isEmpty else {
            throw RealtimeError.invalidAPIKey
        }

        connectionGeneration &+= 1
        let generation = connectionGeneration
        isConnecting = true
        connectFailure = nil

        defer {
            // 被取代的旧 connect 不得复位新一次 connect 的标志
            if generation == connectionGeneration {
                isConnecting = false
            }
        }

        if APIConfig.isDevelopmentMode {
            self.sessionKind = sessionKind
            connectionState = .connected
            try await Task.sleep(nanoseconds: 500_000_000)
            return
        }

        self.sessionKind = sessionKind
        droppedSilentTranslationChunks = 0
        connectionState = .connecting

        // 构建 URL
        let baseURL = sessionKind == .translation ? APIConfig.realtimeTranslationAPIURL : APIConfig.realtimeAPIURL
        let modelValue = model.rawValue
        let urlString = "\(baseURL)?model=\(modelValue)"
        logInfo("[WebSocketClient] Connecting endpoint: \(baseURL), model: \(modelValue), session: \(sessionKind.localizedName)")
        guard let url = URL(string: urlString) else {
            throw RealtimeError.connectionFailed(underlying: NSError(domain: "WebSocketClient", code: -1))
        }

        var request = URLRequest(url: url)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")

        webSocketTask = urlSession?.webSocketTask(with: request)
        webSocketTask?.maximumMessageSize = 10 * 1024 * 1024

        do {
            webSocketTask?.resume()

            try await waitForConnection(generation: generation, timeoutNanoseconds: 10_000_000_000)

            // 启动接收消息循环
            Task { [weak self] in
                await self?.receiveMessages()
            }

            errorMessage = nil

        } catch {
            // 已被 disconnect / 新连接取代，或上层已取消本次连接（上层 disconnect 先 cancel、
            // 后调本客户端 disconnect，代次可能尚未自增）：状态归新的一方管理，不写错误
            guard generation == connectionGeneration, !Task.isCancelled else { throw CancellationError() }
            connectionState = .disconnected
            errorMessage = error.localizedDescription
            throw error
        }
    }
    
    // MARK: - GA API Session Configuration (WebSocket)
    /// 通过 WebSocket 发送统一的 SessionUpdateMessage
    public func sendSessionUpdate(_ data: Data) async throws {
        try await sendTextFrame(data)
    }

    /// 发送已编码好的客户端事件（如 response.cancel）
    public func sendClientEvent(_ data: Data) async throws {
        try await sendTextFrame(data)
    }

    /// OpenAI Realtime API 要求所有 client events 以文本帧（text frame）发送；
    /// 二进制帧（binary frame）仅限原始 PCM 音频输入。此处将 JSON Data 编码为
    /// UTF-8 文本帧发送，否则服务端会返回：
    /// "Expected a text WebSocket message; binary frames are not supported."
    private func sendTextFrame(_ data: Data) async throws {
        guard let json = String(data: data, encoding: .utf8) else {
            throw RealtimeError.connectionFailed(underlying: NSError(
                domain: "WebSocketClient", code: -2,
                userInfo: [NSLocalizedDescriptionKey: "Invalid UTF-8 JSON payload"]
            ))
        }
        try await requireWebSocketTask()?.send(URLSessionWebSocketTask.Message.string(json))
    }

    /// 无 socket 时抛错而不是静默成功；开发模式本就没有 socket，保持静默
    private func requireWebSocketTask() throws -> URLSessionWebSocketTask? {
        if let webSocketTask { return webSocketTask }
        if APIConfig.isDevelopmentMode { return nil }
        throw RealtimeError.notConnected
    }
    
    // MARK: - Disconnect
    public func disconnect() async {
        // 作废进行中的 connect 与旧连接的迟到回调
        connectionGeneration &+= 1
        isConnecting = false
        connectFailure = nil
        translationSegmentTimeoutTask?.cancel()
        translationSegmentTimeoutTask = nil
        if sessionKind == .translation && isTranslationSegmentActive && !didFinishTranslationSegment {
            didFinishTranslationSegment = true
            clearMessageBuffers()
            await onResponseDone?()
        }
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        webSocketTask = nil
        clearMessageBuffers()
        connectionState = .disconnected
        errorMessage = nil
    }
    
    // MARK: - Send Audio
    public func sendAudio(_ audioData: Data) async throws {
        // 麦克风采集为 16kHz PCM；两种会话的 session.update 都声明输入为
        // audio/pcm rate 24000，因此统一重采样后发送，否则服务器按 1.5 倍速解读
        let payload = Self.resamplePCM16(audioData, from: 16_000, to: 24_000)
        let base64Audio = payload.base64EncodedString()
        let message: [String: Any] = [
            "type": sessionKind == .translation ? "session.input_audio_buffer.append" : "input_audio_buffer.append",
            "audio": base64Audio
        ]
        let data = try JSONSerialization.data(withJSONObject: message)
        try await sendTextFrame(data)
    }
    
    public func commitAudioBuffer() async throws {
        guard sessionKind == .voiceAgent else {
            logDebug("[WebSocketClient] Translation session has no commit lifecycle")
            return
        }
        let message: [String: Any] = ["type": "input_audio_buffer.commit"]
        let data = try JSONSerialization.data(withJSONObject: message)
        try await sendTextFrame(data)
    }
    
    @discardableResult
    public func clearAudioBuffer() async throws -> Bool {
        // 翻译（连续流）模式没有 turn-based 的 buffer clear 生命周期，
        // 且翻译端点不支持 `session.input_audio_buffer.clear`（append 有 session 前缀版本，
        // clear 没有）。与 commitAudioBuffer 一致，翻译模式直接跳过，
        // 否则服务端返回 "Invalid value: 'session.input_audio_buffer.clear'"。
        guard sessionKind == .voiceAgent else {
            logDebug("[WebSocketClient] Translation session has no clear lifecycle")
            return false
        }
        let message: [String: Any] = [
            "type": "input_audio_buffer.clear"
        ]
        let data = try JSONSerialization.data(withJSONObject: message)
        try await sendTextFrame(data)
        return true
    }
    
    // MARK: - Send Text
    public func sendText(_ text: String) async throws {
        guard sessionKind == .voiceAgent else {
            throw RealtimeError.modeNotSupported
        }
        let message: [String: Any] = [
            "type": "conversation.item.create",
            "item": [
                "type": "message",
                "role": "user",
                "content": [
                    [
                        "type": "input_text",
                        "text": text
                    ]
                ]
            ]
        ]
        let data = try JSONSerialization.data(withJSONObject: message)
        try await sendTextFrame(data)
    }
    
    // MARK: - Create Response
    public func createResponse() async throws {
        guard sessionKind == .voiceAgent else {
            logDebug("[WebSocketClient] Translation session does not use response.create")
            return
        }
        let message: [String: Any] = [
            "type": "response.create",
            "response": [:]
        ]
        let data = try JSONSerialization.data(withJSONObject: message)
        try await sendTextFrame(data)
    }
    
    // MARK: - Send JSON String
    public func sendJSON(_ json: String) async throws {
        let message = URLSessionWebSocketTask.Message.string(json)
        try await requireWebSocketTask()?.send(message)
    }
    
    // MARK: - Receive Messages
    private func receiveMessages() async {
        var isRunning = true
        // 捕获本循环归属的 task：快速断开/重连后旧 task 被 cancel，其挂起的
        // receive 会延迟抛错——若不校验归属，旧循环的 catch 会把新连接的
        // webSocketTask 置 nil 并把状态打成 disconnected
        let activeTask = webSocketTask

        while isRunning {
            guard let wsTask = webSocketTask,
                  wsTask === activeTask,
                  connectionState != .disconnected else {
                isRunning = false
                break
            }

            do {
                let message = try await wsTask.receive()

                switch message {
                case .string(let text):
                    await handleTextMessage(text)
                case .data(let data):
                    if let text = String(data: data, encoding: .utf8) {
                        await handleTextMessage(text)
                    }
                @unknown default:
                    break
                }

            } catch {
                if let activeTask {
                    await handleDisconnection(task: activeTask, code: .abnormalClosure)
                }
                isRunning = false
            }
        }
    }
    
    // MARK: - Handle Text Message
    private func handleTextMessage(_ text: String) async {
        guard let data = text.data(using: .utf8) else { return }
        
        do {
            let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            guard let type = json?["type"] as? String else { return }
            
            switch type {
            case "session.output_audio.delta":
                if let delta = json?["delta"] as? String {
                    await handleTranslationOutputAudioDelta(delta, eventType: type)
                }

            case "session.output_audio.done", "session.output_transcript.done":
                await markTranslationSegmentDone(eventType: type)

            case "session.output_transcript.delta":
                if let delta = json?["delta"] as? String {
                    await beginTranslationSegmentIfNeeded()
                    await onTranslationDelta?(delta, "auto")
                    resetTranslationSegmentTimeout()
                }

            case "session.input_transcript.delta":
                if let delta = json?["delta"] as? String {
                    await onTranscriptDelta?(delta, "auto")
                    // 原文还在增长说明说话人没说完，译文只是落后；进行中的段同样续命，
                    // 否则译文停顿超过 2 秒就把一句话切成两段。不开新段，静音时照常超时收尾
                    if isTranslationSegmentActive, !didFinishTranslationSegment {
                        resetTranslationSegmentTimeout()
                    }
                }

            case "session.created", "session.updated":
                logInfo("[WebSocketClient] Session ready")
                
            case "input_audio_buffer.speech_started":
                await onSpeechStarted?()

            case "input_audio_buffer.speech_stopped":
                await onSpeechStopped?()

            case "conversation.item.input_audio_transcription.completed":
                if let transcript = json?["transcript"] as? String {
                    await onTranscriptCompleted?(transcript, "auto")
                }
                
            // GA API: 兼容 response.audio.* 与 response.output_audio.* 两套事件名
            case "response.audio.delta", "response.output_audio.delta":
                if let delta = json?["delta"] as? String {
                    await handleOutputAudioDelta(delta, eventType: type)
                }

            case "response.audio_transcript.delta", "response.output_audio_transcript.delta":
                if let delta = json?["delta"] as? String {
                    await onTranslationDelta?(delta, "auto")
                }

            case "response.output_text.delta":
                if let delta = json?["delta"] as? String {
                    await onTextDelta?(delta)
                }

            case "response.created":
                clearMessageBuffers()
                await onResponseStart?()

            case "response.done":
                logInfo("[WebSocketClient] Response done audioChunks=\(outputAudioChunkCount) audioBytes=\(outputAudioByteCount)")
                // 响应对象嵌套在顶层 "response" 字段内；失败状态需在此显式检查
                if let resp = json?["response"] as? [String: Any],
                   let status = resp["status"] as? String, status == "failed" {
                    var errorDetails: [String] = []
                    if let details = resp["status_details"] as? [String: Any],
                       let error = details["error"] as? [String: Any] {
                        if let code = error["code"] as? String { errorDetails.append(String(localized: "Code: \(code)", bundle: .module)) }
                        if let msg = error["message"] as? String { errorDetails.append(String(localized: "Details: \(msg)", bundle: .module)) }
                    }
                    let userMessage = errorDetails.isEmpty
                        ? String(localized: "The server failed to respond. Try again later.", bundle: .module)
                        : String(localized: "Couldn’t generate a reply: \(errorDetails.joined(separator: ", "))", bundle: .module)
                    logError("[WebSocketClient] Response failed - \(userMessage)")
                    errorMessage = userMessage
                }
                clearMessageBuffers()
                await onResponseDone?()
                
            case "error":
                if let error = json?["error"] as? [String: Any],
                   let message = error["message"] as? String {
                    let param = error["param"] as? String
                    if await onServerErrorEvent?(message, param) ?? false {
                        break
                    }
                    logError("[WebSocketClient] Server error: \(message)")
                    errorMessage = message
                }
                
            default:
                break
            }
            
        } catch {
            logError("[WebSocketClient] Parse error: \(error)")
        }
    }
    
    // MARK: - Delegate Handlers
    private func handleWebSocketOpened(task: URLSessionWebSocketTask) {
        // 只接受当前连接、且仍在握手中的 open：断开后迟到的 open 不得把状态置为已连接
        guard task === webSocketTask, connectionState == .connecting else {
            logInfo("[WebSocketClient] Ignored stale did open")
            return
        }
        connectionState = .connected
    }

    private func handleTaskCompleted(task: URLSessionTask, error: Error?, statusCode: Int?) {
        // 只处理当前连接的握手阶段；已连接后的结束由接收循环 / didClose 处理
        guard task === webSocketTask, isConnecting, connectionState == .connecting else { return }
        if statusCode == 401 {
            connectFailure = RealtimeError.invalidAPIKey
        } else if let statusCode, statusCode != 101 {
            connectFailure = RealtimeError.connectionFailed(underlying: NSError(
                domain: "WebSocketClient", code: statusCode,
                userInfo: [NSLocalizedDescriptionKey: String(localized: "Handshake failed (HTTP \(statusCode))", bundle: .module)]
            ))
        } else if let error {
            connectFailure = RealtimeError.connectionFailed(underlying: error)
        } else {
            connectFailure = RealtimeError.connectionFailed(underlying: NSError(
                domain: "WebSocketClient", code: -4,
                userInfo: [NSLocalizedDescriptionKey: String(localized: "The connection was closed during the handshake", bundle: .module)]
            ))
        }
        logError("[WebSocketClient] Handshake failed status=\(statusCode.map(String.init) ?? "nil") error=\(error?.localizedDescription ?? "nil")")
    }
    
    private func handleDisconnection(task: URLSessionWebSocketTask, code: URLSessionWebSocketTask.CloseCode) async {
        // 旧连接迟到的 close 不得打掉新连接
        guard task === webSocketTask else {
            logInfo("[WebSocketClient] Ignored close from stale task: \(code.rawValue)")
            return
        }
        webSocketTask = nil
        isConnecting = false
        clearMessageBuffers()
        
        if code == .goingAway {
            connectionState = .disconnected
        } else {
            connectionState = .disconnected
        }
    }
    
    // MARK: - Connection Waiting
    /// 等到 didOpen；被 disconnect 取代时抛 CancellationError，握手失败时抛真实原因
    private func waitForConnection(generation: UInt64, timeoutNanoseconds: UInt64 = 10_000_000_000) async throws {
        let sleepInterval: UInt64 = 100_000_000
        let maxAttempts = Int(timeoutNanoseconds / sleepInterval)
        
        for _ in 0..<maxAttempts {
            try ensureCurrentAttempt(generation)
            if let connectFailure { throw connectFailure }
            if connectionState == .connected { return }
            try await Task.sleep(nanoseconds: sleepInterval)
        }

        try ensureCurrentAttempt(generation)
        if let connectFailure { throw connectFailure }
        if connectionState == .connected { return }
        throw RealtimeError.connectionFailed(underlying: NSError(domain: "WebSocketClient", code: -1, userInfo: [NSLocalizedDescriptionKey: String(localized: "The connection timed out", bundle: .module)]))
    }

    private func ensureCurrentAttempt(_ generation: UInt64) throws {
        guard generation == connectionGeneration else {
            logInfo("[WebSocketClient] Connect attempt superseded, aborting")
            throw CancellationError()
        }
    }

    private func clearMessageBuffers() {
        outputAudioChunkCount = 0
        outputAudioByteCount = 0
        resetTranslationSegmentState()
    }

    private func handleOutputAudioDelta(_ delta: String, eventType: String) async {
        guard let audioData = Data(base64Encoded: delta) else {
            logWarning("[WebSocketClient] Failed to decode \(eventType) audio delta")
            return
        }

        outputAudioChunkCount += 1
        outputAudioByteCount += audioData.count
        await onAudioReceived?(audioData)
    }

    /// 翻译专线的音频增量：服务端开麦后按实时速率持续推音频，没人说话时推的是静音，
    /// 官方文档没有关闭开关（「Keep appending audio, including silence」，输出同样是连续流）。
    /// - 音频不再重置段超时，段只由译文文字续命；否则静音流让 2 秒超时永远不触发、段永不收尾
    /// - 段外的静音块直接丢弃，不开新段（否则每段收尾后静音立刻开出一个空段）
    /// - 段外出现有声音频（译文语音先于文字到达）才开段，保证这段语音不被开段时清缓冲抹掉
    /// - 段内的静音照常转发，保留句中停顿
    private func handleTranslationOutputAudioDelta(_ delta: String, eventType: String) async {
        guard let audioData = Data(base64Encoded: delta) else {
            logWarning("[WebSocketClient] Failed to decode \(eventType) audio delta")
            return
        }
        if !isTranslationSegmentActive {
            guard !Self.isSilentPCM16(audioData) else {
                droppedSilentTranslationChunks += 1
                return
            }
            await beginTranslationSegmentIfNeeded()
        }
        translationOutputAudioReceived = true
        outputAudioChunkCount += 1
        outputAudioByteCount += audioData.count
        await onAudioReceived?(audioData)
    }

    private static func isSilentPCM16(_ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset + 1 < raw.count {
                let sample = raw.loadUnaligned(fromByteOffset: offset, as: Int16.self)
                if sample.magnitude >= translationSilencePeakThreshold { return false }
                offset += 2
            }
            return true
        }
    }

    private func beginTranslationSegmentIfNeeded() async {
        guard !isTranslationSegmentActive else { return }
        if droppedSilentTranslationChunks > 0 {
            logDebug("[WebSocketClient] Dropped \(droppedSilentTranslationChunks) silent translation audio chunks before segment")
            droppedSilentTranslationChunks = 0
        }
        isTranslationSegmentActive = true
        didFinishTranslationSegment = false
        translationOutputAudioReceived = false
        translationOutputAudioDone = false
        translationOutputTranscriptDone = false
        await onResponseStart?()
        // 段开始即武装超时：纯音频段（无 transcript delta）不会再续命，2 秒后照常收尾，
        // 否则 isTranslationSegmentActive 会卡死并抑制后续段的 start/done 配对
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
            logDebug("[WebSocketClient] Translation segment waiting for paired done event after \(eventType)")
            return
        }

        guard isTranslationSegmentActive, !didFinishTranslationSegment else {
            logDebug("[WebSocketClient] Ignored duplicate translation done: \(eventType)")
            return
        }

        didFinishTranslationSegment = true
        translationSegmentTimeoutTask?.cancel()
        translationSegmentTimeoutTask = nil
        logInfo("[WebSocketClient] Translation segment done: \(eventType) audioChunks=\(outputAudioChunkCount) audioBytes=\(outputAudioByteCount)")
        clearMessageBuffers()
        await onResponseDone?()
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
        logInfo("[WebSocketClient] Translation segment timeout, finalizing")
        didFinishTranslationSegment = true
        translationSegmentTimeoutTask = nil
        clearMessageBuffers()
        await onResponseDone?()
    }

    /// - Returns: 是否真的收尾了一个活动段（无活动段时不会回调 onResponseDone）
    @discardableResult
    public func finalizeTranslationSegment() async -> Bool {
        translationSegmentTimeoutTask?.cancel()
        translationSegmentTimeoutTask = nil
        guard isTranslationSegmentActive, !didFinishTranslationSegment else { return false }
        logInfo("[WebSocketClient] Finalizing pending translation segment")
        didFinishTranslationSegment = true
        clearMessageBuffers()
        await onResponseDone?()
        return true
    }

    private static func resamplePCM16(_ data: Data, from sourceRate: Int, to targetRate: Int) -> Data {
        guard sourceRate != targetRate, data.count >= 2 else { return data }
        let sampleCount = data.count / 2
        var input = [Int16](repeating: 0, count: sampleCount)
        _ = input.withUnsafeMutableBytes { data.copyBytes(to: $0) }

        let outputCount = max(1, Int((Double(sampleCount) * Double(targetRate) / Double(sourceRate)).rounded()))
        var output = [Int16](repeating: 0, count: outputCount)
        let ratio = Double(sourceRate) / Double(targetRate)

        for index in 0..<outputCount {
            let sourcePosition = Double(index) * ratio
            let lower = Int(sourcePosition)
            let upper = min(lower + 1, sampleCount - 1)
            let fraction = sourcePosition - Double(lower)
            let lowerSample = Double(Int16(littleEndian: input[min(lower, sampleCount - 1)]))
            let upperSample = Double(Int16(littleEndian: input[upper]))
            let interpolated = lowerSample + (upperSample - lowerSample) * fraction
            output[index] = Int16(max(Double(Int16.min), min(Double(Int16.max), interpolated))).littleEndian
        }

        return output.withUnsafeBytes { Data($0) }
    }
}
