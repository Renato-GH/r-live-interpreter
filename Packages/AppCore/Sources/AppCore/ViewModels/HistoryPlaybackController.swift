import Foundation
import Combine

/// 全局唯一的「当前回放」：正在播哪条消息、由哪个详情页（窗口）发起。
/// Mac 多窗口各有自己的详情页和播放器，同一时间只允许一处在放：新的回放开始时
/// 停掉上一个发起者的播放器；各详情页都按它显示按钮
@MainActor
public final class HistoryPlaybackCoordinator: ObservableObject {
    public static let shared = HistoryPlaybackCoordinator()

    public struct Playback: Equatable, Sendable {
        public let messageId: UUID
        public let ownerId: UUID
        public let speed: PlaybackSpeed
        public var isPlaying: Bool
        public var isPaused: Bool
    }

    @Published public private(set) var current: Playback?
    /// 每次有回放开始就递增；补合成返回时编号变了（任一窗口又开始了别的）就不抢播
    public private(set) var startCount: UInt64 = 0

    private final class WeakOwner {
        weak var controller: HistoryPlaybackController?
        init(_ controller: HistoryPlaybackController) { self.controller = controller }
    }
    private var owners: [UUID: WeakOwner] = [:]

    private init() {}

    func register(_ controller: HistoryPlaybackController) {
        owners = owners.filter { $0.value.controller != nil }
        owners[controller.ownerId] = WeakOwner(controller)
    }

    /// 登记新的当前回放；上一个发起者是别的窗口时停掉它的播放器
    func begin(messageId: UUID, ownerId: UUID, speed: PlaybackSpeed) async {
        let previousOwner = current?.ownerId
        startCount &+= 1
        current = Playback(messageId: messageId, ownerId: ownerId, speed: speed, isPlaying: true, isPaused: false)
        if let previousOwner, previousOwner != ownerId {
            await owners[previousOwner]?.controller?.stopOwnPlayer(reason: "taken over by another window")
        }
    }

    /// 播放器状态回写；只接受当前发起者的事件（被抢播的旧播放器迟到的回调直接忽略）
    func update(ownerId: UUID, isPlaying: Bool, isPaused: Bool) {
        guard var playback = current, playback.ownerId == ownerId else { return }
        playback.isPlaying = isPlaying
        playback.isPaused = isPaused
        current = playback
    }

    func clear(ownerId: UUID) {
        guard current?.ownerId == ownerId else { return }
        current = nil
    }

    /// 在另一个窗口点同一条消息的「停止」：停掉真正在放的那个播放器
    func stopCurrent() async {
        guard let owner = current?.ownerId else { return }
        await owners[owner]?.controller?.stopOwnPlayer(reason: "stopped from another window")
    }
}

/// 历史详情页的消息回放（iOS / Mac 的翻译记录与练习记录共用）。
/// 每个详情页私有一个播放器：播放器的 onStateChanged 是单槽回调，
/// 多窗口同时打开详情页时共用实例会互相覆盖、关闭一个就让另一个失联。
/// 「正在播哪条」放在全局 HistoryPlaybackCoordinator，按钮状态都从那里读
@MainActor
public final class HistoryPlaybackController: ObservableObject {
    public let player: any AudioPlaying
    let ownerId = UUID()
    /// 正在补合成朗读的消息（显示加载态，期间重复点击不再发请求）
    @Published public private(set) var synthesizingId: UUID?
    /// 最近一次补合成失败的消息（按钮显示「重试」）
    @Published public private(set) var synthesisFailedId: UUID?

    private let logScope: String
    private let coordinator = HistoryPlaybackCoordinator.shared
    private var coordinatorSubscription: AnyCancellable?
    /// 每次点击递增；补合成返回时编号已变（用户又点了别的）就不自动播放迟到的结果
    private var requestGeneration: UInt64 = 0

    public init(player: any AudioPlaying, logScope: String) {
        self.player = player
        self.logScope = logScope
        player.onStateChanged = { [weak self] state in
            Task { @MainActor [weak self] in
                self?.handlePlaybackStateChange(state)
            }
        }
        coordinator.register(self)
        // 全局回放变化时（包括别的窗口开始 / 结束播放）刷新本页按钮
        coordinatorSubscription = coordinator.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    private var current: HistoryPlaybackCoordinator.Playback? {
        coordinator.current
    }

    private var ownsCurrentPlayback: Bool {
        current?.ownerId == ownerId
    }

    // MARK: - Bubble State
    public func isPlaying(_ id: UUID) -> Bool {
        guard let current, current.messageId == id else { return false }
        return current.isPlaying
    }

    public func isPaused(_ id: UUID) -> Bool {
        guard let current, current.messageId == id else { return false }
        return current.isPaused
    }

    public func isSynthesizing(_ id: UUID) -> Bool {
        synthesizingId == id
    }

    public func isSynthesisFailed(_ id: UUID) -> Bool {
        synthesisFailedId == id
    }

    /// 气泡上显示的速度：播放中显示当前速度，停下后显示再点一次会用的速度
    public func playbackSpeed(for id: UUID) -> PlaybackSpeed {
        guard let current, current.messageId == id else { return .normal }
        return current.isPlaying ? current.speed : current.speed.toggle()
    }

    // MARK: - Playback
    /// 点击节奏：暂停中点同一条续播；播放中点同一条停止；停下后再点同一条切换慢速 / 正常。
    /// `isWebRTCRecording` 为 true 时 AI 消息没有缓存音频也不 TTS 补合成（Realtime 已生成过，禁止重复 TTS）
    public func toggle(
        _ snapshot: MessageBubbleSnapshot,
        isWebRTCRecording: Bool,
        settings: AppSettings
    ) async {
        let id = snapshot.id
        if synthesizingId == id {
            logInfo("[\(logScope)] Synthesis already in progress for message \(id), tap ignored")
            return
        }
        requestGeneration &+= 1
        let generation = requestGeneration
        let globalStartCount = coordinator.startCount
        synthesisFailedId = nil
        let isSameMessage = current?.messageId == id

        // 播放器已不在暂停态（被停止 / 替换）时 resume 会静默失败，
        // 此时不能先把 UI 置为播放中，改为从头重新播放；别的窗口暂停的也从头播
        if isSameMessage, current?.isPaused == true, ownsCurrentPlayback, player.currentState == .paused {
            announcePlayback()
            await player.resume()
            return
        }

        if isSameMessage, current?.isPlaying == true {
            if ownsCurrentPlayback {
                await player.stop()
            } else {
                await coordinator.stopCurrent()
            }
            return
        }

        // 切换到另一条时不先 stop：play() 会静默停掉旧的，避免中间撤销会话登记、
        // 让其他 App 的音乐短暂恢复又被打断
        let speed: PlaybackSpeed = isSameMessage ? (current?.speed ?? .normal).toggle() : .normal

        guard let audio = await resolveAudio(for: snapshot, isWebRTCRecording: isWebRTCRecording, settings: settings) else {
            logInfo("[\(logScope)] Playback unavailable for message \(id): 无音频资产且 TTS 未返回")
            return
        }
        guard generation == requestGeneration, globalStartCount == coordinator.startCount else {
            // 合成期间用户点了别的消息（本窗口或别的窗口）：结果已缓存，下次点这条直接播放，这次不抢播
            logInfo("[\(logScope)] Late synthesis result for message \(id) not auto-played (user moved on)")
            return
        }

        do {
            announcePlayback()
            await coordinator.begin(messageId: id, ownerId: ownerId, speed: speed)
            try await player.play(audio.data, speed: speed, sampleRate: audio.sampleRate)
        } catch {
            logError("[\(logScope)] Playback failed: \(error)")
            coordinator.clear(ownerId: ownerId)
        }
    }

    /// 播放器只在播放期间登记音频会话；cleanup 撤销登记，没有其他使用者时停用会话。
    /// 关闭窗口时只清掉自己发起的全局回放，别的窗口正在放的不受影响
    public func cleanup() async {
        await player.cleanup()
        coordinator.clear(ownerId: ownerId)
    }

    /// 被别的窗口抢播或从别的窗口点了停止
    func stopOwnPlayer(reason: String) async {
        logInfo("[\(logScope)] Stopping own playback (\(reason))")
        await player.stop()
    }

    // MARK: - Private
    private func resolveAudio(
        for snapshot: MessageBubbleSnapshot,
        isWebRTCRecording: Bool,
        settings: AppSettings
    ) async -> BaseRealtimeViewModel.PlaybackAudio? {
        if let data = snapshot.audioData {
            return .init(data: data, sampleRate: AudioConfig.playbackSampleRate(isUser: snapshot.isUser))
        }
        if let assetId = snapshot.audioAssetId {
            guard let data = await AudioAssetStore.shared.load(assetId) else { return nil }
            return .init(data: data, sampleRate: AudioConfig.playbackSampleRate(isUser: snapshot.isUser, assetId: assetId))
        }
        synthesizingId = snapshot.id
        let data = await synthesizeIfAllowed(snapshot, isWebRTCRecording: isWebRTCRecording, settings: settings)
        if synthesizingId == snapshot.id {
            synthesizingId = nil
        }
        guard let data else {
            return nil
        }
        return .init(data: data, sampleRate: AudioConfig.outputSampleRate)
    }

    private func synthesizeIfAllowed(
        _ snapshot: MessageBubbleSnapshot,
        isWebRTCRecording: Bool,
        settings: AppSettings
    ) async -> Data? {
        let text = Self.playbackText(for: snapshot).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        guard !(isWebRTCRecording && !snapshot.isUser) else {
            logInfo("[\(logScope)] TTS skipped: WebRTC 会话的 AI 消息无缓存音频")
            return nil
        }

        do {
            let speech = try await OpenAITTSService.shared.cachedSpeech(
                input: text,
                voice: settings.selectedVoice
            )
            return speech.data
        } catch {
            logError("[\(logScope)] TTS failed: \(error.localizedDescription)")
            synthesisFailedId = snapshot.id
            return nil
        }
    }

    private static func playbackText(for snapshot: MessageBubbleSnapshot) -> String {
        if let translated = snapshot.translatedText,
           !translated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return translated
        }
        return snapshot.originalText
    }

    /// 通知进行中的实时会话停掉自己的回放并关麦，避免回放声音被录进会话
    private func announcePlayback() {
        NotificationCenter.default.post(name: .standalonePlaybackWillStart, object: nil)
    }

    /// 只在自己是当前发起者时回写全局状态（被抢播后旧播放器的 .idle 不能把新回放标成已停）
    private func handlePlaybackStateChange(_ state: PlaybackState) {
        switch state {
        case .playing:
            coordinator.update(ownerId: ownerId, isPlaying: true, isPaused: false)
        case .paused:
            // 播放被系统中断：保留消息与速度，等待用户续播
            coordinator.update(ownerId: ownerId, isPlaying: false, isPaused: true)
        case .idle, .finished:
            coordinator.update(ownerId: ownerId, isPlaying: false, isPaused: false)
        case .error:
            coordinator.clear(ownerId: ownerId)
        case .loading:
            break
        }
    }
}
