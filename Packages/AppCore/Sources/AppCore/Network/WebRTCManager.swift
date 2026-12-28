import Foundation
import Combine
import AVFoundation

// MARK: - WebRTC Availability
#if canImport(WebRTC)
@preconcurrency import WebRTC
#endif

// MARK: - WebRTC Manager Errors
public enum WebRTCError: LocalizedError {
    case notAvailable
    case connectionFailed(underlying: Error)
    case invalidSDP
    case dataChannelNotOpen
    case audioTrackCreationFailed
    case peerConnectionCreationFailed
    case tokenFetchFailed(underlying: Error)
    case signalingFailed(statusCode: Int, message: String)
    case iceConnectionFailed
    
    public var errorDescription: String? {
        switch self {
        case .notAvailable:
            return String(localized: "WebRTC isn’t available", bundle: .module)
        case .connectionFailed(let error):
            return String(localized: "WebRTC couldn’t connect: \(error.localizedDescription)", bundle: .module)
        case .invalidSDP:
            return String(localized: "Invalid SDP data", bundle: .module)
        case .dataChannelNotOpen:
            return String(localized: "The DataChannel isn’t open", bundle: .module)
        case .audioTrackCreationFailed:
            return String(localized: "Couldn’t create the audio track", bundle: .module)
        case .peerConnectionCreationFailed:
            return String(localized: "Couldn’t create the PeerConnection", bundle: .module)
        case .tokenFetchFailed(let error):
            return String(localized: "Couldn’t get a token: \(error.localizedDescription)", bundle: .module)
        case .signalingFailed(let code, let message):
            return String(localized: "Signaling failed (\(code)): \(message)", bundle: .module)
        case .iceConnectionFailed:
            return String(localized: "ICE couldn’t connect", bundle: .module)
        }
    }
}

// MARK: - WebRTC Connection State
public enum WebRTCConnectionState: Equatable {
    case disconnected
    case connecting
    case connected
    case reconnecting
    case failed(String)
    
    var localizedName: String {
        switch self {
        case .disconnected: return String(localized: "Not connected", bundle: .module)
        case .connecting: return String(localized: "Connecting…", bundle: .module)
        case .connected: return String(localized: "Connected", bundle: .module)
        case .reconnecting: return String(localized: "Reconnecting…", bundle: .module)
        case .failed(let reason): return String(localized: "Failed: \(reason)", bundle: .module)
        }
    }
    
    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }
}

// MARK: - WebRTC Connection Config
public struct WebRTCConnectionConfig: Sendable {
    let apiKey: String
    let model: String
    let sessionKind: RealtimeSessionKind
    let targetLanguage: String
    let transcribeModel: String
    let noiseReductionType: String?
    let voice: String
    let instructions: String
    let modalities: [String]
    let speed: Double

    public init(
        apiKey: String,
        model: String,
        sessionKind: RealtimeSessionKind = .voiceAgent,
        targetLanguage: String,
        transcribeModel: String = TranscribeModel.realtimeInput.rawValue,
        noiseReductionType: String? = "far_field",
        voice: String,
        instructions: String,
        modalities: [String],
        speed: Double
    ) {
        self.apiKey = apiKey
        self.model = model
        self.sessionKind = sessionKind
        self.targetLanguage = targetLanguage
        self.transcribeModel = transcribeModel
        self.noiseReductionType = noiseReductionType
        self.voice = voice
        self.instructions = instructions
        self.modalities = modalities
        self.speed = speed
    }
}

// MARK: - WebRTC Manager
@MainActor
public final class WebRTCManager: NSObject, ObservableObject {
    
    // MARK: - Published Properties
    @Published private(set) var connectionState: WebRTCConnectionState = .disconnected
    
    // MARK: - Callbacks
    public var onConnectionStateChange: ((WebRTCConnectionState) -> Void)?
    public var onDataChannelMessage: ((String) -> Void)?
    var onAudioTrackReceived: ((AVAudioPCMBuffer) -> Void)?
    
    // MARK: - Private Properties
    private var isConnecting = false
    /// 连接代次：每次 connect / disconnect 自增。进行中的 connect 在每个 await 之后
    /// 核对代次，被 disconnect 或新一次 connect 取代后立即中止，不再触碰当前连接的状态
    private var connectionGeneration: UInt64 = 0

    #if canImport(WebRTC)
    private var peerConnection: RTCPeerConnection?
    private var dataChannel: RTCDataChannel?
    private var localAudioTrack: RTCAudioTrack?
    private var remoteAudioTrack: RTCAudioTrack?
    private var factory: RTCPeerConnectionFactory?
    /// 本地音轨的发送端：翻译专线关麦时暂停发送用
    private var audioSender: RTCRtpSender?
    /// 本连接关麦时是否暂停 RTP 发送（只有翻译专线）。禁用的音轨仍按实时速率发静音帧，
    /// 翻译专线按音频时长计费，静音帧也算。普通 Realtime 的静音由服务端 VAD 过滤、不计费，
    /// 且断流会让服务端 VAD 等不到说话结束，所以不暂停
    private var pausesSendingWhenMuted = false
    /// 发送端编码当前是否处于发送状态
    private var isAudioSendingActive = true
    #if os(iOS) || os(tvOS)
    private var audioSession: RTCAudioSession
    #endif
    #endif
    
    // MARK: - Initialization
    override init() {
        #if canImport(WebRTC) && (os(iOS) || os(tvOS))
        self.audioSession = RTCAudioSession.sharedInstance()
        #endif
        super.init()
        setupAudioSession()
    }
    
    private func setupAudioSession() {
        #if canImport(WebRTC) && (os(iOS) || os(tvOS))
        // isAudioEnabled 由 AudioSessionCoordinator 按连接需求统一开关：
        // 连接期间开启，离页挂起 / 断开后关闭，WebRTC 随之启停 VPIO
        audioSession.useManualAudio = true
        #endif
    }
    
    // MARK: - Connection
    public func connect(config: WebRTCConnectionConfig) async throws {
        guard !isConnecting else {
            logDebug("[WebRTCManager] Already connecting, skipping")
            return
        }

        guard !connectionState.isConnected else {
            logDebug("[WebRTCManager] Already connected")
            return
        }
        
        #if canImport(WebRTC)
        try await connectWithWebRTC(config: config)
        #else
        throw WebRTCError.notAvailable
        #endif
    }
    
    #if canImport(WebRTC)
    /// RTCInitializeSSL 进程内只需调用一次（此前每次连接都调用且从不 cleanup）
    private static let sslInitialization: Void = {
        RTCInitializeSSL()
    }()

    /// 本次 connect 已被 disconnect 或新的 connect 取代时抛 CancellationError
    private func ensureCurrentAttempt(_ generation: UInt64) throws {
        guard generation == connectionGeneration else {
            logInfo("[WebRTCManager] Connect attempt superseded, aborting")
            throw CancellationError()
        }
    }

    private func connectWithWebRTC(config: WebRTCConnectionConfig) async throws {
        connectionGeneration &+= 1
        let generation = connectionGeneration
        isConnecting = true
        defer {
            // 被取代的旧 connect 不得复位新一次 connect 的标志
            if generation == connectionGeneration {
                isConnecting = false
            }
        }

        connectionState = .connecting
        onConnectionStateChange?(.connecting)
        #if os(iOS)
        AudioSessionCoordinator.shared.setWebRTCAudioDemand(true, for: self, name: "WebRTCManager connect")
        #endif

        // 1. 获取 ephemeral token（传递 instructions 确保会话配置正确）
        logInfo("[WebRTCManager] Fetching ephemeral token...")
        let token = try await fetchEphemeralToken(
            apiKey: config.apiKey,
            model: config.model,
            sessionKind: config.sessionKind,
            targetLanguage: config.targetLanguage,
            transcribeModel: config.transcribeModel,
            noiseReductionType: config.noiseReductionType,
            voice: config.voice,
            instructions: config.instructions
        )
        try ensureCurrentAttempt(generation)

        // 2. 创建 PeerConnectionFactory
        logInfo("[WebRTCManager] Creating PeerConnectionFactory...")
        _ = Self.sslInitialization
        factory = RTCPeerConnectionFactory()
        
        guard let factory = factory else {
            throw WebRTCError.peerConnectionCreationFailed
        }
        
        // 3. 配置 ICE servers - 优先使用公共 STUN 服务器提高连接成功率
        let iceServers = [
            RTCIceServer(urlStrings: ["stun:stun.l.google.com:19302"]),
            RTCIceServer(urlStrings: ["stun:stun1.l.google.com:19302"]),
            RTCIceServer(urlStrings: ["stun:stun2.l.google.com:19302"])
        ]
        let rtcConfig = RTCConfiguration()
        rtcConfig.iceServers = iceServers
        rtcConfig.sdpSemantics = .unifiedPlan
        rtcConfig.continualGatheringPolicy = .gatherContinually
        rtcConfig.iceTransportPolicy = .all
        
        let constraints = RTCMediaConstraints(
            mandatoryConstraints: nil,
            optionalConstraints: ["DtlsSrtpKeyAgreement": "true"]
        )
        
        // 4. 创建 PeerConnection
        logInfo("[WebRTCManager] Creating PeerConnection...")
        peerConnection = factory.peerConnection(with: rtcConfig, constraints: constraints, delegate: self)
        
        guard let pc = peerConnection else {
            throw WebRTCError.peerConnectionCreationFailed
        }
        
        // 5. 创建本地音频轨道（默认禁用，等待用户点击麦克风开启）
        logInfo("[WebRTCManager] Creating local audio track (disabled by default)...")
        let audioSource = factory.audioSource(with: constraints)
        localAudioTrack = factory.audioTrack(with: audioSource, trackId: "audio0")
        
        guard let localTrack = localAudioTrack else {
            throw WebRTCError.audioTrackCreationFailed
        }
        
        // 默认禁用音频轨道，直到用户点击麦克风
        localTrack.isEnabled = false
        
        let audioStream = factory.mediaStream(withStreamId: "localStream")
        audioStream.addAudioTrack(localTrack)
        audioSender = pc.add(localTrack, streamIds: ["localStream"])
        // offer / answer 期间保持发送状态，连上后再按麦克风状态暂停
        isAudioSendingActive = true
        pausesSendingWhenMuted = config.sessionKind == .translation
        
        // 6. 创建 DataChannel
        logInfo("[WebRTCManager] Creating DataChannel...")
        let dataChannelConfig = RTCDataChannelConfiguration()
        dataChannelConfig.isOrdered = true
        dataChannel = pc.dataChannel(forLabel: "oai-events", configuration: dataChannelConfig)
        dataChannel?.delegate = self
        
        // 7. 创建 SDP offer
        logInfo("[WebRTCManager] Creating SDP offer...")
        let offerConstraints = RTCMediaConstraints(
            mandatoryConstraints: [
                "OfferToReceiveAudio": "true",
                "OfferToReceiveVideo": "false"
            ],
            optionalConstraints: nil
        )
        
        let offer = try await pc.offer(for: offerConstraints)
        try ensureCurrentAttempt(generation)
        try await pc.setLocalDescription(offer)
        try ensureCurrentAttempt(generation)

        // 8. 发送 SDP offer 到 OpenAI
        logInfo("[WebRTCManager] Sending SDP offer...")
        let answerSDP = try await exchangeSDP(
            offer: offer.sdp,
            token: token,
            sessionKind: config.sessionKind
        )
        try ensureCurrentAttempt(generation)

        // 9. 设置 remote description
        logInfo("[WebRTCManager] Setting remote description...")
        let remoteDesc = RTCSessionDescription(type: .answer, sdp: answerSDP)
        try await pc.setRemoteDescription(remoteDesc)
        try ensureCurrentAttempt(generation)

        // 10. 等待 ICE 连接完成
        logInfo("[WebRTCManager] Waiting for ICE connection...")
        try await waitForICEConnection(timeout: 30, generation: generation)

        // 11. 等待 DataChannel open：ICE connected 之后还有 DTLS + SCTP 握手（2–4 个 RTT），
        // 慢网下固定延迟不够，之后的 session.update 会因通道未开而整次连接失败
        logInfo("[WebRTCManager] Waiting for DataChannel to open...")
        try await waitForDataChannelOpen(timeout: Self.dataChannelOpenTimeout, generation: generation)

        logInfo("[WebRTCManager] Connected successfully!")
        applyLocalAudioSending()
        connectionState = .connected
        onConnectionStateChange?(.connected)
    }
    
    /// DataChannel 打开的等待上限（覆盖蜂窝网络高 RTT 下的 DTLS + SCTP 握手）
    private static let dataChannelOpenTimeout: TimeInterval = 15
    private static let dataChannelOpenPollNanos: UInt64 = 50_000_000

    private func waitForDataChannelOpen(timeout: TimeInterval, generation: UInt64) async throws {
        let startTime = Date()
        while Date().timeIntervalSince(startTime) < timeout {
            try ensureCurrentAttempt(generation)
            // 通道已进入 closing/closed：不再等待
            guard let dataChannel else { throw WebRTCError.dataChannelNotOpen }
            switch dataChannel.readyState {
            case .open:
                let elapsed = Date().timeIntervalSince(startTime)
                logInfo("[WebRTCManager] DataChannel open in \(String(format: "%.2f", elapsed))s")
                return
            case .closing, .closed:
                throw WebRTCError.dataChannelNotOpen
            default:
                try await Task.sleep(nanoseconds: Self.dataChannelOpenPollNanos)
            }
        }
        logError("[WebRTCManager] DataChannel open timeout after \(String(format: "%.2f", timeout))s")
        throw WebRTCError.dataChannelNotOpen
    }

    private func waitForICEConnection(timeout: TimeInterval, generation: UInt64) async throws {
        let startTime = Date()
        var checkCount = 0
        while Date().timeIntervalSince(startTime) < timeout {
            try ensureCurrentAttempt(generation)
            switch connectionState {
            case .connected:
                let elapsed = Date().timeIntervalSince(startTime)
                logInfo("[WebRTCManager] ICE connected in \(String(format: "%.2f", elapsed))s")
                return
            case .failed:
                // ICE 已判定失败：立即结束等待，不再空等到超时
                let elapsed = Date().timeIntervalSince(startTime)
                logError("[WebRTCManager] ICE failed after \(String(format: "%.2f", elapsed))s")
                throw WebRTCError.iceConnectionFailed
            default:
                break
            }
            checkCount += 1
            // 前5次检查更频繁（快速连接场景），之后降低频率
            let sleepNanos = checkCount < 10 ? 50_000_000 : 100_000_000
            try await Task.sleep(nanoseconds: UInt64(sleepNanos))
        }
        let elapsed = Date().timeIntervalSince(startTime)
        logError("[WebRTCManager] ICE connection timeout after \(String(format: "%.2f", elapsed))s")
        throw WebRTCError.iceConnectionFailed
    }
    #endif
    
    // MARK: - Disconnect
    public func disconnect() async {
        logInfo("[WebRTCManager] Disconnecting...")
        // 作废进行中的 connect：其下一个 await 返回后自行中止
        connectionGeneration &+= 1
        isConnecting = false
        
        #if canImport(WebRTC)
        localAudioTrack?.isEnabled = false

        dataChannel?.close()
        dataChannel = nil
        
        localAudioTrack = nil
        remoteAudioTrack = nil
        audioSender = nil
        pausesSendingWhenMuted = false
        isAudioSendingActive = true
        
        peerConnection?.close()
        peerConnection = nil
        
        factory = nil
        #if os(iOS)
        AudioSessionCoordinator.shared.setWebRTCAudioDemand(false, for: self, name: "WebRTCManager disconnect")
        #endif
        #endif
        
        connectionState = .disconnected
        onConnectionStateChange?(.disconnected)
    }
    
    // MARK: - Audio Control
    /// 启用/禁用本地音频轨道（麦克风开关）
    public func setLocalAudioEnabled(_ enabled: Bool) {
        #if canImport(WebRTC)
        localAudioTrack?.isEnabled = enabled
        logInfo("[WebRTCManager] Local audio \(enabled ? "enabled" : "disabled")")
        applyLocalAudioSending()
        #endif
    }

    #if canImport(WebRTC)
    /// 翻译专线：关麦时把发送端编码设为不活动（`encodings[].isActive = false`），开麦恢复。
    /// 不需要重新协商，连接保持。不能用 `sender.track = nil`：原生 libwebrtc 的采集来自音频设备
    /// 模块、不经过音轨，摘掉音轨只等于静音，iPhone 实测关麦 66 秒仍发了 3333 个包。
    /// 其他会话不做任何事
    private func applyLocalAudioSending() {
        guard pausesSendingWhenMuted, let audioSender, let localAudioTrack else { return }
        let shouldSend = localAudioTrack.isEnabled
        guard shouldSend != isAudioSendingActive else { return }
        let parameters = audioSender.parameters
        guard !parameters.encodings.isEmpty else {
            logWarning("[WebRTCManager] Audio sender has no encodings, cannot pause sending")
            return
        }
        for encoding in parameters.encodings {
            encoding.isActive = shouldSend
        }
        audioSender.parameters = parameters
        isAudioSendingActive = shouldSend
        logInfo("[WebRTCManager] Translation audio sending \(shouldSend ? "resumed" : "paused")")
        logOutboundAudioPackets(reason: shouldSend ? "resume" : "pause")
    }

    /// 记录本地音频已发出的 RTP 包数：关麦期间两次记录之间不增长，说明确实没在推流
    private func logOutboundAudioPackets(reason: String) {
        guard let peerConnection else { return }
        peerConnection.statistics { report in
            let packets = report.statistics.values
                .filter { $0.type == "outbound-rtp" && ($0.values["kind"] as? String) == "audio" }
                .compactMap { ($0.values["packetsSent"] as? NSNumber)?.intValue }
                .reduce(0, +)
            // 统计回调不在主线程，日志函数是 MainActor
            Task { @MainActor in
                logInfo("[WebRTCManager] Outbound audio packetsSent=\(packets) (\(reason))")
            }
        }
    }
    #endif
    
    /// 离页挂起时停掉 / 返回时恢复 WebRTC 音频单元（仅 iOS）：只关本地音轨时 VPIO 仍在采集，
    /// 系统录音指示常亮，违背「离开页面不得持续监听」
    public func setAudioIOSuspended(_ suspended: Bool) {
        #if canImport(WebRTC) && os(iOS)
        guard peerConnection != nil else { return }
        AudioSessionCoordinator.shared.setWebRTCAudioDemand(!suspended, for: self, name: "WebRTCManager \(suspended ? "suspend" : "resume")")
        #endif
    }

    /// 获取本地音频是否启用
    public var isLocalAudioEnabled: Bool {
        #if canImport(WebRTC)
        return localAudioTrack?.isEnabled ?? false
        #else
        return false
        #endif
    }
    
    // MARK: - Send Data
    public func sendData(_ data: Data) async throws {
        #if canImport(WebRTC)
        // 以 dataChannel.readyState 为准而非 connectionState：ICE 瞬断
        // (disconnected 是可自愈的瞬态)期间 data channel 通常仍 open，
        // 按 connectionState 判死会把本可继续工作的通道拒绝掉
        guard let dataChannel = dataChannel, dataChannel.readyState == .open else {
            throw WebRTCError.dataChannelNotOpen
        }

        let buffer = RTCDataBuffer(data: data, isBinary: false)
        dataChannel.sendData(buffer)
        #else
        throw WebRTCError.notAvailable
        #endif
    }
    
    func sendText(_ text: String) async throws {
        guard let data = text.data(using: .utf8) else {
            throw WebRTCError.invalidSDP
        }
        try await sendData(data)
    }
    
    // MARK: - Token Fetching
    private func fetchEphemeralToken(
        apiKey: String,
        model: String,
        sessionKind: RealtimeSessionKind,
        targetLanguage: String,
        transcribeModel: String,
        noiseReductionType: String?,
        voice: String,
        instructions: String? = nil
    ) async throws -> String {
        let urlString = sessionKind == .translation
            ? APIConfig.realtimeTranslationTokenURL
            : APIConfig.realtimeTokenURL
        let url = URL(string: urlString)!
        logInfo("[WebRTCManager] Client secret endpoint: \(urlString), model: \(model), session: \(sessionKind.localizedName)")

        var sessionDict: [String: Any]
        if sessionKind == .translation {
            // gpt-realtime-translate 使用 dynamic voice adaptation，不支持自定义 voice/noise_reduction 以外的参数
            sessionDict = [
                "model": model,
                "audio": translationAudioConfig(
                    targetLanguage: targetLanguage,
                    transcribeModel: "gpt-realtime-whisper",
                    noiseReductionType: noiseReductionType
                )
            ]
        } else {
            // 普通 Realtime session 保持现有 voice-agent 配置；详细配置仍通过 session.update 发送。
            sessionDict = [
                "type": "realtime",
                "model": model,
                "audio": [
                    "input": [
                        "transcription": [
                            "model": transcribeModel
                        ]
                    ],
                    "output": [
                        "voice": voice
                    ]
                ]
            ]

            if let instructions = instructions, !instructions.isEmpty {
                sessionDict["instructions"] = instructions
            }
        }
        
        let sessionConfig: [String: Any] = [
            "session": sessionDict
        ]
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: sessionConfig)
        
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            
            guard let httpResponse = response as? HTTPURLResponse else {
                throw WebRTCError.tokenFetchFailed(underlying: NSError(domain: "WebRTCManager", code: -1))
            }
            
            guard httpResponse.statusCode == 200 else {
                let errorMessage = String(data: data, encoding: .utf8) ?? "Unknown error"
                throw WebRTCError.signalingFailed(
                    statusCode: httpResponse.statusCode,
                    message: errorMessage
                )
            }
            
            // Parse response - handle both formats
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let secret = json["client_secret"] as? [String: Any],
               let value = secret["value"] as? String {
                return value
            }
            
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let value = json["value"] as? String {
                return value
            }
            
            throw WebRTCError.tokenFetchFailed(underlying: NSError(domain: "WebRTCManager", code: -2, userInfo: [NSLocalizedDescriptionKey: "Invalid token response"]))
            
        } catch let error as WebRTCError {
            throw error
        } catch {
            throw WebRTCError.tokenFetchFailed(underlying: error)
        }
    }
    
    // MARK: - SDP Exchange
    private func exchangeSDP(
        offer: String,
        token: String,
        sessionKind: RealtimeSessionKind
    ) async throws -> String {
        let urlString = sessionKind == .translation
            ? APIConfig.realtimeTranslationWebRTCURL
            : APIConfig.realtimeWebRTCURL
        let url = URL(string: urlString)!
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/sdp", forHTTPHeaderField: "Content-Type")
        request.httpBody = offer.data(using: .utf8)
        
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            
            guard let httpResponse = response as? HTTPURLResponse else {
                throw WebRTCError.signalingFailed(statusCode: 0, message: "Invalid response")
            }
            
            guard httpResponse.statusCode == 200 || httpResponse.statusCode == 201 else {
                let errorMessage = String(data: data, encoding: .utf8) ?? "Unknown error"
                throw WebRTCError.signalingFailed(
                    statusCode: httpResponse.statusCode,
                    message: errorMessage
                )
            }
            
            guard let answerSDP = String(data: data, encoding: .utf8) else {
                throw WebRTCError.invalidSDP
            }
            
            return answerSDP
            
        } catch let error as WebRTCError {
            throw error
        } catch {
            throw WebRTCError.connectionFailed(underlying: error)
        }
    }

    private func translationAudioConfig(
        targetLanguage: String,
        transcribeModel: String,
        noiseReductionType: String?
    ) -> [String: Any] {
        var input: [String: Any] = [
            "transcription": ["model": transcribeModel]
        ]
        if let noiseReductionType, noiseReductionType != "disabled" {
            input["noise_reduction"] = ["type": noiseReductionType]
        } else {
            input["noise_reduction"] = NSNull()
        }

        return [
            "input": input,
            "output": ["language": targetLanguage]
        ]
    }
}

// MARK: - RTCPeerConnectionDelegate
#if canImport(WebRTC)
extension WebRTCManager: RTCPeerConnectionDelegate {
    public nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {
        Task { @MainActor in
            logDebug("[WebRTCManager] Signaling state changed: \(stateChanged)")
        }
    }
    
    public nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {
        // 在 Task 外获取 audioTrack 引用
        let audioTrack = stream.audioTracks.first
        Task { @MainActor in
            // 旧 peerConnection 的迟到回调不得覆盖新会话的远端轨道
            guard peerConnection === self.peerConnection else { return }
            logInfo("[WebRTCManager] Remote stream added")
            if let track = audioTrack {
                self.remoteAudioTrack = track
            }
        }
    }
    
    public nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {
        Task { @MainActor in
            logDebug("[WebRTCManager] Remote stream removed")
        }
    }
    
    public nonisolated func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {
        Task { @MainActor in
            logDebug("[WebRTCManager] Should negotiate")
        }
    }
    
    public nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {
        Task { @MainActor in
            // 旧 peerConnection 的迟到回调（断开后快速重连窗口内的 .closed/.failed）
            // 不得把新会话状态打成 disconnected
            guard peerConnection === self.peerConnection else { return }
            logInfo("[WebRTCManager] ICE connection state: \(newState)")
            
            switch newState {
            case .connected, .completed:
                if self.connectionState != .connected {
                    self.connectionState = .connected
                    self.onConnectionStateChange?(.connected)
                }
            case .disconnected:
                self.connectionState = .disconnected
                self.onConnectionStateChange?(.disconnected)
            case .failed:
                self.connectionState = .failed("ICE failed")
                self.onConnectionStateChange?(.failed("ICE failed"))
            case .closed:
                self.connectionState = .disconnected
                self.onConnectionStateChange?(.disconnected)
            default:
                break
            }
        }
    }
    
    public nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {
        Task { @MainActor in
            logDebug("[WebRTCManager] ICE gathering state: \(newState)")
        }
    }
    
    public nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        Task { @MainActor in
            logDebug("[WebRTCManager] Generated ICE candidate")
        }
    }
    
    public nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {
        Task { @MainActor in
            logDebug("[WebRTCManager] Removed ICE candidates")
        }
    }
    
    public nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {
        // 设置 delegate 在非隔离上下文（delegate 方法也是 nonisolated）
        dataChannel.delegate = self
        Task { @MainActor in
            // 旧 peerConnection 的迟到回调不得覆盖新会话的 dataChannel
            guard peerConnection === self.peerConnection else { return }
            logInfo("[WebRTCManager] DataChannel opened")
            self.dataChannel = dataChannel
        }
    }
}

// MARK: - RTCDataChannelDelegate
extension WebRTCManager: RTCDataChannelDelegate {
    public nonisolated func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        let state = dataChannel.readyState
        Task { @MainActor in
            logInfo("[WebRTCManager] DataChannel state: \(state)")
        }
    }
    
    public nonisolated func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        if let message = String(data: buffer.data, encoding: .utf8) {
            // 不在此记日志：OpenAIRealtimeClient 入口已按事件记录，此前每条消息记两次
            Task { @MainActor in
                // 断开前已派发、断开后才执行的迟到消息（或旧连接的通道）一律丢弃
                guard dataChannel === self.dataChannel else { return }
                self.onDataChannelMessage?(message)
            }
        }
    }
}
#endif
