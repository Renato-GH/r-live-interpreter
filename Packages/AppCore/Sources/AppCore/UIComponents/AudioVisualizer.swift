import SwiftUI
#if os(macOS)
import AppKit
#endif

// MARK: - Waveform Phase Helpers
/// 确定性伪随机波形循环生成器：由 SwiftUI phase 动画驱动插值，
/// 替代随机数 + 10Hz Timer 的常开刷新（视图不可见时系统自动暂停）
private func makeWaveformPhases(phaseCount: Int, barCount: Int, phaseFactor: Double, barFactor: Double) -> [[CGFloat]] {
    var phases: [[CGFloat]] = []
    for phase in 0..<phaseCount {
        var bars: [CGFloat] = []
        for bar in 0..<barCount {
            let value: Double = 0.2 + 0.7 * abs(sin(Double(phase) * phaseFactor + Double(bar) * barFactor))
            bars.append(CGFloat(value))
        }
        phases.append(bars)
    }
    return phases
}

// MARK: - Volume Wave View
/// 音量律动波形视图 - 展示语音输入的音量变化
public struct VolumeWaveView: View {
    public var color: Color = .micListening

    private static let waveformPhases = makeWaveformPhases(
        phaseCount: 4, barCount: 7, phaseFactor: 1.3, barFactor: 0.8
    )

    public init(color: Color = .micListening) {
        self.color = color
    }

    public var body: some View {
        PhaseAnimator(Self.waveformPhases) { waveform in
            HStack(spacing: 4) {
                ForEach(waveform.indices, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(color)
                        .frame(width: 4, height: max(4, waveform[index] * 32))
                }
            }
        } animation: { _ in
            .easeInOut(duration: 0.5)
        }
        .frame(height: 36)
    }
}

// MARK: - Thinking Indicator View
/// 模型思考中动画 - Siri 风格光效
public struct ThinkingIndicatorView: View {
    @State private var isAnimating = false
    public var color: Color = .thinking

    public init(color: Color = .thinking) {
        self.color = color
    }

    public var body: some View {
        ZStack {
            // 外圈光晕
            Circle()
                .fill(color.opacity(0.2))
                .frame(width: 80, height: 80)
                .scaleEffect(isAnimating ? 1.2 : 0.8)
                .opacity(isAnimating ? 0.5 : 0.8)

            // 中圈
            Circle()
                .fill(color.opacity(0.4))
                .frame(width: 60, height: 60)
                .scaleEffect(isAnimating ? 1.1 : 0.9)

            // 内圈
            Circle()
                .fill(color)
                .frame(width: 40, height: 40)

            // 旋转指示器
            Circle()
                .trim(from: 0, to: 0.7)
                .stroke(color.opacity(0.8), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .frame(width: 56, height: 56)
                .rotationEffect(.degrees(isAnimating ? 360 : 0))
        }
        .onAppear {
            withAnimation(
                .linear(duration: 1.5)
                .repeatForever(autoreverses: false)
            ) {
                isAnimating = true
            }
        }
        .onDisappear {
            isAnimating = false
        }
    }
}

// MARK: - Voice Ripple View
/// VAD 波纹动画视图
public struct VoiceRippleView: View {
    @State private var isAnimating = false

    public init() {}

    public var body: some View {
        ZStack {
            // 三层波纹，不同延迟
            ForEach(0..<3) { i in
                Circle()
                    .stroke(Color.accentColor.opacity(0.3 - Double(i) * 0.1), lineWidth: 2)
                    .frame(width: 100 + CGFloat(i * 15), height: 100 + CGFloat(i * 15))
                    .scaleEffect(isAnimating ? 1.3 : 1)
                    .opacity(isAnimating ? 0 : 1)
                    .animation(
                        Animation.easeOut(duration: 1.8)
                            .repeatForever(autoreverses: false)
                            .delay(Double(i) * 0.4),
                        value: isAnimating
                    )
            }
        }
        .onAppear {
            isAnimating = true
        }
        .onDisappear {
            isAnimating = false
        }
    }
}

// MARK: - Microphone Status View
/// 麦克风状态综合视图 - 整合所有状态的可视化
public struct MicrophoneStatusView: View {
    public let state: VADState
    public let onTap: () -> Void
    /// 真·按住说话（手动提交模式）：非 nil 时按钮改用按压手势——
    /// 按下回调 true（开始录音）、松开/取消回调 false（停止并发送），onTap 不再触发
    public let onPressHold: ((Bool) -> Void)?

    /// 按压手势的最小时长取远超人类按住时长的值：perform 永不触发，
    /// 只用 onPressingChanged 的按下/松开沿（自定义麦克风按钮复用）
    public static let holdMinimumDuration: Double = 60

    public init(state: VADState, onTap: @escaping () -> Void, onPressHold: ((Bool) -> Void)? = nil) {
        self.state = state
        self.onTap = onTap
        self.onPressHold = onPressHold
    }

    /// iOS 主按钮视觉（按压/点击两种手势共用）
    #if !os(macOS)
    private var iOSButtonVisual: some View {
        ZStack {
            Circle()
                .fill(buttonColor)
                .frame(width: AppLayout.micButtonDiameterIOS, height: AppLayout.micButtonDiameterIOS)
                .shadow(color: buttonColor.opacity(0.4), radius: 12, x: 0, y: 4)

            Image(systemName: state.icon)
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(.white)

            if state == .listening {
                VolumeWaveView(color: .white)
                    .offset(y: -50)
                    .allowsHitTesting(false)
            }
        }
    }
    #endif

    public var body: some View {
        ZStack {
            // 背景波纹（仅在 listening/recording 时显示）
            // 波纹和思考动画只是装饰：描边会放大到约 1.7 倍直径，盖到相邻按钮上，不参与命中
            if state.shouldShowRipple {
                VoiceRippleView()
                    .frame(width: AppLayout.micRippleDiameter, height: AppLayout.micRippleDiameter)
                    .allowsHitTesting(false)
            }

            // 思考中指示器
            if state == .processing {
                ThinkingIndicatorView()
                    .allowsHitTesting(false)
            }

            // 主按钮
            Group {
                #if os(macOS)
                ZStack {
                    Circle()
                        .fill(buttonColor)
                        .frame(width: AppLayout.micButtonDiameterMac, height: AppLayout.micButtonDiameterMac)
                        .shadow(color: buttonColor.opacity(0.28), radius: 10, x: 0, y: 4)

                    if let onPressHold {
                        // 按住说话：透明命中区挂按压手势（图标层 allowsHitTesting(false)）
                        Color.clear
                            .frame(width: AppLayout.micButtonDiameterMac, height: AppLayout.micButtonDiameterMac)
                            .contentShape(Circle())
                            .onLongPressGesture(minimumDuration: Self.holdMinimumDuration, perform: {}) { pressing in
                                onPressHold(pressing)
                            }
                            .disabled(state == .processing || state == .speaking)
                    } else {
                        MacOSIconActionButton(
                            systemImageName: state.icon,
                            isEnabled: state != .processing && state != .speaking,
                            action: onTap
                        )
                        .frame(width: AppLayout.micButtonDiameterMac, height: AppLayout.micButtonDiameterMac)
                    }

                    Image(systemName: state.icon)
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(.white)
                        .allowsHitTesting(false)

                    if state == .listening {
                        VolumeWaveView(color: .white)
                            .offset(y: -50)
                    }
                }
                #else
                if let onPressHold {
                    // 按住说话：按下开始录音、松开/取消停止发送
                    iOSButtonVisual
                        .contentShape(Circle())
                        .onLongPressGesture(minimumDuration: Self.holdMinimumDuration, perform: {}) { pressing in
                            onPressHold(pressing)
                        }
                        .disabled(state == .processing || state == .speaking)
                } else {
                    Button(action: onTap) {
                        iOSButtonVisual
                    }
                    .buttonStyle(.plain)
                    .disabled(state == .processing || state == .speaking)
                }
                #endif
            }
            .scaleEffect(scaleEffect)
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: state)
        }
    }

    private var buttonColor: Color {
        switch state {
        case .recording, .error:
            return .recording
        case .processing, .speaking, .awaitingConfirmation:
            return .processing
        case .idle, .listening:
            return .brand
        }
    }

    private var scaleEffect: CGFloat {
        switch state {
        case .recording: return 1.05
        case .listening: return 1.02
        default: return 1.0
        }
    }
}

// MARK: - Session Control Bar
/// 会话控制栏 - 开始/结束对话按钮
public struct SessionControlBar: View {
    public let isConnected: Bool
    public let isConnecting: Bool
    public let onStart: () -> Void
    public let onEnd: () -> Void

    public init(isConnected: Bool, isConnecting: Bool, onStart: @escaping () -> Void, onEnd: @escaping () -> Void) {
        self.isConnected = isConnected
        self.isConnecting = isConnecting
        self.onStart = onStart
        self.onEnd = onEnd
    }

    public var body: some View {
        HStack(spacing: AppSpacing.md) {
            if isConnected {
                #if os(macOS)
                Spacer(minLength: 0)
                compactSessionButton(
                    title: String(localized: "End Conversation", bundle: .module),
                    systemImageName: "stop.fill",
                    foregroundColor: .alternateSelectedControlTextColor,
                    background: Color.recording,
                    isEnabled: true,
                    action: onEnd
                )
                Spacer(minLength: 0)
                #else
                Button(action: onEnd) {
                    Label(String(localized: "End Conversation", bundle: .module), systemImage: "stop.circle.fill")
                        .font(.buttonPrimary)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, AppSpacing.md)
                        .background(Color.recording)
                        .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.button))
                }
                .buttonStyle(.plain)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                #endif
            } else {
                #if os(macOS)
                Spacer(minLength: 0)
                compactSessionButton(
                    title: isConnecting ? String(localized: "Connecting…", bundle: .module) : String(localized: "Start Conversation", bundle: .module),
                    systemImageName: isConnecting ? "hourglass" : "play.fill",
                    foregroundColor: .alternateSelectedControlTextColor,
                    background: isConnecting ? Color.processing : Color.brand,
                    isEnabled: !isConnecting,
                    action: onStart
                )
                Spacer(minLength: 0)
                #else
                Button(action: onStart) {
                    HStack(spacing: AppSpacing.sm) {
                        if isConnecting {
                            ProgressView()
                                .scaleEffect(0.8)
                                .tint(.white)
                        }
                        Label(isConnecting ? String(localized: "Connecting…", bundle: .module) : String(localized: "Start Conversation", bundle: .module), systemImage: "play.circle.fill")
                            .font(.buttonPrimary)
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, AppSpacing.md)
                    .background(isConnecting ? Color.processing : Color.brand)
                    .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.button))
                }
                .buttonStyle(.plain)
                .disabled(isConnecting)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                #endif
            }
        }
        #if os(macOS)
        .padding(.horizontal, 0)
        #else
        .padding(.horizontal, AppSpacing.md)
        #endif
        .padding(.vertical, AppSpacing.sm)
        .animation(.spring(response: 0.3), value: isConnected)
    }

    #if os(macOS)
    private func compactSessionButton(
        title: String,
        systemImageName: String,
        foregroundColor: NSColor,
        background: Color,
        isEnabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 7) {
            Image(systemName: systemImageName)
                .font(.system(size: 14, weight: .semibold))
            Text(title)
                .font(.system(size: 16, weight: .semibold))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, AppSpacing.md)
        .frame(height: AppLayout.sessionButtonHeight)
        .fixedSize(horizontal: true, vertical: false)
        .background(background.opacity(isEnabled ? 1 : 0.45))
        .clipShape(Capsule())
        .overlay {
            HStack(spacing: 7) {
                MacOSLabelActionButton(
                    title: title,
                    systemImageName: systemImageName,
                    foregroundColor: foregroundColor,
                    isEnabled: isEnabled,
                    action: action
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .clipShape(Capsule())
        }
        .shadow(color: background.opacity(isEnabled ? 0.18 : 0), radius: 8, y: 3)
        .transition(.opacity.combined(with: .scale(scale: 0.96)))
    }
    #endif
}

#if os(macOS)
private struct MacOSIconActionButton: NSViewRepresentable {
    let systemImageName: String
    let isEnabled: Bool
    let action: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(action: action)
    }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: "", target: context.coordinator, action: #selector(Coordinator.performAction(_:)))
        button.isBordered = false
        button.isTransparent = true
        button.bezelStyle = .regularSquare
        button.setButtonType(.momentaryPushIn)
        button.focusRingType = .none
        update(button)
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.action = action
        update(button)
    }

    private func update(_ button: NSButton) {
        button.isEnabled = isEnabled
        let image = NSImage(systemSymbolName: systemImageName, accessibilityDescription: nil)
        image?.isTemplate = true
        button.image = image
        button.contentTintColor = isEnabled ? .alternateSelectedControlTextColor : .secondaryLabelColor
    }

    final class Coordinator: NSObject {
        var action: () -> Void

        init(action: @escaping () -> Void) {
            self.action = action
        }

        @objc func performAction(_ sender: NSButton) {
            action()
        }
    }
}

private struct MacOSLabelActionButton: NSViewRepresentable {
    let title: String
    let systemImageName: String
    let foregroundColor: NSColor
    let isEnabled: Bool
    let action: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(action: action)
    }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: title, target: context.coordinator, action: #selector(Coordinator.performAction(_:)))
        button.isBordered = false
        button.isTransparent = true
        button.bezelStyle = .regularSquare
        button.setButtonType(.momentaryPushIn)
        button.imagePosition = .imageLeading
        button.alignment = .center
        button.focusRingType = .none
        update(button)
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.action = action
        update(button)
    }

    private func update(_ button: NSButton) {
        button.isEnabled = isEnabled
        button.title = ""
        button.attributedTitle = NSAttributedString(string: "")
        button.image = nil
        button.toolTip = title
    }

    final class Coordinator: NSObject {
        var action: () -> Void

        init(action: @escaping () -> Void) {
            self.action = action
        }

        @objc func performAction(_ sender: NSButton) {
            action()
        }
    }
}
#endif

// MARK: - Recording Waveform View
/// 录音波形视图 - 循环波形的竖条动画
public struct RecordingWaveformView: View {
    private static let waveformPhases = makeWaveformPhases(
        phaseCount: 4, barCount: 20, phaseFactor: 0.9, barFactor: 0.7
    )

    public init() {}

    public var body: some View {
        PhaseAnimator(Self.waveformPhases) { waveform in
            HStack(spacing: 3) {
                ForEach(waveform.indices, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color.recording)
                        .frame(width: 4, height: waveform[index] * 40)
                }
            }
        } animation: { _ in
            .easeInOut(duration: 0.45)
        }
        .frame(height: 50)
    }
}

// MARK: - Empty Session View
/// 空会话状态视图 - 显示引导大图
public struct EmptySessionView: View {
    public let title: String
    public let subtitle: String
    public let icon: String

    public init(title: String, subtitle: String, icon: String) {
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
    }

    public var body: some View {
        VStack(spacing: AppSpacing.lg) {
            Spacer()

            Image(systemName: icon)
                .font(.system(size: 80))
                .foregroundStyle(Color.brand.opacity(0.6))
                #if !os(macOS)
                .symbolEffect(.bounce, options: .nonRepeating)
                #endif

            VStack(spacing: AppSpacing.sm) {
                Text(title)
                    .font(.appTitle)
                    .foregroundStyle(.primary)

                Text(subtitle)
                    .font(.messageSecondary)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, AppSpacing.xl)
            }

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
