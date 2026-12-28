import Foundation
import SwiftData

@MainActor
public final class RoleplayViewModel: ConversationPracticeViewModel {
    // MARK: - Scenario
    public let scenario: PracticeScenario

    // MARK: - Initialization
    public init(
        scenario: PracticeScenario,
        realtimeClient: OpenAIRealtimeClient? = nil,
        audioRecorder: any AudioRecording,
        audioPlayer: any AudioPlaying,
        modelContext: ModelContext,
        settings: AppSettings,
        existingSession: PracticeSession? = nil
    ) {
        self.scenario = scenario
        super.init(
            practiceType: .roleplay,
            scenario: scenario,
            sessionMode: .roleplay,
            logScope: "RoleplayViewModel",
            realtimeClient: realtimeClient,
            audioRecorder: audioRecorder,
            audioPlayer: audioPlayer,
            modelContext: modelContext,
            settings: settings,
            existingSession: existingSession
        )
    }

    public override var nonRealtimeSystemPrompt: String {
        roleplayInstructions(targetLanguage: settings.targetLanguage)
    }

    override func realtimeExtraInstructions(targetLanguage: Language) -> String? {
        roleplayInstructions(targetLanguage: targetLanguage)
    }

    // MARK: - Roleplay Instructions
    private func roleplayInstructions(targetLanguage: Language) -> String {
        let config = scenario.roleplayInstructions

        guard Locale.interfaceIsChinese else {
            return """
            You are helping the user practice speaking through roleplay.
            Scenario: \(scenario.promptName)
            \(config.role). Always stay in character, and do not step out of the scene to explain the rules.
            Goal of the conversation: \(config.goal).

            Language:
            - Speak only the target language, \(targetLanguage.localizedName) (\(targetLanguage.rawValue))
            - Keep sentences short, and prefer questions that move the conversation forward over long speeches

            Output rules:
            - Reply directly in plain text
            - **Never** include JSON or prefix labels such as USER/ASSISTANT
            """
        }

        return """
        你在进行口语练习（角色扮演 Roleplay）。
        场景：\(scenario.promptName)
        \(config.role)。你必须始终保持角色，不要跳出场景解释规则。
        对话目标：\(config.goal)。

        语言要求：
        - 你只用目标语言 \(targetLanguage.localizedName)(\(targetLanguage.rawValue)) 说话
        - 句子尽量简短，优先提问推进对话，不要长篇大论

        输出规则：
        - 直接给出单纯的文本回复
        - **绝对禁止**包含任何 JSON 或者 USER/ASSISTANT 等前缀标签
        """
    }
}
