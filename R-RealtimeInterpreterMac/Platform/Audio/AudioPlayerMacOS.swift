import Foundation
import AVFoundation
import AppCore

// MARK: - macOS Audio Player
/// macOS 平台音频播放实现。
///
/// 使用 AVAudioPlayer 播放临时封装为 WAV 的 PCM16 数据，避开 macOS 26 上
/// AVAudioEngine + AVAudioUnitTimePitch 在 SwiftUI 交互链路中出现的卡住/无回调问题。
@MainActor
public final class AudioPlayerMacOS: NSObject, AudioPlaying, AVAudioPlayerDelegate {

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

    // MARK: - Initialization
    public override init() {
        super.init()
    }

    // repeating Timer 由 RunLoop 持有，不失效会在实例释放后继续空转
    isolated deinit {
        progressTimer?.invalidate()
        player?.delegate = nil
        player?.stop()
    }

    // MARK: - Prepare Playback
    public func preparePlayback() async throws {
        logInfo("[AudioPlayerMacOS] AVAudioPlayer playback ready")
    }

    // MARK: - Play
    public func play(_ data: Data, speed: PlaybackSpeed = .normal, sampleRate: Double = 24000) async throws {
        logInfo("[AudioPlayerMacOS] Play request bytes=\(data.count) sampleRate=\(sampleRate) speed=\(speed.displayText)")

        guard data.count >= 2, data.count.isMultiple(of: 2), sampleRate > 0 else {
            throw AudioError.invalidFormat
        }

        stopPlayback(emitState: false)
        do {
            try startPlayer(data, speed: speed, sampleRate: sampleRate)
        } catch {
            // 旧播放已被静默停止，失败时必须发出 .idle，否则状态残留 .playing
            stopPlayback(emitState: true)
            throw error
        }
    }

    private func startPlayer(_ data: Data, speed: PlaybackSpeed, sampleRate: Double) throws {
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
        logInfo("[AudioPlayerMacOS] Playback started duration=\(String(format: "%.2f", currentBufferDuration))s speed=\(speed.displayText)")
    }

    // MARK: - Stop
    public func stop() async {
        stopPlayback(emitState: true)
        logInfo("[AudioPlayerMacOS] Playback stopped")
    }

    /// 获取当前播放速度
    public var playbackSpeed: PlaybackSpeed {
        currentPlaybackSpeed
    }

    // MARK: - Cleanup
    public func cleanup() async {
        await stop()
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
        guard let startTime = playbackStartTime else { return }

        let elapsed = Date().timeIntervalSince(startTime)

        // isPlaying == false 的两种含义必须区分：
        // - 已播到缓冲末尾：delegate 回调丢失的兜底，按正常完成收尾
        // - 未播完：播放被系统中断而暂停，不能按成功完成处理——那会把剩余
        //   音频静默丢弃并错误恢复录音；转入 paused 等待上层 fallback 收尾
        if let player, !player.isPlaying, elapsed > 0.2 {
            let remaining = max(currentBufferDuration - player.currentTime, 0)
            if remaining <= 0.05 {
                finishPlayback(successfully: true)
            } else {
                handleInterruptionPause(remaining: remaining)
            }
            return
        }

        let progress = PlaybackProgress(
            currentTime: min(elapsed, currentBufferDuration),
            duration: currentBufferDuration
        )

        currentProgress = progress
        onProgressChanged?(progress)

        if elapsed >= currentBufferDuration + 0.2 {
            finishPlayback(successfully: true)
        }
    }

    private func handleInterruptionPause(remaining: TimeInterval) {
        guard currentState == .playing else { return }
        stopProgressTimer()
        currentState = .paused
        logWarning("[AudioPlayerMacOS] Playback paused mid-buffer (interruption?), \(String(format: "%.2f", remaining))s of \(String(format: "%.2f", currentBufferDuration))s remaining")
    }

    // MARK: - Resume
    public func resume() async {
        guard currentState == .paused, let player else { return }
        // 进度基准按暂停位置重校，避免把暂停时长计入 elapsed
        playbackStartTime = Date().addingTimeInterval(-player.currentTime / Double(currentPlaybackSpeed.rawValue))
        guard player.play() else {
            stopPlayback(emitState: true)
            return
        }
        currentState = .playing
        startProgressTimer()
        logInfo("[AudioPlayerMacOS] Playback resumed at \(String(format: "%.2f", player.currentTime))s")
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
        logInfo("[AudioPlayerMacOS] Playback finished successfully=\(successfully)")
    }

    private func handleDecodeError(_ errorMessage: String?) {
        stopPlayback(emitState: false)
        let message = errorMessage ?? String(localized: "Unknown decoding error")
        currentState = .error(.systemError(message))
        logError("[AudioPlayerMacOS] Decode error: \(message)")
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
