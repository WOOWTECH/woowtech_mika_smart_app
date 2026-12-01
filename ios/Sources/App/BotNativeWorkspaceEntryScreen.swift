#if WOOWTECHBOT
import AssistantPersistence
import SwiftUI

/// Display-only entry until complete-workspace support is available. Pairing
/// verification is not signed workspace trust; this view acquires neither.
@MainActor
struct BotNativeWorkspaceEntryScreen: View {
    let service: BotServiceRecord
    let localizer: AppLocalizer
    let close: () -> Void
    let returnToServices: () -> Void
    @Environment(\.colorScheme) private var scheme

    private func t(_ zh: String, _ en: String) -> String { localizer.language == .english ? en : zh }

    var body: some View {
        let palette = MikaVisualPalette(scheme)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text(verbatim: service.name)
                        .font(.title2.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("bot.nativeWorkspace.service")
                    Text(verbatim: service.origin)
                        .font(.body).foregroundStyle(palette.secondaryInk)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("bot.nativeWorkspace.origin")
                    Text(t("完整工作區暫時無法使用", "Complete workspace unavailable"))
                        .font(.headline).accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("bot.nativeWorkspace.unavailable")
                    Text(t("此版本尚未提供完整工作區。可先返回服務清單管理連線。",
                           "The complete workspace is not available in this version. Return to your services to manage connections."))
                        .font(.body)
                    Text(t("返回後，開啟「切換助理／服務」，再選擇「\(localizer.text(.botSavedServicesTitle))」。",
                           "Go back, open “Switch assistant or service”, then choose “\(localizer.text(.botSavedServicesTitle))”."))
                        .font(.body).foregroundStyle(palette.secondaryInk)
                    Button(action: returnToServices) {
                        Text(t("返回服務入口", "Back to service selection"))
                            .font(.body).padding(.vertical, 10)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("bot.nativeWorkspace.services")
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 600, alignment: .leading)
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .foregroundStyle(palette.ink)
            .background(palette.background.ignoresSafeArea())
            .navigationTitle(t("工作區", "Workspace"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(t("關閉", "Close"), action: close)
                        .accessibilityIdentifier("bot.nativeWorkspace.close")
                }
            }
        }
        .tint(palette.accent)
    }
}
#endif
