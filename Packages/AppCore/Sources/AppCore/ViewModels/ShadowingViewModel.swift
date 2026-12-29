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
        }
    }
    @Published public var pronunciationScore: Double?
    /// 当前示例句（示例卡片显示 / 「听示例」播放的那条）；评估反馈不是示例句，不能拿「最后一条 AI 消息」代替
    @Published public private(set) var promptSnapshot: MessageBubbleSnapshot?

    // MARK: - Private State
    private let existingSessionId: UUID?
    private var pendingUserAudioData: Data?
    private var isSessionActive = false
    /// 每开始一轮回复加一：合成较慢时，迟到的语音不能打断或改动新一轮的状态
    private var responseGeneration = 0
    /// 最近一条自动播放的消息；新一句到了可以接着播，用户自己点开的（包括重听这一条）不抢
    private var autoPlayedMessageId: UUID?

    public var isConnected: Bool {
        connectionState == .connected && isSessionActive
    }
    /// 跟读的语音都是单独合成的，WebRTC 会话也能缓存和重放
    public override var isWebRTCAudioSession: Bool { false }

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
        if let existingSession {
            messages = existingSession.messages?.sorted { $0.timestamp < $1.timestamp } ?? []
            messageSnapshots = messages.map { MessageBubbleSnapshot(message: $0) }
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

    /// 只念反馈，不念标签、听到的内容和分数；格式不对就不念
    public override func nonRealtimeSpokenText(from responseText: String) -> String? {
        guard let feedback = decodeFeedback(from: responseText)?.feedback, !feedback.isEmpty else { return nil }
        return feedback
    }

    public override func handleNonRealtimeExchange(
        transcript: String,
        responseText: String,
        userAudioAssetId: String?,
        assistantAudioAssetId: String?,
        assistantAudioData: Data?
    ) async {
        let target = settings.targetLanguage.rawValue
        let feedback = decodeFeedback(from: responseText)
        if let feedback { applyScore(feedback) }

        let userMessage = Message(
            role: .user,
            originalText: feedback.map { $0.heard.isEmpty ? transcript : $0.heard } ?? transcript,
            translatedText: nil,
            audioAssetId: userAudioAssetId,
            timestamp: Date(),
            sourceLanguage: Language.detectedCode(in: transcript, fallback: target),
            targetLanguage: target
        )
        userMessage.practiceSession = persistedCurrentSession()
        messages.append(userMessage)
        messageSnapshots.append(MessageBubbleSnapshot(message: userMessage))

        let assistantMessage = feedback.map(feedbackMessage) ?? Message(
            role: .assistant,
            originalText: responseText,
            timestamp: Date(),
            // 原始输出按实际文本检测（target 只作兜底）
            sourceLanguage: Language.detectedCode(in: responseText, fallback: target),
            targetLanguage: target
        )
        assistantMessage.audioAssetId = assistantAudioAssetId
        assistantMessage.practiceSession = persistedCurrentSession()
        messages.append(assistantMessage)
        messageSnapshots.append(MessageBubbleSnapshot(message: assistantMessage, audioData: assistantAudioData))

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
    private struct PromptPayload {
        let prompt: String
        let translation: String
    }

    private struct FeedbackPayload {
        let heard: String
        let feedback: String
        let score: Double
    }

    public override func handleResponseStart() async {
        responseGeneration += 1
        // 自动断句：说完一句服务端马上开始回复，这时取走录音，回复期间说的下一句不会混进来
        // （手动提交在 stopRecordingManual 里取）
        if settings.vadAutoMode {
            pendingUserAudioData = getCurrentInputAudioBuffer()
            clearInputAudioBuffer()
        }
        vadState = .processing
        setCurrentAudioBuffer(Data())
        setCurrentOutputText("")
    }

    public override func handleResponseDone() async {
        // 首个 await 之前取走并清空：合成语音期间到达的下一轮内容不能被抹掉
        let outputText = getCurrentOutputText().trimmingCharacters(in: .whitespacesAndNewlines)
        setCurrentAudioBuffer(Data())
        setCurrentOutputText("")
        let generation = responseGeneration

        let target = settings.targetLanguage.rawValue

        if let payload = decodePrompt(from: outputText) {
            await appendPrompt(payload, generation: generation)
        } else if let payload = decodeFeedback(from: outputText) {
            applyScore(payload)

            let userAudioData = pendingUserAudioData ?? Data()
            pendingUserAudioData = nil
            let userLanguage = resolvedCurrentInputLanguage(fallback: target, text: payload.heard)
            clearCurrentInputLanguage()
            let userAssetId: String? = userAudioData.isEmpty ? nil : await audioAssetStore.save(userAudioData)

            let userMessage = Message(
                role: .user,
                originalText: payload.heard.isEmpty ? String(localized: "(Not recognized)", bundle: .module) : payload.heard,
                translatedText: nil,
                audioAssetId: userAssetId,
                timestamp: Date(),
                sourceLanguage: userLanguage,
                targetLanguage: target
            )
            userMessage.practiceSession = persistedCurrentSession()
            messages.append(userMessage)
            messageSnapshots.append(MessageBubbleSnapshot(message: userMessage))

            await appendAssistantMessage(feedbackMessage(payload), spokenText: payload.feedback, generation: generation)
        } else {
            // 格式不对的输出只显示，不念
            let message = Message(
                role: .assistant,
                originalText: outputText.isEmpty ? String(localized: "(No readable text received)", bundle: .module) : outputText,
                timestamp: Date(),
                // 解析失败时的原始输出语言不定，按实际文本检测（target 只作兜底）
                sourceLanguage: Language.detectedCode(in: outputText, fallback: target),
                targetLanguage: settings.sourceLanguage.rawValue
            )
            await appendAssistantMessage(message, spokenText: nil, generation: generation)
        }
    }

    // MARK: - Messages
    private func appendPrompt(_ payload: PromptPayload, generation: Int) async {
        latestPrompt = payload.prompt
        latestPromptTranslation = payload.translation
        let message = Message(
            role: .assistant,
            originalText: payload.prompt,
            translatedText: payload.translation.isEmpty ? nil : payload.translation,
            timestamp: Date(),
            sourceLanguage: settings.targetLanguage.rawValue,
            targetLanguage: settings.sourceLanguage.rawValue
        )
        await appendAssistantMessage(message, isPrompt: true, spokenText: payload.prompt, generation: generation)
    }

    /// 记下评分；重评时 feedback 与 score 必须同批更新，否则历史里是旧评语 + 新分数
    private func applyScore(_ payload: FeedbackPayload) {
        pronunciationScore = payload.score
        currentSession?.score = payload.score
        currentSession?.feedback = payload.feedback
    }

    private func feedbackMessage(_ payload: FeedbackPayload) -> Message {
        let target = settings.targetLanguage.rawValue
        return Message(
            role: .assistant,
            originalText: payload.feedback.isEmpty ? String(localized: "(No feedback)", bundle: .module) : payload.feedback,
            translatedText: String(localized: "Score: \(Int(payload.score))", bundle: .module),
            timestamp: Date(),
            // 反馈语言按实际输出文本检测（target 只作兜底）
            sourceLanguage: Language.detectedCode(in: payload.feedback, fallback: target),
            targetLanguage: target
        )
    }

    /// 追加一条 AI 消息：文字先显示，要念的那一句随后合成并补到同一条上。
    /// generation 是这条回复所属的轮次，要在调用方首个 await 之前取
    private func appendAssistantMessage(_ message: Message, isPrompt: Bool = false, spokenText: String?, generation: Int) async {
        let id = message.id
        message.practiceSession = persistedCurrentSession()
        messages.append(message)
        let snapshot = MessageBubbleSnapshot(message: message)
        messageSnapshots.append(snapshot)
        if isPrompt { promptSnapshot = snapshot }
        // 立即保存到数据库
        saveModelContext("save messages")

        var spoken: MessageBubbleSnapshot?
        if let spokenText, !spokenText.isEmpty, let speech = await synthesizeOptionalSpeech(spokenText) {
            // 合成期间会话已结束或换了一场：消息不在了，语音已缓存，历史里点朗读直接能放
            guard let index = messageSnapshots.firstIndex(where: { $0.id == id }) else { return }
            message.audioAssetId = speech.assetId
            let updated = MessageBubbleSnapshot(message: message, audioData: speech.data)
            messageSnapshots[index] = updated
            if promptSnapshot?.id == id { promptSnapshot = updated }
            saveModelContext("save speech")
            spoken = updated
        }

        // 保存录音或合成期间又开始了新一轮：只补上音频，播放和状态归新一轮管
        guard generation == responseGeneration, messageSnapshots.last?.id == id else { return }
        let userIsListening = activePlaybackIsPlaying && activePlaybackMessageId != autoPlayedMessageId
        if let spoken, isAutoPlayEnabled, isSessionActive, !isAwayFromPage, vadState != .recording, !userIsListening {
            autoPlayedMessageId = id
            await playMessageSnapshot(spoken, logScope: "ShadowingViewModel")
        } else if vadState == .processing {
            restoreReadyStateAfterResponse()
        }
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
            if let payload = decodePrompt(from: text) {
                await appendPrompt(payload, generation: responseGeneration)
            } else {
                let fallback = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !fallback.isEmpty else {
                    setError(.unknown(String(localized: "Couldn’t create an example: the text model’s reply couldn’t be read", bundle: .module)))
                    vadState = .error(appError?.message ?? String(localized: "Couldn’t create an example", bundle: .module))
                    return
                }
                await appendPrompt(PromptPayload(prompt: fallback, translation: ""), generation: responseGeneration)
            }
        } catch {
            setError(.unknown(String(localized: "Couldn’t create an example: \(error.localizedDescription)", bundle: .module)))
            vadState = .error(appError?.message ?? String(localized: "Couldn’t create an example", bundle: .module))
        }
    }

    // MARK: - Decoding
    private func decodePrompt(from text: String) -> PromptPayload? {
        guard let values = Self.labeledValues(["PROMPT", "TRANSLATION"], in: text), !values[0].isEmpty else { return nil }
        return PromptPayload(prompt: values[0], translation: values[1])
    }

    private func decodeFeedback(from text: String) -> FeedbackPayload? {
        guard let values = Self.labeledValues(["HEARD", "FEEDBACK", "SCORE"], in: text),
              // 「95/100」「95 分」只取开头的数字
              let score = Double(values[2].prefix { $0.isASCII && ($0.isNumber || $0 == ".") }) else { return nil }
        return FeedbackPayload(heard: values[0], feedback: values[1], score: min(max(score, 0), 100))
    }

    /// 按顺序取出「标签: 内容」格式的各项内容，缺一项就返回 nil。
    /// 模型偶尔会在前面多说一句（甚至带「feedback:」这样的词），所以只认大写标签，并从上一个标签后面接着找
    nonisolated static func labeledValues(_ labels: [String], in text: String) -> [String]? {
        var found: [Range<String.Index>] = []
        for label in labels {
            let rest = (found.last?.upperBound ?? text.startIndex)..<text.endIndex
            guard let range = text.range(of: "\(label)\\**\\s*[:：]", options: .regularExpression, range: rest) else { return nil }
            found.append(range)
        }
        return found.enumerated().map { index, label in
            let end = index + 1 < found.count ? found[index + 1].lowerBound : text.endIndex
            let lines = text[label.upperBound..<end]
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "*`").union(.whitespaces)) }
            return lines.first { !$0.isEmpty } ?? ""
        }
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
        autoPlayedMessageId = nil
        await playMessageSnapshot(MessageBubbleSnapshot(message: message), logScope: "ShadowingViewModel")
    }

    public func playSnapshot(_ snapshot: MessageBubbleSnapshot) async {
        autoPlayedMessageId = nil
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
