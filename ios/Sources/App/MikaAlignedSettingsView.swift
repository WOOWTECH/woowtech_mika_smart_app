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
                            MikaModelSettingsDetailView(session: session, languages: languages).settingsSheetCloseItem()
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
                        // Its subtitle names the rows iOS has (B4a, B4b, B4c). Play's woowtech subtitle also names
                        // 同時任務數, a row its store build never shows (B4d).
                        NavigationLink {
                            MikaTaskRunSettingsView(preferences: preferences, languages: languages).settingsSheetCloseItem()
                        } label: {
                            MikaSettingsRow(icon: .moon, title: localizer.text(.settingsHomeTaskRun),
                                            subtitle: localizer.text(.settingsHomeTaskRunDetail), home: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("settings.taskRun")
                        Divider().padding(.leading, 60)
                        NavigationLink {
                            MikaLanguageAppearanceView(preferences: preferences, languages: languages).settingsSheetCloseItem()
                        } label: {
                            // Android settings_language_appearance has no subtitle.
                            MikaSettingsRow(icon: .globe, title: localizer.text(.settingsHomeLanguageAppearance),
                                            value: localizer.languageName(languages.language), home: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("settings.appearance")
                        Divider().padding(.leading, 60)
                        NavigationLink {
                            TaskNotificationSettingsView(store: notifications).settingsSheetCloseItem()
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
                    VStack(spacing: 0) {
                        NavigationLink {
                            memoryDestination()
                        } label: {
                            MikaSettingsRow(icon: .heart, title: localizer.text(.shellMemoryTitle),
                                            subtitle: localizer.text(.settingsHomeMemoryDetail), home: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("settings.memoryJump")
                        Divider().padding(.leading, 60)
                        // Play SettingsScreen.kt:314-317: 隱私權政策 under 記憶與資料, info icon, no subtitle;
                        // it opens the policy in the browser. Play's About page has no policy row.
                        Button { openURL(MikaPrivacyPolicy.url) } label: {
                            MikaSettingsRow(icon: .info, title: aboutCopy.text(.privacyPolicy), home: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("settings.privacyPolicy")
                    }
                }
                MikaSettingsGroupLabel(title: aboutCopy.text(.group), home: true)
                    .padding(.top, 8)
                MikaSettingsCard(home: true) {
                    NavigationLink {
                        MikaAdvancedSettingsView(languages: languages, mcpServerCount: mcpServerCount, mcpDestination: mcpDestination)
                            .settingsSheetCloseItem()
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
                        MikaAboutView(languages: languages, info: aboutInfo).settingsSheetCloseItem()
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
        // B1: ✕ when shown in the settings sheet.
        .settingsSheetCloseItem()
        // Reads the system state only; never asks for permission.
        .task { await notifications.service.refresh() }
    }

    /// Android StatusCopy.directFix: open the model page, ask for notification
    /// permission, or open the system page where banners are turned on.
    @ViewBuilder private var statusFix: some View {
        switch problem {
        case .noModel?:
            NavigationLink {
                MikaModelSettingsDetailView(session: session, languages: languages).settingsSheetCloseItem()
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

/// Android DuringWorkScreen (任務執行), the Play store build's rows: under
/// 做事方式, 自主模式 (off by default, no icon; paying still asks first), then
/// 螢幕保持常亮 (on by default; the screen stays on while a task runs,
/// TaskScreenAwake) and 每個任務的步數上限 (不限制 by default; Play's dialog
/// with 30, 60, 120 and 240 steps or a typed 1–500) in one card, then
/// 允許渥屋助理改自己的設定 (off by default; while it is on the chat offers
/// settings_list and settings_set for the appearance and keep-screen-on).
/// Play's 同時任務數 shows only with a developer switch its store build does not
/// have, so it is not here either.
@MainActor
private struct MikaTaskRunSettingsView: View {
    @ObservedObject var preferences: SelfConfigurationStore
    @ObservedObject var languages: AppLanguageStore
    @State private var editingLimit = false
    @Environment(\.colorScheme) private var colorScheme
    private var palette: MikaSettingsPalette { MikaSettingsPalette(scheme: colorScheme) }
    private var localizer: AppLocalizer { AppLocalizer(language: languages.resolved) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // Play AutonomyCopy: the group label 做事方式 and a row without an icon.
                MikaSettingsGroupLabel(title: localizer.text(.settingsAutonomyGroup))
                    .padding(.top, 4)
                MikaSettingsCard {
                    switchRow(icon: nil, title: .settingsAutonomy, detail: .settingsAutonomyDetail,
                              isOn: Binding(get: { preferences.taskAutonomous },
                                            set: { preferences.setTaskAutonomousFromUser($0) }))
                        .accessibilityIdentifier("settings.autonomous")
                }
                MikaSettingsCard {
                    VStack(spacing: 0) {
                        switchRow(icon: .sun, title: .settingsKeepOn, detail: .settingsKeepOnDetail,
                                  isOn: Binding(get: { preferences.keepScreenOn },
                                                set: { preferences.setKeepScreenOnFromUser($0) }))
                            .accessibilityIdentifier("settings.keepScreenOn")
                        Divider().padding(.leading, 60)
                        Button { editingLimit = true } label: {
                            MikaSettingsRow(icon: .clock, title: localizer.text(.settingsStepLimit),
                                            subtitle: TaskStepLimitInput.label(preferences.taskStepLimit, localizer: localizer),
                                            accessory: .none)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("settings.stepLimit")
                    }
                }
                .padding(.top, 12)
                MikaSettingsCard {
                    switchRow(icon: .spark, title: .settingsSelfConfig, detail: .settingsSelfConfigDetail,
                              isOn: Binding(get: { preferences.assistantMayChangeSettings },
                                            set: { preferences.setAssistantMayChangeSettingsFromUser($0) }))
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
        .sheet(isPresented: $editingLimit) {
            MikaStepLimitSheet(current: preferences.taskStepLimit, localizer: localizer) { limit in
                preferences.setTaskStepLimitFromUser(limit)
                editingLimit = false
            } cancel: {
                editingLimit = false
            }
        }
    }

    private func switchRow(icon: MikaSettingsIcon?, title: AppText, detail: AppText, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: 14) {
                if let icon { MikaSettingsIconTile(icon: icon) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: localizer.text(title)).font(.body).foregroundStyle(palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(verbatim: localizer.text(detail)).font(.caption).foregroundStyle(palette.hint)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .frame(minHeight: 52)
    }
}

/// Android StepLimitDialog: 不限制 and the four presets apply when picked; a
/// typed number (digits only, at most three) applies with 使用 when it is 1–500.
@MainActor
private struct MikaStepLimitSheet: View {
    let current: Int?
    let localizer: AppLocalizer
    let pick: (Int?) -> Void
    let cancel: () -> Void
    @State private var custom: String
    @Environment(\.colorScheme) private var colorScheme
    private var palette: MikaSettingsPalette { MikaSettingsPalette(scheme: colorScheme) }

    init(current: Int?, localizer: AppLocalizer, pick: @escaping (Int?) -> Void, cancel: @escaping () -> Void) {
        self.current = current; self.localizer = localizer; self.pick = pick; self.cancel = cancel
        _custom = State(initialValue: TaskStepLimitInput.initialCustom(current))
    }

    var body: some View {
        let customValue = TaskStepLimitInput.value(custom)
        let invalid = !custom.isEmpty && customValue == nil
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: localizer.text(.settingsStepLimitDetail))
                        .font(.subheadline).foregroundStyle(palette.hint)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 4).padding(.bottom, 8)
                    MikaSettingsCard {
                        VStack(spacing: 0) {
                            MikaSettingsRadioRow(title: localizer.text(.settingsStepLimitOff), selected: current == nil) { pick(nil) }
                                .accessibilityIdentifier("settings.stepLimit.off")
                            ForEach(SelfConfigurationStore.taskStepLimitPresets, id: \.self) { steps in
                                Divider().padding(.leading, 50)
                                MikaSettingsRadioRow(title: localizer.text(.chatStepsCount(count: steps)),
                                                     selected: current == steps) { pick(steps) }
                                    .accessibilityIdentifier("settings.stepLimit.\(steps)")
                            }
                        }
                    }
                    TextField(localizer.text(.settingsStepLimitCustom), text: Binding(
                        get: { custom }, set: { custom = TaskStepLimitInput.filtered($0) }))
                        .keyboardType(.numberPad)
                        .padding(12)
                        .background(palette.ink.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(invalid ? palette.bad : Color.clear, lineWidth: 1))
                        .accessibilityLabel(localizer.text(.settingsStepLimitCustom))
                        .accessibilityIdentifier("settings.stepLimit.custom")
                        .padding(.top, 12)
                    if invalid {
                        Text(verbatim: localizer.text(.settingsStepLimitInvalid))
                            .font(.footnote).foregroundStyle(palette.bad)
                            .padding(.top, 4)
                            .accessibilityIdentifier("settings.stepLimit.invalid")
                    }
                }
                .padding(16)
            }
            .mikaPageCanvas(palette.page)
            .navigationTitle(localizer.text(.settingsStepLimit))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(localizer.text(.commonCancel), action: cancel)
                        .accessibilityIdentifier("settings.stepLimit.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(localizer.text(.settingsStepLimitCustomApply)) { if let customValue { pick(customValue) } }
                        .disabled(customValue == nil)
                        .accessibilityIdentifier("settings.stepLimit.apply")
                }
            }
        }
    }
}

/// The step limit row and dialog's text rules (Android DuringWorkScreen and StepLimitDialog).
enum TaskStepLimitInput {
    /// The row's subtitle: N 步, or 不限制.
    static func label(_ limit: Int?, localizer: AppLocalizer) -> String {
        limit.map { localizer.text(.chatStepsCount(count: $0)) } ?? localizer.text(.settingsStepLimitOff)
    }

    /// Android onCustom: digits only, at most three.
    static func filtered(_ text: String) -> String {
        String(text.filter { ("0"..."9").contains($0) }.prefix(3))
    }

    /// The typed number when it is a limit the setting allows (1–500).
    static func value(_ text: String) -> Int? {
        guard let value = Int(text), (1...SelfConfigurationStore.maximumTaskStepLimit).contains(value) else { return nil }
        return value
    }

    /// The field starts with the current limit when it is not a preset.
    static func initialCustom(_ current: Int?) -> String {
        guard let current, !SelfConfigurationStore.taskStepLimitPresets.contains(current) else { return "" }
        return String(current)
    }
}

/// Android groups connection settings under Advanced: 網路代理 (Play AdvancedSettingsContent's first row, B7) and
/// MCP 伺服器. Play's 檔案與計算環境, 修復 and 開發者選項 are not here.
@MainActor
private struct MikaAdvancedSettingsView<MCPDestination: View>: View {
    @ObservedObject var languages: AppLanguageStore
    let mcpServerCount: Int
    let mcpDestination: () -> MCPDestination
    @ObservedObject private var proxies = NetProxyStore.shared
    @State private var editingProxy = false
    @Environment(\.colorScheme) private var colorScheme
    private var palette: MikaSettingsPalette { MikaSettingsPalette(scheme: colorScheme) }
    private var localizer: AppLocalizer { AppLocalizer(language: languages.resolved) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                MikaSettingsGroupLabel(title: localizer.text(.settingsHomeConnections))
                MikaSettingsCard {
                    VStack(spacing: 0) {
                        // Play: MikaIcons.Link, 網路代理, what it is for (or why it is not used), and 未設定 or the address.
                        Button { editingProxy = true } label: {
                            MikaSettingsRow(icon: .link, title: localizer.text(.netProxyTitle),
                                            subtitle: NetProxyCopy.subtitle(proxies.proxy,
                                                                            browser: WebProxy.mode(ProxyAddress.parse(proxies.proxy)),
                                                                            localizer: localizer),
                                            value: NetProxyCopy.value(proxies.proxy, localizer: localizer))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("settings.netProxy")
                        Divider().padding(.leading, 60)
                        NavigationLink {
                            mcpDestination()
                                .navigationTitle(localizer.text(.shellMCPServers))
                                .settingsSheetCloseItem()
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
            }
            .padding(.horizontal, 16).padding(.bottom, 20)
        }
        .mikaReadableColumn()
        .mikaPageCanvas(palette.page)
        .navigationTitle(localizer.text(.settingsAdvancedTitle))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $editingProxy) {
            NetProxySheet(initial: proxies.proxy, localizer: localizer) { text in
                // Kept open when the Keychain refuses, so nothing typed is lost.
                guard (try? proxies.set(text)) != nil else { return false }
                editingProxy = false
                return true
            } cancel: {
                editingProxy = false
            }
        }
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
