import Foundation
@preconcurrency import AVFAudio
import AVFoundation
import UIKit
import AppCore

// MARK: - iOS Audio Recorder
/// iOS 平台音频录制实现
/// 使用 AVAudioRecorder + AVAudioSession
@MainActor
public final class AudioRecorderIOS: NSObject, AudioRecording {

    // MARK: - Properties
    public var onAudioData: ((Data) -> Void)?
    public var onStateChanged: ((RecordingState) -> Void)?

    public private(set) var currentState: RecordingState = .idle {
        didSet {
            if oldValue != currentState {
                onStateChanged?(currentState)
            }
        }
    }

    // MARK: - Private Properties
    private var audioEngine: AVAudioEngine?
    private var inputNode: AVAudioInputNode?
    private var targetFormat: AVAudioFormat?
    private var hasInstalledTap = false
    /// 安装 tap 时的硬件输入格式；路由变化后与新格式比对，决定是否重建
    private var tapFormat: AVAudioFormat?
    /// 引擎配置 / 路由 / 媒体服务重置的通知观察者（随引擎创建与销毁）
    private var audioChangeObservers: [NSObjectProtocol] = []
    private var isRebuildingEngine = false

    // 非隔离的音频处理器
    private let audioHandler = AudioHandler()

    // MARK: - Initialization
    public override init() {
        super.init()
        // 不再本地累积音频：该缓冲从未被读取（用户音频由 VM 的
        // currentInputAudioBuffer 保存），16kHz 双声道流约 115MB/小时
        audioHandler.onAudioData = { [weak self] data in
            self?.onAudioData?(data)
        }
    }

    // MARK: - Permission
    public func requestPermission() async throws -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            return true
        case .denied:
            throw AudioError.permissionDenied
        case .undetermined:
            let granted = await withCheckedContinuation { continuation in
                AVAudioApplication.requestRecordPermission { allowed in
                    continuation.resume(returning: allowed)
                }
            }
            guard granted else {
                throw AudioError.permissionDenied
            }
            return true
        @unknown default:
            throw AudioError.permissionDenied
        }
    }

    // MARK: - Prepare Recording
    public func prepareRecording() async throws {
        // 上次 engine.start 失败会停在 .error，允许从 .error 重新准备，否则录音器永久不可用
        if case .error = currentState {
            currentState = .idle
        }
        guard currentState == .idle else {
            throw AudioError.invalidState(String(localized: "Can’t prepare to record in the current state: \(String(describing: currentState))"))
        }

        currentState = .preparing

        do {
            // 检查权限
            let hasPermission = try await requestPermission()
            guard hasPermission else {
                currentState = .idle
                throw AudioError.permissionDenied
            }

            teardownAudioEngine()

            // cleanup() 会清空内部转发回调；同一实例复用前重新接线，
            // 否则 cleanup 之后的录音引擎正常启动但数据在转发层被静默丢弃
            audioHandler.onAudioData = { [weak self] data in
                self?.onAudioData?(data)
            }

            // 配置音频会话
            try await configureAudioSession()

            // 设置音频引擎
            try await setupAudioEngine()

            currentState = .idle
        } catch {
            teardownAudioEngine()
            currentState = .idle
            throw error
        }
    }

    // MARK: - Configure Audio Session
    /// 经协调器登记并激活共享会话；登记保持到 cleanup，期间开关麦不反复停用会话。
    /// 不设置会话级 preferredSampleRate / IOBufferDuration：tap 后由 converter 统一转 16kHz，
    /// 而这两项是全局会话参数，WebRTC 模式下也会拖慢 WebRTC 自身的采集与播放
    private func configureAudioSession() async throws {
        try AudioSessionCoordinator.shared.activate(for: self, name: "AudioRecorderIOS")
    }

    // MARK: - Setup Audio Engine
    private func setupAudioEngine() async throws {
        let engine = AVAudioEngine()
        let inputNode = engine.inputNode

        // 获取硬件输入格式
        let hardwareFormat = inputNode.outputFormat(forBus: 0)

        // 无可用输入设备 / 会话未就绪时格式为 0Hz 或 0 声道，installTap 会抛 NSException 直接崩溃
        guard hardwareFormat.sampleRate > 0, hardwareFormat.channelCount > 0 else {
            throw AudioError.invalidFormat
        }

        // 创建目标格式
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: AudioConfig.sampleRate,
            channels: AudioConfig.channels,
            interleaved: true
        ) else {
            throw AudioError.invalidFormat
        }

        targetFormat = format
        audioHandler.setTargetFormat(format)

        audioHandler.installTap(on: inputNode, format: hardwareFormat)
        hasInstalledTap = true
        tapFormat = hardwareFormat

        audioEngine = engine
        self.inputNode = inputNode
        startObservingAudioChanges(for: engine)
    }

    // MARK: - Route / Configuration Changes
    /// 插拔耳机、连接/断开蓝牙、硬件采样率变化时系统会停掉引擎，tap 不再回调；
    /// 不处理的话 UI 仍显示「聆听中」，服务端却收不到音频
    private func startObservingAudioChanges(for engine: AVAudioEngine) {
        stopObservingAudioChanges()
        let center = NotificationCenter.default
        audioChangeObservers = [
            center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    await self?.handleAudioChange(reason: "engine configuration change", reconfigureSession: false)
                }
            },
            center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    await self?.handleAudioChange(reason: "route change", reconfigureSession: false)
                }
            },
            center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    await self?.handleAudioChange(reason: "media services reset", reconfigureSession: true)
                }
            }
        ]
    }

    private func stopObservingAudioChanges() {
        for observer in audioChangeObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        audioChangeObservers = []
    }

    /// 录音中按新的硬件格式重建 tap/converter 并重启引擎；失败时进入 .error 交给上层收尾
    private func handleAudioChange(reason: String, reconfigureSession: Bool) async {
        guard currentState == .recording, !isRebuildingEngine else { return }

        // routeChange 很频繁（category 切换、override 等），引擎仍在跑且输入格式未变时无需重建
        if !reconfigureSession,
           let engine = audioEngine, engine.isRunning,
           let inputNode, let tapFormat,
           inputNode.outputFormat(forBus: 0) == tapFormat {
            return
        }

        isRebuildingEngine = true
        defer { isRebuildingEngine = false }
        logWarning("[AudioRecorderIOS] Rebuilding audio engine after \(reason)")

        do {
            teardownAudioEngine()
            if reconfigureSession {
                try await configureAudioSession()
            }
            try await setupAudioEngine()
            guard let engine = audioEngine else {
                throw AudioError.invalidState(String(localized: "The audio engine isn’t ready"))
            }
            // 重建期间录音可能已被停止，此时不再重启
            guard currentState == .recording else {
                teardownAudioEngine()
                return
            }
            audioHandler.setActive(true)
            try engine.start()
            logInfo("[AudioRecorderIOS] Recording resumed after \(reason)")
        } catch {
            teardownAudioEngine()
            logError("[AudioRecorderIOS] Failed to rebuild audio engine after \(reason): \(error)")
            currentState = .error(.systemError(String(localized: "Couldn’t keep recording after the audio device changed: \(error.localizedDescription)")))
        }
    }

    // MARK: - Start Recording
    public func startRecording() async throws {
        guard currentState == .idle else {
            throw AudioError.invalidState(String(localized: "Can’t start recording in the current state: \(String(describing: currentState))"))
        }

        guard let engine = audioEngine else {
            throw AudioError.invalidState(String(localized: "The audio engine isn’t ready"))
        }

        // 激活音频处理器
        audioHandler.setActive(true)

        do {
            try engine.start()
            currentState = .recording
            logInfo("[AudioRecorderIOS] Recording started")
        } catch {
            audioHandler.setActive(false)
            teardownAudioEngine()
            currentState = .error(AudioError.systemError(error.localizedDescription))
            throw AudioError.systemError(error.localizedDescription)
        }
    }

    // MARK: - Stop Recording
    public func stopRecording() async {
        let hadResources = audioEngine != nil || inputNode != nil || hasInstalledTap || currentState != .idle
        if currentState != .idle {
            currentState = .stopping
        }

        teardownAudioEngine()
        // 等已采到、还在主线程排队的尾部音频块投递完，再让调用方 commit，避免句尾被截
        await audioHandler.waitForPendingDeliveries()

        currentState = .idle
        if hadResources {
            let delivered = audioHandler.takeDeliveredStats()
            logInfo("[AudioRecorderIOS] Recording stopped (delivered \(delivered.bytes) bytes in \(delivered.buffers) buffers)")
        }
    }

    private func teardownAudioEngine() {
        stopObservingAudioChanges()
        audioHandler.setActive(false)

        if hasInstalledTap {
            inputNode?.removeTap(onBus: 0)
            hasInstalledTap = false
        }

        audioEngine?.stop()
        audioEngine?.reset()
        audioEngine = nil
        inputNode = nil
        targetFormat = nil
        tapFormat = nil
    }

    // MARK: - Cleanup
    public func cleanup() async {
        await stopRecording()

        audioHandler.setActive(false)
        audioHandler.onAudioData = nil

        // 撤销会话登记：其他 VM / WebRTC 仍在使用时会话保持激活，最后一个使用者离开才停用
        AudioSessionCoordinator.shared.deactivate(for: self)

        logInfo("[AudioRecorderIOS] Cleanup completed")
    }
}

// MARK: - Audio Handler
private final class AudioHandler: NSObject, @unchecked Sendable {
    var onAudioData: (@MainActor @Sendable (Data) -> Void)?
    private let targetFormatLock = NSLock()
    private let isActiveLock = NSLock()
    nonisolated(unsafe) private var _targetFormat: AVAudioFormat?
    nonisolated(unsafe) private var _isActive: Bool = false
    // tap 的输入格式在会话内固定，converter 与其绑定缓存，避免每个 tap 回调重建
    private let converterLock = NSLock()
    nonisolated(unsafe) private var _cachedConverter: AVAudioConverter?
    nonisolated(unsafe) private var _cachedConverterSourceFormat: AVAudioFormat?
    // 已送达字节/缓冲计数：用于停止时验证 tap→回调链路是否真正出数（区分「没采到」与「采到没送达」）
    private let counterLock = NSLock()
    nonisolated(unsafe) private var _deliveredBytes = 0
    nonisolated(unsafe) private var _deliveredBuffers = 0
    // 已从 tap 派发、尚未在主线程交付的音频块数：停止录音时据此等尾部投递完成
    private let pendingLock = NSLock()
    nonisolated(unsafe) private var _pendingDeliveries = 0
    private static let pendingDeliveryPollNanos: UInt64 = 5_000_000
    private static let pendingDeliveryTimeout: TimeInterval = 0.5

    nonisolated func setTargetFormat(_ format: AVAudioFormat) {
        targetFormatLock.lock()
        defer { targetFormatLock.unlock() }
        _targetFormat = format
        converterLock.lock()
        _cachedConverter = nil
        _cachedConverterSourceFormat = nil
        converterLock.unlock()
    }

    nonisolated func setActive(_ active: Bool) {
        isActiveLock.lock()
        defer { isActiveLock.unlock() }
        _isActive = active
    }

    nonisolated func takeDeliveredStats() -> (bytes: Int, buffers: Int) {
        counterLock.lock()
        defer { counterLock.unlock() }
        let result = (bytes: _deliveredBytes, buffers: _deliveredBuffers)
        _deliveredBytes = 0
        _deliveredBuffers = 0
        return result
    }

    nonisolated private var pendingDeliveries: Int {
        pendingLock.lock()
        defer { pendingLock.unlock() }
        return _pendingDeliveries
    }

    nonisolated private func adjustPendingDeliveries(by delta: Int) {
        pendingLock.lock()
        _pendingDeliveries += delta
        pendingLock.unlock()
    }

    /// 等待已派发的音频块全部交付（带超时，避免异常时卡住停止流程）
    nonisolated func waitForPendingDeliveries() async {
        let deadline = Date().addingTimeInterval(Self.pendingDeliveryTimeout)
        while pendingDeliveries > 0, Date() < deadline {
            try? await Task.sleep(nanoseconds: Self.pendingDeliveryPollNanos)
        }
    }

    nonisolated private var isActive: Bool {
        isActiveLock.lock()
        defer { isActiveLock.unlock() }
        return _isActive
    }

    nonisolated func installTap(on inputNode: AVAudioInputNode, format: AVAudioFormat) {
        inputNode.installTap(
            onBus: 0,
            bufferSize: AudioConfig.bufferSize,
            format: format
        ) { [weak self] buffer, _ in
            self?.processBuffer(buffer)
        }
    }

    nonisolated func processBuffer(_ buffer: AVAudioPCMBuffer) {
        guard isActive else { return }

        targetFormatLock.lock()
        let targetFormat = _targetFormat
        targetFormatLock.unlock()

        guard let targetFormat = targetFormat else { return }

        let processedBuffer: AVAudioPCMBuffer

        if buffer.format == targetFormat {
            processedBuffer = buffer
        } else {
            converterLock.lock()
            let converter: AVAudioConverter?
            if let cached = _cachedConverter, _cachedConverterSourceFormat == buffer.format {
                converter = cached
            } else {
                let created = AVAudioConverter(from: buffer.format, to: targetFormat)
                _cachedConverter = created
                _cachedConverterSourceFormat = buffer.format
                converter = created
            }
            converterLock.unlock()

            // 输出容量向上取整：3200×16000/48000=1066.67，截断为 1066 会
            // 丢失每块的亚帧余量
            guard let converter,
                  let outputBuffer = AVAudioPCMBuffer(
                    pcmFormat: targetFormat,
                    frameCapacity: AVAudioFrameCount((Double(buffer.frameLength) * targetFormat.sampleRate / buffer.format.sampleRate).rounded(.up))
                  ) else {
                Task { @MainActor in
                    logError("[AudioHandler] Failed to create converter")
                }
                return
            }

            // 输入 block 可能被多次调用：同一 buffer 只交付一次，之后返回 .noDataNow，
            // 否则 converter 会把同一段音频重复读入
            var error: NSError?
            var hasProvidedInput = false
            let status = converter.convert(to: outputBuffer, error: &error) { _, inputStatus in
                if hasProvidedInput {
                    inputStatus.pointee = .noDataNow
                    return nil
                }
                hasProvidedInput = true
                inputStatus.pointee = .haveData
                return buffer
            }

            guard status != .error, error == nil else {
                Task { @MainActor in
                    logError("[AudioHandler] Conversion error: \(error?.localizedDescription ?? "unknown")")
                }
                return
            }

            processedBuffer = outputBuffer
        }

        guard let channelData = processedBuffer.int16ChannelData else { return }

        let frameCount = Int(processedBuffer.frameLength)
        let data = Data(bytes: channelData.pointee, count: frameCount * MemoryLayout<Int16>.size)

        counterLock.lock()
        _deliveredBytes += data.count
        _deliveredBuffers += 1
        counterLock.unlock()

        adjustPendingDeliveries(by: 1)
        Task { @MainActor [weak self] in
            self?.onAudioData?(data)
            self?.adjustPendingDeliveries(by: -1)
        }
    }
}
