import SwiftUI
import SwiftData
import AppCore

// MARK: - Content View
/// 应用主视图 - iOS 使用 TabView + NavigationStack
struct ContentView: View {
    @State private var selectedTab: MainTab = .interpreter
    @EnvironmentObject private var settings: AppSettings

    enum MainTab: CaseIterable, Identifiable {
        case interpreter
        case practice
        case settings

        var id: Self { self }

        var title: LocalizedStringKey {
            switch self {
            case .interpreter: return "Interpreter"
            case .practice: return "Practice"
            case .settings: return "Settings"
            }
        }

        var icon: String {
            switch self {
            case .interpreter: return "arrow.triangle.2.circlepath"
            case .practice: return "bubble.left.and.bubble.right"
            case .settings: return "gearshape"
            }
        }
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            NavigationStack {
                InterpreterView()
            }
            .tabItem {
                Label(MainTab.interpreter.title, systemImage: MainTab.interpreter.icon)
            }
            .tag(MainTab.interpreter)

            NavigationStack {
                PracticeView()
            }
            .tabItem {
                Label(MainTab.practice.title, systemImage: MainTab.practice.icon)
            }
            .tag(MainTab.practice)

            SettingsView()
                .tabItem {
                    Label(MainTab.settings.title, systemImage: MainTab.settings.icon)
                }
                .tag(MainTab.settings)
        }
        .tint(.brand)
        .onReceive(NotificationCenter.default.publisher(for: .appNavigateToSettings)) { _ in
            selectedTab = .settings
        }
        .textSelection(.enabled)
    }
}

// MARK: - Preview
#Preview {
    ContentView()
        .environmentObject(AppSettings())
}
