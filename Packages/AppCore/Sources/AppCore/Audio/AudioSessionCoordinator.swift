import Foundation
import AVFoundation

#if os(iOS) && canImport(WebRTC)
@preconcurrency import WebRTC

// MARK: - iOS Audio Session Coordinator
/// 进程共享 AVAudioSession 的唯一配置入口。
///
/// 录音器、播放器各自登记为使用者，每个使用者在 RTCAudioSession 上持有一次激活计数；
/// 停用同样经 RTCAudioSession 配平，计数（含 WebRTC 音频单元自己的激活）归零时才真正停用。
/// 任何一方清理都不会停掉别的 VM 或 WebRTC 正在运行的 I/O。
/// WebRTC 要求不要直接调用 AVAudioSession 的 setter，否则会绕过它的激活计数。
@MainActor
public final class AudioSessionCoordinator {
    public static let shared = AudioSessionCoordinator()

    private struct Owner {
        weak var object: AnyObject?
        let name: String
    }

    private static let categoryOptions: AVAudioSession.CategoryOptions = [.defaultToSpeaker, .allowBluetoothHFP]

    private let rtcSession = RTCAudioSession.sharedInstance()
    private var owners: [ObjectIdentifier: Owner] = [:]
    /// 已登记使用者在系统中断后补做的激活次数；最后一个使用者离开时一并配平
    private var reactivations = 0
    /// 需要 WebRTC 音频单元运行的连接（连接中 / 已连接且未离页挂起）
    private var webRTCAudioDemands: [ObjectIdentifier: Owner] = [:]

    private init() {}

    // MARK: - Session Activation
    /// 登记使用者并确保会话按 playAndRecord 配置且已激活；同一使用者重复调用只刷新配置，不重复计数
    public func activate(for owner: AnyObject, name: String) throws {
        pruneReleasedOwners()
        let id = ObjectIdentifier(owner)
        let isRegistered = owners[id] != nil

        rtcSession.lockForConfiguration()
        defer { rtcSession.unlockForConfiguration() }

        do {
            try rtcSession.setCategory(.playAndRecord, mode: .voiceChat, options: Self.categoryOptions)
        } catch {
            // 会话正被占用时 category 可能改不了：沿用当前配置，只要能激活即可
            logWarning("[AudioSession] Category update failed for \(name), reusing current configuration: \(error)")
        }

        // 已登记且会话仍激活：无需再计数（中断开始后 RTCAudioSession 会把 isActive 置为 false）
        guard !isRegistered || !rtcSession.isActive else { return }

        do {
            try rtcSession.setActive(true)
        } catch {
            logError("[AudioSession] Activation failed for \(name): \(error)")
            throw AudioError.sessionConfigurationFailed
        }

        if isRegistered {
            reactivations += 1
            logInfo("[AudioSession] Reactivated for \(name)")
        } else {
            owners[id] = Owner(object: owner, name: name)
            logInfo("[AudioSession] Activated for \(name) (owners=\(owners.count))")
        }
    }

    /// 撤销登记；最后一个使用者离开且 WebRTC 也不再使用时，会话才真正停用并通知其他 App 恢复
    public func deactivate(for owner: AnyObject) {
        guard let removed = owners.removeValue(forKey: ObjectIdentifier(owner)) else { return }
        releaseActivations(1, reason: removed.name)
        pruneReleasedOwners()
    }

    /// 使用者未清理就被释放时剔除其登记，避免会话永远不停用
    private func pruneReleasedOwners() {
        let released = owners.filter { $0.value.object == nil }
        for id in released.keys {
            owners.removeValue(forKey: id)
        }
        if !released.isEmpty {
            releaseActivations(released.count, reason: "released owners")
        }
        if owners.isEmpty, reactivations > 0 {
            let count = reactivations
            reactivations = 0
            releaseActivations(count, reason: "pending reactivations")
        }
    }

    private func releaseActivations(_ count: Int, reason: String) {
        rtcSession.lockForConfiguration()
        defer { rtcSession.unlockForConfiguration() }
        for _ in 0..<count {
            do {
                try rtcSession.setActive(false)
            } catch {
                // RTCAudioSession 失败时同样扣减计数，这里只记录
                logWarning("[AudioSession] Deactivation failed (\(reason)): \(error)")
            }
        }
        logInfo("[AudioSession] Released by \(reason) (owners=\(owners.count), active=\(rtcSession.isActive))")
    }

    // MARK: - WebRTC Audio Unit
    /// 声明某个 WebRTC 连接是否需要音频单元运行。useManualAudio 下 isAudioEnabled 为 false 时
    /// WebRTC 停掉 VPIO（麦克风采集与远端播放），离页挂起期间系统录音指示随之熄灭
    public func setWebRTCAudioDemand(_ needed: Bool, for owner: AnyObject, name: String) {
        webRTCAudioDemands = webRTCAudioDemands.filter { $0.value.object != nil }
        let id = ObjectIdentifier(owner)
        if needed {
            webRTCAudioDemands[id] = Owner(object: owner, name: name)
        } else {
            webRTCAudioDemands.removeValue(forKey: id)
        }

        let enabled = !webRTCAudioDemands.isEmpty
        guard rtcSession.isAudioEnabled != enabled else { return }
        rtcSession.isAudioEnabled = enabled
        logInfo("[AudioSession] WebRTC audio \(enabled ? "enabled" : "disabled") (\(name))")
    }
}
#endif
