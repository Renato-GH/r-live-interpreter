import Foundation
import SwiftUI
import Combine
import SwiftData

// MARK: - Interpreter View Model
/// 翻译模式的视图模型 - 管理翻译会话的状态和逻辑
@MainActor
public final class InterpreterViewModel: BaseRealtimeViewModel {
    // MARK: - Published Properties
    @Published public private(set) var messages: [Message] = []
    public private(set) var currentConversation: Conversation? {
        didSet {
            activeRecordLease.update(currentConversation)
            syncRecordedConnectionMode(currentConversation?.connectionMode)
        }
    }
    @Published public private(set) var messageSnapshots: [MessageBubbleSnapshot] = []
    @Published public private(set) var sessionSourceLanguage: String = Language.chinese.rawValue
    @Published public private(set) var sessionTargetLanguage: String = Language.italian.rawValue

    // MARK: - Connection
    public func connect() async {
        if settings.appRoute == .nonRealtime {
            discardEmptyCurrentConversationIfNeeded(reason: "start non-realtime")
            await startNonRealtimeSession()
            return
        }

        // 防重入：API Key 变更回调与手动点击可能并发触发两条 connect 路径。
        // realtimeClient 对重入只静默早退，外层却会继续插入孤儿会话记录并
        // 重置消息列表——在这里直接挡住第二次调用
        guard !isConnectingSession else {
            logInfo("[InterpreterViewModel] connect already in progress, ignoring reentrant call")
            return
        }
        isConnectingSession = true
        defer { isConnectingSession = false }

        do {
            // 连接前清除之前的错误
            dismissError()
            discardEmptyCurrentConversationIfNeeded(reason: "start realtime")

            realtimeClient.setConnectionMode(settings.connectionMode)
            try await realtimeClient.connect(
                model: settings.interpreterRealtimeModel,
                sourceLanguage: settings.sourceLanguage,
                targetLanguage: settings.targetLanguage,
                mode: .interpreter,
                sessionKind: settings.interpreterRealtimeSessionKind,
                voice: settings.selectedVoice.rawValue,
                speed: settings.speechSpeed,
                transcribeModel: .realtimeInput,
                noiseReductionType: settings.noiseReductionAPIValue,
                turnDetectionType: settings.effectiveTurnDetectionAPIValue,
                turnDetectionThreshold: settings.turnDetectionThreshold,
                prefixPaddingMs: settings.prefixPaddingMs,
                silenceDurationMs: settings.silenceDurationMs
            )

            let conversation = Conversation(
                mode: .interpreter,
                sourceLanguage: settings.sourceLanguage.rawValue,
                targetLanguage: settings.targetLanguage.rawValue,
                qualityMode: settings.qualityMode.rawValue,
                connectionMode: realtimeClient.currentMode.rawValue
            )
            // 先不插入，第一条消息落库时再插入（persistedCurrentConversation）
            messages = []
            messageSnapshots = []
            pendingTranscriptMessage = nil
            cancelPendingTranscriptTimeout()
            clearLateTranscriptTarget()
            lastTranslationPair = nil
            currentConversation = conversation
            updateSessionLanguages(
                sourceLanguage: conversation.sourceLanguage,
                targetLanguage: conversation.targetLanguage
            )

            isAutoPlayEnabled = settings.autoPlayEnabled
            ensureAudioInterruptionObserver()
            vadState = .idle
        } catch {
            reportSessionStartFailure(error)
        }
    }

    // MARK: - Legacy Types (Removed OutputPayload)

    public override func disableMicrophone() async {
        await realtimeClient.finalizeTranslationSegment()
        await super.disableMicrophone()
    }

    public override var nonRealtimeSystemPrompt: String {
        guard Locale.interfaceIsChinese else {
            return """
            You are a two-way interpreter.
            The user may speak \(settings.sourceLanguage.localizedName) or \(settings.targetLanguage.localizedName).
            If the user speaks \(settings.sourceLanguage.localizedName), output only the \(settings.targetLanguage.localizedName) translation.
            If the user speaks \(settings.targetLanguage.localizedName), output only the \(settings.sourceLanguage.localizedName) translation.
            Output only the translated text: no explanations, prefixes, Markdown or JSON.
            """
        }
        return """
        你是双向口译助手。
        用户说话语言可能是 \(settings.sourceLanguage.localizedName) 或 \(settings.targetLanguage.localizedName)。
        如果用户说的是 \(settings.sourceLanguage.localizedName)，你只输出 \(settings.targetLanguage.localizedName) 译文。
        如果用户说的是 \(settings.targetLanguage.localizedName)，你只输出 \(settings.sourceLanguage.localizedName) 译文。
        只输出译文文本；不要解释、不要前缀、不要 Markdown、不要 JSON。
        """
    }

    public override var nonRealtimeHistory: [ChatMessage] {
        []
    }

    public override func handleNonRealtimeExchange(
        transcript: String,
        responseText: String,
        userAudioAssetId: String?,
        assistantAudioAssetId: String?,
        assistantAudioData: Data?
    ) async {
        let sourceLanguage = currentConversation?.sourceLanguage ?? settings.sourceLanguage.rawValue
        let targetLanguage = currentConversation?.targetLanguage ?? settings.targetLanguage.rawValue

        _ = await createMessages(
            inputTranscript: transcript,
            userAssetId: userAudioAssetId,
            assistantText: responseText,
            assistantAssetId: assistantAudioAssetId,
            assistantAudioData: assistantAudioData,
            sourceLanguage: sourceLanguage,
            targetLanguage: targetLanguage
        )
    }


    public override func handleReceivedAudio(_ audioData: Data) async {
        let previousBytes = getCurrentAudioBuffer().count
        appendToAudioBuffer(audioData)
        logDebug("[InterpreterViewModel] Output audio appended chunk=\(audioData.count) total=\(previousBytes + audioData.count)")
    }

    public override func handleResponseStart() async {
        let staleAudioBytes = getCurrentAudioBuffer().count
        let staleTextChars = getCurrentOutputText().count
        logInfo("[InterpreterViewModel] Response started, resetting output buffers staleAudioBytes=\(staleAudioBytes) staleTextChars=\(staleTextChars)")
        vadState = .processing
        setCurrentAudioBuffer(Data())
        setCurrentOutputText("")
    }

    public override func handleResponseDone() async {
        logInfo("[InterpreterViewModel] Response done, processing...")

        // 首个 await 之前同步取走并清空本段缓冲。收尾期间（资产落盘的 actor 跳转）
        // 下一段的增量可能先到，必须进入干净的缓冲，而不是被本段收尾抹掉
        let outputText = getCurrentOutputText().trimmingCharacters(in: .whitespacesAndNewlines)
        let inputTranscript = getCurrentInputTranscript().trimmingCharacters(in: .whitespacesAndNewlines)
        let audioData = getCurrentAudioBuffer()
        let userAudioData = getCurrentInputAudioBuffer()
        let sourceLanguage = currentConversation?.sourceLanguage ?? "zh"
        let targetLanguage = currentConversation?.targetLanguage ?? "it"
        // 转写已到：语言码须在清空 transcript 之前取（清空会连带置空语言码）；
        // 转写未到：保留 currentInputTranscript，之后到达的增量属于本段，用于消费挂起消息
        let inputLanguage: String? = inputTranscript.isEmpty
            ? nil
            : resolvedCurrentInputLanguage(fallback: sourceLanguage, text: inputTranscript)
        setCurrentAudioBuffer(Data())
        setCurrentOutputText("")
        clearInputAudioBuffer()
        if !inputTranscript.isEmpty {
            setCurrentInputTranscript("")
        }
        logInfo("[InterpreterViewModel] Response done - input transcript: '\(loggableContent(inputTranscript))', output text: '\(loggableContent(outputText))'")

        // 翻译专线的空段（没有译文也没有原文，多是收尾时残留的静音流）直接丢弃，不落库、不自动播放
        if realtimeClient.currentSessionKind == .translation, outputText.isEmpty, inputTranscript.isEmpty {
            logInfo("[InterpreterViewModel] Dropped empty translation segment audioBytes=\(audioData.count)")
            restoreReadyStateAfterResponse()
            return
        }

        // 兜底：翻译专线没有原文、又紧跟上一段的段，是上一句译文停顿后的后半截
        // （原文已全部归到上一段），并回上一条，不再多出一对消息和空的用户气泡
        if realtimeClient.currentSessionKind == .translation, inputTranscript.isEmpty, !outputText.isEmpty,
           let pair = lastTranslationPair,
           Date().timeIntervalSince(pair.createdAt) <= lateTranscriptBackfillWindow,
           await mergeTranslationTail(into: pair, text: outputText, assistantAudio: audioData, userAudio: userAudioData) {
            restoreReadyStateAfterResponse()
            return
        }

        // Remove trailing "```" or any markdown noise just in case
        let cleanOutput = outputText.replacingOccurrences(of: "```", with: "").trimmingCharacters(in: .whitespacesAndNewlines)

        // 获取AI回复的音频数据
        let assetId: String? = audioData.isEmpty ? nil : await audioAssetStore.save(audioData)
        logInfo("[InterpreterViewModel] AI audio data size: \(audioData.count) bytes, assetId: \(assetId ?? "nil")")

        // 用户音频（只包含当前这段话）
        let userAssetId: String? = userAudioData.isEmpty ? nil : await audioAssetStore.save(userAudioData)
        logInfo("[InterpreterViewModel] User audio data size: \(userAudioData.count) bytes, assetId: \(userAssetId ?? "nil")")

        // 如果 transcript 为空，说明转录事件还未到达，延迟创建消息
        if let inputLanguage {
            _ = await createMessages(
                inputTranscript: inputTranscript,
                inputLanguage: inputLanguage,
                userAssetId: userAssetId,
                assistantText: cleanOutput,
                assistantAssetId: assetId,
                sourceLanguage: sourceLanguage,
                targetLanguage: targetLanguage
            )
        } else {
            logInfo("[InterpreterViewModel] Transcript empty, will create message when transcription arrives")
            // 保存待处理的消息信息，等待转录事件
            pendingTranscriptMessage = PendingMessage(
                userAudioAssetId: userAssetId,
                assistantAudioAssetId: assetId,
                assistantText: cleanOutput,
                sourceLanguage: sourceLanguage,
                targetLanguage: targetLanguage
            )
            schedulePendingTranscriptTimeout()
            // 资产落盘的 await 期间到达的转写增量此前没有挂起消息可消费，立即补消费一次
            await consumePendingTranscriptIfAny(with: sanitizedInputTranscript(getCurrentInputTranscript()))
        }
    }

    // MARK: - Translation Tail Merge

    /// 翻译专线最近落库的一对消息，供无原文的尾段并回
    private var lastTranslationPair: (userId: UUID, assistantId: UUID, createdAt: Date)?

    /// 把尾段译文接到上一条 AI 消息后面；音频（WebSocket 的 AI 音频、用户录音）拼接后另存为新资产。
    /// 找不到上一对消息时返回 false，调用方按普通段处理
    private func mergeTranslationTail(
        into pair: (userId: UUID, assistantId: UUID, createdAt: Date),
        text: String,
        assistantAudio: Data,
        userAudio: Data
    ) async -> Bool {
        guard let assistant = messages.first(where: { $0.id == pair.assistantId }),
              let user = messages.first(where: { $0.id == pair.userId }) else {
            lastTranslationPair = nil
            return false
        }
        let cleanTail = text.replacingOccurrences(of: "```", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        let previous = assistant.translatedText ?? ""
        assistant.translatedText = Self.joinTranslationText(previous, cleanTail)
        if !assistantAudio.isEmpty {
            assistant.audioAssetId = await appendAudio(assistantAudio, toAsset: assistant.audioAssetId)
        }
        if !userAudio.isEmpty {
            user.audioAssetId = await appendAudio(userAudio, toAsset: user.audioAssetId)
        }
        for message in [user, assistant] {
            if let index = messageSnapshots.firstIndex(where: { $0.id == message.id }) {
                messageSnapshots[index] = MessageBubbleSnapshot(message: message)
            }
        }
        saveModelContext("merge translation tail")
        logInfo("[InterpreterViewModel] Merged translation tail into message \(assistant.id): '\(loggableContent(cleanTail))' aiAudioBytes=\(assistantAudio.count) userAudioBytes=\(userAudio.count)")
        return true
    }

    /// 拼接音频资产：读出原资产接上新数据另存，再删掉原资产；原资产不存在时只存新数据
    private func appendAudio(_ tail: Data, toAsset assetId: String?) async -> String? {
        guard let assetId, let head = await audioAssetStore.load(assetId) else {
            return await audioAssetStore.save(tail)
        }
        guard let mergedId = await audioAssetStore.save(head + tail) else { return assetId }
        await audioAssetStore.remove([assetId])
        return mergedId
    }

    /// 拉丁字母之间补一个空格，中文等直接相接
    nonisolated static func joinTranslationText(_ head: String, _ tail: String) -> String {
        guard let last = head.last, let first = tail.first else { return head + tail }
        let needsSpace = !last.isWhitespace && last.isASCII && (first.isLetter || first.isNumber) && first.isASCII
        return needsSpace ? head + " " + tail : head + tail
    }

    // MARK: - Pending Message Handling

    /// 待处理的消息信息（当转录延迟到达时使用）
    private var pendingTranscriptMessage: PendingMessage?

    /// 转写等待超时任务：转写事件永不到达（如会话配置被服务器拒绝导致
    /// input transcription 未启用）时以空转录收尾，避免 UI 永久卡「翻译中...」
    private var pendingTranscriptTimeoutTask: Task<Void, Never>?

    /// response done 后转写的兜底等待时长；超时后迟到转写在
    /// lateTranscriptBackfillWindow 内仍可回填进已建的用户气泡
    private let pendingTranscriptTimeout: TimeInterval = 5

    /// connect() 防重入标志（MainActor 上串行，await 期间置位即可挡住并发调用）
    private var isConnectingSession = false

    private struct PendingMessage {
        let userAudioAssetId: String?
        let assistantAudioAssetId: String?
        let assistantText: String
        let sourceLanguage: String
        let targetLanguage: String
        let createdAt: Date = Date()
    }
    
    /// 创建用户和AI消息对，返回用户消息 ID（供超时收尾后的迟到转写回填）
    /// - Parameter inputLanguage: 调用方已解析的用户语言；nil 时按当前转写状态解析并清空
    private func createMessages(
        inputTranscript: String,
        inputLanguage: String? = nil,
        userAssetId: String?,
        assistantText: String,
        assistantAssetId: String?,
        assistantAudioData: Data? = nil,
        sourceLanguage: String,
        targetLanguage: String
    ) async -> UUID? {
        logInfo("[InterpreterViewModel] Creating messages - user: '\(loggableContent(inputTranscript))', assistant: '\(loggableContent(assistantText))'")
        let userLanguage: String
        if let inputLanguage {
            // 调用方已在收尾开头取走语言码；此时的语言码属于下一段，不能清
            userLanguage = inputLanguage
        } else {
            userLanguage = resolvedCurrentInputLanguage(fallback: sourceLanguage, text: inputTranscript)
            clearCurrentInputLanguage()
        }
        // AI 消息语言按实际输出文本检测，推导值只作兜底——推导的是
        // 「应该说什么语言」而非「实际说了什么语言」，模型实际回复语言与
        // 推导不符时会出现「中文内容 + 英国旗」（English→🇬🇧 映射放大错位）
        let assistantLanguage = Language.detectedCode(
            in: assistantText,
            fallback: userLanguage == targetLanguage ? sourceLanguage : targetLanguage
        )
        
        let userMessage = Message(
            role: .user,
            originalText: inputTranscript,
            translatedText: nil,
            audioData: nil,
            audioAssetId: userAssetId,
            timestamp: Date(),
            sourceLanguage: userLanguage,
            targetLanguage: assistantLanguage
        )
        let conversation = persistedCurrentConversation()
        userMessage.conversation = conversation
        messages.append(userMessage)
        messageSnapshots.append(MessageBubbleSnapshot(message: userMessage))

        let assistantMessage = Message(
            role: .assistant,
            originalText: "",
            translatedText: assistantText.isEmpty ? nil : assistantText,
            audioData: nil,
            audioAssetId: assistantAssetId,
            timestamp: Date(),
            sourceLanguage: assistantLanguage,
            targetLanguage: userLanguage
        )
        assistantMessage.conversation = conversation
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
        lastTranslationPair = realtimeClient.currentSessionKind == .translation
            ? (userId: userMessage.id, assistantId: assistantMessage.id, createdAt: Date())
            : nil

        // 立即保存到数据库
        saveModelContext("create messages")

        // 处理自动播放
        if isAutoPlayEnabled, assistantSnapshot.hasAudio {
            logInfo("[InterpreterViewModel] Auto playback pending for message=\(assistantMessage.id) assetId=\(assistantAssetId ?? "nil") inlineBytes=\(assistantAudioData?.count ?? 0)")
            await playSnapshot(assistantSnapshot)
        } else {
            restoreReadyStateAfterResponse()
        }

        return userMessage.id
    }
    
    /// 处理完整输入转录（重写以处理延迟到达的转录）
    public override func handleInputTranscript(_ text: String, language: String) async {
        await super.handleInputTranscript(text, language: language)

        // super 对空/内部文本只做 early-return，不会中断本方法；此处必须同样净化，
        // 否则半截/空转录会错误消费挂起消息
        let sanitized = sanitizedInputTranscript(text)
        if pendingTranscriptMessage != nil {
            await consumePendingTranscriptIfAny(with: sanitized)
        } else if !sanitized.isEmpty {
            backfillLateTranscriptIfNeeded(sanitized, isComplete: true)
        }
    }

    /// 处理输入转录增量（translation 专线没有 completed 事件，挂起转录由增量流逐步消费）
    public override func handleInputTranscriptDelta(_ delta: String, language: String) async {
        await super.handleInputTranscriptDelta(delta, language: language)
        let accumulated = sanitizedInputTranscript(getCurrentInputTranscript())
        logDebug("[InterpreterViewModel] Input transcript delta chars=\(delta.count) total=\(accumulated.count)")
        if pendingTranscriptMessage != nil {
            await consumePendingTranscriptIfAny(with: accumulated)
        } else if !accumulated.isEmpty {
            backfillLateTranscriptIfNeeded(accumulated, isComplete: false)
        }
    }

    /// 以当前可用的净化转录消费挂起消息（无挂起消息时为 no-op）
    private func consumePendingTranscriptIfAny(with sanitized: String) async {
        guard !sanitized.isEmpty else { return }

        guard let pending = pendingTranscriptMessage else { return }
        cancelPendingTranscriptTimeout()

        // 轮次守卫：超窗、或新话轮语音已在进行（vadState .listening/.recording）时，
        // 迟到转录不再可信——以空转录收尾挂起消息，避免新话轮文本错配上一轮音频
        let isWithinWindow = Date().timeIntervalSince(pending.createdAt) <= lateTranscriptBackfillWindow
        let isNewTurnSpeaking = (vadState == .listening || vadState == .recording)
        if isWithinWindow && !isNewTurnSpeaking {
            logInfo("[InterpreterViewModel] Transcript arrived late, creating pending message with: '\(loggableContent(sanitized))'")
            pendingTranscriptMessage = nil
            _ = await finalizePendingMessage(pending, inputTranscript: sanitized)
        } else {
            logInfo("[InterpreterViewModel] Pending transcript not consumable (withinWindow=\(isWithinWindow) newTurnSpeaking=\(isNewTurnSpeaking)), finalizing with empty transcript")
            pendingTranscriptMessage = nil
            _ = await finalizePendingMessage(pending, inputTranscript: "")
        }
    }

    /// 以给定转录收尾挂起消息（转录为空时用户气泡原文留空，AI 翻译正常落地）
    private func finalizePendingMessage(_ pending: PendingMessage, inputTranscript: String) async -> UUID? {
        let sourceLanguage = currentConversation?.sourceLanguage ?? pending.sourceLanguage
        let targetLanguage = currentConversation?.targetLanguage ?? pending.targetLanguage

        let userMessageId = await createMessages(
            inputTranscript: inputTranscript,
            userAssetId: pending.userAudioAssetId,
            assistantText: pending.assistantText,
            assistantAssetId: pending.assistantAudioAssetId,
            sourceLanguage: sourceLanguage,
            targetLanguage: targetLanguage
        )
        setCurrentInputTranscript("")
        return userMessageId
    }

    // MARK: - Pending Transcript Timeout

    private func schedulePendingTranscriptTimeout() {
        cancelPendingTranscriptTimeout()
        pendingTranscriptTimeoutTask = Task { [weak self] in
            let timeout = self?.pendingTranscriptTimeout ?? 5
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.finalizePendingTranscriptOnTimeout()
        }
    }

    private func cancelPendingTranscriptTimeout() {
        pendingTranscriptTimeoutTask?.cancel()
        pendingTranscriptTimeoutTask = nil
    }

    /// 转写超时兜底：以空转录收尾挂起消息，恢复 UI 就绪态；
    /// 已建用户气泡记为回填目标，窗口内到达的迟到转写仍会补进气泡
    private func finalizePendingTranscriptOnTimeout() async {
        guard let pending = pendingTranscriptMessage else { return }
        logWarning("[InterpreterViewModel] Pending transcript timed out, finalizing with empty transcript")
        pendingTranscriptMessage = nil
        let userMessageId = await finalizePendingMessage(pending, inputTranscript: "")
        if let userMessageId {
            registerLateTranscriptTarget(messageId: userMessageId)
        }
    }

    /// 会话结束：仍挂起的转写消息不再等 5 秒兜底定时器，立即以空
    /// 转录收尾（与超时兜底同语义：用户气泡原文留空、AI 译文正常落地）。
    /// 转写若已到过，handleInputTranscript(Delta) 会先消费挂起消息，此处无事可做
    private func finalizePendingTranscriptOnSessionEnd() async {
        guard let pending = pendingTranscriptMessage else { return }
        logInfo("[InterpreterViewModel] Session ending with pending transcript, finalizing now")
        cancelPendingTranscriptTimeout()
        pendingTranscriptMessage = nil
        _ = await finalizePendingMessage(pending, inputTranscript: "")
    }

    public override func replaceUserMessageText(messageId: UUID, with text: String) -> Bool {
        guard let index = messages.firstIndex(where: { $0.id == messageId }) else { return false }
        messages[index].originalText = text
        if let snapshotIndex = messageSnapshots.firstIndex(where: { $0.id == messageId }) {
            messageSnapshots[snapshotIndex] = MessageBubbleSnapshot(message: messages[index])
        }
        return true
    }

    // (Decoding methods removed as we now rely on input_audio_transcription and direct text output)


    // MARK: - Settings
    public override func applySettings() async {
        isAutoPlayEnabled = settings.autoPlayEnabled

        if let conversation = currentConversation {
            conversation.sourceLanguage = settings.sourceLanguage.rawValue
            conversation.targetLanguage = settings.targetLanguage.rawValue
            conversation.qualityMode = settings.qualityMode.rawValue
            updateSessionLanguages(
                sourceLanguage: conversation.sourceLanguage,
                targetLanguage: conversation.targetLanguage
            )
        } else {
            updateSessionLanguages(
                sourceLanguage: settings.sourceLanguage.rawValue,
                targetLanguage: settings.targetLanguage.rawValue
            )
        }

        guard connectionState == .connected else { return }
        // 不再因开麦跳过：session.update 会话中可随时下发，跳过会让界面语言与服务端不一致

        do {
            try await realtimeClient.updateSession(
                model: settings.interpreterRealtimeModel,
                sourceLanguage: settings.sourceLanguage,
                targetLanguage: settings.targetLanguage,
                mode: .interpreter
            )
        } catch {
            setError(.unknown(String(localized: "Couldn’t update the session: \(error.localizedDescription)", bundle: .module)))
        }
    }

    // MARK: - API Key / Connection Settings Change
    /// Key 保存或删除：没有会话时不自动连接；Key 被删除时结束会话且不重连；
    /// 离开页面期间只记下，回到页面再重连，避免后台建出不受离页兜底约束的连接
    public override func handleAPIKeyChange() async {
        dismissError()
        guard settings.appRoute != .nonRealtime, connectionState != .disconnected else { return }
        guard APIConfig.hasAPIKey(for: .openAI) else {
            logInfo("[InterpreterViewModel] OpenAI API key removed, ending session without reconnect")
            await endSession()
            return
        }
        if isAwayFromPage {
            markRestartPendingOnReturn(reason: "API key changed")
            return
        }
        await restartSession()
    }

    // MARK: - Message Playback
    /// 播放管线复用 Base。点击节奏：首次正常播放；播放中点击停止；再次点击切换慢速 / 正常
    public func playMessage(_ message: Message) async {
        await playStoredMessage(message, logScope: "InterpreterViewModel")
    }

    public func playSnapshot(_ snapshot: MessageBubbleSnapshot) async {
        await playMessageSnapshot(snapshot, logScope: "InterpreterViewModel")
    }

    // MARK: - Session Lifecycle
    /// 开始新会话
    public func startSession() async {
        guard connectionState == .disconnected else { return }
        await connect()
    }

    private func startNonRealtimeSession() async {
        dismissError()
        discardEmptyCurrentConversationIfNeeded(reason: "start non-realtime")
        let conversation = Conversation(
            mode: .interpreter,
            sourceLanguage: settings.sourceLanguage.rawValue,
            targetLanguage: settings.targetLanguage.rawValue,
            qualityMode: settings.qualityMode.rawValue,
            connectionMode: ConnectionMode.nonRealtimeRecordValue
        )
        messages = []
        messageSnapshots = []
        pendingTranscriptMessage = nil
        cancelPendingTranscriptTimeout()
        clearLateTranscriptTarget()
        lastTranslationPair = nil
        currentConversation = conversation
        updateSessionLanguages(
            sourceLanguage: conversation.sourceLanguage,
            targetLanguage: conversation.targetLanguage
        )
        isAutoPlayEnabled = settings.autoPlayEnabled
        connectionState = .connected
        vadState = .idle
        await resetActivePlaybackState()
        try? await audioPlayer.preparePlayback()
    }

    /// 结束当前会话
    public func endSession() async {
        // 主动停止 ≠ 自然播完：reset 会失效播放回调，避免 stop 触发的完成回调
        // 在 endSession 的 await 间隙复活麦克风（僵尸录音）
        await resetActivePlaybackState()

        // 手动结束前先收尾在途翻译段。finalize 回调 inline 直达
        // handleResponseDone，消息在缓冲清空前创建落库（原顺序是 disconnect
        // 先清空转写/译文缓冲、client 断开时的 finalize 只拿到空内容，
        // 在途轮次既不上屏也不落库）。收尾期间抑制自动播放——用户正在
        // 结束会话，不为最后一轮起播（teardown 会立即停止且留下竞态面）
        let autoPlayWasEnabled = isAutoPlayEnabled
        isAutoPlayEnabled = false
        await realtimeClient.finalizeTranslationSegment()
        await finalizePendingTranscriptOnSessionEnd()
        isAutoPlayEnabled = autoPlayWasEnabled

        if let conversation = currentConversation {
            if hasMessages(conversation) {
                conversation.timestamp = Date()
                saveModelContext("end session")
            } else {
                discardEmptyCurrentConversationIfNeeded(reason: "end session")
            }
        }

        await disconnect()
        removeAudioInterruptionObserver()
        await releaseAudioSession()

        await MainActor.run {
            currentConversation = nil
            messages = []
            messageSnapshots = []
            pendingTranscriptMessage = nil
            cancelPendingTranscriptTimeout()
            clearLateTranscriptTarget()
            lastTranslationPair = nil
            updateSessionLanguages(
                sourceLanguage: settings.sourceLanguage.rawValue,
                targetLanguage: settings.targetLanguage.rawValue
            )
            resetMicrophoneState()
            vadState = .idle
        }
    }

    /// 快速重连（用于切换设置后）
    public override func restartSession() async {
        await endSession()
        try? await Task.sleep(nanoseconds: 200_000_000)
        await startSession()
    }

    // MARK: - Cleanup Override
    public override func cleanup() async {
        discardEmptyCurrentConversationIfNeeded(reason: "cleanup")
        await super.cleanup()
    }

    // MARK: - Page Absence Suspension Overrides
    /// 挂起时连暂停态一起清掉（Base 默认只在播放中才复位）
    public override func stopOwnPlaybackForSuspension() async {
        await resetActivePlaybackState()
    }

    /// 离开会话页兜底超时：完整结束会话（保存对话时间戳并落库）
    public override func handlePageAbsentTimeout() async {
        await endSession()
    }

    /// 会话记录推迟到第一条消息落库时才插入，只连接不说话不会留下空记录，
    /// 历史页清理空记录也就碰不到进行中的会话
    private func persistedCurrentConversation() -> Conversation? {
        guard let conversation = currentConversation else { return nil }
        if conversation.modelContext == nil {
            modelContext.insert(conversation)
        }
        return conversation
    }

    @discardableResult
    private func discardEmptyCurrentConversationIfNeeded(reason: String) -> Bool {
        guard let conversation = currentConversation, !hasMessages(conversation) else {
            return false
        }

        if conversation.modelContext != nil {
            modelContext.delete(conversation)
            saveModelContext("discard empty conversation")
            logInfo("[InterpreterViewModel] Deleted empty conversation during \(reason)")
        }
        currentConversation = nil
        return true
    }

    private func hasMessages(_ conversation: Conversation) -> Bool {
        !(conversation.messages?.isEmpty ?? true) || !messages.isEmpty
    }

    private func updateSessionLanguages(sourceLanguage: String, targetLanguage: String) {
        sessionSourceLanguage = sourceLanguage
        sessionTargetLanguage = targetLanguage
    }
}
