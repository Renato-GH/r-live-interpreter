import Foundation
import SwiftUI
import Combine

// MARK: - VAD State
/// 语音活动检测状态
public enum VADState: Equatable, Sendable {
    case idle
    case listening
    case processing
    case recording
    case awaitingConfirmation
    case speaking
    case error(String)

    public var statusText: String {
        switch self {
        case .idle:
            #if os(macOS)
            return String(localized: "Click the microphone to start", bundle: .module)
            #else
            return String(localized: "Tap the microphone to start", bundle: .module)
            #endif
        case .listening: return String(localized: "Listening…", bundle: .module)
        case .processing: return String(localized: "Translating…", bundle: .module)
        case .recording:
            #if os(macOS)
            return String(localized: "Recording. Click to stop", bundle: .module)
            #else
            return String(localized: "Recording. Tap to stop", bundle: .module)
            #endif
        case .awaitingConfirmation: return String(localized: "Confirm to play the translation", bundle: .module)
        case .speaking: return String(localized: "Playing…", bundle: .module)
        case .error(let message): return message
        }
    }

    public var icon: String {
        switch self {
        case .idle: return "mic.fill"
        case .listening: return "waveform"
        case .processing: return "ellipsis"
        case .recording: return "stop.fill"
        case .awaitingConfirmation: return "checkmark.circle"
        case .speaking: return "speaker.wave.3.fill"
        case .error: return "exclamationmark.triangle.fill"
        }
    }

    public var shouldShowRipple: Bool {
        switch self {
        case .listening, .recording: return true
        default: return false
        }
    }

    /// 麦克风按钮颜色（VAD自动模式：开=绿色，关=绿色也可点击）
    public var microphoneColor: Color {
        switch self {
        case .idle: return .micActive  // 绿色（可点击开启）
        case .error: return .micIdle   // 灰色（错误状态）
        case .listening: return .micActive  // 绿色（开）
        case .recording: return .recording  // 红色（录音中）
        case .processing, .awaitingConfirmation: return .micProcessing
        case .speaking: return .success
        }
    }

    /// 是否是激活状态（麦克风已开启）
    public var isMicrophoneActive: Bool {
        switch self {
        case .listening, .recording: return true
        default: return false
        }
    }
    
    /// 日志名称（用于状态机日志）
    public var logName: String {
        switch self {
        case .idle: return "idle"
        case .listening: return "listening"
        case .processing: return "processing"
        case .recording: return "recording"
        case .awaitingConfirmation: return "awaitingConfirmation"
        case .speaking: return "speaking"
        case .error(let msg): return "error(\(msg.prefix(20)))"
        }
    }
}
