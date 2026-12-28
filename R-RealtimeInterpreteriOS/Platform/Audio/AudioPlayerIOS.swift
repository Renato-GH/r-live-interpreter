import Foundation
import AVFoundation
import AppCore

// MARK: - iOS Audio Player
/// iOS 平台音频播放实现。
///
/// Realtime/WebRTC 和本地录音都会占用 AVAudioSession。这里使用 AVAudioPlayer
/// 播放临时 WAV，避免播放前把会话切到 `.playback` 导致真机上出现 `!pri`。
@MainActor
public final class AudioPlayerIOS: NSObject, AudioPlaying, AVAudioPlayerDelegate {

    // MARK: - Properties
    public var onStateChanged: ((PlaybackState) -> Void)?
    public var onProgressChanged: ((PlaybackProgress) -> Void)?

    public private(set) var currentState: PlaybackState = .idle {
        didSet {
            if oldValue != currentState {
                onStateChanged?(currentState)
            }
        }
    }

    public private(set) var currentProgress: PlaybackProgress = .zero

    // MARK: - Private Properties
    private var player: AVAudioPlayer?
    private var progressTimer: Timer?
    private var currentBufferDuration: TimeInterval = 0
    private var playbackStartTime: Date?
    private var currentPlaybackSpeed: PlaybackSpeed = .normal
    /// preparePlayback 过：会话登记保持到 cleanup（VM 会话期间反复播放）；
    /// 否则只在播放期间登记，播完即撤销（历史详情页）
    private var retainsSessionUntilCleanup = false

    // MARK: - Initialization
    public override init() {
        super.init()
    }

    // MARK: - Prepare Playback
    public func preparePlayback() async throws {
        retainsSessionUntilCleanup = true
        try configurePlaybackSession()
    }

    // MARK: - Play
    public func play(_ data: Data, speed: PlaybackSpeed = .normal, sampleRate: Double = 24000) async throws {
        logInfo("[AudioPlayerIOS] Play request bytes=\(data.count) sampleRate=\(sampleRate) speed=\(speed.displayText)")

        guard data.count >= 2, data.count.isMultiple(of: 2), sampleRate > 0 else {
            throw AudioError.invalidFormat
        }

        stopPlayback(emitState: false)
        do {
            try startPlayer(data, speed: speed, sampleRate: sampleRate)
        } catch {
            // 旧播放已被静默停止，失败时必须发出 .idle，否则状态残留 .playing
            stopPlayback(emitState: true)
            releasePlaybackSessionIfTransient()
            throw error
        }
    }

    private func startPlayer(_ data: Data, speed: PlaybackSpeed, sampleRate: Double) throws {
        try configurePlaybackSession()

        let wavData = Self.wavData(fromPCM16: data, sampleRate: Int(sampleRate.rounded()), channels: 1)
        let player = try AVAudioPlayer(data: wavData)
        player.delegate = self
        player.enableRate = true
        player.rate = speed.rawValue
        player.volume = 1.0

        guard player.prepareToPlay() else {
            throw AudioError.invalidState(String(localized: "Couldn’t prepare the audio player"))
        }

        self.player = player
        currentPlaybackSpeed = speed
        currentBufferDuration = player.duration / Double(speed.rawValue)
        currentProgress = .zero
        playbackStartTime = Date()

        guard player.play() else {
            stopPlayback(emitState: false)
            throw AudioError.invalidState(String(localized: "Couldn’t start the audio player"))
        }

        currentState = .playing
        startProgressTimer()
        logInfo("[AudioPlayerIOS] Playback started duration=\(String(format: "%.2f", currentBufferDuration))s speed=\(speed.displayText)")
    }

    // MARK: - Stop
    public func stop() async {
        stopPlayback(emitState: true)
        releasePlaybackSessionIfTransient()
        logInfo("[AudioPlayerIOS] Playback stopped")
    }

    /// 获取当前播放速度
    public var playbackSpeed: PlaybackSpeed {
        currentPlaybackSpeed
    }

    // MARK: - Cleanup
    public func cleanup() async {
        await stop()
        retainsSessionUntilCleanup = false
        // 撤销会话登记：其他 VM / WebRTC 仍在使用时会话保持激活
        AudioSessionCoordinator.shared.deactivate(for: self)
    }

    // MARK: - AVAudioPlayerDelegate
    // 回调 Task 晚到时 self.player 可能已换成新播放，只处理仍是当前 player 的事件
    nonisolated public func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let playerID = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            guard let self, self.isCurrentPlayer(playerID) else { return }
            self.finishPlayback(successfully: flag)
        }
    }

    nonisolated public func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        let playerID = ObjectIdentifier(player)
        let message = error?.localizedDescription
        Task { @MainActor [weak self] in
            guard let self, self.isCurrentPlayer(playerID) else { return }
            self.handleDecodeError(message)
        }
    }

    private func isCurrentPlayer(_ playerID: ObjectIdentifier) -> Bool {
        guard let player else { return false }
        return ObjectIdentifier(player) == playerID
    }

    // MARK: - Session
    /// 经协调器登记并激活共享会话（category 更新失败时沿用当前配置，只要能激活即可）
    private func configurePlaybackSession() throws {
        try AudioSessionCoordinator.shared.activate(for: self, name: "AudioPlayerIOS")
    }

    /// 未 preparePlayback 的播放器播完 / 停止 / 出错后撤销登记，不长期占用会话
    private func releasePlaybackSessionIfTransient() {
        guard !retainsSessionUntilCleanup else { return }
        AudioSessionCoordinator.shared.deactivate(for: self)
    }

    // MARK: - Progress Tracking
    private func startProgressTimer() {
        stopProgressTimer()

        progressTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateProgress()
            }
        }
    }

    private func stopProgressTimer() {
        progressTimer?.invalidate()
        progressTimer = nil
    }

    private func updateProgress() {
        guard let startTime = playbackStartTime, let player else { return }

        let elapsed = Date().timeIntervalSince(startTime)

        // 一律用媒体时间判断（player.duration / currentTime），不与墙钟时长混算。
        // isPlaying == false 的两种含义必须区分：
        // - 自然播完：AVAudioPlayer 会把 currentTime 归零（或停在末尾），属于 delegate
        //   回调丢失的兜底，按正常完成收尾
        // - 中途停住：播放被系统中断（来电/Siri/音频抢占），currentTime 停在中间，
        //   不能按完成处理——那会丢弃剩余音频并错误恢复录音；转入 paused 等待续播
        // 只要 player 仍在播就不按墙钟到点强制结束：蓝牙等高延迟路由上出声晚于墙钟，
        // 提前收尾会截掉句尾并过早恢复麦克风（把扬声器回声送进会话）
        if !player.isPlaying, elapsed > Self.playbackStartGrace {
            let mediaRemaining = max(player.duration - player.currentTime, 0)
            if player.currentTime <= 0 || mediaRemaining <= Self.endOfBufferTolerance {
                finishPlayback(successfully: true)
            } else {
                handleInterruptionPause(remaining: mediaRemaining / Double(currentPlaybackSpeed.rawValue))
            }
            return
        }

        let progress = PlaybackProgress(
            currentTime: min(player.currentTime / Double(currentPlaybackSpeed.rawValue), currentBufferDuration),
            duration: currentBufferDuration
        )

        currentProgress = progress
        onProgressChanged?(progress)
    }

    /// play() 之后的短暂启动窗口内 isPlaying 可能尚未置位，不做结束/中断判定
    private static let playbackStartGrace: TimeInterval = 0.2
    /// 媒体时间距末尾小于此值视为已播完
    private static let endOfBufferTolerance: TimeInterval = 0.05

    private func handleInterruptionPause(remaining: TimeInterval) {
        guard currentState == .playing else { return }
        stopProgressTimer()
        currentState = .paused
        logWarning("[AudioPlayerIOS] Playback paused mid-buffer (interruption?), \(String(format: "%.2f", remaining))s of \(String(format: "%.2f", currentBufferDuration))s remaining")
    }

    // MARK: - Resume
    public func resume() async {
        guard currentState == .paused, let player else { return }
        // 进度基准按暂停位置重校，避免把暂停时长计入 elapsed
        playbackStartTime = Date().addingTimeInterval(-player.currentTime / Double(currentPlaybackSpeed.rawValue))
        guard player.play() else {
            stopPlayback(emitState: true)
            releasePlaybackSessionIfTransient()
            return
        }
        currentState = .playing
        startProgressTimer()
        logInfo("[AudioPlayerIOS] Playback resumed at \(String(format: "%.2f", player.currentTime))s")
    }

    private func finishPlayback(successfully: Bool) {
        guard player != nil else { return }

        player?.delegate = nil
        player = nil
        stopProgressTimer()
        currentProgress = PlaybackProgress(currentTime: currentBufferDuration, duration: currentBufferDuration)
        currentBufferDuration = 0
        playbackStartTime = nil
        currentState = .finished
        releasePlaybackSessionIfTransient()
        logInfo("[AudioPlayerIOS] Playback finished successfully=\(successfully)")
    }

    private func handleDecodeError(_ errorMessage: String?) {
        stopPlayback(emitState: false)
        let message = errorMessage ?? String(localized: "Unknown decoding error")
        currentState = .error(.systemError(message))
        releasePlaybackSessionIfTransient()
        logError("[AudioPlayerIOS] Decode error: \(message)")
    }

    private func stopPlayback(emitState: Bool) {
        player?.delegate = nil
        player?.stop()
        player = nil
        stopProgressTimer()
        currentProgress = .zero
        currentBufferDuration = 0
        playbackStartTime = nil
        if emitState {
            currentState = .idle
        }
    }

    // MARK: - WAV Container
    private static func wavData(fromPCM16 pcmData: Data, sampleRate: Int, channels: Int) -> Data {
        let bitsPerSample = 16
        let byteRate = sampleRate * channels * bitsPerSample / 8
        let blockAlign = channels * bitsPerSample / 8
        let dataSize = pcmData.count
        let chunkSize = 36 + dataSize

        var data = Data()
        data.appendASCII("RIFF")
        data.appendUInt32LE(UInt32(chunkSize))
        data.appendASCII("WAVE")
        data.appendASCII("fmt ")
        data.appendUInt32LE(16)
        data.appendUInt16LE(1)
        data.appendUInt16LE(UInt16(channels))
        data.appendUInt32LE(UInt32(sampleRate))
        data.appendUInt32LE(UInt32(byteRate))
        data.appendUInt16LE(UInt16(blockAlign))
        data.appendUInt16LE(UInt16(bitsPerSample))
        data.appendASCII("data")
        data.appendUInt32LE(UInt32(dataSize))
        data.append(pcmData)
        return data
    }
}

private extension Data {
    mutating func appendASCII(_ string: String) {
        append(Data(string.utf8))
    }

    mutating func appendUInt16LE(_ value: UInt16) {
        var littleEndian = value.littleEndian
        Swift.withUnsafeBytes(of: &littleEndian) { rawBuffer in
            append(rawBuffer.bindMemory(to: UInt8.self))
        }
    }

    mutating func appendUInt32LE(_ value: UInt32) {
        var littleEndian = value.littleEndian
        Swift.withUnsafeBytes(of: &littleEndian) { rawBuffer in
            append(rawBuffer.bindMemory(to: UInt8.self))
        }
    }
}
