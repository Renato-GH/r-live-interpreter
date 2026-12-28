import Foundation
import SwiftUI
import Combine
import SwiftData
import AVFoundation

@MainActor
public final class ShadowingViewModel: BaseRealtimeViewModel {
    // MARK: - Published Properties
    @Published public var messages: [Message] = []
    @Published public private(set) var messageSnapshots: [MessageBubbleSnapshot] = []
    @Published public var currentSession: PracticeSession? {
        didSet {
            activeRecordLease.update(currentSession)
            syncRecordedConnectionMode(currentSession?.connectionMode)
        }
    }
    @Published public var pronunciationScore: Double?
    /// 当前示例句（示例卡片显示 / 「听示例」播放的那条）；评估反馈不是示例句，不能拿「最后一条 AI 消息」代替
    @Published public private(set) var promptSnapshot: MessageBubbleSnapshot?

    // MARK: - Private State
    private let existingSessionId: UUID?
    private var pendingUserAudioData: Data?
    private var isSessionActive = false

    public var isConnected: Bool {
        connectionState == .connected && isSessionActive
    }
    private var latestPrompt: String?
    private var latestPromptTranslation: String?

    // MARK: - Initialization
    public init(
        realtimeClient: OpenAIRealtimeClient? = nil,
        audioRecorder: any AudioRecording,
        audioPlayer: any AudioPlaying,
        modelContext: ModelContext,
        settings: AppSettings,
        existingSession: PracticeSession? = nil
    ) {
        self.existingSessionId = existingSession?.id
        super.init(
            realtimeClient: realtimeClient,
            audioRecorder: audioRecorder,
            audioPlayer: audioPlayer,
            modelContext: modelContext,
            settings: settings
        )

        currentSession = existingSession
        // 本类 init 内赋值不触发 didSet，手动登记
        activeRecordLease.update(existingSession)
        syncRecordedConnectionMode(existingSession?.connectionMode)
        if let existingSession {
            messages = existingSession.messages?.sorted { $0.timestamp < $1.timestamp } ?? []
            messageSnapshots = messages.map(MessageBubbleSnapshot.init)
            pronunciationScore = existingSession.score
            restorePrompt(from: messages)
        }
    }

    /// 「继续上次」：从已有消息里找回最后一句示例句，示例卡片和评估都接着用它。
    /// 示例句之前没有用户消息（会话第一条，或前一条也是 AI）；评估反馈总是紧跟在用户跟读之后
    private func restorePrompt(from messages: [Message]) {
        guard let index = messages.indices.last(where: { index in
            !messages[index].isUser && (index == 0 || !messages[index - 1].isUser)
        }) else { return }
        let prompt = messages[index]
        latestPrompt = prompt.originalText
        latestPromptTranslation = prompt.translatedText
        promptSnapshot = MessageBubbleSnapshot(message: prompt)
    }

    // MARK: - Connection
    public func connect() async {
        // cleanup / 意外断线后连接已断但 isSessionActive 仍为 true，此时允许重新开始
        // （非实时线路会手动置 connectionState = .connected，因此用 isConnected 判断）
        guard !isConnected else { return }
        isSessionActive = false
        discardEmptyCurrentSessionIfNeeded(reason: "start session")

        if settings.appRoute == .nonRealtime {
            await startNonRealtimeSession()
            return
        }

        do {
            // 连接前清除上一场会话残留的错误横幅
            dismissError()
            realtimeClient.setConnectionMode(settings.connectionMode)
            try await realtimeClient.connect(
                model: settings.realtimeModel,
                sourceLanguage: settings.sourceLanguage,
                targetLanguage: settings.targetLanguage,
                mode: .shadowing,
                voice: settings.selectedVoice.rawValue,
                speed: settings.speechSpeed,
                transcribeModel: .realtimeInput,
                noiseReductionType: settings.noiseReductionAPIValue,
                turnDetectionType: settings.effectiveTurnDetectionAPIValue,
                turnDetectionThreshold: settings.turnDetectionThreshold,
                prefixPaddingMs: settings.prefixPaddingMs,
                silenceDurationMs: settings.silenceDurationMs
            )
            try await audioPlayer.preparePlayback()
            // preparePlayback 期间被 disconnect（离页 / 结束）：不再开始会话
            guard realtimeClient.connectionState == .connected else { throw CancellationError() }

            if currentSession == nil {
                messages = []
                messageSnapshots = []
                pronunciationScore = nil
                latestPrompt = nil
                latestPromptTranslation = nil
                promptSnapshot = nil
                let session = PracticeSession(
                    type: .shadowing,
                    scenario: nil,
                    sourceLanguage: settings.sourceLanguage.rawValue,
                    targetLanguage: settings.targetLanguage.rawValue,
                    qualityMode: settings.qualityMode.rawValue,
                    connectionMode: realtimeClient.currentMode.rawValue
                )
                currentSession = session
            } else {
                reopenCurrentSessionIfEnded()
                markContinuedSessionAsWebRTCIfNeeded()
            }

            isAutoPlayEnabled = settings.autoPlayEnabled
            isSessionActive = true
            ensureAudioInterruptionObserver()
            vadState = .idle
        } catch {
            // connect 成功但 preparePlayback 等后续步骤失败：连接已建立而
            // isSessionActive 未置位，endSession 守卫会早退，必须在此断开
            await cleanupOrphanConnectionIfNeeded()
            reportSessionStartFailure(error)
        }
    }

    // MARK: - Session Lifecycle
    public func endSession() async {
        guard isSessionActive else { return }
        await resetActivePlaybackState()

        var didEndRecord = false
        if let session = currentSession {
            if hasMessages(session) {
                session.endTime = Date()
                saveModelContext("end session")
                didEndRecord = true
            } else {
                discardEmptyCurrentSessionIfNeeded(reason: "end session")
            }
        }

        await disconnect()
        removeAudioInterruptionObserver()
        await releaseAudioSession()
        isSessionActive = false
        currentSession = nil
        messages = []
        messageSnapshots = []
        pronunciationScore = nil
        latestPrompt = nil
        latestPromptTranslation = nil
        promptSnapshot = nil
        pendingUserAudioData = nil
        vadState = .idle
        // 记录已释放（currentSession = nil），练习页此时刷新才能把它当成可继续的会话
        if didEndRecord {
            NotificationCenter.default.post(name: .practiceSessionDidEnd, object: nil)
        }
    }

    /// 连接中（已连上但会话尚未开始）不重连，避免与进行中的 startSession 重入
    public override func handleConnectionSettingsChange() async {
        guard isConnected else { return }
        await super.handleConnectionSettingsChange()
    }

    public override func restartSession() async {
        await endSession()
        try? await Task.sleep(nanoseconds: 200_000_000)
        await connect()
    }

    // MARK: - Generate Prompt
    public func generatePrompt() async {
        guard connectionState == .connected else {
            setError(.connectionFailed(String(localized: "Not connected", bundle: .module)))
            return
        }

        if settings.appRoute == .nonRealtime {
            await generateNonRealtimePrompt()
            return
        }

        do {
            pronunciationScore = nil
            try await realtimeClient.sendTextAndRespond("TASK:GENERATE_PROMPT")
        } catch {
            setError(.unknown(String(localized: "Couldn’t create an example: \(error.localizedDescription)", bundle: .module)))
            vadState = .error(appError?.message ?? String(localized: "Couldn’t create an example", bundle: .module))
        }
    }

    // MARK: - Override Recording for Shadowing
    public override var nonRealtimeSystemPrompt: String {
        guard Locale.interfaceIsChinese else { return englishNonRealtimeSystemPrompt }
        guard let latestPrompt, !latestPrompt.isEmpty else {
            return """
            你是发音跟读评估助手。
            根据用户转写文本，直接给出一句简短反馈，并给出 0-100 分。
            输出格式必须是：
            HEARD: 用户说的内容
            FEEDBACK: 简短反馈
            SCORE: 分数
            """
        }

        return """
        你是发音跟读评估助手。
        示例句：\(latestPrompt)
        根据用户转写文本判断跟读接近度，并用 \(settings.targetLanguage.localizedName) 给出简短反馈。
        输出格式必须是：
        HEARD: 用户说的内容
        FEEDBACK: 简短反馈
        SCORE: 0-100 的数字
        """
    }

    private var englishNonRealtimeSystemPrompt: String {
        guard let latestPrompt, !latestPrompt.isEmpty else {
            return """
            You assess pronunciation in shadowing practice.
            Based on the transcript of the user's speech, give one short sentence of feedback and a score from 0 to 100.
            The output format must be:
            HEARD: what the user said
            FEEDBACK: short feedback
            SCORE: score
            """
        }

        return """
        You assess pronunciation in shadowing practice.
        Example sentence: \(latestPrompt)
        Based on the transcript of the user's speech, judge how close it is to the example, and give short feedback in \(settings.targetLanguage.localizedName).
        The output format must be:
        HEARD: what the user said
        FEEDBACK: short feedback
        SCORE: a number from 0 to 100
        """
    }

    public override func handleNonRealtimeExchange(
        transcript: String,
        responseText: String,
        userAudioAssetId: String?,
        assistantAudioAssetId: String?,
        assistantAudioData: Data?
    ) async {
        let output = decodeShadowingOutput(from: responseText)
        let target = settings.targetLanguage.rawValue
        let userLanguage = Language.detectedCode(in: transcript, fallback: target)

        if case .feedback(let payload) = output {
            let clampedScore = min(max(payload.score, 0), 100)
            pronunciationScore = clampedScore
            currentSession?.score = clampedScore
            currentSession?.feedback = payload.feedback

            let userMessage = Message(
                role: .user,
                originalText: payload.heard.isEmpty ? transcript : payload.heard,
                translatedText: nil,
                audioAssetId: userAudioAssetId,
                timestamp: Date(),
                sourceLanguage: userLanguage,
                targetLanguage: target
            )
            userMessage.practiceSession = persistedCurrentSession()
            messages.append(userMessage)
            messageSnapshots.append(MessageBubbleSnapshot(message: userMessage))

            let assistantMessage = Message(
                role: .assistant,
                originalText: payload.feedback,
                translatedText: String(localized: "Score: \(Int(clampedScore))", bundle: .module),
                audioData: nil,
                audioAssetId: assistantAudioAssetId,
                timestamp: Date(),
                // 反馈语言按实际输出文本检测（target 只作兜底）
                sourceLanguage: Language.detectedCode(in: payload.feedback, fallback: target),
                targetLanguage: target
            )
            assistantMessage.practiceSession = persistedCurrentSession()
            messages.append(assistantMessage)
            let assistantSnapshot = MessageBubbleSnapshot(
                id: assistantMessage.id,
                isUser: assistantMessage.isUser,
                originalText: assistantMessage.originalText,
                translatedText: assistantMessage.translatedText,
                audioData: assistantAudioData,
                audioAssetId: assistantMessage.audioAssetId,
                languageFlag: assistantMessage.languageFlag,
                timestamp: assistantMessage.timestamp
            )
            messageSnapshots.append(assistantSnapshot)
        } else {
            let userMessage = Message(
                role: .user,
                originalText: transcript,
                translatedText: nil,
                audioAssetId: userAudioAssetId,
                timestamp: Date(),
                sourceLanguage: userLanguage,
                targetLanguage: target
            )
            userMessage.practiceSession = persistedCurrentSession()
            messages.append(userMessage)
            messageSnapshots.append(MessageBubbleSnapshot(message: userMessage))

            let assistantMessage = Message(
                role: .assistant,
                originalText: responseText,
                translatedText: nil,
                audioData: nil,
                audioAssetId: assistantAudioAssetId,
                timestamp: Date(),
                // 原始输出按实际文本检测（target 只作兜底）
                sourceLanguage: Language.detectedCode(in: responseText, fallback: target),
                targetLanguage: target
            )
            assistantMessage.practiceSession = persistedCurrentSession()
            messages.append(assistantMessage)
            let assistantSnapshot = MessageBubbleSnapshot(
                id: assistantMessage.id,
                isUser: assistantMessage.isUser,
                originalText: assistantMessage.originalText,
                translatedText: assistantMessage.translatedText,
                audioData: assistantAudioData,
                audioAssetId: assistantMessage.audioAssetId,
                languageFlag: assistantMessage.languageFlag,
                timestamp: assistantMessage.timestamp
            )
            messageSnapshots.append(assistantSnapshot)
        }

        saveModelContext("save messages")

        if isAutoPlayEnabled, let assistantSnapshot = messageSnapshots.last, !assistantSnapshot.isUser, assistantSnapshot.hasAudio {
            await playMessageSnapshot(assistantSnapshot, logScope: "ShadowingViewModel")
        } else {
            restoreReadyStateAfterResponse()
        }
    }

    public override func startRecordingManual() async {
        guard let latestPrompt, !latestPrompt.isEmpty else {
            setError(.unknown(String(localized: "Create an example sentence first", bundle: .module)))
            return
        }
        // 调用父类实现
        await super.startRecordingManual()
    }

    public override func stopRecordingManual() async {
        guard let latestPrompt, !latestPrompt.isEmpty else { return }

        logInfo("[ShadowingViewModel] Stopping manual recording with evaluation...")
        let recorder = audioRecorder
        await recorder.stopRecording()
        await drainPendingAudioUploads()
        realtimeClient.setLocalAudioEnabled(false)
        setIsRecording(false)
        setInputAudioCaptureEnabled(false)

        // 在 handleResponseStart 清空缓冲区之前，先捕获用户的跟读音频
        pendingUserAudioData = getCurrentInputAudioBuffer()
        clearInputAudioBuffer()

        vadState = .processing

        do {
            try await realtimeClient.commitAudioBuffer()
            let text = "TASK:EVALUATE_SHADOW\nPROMPT:\(latestPrompt)"
            try await realtimeClient.sendTextAndRespond(text)
        } catch {
            setError(.unknown(String(localized: "Couldn’t score your speech: \(error.localizedDescription)", bundle: .module)))
            vadState = .error(appError?.message ?? String(localized: "Couldn’t score your speech", bundle: .module))
        }
    }

    // MARK: - Override Response Handling
    private struct PromptPayload: Decodable {
        let prompt: String
        let translation: String
    }

    private struct FeedbackPayload: Decodable {
        let heard: String
        let feedback: String
        let score: Double
    }

    private enum ShadowingOutput {
        case prompt(PromptPayload)
        case feedback(FeedbackPayload)
    }

    public override func handleReceivedAudio(_ audioData: Data) async {
        appendToAudioBuffer(audioData)
    }

    public override func handleResponseStart() async {
        vadState = .processing
        setCurrentAudioBuffer(Data())
        setCurrentOutputText("")
    }

    public override func handleResponseDone() async {
        let outputText = getCurrentOutputText().trimmingCharacters(in: .whitespacesAndNewlines)
        let audioData = getCurrentAudioBuffer()
        let assetId: String? = audioData.isEmpty ? nil : await audioAssetStore.save(audioData)

        let output = decodeShadowingOutput(from: outputText)

        let source = settings.sourceLanguage.rawValue
        let target = settings.targetLanguage.rawValue

        switch output {
        case .prompt(let payload):
            latestPrompt = payload.prompt
            latestPromptTranslation = payload.translation

            let assistantMessage = Message(
                role: .assistant,
                originalText: payload.prompt,
                translatedText: payload.translation.isEmpty ? nil : payload.translation,
                audioData: nil,
                audioAssetId: assetId,
                timestamp: Date(),
                sourceLanguage: target,
                targetLanguage: source
            )
            assistantMessage.practiceSession = persistedCurrentSession()
            messages.append(assistantMessage)
            let assistantSnapshot = MessageBubbleSnapshot(
                id: assistantMessage.id,
                isUser: assistantMessage.isUser,
                originalText: assistantMessage.originalText,
                translatedText: assistantMessage.translatedText,
                audioData: audioData.isEmpty ? nil : audioData,
                audioAssetId: assistantMessage.audioAssetId,
                languageFlag: assistantMessage.languageFlag,
                timestamp: assistantMessage.timestamp
            )
            messageSnapshots.append(assistantSnapshot)
            promptSnapshot = assistantSnapshot

            // 立即保存到数据库
            saveModelContext("save messages")

            if isAutoPlayEnabled, assistantSnapshot.hasAudio {
                await playMessageSnapshot(assistantSnapshot, logScope: "ShadowingViewModel")
            } else {
                restoreReadyStateAfterResponse()
            }

        case .feedback(let payload):
            // 确保评分在 0-100 范围内
            let clampedScore = min(max(payload.score, 0), 100)
            pronunciationScore = clampedScore
            if let session = currentSession {
                session.score = clampedScore
                // 重评时 feedback 与 score 必须同批更新，否则历史里是旧评语 + 新分数
                session.feedback = payload.feedback
            }

            // 保存用户跟读音频
            let userAudioData = pendingUserAudioData ?? Data()
            let userAssetId: String? = userAudioData.isEmpty ? nil : await audioAssetStore.save(userAudioData)
            pendingUserAudioData = nil

            let userMessage = Message(
                role: .user,
                originalText: payload.heard.isEmpty ? String(localized: "(Not recognized)", bundle: .module) : payload.heard,
                translatedText: nil,
                audioAssetId: userAssetId,
                timestamp: Date(),
                sourceLanguage: resolvedCurrentInputLanguage(fallback: target, text: payload.heard),
                targetLanguage: target
            )
            clearCurrentInputLanguage()
            userMessage.practiceSession = persistedCurrentSession()
            messages.append(userMessage)
            messageSnapshots.append(MessageBubbleSnapshot(message: userMessage))

            let assistantMessage = Message(
                role: .assistant,
                originalText: payload.feedback.isEmpty ? String(localized: "(No feedback)", bundle: .module) : payload.feedback,
                translatedText: String(localized: "Score: \(Int(clampedScore))", bundle: .module),
                audioData: nil,
                audioAssetId: assetId,
                timestamp: Date(),
                // 反馈语言按实际输出文本检测（target 只作兜底）
                sourceLanguage: Language.detectedCode(in: payload.feedback, fallback: target),
                targetLanguage: target
            )
            assistantMessage.practiceSession = persistedCurrentSession()
            messages.append(assistantMessage)
            let assistantSnapshot = MessageBubbleSnapshot(
                id: assistantMessage.id,
                isUser: assistantMessage.isUser,
                originalText: assistantMessage.originalText,
                translatedText: assistantMessage.translatedText,
                audioData: audioData.isEmpty ? nil : audioData,
                audioAssetId: assistantMessage.audioAssetId,
                languageFlag: assistantMessage.languageFlag,
                timestamp: assistantMessage.timestamp
            )
            messageSnapshots.append(assistantSnapshot)

            // 立即保存到数据库
            saveModelContext("save messages")

            if isAutoPlayEnabled, assistantSnapshot.hasAudio {
                await playMessageSnapshot(assistantSnapshot, logScope: "ShadowingViewModel")
            } else {
                restoreReadyStateAfterResponse()
            }

        case .none:
            let assistantMessage = Message(
                role: .assistant,
                originalText: outputText.isEmpty ? String(localized: "(No readable text received)", bundle: .module) : outputText,
                translatedText: nil,
                audioData: nil,
                audioAssetId: assetId,
                timestamp: Date(),
                // 解析失败时的原始输出语言不定，按实际文本检测（target 只作兜底）
                sourceLanguage: Language.detectedCode(in: outputText, fallback: target),
                targetLanguage: source
            )
            assistantMessage.practiceSession = persistedCurrentSession()
            messages.append(assistantMessage)
            let assistantSnapshot = MessageBubbleSnapshot(
                id: assistantMessage.id,
                isUser: assistantMessage.isUser,
                originalText: assistantMessage.originalText,
                translatedText: assistantMessage.translatedText,
                audioData: audioData.isEmpty ? nil : audioData,
                audioAssetId: assistantMessage.audioAssetId,
                languageFlag: assistantMessage.languageFlag,
                timestamp: assistantMessage.timestamp
            )
            messageSnapshots.append(assistantSnapshot)

            // 立即保存到数据库
            saveModelContext("save messages")

            if isAutoPlayEnabled, assistantSnapshot.hasAudio {
                await playMessageSnapshot(assistantSnapshot, logScope: "ShadowingViewModel")
            } else {
                restoreReadyStateAfterResponse()
            }
        }

        setCurrentAudioBuffer(Data())
        setCurrentOutputText("")
    }

    private func startNonRealtimeSession() async {
        dismissError()
        discardEmptyCurrentSessionIfNeeded(reason: "start non-realtime")
        if currentSession == nil {
            messages = []
            messageSnapshots = []
            pronunciationScore = nil
            latestPrompt = nil
            latestPromptTranslation = nil
            promptSnapshot = nil
            pendingUserAudioData = nil
            let session = PracticeSession(
                type: .shadowing,
                scenario: nil,
                sourceLanguage: settings.sourceLanguage.rawValue,
                targetLanguage: settings.targetLanguage.rawValue,
                qualityMode: settings.qualityMode.rawValue,
                connectionMode: ConnectionMode.nonRealtimeRecordValue
            )
            currentSession = session
        } else {
            reopenCurrentSessionIfEnded()
        }
        try? await audioPlayer.preparePlayback()
        isAutoPlayEnabled = settings.autoPlayEnabled
        isSessionActive = true
        connectionState = .connected
        vadState = .idle
    }

    private func generateNonRealtimePrompt() async {
        do {
            pronunciationScore = nil
            let prompt = Locale.interfaceIsChinese ? """
            你是跟读练习出题助手。生成一句适合 \(settings.targetLanguage.localizedName) 跟读的短句，并给出 \(settings.sourceLanguage.localizedName) 翻译。
            输出格式必须是：
            PROMPT: 短句
            TRANSLATION: 翻译
            """ : """
            You write sentences for shadowing practice. Create one short sentence in \(settings.targetLanguage.localizedName) that suits shadowing, and give its \(settings.sourceLanguage.localizedName) translation.
            The output format must be:
            PROMPT: the sentence
            TRANSLATION: the translation
            """
            let text = try await NonRealtimePipelineService.shared.createTextResponse(
                input: Locale.interfaceIsChinese ? "生成下一句跟读示例" : "Create the next sentence to shadow",
                settings: settings,
                systemPrompt: prompt
            )
            if let payload = decodeShadowingOutput(from: text),
               case .prompt(let promptPayload) = payload {
                latestPrompt = promptPayload.prompt
                latestPromptTranslation = promptPayload.translation
                let speech = await synthesizeOptionalSpeech(promptPayload.prompt)
                let assistantMessage = Message(
                    role: .assistant,
                    originalText: promptPayload.prompt,
                    translatedText: promptPayload.translation,
                    audioData: nil,
                    audioAssetId: speech?.assetId,
                    timestamp: Date(),
                    sourceLanguage: settings.targetLanguage.rawValue,
                    targetLanguage: settings.sourceLanguage.rawValue
                )
                assistantMessage.practiceSession = persistedCurrentSession()
                messages.append(assistantMessage)
                let assistantSnapshot = MessageBubbleSnapshot(
                    id: assistantMessage.id,
                    isUser: assistantMessage.isUser,
                    originalText: assistantMessage.originalText,
                    translatedText: assistantMessage.translatedText,
                    audioData: speech?.data,
                    audioAssetId: assistantMessage.audioAssetId,
                    languageFlag: assistantMessage.languageFlag,
                    timestamp: assistantMessage.timestamp
                )
                messageSnapshots.append(assistantSnapshot)
                promptSnapshot = assistantSnapshot
                saveModelContext("save messages")
                if isAutoPlayEnabled, assistantSnapshot.hasAudio {
                    await playMessageSnapshot(assistantSnapshot, logScope: "ShadowingViewModel")
                }
            } else {
                let fallback = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !fallback.isEmpty else {
                    setError(.unknown(String(localized: "Couldn’t create an example: the text model’s reply couldn’t be read", bundle: .module)))
                    vadState = .error(appError?.message ?? String(localized: "Couldn’t create an example", bundle: .module))
                    return
                }
                latestPrompt = fallback
                latestPromptTranslation = nil
                promptSnapshot = nil
                let speech = await synthesizeOptionalSpeech(fallback)
                let assistantMessage = Message(
                    role: .assistant,
                    originalText: fallback,
                    translatedText: nil,
                    audioData: nil,
                    audioAssetId: speech?.assetId,
                    timestamp: Date(),
                    sourceLanguage: settings.targetLanguage.rawValue,
                    targetLanguage: settings.sourceLanguage.rawValue
                )
                assistantMessage.practiceSession = persistedCurrentSession()
                messages.append(assistantMessage)
                let assistantSnapshot = MessageBubbleSnapshot(
                    id: assistantMessage.id,
                    isUser: assistantMessage.isUser,
                    originalText: assistantMessage.originalText,
                    translatedText: assistantMessage.translatedText,
                    audioData: speech?.data,
                    audioAssetId: assistantMessage.audioAssetId,
                    languageFlag: assistantMessage.languageFlag,
                    timestamp: assistantMessage.timestamp
                )
                messageSnapshots.append(assistantSnapshot)
                promptSnapshot = assistantSnapshot
                saveModelContext("save messages")
                if isAutoPlayEnabled, assistantSnapshot.hasAudio {
                    await playMessageSnapshot(assistantSnapshot, logScope: "ShadowingViewModel")
                }
            }
        } catch {
            setError(.unknown(String(localized: "Couldn’t create an example: \(error.localizedDescription)", bundle: .module)))
            vadState = .error(appError?.message ?? String(localized: "Couldn’t create an example", bundle: .module))
        }
    }

    // MARK: - Decoding
    private func decodeShadowingOutput(from outputText: String) -> ShadowingOutput? {
        let cleaned = normalizeOutputText(outputText)

        if let prompt = decodeJSON(PromptPayload.self, cleaned) {
            return .prompt(prompt)
        }
        if let feedback = decodeJSON(FeedbackPayload.self, cleaned) {
            return .feedback(feedback)
        }

        if let jsonSubstring = extractJSONObjectSubstring(from: cleaned) {
            if let prompt = decodeJSON(PromptPayload.self, jsonSubstring) {
                return .prompt(prompt)
            }
            if let feedback = decodeJSON(FeedbackPayload.self, jsonSubstring) {
                return .feedback(feedback)
            }
        }

        if let prompt = decodePromptLabeledText(cleaned) {
            return .prompt(prompt)
        }
        if let feedback = decodeFeedbackLabeledText(cleaned) {
            return .feedback(feedback)
        }

        return nil
    }

    private func normalizeOutputText(_ text: String) -> String {
        text
            .replacingOccurrences(of: "```json", with: "")
            .replacingOccurrences(of: "```", with: "")
            .replacingOccurrences(of: "\u{201C}", with: "\"")
            .replacingOccurrences(of: "\u{201D}", with: "\"")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func extractJSONObjectSubstring(from text: String) -> String? {
        guard let start = text.firstIndex(of: "{"),
              let end = text.lastIndex(of: "}") else { return nil }
        guard start < end else { return nil }
        return String(text[start...end])
    }

    private func decodeJSON<T: Decodable>(_ type: T.Type, _ text: String) -> T? {
        guard let data = text.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func decodePromptLabeledText(_ text: String) -> PromptPayload? {
        let lines = text
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

        var prompt: String?
        var translation: String?

        for line in lines {
            if line.uppercased().hasPrefix("PROMPT:") {
                prompt = String(line.dropFirst("PROMPT:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            } else if line.uppercased().hasPrefix("TRANSLATION:") {
                translation = String(line.dropFirst("TRANSLATION:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        if let prompt, let translation {
            return PromptPayload(prompt: prompt, translation: translation)
        }

        return nil
    }

    private func decodeFeedbackLabeledText(_ text: String) -> FeedbackPayload? {
        let lines = text
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

        var heard: String?
        var feedback: String?
        var score: Double?

        for line in lines {
            if line.uppercased().hasPrefix("HEARD:") {
                heard = String(line.dropFirst("HEARD:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            } else if line.uppercased().hasPrefix("FEEDBACK:") {
                feedback = String(line.dropFirst("FEEDBACK:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            } else if line.uppercased().hasPrefix("SCORE:") {
                let s = String(line.dropFirst("SCORE:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                score = Double(s)
            }
        }

        if let heard, let feedback, let score {
            return FeedbackPayload(heard: heard, feedback: feedback, score: score)
        }

        return nil
    }

    // MARK: - Settings
    public override func applySettings() async {
        isAutoPlayEnabled = settings.autoPlayEnabled

        if let session = currentSession, existingSessionId == nil {
            session.sourceLanguage = settings.sourceLanguage.rawValue
            session.targetLanguage = settings.targetLanguage.rawValue
            session.qualityMode = settings.qualityMode.rawValue
        }

        guard connectionState == .connected else { return }
        // 不再因开麦跳过：session.update 会话中可随时下发，跳过会让界面语言与服务端不一致

        do {
            try await realtimeClient.updateSession(
                model: settings.realtimeModel,
                sourceLanguage: settings.sourceLanguage,
                targetLanguage: settings.targetLanguage,
                mode: .shadowing
            )
        } catch {
            setError(.unknown(String(localized: "Couldn’t update the session: \(error.localizedDescription)", bundle: .module)))
        }
    }

    // MARK: - Message Playback
    public func playMessage(_ message: Message) async {
        await playMessageSnapshot(MessageBubbleSnapshot(message: message), logScope: "ShadowingViewModel")
    }

    public func playSnapshot(_ snapshot: MessageBubbleSnapshot) async {
        await playMessageSnapshot(snapshot, logScope: "ShadowingViewModel")
    }

    // MARK: - Cleanup Override
    public override func cleanup() async {
        if let session = currentSession {
            if !hasMessages(session) {
                discardEmptyCurrentSessionIfNeeded(reason: "cleanup")
            } else if session.endTime == nil {
                // 开着麦离页也要写结束时间（离页挂起只在后台且已连接时发生，不经过 cleanup；
                // 之后再连接由 reopenCurrentSessionIfEnded 重新打开）
                session.endTime = Date()
                saveModelContext("cleanup end time")
                NotificationCenter.default.post(name: .practiceSessionDidEnd, object: nil)
            }
        }
        pendingUserAudioData = nil
        audioPlayer.onStateChanged = nil
        audioPlayer.onProgressChanged = nil
        await super.cleanup()
        isSessionActive = false
    }

    @discardableResult
    private func discardEmptyCurrentSessionIfNeeded(reason: String) -> Bool {
        guard let session = currentSession, !hasMessages(session) else {
            return false
        }

        if session.modelContext != nil {
            modelContext.delete(session)
            saveModelContext("discard empty session")
            logInfo("[ShadowingViewModel] Deleted empty practice session during \(reason)")
        }
        currentSession = nil
        // 只有示例句的会话连同示例一起删了：不能再留着已删除的 Message 引用
        if !messages.isEmpty {
            messages = []
            messageSnapshots = []
            latestPrompt = nil
            latestPromptTranslation = nil
            promptSnapshot = nil
        }
        return true
    }

    /// 练习记录推迟到第一条消息落库时才插入，只连接不说话不会留下空记录，
    /// 历史页清理空记录也就碰不到进行中的会话
    private func persistedCurrentSession() -> PracticeSession? {
        guard let session = currentSession else { return nil }
        if session.modelContext == nil {
            modelContext.insert(session)
        }
        return session
    }

    /// 在 WebSocket / 非实时录的会话上用 WebRTC 继续：新的 AI 回复只走 remote track、没有缓存音频，
    /// 记录改记为 WebRTC，会话页和历史详情都按「无法朗读」处理，不会对 Realtime 已生成的内容补合成 TTS。
    /// 反过来（WebRTC 录的会话用 WS 继续）不改：旧消息仍是 WebRTC 录的，新消息有缓存音频照常可播
    private func markContinuedSessionAsWebRTCIfNeeded() {
        guard let session = currentSession,
              realtimeClient.currentMode == .webRTC,
              session.connectionMode != ConnectionMode.webRTC.rawValue else { return }
        session.connectionMode = ConnectionMode.webRTC.rawValue
        syncRecordedConnectionMode(session.connectionMode)
        if session.modelContext != nil {
            saveModelContext("continue session over WebRTC")
        }
        logInfo("[ShadowingViewModel]Continued session over WebRTC, record connection mode set to webrtc")
    }

    /// 在已结束的记录上继续（「继续上次」、离页后回来再开始）时重新打开，
    /// 结束或离页时再写入新的结束时间，避免新消息挂在「已结束」的记录上
    private func reopenCurrentSessionIfEnded() {
        guard let session = currentSession, session.endTime != nil else { return }
        session.endTime = nil
        saveModelContext("reopen session")
        logInfo("[ShadowingViewModel] Reopened ended practice session for continuation")
    }

    /// 至少跟读过一句才算练习：只点「下一句」生成的示例句不留记录（结束 / 离页时连同示例一起删掉）
    private func hasMessages(_ session: PracticeSession) -> Bool {
        (session.messages ?? []).contains { $0.isUser } || messages.contains { $0.isUser }
    }
}
