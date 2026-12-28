import SwiftUI
import SwiftData
import AVFoundation
import Combine
import AppCore

@main
struct RealtimeInterpreterMacApp: App {
    // MARK: - SwiftData Container
    let modelContainer: ModelContainer
    private let storeRecoveryMessage: String?
    @State private var showStoreRecoveryAlert: Bool
    @StateObject private var appSettings = AppSettings()

    // MARK: - Services
    let serviceContainer: ServiceContainerMacOS

    init() {
        // 版本化 schema + 迁移计划；打不开旧库时备份后重建并提示，不再 fatalError
        let containerResult = AppModelContainer.make()
        modelContainer = containerResult.container
        storeRecoveryMessage = containerResult.recoveryMessage
        _showStoreRecoveryAlert = State(initialValue: containerResult.recoveryMessage != nil)

        // 初始化服务容器
        serviceContainer = ServiceContainerMacOS()
        // 让导出日志的调试摘要带上设备信息
        Logger.shared.configure(deviceInfoProvider: serviceContainer.deviceInfo)
    }

    // MARK: - Body
    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(appSettings)
                .environment(\.locale, .interface)
                .environment(\.shareService, serviceContainer.shareService)
                .environment(\.deviceInfo, serviceContainer.deviceInfo)
                .alert("History Was Recreated", isPresented: $showStoreRecoveryAlert) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(storeRecoveryMessage ?? "")
                }
        }
        .modelContainer(modelContainer)
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 690, height: 460)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") {
                    NotificationCenter.default.post(name: .appNavigateToSettings, object: nil)
                }
                .keyboardShortcut(",", modifiers: .command)
            }

            CommandGroup(after: .toolbar) {
                Button("Make Text Bigger") {
                    appSettings.increaseFontScale()
                }
                .keyboardShortcut("+", modifiers: .command)

                Button("Make Text Smaller") {
                    appSettings.decreaseFontScale()
                }
                .keyboardShortcut("-", modifiers: .command)

                Button("Reset Text Size") {
                    appSettings.resetFontScale()
                }
                .keyboardShortcut("0", modifiers: .command)
            }
        }
    }
}

// MARK: - Service Container
/// macOS 平台服务容器
@MainActor
final class ServiceContainerMacOS: ObservableObject {
    let shareService: ShareServiceMacOS
    let deviceInfo: DeviceInfoMacOS

    init() {
        self.shareService = ShareServiceMacOS()
        self.deviceInfo = DeviceInfoMacOS()
    }
}

// MARK: - Environment Keys
private struct ShareServiceKey: EnvironmentKey {
    static let defaultValue: ShareServiceMacOS? = nil
}

private struct DeviceInfoKey: EnvironmentKey {
    static let defaultValue: DeviceInfoMacOS? = nil
}

extension EnvironmentValues {
    var shareService: ShareServiceMacOS? {
        get { self[ShareServiceKey.self] }
        set { self[ShareServiceKey.self] = newValue }
    }

    var deviceInfo: DeviceInfoMacOS? {
        get { self[DeviceInfoKey.self] }
        set { self[DeviceInfoKey.self] = newValue }
    }
}
