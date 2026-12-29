import Foundation

public enum NonRealtimePipelineError: LocalizedError, Sendable {
    case invalidAPIKey(AIProvider)
    case invalidURL
    case emptyAudio
    case emptyTranscript
    case emptyResponse
    case serverError(provider: String, statusCode: Int, detail: String)
    case nodeFailed(node: String, attempts: [String])

    public var errorDescription: String? {
        switch self {
        case .invalidAPIKey(let provider):
            return String(localized: "Save a valid \(provider.localizedName) API key in Settings", bundle: .module)
        case .invalidURL:
            return String(localized: "The Non-Realtime API address isn’t valid", bundle: .module)
        case .emptyAudio:
            return String(localized: "No usable audio was recorded", bundle: .module)
        case .emptyTranscript:
            return String(localized: "Transcription returned no text", bundle: .module)
        case .emptyResponse:
            return String(localized: "The text model returned nothing", bundle: .module)
        case .serverError(let provider, let statusCode, let detail):
            return String(localized: "\(provider) request failed (HTTP \(statusCode)): \(detail)", bundle: .module)
        case .nodeFailed(let node, let attempts):
            return String(localized: "Every \(node) provider failed: \(attempts.joined(separator: String(localized: "; ", bundle: .module)))", bundle: .module)
        }
    }
}

@MainActor
public final class NonRealtimePipelineService {
    public struct Result: Sendable {
        public let transcript: String
        public let responseText: String
        /// TTS 是可选环节：失败时为 nil，文字照常保存，消息上可再点「朗读」补合成
        public let speechData: Data?
        public let speechAssetId: String?
        /// TTS 失败原因（简短）；成功时为 nil
        public let speechFailure: String?
    }

    public static let shared = NonRealtimePipelineService()

    private let openAITranscriptionEndpoint = "https://api.openai.com/v1/audio/transcriptions"

    private init() {}

    public func process(
        pcm16Audio: Data,
        settings: AppSettings,
        systemPrompt: String,
        history: [ChatMessage] = [],
        spokenText: (String) -> String?
    ) async throws -> Result {
        guard !pcm16Audio.isEmpty else {
            throw NonRealtimePipelineError.emptyAudio
        }

        let transcript = try await transcribeWithFallback(
            pcm16Audio: pcm16Audio,
            models: TranscribeModel.nonRealtimeFallbackChain
        )
        guard !transcript.isEmpty else {
            throw NonRealtimePipelineError.emptyTranscript
        }

        let responseText = try await createTextResponseWithFallback(
            transcript: transcript,
            providers: settings.textFallbackProviderChain,
            settings: settings,
            systemPrompt: systemPrompt,
            history: history
        )
        guard !responseText.isEmpty else {
            throw NonRealtimePipelineError.emptyResponse
        }

        guard let spokenText = spokenText(responseText) else {
            return Result(
                transcript: transcript,
                responseText: responseText,
                speechData: nil,
                speechAssetId: nil,
                speechFailure: nil
            )
        }

        do {
            let speech = try await OpenAITTSService.shared.cachedSpeech(
                input: spokenText,
                voice: settings.selectedVoice,
                speed: settings.speechSpeed
            )
            return Result(
                transcript: transcript,
                responseText: responseText,
                speechData: speech.data,
                speechAssetId: speech.assetId,
                speechFailure: nil
            )
        } catch {
            logWarning("[NonRealtimePipeline] TTS failed, keeping transcript and reply text: \(Self.errorSummary(error))")
            return Result(
                transcript: transcript,
                responseText: responseText,
                speechData: nil,
                speechAssetId: nil,
                speechFailure: Self.errorSummary(error)
            )
        }
    }

    public func createTextResponse(
        input: String,
        settings: AppSettings,
        systemPrompt: String,
        history: [ChatMessage] = []
    ) async throws -> String {
        try await createTextResponseWithFallback(
            transcript: input,
            providers: settings.textFallbackProviderChain,
            settings: settings,
            systemPrompt: systemPrompt,
            history: history
        )
    }

    private func transcribeWithFallback(
        pcm16Audio: Data,
        models: [TranscribeModel]
    ) async throws -> String {
        var failures: [String] = []

        for (index, model) in models.enumerated() {
            let startedAt = Date()
            do {
                logInfo("[NonRealtimePipeline] STT start model=\(model.rawValue) fallbackAttempt=\(index > 0)")
                let transcript = try await transcribe(pcm16Audio: pcm16Audio, model: model)
                guard !transcript.isEmpty else {
                    throw NonRealtimePipelineError.emptyTranscript
                }
                let elapsed = Self.formatDuration(since: startedAt)
                logInfo("[NonRealtimePipeline] STT success model=\(model.rawValue) duration=\(elapsed) fallbackUsed=\(index > 0)")
                return transcript
            } catch {
                let elapsed = Self.formatDuration(since: startedAt)
                let reason = Self.errorSummary(error)
                failures.append("\(model.rawValue): \(reason)")
                logWarning("[NonRealtimePipeline] STT failed model=\(model.rawValue) duration=\(elapsed) fallbackNext=\(index + 1 < models.count) reason=\(reason)")
            }
        }

        throw NonRealtimePipelineError.nodeFailed(node: "STT", attempts: failures)
    }

    private func createTextResponseWithFallback(
        transcript: String,
        providers: [AIProvider],
        settings: AppSettings,
        systemPrompt: String,
        history: [ChatMessage]
    ) async throws -> String {
        var failures: [String] = []

        for (index, provider) in providers.enumerated() {
            let model = settings.textFallbackModel(for: provider)
            let reasoning = settings.textReasoningLevel(for: provider)
            let startedAt = Date()
            do {
                logInfo("[NonRealtimePipeline] Text start provider=\(provider.localizedName) model=\(model.rawValue) reasoning=\(reasoning.rawValue) fallbackAttempt=\(index > 0)")
                let text = try await createTextResponse(
                    transcript: transcript,
                    provider: provider,
                    model: model,
                    reasoning: reasoning,
                    maxTokens: settings.maxTokens,
                    systemPrompt: systemPrompt,
                    history: history
                )
                guard !text.isEmpty else {
                    throw NonRealtimePipelineError.emptyResponse
                }
                let elapsed = Self.formatDuration(since: startedAt)
                logInfo("[NonRealtimePipeline] Text success provider=\(provider.localizedName) model=\(model.rawValue) duration=\(elapsed) fallbackUsed=\(index > 0)")
                return text
            } catch {
                let elapsed = Self.formatDuration(since: startedAt)
                let reason = Self.errorSummary(error)
                failures.append("\(provider.localizedName)/\(model.rawValue): \(reason)")
                logWarning("[NonRealtimePipeline] Text failed provider=\(provider.localizedName) model=\(model.rawValue) duration=\(elapsed) fallbackNext=\(index + 1 < providers.count) reason=\(reason)")
            }
        }

        throw NonRealtimePipelineError.nodeFailed(node: String(localized: "text", bundle: .module), attempts: failures)
    }

    private func transcribe(
        pcm16Audio: Data,
        model: TranscribeModel
    ) async throws -> String {
        let apiKey = APIConfig.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiKey.isEmpty else {
            throw NonRealtimePipelineError.invalidAPIKey(.openAI)
        }
        guard let url = URL(string: openAITranscriptionEndpoint) else {
            throw NonRealtimePipelineError.invalidURL
        }

        let boundary = "Boundary-\(UUID().uuidString)"
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        let wavData = Self.wavData(fromPCM16: pcm16Audio, sampleRate: Int(AudioConfig.sampleRate), channels: 1)
        request.httpBody = Self.multipartBody(
            boundary: boundary,
            fields: [
                "model": model.rawValue,
                "response_format": "json"
            ],
            fileField: "file",
            fileName: "recording.wav",
            mimeType: "audio/wav",
            fileData: wavData
        )

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw NonRealtimePipelineError.emptyTranscript
        }

        guard (200..<300).contains(httpResponse.statusCode) else {
            if httpResponse.statusCode == 401 {
                throw NonRealtimePipelineError.invalidAPIKey(.openAI)
            }
            logWarning("[NonRealtimePipeline] STT HTTP \(httpResponse.statusCode) model=\(model.rawValue) raw=\(String(decoding: data, as: UTF8.self))")
            throw NonRealtimePipelineError.serverError(provider: "OpenAI Transcription", statusCode: httpResponse.statusCode, detail: Self.shortErrorReason(from: data))
        }

        let decoded = try JSONDecoder().decode(TranscriptionResponse.self, from: data)
        return decoded.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func createTextResponse(
        transcript: String,
        provider: AIProvider,
        model: SupportedModel,
        reasoning: TextReasoningLevel,
        maxTokens: Int,
        systemPrompt: String,
        history: [ChatMessage]
    ) async throws -> String {
        let apiKey = APIConfig.apiKey(for: provider).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiKey.isEmpty else {
            throw NonRealtimePipelineError.invalidAPIKey(provider)
        }
        guard let url = URL(string: chatCompletionsURL(for: provider)) else {
            throw NonRealtimePipelineError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let messages = [
            ChatMessage(role: "system", content: systemPrompt)
        ] + history + [
            ChatMessage(role: "user", content: transcript)
        ]
        let usesMaxCompletionTokens = provider == .openAI
        // 推理 token 计入 completion 预算（gpt-5-mini 曾把 150 预算全部烧光，返回 200 + 空 content +
        // finish_reason=length）。「回答长度」只约束正文，这里按档位追加推理预留
        let completionBudget = maxTokens + reasoning.reasoningTokenReserve
        let reasoningEffort: String?
        let thinking: ThinkingConfig?
        switch (provider, reasoning) {
        case (.openAI, .off):
            reasoningEffort = "none"
            thinking = nil
        case (.deepSeek, .off):
            reasoningEffort = nil
            thinking = ThinkingConfig(type: "disabled")
        case (.deepSeek, _):
            reasoningEffort = reasoning.rawValue
            thinking = ThinkingConfig(type: "enabled")
        default:
            reasoningEffort = reasoning.rawValue
            thinking = nil
        }
        request.httpBody = try JSONEncoder().encode(
            ChatCompletionRequest(
                model: model.rawValue,
                messages: messages,
                temperature: usesMaxCompletionTokens ? nil : 0.7,
                maxTokens: usesMaxCompletionTokens ? nil : completionBudget,
                maxCompletionTokens: usesMaxCompletionTokens ? completionBudget : nil,
                // 档位由设置决定，见 `AIProvider.textReasoningLevels`；deepseek-flash 思考模式下忽略 temperature
                reasoningEffort: reasoningEffort,
                thinking: thinking
            )
        )

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw NonRealtimePipelineError.emptyResponse
        }

        guard (200..<300).contains(httpResponse.statusCode) else {
            if httpResponse.statusCode == 401 {
                throw NonRealtimePipelineError.invalidAPIKey(provider)
            }
            logWarning("[NonRealtimePipeline] Text HTTP \(httpResponse.statusCode) provider=\(provider.localizedName) model=\(model.rawValue) raw=\(String(decoding: data, as: UTF8.self))")
            throw NonRealtimePipelineError.serverError(provider: provider.localizedName, statusCode: httpResponse.statusCode, detail: Self.shortErrorReason(from: data))
        }

        let decoded = try JSONDecoder().decode(ChatCompletionResponse.self, from: data)
        let choice = decoded.choices.first
        let content = (choice?.message.content ?? "")
            .replacingOccurrences(of: "```", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if content.isEmpty {
            logWarning("[NonRealtimePipeline] Text empty content provider=\(provider.localizedName) model=\(model.rawValue) finishReason=\(choice?.finishReason ?? "nil") contentWasNil=\(choice?.message.content == nil)")
        }
        return content
    }

    private func chatCompletionsURL(for provider: AIProvider) -> String {
        switch provider {
        case .deepSeek:
            return "https://api.deepseek.com/chat/completions"
        case .openAI:
            return "https://api.openai.com/v1/chat/completions"
        }
    }

    private static func formatDuration(since start: Date) -> String {
        String(format: "%.2fs", Date().timeIntervalSince(start))
    }

    /// 从服务端错误 JSON 里取 error.message 作为简短原因，原文另写日志（横幅不再显示整段 JSON）
    private static func shortErrorReason(from data: Data) -> String {
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let message = ((object?["error"] as? [String: Any])?["message"] as? String)
            ?? String(decoding: data, as: UTF8.self)
        let trimmed = message.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return String(localized: "Unknown reason", bundle: .module) }
        return trimmed.count > 120 ? String(trimmed.prefix(120)) + "…" : trimmed
    }

    private static func errorSummary(_ error: Error) -> String {
        let description = error.localizedDescription
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return description.isEmpty ? String(describing: error) : description
    }

    private static func multipartBody(
        boundary: String,
        fields: [String: String],
        fileField: String,
        fileName: String,
        mimeType: String,
        fileData: Data
    ) -> Data {
        var body = Data()
        for (name, value) in fields {
            body.appendString("--\(boundary)\r\n")
            body.appendString("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
            body.appendString("\(value)\r\n")
        }
        body.appendString("--\(boundary)\r\n")
        body.appendString("Content-Disposition: form-data; name=\"\(fileField)\"; filename=\"\(fileName)\"\r\n")
        body.appendString("Content-Type: \(mimeType)\r\n\r\n")
        body.append(fileData)
        body.appendString("\r\n--\(boundary)--\r\n")
        return body
    }

    private static func wavData(fromPCM16 pcmData: Data, sampleRate: Int, channels: Int) -> Data {
        var data = Data()
        let byteRate = sampleRate * channels * 2
        let blockAlign = channels * 2
        let fileSize = UInt32(36 + pcmData.count)

        data.appendString("RIFF")
        data.appendLittleEndian(fileSize)
        data.appendString("WAVE")
        data.appendString("fmt ")
        data.appendLittleEndian(UInt32(16))
        data.appendLittleEndian(UInt16(1))
        data.appendLittleEndian(UInt16(channels))
        data.appendLittleEndian(UInt32(sampleRate))
        data.appendLittleEndian(UInt32(byteRate))
        data.appendLittleEndian(UInt16(blockAlign))
        data.appendLittleEndian(UInt16(16))
        data.appendString("data")
        data.appendLittleEndian(UInt32(pcmData.count))
        data.append(pcmData)
        return data
    }
}

public struct ChatMessage: Encodable, Sendable {
    let role: String
    let content: String

    public init(role: String, content: String) {
        self.role = role
        self.content = content
    }
}

private struct TranscriptionResponse: Decodable {
    let text: String
}

private struct ChatCompletionRequest: Encodable {
    let model: String
    let messages: [ChatMessage]
    let temperature: Double?
    let maxTokens: Int?
    let maxCompletionTokens: Int?
    let reasoningEffort: String?
    let thinking: ThinkingConfig?

    enum CodingKeys: String, CodingKey {
        case model
        case messages
        case temperature
        case maxTokens = "max_tokens"
        case maxCompletionTokens = "max_completion_tokens"
        case reasoningEffort = "reasoning_effort"
        case thinking
    }
}

private struct ThinkingConfig: Encodable {
    let type: String
}

private struct ChatCompletionResponse: Decodable {
    struct Choice: Decodable {
        struct Message: Decodable {
            let content: String?
        }

        let message: Message
        let finishReason: String?

        enum CodingKeys: String, CodingKey {
            case message
            case finishReason = "finish_reason"
        }
    }

    let choices: [Choice]
}

private extension Data {
    mutating func appendString(_ string: String) {
        append(Data(string.utf8))
    }

    mutating func appendLittleEndian<T: FixedWidthInteger>(_ value: T) {
        var littleEndian = value.littleEndian
        Swift.withUnsafeBytes(of: &littleEndian) { append(contentsOf: $0) }
    }
}

