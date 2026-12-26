import Foundation

/// 录音状态
public enum RecordingState: Equatable {
    case idle
    case preparing
    case recording
    case stopping
    case error(AudioError)
}

/// 音频错误
public enum AudioError: Error, Equatable {
    case permissionDenied
    case sessionConfigurationFailed
    case alreadyRecording
    case notRecording
    case invalidFormat
    case hardwareUnavailable
    case systemError(String)
    case invalidState(String)
}

/// 音频录制协议
/// 平台特定实现：iOS 使用 AVAudioSession，macOS 使用 AVAudioEngine
@MainActor
public protocol AudioRecording: AnyObject, Sendable {
    /// 音频数据回调
    var onAudioData: ((Data) -> Void)? { get set }

    /// 状态变化回调
    var onStateChanged: ((RecordingState) -> Void)? { get set }

    /// 当前状态
    var currentState: RecordingState { get }

    /// 请求麦克风权限
    func requestPermission() async throws -> Bool

    /// 准备录音
    func prepareRecording() async throws

    /// 开始录音
    func startRecording() async throws

    /// 停止录音
    func stopRecording() async

    /// 清理资源
    func cleanup() async
}
