import SwiftUI

// MARK: - Connection Mode Banner
/// 连接模式横幅组件 - 在 WebRTC 模式下提示用户功能限制
public struct ConnectionModeBanner: View {
    @EnvironmentObject private var settings: AppSettings
    @State private var isDismissed = false
    
    public init() {}
    
    public var body: some View {
        // 非实时线路不走 WebRTC，AI 音频照常缓存，不提示
        if settings.isLiveWebRTCAudio && !isDismissed {
            HStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color.processing)
                    .font(.system(size: 16))
                
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "Using WebRTC", bundle: .module))
                        .font(.callout)
                        .fontWeight(.medium)
                    
                    Text(String(localized: "AI audio can’t be saved, so playback is limited", bundle: .module))
                        .font(.statusLabel2)
                        .foregroundStyle(.secondary)
                }
                
                Spacer()
                
                Button {
                    // 导航到设置
                    NotificationCenter.default.post(name: .appNavigateToSettings, object: nil)
                } label: {
                    Text(String(localized: "Open Settings", bundle: .module))
                        .font(.statusLabel2)
                        .fontWeight(.medium)
                }
                .buttonStyle(.borderless)
                
                Button {
                    isDismissed = true
                } label: {
                    Image(systemName: "xmark")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, AppSpacing.md)
            .padding(.vertical, AppSpacing.ms)
            .background(Color.processing.opacity(0.1))
            .background(.thickMaterial)
            .overlay(
                Rectangle()
                    .fill(Color.processing.opacity(0.3))
                    .frame(height: 1),
                alignment: .top
            )
        }
    }
}

// MARK: - Practice Mode WebSocket Recommendation Banner
/// 陪练员模式 WebSocket 推荐横幅 - 强烈建议使用 WebSocket 模式
public struct PracticeModeWebSocketBanner: View {
    public enum Style {
        case regular
        case compact
    }

    @EnvironmentObject private var settings: AppSettings
    @State private var isDismissed = false

    private let style: Style
    /// 影子跟读的语音是单独合成的，WebRTC 下也能重听，不用提示
    private let isHidden: Bool

    public init(style: Style = .regular, isHidden: Bool = false) {
        self.style = style
        self.isHidden = isHidden
    }

    public var body: some View {
        // 非实时线路不走 WebRTC，AI 音频照常缓存，不提示
        if settings.isLiveWebRTCAudio && !isHidden && !isDismissed {
            bannerContent
            .padding(style == .compact ? 10 : 12)
            .background(Color.warning.opacity(0.08))
            .background(.thickMaterial)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.warning.opacity(0.3), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .padding(.horizontal, AppSpacing.md)
            .padding(.vertical, style == .compact ? AppSpacing.xs : AppSpacing.sm)
        }
    }

    @ViewBuilder
    private var bannerContent: some View {
        switch style {
        case .regular:
            VStack(spacing: 8) {
                HStack(spacing: 12) {
                    Image(systemName: "lightbulb.fill")
                        .foregroundStyle(Color.warning)
                        .font(.system(size: 18))

                    VStack(alignment: .leading, spacing: 4) {
                        Text(String(localized: "WebSocket Recommended", bundle: .module))
                            .font(.callout)
                            .fontWeight(.semibold)

                        Text(String(localized: "Practice needs playback. WebSocket saves all audio so you can replay it", bundle: .module))
                            .font(.statusLabel2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer()

                    dismissButton
                }

                HStack {
                    Spacer()

                    switchButton(String(localized: "Switch to WebSocket", bundle: .module))
                }
            }

        case .compact:
            HStack(spacing: 10) {
                Image(systemName: "lightbulb.fill")
                    .foregroundStyle(Color.warning)
                    .font(.system(size: 18))

                Text(String(localized: "Use WebSocket to replay practice audio", bundle: .module))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)

                switchButton(String(localized: "Switch", bundle: .module))

                dismissButton
            }
        }
    }

    private var dismissButton: some View {
        Button {
            isDismissed = true
        } label: {
            Image(systemName: "xmark")
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
    }

    private func switchButton(_ title: String) -> some View {
        Button {
            settings.connectionMode = .webSocket
            isDismissed = true
        } label: {
            Label(title, systemImage: "arrow.right.circle")
                .font(.statusLabel)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
    }
}

// MARK: - Connection Mode Indicator
/// 连接模式指示器 - 小型状态显示
public struct ConnectionModeIndicator: View {
    @EnvironmentObject private var settings: AppSettings
    
    public init() {}
    
    public var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(settings.connectionMode == .webRTC ? Color.processing : Color.brand)
                .frame(width: 6, height: 6)
            
            Text(settings.connectionMode == .webRTC ? "WebRTC" : "WebSocket")
                .font(.statusLabel2)
                .foregroundStyle(.secondary)
            
            if settings.connectionMode == .webRTC {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 14))
                    .foregroundStyle(Color.processing)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.secondary.opacity(0.1))
        .clipShape(Capsule())
        .help(settings.connectionMode == .webRTC 
              ? String(localized: "AI audio can’t be saved in WebRTC mode", bundle: .module)
              : String(localized: "WebSocket mode saves all audio", bundle: .module))
    }
}
