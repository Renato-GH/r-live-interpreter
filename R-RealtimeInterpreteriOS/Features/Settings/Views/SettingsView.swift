import SwiftUI
import SwiftData
import AppCore

// MARK: - Settings View
/// 设置面板 - 质量模式、自动播放、语言选择
struct SettingsView: View {
    // MARK: - Environment
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var settings: AppSettings

    @State private var selectedProvider: AIProvider = .openAI
    @State private var providerAPIKeyInput: String = ""
    @State private var providerAPIKeyStatus: String?
    /// Keychain 读取结果缓存：body 每次重绘（如拖动滑杆）都直接读 Keychain 会卡主线程，
    /// 只在出现、保存、删除时刷新
    @State private var providersWithAPIKey: Set<AIProvider> = []

    var body: some View {
        NavigationView {
            Form {
                Section {
                    ForEach(AIProvider.allCases) { provider in
                        ProviderSelectionRow(
                            provider: provider,
                            isSelected: selectedProvider == provider,
                            hasAPIKey: providersWithAPIKey.contains(provider)
                        ) {
                            selectedProvider = provider
                            providerAPIKeyInput = ""
                            providerAPIKeyStatus = providersWithAPIKey.contains(provider) ? String(localized: "Saved") : String(localized: "Not saved")
                        }
                    }

                    #if os(iOS)
                    SecureField("\(selectedProvider.localizedName) API Key", text: $providerAPIKeyInput)
                        // 不标记为密码，避免系统提示把 Key 存进 iCloud 钥匙串 / 密码 App
                        .textContentType(.oneTimeCode)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    #else
                    SecureField("\(selectedProvider.localizedName) API Key", text: $providerAPIKeyInput)
                    #endif

                    Button("Save \(selectedProvider.localizedName) API Key") {
                        saveProviderAPIKey()
                    }

                    Button("Delete \(selectedProvider.localizedName) API Key", role: .destructive) {
                        deleteProviderAPIKey()
                    }
                } header: {
                    Text("Providers")
                } footer: {
                    Text(providerAPIKeyFooterText)
                }

                Section {
                    Picker(
                        "Default Route",
                        selection: Binding(
                            get: { settings.appRoute },
                            set: { settings.appRoute = $0 }
                        )
                    ) {
                        Text("Realtime").tag(AppRoute.realtime)
                        Text("Translate").tag(AppRoute.realtimeTranslate)
                        Text("Non-Realtime").tag(AppRoute.nonRealtime)
                    }
                    .pickerStyle(.segmented)

                    HStack {
                        Text("Current Default")
                        Spacer()
                        Text(settings.appRoute.localizedName)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Route")
                } footer: {
                    Text(settings.appRoute.description)
                }

                // Realtime 模型选择
                Section {
                    ForEach(QualityMode.allCases) { mode in
                        ModelSelectionRow(
                            mode: mode,
                            isSelected: settings.qualityMode == mode
                        ) {
                            withAnimation(.spring(response: 0.3)) {
                                settings.qualityMode = mode
                            }
                        }
                    }
                } header: {
                    Text("Realtime Conversation Model")
                } footer: {
                    Text("Realtime can use gpt-realtime-2.1-mini (default) or gpt-realtime-2.1 (high quality). Realtime Translate always uses gpt-realtime-translate.")
                }

                Section {
                    Picker(
                        "Text Model",
                        selection: Binding(
                            get: { settings.textFallbackProvider },
                            set: { settings.textFallbackProvider = $0 }
                        )
                    ) {
                        ForEach(AIProvider.allCases) { provider in
                            Text(settings.textFallbackModel(for: provider).rawValue).tag(provider)
                        }
                    }

                    HStack(alignment: .top) {
                        Text("Backup Order")
                        Spacer()
                        Text(settings.textFallbackDescription)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                    }
                } header: {
                    Text("Non-Realtime Text Model")
                } footer: {
                    Text("Only used for text after a recording is submitted, not for live OpenAI Realtime speech. Your choice goes first and the others are backups.")
                }

                Section {
                    ForEach(AIProvider.allCases) { provider in
                        Picker(
                            settings.textFallbackModel(for: provider).rawValue,
                            selection: settings.textReasoningLevelBinding(for: provider)
                        ) {
                            ForEach(provider.textReasoningLevels) { level in
                                Text(level.localizedName).tag(level)
                            }
                        }
                    }
                } header: {
                    Text("Reasoning Effort")
                } footer: {
                    Text("Each provider has its own levels. gpt-6-luna and deepseek-flash can skip reasoning, and the lowest level for mercury-3 is instant. Higher levels are slower and set aside extra reasoning tokens on top of the reply length.")
                }

                Section {
                    HStack(alignment: .top) {
                        Text("Recording Transcription")
                        Spacer()
                        Text(TranscribeModel.nonRealtimeFallbackDescription)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                    }

                    HStack(alignment: .top) {
                        Text("Backup Speech")
                        Spacer()
                        Text(TTSModel.fallbackDescription)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                    }
                } header: {
                    Text("Non-Realtime Transcription and Speech")
                } footer: {
                    Text("Used in a fixed order. If one fails, the next takes over. Speech is only created for text that Realtime didn’t turn into audio.")
                }

                // 自动播放
                Section {
                    Toggle(
                        "Play Translations Automatically",
                        isOn: Binding(
                            get: { settings.autoPlayEnabled },
                            set: { settings.autoPlayEnabled = $0 }
                        )
                    )
                    .disabled(settings.isLiveWebRTCAudio)
                } header: {
                    Text("Voice Settings")
                } footer: {
                    Text(settings.isLiveWebRTCAudio
                         ? "In WebRTC mode the server plays AI audio directly, so it can’t be saved. This setting only works in WebSocket mode"
                         : "Plays each translation aloud when it’s ready")
                }

                // 语言选择
                Section {
                    Picker(
                        "My Language",
                        selection: Binding(
                            get: { settings.sourceLanguage },
                            set: { settings.sourceLanguage = $0 }
                        )
                    ) {
                        ForEach(Language.allCases) { lang in
                            HStack {
                                Text(lang.flag)
                                Text(lang.localizedName)
                            }.tag(lang)
                        }
                    }

                    Picker(
                        "Other Person’s Language",
                        selection: Binding(
                            get: { settings.targetLanguage },
                            set: { settings.targetLanguage = $0 }
                        )
                    ) {
                        ForEach(Language.allCases) { lang in
                            HStack {
                                Text(lang.flag)
                                Text(lang.localizedName)
                            }.tag(lang)
                        }
                    }
                } header: {
                    Text("Languages")
                } footer: {
                    Text(settings.appRoute == .realtimeTranslate
                         ? "This route translates one way only. Whichever language you speak, the translation is always in “Other Person’s Language”. For two-way interpreting, which detects your language and translates into the other one, use the “Realtime” route."
                         : "Choose the language you speak and the one to translate into")
                }

                // 语音设置
                Section {
                    Picker("Voice Style", selection: Binding(
                        get: { settings.selectedVoice },
                        set: { settings.selectedVoice = $0 }
                    )) {
                        ForEach(VoiceOption.allCases) { voice in
                            HStack {
                                Text(voice.localizedName)
                                if voice.isDefault {
                                    Text("Recommended")
                                        .font(.callout)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .tag(voice)
                        }
                    }
                    .disabled(settings.appRoute == .realtimeTranslate)

                    Text(settings.selectedVoice.description)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("Voice")
                } footer: {
                    Text("Realtime Translate adapts the voice as it goes, so a custom voice has no effect there. This setting works with Realtime and Non-Realtime.")
                }

                // 语音播放速度
                Section {
                    VStack(alignment: .leading, spacing: AppSpacing.sm) {
                        HStack {
                            Text("Speed")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(String(format: "%.2fx", settings.speechSpeed))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }

                        Slider(
                            value: Binding(
                                get: { settings.speechSpeed },
                                set: { settings.speechSpeed = $0 }
                            ),
                            in: AppSettings.speechSpeedRange,
                            step: 0.01
                        )

                        HStack {
                            Text("Slower")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(settings.speechSpeedDescription)
                                .font(.callout)
                                .foregroundColor(.brand)
                            Spacer()
                            Text("Faster")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("Speech Speed")
                } footer: {
                    Text("Changes how fast the AI speaks, from 0.25x to 1.50x. Takes effect the next time you connect")
                }

                // VAD 模式选择
                Section {
                    VStack(alignment: .leading, spacing: AppSpacing.md) {
                        HStack(spacing: AppSpacing.md) {
                            VADModeRow(
                                mode: .automatic,
                                isSelected: settings.vadAutoMode
                            ) {
                                withAnimation(.spring(response: 0.3)) {
                                    settings.vadAutoMode = true
                                }
                            }

                            VADModeRow(
                                mode: .manual,
                                isSelected: !settings.vadAutoMode
                            ) {
                                withAnimation(.spring(response: 0.3)) {
                                    settings.vadAutoMode = false
                                }
                            }
                        }

                        // 灵敏度滑块已移除：vadSensitivity 从未被任何网络/音频层读取，
                        // 实际生效的服务端 VAD 阈值是下方「语音活动检测阈值」设置
                    }
                } header: {
                    Text("Voice Input Mode")
                } footer: {
                    Text(settings.vadAutoMode ? "Automatic: the AI detects when you start and stop speaking" : "Manual: hold the microphone to talk, and release it to send")
                }

                // 回答长度
                Section {
                    VStack(alignment: .leading, spacing: AppSpacing.sm) {
                        HStack {
                            Text("50")
                                .font(.callout)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(settings.maxTokensDescription)
                                .font(.callout)
                                .monospacedDigit()
                                .foregroundColor(.brand)
                            Spacer()
                            Text("500")
                                .font(.callout)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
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
                } header: {
                    Text("Reply Length")
                } footer: {
                    Text("Controls how detailed AI replies are. A higher number means longer replies")
                }

                // 连接模式
                Section {
                    ForEach(ConnectionMode.allCases, id: \.self) { mode in
                        ConnectionModeRow(
                            mode: mode,
                            isSelected: settings.connectionMode == mode
                        ) {
                            withAnimation(.spring(response: 0.3)) {
                                settings.connectionMode = mode
                            }
                        }
                    }

                    // 功能差异说明
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Feature Comparison")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(.top, 8)

                        VStack(alignment: .leading, spacing: 6) {
                            FeatureComparisonRow(
                                feature: "Live translation",
                                webRTC: true,
                                webSocket: true
                            )
                            FeatureComparisonRow(
                                feature: "Read aloud",
                                webRTC: false,
                                webSocket: true
                            )
                            FeatureComparisonRow(
                                feature: "Replay history",
                                webRTC: false,
                                webSocket: true
                            )
                            FeatureComparisonRow(
                                feature: "Replay shadowing",
                                webRTC: false,
                                webSocket: true
                            )
                        }

                        Text(settings.connectionMode == .webRTC
                             ? "Best for live translation and interpreting at meetings"
                             : "Best for speaking practice, listening practice and anything you want to replay"
                        )
                        .font(.statusLabel2)
                        .foregroundStyle(Color.brand)
                        .padding(.top, 4)
                    }
                } header: {
                    Text("Connection Mode")
                } footer: {
                    Text("WebRTC has a lower delay. WebSocket has every feature. Now using: \(settings.connectionModeDescription)")
                }

                // 高级 API 参数
                // Temperature 已移除：GA Realtime session schema（RealtimeSessionCreateRequestGA）
                // 与 response.create 均无 temperature 字段，发送会被服务器拒绝
                Section {
                    // 噪声抑制
                    Picker(
                        selection: Binding(
                            get: { settings.noiseReduction },
                            set: { settings.noiseReduction = $0 }
                        ),
                        label: HStack {
                            Text("Noise Reduction")
                        }
                    ) {
                        ForEach(NoiseReduction.allCases) { mode in
                            Text(mode.localizedName).tag(mode)
                        }
                    }

                    // 轮次检测模式
                    Picker(
                        selection: Binding(
                            get: { settings.turnDetectionMode },
                            set: { settings.turnDetectionMode = $0 }
                        ),
                        label: HStack {
                            Text("Turn Detection")
                        }
                    ) {
                        ForEach(TurnDetectionMode.allCases) { mode in
                            Text(mode.localizedName).tag(mode)
                        }
                    }

                    // server_vad 详细参数
                    if settings.turnDetectionMode == .serverVad {
                        // 检测阈值
                        VStack(alignment: .leading, spacing: AppSpacing.sm) {
                            HStack {
                                Text("Detection Threshold")
                                    .font(.body)
                                Spacer()
                                Text(String(format: "%.2f", settings.turnDetectionThreshold))
                                    .font(.callout)
                                    .monospacedDigit()
                                    .foregroundColor(.brand)
                            }

                            Slider(
                                value: Binding(
                                    get: { settings.turnDetectionThreshold },
                                    set: { settings.turnDetectionThreshold = $0 }
                                ),
                                in: 0...1,
                                step: 0.1
                            )

                            HStack {
                                Text("Low")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text("High")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        // 前缀填充
                        VStack(alignment: .leading, spacing: AppSpacing.sm) {
                            HStack {
                                Text("Prefix Padding")
                                    .font(.body)
                                Spacer()
                                Text("\(settings.prefixPaddingMs) ms")
                                    .font(.callout)
                                    .monospacedDigit()
                                    .foregroundColor(.brand)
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
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text("1000 ms")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        // 静默时长
                        VStack(alignment: .leading, spacing: AppSpacing.sm) {
                            HStack {
                                Text("Silence Duration")
                                    .font(.body)
                                Spacer()
                                Text("\(settings.silenceDurationMs) ms")
                                    .font(.callout)
                                    .monospacedDigit()
                                    .foregroundColor(.brand)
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
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text("2000 ms")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    Text("Advanced API Options")
                } footer: {
                    Text("These options match the OpenAI Realtime API settings. Noise reduction and turn detection affect how speech is recognized.")
                }

                // 存储管理
                Section {
                    Button(action: { clearAudioCache() }) {
                        HStack {
                            Image(systemName: "speaker.wave.3")
                                .foregroundStyle(.secondary)
                            Text("Clear Audio Cache")
                            Spacer()
                            Text(cacheSizeText)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Button(action: { showClearConversationsConfirmation = true }) {
                        HStack {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .foregroundStyle(.secondary)
                            Text("Clear Translation History")
                            Spacer()
                            Text("\(conversations.count) records")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .disabled(conversations.isEmpty)

                    Button(action: { showClearPracticeSessionsConfirmation = true }) {
                        HStack {
                            Image(systemName: "bubble.left.and.bubble.right")
                                .foregroundStyle(.secondary)
                            Text("Clear Practice History")
                            Spacer()
                            Text("\(practiceSessions.count) records")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .disabled(practiceSessions.isEmpty)
                } header: {
                    Text("Storage")
                } footer: {
                    Text("The audio cache holds up to 200 MB and removes the least recently used audio first. You can also clear it yourself")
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

                // Prompt 管理器
                Section {
                    NavigationLink(destination: PromptManagerView()) {
                        HStack {
                            Image(systemName: "text.bubble")
                                .foregroundStyle(Color.accentColor)
                            Text("Prompt Manager")
                            Spacer()
                            Text("Custom AI prompts")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("Advanced")
                } footer: {
                    Text("Customize the system prompts for the interpreter and practice modes")
                }

                // 调试
                Section {
                    NavigationLink(destination: DebugInfoView()) {
                        HStack {
                            Image(systemName: "ladybug")
                                .foregroundStyle(.orange)
                            Text("Debug Info")
                            Spacer()
                            Text("\(Logger.shared.logs.count) log entries")
                                .foregroundStyle(.secondary)
                                .font(.callout)
                        }
                    }
                } header: {
                    Text("Debug")
                } footer: {
                    Text("View live status and export logs to help find problems")
                }
                
                // 关于
                Section {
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
                        Text(AppConfig.version)
                            .foregroundStyle(.secondary)
                    }

                    Link(destination: URL(string: "https://github.com/Renato-GH/r-live-interpreter")!) {
                        HStack {
                            Text("GitHub")
                            Spacer()
                            Image(systemName: "arrow.up.right.square")
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("About")
                } footer: {
                    Text(devModeFooterText)
                }
            }
            .navigationTitle("Settings")
            .onAppear {
                refreshAPIKeyCache()
                providerAPIKeyStatus = providersWithAPIKey.contains(selectedProvider) ? String(localized: "Saved") : String(localized: "Not saved")
                Task {
                    await updateCacheSize()
                }
            }
        }
    }

    private var providerAPIKeyFooterText: String {
        let status = providerAPIKeyStatus ?? (providersWithAPIKey.contains(selectedProvider) ? String(localized: "Saved") : String(localized: "Not saved"))
        if selectedProvider.supportsRealtimeVoice {
            return String(localized: "Status: \(status). OpenAI handles live speech, transcription and reading aloud.")
        }
        return String(localized: "Status: \(status). \(selectedProvider.localizedName) is only used as a backup for Non-Realtime text. It can’t be used for live speech in this app.")
    }

    private var devModeFooterText: String {
        #if DEBUG
        if APIConfig.isDevelopmentMode {
            return String(localized: "Development mode is on, so there are no real API calls or charges. To turn it on, set the environment variable DEV_MODE=1 in the Xcode scheme.")
        }
        return String(localized: "In debug builds you can turn on development mode to avoid API charges.")
        #else
        return ""
        #endif
    }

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
            refreshAPIKeyCache()
            if selectedProvider == .openAI {
                NotificationCenter.default.post(name: .apiKeyDidChange, object: nil)
            }
        } catch {
            providerAPIKeyStatus = error.localizedDescription
        }
    }

    private func refreshAPIKeyCache() {
        providersWithAPIKey = Set(AIProvider.allCases.filter { APIConfig.hasAPIKey(for: $0) })
    }

    private func deleteProviderAPIKey() {
        do {
            try APIConfig.deleteAPIKey(for: selectedProvider)
            providerAPIKeyStatus = String(localized: "Deleted")
            refreshAPIKeyCache()
            // 删除也要通知，进行中 / 挂起中的翻译会话据此结束且不重连
            if selectedProvider == .openAI {
                NotificationCenter.default.post(name: .apiKeyDidChange, object: nil)
            }
        } catch {
            providerAPIKeyStatus = error.localizedDescription
        }
    }

    // MARK: - Cache Management
    @State private var cacheSizeText = String(localized: "Calculating…")
    @State private var showClearConversationsConfirmation = false
    @State private var showClearPracticeSessionsConfirmation = false
    @Query private var conversations: [Conversation]
    @Query private var practiceSessions: [PracticeSession]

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

// MARK: - Provider Selection Row
struct ProviderSelectionRow: View {
    let provider: AIProvider
    let isSelected: Bool
    let hasAPIKey: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: AppSpacing.md) {
                Image(systemName: providerIcon)
                    .font(.title3)
                    .foregroundStyle(provider.supportsRealtimeVoice ? Color.brand : Color.secondary)
                    .frame(width: 28)

                VStack(alignment: .leading, spacing: AppSpacing.xs) {
                    HStack(spacing: 6) {
                        Text(provider.localizedName)
                            .font(.body)
                            .foregroundStyle(.primary)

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
                        .foregroundColor(.brand)
                        .font(.title3)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var providerIcon: String {
        switch provider {
        case .openAI: return "waveform.circle"
        case .deepSeek: return "bolt.circle"
        case .inception: return "text.bubble"
        }
    }
}

// MARK: - Model Selection Row
/// 模型选择行组件
struct ModelSelectionRow: View {
    let mode: QualityMode
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: AppSpacing.md) {
                VStack(alignment: .leading, spacing: AppSpacing.xs) {
                    Text(mode.rawValue)
                        .font(.body)
                        .foregroundStyle(.primary)

                    Text(mode.description)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.brand)
                        .font(.title3)
                }
            }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Connection Mode Row
/// 连接模式选择行组件
struct ConnectionModeRow: View {
    let mode: ConnectionMode
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: AppSpacing.md) {
                VStack(alignment: .leading, spacing: AppSpacing.xs) {
                    Text(mode.localizedName)
                        .font(.body)
                        .foregroundStyle(.primary)

                    Text(mode.description)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.brand)
                        .font(.title3)
                }
            }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Feature Comparison Row
struct FeatureComparisonRow: View {
    let feature: LocalizedStringKey
    let webRTC: Bool
    let webSocket: Bool
    
    var body: some View {
        HStack(spacing: 16) {
            Text(feature)
                .font(.statusLabel2)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
            
            HStack(spacing: 4) {
                Image(systemName: webRTC ? "checkmark" : "xmark")
                    .font(.system(size: 14))
                    .foregroundStyle(webRTC ? Color.success : Color.secondary.opacity(0.5))
                Text("WebRTC")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
            }
            .frame(minWidth: 92, alignment: .leading)
            
            HStack(spacing: 4) {
                Image(systemName: webSocket ? "checkmark" : "xmark")
                    .font(.system(size: 14))
                    .foregroundStyle(webSocket ? Color.success : Color.secondary.opacity(0.5))
                Text("WebSocket")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
            }
            .frame(minWidth: 92, alignment: .leading)
        }
    }
}

// MARK: - VAD Mode Row
/// VAD 模式选择行组件
struct VADModeRow: View {
    enum Mode {
        case automatic
        case manual

        var icon: String {
            switch self {
            case .automatic: return "waveform"
            case .manual: return "mic.fill"
            }
        }

        var title: String {
            switch self {
            case .automatic: return String(localized: "Automatic")
            case .manual: return String(localized: "Hold to Talk")
            }
        }

        var description: String {
            switch self {
            case .automatic: return String(localized: "Hands-free")
            case .manual: return String(localized: "Walkie-talkie")
            }
        }
    }

    let mode: Mode
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: AppSpacing.sm) {
                Image(systemName: mode.icon)
                    .font(.system(size: 24))
                    .foregroundStyle(isSelected ? Color.white : Color.brand)
                    .frame(width: 48, height: 48)
                    .background(isSelected ? Color.brand : Color.brand.opacity(0.1))
                    .clipShape(RoundedRectangle(cornerRadius: 12))

                Text(mode.title)
                    .font(.buttonPrimary)
                    .foregroundStyle(isSelected ? .white : .primary)

                Text(mode.description)
                    .font(.callout)
                    .foregroundStyle(isSelected ? .white.opacity(0.8) : .secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(AppSpacing.md)
            .background(isSelected ? Color.brand : Color.messageBubbleAI)
            .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.card))
            .shadow(color: .black.opacity(isSelected ? 0.15 : 0.05), radius: isSelected ? 8 : 4, y: isSelected ? 4 : 2)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Preview
#Preview {
    SettingsView()
        .environmentObject(AppSettings())
}
