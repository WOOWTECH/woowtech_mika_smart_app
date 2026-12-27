#if os(iOS)
import AssistantSkills
import AssistantModels
import SwiftUI
import UIKit

/// Settings root and its model destination share the existing stores. The
/// model page (ModelProviderSettingsView) lists providers as Android does.
@MainActor
struct MikaAlignedSettingsView<MCPDestination: View, MemoryDestination: View>: View {
    @ObservedObject var session: ChatSession
    @ObservedObject var preferences: SelfConfigurationStore
    @ObservedObject var notifications: TaskNotificationStore
    @ObservedObject var languages: AppLanguageStore
    private let mcpDestination: () -> MCPDestination
    /// Android SettingsScreen: the MCP 伺服器 row says 共 N 個.
    private let mcpServerCount: Int
    private let memoryDestination: () -> MemoryDestination
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openURL) private var openURL
    private var palette: MikaSettingsPalette { MikaSettingsPalette(scheme: colorScheme) }
    private var localizer: AppLocalizer { AppLocalizer(language: languages.resolved) }
    private var aboutCopy: MikaAboutCopy { MikaAboutCopy(language: languages.resolved) }
    private var aboutInfo: MikaAboutInfo { MikaAboutInfo(bundle: .main) }
    /// Android names the main model's provider here, never the model ID.
    private var configuredProviderName: String {
        guard session.hasStoredKey, let saved = session.savedSettings else { return localizer.text(.settingsModelNotSet) }
        return session.providerDocument.mainProvider?.name ?? ModelProviderName.name(for: saved.baseURL)
    }
    private var notificationSummary: MikaNotificationSummary? {
        MikaNotificationSummary(enabled: notifications.service.enabled,
                                settings: notifications.service.systemSettings)
    }
    /// Android StatusCopy.notificationSummary tones: 正常 ok, lowered warn, 已關閉 bad.
    private var notificationTone: MikaSettingsTone {
        switch notificationSummary {
        case .normal?: return .ok
        case .lowered?: return .warn
        case .off?: return .bad
        case nil: return .plain
        }
    }
    private var problem: MikaSettingsProblem? {
        MikaSettingsProblem.first(hasModel: session.savedSettings != nil && session.hasStoredKey,
                                  notifications: notificationSummary)
    }

    init(session: ChatSession, preferences: SelfConfigurationStore,
         notifications: TaskNotificationStore, languages: AppLanguageStore,
         mcpServerCount: Int = 0,
         @ViewBuilder mcpDestination: @escaping () -> MCPDestination,
         @ViewBuilder memoryDestination: @escaping () -> MemoryDestination) {
        self.session = session
        self.preferences = preferences
        self.notifications = notifications
        self.languages = languages
        self.mcpDestination = mcpDestination
        self.mcpServerCount = mcpServerCount
        self.memoryDestination = memoryDestination
    }

    /// Android settings_model_sub, once the model page has the Token usage page.
    private var modelDetail: AppText {
        #if WOOWTECHBOT
        return .settingsHomeModelUsageDetail
        #else
        return .settingsHomeModelDetail
        #endif
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                MikaSettingsStatusCard(problem: problem, localizer: localizer, palette: palette) { statusFix }
                    .padding(.top, 12)
                MikaSettingsGroupLabel(title: localizer.text(.settingsHomeBasic), home: true)
                MikaSettingsCard(home: true) {
                    VStack(spacing: 0) {
                        NavigationLink {
                            MikaModelSettingsDetailView(session: session, languages: languages)
                        } label: {
                            MikaSettingsRow(icon: .spark, title: localizer.text(.settingsHomeModel),
                                            subtitle: localizer.text(modelDetail),
                                            value: configuredProviderName, home: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint(Text(verbatim: localizer.text(.settingsHomeModelOpenHint)))
                        .accessibilityIdentifier("settings.modelJump")
                        Divider().padding(.leading, 60)
                        // Android settings_during_work: 任務執行, between the model and 語言與外觀.
                        // Only its 允許渥屋助理改自己的設定 is on iOS so far (B4e).
                        NavigationLink {
                            MikaTaskRunSettingsView(preferences: preferences, languages: languages)
                        } label: {
                            MikaSettingsRow(icon: .moon, title: localizer.text(.settingsHomeTaskRun),
                                            subtitle: localizer.text(.settingsHomeTaskRunDetail), home: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("settings.taskRun")
                        Divider().padding(.leading, 60)
                        NavigationLink {
                            MikaLanguageAppearanceView(preferences: preferences, languages: languages)
                        } label: {
                            // Android settings_language_appearance has no subtitle.
                            MikaSettingsRow(icon: .globe, title: localizer.text(.settingsHomeLanguageAppearance),
                                            value: localizer.languageName(languages.language), home: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("settings.appearance")
                        Divider().padding(.leading, 60)
                        NavigationLink {
                            TaskNotificationSettingsView(store: notifications)
                        } label: {
                            MikaSettingsRow(icon: .bell, title: localizer.text(.settingsNotificationsTitle),
                                            subtitle: localizer.text(.settingsHomeNotificationDetail),
                                            value: notificationSummary.map { localizer.text($0.text) },
                                            valueTone: notificationTone, home: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("settings.notifications")
                    }
                }
                MikaSettingsGroupLabel(title: localizer.text(.settingsHomeMyData), home: true)
                    .padding(.top, 8)
                MikaSettingsCard(home: true) {
                    NavigationLink {
                        memoryDestination()
                    } label: {
                        MikaSettingsRow(icon: .heart, title: localizer.text(.shellMemoryTitle),
                                        subtitle: localizer.text(.settingsHomeMemoryDetail), home: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("settings.memoryJump")
                }
                MikaSettingsGroupLabel(title: aboutCopy.text(.group), home: true)
                    .padding(.top, 8)
                MikaSettingsCard(home: true) {
                    NavigationLink {
                        MikaAdvancedSettingsView(languages: languages, mcpServerCount: mcpServerCount, mcpDestination: mcpDestination)
                    } label: {
                        MikaSettingsRow(icon: .wrench, title: localizer.text(.settingsAdvancedTitle),
                                        subtitle: localizer.text(.settingsAdvancedDetail), home: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("settings.advanced")
                }
                .padding(.bottom, 8)
                MikaSettingsCard(home: true) {
                    NavigationLink {
                        MikaAboutView(languages: languages, info: aboutInfo)
                    } label: {
                        MikaSettingsRow(icon: .info, title: aboutCopy.text(.title),
                                        value: aboutInfo.version ?? aboutCopy.text(.unavailable), home: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("settings.about")
                    .accessibilityLabel(aboutCopy.text(.title))
                    .accessibilityValue(aboutInfo.version ?? aboutCopy.text(.unavailable))
                }
                .padding(.bottom, 20)
            }
            .padding(.horizontal, 16)
        }
        .accessibilityIdentifier("settings.home.scroll")
        .scrollDismissesKeyboard(.interactively)
        .mikaReadableColumn()
        .mikaPageCanvas(palette.page)
        .navigationTitle(localizer.text(.settingsHomeTitle))
        .navigationBarTitleDisplayMode(.inline)
        // Reads the system state only; never asks for permission.
        .task { await notifications.service.refresh() }
    }

    /// Android StatusCopy.directFix: open the model page, ask for notification
    /// permission, or open the system page where banners are turned on.
    @ViewBuilder private var statusFix: some View {
        switch problem {
        case .noModel?:
            NavigationLink {
                MikaModelSettingsDetailView(session: session, languages: languages)
            } label: {
                MikaSettingsStatusFix(title: localizer.text(.settingsStatusAdd), palette: palette)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings.status.fix")
        case .notificationsOff?:
            Button(action: allowNotifications) {
                MikaSettingsStatusFix(title: localizer.text(.settingsStatusAllow), palette: palette)
            }
            .buttonStyle(.plain)
            .disabled(notifications.service.requestingAuthorization)
            .accessibilityIdentifier("settings.status.fix")
        case .alertsLowered?:
            Button(action: openNotificationSettings) {
                MikaSettingsStatusFix(title: localizer.text(.settingsStatusTurnOn), palette: palette)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings.status.fix")
        case nil:
            EmptyView()
        }
    }

    /// Turns on task notifications and asks the system once. After a refusal
    /// only the system settings can allow them, as with Android's fix. The
    /// notification page's 去開啟 does the same.
    private func allowNotifications() {
        Task { if await notifications.service.allowFromUserGesture() { openNotificationSettings() } }
    }

    private func openNotificationSettings() {
        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
    }
}

/// Android DuringWorkScreen (任務執行). Of its rows only 允許渥屋助理改自己的設定
/// is here: off by default, and while it is on the chat offers settings_list
/// and settings_set for the appearance (Play's store build also has
/// keep-screen-on, which iOS has no setting for yet).
@MainActor
private struct MikaTaskRunSettingsView: View {
    @ObservedObject var preferences: SelfConfigurationStore
    @ObservedObject var languages: AppLanguageStore
    @Environment(\.colorScheme) private var colorScheme
    private var palette: MikaSettingsPalette { MikaSettingsPalette(scheme: colorScheme) }
    private var localizer: AppLocalizer { AppLocalizer(language: languages.resolved) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                MikaSettingsCard {
                    Toggle(isOn: Binding(get: { preferences.assistantMayChangeSettings },
                                         set: { preferences.setAssistantMayChangeSettingsFromUser($0) })) {
                        HStack(spacing: 14) {
                            MikaSettingsIconTile(icon: .spark)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: localizer.text(.settingsSelfConfig)).font(.body).foregroundStyle(palette.ink)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text(verbatim: localizer.text(.settingsSelfConfigDetail)).font(.caption).foregroundStyle(palette.hint)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .frame(minHeight: 52)
                    .accessibilityIdentifier("settings.selfConfig")
                }
                .padding(.top, 12)
            }
            .padding(.horizontal, 16).padding(.bottom, 20)
        }
        .mikaReadableColumn()
        .mikaPageCanvas(palette.page)
        .navigationTitle(localizer.text(.settingsHomeTaskRun))
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Android groups connection settings under Advanced. Only the supported iOS
/// destination is exposed; no proxy or execution environment is implied.
@MainActor
private struct MikaAdvancedSettingsView<MCPDestination: View>: View {
    @ObservedObject var languages: AppLanguageStore
    let mcpServerCount: Int
    let mcpDestination: () -> MCPDestination
    @Environment(\.colorScheme) private var colorScheme
    private var palette: MikaSettingsPalette { MikaSettingsPalette(scheme: colorScheme) }
    private var localizer: AppLocalizer { AppLocalizer(language: languages.resolved) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                MikaSettingsGroupLabel(title: localizer.text(.settingsHomeConnections))
                MikaSettingsCard {
                    NavigationLink {
                        mcpDestination()
                            .navigationTitle(localizer.text(.shellMCPServers))
                            .navigationBarTitleDisplayMode(.inline)
                    } label: {
                        // Android mcp_servers_title has no subtitle; its value is 共 N 個.
                        MikaSettingsRow(icon: .link, title: localizer.text(.shellMCPServers),
                                        value: localizer.text(.settingsMCPCount(count: mcpServerCount)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("settings.mcpJump")
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 20)
        }
        .mikaReadableColumn()
        .mikaPageCanvas(palette.page)
        .navigationTitle(localizer.text(.settingsAdvancedTitle))
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Android SettingsScreen StatusSummary: 一切就緒 in green, or the first
/// problem (red when it blocks tasks, amber otherwise) and its fix button.
/// The model page has no such card on Android.
@MainActor
private struct MikaSettingsStatusCard<Fix: View>: View {
    let problem: MikaSettingsProblem?
    let localizer: AppLocalizer
    let palette: MikaSettingsPalette
    @ViewBuilder let fix: () -> Fix
    @Environment(\.dynamicTypeSize) private var typeSize

    private var tone: MikaSettingsTone {
        switch problem {
        case nil: return .ok
        case .noModel?: return .bad
        case .notificationsOff?, .alertsLowered?: return .warn
        }
    }

    private var copy: (title: AppText, detail: AppText) {
        switch problem {
        // Play's settings_all_ready_detail (woowtech): no model ID or provider here.
        case nil: return (.settingsStatusReady, .settingsStatusReadyDetail)
        case .noModel?: return (.settingsStatusNoModel, .settingsStatusNoModelDetail)
        case .notificationsOff?: return (.settingsStatusNotificationsOff, .settingsStatusNotificationsOffDetail)
        case .alertsLowered?: return (.settingsStatusAlertsLowered, .settingsStatusAlertsLoweredDetail)
        }
    }

    var body: some View {
        MikaSettingsCard(home: true) {
            HStack(spacing: 12) {
                Image(systemName: problem == nil ? "checkmark" : "exclamationmark")
                    .scaledFont(size: 16, weight: .bold).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .foregroundStyle(palette.color(for: tone))
                    .frame(width: 32, height: 32)
                    .background(palette.softColor(for: tone), in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: localizer.text(copy.title))
                        .scaledFont(size: 14).foregroundStyle(palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("settings.status")
                    Text(verbatim: localizer.text(copy.detail))
                        .scaledFont(size: 13).foregroundStyle(palette.secondary).lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("settings.status.detail")
                    // At the accessibility sizes the fix goes under the words, which keep the width.
                    if typeSize.isAccessibilitySize { fix().padding(.top, 6) }
                }
                Spacer(minLength: 0)
                if !typeSize.isAccessibilitySize { fix() }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
    }
}

/// Keep the compact capsule inside a full iOS touch target.
private struct MikaSettingsStatusFix: View {
    let title: String
    let palette: MikaSettingsPalette

    var body: some View {
        Text(verbatim: title)
            .scaledFont(size: 13.5, weight: .semibold).foregroundStyle(palette.ink)
            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14)
            .frame(minHeight: 32)
            .background(palette.fill, in: Capsule())
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
    }
}

#endif
