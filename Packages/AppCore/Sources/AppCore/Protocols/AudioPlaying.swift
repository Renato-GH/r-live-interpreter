import Foundation

/// 播放状态
public enum PlaybackState: Equatable {
    case idle
    case loading
    case playing
    case paused
    case finished
    case error(AudioError)
}

/// 播放进度信息
public struct PlaybackProgress: Equatable, Sendable {
    /// 当前播放时间（秒）
    public let currentTime: TimeInterval
    /// 总时长（秒）
    public let duration: TimeInterval
    /// 进度百分比（0.0 - 1.0）
    public var progress: Double {
        duration > 0 ? min(max(currentTime / duration, 0.0), 1.0) : 0.0
    }

    public init(currentTime: TimeInterval, duration: TimeInterval) {
        self.currentTime = currentTime
        self.duration = duration
    }

    public static let zero = PlaybackProgress(currentTime: 0, duration: 0)
}

/// 播放速度模式
public enum PlaybackSpeed: Float, CaseIterable, Equatable, Sendable {
    case normal = 1.0
    case slow = 0.5

    public var displayText: String {
        switch self {
        case .normal: return "1x"
        case .slow: return "0.5x"
        }
    }

    /// 切换到下一个速度
    public func toggle() -> PlaybackSpeed {
        switch self {
        case .normal: return .slow
        case .slow: return .normal
        }
    }
}

/// 音频播放协议
/// 平台特定实现：iOS 和 macOS 都使用 AVAudioPlayer，但配置方式不同
@MainActor
public protocol AudioPlaying: AnyObject, Sendable {
    /// 状态变化回调
    var onStateChanged: ((PlaybackState) -> Void)? { get set }

    /// 进度变化回调
    var onProgressChanged: ((PlaybackProgress) -> Void)? { get set }

    /// 当前状态
    var currentState: PlaybackState { get }

    /// 当前进度
    var currentProgress: PlaybackProgress { get }

    /// 准备播放（预配置音频会话）
    func preparePlayback() async throws

    /// 播放音频数据（使用指定速度和采样率）
    /// - Parameters:
    ///   - data: PCM16 音频数据
    ///   - speed: 播放速度
    ///   - sampleRate: 音频采样率（默认 24000，AI 音频用 24000，用户录音用 16000）
    func play(_ data: Data, speed: PlaybackSpeed, sampleRate: Double) async throws

    /// 停止播放
    func stop() async

    /// 续播（仅 paused 状态有效，从暂停位置继续）
    func resume() async

    /// 清理资源
    func cleanup() async
}

// MARK: - 默认采样率便捷方法
extension AudioPlaying {
    /// 播放音频（默认 24kHz 采样率，适用于 AI 音频）
    public func play(_ data: Data, speed: PlaybackSpeed = .normal) async throws {
        try await play(data, speed: speed, sampleRate: 24000)
    }
}
