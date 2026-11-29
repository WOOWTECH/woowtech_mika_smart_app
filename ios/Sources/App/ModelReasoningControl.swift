#if WOOWTECHBOT
import AssistantModels
import SwiftUI

/// b9 思考強度 (Android ui/ReasoningControl.kt): the 「思考強度 · 預設」 dialog of one
/// role. 「預設」 sends no level; a level is chosen and saved at once.
struct ModelReasoningDialog: View {
    let role: ModelRole
    let options: ModelReasoningOptions
    let selected: String?
    let localizer: AppLocalizer
    let choose: (String?) -> Void
    let close: () -> Void

    var body: some View {
        BotDialogSurface {
            BotDialogTitle(text: localizer.text(.modelReasoningTitle(value: localizer.roleName(role))))
            BotDialogBody(text: localizer.text(.modelReasoningNote))
            if !options.fromProvider { BotDialogBody(text: localizer.text(.modelReasoningUnknown)) }
            if let selected, !options.levels.contains(selected) {
                BotDialogBody(text: localizer.text(.modelReasoningUnavailable))
                    .accessibilityIdentifier("roles.reasoning.unavailable")
            }
            ModelChipFlow(spacing: 6) {
                ForEach([String?.none] + options.levels.map(Optional.some), id: \.self) { level in
                    ModelLevelChip(title: localizer.reasoningLevel(level), selected: selected == level,
                                   identifier: "roles.reasoning.option." + (level ?? "default")) { choose(level) }
                }
            }
            .padding(.top, 16)
            BotDialogButton(title: localizer.text(.commonCancel), identifier: "roles.reasoning.cancel", action: close)
                .padding(.top, 20)
        }
    }
}

/// Android SelectChip: 34 high, the card colour with a hairline; selected is an ink fill
/// with page-coloured text.
struct ModelLevelChip: View {
    let title: String
    let selected: Bool
    let identifier: String
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = MikaVisualPalette(scheme)
        Button(action: action) {
            Text(verbatim: title).scaledFont(size: 14, weight: .medium).lineLimit(1)
                .foregroundStyle(selected ? palette.background : palette.ink)
                .padding(.horizontal, 14).frame(minHeight: 34)
                .background(selected ? palette.ink : palette.surface, in: Capsule())
                .overlay(Capsule().strokeBorder(selected ? Color.clear : palette.edge, lineWidth: 0.5))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier(identifier)
    }
}

extension AppLocalizer {
    /// Android reasoningLabel: the level's name, or the provider's own word for one it added.
    func reasoningLevel(_ level: String?) -> String {
        switch level {
        case nil: return text(.modelReasoningDefault)
        case "none": return text(.modelReasoningNone)
        case "minimal": return text(.modelReasoningMinimal)
        case "low": return text(.modelReasoningLow)
        case "medium": return text(.modelReasoningMedium)
        case "high": return text(.modelReasoningHigh)
        case "xhigh": return text(.modelReasoningXhigh)
        case "max": return text(.modelReasoningMax)
        case let other?: return other
        }
    }

    /// Android ModelsCopy.roleName: 主模型, 看圖模型, 輕量模型.
    func roleName(_ role: ModelRole) -> String {
        switch role {
        case .main: return text(.settingsModelMain)
        case .vision: return text(.roleVision)
        case .light: return text(.roleLight)
        }
    }
}
#endif
