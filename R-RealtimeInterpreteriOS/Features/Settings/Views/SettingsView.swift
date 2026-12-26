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
                            providerAPIKeyStatus = providersWithAPIKey.contains(provider) ? "已保存" : "未保存"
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

                    Button("保存 \(selectedProvider.localizedName) API Key") {
                        saveProviderAPIKey()
                    }

                    Button("删除 \(selectedProvider.localizedName) API Key", role: .destructive) {
                        deleteProviderAPIKey()
                    }
                } header: {
                    Text("服务商")
                } footer: {
                    Text(providerAPIKeyFooterText)
                }

                Section {
                    Picker(
                        "默认线路",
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
                        Text("当前默认")
                        Spacer()
                        Text(settings.appRoute.localizedName)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("线路")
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
                    Text("Realtime 对话模型")
                } footer: {
                    Text("普通 Realtime 可选 gpt-realtime-2.1-mini（默认）/ gpt-realtime-2.1（高质量）；Realtime Translate 固定使用 gpt-realtime-translate。")
                }

                Section {
                    Picker(
                        "文本模型",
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
                        Text("备用策略")
                        Spacer()
                        Text(settings.textFallbackDescription)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                    }
                } header: {
                    Text("非实时文本模型")
                } footer: {
                    Text("只用于录音提交后的文本推理，不参与 OpenAI Realtime 实时语音主链路。选中的排第一，其余按顺序备用。")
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
                    Text("推理强度")
                } footer: {
                    Text("各家档位不通用。gpt-6-luna 和 deepseek-flash 可以不思考，mercury-3 最低是 instant。档位越高越慢，回答长度之外会多预留推理 token。")
                }

                Section {
                    HStack(alignment: .top) {
                        Text("录音转写")
                        Spacer()
                        Text(TranscribeModel.nonRealtimeFallbackDescription)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                    }

                    HStack(alignment: .top) {
                        Text("补充朗读")
                        Spacer()
                        Text(TTSModel.fallbackDescription)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                    }
                } header: {
                    Text("非实时转写与朗读")
                } footer: {
                    Text("固定按顺序使用，前一个失败自动换下一个。朗读只用于 Realtime 未生成音频的文本，不会对已有音频再次合成。")
                }

                // 自动播放
                Section {
                    Toggle(
                        "自动播放译文",
                        isOn: Binding(
                            get: { settings.autoPlayEnabled },
                            set: { settings.autoPlayEnabled = $0 }
                        )
                    )
                    .disabled(settings.isLiveWebRTCAudio)
                } header: {
                    Text("语音设置")
                } footer: {
                    Text(settings.isLiveWebRTCAudio
                         ? "WebRTC 模式下 AI 音频由服务器直接播放，无法缓存，此设置仅对 WebSocket 模式生效"
                         : "开启后自动播放译文语音")
                }

                // 语言选择
                Section {
                    Picker(
                        "我的语言",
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
                        "对方语言",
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
                    Text("翻译语言")
                } footer: {
                    Text(settings.appRoute == .realtimeTranslate
                         ? "此线路为单向翻译：无论你说哪种语言，译文都固定输出为「对方语言」。如需双向口译（识别你的语言并翻成另一方），请改用「普通 Realtime」线路。"
                         : "选择你说话的语言和想要翻译成的语言")
                }

                // 语音设置
                Section {
                    Picker("音色", selection: Binding(
                        get: { settings.selectedVoice },
                        set: { settings.selectedVoice = $0 }
                    )) {
                        ForEach(VoiceOption.allCases) { voice in
                            HStack {
                                Text(voice.localizedName)
                                if voice.isDefault {
                                    Text("推荐")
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
                    Text("语音音色")
                } footer: {
                    Text("Realtime Translate 线路使用动态语音适配，自定义音色不生效。此设置对 Realtime 和 Non-Realtime 线路有效。")
                }

                // 语音播放速度
                Section {
                    VStack(alignment: .leading, spacing: AppSpacing.sm) {
                        HStack {
                            Text("语速")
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
                            in: 0.25...3.00,
                            step: 0.01
                        )

                        HStack {
                            Text("慢")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(settings.speechSpeedDescription)
                                .font(.callout)
                                .foregroundColor(.brand)
                            Spacer()
                            Text("快")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("语音速度")
                } footer: {
                    Text("调节 AI 语音的播放速度，范围 0.25x - 3.00x，下次连接时生效")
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
                    Text("语音输入模式")
                } footer: {
                    Text(settings.vadAutoMode ? "自动模式：AI自动检测语音开始和结束" : "手动模式：按住麦克风说话，松开发送")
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
                    Text("回答长度")
                } footer: {
                    Text("调节 AI 回答的详细程度，数值越大回答越长")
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
                        Text("功能对比")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(.top, 8)

                        VStack(alignment: .leading, spacing: 6) {
                            FeatureComparisonRow(
                                feature: "低延迟实时翻译",
                                webRTC: true,
                                webSocket: true
                            )
                            FeatureComparisonRow(
                                feature: "AI 消息朗读",
                                webRTC: false,
                                webSocket: true
                            )
                            FeatureComparisonRow(
                                feature: "历史音频回放",
                                webRTC: false,
                                webSocket: true
                            )
                            FeatureComparisonRow(
                                feature: "影子跟读重播",
                                webRTC: false,
                                webSocket: true
                            )
                        }

                        Text(settings.connectionMode == .webRTC
                             ? "推荐：实时翻译、会议同传"
                             : "推荐：口语练习、听力训练、需要回放的场景"
                        )
                        .font(.statusLabel2)
                        .foregroundStyle(Color.brand)
                        .padding(.top, 4)
                    }
                } header: {
                    Text("连接模式")
                } footer: {
                    Text("WebRTC 延迟更低，WebSocket 功能完整。当前使用：\(settings.connectionModeDescription)")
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
                            Text("噪声抑制")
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
                            Text("轮次检测")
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
                                Text("检测阈值")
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
                                Text("低")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text("高")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        // 前缀填充
                        VStack(alignment: .leading, spacing: AppSpacing.sm) {
                            HStack {
                                Text("前缀填充")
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
                                Text("静默时长")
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
                    Text("高级 API 参数")
                } footer: {
                    Text("这些参数对应 OpenAI Realtime API 设置。噪声抑制和轮次检测影响语音识别行为。")
                }

                // 存储管理
                Section {
                    Button(action: { clearAudioCache() }) {
                        HStack {
                            Image(systemName: "speaker.wave.3")
                                .foregroundStyle(.secondary)
                            Text("清理音频缓存")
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
                            Text("清空翻译记录")
                            Spacer()
                            Text("\(conversations.count) 条")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .disabled(conversations.isEmpty)

                    Button(action: { showClearPracticeSessionsConfirmation = true }) {
                        HStack {
                            Image(systemName: "bubble.left.and.bubble.right")
                                .foregroundStyle(.secondary)
                            Text("清空练习记录")
                            Spacer()
                            Text("\(practiceSessions.count) 条")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .disabled(practiceSessions.isEmpty)
                } header: {
                    Text("存储管理")
                } footer: {
                    Text("音频缓存最多 200 MB，优先删除最久没用的，你也可以手动清理")
                }
                .alert("确认清空翻译记录", isPresented: $showClearConversationsConfirmation) {
                    Button("取消", role: .cancel) {}
                    Button("清空", role: .destructive) {
                        clearAllConversations()
                    }
                } message: {
                    Text("此操作不可撤销，将删除所有翻译对话记录及其音频；进行中的会话会保留。")
                }
                .alert("确认清空练习记录", isPresented: $showClearPracticeSessionsConfirmation) {
                    Button("取消", role: .cancel) {}
                    Button("清空", role: .destructive) {
                        clearAllPracticeSessions()
                    }
                } message: {
                    Text("此操作不可撤销，将删除所有练习记录及其音频；进行中的会话会保留。")
                }

                // Prompt 管理器
                Section {
                    NavigationLink(destination: PromptManagerView()) {
                        HStack {
                            Image(systemName: "text.bubble")
                                .foregroundStyle(Color.accentColor)
                            Text("Prompt 管理器")
                            Spacer()
                            Text("自定义 AI 提示词")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("高级")
                } footer: {
                    Text("自定义翻译和陪练员模式的系统提示词，优化 AI 表现")
                }

                // 调试
                Section {
                    NavigationLink(destination: DebugInfoView()) {
                        HStack {
                            Image(systemName: "ladybug")
                                .foregroundStyle(.orange)
                            Text("调试信息")
                            Spacer()
                            Text("\(Logger.shared.logs.count) 条日志")
                                .foregroundStyle(.secondary)
                                .font(.callout)
                        }
                    }
                } header: {
                    Text("调试")
                } footer: {
                    Text("查看实时状态、导出日志，便于问题诊断")
                }
                
                // 关于
                Section {
                    #if DEBUG
                    HStack {
                        Text("开发模式")
                        Spacer()
                        Text(APIConfig.isDevelopmentMode ? "已启用" : "未启用")
                            .foregroundStyle(.secondary)
                    }
                    #endif

                    HStack {
                        Text("版本")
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
                    Text("关于")
                } footer: {
                    Text(devModeFooterText)
                }
            }
            .navigationTitle("设置")
            .onAppear {
                refreshAPIKeyCache()
                providerAPIKeyStatus = providersWithAPIKey.contains(selectedProvider) ? "已保存" : "未保存"
                Task {
                    await updateCacheSize()
                }
            }
        }
    }

    private var providerAPIKeyFooterText: String {
        let status = providerAPIKeyStatus ?? (providersWithAPIKey.contains(selectedProvider) ? "已保存" : "未保存")
        if selectedProvider.supportsRealtimeVoice {
            return "状态：\(status)。OpenAI 用于实时语音、STT 和 TTS 主链路。"
        }
        return "状态：\(status)。\(selectedProvider.localizedName) 当前只作为非实时文本推理备用，不支持本 App 的实时语音主链路。"
    }

    private var devModeFooterText: String {
        #if DEBUG
        if APIConfig.isDevelopmentMode {
            return "开发模式已启用：不会产生真实的 API 调用和费用。在 Xcode Scheme 中添加环境变量 DEV_MODE=1 可启用。"
        }
        return "调试模式下可启用开发模式以节省 API 费用。"
        #else
        return ""
        #endif
    }

    private func saveProviderAPIKey() {
        let trimmedKey = providerAPIKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            providerAPIKeyStatus = "Key 不能为空；如需清除请用删除按钮"
            return
        }
        do {
            try APIConfig.saveAPIKey(trimmedKey, for: selectedProvider)
            providerAPIKeyStatus = "已保存"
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
            providerAPIKeyStatus = "已删除"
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
    @State private var cacheSizeText = "计算中..."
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
                            Text("非实时")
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
    let feature: String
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
            case .automatic: return "自动检测"
            case .manual: return "按住说话"
            }
        }

        var description: String {
            switch self {
            case .automatic: return "AI自动识别语音"
            case .manual: return "对讲机模式"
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
