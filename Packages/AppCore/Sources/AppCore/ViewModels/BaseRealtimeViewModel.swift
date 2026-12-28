import Foundation
import SwiftUI
import Combine
import SwiftData
import AVFoundation

// MARK: - Base Realtime View Model
///
/// 所有使用 OpenAI Realtime API 的 ViewModel 的基类
/// 提取共同的初始化、回调设置、音频处理和错误处理逻辑
///
/// 注意：Swift 没有 protected 访问级别。
/// 子类需要访问的属性标记为 internal（默认），可以通过方法访问。
///
@MainActor
open class BaseRealtimeViewModel: ObservableObject {
    public struct PlaybackAudio: Sendable {
        public let data: Data
        public let sampleRate: Double

        public init(data: Data, sampleRate: Double) {
            self.data = data
            self.sampleRate = sampleRate
        }
    }

    // MARK: - Published Properties
    @Published public var vadState: VADState = .idle {
        didSet {
            if oldValue != vadState {
                logInfo("[StateMachine] VADState: \(oldValue.logName) -> \(vadState.logName)")
            }
        }
    }
    @Published public var connectionState: OpenAIRealtimeClient.ConnectionState = .disconnected
    @Published public var appError: AppError?
    @Published public var isAutoPlayEnabled = true
    @Published public private(set) var activePlaybackMessageId: UUID?
    @Published public private(set) var activePlaybackSpeed: PlaybackSpeed = .normal
    @Published public private(set) var activePlaybackIsPlaying = false
    /// 播放被系统中断后的暂停态（保留消息与进度，等待用户点「已暂停」续播）
    @Published public private(set) var activePlaybackIsPaused = false
    @Published public private(set) var activePlaybackProgress: PlaybackProgress = .zero

    // MARK: - Services (子类可访问)
    public let realtimeClient: OpenAIRealtimeClient
    public let audioRecorder: any AudioRecording
    public let audioPlayer: any AudioPlaying
    public let audioAssetStore: AudioAssetStore
    public let modelContext: ModelContext
    public let settings: AppSettings
    /// 当前会话记录的「进行中」登记：子类在 currentConversation / currentSession
    /// 变化时更新，设置页清空记录据此跳过仍被持有的会话
    public let activeRecordLease = ActiveRecordLease()

    // MARK: - Private State (通过方法访问)
    private var isRecording = false
    private var isMicrophoneEnabled = false  // 麦克风开关状态（用户控制）
    private var currentAudioBuffer: Data = Data()
    private var currentOutputText = ""
    private var currentInputTranscript = ""
    private var currentInputLanguageCode: String?
    /// 增量没带语言码（翻译专线恒为 "auto"）时，识别推迟到取用时做：
    /// 原先每个增量都对累积全文跑一次 NLLanguageRecognizer。记下当时的兜底语言，结果与逐增量识别一致
    private var deferredInputLanguageFallback: String?
    private var currentInputAudioBuffer: Data = Data()
    private var isCapturingInputAudio = false
    private var interruptionObserver: NSObjectProtocol?
    private var clientErrorCancellable: AnyCancellable?
    private var apiKeyChangeCancellable: AnyCancellable?
    private var standalonePlaybackCancellable: AnyCancellable?
    private var settingsChangeCancellable: AnyCancellable?
    /// 上次处理过的设置值：AppSettings 任何字段变化都会发 objectWillChange，
    /// 与这两份快照比对后只对会话相关的变化作出反应
    private var observedSessionSettings: SessionSettingsSnapshot?
    private var observedConnectionSignature: ConnectionSignature?
    private var activePlaybackFallbackTask: Task<Void, Never>?
    /// 音频上传串行链尾：每块音频按到达顺序发送，停止录音时可等待尾部发完再 commit
    private var audioUploadTail: Task<Void, Never>?
    /// 按住说话的目标状态与唯一驱动 Task（按下/松开只改目标，由驱动串行收敛）
    private var manualRecordingTarget = false
    private var manualRecordingDriver: Task<Void, Never>?
    /// 播放回调代次：每次安装新回调前递增，旧回调派发的过期 Task 据此自我失效
    var playbackCallbackGeneration = 0
    /// 用户气泡已以空转写落地后，迟到转写的回填目标（消息 ID + 登记时刻）
    private var lateTranscriptTarget: (messageId: UUID, createdAt: Date)?
    /// 迟到转写可回填进已建用户气泡的时间窗：超窗的转写大概率属于新话轮，
    /// 继续回填会把新话轮文本错配到上一轮气泡
    public let lateTranscriptBackfillWindow: TimeInterval = 10

    /// 当前会话记录里的连接模式（录制时的 WebRTC / WebSocket / 非实时）；nil 表示还没有会话记录。
    /// 「继续上次」载入的旧会话可能和当前设置不一样，朗读按钮和补合成都按它判断
    @Published public private(set) var recordedConnectionMode: String?

    /// 当前会话里没有缓存音频的 AI 消息是否按 WebRTC 规则处理（显示「无法朗读」、不补合成 TTS）。
    /// 有会话记录时按记录的连接模式，和历史详情一致；还没有记录时按当前设置
    public var isWebRTCAudioSession: Bool {
        guard let recordedConnectionMode else { return settings.isLiveWebRTCAudio }
        return ConnectionMode.isWebRTCRecording(recordedConnectionMode, fallback: settings.connectionMode)
    }

    // MARK: 关麦前旧话轮
    /// 服务端已发 speech_started、还没发 speech_stopped
    private var serverSpeechInProgress = false
    /// 关麦时服务端正处于说话中，且输入缓冲已被清空：服务端 VAD 状态仍停在「说话中」，
    /// 再开麦后它很快收尾成一轮，由此触发的回复和转写都属于关麦前，要丢弃
    private var staleSpeechTurnPending = false
    private var microphoneEnabledAt: Date?
    /// 旧话轮已收尾，下一个 response.created 是它触发的，要取消
    private var shouldCancelNextResponse = false
    /// 正在丢弃旧话轮回复的全部事件，直到 response.done
    private var isIgnoringStaleResponse = false
    /// 丢弃旧话轮的输入转写（收到一次完整转写或下一轮正常收尾为止）
    private var isIgnoringStaleTranscript = false
    /// 再开麦后多久内到达的 speech_stopped 算旧话轮：更晚的可能已包含用户新说的话，照常处理
    public let staleSpeechStopWindow: TimeInterval = 1.5

    // MARK: - Initialization
    public init(
        realtimeClient: OpenAIRealtimeClient? = nil,
        audioRecorder: any AudioRecording,
        audioPlayer: any AudioPlaying,
        modelContext: ModelContext,
        settings: AppSettings
    ) {
        self.realtimeClient = realtimeClient ?? OpenAIRealtimeClient(mode: settings.connectionMode)
        self.audioRecorder = audioRecorder
        self.audioPlayer = audioPlayer
        self.audioAssetStore = .shared
        self.modelContext = modelContext
        self.settings = settings

        isAutoPlayEnabled = settings.autoPlayEnabled
        setupCallbacks()
        setupAudioInterruptionObserver()
        // VM 自己订阅 Key 变更：会话页不在视图层级时（Mac 侧栏切到设置）也能收到
        apiKeyChangeCancellable = NotificationCenter.default
            .publisher(for: .apiKeyDidChange)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    await self?.handleAPIKeyChange()
                }
            }
        standalonePlaybackCancellable = NotificationCenter.default
            .publisher(for: .standalonePlaybackWillStart)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    await self?.handleStandalonePlaybackWillStart()
                }
            }
        // 设置变化由 VM 统一订阅，不再分散在各会话页的 onChange 里；
        // 页面不在视图层级时（Mac 侧栏切到设置）也能收到
        observedSessionSettings = currentSessionSettings
        observedConnectionSignature = currentConnectionSignature
        settingsChangeCancellable = settings.objectWillChange
            .sink { [weak self] _ in
                // objectWillChange 在赋值途中发出，下一轮再读取新值
                Task { @MainActor [weak self] in
                    await self?.handleSettingsChange()
                }
            }
    }

    // MARK: - Settings Observation
    private struct SessionSettingsSnapshot: Equatable {
        let qualityMode: QualityMode
        let sourceLanguage: Language
        let targetLanguage: Language
        let autoPlayEnabled: Bool
    }

    private var currentSessionSettings: SessionSettingsSnapshot {
        SessionSettingsSnapshot(
            qualityMode: settings.qualityMode,
            sourceLanguage: settings.sourceLanguage,
            targetLanguage: settings.targetLanguage,
            autoPlayEnabled: settings.autoPlayEnabled
        )
    }

    /// 模型 / 语言 / 自动播放变化只更新会话（applySettings，不重连）；
    /// 连接模式 / 线路变化走 handleConnectionSettingsChange
    private func handleSettingsChange() async {
        let sessionSettings = currentSessionSettings
        let connectionSignature = currentConnectionSignature
        let sessionSettingsChanged = sessionSettings != observedSessionSettings
        let connectionChanged = connectionSignature != observedConnectionSignature
        // 先同步记下再 await，同一批变化触发的后续通知不会重复处理
        observedSessionSettings = sessionSettings
        observedConnectionSignature = connectionSignature

        if sessionSettingsChanged {
            await applySettings()
        }
        if connectionChanged {
            await handleConnectionSettingsChange()
        }
    }

    /// 连接模式 / 线路变化：已连接且页面在场时立即重连；离开期间不重连，
    /// 返回页面时按离开时的连接配置比对后重连（restartSessionAfterPageAbsence）
    open func handleConnectionSettingsChange() async {
        guard connectionState == .connected else { return }
        if isAwayFromPage {
            logInfo("[BaseRealtimeViewModel] Deferred restart: connection settings changed while away")
            return
        }
        await restartSession()
    }

    /// 按当前设置重连会话；子类实现各自的结束 + 重新开始语义
    open func restartSession() async {}

    /// OpenAI API Key 被保存或删除后的处理；默认不做事，子类按会话语义重写
    open func handleAPIKeyChange() async {}

    /// 历史详情页等独立播放器即将出声：iOS 历史页以 sheet 弹出，下层会话页不挂起。
    /// 停掉自己的回放，开着麦则关麦，避免外放的历史音频被当成新输入送进会话；
    /// 不自动恢复，用户回到会话页后自行重新开麦
    private func handleStandalonePlaybackWillStart() async {
        await stopOwnPlaybackForSuspension()
        guard isMicrophoneEnabled || isRecording else { return }
        logInfo("[BaseRealtimeViewModel] Standalone playback started, microphone disabled")
        await disableMicrophone()
        showInfoHint(String(localized: "The microphone was turned off because past audio is playing", bundle: .module))
    }

    // MARK: - Setup
    /// 设置音频中断监听器
    private func setupAudioInterruptionObserver() {
        #if os(iOS)
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self else { return }
            guard let userInfo = notification.userInfo,
                  let typeValue = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeValue) else { return }

            if type == .began {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.setError(.audioInterrupted())
                    await self.stopLocalAudioCapture(
                        resetMicrophone: true,
                        clearInputBuffer: true,
                        clearOutputBuffer: false,
                        reason: "audio interruption"
                    )
                    self.vadState = .error(self.appError?.message ?? String(localized: "The system interrupted the audio", bundle: .module))
                }
            }
        }
        #endif
    }

    /// 设置各种回调
    private func setupCallbacks() {
        realtimeClient.$connectionState
            .assign(to: &$connectionState)

        // client 层错误统一落到 appError 单源；已有更具体的 appError 时保持不动（沿用旧的 appError 优先展示语义）
        clientErrorCancellable = realtimeClient.$errorMessage
            .sink { [weak self] message in
                guard let self, let message, self.appError == nil else { return }
                self.appError = AppError.unknown(message)
            }

        audioRecorder.onAudioData = { [weak self] audioData in
            guard let self else { return }
            // 串行链：保证音频块按采集顺序发送，并让停止录音能等到尾部块发完
            let previous = self.audioUploadTail
            self.audioUploadTail = Task { @MainActor [weak self] in
                await previous?.value
                await self?.streamAudioToServer(audioData)
                if self?.isCapturingInputAudio == true {
                    self?.appendToInputAudioBuffer(audioData)
                }
            }
        }

        audioRecorder.onStateChanged = { [weak self] state in
            guard case .error(let error) = state else { return }
            Task { @MainActor [weak self] in
                await self?.handleRecorderFailure(error)
            }
        }

        realtimeClient.onAudioReceived = { [weak self] audioData in
            await self?.routeReceivedAudio(audioData)
        }

        realtimeClient.onTextDelta = { [weak self] delta in
            await self?.routeOutputTextDelta(delta)
        }

        realtimeClient.onTranscriptDelta = { [weak self] delta, lang in
            await self?.routeInputTranscriptDelta(delta, language: lang)
        }

        realtimeClient.onTranscriptCompleted = { [weak self] text, lang in
            await self?.routeInputTranscript(text, language: lang)
        }

        realtimeClient.onTranslationDelta = { [weak self] delta, lang in
            await self?.routeTranslationTextDelta(delta, language: lang)
        }

        realtimeClient.onResponseStart = { [weak self] in
            await self?.routeResponseStart()
        }

        realtimeClient.onResponseDone = { [weak self] in
            await self?.routeResponseDone()
        }

        realtimeClient.onSpeechStarted = { [weak self] in
            Task { @MainActor [weak self] in
                self?.noteServerSpeechStarted()
            }
            // VAD模式下：服务器检测到语音开始，更新UI状态
            if self?.settings.vadAutoMode == true {
                Task { @MainActor [weak self] in
                    self?.isCapturingInputAudio = true
                    logInfo("[BaseRealtimeViewModel] Capturing input audio after speech start")

                    // 只在非处理状态时才更新，避免覆盖 response.create 后的 processing 状态
                    if self?.vadState != .processing && self?.vadState != .speaking {
                        self?.vadState = .listening
                        logInfo("[BaseRealtimeViewModel] Server detected speech started, state -> listening")
                    }
                }
            }
        }

        realtimeClient.onSpeechStopped = { [weak self] in
            // VAD模式下：服务器检测到语音结束
            // 注意：不要在这里设置 processing 状态，让 handleResponseStart 来设置
            // 否则可能会覆盖正在进行的响应状态
            Task { @MainActor [weak self] in
                // 关麦前开始的旧话轮收尾，不改任何本地状态
                guard self?.consumeServerSpeechStopped() == false else { return }
                // 手动录音模式下，服务端 VAD 检测到的停顿不代表本轮输入结束，
                // 继续累积直到用户手动停止（与 onSpeechStarted 的门控对称），
                // 否则本轮保存的用户音频资产会被提前截断
                guard self?.settings.vadAutoMode == true else { return }
                self?.isCapturingInputAudio = false
                logInfo("[BaseRealtimeViewModel] Server detected speech stopped, input audio capture paused")
            }
        }
    }

    // MARK: - Connection Management
    /// 断开连接
    public func disconnect() async {
        // 任何断开路径（手动结束/Key 变更/服务端断开/兜底超时）都终结
        // 「离开页面保活」契约，避免残留定时器与悬挂的恢复标志
        pageAbsentTimeoutTask?.cancel()
        pageAbsentTimeoutTask = nil
        isSuspendedForPageAbsence = false
        suspendedAt = nil
        restartPendingOnReturn = false
        resumeMicrophoneOnReturn = false
        resetStaleSpeechTurnState()
        await stopLocalAudioCapture(
            resetMicrophone: true,
            clearInputBuffer: true,
            clearOutputBuffer: true,
            reason: "disconnect"
        )
        await realtimeClient.disconnect()
        vadState = .idle
    }

    /// 会话启动中途失败时清理孤儿连接。connect 成功但后续步骤（如
    /// preparePlayback）抛错时，isSessionActive 尚未置位，endSession 的
    /// 守卫会早退——活跃连接若不在此断开将永不释放
    func cleanupOrphanConnectionIfNeeded() async {
        guard realtimeClient.connectionState == .connected else { return }
        logWarning("[BaseRealtimeViewModel] Cleaning up orphaned realtime connection after failed session start")
        await disconnect()
    }

    /// 会话启动失败的统一处理。连接中被 disconnect（离页 / 结束 / 换 Key）中止时
    /// 静默结束，不弹横幅；其余按错误类型提示
    func reportSessionStartFailure(_ error: Error) {
        if error is CancellationError {
            logInfo("[BaseRealtimeViewModel] Session start cancelled (disconnected while connecting)")
            vadState = .idle
            return
        }
        if let realtimeError = error as? RealtimeError, case .invalidAPIKey = realtimeError {
            setError(.invalidAPIKey())
        } else {
            setError(.connectionFailed(error.localizedDescription))
        }
        vadState = .error(appError?.message ?? String(localized: "Unknown error", bundle: .module))
    }

    // MARK: - Recording Control
    /// 真·按住说话：按下开始录音、松开停止并发送——仅 Realtime 线路的
    /// 手动提交模式消费按压事件（视图层按设置接线）；VAD 自动模式仍走点击
    /// 开关麦，Non-RT 维持点击开始/停止语义不变
    ///
    /// 同步方法：视图在按下/松开时直接调用，目标状态按事件顺序落定；实际的
    /// 开始/停止由唯一的驱动 Task 串行执行，启动完成后再核对最新目标，
    /// 松开事件不会因启动尚未完成而被丢弃（否则麦克风常开持续计费）
    public func setManualRecordingActive(_ active: Bool) {
        guard settings.appRoute != .nonRealtime, settings.vadAutoMode == false else { return }
        requestManualRecording(active)
    }

    @discardableResult
    private func requestManualRecording(_ active: Bool) -> Task<Void, Never> {
        manualRecordingTarget = active
        if let driver = manualRecordingDriver {
            return driver
        }
        let driver = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.driveManualRecordingToTarget()
        }
        manualRecordingDriver = driver
        return driver
    }

    private func driveManualRecordingToTarget() async {
        // defer 与最后一次目标核对在同一段同步执行内，新的请求要么被本轮看到，要么新建驱动
        defer { manualRecordingDriver = nil }
        while true {
            if manualRecordingTarget && !isRecording {
                await startRecordingManual()
                // 启动失败（未连接、权限、引擎错误等）：放弃本次按压，不反复重试
                if !isRecording {
                    manualRecordingTarget = false
                    return
                }
            } else if !manualRecordingTarget && isRecording {
                await stopRecordingManual()
                // 子类停止前置条件不满足而未停：以实际状态为准，避免空转
                if isRecording {
                    manualRecordingTarget = true
                    return
                }
            } else {
                return
            }
        }
    }

    /// 切换麦克风开关（VAD自动模式）或开始/停止录音（手动模式）
    public func toggleRecording() async {
        if settings.appRoute == .nonRealtime {
            if getIsRecording() {
                await stopNonRealtimeRecording()
            } else {
                await startNonRealtimeRecording()
            }
            return
        }

        if settings.vadAutoMode {
            // VAD自动模式：麦克风作为开关
            if isMicrophoneEnabled {
                await disableMicrophone()
            } else {
                await enableMicrophone()
            }
        } else {
            // 手动模式：与按住说话共用同一串行驱动，连点不会并发启动/停止
            let current = manualRecordingDriver != nil ? manualRecordingTarget : isRecording
            await requestManualRecording(!current).value
        }
    }

    // MARK: - VAD 自动模式：麦克风开关
    /// 启用麦克风（VAD自动模式）- 子类可覆盖
    open func enableMicrophone() async {
        guard connectionState == .connected else {
            setError(.connectionFailed(String(localized: "Not connected", bundle: .module)))
            return
        }

        do {
            logInfo("[BaseRealtimeViewModel] Enabling microphone (VAD auto mode)...")
            try await syncTurnDetectionWithInputMode()
            try await realtimeClient.clearAudioBuffer()
            clearInputAudioBuffer()
            setCurrentInputTranscript("")
            isCapturingInputAudio = true

            // WebRTC 模式下启用音频轨道
            realtimeClient.setLocalAudioEnabled(true)

            // 无论哪种模式，都需要启动 AudioRecorder 来保存音频数据用于后续播放
            let recorder = audioRecorder
            try await recorder.prepareRecording()
            try await recorder.startRecording()
            isRecording = true

            isMicrophoneEnabled = true
            microphoneEnabledAt = Date()
            vadState = .listening
            logInfo("[BaseRealtimeViewModel] Microphone enabled, waiting for speech...")
        } catch {
            // 复位录音器（start 失败会停在 .error），否则下一次 prepareRecording 被拒
            await audioRecorder.stopRecording()
            realtimeClient.setLocalAudioEnabled(false)
            isRecording = false
            isCapturingInputAudio = false
            isMicrophoneEnabled = false
            logError("[BaseRealtimeViewModel] Failed to enable microphone: \(error)")
            if let audioError = error as? AudioError, case .permissionDenied = audioError {
                setError(.microphonePermissionDenied())
                vadState = .error(appError?.message ?? String(localized: "Microphone access error", bundle: .module))
            } else {
                setError(.unknown(String(localized: "Couldn’t use the microphone: \(error.localizedDescription)", bundle: .module)))
                vadState = .error(appError?.message ?? String(localized: "Microphone access error", bundle: .module))
            }
        }
    }

    /// 禁用麦克风（VAD自动模式）- 子类可覆盖
    open func disableMicrophone() async {
        logInfo("[BaseRealtimeViewModel] Disabling microphone (VAD auto mode)...")

        let speechWasInProgress = serverSpeechInProgress
        // 服务端已收尾这一轮（speech_stopped 之后、回复生成中）再关麦：本轮转写和录音属于已提交的话轮，
        // 回复结束时要用来建用户气泡，不能清掉（否则这一轮只剩 AI 气泡）
        let keepsCommittedTurn = !speechWasInProgress && vadState == .processing
        let clearedServerBuffer = await stopLocalAudioCapture(
            resetMicrophone: true,
            clearInputBuffer: true,
            keepsLocalTurnData: keepsCommittedTurn,
            clearOutputBuffer: false,
            reason: "microphone disabled"
        )
        // 说到一半关麦且服务端缓冲已清空——这段话不会再被处理，服务端随后对它的收尾要忽略。
        // WebRTC 服务端 VAD 不清缓冲，关麦前说的话照常成为一轮，不标记
        if speechWasInProgress && clearedServerBuffer {
            serverSpeechInProgress = false
            staleSpeechTurnPending = true
            logInfo("[BaseRealtimeViewModel] Microphone disabled mid-speech, server turn marked stale")
            // 清缓冲不会让服务端 VAD 退出「说话中」，再开麦后它会把新进来的音频接在旧话轮上收尾
            // （语义检测下可能等好几秒）。关麦期间先关掉 turn_detection 让服务端丢掉这一轮，
            // 开麦时 syncTurnDetectionWithInputMode 再按设置恢复
            if realtimeClient.currentSessionKind == .voiceAgent {
                do {
                    try await realtimeClient.applyTurnDetection(nil)
                } catch {
                    logWarning("[BaseRealtimeViewModel] Failed to reset server VAD after mid-speech mute: \(error)")
                }
            }
        }
        vadState = .idle
        logInfo("[BaseRealtimeViewModel] Microphone disabled")
    }

    // MARK: - 手动模式：直接录音控制
    /// 开始录音（手动模式）- 子类可覆盖
    open func startRecordingManual() async {
        guard connectionState == .connected else {
            setError(.connectionFailed(String(localized: "Not connected", bundle: .module)))
            return
        }

        do {
            logInfo("[BaseRealtimeViewModel] Starting manual recording...")
            isAutoPlayEnabled = settings.autoPlayEnabled
            try await syncTurnDetectionWithInputMode()
            try await realtimeClient.clearAudioBuffer()
            clearInputAudioBuffer()
            setCurrentInputTranscript("")
            isCapturingInputAudio = true

            realtimeClient.setLocalAudioEnabled(true)

            let recorder = audioRecorder
            try await recorder.prepareRecording()
            try await recorder.startRecording()

            isRecording = true
            vadState = .recording
            logInfo("[BaseRealtimeViewModel] Manual recording started")
        } catch {
            // 复位录音器（start 失败会停在 .error），否则下一次 prepareRecording 被拒
            await audioRecorder.stopRecording()
            realtimeClient.setLocalAudioEnabled(false)
            isRecording = false
            isCapturingInputAudio = false
            logError("[BaseRealtimeViewModel] Failed to start manual recording: \(error)")
            if let audioError = error as? AudioError, case .permissionDenied = audioError {
                setError(.microphonePermissionDenied())
                vadState = .error(appError?.message ?? String(localized: "Microphone access error", bundle: .module))
            } else {
                setError(.unknown(String(localized: "Couldn’t use the microphone: \(error.localizedDescription)", bundle: .module)))
                vadState = .error(appError?.message ?? String(localized: "Microphone access error", bundle: .module))
            }
        }
    }

    /// 停止录音并提交（手动模式）- 子类可覆盖
    open func stopRecordingManual() async {
        logInfo("[BaseRealtimeViewModel] Stopping manual recording...")
        let recorder = audioRecorder
        await recorder.stopRecording()
        // isRecording 仍为 true，尾部音频块能通过上传守卫，发完后再 commit
        await drainPendingAudioUploads()
        realtimeClient.setLocalAudioEnabled(false)
        isRecording = false
        isCapturingInputAudio = false
        vadState = .processing

        do {
            if realtimeClient.currentSessionKind == .translation {
                logInfo("[BaseRealtimeViewModel] Manual mode: translation session stopped without commit/response.create")
                // 连续流翻译没有 commit/response 生命周期；手动停止时收尾 pending 翻译段，
                // 否则 vadState 已置 processing 却无事件把它恢复（与 disableMicrophone 的处理一致）
                // 无活动段（译文已在按住期间收尾，或按住没说话）时不会有事件把状态拉回，直接复位
                let didFinalize = await realtimeClient.finalizeTranslationSegment()
                if !didFinalize, vadState == .processing {
                    restoreReadyStateAfterResponse()
                }
            } else {
                logInfo("[BaseRealtimeViewModel] Manual mode: committing audio buffer...")
                try await realtimeClient.commitAudioBuffer()
                logInfo("[BaseRealtimeViewModel] Manual mode: creating response...")
                try await realtimeClient.createResponse()
                logInfo("[BaseRealtimeViewModel] Manual mode: response requested")
            }
        } catch {
            logError("[BaseRealtimeViewModel] Failed to stop manual recording: \(error)")
            setError(.unknown(String(localized: "Couldn’t generate a reply: \(error.localizedDescription)", bundle: .module)))
            vadState = .error(appError?.message ?? String(localized: "Couldn’t generate a reply", bundle: .module))
        }
    }

    /// 等待已排队的音频块全部发送 / 追加完成（停止录音后、commit 之前调用）
    public final func drainPendingAudioUploads() async {
        await audioUploadTail?.value
    }

    /// 会话的 turn_detection 与当前输入模式对齐：手动提交必须关闭服务端 VAD，
    /// 否则按住途中的停顿会被服务端自动提交并回复，松开后又重复 commit/response.create。
    /// 输入模式可在会话中切换，因此每次开麦前按需（值变化时才）发送 session.update
    private func syncTurnDetectionWithInputMode() async throws {
        guard realtimeClient.currentSessionKind == .voiceAgent else { return }
        try await realtimeClient.applyTurnDetection(settings.effectiveTurnDetectionAPIValue)
    }

    /// 录音中途录音器失效（设备变化后无法重建引擎等）：停掉采集并提示，避免假装在听
    private func handleRecorderFailure(_ error: AudioError) async {
        guard isRecording else { return }
        logError("[BaseRealtimeViewModel] Recorder failed while recording: \(error)")
        await stopLocalAudioCapture(
            resetMicrophone: true,
            clearInputBuffer: true,
            clearOutputBuffer: false,
            reason: "recorder failure"
        )
        setError(.unknown(String(localized: "Recording was interrupted. Turn the microphone on again.", bundle: .module)))
        vadState = .error(appError?.message ?? String(localized: "Recording was interrupted", bundle: .module))
    }

    // MARK: - Protected Accessors (子类可用)
    /// 获取录音状态
    public final func getIsRecording() -> Bool { isRecording }

    /// 设置录音状态
    public final func setIsRecording(_ value: Bool) { isRecording = value }

    /// 获取当前音频缓冲区
    public final func getCurrentAudioBuffer() -> Data { currentAudioBuffer }

    /// 设置当前音频缓冲区
    public final func setCurrentAudioBuffer(_ data: Data) { currentAudioBuffer = data }

    /// 追加音频数据到缓冲区
    public final func appendToAudioBuffer(_ data: Data) { currentAudioBuffer.append(data) }

    /// 获取当前输出文本
    public final func getCurrentOutputText() -> String { currentOutputText }

    /// 设置当前输出文本
    public final func setCurrentOutputText(_ text: String) { currentOutputText = text }

    /// 获取当前输入转录 (用户说的)
    public final func getCurrentInputTranscript() -> String { currentInputTranscript }

    /// 设置当前输入转录
    public final func setCurrentInputTranscript(_ text: String) {
        currentInputTranscript = text
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            currentInputLanguageCode = nil
            deferredInputLanguageFallback = nil
        }
    }

    public final func clearCurrentInputLanguage() {
        currentInputLanguageCode = nil
        deferredInputLanguageFallback = nil
    }

    public final func resolvedCurrentInputLanguage(fallback: String, text: String? = nil) -> String {
        if let currentInputLanguageCode {
            return currentInputLanguageCode
        }
        if let deferredInputLanguageFallback {
            return Language.detectedCode(in: currentInputTranscript, fallback: deferredInputLanguageFallback)
        }
        if let text {
            return Language.detectedCode(in: text, fallback: fallback)
        }
        return fallback
    }

    /// 获取当前输入音频缓冲区 (用户说的)
    public final func getCurrentInputAudioBuffer() -> Data { currentInputAudioBuffer }

    /// 清空当前输入音频缓冲区
    public final func clearInputAudioBuffer() { currentInputAudioBuffer = Data() }

    public final func setInputAudioCaptureEnabled(_ value: Bool) { isCapturingInputAudio = value }

    /// 追加音频数据到输入缓冲区
    /// 注意：此方法无条件追加。消息级别的音频隔离由录音开始和响应完成时清空缓冲区实现。
    public final func appendToInputAudioBuffer(_ data: Data) {
        currentInputAudioBuffer.append(data)
    }

    // MARK: - Audio Streaming
    /// 将音频流发送到服务器
    open func streamAudioToServer(_ audioData: Data) async {
        if settings.appRoute == .nonRealtime {
            return
        }

        guard connectionState == .connected else {
            return
        }
        // VAD自动模式：麦克风开关控制音频上传
        // 手动模式：只要录音中就开始上传
        if settings.vadAutoMode {
            guard isMicrophoneEnabled else { return }
        } else {
            guard isRecording else { return }
        }
        do {
            try await realtimeClient.sendAudio(audioData)
        } catch {
            logError("[BaseRealtimeViewModel] Failed to stream audio: \(error)")
        }
    }

    // MARK: - Message Handling Hooks
    /// 处理接收到的音频 - 子类可以重写
    open func handleReceivedAudio(_ audioData: Data) async {
        logInfo("[BaseRealtimeViewModel] Received audio data: \(audioData.count) bytes, total buffer: \(currentAudioBuffer.count + audioData.count) bytes")
        currentAudioBuffer.append(audioData)
    }

    /// 处理输出文本增量（response.output_text.delta）——子类可以重写
    open func handleOutputTextDelta(_ delta: String) async {
        currentOutputText += delta
        logDebug("[BaseRealtimeViewModel] Output text delta chars=\(delta.count) total=\(currentOutputText.count)")
    }

    /// 处理输入转录增量（translation 专线的 session.input_transcript.delta）——子类可以重写。
    /// 增量流不经过内部提示词过滤：内部提示词以完整句随 completed 事件到达，此处逐段过滤无法工作
    open func handleInputTranscriptDelta(_ delta: String, language: String) async {
        currentInputTranscript += delta
        currentInputLanguageCode = Language.normalizedCode(from: language)
        deferredInputLanguageFallback = currentInputLanguageCode == nil ? settings.targetLanguage.rawValue : nil
    }

    /// 处理完整输入转录（transcription.completed，全量替换语义；用户说的）——子类可以重写
    open func handleInputTranscript(_ text: String, language: String) async {
        let sanitized = sanitizedInputTranscript(text)
        guard !sanitized.isEmpty else {
            logInfo("[BaseRealtimeViewModel] Ignored empty/internal input transcript, language: \(language)")
            return
        }
        currentInputLanguageCode = Language.normalizedCode(from: language)
            ?? Language.detectedCode(in: sanitized, fallback: settings.targetLanguage.rawValue)
        deferredInputLanguageFallback = nil
        logInfo("[BaseRealtimeViewModel] Input transcript received: '\(loggableContent(sanitized))', language: \(language), resolvedLanguage: \(currentInputLanguageCode ?? "nil")")
        currentInputTranscript = sanitized
    }

    /// 处理翻译/转录文本增量（output_transcript.delta / audio_transcript.delta）——子类可以重写
    open func handleTranslationTextDelta(_ delta: String, language: String) async {
        currentOutputText += delta
        logDebug("[BaseRealtimeViewModel] Translation text delta chars=\(delta.count) total=\(currentOutputText.count)")
    }

    /// 响应开始 - 子类可以重写
    open func handleResponseStart() async {
        vadState = .processing
        currentAudioBuffer = Data()
        currentOutputText = ""
    }

    /// 响应完成 - 子类必须重写
    open func handleResponseDone() async {
        fatalError("子类必须实现 handleResponseDone()")
    }

    // MARK: - Non-Realtime Pipeline
    open var nonRealtimeSystemPrompt: String {
        Locale.interfaceIsChinese
            ? "你是一个语音助手。根据用户转写文本，直接给出简短自然的回复。不要使用 Markdown、JSON、前缀标签或解释性说明。"
            : "You are a voice assistant. Based on the transcript of the user's speech, give a short, natural reply. Do not use Markdown, JSON, prefix labels or explanatory notes."
    }

    open func handleNonRealtimeExchange(
        transcript: String,
        responseText: String,
        userAudioAssetId: String?,
        assistantAudioAssetId: String?,
        assistantAudioData: Data?
    ) async {
        fatalError("子类必须实现 handleNonRealtimeExchange(...)")
    }

    private func startNonRealtimeRecording() async {
        guard connectionState == .connected else {
            setError(.connectionFailed(String(localized: "The Non-Realtime session hasn’t started", bundle: .module)))
            return
        }

        do {
            dismissError()
            clearInputAudioBuffer()
            setCurrentInputTranscript("")
            setCurrentOutputText("")
            setInputAudioCaptureEnabled(true)

            let recorder = audioRecorder
            try await recorder.prepareRecording()
            try await recorder.startRecording()

            setIsRecording(true)
            vadState = .recording
            logInfo("[BaseRealtimeViewModel] Non-Realtime recording started")
        } catch {
            logError("[BaseRealtimeViewModel] Failed to start Non-Realtime recording: \(error)")
            if let audioError = error as? AudioError, case .permissionDenied = audioError {
                setError(.microphonePermissionDenied())
            } else {
                setError(.unknown(String(localized: "Couldn’t use the microphone: \(error.localizedDescription)", bundle: .module)))
            }
            vadState = .error(appError?.message ?? String(localized: "Microphone access error", bundle: .module))
        }
    }

    private func stopNonRealtimeRecording() async {
        logInfo("[BaseRealtimeViewModel] Non-Realtime recording stopped, processing...")

        let recorder = audioRecorder
        await recorder.stopRecording()
        await drainPendingAudioUploads()
        setIsRecording(false)
        setInputAudioCaptureEnabled(false)
        vadState = .processing

        let userAudioData = getCurrentInputAudioBuffer()

        do {
            let result = try await NonRealtimePipelineService.shared.process(
                pcm16Audio: userAudioData,
                settings: settings,
                systemPrompt: nonRealtimeSystemPrompt,
                history: nonRealtimeHistory
            )
            // 管线成功后才落盘用户音频：失败时不会留下没有消息引用的孤儿资产
            let userAssetId: String? = userAudioData.isEmpty ? nil : await audioAssetStore.save(userAudioData)

            await handleNonRealtimeExchange(
                transcript: result.transcript,
                responseText: result.responseText,
                userAudioAssetId: userAssetId,
                assistantAudioAssetId: result.speechAssetId,
                assistantAudioData: result.speechData
            )

            clearInputAudioBuffer()
            setCurrentInputTranscript("")
            setCurrentOutputText("")

            if let speechFailure = result.speechFailure {
                setError(.speechSynthesisFailed(speechFailure))
            }
        } catch let error as NonRealtimePipelineError {
            setError(.unknown(error.localizedDescription))
            vadState = .error(appError?.message ?? String(localized: "Non-Realtime processing failed", bundle: .module))
        } catch OpenAITTSError.invalidAPIKey {
            setError(.invalidAPIKey())
            vadState = .error(appError?.message ?? String(localized: "API key error", bundle: .module))
        } catch {
            setError(.unknown(String(localized: "Non-Realtime processing failed: \(error.localizedDescription)", bundle: .module)))
            vadState = .error(appError?.message ?? String(localized: "Non-Realtime processing failed", bundle: .module))
        }
    }

    open var nonRealtimeHistory: [ChatMessage] {
        []
    }

    // MARK: - Microphone State
    /// 获取麦克风开关状态（VAD自动模式）
    public final func getIsMicrophoneEnabled() -> Bool { isMicrophoneEnabled }

    /// 重置麦克风状态（断开连接时调用）
    public final func resetMicrophoneState() {
        isMicrophoneEnabled = false
        isRecording = false
        isCapturingInputAudio = false
    }

    public final func restoreReadyStateAfterResponse() {
        if settings.vadAutoMode && isMicrophoneEnabled {
            vadState = .listening
        } else {
            vadState = .idle
        }
    }

    /// 返回是否真的清空了服务端输入缓冲
    @discardableResult
    private func stopLocalAudioCapture(
        resetMicrophone: Bool,
        clearInputBuffer: Bool,
        keepsLocalTurnData: Bool = false,
        clearOutputBuffer: Bool,
        reason: String
    ) async -> Bool {
        let hadRecorderState = isRecording || isMicrophoneEnabled || isCapturingInputAudio || audioRecorder.currentState != .idle
        if hadRecorderState {
            logInfo("[BaseRealtimeViewModel] Stopping local audio capture (\(reason))")
        }

        isRecording = false
        isCapturingInputAudio = false
        manualRecordingTarget = false
        if resetMicrophone {
            isMicrophoneEnabled = false
        }
        realtimeClient.setLocalAudioEnabled(false)
        await audioRecorder.stopRecording()

        var clearedServerBuffer = false
        if clearInputBuffer {
            // 看 Realtime 连接本身：非实时线路的 connectionState 是 VM 自己置的 .connected，
            // 底层没有连接，清缓冲必然 notConnected
            if realtimeClient.connectionState == .connected {
                do {
                    clearedServerBuffer = try await realtimeClient.clearAudioBuffer()
                    if clearedServerBuffer {
                        logInfo("[BaseRealtimeViewModel] Cleared server input audio buffer (\(reason))")
                    }
                } catch {
                    logError("[BaseRealtimeViewModel] Failed to clear server input audio buffer (\(reason)): \(error)")
                }
            }
            if !keepsLocalTurnData {
                clearInputAudioBuffer()
                setCurrentInputTranscript("")
            }
        }
        if clearOutputBuffer {
            setCurrentAudioBuffer(Data())
            setCurrentOutputText("")
        }
        return clearedServerBuffer
    }

    // MARK: - 旧话轮过滤
    private func noteServerSpeechStarted() {
        serverSpeechInProgress = true
        // 服务端开始了新的一轮：旧话轮已被服务端自行结束，不会再有它的收尾和回复
        staleSpeechTurnPending = false
        shouldCancelNextResponse = false
    }

    /// 返回 true 表示这次 speech_stopped 属于关麦前的旧话轮，调用方不再处理
    private func consumeServerSpeechStopped() -> Bool {
        serverSpeechInProgress = false
        guard staleSpeechTurnPending else {
            // 正常的一轮已收尾：旧话轮的转写如果还没来，之后来的都属于这一轮
            isIgnoringStaleTranscript = false
            return false
        }
        staleSpeechTurnPending = false
        if isMicrophoneEnabled, let enabledAt = microphoneEnabledAt,
           Date().timeIntervalSince(enabledAt) > staleSpeechStopWindow {
            return false
        }
        shouldCancelNextResponse = true
        isIgnoringStaleTranscript = true
        logInfo("[BaseRealtimeViewModel] Ignoring server turn that started before the microphone was turned off")
        return true
    }

    private func routeReceivedAudio(_ audioData: Data) async {
        guard !isIgnoringStaleResponse else { return }
        await handleReceivedAudio(audioData)
    }

    private func routeOutputTextDelta(_ delta: String) async {
        guard !isIgnoringStaleResponse else { return }
        await handleOutputTextDelta(delta)
    }

    private func routeTranslationTextDelta(_ delta: String, language: String) async {
        guard !isIgnoringStaleResponse else { return }
        await handleTranslationTextDelta(delta, language: language)
    }

    private func routeInputTranscriptDelta(_ delta: String, language: String) async {
        guard !isIgnoringStaleTranscript else { return }
        await handleInputTranscriptDelta(delta, language: language)
    }

    private func routeResponseStart() async {
        guard shouldCancelNextResponse else {
            await handleResponseStart()
            return
        }
        shouldCancelNextResponse = false
        isIgnoringStaleResponse = true
        logInfo("[BaseRealtimeViewModel] Cancelling response triggered by the stale turn")
        do {
            try await realtimeClient.cancelResponse()
        } catch {
            logWarning("[BaseRealtimeViewModel] Failed to cancel stale response: \(error)")
        }
    }

    private func routeResponseDone() async {
        guard isIgnoringStaleResponse else {
            await handleResponseDone()
            return
        }
        isIgnoringStaleResponse = false
        setCurrentAudioBuffer(Data())
        setCurrentOutputText("")
        restoreReadyStateAfterResponse()
        logInfo("[BaseRealtimeViewModel] Dropped stale response, no messages saved")
    }

    private func routeInputTranscript(_ text: String, language: String) async {
        guard isIgnoringStaleTranscript else {
            await handleInputTranscript(text, language: language)
            return
        }
        isIgnoringStaleTranscript = false
        setCurrentInputTranscript("")
        logInfo("[BaseRealtimeViewModel] Dropped input transcript of the stale turn")
    }

    private func resetStaleSpeechTurnState() {
        serverSpeechInProgress = false
        staleSpeechTurnPending = false
        microphoneEnabledAt = nil
        shouldCancelNextResponse = false
        isIgnoringStaleResponse = false
        isIgnoringStaleTranscript = false
    }

    // MARK: - Error Handling
    public func dismissError() {
        appError = nil
    }

    public func setError(_ error: AppError) {
        appError = error
    }

    // MARK: - Persistence
    /// SwiftData 落库：失败时记日志并提示，避免消息只在界面上存在、
    /// 实际未持久化却毫无提示
    @discardableResult
    public final func saveModelContext(_ reason: String) -> Bool {
        do {
            try modelContext.save()
            return true
        } catch {
            logError("[\(type(of: self))] SwiftData save failed (\(reason)): \(error)")
            setError(.unknown(String(localized: "Couldn’t save the record: \(error.localizedDescription)", bundle: .module)))
            return false
        }
    }

    // MARK: - Recorded Connection Mode
    /// 子类在会话记录变化时同步（currentSession / currentConversation 的 didSet、init）
    public final func syncRecordedConnectionMode(_ mode: String?) {
        if recordedConnectionMode != mode {
            recordedConnectionMode = mode
        }
    }

    // MARK: - Late Transcript Backfill
    /// 登记回填目标：用户气泡已以空转写落地（转写晚于回复到达或等待超时）
    public final func registerLateTranscriptTarget(messageId: UUID) {
        lateTranscriptTarget = (messageId: messageId, createdAt: Date())
    }

    public final func clearLateTranscriptTarget() {
        lateTranscriptTarget = nil
    }

    /// 迟到转写在时间窗内回填进已建的用户气泡，避免文本滞留在
    /// currentInputTranscript 被下一轮错误认领
    /// - Parameter isComplete: 完整转写（completed 事件）一次回填即收口；增量流保持目标直到窗口结束
    /// - Returns: 是否完成了回填
    @discardableResult
    public final func backfillLateTranscriptIfNeeded(_ text: String, isComplete: Bool) -> Bool {
        guard let target = lateTranscriptTarget else { return false }

        guard Date().timeIntervalSince(target.createdAt) <= lateTranscriptBackfillWindow,
              replaceUserMessageText(messageId: target.messageId, with: text) else {
            lateTranscriptTarget = nil
            return false
        }

        logInfo("[\(type(of: self))] Backfilled late transcript into message \(target.messageId): '\(loggableContent(text))'")
        saveModelContext("late transcript backfill")

        if isComplete {
            lateTranscriptTarget = nil
            setCurrentInputTranscript("")
        }
        return true
    }

    /// 子类实现：把指定用户消息的原文替换为 text 并刷新对应快照；找不到消息时返回 false
    open func replaceUserMessageText(messageId: UUID, with text: String) -> Bool {
        false
    }

    // MARK: - Optional Speech Synthesis
    /// 文本已经生成、朗读只是附加时用：合成失败不抛错，返回 nil 并提示“文字已保存，可再点朗读”
    public func synthesizeOptionalSpeech(_ text: String) async -> (data: Data, assetId: String?)? {
        do {
            return try await OpenAITTSService.shared.cachedSpeech(
                input: text,
                voice: settings.selectedVoice,
                assetStore: audioAssetStore
            )
        } catch OpenAITTSError.invalidAPIKey {
            setError(.invalidAPIKey())
        } catch {
            logWarning("[BaseRealtimeViewModel] Optional TTS failed, text kept: \(error.localizedDescription)")
            setError(.speechSynthesisFailed(error.localizedDescription))
        }
        return nil
    }

    // MARK: - Playback Audio Resolution
    /// 解析消息可播放音频：优先复用已有资产；只有没有音频且允许时才走补充 TTS。
    public func resolvePlaybackAudio(for message: Message) async -> PlaybackAudio? {
        if let data = message.audioData {
            return PlaybackAudio(data: data, sampleRate: AudioConfig.playbackSampleRate(isUser: message.isUser))
        }

        if let assetId = message.audioAssetId,
           let data = await audioAssetStore.load(assetId) {
            return PlaybackAudio(data: data, sampleRate: AudioConfig.playbackSampleRate(isUser: message.isUser, assetId: assetId))
        }

        guard shouldGenerateTTS(for: message) else {
            return nil
        }

        let text = ttsInputText(for: message)
        guard !text.isEmpty else {
            return nil
        }

        do {
            let speech = try await OpenAITTSService.shared.cachedSpeech(
                input: text,
                voice: settings.selectedVoice,
                assetStore: audioAssetStore
            )
            message.audioAssetId = speech.assetId
            saveModelContext("tts asset id")
            return PlaybackAudio(data: speech.data, sampleRate: AudioConfig.outputSampleRate)
        } catch OpenAITTSError.invalidAPIKey {
            setError(.invalidAPIKey())
        } catch {
            setError(.playbackFailed(error.localizedDescription))
        }

        return nil
    }

    public func resolvePlaybackAudio(for snapshot: MessageBubbleSnapshot) async -> PlaybackAudio? {
        if let data = snapshot.audioData {
            return PlaybackAudio(data: data, sampleRate: AudioConfig.playbackSampleRate(isUser: snapshot.isUser))
        }

        if let assetId = snapshot.audioAssetId,
           let data = await audioAssetStore.load(assetId) {
            return PlaybackAudio(data: data, sampleRate: AudioConfig.playbackSampleRate(isUser: snapshot.isUser, assetId: assetId))
        }

        guard shouldGenerateTTS(for: snapshot) else {
            return nil
        }

        let text = ttsInputText(for: snapshot)
        guard !text.isEmpty else {
            return nil
        }

        do {
            let speech = try await OpenAITTSService.shared.cachedSpeech(
                input: text,
                voice: settings.selectedVoice,
                assetStore: audioAssetStore
            )
            return PlaybackAudio(data: speech.data, sampleRate: AudioConfig.outputSampleRate)
        } catch OpenAITTSError.invalidAPIKey {
            setError(.invalidAPIKey())
        } catch {
            setError(.playbackFailed(error.localizedDescription))
        }

        return nil
    }

    private func shouldGenerateTTS(for message: Message) -> Bool {
        // WebRTC assistant audio has already been generated by Realtime and played through
        // the remote media track. Do not synthesize it again just because it is not cached.
        // 判断依据是消息所属会话的录制模式（与历史页一致），而非当前全局设置——
        // 否则 WebRTC 录制的会话在切到 WebSocket 设置后会被重复合成（额外成本、音色不一致）
        let recorded = message.conversation?.connectionMode ?? message.practiceSession?.connectionMode
        let isWebRTC = ConnectionMode.isWebRTCRecording(recorded, fallback: settings.connectionMode)
        return !(isWebRTC && !message.isUser)
    }

    private func shouldGenerateTTS(for snapshot: MessageBubbleSnapshot) -> Bool {
        // 按会话记录的连接模式判断，不看当前设置：「继续上次」载入的 WebRTC 会话在 WS 设置下
        // 不能补合成（Realtime 已生成过、禁止重复 TTS）；非实时会话允许补合成
        !(isWebRTCAudioSession && !snapshot.isUser)
    }

    private func ttsInputText(for message: Message) -> String {
        if let translated = message.translatedText,
           !translated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return translated.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return message.originalText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func ttsInputText(for snapshot: MessageBubbleSnapshot) -> String {
        if let translated = snapshot.translatedText,
           !translated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return translated.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return snapshot.originalText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Snapshot Playback
    /// 播放值类型消息快照，避免 macOS 高频消息视图在按钮点击时回查 SwiftData `Message`。
    /// 点击节奏：首次正常播放；播放中点击停止；再次点击同一条消息切换慢速/正常。
    public final func playMessageSnapshot(_ snapshot: MessageBubbleSnapshot, logScope: String = "BaseRealtimeViewModel") async {
        await togglePlayback(messageId: snapshot.id, logScope: logScope) {
            await self.resolvePlaybackAudio(for: snapshot)
        }
    }

    /// 同 `playMessageSnapshot`，但按 SwiftData `Message` 解析音频：TTS 判断用消息所属会话的
    /// 录制模式（非实时会话不按 WebRTC 处理），补合成的 TTS 资产 id 回写到消息
    public final func playStoredMessage(_ message: Message, logScope: String = "BaseRealtimeViewModel") async {
        await togglePlayback(messageId: message.id, logScope: logScope) {
            await self.resolvePlaybackAudio(for: message)
        }
    }

    private func togglePlayback(
        messageId: UUID,
        logScope: String,
        resolve: () async -> PlaybackAudio?
    ) async {
        guard let playbackAudio = await resolve() else {
            logError("[\(logScope)] Playback audio unavailable for message \(messageId)")
            setError(.unknown(String(localized: "This message has no audio", bundle: .module)))
            if vadState == .speaking || vadState == .processing || vadState == .awaitingConfirmation {
                restoreReadyStateAfterResponse()
            }
            return
        }

        if activePlaybackMessageId == messageId && activePlaybackIsPaused {
            logInfo("[\(logScope)] Resuming paused playback for message \(messageId)")
            await audioPlayer.resume()
            return
        }

        if activePlaybackMessageId == messageId && activePlaybackIsPlaying {
            logInfo("[\(logScope)] Stopping playback for message \(messageId)")
            cancelActivePlaybackFallback()
            await audioPlayer.stop()
            activePlaybackMessageId = messageId
            activePlaybackIsPlaying = false
            if vadState == .speaking {
                restoreReadyStateAfterResponse()
            }
            return
        }

        if activePlaybackIsPlaying {
            logInfo("[\(logScope)] Stopping current playback before playing message \(messageId)")
            cancelActivePlaybackFallback()
            invalidateActivePlaybackCallbacks()
            await audioPlayer.stop()
            activePlaybackIsPlaying = false
        }

        let speed: PlaybackSpeed = activePlaybackMessageId == messageId ? activePlaybackSpeed.toggle() : .normal
        activePlaybackMessageId = messageId
        activePlaybackSpeed = speed
        activePlaybackProgress = .zero
        activePlaybackIsPaused = false

        let wasRecording = getIsRecording()
        do {
            if wasRecording {
                let recorder = audioRecorder
                await recorder.stopRecording()
                realtimeClient.setLocalAudioEnabled(false)
                setIsRecording(false)
                logInfo("[\(logScope)] Stopped recording before playback")
            }

            setupActivePlaybackCallbacks(wasRecording: wasRecording, logScope: logScope)
            scheduleActivePlaybackFallback(messageId: messageId, audio: playbackAudio, speed: speed, logScope: logScope)

            vadState = .speaking
            activePlaybackIsPlaying = true
            logInfo("[\(logScope)] Playback start message=\(messageId) bytes=\(playbackAudio.data.count) sampleRate=\(playbackAudio.sampleRate) speed=\(speed.displayText)")
            try await audioPlayer.play(playbackAudio.data, speed: speed, sampleRate: playbackAudio.sampleRate)
        } catch {
            logError("[\(logScope)] Playback failed: \(error)")
            cancelActivePlaybackFallback()
            activePlaybackMessageId = nil
            activePlaybackIsPlaying = false
            activePlaybackProgress = .zero
            // 播放失败同样要恢复此前停掉的录音，否则采集静默停止、UI 却显示监听中
            await resumeRecordingAfterPlaybackIfNeeded(wasRecording: wasRecording, logScope: logScope)
            setError(.playbackFailed(error.localizedDescription))
            restoreReadyStateAfterResponse()
        }
    }

    public final func resetActivePlaybackState() async {
        cancelActivePlaybackFallback()
        // 主动重置 ≠ 自然播完：stop() 触发的 .idle 回调不得触发「恢复录音」，
        // 否则 endSession 与该回调竞态会在会话结束后复活麦克风（僵尸录音）
        invalidateActivePlaybackCallbacks()
        if activePlaybackIsPlaying {
            await audioPlayer.stop()
        }
        activePlaybackMessageId = nil
        activePlaybackSpeed = .normal
        activePlaybackIsPlaying = false
        activePlaybackIsPaused = false
        activePlaybackProgress = .zero
    }

    private func setupActivePlaybackCallbacks(wasRecording: Bool, logScope: String) {
        playbackCallbackGeneration += 1
        let generation = playbackCallbackGeneration
        audioPlayer.onStateChanged = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self, self.playbackCallbackGeneration == generation else { return }

                switch state {
                case .playing:
                    self.activePlaybackIsPlaying = true
                    self.activePlaybackIsPaused = false
                case .finished:
                    self.cancelActivePlaybackFallback()
                    self.activePlaybackIsPlaying = false
                    self.activePlaybackIsPaused = false
                    self.activePlaybackProgress = .zero
                    logInfo("[\(logScope)] Playback finished")
                    await self.resumeRecordingAfterPlaybackIfNeeded(wasRecording: wasRecording, logScope: logScope)
                    self.restoreReadyStateAfterResponse()
                case .idle:
                    self.cancelActivePlaybackFallback()
                    self.activePlaybackIsPlaying = false
                    self.activePlaybackIsPaused = false
                    self.activePlaybackProgress = .zero
                    await self.resumeRecordingAfterPlaybackIfNeeded(wasRecording: wasRecording, logScope: logScope)
                    if self.vadState == .speaking {
                        self.restoreReadyStateAfterResponse()
                    }
                case .paused:
                    // 播放被系统中断（来电/闹铃）：保留消息与进度等待用户续播，
                    // 不恢复录音（播放未真正结束）
                    self.cancelActivePlaybackFallback()
                    self.activePlaybackIsPlaying = false
                    self.activePlaybackIsPaused = true
                case .error(let error):
                    self.cancelActivePlaybackFallback()
                    self.activePlaybackMessageId = nil
                    self.activePlaybackIsPlaying = false
                    self.activePlaybackIsPaused = false
                    self.activePlaybackProgress = .zero
                    self.setError(.playbackFailed(error.localizedDescription))
                    self.restoreReadyStateAfterResponse()
                case .loading:
                    break
                }
            }
        }

        audioPlayer.onProgressChanged = { [weak self] progress in
            Task { @MainActor [weak self] in
                guard let self, self.playbackCallbackGeneration == generation else { return }
                self.activePlaybackProgress = progress
            }
        }
    }

    /// 使当前已安装的播放回调失效。切换播放目标时旧回调闭包虽被覆盖，
    /// 但其 stop 事件派发的 Task 仍携带旧的 wasRecording,晚到执行会把
    /// 麦克风在新播放期间重新打开——递增代次让这些过期 Task 直接忽略。
    func invalidateActivePlaybackCallbacks() {
        playbackCallbackGeneration += 1
    }

    private func resumeRecordingAfterPlaybackIfNeeded(wasRecording: Bool, logScope: String) async {
        // 新一轮播放可能已经开始（切换气泡等场景），播放期间绝不能恢复录音，
        // 否则麦克风会把扬声器输出当作用户语音采集上传
        guard !activePlaybackIsPlaying else { return }
        // 会话已结束/断开时绝不复活麦克风：endSession 与播放停止回调存在
        // MainActor 竞态，不加此守卫会产生结束后的僵尸录音（音频会话被
        // 重新激活、系统录音指示灯常亮）
        guard connectionState == .connected else {
            logInfo("[\(logScope)] Skip resuming recording after playback (session not connected)")
            return
        }
        guard wasRecording, getIsRecording() == false else { return }

        do {
            let recorder = audioRecorder
            try await recorder.prepareRecording()
            try await recorder.startRecording()
            realtimeClient.setLocalAudioEnabled(true)
            setIsRecording(true)
            logInfo("[\(logScope)] Resumed recording after playback")
        } catch {
            realtimeClient.setLocalAudioEnabled(false)
            setIsRecording(false)
            setError(.unknown(String(localized: "Couldn’t resume recording: \(error.localizedDescription)", bundle: .module)))
            logError("[\(logScope)] Failed to resume recording after playback: \(error)")
        }
    }

    private func scheduleActivePlaybackFallback(messageId: UUID, audio: PlaybackAudio, speed: PlaybackSpeed, logScope: String) {
        cancelActivePlaybackFallback()
        let duration = activePlaybackDuration(for: audio, speed: speed)
        let delay = max(duration + 1.5, 1.5)
        logInfo("[\(logScope)] Playback fallback scheduled message=\(messageId) delay=\(String(format: "%.2f", delay))s")

        activePlaybackFallbackTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            await self?.forceResetActivePlaybackIfNeeded(messageId: messageId, logScope: logScope)
        }
    }

    private func cancelActivePlaybackFallback() {
        activePlaybackFallbackTask?.cancel()
        activePlaybackFallbackTask = nil
    }

    private func activePlaybackDuration(for audio: PlaybackAudio, speed: PlaybackSpeed) -> TimeInterval {
        guard audio.sampleRate > 0, speed.rawValue > 0 else { return 0 }
        return Double(audio.data.count / 2) / audio.sampleRate / Double(speed.rawValue)
    }

    private func forceResetActivePlaybackIfNeeded(messageId: UUID, logScope: String) async {
        guard activePlaybackMessageId == messageId, activePlaybackIsPlaying else { return }
        logWarning("[\(logScope)] Playback fallback reset triggered for message \(messageId)")
        activePlaybackFallbackTask = nil
        await audioPlayer.stop()
        activePlaybackIsPlaying = false
        activePlaybackProgress = .zero
        if vadState == .speaking {
            restoreReadyStateAfterResponse()
        }
    }

    // MARK: - Audio Session Lifecycle
    /// 移除音频中断监听器
    func removeAudioInterruptionObserver() {
        if let interruptionObserver {
            NotificationCenter.default.removeObserver(interruptionObserver)
            self.interruptionObserver = nil
        }
    }

    /// 确保音频中断监听器已注册（幂等）
    func ensureAudioInterruptionObserver() {
        guard interruptionObserver == nil else { return }
        setupAudioInterruptionObserver()
    }

    /// 释放音频会话（deactivate）
    // MARK: - Page Absence Suspension（离开会话页停采集保连接）
    /// 离开会话页后连接保活的兜底时限：超时自动结束会话，防遗忘泄漏
    /// （合理区间 3-5 分钟，取 3 分钟下限控成本）
    public static let pageAbsentSessionTimeout: TimeInterval = 180
    /// 信息提示（如返回页面后的「麦克风已恢复」）自动消失时长
    public static let infoHintDuration: TimeInterval = 4

    private var pageAbsentTimeoutTask: Task<Void, Never>?
    private var resumeMicrophoneOnReturn = false
    private(set) public var isSuspendedForPageAbsence = false
    /// 挂起时刻：iOS 进后台后进程可能被冻结、计时器不走，返回时按墙钟补判超时
    private var suspendedAt: Date?
    /// 离开期间发生了需要重连的变化（如换 Key），返回页面时重连
    private var restartPendingOnReturn = false

    /// 页面在场的目标状态：视图同步更新目标，由唯一驱动 Task 串行收敛，
    /// 挂起流程的 await 间隙里到达的返回事件不会被「尚未挂起」吞掉
    private var pageVisibleTarget = true
    private var sceneActiveTarget = true
    private var appliedPresence = true
    private var presenceDriver: Task<Void, Never>?
    /// 离开页面那一刻的连接配置；返回时与当前设置比对，离开期间改过则重连
    private var connectionSignatureAtAbsence: ConnectionSignature?

    private struct ConnectionSignature: Equatable {
        let connectionMode: ConnectionMode
        let routeRevision: Int
    }

    private var currentConnectionSignature: ConnectionSignature {
        ConnectionSignature(connectionMode: settings.connectionMode, routeRevision: settings.routeRevision)
    }

    private var wantsPresence: Bool { pageVisibleTarget && sceneActiveTarget }

    /// 会话页当前不在用户眼前（已离开或正在挂起）：此时的设置变化只记下，回到页面再处理
    public var isAwayFromPage: Bool { !wantsPresence || isSuspendedForPageAbsence }

    @Published public private(set) var infoHint: String?
    private var infoHintTask: Task<Void, Never>?

    /// 视图出现时调用：同时带上场景是否在前台（隐藏 Tab 可能漏收 scenePhase 变化，出现时以当前值为准）
    public func setPresence(pageVisible: Bool, sceneActive: Bool) {
        let wasPresent = wantsPresence
        pageVisibleTarget = pageVisible
        sceneActiveTarget = sceneActive
        if wasPresent && !wantsPresence {
            connectionSignatureAtAbsence = currentConnectionSignature
        }
        guard presenceDriver == nil else { return }
        // 强引用：VM 即将被视图释放时也要把挂起走完，由兜底计时收尾
        presenceDriver = Task { @MainActor [self] in
            await drivePresenceToTarget()
        }
    }

    /// 会话页出现 / 消失
    public func setPageVisible(_ visible: Bool) {
        setPresence(pageVisible: visible, sceneActive: sceneActiveTarget)
    }

    /// App 进入后台 / 回到前台（iOS scenePhase）
    public func setSceneActive(_ active: Bool) {
        setPresence(pageVisible: pageVisibleTarget, sceneActive: active)
    }

    private func drivePresenceToTarget() async {
        // defer 与最后一次目标核对在同一段同步执行内，新的请求要么被本轮看到，要么新建驱动
        defer { presenceDriver = nil }
        while appliedPresence != wantsPresence {
            let target = wantsPresence
            if target {
                await resumeFromPageAbsence()
            } else {
                await suspendForPageAbsence()
            }
            appliedPresence = target
        }
    }

    /// 离开期间发生了需要重连的变化（由子类在收到变化时调用）
    func markRestartPendingOnReturn(reason: String) {
        restartPendingOnReturn = true
        logInfo("[BaseRealtimeViewModel] Deferred restart until page returns (\(reason))")
    }

    /// 返回页面时需要重连的处理（离开期间换了 Key / 连接模式 / 线路）；
    /// 返回 false 表示不重连，按普通恢复继续
    open func restartSessionAfterPageAbsence() async -> Bool {
        await restartSession()
        return true
    }

    /// 离开会话页（切 Tab/切侧栏/进后台）：停止本地采集但保持连接，启动超时兜底。
    /// 麦克风与音频会话全停（离开页面不得持续监听），
    /// 无音频输入期间无 token 消耗
    private func suspendForPageAbsence() async {
        guard settings.appRoute != .nonRealtime, connectionState == .connected else {
            // Non-RT 无连接可保；未连接时维持原有清理语义（释放录音器/播放器会话）
            await cleanup()
            return
        }

        logInfo("[BaseRealtimeViewModel] Suspending for page absence (keeping connection)")
        let micWasEnabled = isMicrophoneEnabled
        await stopOwnPlaybackForSuspension()
        await stopLocalAudioCapture(
            resetMicrophone: true,
            clearInputBuffer: true,
            clearOutputBuffer: false,
            reason: "page absence suspension"
        )
        resetMicrophoneState()
        vadState = .idle
        // 释放录音/播放会话（系统录音指示灯熄灭）；返回时 enableMicrophone 经
        // prepareRecording 复接录音转发链，断链可恢复
        await releaseAudioSession()
        // WebRTC 的 VPIO 不受上面的释放影响（会话按计数共享），单独停掉
        realtimeClient.setAudioIOSuspended(true)

        resumeMicrophoneOnReturn = micWasEnabled && settings.vadAutoMode
        isSuspendedForPageAbsence = true
        suspendedAt = Date()

        pageAbsentTimeoutTask?.cancel()
        // 强引用 self：VM 被视图释放后兜底仍要执行 endSession，否则连接无人收尾；
        // 取消（返回页面 / 断开）后 sleep 立即抛出，引用随之释放
        pageAbsentTimeoutTask = Task { [self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.pageAbsentSessionTimeout * 1_000_000_000))
            guard !Task.isCancelled else { return }
            logInfo("[BaseRealtimeViewModel] Page absence timeout, ending session")
            await handlePageAbsentTimeout()
        }
    }

    /// 返回会话页：取消兜底并恢复采集；离开期间连接已被服务端断开时
    /// 保持「未连接 + 手动重连」现状（不自动重连是设计决策）
    private func resumeFromPageAbsence() async {
        guard isSuspendedForPageAbsence else { return }
        isSuspendedForPageAbsence = false
        pageAbsentTimeoutTask?.cancel()
        pageAbsentTimeoutTask = nil
        let shouldResumeMicrophone = resumeMicrophoneOnReturn
        resumeMicrophoneOnReturn = false
        let absentDuration = suspendedAt.map { Date().timeIntervalSince($0) } ?? 0
        suspendedAt = nil
        let needsRestart = restartPendingOnReturn
            || (connectionSignatureAtAbsence.map { $0 != currentConnectionSignature } ?? false)
        restartPendingOnReturn = false
        connectionSignatureAtAbsence = nil

        if absentDuration >= Self.pageAbsentSessionTimeout {
            // 进程在后台被冻结期间兜底计时没有走完：按超时处理，不恢复一场已超时的会话
            logInfo("[BaseRealtimeViewModel] Page absence exceeded timeout while suspended (\(Int(absentDuration))s), ending session")
            await handlePageAbsentTimeout()
            return
        }
        guard connectionState == .connected else {
            logInfo("[BaseRealtimeViewModel] Returned from page absence but connection dropped while away")
            return
        }
        realtimeClient.setAudioIOSuspended(false)
        if needsRestart {
            logInfo("[BaseRealtimeViewModel] Connection settings changed while away, restarting session")
            if await restartSessionAfterPageAbsence() { return }
        }
        if shouldResumeMicrophone {
            await enableMicrophone()
            showInfoHint(String(localized: "The microphone was paused while you were away. It’s on again now.", bundle: .module))
        }
    }

    /// 挂起前停止播放并复位播放状态（默认只在播放中才复位，保留暂停态等待续播）
    open func stopOwnPlaybackForSuspension() async {
        if activePlaybackIsPlaying {
            await resetActivePlaybackState()
        }
    }

    /// 兜底超时处理；子类重写为各自的完整会话结束语义
    open func handlePageAbsentTimeout() async {
        await cleanup()
    }

    public func showInfoHint(_ text: String) {
        infoHintTask?.cancel()
        infoHint = text
        infoHintTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.infoHintDuration * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.infoHint = nil
        }
    }

    public func clearInfoHint() {
        infoHintTask?.cancel()
        infoHintTask = nil
        infoHint = nil
    }

    func releaseAudioSession() async {
        await audioRecorder.cleanup()
        await audioPlayer.cleanup()
    }

    // MARK: - Cleanup
    open func cleanup() async {
        await resetActivePlaybackState()
        await disconnect()
        resetMicrophoneState()
        vadState = .idle
        // 不置空 audioRecorder.onAudioData：VM 级接线仅在 init 设置一次，录音器实例
        // 随 VM 长存复用，置空后无恢复路径；数据拦截由下方 releaseAudioSession →
        // recorder.cleanup 断开录音器内部转发实现（prepareRecording 会复接）
        removeAudioInterruptionObserver()
        await releaseAudioSession()
    }

    // MARK: - Settings Application
    /// 应用设置更改 - 子类可重写
    open func applySettings() async {
        isAutoPlayEnabled = settings.autoPlayEnabled
        guard connectionState == .connected else { return }
        guard !isRecording else { return }
    }

    open func sanitizedInputTranscript(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return PromptManager.internalTranscriptionPromptLiterals.contains(trimmed) ? "" : trimmed
    }
}
