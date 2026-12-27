import SwiftUI
import AssistantModels
import AssistantPersistence

@main
struct WoowAssistantApp: App {
    @UIApplicationDelegateAdaptor(TaskNotificationAppDelegate.self) private var notificationDelegate

    init() {
        // Before any model or MCP request: the package never reads the bundle, so the App hands it the edition's
        // switch (C3). Off in the App Store app, as Play: plain HTTP only to this device.
        ModelTransportPolicy.allowsLocalNetworkHTTP = AppEditionFeatures.lanModelHTTP
        #if DEBUG && targetEnvironment(simulator) && WOOWTECHBOT
        if BotMobileCapabilityFixture.requested(ProcessInfo.processInfo.arguments) { return }
        if BotWebReadingFixture.requested(ProcessInfo.processInfo.arguments) { return }
        if BotWebProfileRestartFixture.requested(ProcessInfo.processInfo.arguments) { return }
        if NativeCSVFixtureHarness.namespace(arguments: ProcessInfo.processInfo.arguments) != nil { return }
        #endif
        // Before anything opens the Keychain: ContentView's state objects (chat,
        // MCP, browser and learning stores) do only later; the delegate never does.
        FreshInstallKeychainReset.live()?.run()
        // 網路代理 (B7): the saved proxy reaches the model and MCP connections before their first request.
        NetProxyStore.shared.loadIfNeeded()
        BotNativeTemporaryFile.startAbandonedFileCleanup()
    }

    #if DEBUG && targetEnvironment(simulator)
    /// Explicit, isolated simulator fixture. Release and ordinary launches use
    /// the system's unmodified Dynamic Type setting.
    private static var accessibilitySizeFixtureEnabled: Bool {
        let args = ProcessInfo.processInfo.arguments
        let flag = "-UITestChatAccessibilitySize"
        guard args.filter({ $0 == flag }).count == 1,
              args.filter({ $0 == "-UITestMode" }).count == 1,
              args.filter({ $0 == "-UITestNamespace" }).count == 1,
              !args.contains(where: { $0.hasPrefix("-Live") }),
              let index = args.firstIndex(of: "-UITestNamespace"), args.indices.contains(index + 1),
              let id = UUID(uuidString: args[index + 1]),
              id.uuidString.lowercased() == args[index + 1].lowercased() else { return false }
        return true
    }
    #endif
    var body: some Scene {
        WindowGroup {
            #if DEBUG && targetEnvironment(simulator) && WOOWTECHBOT
            if BotWebReadingFixture.requested(ProcessInfo.processInfo.arguments) {
                if let namespace = BotWebReadingFixture.namespace(ProcessInfo.processInfo.arguments) {
                    BotWebReadingHarness(namespace: namespace)
                } else { Text("WEB_READING_FIXTURE_DISABLED") }
            } else if BotWebProfileRestartFixture.requested(ProcessInfo.processInfo.arguments) {
                if let namespace = BotWebProfileRestartFixture.namespace(ProcessInfo.processInfo.arguments) {
                    BotWebProfileRestartHarness(namespace: namespace)
                } else { Text("WEB_PROFILE_FIXTURE_DISABLED") }
            } else if BotMobileCapabilityFixture.requested(ProcessInfo.processInfo.arguments) {
                if let namespace = BotMobileCapabilityFixture.namespace(ProcessInfo.processInfo.arguments) {
                    BotMobileCapabilityHarness(namespace: namespace)
                } else { Text("MOBILE_FIXTURE_DISABLED") }
            } else if let namespace = NativeCSVFixtureHarness.namespace(arguments: ProcessInfo.processInfo.arguments) {
                NativeCSVFixtureHarness(namespace: namespace)
            } else if Self.accessibilitySizeFixtureEnabled {
                ContentView().dynamicTypeSize(.accessibility5)
            } else {
                ContentView()
            }
            #elseif DEBUG && targetEnvironment(simulator)
            if Self.accessibilitySizeFixtureEnabled {
                ContentView().dynamicTypeSize(.accessibility5)
            } else {
                ContentView()
            }
            #else
            ContentView()
            #endif
        }
    }
}
