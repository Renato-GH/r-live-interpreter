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
    @State private var cacheSizeText = "计算中..."
    @State private var showClearConversationsConfirmation = false
    @State private var showClearPracticeSessionsConfirmation = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    // API Key 设置组
                SettingsGroup(title: "服务商") {
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(AIProvider.allCases) { provider in
                            ProviderStatusRow(
                                provider: provider,
                                isSelected: selectedProvider == provider,
                                hasAPIKey: APIConfig.hasAPIKey(for: provider)
                            ) {
                                selectedProvider = provider
                                providerAPIKeyInput = ""
                                providerAPIKeyStatus = APIConfig.hasAPIKey(for: provider) ? "已保存" : "未保存"
                            }
                        }

                        Divider()

                        VStack(alignment: .leading, spacing: 8) {
                            Text("\(selectedProvider.localizedName) API Key")
                                .foregroundStyle(.secondary)

                            SecureField("\(selectedProvider.localizedName) API Key", text: $providerAPIKeyInput)
                                .textContentType(.password)

                            HStack(spacing: 12) {
                                Button("保存 API Key") {
                                    saveProviderAPIKey()
                                }
                                .buttonStyle(.borderedProminent)

                                Button("删除", role: .destructive) {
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
                SettingsGroup(title: "线路与模型") {
                    VStack(alignment: .leading, spacing: 16) {
                        VStack(spacing: 8) {
                            ConnectionCard(
                                title: "Realtime",
                                subtitle: "普通语音会话",
                                isSelected: settings.appRoute == .realtime
                            ) {
                                withAnimation {
                                    settings.appRoute = .realtime
                                }
                            }

                            ConnectionCard(
                                title: "Realtime Translate",
                                subtitle: "翻译官专线",
                                isSelected: settings.appRoute == .realtimeTranslate
                            ) {
                                withAnimation {
                                    settings.appRoute = .realtimeTranslate
                                }
                            }

                            ConnectionCard(
                                title: "Non-Realtime",
                                subtitle: "录音提交后转写、文本推理、再朗读",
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
                                Text("连接")
                                    .foregroundStyle(.secondary)

                                VStack(spacing: 8) {
                                    ConnectionCard(
                                        title: "WebRTC",
                                        subtitle: "低延迟；Translate 音频由远端轨道直接播放",
                                        isSelected: settings.connectionMode == .webRTC
                                    ) {
                                        withAnimation {
                                            settings.connectionMode = .webRTC
                                        }
                                    }

                                    ConnectionCard(
                                        title: "WebSocket",
                                        subtitle: "可捕获输出音频，适合需要回放的测试",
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
                                    title: "录音转写",
                                    value: TranscribeModel.transcribe.rawValue,
                                    subtitle: "固定顺序：\(TranscribeModel.nonRealtimeFallbackDescription)"
                                )
                                Divider()
                                ModelSummaryRow(
                                    title: "补充朗读",
                                    value: TTSModel.realtime21Mini.rawValue,
                                    subtitle: "固定顺序：\(TTSModel.fallbackDescription)。只用于 Realtime 未生成音频的文本"
                                )
                            }
                        }

                        if settings.appRoute.isRealtime {
                            Divider()

                            if settings.appRoute == .realtimeTranslate {
                                ModelSummaryRow(
                                    title: "模型",
                                    value: SupportedModel.realtimeTranslate.rawValue,
                                    subtitle: "翻译官专用"
                                )

                                ModelSummaryRow(
                                    title: "输入转写",
                                    value: "gpt-realtime-whisper",
                                    subtitle: "Realtime Translation 原生事件"
                                )
                            } else {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("模型")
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
                                    title: "输入转写",
                                    value: TranscribeModel.realtimeInput.rawValue,
                                    subtitle: "普通 Realtime 会话内转写"
                                )
                            }
                        }
                    }
                }

                // 语言设置组
                SettingsGroup(title: "语言") {
                    VStack(alignment: .leading, spacing: 16) {
                        // 我的语言
                        VStack(alignment: .leading, spacing: 8) {
                            Text("我的语言")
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
                            Text("对方语言")
                                .foregroundStyle(.secondary)
                            LanguagePicker(selection: $settings.targetLanguage)
                        }

                        if settings.appRoute == .realtimeTranslate {
                            Text("此线路为单向翻译：无论你说哪种语言，译文都固定输出为「对方语言」。如需双向口译（识别你的语言并翻成另一方），请改用「普通 Realtime」线路。")
                                .font(.callout)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }

                // 语音设置组
                SettingsGroup(title: "语音") {
                    VStack(alignment: .leading, spacing: 16) {
                        // 音色选择
                        VStack(alignment: .leading, spacing: 8) {
                            Text("音色")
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

                            Text("Realtime Translate 线路使用动态语音适配，自定义音色不生效。此设置对 Realtime 和 Non-Realtime 线路有效。")
                                .font(.callout)
                                .foregroundStyle(.tertiary)
                        }

                        Divider()

                        // 语速
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("语速")
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(String(format: "%.2fx", settings.speechSpeed))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }

                            Slider(
                                value: $settings.speechSpeed,
                                in: 0.25...3.00,
                                step: 0.01
                            )

                            HStack {
                                Text("慢")
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(settings.speechSpeedDescription)
                                    .foregroundStyle(Color.brand)
                                Spacer()
                                Text("快")
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Divider()

                        // 自动播放
                        Toggle("自动播放译文", isOn: $settings.autoPlayEnabled)
                            .disabled(settings.isLiveWebRTCAudio)
                            .help(settings.isLiveWebRTCAudio
                                  ? "WebRTC 模式下 AI 音频由服务器直接播放，无法缓存"
                                  : "开启后自动播放译文语音")
                    }
                }

                // 输入模式组
                SettingsGroup(title: "输入模式") {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack(spacing: 16) {
                            InputModeCard(
                                icon: "waveform",
                                title: "自动检测语音",
                                subtitle: "点击麦克风开关",
                                isSelected: settings.vadAutoMode
                            ) {
                                withAnimation {
                                    settings.vadAutoMode = true
                                }
                            }

                            InputModeCard(
                                icon: "hand.tap.fill",
                                title: "手动提交",
                                subtitle: "点击开始/停止",
                                isSelected: !settings.vadAutoMode
                            ) {
                                withAnimation {
                                    settings.vadAutoMode = false
                                }
                            }
                        }

                        // 模式说明
                        Text(settings.vadAutoMode
                            ? "自动模式：开启麦克风后，服务器自动检测语音结束并翻译。适合流畅对话。"
                            : "手动模式：点击麦克风开始录音，再次点击停止并提交。适合嘈杂环境。"
                        )
                        .font(.callout)
                        .foregroundStyle(.secondary)

                        // 灵敏度滑块已移除：vadSensitivity 从未被任何网络/音频层读取，
                        // 实际生效的服务端 VAD 阈值是下方「语音活动检测阈值」设置
                    }
                }

                // 回答长度组
                SettingsGroup(title: "回答长度") {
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
                SettingsGroup(title: "高级 API 参数") {
                    VStack(alignment: .leading, spacing: 16) {
                        // 噪声抑制
                        VStack(alignment: .leading, spacing: 8) {
                            Text("噪声抑制")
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
                            Text("轮次检测")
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
                                        Text("检测阈值")
                                            .foregroundStyle(.secondary)
                                        Spacer()
                                        Text(String(format: "%.2f", settings.turnDetectionThreshold))
                                            .foregroundStyle(Color.brand)
                                            .monospacedDigit()
                                    }

                                    Slider(value: $settings.turnDetectionThreshold, in: 0...1, step: 0.1)

                                    HStack {
                                        Text("低")
                                            .foregroundStyle(.secondary)
                                        Spacer()
                                        Text("高")
                                            .foregroundStyle(.secondary)
                                    }
                                }

                                // 前缀填充
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack {
                                        Text("前缀填充")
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
                                        Text("静默时长")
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
                SettingsGroup(title: "存储") {
                    VStack(alignment: .leading, spacing: 12) {
                        Button {
                            clearAudioCache()
                        } label: {
                            HStack {
                                Image(systemName: "speaker.wave.3")
                                    .foregroundStyle(.secondary)
                                Text("清理音频缓存")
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
                                Text("清空翻译记录")
                                Spacer()
                                Text("\(conversations.count) 条")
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
                                Text("清空练习记录")
                                Spacer()
                                Text("\(practiceSessions.count) 条")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(practiceSessions.isEmpty)
                    }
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

                // 高级功能组
                SettingsGroup(title: "高级") {
                    VStack(spacing: 12) {
                        NavigationLink(destination: PromptManagerView()) {
                            HStack {
                                Image(systemName: "text.bubble")
                                    .foregroundStyle(Color.accent)
                                Text("Prompt 管理器")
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
                                Text("调试信息")
                                Spacer()
                                Text("\(Logger.shared.logs.count) 条日志")
                                    .foregroundStyle(.secondary)
                                Image(systemName: "chevron.right")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }

                // 显示设置组
                SettingsGroup(title: "显示") {
                    VStack(alignment: .leading, spacing: 16) {
                        // 字体缩放
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("消息字体大小")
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

                                Button("重置") {
                                    settings.resetFontScale()
                                }
                                .buttonStyle(.plain)
                                .disabled(settings.messageFontScale == 1.0)
                            }
                        }

                        Text("快捷键：⌘+ 增大 ⌘- 减小 ⌘0 重置")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }

                // 关于组
                SettingsGroup(title: "关于") {
                    VStack(alignment: .leading, spacing: 12) {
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
                            Text(deviceInfo?.appVersion ?? AppConfig.version)
                                .foregroundStyle(.secondary)
                        }

                        if let deviceInfo = deviceInfo {
                            HStack {
                                Text("设备")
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
            providerAPIKeyStatus = APIConfig.hasAPIKey(for: selectedProvider) ? "已保存" : "未保存"
            Task {
                await updateCacheSize()
            }
        }
    }
    }

    // MARK: - Helper Properties
    private var providerAPIKeyFooterText: String {
        let status = providerAPIKeyStatus ?? (APIConfig.hasAPIKey(for: selectedProvider) ? "已保存" : "未保存")
        if selectedProvider.supportsRealtimeVoice {
            return "状态：\(status)。OpenAI 用于实时语音、STT 和 TTS 主链路。"
        }
        return "状态：\(status)。\(selectedProvider.localizedName) 只用于非实时文本推理，不支持本 App 的实时语音主链路。"
    }

    private var nonRealtimeTextModelPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("非实时文本模型")
                .foregroundStyle(.secondary)

            Picker("", selection: $settings.textFallbackProvider) {
                ForEach(AIProvider.allCases) { provider in
                    Text(settings.textFallbackModel(for: provider).rawValue).tag(provider)
                }
            }
            .pickerStyle(.menu)

            Text("顺序：\(settings.textFallbackDescription)。选中的排第一，其余按顺序备用；只用于录音提交后的文本推理。")
                .foregroundStyle(.secondary)

            Divider()

            Text("推理强度")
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

            Text("各家档位不通用。gpt-6-luna 和 deepseek-flash 可以不思考，mercury-3 最低是 instant。档位越高越慢，回答长度之外会多预留推理 token。")
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Actions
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
            providerAPIKeyStatus = "已删除"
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
    let title: String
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
    let title: String
    let value: String
    let subtitle: String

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
    let title: String
    let subtitle: String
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

// MARK: - Preview
#Preview {
    SettingsView()
        .environmentObject(AppSettings())
}
