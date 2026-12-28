import SwiftUI
import SwiftData
import AVFoundation
import AppCore

@main
struct RealtimeInterpreterApp: App {
    // MARK: - SwiftData Container
    let modelContainer: ModelContainer
    private let storeRecoveryMessage: String?
    @State private var showStoreRecoveryAlert: Bool
    @StateObject private var appSettings = AppSettings()

    init() {
        // 版本化 schema + 迁移计划；打不开旧库时备份后重建并提示，不再 fatalError
        let containerResult = AppModelContainer.make()
        modelContainer = containerResult.container
        storeRecoveryMessage = containerResult.recoveryMessage
        _showStoreRecoveryAlert = State(initialValue: containerResult.recoveryMessage != nil)
        // 让导出日志的调试摘要带上设备信息
        Logger.shared.configure(deviceInfoProvider: DeviceInfoIOS())
    }

    // MARK: - Body
    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(appSettings)
                .environment(\.locale, .interface)
                .alert("History Was Recreated", isPresented: $showStoreRecoveryAlert) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(storeRecoveryMessage ?? "")
                }
        }
        .modelContainer(modelContainer)
    }
}

// MARK: - Preview
#Preview {
    ContentView()
}
