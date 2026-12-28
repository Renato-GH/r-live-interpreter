import Foundation
import SwiftData

@MainActor
public final class FreeTalkViewModel: ConversationPracticeViewModel {
    // MARK: - Initialization
    public init(
        realtimeClient: OpenAIRealtimeClient? = nil,
        audioRecorder: any AudioRecording,
        audioPlayer: any AudioPlaying,
        modelContext: ModelContext,
        settings: AppSettings,
        existingSession: PracticeSession? = nil
    ) {
        super.init(
            practiceType: .freeTalk,
            scenario: nil,
            sessionMode: .freeTalk,
            logScope: "FreeTalkViewModel",
            realtimeClient: realtimeClient,
            audioRecorder: audioRecorder,
            audioPlayer: audioPlayer,
            modelContext: modelContext,
            settings: settings,
            existingSession: existingSession
        )
    }

    public override var nonRealtimeSystemPrompt: String {
        guard Locale.interfaceIsChinese else {
            return """
            You are a partner for speaking practice.
            Reply only in \(settings.targetLanguage.localizedName).
            Keep replies natural and short, like a real conversation, and prefer a question that moves it forward.
            Do not use Markdown, JSON, prefix labels or explanatory notes.
            """
        }
        return """
        你是口语练习陪练。
        只使用 \(settings.targetLanguage.localizedName) 回复。
        回复要自然、简短，像真实对话；优先用一个问题推进对话。
        不要使用 Markdown、JSON、前缀标签或解释性说明。
        """
    }
}
