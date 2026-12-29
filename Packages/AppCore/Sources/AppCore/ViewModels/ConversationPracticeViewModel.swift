import Foundation
import SwiftUI
import Combine
import SwiftData
import AVFoundation

/// 自由对话与角色扮演共用的会话逻辑（两者原先逐行重复）。
/// 子类只提供练习类型、场景和提示词：`nonRealtimeSystemPrompt`、`realtimeExtraInstructions(targetLanguage:)`
@MainActor
public class ConversationPracticeViewModel: BaseRealtimeViewModel {
    // MARK: - Published Properties
    @Published public var messages: [Message] = []
    @Published public private(set) var messageSnapshots: [MessageBubbleSnapshot] = []
    @Published public var currentSession: PracticeSession? {
        didSet {
            activeRecordLease.update(currentSession)
            syncRecordedConnectionMode(currentSession?.connectionMode)
        }
    }

    // MARK: - Practice Kind
    private let practiceType: PracticeType
    private let practiceScenario: PracticeScenario?
    private let sessionMode: SessionMode
    private let logScope: String

    // MARK: - Private State
    private let existingSessionId: UUID?
    private var isSessionActive = false

    // MARK: - Computed Properties
    public var isConnected: Bool {
        connectionState == .connected && isSessionActive
    }

    // MARK: - Initialization
    init(
        practiceType: PracticeType,
        scenario: PracticeScenario?,
        sessionMode: SessionMode,
        logScope: String,
        realtimeClient: OpenAIRealtimeClient?,
        audioRecorder: any AudioRecording,
        audioPlayer: any AudioPlaying,
        modelContext: ModelContext,
        settings: AppSettings,
        existingSession: PracticeSession?
    ) {
        self.practiceType = practiceType
        self.practiceScenario = scenario
        self.sessionMode = sessionMode
        self.logScope = logScope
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
            messageSnapshots = messages.map { MessageBubbleSnapshot(message: $0) }
        }
    }

    /// Realtime 会话附加指令（session.update 的 instructions）；默认没有
    func realtimeExtraInstructions(targetLanguage: Language) -> String? {
        nil
    }

    // MARK: - Session Lifecycle
    public func startSession() async {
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
            let language = settings.targetLanguage
            realtimeClient.setConnectionMode(settings.connectionMode)
            try await realtimeClient.connect(
                model: settings.realtimeModel,
                sourceLanguage: language,
                targetLanguage: language,
                mode: sessionMode,
                extraInstructions: realtimeExtraInstructions(targetLanguage: language),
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
                let session = PracticeSession(
                    type: practiceType,
                    scenario: practiceScenario,
                    sourceLanguage: language.rawValue,
                    targetLanguage: language.rawValue,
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
            // endSession 会移除中断观察者，重开时需重新注册
            ensureAudioInterruptionObserver()
            vadState = .idle
        } catch {
            // connect 成功但 preparePlayback 等后续步骤失败：连接已建立而
            // isSessionActive 未置位，endSession 守卫会早退，必须在此断开
            await cleanupOrphanConnectionIfNeeded()
            reportSessionStartFailure(error)
        }
    }

    public func endSession() async {
        guard isSessionActive else { return }
        await resetActivePlaybackState()

        // 保存或清理会话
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
        // 与 Interpreter/Shadowing 对齐：结束时移除中断观察者并释放
        // 音频会话，否则 AVAudioSession 保持激活直到离开页面
        removeAudioInterruptionObserver()
        await releaseAudioSession()
        isSessionActive = false
        currentSession = nil
        messages = []
        messageSnapshots = []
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

    /// 快速重连（用于切换设置后）
    public override func restartSession() async {
        await endSession()
        try? await Task.sleep(nanoseconds: 200_000_000)
        await startSession()
    }

    // MARK: - Connection (legacy, for compatibility)
    public func connect() async {
        await startSession()
    }

    public override var nonRealtimeHistory: [ChatMessage] {
        messages.compactMap { message in
            let text = message.translatedText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                ? message.translatedText ?? ""
                : message.originalText
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return ChatMessage(role: message.isUser ? "user" : "assistant", content: trimmed)
        }
    }

    public override func handleNonRealtimeExchange(
        transcript: String,
        responseText: String,
        userAudioAssetId: String?,
        assistantAudioAssetId: String?,
        assistantAudioData: Data?
    ) async {
        let assistantLanguage = settings.targetLanguage.rawValue
        let userLanguage = Language.detectedCode(in: transcript, fallback: assistantLanguage)
        // AI 消息语言按实际输出文本检测（设置值只作兜底）
        let detectedAssistantLanguage = Language.detectedCode(in: responseText, fallback: assistantLanguage)

        let userMessage = Message(
            role: .user,
            originalText: transcript,
            translatedText: nil,
            audioAssetId: userAudioAssetId,
            timestamp: Date(),
            sourceLanguage: userLanguage,
            targetLanguage: detectedAssistantLanguage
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
            sourceLanguage: detectedAssistantLanguage,
            targetLanguage: userLanguage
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

        saveModelContext("non-realtime exchange")

        if isAutoPlayEnabled, assistantSnapshot.hasAudio {
            await playMessageSnapshot(assistantSnapshot, logScope: logScope)
        } else {
            restoreReadyStateAfterResponse()
        }
    }

    public override func handleReceivedAudio(_ audioData: Data) async {
        appendToAudioBuffer(audioData)
    }

    public override func handleResponseStart() async {
        // 新一轮回复开始后到达的转写更可能属于新话轮，不再回填上一轮气泡
        clearLateTranscriptTarget()
        vadState = .processing
        setCurrentAudioBuffer(Data())
        setCurrentOutputText("")
    }

    /// 本轮回复先于转写落地、用户气泡以「...」占位时，迟到转写回填进该气泡，
    /// 不再滞留在 currentInputTranscript 被下一轮认领
    public override func handleInputTranscript(_ text: String, language: String) async {
        let sanitized = sanitizedInputTranscript(text)
        if !sanitized.isEmpty, backfillLateTranscriptIfNeeded(sanitized, isComplete: true) {
            return
        }
        await super.handleInputTranscript(text, language: language)
    }

    public override func replaceUserMessageText(messageId: UUID, with text: String) -> Bool {
        guard let index = messages.firstIndex(where: { $0.id == messageId }) else { return false }
        messages[index].originalText = text
        if let snapshotIndex = messageSnapshots.firstIndex(where: { $0.id == messageId }) {
            messageSnapshots[snapshotIndex] = MessageBubbleSnapshot(message: messages[index])
        }
        return true
    }

    public override func handleResponseDone() async {
        let outputText = getCurrentOutputText().trimmingCharacters(in: .whitespacesAndNewlines)
        var inputTranscript = getCurrentInputTranscript().trimmingCharacters(in: .whitespacesAndNewlines)
        let assistantLanguage = settings.targetLanguage.rawValue
        // 服务器上报的语言码必须先于 transcript 清空读取——setCurrentInputTranscript("")
        // 的 setter 副作用会把 currentInputLanguageCode 置 nil，之后只剩客户端启发式
        var userLanguage = resolvedCurrentInputLanguage(fallback: assistantLanguage, text: inputTranscript)
        setCurrentInputTranscript("")
        clearCurrentInputLanguage()
        // 首个 await 之前同步取走并清空本轮缓冲：资产落盘期间用户可能已开始说下一句，
        // 收尾不能抹掉下一轮的录音
        let audioData = getCurrentAudioBuffer()
        let userAudioData = getCurrentInputAudioBuffer()
        setCurrentAudioBuffer(Data())
        setCurrentOutputText("")
        clearInputAudioBuffer()

        let cleanOutput = outputText.replacingOccurrences(of: "```", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        // AI 消息语言按实际输出文本检测（设置值只作兜底）
        let detectedAssistantLanguage = Language.detectedCode(in: cleanOutput, fallback: assistantLanguage)

        logInfo("[\(logScope)] Received output text: \(loggableContent(cleanOutput.prefix(100)))...")

        let assetId: String? = audioData.isEmpty ? nil : await audioAssetStore.save(audioData)
        logInfo("[\(logScope)] AI audio data size: \(audioData.count) bytes, assetId: \(assetId ?? "nil")")

        // 保存用户音频
        let userAssetId: String? = userAudioData.isEmpty ? nil : await audioAssetStore.save(userAudioData)
        logInfo("[\(logScope)] User audio data size: \(userAudioData.count) bytes, assetId: \(userAssetId ?? "nil")")

        // 转写晚于 response.done 几毫秒到达时，落在上面资产落盘的 await 间隙里——
        // 那时回填目标还没登记，转写进了 currentInputTranscript。这里补收，避免气泡留「...」、
        // 文本又被下一轮认领（Interpreter 在同一位置有对应的补消费）
        if inputTranscript.isEmpty {
            let arrived = getCurrentInputTranscript().trimmingCharacters(in: .whitespacesAndNewlines)
            if !arrived.isEmpty {
                inputTranscript = arrived
                userLanguage = resolvedCurrentInputLanguage(fallback: assistantLanguage, text: arrived)
                setCurrentInputTranscript("")
                clearCurrentInputLanguage()
                logInfo("[\(logScope)] Backfilled late transcript that arrived while finalizing response: '\(loggableContent(arrived))'")
            }
        }

        let userMessage = Message(
            role: .user,
            originalText: inputTranscript.isEmpty ? "..." : inputTranscript,
            translatedText: nil,
            audioAssetId: userAssetId,
            timestamp: Date(),
            sourceLanguage: userLanguage,
            targetLanguage: assistantLanguage
        )
        if !inputTranscript.isEmpty || userAssetId != nil {
            userMessage.practiceSession = persistedCurrentSession()
            messages.append(userMessage)
            messageSnapshots.append(MessageBubbleSnapshot(message: userMessage))
            if inputTranscript.isEmpty {
                registerLateTranscriptTarget(messageId: userMessage.id)
            }
        }

        let assistantMessage = Message(
            role: .assistant,
            originalText: cleanOutput.isEmpty ? "..." : cleanOutput,
            translatedText: nil,
            audioData: nil,
            audioAssetId: assetId,
            timestamp: Date(),
            sourceLanguage: detectedAssistantLanguage,
            targetLanguage: userLanguage
        )
        assistantMessage.practiceSession = persistedCurrentSession()
        messages.append(assistantMessage)
        let assistantSnapshot = MessageBubbleSnapshot(message: assistantMessage)
        messageSnapshots.append(assistantSnapshot)

        // 立即保存到数据库
        saveModelContext("response done")

        if isAutoPlayEnabled, assistantSnapshot.hasAudio {
            await playMessageSnapshot(assistantSnapshot, logScope: logScope)
        } else {
            restoreReadyStateAfterResponse()
        }
    }

    private func startNonRealtimeSession() async {
        dismissError()
        discardEmptyCurrentSessionIfNeeded(reason: "start non-realtime")
        let language = settings.targetLanguage
        if currentSession == nil {
            messages = []
            messageSnapshots = []
            let session = PracticeSession(
                type: practiceType,
                scenario: practiceScenario,
                sourceLanguage: language.rawValue,
                targetLanguage: language.rawValue,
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

    // MARK: - Settings
    public override func applySettings() async {
        isAutoPlayEnabled = settings.autoPlayEnabled

        if let session = currentSession, existingSessionId == nil {
            let language = settings.targetLanguage.rawValue
            session.sourceLanguage = language
            session.targetLanguage = language
            session.qualityMode = settings.qualityMode.rawValue
        }

        guard connectionState == .connected else { return }
        // 不再因开麦跳过：session.update 会话中可随时下发，跳过会让界面语言与服务端不一致

        do {
            let language = settings.targetLanguage
            try await realtimeClient.updateSession(
                model: settings.realtimeModel,
                sourceLanguage: language,
                targetLanguage: language,
                mode: sessionMode,
                extraInstructions: realtimeExtraInstructions(targetLanguage: language)
            )
        } catch {
            setError(.unknown(String(localized: "Couldn’t update the session: \(error.localizedDescription)", bundle: .module)))
        }
    }

    // MARK: - Message Playback
    public func playMessage(_ message: Message) async {
        await playMessageSnapshot(MessageBubbleSnapshot(message: message), logScope: logScope)
    }

    public func playSnapshot(_ snapshot: MessageBubbleSnapshot) async {
        await playMessageSnapshot(snapshot, logScope: logScope)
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
            logInfo("[\(logScope)] Deleted empty practice session during \(reason)")
        }
        currentSession = nil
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
        logInfo("[\(logScope)]Continued session over WebRTC, record connection mode set to webrtc")
    }

    /// 在已结束的记录上继续（「继续上次」、离页后回来再开始）时重新打开，
    /// 结束或离页时再写入新的结束时间，避免新消息挂在「已结束」的记录上
    private func reopenCurrentSessionIfEnded() {
        guard let session = currentSession, session.endTime != nil else { return }
        session.endTime = nil
        saveModelContext("reopen session")
        logInfo("[\(logScope)] Reopened ended practice session for continuation")
    }

    private func hasMessages(_ session: PracticeSession) -> Bool {
        !(session.messages?.isEmpty ?? true) || !messages.isEmpty
    }
}
