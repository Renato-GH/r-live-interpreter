import CryptoKit
import Foundation

public enum OpenAITTSError: LocalizedError, Equatable, Sendable {
    case invalidAPIKey
    case invalidURL
    /// detail 只放简短原因（服务端 error.message），完整原文写日志
    case serverError(detail: String)
    case timeout
    case emptyResponse
    case allModelsFailed(attempts: [String])

    public var errorDescription: String? {
        switch self {
        case .invalidAPIKey:
            return String(localized: "Save a valid OpenAI API key in Settings", bundle: .module)
        case .invalidURL:
            return String(localized: "The speech service address isn’t valid", bundle: .module)
        case .serverError(let detail):
            return String(localized: "Couldn’t create speech: \(detail)", bundle: .module)
        case .timeout:
            return String(localized: "Creating speech timed out", bundle: .module)
        case .emptyResponse:
            return String(localized: "The speech service returned no audio", bundle: .module)
        case .allModelsFailed(let attempts):
            return String(localized: "Couldn’t create speech (\(attempts.joined(separator: String(localized: "; ", bundle: .module))))", bundle: .module)
        }
    }
}

/// 补充朗读：用 Realtime 会话做一次性朗读（只发文本、收一段 24kHz PCM16 音频后关闭会话）。
/// 旧 `/v1/audio/speech` 模型 2027-01-06 停用，官方替代为 `gpt-realtime-2.1-mini`。
/// 合成结果按确定性 id 缓存，同一内容只合成一次
@MainActor
public final class OpenAITTSService {
    public static let shared = OpenAITTSService()

    /// 连续这么久没有收到任何服务端事件就判定超时并换下一个模型（原来要等 60 秒）
    private static let idleTimeout: TimeInterval = 15

    private static let instructions = """
    You are a text-to-speech voice. Read the text in the user's message aloud exactly as written, \
    word for word, in its original language. Do not answer it, translate it, explain it, or add anything.
    """

    /// 同一条文本只允许一个合成请求在途，重复调用共享结果
    private var inFlight: [String: Task<(data: Data, assetId: String?), Error>] = [:]

    private init() {}

    public static func cacheId(
        input: String,
        model: TTSModel,
        voice: VoiceOption,
        speed: Double
    ) -> String {
        // 1.0 倍不写进 key，以前合成的缓存继续有效
        let speedKey = speed == 1 ? "" : ":speed=\(speed)"
        let key = "tts:v3:realtime:pcm:24000:\(model.rawValue):\(voice.rawValue)\(speedKey):\(input)"
        let digest = SHA256.hash(data: Data(key.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "tts_\(hex)"
    }

    /// 按 `TTSModel.fallbackChain` 依次尝试；先查每个模型的缓存，命中直接返回
    public func cachedSpeech(
        input: String,
        voice: VoiceOption,
        speed: Double,
        assetStore: AudioAssetStore = .shared
    ) async throws -> (data: Data, assetId: String?) {
        let speed = roundedToHundredths(speed)
        let key = "\(voice.rawValue)|\(speed)|\(input)"
        if let existing = inFlight[key] {
            logInfo("[OpenAITTSService] Joining in-flight synthesis chars=\(input.count)")
            return try await existing.value
        }

        let task = Task { @MainActor in
            try await self.synthesizeWithFallback(input: input, voice: voice, speed: speed, assetStore: assetStore)
        }
        inFlight[key] = task
        defer { inFlight[key] = nil }
        return try await task.value
    }

    private func synthesizeWithFallback(
        input: String,
        voice: VoiceOption,
        speed: Double,
        assetStore: AudioAssetStore
    ) async throws -> (data: Data, assetId: String?) {
        for model in TTSModel.fallbackChain {
            let cacheId = Self.cacheId(input: input, model: model, voice: voice, speed: speed)
            if let cached = await assetStore.load(cacheId) {
                return (cached, cacheId)
            }
        }

        var failures: [String] = []
        for (index, model) in TTSModel.fallbackChain.enumerated() {
            let startedAt = Date()
            do {
                logInfo("[OpenAITTSService] TTS start model=\(model.rawValue) voice=\(voice.rawValue) chars=\(input.count) fallbackAttempt=\(index > 0)")
                let audioData = try await createSpeech(input: input, model: model, voice: voice, speed: speed)
                let elapsed = String(format: "%.2fs", Date().timeIntervalSince(startedAt))
                // 磁盘写失败时不得返回 cacheId：调用方会把它持久化到 Message，
                // 之后按 id 加载恒为 nil，触发重复合成计费。当次播放用内联 data 不受影响
                let cacheId = Self.cacheId(input: input, model: model, voice: voice, speed: speed)
                let savedId = await assetStore.save(audioData, id: cacheId)
                if savedId == nil {
                    logWarning("[OpenAITTSService] Cache save failed for \(cacheId), playback uses inline data without asset id")
                }
                logInfo("[OpenAITTSService] TTS success model=\(model.rawValue) bytes=\(audioData.count) duration=\(elapsed) fallbackUsed=\(index > 0)")
                return (audioData, savedId)
            } catch OpenAITTSError.invalidAPIKey {
                throw OpenAITTSError.invalidAPIKey
            } catch {
                let elapsed = String(format: "%.2fs", Date().timeIntervalSince(startedAt))
                let reason = error.localizedDescription
                failures.append("\(model.rawValue): \(reason)")
                logWarning("[OpenAITTSService] TTS failed model=\(model.rawValue) duration=\(elapsed) fallbackNext=\(index + 1 < TTSModel.fallbackChain.count) reason=\(reason)")
            }
        }
        throw OpenAITTSError.allModelsFailed(attempts: failures)
    }

    private func createSpeech(
        input: String,
        model: TTSModel,
        voice: VoiceOption,
        speed: Double
    ) async throws -> Data {
        let apiKey = APIConfig.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiKey.isEmpty else {
            throw OpenAITTSError.invalidAPIKey
        }
        guard let url = URL(string: "\(APIConfig.realtimeAPIURL)?model=\(model.rawValue)") else {
            throw OpenAITTSError.invalidURL
        }

        var request = URLRequest(url: url)
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        let socket = URLSession.shared.webSocketTask(with: request)
        socket.maximumMessageSize = 16 * 1024 * 1024
        socket.resume()
        defer { socket.cancel(with: .normalClosure, reason: nil) }

        try await send(socket, [
            "type": "session.update",
            "session": [
                "type": "realtime",
                "output_modalities": ["audio"],
                "instructions": Self.instructions,
                "audio": [
                    "input": ["turn_detection": NSNull()],
                    "output": [
                        "format": ["type": "audio/pcm", "rate": Int(AudioConfig.outputSampleRate)],
                        "voice": voice.rawValue,
                        // 直接放 Double，JSONSerialization 会把 0.8 编成 0.80000000000000004
                        "speed": NSDecimalNumber(string: String(format: "%.2f", speed))
                    ]
                ]
            ]
        ])
        try await send(socket, [
            "type": "conversation.item.create",
            "item": [
                "type": "message",
                "role": "user",
                "content": [["type": "input_text", "text": input]]
            ]
        ])
        try await send(socket, ["type": "response.create"])

        var audio = Data()
        while true {
            let event = try await receiveEvent(socket)
            switch event["type"] as? String {
            case "response.output_audio.delta":
                if let base64 = event["delta"] as? String, let chunk = Data(base64Encoded: base64) {
                    audio.append(chunk)
                }
            case "response.done":
                let response = event["response"] as? [String: Any]
                let status = response?["status"] as? String ?? "unknown"
                guard status == "completed" else {
                    logWarning("[OpenAITTSService] Response not completed model=\(model.rawValue) raw=\(Self.rawJSON(event))")
                    throw OpenAITTSError.serverError(detail: String(localized: "Response status \(status)", bundle: .module))
                }
                guard !audio.isEmpty else {
                    throw OpenAITTSError.emptyResponse
                }
                return audio
            case "error":
                logWarning("[OpenAITTSService] Server error model=\(model.rawValue) raw=\(Self.rawJSON(event))")
                let error = event["error"] as? [String: Any]
                if (error?["code"] as? String) == "invalid_api_key" {
                    throw OpenAITTSError.invalidAPIKey
                }
                throw OpenAITTSError.serverError(detail: Self.shortReason(error?["message"] as? String))
            default:
                continue
            }
        }
    }

    private func send(_ socket: URLSessionWebSocketTask, _ event: [String: Any]) async throws {
        let data = try JSONSerialization.data(withJSONObject: event)
        try await socket.send(.string(String(decoding: data, as: UTF8.self)))
    }

    /// 等下一条服务端事件；超过 idleTimeout 没有任何事件就关闭连接并抛超时
    private func receiveEvent(_ socket: URLSessionWebSocketTask) async throws -> [String: Any] {
        let message = try await withThrowingTaskGroup(of: URLSessionWebSocketTask.Message.self) { group in
            group.addTask { try await socket.receive() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(Self.idleTimeout * 1_000_000_000))
                // receive() 不响应取消，先关掉连接让它结束，任务组才能退出
                socket.cancel(with: .goingAway, reason: nil)
                throw OpenAITTSError.timeout
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw OpenAITTSError.emptyResponse }
            return first
        }

        let data: Data
        switch message {
        case .string(let text): data = Data(text.utf8)
        case .data(let raw): data = raw
        @unknown default: return [:]
        }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    private static func shortReason(_ message: String?) -> String {
        guard let message, !message.isEmpty else { return String(localized: "Unknown reason", bundle: .module) }
        return message.count > 120 ? String(message.prefix(120)) + "…" : message
    }

    private static func rawJSON(_ event: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: event) else { return "\(event)" }
        return String(decoding: data, as: UTF8.self)
    }
}
