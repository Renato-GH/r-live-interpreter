import SwiftUI
import AppKit
import AppCore

struct ContentView: View {
    @State private var sidebarSelection: SidebarItem = .interpreter
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    /// 翻译官 VM 由窗口持有：侧栏切换会销毁 InterpreterView，挂起中的会话不能随之丢失
    @State private var interpreterViewModel: InterpreterViewModel?
    @EnvironmentObject private var settings: AppSettings

    private let sidebarMinWidth: CGFloat = 220
    private let sidebarIdealWidth: CGFloat = 250
    private let sidebarMaxWidth: CGFloat = 360
    private let detailMinWidth: CGFloat = 430
    private let splitViewChromeAllowance: CGFloat = 18

    enum SidebarItem: Hashable {
        case interpreter
        case interpreterHistory
        case practice
        case practiceHistory
        case settings
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            ContentSidebar(selection: $sidebarSelection)
                .navigationSplitViewColumnWidth(
                    min: sidebarMinWidth,
                    ideal: sidebarIdealWidth,
                    max: sidebarMaxWidth
                )
        } detail: {
            detailContainer
                .frame(minWidth: detailMinWidth, maxWidth: .infinity, maxHeight: .infinity)
                .background(.background)
                .navigationSplitViewColumnWidth(min: detailMinWidth, ideal: 520)
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: minimumWindowWidth, minHeight: 285)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    showSidebarIfNeeded()
                    sidebarSelection = .settings
                } label: {
                    Label("Settings", systemImage: "gearshape")
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .appNavigateToSettings)) { _ in
            showSidebarIfNeeded()
            sidebarSelection = .settings
        }
        .onDisappear {
            // 关闭窗口：用户回不到这场会话，立即结束（不等 3 分钟离页兜底）
            guard let interpreterViewModel else { return }
            Task { await interpreterViewModel.endSession() }
        }
        .textSelection(.enabled)
    }


    private var isSidebarHidden: Bool {
        columnVisibility == .detailOnly
    }

    private var minimumWindowWidth: CGFloat {
        isSidebarHidden ? detailMinWidth : sidebarMinWidth + detailMinWidth + splitViewChromeAllowance
    }

    private func showSidebarIfNeeded() {
        if isSidebarHidden {
            columnVisibility = .all
        }
    }

    @ViewBuilder
    private var detailContainer: some View {
        switch sidebarSelection {
        case .interpreter:
            InterpreterView(viewModel: $interpreterViewModel)
        case .interpreterHistory:
            InterpreterHistoryView()
        case .practice:
            PracticeView()
        case .practiceHistory:
            PracticeHistoryView()
        case .settings:
            SettingsView()
        }
    }
}

private struct ContentSidebar: View {
    @Binding var selection: ContentView.SidebarItem
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        List(selection: $selection) {
            Section {
                sidebarNavigationRow(item: .interpreter, title: "Interpreter", systemImage: "arrow.triangle.2.circlepath")
                sidebarHistoryRow(item: .interpreterHistory)
                sidebarNavigationRow(item: .practice, title: "Practice", systemImage: "bubble.left.and.bubble.right")
                sidebarHistoryRow(item: .practiceHistory)
            }

            interpreterSettingsSection
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(Color(nsColor: .controlBackgroundColor))
        .transaction { transaction in
            transaction.animation = nil
        }
    }

    private func sidebarNavigationRow(item: ContentView.SidebarItem, title: LocalizedStringKey, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .tag(item)
    }

    private func sidebarHistoryRow(item: ContentView.SidebarItem) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "clock")
            Text("History")
            Spacer()
        }
        .tag(item)
    }

    private var interpreterSettingsSection: some View {
        Section {
            Divider()

            sidebarSettingsBlock {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Route")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(AppRoute.allCases) { route in
                            SidebarRouteRow(
                                route: route,
                                isSelected: settings.appRoute == route
                            ) {
                                withAnimation {
                                    settings.appRoute = route
                                }
                            }
                        }
                    }
                }
            }

            if settings.appRoute.isRealtime {
                realtimeSettingsSection
            } else {
                nonRealtimeSettingsSection
            }

            Divider()

            languageSettingsSection
        }
    }

    @ViewBuilder
    private var realtimeSettingsSection: some View {
        sidebarSettingsBlock {
            VStack(alignment: .leading, spacing: 8) {
                Text("Model")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                if settings.appRoute == .realtimeTranslate {
                    Text(SupportedModel.realtimeTranslate.rawValue)
                        .font(.callout)
                        .foregroundStyle(.primary)
                } else {
                    Picker("", selection: $settings.qualityMode) {
                        ForEach(QualityMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .labelsHidden()
                }
            }
        }

        sidebarSettingsBlock {
            VStack(alignment: .leading, spacing: 8) {
                Text("Realtime Connection")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(ConnectionMode.allCases) { mode in
                        SidebarConnectionModeRow(
                            mode: mode,
                            isSelected: settings.connectionMode == mode
                        ) {
                            settings.connectionMode = mode
                        }
                    }
                }
            }
        }

        sidebarSettingsBlock {
            VStack(alignment: .leading, spacing: 8) {
                Text("Input Mode")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                SidebarInputModeRow(
                    icon: "waveform",
                    title: "Automatic",
                    subtitle: "The server detects speech",
                    isSelected: settings.vadAutoMode
                ) {
                    withAnimation {
                        settings.vadAutoMode = true
                    }
                }

                SidebarInputModeRow(
                    icon: "hand.tap.fill",
                    title: "Manual",
                    subtitle: "Click to control recording",
                    isSelected: !settings.vadAutoMode
                ) {
                    withAnimation {
                        settings.vadAutoMode = false
                    }
                }
            }
        }

        sidebarSettingsBlock {
            VStack(alignment: .leading, spacing: 8) {
                Text("Turn Detection")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                ForEach(TurnDetectionMode.allCases) { mode in
                    SidebarTurnDetectionRow(
                        mode: mode,
                        isSelected: settings.turnDetectionMode == mode
                    ) {
                        withAnimation {
                            settings.turnDetectionMode = mode
                        }
                    }
                }
            }
        }

        autoPlaySettingsBlock
    }

    /// 实时 / 非实时两个区块共用（非实时线路原来没有这个开关）
    private var autoPlaySettingsBlock: some View {
        sidebarSettingsBlock {
            Toggle("Play Translations Automatically", isOn: $settings.autoPlayEnabled)
                .disabled(settings.isLiveWebRTCAudio)
                .help(settings.isLiveWebRTCAudio
                      ? "In WebRTC mode the server plays AI audio directly, so it can’t be saved"
                      : "Plays each translation aloud when it’s ready")
        }
    }

    @ViewBuilder
    private var nonRealtimeSettingsSection: some View {
        sidebarSettingsBlock {
            VStack(alignment: .leading, spacing: 8) {
                Text("Non-Realtime")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                LabeledContent("Text") {
                    Picker("", selection: $settings.textFallbackProvider) {
                        ForEach(AIProvider.allCases) { provider in
                            Text(settings.textFallbackModel(for: provider).rawValue).tag(provider)
                        }
                    }
                    .labelsHidden()
                }

                // 只调当前首选服务商的档位；其余服务商在设置页调
                LabeledContent("Reasoning") {
                    Picker("", selection: settings.textReasoningLevelBinding(for: settings.textFallbackProvider)) {
                        ForEach(settings.textFallbackProvider.textReasoningLevels) { level in
                            Text(level.localizedName).tag(level)
                        }
                    }
                    .labelsHidden()
                }

                LabeledContent("Transcription") {
                    Text(TranscribeModel.transcribe.rawValue)
                        .font(.callout)
                }

                LabeledContent("Speech") {
                    Text(TTSModel.realtime21Mini.rawValue)
                        .font(.callout)
                }
            }
        }

        autoPlaySettingsBlock
    }

    private var languageSettingsSection: some View {
        sidebarSettingsBlock {
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("My Language")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Picker("", selection: $settings.sourceLanguage) {
                        ForEach(Language.allCases) { language in
                            Text(language.flag + " " + language.localizedName).tag(language)
                        }
                    }
                    .labelsHidden()
                }

                Button {
                    let temp = settings.sourceLanguage
                    settings.sourceLanguage = settings.targetLanguage
                    settings.targetLanguage = temp
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.body.weight(.medium))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 28, height: 28)
                        .background(Color.accentColor.opacity(0.1))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 4)

                VStack(alignment: .leading, spacing: 4) {
                    Text("Other Person’s Language")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Picker("", selection: $settings.targetLanguage) {
                        ForEach(Language.allCases) { language in
                            Text(language.flag + " " + language.localizedName).tag(language)
                        }
                    }
                    .labelsHidden()
                }
            }
        }
    }

    @ViewBuilder
    private func sidebarSettingsBlock<Content: View>(
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(alignment: .top, spacing: 0) {
            content()
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
    }
}

struct SidebarConnectionModeRow: View {
    let mode: ConnectionMode
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: isSelected ? "circle.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    .imageScale(.small)

                Text(mode == .webRTC ? "WebRTC" : "WebSocket")
                    .foregroundStyle(.primary)

                Spacer()
            }
        }
        .buttonStyle(.plain)
    }
}

struct SidebarRouteRow: View {
    let route: AppRoute
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: routeIconName)
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    .imageScale(.small)
                    .frame(width: 16)

                VStack(alignment: .leading, spacing: 1) {
                    Text(route.localizedName)
                        .font(.callout)
                        .foregroundStyle(.primary)
                    Text(route.description)
                        .font(.statusLabel2)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if isSelected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Color.accentColor)
                        .imageScale(.small)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var routeIconName: String {
        switch route {
        case .realtime:
            return "dot.radiowaves.left.and.right"
        case .realtimeTranslate:
            return "arrow.triangle.2.circlepath"
        case .nonRealtime:
            return "waveform.path.badge.plus"
        }
    }
}

struct SidebarInputModeRow: View {
    let icon: String
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    .imageScale(.small)
                    .frame(width: 16)

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.callout)
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.statusLabel2)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if isSelected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Color.accentColor)
                        .imageScale(.small)
                }
            }
        }
        .buttonStyle(.plain)
    }
}

struct SidebarTurnDetectionRow: View {
    let mode: TurnDetectionMode
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: isSelected ? "circle.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    .imageScale(.small)

                VStack(alignment: .leading, spacing: 1) {
                    Text(mode.localizedName)
                        .font(.callout)
                        .foregroundStyle(.primary)
                    Text(mode.description)
                        .font(.statusLabel2)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if isSelected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Color.accentColor)
                        .imageScale(.small)
                }
            }
        }
        .buttonStyle(.plain)
    }
}

#Preview {
    ContentView()
        .environmentObject(AppSettings())
}
