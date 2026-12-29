import SwiftUI
import SwiftData
import AppCore

// MARK: - Settings View (macOS)
/// macOS 设置面板 - 采用系统设置风格
struct SettingsView: View {
    // MARK: - Environment
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.deviceInfo) private var deviceInfo

    // MARK: - Queries
    @Query private var conversations: [Conversation]
    @Query private var practiceSessions: [PracticeSession]

    @State private var selectedProvider: AIProvider = .openAI
    @State private var providerAPIKeyInput: String = ""
    @State private var providerAPIKeyStatus: String?
    @State private var cacheSizeText = String(localized: "Calculating…")
    @State private var showClearConversationsConfirmation = false
    @State private var showClearPracticeSessionsConfirmation = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    // API Key 设置组
                SettingsGroup(title: "Providers") {
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(AIProvider.allCases) { provider in
                            ProviderStatusRow(
                                provider: provider,
                                isSelected: selectedProvider == provider,
                                hasAPIKey: APIConfig.hasAPIKey(for: provider)
                            ) {
                                selectedProvider = provider
                                providerAPIKeyInput = ""
                                providerAPIKeyStatus = APIConfig.hasAPIKey(for: provider) ? String(localized: "Saved") : String(localized: "Not saved")
                            }
                        }

                        Divider()

                        VStack(alignment: .leading, spacing: 8) {
                            Text("\(selectedProvider.localizedName) API Key")
                                .foregroundStyle(.secondary)

                            SecureField("\(selectedProvider.localizedName) API Key", text: $providerAPIKeyInput)
                                .textContentType(.password)

                            HStack(spacing: 12) {
                                Button("Save API Key") {
                                    saveProviderAPIKey()
                                }
                                .buttonStyle(.borderedProminent)

                                Button("Delete", role: .destructive) {
                                    deleteProviderAPIKey()
                                }
                                .buttonStyle(.bordered)
                            }
                        }

                        Text(providerAPIKeyFooterText)
                            .foregroundStyle(.secondary)
                    }
                }

                // 线路与模型组
                SettingsGroup(title: "Route and Model") {
                    VStack(alignment: .leading, spacing: 16) {
                        VStack(spacing: 8) {
                            ConnectionCard(
                                title: "Realtime",
                                subtitle: "Regular voice session",
                                isSelected: settings.appRoute == .realtime
                            ) {
                                withAnimation {
                                    settings.appRoute = .realtime
                                }
                            }

                            ConnectionCard(
                                title: "Realtime Translate",
                                subtitle: "Dedicated interpreter route",
                                isSelected: settings.appRoute == .realtimeTranslate
                            ) {
                                withAnimation {
                                    settings.appRoute = .realtimeTranslate
                                }
                            }

                            ConnectionCard(
                                title: "Non-Realtime",
                                subtitle: "Transcribes your recording, runs the text model, then reads the result aloud",
                                isSelected: settings.appRoute == .nonRealtime
                            ) {
                                withAnimation {
                                    settings.appRoute = .nonRealtime
                                }
                            }
                        }

                        if settings.appRoute.isRealtime {
                            Divider()

                            VStack(alignment: .leading, spacing: 8) {
                                Text("Connection")
                                    .foregroundStyle(.secondary)

                                VStack(spacing: 8) {
                                    ConnectionCard(
                                        title: "WebRTC",
                                        subtitle: "Low delay. Translate audio plays straight from the remote track",
                                        isSelected: settings.connectionMode == .webRTC
                                    ) {
                                        withAnimation {
                                            settings.connectionMode = .webRTC
                                        }
                                    }

                                    ConnectionCard(
                                        title: "WebSocket",
                                        subtitle: "Output audio can be saved. Good for tests that need playback",
                                        isSelected: settings.connectionMode == .webSocket
                                    ) {
                                        withAnimation {
                                            settings.connectionMode = .webSocket
                                        }
                                    }
                                }
                            }
                        } else {
                            Divider()

                            VStack(alignment: .leading, spacing: 16) {
                                nonRealtimeTextModelPicker
                                Divider()
                                ModelSummaryRow(
                                    title: "Recording Transcription",
                                    value: TranscribeModel.transcribe.rawValue,
                                    subtitle: "Fixed order: \(TranscribeModel.nonRealtimeFallbackDescription)"
                                )
                                Divider()
                                ModelSummaryRow(
                                    title: "Backup Speech",
                                    value: TTSModel.realtime21Mini.rawValue,
                                    subtitle: "Fixed order: \(TTSModel.fallbackDescription). Only for text that Realtime didn’t turn into audio"
                                )
                            }
                        }

                        if settings.appRoute.isRealtime {
                            Divider()

                            if settings.appRoute == .realtimeTranslate {
                                ModelSummaryRow(
                                    title: "Model",
                                    value: SupportedModel.realtimeTranslate.rawValue,
                                    subtitle: "Interpreter only"
                                )

                                ModelSummaryRow(
                                    title: "Input Transcription",
                                    value: "gpt-realtime-whisper",
                                    subtitle: "Built-in Realtime Translation events"
                                )
                            } else {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("Model")
                                        .foregroundStyle(.secondary)

                                    Picker("", selection: $settings.qualityMode) {
                                        ForEach(QualityMode.allCases) { mode in
                                            Text(mode.rawValue).tag(mode)
                                        }
                                    }
                                    .pickerStyle(.menu)

                                    Text(settings.qualityMode.description)
                                        .foregroundStyle(.secondary)
                                }

                                Divider()

                                ModelSummaryRow(
                                    title: "Input Transcription",
                                    value: TranscribeModel.realtimeInput.rawValue,
                                    subtitle: "Transcribed within the regular Realtime session"
                                )
                            }
                        }
                    }
                }

                // 语言设置组
                SettingsGroup(title: "Languages") {
                    VStack(alignment: .leading, spacing: 16) {
                        // 我的语言
                        VStack(alignment: .leading, spacing: 8) {
                            Text("My Language")
                                .foregroundStyle(.secondary)
                            LanguagePicker(selection: $settings.sourceLanguage)
                        }

                        // 交换按钮
                        Button {
                            let temp = settings.sourceLanguage
                            settings.sourceLanguage = settings.targetLanguage
                            settings.targetLanguage = temp
                        } label: {
                            Image(systemName: "arrow.up.arrow.down")
                                .frame(width: 28, height: 28)
                                .background(Color.accentColor.opacity(0.1))
                                .clipShape(Circle())
                        }
                        .buttonStyle(.plain)

                        // 对方语言
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Other Person’s Language")
                                .foregroundStyle(.secondary)
                            LanguagePicker(selection: $settings.targetLanguage)
                        }

                        if settings.appRoute == .realtimeTranslate {
                            Text("This route translates one way only. Whichever language you speak, the translation is always in “Other Person’s Language”. For two-way interpreting, which detects your language and translates into the other one, use the “Realtime” route.")
                                .font(.callout)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }

                // 语音设置组
                SettingsGroup(title: "Voice") {
                    VStack(alignment: .leading, spacing: 16) {
                        // 音色选择
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Voice Style")
                                .foregroundStyle(.secondary)

                            Picker("", selection: $settings.selectedVoice) {
                                ForEach(VoiceOption.allCases) { voice in
                                    Text(voice.localizedName).tag(voice)
                                }
                            }
                            .pickerStyle(.menu)
                            .disabled(settings.appRoute == .realtimeTranslate)

                            Text(settings.selectedVoice.description)
                                .foregroundStyle(.secondary)

                            Text("Realtime Translate adapts the voice as it goes, so a custom voice has no effect there. This setting works with Realtime and Non-Realtime.")
                                .font(.callout)
                                .foregroundStyle(.tertiary)
                        }

                        Divider()

                        // 语速
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("Speed")
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(String(format: "%.2fx", settings.speechSpeed))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }

                            Slider(
                                value: $settings.speechSpeed,
                                in: AppSettings.speechSpeedRange,
                                step: 0.01
                            )

                            HStack {
                                Text("Slower")
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(settings.speechSpeedDescription)
                                    .foregroundStyle(Color.brand)
                                Spacer()
                                Text("Faster")
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Divider()

                        // 自动播放
                        Toggle("Play Translations Automatically", isOn: $settings.autoPlayEnabled)
                            .disabled(settings.isLiveWebRTCAudio)
                            .help(settings.isLiveWebRTCAudio
                                  ? "In WebRTC mode the server plays AI audio directly, so it can’t be saved"
                                  : "Plays each translation aloud when it’s ready")
                    }
                }

                // 输入模式组
                SettingsGroup(title: "Input Mode") {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack(spacing: 16) {
                            InputModeCard(
                                icon: "waveform",
                                title: "Auto-Detect",
                                subtitle: "Click the microphone to turn it on or off",
                                isSelected: settings.vadAutoMode
                            ) {
                                withAnimation {
                                    settings.vadAutoMode = true
                                }
                            }

                            InputModeCard(
                                icon: "hand.tap.fill",
                                title: "Manual",
                                subtitle: "Click to start or stop",
                                isSelected: !settings.vadAutoMode
                            ) {
                                withAnimation {
                                    settings.vadAutoMode = false
                                }
                            }
                        }

                        // 模式说明
                        Text(settings.vadAutoMode
                            ? "Automatic: while the microphone is on, the server detects when you stop speaking and translates. Good for a flowing conversation."
                            : "Manual: click the microphone to start recording, and click again to stop and submit. Good for noisy places."
                        )
                        .font(.callout)
                        .foregroundStyle(.secondary)

                        // 灵敏度滑块已移除：vadSensitivity 从未被任何网络/音频层读取，
                        // 实际生效的服务端 VAD 阈值是下方「语音活动检测阈值」设置
                    }
                }

                // 回答长度组
                SettingsGroup(title: "Reply Length") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("50")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                            Spacer()
                            Text(settings.maxTokensDescription)
                                .foregroundStyle(Color.brand)
                                .monospacedDigit()
                            Spacer()
                            Text("500")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }

                        Slider(
                            value: Binding(
                                get: { Double(settings.maxTokens) },
                                set: { settings.maxTokens = Int($0) }
                            ),
                            in: 50...500,
                            step: 50
                        )
                    }
                }

                // 高级 API 参数组
                // Temperature 已移除：GA Realtime session schema（RealtimeSessionCreateRequestGA）
                // 与 response.create 均无 temperature 字段，发送会被服务器拒绝
                SettingsGroup(title: "Advanced API Options") {
                    VStack(alignment: .leading, spacing: 16) {
                        // 噪声抑制
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Noise Reduction")
                                .foregroundStyle(.secondary)

                            Picker("", selection: $settings.noiseReduction) {
                                ForEach(NoiseReduction.allCases) { mode in
                                    Text(mode.localizedName).tag(mode)
                                }
                            }
                            .pickerStyle(.menu)

                            Text(settings.noiseReductionDescription)
                                .foregroundStyle(.secondary)
                        }

                        Divider()

                        // 轮次检测
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Turn Detection")
                                .foregroundStyle(.secondary)

                            Picker("", selection: $settings.turnDetectionMode) {
                                ForEach(TurnDetectionMode.allCases) { mode in
                                    Text(mode.localizedName).tag(mode)
                                }
                            }
                            .pickerStyle(.menu)

                            Text(settings.turnDetectionMode.description)
                                .foregroundStyle(.secondary)
                        }

                        // server_vad 详细参数
                        if settings.turnDetectionMode == .serverVad {
                            Divider()

                            VStack(alignment: .leading, spacing: 12) {
                                // 检测阈值
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack {
                                        Text("Detection Threshold")
                                            .foregroundStyle(.secondary)
                                        Spacer()
                                        Text(String(format: "%.2f", settings.turnDetectionThreshold))
                                            .foregroundStyle(Color.brand)
                                            .monospacedDigit()
                                    }

                                    Slider(value: $settings.turnDetectionThreshold, in: 0...1, step: 0.1)

                                    HStack {
                                        Text("Low")
                                            .foregroundStyle(.secondary)
                                        Spacer()
                                        Text("High")
                                            .foregroundStyle(.secondary)
                                    }
                                }

                                // 前缀填充
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack {
                                        Text("Prefix Padding")
                                            .foregroundStyle(.secondary)
                                        Spacer()
                                        Text("\(settings.prefixPaddingMs) ms")
                                            .foregroundStyle(Color.brand)
                                            .monospacedDigit()
                                    }

                                    Slider(
                                        value: Binding(
                                            get: { Double(settings.prefixPaddingMs) },
                                            set: { settings.prefixPaddingMs = Int($0) }
                                        ),
                                        in: 0...1000,
                                        step: 50
                                    )

                                    HStack {
                                        Text("0 ms")
                                            .foregroundStyle(.secondary)
                                        Spacer()
                                        Text("1000 ms")
                                            .foregroundStyle(.secondary)
                                    }
                                }

                                // 静默时长
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack {
                                        Text("Silence Duration")
                                            .foregroundStyle(.secondary)
                                        Spacer()
                                        Text("\(settings.silenceDurationMs) ms")
                                            .foregroundStyle(Color.brand)
                                            .monospacedDigit()
                                    }

                                    Slider(
                                        value: Binding(
                                            get: { Double(settings.silenceDurationMs) },
                                            set: { settings.silenceDurationMs = Int($0) }
                                        ),
                                        in: 100...2000,
                                        step: 50
                                    )

                                    HStack {
                                        Text("100 ms")
                                            .foregroundStyle(.secondary)
                                        Spacer()
                                        Text("2000 ms")
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }

                // 存储管理组
                SettingsGroup(title: "Storage") {
                    VStack(alignment: .leading, spacing: 12) {
                        Button {
                            clearAudioCache()
                        } label: {
                            HStack {
                                Image(systemName: "speaker.wave.3")
                                    .foregroundStyle(.secondary)
                                Text("Clear Audio Cache")
                                Spacer()
                                Text(cacheSizeText)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)

                        Divider()

                        Button {
                            showClearConversationsConfirmation = true
                        } label: {
                            HStack {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                    .foregroundStyle(.secondary)
                                Text("Clear Translation History")
                                Spacer()
                                Text("\(conversations.count) records")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(conversations.isEmpty)

                        Button {
                            showClearPracticeSessionsConfirmation = true
                        } label: {
                            HStack {
                                Image(systemName: "bubble.left.and.bubble.right")
                                    .foregroundStyle(.secondary)
                                Text("Clear Practice History")
                                Spacer()
                                Text("\(practiceSessions.count) records")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(practiceSessions.isEmpty)
                    }
                }
                .alert("Clear Translation History?", isPresented: $showClearConversationsConfirmation) {
                    Button("Cancel", role: .cancel) {}
                    Button("Clear All", role: .destructive) {
                        clearAllConversations()
                    }
                } message: {
                    Text("This deletes all translation records and their audio. A session in progress is kept. You can’t undo this.")
                }
                .alert("Clear Practice History?", isPresented: $showClearPracticeSessionsConfirmation) {
                    Button("Cancel", role: .cancel) {}
                    Button("Clear All", role: .destructive) {
                        clearAllPracticeSessions()
                    }
                } message: {
                    Text("This deletes all practice records and their audio. A session in progress is kept. You can’t undo this.")
                }

                // 高级功能组
                SettingsGroup(title: "Advanced") {
                    VStack(spacing: 12) {
                        NavigationLink(destination: PromptManagerView()) {
                            HStack {
                                Image(systemName: "text.bubble")
                                    .foregroundStyle(Color.accent)
                                Text("Prompt Manager")
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)

                        Divider()

                        NavigationLink(destination: DebugInfoView()) {
                            HStack {
                                Image(systemName: "ladybug")
                                    .foregroundStyle(.orange)
                                Text("Debug Info")
                                Spacer()
                                Text("\(Logger.shared.logs.count) log entries")
                                    .foregroundStyle(.secondary)
                                Image(systemName: "chevron.right")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }

                // 显示设置组
                SettingsGroup(title: "Display") {
                    VStack(alignment: .leading, spacing: 16) {
                        // 字体缩放
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("Message Text Size")
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(settings.messageFontScaleDescription)
                                    .foregroundStyle(Color.brand)
                            }

                            HStack(spacing: 12) {
                                Button {
                                    settings.decreaseFontScale()
                                } label: {
                                    Image(systemName: "minus")
                                        .frame(width: 28, height: 28)
                                        .background(Color.accentColor.opacity(0.1))
                                        .clipShape(Circle())
                                }
                                .buttonStyle(.plain)
                                .disabled(settings.messageFontScale <= 0.8)

                                Slider(
                                    value: $settings.messageFontScale,
                                    in: 0.8...1.5,
                                    step: 0.1
                                )
                                .frame(maxWidth: 200)

                                Button {
                                    settings.increaseFontScale()
                                } label: {
                                    Image(systemName: "plus")
                                        .frame(width: 28, height: 28)
                                        .background(Color.accentColor.opacity(0.1))
                                        .clipShape(Circle())
                                }
                                .buttonStyle(.plain)
                                .disabled(settings.messageFontScale >= 1.5)

                                Button("Reset") {
                                    settings.resetFontScale()
                                }
                                .buttonStyle(.plain)
                                .disabled(settings.messageFontScale == 1.0)
                            }
                        }

                        Text("Shortcuts: ⌘+ bigger, ⌘- smaller, ⌘0 reset")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }

                // 关于组
                SettingsGroup(title: "About") {
                    VStack(alignment: .leading, spacing: 12) {
                        #if DEBUG
                        HStack {
                            Text("Development Mode")
                            Spacer()
                            Text(APIConfig.isDevelopmentMode ? "Enabled" : "Not enabled")
                                .foregroundStyle(.secondary)
                        }
                        #endif

                        HStack {
                            Text("Version")
                            Spacer()
                            Text(deviceInfo?.appVersion ?? AppConfig.version)
                                .foregroundStyle(.secondary)
                        }

                        if let deviceInfo = deviceInfo {
                            HStack {
                                Text("Device")
                                Spacer()
                                Text("\(deviceInfo.deviceModel) macOS \(deviceInfo.systemVersion)")
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Link(destination: URL(string: "https://github.com/Renato-GH/r-live-interpreter")!) {
                            HStack {
                                Text("GitHub")
                                Spacer()
                                Image(systemName: "arrow.up.right.square")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }

                // 底部留白
                Spacer(minLength: 40)
            }
            .padding(.horizontal, 40)
            .padding(.vertical, 24)
        }
        .background(Color(NSColor.controlBackgroundColor))
        .navigationTitle("")
        .onAppear {
            providerAPIKeyStatus = APIConfig.hasAPIKey(for: selectedProvider) ? String(localized: "Saved") : String(localized: "Not saved")
            Task {
                await updateCacheSize()
            }
        }
    }
    }

    // MARK: - Helper Properties
    private var providerAPIKeyFooterText: String {
        let status = providerAPIKeyStatus ?? (APIConfig.hasAPIKey(for: selectedProvider) ? String(localized: "Saved") : String(localized: "Not saved"))
        if selectedProvider.supportsRealtimeVoice {
            return String(localized: "Status: \(status). OpenAI handles live speech, transcription and reading aloud.")
        }
        return String(localized: "Status: \(status). \(selectedProvider.localizedName) is only used for Non-Realtime text. It can’t be used for live speech in this app.")
    }

    private var nonRealtimeTextModelPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Non-Realtime Text Model")
                .foregroundStyle(.secondary)

            Picker("", selection: $settings.textFallbackProvider) {
                ForEach(AIProvider.allCases) { provider in
                    Text(settings.textFallbackModel(for: provider).rawValue).tag(provider)
                }
            }
            .pickerStyle(.menu)

            Text("Order: \(settings.textFallbackDescription). Your choice goes first and the others are backups. Only used for text after a recording is submitted.")
                .foregroundStyle(.secondary)

            Divider()

            Text("Reasoning Effort")
                .foregroundStyle(.secondary)

            ForEach(AIProvider.allCases) { provider in
                LabeledContent(settings.textFallbackModel(for: provider).rawValue) {
                    Picker("", selection: settings.textReasoningLevelBinding(for: provider)) {
                        ForEach(provider.textReasoningLevels) { level in
                            Text(level.localizedName).tag(level)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                }
            }

            Text("Each provider has its own levels. gpt-6-luna and deepseek-flash can skip reasoning, and the lowest level for mercury-3 is instant. Higher levels are slower and set aside extra reasoning tokens on top of the reply length.")
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Actions
    private func saveProviderAPIKey() {
        let trimmedKey = providerAPIKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            providerAPIKeyStatus = String(localized: "The key can’t be empty. To remove it, use the delete button")
            return
        }
        do {
            try APIConfig.saveAPIKey(trimmedKey, for: selectedProvider)
            providerAPIKeyStatus = String(localized: "Saved")
            providerAPIKeyInput = ""
            if selectedProvider == .openAI {
                NotificationCenter.default.post(name: .apiKeyDidChange, object: nil)
            }
        } catch {
            providerAPIKeyStatus = error.localizedDescription
        }
    }

    private func deleteProviderAPIKey() {
        do {
            try APIConfig.deleteAPIKey(for: selectedProvider)
            providerAPIKeyStatus = String(localized: "Deleted")
            // 删除也要通知，进行中 / 挂起中的翻译会话据此结束且不重连
            if selectedProvider == .openAI {
                NotificationCenter.default.post(name: .apiKeyDidChange, object: nil)
            }
        } catch {
            providerAPIKeyStatus = error.localizedDescription
        }
    }

    private func clearAudioCache() {
        Task {
            await AudioAssetStore.shared.clearAll()
            await updateCacheSize()
        }
    }

    /// 进行中的会话保留（VM 仍持有），被删记录的音频一并删除
    private func clearAllConversations() {
        Task {
            await RecordCleaner.clearConversations(conversations, practiceSessions: practiceSessions, in: modelContext)
            await updateCacheSize()
        }
    }

    private func clearAllPracticeSessions() {
        Task {
            await RecordCleaner.clearPracticeSessions(practiceSessions, conversations: conversations, in: modelContext)
            await updateCacheSize()
        }
    }

    private func updateCacheSize() async {
        let size = await AudioAssetStore.shared.currentTotalSize()
        await MainActor.run {
            cacheSizeText = CacheSizeFormat.text(byteCount: size)
        }
    }
}

// MARK: - Settings Group Container
struct SettingsGroup<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.title3)
                .fontWeight(.semibold)

            VStack(alignment: .leading, spacing: 0) {
                content
            }
            .padding(16)
            .background(Color(NSColor.controlBackgroundColor).opacity(0.5))
            .background(Color(NSColor.windowBackgroundColor))
            .cornerRadius(10)
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.gray.opacity(0.2), lineWidth: 1)
            )
        }
    }
}

// MARK: - Provider Status Row
struct ProviderStatusRow: View {
    let provider: AIProvider
    let isSelected: Bool
    let hasAPIKey: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: providerIcon)
                    .font(.title3)
                    .foregroundStyle(provider.supportsRealtimeVoice ? Color.accent : Color.secondary)
                    .frame(width: 28)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(provider.localizedName)
                            .fontWeight(isSelected ? .semibold : .regular)

                        if !provider.supportsRealtimeVoice {
                            Text("Non-Realtime")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Text(provider.usageDescription)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Image(systemName: hasAPIKey ? "key.fill" : "key")
                    .foregroundStyle(hasAPIKey ? Color.success : Color.secondary)

                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.accent)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, 8)
    }

    private var providerIcon: String {
        switch provider {
        case .openAI: return "waveform.circle"
        case .deepSeek: return "bolt.circle"
        case .inception: return "text.bubble"
        }
    }
}

// MARK: - Language Picker
struct LanguagePicker: View {
    @Binding var selection: Language

    var body: some View {
        Picker("", selection: $selection) {
            ForEach(Language.allCases) { language in
                Text(language.flag + " " + language.localizedName)
                    .tag(language)
            }
        }
        .labelsHidden()
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Model Card
struct ModelSummaryRow: View {
    let title: LocalizedStringKey
    let value: String
    let subtitle: LocalizedStringKey

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "cpu")
                .foregroundStyle(Color.accent)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .fontWeight(.semibold)
                Text(value)
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .foregroundStyle(.secondary)
            }

            Spacer()
        }
        .padding(.vertical, 6)
    }
}

struct ModelCard: View {
    let title: String
    let subtitle: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .fontWeight(isSelected ? .semibold : .regular)

                    Text(subtitle)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.accent)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, 8)
    }
}

// MARK: - Input Mode Card
struct InputModeCard: View {
    let icon: String
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 24))
                    .frame(width: 48, height: 48)
                    .background(isSelected ? Color.accentColor : Color.accentColor.opacity(0.1))
                    .foregroundStyle(isSelected ? .white : Color.accent)
                    .clipShape(RoundedRectangle(cornerRadius: 8))

                VStack(spacing: 2) {
                    Text(title)
                        .fontWeight(isSelected ? .semibold : .regular)

                    Text(subtitle)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(12)
            .background(isSelected ? Color.accentColor.opacity(0.1) : Color.clear)
            .cornerRadius(8)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Feature Row
struct FeatureRow: View {
    let icon: String
    let text: String
    let available: Bool
    
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 14))
                .foregroundStyle(available ? Color.success : Color.secondary.opacity(0.5))
            Text(text)
                .font(.statusLabel2)
                .foregroundStyle(available ? .primary : .secondary)
        }
    }
}

// MARK: - Connection Card
struct ConnectionCard: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .fontWeight(isSelected ? .semibold : .regular)

                    Text(subtitle)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.accent)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, 8)
    }
}

// MARK: - Preview
#Preview {
    SettingsView()
        .environmentObject(AppSettings())
}
