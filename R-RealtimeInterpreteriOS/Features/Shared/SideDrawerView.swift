import SwiftUI
import AppCore

// MARK: - Side Drawer View
/// iOS 左侧滑出抽屉，包含快捷设置和操作
struct SideDrawerView: View {
    @EnvironmentObject private var settings: AppSettings
    @Binding var isPresented: Bool

    let interpreterViewModel: (any ObservableObject)?
    let practiceSessions: [PracticeSession]?
    let onShowHistory: (() -> Void)?
    let onResumeSession: (() -> Void)?
    let onReconnect: (() -> Void)?
    let onImmersiveMode: (() -> Void)?

    var body: some View {
        GeometryReader { geo in
            let drawerWidth = min(geo.size.width * 0.8, 340)

            ZStack {
                if isPresented {
                    Color.black.opacity(0.4)
                        .ignoresSafeArea()
                        .onTapGesture { dismiss() }
                        .transition(.opacity)

                    drawerContent(drawerWidth: drawerWidth)
                        .transition(.move(edge: .leading))
                }
            }
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: isPresented)
        }
    }

    private func drawerContent(drawerWidth: CGFloat) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                drawerHeader
                Divider()
                routeSection
                Divider()
                actionsSection
                Spacer(minLength: AppSpacing.xl)
            }
        }
        .frame(width: drawerWidth)
        .background(Color(uiColor: .systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.card))
        .shadow(color: .black.opacity(0.2), radius: 20, x: 4, y: 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    // MARK: - Header
    private var drawerHeader: some View {
        HStack {
            Text("Quick Settings")
                .font(.appTitle2)
                .foregroundStyle(.primary)

            Spacer()

            Button(action: { dismiss() }) {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, AppSpacing.md)
        .padding(.vertical, AppSpacing.md)
    }

    // MARK: - Route Section
    private var routeSection: some View {
        VStack(spacing: AppSpacing.sm) {
            sectionLabel("Mode")

            Picker("", selection: Binding(
                get: { settings.appRoute },
                set: { settings.appRoute = $0 }
            )) {
                Text("Realtime").tag(AppRoute.realtime)
                Text("Translate").tag(AppRoute.realtimeTranslate)
                Text("Non-Realtime").tag(AppRoute.nonRealtime)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, AppSpacing.md)

            if settings.appRoute.isRealtime {
                realtimeRouteOptions
            } else {
                nonRealtimeRouteOptions
            }
        }
        .padding(.vertical, AppSpacing.sm)
    }

    private var realtimeRouteOptions: some View {
        VStack(spacing: AppSpacing.sm) {
            if settings.appRoute == .realtimeTranslate {
                DrawerOptionValueRow(title: "Model", value: SupportedModel.realtimeTranslate.rawValue)
            } else {
                DrawerOptionMenuRow(title: "Model", value: settings.realtimeModel.rawValue) {
                    ForEach(QualityMode.allCases) { mode in
                        Button(mode.rawValue) { settings.qualityMode = mode }
                    }
                }
            }

            DrawerOptionMenuRow(title: "Connection", value: settings.connectionMode.localizedName) {
                Button("WebRTC") { settings.connectionMode = .webRTC }
                Button("WebSocket") { settings.connectionMode = .webSocket }
            }

            DrawerOptionMenuRow(title: "Input", value: settings.vadAutoMode ? String(localized: "Automatic") : String(localized: "Manual")) {
                Button("Automatic") { settings.vadAutoMode = true }
                Button("Manual") { settings.vadAutoMode = false }
            }
        }
        .padding(.horizontal, AppSpacing.md)
    }

    private var nonRealtimeRouteOptions: some View {
        VStack(spacing: AppSpacing.sm) {
            nonRealtimeTextModelRow
            nonRealtimeTextReasoningRow
            nonRealtimeTranscribeModelRow
            nonRealtimeTTSModelRow
        }
        .padding(.horizontal, AppSpacing.md)
    }

    private var nonRealtimeTextModelRow: some View {
        DrawerOptionMenuRow(title: "Text", value: settings.textFallbackModel.rawValue) {
            ForEach(AIProvider.allCases) { provider in
                Button(settings.textFallbackModel(for: provider).rawValue) { settings.textFallbackProvider = provider }
            }
        }
    }

    /// 只调当前首选服务商的档位；其余服务商在设置页调
    private var nonRealtimeTextReasoningRow: some View {
        let provider = settings.textFallbackProvider
        return DrawerOptionMenuRow(title: "Reasoning", value: settings.textReasoningLevel(for: provider).localizedName) {
            ForEach(provider.textReasoningLevels) { level in
                Button(level.localizedName) { settings.setTextReasoningLevel(level, for: provider) }
            }
        }
    }

    private var nonRealtimeTranscribeModelRow: some View {
        DrawerOptionValueRow(title: "Transcription", value: TranscribeModel.transcribe.rawValue)
    }

    private var nonRealtimeTTSModelRow: some View {
        DrawerOptionValueRow(title: "Speech", value: TTSModel.realtime21Mini.rawValue)
    }

    // MARK: - Actions Section
    private var actionsSection: some View {
        VStack(spacing: 0) {
            sectionLabel("Actions")

            if let vm = interpreterViewModel as? InterpreterViewModel {
                Toggle(isOn: Binding(
                    get: { vm.settings.autoPlayEnabled },
                    set: { vm.settings.autoPlayEnabled = $0 }
                )) {
                    Label("Play Translations Automatically", systemImage: "speaker.wave.2")
                }
                .font(.appBody)
                .tint(.brand)
                .disabled(vm.settings.isLiveWebRTCAudio)
                .padding(.horizontal, AppSpacing.md)
                .padding(.vertical, AppSpacing.sm)

                Divider().padding(.leading, AppSpacing.md)
            }

            if let onReconnect {
                Button { dismiss(); onReconnect() } label: {
                    Label("Reconnect", systemImage: "arrow.clockwise")
                        .font(.appBody)
                        .foregroundStyle(.primary)
                }
                .padding(.horizontal, AppSpacing.md)
                .padding(.vertical, AppSpacing.sm)

                Divider().padding(.leading, AppSpacing.md)
            }

            if let onImmersiveMode {
                Button { dismiss(); onImmersiveMode() } label: {
                    Label("Immersive Mode", systemImage: "rectangle.split.1x2")
                        .font(.appBody)
                        .foregroundStyle(.primary)
                }
                .padding(.horizontal, AppSpacing.md)
                .padding(.vertical, AppSpacing.sm)

                Divider().padding(.leading, AppSpacing.md)
            }

            if let onShowHistory {
                Button { dismiss(); onShowHistory() } label: {
                    Label(historyLabel, systemImage: "clock.arrow.circlepath")
                        .font(.appBody)
                        .foregroundStyle(.primary)
                }
                .padding(.horizontal, AppSpacing.md)
                .padding(.vertical, AppSpacing.sm)

                Divider().padding(.leading, AppSpacing.md)
            }

            if let onResumeSession, let sessions = practiceSessions, !sessions.isEmpty {
                Button { dismiss(); onResumeSession() } label: {
                    Label("Resume Last Session", systemImage: "arrow.counterclockwise")
                        .font(.appBody)
                        .foregroundStyle(.primary)
                }
                .padding(.horizontal, AppSpacing.md)
                .padding(.vertical, AppSpacing.sm)
            }
        }
        .padding(.vertical, AppSpacing.xs)
    }

    // MARK: - Helpers
    private func sectionLabel(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.statusLabel)
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
            .padding(.horizontal, AppSpacing.md)
            .padding(.top, AppSpacing.sm)
            .padding(.bottom, AppSpacing.xs)
    }

    private func dismiss() {
        withAnimation {
            isPresented = false
        }
    }

    private var historyLabel: String {
        interpreterViewModel is InterpreterViewModel ? String(localized: "History") : String(localized: "Practice History")
    }
}

private struct DrawerOptionMenuRow<MenuContent: View>: View {
    let title: LocalizedStringKey
    let value: String
    @ViewBuilder let menuContent: () -> MenuContent

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.xs) {
            Text(title)
                .font(.statusLabel)
                .foregroundStyle(.secondary)

            Menu {
                menuContent()
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: AppSpacing.xs) {
                    Text(value)
                        .font(.appBody)
                        .foregroundStyle(Color.brand)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Image(systemName: "chevron.up.chevron.down")
                        .font(.callout)
                        .foregroundStyle(Color.brand)
                        .imageScale(.small)
                }
                .padding(.horizontal, AppSpacing.sm)
                .padding(.vertical, AppSpacing.xs)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: AppSpacing.sm))
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct DrawerOptionValueRow: View {
    let title: LocalizedStringKey
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.xs) {
            Text(title)
                .font(.statusLabel)
                .foregroundStyle(.secondary)

            Text(value)
                .font(.appBody)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, AppSpacing.sm)
                .padding(.vertical, AppSpacing.xs)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: AppSpacing.sm))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Gesture Modifier
struct SideDrawerGestureModifier: ViewModifier {
    @Binding var isPresented: Bool

    func body(content: Content) -> some View {
        content
            .gesture(
                DragGesture(minimumDistance: 30)
                    .onEnded { value in
                        if value.startLocation.x < 40 && value.translation.width > 60 {
                            withAnimation {
                                isPresented = true
                            }
                        }
                    }
            )
    }
}

extension View {
    func sideDrawerGesture(isPresented: Binding<Bool>) -> some View {
        modifier(SideDrawerGestureModifier(isPresented: isPresented))
    }
}
